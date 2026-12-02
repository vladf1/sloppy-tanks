//! GPU meshes and materials. A shared `Arc<Mesh>` or interned `Arc<Material>` is
//! uploaded once, keyed by pointer identity. A mesh entry holds a `Weak`, which
//! keeps the allocation (so the pointer cannot be reused while the entry lives)
//! but not the vertices: once the GPU has them, the CPU copy goes as soon as no
//! caller holds the mesh. Wasm memory never shrinks, and models such as the wrecks
//! are registered once and then only drawn. Entries used only by released
//! resources are freed once no caller still holds the `Arc` (meshes at the next
//! frame's collection, materials on `reset_round`) — the Rust form of disposing
//! only `userData.owned` resources. Meshes live in shared mesh pages
//! (`crate::mesh_pages`), not buffers of their own.

use std::collections::HashMap;
use std::sync::{Arc, Weak};

use glam::Vec3;
use sloppy_core::geometry::Mesh;
use sloppy_core::scene::{Effect, Material, TextureRef};

use super::Slab;
use super::backend::{Gpu, MaterialBinding, PageBuffers, Sampler, TextureView};
use crate::camera::Sphere;
use crate::effects::{EffectRegistry, ground_noise};
use crate::gpu::textures::TextureStore;
use crate::mesh_pages::{
    MeshPlacement, MeshRange, MeshSize, Page, PageFamily, PagePlanner, Placement,
    stream_shared_indices,
};
use crate::model::{MeshData, Vertex};
use crate::shader::MaterialUniform;
use crate::shadow_merge::{PlannedGroup, ShadowGroup};

/// Secondary effect textures a material binds (`Material::extra_textures`).
pub const EXTRA_TEXTURE_SLOTS: usize = 2;

pub struct GpuMesh {
    /// Where its vertices and absolute indices live in the mesh pages.
    pub range: MeshRange,
    pub bounds: Sphere,
    /// Every vertex lies in one plane (a ring, a decal, a billboard card): no view
    /// sees one of its faces behind another. Only double-sided materials ask, so it
    /// is worked out when one first does ([`MeshStore::planar`]): the test runs over
    /// every vertex twice, which cost a debris collapse more than its upload.
    planar: Option<bool>,
    /// The caller's mesh for shared entries; `None` for model-owned merges.
    source: Option<Weak<Mesh>>,
    /// Live draw classes using this mesh.
    pub users: u32,
}

/// Whether `points` all lie in one plane, within a hair of their extent.
fn planar(points: impl Iterator<Item = Vec3> + Clone) -> bool {
    let mut all = points.clone();
    let Some(origin) = all.next() else {
        return true;
    };
    let Some(far) = points.clone().max_by(|a, b| {
        a.distance_squared(origin)
            .total_cmp(&b.distance_squared(origin))
    }) else {
        return true;
    };
    let axis = far - origin;
    let Some(normal) = points
        .clone()
        .map(|p| axis.cross(p - origin))
        .max_by(|a, b| a.length_squared().total_cmp(&b.length_squared()))
        .and_then(|n| n.try_normalize())
    else {
        return true;
    };
    let tolerance = axis.length() * PLANAR_TOLERANCE;
    points
        .into_iter()
        .all(|p| normal.dot(p - origin).abs() <= tolerance)
}

/// How far, as a share of its extent, a vertex may sit off a planar mesh's plane.
const PLANAR_TOLERANCE: f32 = 1e-4;

impl GpuMesh {
    /// A shared mesh that nothing draws and no caller holds.
    fn unused(&self) -> bool {
        self.users == 0
            && self
                .source
                .as_ref()
                .is_some_and(|source| source.strong_count() == 0)
    }
}

/// Batch placements for a registration's owned meshes and merged shadow groups, in
/// their order.
pub struct Reservation {
    pub owned: Vec<MeshPlacement>,
    pub shadow: Vec<MeshPlacement>,
}

