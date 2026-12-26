//! Senda's ground: how high it stands over the level, as the tract is graded. Senda
//! Parkway runs down along the top of the bank from the north-east to the west; Rumbo
//! stands on a terrace under it and climbs east; Gaviota lies on the lowest terrace, a
//! planted slope below Rumbo's south row; Neblina runs down past both, and the hillside
//! rises east of the cul-de-sacs. The streets' heights are the real ones, read along
//! their centre lines from the public lidar survey, at [`RISE`] of their height.
//!
//! The simulation stays planar: its bodies, shells and covers stand on a floor at `y = 0`
//! everywhere, and a height there is a height over the ground. What draws the level
//! lifts everything by [`senda_height`] where it stands, and tilts what drives or lies on
//! the slope to it. So a shell follows the ground it flies over, and no rule, bot or
//! replicated pose knows the ground's height.
//!
//! The height is linear over the triangles of a grid ([`TERRAIN_STEP`]), split as
//! [`crate::geometry`]'s planes are, so a mesh with its vertices on the grid lies exactly
//! on it.

use std::sync::OnceLock;

use glam::DVec2;

use super::arena::spawn_positions;
use super::kinds::Team;
use super::senda_layout::{
    CUL_DE_SAC_RADIUS, PARKWAY, SENDA_PARKWAY_HALF, SENDA_SCALE, SIDEWALK, STREET_HALF, Street,
    WAY_PARKWAY, WAY_PATH, senda_houses,
};
use super::senda_yards::{Lot, senda_lots};

/// The grid's step and how far it reaches from the arena's middle (design metres). Past
/// it the ground keeps its edge's height.
pub const TERRAIN_STEP: f64 = 1.0;
pub const TERRAIN_REACH: f64 = 84.0;
const NODES: usize = (2.0 * TERRAIN_REACH / TERRAIN_STEP) as usize + 1;

/// Design metres of height for a real metre: three quarters of the tract's own scale
/// (0.533 game m a real metre), since the level draws the streets shorter than that and
/// the slopes between the rows narrower, which would stand them too steep to drive.
const RISE: f64 = 0.4;
/// The real height (m above the sea) the level's floor counts from: Gaviota's bend.
const DATUM: f64 = 62.8;

/// The streets' real heights (m above the sea) along their centre lines, each at a
/// distance (design m) along its trace: Senda Parkway from the west, falling the whole
/// way to it, Neblina down to its bend and up Gaviota, and Rumbo from Neblina.
const PARKWAY_HEIGHTS: &[(f64, f64)] = &[
    (0.0, 65.6),
    (8.0, 66.6),
    (16.0, 67.6),
    (24.7, 69.4),
    (31.9, 72.0),
    (43.9, 77.2),
    (54.0, 81.4),
    (62.9, 84.4),
    (71.3, 87.0),
    (79.9, 89.2),
    (97.0, 93.0),
    (117.0, 98.6),
    (131.6, 103.2),
    (146.4, 104.4),
    (166.1, 104.4),
];
const NEBLINA_GAVIOTA_HEIGHTS: &[(f64, f64)] = &[
    (0.0, 68.3),
    (10.1, 67.8),
    (20.0, 66.5),
    (30.0, 64.9),
    (40.0, 63.6),
    (47.3, 63.1),
    (57.8, 62.8),
    (68.2, 63.5),
    (81.5, 64.5),
    (93.4, 65.4),
    (105.0, 66.0),
];
const RUMBO_HEIGHTS: &[(f64, f64)] = &[
    (0.0, 65.6),
    (9.4, 66.2),
    (14.4, 66.8),
    (26.0, 69.0),
    (38.7, 71.4),
    (50.8, 73.6),
    (62.7, 74.9),
    (68.3, 75.1),
];
/// The real heights (m above the sea) along the grid's four edges, corner to corner: the
/// neighbouring tract's terraces north, the ridge road east, the lower streets south and
/// the older rows west.
const NORTH_EDGE: &[(f64, f64)] = &[
    (-84.0, 74.0),
    (-40.0, 75.0),
    (-20.0, 80.0),
    (0.0, 88.0),
    (30.0, 95.0),
    (60.0, 104.0),
    (84.0, 105.0),
];
const EAST_EDGE: &[(f64, f64)] = &[
    (-84.0, 105.0),
    (-40.0, 100.0),
    (0.0, 94.3),
    (30.0, 93.0),
    (54.0, 86.0),
    (84.0, 78.0),
];
const SOUTH_EDGE: &[(f64, f64)] = &[(-84.0, 61.0), (-20.0, 59.6), (40.0, 61.6), (84.0, 78.0)];
const WEST_EDGE: &[(f64, f64)] = &[
    (-84.0, 74.0),
    (-60.0, 71.0),
    (-40.0, 66.2),
    (0.0, 63.2),
    (84.0, 61.0),
];

