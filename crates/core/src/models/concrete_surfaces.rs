//! Port of `concrete-surfaces.ts`: the weathered concrete shared by every
//! perimeter wall, footing and plinth, with UVs repeating every four metres.

use std::sync::Arc;

use crate::geometry::{Mesh, rounded_box_geometry};
use crate::scene::{Material, Node, Side, TextureRef};

use super::effects_scenery::{ApronMode, BARRIER_STRIPED};
use super::harbor_surfaces::apron_material;
use super::model_primitives::{Cache, box_part, put, shadowed};

/// World metres per concrete tile.
const CONCRETE_TILE: f64 = 4.0;
const CONCRETE_RADIUS: f64 = 0.06;
pub const CONCRETE_TEXTURE: &str = "textures/walls/weathered-concrete.webp";

static GEOMETRIES: Cache<[u64; 3], Mesh> = Cache::new("concrete_surfaces::GEOMETRIES");

/// The shared concrete material: the photo is both albedo and bump. Walls cast
/// shadows from their sun-facing side (`shadowSide = FrontSide`): the default
/// back-face depth let the bias light a sliver of ground along each wall's
/// shaded foot.
pub fn concrete_material() -> Arc<Material> {
    static MATERIAL: crate::models::shared_values::SharedOnce<Material> =
        crate::models::shared_values::SharedOnce::new("concrete_surfaces::MATERIAL");
    MATERIAL
        .get_or_init(|| {
            let texture = TextureRef {
                anisotropy: 4,
                ..TextureRef::file(CONCRETE_TEXTURE)
            };
            Arc::new(Material {
                map: Some(texture.clone()),
                bump_map: Some(texture),
                bump_scale: 0.035,
                shadow_side: Some(Side::Front),
                ..Material::standard(0xffffff, 0.0, 0.95)
            })
        })
        .clone()
}

/// `concreteWall(w, h, d)`: a rounded box with a world-sized projection that
/// covers long faces, narrow ends and top surfaces.
pub fn concrete_wall(w: f64, h: f64, d: f64) -> Node {
    let mesh = GEOMETRIES.get_or_insert([w, h, d].map(f64::to_bits), || {
        let mut geometry = rounded_box_geometry(w, h, d, 1, CONCRETE_RADIUS);
        for i in 0..geometry.positions.len() {
            let [x, y, z] = geometry.positions[i].map(f64::from);
            let [nx, ny, nz] = geometry.normals[i].map(|n| f64::from(n).abs());
            let u = if nx > ny && nx > nz { z } else { x };
            let v = if ny >= nx && ny >= nz { z } else { y };
            geometry.uvs[i] = [(u / CONCRETE_TILE) as f32, (v / CONCRETE_TILE) as f32];
        }
        geometry
    });
    shadowed(mesh, concrete_material())
}

static BARRIERS: Cache<[u64; 3], Mesh> = Cache::new("concrete_surfaces::BARRIERS");

/// The precast barrier's cross-section as (fraction of its half thickness,
/// fraction of its height): a plinth at full thickness, the safety-shape slope
/// and a narrower stem up to a chamfered top. Never wider than the cover's box.
const BARRIER_PROFILE: [(f64, f64); 5] = [
    (1.0, 0.0),
    (1.0, 0.22),
    (0.8, 0.48),
    (0.77, 0.96),
    (0.68, 1.0),
];
/// About how long one precast segment is, and the gap left between two, metres.
const BARRIER_SEGMENT: f64 = 2.0;
const BARRIER_GAP: f64 = 0.05;
/// Height of the reflector on each face of a segment, as a fraction of the barrier's
/// height, its size in metres and its paint.
const BARRIER_REFLECTOR_AT: f64 = 0.84;
const BARRIER_REFLECTOR_SIZE: [f64; 2] = [0.16, 0.09];
const BARRIER_REFLECTOR: u32 = 0xc98a2c;
/// The barriers' cast concrete.
const BARRIER_CONCRETE: u32 = 0xa9aaa4;

