//! Loose stones lying about Dusty Dig's playing floor: flat chips and flakes gathered
//! on its broken ground, crisp where the floor's bake runs out of texels. None stands
//! higher than a tank's track link, so they never read as cover.

use std::f64::consts::PI;
use std::sync::Arc;

use glam::DVec3;

use super::model_primitives::shadowed;
use super::quarry_barriers::tooth_mound;
use super::quarry_ground_detail::broken_ground;
use super::quarry_scenery::wall_drift_height;
use super::quarry_soil::road_distance;
use super::quarry_surfaces::{
    RockSetting, RubbleStone, SKIRT, STONE_SEAT, sandstone_footing_height, sandstone_material,
    sandstone_rock_toe, sandstone_scatter, scatter_mesh,
};
use super::quarry_terrain::quarry_ground_drop;
use crate::geometry::Mesh;
use crate::scene::Node;
use crate::sim::arena::{BOUNDARY_THICKNESS, CoverDef, spawn_positions};
use crate::sim::kinds::{CoverKind, Team};

use crate::sim::math::Random;
use crate::sim::model_data::ARENA;
use crate::sim::quarry_layout::quarry_layout;
use crate::sim::quarry_rock_shape::quarry_rock_variant;

/// Places tried for a cluster, and the most stones one holds.
const CLUSTERS: usize = 400;
const CLUSTER_STONES: f64 = 7.0;
/// Reach of a cluster and clearance from cover and the wall, metres.
const CLUSTER_REACH: f64 = 1.5;
const CLEARANCE: f64 = 0.5;
/// Half width of the haul road kept clear, and radius of a spawn pad's, metres.
const ROAD_CLEAR: f64 = 5.0;
const PAD_CLEAR: f64 = 3.6;
/// Width of a stone, metres: its smallest, and how much more its largest.
const STONE_WIDTH: (f64, f64) = (0.12, 0.5);
/// Quadrants the stones are merged into, so the renderer culls them by cell.
const QUADRANTS: usize = 4;

/// Stones per metre knocked off each face of the boundary wall, how far from that face
/// they lie (the inner one, then the outer), and their widths, metres.
const WALL_STONES: f64 = 0.9;
const WALL_LIES: [(f64, f64); 2] = [(-0.05, 0.6), (0.0, 1.6)];
const WALL_WIDTH: (f64, f64) = (0.16, 0.44);
/// Length of one merged run of them, metres: about one scenery cell.
const WALL_RUN: f64 = 40.0;

/// Rubble at the foot of the boundary wall, thickest where a stretch has crumbled.
pub(super) fn wall_rubble() -> Vec<Node> {
    let mut rng = Random::new(3307.0);
    let runs = (2.0 * ARENA / WALL_RUN).ceil() as usize;
    let mut nodes = Vec::new();
    for side in 0..4 {
        for run in 0..runs {
            let start = -ARENA + run as f64 * WALL_RUN;
            let end = (start + WALL_RUN).min(ARENA);
            let mut stones = Vec::new();
            for (face, (near, far)) in WALL_LIES.into_iter().enumerate() {
                for _ in 0..((end - start) * WALL_STONES) as usize {
                    let along = rng.range(start, end);
                    let out = rng.range(near, far);
                    let large = rng.next();
                    let w = WALL_WIDTH.0 + WALL_WIDTH.1 * large * large;
                    let h = w * rng.range(0.45, 0.75);
                    let d = w * rng.range(0.65, 1.0);
                    let (rot_y, shade) = (rng.range(-PI, PI), rng.range(0.78, 1.08));
                    // Patches of fallen stone with bare foot between them.
                    let crumbled = (along * 0.31 + f64::from(side) * 2.1).sin()
                        + (along * 0.83 + face as f64).sin() * 0.6;
                    if rng.next() > 0.3 + 0.45 * crumbled {
                        continue;
                    }
                    let inner = face == 0;
                    let line = if inner {
                        ARENA - out
                    } else {
                        ARENA + BOUNDARY_THICKNESS + out
                    };
                    // They lie on the sand banked against that face.
                    let sand = wall_drift_height(inner, out);
                    let (x, z) = match side {
                        0 => (line, along),
                        1 => (-line, along),
                        2 => (along, line),
                        _ => (along, -line),
                    };
                    stones.push(RubbleStone {
                        x,
                        y: h * STONE_SEAT + sand - quarry_ground_drop(x, z),
                        z,
                        w,
                        h,
                        d,
                        rot_y,
                        shade,
                    });
                }
            }
            if !stones.is_empty() {
                nodes.push(sandstone_scatter(&stones));
            }
        }
    }
    nodes
}

