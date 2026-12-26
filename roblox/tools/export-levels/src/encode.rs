//! Packs baked meshes into the compact binary the Roblox port's `MeshData` decodes.
//! Positions, normals and colours are separate tables that triangle corners index, as
//! an EditableMesh stores them, so flat shading and vertex colours cost no duplicated
//! positions. Little endian:
//!
//! - u32 counts of positions, normals, colours, UVs and triangles; the colours'
//!   count has its top bit set when the chunk is see-through (`native::SEE_THROUGH`)
//! - f32 × 3 bounds minimum, f32 × 3 quantization step (metres)
//! - f32 × 2 UV minimum, f32 × 2 UV step
//! - u16 × 3 per position: `min + q * step`
//! - i8 × 3 per normal: normal × 127
//! - u8 × 3 per colour: sRGB, or u8 × 4 in a see-through chunk: sRGB and opacity
//! - u16 × 2 per UV: `uv_min + q * uv_step` (Roblox's UVs, `v` down)
//! - per triangle, counter-clockwise from the front: three position indices (u16),
//!   three normal indices, three colour indices and, when the chunk has UVs, three UV
//!   indices, each u8 when its table has at most 256 entries, else u16
//!
//! A chunk samples one image (`Meshes/Images`), which its entry names. Images are
//! their sRGB bytes, rows from the top, RGB or RGBA.
//!
//! A group's chunks lie one after another in a binary model (`Group::write`), which
//! the place keeps in ServerStorage: only the server builds meshes, so clients never
//! download the bytes, only the small module that indexes them.

use std::fmt::Write;
use std::path::{Path, PathBuf};

use glam::{DMat4, DVec2, DVec3};
use rbx_dom_weak::types::{Attributes, BinaryString, Variant};
use rbx_dom_weak::{InstanceBuilder, WeakDom};

use crate::bake::{Baked, Image, Piece, linear_to_srgb};

/// Indexes values by their exact bytes, in first-seen order.
struct Table<K: std::hash::Hash + Eq + Copy> {
    index: std::collections::HashMap<K, u32>,
    values: Vec<K>,
}

impl<K: std::hash::Hash + Eq + Copy> Table<K> {
    fn new() -> Self {
        Table {
            index: std::collections::HashMap::new(),
            values: Vec::new(),
        }
    }

    fn add(&mut self, key: K) -> u32 {
        let next = self.values.len() as u32;
        *self.index.entry(key).or_insert_with(|| {
            self.values.push(key);
            next
        })
    }
}

fn push_index(out: &mut Vec<u8>, index: u32, wide: bool) {
    if wide {
        out.extend((index as u16).to_le_bytes());
    } else {
        out.push(index as u8);
    }
}

pub fn encode(mesh: &Baked) -> Vec<u8> {
    encode_indices(mesh, &mesh.indices)
}

