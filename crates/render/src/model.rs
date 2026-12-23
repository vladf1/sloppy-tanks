//! Model preparation: flatten a `scene::Node` tree into few draws.
//!
//! Named nodes are the movable joints (turret, barrel, wheels, boughs): an instance
//! can override their local transform and visibility each frame. Everything
//! unnamed below a joint is rigid relative to it, so its drawables are merged per
//! material into one mesh, and differently painted opaque parts share a white,
//! vertex-colored material (the `batch()`/`vertexMaterial` rule of `batching.ts`).
//! A lone part keeps its shared `Arc<Mesh>`, which is uploaded once and drawn
//! instanced across every model and instance that uses it.
//!
//! Static scenery flattens the whole tree into world space instead, merges by
//! material within spatial cells (so it can still be frustum culled), and turns
//! meshes repeated many times into static instanced draws.

use std::borrow::Cow;
use std::collections::HashMap;
use std::hash::Hash;
use std::ops::Range;
use std::sync::Arc;

use bytemuck::{Pod, Zeroable};
use glam::{DMat4, Mat3, Mat4, Vec3};
use sloppy_core::geometry::Mesh;
use sloppy_core::scene::{Drawable, Material, Node};

use crate::camera::{Coverage, Sphere};
use crate::color::hex_to_linear;
use crate::material::{MaterialInterner, is_paintable, painted};

/// The uploaded vertex layout (48 bytes).
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Pod, Zeroable)]
pub struct Vertex {
    pub position: [f32; 3],
    pub normal: [f32; 3],
    pub uv: [f32; 2],
    /// Linear RGB and alpha: white when the mesh has no colors, alpha from its
    /// `VERTEX_ALPHA` attribute (RGBA vertex colors) or 1.
    pub color: [f32; 4],
}

/// CPU vertex data ready for upload.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct MeshData {
    pub vertices: Vec<Vertex>,
    pub indices: Vec<u32>,
    pub bounds: Sphere,
}

impl MeshData {
    /// Reuse identical corners of a triangle list in place. The written prefix never
    /// overtakes the input. Keep triangle order and every index range intact for
    /// culling and the shadow pass. Indexed sources already share their vertices.
    fn reuse_vertices(&mut self) {
        self.reuse_vertices_from(0, 0);
    }

    /// [`Self::reuse_vertices`] of the last mesh appended alone: the vertices from
    /// `first` on, which only the indices from `first_index` on draw.
    fn reuse_vertices_from(&mut self, first: usize, first_index: usize) {
        // Skip tiny merges where clearing the table would dominate the work.
        const MIN_CORNERS: usize = 48;
        const SLOTS: usize = 1024;
        let corners = self.vertices.len() - first;
        let indices = &mut self.indices[first_index..];
        if corners < MIN_CORNERS
            || indices.len() != corners
            || !indices
                .iter()
                .enumerate()
                .all(|(i, &j)| first + i == j as usize)
        {
            return;
        }

        // Nearby triangles usually share corners. Remember one candidate per
        // position hash in 4 KiB, independent of the size of the scenery. A
        // collision just misses a reuse. Check all 48 bytes, including seams.
        let mut recent = [u32::MAX; SLOTS];
        let mut written = first;
        for (corner, index) in indices.iter_mut().enumerate() {
            let vertex = self.vertices[first + corner];
            let [x, y, z] = vertex.position.map(f32::to_bits);
            let hash = (x ^ y.rotate_left(11) ^ z.rotate_left(22)).wrapping_mul(0x9e37_79b9);
            let slot = &mut recent[(hash >> (u32::BITS - SLOTS.ilog2())) as usize];
            if *slot == u32::MAX
                || bytemuck::bytes_of(&self.vertices[*slot as usize]) != bytemuck::bytes_of(&vertex)
            {
                self.vertices[written] = vertex;
                *slot = written as u32;
                written += 1;
            }
            *index = *slot;
        }
        self.vertices.truncate(written);
    }

    pub(crate) fn finish(mut self) -> Self {
        // What reusing vertices left over goes back to the heap before the next mesh.
        self.vertices.shrink_to_fit();
        self.bounds = Sphere::from_points(self.vertices.iter().map(|v| Vec3::from(v.position)));
        self
    }

    /// Append `mesh`'s vertices in the upload layout, moved by `transform` and painted
    /// `paint` when given, with its indices rebased.
    pub(crate) fn append(
        &mut self,
        mesh: &Mesh,
        transform: Option<&Mat4>,
        paint: Option<[f32; 3]>,
    ) {
        let base = self.vertices.len() as u32;
        let count = mesh.positions.len();
        self.vertices.reserve(count);
        self.indices
            .reserve(mesh.indices.as_ref().map_or(count, Vec::len));
        push_vertices(&mut self.vertices, mesh, 0..count, transform, paint);
        match &mesh.indices {
            Some(indices) => self.indices.extend(indices.iter().map(|i| base + i)),
            None => self
                .indices
                .extend(base..base + mesh.positions.len() as u32),
        }
    }
}

/// Convert vertices `range` of `mesh` to the upload layout, moved by `transform`
/// and painted with `paint` when given.
fn push_vertices(
    vertices: &mut Vec<Vertex>,
    mesh: &Mesh,
    range: Range<usize>,
    transform: Option<&Mat4>,
    paint: Option<[f32; 3]>,
) {
    let normal_matrix = transform.map(|m| Mat3::from_mat4(*m).inverse().transpose());
    let alpha = mesh.vertex_alpha();
    for i in range {
        let mut position = Vec3::from(mesh.positions[i]);
        let mut normal = mesh.normals.get(i).map_or(Vec3::Y, |n| Vec3::from(*n));
        if let (Some(matrix), Some(normal_matrix)) = (transform, normal_matrix) {
            position = matrix.transform_point3(position);
            normal = (normal_matrix * normal).normalize_or_zero();
        }
        let [r, g, b] = paint.unwrap_or_else(|| mesh.colors.get(i).copied().unwrap_or([1.0; 3]));
        let a = alpha.and_then(|alpha| alpha.get(i)).copied().unwrap_or(1.0);
        vertices.push(Vertex {
            position: position.into(),
            normal: normal.into(),
            uv: mesh.uvs.get(i).copied().unwrap_or_default(),
            color: [r, g, b, a],
        });
    }
}

/// Vertices `range` of an unmodified shared mesh in the upload layout, so a large
/// mesh can go to the GPU in pieces instead of through one full-size copy.
pub fn shared_vertices(mesh: &Mesh, range: Range<usize>) -> Vec<Vertex> {
    let mut vertices = Vec::with_capacity(range.len());
    push_vertices(&mut vertices, mesh, range, None, None);
    vertices
}

/// [`shared_vertices`] into `vertices`, replacing what it held, so an upload reuses
/// one buffer for every piece.
pub fn write_shared_vertices(vertices: &mut Vec<Vertex>, mesh: &Mesh, range: Range<usize>) {
    vertices.clear();
    push_vertices(vertices, mesh, range, None, None);
}

/// One InstancedMesh instance relative to its part.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct InstanceData {
    pub matrix: Mat4,
    /// Linear RGB multiplier (Three `instanceColor`).
    pub color: [f32; 3],
    /// Effect data from the mesh's per-instance attributes (see
    /// [`instance_attribute_data`]); `None` keeps the placed instance's data.
    pub data: Option<[f32; 4]>,
}

/// The effect data of instance `index`: the mesh's per-instance attributes packed
/// in attribute order into four floats (extra components are dropped), or `None`
/// when the mesh has none.
pub fn instance_attribute_data(mesh: &Mesh, index: usize) -> Option<[f32; 4]> {
    let mut data = [0.0; 4];
    let mut filled = 0;
    for attribute in mesh.attributes.iter().filter(|a| a.per_instance) {
        let size = usize::from(attribute.item_size);
        for k in 0..size {
            if filled < 4 {
                data[filled] = attribute.data.get(index * size + k).copied().unwrap_or(0.0);
                filled += 1;
            }
        }
    }
    (filled > 0).then_some(data)
}

#[derive(Clone, Debug)]
pub enum PartMesh {
    /// A caller-owned mesh, uploaded once per `Arc` and shared by every user.
    Shared(Arc<Mesh>),
    /// Merged geometry owned by this model (index into `PreparedModel::meshes`).
    Owned(usize),
}

#[derive(Clone, Debug)]
pub struct PreparedPart {
    /// The joint this part moves with (0 is the model root).
    pub node: usize,
    /// Transform from mesh space to the joint's space.
    pub local: Mat4,
    pub mesh: PartMesh,
    pub material: Arc<Material>,
    pub cast_shadow: bool,
    pub receive_shadow: bool,
    pub render_order: i32,
    pub frustum_culled: bool,
    /// InstancedMesh instances, each placed by `local * matrix`.
    pub instances: Option<Vec<InstanceData>>,
    /// A combined model's part merged across its fixed joints ([`prepare_combined`]):
    /// each joint's share of the mesh, drawn while that joint shows.
    pub segments: Option<Vec<Segment>>,
    /// A static scenery part's ranges of triangles by place ([`cut_scenery`]), drawn
    /// only where a view sees them.
    pub cull: Option<CullTree>,
}

/// One fixed joint's triangles in a part merged across joints: contiguous index and
/// vertex ranges of the part's mesh, and their bounds in mesh space.
#[derive(Clone, Debug, PartialEq)]
pub struct Segment {
    pub node: usize,
    pub indices: Range<u32>,
    pub vertices: Range<u32>,
    pub bounds: Sphere,
}

/// A movable joint: a named node, or the root.
#[derive(Clone, Debug, PartialEq)]
pub struct ModelNode {
    pub name: String,
    pub parent: Option<usize>,
    /// Transform relative to the parent joint, as authored.
    pub rest: Mat4,
    pub visible: bool,
}

#[derive(Clone, Debug, Default)]
pub struct PreparedModel {
    /// Joints in parent-before-child order; index 0 is the root.
    pub nodes: Vec<ModelNode>,
    pub parts: Vec<PreparedPart>,
    pub meshes: Vec<MeshData>,
}

impl PreparedModel {
    pub fn node(&self, name: &str) -> Option<usize> {
        self.nodes.iter().position(|node| node.name == name)
    }

    /// World transforms of every joint for a root placement, applying overrides
    /// (`None` keeps the rest pose). Parents precede children, so one pass works.
    pub fn joint_transforms(&self, root: Mat4, overrides: &[Option<Mat4>], out: &mut Vec<Mat4>) {
        out.clear();
        for (index, node) in self.nodes.iter().enumerate() {
            let local = overrides.get(index).copied().flatten().unwrap_or(node.rest);
            let parent = node.parent.map_or(root, |parent| out[parent]);
            out.push(if index == 0 { root } else { parent * local });
        }
    }
}

