//! Shadow-pass merging: the sun's depth pass needs no material, so every opaque
//! caster of a model (or of the static scenery) that no vertex effect moves can
//! draw from one merged, position-only mesh per cull side.
//!
//! Each merged vertex carries a *slot*: the index of its part's instance record
//! among the records written for that model instance (the parts' posed world
//! transforms), so joints still move, hide (a zero record) and instance: one
//! draw covers every instance of a model. Static scenery bakes its world
//! transforms in and uses the identity record (slot 0) per spatial cell.
//!
//! Alpha-tested cards (foliage) merge too, per material: their vertices keep
//! UVs and the merged draw binds the material to discard below its cutoff.

use std::sync::Arc;

use bytemuck::{Pod, Zeroable};
use glam::{Mat4, Vec3};
use sloppy_core::scene::{Material, Side};

use crate::camera::Sphere;
use crate::effects::EffectRegistry;
use crate::material::shadow_side;
use crate::model::{MeshData, PartMesh, PreparedModel, PreparedPart};

/// A merged shadow vertex (24 bytes): mesh-space position, its record slot and
/// UV (read only by alpha-tested groups).
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Pod, Zeroable)]
pub struct ShadowVertex {
    pub position: [f32; 3],
    pub slot: u32,
    pub uv: [f32; 2],
}

/// The most vertices a still model's merged group takes from parts after its first
/// (384 KB of them; [`merge_shadows`]' `group_vertices`). A round's combined static
/// covers cast hundreds of thousands: in one group, a single allocation of 16 MB, which
/// the Wasm heap, holed by the covers' models it had just freed, could only find room
/// for by growing, for good. Where their shadow is cached, its more groups are drawn
/// only when a cover's joint shows or hides. Other models, and still ones a frame draws
/// anyway, keep one group a side: each group is a draw (a tank's would take two).
pub const MAX_STILL_GROUP_VERTICES: usize = 16_384;

/// How a part's shadow may merge.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MergeKind {
    /// Keeps its own shadow draw.
    Separate,
    /// Depth only.
    Opaque,
    /// Alpha-tested against its material's map (grouped per material).
    Cutout,
}

/// One merged caster mesh for a cull side.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ShadowGroup {
    /// The faces the shadow pass draws (`Material.shadow_side` semantics).
    pub side: Side,
    pub vertices: Vec<ShadowVertex>,
    pub indices: Vec<u32>,
    /// Scenery: world bounds of the group; models: unused (culled per instance).
    pub bounds: Sphere,
    /// The alpha-tested material all of the group's cards share.
    pub cutout: Option<Arc<Material>>,
}

/// Whose record a merged shadow slot takes: a part's, or for a part merged across a
/// combined model's fixed joints one of its segments', hidden with that joint.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ShadowSlot {
    pub part: usize,
    pub segment: Option<usize>,
    /// The group its vertices merged into (a movable model's part merges whole into
    /// one group).
    pub group: u32,
}

/// A model's shadow merge.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ShadowMerge {
    pub groups: Vec<ShadowGroup>,
    /// Movable models: the parts (and segments) whose records fill slots 0.., in
    /// order. Empty for scenery, whose vertices are already in world space.
    pub slots: Vec<ShadowSlot>,
    /// Per part: whether it draws its shadow from a merged group.
    pub merged: Vec<bool>,
}

/// How a material's shadow can come from a merged caster: depth only, or an
/// alpha-tested card; never with an effect that moves vertices, dithers the
/// shadow or (for cards) could change the cut-out alpha, unless the effect
/// declares a still shadow (foliage sway).
pub fn shadow_merge_kind(
    effects: &EffectRegistry,
    material: &sloppy_core::scene::Material,
) -> MergeKind {
    let effect = match &material.effect {
        sloppy_core::scene::Effect::None => None,
        sloppy_core::scene::Effect::Custom { name, params } => {
            effects.id_for(name, params).and_then(|id| effects.get(id))
        }
    };
    let still = effect.is_some_and(|effect| effect.still_shadow);
    let moves = effect.is_some_and(|effect| {
        effect.has_vertex() || effect.has_world() || effect.has_clip() || effect.shadow_fade
    });
    if moves && !still {
        MergeKind::Separate
    } else if material.alpha_test > 0.0 {
        if effect.is_some() && !still {
            MergeKind::Separate
        } else {
            MergeKind::Cutout
        }
    } else {
        MergeKind::Opaque
    }
}