// Keep the original position and UV quantization grids when compacting a mesh.
pub fn encode_indices(mesh: &Baked, indices: &[u32]) -> Vec<u8> {
    let mut min = DVec3::splat(f64::INFINITY);
    let mut max = DVec3::splat(f64::NEG_INFINITY);
    for p in &mesh.positions {
        min = min.min(*p);
        max = max.max(*p);
    }
    let step = ((max - min) / 65535.0).max(DVec3::splat(1e-6));
    let see_through = mesh.textures.first() == Some(&crate::native::SEE_THROUGH);
    // Foam draws through its lace tile, so its triangles keep their UVs.
    let textured = mesh.textures.first().is_some_and(|&t| t != 0);
    let mut uv_min = DVec2::splat(f64::INFINITY);
    let mut uv_max = DVec2::splat(f64::NEG_INFINITY);
    if textured {
        for &i in &mesh.indices {
            uv_min = uv_min.min(mesh.uvs[i as usize]);
            uv_max = uv_max.max(mesh.uvs[i as usize]);
        }
    } else {
        uv_min = DVec2::ZERO;
        uv_max = DVec2::ZERO;
    }
    let uv_step = ((uv_max - uv_min) / 65535.0).max(DVec2::splat(1e-6));
    let mut uvs = Table::new();
    let mut corner_uvs = Vec::new();
    let mut positions = Table::new();
    let mut normals = Table::new();
    let mut colors = Table::new();
    let mut corners = Vec::with_capacity(indices.len());
    for &i in indices {
        let i = i as usize;
        let q = ((mesh.positions[i] - min) / step)
            .round()
            .clamp(DVec3::ZERO, DVec3::splat(65535.0));
        let n = (mesh.normals[i] * 127.0)
            .round()
            .clamp(DVec3::splat(-127.0), DVec3::splat(127.0));
        let byte = |v: f64| (linear_to_srgb(v).clamp(0.0, 1.0) * 255.0).round() as u8;
        let c = crate::native::under_material(
            mesh.textures.first().copied().unwrap_or(0),
            mesh.colors[i],
        );
        if textured {
            let q = ((mesh.uvs[i] - uv_min) / uv_step)
                .round()
                .clamp(DVec2::ZERO, DVec2::splat(65535.0));
            corner_uvs.push(uvs.add([q.x as u16, q.y as u16]));
        }
        corners.push((
            positions.add([q.x as u16, q.y as u16, q.z as u16]),
            normals.add([n.x as i8, n.y as i8, n.z as i8]),
            colors.add([
                byte(c.x),
                byte(c.y),
                byte(c.z),
                if see_through {
                    (mesh.alpha(i).clamp(0.0, 1.0) * 255.0).round() as u8
                } else {
                    255
                },
            ]),
        ));
    }
    assert!(
        positions.values.len() <= 65535,
        "a chunk holds at most 65535 positions"
    );
    assert!(normals.values.len() <= 65535 && colors.values.len() <= 65535);
    assert!(uvs.values.len() <= 65535);
    let mut out = Vec::new();
    for count in [
        positions.values.len(),
        normals.values.len(),
        colors.values.len() | if see_through { 1 << 31 } else { 0 },
        uvs.values.len(),
        indices.len() / 3,
    ] {
        out.extend((count as u32).to_le_bytes());
    }
    for v in [
        min.x, min.y, min.z, step.x, step.y, step.z, uv_min.x, uv_min.y, uv_step.x, uv_step.y,
    ] {
        out.extend((v as f32).to_le_bytes());
    }
    for p in &positions.values {
        for v in p {
            out.extend(v.to_le_bytes());
        }
    }
    for n in &normals.values {
        out.extend([n[0] as u8, n[1] as u8, n[2] as u8]);
    }
    for c in &colors.values {
        out.extend(if see_through { &c[..] } else { &c[..3] });
    }
    for uv in &uvs.values {
        for v in uv {
            out.extend(v.to_le_bytes());
        }
    }
    let wide_normals = normals.values.len() > 256;
    let wide_colors = colors.values.len() > 256;
    let wide_uvs = uvs.values.len() > 256;
    for (t, tri) in corners.as_chunks::<3>().0.iter().enumerate() {
        for corner in tri {
            out.extend((corner.0 as u16).to_le_bytes());
        }
        for corner in tri {
            push_index(&mut out, corner.1, wide_normals);
        }
        for corner in tri {
            push_index(&mut out, corner.2, wide_colors);
        }
        if textured {
            for &uv in &corner_uvs[t * 3..t * 3 + 3] {
                push_index(&mut out, uv, wide_uvs);
            }
        }
    }
    out
}

