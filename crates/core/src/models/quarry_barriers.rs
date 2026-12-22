//! Port of `quarry-barriers.ts`: precast dragon's teeth and welded steel hedgehogs,
//! and the course of cut sandstone blocks that lines Dusty Dig's boundary.

use std::f64::consts::PI;
use std::sync::Arc;

use super::concrete_surfaces::concrete_material;
use super::model_primitives::{Cache, cylinder_part, material, put, shadowed};
use super::quarry_surfaces::{SAWN, SKIRT, sandstone_material, weather_edges};
use glam::DVec3;

use crate::geometry::Mesh;
use crate::geometry::math::hex_to_linear;
use crate::scene::{Material, Node};
use crate::sim::math::Random;
use crate::sim::quarry_barrier_shapes::{
    HEDGEHOG_BEAMS, HedgehogBeam, ToothProfile, dragon_tooth_point, dragon_tooth_profile,
    dragon_tooth_variant,
};

const TOOTH_CONCRETE: u32 = 0xc6c6c8;
const TOOTH_SOIL: u32 = 0x9a7352;
const TOOTH_RUST: u32 = 0x7d452a;
const LIFTING_STEEL: u32 = 0x625447;
const TOOTH_BUMP_SCALE: f32 = 0.055;
/// Every tooth texture tile covers this many metres.
const TOOTH_UV_METRES: f64 = 1.4;

static TEETH: Cache<([u64; 3], usize), Mesh> = Cache::new("quarry_barriers::TEETH");
static TOOTH_MATERIAL: Cache<(), Material> = Cache::new("quarry_barriers::TOOTH_MATERIAL");

/// The concrete wall material with vertex colors and deeper relief.
fn tooth_material() -> Arc<Material> {
    TOOTH_MATERIAL.get_or_insert((), || Material {
        vertex_colors: true,
        bump_scale: TOOTH_BUMP_SCALE,
        ..(*concrete_material()).clone()
    })
}

/// Points round a tooth: four a side, the outer two either side of the corner's chamfer.
const TOOTH_SIDE_POINTS: usize = 4;
const TOOTH_POINTS: usize = TOOTH_SIDE_POINTS * 4;
/// Rows up a tooth: share of its height, how far each point strays from that (the
/// crack's zigzag, the crown's ragged break), and how far in the crack is cut, metres.
const TOOTH_ROWS: [(f64, f64, f64); 7] = [
    (0.0, 0.0, 0.0),
    (0.2, 0.05, 0.0),
    (0.225, 0.05, 0.0),
    (0.705, 0.05, 0.0),
    (0.72, 0.05, 0.03),
    (0.735, 0.05, 0.0),
    (0.965, 0.012, 0.0),
];
/// The row the soil splashed up the foot ends at: the next, close above it, is bare
/// concrete, so the dirt keeps an edge.
const TOOTH_DIRT_ROW: usize = 1;
/// The row at the bottom of the crack round the crown, and the one the crown ends at.
const TOOTH_CRACK_ROW: usize = 4;
const TOOTH_TOP_ROW: usize = TOOTH_ROWS.len() - 1;
/// The drawn tooth stays this close to the pyramid shells hit, as a share of its size.
const TOOTH_TOLERANCE: f64 = 0.05;
/// Half width of the blunt crown, metres: a casting's point never survives.
const TOOTH_CROWN_HALF: f64 = 0.08;
/// Width of a corner's chamfer, how much further it can be bitten back and how far a
/// face is pitted, in widths of the tooth.
const TOOTH_CHAMFER: (f64, f64) = (0.045, 0.08);
const TOOTH_BITE: f64 = 0.24;
const TOOTH_PIT: f64 = 0.018;
/// Normals crease above this angle: chamfers stay crisp, pitted faces shade as one.
const TOOTH_CREASE: f64 = PI / 7.0;