/// A row of precast concrete barriers filling the `w` × `d` footprint and `h` tall, its
/// base at y 0: segments in a safety-shape profile along the long side, flat-faced so
/// the low sun draws the slope, a gap between each two and an amber reflector on each
/// face. The segments at both ends wear hazard stripes. Chips, grime and paint are the
/// apron effect's ([`ApronMode::Barrier`]).
pub fn concrete_barrier(w: f64, h: f64, d: f64) -> Node {
    let along_x = w >= d;
    let (length, thickness) = if along_x { (w, d) } else { (d, w) };
    let segments = (length / BARRIER_SEGMENT).round().max(1.0) as u32;
    let mesh = BARRIERS.get_or_insert([length, h, thickness].map(f64::to_bits), || {
        barrier_mesh(length, h, thickness, segments)
    });
    let mut barrier = Node::group("");
    let mut body = shadowed(mesh, apron_material(ApronMode::Barrier, BARRIER_CONCRETE));
    if !along_x {
        body.set_rotation_euler(0.0, std::f64::consts::FRAC_PI_2, 0.0);
    }
    barrier.children.push(body);
    let half = thickness / 2.0;
    let face = barrier_half_width(BARRIER_REFLECTOR_AT) * half + 0.01;
    let [mark, mark_height] = BARRIER_REFLECTOR_SIZE;
    for i in 0..segments {
        let along = length * ((f64::from(i) + 0.5) / f64::from(segments) - 0.5);
        for side in [-1.0, 1.0] {
            let (x, z) = if along_x {
                (along, side * face)
            } else {
                (side * face, along)
            };
            let (mw, md) = if along_x { (mark, 0.03) } else { (0.03, mark) };
            put(
                &mut barrier,
                box_part(mw, mark_height, md, BARRIER_REFLECTOR, 0.0),
                x,
                h * BARRIER_REFLECTOR_AT,
                z,
            );
        }
    }
    barrier
}

/// The profile's half thickness (a fraction) at a fraction of the height.
fn barrier_half_width(at: f64) -> f64 {
    BARRIER_PROFILE
        .windows(2)
        .find(|pair| at <= pair[1].1)
        .map_or(BARRIER_PROFILE[BARRIER_PROFILE.len() - 1].0, |pair| {
            let t = (at - pair[0].1) / (pair[1].1 - pair[0].1).max(1e-9);
            pair[0].0 + (pair[1].0 - pair[0].0) * t
        })
}

/// The barriers' body along x, flat-shaded: `segments` of the profile, each its own
/// tone, with [`ApronMode::Barrier`]'s texture coordinates.
fn barrier_mesh(length: f64, h: f64, thickness: f64, segments: u32) -> Mesh {
    let half = thickness / 2.0;
    // The closed outline round the section: up one face, over the top, down the
    // other. Its underside stands on the ground, unseen.
    let mut outline: Vec<(f64, f64)> = BARRIER_PROFILE
        .iter()
        .map(|&(w, y)| (w * half, y * h))
        .collect();
    outline.extend(
        BARRIER_PROFILE
            .iter()
            .rev()
            .map(|&(w, y)| (-w * half, y * h)),
    );
    let pitch = length / f64::from(segments);
    let (mut positions, mut uvs, mut colors) = (Vec::new(), Vec::new(), Vec::new());
    for segment in 0..segments {
        let centre = pitch * (f64::from(segment) + 0.5) - length / 2.0;
        // The row's own ends stay on the cover's box.
        let first = segment == 0;
        let last = segment + 1 == segments;
        let start = centre - pitch / 2.0 + if first { 0.0 } else { BARRIER_GAP / 2.0 };
        let end = centre + pitch / 2.0 - if last { 0.0 } else { BARRIER_GAP / 2.0 };
        let striped = if first || last { BARRIER_STRIPED } else { 0.0 };
        let tone = 0.84 + 0.24 * (f64::from(segment) * 0.618 + 0.35).fract();
        let color = [tone, tone * 0.99, tone * 0.96].map(|v| v as f32);
        // The first coordinate runs 0 to 1 along the segment, which the effect folds
        // to the nearer end, past the segment's number, which picks its broken corners;
        // the far end stops just short, or it would count as the next segment's.
        // The top's height runs on from 1 to 2 across it, away from its +z side.
        let on_top = |z0: f64, y0: f64, z1: f64, y1: f64| y0 == h && y1 == h && z0 > z1;
        let mut triangle = |corners: [[f64; 3]; 3], top: bool| {
            for [x, y, z] in corners {
                positions.extend([x, y, z]);
                let along = ((x - start) / (end - start)).min(0.999);
                let across = if top && z < 0.0 { 1.0 } else { 0.0 };
                uvs.extend([along + f64::from(segment) + striped, y / h + across]);
                colors.push(color);
            }
        };
        for pair in outline.windows(2) {
            let ((z0, y0), (z1, y1)) = (pair[0], pair[1]);
            let top = on_top(z0, y0, z1, y1);
            triangle([[start, y0, z0], [end, y0, z0], [end, y1, z1]], top);
            triangle([[start, y0, z0], [end, y1, z1], [start, y1, z1]], top);
        }
        // End caps: the section is convex, so a fan from its first corner.
        for i in 1..outline.len() - 1 {
            let ((za, ya), (zb, yb), (zc, yc)) = (outline[0], outline[i], outline[i + 1]);
            triangle([[end, ya, za], [end, yc, zc], [end, yb, zb]], false);
            triangle([[start, ya, za], [start, yb, zb], [start, yc, zc]], false);
        }
    }
    let mut mesh = Mesh::from_f64(&positions, &[], &uvs, None);
    mesh.compute_vertex_normals();
    mesh.colors = colors;
    mesh
}