/// A chunk's bytes read back as `MeshData` reads them into an EditableMesh: positions
/// in metres in its piece's frame, unit normals, linear colours with opacity and UVs,
/// as a vertex per distinct corner (an EditableMesh keeps those tables apart; glTF
/// wants one index per vertex).
pub fn decode(data: &[u8], id: usize) -> crate::gltf::Chunk<'static> {
    let u32_at = |at: usize| u32::from_le_bytes(data[at..at + 4].try_into().unwrap());
    let f32_at = |at: usize| f32::from_le_bytes(data[at..at + 4].try_into().unwrap()) as f64;
    let u16_at = |at: usize| u16::from_le_bytes(data[at..at + 2].try_into().unwrap()) as usize;
    let position_count = u32_at(0) as usize;
    let normal_count = u32_at(4) as usize;
    let raw_colors = u32_at(8);
    let see_through = raw_colors & 0x8000_0000 != 0;
    let color_count = (raw_colors & 0x7fff_ffff) as usize;
    let uv_count = u32_at(12) as usize;
    let triangles = u32_at(16) as usize;
    let min = [f32_at(20), f32_at(24), f32_at(28)];
    let step = [f32_at(32), f32_at(36), f32_at(40)];
    let (min_u, min_v, step_u, step_v) = (f32_at(44), f32_at(48), f32_at(52), f32_at(56));
    let mut at = 60;
    let mut positions = Vec::with_capacity(position_count);
    for _ in 0..position_count {
        positions.push([0, 1, 2].map(|k| (min[k] + u16_at(at + k * 2) as f64 * step[k]) as f32));
        at += 6;
    }
    let mut normals = Vec::with_capacity(normal_count);
    for _ in 0..normal_count {
        let n = DVec3::new(
            data[at] as i8 as f64,
            data[at + 1] as i8 as f64,
            data[at + 2] as i8 as f64,
        );
        let n = if n.length() > 0.0 {
            n.normalize()
        } else {
            DVec3::Y
        };
        normals.push([n.x as f32, n.y as f32, n.z as f32]);
        at += 3;
    }
    let mut colors = Vec::with_capacity(color_count);
    for _ in 0..color_count {
        // Kept in sRGB, though glTF's COLOR_0 is linear: Roblox's importer takes vertex
        // colours as sRGB (as EditableMesh's AddColor does), and linear ones drew the
        // uploaded tanks far too dark.
        let linear = |b: u8| (b as f64 / 255.0) as f32;
        let alpha = if see_through {
            data[at + 3] as f32 / 255.0
        } else {
            1.0
        };
        colors.push([
            linear(data[at]),
            linear(data[at + 1]),
            linear(data[at + 2]),
            alpha,
        ]);
        at += if see_through { 4 } else { 3 };
    }
    let mut uvs = Vec::with_capacity(uv_count);
    for _ in 0..uv_count {
        uvs.push([
            (min_u + u16_at(at) as f64 * step_u) as f32,
            (min_v + u16_at(at + 2) as f64 * step_v) as f32,
        ]);
        at += 4;
    }
    let width = |count: usize| if count > 256 { 2 } else { 1 };
    let index = |at: usize, wide: usize| {
        if wide == 2 {
            u16_at(at)
        } else {
            data[at] as usize
        }
    };
    let (nw, cw, uw) = (width(normal_count), width(color_count), width(uv_count));
    let mut vertex_of: std::collections::HashMap<[usize; 4], u32> = Default::default();
    let mut out = crate::gltf::Chunk {
        id,
        positions: Vec::new(),
        normals: Vec::new(),
        colors: Vec::new(),
        uvs: (uv_count > 0).then(Vec::new),
        see_through,
        indices: Vec::with_capacity(triangles * 3),
        image: None,
    };
    for _ in 0..triangles {
        let corner_positions = [0, 1, 2].map(|k| u16_at(at + k * 2));
        at += 6;
        let corner_normals = [0, 1, 2].map(|k| index(at + k * nw, nw));
        at += 3 * nw;
        let corner_colors = [0, 1, 2].map(|k| index(at + k * cw, cw));
        at += 3 * cw;
        let corner_uvs = if uv_count > 0 {
            let uv = [0, 1, 2].map(|k| index(at + k * uw, uw));
            at += 3 * uw;
            uv
        } else {
            [usize::MAX; 3]
        };
        for k in 0..3 {
            let key = [
                corner_positions[k],
                corner_normals[k],
                corner_colors[k],
                corner_uvs[k],
            ];
            let next = out.positions.len() as u32;
            let vertex = *vertex_of.entry(key).or_insert_with(|| {
                out.positions.push(positions[key[0]]);
                out.normals.push(normals[key[1]]);
                out.colors.push(colors[key[2]]);
                if let Some(list) = &mut out.uvs {
                    list.push(uvs[key[3]]);
                }
                next
            });
            out.indices.push(vertex);
        }
    }
    assert_eq!(at, data.len(), "chunk {id} decodes to its size");
    out
}

/// A Luau table literal of 12 CFrame components (position then rotation rows) for a
/// transform without scale.
pub fn cframe(matrix: DMat4) -> String {
    let (_, rotation, translation) = matrix.to_scale_rotation_translation();
    let r = glam::DMat3::from_quat(rotation);
    let n = |v: f64| {
        let v = if v.abs() < 1e-9 { 0.0 } else { v };
        format!("{}", (v * 1e6).round() / 1e6)
    };
    format!(
        "{{ {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {} }}",
        n(translation.x),
        n(translation.y),
        n(translation.z),
        n(r.x_axis.x),
        n(r.y_axis.x),
        n(r.z_axis.x),
        n(r.x_axis.y),
        n(r.y_axis.y),
        n(r.z_axis.y),
        n(r.x_axis.z),
        n(r.y_axis.z),
        n(r.z_axis.z),
    )
}