/// A drawable to place: its index among the builder's sources, and its transform.
struct Pending {
    source: usize,
    transform: DMat4,
}

/// A drawable of a combined model's fixed joint: placed in the model's space, and
/// relative to its joint.
struct Fixed {
    pending: Pending,
    relative: DMat4,
    joint: usize,
}

/// Whether a fixed joint's drawable may merge with other joints': plain opaque
/// shading only. A custom effect may read its instance's origin, which a merged part
/// moves from the joint to the model.
fn merges_across_joints(material: &Material) -> bool {
    !material.transparent
        && material.blending == sloppy_core::scene::Blending::Normal
        && matches!(material.effect, sloppy_core::scene::Effect::None)
}

/// A mesh alone in its fixed joint merges with other joints' only up to this many
/// vertices: a larger one is drawn as it was, from its shared mesh.
const MAX_LONE_MERGE_VERTICES: usize = 2048;

/// The most vertices one part merged across fixed joints holds (3 MB of them): a larger
/// group splits between joints into parts of up to this many. A round's combined covers
/// once merged a village's cottage walls into one 11 MB mesh, a single allocation the
/// Wasm heap, holed by the covers' models it was taking in, could only find room for by
/// growing, for good; its shadow caster group was another 6 MB.
const MAX_MERGED_VERTICES: usize = 65_536;

/// The cell edge (m) by which a merged part orders its joints, so the joints a view
/// shows lie in few runs of its mesh.
const SEGMENT_CELL: f64 = 16.0;

/// A Z-order key of a ground cell, nearby cells close together.
fn z_order(x: f64, z: f64) -> u64 {
    let spread = |value: f64| {
        let mut v =
            u64::from(((value / SEGMENT_CELL).floor() as i64 + (1 << 15)).clamp(0, 0xffff) as u16);
        v = (v | (v << 8)) & 0x00ff_00ff;
        v = (v | (v << 4)) & 0x0f0f_0f0f;
        v = (v | (v << 2)) & 0x3333_3333;
        (v | (v << 1)) & 0x5555_5555
    };
    spread(x) | (spread(z) << 1)
}

#[derive(Clone, PartialEq, Eq, Hash)]
struct GroupKey {
    node: usize,
    material: usize,
    painted: bool,
    cast_shadow: bool,
    receive_shadow: bool,
    render_order: i32,
    frustum_culled: bool,
    cell: (i32, i32),
}

/// Insertion-ordered groups, so preparation is deterministic.
struct Groups<K, V> {
    order: Vec<(K, Vec<V>)>,
    index: HashMap<K, usize>,
}

impl<K: Clone + Eq + Hash, V> Groups<K, V> {
    fn new() -> Self {
        Self {
            order: Vec::new(),
            index: HashMap::new(),
        }
    }
    fn push(&mut self, key: K, value: V) {
        let slot = *self.index.entry(key.clone()).or_insert_with(|| {
            self.order.push((key, Vec::new()));
            self.order.len() - 1
        });
        self.order[slot].1.push(value);
    }
}

fn instances_of(drawable: &Drawable) -> Option<Vec<InstanceData>> {
    drawable.instances.as_ref().map(|instances| {
        instances
            .iter()
            .enumerate()
            .map(|(index, instance)| InstanceData {
                matrix: instance.matrix.as_mat4(),
                color: instance.color.unwrap_or([1.0; 3]),
                data: instance_attribute_data(&drawable.mesh, index),
            })
            .collect()
    })
}

struct Builder<'a, 'b> {
    interner: &'b mut MaterialInterner,
    model: PreparedModel,
    /// Every drawable added, borrowed from the caller's tree or taken from a tree the
    /// preparation owns. An owned one goes once a part holds what it needs of it (its
    /// mesh merged, or its `Arc`s cloned), so a tree's meshes leave the Wasm heap as
    /// their merges fill it: its peak (which it keeps for good) never holds a whole
    /// tree and all its merged copies.
    sources: Vec<Option<Cow<'a, Drawable>>>,
    groups: Groups<GroupKey, Pending>,
    /// Drawables that are placed individually (instanced meshes).
    single: Vec<(usize, Pending)>,
    /// Merge cell edge in metres; 0 merges each material into one draw.
    cell_size: f32,
    /// A combined model's fixed joints (by node) and their rest in the model's
    /// space; empty for other models.
    fixed: Vec<Option<DMat4>>,
    /// Plain opaque drawables of fixed joints, grouped across the joints.
    across: Groups<GroupKey, Fixed>,
}

impl<'a, 'b> Builder<'a, 'b> {
    fn new(interner: &'b mut MaterialInterner, cell_size: f32) -> Self {
        Self {
            interner,
            model: PreparedModel::default(),
            sources: Vec::new(),
            groups: Groups::new(),
            single: Vec::new(),
            cell_size,
            fixed: Vec::new(),
            across: Groups::new(),
        }
    }

    fn drawable(&self, source: usize) -> &Drawable {
        self.sources[source]
            .as_deref()
            .expect("a drawable is placed once")
    }

    /// Done with a drawable: a taken one goes, with its meshes unless another holds them.
    fn release(&mut self, source: usize) {
        self.sources[source] = None;
    }

    fn draw_material(&mut self, material: &Arc<Material>) -> (Arc<Material>, bool) {
        if is_paintable(material) {
            (self.interner.intern(&Arc::new(painted(material))), true)
        } else {
            (self.interner.intern(material), false)
        }
    }

    fn cell(&self, drawable: &Drawable, transform: &DMat4) -> (i32, i32) {
        if self.cell_size <= 0.0 {
            return (0, 0);
        }
        let points = drawable.mesh.positions.iter().map(|p| Vec3::from(*p));
        let center = transform
            .as_mat4()
            .transform_point3(Sphere::from_points(points).center);
        (
            (center.x / self.cell_size).floor() as i32,
            (center.z / self.cell_size).floor() as i32,
        )
    }

    fn add(&mut self, node: usize, drawable: Cow<'a, Drawable>, transform: DMat4) {
        let source = self.sources.len();
        self.sources.push(Some(drawable));
        let pending = Pending { source, transform };
        let drawable = self.drawable(source);
        if drawable.instances.is_some() {
            self.single.push((node, pending));
            return;
        }
        let source_material = drawable.material.clone();
        let cell = self.cell(drawable, &transform);
        let drawable = self.drawable(source);
        let (cast_shadow, receive_shadow) = (drawable.cast_shadow, drawable.receive_shadow);
        let (render_order, frustum_culled) = (drawable.render_order, drawable.frustum_culled);
        let (material, painted) = self.draw_material(&source_material);
        let mut key = GroupKey {
            node,
            material: Arc::as_ptr(&material) as usize,
            painted,
            cast_shadow,
            receive_shadow,
            render_order,
            frustum_culled,
            cell,
        };
        if let Some(Some(rest)) = self.fixed.get(node)
            && merges_across_joints(&source_material)
        {
            key.node = 0;
            let pending = Pending {
                source,
                transform: *rest * transform,
            };
            self.across.push(
                key,
                Fixed {
                    pending,
                    relative: transform,
                    joint: node,
                },
            );
            return;
        }
        self.groups.push(key, pending);
    }

    fn part(
        &self,
        node: usize,
        pending: &Pending,
        mesh: PartMesh,
        material: Arc<Material>,
    ) -> PreparedPart {
        let drawable = self.drawable(pending.source);
        PreparedPart {
            node,
            local: pending.transform.as_mat4(),
            mesh,
            material,
            cast_shadow: drawable.cast_shadow,
            receive_shadow: drawable.receive_shadow,
            render_order: drawable.render_order,
            frustum_culled: drawable.frustum_culled,
            instances: instances_of(drawable),
            segments: None,
            cull: None,
        }
    }

    /// A part drawing the drawable's shared mesh with its exact material; the drawable
    /// is released.
    fn shared_part(&mut self, node: usize, pending: &Pending) -> PreparedPart {
        let source_material = self.drawable(pending.source).material.clone();
        let material = self.interner.intern(&source_material);
        let mesh = PartMesh::Shared(self.drawable(pending.source).mesh.clone());
        let part = self.part(node, pending, mesh, material);
        self.release(pending.source);
        part
    }

    /// Merge each group of fixed joints' drawables into parts with a segment per joint,
    /// whole joints in ground order, up to [`MAX_MERGED_VERTICES`] a part. A group within
    /// one joint, or of one shared mesh and material (drawn
    /// instanced), goes the way it would in any model.
    fn merge_across(&mut self) {
        let across = std::mem::take(&mut self.across.order);
        for (key, members) in across {
            let first = self.drawable(members[0].pending.source);
            let instanced = members.iter().all(|m| {
                let drawable = self.drawable(m.pending.source);
                Arc::ptr_eq(&drawable.mesh, &first.mesh)
                    && Arc::ptr_eq(&drawable.material, &first.material)
            });
            let first_material = first.material.clone();
            // A large mesh alone in its joint stays a shared part, streamed to the GPU
            // from the caller's mesh: merged, it would be copied whole into the merge,
            // and the Wasm heap keeps its peak for good. (A joint's members arrive
            // together.)
            let kept: Vec<bool> = (0..members.len())
                .map(|index| {
                    let joint = members[index].joint;
                    let alone = (index == 0 || members[index - 1].joint != joint)
                        && members
                            .get(index + 1)
                            .is_none_or(|next| next.joint != joint);
                    instanced
                        || (alone
                            && self
                                .drawable(members[index].pending.source)
                                .mesh
                                .positions
                                .len()
                                > MAX_LONE_MERGE_VERTICES)
                })
                .collect();
            let (mut keep, mut members): (Vec<_>, Vec<_>) =
                members.into_iter().zip(kept).partition(|(_, kept)| *kept);
            // What is left merges only across two joints or more.
            if members.iter().all(|(m, _)| m.joint == members[0].0.joint) {
                keep.append(&mut members);
            }
            for (member, _) in keep {
                let key = GroupKey {
                    node: member.joint,
                    ..key.clone()
                };
                let pending = Pending {
                    source: member.pending.source,
                    transform: member.relative,
                };
                self.groups.push(key, pending);
            }
            if members.is_empty() {
                continue;
            }
            let mut members: Vec<Fixed> = members.into_iter().map(|(member, _)| member).collect();
            // Joints in ground order (where each one's first drawable stands), so the
            // ones a view shows lie in few runs. A joint's members arrive together.
            let mut blocks: Vec<(usize, usize)> = Vec::new();
            let mut keys: Vec<u64> = Vec::new();
            for (index, member) in members.iter().enumerate() {
                if index > 0 && members[index - 1].joint == member.joint {
                    continue;
                }
                let at = member.pending.transform.w_axis;
                keys.push(z_order(at.x, at.z) << 32 | blocks.len() as u64);
                blocks.push((index, member.joint));
            }
            keys.sort_unstable();
            let mut slots: Vec<Option<Fixed>> = members.drain(..).map(Some).collect();
            for key in keys {
                let block = (key & u64::from(u32::MAX)) as usize;
                let (start, joint) = blocks[block];
                let end = slots[start..]
                    .iter()
                    .position(|slot| slot.as_ref().is_none_or(|m| m.joint != joint))
                    .map_or(slots.len(), |offset| start + offset);
                members.extend(slots[start..end].iter_mut().filter_map(Option::take));
            }
            let (material, _) = self.draw_material(&first_material);
            // Whole joints to a part, up to MAX_MERGED_VERTICES unless one alone has more.
            let mut start = 0;
            while start < members.len() {
                let (mut end, mut vertices) = (start, 0);
                while end < members.len() {
                    let joint = members[end].joint;
                    let block = members[end..]
                        .iter()
                        .position(|m| m.joint != joint)
                        .map_or(members.len(), |offset| end + offset);
                    let more: usize = members[end..block]
                        .iter()
                        .map(|m| self.drawable(m.pending.source).mesh.positions.len())
                        .sum();
                    if end > start && vertices + more > MAX_MERGED_VERTICES {
                        break;
                    }
                    vertices += more;
                    end = block;
                }
                self.merge_joints(&key, &members[start..end], material.clone());
                start = end;
            }
        }
    }