/// The fewest fixed scenery shadow triangles worth caching. A depth copy has a fixed
/// bandwidth cost; small static sets are cheaper to redraw. Small sets keep the
/// existing view culling and avoid copying unused depth.
pub const MIN_CACHED_SHADOW_TRIANGLES: u64 = 131_072;

/// Where a frame's merged shadow item draws: by pipeline, then by the caster's
/// vertex and index pages, so draws from one page go together, then by model and
/// group, so each group's items stay together and draw instanced. One integer
/// orders like that tuple: the renderer sorts a few hundred items a frame, and an
/// integer compares in a few instructions where the tuple took a chain of branches.
pub fn merged_draw_order(
    pipeline: u32,
    vertex_page: u16,
    index_page: u16,
    model: u32,
    group: u32,
) -> u128 {
    u128::from(pipeline) << 96
        | u128::from(vertex_page) << 80
        | u128::from(index_page) << 64
        | u128::from(model) << 32
        | u128::from(group)
}

/// A merged caster group as planned: its sizes and bounds, its vertices and indices
/// written only when it uploads ([`ShadowPlan::fill`]).
#[derive(Clone, Debug, Default, PartialEq)]
pub struct PlannedGroup {
    pub side: Side,
    pub vertices: usize,
    pub indices: usize,
    pub bounds: Sphere,
    pub cutout: Option<Arc<Material>>,
}

/// A model's shadow merge, planned: where each merged caster goes and how large each
/// group is, so the renderer reserves its pages and then fills and uploads one group at
/// a time. Filled all at once, every group sat in the Wasm heap beside the model's
/// merged meshes (a theme's scenery or a round's combined covers: 9 to 22 MB more),
/// at the peak the heap keeps for good.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ShadowPlan {
    pub groups: Vec<PlannedGroup>,
    /// Movable models: the parts (and segments) whose records fill slots 0.., in
    /// order. Empty for scenery, whose vertices are already in world space.
    pub slots: Vec<ShadowSlot>,
    /// Per part: whether it draws its shadow from a merged group.
    pub merged: Vec<bool>,
    /// Whether the vertices bake their world placements (scenery).
    scenery: bool,
    /// Every merged placement, by group and within one in the order it fills.
    placed: Vec<Placed>,
    /// Where each group's placements start in `placed`, and where the last ends.
    starts: Vec<usize>,
}

impl ShadowPlan {
    /// The most vertices and indices any one group holds.
    pub fn largest(&self) -> (usize, usize) {
        self.groups
            .iter()
            .fold((0, 0), |(vertices, indices), group| {
                (vertices.max(group.vertices), indices.max(group.indices))
            })
    }