/// The most triangles a chunk holds. Roblox caps an EditableMesh at 20,000 triangles
/// and 60,000 vertices (create.roblox.com, `EditableMesh` "Limitations") and decimates
/// an imported mesh past 20,000 ("Mesh requirements": "Individual meshes can not exceed
/// 20,000 triangles"), so a chunk stays under both.
pub const MAX_TRIANGLES: usize = 19_000;

/// The most bytes one page of a group's binary holds. Each page is a binary string
/// attribute (`Bytes`) on its own Folder; Roblox caps attribute values far below a
/// group's size.
pub const PAGE_BYTES: usize = 1 << 20;
/// A script's `Source`, which Studio's sync sets, takes fewer characters than this.
pub const MAX_SCRIPT: usize = 200_000;

/// `value` as Luau reads it, without the zero before its point: a big group's thousands of
/// bounds have to fit in one script (`MAX_SCRIPT`).
fn short(value: f64) -> String {
    let text = value.to_string();
    match text.strip_prefix('-') {
        Some(size) if size.starts_with("0.") => format!("-{}", &size[1..]),
        None if text.starts_with("0.") => text[1..].to_string(),
        _ => text,
    }
}

/// Where an export goes: the Luau modules (models and chunk indexes, which replicate)
/// and the binary models (the chunks' bytes, which the server alone reads).
pub struct Output {
    pub modules: PathBuf,
    pub bytes: PathBuf,
}

/// A translated house body keeps the same quantization grid spacing, vertices,
/// corner attributes, indices and material. Only the three f32s of its origin may
/// differ. Match the exported box dimensions too, since Roblox sizes the part by them.
#[derive(PartialEq, Eq, Hash)]
struct BodyShape<'a> {
    image: u16,
    dimensions: [u64; 3],
    counts: &'a [u8],
    grid_and_mesh: &'a [u8],
}

impl<'a> BodyShape<'a> {
    fn new(bytes: &'a [u8], image: u16, dimensions: [f64; 3]) -> Self {
        Self {
            image,
            dimensions: dimensions.map(f64::to_bits),
            counts: &bytes[..20],
            grid_and_mesh: &bytes[32..],
        }
    }
}

/// One generated mesh group: a module `<name>.luau` that holds the models and each
/// chunk's place in the group's bytes, and `<name>.rbxm`, a Folder of pages holding
/// those bytes, which the place keeps as ServerStorage.MeshBytes.<name>.
pub struct Group {
    what: String,
    /// Every chunk's bytes, one after another.
    bytes: Vec<u8>,
    /// Per chunk, its offset and size in `bytes` and its image (0 for none).
    chunks: Vec<(usize, usize, u16)>,
    /// Chunk ids by their encoding and image, so a mesh repeated across models is
    /// stored once.
    seen: std::collections::HashMap<(Vec<u8>, u16), usize>,
    /// Chunks that hold data rather than a mesh (clones' placements), by id.
    data: std::collections::BTreeSet<usize>,
    /// Single-chunk house bodies eligible to clone an earlier uploaded part.
    pub single_bodies: std::collections::BTreeSet<usize>,
    /// The chunk each timber member draws with instead of its own (`grains`), by id.
    pub grains: std::collections::BTreeMap<usize, usize>,
    /// The `models` table's Luau.
    pub models: String,
    /// The `instances` table's Luau (`instancing::write`), if the group places clones.
    pub instances: Option<String>,
    /// The `labels` table's Luau (`labels::luau`), if the group paints lettering.
    pub labels: Option<String>,
}

/// FNV-1a of `bytes` as hex: names a group's binary, so the server can tell whether
/// the place holds the bytes its module indexes, and a sync whether to send them.
pub fn hash(bytes: &[u8]) -> String {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for &b in bytes {
        h ^= b as u64;
        h = h.wrapping_mul(0x0100_0000_01b3);
    }
    format!("{h:016x}")
}

impl Group {
    pub fn new(what: &str) -> Group {
        Group {
            what: what.into(),
            bytes: Vec::new(),
            chunks: Vec::new(),
            seen: std::collections::HashMap::new(),
            data: std::collections::BTreeSet::new(),
            single_bodies: std::collections::BTreeSet::new(),
            grains: std::collections::BTreeMap::new(),
            models: String::new(),
            instances: None,
            labels: None,
        }
    }