    /// Merge `members`, whole fixed joints in their order, into one part of `material`
    /// with a segment per joint; each drawable is released once merged.
    fn merge_joints(&mut self, key: &GroupKey, members: &[Fixed], material: Arc<Material>) {
        // Sized up front: growing by doubling would leave the heap at its peak.
        let mut data = MeshData::default();
        let meshes = members
            .iter()
            .map(|m| &self.drawable(m.pending.source).mesh);
        data.vertices
            .reserve_exact(meshes.clone().map(|mesh| mesh.positions.len()).sum());
        data.indices.reserve_exact(
            meshes
                .map(|mesh| mesh.indices.as_ref().map_or(mesh.positions.len(), Vec::len))
                .sum(),
        );
        let mut segments: Vec<Segment> = Vec::new();
        for (number, member) in members.iter().enumerate() {
            let drawable = self.drawable(member.pending.source);
            let paint = key
                .painted
                .then(|| hex_to_linear(drawable.material.color.0));
            let (vertex, index) = (data.vertices.len() as u32, data.indices.len() as u32);
            data.append(
                &drawable.mesh,
                Some(&member.pending.transform.as_mat4()),
                paint,
            );
            // Each joint keeps vertices of its own, which its shadow poses alone.
            data.reuse_vertices_from(vertex as usize, index as usize);
            // The first stays until its part is made from it.
            if number > 0 {
                self.release(member.pending.source);
            }
            let (vertices, indices) = (data.vertices.len() as u32, data.indices.len() as u32);
            match segments.last_mut() {
                Some(segment) if segment.node == member.joint => {
                    segment.vertices.end = vertices;
                    segment.indices.end = indices;
                }
                _ => segments.push(Segment {
                    node: member.joint,
                    indices: index..indices,
                    vertices: vertex..vertices,
                    bounds: Sphere::default(),
                }),
            }
        }
        for segment in &mut segments {
            let range = segment.vertices.start as usize..segment.vertices.end as usize;
            segment.bounds =
                Sphere::from_points(data.vertices[range].iter().map(|v| Vec3::from(v.position)));
        }
        self.model.meshes.push(data.finish());
        let mesh = PartMesh::Owned(self.model.meshes.len() - 1);
        let mut part = self.part(0, &members[0].pending, mesh, material);
        self.release(members[0].pending.source);
        part.local = Mat4::IDENTITY;
        part.segments = Some(segments);
        self.model.parts.push(part);
    }

    fn finish(mut self) -> PreparedModel {
        self.merge_across();
        let singles = std::mem::take(&mut self.single);
        for (node, pending) in &singles {
            let part = self.shared_part(*node, pending);
            self.model.parts.push(part);
        }
        let groups = std::mem::take(&mut self.groups.order);
        for (key, members) in groups {
            if members.len() == 1 {
                // A lone part keeps its shared mesh and exact material.
                let part = self.shared_part(key.node, &members[0]);
                self.model.parts.push(part);
                continue;
            }
            let source_material = self.drawable(members[0].source).material.clone();
            let (material, _) = self.draw_material(&source_material);
            // Sized up front: growing it part by part left up to twice the merged
            // vertices allocated, and old and new buffers side by side at each
            // growth, at the heap's peak (a round's combined covers, about 20 MB).
            let meshes = members
                .iter()
                .map(|pending| &self.drawable(pending.source).mesh);
            let vertices = meshes.clone().map(|mesh| mesh.positions.len()).sum();
            let indices = meshes
                .map(|mesh| mesh.indices.as_ref().map_or(mesh.positions.len(), Vec::len))
                .sum();
            let mut data = MeshData {
                vertices: Vec::with_capacity(vertices),
                indices: Vec::with_capacity(indices),
                ..MeshData::default()
            };
            for (number, pending) in members.iter().enumerate() {
                let drawable = self.drawable(pending.source);
                let paint = key
                    .painted
                    .then(|| hex_to_linear(drawable.material.color.0));
                data.append(&drawable.mesh, Some(&pending.transform.as_mat4()), paint);
                // The first stays until its part is made from it.
                if number > 0 {
                    self.release(pending.source);
                }
            }
            data.reuse_vertices();
            self.model.meshes.push(data.finish());
            let first = &members[0];
            let mut part = self.part(
                key.node,
                first,
                PartMesh::Owned(self.model.meshes.len() - 1),
                material,
            );
            self.release(first.source);
            part.local = Mat4::IDENTITY;
            self.model.parts.push(part);
        }
        self.model
    }
}

/// Prepare a movable model. The root's own transform is ignored: an instance's
/// world matrix places the root, like setting the Three group's position.
pub fn prepare_model(root: &Node, interner: &mut MaterialInterner) -> PreparedModel {
    prepare_joints(root, interner, false)
}

/// Prepare a model whose named children of the root are fixed: they only ever show
/// or hide, never move (the round's static covers, a joint each). Their plain opaque
/// parts merge across the joints per material into parts with a [`Segment`] per
/// joint (up to `MAX_MERGED_VERTICES` a part), drawn in runs of the joints that
/// show, so a few dozen covers cost a few draws per material instead of one per cover
/// and material. Named joints below them (a tree's crown and boughs) still move as in
/// any model.
pub fn prepare_combined(root: &Node, interner: &mut MaterialInterner) -> PreparedModel {
    prepare_joints(root, interner, true)
}

/// [`prepare_combined`] of a tree it takes: each drawable goes once merged (or once its
/// part holds its mesh), so the tree and its merged copies are never all in the Wasm
/// heap at once.
pub fn prepare_combined_owned(mut root: Node, interner: &mut MaterialInterner) -> PreparedModel {
    let mut builder = joints_builder(&root, interner);
    if let Some(drawable) = root.drawable.take() {
        builder.add(0, Cow::Owned(drawable), DMat4::IDENTITY);
    }
    fn visit(builder: &mut Builder<'_, '_>, node: &mut Node, joint: usize, relative: DMat4) {
        for child in &mut node.children {
            let Some((joint, relative)) = builder.enter(child, joint, relative, true) else {
                continue;
            };
            if let Some(drawable) = child.drawable.take() {
                builder.add(joint, Cow::Owned(drawable), relative);
            }
            visit(builder, child, joint, relative);
        }
    }
    visit(&mut builder, &mut root, 0, DMat4::IDENTITY);
    drop(root);
    builder.finish()
}

/// A builder of a model of joints, its root joint added.
fn joints_builder<'a, 'b>(root: &Node, interner: &'b mut MaterialInterner) -> Builder<'a, 'b> {
    let mut builder = Builder::new(interner, 0.0);
    builder.fixed.push(None);
    builder.model.nodes.push(ModelNode {
        name: root.name.clone(),
        parent: None,
        rest: Mat4::IDENTITY,
        visible: root.visible,
    });
    builder
}

impl Builder<'_, '_> {
    /// Enter `child` of a node in joint `joint`, `relative` to it: its joint and its
    /// transform relative to that, or `None` to leave it out (a hidden unnamed node). A
    /// named child is a joint of its own, fixed when `fixed` and the root's own child.
    fn enter(
        &mut self,
        child: &Node,
        joint: usize,
        relative: DMat4,
        fixed: bool,
    ) -> Option<(usize, DMat4)> {
        let local = relative * child.local_matrix();
        if child.name.is_empty() {
            return child.visible.then_some((joint, local));
        }
        self.model.nodes.push(ModelNode {
            name: child.name.clone(),
            parent: Some(joint),
            rest: local.as_mat4(),
            visible: child.visible,
        });
        // Only the root's own named children are fixed.
        let rest = (fixed && joint == 0).then_some(local);
        self.fixed.push(rest);
        Some((self.model.nodes.len() - 1, DMat4::IDENTITY))
    }
}

fn prepare_joints(root: &Node, interner: &mut MaterialInterner, fixed: bool) -> PreparedModel {
    let mut builder = joints_builder(root, interner);
    if let Some(drawable) = &root.drawable {
        builder.add(0, Cow::Borrowed(drawable), DMat4::IDENTITY);
    }
    fn visit<'a>(
        builder: &mut Builder<'a, '_>,
        node: &'a Node,
        joint: usize,
        relative: DMat4,
        fixed: bool,
    ) {
        for child in &node.children {
            let Some((joint, relative)) = builder.enter(child, joint, relative, fixed) else {
                continue;
            };
            if let Some(drawable) = &child.drawable {
                builder.add(joint, Cow::Borrowed(drawable), relative);
            }
            visit(builder, child, joint, relative, fixed);
        }
    }
    visit(&mut builder, root, 0, DMat4::IDENTITY, fixed);
    builder.finish()
}

/// One part of a model merged by its caller straight into the upload layout: a
/// material and the vertices it draws, already where the model's root has them.
pub struct MergedPart {
    pub material: Arc<Material>,
    pub data: MeshData,
    pub cast_shadow: bool,
}