/// A cast tooth that has stood through a few fights: its crown cracked through but
/// standing, its corners chamfered and bitten, rust bled down from the bars in it and
/// soil splashed up its foot. It keeps within [`TOOTH_TOLERANCE`] of the pyramid it
/// collides as ([`dragon_tooth_point`]), so no shell bursts on air.
fn tooth_geometry(w: f64, h: f64, d: f64, variant: usize) -> Arc<Mesh> {
    TEETH.get_or_insert(([w, h, d].map(f64::to_bits), variant), || {
        let mut rng = Random::new(733.0 + variant as f64 * 61.0);
        let concrete = hex_to_linear(TOOTH_CONCRETE).map(|c| c * (0.95 + variant as f64 * 0.04));
        let blend = |a: [f64; 3], b: [f64; 3], t: f64| -> [f64; 3] {
            std::array::from_fn(|k| a[k] + (b[k] - a[k]) * t)
        };
        let (soil, rust) = (hex_to_linear(TOOTH_SOIL), hex_to_linear(TOOTH_RUST));
        let ToothProfile { yaw, top_scale } = dragon_tooth_profile(variant);
        let turn = yaw.cos().abs() + yaw.sin().abs();
        let streak = (rng.next() * TOOTH_POINTS as f64) as usize;
        // A corner of the unit box as the drawn, coloured point.
        type Point = (DVec3, [f64; 2], [f32; 3]);
        let mut rows: Vec<Vec<Point>> = Vec::new();
        for (row, (level, stray, cut)) in TOOTH_ROWS.into_iter().enumerate() {
            // The face's width here, and the most of a corner that can go.
            let across = w.min(d) * (1.0 - (1.0 - top_scale) * level) / turn;
            let most = (TOOTH_TOLERANCE * w.min(d) * 0.9 * 2.0f64.sqrt() / across).min(0.3);
            let mut ring = Vec::with_capacity(TOOTH_POINTS);
            let chamfers: [(f64, f64); 4] = std::array::from_fn(|_| {
                let bitten = row > 0 && rng.next() < 0.55;
                let bite = if bitten {
                    rng.range(0.05, TOOTH_BITE)
                } else {
                    0.0
                };
                let chamfer = rng.range(TOOTH_CHAMFER.0, TOOTH_CHAMFER.1);
                ((chamfer + bite).min(most), bite)
            });
            for point in 0..TOOTH_POINTS {
                let (side, at) = (point / TOOTH_SIDE_POINTS, point % TOOTH_SIDE_POINTS);
                let (chamfer, bite) = chamfers[(side + usize::from(at >= 2)) % 4];
                let along = match at {
                    0 => -0.5 + chamfer,
                    1 => -0.17,
                    2 => 0.17,
                    _ => 0.5 - chamfer,
                };
                let pit = rng.next() * TOOTH_PIT;
                let out = 0.5 - pit;
                let (x, z) = match side {
                    0 => (along, -out),
                    1 => (out, along),
                    2 => (-along, out),
                    _ => (-out, -along),
                };
                // The dirt line's two rows zigzag together, and the crack's three: each
                // stays a line.
                let ragged =
                    |step: usize| (((point * step + variant * 5) % 11) as f64 / 11.0 - 0.5) * 2.0;
                let zigzag = match row {
                    1 | 2 => ragged(4),
                    3..=5 => ragged(7),
                    _ => rng.range(-1.0, 1.0),
                };
                let up = (level + stray * zigzag).max(0.0);
                let y = up - 0.5;
                let corner = at == 0 || at == TOOTH_SIDE_POINTS - 1;
                // Damp above the dirt, washed paler toward the crown. The shade runs in
                // bands across the casting: varied from point to point it read as cloth.
                let washed = 0.62 + 0.3 * up;
                let mut color = concrete.map(|c| c * washed * rng.range(0.97, 1.03));
                if corner {
                    // Struck arrises show paler, fresh concrete; deep bites the most.
                    color = color.map(|c| c * (1.16 + bite * 2.4));
                }
                if row == TOOTH_CRACK_ROW {
                    color = color.map(|c| c * 0.3);
                }
                let from_streak = (point + TOOTH_POINTS - streak) % TOOTH_POINTS;
                if from_streak < 2 || from_streak == 7 {
                    color = blend(color, rust, (up - 0.1).max(0.0) * 0.85);
                }
                if row <= TOOTH_DIRT_ROW {
                    color = blend(color, soil, 0.85);
                }
                let p = DVec3::from_array(dragon_tooth_point(x, y, z, w, h, d, variant));
                // The crown keeps a blunt end where the casting runs to a point, and the
                // crack is cut in toward the axis.
                let half = w.min(d) * (1.0 - (1.0 - top_scale) * up) / turn * 0.5;
                let inward = (half.max(TOOTH_CROWN_HALF) - cut) / half.max(1e-3);
                ring.push((
                    DVec3::new(p.x * inward, p.y, p.z * inward),
                    // Turned a quarter: the form boards lay level, one lift on another.
                    [
                        up * h / TOOTH_UV_METRES + variant as f64 * 0.23,
                        (side as f64 + along + 0.5) * w / TOOTH_UV_METRES,
                    ],
                    color.map(|c| c as f32),
                ));
            }
            rows.push(ring);
        }
        let mut mesh = Mesh::default();
        let mut triangle = |corners: [Point; 3]| {
            for (p, uv, color) in corners {
                mesh.positions.push([p.x as f32, p.y as f32, p.z as f32]);
                mesh.uvs.push(uv.map(|v| v as f32));
                mesh.colors.push(color);
            }
        };
        for pair in rows.windows(2) {
            for a in 0..TOOTH_POINTS {
                let b = (a + 1) % TOOTH_POINTS;
                triangle([pair[0][a], pair[1][a], pair[0][b]]);
                triangle([pair[0][b], pair[1][a], pair[1][b]]);
            }
        }
        // The broken top, hollowed a little, its aggregate showing darker.
        let top = &rows[TOOTH_TOP_ROW];
        let middle = top.iter().map(|p| p.0).sum::<DVec3>() / TOOTH_POINTS as f64;
        let core = concrete.map(|c| (c * 0.72) as f32);
        let heart = |p: DVec3| [0, 2].map(|k| p[k] / TOOTH_UV_METRES);
        for a in 0..TOOTH_POINTS {
            let (p, q) = (top[a], top[(a + 1) % TOOTH_POINTS]);
            triangle([
                (p.0, heart(p.0), p.2),
                (middle - DVec3::Y * 0.01 * h, heart(middle), core),
                (q.0, heart(q.0), q.2),
            ]);
        }
        mesh.to_creased_normals(TOOTH_CREASE)
    })
}

const TOOTH_BAR_RADIUS: f64 = 0.03;
/// Bars standing out of a tooth's cracked crown: (across, lean, turn from its yaw,
/// length), metres and radians.
const TOOTH_BARS: [(f64, f64, f64, f64); 3] = [
    (0.05, 0.35, 0.4, 0.3),
    (-0.05, -0.55, 1.9, 0.24),
    (0.02, 0.9, 3.4, 0.22),
];

/// `dragonTooth(group, w, h, d, x, z)`: a precast block with a cracked crown, chipped
/// corners, a soil-darkened foot and, on most variants, bent bars left standing in it.
pub fn dragon_tooth(group: &mut Node, w: f64, h: f64, d: f64, x: f64, z: f64) {
    let variant = dragon_tooth_variant(x, z);
    put(
        group,
        shadowed(tooth_geometry(w, h, d, variant), tooth_material()),
        0.0,
        h / 2.0,
        0.0,
    );
    let profile = dragon_tooth_profile(variant);
    if profile.top_scale == 0.0 {
        return;
    }
    let steel = material(LIFTING_STEEL, 0.55, 0.85);
    let top = h * 0.93;
    for (across, lean, turn, length) in TOOTH_BARS {
        let mut bar = cylinder_part(TOOTH_BAR_RADIUS, length, LIFTING_STEEL, 5);
        if let Some(drawable) = &mut bar.drawable {
            drawable.material = steel.clone();
        }
        let yaw = profile.yaw + turn;
        bar.set_rotation_euler(lean * yaw.cos(), 0.0, lean * yaw.sin());
        put(
            group,
            bar,
            across * yaw.cos(),
            top + length * 0.38,
            across * yaw.sin(),
        );
    }
}

