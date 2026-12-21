//! Loose stones lying about Dusty Dig's playing floor: flat chips and flakes gathered
//! on its broken ground, crisp where the floor's bake runs out of texels. None stands
//! higher than a tank's track link, so they never read as cover.

use std::f64::consts::PI;

use super::quarry_ground_detail::broken_ground;
use super::quarry_scenery::wall_drift_height;
use super::quarry_soil::road_distance;
use super::quarry_surfaces::{RubbleStone, STONE_SEAT, sandstone_scatter};
use super::quarry_terrain::quarry_ground_drop;
use crate::scene::Node;
use crate::sim::arena::{BOUNDARY_THICKNESS, spawn_positions};
use crate::sim::kinds::Team;
use crate::sim::math::Random;
use crate::sim::model_data::ARENA;
use crate::sim::quarry_layout::quarry_layout;

/// Places tried for a cluster, and the most stones one holds.
const CLUSTERS: usize = 650;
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

/// The floor's stones, one merged mesh per quadrant of the arena.
pub(super) fn yard_stones() -> Vec<Node> {
    let mut rng = Random::new(6421.0);
    let covers = quarry_layout();
    let mut pads = spawn_positions(Team::Red, 1.0).to_vec();
    pads.extend(spawn_positions(Team::Blue, 1.0));
    let clear = |x: f64, z: f64| {
        x.abs().max(z.abs()) < ARENA - 1.0
            && road_distance(x, z, (x * 0.055).sin()) > ROAD_CLEAR
            && covers.iter().all(|c| {
                (x - c.x).abs() > c.w / 2.0 + CLEARANCE || (z - c.z).abs() > c.d / 2.0 + CLEARANCE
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
            if kept && clear(x, z) {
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
    stones
        .iter()
        .filter(|stones| !stones.is_empty())
        .map(|stones| sandstone_scatter(stones))
        .collect()
}