/// GPU meshes: entries with their bounds and users, stored in shared mesh pages
/// (`crate::mesh_pages`).
#[derive(Default)]
pub struct MeshStore {
    slots: Slab<GpuMesh>,
    shared: HashMap<usize, u32>,
    /// A shared mesh lost its last draw class since the last collection.
    released: bool,
    /// Which page each mesh's vertices and indices live in, and where.
    plan: PagePlanner,
    /// Each page's buffers, by page id.
    pages: Vec<Option<PageBuffers>>,
    /// A shared mesh's vertices converted for one write, reused by every upload.
    upload_vertices: Vec<Vertex>,
    /// The meshes a collection frees, reused by every collection.
    unused: Vec<u32>,
}

/// Vertices converted per write when a shared mesh streams to the GPU, which bounds
/// the store's reused conversion buffer at 384 KiB: small enough to fit the free space
/// loading leaves rather than grow the Wasm memory, which keeps any growth for good.
const UPLOAD_CHUNK_VERTICES: usize = 8 * 1024;

/// Indices rebased per write when a shared mesh streams to the GPU: 16 KiB on the
/// stack, so the rebase takes no heap at all.
const UPLOAD_CHUNK_INDICES: usize = 4 * 1024;

impl MeshStore {
    /// Create the buffers of a page the planner just added.
    fn create_page(&mut self, gpu: &Gpu, page: u16) {
        let info = self.plan.page(page);
        let buffers = PageBuffers::new(gpu, info.family, info.capacity());
        let slot = page as usize;
        if self.pages.len() <= slot {
            self.pages.resize_with(slot + 1, || None);
        }
        self.pages[slot] = Some(buffers);
    }

    /// A page's buffers and its bookkeeping (family, written prefix), for drawing.
    pub fn page(&self, page: u16) -> (&PageBuffers, &Page) {
        (
            self.pages[page as usize].as_ref().expect("live mesh page"),
            self.plan.page(page),
        )
    }

    /// Where `count` elements of `family` go: the reserved batch placement, whose
    /// page [`reserve`](Self::reserve) created, or a general or own page now.
    fn place(
        &mut self,
        gpu: &Gpu,
        family: PageFamily,
        count: u32,
        reserved: Option<Placement>,
    ) -> Placement {
        if let Some(placement) = reserved {
            return placement;
        }
        let placement = self.plan.place(family, count);
        if placement.new_page {
            self.create_page(gpu, placement.page);
        }
        placement
    }

    /// Give a registration's owned meshes and merged shadow groups the batch pages
    /// `PagePlanner::reserve` decides on, creating them; the meshes then upload into
    /// their placements in order.
    pub fn reserve(
        &mut self,
        gpu: &Gpu,
        owned: &[MeshData],
        shadow: &[PlannedGroup],
    ) -> Reservation {
        // Every mesh in upload order: owned meshes, then shadow groups.
        let sizes: Vec<MeshSize> = owned
            .iter()
            .map(|data| MeshSize {
                family: PageFamily::Surface,
                vertices: data.vertices.len() as u32,
                indices: data.indices.len() as u32,
            })
            .chain(shadow.iter().map(|group| MeshSize {
                family: PageFamily::Shadow,
                vertices: group.vertices as u32,
                indices: group.indices as u32,
            }))
            .collect();
        let mut placements = self.plan.reserve(&sizes);
        let created: Vec<u16> = placements
            .iter()
            .flat_map(|placement| [placement.vertex, placement.index])
            .flatten()
            .filter(|placement| placement.new_page)
            .map(|placement| placement.page)
            .collect();
        for page in created {
            self.create_page(gpu, page);
        }
        let shadow = placements.split_off(owned.len());
        Reservation {
            owned: placements,
            shadow,
        }
    }