    /// Write group `group` of `model` into `out`, replacing what it held (its
    /// capacity stays, so one buffer serves every group).
    pub fn fill(&self, model: &PreparedModel, group: usize, out: &mut ShadowGroup) {
        let planned = &self.groups[group];
        out.side = planned.side;
        out.bounds = planned.bounds;
        out.cutout.clone_from(&planned.cutout);
        out.vertices.clear();
        out.indices.clear();
        for item in &self.placed[self.starts[group]..self.starts[group + 1]] {
            let part = &model.parts[item.part as usize];
            let placement = self
                .scenery
                .then(|| placement_matrix(part, item.instance as usize));
            let base = out.vertices.len();
            let vertex = |position: [f32; 3], uv| ShadowVertex {
                position: placement.map_or(position, |matrix| {
                    matrix.transform_point3(Vec3::from(position)).to_array()
                }),
                uv,
                slot: item.slot,
            };
            let indices =
                match &part.mesh {
                    PartMesh::Shared(mesh) => {
                        out.vertices
                            .extend(mesh.positions.iter().enumerate().map(|(i, &p)| {
                                vertex(p, mesh.uvs.get(i).copied().unwrap_or_default())
                            }));
                        mesh.indices.as_deref()
                    }
                    PartMesh::Owned(index) => {
                        let mesh = &model.meshes[*index];
                        out.vertices
                            .extend(mesh.vertices.iter().map(|v| vertex(v.position, v.uv)));
                        Some(mesh.indices.as_slice())
                    }
                };
            if let Some(indices) = indices {
                out.indices.extend(indices.iter().map(|i| base as u32 + i));
            } else {
                out.indices.extend(base as u32..out.vertices.len() as u32);
            }
            if !self.scenery
                && let Some(segments) = &part.segments
            {
                let vertices = &mut out.vertices[base..];
                for (offset, segment) in segments.iter().enumerate() {
                    let range = segment.vertices.start as usize..segment.vertices.end as usize;
                    for vertex in &mut vertices[range] {
                        vertex.slot = item.slot + offset as u32;
                    }
                }
            }
        }
        debug_assert_eq!(
            (out.vertices.len(), out.indices.len()),
            (planned.vertices, planned.indices)
        );
    }
}

/// Merge the eligible parts of a prepared model, every group filled at its final size
/// ([`plan_shadows`], then [`ShadowPlan::fill`] for each).
pub fn merge_shadows(
    model: &PreparedModel,
    kind: impl Fn(usize) -> MergeKind,
    scenery: bool,
    cell_size: f32,
    group_vertices: usize,
) -> ShadowMerge {
    let plan = plan_shadows(model, kind, scenery, cell_size, group_vertices);
    let groups = (0..plan.groups.len())
        .map(|index| {
            let planned = &plan.groups[index];
            let mut group = ShadowGroup {
                vertices: Vec::with_capacity(planned.vertices),
                indices: Vec::with_capacity(planned.indices),
                ..ShadowGroup::default()
            };
            plan.fill(model, index, &mut group);
            group
        })
        .collect();
    ShadowMerge {
        groups,
        slots: plan.slots,
        merged: plan.merged,
    }
}