/// How far (design m) a house's level pad stands over its street, before its garage.
const PAD_OVER_STREET: f64 = 0.12;
/// How far (design m) round a spawn pad the ground is level.
const SPAWN_LEVEL: f64 = 3.0;
/// Passes of the smoothing that rounds the graded slopes' tops and toes.
const ROUNDING: usize = 3;
/// The steepest a graded slope may stand (metres up a metre), and the passes that cut a
/// steeper one back into the ground round it.
const STEEPEST: f64 = 0.5;
const CUTS: usize = 60;
/// How far (design m) past a house's walls its ground is always level, and how near a
/// lot or street a spawn pad's height follows it.
const HOUSE_MARGIN: f64 = 0.8;
const BENCH_NEAR: f64 = 8.0;
/// How far the over-relaxed solve runs, and its factor.
const SWEEPS: usize = 260;
const OVER_RELAX: f64 = 1.93;

/// The height grid, row by row from the north-west corner, in design metres.
pub struct Terrain {
    heights: Vec<f64>,
}

/// The level's ground, solved once a process.
pub fn terrain() -> &'static Terrain {
    static TERRAIN: OnceLock<Terrain> = OnceLock::new();
    TERRAIN.get_or_init(Terrain::solve)
}

/// The ground's height (world m) at a world position on Senda.
pub fn senda_height(x: f64, z: f64) -> f64 {
    terrain().height(DVec2::new(x, z) / SENDA_SCALE) * SENDA_SCALE
}

/// The ground's slope at a world position on Senda: metres up for a metre along x and
/// along z, over about a tank's length so a hull rides over the grid's facets.
pub fn senda_slope(x: f64, z: f64) -> DVec2 {
    const REACH: f64 = 1.4;
    let height = |dx: f64, dz: f64| senda_height(x + dx, z + dz);
    DVec2::new(
        height(REACH, 0.0) - height(-REACH, 0.0),
        height(0.0, REACH) - height(0.0, -REACH),
    ) / (2.0 * REACH)
}

/// A real height as the level's (design m).
fn risen(real: f64) -> f64 {
    (real - DATUM) * RISE
}

/// A profile's value at `s`, linear between its points and level past its ends.
fn profile(points: &[(f64, f64)], s: f64) -> f64 {
    let first = points[0];
    if s <= first.0 {
        return first.1;
    }
    for pair in points.windows(2) {
        let ((a, from), (b, to)) = (pair[0], pair[1]);
        if s <= b {
            return from + (to - from) * (s - a) / (b - a);
        }
    }
    points[points.len() - 1].1
}

/// A street's height (design m) `s` metres along its centre line.
pub fn street_height(street: Street, s: f64) -> f64 {
    risen(profile(
        match street {
            Street::SendaParkway => PARKWAY_HEIGHTS,
            Street::NeblinaGaviota => NEBLINA_GAVIOTA_HEIGHTS,
            Street::Rumbo => RUMBO_HEIGHTS,
        },
        s,
    ))
}