/// Grass tufts at one rock's foot, how far out from its face they stand, blades in one,
/// and a blade's height and lean, metres. They hide nothing: a tank's track is taller.
const ROCK_TUFTS: usize = 5;
const TUFT_LIES: (f64, f64) = (0.3, 0.95);
const TUFT_BLADES: usize = 7;
const BLADE_HEIGHT: (f64, f64) = (0.4, 0.72);
const BLADE_LEAN: (f64, f64) = (0.15, 0.45);
/// Dead straw and sage, as multiples of the floor's own colour, which the sandstone
/// shader's skirt draws them in.
const STRAW: [f32; 3] = [1.25, 1.7, 1.35];
const SAGE: [f32; 3] = [0.62, 0.95, 0.75];

/// A tuft of dry grass.
struct Tuft {
    x: f64,
    y: f64,
    z: f64,
    blades: [(f64, f64, f64); TUFT_BLADES],
    tint: [f32; 3],
}

impl Tuft {
    /// Add its blades to `mesh`, a triangle for each side.
    fn grow(&self, mesh: &mut Mesh) {
        for (turn, height, lean) in self.blades {
            let (sin, cos) = turn.sin_cos();
            let foot = |side: f64| {
                [
                    self.x + (cos * 0.06 - sin * 0.07 * side),
                    self.y - 0.05,
                    self.z + (sin * 0.06 + cos * 0.07 * side),
                ]
            };
            let tip = [self.x + cos * lean, self.y + height, self.z + sin * lean];
            let (root, end) = (self.tint.map(|c| c * 0.55), self.tint.map(|c| c * 1.1));
            let blade = [(foot(-1.0), root), (foot(1.0), root), (tip, end)];
            for corner in [0, 1, 2, 2, 1, 0] {
                let (p, tint) = blade[corner];
                mesh.positions.push(p.map(|v| v as f32));
                mesh.normals.push([0.0, 1.0, 0.0]);
                mesh.uvs.push([0.0, SKIRT as f32]);
                mesh.colors.push(tint);
            }
        }
    }
}

/// Dry grass where a rock's shade keeps the ground damp a little longer: tufts in twos
/// and threes along its foot.
fn grass_tufts(
    covers: &[CoverDef],
    clear: &dyn Fn(f64, f64, Option<&CoverDef>) -> bool,
) -> Vec<Tuft> {
    let mut rng = Random::new(9173.0);
    let mut tufts = Vec::new();
    for rock in covers.iter().filter(|c| c.kind == CoverKind::Rock) {
        let variant = quarry_rock_variant(rock.x, rock.z);
        let toe = sandstone_rock_toe(rock.w, rock.h, rock.d, variant, RockSetting::Drift);
        let mut bearing = 0.0;
        for k in 0..ROCK_TUFTS {
            // Every third starts a new clump, on the open sides: in the shade behind a
            // rock nobody would see it.
            if k % 3 == 0 {
                bearing = rng.range(-0.3, PI + 0.2);
            }
            let angle = bearing + rng.range(-0.12, 0.12);
            let out = rng.range(TUFT_LIES.0, TUFT_LIES.1);
            let (sin, cos) = angle.sin_cos();
            // The toe's point farthest out that way, and a step beyond it.
            let foot = toe
                .iter()
                .copied()
                .max_by(|a, b| {
                    let along = |p: &DVec3| p.normalize().dot(DVec3::new(cos, 0.0, sin));
                    along(a).total_cmp(&along(b))
                })
                .unwrap_or_default();
            let place =
                foot + foot.normalize() * out + DVec3::new(-sin, 0.0, cos) * rng.range(-0.6, 0.6);
            let (dx, dz) = (place.x, place.z);
            let blades = std::array::from_fn(|b| {
                (
                    (b as f64 + rng.next()) / TUFT_BLADES as f64 * PI * 2.0,
                    rng.range(BLADE_HEIGHT.0, BLADE_HEIGHT.1),
                    rng.range(BLADE_LEAN.0, BLADE_LEAN.1),
                )
            });
            let dry = rng.range(0.25, 1.0) as f32;
            let (x, z) = (rock.x + dx, rock.z + dz);
            if clear(x, z, Some(rock)) {
                tufts.push(Tuft {
                    x,
                    y: sandstone_footing_height(rock.w, rock.d, variant, dx, dz),
                    z,
                    blades,
                    tint: std::array::from_fn(|c| SAGE[c] + (STRAW[c] - SAGE[c]) * dry),
                });
            }
        }
    }
    tufts
}