/// Plan the merge of the eligible parts of a prepared model. `kind(part_index)` says
/// how a part may merge (see [`MergeKind`]; on movable models only non-instanced
/// parts merge). `scenery` bakes world transforms (and InstancedMesh placements) into
/// the vertices, grouped per `cell_size` cell; otherwise vertices stay in mesh space
/// with a slot per part, and a group takes parts after its first only up to
/// `group_vertices` vertices ([`MAX_STILL_GROUP_VERTICES`]; `usize::MAX` for one group
/// a side). Every group has triangles.
pub fn plan_shadows(
    model: &PreparedModel,
    kind: impl Fn(usize) -> MergeKind,
    scenery: bool,
    cell_size: f32,
    group_vertices: usize,
) -> ShadowPlan {
    let mut plan = ShadowPlan {
        merged: vec![false; model.parts.len()],
        scenery,
        ..ShadowPlan::default()
    };
    // Groups keyed by (side, cell, cutout material), in first-use order.
    let mut keys: Vec<(Side, (i32, i32), usize)> = Vec::new();
    let mut bounds: Vec<Option<Sphere>> = Vec::new();
    for (index, part) in model.parts.iter().enumerate() {
        let merge_kind = if part.cast_shadow {
            kind(index)
        } else {
            MergeKind::Separate
        };
        if merge_kind == MergeKind::Separate {
            continue;
        }
        let cutout = (merge_kind == MergeKind::Cutout).then(|| part.material.clone());
        let material_key = cutout.as_ref().map_or(0, |m| Arc::as_ptr(m) as usize);
        if !scenery && part.instances.is_some() {
            continue;
        }
        let (vertex_count, index_count) = part_counts(part, &model.meshes);
        if index_count == 0 {
            continue;
        }
        // Scenery bakes its transforms into the vertices. Movable models look them up
        // by slot, one per part or per segment of a merged part.
        let first_slot = if scenery {
            0
        } else {
            let first = plan.slots.len() as u32;
            match &part.segments {
                Some(segments) => {
                    for segment_index in 0..segments.len() {
                        plan.slots.push(ShadowSlot {
                            part: index,
                            segment: Some(segment_index),
                            group: 0,
                        });
                    }
                }
                None => plan.slots.push(ShadowSlot {
                    part: index,
                    segment: None,
                    group: 0,
                }),
            }
            first
        };
        plan.merged[index] = true;
        let side = shadow_side(&part.material);
        let placements = part.instances.as_ref().map_or(1, Vec::len);
        for instance in 0..placements {
            let placement = scenery.then(|| placement_matrix(part, instance));
            let sphere = part_bounds(part, &model.meshes, |p| {
                placement.map_or(p, |matrix| matrix.transform_point3(p))
            });
            let cell = if scenery && cell_size > 0.0 {
                (
                    (sphere.center.x / cell_size).floor() as i32,
                    (sphere.center.z / cell_size).floor() as i32,
                )
            } else {
                (0, 0)
            };
            let key = (side, cell, material_key);
            // A model's group closes at `group_vertices` and the next part of its key
            // opens another.
            let group = match keys.iter().rposition(|k| *k == key) {
                Some(group)
                    if scenery || plan.groups[group].vertices + vertex_count <= group_vertices =>
                {
                    group
                }
                _ => {
                    keys.push(key);
                    bounds.push(None);
                    plan.groups.push(PlannedGroup {
                        side,
                        cutout: cutout.clone(),
                        ..PlannedGroup::default()
                    });
                    plan.groups.len() - 1
                }
            };
            plan.groups[group].vertices += vertex_count;
            plan.groups[group].indices += index_count;
            if !scenery {
                for slot in &mut plan.slots[first_slot as usize..] {
                    slot.group = group as u32;
                }
            }
            plan.placed.push(Placed {
                part: index as u32,
                slot: first_slot,
                group: group as u32,
                instance: instance as u32,
            });
            bounds[group] = Some(bounds[group].map_or(sphere, |b| b.union(&sphere)));
        }
    }
    for (group, sphere) in plan.groups.iter_mut().zip(bounds) {
        group.bounds = sphere.unwrap_or_default();
    }
    // Each group's placements together, in the order they were found (a stable sort).
    plan.placed.sort_by_key(|item| item.group);
    plan.starts = Vec::with_capacity(plan.groups.len() + 1);
    let mut at = 0;
    for group in 0..plan.groups.len() as u32 {
        plan.starts.push(at);
        at += plan.placed[at..]
            .iter()
            .take_while(|item| item.group == group)
            .count();
    }
    plan.starts.push(at);
    plan
}

/// A scenery placement in model space; an uninstanced part has just its local pose.
fn placement_matrix(part: &PreparedPart, instance: usize) -> Mat4 {
    match &part.instances {
        Some(list) => part.local * list[instance].matrix,
        None => part.local,
    }
}

/// One merged caster placement: its part, first slot and group, and for scenery which of
/// the part's instances it is (its world placement is found again when filled).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Placed {
    part: u32,
    slot: u32,
    group: u32,
    instance: u32,
}

/// The triangles [`merge_shadows`] would merge of a movable or still model's casters.
pub fn caster_triangles(model: &PreparedModel, kind: impl Fn(usize) -> MergeKind) -> u64 {
    model
        .parts
        .iter()
        .enumerate()
        .filter(|&(index, part)| {
            part.cast_shadow && part.instances.is_none() && kind(index) != MergeKind::Separate
        })
        .map(|(_, part)| part_counts(part, &model.meshes).1 as u64 / 3)
        .sum()
}