impl Terrain {
    fn solve() -> Terrain {
        let node = |k: usize| {
            DVec2::new((k % NODES) as f64, (k / NODES) as f64) * TERRAIN_STEP
                - DVec2::splat(TERRAIN_REACH)
        };
        let houses = senda_houses();
        let lots = senda_lots(&houses);
        let streets: Vec<(DVec2, f64)> = (0..NODES * NODES)
            .filter_map(|k| Some((node(k), graded(node(k), &[], &[])?)))
            .collect();
        let pads: Vec<f64> = lots.iter().map(|lot| pad_height(lot, &streets)).collect();
        let mut fixed: Vec<Option<f64>> = (0..NODES * NODES)
            .map(|k| graded(node(k), &lots, &pads).or_else(|| edge(node(k))))
            .collect();
        let mut heights = first_guess(&fixed);
        relax(&mut heights, &fixed);
        // The spawn pads lie level on the slopes, each at the height the slope gives it.
        let solved = Terrain { heights };
        // A pad beside a lot or a street keeps within reach of it at the steepest grade.
        let bench = |at: DVec2| {
            let (mut low, mut high) = (f64::NEG_INFINITY, f64::INFINITY);
            for (k, fixed) in fixed.iter().enumerate() {
                let gap = node(k).distance(at) - SPAWN_LEVEL;
                if let Some(height) = fixed
                    && gap < BENCH_NEAR
                {
                    let step = gap.max(0.0) * STEEPEST * 0.8;
                    low = low.max(height - step);
                    high = high.min(height + step);
                }
            }
            solved.height(at).min(high).max(low)
        };
        let benches: Vec<(DVec2, f64)> = [Team::Blue, Team::Red]
            .into_iter()
            .flat_map(|team| spawn_positions(team, 1.0))
            .map(|spawn| {
                let at = DVec2::new(spawn.x, spawn.z);
                (at, bench(at))
            })
            .collect();
        for (k, fixed) in fixed.iter_mut().enumerate() {
            let p = node(k);
            if let (None, Some((_, height))) = (
                *fixed,
                benches.iter().find(|(at, _)| at.distance(p) < SPAWN_LEVEL),
            ) {
                *fixed = Some(*height);
            }
        }
        let mut heights = solved.heights;
        relax(&mut heights, &fixed);
        let level = fixed.clone();
        // Where a slope still stands too steep between two pads, everything but the
        // streets, the houses' own ground and the spawn benches gives way to it: the
        // yards, and Senda Parkway's path, whose walkers mind a grade less than a street.
        for (k, fixed) in fixed.iter_mut().enumerate() {
            let p = node(k);
            let house = lots.iter().any(|lot| lot.in_house(p, -HOUSE_MARGIN));
            let bench = benches.iter().any(|(at, _)| at.distance(p) < SPAWN_LEVEL);
            let way = Street::SendaParkway.line().signed_distance(p);
            let path = way < -(SENDA_PARKWAY_HALF + WAY_PARKWAY / 2.0) && on_way_path(p);
            let street = on_street(p) && !path;
            if !(house || bench || street || edge(p).is_some()) {
                *fixed = None;
            }
        }
        for _ in 0..CUTS {
            cut_back(&mut heights, &fixed);
        }
        for _ in 0..ROUNDING {
            round_off(&mut heights, &level);
        }
        Terrain { heights }
    }

    /// The ground's height (design m) at `p` (design m).
    pub fn height(&self, p: DVec2) -> f64 {
        let last = (NODES - 1) as f64;
        let grid = ((p + DVec2::splat(TERRAIN_REACH)) / TERRAIN_STEP)
            .clamp(DVec2::ZERO, DVec2::splat(last));
        let cell = grid.floor().min(DVec2::splat(last - 1.0));
        let (u, v) = (grid.x - cell.x, grid.y - cell.y);
        let at = cell.y as usize * NODES + cell.x as usize;
        let (a, d) = (self.heights[at], self.heights[at + 1]);
        let (b, c) = (self.heights[at + NODES], self.heights[at + NODES + 1]);
        // Each cell splits from its (x0, z1) corner to its (x1, z0) one.
        if u + v <= 1.0 {
            a + (d - a) * u + (b - a) * v
        } else {
            c + (b - c) * (1.0 - u) + (d - c) * (1.0 - v)
        }
    }

    /// The grid's heights (design m) row by row from the north-west, and its nodes a side.
    pub fn grid(&self) -> (&[f64], usize) {
        (&self.heights, NODES)
    }
}

/// The height of a lot's level pad (design m): its street's before its house, or on a
/// corner where the cross street runs lower or higher, within a yard's grade of both.
/// `streets` are the street nodes and their heights.
fn pad_height(lot: &Lot, streets: &[(DVec2, f64)]) -> f64 {
    let street = lot.house.row.street();
    let wanted = street_height(street, street.line().along(lot.centre)) + PAD_OVER_STREET;
    let (mut low, mut high) = (f64::NEG_INFINITY, f64::INFINITY);
    for &(p, height) in streets {
        let (u, v) = lot.local(p);
        let out = DVec2::new(u.abs() - lot.half_width, v.abs() - lot.half_depth);
        let gap = out.max(DVec2::ZERO).length();
        if gap < BENCH_NEAR {
            let step = gap * STEEPEST;
            low = low.max(height - step);
            high = high.min(height + step);
        }
    }
    if low > high {
        return (low + high) / 2.0;
    }
    wanted.clamp(low, high)
}