    /// Stores bytes that are not a mesh (`MeshData.prepare` builds nothing of them)
    /// and returns their 1-based chunk id.
    pub fn data(&mut self, bytes: Vec<u8>) -> usize {
        let id = self.store(bytes, 0);
        self.data.insert(id);
        id
    }

    /// Stores one chunk's mesh and returns its 1-based id.
    pub fn chunk(&mut self, mesh: &Baked, pack: fn(&Baked) -> Vec<u8>) -> usize {
        self.store(pack(mesh), mesh.textures.first().copied().unwrap_or(0))
    }

    /// Stores bytes as a chunk sampling `image` and returns its 1-based id.
    pub fn store(&mut self, bytes: Vec<u8>, image: u16) -> usize {
        let key = (bytes, image);
        if let Some(&id) = self.seen.get(&key) {
            return id;
        }
        self.chunks.push((self.bytes.len(), key.0.len(), image));
        self.bytes.extend_from_slice(&key.0);
        self.seen.insert(key, self.chunks.len());
        self.chunks.len()
    }

    /// A second presentation of existing body geometry must use the same decoded
    /// vertices as the individual pieces, including their quantization.
    pub fn body(&self, id: usize) -> (u16, crate::gltf::Chunk<'static>) {
        let (at, size, image) = self.chunks[id - 1];
        (image, decode(&self.bytes[at..at + size], id))
    }

    pub fn bodies_hash(&self) -> String {
        assert!(self.data.is_empty());
        hash(&self.bytes)
    }