    /// Place and write one mesh: `vertices` at its vertex range and `indices`, made
    /// absolute a chunk at a time on the stack, at its index range. A mesh without
    /// vertices or indices gets [`MeshRange::EMPTY`] and draws nothing. The caller's
    /// indices stay as they were: a model's merged shadow is filled from its meshes
    /// after they upload.
    fn upload(
        &mut self,
        gpu: &Gpu,
        family: PageFamily,
        vertices: &[u8],
        indices: &[u32],
        reserved: MeshPlacement,
    ) -> MeshRange {
        let size = MeshSize {
            family,
            vertices: (vertices.len() as u64 / family.stride()) as u32,
            indices: indices.len() as u32,
        };
        if !size.is_drawable() {
            return MeshRange::EMPTY;
        }
        let vertex_count = size.vertices;
        let vertex = self.place(gpu, family, vertex_count, reserved.vertex);
        let index = self.place(gpu, PageFamily::Index, indices.len() as u32, reserved.index);
        let page = self.page(vertex.page).0;
        page.write(gpu, u64::from(vertex.first) * family.stride(), vertices);
        let index_page = self.page(index.page).0;
        stream_shared_indices(
            Some(indices),
            vertex_count,
            vertex.first,
            &mut [0; UPLOAD_CHUNK_INDICES],
            |offset, chunk| {
                let at = u64::from(index.first + offset) * 4;
                index_page.write(gpu, at, bytemuck::cast_slice(chunk));
            },
        );
        MeshRange {
            vertex_page: vertex.page,
            first_vertex: vertex.first,
            vertex_count,
            index_page: index.page,
            first_index: index.first,
            index_count: indices.len() as u32,
        }
    }

    /// Stream an unmodified shared mesh to its pages a chunk at a time: the quarry's
    /// merged walls alone would need a 20 MB upload copy in linear memory, which
    /// never shrinks. Its indices are rebased a chunk at a time on the stack.
    fn upload_shared(&mut self, gpu: &Gpu, mesh: &Mesh) -> MeshRange {
        let vertex_count = mesh.positions.len() as u32;
        let family = PageFamily::Surface;
        let size = MeshSize {
            family,
            vertices: vertex_count,
            indices: mesh
                .indices
                .as_ref()
                .map_or(vertex_count, |indices| indices.len() as u32),
        };
        if !size.is_drawable() {
            return MeshRange::EMPTY;
        }
        let index_count = size.indices;
        let vertex = self.place(gpu, family, vertex_count, None);
        let index = self.place(gpu, PageFamily::Index, index_count, None);
        let mut vertices = std::mem::take(&mut self.upload_vertices);
        let page = self.page(vertex.page).0;
        for start in (0..vertex_count as usize).step_by(UPLOAD_CHUNK_VERTICES) {
            let range = start..(start + UPLOAD_CHUNK_VERTICES).min(vertex_count as usize);
            crate::model::write_shared_vertices(&mut vertices, mesh, range);
            let at = u64::from(vertex.first) + start as u64;
            page.write(gpu, at * family.stride(), bytemuck::cast_slice(&vertices));
        }
        self.upload_vertices = vertices;
        let indices = self.page(index.page).0;
        stream_shared_indices(
            mesh.indices.as_deref(),
            vertex_count,
            vertex.first,
            &mut [0; UPLOAD_CHUNK_INDICES],
            |offset, chunk| {
                let at = u64::from(index.first + offset) * 4;
                indices.write(gpu, at, bytemuck::cast_slice(chunk));
            },
        );
        MeshRange {
            vertex_page: vertex.page,
            first_vertex: vertex.first,
            vertex_count,
            index_page: index.page,
            first_index: index.first,
            index_count,
        }
    }

    /// The GPU mesh for a shared `Arc<Mesh>`, uploading it on first use. It goes to
    /// general pages, or an own page when large, never to a registration's batch
    /// pages: deduplicated by `Arc` identity, it can outlive the model that
    /// registered it.
    pub fn shared(&mut self, gpu: &Gpu, mesh: &Arc<Mesh>) -> u32 {
        let key = Arc::as_ptr(mesh) as usize;
        if let Some(&index) = self.shared.get(&key) {
            return index;
        }
        let range = self.upload_shared(gpu, mesh);
        let (index, _) = self.slots.insert(GpuMesh {
            range,
            bounds: Sphere::from_points(mesh.positions.iter().map(|p| Vec3::from(*p))),
            planar: None,
            source: Some(Arc::downgrade(mesh)),
            users: 0,
        });
        self.shared.insert(key, index);
        index
    }