/// Whether `p` lies on Senda Parkway's south verge, off every other street.
fn on_way_path(p: DVec2) -> bool {
    [Street::NeblinaGaviota, Street::Rumbo]
        .into_iter()
        .all(|street| street.line().distance(p) > STREET_HALF + PARKWAY + SIDEWALK + 1.0)
}

/// Whether `p` lies on a street or its walks.
fn on_street(p: DVec2) -> bool {
    graded(p, &[], &[]).is_some()
}

/// The graded height at `p` where the tract's grading fixes it: the streets with their
/// walks and the lots' pads.
fn graded(p: DVec2, lots: &[Lot], pads: &[f64]) -> Option<f64> {
    // Where Neblina meets Senda Parkway and Rumbo meets Neblina, each street's height by
    // how near its middle `p` lies, so one runs smoothly into the other.
    let (mut total, mut weight) = (0.0, 0.0);
    for street in Street::ALL {
        let line = street.line();
        let signed = line.signed_distance(p);
        let half = match street {
            Street::SendaParkway if signed < 0.0 => SENDA_PARKWAY_HALF + WAY_PARKWAY + WAY_PATH,
            Street::SendaParkway => SENDA_PARKWAY_HALF + PARKWAY + SIDEWALK,
            _ => STREET_HALF + PARKWAY + SIDEWALK,
        } + TERRAIN_STEP * 0.5;
        let circle = street
            .cul_de_sac()
            .map_or(f64::INFINITY, |middle| middle.distance(p))
            - (CUL_DE_SAC_RADIUS + PARKWAY + SIDEWALK + TERRAIN_STEP * 0.5);
        let inside = (half - signed.abs()).max(-circle);
        if inside > 0.0 {
            let near = inside * inside + 1e-3;
            total += street_height(street, line.along(p)) * near;
            weight += near;
        }
    }
    if weight > 0.0 {
        return Some(total / weight);
    }
    // A lot is level from its back wall to its house's front; its front yard falls to the
    // sidewalk. A house near its lot's side keeps its own level past the line.
    let lots = || lots.iter().zip(pads);
    lots()
        .find(|(lot, _)| lot.in_house(p, -HOUSE_MARGIN))
        .or_else(|| {
            lots().find(|(lot, _)| {
                lot.inside(p) > 0.0 && lot.local(p).1 < lot.half_depth + HOUSE_MARGIN
            })
        })
        .map(|(_, &height)| height)
}

/// The height at `p` on the grid's edges.
fn edge(p: DVec2) -> Option<f64> {
    let far = TERRAIN_REACH - TERRAIN_STEP / 2.0;
    let real = if p.y < -far {
        profile(NORTH_EDGE, p.x)
    } else if p.y > far {
        profile(SOUTH_EDGE, p.x)
    } else if p.x < -far {
        profile(WEST_EDGE, p.y)
    } else if p.x > far {
        profile(EAST_EDGE, p.y)
    } else {
        return None;
    };
    Some(risen(real))
}

/// Every node's height to start the solve from: the fixed ones', and between them along
/// each row the line from one to the next.
fn first_guess(fixed: &[Option<f64>]) -> Vec<f64> {
    let mut heights = vec![0.0; fixed.len()];
    for (row, fixed) in heights.chunks_mut(NODES).zip(fixed.chunks(NODES)) {
        let mut last = 0;
        for i in 0..NODES {
            let Some(height) = fixed[i] else { continue };
            let from = fixed[last].unwrap_or(height);
            for (k, node) in row[last..=i].iter_mut().enumerate() {
                let share = k as f64 / (i - last).max(1) as f64;
                *node = from + (height - from) * share;
            }
            last = i;
        }
    }
    heights
}

/// Settles the free nodes to the mean of their neighbours, an even grade from every fixed
/// height to the next (successive over-relaxation).
fn relax(heights: &mut [f64], fixed: &[Option<f64>]) {
    for (height, fixed) in heights.iter_mut().zip(fixed) {
        if let Some(fixed) = fixed {
            *height = *fixed;
        }
    }
    for _ in 0..SWEEPS {
        for j in 1..NODES - 1 {
            for i in 1..NODES - 1 {
                let k = j * NODES + i;
                if fixed[k].is_none() {
                    heights[k] += (mean_round(heights, k) - heights[k]) * OVER_RELAX;
                }
            }
        }
    }
}

fn mean_round(heights: &[f64], k: usize) -> f64 {
    (heights[k - 1] + heights[k + 1] + heights[k - NODES] + heights[k + NODES]) / 4.0
}