    /// Writes the group `name` into `out`, replacing what an earlier export left there
    /// (the former module folder of base64 data modules included).
    pub fn write(mut self, out: &Output, name: &str) {
        let folder = out.modules.join(name);
        if folder.is_dir() {
            std::fs::remove_dir_all(&folder).unwrap();
        }
        std::fs::create_dir_all(&out.modules).unwrap();
        std::fs::create_dir_all(&out.bytes).unwrap();
        let data_bytes = self.data_first();
        let hash = hash(&self.bytes);
        let mut module = format!(
            "--!strict\n\
             -- GENERATED by roblox/tools/export-levels from crates/core's models: do not edit.\n\
             -- {} Each model is a list of pieces: a name, its parent piece's index, its rest\n\
             -- frame in the parent's (metres, CFrame components) and mesh chunk ids. `chunks`\n\
             -- gives each chunk's byte offset and size in the group's binary, the image it\n\
             -- samples or material it draws with, and its bounds (metres); `data` marks bytes\n\
             -- that are no mesh. The binary is build/meshes/{name}.rbxm, which the place keeps\n\
             -- as ServerStorage.MeshBytes.{name}: pages of `pageBytes` whose Folder's `Hash`\n\
             -- attribute matches `hash` when the two are in step. The same meshes are\n\
             -- build/models/{name}.glb, one node `c<id>` per mesh chunk, for upload; the data\n\
             -- chunks come first, and build/meshes/{name}.data.rbxm holds them alone for an\n\
             -- uploaded group's place.\n\n\
             return {{\n\tscript = script,\n\thash = \"{hash}\",\n\tpageBytes = {PAGE_BYTES},\n\tchunks = {{\n",
            self.what
        );
        let mut gltf_chunks = Vec::new();
        let mut templates = std::collections::HashMap::new();
        for (id, &(at, size, image)) in self.chunks.iter().enumerate() {
            write!(module, "\t\t{{ {at}, {size}").unwrap();
            if self.data.contains(&(id + 1)) {
                module.push_str(", data = true");
                module.push_str(" },\n");
                continue;
            }
            if let Some(material) = crate::native::name(image) {
                write!(module, ", material = \"{material}\"").unwrap();
            } else if image != 0 && image != crate::native::SEE_THROUGH {
                write!(module, ", image = {image}").unwrap();
            }
            let bytes = &self.bytes[at..at + size];
            let chunk = decode(bytes, id + 1);
            if chunk.see_through {
                module.push_str(", seeThrough = true");
            }
            // The chunk's vertex bounds (metres, the port's frame), where an uploaded
            // copy's part goes and how big it is.
            let (center, extent) = chunk.bounds();
            let round = |v: f64| {
                let v = (v * 1e4).round() / 1e4;
                if v == 0.0 { 0.0 } else { v }
            };
            let dimensions = extent.to_array().map(round);
            if matches!(name, "Bodies_Village" | "Bodies_Neighborhood")
                && self.single_bodies.contains(&(id + 1))
            {
                // Keep the original bytes and GLB node for fallback. Every template
                // points directly to the first occurrence, never to another alias.
                let shape = BodyShape::new(bytes, image, dimensions);
                let first = *templates.entry(shape).or_insert(id + 1);
                if first != id + 1 {
                    write!(module, ", template = {first}").unwrap();
                }
            }
            if let Some(board) = self.grains.get(&(id + 1)) {
                write!(module, ", grain = {board}").unwrap();
            }
            write!(
                module,
                ", box = {{{},{},{},{},{},{}}}",
                short(round(center.x)),
                short(round(center.y)),
                short(round(center.z)),
                short(dimensions[0]),
                short(dimensions[1]),
                short(dimensions[2])
            )
            .unwrap();
            module.push_str(" },\n");
            // No texture: the port textures an uploaded part from the place's own images
            // (`MeshData` dress), since Roblox's processed copies drew some wrongly. The
            // chunk keeps its UVs for them.
            gltf_chunks.push(crate::gltf::Chunk {
                image: None,
                ..chunk
            });
        }
        if !gltf_chunks.is_empty() {
            // The group as one scene to upload as a Roblox model (`gltf::scene`).
            let models = out.bytes.with_file_name("models");
            std::fs::create_dir_all(&models).unwrap();
            let glb = crate::gltf::scene(&gltf_chunks, &[]);
            std::fs::write(models.join(format!("{name}.glb")), glb).unwrap();
        }
        module.push_str("\t},\n\tmodels = ");
        module.push_str(&self.models);
        if let Some(instances) = &self.instances {
            // Clones of shared meshes: each entry's chunks, placed and coloured by the
            // data chunk `placements` (`instancing.rs`, `MeshData.placements`).
            module.push_str(",\n\tinstances = ");
            module.push_str(instances);
        }
        if let Some(labels) = &self.labels {
            // Lettering the port writes as text (`labels.rs`, `MapVisuals.placeScenery`).
            module.push_str(",\n\tlabels = ");
            module.push_str(labels);
        }
        module.push_str(",\n}\n");
        assert!(module.len() < MAX_SCRIPT, "{name} is too long a script");
        std::fs::write(out.modules.join(format!("{name}.luau")), module).unwrap();
        write_pages(
            &out.bytes.join(format!("{name}.rbxm")),
            name,
            &hash,
            &self.bytes,
        );
        // The data chunks alone, which an uploaded group still reads from the place
        // (its placements): the first pages of the binary, cut where the data ends.
        let data_path = out.bytes.join(format!("{name}.data.rbxm"));
        if data_bytes > 0 && data_bytes < self.bytes.len() {
            write_pages(&data_path, name, &hash, &self.bytes[..data_bytes]);
        } else if data_path.exists() {
            std::fs::remove_file(&data_path).unwrap();
        }
    }

    /// Moves the data chunks to the front of the binary, keeping every chunk's id, and
    /// returns how many bytes they take.
    fn data_first(&mut self) -> usize {
        let order = (1..=self.chunks.len())
            .filter(|id| self.data.contains(id))
            .chain((1..=self.chunks.len()).filter(|id| !self.data.contains(id)));
        let mut bytes = Vec::with_capacity(self.bytes.len());
        let mut chunks = self.chunks.clone();
        for id in order {
            let (at, size, _) = self.chunks[id - 1];
            chunks[id - 1].0 = bytes.len();
            bytes.extend_from_slice(&self.bytes[at..at + size]);
        }
        self.bytes = bytes;
        self.chunks = chunks;
        self.data.iter().map(|&id| self.chunks[id - 1].1).sum()
    }
}

/// Writes `bytes` as a binary model: a Folder `name` (attribute `Hash`) whose children
/// `P001`, `P002`, ... each carry up to `PAGE_BYTES` of them as a binary string
/// attribute `Bytes`. Attributes keep arbitrary bytes both in Roblox and in the
/// rbx-dom tools (Rojo, Lune), which read a non-UTF-8 string property lossily.
fn write_pages(path: &Path, name: &str, hash: &str, bytes: &[u8]) {
    let mut attributes = Attributes::new();
    attributes.insert("Hash".into(), Variant::String(hash.into()));
    let mut root = InstanceBuilder::new("Folder")
        .with_name(name)
        .with_property("Attributes", attributes);
    for (i, page) in bytes.chunks(PAGE_BYTES).enumerate() {
        let mut attributes = Attributes::new();
        attributes.insert(
            "Bytes".into(),
            Variant::BinaryString(BinaryString::from(page.to_vec())),
        );
        root.add_child(
            InstanceBuilder::new("Folder")
                .with_name(format!("P{:03}", i + 1))
                .with_property("Attributes", attributes),
        );
    }
    let dom = WeakDom::new(root);
    let file = std::io::BufWriter::new(std::fs::File::create(path).unwrap());
    rbx_binary::to_writer(file, &dom, &[dom.root_ref()]).unwrap();
}

