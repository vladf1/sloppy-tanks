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
    let mut min = DVec3::splat(f64::INFINITY);
    let mut max = DVec3::splat(f64::NEG_INFINITY);
    for p in &mesh.positions {
        min = min.min(*p);
        max = max.max(*p);
    }
    let step = ((max - min) / 65535.0).max(DVec3::splat(1e-6));
    let see_through = mesh.textures.first() == Some(&crate::native::SEE_THROUGH);
    let textured = mesh.textures.first().is_some_and(|&t| t != 0) && !see_through;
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
    let mut corners = Vec::with_capacity(mesh.indices.len());
    for &i in &mesh.indices {
        let i = i as usize;
        let q = ((mesh.positions[i] - min) / step)
            .round()
            .clamp(DVec3::ZERO, DVec3::splat(65535.0));
        let n = (mesh.normals[i] * 127.0)
            .round()
            .clamp(DVec3::splat(-127.0), DVec3::splat(127.0));
        let byte = |v: f64| (linear_to_srgb(v).clamp(0.0, 1.0) * 255.0).round() as u8;
        let c = mesh.colors[i];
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
        mesh.triangle_count(),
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
    for (t, tri) in corners.chunks_exact(3).enumerate() {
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

pub const MAX_TRIANGLES: usize = 20_000;

/// The most bytes one page of a group's binary holds. Each page is a binary string
/// attribute (`Bytes`) on its own Folder; Roblox caps attribute values far below a
/// group's size.
pub const PAGE_BYTES: usize = 1 << 20;

/// Where an export goes: the Luau modules (models and chunk indexes, which replicate)
/// and the binary models (the chunks' bytes, which the server alone reads).
pub struct Output {
    pub modules: PathBuf,
    pub bytes: PathBuf,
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
    /// The `models` table's Luau.
    pub models: String,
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
            models: String::new(),
        }
    }

    /// Stores one chunk's mesh and returns its 1-based id.
    pub fn chunk(&mut self, mesh: &Baked) -> usize {
        self.store(encode(mesh), mesh.textures.first().copied().unwrap_or(0))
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

    /// Writes the group `name` into `out`, replacing what an earlier export left there
    /// (the former module folder of base64 data modules included).
    pub fn write(self, out: &Output, name: &str) {
        let folder = out.modules.join(name);
        if folder.is_dir() {
            std::fs::remove_dir_all(&folder).unwrap();
        }
        std::fs::create_dir_all(&out.modules).unwrap();
        std::fs::create_dir_all(&out.bytes).unwrap();
        let hash = hash(&self.bytes);
        let mut module = format!(
            "--!strict\n\
             -- GENERATED by roblox/tools/export-levels from crates/core's models: do not edit.\n\
             -- {} Each model is a list of pieces: a name, its parent piece's index, its rest\n\
             -- frame in the parent's (metres, CFrame components) and mesh chunk ids. `chunks`\n\
             -- gives each chunk's byte offset and size in the group's binary and the image it\n\
             -- samples. The binary is build/meshes/{name}.rbxm, which the place keeps as\n\
             -- ServerStorage.MeshBytes.{name}: pages of `pageBytes` whose Folder's `Hash`\n\
             -- attribute matches `hash` when the two are in step.\n\n\
             return {{\n\tscript = script,\n\thash = \"{hash}\",\n\tpageBytes = {PAGE_BYTES},\n\tchunks = {{\n",
            self.what
        );
        for (at, size, image) in &self.chunks {
            write!(module, "\t\t{{ {at}, {size}").unwrap();
            if let Some(material) = crate::native::name(*image) {
                write!(module, ", material = \"{material}\"").unwrap();
            } else if *image != 0 && *image != crate::native::SEE_THROUGH {
                write!(module, ", image = {image}").unwrap();
            }
            module.push_str(" },\n");
        }
        module.push_str("\t},\n\tmodels = ");
        module.push_str(&self.models);
        module.push_str(",\n}\n");
        std::fs::write(out.modules.join(format!("{name}.luau")), module).unwrap();
        write_pages(
            &out.bytes.join(format!("{name}.rbxm")),
            name,
            &hash,
            &self.bytes,
        );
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
/// meshes in `group`.
pub fn model(group: &mut Group, out: &mut String, pieces: &[Piece], indent: &str) {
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
            let id = group.chunk(&chunk);
            write!(out, " {id},").unwrap();
        }
        out.push_str(if piece.hidden {
            " }, hidden = true },\n"
        } else {
            " } },\n"
        });
    }
    write!(out, "{indent}}}").unwrap();
}

/// Writes every image the meshes sample as the group `Images`: each image's bytes are
/// a chunk, and `models` lists its chunk, size and channels.
pub fn images(out: &Output, images: &[Image]) {
    let mut group = Group::new("The textures the meshes sample, by image id.");
    let mut models = String::from("{\n");
    for image in images {
        let chunk = group.store(image.pixels.clone(), 0);
        writeln!(
            models,
            "\t\t{{ chunk = {chunk}, width = {}, height = {}, channels = {} }},",
            image.width, image.height, image.channels
        )
        .unwrap();
    }
    models.push_str("\t}");
    group.models = models;
    group.write(out, "Images");
}
