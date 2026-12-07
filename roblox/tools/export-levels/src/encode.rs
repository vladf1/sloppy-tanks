//! Packs baked meshes into the compact binary the Roblox port's `MeshData` decodes,
//! base64 in a Luau string. Positions, normals and colours are separate tables that
//! triangle corners index, as an EditableMesh stores them, so flat shading and
//! vertex colours cost no duplicated positions. Little endian:
//!
//! - u32 counts of positions, normals, colours, UVs and triangles
//! - f32 × 3 bounds minimum, f32 × 3 quantization step (metres)
//! - f32 × 2 UV minimum, f32 × 2 UV step
//! - u16 × 3 per position: `min + q * step`
//! - i8 × 3 per normal: normal × 127
//! - u8 × 3 per colour: sRGB
//! - u16 × 2 per UV: `uv_min + q * uv_step` (Roblox's UVs, `v` down)
//! - per triangle, counter-clockwise from the front: three position indices (u16),
//!   three normal indices, three colour indices and, when the chunk has UVs, three UV
//!   indices, each u8 when its table has at most 256 entries, else u16
//!
//! A chunk samples one image (`Meshes/Images`), which its entry names. Images are
//! their sRGB bytes, rows from the top, RGB or RGBA.

use std::fmt::Write;

use glam::{DMat4, DVec2, DVec3};

use crate::bake::{Baked, Image, Piece, linear_to_srgb};

const BASE64: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

pub fn base64(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let b = [
            chunk[0],
            *chunk.get(1).unwrap_or(&0),
            *chunk.get(2).unwrap_or(&0),
        ];
        let n = (b[0] as u32) << 16 | (b[1] as u32) << 8 | b[2] as u32;
        out.push(BASE64[(n >> 18) as usize & 63] as char);
        out.push(BASE64[(n >> 12) as usize & 63] as char);
        out.push(if chunk.len() > 1 {
            BASE64[(n >> 6) as usize & 63] as char
        } else {
            '='
        });
        out.push(if chunk.len() > 2 {
            BASE64[n as usize & 63] as char
        } else {
            '='
        });
    }
    out
}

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
        let c = crate::grade::hues(mesh.colors[i]);
        if textured {
            let q = ((mesh.uvs[i] - uv_min) / uv_step)
                .round()
                .clamp(DVec2::ZERO, DVec2::splat(65535.0));
            corner_uvs.push(uvs.add([q.x as u16, q.y as u16]));
        }
        corners.push((
            positions.add([q.x as u16, q.y as u16, q.z as u16]),
            normals.add([n.x as i8, n.y as i8, n.z as i8]),
            colors.add([byte(c.x), byte(c.y), byte(c.z)]),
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
        colors.values.len(),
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
        out.extend(c);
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
/// Roblox refuses a script source of 200,000 characters or more (when a plugin or
/// Rojo's live sync sets it), so mesh data spreads over data modules below that.
const MODULE_CHARS: usize = 190_000;
const SEGMENT_CHARS: usize = 150_000;

/// One generated mesh module: a folder whose `init.luau` holds the models and the
/// map from each chunk to its base64 segments, and `Data_NNN.luau` modules that hold
/// the segments.
pub struct Group {
    what: String,
    modules: Vec<String>,
    current: String,
    current_segments: usize,
    /// Per chunk, its segments as (data module, segment) pairs, 1-based, and its image
    /// (0 for none).
    chunks: Vec<(Vec<(usize, usize)>, u16)>,
    /// Chunk ids by their encoding and image, so a mesh repeated across models is
    /// stored once.
    seen: std::collections::HashMap<(Vec<u8>, u16), usize>,
    /// The `models` table's Luau.
    pub models: String,
}

impl Group {
    pub fn new(what: &str) -> Group {
        Group {
            what: what.into(),
            modules: Vec::new(),
            current: String::new(),
            current_segments: 0,
            chunks: Vec::new(),
            seen: std::collections::HashMap::new(),
            models: String::new(),
        }
    }

    fn flush(&mut self) {
        if self.current_segments > 0 {
            self.modules.push(std::mem::take(&mut self.current));
            self.current_segments = 0;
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
        let (bytes, _) = &key;
        let text = base64(bytes);
        let mut refs = Vec::new();
        let mut rest = text.as_str();
        while !rest.is_empty() {
            let (segment, tail) = rest.split_at(rest.len().min(SEGMENT_CHARS));
            rest = tail;
            if self.current.len() + segment.len() + 8 > MODULE_CHARS {
                self.flush();
            }
            self.current.push_str("\t\"");
            self.current.push_str(segment);
            self.current.push_str("\",\n");
            self.current_segments += 1;
            refs.push((self.modules.len() + 1, self.current_segments));
        }
        self.chunks.push((refs, image));
        self.seen.insert(key, self.chunks.len());
        self.chunks.len()
    }

    /// Writes the folder `dir`, replacing what an earlier export left there.
    pub fn write(mut self, dir: &std::path::Path) {
        self.flush();
        if dir.exists() {
            std::fs::remove_dir_all(dir).unwrap();
        }
        std::fs::create_dir_all(dir).unwrap();
        let mut init = format!(
            "--!strict\n\
             -- GENERATED by roblox/tools/export-levels from crates/core's models: do not edit.\n\
             -- {} Each model is a list of pieces: a name, its parent piece's index, its rest\n\
             -- frame in the parent's (metres, CFrame components) and mesh chunk ids; `chunks`\n\
             -- lists each chunk's base64 segments as (data module, segment) pairs, which\n\
             -- `MeshData` joins and decodes.\n\n\
             return {{\n\tscript = script,\n\tchunks = {{\n",
            self.what
        );
        for (refs, image) in &self.chunks {
            init.push_str("\t\t{");
            for (module, segment) in refs {
                write!(init, " {module}, {segment},").unwrap();
            }
            if *image != 0 {
                write!(init, " image = {image},").unwrap();
            }
            init.push_str(" },\n");
        }
        init.push_str("\t},\n\tmodels = ");
        init.push_str(&self.models);
        init.push_str(",\n}\n");
        std::fs::write(dir.join("init.luau"), init).unwrap();
        for (i, module) in self.modules.iter().enumerate() {
            std::fs::write(
                dir.join(format!("Data_{:03}.luau", i + 1)),
                format!(
                    "-- GENERATED mesh data (see init.luau): do not edit.\nreturn {{\n{module}}}\n"
                ),
            )
            .unwrap();
        }
    }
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

/// Writes every image the meshes sample as the group `dir` (`Meshes/Images`): each
/// image's bytes are a chunk, and `models` lists its chunk, size and channels.
pub fn images(dir: &std::path::Path, images: &[Image]) {
    let mut group = Group::new("The textures the meshes sample, by image id.");
    let mut out = String::from("{\n");
    for image in images {
        let chunk = group.store(image.pixels.clone(), 0);
        writeln!(
            out,
            "\t\t{{ chunk = {chunk}, width = {}, height = {}, channels = {} }},",
            image.width, image.height, image.channels
        )
        .unwrap();
    }
    out.push_str("\t}");
    group.models = out;
    group.write(dir);
}