/// The floor's stones, the sand round the dragon's teeth and the grass at the rocks' feet,
/// one merged mesh per quadrant of the arena.
pub(super) fn yard_stones() -> Vec<Node> {
    let mut rng = Random::new(6421.0);
    let covers = quarry_layout();
    let mut pads = spawn_positions(Team::Red, 1.0).to_vec();
    pads.extend(spawn_positions(Team::Blue, 1.0));
    // `own` is the rock a tuft grows at, whose box its rounded foot lies inside.
    let clear = |x: f64, z: f64, own: Option<&CoverDef>| {
        x.abs().max(z.abs()) < ARENA - 1.0
            && road_distance(x, z, (x * 0.055).sin()) > ROAD_CLEAR
            && covers.iter().all(|c| {
                own.is_some_and(|own| std::ptr::eq(own, c))
                    || (x - c.x).abs() > c.w / 2.0 + CLEARANCE
                    || (z - c.z).abs() > c.d / 2.0 + CLEARANCE
            })
            && pads.iter().all(|p| (x - p.x).hypot(z - p.z) > PAD_CLEAR)
    };
    let mut stones: [Vec<RubbleStone>; QUADRANTS] = Default::default();
    for _ in 0..CLUSTERS {
        let (cx, cz) = (rng.range(-ARENA, ARENA), rng.range(-ARENA, ARENA));
        let count = 1 + (rng.next() * CLUSTER_STONES) as usize;
        let kept = rng.next() < 0.12 + 0.88 * broken_ground(cx, cz);
        for i in 0..count {
            let (angle, reach) = (rng.range(0.0, PI * 2.0), rng.next() * CLUSTER_REACH);
            let large = rng.next();
            let w = STONE_WIDTH.0 + STONE_WIDTH.1 * large.powi(if i == 0 { 1 } else { 3 });
            let h = w * rng.range(0.3, 0.5);
            let d = w * rng.range(0.65, 1.0);
            let (rot_y, shade) = (rng.range(-PI, PI), rng.range(0.78, 1.1));
            let (x, z) = (cx + angle.cos() * reach, cz + angle.sin() * reach);
            if kept && clear(x, z, None) {
                stones[usize::from(x > 0.0) + 2 * usize::from(z > 0.0)].push(RubbleStone {
                    x,
                    y: h * STONE_SEAT,
                    z,
                    w,
                    h,
                    d,
                    rot_y,
                    shade,
                });
            }
        }
    }
    let quadrant = |x: f64, z: f64| usize::from(x > 0.0) + 2 * usize::from(z > 0.0);
    // The sand banked round each dragon's tooth joins its quadrant's mesh.
    let mut meshes = stones.map(|stones| scatter_mesh(&stones));
    for tooth in covers.iter().filter(|c| c.kind == CoverKind::Teeth) {
        let mound = tooth_mound(tooth.w, tooth.d, tooth.x, tooth.z).to_non_indexed();
        let mesh = &mut meshes[quadrant(tooth.x, tooth.z)];
        mesh.positions.extend(mound.positions);
        mesh.normals.extend(mound.normals);
        mesh.uvs.extend(mound.uvs);
        mesh.colors.extend(mound.colors);
    }
    for tuft in &grass_tufts(&covers, &clear) {
        let mesh = &mut meshes[quadrant(tuft.x, tuft.z)];
        tuft.grow(mesh);
    }
    meshes
        .into_iter()
        .filter(|mesh| !mesh.positions.is_empty())
        .map(|mesh| shadowed(Arc::new(mesh), sandstone_material()))
        .collect()
}