/// A hedgehog's weathered mill steel, the rust that climbs from its feet and the
/// darker rivet heads.
const STEEL: u32 = 0x70767a;
const STEEL_RUST: u32 = 0x8a4a26;
const RIVET: u32 = 0x565c62;
/// Shade of a beam's faces: its flanges' rolled edges, rust breaking through their paint,
/// then the channel between them, which reads the beam as an I-section from above.
const EDGE_STEEL: f64 = 1.3;
/// How far rust has taken an edge, wherever it is on the beam.
const EDGE_RUST: f64 = 0.6;
/// The dust that lies on faces turned up, and how thick at most.
const STEEL_DUST: u32 = 0xc09470;
const DUST_COVER: f64 = 0.6;
const OUTER_STEEL: f64 = 1.0;
const INNER_STEEL: f64 = 0.62;
const WEB_STEEL: f64 = 0.5;
/// How high the rust climbs from the ground, metres of the unscaled model.
const RUST_LINE: f64 = 1.25;
/// Height of the beams' crossing point above the ground in the unscaled model.
const HEDGEHOG_CENTER_Y: f64 = 1.3;
/// Dust has dulled the steel, not killed its sheen.
const HEDGEHOG_METALNESS: f64 = 0.3;
const HEDGEHOG_ROUGHNESS: f64 = 0.62;
/// An I-beam's section across (x) and through (z) the beam, in order round it: two
/// flanges on the web that joins them. The flanges are the ones shells hit
/// (`quarry_barrier_hulls`); each edge carries its face's shade.
const BEAM_SECTION: [(f64, f64, f64); 12] = [
    (-0.27, -0.26, EDGE_STEEL),
    (-0.17, -0.26, INNER_STEEL),
    (-0.17, -0.11, WEB_STEEL),
    (0.17, -0.11, INNER_STEEL),
    (0.17, -0.26, EDGE_STEEL),
    (0.27, -0.26, OUTER_STEEL),
    (0.27, 0.26, EDGE_STEEL),
    (0.17, 0.26, INNER_STEEL),
    (0.17, 0.11, WEB_STEEL),
    (-0.17, 0.11, INNER_STEEL),
    (-0.17, 0.26, EDGE_STEEL),
    (-0.27, 0.26, OUTER_STEEL),
];
/// Sides of a rivet head's cone.
const RIVET_SIDES: usize = 5;
/// A rivet head: radius and height, metres.
const RIVET_SIZE: (f64, f64) = (0.06, 0.045);

static HEDGEHOG: Cache<(), Mesh> = Cache::new("quarry_barriers::HEDGEHOG");
static HEDGEHOG_STEEL: Cache<(), Material> = Cache::new("quarry_barriers::HEDGEHOG_STEEL");

/// The hedgehog's faces as they are laid: flat shaded, coloured by corner.
#[derive(Default)]
struct Steelwork {
    positions: Vec<f64>,
    colors: Vec<[f32; 3]>,
}

impl Steelwork {
    /// A convex face wound away from `inside`, `shade` of `steel` rusting toward the
    /// ground.
    fn face(&mut self, corners: &[DVec3], inside: DVec3, steel: u32, shade: f64) {
        let normal = (corners[1] - corners[0]).cross(corners[2] - corners[0]);
        let outward = normal.dot(corners[0] - inside) >= 0.0;
        let (steel, rust) = (hex_to_linear(steel), hex_to_linear(STEEL_RUST));
        let up = normal.normalize_or_zero().y * if outward { 1.0 } else { -1.0 };
        let dust = hex_to_linear(STEEL_DUST);
        let dusted = ((up - 0.25) / 0.6).clamp(0.0, 1.0) * DUST_COVER;
        let worn = if shade == EDGE_STEEL { EDGE_RUST } else { 0.0 };
        for k in 1..corners.len() - 1 {
            let (b, c) = if outward { (k, k + 1) } else { (k + 1, k) };
            for p in [corners[0], corners[b], corners[c]] {
                self.positions.extend(p.to_array());
                let rusted = ((1.0 - p.y / RUST_LINE).clamp(0.0, 1.0) * 0.95).max(worn);
                self.colors.push(std::array::from_fn(|i| {
                    let metal = (steel[i] + (rust[i] - steel[i]) * rusted) * shade;
                    (metal + (dust[i] - metal) * dusted) as f32
                }));
            }
        }
    }

    /// An I-beam as the collider's plates lie, parted at `cuts` along its length so the
    /// rust can climb it.
    fn beam(&mut self, beam: &HedgehogBeam, cuts: &[f64]) {
        let place = |x: f64, y: f64, z: f64| on_beam(beam, x, y * beam.length, z);
        for pair in cuts.windows(2) {
            for (i, &(x, z, shade)) in BEAM_SECTION.iter().enumerate() {
                let (nx, nz, _) = BEAM_SECTION[(i + 1) % BEAM_SECTION.len()];
                let corners = [
                    place(x, pair[0], z),
                    place(nx, pair[0], nz),
                    place(nx, pair[1], nz),
                    place(x, pair[1], z),
                ];
                // A point just behind the face: the section runs round its steel.
                let (dx, dz) = (nx - x, nz - z);
                let behind = place(
                    (x + nx) * 0.5 - dz.signum() * 0.01 * f64::from(u8::from(dz != 0.0)),
                    (pair[0] + pair[1]) * 0.5,
                    (z + nz) * 0.5 + dx.signum() * 0.01 * f64::from(u8::from(dx != 0.0)),
                );
                self.face(&corners, behind, STEEL, shade);
            }
        }
        for end in [-0.5, 0.5] {
            for (x0, x1, z) in [
                (-0.27, -0.17, 0.26),
                (-0.17, 0.17, 0.11),
                (0.17, 0.27, 0.26),
            ] {
                let corners = [(x0, -z), (x1, -z), (x1, z), (x0, z)].map(|(x, z)| place(x, end, z));
                self.face(&corners, place(0.0, 0.0, 0.0), STEEL, EDGE_STEEL);
            }
        }
    }