fn part_counts(part: &PreparedPart, meshes: &[MeshData]) -> (usize, usize) {
    match &part.mesh {
        PartMesh::Shared(mesh) => {
            let vertices = mesh.positions.len();
            (vertices, mesh.indices.as_ref().map_or(vertices, Vec::len))
        }
        PartMesh::Owned(index) => (meshes[*index].vertices.len(), meshes[*index].indices.len()),
    }
}

/// The bounds of a part's positions moved by `moved`, read in place.
fn part_bounds(part: &PreparedPart, meshes: &[MeshData], moved: impl Fn(Vec3) -> Vec3) -> Sphere {
    match &part.mesh {
        PartMesh::Shared(mesh) => {
            Sphere::from_points(mesh.positions.iter().map(|p| moved(Vec3::from(*p))))
        }
        PartMesh::Owned(index) => {
            let vertices = meshes[*index].vertices.iter();
            Sphere::from_points(vertices.map(|v| moved(Vec3::from(v.position))))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::material::MaterialInterner;
    use crate::model::{prepare_model, prepare_scenery};
    use glam::DVec3;
    use sloppy_core::geometry::box_geometry;
    use sloppy_core::scene::{Material, Node};
    use std::sync::Arc;

    #[test]
    fn merged_draw_order_compares_like_its_fields() {
        let mut random = crate::effects::random::CosmeticRandom::seeded(5);
        let mut pick = |n: f64| (random.next_f64() * n) as u32;
        let mut items: Vec<(u32, u16, u16, u32, u32)> = (0..300)
            .map(|_| {
                (
                    pick(6.0),
                    pick(4.0) as u16,
                    pick(3.0) as u16,
                    pick(40.0),
                    pick(5.0),
                )
            })
            .collect();
        // The extremes of every field too.
        items.push((5, u16::MAX, u16::MAX, u32::MAX, u32::MAX));
        items.push((0, 0, 0, 0, 0));
        items.push((1, 0, u16::MAX, 0, u32::MAX));
        let order =
            |&(pipeline, vertex_page, index_page, model, group): &(u32, u16, u16, u32, u32)| {
                merged_draw_order(pipeline, vertex_page, index_page, model, group)
            };
        for a in &items {
            for b in &items {
                assert_eq!(order(a).cmp(&order(b)), a.cmp(b), "{a:?} {b:?}");
            }
        }
    }

    #[test]
    fn fixed_casters_exclude_animated_or_alpha_changing_effects() {
        use crate::effects::registry::{PULSE, WAVE};
        use sloppy_core::scene::Effect;
        let mut effects = EffectRegistry::default();
        effects.register(WAVE);
        effects.register(PULSE);
        let mut material = Material::default();
        assert_eq!(shadow_merge_kind(&effects, &material), MergeKind::Opaque);
        material.alpha_test = 0.5;
        assert_eq!(shadow_merge_kind(&effects, &material), MergeKind::Cutout);
        material.effect = Effect::Custom {
            name: PULSE.name,
            params: vec![0.0; 16],
        };
        assert_eq!(shadow_merge_kind(&effects, &material), MergeKind::Separate);
        material.alpha_test = 0.0;
        material.effect = Effect::Custom {
            name: WAVE.name,
            params: vec![0.0; 16],
        };
        assert_eq!(shadow_merge_kind(&effects, &material), MergeKind::Separate);
    }

    fn caster(mesh: &Arc<sloppy_core::geometry::Mesh>, material: Material, x: f64) -> Node {
        let mut node = Node::mesh(mesh.clone(), Arc::new(material));
        node.position = DVec3::new(x, 0.0, 0.0);
        if let Some(drawable) = &mut node.drawable {
            drawable.cast_shadow = true;
        }
        node
    }

    #[test]
    fn a_models_casters_merge_across_materials_with_a_slot_per_part() {
        let cube = Arc::new(box_geometry(1.0, 1.0, 1.0));
        let mut root = Node::group("tank");
        root.children
            .push(caster(&cube, Material::standard(0xff0000, 0.0, 0.5), 0.0));
        let mut turret = Node::group("turret");
        turret
            .children
            .push(caster(&cube, Material::standard(0x00ff00, 0.9, 0.2), 0.0));
        turret.children.push(caster(
            &cube,
            Material {
                alpha_test: 0.5,
                ..Material::default()
            },
            1.0,
        ));
        turret.children.push(caster(
            &cube,
            Material {
                side: Side::Double,
                ..Material::default()
            },
            2.0,
        ));
        root.children.push(turret);
        let mut interner = MaterialInterner::default();
        let model = prepare_model(&root, &mut interner);
        let kind = |index: usize| {
            if model.parts[index].material.alpha_test == 0.0 {
                MergeKind::Opaque
            } else {
                MergeKind::Separate
            }
        };
        let merge = merge_shadows(&model, kind, false, 0.0, usize::MAX);
        // Front-sided casters share one group (their back faces); double-sided
        // ones get their own; the alpha-tested card keeps its own shadow draw.
        assert_eq!(merge.groups.len(), 2);
        assert_eq!(merge.slots.len(), model.parts.len() - 1);
        assert_eq!(merge.merged.iter().filter(|m| !**m).count(), 1);
        // As a cutout it merges into a group of its own material.
        let cutouts = merge_shadows(&model, |_| MergeKind::Cutout, false, 0.0, usize::MAX);
        assert!(cutouts.groups.iter().all(|g| g.cutout.is_some()));
        assert_eq!(cutouts.slots.len(), model.parts.len());
        let back = merge.groups.iter().find(|g| g.side == Side::Back).unwrap();
        let slots: std::collections::BTreeSet<u32> = back.vertices.iter().map(|v| v.slot).collect();
        assert!(!slots.is_empty());
        assert_eq!(back.indices.len() % 3, 0);
    }

    #[test]
    fn unindexed_shared_casters_rebase_indices_and_fill_missing_uvs() {
        let mesh = Arc::new(sloppy_core::geometry::Mesh {
            positions: vec![[0.0, 0.0, 0.0], [1.0, 0.0, 0.0], [0.0, 1.0, 0.0]],
            uvs: vec![[0.25, 0.75]],
            ..Default::default()
        });
        let mut root = Node::group("model");
        for joint in ["body", "turret"] {
            let mut node = Node::group(joint);
            node.children.push(caster(&mesh, Material::default(), 0.0));
            root.children.push(node);
        }
        let model = prepare_model(&root, &mut MaterialInterner::default());
        let merged = merge_shadows(&model, |_| MergeKind::Opaque, false, 0.0, usize::MAX);
        assert_eq!(merged.groups.len(), 1);
        let group = &merged.groups[0];
        assert_eq!(group.indices, [0, 1, 2, 3, 4, 5]);
        assert_eq!(group.vertices.len(), 6);
        for triangle in group.vertices.as_chunks::<3>().0 {
            assert_eq!(
                triangle.map(|vertex| vertex.uv),
                [[0.25, 0.75], [0.0; 2], [0.0; 2]]
            );
        }
    }

    #[test]
    fn a_combined_models_segments_take_a_slot_each() {
        // Three covers, a fixed joint each, whose boxes merge across them.
        let cube = Arc::new(box_geometry(1.0, 1.0, 1.0));
        let mut root = Node::group("static-covers");
        for (i, x) in [0.0, 20.0, 40.0].into_iter().enumerate() {
            let mut joint = Node::group(format!("cover:{i}"));
            joint
                .children
                .push(caster(&cube, Material::standard(0x887766, 0.0, 0.9), x));
            joint.children.push(caster(
                &Arc::new(box_geometry(0.5, 2.0, 0.5)),
                Material::standard(0x445566, 0.0, 0.9),
                x + 1.0,
            ));
            root.children.push(joint);
        }
        let mut interner = MaterialInterner::default();
        let model = crate::model::prepare_combined(&root, &mut interner);
        let (index, part) = model
            .parts
            .iter()
            .enumerate()
            .find(|(_, p)| p.segments.is_some())
            .expect("a merged part");
        let segments = part.segments.as_ref().unwrap();
        assert_eq!(segments.len(), 3);
        let merge = merge_shadows(&model, |_| MergeKind::Opaque, false, 0.0, usize::MAX);
        assert!(merge.merged[index]);
        let slots: Vec<_> = merge.slots.iter().filter(|s| s.part == index).collect();
        assert_eq!(slots.len(), 3, "a slot per segment");
        // Every vertex of a segment carries its segment's slot.
        let group = &merge.groups[0];
        for (segment_index, segment) in segments.iter().enumerate() {
            let slot = merge
                .slots
                .iter()
                .position(|s| s.part == index && s.segment == Some(segment_index))
                .unwrap() as u32;
            for vertex in segment.vertices.clone() {
                assert_eq!(group.vertices[vertex as usize].slot, slot);
            }
        }
    }

    /// A still model's casters split into groups no larger than the bound past their
    /// first part, each part whole in one; other models' and scenery's do not split.
    #[test]
    fn still_model_shadows_split_into_bounded_groups() {
        let vertices = MAX_STILL_GROUP_VERTICES / 2 + 3;
        let mesh = Arc::new(sloppy_core::geometry::Mesh {
            positions: (0..vertices).map(|i| [i as f32, 0.0, 0.0]).collect(),
            ..Default::default()
        });
        let mut root = Node::group("covers");
        for x in 0..5 {
            let mut joint = Node::group(format!("cover:{x}"));
            joint.children.push(caster(
                &mesh,
                Material::standard(0x887766, 0.0, 0.9),
                f64::from(x),
            ));
            root.children.push(joint);
        }
        let mut interner = MaterialInterner::default();
        let model = prepare_model(&root, &mut interner);
        let bounded = MAX_STILL_GROUP_VERTICES;
        let merge = merge_shadows(&model, |_| MergeKind::Opaque, false, 0.0, bounded);
        let sizes: Vec<usize> = merge.groups.iter().map(|g| g.vertices.len()).collect();
        assert_eq!(
            sizes,
            vec![vertices; 5],
            "two parts would overrun the bound"
        );
        assert!(merge.merged.iter().all(|&merged| merged));
        // Each group's indices stay within its own vertices.
        for group in &merge.groups {
            assert!(
                group
                    .indices
                    .iter()
                    .all(|&i| (i as usize) < group.vertices.len())
            );
        }
        // Each slot names the group its vertices went to, so a posed joint's shadow
        // draws only that group.
        for (slot, entry) in merge.slots.iter().enumerate() {
            let group = &merge.groups[entry.group as usize];
            assert!(group.vertices.iter().any(|v| v.slot == slot as u32));
        }
        assert_eq!(merge.slots.last().map(|s| s.group), Some(4));
        let merge = merge_shadows(&model, |_| MergeKind::Opaque, false, 0.0, usize::MAX);
        assert_eq!(merge.groups.len(), 1);
        let scenery = prepare_scenery(&root, &mut interner);
        let merge = merge_shadows(&scenery, |_| MergeKind::Opaque, true, 0.0, bounded);
        assert_eq!(merge.groups.len(), 1);
    }

    #[test]
    fn scenery_bakes_world_space_per_cell() {
        let cube = Arc::new(box_geometry(1.0, 1.0, 1.0));
        let mut root = Node::group("yard");
        for x in [0.0, 5.0, 200.0] {
            root.children
                .push(caster(&cube, Material::standard(0x888888, 0.0, 0.9), x));
        }
        let mut interner = MaterialInterner::default();
        let scenery = prepare_scenery(&root, &mut interner);
        let merge = merge_shadows(&scenery, |_| MergeKind::Opaque, true, 60.0, usize::MAX);
        assert_eq!(merge.groups.len(), 2);
        assert!(merge.slots.is_empty());
        let far = merge
            .groups
            .iter()
            .find(|g| g.bounds.center.x > 100.0)
            .unwrap();
        assert!(
            far.vertices
                .iter()
                .all(|v| v.slot == 0 && v.position[0] > 199.0)
        );
    }

    /// The renderer fills one group at a time through one buffer: each group comes out
    /// as merged all at once, its parts in their order even where the groups' parts
    /// interleave, and the buffer never grows past the largest group.
    #[test]
    fn groups_fill_one_at_a_time_in_part_order() {
        let cube = Arc::new(box_geometry(1.0, 1.0, 1.0));
        let mut root = Node::group("yard");
        // Four materials alternating between two cells: parts near, far, near, far.
        for (index, x) in [0.0, 200.0, 10.0, 210.0].into_iter().enumerate() {
            let color = 0x202020 * (index as u32 + 1);
            root.children
                .push(caster(&cube, Material::standard(color, 0.0, 0.9), x));
        }
        let mut interner = MaterialInterner::default();
        let scenery = prepare_scenery(&root, &mut interner);
        let plan = plan_shadows(&scenery, |_| MergeKind::Opaque, true, 60.0, usize::MAX);
        let merge = merge_shadows(&scenery, |_| MergeKind::Opaque, true, 60.0, usize::MAX);
        assert_eq!(plan.groups.len(), 2);
        let near = &merge.groups[0];
        let xs: Vec<f32> = near
            .vertices
            .chunks(cube.positions.len())
            .map(|part| (part[0].position[0] - cube.positions[0][0]).round())
            .collect();
        assert_eq!(xs, [0.0, 10.0], "the near cell's parts in their order");
        let (vertices, indices) = plan.largest();
        let mut scratch = ShadowGroup {
            vertices: Vec::with_capacity(vertices),
            indices: Vec::with_capacity(indices),
            ..ShadowGroup::default()
        };
        for (index, group) in merge.groups.iter().enumerate() {
            plan.fill(&scenery, index, &mut scratch);
            assert_eq!(&scratch, group);
            assert_eq!(scratch.vertices.capacity(), vertices);
        }
    }

    /// Merged geometry is allocated once at its final size: a merge that grew part by
    /// part left up to twice its vertices allocated at the heap's peak.
    #[test]
    fn merges_allocate_their_final_size() {
        let cube = Arc::new(box_geometry(1.0, 1.0, 1.0));
        let mut root = Node::group("yard");
        for i in 0..37 {
            root.children.push(caster(
                &cube,
                Material::standard(0x888888, 0.0, 0.9),
                f64::from(i) * 2.0,
            ));
        }
        let mut interner = MaterialInterner::default();
        let model = prepare_model(&root, &mut interner);
        let merged = &model.meshes[0];
        assert_eq!(merged.vertices.len(), 37 * cube.positions.len());
        assert_eq!(merged.vertices.capacity(), merged.vertices.len());
        assert_eq!(merged.indices.capacity(), merged.indices.len());
        for scenery in [false, true] {
            let prepared = if scenery {
                prepare_scenery(&root, &mut interner)
            } else {
                prepare_model(&root, &mut interner)
            };
            let merge = merge_shadows(&prepared, |_| MergeKind::Opaque, scenery, 60.0, usize::MAX);
            for group in &merge.groups {
                assert_eq!(group.vertices.capacity(), group.vertices.len());
                assert_eq!(group.indices.capacity(), group.indices.len());
            }
        }
    }
}