    /// Upload merged geometry owned by one model, at its reserved placement if it has
    /// one; release it with `release`. Its vertices are gone once the caller drops
    /// them, so whether it is [`planar`](Self::planar) is worked out now if a
    /// double-sided material draws it (`double_sided`).
    pub fn owned(
        &mut self,
        gpu: &Gpu,
        data: &MeshData,
        reserved: MeshPlacement,
        double_sided: bool,
    ) -> u32 {
        let range = self.upload(
            gpu,
            PageFamily::Surface,
            bytemuck::cast_slice(&data.vertices),
            &data.indices,
            reserved,
        );
        let (index, _) = self.slots.insert(GpuMesh {
            range,
            bounds: data.bounds,
            planar: double_sided
                .then(|| planar(data.vertices.iter().map(|v| Vec3::from(v.position)))),
            source: None,
            users: 0,
        });
        index
    }

    /// Upload a model's merged shadow group, at its reserved placement if it has
    /// one; free it with [`free_range`](Self::free_range).
    pub fn shadow(&mut self, gpu: &Gpu, group: &ShadowGroup, reserved: MeshPlacement) -> MeshRange {
        self.upload(
            gpu,
            PageFamily::Shadow,
            bytemuck::cast_slice(&group.vertices),
            &group.indices,
            reserved,
        )
    }

    /// Free a mesh's ranges at once: nothing in the frame being built draws it, and
    /// frames in flight finish before a later write reuses the range (queue order).
    /// A batch or own page that empties is destroyed.
    pub fn free_range(&mut self, range: MeshRange) {
        if range.is_empty() {
            return;
        }
        let ranges = [
            (range.vertex_page, range.first_vertex, range.vertex_count),
            (range.index_page, range.first_index, range.index_count),
        ];
        for (page, first, count) in ranges {
            if self.plan.free(page, first, count) {
                self.pages[page as usize] = None;
            }
        }
    }

    pub fn get(&self, index: u32) -> &GpuMesh {
        self.slots.at(index).expect("live mesh")
    }

    /// Whether every vertex of mesh `index` lies in one plane, worked out on first
    /// asking for a shared mesh (whose caller holds its source while it registers a
    /// model that draws it). A model's own mesh asked about without a double-sided
    /// material at upload counts as not planar.
    pub fn planar(&mut self, index: u32) -> bool {
        let mesh = self.get_mut(index);
        if let Some(planar) = mesh.planar {
            return planar;
        }
        let answer = mesh
            .source
            .as_ref()
            .and_then(Weak::upgrade)
            .is_some_and(|source| planar(source.positions.iter().map(|p| Vec3::from(*p))));
        mesh.planar = Some(answer);
        answer
    }

    pub fn get_mut(&mut self, index: u32) -> &mut GpuMesh {
        self.slots.at_mut(index).expect("live mesh")
    }

    /// A draw class stopped using a mesh. Models come and go mid-round (cover
    /// looks, timber members, falling crowns and boughs), so a mesh that loses its
    /// last user is freed at the next [`collect_released`](Self::collect_released)
    /// rather than lingering until the round resets.
    pub fn remove_user(&mut self, index: u32) {
        let mesh = self.get_mut(index);
        mesh.users -= 1;
        if mesh.users == 0 {
            self.released = true;
        }
    }

    /// Free the shared meshes released since the last call that no caller holds,
    /// then destroy the general pages left empty (`PagePlanner::trim`). The renderer
    /// collects once a frame, before it builds draws, so a page emptied and refilled
    /// within one frame (a model rebuilt in place, or a round reset's old and new
    /// round) stays.
    pub fn collect_released(&mut self) {
        if std::mem::take(&mut self.released) {
            self.collect_unused();
        }
        for page in self.plan.trim() {
            self.pages[page as usize] = None;
        }
    }

    pub fn release(&mut self, index: u32) {
        if let Some(mesh) = self.slots.remove(index) {
            self.free_range(mesh.range);
            if let Some(source) = mesh.source {
                self.shared.remove(&(source.as_ptr() as usize));
            }
        }
    }