    /// A rivet head standing on `at` along `out`.
    fn rivet(&mut self, at: DVec3, out: DVec3) {
        let side = out.any_orthonormal_vector();
        let up = out.cross(side);
        let rim = |k: usize| {
            let (sin, cos) = (k as f64 * PI * 2.0 / RIVET_SIDES as f64).sin_cos();
            at + (side * cos + up * sin) * RIVET_SIZE.0
        };
        for k in 0..RIVET_SIDES {
            let facet = [rim(k), rim(k + 1), at + out * RIVET_SIZE.1];
            self.face(&facet, at - out, RIVET, 1.0);
        }
    }
}

/// A point of a hedgehog beam's own frame in the model's.
fn on_beam(beam: &HedgehogBeam, x: f64, y: f64, z: f64) -> DVec3 {
    let (sin_x, cos_x) = beam.rx.sin_cos();
    let (sin_z, cos_z) = beam.rz.sin_cos();
    let (y, z) = (y * cos_x - z * sin_x, y * sin_x + z * cos_x);
    DVec3::new(
        x * cos_z - y * sin_z,
        x * sin_z + y * cos_z + HEDGEHOG_CENTER_Y,
        z,
    )
}

fn hedgehog_geometry() -> Arc<Mesh> {
    HEDGEHOG.get_or_insert((), || {
        let mut steel = Steelwork::default();
        for beam in &HEDGEHOG_BEAMS {
            // The level beam rusts evenly; the leaning ones from the foot up.
            let leaning = beam.rz != 0.0;
            let cuts: &[f64] = if !leaning {
                &[-0.5, 0.5]
            } else {
                &[-0.5, -0.12, 0.5]
            };
            steel.beam(beam, cuts);
            if !leaning {
                continue;
            }
            // Pairs of rivets where cleats once held the beam's ends.
            for (flange, end) in [(-0.27, -1.0), (-0.27, 1.0), (0.27, -1.0), (0.27, 1.0)] {
                for z in [-0.14, 0.14] {
                    let at = on_beam(beam, flange, end, z);
                    steel.rivet(at, (at - on_beam(beam, 0.0, end, z)).normalize());
                }
            }
        }
        // The gusset plates that clamp the crossing, riveted at their corners.
        for side in [-1.0, 1.0] {
            let (near, far) = (side * 0.25, side * 0.33);
            let corner = |k: usize, z: f64| {
                let (x, y) = [(-0.32, -0.32), (0.32, -0.32), (0.32, 0.32), (-0.32, 0.32)][k % 4];
                DVec3::new(x, y + HEDGEHOG_CENTER_Y, z)
            };
            let inside = DVec3::new(0.0, HEDGEHOG_CENTER_Y, side * 0.29);
            let front = [0, 1, 2, 3].map(|k| corner(k, far));
            steel.face(&front, inside, STEEL, OUTER_STEEL * 1.1);
            for k in 0..4 {
                let edge = [
                    corner(k, near),
                    corner(k + 1, near),
                    corner(k + 1, far),
                    corner(k, far),
                ];
                steel.face(&edge, inside, STEEL, EDGE_STEEL);
            }
            for (x, y) in [(-0.2, -0.2), (0.2, -0.2), (0.2, 0.2), (-0.2, 0.2)] {
                let at = DVec3::new(x, y + HEDGEHOG_CENTER_Y, far);
                steel.rivet(at, DVec3::Z * side);
            }
        }
        let mut mesh = Mesh::from_f64(&steel.positions, &[], &[], None);
        mesh.uvs = vec![[0.0; 2]; mesh.positions.len()];
        mesh.colors = steel.colors;
        mesh.compute_vertex_normals();
        mesh
    })
}

/// `steelHedgehog(group)`: three crossed I-beams on riveted gusset plates, rusting from
/// the feet up, in a 2.9 x 2.7 x 3.2 m frame that the cover scales to its size. One mesh
/// and one material, so one draw.
pub fn steel_hedgehog(group: &mut Node) {
    let steel = HEDGEHOG_STEEL.get_or_insert((), || Material {
        vertex_colors: true,
        ..Material::standard(
            0xffffff,
            HEDGEHOG_METALNESS as f32,
            HEDGEHOG_ROUGHNESS as f32,
        )
    });
    put(group, shadowed(hedgehog_geometry(), steel), 0.0, 0.0, 0.0);
}

/// Points round a tooth's sand skirt, how high the sand lies against the tooth, how far
/// it runs out from it and how much further downwind (+x), metres.
const MOUND_POINTS: usize = 12;
const MOUND_HEIGHT: f64 = 0.2;
const MOUND_REACH: (f64, f64) = (0.3, 0.6);
const MOUND_LEE: f64 = 0.45;