/// A one-joint model of parts merged by the caller ([`MergedPart`]), each the
/// model's own mesh: it skips building a scene graph, batching it and converting
/// it again, each a full copy of the vertices.
pub fn prepare_merged(parts: Vec<MergedPart>, interner: &mut MaterialInterner) -> PreparedModel {
    let mut model = PreparedModel::default();
    model.nodes.push(ModelNode {
        name: String::new(),
        parent: None,
        rest: Mat4::IDENTITY,
        visible: true,
    });
    for MergedPart {
        material,
        data,
        cast_shadow,
    } in parts
    {
        if data.vertices.is_empty() {
            continue;
        }
        model.meshes.push(data.finish());
        model.parts.push(PreparedPart {
            node: 0,
            local: Mat4::IDENTITY,
            mesh: PartMesh::Owned(model.meshes.len() - 1),
            material: interner.intern(&material),
            cast_shadow,
            receive_shadow: true,
            render_order: 0,
            frustum_culled: true,
            instances: None,
            segments: None,
            cull: None,
        });
    }
    model
}

/// Static scenery's merge cell edge in metres.
const SCENERY_CELL_SIZE: f32 = 60.0;
/// A scenery mesh repeated at least this often draws instanced instead of merged.
const SCENERY_INSTANCE_THRESHOLD: usize = 24;

/// Prepare static scenery in world space (the root transform applies). The result
/// has a single root joint drawn at identity.
pub fn prepare_scenery(root: &Node, interner: &mut MaterialInterner) -> PreparedModel {
    let mut all = Vec::new();
    collect_visible(root, DMat4::IDENTITY, &mut all);
    let all = all
        .into_iter()
        .map(|(drawable, world)| (Cow::Borrowed(drawable), world))
        .collect();
    prepare_drawables(root.name.clone(), all, interner)
}

/// [`prepare_scenery`] of a tree it takes: each drawable goes once merged (or once its
/// part holds its mesh), so a theme's source meshes and their batches are never all in
/// the Wasm heap at once (a Neighborhood's are 33 and 39 MB).
pub fn prepare_scenery_owned(mut root: Node, interner: &mut MaterialInterner) -> PreparedModel {
    let mut all = Vec::new();
    take_visible(&mut root, DMat4::IDENTITY, &mut all);
    let name = std::mem::take(&mut root.name);
    drop(root);
    let all = all
        .into_iter()
        .map(|(drawable, world)| (Cow::Owned(drawable), world))
        .collect();
    prepare_drawables(name, all, interner)
}

/// Static scenery of the drawables of a tree named `name`, each with its world
/// transform.
fn prepare_drawables(
    name: String,
    all: Vec<(Cow<'_, Drawable>, DMat4)>,
    interner: &mut MaterialInterner,
) -> PreparedModel {
    // Count repeated (mesh, material, flags) so crowds of identical props become
    // one instanced draw instead of copied vertices.
    let repeat_key = |d: &Drawable| {
        (
            Arc::as_ptr(&d.mesh) as usize,
            Arc::as_ptr(&d.material) as usize,
            d.cast_shadow,
            d.receive_shadow,
            d.render_order,
        )
    };
    let mut counts: HashMap<_, usize> = HashMap::new();
    for (drawable, _) in &all {
        if drawable.instances.is_none() {
            *counts.entry(repeat_key(drawable)).or_default() += 1;
        }
    }
    let mut builder = Builder::new(interner, SCENERY_CELL_SIZE);
    builder.model.nodes.push(ModelNode {
        name,
        parent: None,
        rest: Mat4::IDENTITY,
        visible: true,
    });
    let mut repeated: Groups<(usize, usize, bool, bool, i32), Pending> = Groups::new();
    for (drawable, world) in all {
        let key = repeat_key(&drawable);
        if drawable.instances.is_none() && counts[&key] >= SCENERY_INSTANCE_THRESHOLD {
            let source = builder.sources.len();
            builder.sources.push(Some(drawable));
            repeated.push(
                key,
                Pending {
                    source,
                    transform: world,
                },
            );
        } else {
            builder.add(0, drawable, world);
        }
    }
    for (_, members) in repeated.order {
        let mut part = builder.shared_part(0, &members[0]);
        for member in &members[1..] {
            builder.release(member.source);
        }
        part.local = Mat4::IDENTITY;
        part.instances = Some(
            members
                .iter()
                .map(|pending| InstanceData {
                    matrix: pending.transform.as_mat4(),
                    color: [1.0; 3],
                    data: None,
                })
                .collect(),
        );
        builder.model.parts.push(part);
    }
    builder.finish()
}

/// The ground extent (m) of a [`CullTree`]'s leaves: [`cut_scenery`] ends a leaf where
/// its triangles' centroids would spread further across either axis, once it holds
/// [`CULL_LEAF_TRIANGLES`]. Smaller leaves leave out more of what no view shows but
/// make more boxes to test each frame. Over the Neighborhood's six measured views
/// (zoom 34, and 52 at the street), a model of the batches with 256-triangle leaves drew
/// 557k scenery triangles with 10 m leaves, 580k with 15 m and 594k with 20 m, for
/// about 620, 570 and 525 boxes tested a frame.
pub const CULL_LEAF_EXTENT: f32 = 15.0;

/// The fewest triangles a [`CullTree`] leaf holds before its extent ends it: a box test
/// costs more than drawing a few hundred triangles, and a part merged from small pieces
/// in no order by place (a street's kerbs, props and trunks) otherwise splits into
/// leaves of a dozen. Over the same six views, leaves of at least 1, 256 and 512
/// triangles tested about 1,600, 570 and 415 boxes a frame and drew 501k, 580k and 620k
/// scenery triangles in all; the page's render CPU still rose measurably at 256.
pub const CULL_LEAF_TRIANGLES: usize = 512;

/// A static scenery part's triangles, in their mesh's order, as a tree of contiguous
/// index ranges with bounds, so a view draws only the ranges it sees, in runs
/// ([`CullTree::runs`]). The core merges whole groups into map-wide meshes (a ground
/// plane, a street's paving), and [`prepare_scenery`] merges by the 60 m cell of each
/// drawable's centre, so without it a map-wide part draws in every view wherever the
/// camera is.
///
/// The triangles keep their order: a run draws them as the whole mesh did, less those
/// outside the view, so depth ties (a crest's two faces, overlapping pieces) still
/// resolve in the mesh's order. (Sorting them into cells by place instead changed a few
/// hundred pixels at distant crests and overlaps in a first-person view.) Leaves are the stretches of the mesh whose
/// centroids stay within [`CULL_LEAF_EXTENT`] (or that are still short of
/// [`CULL_LEAF_TRIANGLES`]); above them the tree halves the leaves by count, so a node
/// is a contiguous range too.
///
/// An instanced part's tree holds ranges of its instances instead, whose records the
/// renderer keeps in the same order among its static records: put in Z order by place
/// ([`cut_scenery`]), a map-wide scatter (the Village's ten thousand meadow tufts)
/// draws only the stretches of it a view sees instead of every instance in every view.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct CullTree {
    /// Depth first, each node before its two children.
    pub nodes: Vec<CullNode>,
    /// The part's index count: where the last range ends (its instance count for an
    /// instanced part).
    pub indices: u32,
    /// The indices a unit of its ranges draws: 1 for a part's own indices, the mesh's
    /// index count for an instanced part's instances.
    pub unit_indices: u32,
}

/// A [`CullTree`] node: indices `first` up to the next range's (the node at `skip`, or
/// the mesh's end), and the box (centre, half extents) of their vertices where the part
/// places them (its `local` applied).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct CullNode {
    pub center: Vec3,
    pub half: Vec3,
    pub first: u32,
    /// The node after its subtree: the next node for a leaf.
    pub skip: u32,
}

impl CullTree {
    /// The runs of indices a view draws, in mesh order, each passed to `emit` as
    /// (first, count): every range `coverage` does not put outside, joined across
    /// ranges it does put outside of at most `bridge` indices in all (they draw no
    /// pixel, so drawing them saves a draw and changes nothing). A node wholly inside
    /// is drawn whole without testing its subtree.
    pub fn runs(
        &self,
        bridge: u32,
        mut coverage: impl FnMut(&CullNode) -> Coverage,
        mut emit: impl FnMut(u32, u32),
    ) {
        // The open run: its first index, its end, and the end of the ranges outside
        // the view since then that it may bridge.
        let mut run: Option<(u32, u32, u32)> = None;
        let mut index = 0;
        while let Some(node) = self.nodes.get(index) {
            let skip = node.skip as usize;
            let end = self.nodes.get(skip).map_or(self.indices, |next| next.first);
            let leaf = skip == index + 1;
            match coverage(node) {
                Coverage::Crossing if !leaf => {
                    index += 1;
                    continue;
                }
                Coverage::Outside => match &mut run {
                    Some((_, drawn, through)) if end - *drawn <= bridge => *through = end,
                    _ => {
                        if let Some((first, drawn, _)) = run.take() {
                            emit(first, drawn - first);
                        }
                    }
                },
                _ => match &mut run {
                    Some((_, drawn, through)) if *through == node.first => {
                        *drawn = end;
                        *through = end;
                    }
                    _ => {
                        if let Some((first, drawn, _)) = run.take() {
                            emit(first, drawn - first);
                        }
                        run = Some((node.first, end, end));
                    }
                },
            }
            index = skip;
        }
        if let Some((first, drawn, _)) = run {
            emit(first, drawn - first);
        }
    }
}