/// Writes one model's pieces as a Luau table literal at `indent`, storing their
/// meshes in `group` (`model_with` returns their chunk ids).
pub fn model(group: &mut Group, out: &mut String, pieces: &[Piece], indent: &str) {
    model_with(group, out, pieces, indent, encode);
}

pub fn model_with(
    group: &mut Group,
    out: &mut String,
    pieces: &[Piece],
    indent: &str,
    pack: fn(&Baked) -> Vec<u8>,
) -> Vec<usize> {
    let mut ids = Vec::new();
    out.push_str("{\n");
    for piece in pieces {
        write!(
            out,
            "{indent}\t{{ name = {:?}, parent = {}, cframe = {}, chunks = {{",
            piece.name,
            piece
                .parent
                .map_or("nil".to_string(), |p| (p + 1).to_string()),
            cframe(piece.local)
        )
        .unwrap();
        for chunk in piece.mesh.chunks(MAX_TRIANGLES) {
            let id = group.chunk(&chunk, pack);
            ids.push(id);
            write!(out, " {id},").unwrap();
        }
        out.push_str(" }");
        if piece.stretch != DVec3::ONE {
            let s = piece.stretch;
            write!(out, ", scale = {{ {:.5}, {:.5}, {:.5} }}", s.x, s.y, s.z).unwrap();
        }
        out.push_str(if piece.hidden {
            ", hidden = true },\n"
        } else {
            " },\n"
        });
    }
    write!(out, "{indent}}}").unwrap();
    ids
}

/// The longest side Roblox draws an uploaded image at: it scales larger ones down.
const UPLOADED_IMAGE_SIZE: usize = 1024;

/// `pixels` as a PNG, the smallest of its row filters' choice, none and, for few enough
/// colours, a palette (the ground images).
pub fn png(pixels: &[u8], width: usize, height: usize, color: image::ExtendedColorType) -> Vec<u8> {
    use image::ImageEncoder;
    use image::codecs::png::{CompressionType, FilterType, PngEncoder};
    [FilterType::Adaptive, FilterType::NoFilter]
        .into_iter()
        .map(|filter| {
            let mut file = Vec::new();
            PngEncoder::new_with_quality(&mut file, CompressionType::Best, filter)
                .write_image(pixels, width as u32, height as u32, color)
                .expect("encode a png");
            file
        })
        .chain(
            (color == image::ExtendedColorType::Rgb8)
                .then(|| crate::palette::png(pixels, width, height))
                .flatten(),
        )
        .min_by_key(Vec::len)
        .expect("two encodings")
}

/// Each image's `png`, in order, encoded on all the machine's threads.
fn pngs_of(images: &[(String, Image)]) -> Vec<Vec<u8>> {
    let next = std::sync::atomic::AtomicUsize::new(0);
    let files = std::sync::Mutex::new(vec![Vec::new(); images.len()]);
    let threads = std::thread::available_parallelism().map_or(4, |n| n.get());
    std::thread::scope(|scope| {
        for _ in 0..threads.min(images.len()) {
            scope.spawn(|| {
                loop {
                    let at = next.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                    let Some((_, image)) = images.get(at) else {
                        break;
                    };
                    let color = if image.channels == 4 {
                        image::ExtendedColorType::Rgba8
                    } else {
                        image::ExtendedColorType::Rgb8
                    };
                    let file = png(&image.pixels, image.width, image.height, color);
                    files.lock().unwrap()[at] = file;
                }
            });
        }
    });
    files.into_inner().unwrap()
}