/// Eases every step between two neighbours steeper than [`STEEPEST`], out of the free
/// nodes: the higher gives way and the lower rises, so a slope too steep where the pads
/// crowd it spreads into the ground round it.
fn cut_back(heights: &mut [f64], fixed: &[Option<f64>]) {
    let most = STEEPEST * TERRAIN_STEP * std::f64::consts::FRAC_1_SQRT_2;
    for j in 0..NODES - 1 {
        for i in 0..NODES - 1 {
            let k = j * NODES + i;
            for other in [k + 1, k + NODES] {
                let step = heights[other] - heights[k];
                let over = (step.abs() - most).max(0.0).copysign(step);
                match (fixed[k].is_none(), fixed[other].is_none()) {
                    (true, true) => {
                        heights[k] += over / 2.0;
                        heights[other] -= over / 2.0;
                    }
                    (true, false) => heights[k] += over,
                    (false, true) => heights[other] -= over,
                    (false, false) => {}
                }
            }
        }
    }
}

/// Rounds the slopes' tops and toes a little: every free node beside a fixed one, and the
/// free ones round it, moves halfway to its neighbours' mean, the paving and pads kept.
fn round_off(heights: &mut [f64], fixed: &[Option<f64>]) {
    let before = heights.to_vec();
    for j in 1..NODES - 1 {
        for i in 1..NODES - 1 {
            let k = j * NODES + i;
            if fixed[k].is_none() {
                heights[k] = (before[k] + mean_round(&before, k)) / 2.0;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_streets_keep_their_surveyed_heights_and_run_down_west() {
        let ground = terrain();
        for street in Street::ALL {
            let line = street.line();
            // Between the junctions, where two streets' heights blend.
            let mut s = 14.0;
            while s < line.length() - 2.0 {
                let (at, _) = line.at(s);
                let crossing = Street::ALL
                    .into_iter()
                    .any(|other| other != street && other.line().distance(at) < 12.0);
                if !crossing && at.x.abs().max(at.y.abs()) < TERRAIN_REACH - 2.0 {
                    let (height, wanted) = (ground.height(at), street_height(street, s));
                    assert!(
                        (height - wanted).abs() < 0.12,
                        "{street:?} at {s}: {height} for {wanted}"
                    );
                }
                s += 3.0;
            }
        }
        let way: Vec<f64> = (0..14)
            .map(|k| street_height(Street::SendaParkway, f64::from(k) * 10.0))
            .collect();
        assert!(way.windows(2).all(|pair| pair[0] < pair[1]), "{way:?}");
    }

    #[test]
    fn every_house_and_spawn_pad_stands_on_level_ground() {
        let ground = terrain();
        for house in senda_houses() {
            let middle = ground.height(DVec2::new(house.x, house.z));
            let facing = house.facing();
            let along = DVec2::new(facing.y, -facing.x);
            for (u, v) in [(-0.45, -0.45), (0.45, -0.45), (0.45, 0.45), (-0.45, 0.45)] {
                let corner =
                    DVec2::new(house.x, house.z) + along * house.w * u + facing * house.d * v;
                let step = (ground.height(corner) - middle).abs();
                // The front corners reach the sloping sidewalk; the footing covers the rest.
                assert!(step < 0.3, "{step} at a corner of {house:?}");
            }
        }
        for spawn in [Team::Blue, Team::Red]
            .into_iter()
            .flat_map(|team| spawn_positions(team, 1.0))
        {
            let at = DVec2::new(spawn.x, spawn.z);
            for k in 0..8 {
                let rim = at + DVec2::from_angle(f64::from(k) * 0.785) * 2.3;
                let step = (ground.height(rim) - ground.height(at)).abs();
                assert!(step < 0.15, "{step} across the pad at {at}");
            }
        }
    }

    #[test]
    fn no_slope_a_tank_can_reach_is_steeper_than_it_can_climb() {
        let mut steepest = (0.0, DVec2::ZERO);
        let mut z = -58.0;
        while z <= 58.0 {
            let mut x = -58.0;
            while x <= 58.0 {
                let slope = senda_slope(x * SENDA_SCALE, z * SENDA_SCALE).length();
                if slope > steepest.0 {
                    steepest = (slope, DVec2::new(x, z));
                }
                x += 1.0;
            }
            z += 1.0;
        }
        assert!(steepest.0 < 0.7, "{steepest:?}");
    }
}