/// The sand the wind has banked round a tooth (`w` x `d`, standing at `x`, `z`), in the
/// floor's own soil (the sandstone shader's skirt). It is part of the floor: a tooth that
/// is knocked away leaves it behind.
pub(super) fn tooth_mound(w: f64, d: f64, x: f64, z: f64) -> Mesh {
    let mut rng = Random::new(1709.0 + x * 31.0 + z * 17.0);
    let variant = dragon_tooth_variant(x, z);
    let mut faces = Faces::default();
    let ring: Vec<(DVec3, DVec3)> = (0..MOUND_POINTS)
        .map(|k| {
            let angle = k as f64 / MOUND_POINTS as f64 * PI * 2.0;
            // Out to the tooth's square foot, whatever the bearing.
            let (sin, cos) = angle.sin_cos();
            let reach = 0.5 / sin.abs().max(cos.abs());
            let [fx, _, fz] =
                dragon_tooth_point(cos * reach, -0.5, sin * reach, w, 1.0, d, variant);
            let foot = DVec3::new(fx, 0.0, fz);
            let out = foot.normalize();
            let run = rng.range(MOUND_REACH.0, MOUND_REACH.1) + out.x.max(0.0) * MOUND_LEE;
            let height = MOUND_HEIGHT * rng.range(0.6, 1.1);
            let at = DVec3::new(x, 0.0, z);
            // The crest lies just inside the tooth's sloping face.
            (at + foot * 0.86 + DVec3::Y * height, at + foot + out * run)
        })
        .collect();
    let sand = [0.97f32; 3];
    for k in 0..MOUND_POINTS {
        let (a, b) = (ring[k], ring[(k + 1) % MOUND_POINTS]);
        let corners = [a.1, b.1, b.0, a.0].map(|p| (p, SKIRT, sand));
        faces.polygon(&corners, BLOCK_LAYER, DVec3::Y);
    }
    let crest: Vec<(DVec3, f64)> = ring.iter().map(|p| (p.0, SKIRT)).collect();
    let middle = DVec3::new(x, MOUND_HEIGHT * 0.5, z);
    faces.fan((middle, SKIRT), &crest, BLOCK_LAYER, sand);
    faces.mesh()
}

/// Length range of one cut block along the wall, in metres.
const BLOCK_LENGTH: (f64, f64) = (1.1, 3.9);
/// Open joint between neighbouring blocks, in metres.
const BLOCK_GAP: (f64, f64) = (0.06, 0.2);
/// Width of the arris chamfered round a block's top, in metres.
const BLOCK_ARRIS: (f64, f64) = (0.05, 0.16);
/// Edges of the wall's blocks longer than this are broken in two, metres.
const BLOCK_EDGE_SPAN: f64 = 1.7;
/// Normals of the weathered wall crease above this angle.
const BLOCK_CREASE: f64 = PI / 6.0;
/// First bed number of the wall's blocks in the sandstone shader's palette.
const BLOCK_LAYER: f64 = 100.0;
/// Weathered tints of the wall's stone: buff, iron-stained, grey-brown, pale,
/// rust-crusted and weathered grey. One value band, a little darker than the
/// floor's sand so the boundary keeps its line: blocks differ by hue and wear,
/// never by a near-black outlier. Cool-leaning, so the warm sandstone shading
/// settles to buff and grey-brown stone rather than orange.
const BLOCK_TINTS: [[f32; 3]; 6] = [
    [0.86, 0.86, 0.9],
    [0.94, 0.85, 0.79],
    [0.8, 0.8, 0.84],
    [1.0, 0.97, 0.93],
    [0.9, 0.77, 0.69],
    [0.76, 0.75, 0.79],
];
/// Vertex shade of a block's faces against its top, which faces the sky, and
/// of a face's foot, where the drift and the sky's shade darken it.
const FACE_SHADE: f32 = 0.82;
const FOOT_SHADE: f32 = 0.7;

static BLOCK_WALLS: Cache<[u64; 3], Mesh> = Cache::new("quarry_barriers::BLOCK_WALLS");

/// `quarry` boundary wall: a line of big quarried sandstone blocks along the
/// wall's footprint (`w` x `d`, base at 0), in the rock cover's own sandstone,
/// set down by a loader rather than laid by a mason. Most are single blocks of
/// their own length and height; some are two narrower blocks side by side, some
/// a low slab with a smaller block left on top, a few broken stubs. Joints open
/// between them, tops tip, corners chip and spall; some long faces are sawn and
/// carry drill traces. Every block keeps to the footprint, so the boundary
/// stays the wall the tanks collide with. A wall running across X leaves its
/// ends to the walls running along Z, which own the corners. One mesh per wall
/// shape, one draw.
pub fn cut_stone_wall(w: f64, h: f64, d: f64) -> Node {
    let mesh =
        BLOCK_WALLS.get_or_insert([w, h, d].map(f64::to_bits), || cut_stone_geometry(w, h, d));
    shadowed(mesh, sandstone_material())
}

/// One loose cut block (`length` x `height` x `depth`, base at 0) of the wall's
/// stone, from `seed`: the spares stacked on the apron and the blocks toppled
/// off the boundary.
pub fn cut_stone_block(length: f64, height: f64, depth: f64, seed: f64) -> Node {
    let mut rng = Random::new(seed);
    let mut faces = Faces::default();
    let block = Block {
        a: (-length / 2.0, length / 2.0),
        b: (-depth / 2.0, depth / 2.0),
        base: 0.0,
        top: height,
        skew: 0.0,
        layer: BLOCK_LAYER + (seed % 61.0).floor(),
    };
    block.build(&mut faces, &mut rng, &|a, y, b| DVec3::new(a, y, b));
    shadowed(Arc::new(faces.mesh()), sandstone_material())
}

/// Flat-shaded faces of the wall: every quad keeps its own corners so the cut
/// edges stay crisp.
#[derive(Default)]
struct Faces {
    positions: Vec<f64>,
    uvs: Vec<f64>,
    colors: Vec<[f32; 3]>,
    indices: Vec<u32>,
}

impl Faces {
    /// A polygon (convex, corners in order) wound to face `facing`, each corner
    /// with its wear (`uv.y`) and shade.
    fn polygon(&mut self, corners: &[(DVec3, f64, [f32; 3])], layer: f64, facing: DVec3) {
        let base = (self.positions.len() / 3) as u32;
        let normal = (corners[1].0 - corners[0].0).cross(corners[2].0 - corners[0].0);
        for &(p, wear, color) in corners {
            self.positions.extend([p.x, p.y, p.z]);
            self.uvs.extend([layer, wear]);
            self.colors.push(color);
        }
        let flip = normal.dot(facing) < 0.0;
        for k in 1..corners.len() as u32 - 1 {
            if flip {
                self.indices.extend([base, base + k + 1, base + k]);
            } else {
                self.indices.extend([base, base + k, base + k + 1]);
            }
        }
    }