/// Give static scenery's parts their [`CullTree`]: those drawn opaque (blended parts
/// sort whole by depth) and frustum culled whose triangles, or instances, spread over
/// more than one leaf. `reach` says how far a material's vertex hooks move a vertex
/// from where its mesh puts it, per metre between the vertex and its instance's origin,
/// or `None` when that is unknown: a merged part is cut only when nothing moves (the
/// bounds are measured on the mesh), an instanced part's boxes grow by the reach. An
/// instanced part's instances are put in Z order by place, so a leaf is a contiguous
/// range of them; meshes, the other parts and the shadow merge stay as they were.
pub fn cut_scenery(model: &mut PreparedModel, reach: impl Fn(&Material) -> Option<f32>) {
    for part in &mut model.parts {
        if part.segments.is_some()
            || !part.frustum_culled
            || part.material.transparent
            || part.material.blending != sloppy_core::scene::Blending::Normal
        {
            continue;
        }
        let Some(reach) = reach(&part.material) else {
            continue;
        };
        let local = part.local;
        if let Some(instances) = &mut part.instances {
            let (mesh_box, indices) = match &part.mesh {
                PartMesh::Owned(index) => {
                    let data = &model.meshes[*index];
                    let points = data.vertices.iter().map(|v| Vec3::from(v.position));
                    (points_box(points), data.indices.len())
                }
                PartMesh::Shared(mesh) => {
                    let points = mesh.positions.iter().map(|p| Vec3::from(*p));
                    let count = mesh.indices.as_ref().map_or(mesh.positions.len(), Vec::len);
                    (points_box(points), count)
                }
            };
            part.cull = cut_instances(instances, local, mesh_box, reach, indices);
            continue;
        }
        if reach != 0.0 {
            continue;
        }
        part.cull = match &part.mesh {
            PartMesh::Owned(index) => {
                let data = &model.meshes[*index];
                mesh_cull_tree(data.indices.len(), |i| {
                    let vertex = data.indices[i] as usize;
                    local.transform_point3(Vec3::from(data.vertices[vertex].position))
                })
            }
            PartMesh::Shared(mesh) => {
                let count = mesh.indices.as_ref().map_or(mesh.positions.len(), Vec::len);
                mesh_cull_tree(count, |i| {
                    let vertex = mesh
                        .indices
                        .as_ref()
                        .map_or(i, |indices| indices[i] as usize);
                    local.transform_point3(Vec3::from(mesh.positions[vertex]))
                })
            }
        };
    }
}

/// The corners (min, max) of the box round `points`; zero for none.
fn points_box(points: impl Iterator<Item = Vec3>) -> (Vec3, Vec3) {
    points
        .fold(None, |bounds: Option<(Vec3, Vec3)>, point| {
            Some(bounds.map_or((point, point), |(low, high)| {
                (low.min(point), high.max(point))
            }))
        })
        .unwrap_or_default()
}

/// The [`CullTree`] of an instanced part, after putting its `instances` in Z order by
/// where `local` places them (a stable sort: the instances of a cell keep their order).
/// An instance's box is its mesh's (`mesh_box`, mesh space) where it stands, grown by
/// `reach` times the farthest the box reaches from the instance's origin; `indices` is
/// the mesh's index count. `None` when the instances make one leaf.
fn cut_instances(
    instances: &mut [InstanceData],
    local: Mat4,
    mesh_box: (Vec3, Vec3),
    reach: f32,
    indices: usize,
) -> Option<CullTree> {
    if indices == 0 {
        return None;
    }
    let placed = |instance: &InstanceData| local * instance.matrix;
    instances.sort_by_key(|instance| {
        let at = placed(instance).w_axis;
        z_order(f64::from(at.x), f64::from(at.z))
    });
    let center = (mesh_box.0 + mesh_box.1) * 0.5;
    let half = (mesh_box.1 - mesh_box.0) * 0.5;
    // Leaves hold at least as many triangles as a merged part's.
    let fewest = (3 * CULL_LEAF_TRIANGLES).div_ceil(indices);
    let mut tree = cull_tree(instances.len(), 1, fewest, |i| {
        let world = placed(&instances[i]);
        let at = world.transform_point3(center);
        let linear = Mat3::from_mat4(world);
        let extent = Mat3::from_cols(
            linear.x_axis.abs(),
            linear.y_axis.abs(),
            linear.z_axis.abs(),
        ) * half;
        let origin = world.w_axis.truncate();
        let grown = extent + Vec3::splat(reach * ((at - origin).length() + extent.length()));
        (at, at - grown, at + grown)
    })?;
    tree.unit_indices = indices as u32;
    Some(tree)
}

/// The [`CullTree`] of a mesh of `indices` indices, `corner(i)` placing index `i`'s
/// vertex; `None` when its triangles make one leaf.
fn mesh_cull_tree(indices: usize, corner: impl Fn(usize) -> Vec3) -> Option<CullTree> {
    cull_tree(indices / 3, 3, CULL_LEAF_TRIANGLES, |triangle| {
        let points = [0, 1, 2].map(|k| corner(3 * triangle + k));
        let centroid = (points[0] + points[1] + points[2]) / 3.0;
        let min = points[0].min(points[1]).min(points[2]);
        let max = points[0].max(points[1]).max(points[2]);
        (centroid, min, max)
    })
}

/// The [`CullTree`] of `count` items of `unit` indices each, `item(i)` giving item
/// `i`'s centroid and its box (min, max); `None` when they make one leaf. A leaf ends
/// where its items' centroids would spread further than [`CULL_LEAF_EXTENT`] across
/// either axis, once it holds `fewest` items.
fn cull_tree(
    count: usize,
    unit: u32,
    fewest: usize,
    item: impl Fn(usize) -> (Vec3, Vec3, Vec3),
) -> Option<CullTree> {
    // Leaves: (first index, min, max), each the longest stretch of the items whose
    // centroids stay within the extent on the ground once it holds enough of them,
    // and the spread of the open one's centroids.
    let mut leaves: Vec<(u32, Vec3, Vec3)> = Vec::new();
    let mut spread = (Vec3::ZERO, Vec3::ZERO);
    for index in 0..count {
        let (centroid, min, max) = item(index);
        let (low, high) = (spread.0.min(centroid), spread.1.max(centroid));
        let width = high - low;
        match leaves.last_mut() {
            Some((first, leaf_min, leaf_max))
                if width.x.max(width.z) <= CULL_LEAF_EXTENT
                    || index - ((*first / unit) as usize) < fewest =>
            {
                *leaf_min = leaf_min.min(min);
                *leaf_max = leaf_max.max(max);
                spread = (low, high);
            }
            _ => {
                leaves.push((unit * index as u32, min, max));
                spread = (centroid, centroid);
            }
        }
    }
    if leaves.len() < 2 {
        return None;
    }
    fn build(leaves: &[(u32, Vec3, Vec3)], nodes: &mut Vec<CullNode>) {
        let at = nodes.len();
        let (min, max) = leaves
            .iter()
            .fold((leaves[0].1, leaves[0].2), |(min, max), leaf| {
                (min.min(leaf.1), max.max(leaf.2))
            });
        nodes.push(CullNode {
            center: (min + max) * 0.5,
            half: (max - min) * 0.5,
            first: leaves[0].0,
            skip: 0,
        });
        if leaves.len() > 1 {
            let half = leaves.len() / 2;
            build(&leaves[..half], nodes);
            build(&leaves[half..], nodes);
        }
        nodes[at].skip = nodes.len() as u32;
    }
    let mut nodes = Vec::with_capacity(2 * leaves.len() - 1);
    build(&leaves, &mut nodes);
    Some(CullTree {
        nodes,
        indices: unit * count as u32,
        unit_indices: 1,
    })
}

fn collect_visible<'a>(node: &'a Node, parent: DMat4, out: &mut Vec<(&'a Drawable, DMat4)>) {
    if !node.visible {
        return;
    }
    let world = parent * node.local_matrix();
    if let Some(drawable) = &node.drawable {
        out.push((drawable, world));
    }
    for child in &node.children {
        collect_visible(child, world, out);
    }
}