    /// Free shared meshes no draw uses and no caller still holds.
    pub fn collect_unused(&mut self) {
        let mut unused = std::mem::take(&mut self.unused);
        unused.extend(
            self.slots
                .iter()
                .filter_map(|(index, mesh)| mesh.unused().then_some(index)),
        );
        for &index in &unused {
            self.release(index);
        }
        unused.clear();
        self.unused = unused;
    }

    pub fn count(&self) -> usize {
        self.slots.len()
    }

    /// Shared meshes that nothing draws and no caller holds, awaiting collection.
    pub fn unused(&self) -> usize {
        self.slots.iter().filter(|(_, mesh)| mesh.unused()).count()
    }

    /// GPU bytes of the mesh pages (merged shadows included): their capacity, which
    /// is what they allocate.
    pub fn bytes(&self) -> u64 {
        self.plan.capacity_bytes()
    }

    /// Page bytes no mesh uses: holes, and the free tails of general pages.
    pub fn slack_bytes(&self) -> u64 {
        self.plan.capacity_bytes() - self.plan.live_bytes()
    }

    pub fn buffers(&self) -> usize {
        self.plan.buffer_count()
    }
}

/// A material's texture slots in binding order: map, bump, emissive, then the
/// effect's extra textures. A material without a bump or emissive map lends that
/// slot to its third or fourth extra texture, which its effect then reads as
/// `bump_texture` or `emissive_texture` (the feature bits that make the standard
/// shading sample them follow the maps alone): four effect textures with no
/// bindings added to every pipeline's layout. The ground effects find the shared
/// noise tile (`effects::ground_noise`) in an emissive slot nothing else fills.
pub(super) fn texture_slots(material: &Material) -> [Option<&TextureRef>; 3 + EXTRA_TEXTURE_SLOTS] {
    let extra = |slot: usize| {
        material
            .extra_textures
            .get(slot)
            .map(|(_, texture)| texture)
    };
    debug_assert!(
        (material.bump_map.is_none() || extra(2).is_none())
            && (material.emissive_map.is_none() || extra(3).is_none())
            && material.extra_textures.len() <= 4,
        "a material's extra textures beyond the second need its bump and emissive slots"
    );
    [
        material.map.as_ref(),
        material.bump_map.as_ref().or(extra(2)),
        material.emissive_map.as_ref().or(extra(3)).or_else(|| {
            ground_noise::uses_ground_noise(material).then(ground_noise::ground_noise_texture)
        }),
        extra(0),
        extra(1),
    ]
}

/// A material's textures and their samplers, in binding order.
pub type MaterialTextures<'a> = [(&'a TextureView, Sampler); 3 + EXTRA_TEXTURE_SLOTS];

pub struct GpuMaterial {
    pub material: Arc<Material>,
    /// Its uniform and textures as the backend binds them.
    pub binding: MaterialBinding,
    pub effect: u16,
    /// Its parts receive the sun's shadow (`MaterialFeatures::RECEIVE_SHADOW`).
    receive_shadow: bool,
    /// The texture store's generation it was bound at.
    generation: u64,
    /// Live draw classes using this material.
    pub users: u32,
}

/// The store's key: an interned material's identity, and whether the parts drawn
/// with it receive the sun's shadow (`MaterialUniform::for_part`).
type MaterialKey = (usize, bool);

#[derive(Default)]
pub struct MaterialStore {
    slots: Slab<GpuMaterial>,
    by_ptr: HashMap<MaterialKey, u32>,
    warned: Vec<&'static str>,
}

/// A material's textures in binding order (map, bump, emissive, then effect extras),
/// with their samplers; the placeholder stands in for one still loading.
fn bound_textures<'a>(
    gpu: &Gpu,
    textures: &'a mut TextureStore,
    material: &Material,
) -> MaterialTextures<'a> {
    let slots = texture_slots(material);
    let samplers = slots.map(|texture| textures.sampler(gpu, texture));
    let textures = &*textures;
    let mut samplers = samplers.into_iter();
    slots.map(|texture| {
        let sampler = samplers.next().expect("one sampler per slot");
        (textures.view(texture), sampler)
    })
}