    /// A closed fan facing up from `centre` round `rim` (corners in order),
    /// each facet with its own corners so the struck top stays faceted rather
    /// than shading round like a loaf.
    fn fan(&mut self, centre: (DVec3, f64), rim: &[(DVec3, f64)], layer: f64, color: [f32; 3]) {
        let n = rim.len();
        for k in 0..n {
            let (a, b) = (rim[k], rim[(k + 1) % n]);
            let base = (self.positions.len() / 3) as u32;
            for (p, wear) in [centre, a, b] {
                self.positions.extend([p.x, p.y, p.z]);
                self.uvs.extend([layer, wear]);
                self.colors.push(color);
            }
            let up = (a.0 - centre.0).cross(b.0 - centre.0).y;
            if up >= 0.0 {
                self.indices.extend([base, base + 1, base + 2]);
            } else {
                self.indices.extend([base, base + 2, base + 1]);
            }
        }
    }

    fn mesh(self) -> Mesh {
        let mut mesh = Mesh::from_f64(&self.positions, &[], &self.uvs, Some(self.indices));
        mesh.colors = self.colors;
        mesh.compute_vertex_normals();
        mesh
    }
}

/// One cut block in wall space: `a` along the wall, `b` across it, standing on
/// `base` with its top at about `top`, turned by `skew` about its centre.
struct Block {
    a: (f64, f64),
    b: (f64, f64),
    base: f64,
    top: f64,
    skew: f64,
    layer: f64,
}

impl Block {
    /// The block's faces into `faces`, placed by `world` (wall space to model
    /// space). Returns the height of its top at its centre.
    fn build(
        &self,
        faces: &mut Faces,
        rng: &mut Random,
        world: &dyn Fn(f64, f64, f64) -> DVec3,
    ) -> f64 {
        let ((a0, a1), (b0, b1)) = (self.a, self.b);
        let centre = DVec3::new((a0 + a1) / 2.0, 0.0, (b0 + b1) / 2.0);
        let top = self.top;
        let tilt = (rng.range(-0.035, 0.035), rng.range(-0.05, 0.05));
        let arris = rng.range(BLOCK_ARRIS.0, BLOCK_ARRIS.1);
        // Chipped corners: each corner of the outline cut back on both sides.
        let span = (a1 - a0).min(b1 - b0);
        // Most corners stay crisp, sawn square; a few have broken back.
        let chip = |rng: &mut Random| {
            let pick = rng.next();
            if pick < 0.45 {
                let most = (span * 0.3).min(0.42);
                (rng.range(0.08, most), rng.range(0.08, most))
            } else if pick < 0.8 {
                (rng.range(0.02, 0.07), rng.range(0.02, 0.07))
            } else {
                (0.012, 0.012)
            }
        };
        let chips = [chip(rng), chip(rng), chip(rng), chip(rng)];
        // Outline, counter-clockwise from the -b face's start.
        let corners = [(a0, b0), (a1, b0), (a1, b1), (a0, b1)];
        let mut outline: Vec<(f64, f64)> = Vec::with_capacity(8);
        for (k, &(a, b)) in corners.iter().enumerate() {
            let (into_a, into_b) = (-(a - centre.x).signum(), -(b - centre.z).signum());
            let (cut_a, cut_b) = chips[k];
            // Arrive along the previous side, leave along the next.
            if k % 2 == 0 {
                outline.push((a, b + into_b * cut_b));
                outline.push((a + into_a * cut_a, b));
            } else {
                outline.push((a + into_a * cut_a, b));
                outline.push((a, b + into_b * cut_b));
            }
        }
        // Corners of some blocks have spalled away from the top down.
        let spalled = [
            (rng.next() < 0.3).then(|| (rng.next() * 4.0) as usize % 4),
            (rng.next() < 0.12).then(|| (rng.next() * 4.0) as usize % 4),
        ];
        let height = top - self.base;
        let spall_drop = rng.range(0.15, 0.32) * height.min(1.2);
        let tint_pick = rng.next();
        let value = rng.range(0.92, 1.06) as f32;
        let tint = BLOCK_TINTS[(tint_pick * BLOCK_TINTS.len() as f64) as usize].map(|c| c * value);
        let face_tint = tint.map(|c| c * FACE_SHADE);
        let foot_tint = tint.map(|c| c * FOOT_SHADE);
        let sawn = rng.next() < 0.6;
        let surface_y = |a: f64, b: f64, corner: Option<usize>| {
            let y = top + tilt.0 * (a - centre.x) + tilt.1 * (b - centre.z);
            if corner.is_some() && spalled.contains(&corner) {
                y - spall_drop
            } else {
                y
            }
        };
        // Which original corner an outline point belongs to.
        let corner_of = |k: usize| k / 2;
        let inset = |k: usize, by: f64| {
            let (a, b) = outline[k];
            // Pull in square to both sides, keeping the chamfer parallel.
            (
                a + (centre.x - a).signum() * by,
                b + (centre.z - b).signum() * by,
            )
        };
        let (skew_sin, skew_cos) = self.skew.sin_cos();
        let place = |a: f64, y: f64, b: f64| {
            let (da, db) = (a - centre.x, b - centre.z);
            world(
                centre.x + da * skew_cos - db * skew_sin,
                y,
                centre.z + da * skew_sin + db * skew_cos,
            )
        };
        // Rings: the toe sunk into what it stands on, a rough lower course
        // pushed out a little, the face's top under the arris, and the top
        // inside it.
        let n = outline.len();
        let mut rings: Vec<Vec<(DVec3, f64)>> = vec![Vec::new(); 4];
        for (k, &(a, b)) in outline.iter().enumerate() {
            let corner = Some(corner_of(k));
            let face_top = surface_y(a, b, corner) - arris * rng.range(0.6, 1.5);
            // Split faces bulge unevenly; sawn ones stay nearly flat.
            let swell = if sawn {
                rng.range(-0.01, 0.02)
            } else {
                rng.range(-0.01, 0.025)
            };
            let (ma, mb) = inset(k, -swell);
            rings[0].push((place(a, self.base - 0.06, b), -0.7));
            rings[1].push((place(ma, self.base + (face_top - self.base) * 0.4, mb), 0.0));
            // A spalled corner shows fresh, pale stone where it broke.
            let lip = if spalled.contains(&corner) { 1.0 } else { 0.4 };
            rings[2].push((place(a, face_top, b), lip));
            let (ia, ib) = inset(k, arris * rng.range(0.6, 1.6));
            rings[3].push((place(ia, surface_y(ia, ib, corner), ib), 1.0));
        }
        for k in 0..n {
            let next = (k + 1) % n;
            let (a, b) = outline[k];
            let (na, nb) = outline[next];
            let outward_ab = DVec3::new(nb - b, 0.0, -(na - a));
            let facing = world(outward_ab.x, 0.0, outward_ab.z) - world(0.0, 0.0, 0.0);
            let from_centre = world(a - centre.x, 0.0, b - centre.z) - world(0.0, 0.0, 0.0);
            let facing = if facing.dot(from_centre) < 0.0 {
                -facing
            } else {
                facing
            };
            // The long faces of a sawn block were cut flat and drilled.
            let long_face = (b - b0).abs() < 1e-6 && (nb - b0).abs() < 1e-6
                || (b - b1).abs() < 1e-6 && (nb - b1).abs() < 1e-6;
            let cut = if sawn && long_face { SAWN } else { 0.0 };
            for band in 0..3 {
                let (lo, hi) = (&rings[band], &rings[band + 1]);
                // The arris above the face is struck, never sawn; the foot of
                // the face sits in the drift's shade.
                let (low_shade, high_shade, up, cut) = match band {
                    0 => (foot_tint, face_tint, DVec3::ZERO, cut),
                    1 => (face_tint, face_tint, DVec3::ZERO, cut),
                    _ => (face_tint, tint, DVec3::Y * 0.5, 0.0),
                };
                let corners = [
                    (lo[k].0, lo[k].1 + cut, low_shade),
                    (lo[next].0, lo[next].1 + cut, low_shade),
                    (hi[next].0, hi[next].1 + cut, high_shade),
                    (hi[k].0, hi[k].1 + cut, high_shade),
                ];
                faces.polygon(&corners, self.layer, facing + up);
            }
        }
        // The top, weathered stone barely crowned toward its middle, with its
        // lip as wear.
        let crown_y = surface_y(centre.x, centre.z, None) + rng.range(0.0, 0.01);
        let crown = place(centre.x, crown_y, centre.z);
        let cap: Vec<(DVec3, f64)> = rings[3].iter().map(|&(p, _)| (p, 0.2)).collect();
        faces.fan((crown, 0.0), &cap, self.layer, tint);
        crown_y
    }
}