/// [`collect_visible`], taking the drawables out of the tree.
fn take_visible(node: &mut Node, parent: DMat4, out: &mut Vec<(Drawable, DMat4)>) {
    if !node.visible {
        return;
    }
    let world = parent * node.local_matrix();
    if let Some(drawable) = node.drawable.take() {
        out.push((drawable, world));
    }
    for child in &mut node.children {
        take_visible(child, world, out);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use glam::{DQuat, DVec3};
    use sloppy_core::scene::{Color, Instance};

    #[test]
    fn corner_reuse_preserves_the_exact_triangle_stream_and_seams() {
        let corner = Vertex::default();
        let vertices = [
            corner,
            Vertex {
                position: [1., 0., 0.],
                ..corner
            },
            Vertex {
                position: [0., 1., 0.],
                ..corner
            },
            corner,
            Vertex {
                normal: [0., 1., 0.],
                ..corner
            },
            Vertex {
                uv: [0., 1.],
                ..corner
            },
            Vertex {
                color: [0., 0., 0., 1.],
                ..corner
            },
            Vertex {
                color: [-0., 0., 0., 0.],
                ..corner
            },
            corner,
        ]
        .repeat(12);
        let mut data = MeshData {
            indices: (0..vertices.len() as u32).collect(),
            vertices: vertices.clone(),
            ..Default::default()
        };
        data.reuse_vertices();
        assert!(data.vertices.len() < vertices.len());
        assert_eq!(data.indices.len(), vertices.len());
        for (&i, original) in data.indices.iter().zip(&vertices) {
            assert_eq!(
                bytemuck::bytes_of(&data.vertices[i as usize]),
                bytemuck::bytes_of(original)
            );
        }
    }

    #[test]
    fn a_joints_vertices_are_reused_apart_from_the_joints_before_it() {
        let triangle = [0.0, 1.0, 2.0].map(|x| Vertex {
            position: [x, x * x, 0.0],
            ..Default::default()
        });
        let mut data = MeshData::default();
        for joint in 0..2 {
            let (first, first_index) = (data.vertices.len(), data.indices.len());
            data.vertices.extend(triangle.repeat(20));
            data.indices.extend(first as u32..first as u32 + 60);
            data.reuse_vertices_from(first, first_index);
            assert_eq!(first, joint * 3);
        }
        assert_eq!(data.vertices, triangle.repeat(2));
        assert_eq!(data.indices[..60], [0, 1, 2].repeat(20));
        assert_eq!(data.indices[60..], [3, 4, 5].repeat(20));
    }

    #[test]
    fn equal_vertex_and_index_counts_do_not_imply_sequential_indices() {
        let mut data = MeshData {
            vertices: vec![Vertex::default(); 96],
            indices: (0..96).rev().collect(),
            ..Default::default()
        };
        let original = data.clone();
        data.reuse_vertices();
        assert_eq!(data, original);
    }

    fn quad() -> Arc<Mesh> {
        Arc::new(Mesh {
            positions: vec![
                [0.0, 0.0, 0.0],
                [1.0, 0.0, 0.0],
                [1.0, 1.0, 0.0],
                [0.0, 1.0, 0.0],
            ],
            normals: vec![[0.0, 0.0, 1.0]; 4],
            uvs: vec![[0.0, 0.0], [1.0, 0.0], [1.0, 1.0], [0.0, 1.0]],
            indices: Some(vec![0, 1, 2, 0, 2, 3]),
            ..Mesh::default()
        })
    }

    fn part(mesh: &Arc<Mesh>, material: &Arc<Material>, x: f64) -> Node {
        let mut node = Node::mesh(mesh.clone(), material.clone());
        node.position = DVec3::new(x, 0.0, 0.0);
        node
    }

    fn tank() -> (Node, Arc<Mesh>) {
        let mesh = quad();
        let green = Arc::new(Material::standard(0x3a5f3a, 0.05, 0.65));
        let grey = Arc::new(Material::standard(0x777777, 0.05, 0.65));
        let glass = Arc::new(Material {
            transparent: true,
            opacity: 0.5,
            ..Material::default()
        });
        let mut root = Node::group("tank");
        let mut hull = Node::group("");
        hull.children = vec![
            part(&mesh, &green, 0.0),
            part(&mesh, &grey, 2.0),
            part(&mesh, &glass, 4.0),
        ];
        let mut turret = Node::group("turret");
        turret.position = DVec3::new(0.0, 1.5, 0.0);
        turret.rotation = DQuat::from_rotation_y(0.5);
        let mut barrel = Node::group("barrel");
        barrel.position = DVec3::new(0.0, 0.2, 1.0);
        barrel.children = vec![part(&mesh, &grey, 0.0), part(&mesh, &grey, 0.5)];
        turret.children = vec![part(&mesh, &green, 0.0), barrel];
        root.children = vec![hull, turret];
        (root, mesh)
    }

    #[test]
    fn joints_merge_rigid_parts_and_paint_them() {
        let (root, _) = tank();
        let mut interner = MaterialInterner::default();
        let model = prepare_model(&root, &mut interner);
        let names: Vec<_> = model.nodes.iter().map(|n| n.name.as_str()).collect();
        assert_eq!(names, ["tank", "turret", "barrel"]);
        assert_eq!(model.nodes[2].parent, Some(1));
        // Root: green + grey merge into one painted draw; glass stays alone.
        let root_parts: Vec<_> = model.parts.iter().filter(|p| p.node == 0).collect();
        assert_eq!(root_parts.len(), 2);
        let merged = root_parts
            .iter()
            .find(|p| matches!(p.mesh, PartMesh::Owned(_)))
            .unwrap();
        assert!(merged.material.vertex_colors);
        assert_eq!(merged.material.color, Color(0xffffff));
        let PartMesh::Owned(index) = merged.mesh else {
            unreachable!()
        };
        let data = &model.meshes[index];
        assert_eq!(data.vertices.len(), 8);
        assert_eq!(data.indices.len(), 12);
        assert_eq!(data.vertices[4].position, [2.0, 0.0, 0.0]);
        assert_ne!(data.vertices[0].color, data.vertices[4].color);
        // The turret's single part keeps the shared mesh and its exact material.
        let turret = model.parts.iter().find(|p| p.node == 1).unwrap();
        assert!(matches!(turret.mesh, PartMesh::Shared(_)));
        assert!(!turret.material.vertex_colors);
        // The barrel's two grey parts merge.
        assert_eq!(model.parts.iter().filter(|p| p.node == 2).count(), 1);
    }

    /// Four covers, a joint each: a painted block and a slab of two greys apiece, one
    /// with a glass pane, one with a moving flag joint, and two sharing a crate mesh.
    fn yard() -> (Node, Arc<Mesh>) {
        let mesh = quad();
        let crate_mesh = quad();
        let red = Arc::new(Material::standard(0x993322, 0.0, 0.8));
        let blue = Arc::new(Material::standard(0x223399, 0.0, 0.8));
        let wood = Arc::new(Material {
            map: Some(sloppy_core::scene::TextureRef::file("wood.webp")),
            ..Material::standard(0xffffff, 0.0, 0.9)
        });
        let glass = Arc::new(Material {
            transparent: true,
            opacity: 0.4,
            ..Material::default()
        });
        let mut root = Node::group("static-covers");
        for (i, x) in [0.0, 40.0, -30.0, 70.0].into_iter().enumerate() {
            let mut joint = Node::group(format!("cover:{i}"));
            let mut cover = Node::group("");
            cover.position = DVec3::new(x, 0.0, 5.0);
            cover.children = vec![
                part(&mesh, if i % 2 == 0 { &red } else { &blue }, 0.0),
                part(&mesh, &blue, 1.0),
                part(&crate_mesh, &wood, 2.0),
            ];
            if i == 1 {
                cover.children.push(part(&mesh, &glass, 3.0));
            }
            if i == 2 {
                let mut flag = Node::group("flag");
                flag.children = vec![part(&mesh, &red, 0.0)];
                cover.children.push(flag);
            }
            joint.children.push(cover);
            root.children.push(joint);
        }
        (root, crate_mesh)
    }

    #[test]
    fn combined_models_merge_fixed_joints_into_segments() {
        let (root, crate_mesh) = yard();
        let mut interner = MaterialInterner::default();
        let model = prepare_combined(&root, &mut interner);
        let names: Vec<_> = model.nodes.iter().map(|n| n.name.as_str()).collect();
        assert_eq!(
            names,
            [
                "static-covers",
                "cover:0",
                "cover:1",
                "cover:2",
                "flag",
                "cover:3"
            ]
        );
        // The painted blocks and slabs of every cover: one part, a segment per joint
        // in ground order, each its own contiguous share of the mesh.
        let merged: Vec<_> = model
            .parts
            .iter()
            .filter(|p| p.segments.is_some())
            .collect();
        assert_eq!(merged.len(), 1);
        let painted = merged[0];
        assert_eq!(painted.node, 0);
        assert!(painted.material.vertex_colors);
        let segments = painted.segments.as_ref().unwrap();
        let joints: Vec<_> = segments.iter().map(|s| s.node).collect();
        assert_eq!(joints, [3, 1, 2, 5], "west to east: x -30, 0, 40, 70");
        let PartMesh::Owned(index) = painted.mesh else {
            unreachable!()
        };
        let data = &model.meshes[index];
        assert_eq!(data.indices.len(), 4 * 12);
        let mut next = 0;
        for segment in segments {
            assert_eq!(segment.indices.start, next);
            assert_eq!(segment.indices.len(), 12);
            next = segment.indices.end;
            let vertices =
                &data.vertices[segment.vertices.start as usize..segment.vertices.end as usize];
            assert!(
                vertices
                    .iter()
                    .all(|v| segment.bounds.center.distance(Vec3::from(v.position))
                        <= segment.bounds.radius + 1e-4)
            );
        }
        // Baked in the model's space: cover:2 stands at x -30.
        assert_eq!(
            data.vertices[segments[0].vertices.start as usize].position,
            [-30.0, 0.0, 5.0]
        );
        // The textured crate is one shared mesh and material: still instanced per joint.
        let crates: Vec<_> = model
            .parts
            .iter()
            .filter(|p| matches!(&p.mesh, PartMesh::Shared(m) if Arc::ptr_eq(m, &crate_mesh)))
            .collect();
        assert_eq!(crates.len(), 4);
        assert!(crates.iter().all(|p| p.segments.is_none() && p.node != 0));
        // Glass stays on its joint; the flag keeps its own moving joint.
        assert!(
            model
                .parts
                .iter()
                .any(|p| p.material.transparent && p.node == 2)
        );
        assert!(
            model
                .parts
                .iter()
                .any(|p| p.node == 4 && p.segments.is_none())
        );
        // A plain model of the same tree keeps a part per joint.
        let plain = prepare_model(&root, &mut interner);
        assert!(plain.parts.iter().all(|p| p.segments.is_none()));
        assert_eq!(plain.parts.iter().filter(|p| p.node == 1).count(), 2);
    }

    #[test]
    fn a_large_mesh_alone_in_its_joint_stays_shared() {
        // Merged, it would be copied whole; small parts still merge across joints.
        let big = Arc::new(sloppy_core::geometry::sphere_geometry(1.0, 64, 48));
        assert!(big.positions.len() > MAX_LONE_MERGE_VERTICES);
        let small = quad();
        let paint = Arc::new(Material::standard(0x887766, 0.0, 0.9));
        let mut root = Node::group("static-covers");
        for i in 0..3 {
            let mut joint = Node::group(format!("cover:{i}"));
            joint.children = vec![
                part(&big, &paint, f64::from(i) * 10.0),
                part(&small, &paint, f64::from(i) * 10.0 + 2.0),
            ];
            root.children.push(joint);
        }
        let mut interner = MaterialInterner::default();
        let model = prepare_combined(&root, &mut interner);
        // Each joint has two members of the paint: merged within it, then across.
        assert_eq!(model.parts.len(), 1);
        let mut root = Node::group("static-covers");
        for i in 0..3 {
            let mut joint = Node::group(format!("cover:{i}"));
            joint.children = vec![part(&big, &paint, f64::from(i) * 10.0)];
            root.children.push(joint);
            let mut other = Node::group(format!("crate:{i}"));
            other.children = vec![part(&small, &paint, f64::from(i) * 10.0 + 2.0)];
            root.children.push(other);
        }
        let model = prepare_combined(&root, &mut interner);
        let shared: Vec<_> = model
            .parts
            .iter()
            .filter(|p| matches!(&p.mesh, PartMesh::Shared(m) if Arc::ptr_eq(m, &big)))
            .collect();
        assert_eq!(
            shared.len(),
            3,
            "the large lone meshes keep their shared mesh"
        );
        let merged: Vec<_> = model
            .parts
            .iter()
            .filter(|p| p.segments.is_some())
            .collect();
        assert_eq!(merged.len(), 1);
        assert_eq!(
            merged[0].segments.as_ref().unwrap().len(),
            3,
            "the small ones merge"
        );
    }

    #[test]
    fn a_large_merge_splits_between_joints() {
        // Two meshes: members of one mesh and material alone are drawn instanced.
        let big = Arc::new(sloppy_core::geometry::sphere_geometry(1.0, 64, 48));
        let other = Arc::new(sloppy_core::geometry::sphere_geometry(0.5, 64, 48));
        let paint = Arc::new(Material::standard(0x887766, 0.0, 0.9));
        let mut root = Node::group("static-covers");
        let joints = 30;
        for i in 0..joints {
            let mut joint = Node::group(format!("cover:{i}"));
            let x = f64::from(i) * 10.0;
            joint.children = vec![part(&big, &paint, x), part(&other, &paint, x + 2.0)];
            root.children.push(joint);
        }
        let mut interner = MaterialInterner::default();
        let model = prepare_combined(&root, &mut interner);
        let merged: Vec<_> = model
            .parts
            .iter()
            .filter(|p| p.segments.is_some())
            .collect();
        assert!(merged.len() > 1, "the merge splits");
        let mut nodes = Vec::new();
        let mut vertices = 0;
        for part in &merged {
            let PartMesh::Owned(index) = part.mesh else {
                panic!("a merged part owns its mesh");
            };
            let count = model.meshes[index].vertices.len();
            assert!(count <= MAX_MERGED_VERTICES);
            vertices += count;
            let segments = part.segments.as_ref().unwrap();
            assert_eq!(segments.last().unwrap().vertices.end as usize, count);
            // A part's joints, each once: a part holds a joint's meshes in one segment.
            let mut part_nodes: Vec<_> = segments.iter().map(|segment| segment.node).collect();
            part_nodes.sort_unstable();
            part_nodes.dedup();
            assert_eq!(
                part_nodes.len(),
                segments.len(),
                "a joint split within a part"
            );
            nodes.extend(part_nodes);
        }
        assert_eq!(vertices, joints as usize * 2 * big.positions.len());
        // Whole joints: every joint in exactly one part, never split between two.
        assert_eq!(nodes.len(), joints as usize, "a joint split between parts");
        nodes.sort_unstable();
        nodes.dedup();
        assert_eq!(nodes.len(), joints as usize);
    }

    #[test]
    fn joint_transforms_apply_overrides() {
        let (root, _) = tank();
        let mut interner = MaterialInterner::default();
        let model = prepare_model(&root, &mut interner);
        let mut joints = Vec::new();
        let place = Mat4::from_translation(Vec3::new(10.0, 0.0, 0.0));
        model.joint_transforms(place, &[], &mut joints);
        let barrel_origin = joints[2].transform_point3(Vec3::ZERO);
        let expected = Vec3::new(10.0 + 0.5f32.sin(), 1.7, 0.5f32.cos());
        assert!(barrel_origin.distance(expected) < 1e-5, "{barrel_origin:?}");
        let mut overrides = vec![None; model.nodes.len()];
        overrides[1] = Some(Mat4::from_translation(Vec3::new(0.0, 1.5, 0.0)));
        model.joint_transforms(place, &overrides, &mut joints);
        let barrel_origin = joints[2].transform_point3(Vec3::ZERO);
        assert!(barrel_origin.distance(Vec3::new(10.0, 1.7, 1.0)) < 1e-5);
    }

    #[test]
    fn vertex_alpha_and_instance_attributes_reach_the_upload() {
        use sloppy_core::geometry::{Attribute, VERTEX_ALPHA};
        let mut faded = (*quad()).clone();
        faded.colors = vec![[0.5; 3]; 4];
        faded.set_attribute(Attribute::vertex(VERTEX_ALPHA, 1, vec![1.0, 0.5, 0.0, 1.0]));
        faded.set_attribute(Attribute::instance(
            "origin",
            3,
            vec![1.0, 2.0, 3.0, 4.0, 5.0, 6.0],
        ));
        faded.set_attribute(Attribute::instance("phase", 1, vec![0.25, 0.75]));
        let vertices = shared_vertices(&faded, 0..4);
        assert_eq!(vertices[1].color, [0.5, 0.5, 0.5, 0.5]);
        assert_eq!(
            instance_attribute_data(&faded, 1),
            Some([4.0, 5.0, 6.0, 0.75])
        );
        assert_eq!(instance_attribute_data(&quad(), 0), None);
        assert_eq!(shared_vertices(&quad(), 0..1)[0].color, [1.0; 4]);
    }

    #[test]
    fn shared_vertices_stream_the_whole_upload_in_pieces() {
        use sloppy_core::geometry::{Attribute, VERTEX_ALPHA, sphere_geometry};
        let mut mesh = sphere_geometry(1.0, 12, 8);
        let count = mesh.positions.len();
        mesh.colors = (0..count)
            .map(|i| [i as f32 / count as f32, 0.5, 0.25])
            .collect();
        let alpha = (0..count).map(|i| (i % 3) as f32 / 2.0).collect();
        mesh.set_attribute(Attribute::vertex(VERTEX_ALPHA, 1, alpha));
        let whole = shared_vertices(&mesh, 0..count);
        let mut vertices = Vec::new();
        for start in (0..count).step_by(17) {
            vertices.extend(shared_vertices(&mesh, start..(start + 17).min(count)));
        }
        assert_eq!(vertices, whole);
    }

    #[test]
    fn scenery_merges_by_cell_and_instances_repeats() {
        let mesh = quad();
        let other = quad();
        let stone = Arc::new(Material::standard(0x888888, 0.0, 0.9));
        let moss = Arc::new(Material::standard(0x335533, 0.0, 0.9));
        let mut root = Node::group("yard");
        for i in 0..30 {
            // Thirty identical crates become one instanced part.
            root.children.push(part(&mesh, &stone, i as f64 * 3.0));
        }
        for x in [0.0, 5.0, 100.0] {
            root.children.push(part(&other, &moss, x));
        }
        let mut hidden = part(&other, &moss, 7.0);
        hidden.visible = false;
        root.children.push(hidden);
        let mut grass = Node::mesh(other.clone(), moss.clone());
        grass.drawable.as_mut().unwrap().instances = Some(vec![
            Instance {
                matrix: DMat4::from_translation(DVec3::new(1.0, 0.0, 1.0)),
                color: Some([0.5, 1.0, 0.5]),
            };
            3
        ]);
        root.children.push(grass);
        let mut interner = MaterialInterner::default();
        let scenery = prepare_scenery(&root, &mut interner);
        let instanced: Vec<_> = scenery
            .parts
            .iter()
            .filter(|p| p.instances.is_some())
            .collect();
        assert_eq!(instanced.len(), 2);
        assert!(
            instanced
                .iter()
                .any(|p| p.instances.as_ref().unwrap().len() == 30)
        );
        let merged: Vec<_> = scenery
            .parts
            .iter()
            .filter(|p| p.instances.is_none())
            .collect();
        // Moss at x 0 and 5 share a cell and merge; x 100 is another cell.
        assert_eq!(merged.len(), 2);
        let vertices: usize = scenery.meshes.iter().map(|m| m.vertices.len()).sum();
        assert_eq!(vertices, 8);
    }

    /// A yard of scenery parts: a 100 m indexed ground and a 40 m strip without indices
    /// (each one shared mesh), painted gratings 7 m apart merged into the model's own
    /// mesh, and three parts that keep no tree: a blended pane, a mesh small enough for
    /// one leaf, and a mesh on a material whose effect moves it.
    fn cut_yard() -> (Node, Arc<Material>) {
        use sloppy_core::geometry::{plane_geometry, plane_geometry_segments};
        let textured = |file: &'static str| {
            Arc::new(Material {
                map: Some(sloppy_core::scene::TextureRef::file(file)),
                ..Material::standard(0xffffff, 0.0, 0.9)
            })
        };
        let flat = |mesh: Mesh, material: &Arc<Material>, x: f64| {
            let mut node = Node::mesh(Arc::new(mesh), material.clone());
            node.position = DVec3::new(x, 0.0, 10.0);
            node.rotation = DQuat::from_rotation_x(-std::f64::consts::FRAC_PI_2);
            node
        };
        let swaying = Arc::new(Material {
            effect: sloppy_core::scene::Effect::Custom {
                name: "sway",
                params: Vec::new(),
            },
            ..Material::standard(0x446633, 0.0, 0.9)
        });
        let glass = Arc::new(Material {
            transparent: true,
            opacity: 0.5,
            ..Material::default()
        });
        let mut root = Node::group("yard");
        root.children = vec![
            flat(
                plane_geometry_segments(100.0, 100.0, 25, 25),
                &textured("grass.webp"),
                0.0,
            ),
            flat(
                plane_geometry_segments(40.0, 4.0, 200, 2).to_non_indexed(),
                &textured("sand.webp"),
                0.0,
            ),
            flat(plane_geometry(80.0, 80.0), &glass, 0.0),
            flat(plane_geometry(2.0, 2.0), &textured("mud.webp"), 300.0),
            flat(plane_geometry_segments(60.0, 60.0, 6, 6), &swaying, -300.0),
        ];
        let paint = Arc::new(Material::standard(0x887766, 0.0, 0.9));
        let piece = Arc::new(plane_geometry_segments(1.0, 1.0, 10, 10));
        for i in 0..8 {
            root.children
                .push(part(&piece, &paint, 2.0 + 7.0 * f64::from(i)));
        }
        (root, swaying)
    }

    /// Every vertex index of a part's mesh, in draw order, and where the part places it.
    fn placed_indices(part: &PreparedPart, meshes: &[MeshData]) -> Vec<(u32, Vec3)> {
        match &part.mesh {
            PartMesh::Owned(index) => {
                let data = &meshes[*index];
                data.indices
                    .iter()
                    .map(|&i| {
                        let at = Vec3::from(data.vertices[i as usize].position);
                        (i, part.local.transform_point3(at))
                    })
                    .collect()
            }
            PartMesh::Shared(mesh) => {
                let count = mesh.indices.as_ref().map_or(mesh.positions.len(), Vec::len);
                (0..count)
                    .map(|i| {
                        let vertex = mesh.indices.as_ref().map_or(i as u32, |indices| indices[i]);
                        let at = Vec3::from(mesh.positions[vertex as usize]);
                        (vertex, part.local.transform_point3(at))
                    })
                    .collect()
            }
        }
    }

    #[test]
    fn scenery_parts_cut_into_ranges_that_keep_every_triangle_in_order() {
        let (root, swaying) = cut_yard();
        let mut interner = MaterialInterner::default();
        let before = prepare_scenery(&root, &mut interner);
        let mut after = prepare_scenery(&root, &mut interner);
        // As the renderer does for an effect that moves its vertices.
        cut_scenery(&mut after, |material| {
            (material.effect != swaying.effect).then_some(0.0)
        });
        // Nothing but the trees changes: the same parts drawing the same indices.
        assert_eq!(before.parts.len(), after.parts.len());
        assert_eq!(before.meshes, after.meshes);
        let mut cut = 0;
        for (old, new) in before.parts.iter().zip(&after.parts) {
            assert_eq!(
                placed_indices(old, &before.meshes),
                placed_indices(new, &after.meshes)
            );
            let Some(tree) = &new.cull else {
                continue;
            };
            cut += 1;
            let indices = placed_indices(new, &after.meshes);
            assert_eq!(tree.indices as usize, indices.len());
            // Every node is the contiguous range up to the node after its subtree, held
            // by its bounds; the leaves cover the mesh once, in order, in whole triangles.
            let mut next_leaf = 0;
            let mut leaves = 0;
            for (at, node) in tree.nodes.iter().enumerate() {
                let skip = node.skip as usize;
                assert!(skip > at && skip <= tree.nodes.len());
                let end = tree.nodes.get(skip).map_or(tree.indices, |n| n.first);
                assert!(node.first < end && node.first % 3 == 0 && end % 3 == 0);
                for (_, point) in &indices[node.first as usize..end as usize] {
                    assert!((*point - node.center).abs().cmple(node.half + 1e-4).all());
                }
                if skip == at + 1 {
                    assert_eq!(node.first, next_leaf, "leaves follow one another");
                    next_leaf = end;
                    leaves += 1;
                } else {
                    assert_eq!(
                        tree.nodes[at + 1].first,
                        node.first,
                        "a node starts with its first child"
                    );
                }
            }
            assert_eq!(next_leaf, tree.indices, "the leaves reach the mesh's end");
            assert!(leaves > 1);
        }
        assert_eq!(cut, 3, "the ground, the strip and the painted quads");
        let kept = |effect: &sloppy_core::scene::Effect| {
            after
                .parts
                .iter()
                .any(|p| &p.material.effect == effect && p.cull.is_none())
        };
        assert!(kept(&swaying.effect));
        assert!(after.parts.iter().filter(|p| p.cull.is_none()).count() >= 3);
    }

    #[test]
    fn cull_runs_draw_exactly_the_ranges_a_view_does_not_rule_out() {
        use crate::camera::{Frustum, PerspectiveCamera};
        let (root, _) = cut_yard();
        let mut interner = MaterialInterner::default();
        let mut model = prepare_scenery(&root, &mut interner);
        cut_scenery(&mut model, |_| Some(0.0));
        let mut camera = PerspectiveCamera::new(43.0, 0.1, 320.0);
        camera.aspect = 1.6;
        for (eye, target) in [
            (Vec3::new(0.0, 30.0, 30.0), Vec3::new(0.0, 0.0, 6.0)),
            (Vec3::new(-20.0, 1.5, 10.0), Vec3::new(20.0, 1.0, 12.0)),
            (Vec3::new(10.0, 20.0, -20.0), Vec3::new(40.0, 0.0, 20.0)),
        ] {
            camera.look_at(eye, target);
            let frustum = Frustum::from_view_projection(&camera.view_projection());
            for tree in model.parts.iter().filter_map(|p| p.cull.as_ref()) {
                let leaves: Vec<(u32, u32, bool)> = (0..tree.nodes.len())
                    .filter(|&at| tree.nodes[at].skip as usize == at + 1)
                    .map(|at| {
                        let node = &tree.nodes[at];
                        let end = tree.nodes.get(at + 1).map_or(tree.indices, |n| n.first);
                        let seen =
                            frustum.box_coverage(node.center, node.half) != Coverage::Outside;
                        (node.first, end, seen)
                    })
                    .collect();
                for bridge in [0, 3 * 4, 3 * 1024] {
                    let mut runs = Vec::new();
                    tree.runs(
                        bridge,
                        |node| frustum.box_coverage(node.center, node.half),
                        |first, count| runs.push((first, first + count)),
                    );
                    // Runs in order, apart: two that touch would have been one draw.
                    assert!(runs.windows(2).all(|w| w[0].1 < w[1].0));
                    let drawn = |index: u32| runs.iter().any(|&(a, b)| a <= index && index < b);
                    for &(first, end, seen) in &leaves {
                        if seen {
                            assert!(
                                drawn(first) && drawn(end - 1),
                                "a leaf in view is drawn whole"
                            );
                        }
                    }
                    // What a run draws outside the view is a stretch of at most `bridge`
                    // indices between two in view.
                    for &(a, b) in &runs {
                        let mut outside = 0;
                        for &(first, end, seen) in leaves.iter().filter(|l| l.0 >= a && l.1 <= b) {
                            if seen {
                                outside = 0;
                            } else {
                                outside += end - first;
                                assert!(outside <= bridge, "bridged {outside} > {bridge}");
                            }
                        }
                        let starts = leaves
                            .iter()
                            .find(|l| l.0 == a)
                            .expect("a run starts at a leaf");
                        let ends = leaves
                            .iter()
                            .find(|l| l.1 == b)
                            .expect("a run ends at a leaf");
                        assert!(starts.2 && ends.2, "a run starts and ends in view");
                    }
                }
            }
        }
    }

    /// Two instanced scatters of a quad over a 200 m yard, in no order by place, each
    /// instance its own size, turn and colour: one on a material whose effect moves
    /// its vertices by a known reach, one on a material whose motion is unknown.
    fn scattered_yard() -> (Node, Arc<Material>, Arc<Material>) {
        let effect = |name| sloppy_core::scene::Effect::Custom {
            name,
            params: Vec::new(),
        };
        let swaying = Arc::new(Material {
            effect: effect("sway"),
            ..Material::standard(0x446633, 0.0, 0.9)
        });
        let unknown = Arc::new(Material {
            effect: effect("unknown"),
            ..Material::standard(0x664433, 0.0, 0.9)
        });
        let mut seed = 7_u32;
        let mut next = move || {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            f64::from(seed >> 8) / f64::from(1_u32 << 24)
        };
        let mut scatter = |material: &Arc<Material>| {
            let mut node = Node::mesh(quad(), material.clone());
            node.drawable.as_mut().unwrap().instances = Some(
                (0..2000)
                    .map(|_| Instance {
                        matrix: DMat4::from_scale_rotation_translation(
                            DVec3::splat(0.3 + next()),
                            DQuat::from_rotation_y(next() * 6.0),
                            DVec3::new(next() * 200.0 - 100.0, 0.0, next() * 200.0 - 100.0),
                        ),
                        color: Some([next() as f32, 0.5, 0.5]),
                    })
                    .collect(),
            );
            node
        };
        let mut root = Node::group("meadow");
        root.children = vec![scatter(&swaying), scatter(&unknown)];
        (root, swaying, unknown)
    }

    #[test]
    fn instanced_scenery_cuts_into_ranges_of_instances_that_hold_their_motion() {
        let (root, swaying, unknown) = scattered_yard();
        let reach = 0.5;
        let mut interner = MaterialInterner::default();
        let before = prepare_scenery(&root, &mut interner);
        let mut after = prepare_scenery(&root, &mut interner);
        cut_scenery(&mut after, |material| {
            (material.effect == swaying.effect).then_some(reach)
        });
        let instanced = |model: &PreparedModel, material: &Arc<Material>| {
            let part = model
                .parts
                .iter()
                .find(|p| p.material.effect == material.effect)
                .unwrap();
            (part.instances.clone().unwrap(), part.cull.clone())
        };
        // Motion nobody bounds: the part stays whole, in its order.
        let (kept, tree) = instanced(&after, &unknown);
        assert_eq!(tree, None);
        assert_eq!(kept, instanced(&before, &unknown).0);
        // The same instances, each with its colour, in Z order by place.
        let (sorted, tree) = instanced(&after, &swaying);
        let tree = tree.expect("a map-wide scatter is cut");
        let key = |i: &InstanceData| i.matrix.to_cols_array().map(f32::to_bits);
        let mut sorted_keys: Vec<_> = sorted.iter().map(|i| (key(i), i.color)).collect();
        let mut original: Vec<_> = instanced(&before, &swaying)
            .0
            .iter()
            .map(|i| (key(i), i.color))
            .collect();
        assert_ne!(
            sorted_keys, original,
            "the scatter was in no order by place"
        );
        sorted_keys.sort_by(|a, b| a.partial_cmp(b).unwrap());
        original.sort_by(|a, b| a.partial_cmp(b).unwrap());
        assert_eq!(sorted_keys, original);
        let places: Vec<u64> = sorted
            .iter()
            .map(|i| z_order(f64::from(i.matrix.w_axis.x), f64::from(i.matrix.w_axis.z)))
            .collect();
        assert!(places.windows(2).all(|w| w[0] <= w[1]));
        // Ranges of instances, each node's box holding its instances' quads wherever
        // the motion takes their corners.
        assert_eq!((tree.indices, tree.unit_indices), (2000, 6));
        let mut next_leaf = 0;
        for (at, node) in tree.nodes.iter().enumerate() {
            let skip = node.skip as usize;
            let end = tree.nodes.get(skip).map_or(tree.indices, |n| n.first);
            assert!(node.first < end);
            for instance in &sorted[node.first as usize..end as usize] {
                let origin = instance.matrix.w_axis.truncate();
                for corner in &quad().positions {
                    let at = instance.matrix.transform_point3(Vec3::from(*corner));
                    let moved = reach * (at - origin).length();
                    let gap = (at - node.center).abs() + Vec3::splat(moved);
                    assert!(gap.cmple(node.half + 1e-4).all());
                }
            }
            if skip == at + 1 {
                assert_eq!(node.first, next_leaf, "leaves follow one another");
                next_leaf = end;
            }
        }
        assert_eq!(
            next_leaf, tree.indices,
            "the leaves reach the last instance"
        );
        assert!(tree.nodes.len() > 1);
    }

    /// The same model, part for part, whether prepared from a borrowed tree or one the
    /// preparation takes and empties as it merges; shared meshes stay the same `Arc`s.
    fn assert_same_preparation(borrowed: &PreparedModel, owned: &PreparedModel) {
        assert_eq!(format!("{borrowed:?}"), format!("{owned:?}"));
        for (borrowed, owned) in borrowed.parts.iter().zip(&owned.parts) {
            if let (PartMesh::Shared(borrowed), PartMesh::Shared(owned)) =
                (&borrowed.mesh, &owned.mesh)
            {
                assert!(Arc::ptr_eq(borrowed, owned));
            }
            assert!(Arc::ptr_eq(&borrowed.material, &owned.material));
        }
    }

    #[test]
    fn taking_the_tree_prepares_the_same_model() {
        let mut interner = MaterialInterner::default();
        let (covers, _) = yard();
        let borrowed = prepare_combined(&covers, &mut interner);
        let owned = prepare_combined_owned(covers, &mut interner);
        assert_same_preparation(&borrowed, &owned);
        // Thirty repeats instance; the rest merge by cell or stay alone.
        let (mut scenery, _) = cut_yard();
        let mesh = quad();
        let stone = Arc::new(Material::standard(0x888888, 0.0, 0.9));
        for i in 0..30 {
            scenery.children.push(part(&mesh, &stone, i as f64 * 3.0));
        }
        let (scattered, _, _) = scattered_yard();
        scenery.children.push(scattered);
        let borrowed = prepare_scenery(&scenery, &mut interner);
        assert!(borrowed.parts.iter().any(|part| part.instances.is_some()));
        let owned = prepare_scenery_owned(scenery, &mut interner);
        assert_same_preparation(&borrowed, &owned);
        // The repeats' mesh: here and in each model's instanced part, the taken tree's
        // thirty references gone.
        assert_eq!(Arc::strong_count(&mesh), 3);
    }
}