impl MaterialStore {
    /// The GPU material for an interned material drawn on parts that do or do not
    /// `receive_shadow`, creating it on first use.
    pub fn get_or_create(
        &mut self,
        gpu: &Gpu,
        textures: &mut TextureStore,
        effects: &EffectRegistry,
        material: &Arc<Material>,
        receive_shadow: bool,
    ) -> u32 {
        let key = (Arc::as_ptr(material) as usize, receive_shadow);
        if let Some(&index) = self.by_ptr.get(&key) {
            return index;
        }
        for texture in texture_slots(material).into_iter().flatten() {
            textures.request(texture);
        }
        let effect = match &material.effect {
            Effect::None => 0,
            Effect::Custom { name, params } => effects.id_for(name, params).unwrap_or_else(|| {
                if !self.warned.contains(name) {
                    self.warned.push(name);
                    let warning = format!("Unknown material effect `{name}`; drawing without it");
                    #[cfg(target_arch = "wasm32")]
                    web_sys::console::warn_1(&warning.into());
                    #[cfg(not(target_arch = "wasm32"))]
                    eprintln!("{warning}");
                }
                0
            }),
        };
        let generation = textures.generation;
        let bound = bound_textures(gpu, textures, material);
        let sharing = if effects.get(effect).is_some_and(|e| e.shares_hooks()) {
            effect
        } else {
            0
        };
        let uniform = MaterialUniform::for_part(material, receive_shadow, sharing);
        let entry = GpuMaterial {
            material: material.clone(),
            binding: MaterialBinding::new(gpu, &uniform, bound),
            effect,
            receive_shadow,
            generation,
            users: 0,
        };
        let (index, _) = self.slots.insert(entry);
        self.by_ptr.insert(key, index);
        index
    }

    /// Rebind materials whose textures arrived, or were replaced, since they were
    /// bound: a replaced texture (a generated image supplied again) destroys the old
    /// one, which an already loaded material still names.
    pub fn refresh(&mut self, gpu: &Gpu, textures: &mut TextureStore) {
        for entry in self.slots.iter_mut() {
            if entry.generation != textures.generation {
                let generation = textures.generation;
                let bound = bound_textures(gpu, textures, &entry.material);
                entry.binding.rebind(gpu, bound);
                entry.generation = generation;
            }
        }
    }

    pub fn get(&self, index: u32) -> &GpuMaterial {
        self.slots.at(index).expect("live material")
    }

    /// A live material drawn with effect `effect` (a bake's source).
    pub fn with_effect(&self, effect: u16) -> Option<u32> {
        self.slots
            .iter()
            .find(|(_, entry)| entry.effect == effect)
            .map(|(index, _)| index)
    }

    pub fn get_mut(&mut self, index: u32) -> &mut GpuMaterial {
        self.slots.at_mut(index).expect("live material")
    }

    /// Free materials no draw uses and nobody but the store and the interner holds.
    pub fn collect_unused(&mut self) {
        // A material drawn both with and without shadows has two entries, each
        // holding it.
        let mut held: HashMap<usize, usize> = HashMap::new();
        for (_, entry) in self.slots.iter() {
            *held
                .entry(Arc::as_ptr(&entry.material) as usize)
                .or_default() += 1;
        }
        let unused: Vec<u32> = self
            .slots
            .iter()
            .filter(|(_, entry)| {
                let ptr = Arc::as_ptr(&entry.material) as usize;
                entry.users == 0 && Arc::strong_count(&entry.material) <= 1 + held[&ptr]
            })
            .map(|(index, _)| index)
            .collect();
        for index in unused {
            // Dropping the binding destroys its uniform buffer.
            let entry = self.slots.remove(index).expect("checked");
            self.by_ptr
                .remove(&(Arc::as_ptr(&entry.material) as usize, entry.receive_shadow));
        }
    }

    pub fn count(&self) -> usize {
        self.slots.len()
    }
}