/// How the loader left one place along the wall.
#[derive(Clone, Copy, PartialEq)]
enum Setting {
    /// One block the wall's full thickness.
    Single,
    /// Two narrower blocks side by side across the wall, at their own heights.
    Pair,
    /// A low slab with a smaller block left on top of it.
    Stacked,
    /// A low, broken stub.
    Stub,
}

fn cut_stone_geometry(w: f64, h: f64, d: f64) -> Mesh {
    let along_x = w > d;
    let (length, thickness) = if along_x { (w, d) } else { (d, w) };
    // Walls across X stop short of the corner squares the Z walls fill.
    let span = if along_x {
        length - thickness * 2.0
    } else {
        length
    };
    // Wall space: `a` along the wall, `b` across it, y up.
    let world = |a: f64, y: f64, b: f64| {
        if along_x {
            DVec3::new(a, y, b)
        } else {
            DVec3::new(b, y, -a)
        }
    };
    let mut rng = Random::new(4021.0 + length.round());
    // Lay the blocks end to end, the last one taking up the slack.
    let mut spans = Vec::new();
    let mut at = -span / 2.0;
    while at < span / 2.0 - 0.01 {
        let mut block = rng.range(BLOCK_LENGTH.0, BLOCK_LENGTH.1);
        if span / 2.0 - (at + block) < BLOCK_LENGTH.0 {
            block = span / 2.0 - at;
        }
        spans.push((at, at + block));
        at += block;
    }
    let mut faces = Faces::default();
    let mut previous = Setting::Single;
    for (i, &(a0, a1)) in spans.iter().enumerate() {
        let gap = rng.range(BLOCK_GAP.0, BLOCK_GAP.1) / 2.0;
        let (a0, a1) = (
            if i == 0 && along_x { a0 } else { a0 + gap },
            if i + 1 == spans.len() && along_x {
                a1
            } else {
                a1 - gap
            },
        );
        let b0 = -thickness / 2.0 + rng.range(0.0, 0.05);
        let b1 = thickness / 2.0 - rng.range(0.0, 0.05);
        let layer = BLOCK_LAYER + (i % 61) as f64;
        // Never two of the odd settings in a row: the wall stays a wall.
        let pick = rng.next();
        let setting = if previous != Setting::Single || a1 - a0 < 1.5 {
            Setting::Single
        } else if pick < 0.2 {
            Setting::Pair
        } else if pick < 0.34 {
            Setting::Stacked
        } else if pick < 0.42 {
            Setting::Stub
        } else {
            Setting::Single
        };
        previous = setting;
        // Each block was set down by a loader a little askew; a short block
        // can turn further and still keep to the footprint.
        let skew_limit = 0.05 * (1.8 / (a1 - a0)).min(1.0);
        let skew = rng.range(-skew_limit, skew_limit);
        let block = |a: (f64, f64), b: (f64, f64), base: f64, top: f64, skew: f64| Block {
            a,
            b,
            base,
            top,
            skew,
            layer,
        };
        match setting {
            Setting::Single => {
                let top = h * rng.range(0.78, 1.2);
                block((a0, a1), (b0, b1), 0.0, top, skew).build(&mut faces, &mut rng, &world);
            }
            Setting::Pair => {
                let split = rng.range(-0.25, 0.25);
                let joint = rng.range(0.05, 0.1) / 2.0;
                let (low, high) = (h * rng.range(0.72, 0.92), h * rng.range(1.0, 1.2));
                let outer_high = rng.next() < 0.5;
                for (k, b) in [(b0, split - joint), (split + joint, b1)]
                    .into_iter()
                    .enumerate()
                {
                    let top = if (k == 1) == outer_high { high } else { low };
                    let skew = rng.range(-0.025, 0.025);
                    block((a0, a1), b, 0.0, top, skew).build(&mut faces, &mut rng, &world);
                }
            }
            Setting::Stacked => {
                let slab = h * rng.range(0.52, 0.66);
                let seat =
                    block((a0, a1), (b0, b1), 0.0, slab, skew).build(&mut faces, &mut rng, &world);
                // The block on top, shorter and narrower, left off-centre.
                let (la, lb) = (
                    (a1 - a0) * rng.range(0.5, 0.72),
                    (b1 - b0) * rng.range(0.55, 0.8),
                );
                let ca = (a0 + a1) / 2.0 + rng.range(-0.5, 0.5) * ((a1 - a0) - la);
                let cb = rng.range(-0.5, 0.5) * ((b1 - b0) - lb);
                let top = seat + h * rng.range(0.4, 0.55);
                let skew = skew + rng.range(-0.12, 0.12);
                block(
                    (ca - la / 2.0, ca + la / 2.0),
                    (cb - lb / 2.0, cb + lb / 2.0),
                    seat - 0.03,
                    top,
                    skew,
                )
                .build(&mut faces, &mut rng, &world);
            }
            Setting::Stub => {
                let top = h * rng.range(0.6, 0.76);
                block((a0, a1), (b0, b1), 0.0, top, skew).build(&mut faces, &mut rng, &world);
            }
        }
    }
    // Struck and weathered, not sawn: the blocks' edges run ragged.
    let mut blocks = faces.mesh().to_non_indexed();
    weather_edges(&mut blocks, BLOCK_EDGE_SPAN);
    let mut blocks = blocks.to_creased_normals(BLOCK_CREASE);
    let mut sand = Faces::default();
    joint_drifts(&mut sand, &spans, thickness, length, &world);
    let sand = sand.mesh().to_non_indexed();
    blocks.positions.extend(sand.positions);
    blocks.normals.extend(sand.normals);
    blocks.uvs.extend(sand.uvs);
    blocks.colors.extend(sand.colors);
    blocks
}

