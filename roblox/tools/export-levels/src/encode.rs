//! Packs baked meshes into the compact binary the Roblox port's `MeshData` decodes,
//! base64 in a Luau string. Little endian:
//!
//! - u32 vertex count, u32 triangle count
//! - f32 × 3 bounds minimum, f32 × 3 quantization step (metres)
//! - u16 × 3 per vertex: position, `min + q * step`
//! - i8 × 3 per vertex: normal × 127
//! - u8 × 3 per vertex: sRGB colour
//! - u16 × 3 per triangle: vertex indices, counter-clockwise from the front

use std::fmt::Write;

use glam::{DMat4, DVec3};

use crate::bake::{Baked, Piece, linear_to_srgb};

const BASE64: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

pub fn base64(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let b = [chunk[0], *chunk.get(1).unwrap_or(&0), *chunk.get(2).unwrap_or(&0)];
        let n = (b[0] as u32) << 16 | (b[1] as u32) << 8 | b[2] as u32;
        out.push(BASE64[(n >> 18) as usize & 63] as char);
        out.push(BASE64[(n >> 12) as usize & 63] as char);
        out.push(if chunk.len() > 1 { BASE64[(n >> 6) as usize & 63] as char } else { '=' });
        out.push(if chunk.len() > 2 { BASE64[n as usize & 63] as char } else { '=' });
    }
    out
}

pub fn encode(mesh: &Baked) -> Vec<u8> {
    assert!(mesh.positions.len() <= 65535, "a chunk holds at most 65535 vertices");
    let mut min = DVec3::splat(f64::INFINITY);
    let mut max = DVec3::splat(f64::NEG_INFINITY);
    for p in &mesh.positions {
        min = min.min(*p);
        max = max.max(*p);
    }
    let step = ((max - min) / 65535.0).max(DVec3::splat(1e-6));
    let mut out = Vec::new();
    out.extend((mesh.positions.len() as u32).to_le_bytes());
    out.extend((mesh.triangle_count() as u32).to_le_bytes());
    for v in [min.x, min.y, min.z, step.x, step.y, step.z] {
        out.extend((v as f32).to_le_bytes());
    }
    for p in &mesh.positions {
        let q = ((*p - min) / step).round().clamp(DVec3::ZERO, DVec3::splat(65535.0));
        out.extend((q.x as u16).to_le_bytes());
        out.extend((q.y as u16).to_le_bytes());
        out.extend((q.z as u16).to_le_bytes());
    }
    for n in &mesh.normals {
        let q = (*n * 127.0).round().clamp(DVec3::splat(-127.0), DVec3::splat(127.0));
        out.extend([q.x as i8 as u8, q.y as i8 as u8, q.z as i8 as u8]);
    }
    for c in &mesh.colors {
        let byte = |v: f64| (linear_to_srgb(v).clamp(0.0, 1.0) * 255.0).round() as u8;
        out.extend([byte(c.x), byte(c.y), byte(c.z)]);
    }
    for i in &mesh.indices {
        out.extend((*i as u16).to_le_bytes());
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
    /// Per chunk, its segments as (data module, segment) pairs, 1-based.
    chunks: Vec<Vec<(usize, usize)>>,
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
        let text = base64(&encode(mesh));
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
        self.chunks.push(refs);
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
        for refs in &self.chunks {
            init.push_str("\t\t{");
            for (module, segment) in refs {
                write!(init, " {module}, {segment},").unwrap();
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
                format!("-- GENERATED mesh data (see init.luau): do not edit.\nreturn {{\n{module}}}\n"),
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
            piece.parent.map_or("nil".to_string(), |p| (p + 1).to_string()),
            cframe(piece.local)
        )
        .unwrap();
        for chunk in piece.mesh.chunks(MAX_TRIANGLES) {
            let id = group.chunk(&chunk);
            write!(out, " {id},").unwrap();
        }
        out.push_str(if piece.hidden { " }, hidden = true },\n" } else { " } },\n" });
    }
    write!(out, "{indent}}}").unwrap();
}