/// Writes every image the meshes sample as the group `Images`: each image's bytes are
/// a chunk, and `models` lists its name, chunk, size, channels and hash. Each is also
/// written as `build/images/<name>.png`, with `build/images/index.json` giving their
/// hashes, for `roblox/tools/upload-images.ts` to upload. Most matching uploads
/// use Roblox's CDN. Keep the armor pixels for every opening tank, and keep the
/// shared field atlases for the reserved Neighborhood opening.
pub fn images(out: &Output, images: &[(String, Image)], uploads: Option<&Path>) {
    let uploaded = uploaded_images(uploads);
    let pngs = out.bytes.with_file_name("images");
    if pngs.is_dir() {
        std::fs::remove_dir_all(&pngs).unwrap();
    }
    std::fs::create_dir_all(&pngs).unwrap();
    let mut group = Group::new("The textures the meshes sample, by image id.");
    let mut models = String::from("{\n");
    let mut index = serde_json::Map::new();
    for ((name, image), file) in images.iter().zip(pngs_of(images)) {
        assert!(
            image.width.max(image.height) <= UPLOADED_IMAGE_SIZE,
            "{name} is {}x{}, more than Roblox draws an uploaded image at",
            image.width,
            image.height
        );
        let mut keyed =
            format!("{}x{}x{}:", image.width, image.height, image.channels).into_bytes();
        keyed.extend_from_slice(&image.pixels);
        let image_hash = hash(&keyed);
        write!(models, "\t\t{{ name = {name:?}, ").unwrap();
        let opening_armor = name == "textures_tanks_armor_wear";
        let reserved_neighborhood = matches!(
            name.as_str(),
            "textures_trees_atlas"
                | "textures_trees_atlas_opaque"
                | "textures_houses_solar"
                | "textures_pickups_atlas"
        );
        if opening_armor || reserved_neighborhood || uploaded.get(name) != Some(&image_hash) {
            let chunk = group.data(image.pixels.clone());
            write!(models, "chunk = {chunk}, ").unwrap();
        }
        if opening_armor {
            models.push_str("preferEmbedded = true, ");
        }
        if reserved_neighborhood {
            models.push_str("preferReservedNeighborhood = true, ");
        }
        writeln!(
            models,
            "width = {}, height = {}, channels = {}, hash = \"{image_hash}\" }},",
            image.width, image.height, image.channels
        )
        .unwrap();
        std::fs::write(pngs.join(format!("{name}.png")), file).unwrap();
        index.insert(name.clone(), serde_json::json!({ "hash": image_hash }));
    }
    models.push_str("\t}");
    group.models = models;
    group.write(out, "Images");
    std::fs::write(
        pngs.join("index.json"),
        serde_json::to_string_pretty(&index).unwrap() + "\n",
    )
    .unwrap();
}

/// The hash each uploaded image was uploaded from, by name, from the upload manifest.
fn uploaded_images(uploads: Option<&Path>) -> std::collections::HashMap<String, String> {
    let Some(text) = uploads.and_then(|path| std::fs::read_to_string(path).ok()) else {
        return Default::default();
    };
    let manifest: serde_json::Value = serde_json::from_str(&text).unwrap();
    manifest["images"]
        .as_object()
        .into_iter()
        .flatten()
        .filter(|(_, entry)| entry["imageId"].is_string())
        .filter_map(|(name, entry)| Some((name.clone(), entry["hash"].as_str()?.to_string())))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn body_shape_ignores_only_translation() {
        let mut mesh = Baked {
            positions: vec![DVec3::ZERO, DVec3::X, DVec3::Y],
            normals: vec![DVec3::Z; 3],
            colors: vec![DVec3::ONE; 3],
            indices: vec![0, 1, 2],
            ..Baked::default()
        };
        let bytes = encode(&mesh);
        let size = [1.0, 1.0, 0.0];
        let shape = BodyShape::new(&bytes, 0, size);
        for p in &mut mesh.positions {
            *p += DVec3::new(3.0, -2.0, 1.0);
        }
        let shifted = encode(&mesh);
        assert_ne!(shifted, bytes);
        assert!(shape == BodyShape::new(&shifted, 0, size));
        assert!(shape != BodyShape::new(&shifted, 1, size));
        assert!(shape != BodyShape::new(&shifted, 0, [1.0001, 1.0, 0.0]));

        // Even one bit of scale, colour, normal, UV or index data must disqualify it.
        let mut changed = shifted;
        for i in (0..20).chain(32..changed.len()) {
            changed[i] ^= 1;
            assert!(shape != BodyShape::new(&changed, 0, size), "byte {i}");
            changed[i] ^= 1;
        }
    }
}