/// How far a joint's sand drift runs along the wall, out from its face and up
/// it, metres (ranges).
const DRIFT_ALONG: (f64, f64) = (0.45, 0.95);
const DRIFT_OUT: (f64, f64) = (0.45, 0.95);
const DRIFT_HEIGHT: (f64, f64) = (0.18, 0.45);

/// Wind-blown sand banked into the joints between the blocks, on both faces of
/// the wall: a low wedge against the stone, shaded as the floor's own sand (the
/// sandstone shader's skirt). Visual only; the collider stays the wall's box. A
/// stream of its own, so the blocks keep their layout.
fn joint_drifts(
    faces: &mut Faces,
    spans: &[(f64, f64)],
    thickness: f64,
    length: f64,
    world: &dyn Fn(f64, f64, f64) -> DVec3,
) {
    let mut rng = Random::new(9011.0 + length.round());
    let sand = [0.97f32, 0.97, 0.97];
    for &(joint, _) in spans.iter().skip(1) {
        for side in [-1.0, 1.0] {
            if rng.next() < 0.25 {
                continue;
            }
            let face = side * thickness / 2.0;
            let along = rng.range(DRIFT_ALONG.0, DRIFT_ALONG.1);
            let out = rng.range(DRIFT_OUT.0, DRIFT_OUT.1);
            let height = rng.range(DRIFT_HEIGHT.0, DRIFT_HEIGHT.1);
            let lean = rng.range(-0.25, 0.25);
            let inner = face - side * 0.12;
            let left = world(joint - along, 0.0, inner);
            let right = world(joint + along * rng.range(0.7, 1.2), 0.0, inner);
            let toe = world(joint + lean, 0.0, face + side * out);
            let crest = world(joint + lean * 0.3, height, inner);
            let facing = world(0.0, 1.0, side) - world(0.0, 0.0, 0.0);
            for corners in [[left, crest, toe], [crest, right, toe]] {
                let corners = corners.map(|p| (p, SKIRT, sand));
                faces.polygon(&corners, BLOCK_LAYER, facing);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Shells hit a tooth where it is drawn: its crown and its faces keep within the
    /// tolerance of the pyramid it collides as.
    #[test]
    fn dragon_teeth_fill_the_pyramid_shells_hit() {
        let (w, h, d) = (1.8, 1.84, 1.8);
        for variant in 0..4 {
            let mesh = tooth_geometry(w, h, d, variant);
            let ToothProfile { yaw, top_scale } = dragon_tooth_profile(variant);
            let turn = yaw.cos().abs() + yaw.sin().abs();
            let mut top = f64::NEG_INFINITY;
            for p in &mesh.positions {
                let [x, y, z] = p.map(f64::from);
                let up = y / h + 0.5;
                top = top.max(up);
                if y > h * 0.44 {
                    continue; // The crown's hollow.
                }
                // Back in the unit box's own axes, the point lies on one of its sides.
                let half = w * 0.5 * (1.0 - (1.0 - top_scale) * up) / turn;
                let across = (x * yaw.cos() - z * yaw.sin()).abs();
                let along = (z * yaw.cos() + x * yaw.sin()).abs();
                let short = (across.max(along) - half).abs();
                assert!(short < TOOTH_TOLERANCE * w, "{short} at {p:?}");
            }
            assert!(top > 1.0 - TOOTH_TOLERANCE, "{top}");
        }
    }
}
