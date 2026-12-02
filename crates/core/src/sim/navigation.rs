//! Grid navigation for bots: an occupancy grid inflated by hull clearance and a
//! deterministic four-neighbor A*.

use std::cmp::Reverse;
use std::collections::BinaryHeap;
use std::sync::Arc;

use super::arena::{box_turn, cover_turn};
use super::data::ARENA;
use super::house_layout::HousePlan;
use super::structure_physics::ground_footprints;
use super::math::Vec2;
use super::tree_proportions::tree_proportions;
use super::types::{Cover, CoverKind};

/// A cell's side (m), and the standard arena's half extent and grid: a map larger than the
/// standard arena (a map scale above 1) takes as many more cells as cover it at the same
/// size, so a route keeps the same room off cover in metres (a cell's centre stands as
/// near a cover's grown box as on a standard map); a smaller map keeps the standard grid.
const CELL_SIZE: f64 = 1.5;
const HALF_ARENA: f64 = ARENA;
pub const GRID_SIZE: usize = 80; // ceil(2 * HALF_ARENA / CELL_SIZE)
const CELLS: usize = GRID_SIZE * GRID_SIZE;
// Inflate obstacles by a hull margin so a point path leaves room for the actual tank.
const HULL_CLEARANCE: f64 = 1.35;
const REBUILD_PADDING: f64 = 2.0;
/// Cells a region's rebuild keeps past a cover's reach before leaving the cover out: an
/// obstacle tests a cell beyond its farthest reachable centre on each side, and one more
/// absorbs any rounding between the reach and the footprints it bounds.
const REACH_SLACK_CELLS: i64 = 2;
const NEAREST_SEARCH_RADIUS: i64 = 9;
const DIRECTIONS: [(i64, i64); 4] = [(1, 0), (-1, 0), (0, 1), (0, -1)];

/// An axis-aligned planar footprint; w/d are full dimensions.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Footprint {
    pub x: f64,
    pub z: f64,
    pub w: f64,
    pub d: f64,
}

impl From<&Cover> for Footprint {
    /// The cover's box, or a turned cover's bounds along the world's axes.
    fn from(cover: &Cover) -> Self {
        let (sin, cos) = box_turn(cover.kind, cover.house_plan).sin_cos();
        let (sin, cos) = (sin.abs(), cos.abs());
        Self {
            x: cover.x,
            z: cover.z,
            w: cover.w * cos + cover.d * sin,
            d: cover.w * sin + cover.d * cos,
        }
    }
}

/// How far apart (m) the squares that stand in for a turned cover's footprint lie along
/// it: well under the hull clearance they are grown by, so their union is the turned box.
const TURNED_STEP: f64 = 0.5;

/// A turned cover's footprint as a row of squares along its long side (Senda's yard
/// walls are long and thin, so their bounds along the world's axes would block the side
/// yards beside them).
fn turned_footprints(cover: &Cover, obstacles: &mut Vec<Footprint>) {
    let turn = cover_turn(cover.kind, cover.house_plan);
    let (sin, cos) = turn.sin_cos();
    // The box's own axes in the world (as a house's build frame turns).
    let (length, width, along) = if cover.w >= cover.d {
        (cover.w, cover.d, (cos, -sin))
    } else {
        (cover.d, cover.w, (sin, cos))
    };
    let steps = ((length - width) / TURNED_STEP).ceil().max(1.0);
    for k in 0..=steps as usize {
        let u = (k as f64 / steps - 0.5) * (length - width);
        obstacles.push(Footprint {
            x: cover.x + along.0 * u,
            z: cover.z + along.1 * u,
            w: width,
            d: width,
        });
    }
}

/// A turned box's footprint, `w` by `d` about `(x, z)` turned `turn` (radians about +y),
/// as squares [`TURNED_STEP`] across filling it: grown by the hull clearance, their union
/// is the turned box, where its bounds along the world's axes would also block the room
/// beside its corners (the Neighborhood's houses stand square to curving streets).
pub fn turned_box_footprints(
    (x, z): (f64, f64),
    (w, d): (f64, f64),
    turn: f64,
    obstacles: &mut Vec<Footprint>,
) {
    let (sin, cos) = turn.sin_cos();
    let steps = |length: f64| (length / TURNED_STEP).ceil().max(1.0) as usize;
    let (across, deep) = (steps(w), steps(d));
    for i in 0..across {
        for j in 0..deep {
            // A square's middle in the box's own axes, then turned as a house's build
            // frame turns.
            let u = ((i as f64 + 0.5) / across as f64 - 0.5) * w;
            let v = ((j as f64 + 0.5) / deep as f64 - 0.5) * d;
            obstacles.push(Footprint {
                x: x + u * cos + v * sin,
                z: z - u * sin + v * cos,
                w: w / across as f64,
                d: d / deep as f64,
            });
        }
    }
}

/// The cells a region's rebuild clears and marks: first and last column, first and last
/// row.
type CellWindow = (i64, i64, i64, i64);

/// The column (or row) of the last cell whose centre lies before `at` (give or take one
/// at a centre), on a grid reaching `half` metres from the centre.
fn reach_cell(at: f64, half: f64) -> i64 {
    ((at + half) / CELL_SIZE - 0.5).floor() as i64
}

/// The footprints `cover` lays down as it stands: a structure where its standing parts
/// reach the ground, living cover its box, a felled tree its stump.
fn cover_footprints(cover: &Cover, obstacles: &mut Vec<Footprint>) {
    if cover.structure.is_some() {
        // A structure blocks where its standing parts reach the ground, so tanks
        // drive through its gaps where they fit.
        ground_footprints(cover, obstacles);
    } else if cover.alive {
        standing_footprints(cover, obstacles);
    } else if cover.kind == CoverKind::Tree {
        obstacles.push(stump_footprint(cover));
    }
}

/// A living cover's footprint (not a structure's).
fn standing_footprints(cover: &Cover, obstacles: &mut Vec<Footprint>) {
    let turn = cover_turn(cover.kind, cover.house_plan);
    if turn == 0.0 {
        obstacles.push(Footprint::from(cover));
    } else if cover.w.min(cover.d) > TURNED_STEP * 2.0 {
        // A broad turned box (a patio's loggia) fills its own outline.
        turned_box_footprints((cover.x, cover.z), (cover.w, cover.d), turn, obstacles);
    } else {
        turned_footprints(cover, obstacles);
    }
}

/// A felled tree's stump.
fn stump_footprint(cover: &Cover) -> Footprint {
    let diameter = tree_proportions(cover.x, cover.z, cover.w, cover.d, cover.h).stump_radius * 2.0;
    Footprint {
        x: cover.x,
        z: cover.z,
        w: diameter,
        d: diameter,
    }
}

/// A structure's footprint while none of its parts that block the ground is gone: its
/// whole box, as [`ground_footprints`] lays it.
fn whole_structure_footprints(cover: &Cover, obstacles: &mut Vec<Footprint>) {
    let turn = box_turn(cover.kind, cover.house_plan);
    if turn == 0.0 {
        obstacles.push(Footprint::from(cover));
    } else {
        turned_box_footprints((cover.x, cover.z), (cover.w, cover.d), turn, obstacles);
    }
}

/// One cell's part in a search. Each field is current only while its stamp (`reached`, or
/// `closed` for the closed flag) equals the navigation's `search`, so a new search starts
/// without clearing the grid.
#[derive(Clone, Copy, Default)]
struct SearchCell {
    reached: u32,
    closed: u32,
    cost: i32,
    parent: u32,
    /// The order in which the search first reached this cell.
    order: u32,
}

pub struct Navigation {
    /// Which cells a route avoids; changed only through [`Self::blocked_mut`] and the
    /// rebuilds, which forget the walled-off regions ([`Self::walled_off`]).
    blocked: Vec<u8>,
    cells: Vec<SearchCell>,
    search: u32,
    /// The cell at each discovery order of the current search, as its column and row
    /// (`x | z << 16`).
    discovered: Vec<u32>,
    /// Min-heap of `estimate << 32 | discovery order`; see `find`.
    open: BinaryHeap<Reverse<u64>>,
    /// Each cell's walled-off region: the label of the failed search that reached it, or
    /// below `region_floor` for none ([`Self::walled_off`]).
    regions: Vec<u32>,
    /// Labels below this were given before `blocked` last changed.
    region_floor: u32,
    next_region: u32,
    obstacles: Vec<Footprint>,
    /// Each cover's reach ([`CoverReach`]), by cover index, kept between a round's region
    /// rebuilds and dropped by a whole one.
    reaches: Vec<Option<CoverReach>>,
    pub version: u32,
    /// Cells along each side of the grid ([`Self::set_map_scale`]).
    grid: usize,
}

/// The planar box (world min x, max x, min z, max z) holding every footprint a cover can
/// lay down in any state (standing, felled to a stump, a structure with any of its parts
/// gone), for the cover as `key` has it: a region's rebuild leaves out the covers whose
/// reach lies clear of its cells, so it no longer expands every structure on the map.
#[derive(Clone, Copy, Debug, PartialEq)]
struct CoverReach {
    key: ReachKey,
    min_x: f64,
    max_x: f64,
    min_z: f64,
    max_z: f64,
}

/// What a cover's footprints follow from: its place and size, kind, plan and structure.
#[derive(Clone, Copy, Debug, PartialEq)]
struct ReachKey {
    place: [u64; 5],
    kind: CoverKind,
    house_plan: Option<HousePlan>,
    layout: usize,
}

impl ReachKey {
    fn of(cover: &Cover) -> Self {
        Self {
            place: [cover.x, cover.z, cover.w, cover.d, cover.h].map(f64::to_bits),
            kind: cover.kind,
            house_plan: cover.house_plan,
            layout: cover
                .structure
                .as_ref()
                .map_or(0, |state| Arc::as_ptr(&state.layout) as usize),
        }
    }
}

impl Default for Navigation {
    fn default() -> Self {
        Self::new()
    }
}

impl Navigation {
    pub fn new() -> Self {
        Self {
            blocked: vec![0; CELLS],
            cells: vec![SearchCell::default(); CELLS],
            search: 0,
            discovered: vec![0; CELLS],
            open: BinaryHeap::new(),
            regions: vec![0; CELLS],
            region_floor: 1,
            next_region: 1,
            obstacles: Vec::new(),
            reaches: Vec::new(),
            version: 0,
            grid: GRID_SIZE,
        }
    }

    /// Lay the grid over a map `scale` times the standard arena: a larger map's grid takes
    /// as many more cells of the same size as cover it ([`CELL_SIZE`]); a standard or
    /// smaller one keeps the standard grid exactly.
    pub fn set_map_scale(&mut self, scale: f64) {
        let grid = if scale > 1.0 {
            (2.0 * HALF_ARENA * scale / CELL_SIZE).ceil() as usize
        } else {
            GRID_SIZE
        };
        self.size_grid(grid);
    }

    /// The grid `grid` cells a side, cleared.
    fn size_grid(&mut self, grid: usize) {
        self.grid = grid;
        let cells = grid * grid;
        self.blocked.clear();
        self.blocked.resize(cells, 0);
        self.cells.clear();
        self.cells.resize(cells, SearchCell::default());
        self.discovered.clear();
        self.discovered.resize(cells, 0);
        self.regions.clear();
        self.regions.resize(cells, 0);
        self.forget_regions();
    }

    /// Which cells a route avoids (non-zero), by row-major cell index.
    pub fn blocked(&self) -> &[u8] {
        &self.blocked
    }

    /// Change which cells a route avoids directly (a test's own layout); the rebuilds
    /// change them from the covers.
    pub fn blocked_mut(&mut self) -> &mut [u8] {
        self.forget_regions();
        &mut self.blocked
    }

    /// Drop the walled-off regions that searches found, once `blocked` changes.
    fn forget_regions(&mut self) {
        self.region_floor = self.next_region;
    }

    /// Whether a route from `start` to `goal` is known to be impossible: a search from
    /// open `start` failed since `blocked` last changed, and its region holds every open
    /// cell connected to `start` but not `goal`. Searching again would reach the same
    /// cells, fail the same way and return no route.
    fn walled_off(&self, start: usize, goal: usize) -> bool {
        let region = self.regions[start];
        self.blocked[start] == 0 && region >= self.region_floor && self.regions[goal] != region
    }

    /// Label the cells a failed search from `start` reached (its first `discoveries`), all
    /// closed once its open list ran dry, as one walled-off region ([`Self::walled_off`]).
    /// From an open start those are exactly the open cells connected to it. A blocked start
    /// reaches past itself into whatever open cells border it, which need not connect to
    /// each other, so its search labels nothing.
    fn wall_off(&mut self, start: usize, discoveries: usize) {
        if self.blocked[start] != 0 {
            return;
        }
        if self.next_region == u32::MAX {
            self.regions.fill(0);
            self.next_region = 1;
            self.region_floor = 1;
        }
        let region = self.next_region;
        self.next_region += 1;
        for &place in &self.discovered[..discoveries] {
            let cell = (place >> 16) as usize * self.grid + (place & 0xffff) as usize;
            self.regions[cell] = region;
        }
    }

    /// Cells along each side of the grid.
    pub fn grid_size(&self) -> usize {
        self.grid
    }

    /// A cell's side (m).
    pub fn cell_size(&self) -> f64 {
        CELL_SIZE
    }

    /// How far (m) the grid reaches from the centre along either axis.
    pub fn half_extent(&self) -> f64 {
        self.grid as f64 * CELL_SIZE / 2.0
    }

    /// Return to the state of [`Self::new`] in place, keeping the grids' storage.
    pub fn clear(&mut self) {
        self.size_grid(GRID_SIZE);
        self.search = 0;
        self.open.clear();
        self.obstacles.clear();
        self.reaches.clear();
        self.version = 0;
    }

    /// Recompute occupancy for the whole grid, or only the cells around `region`. Living
    /// cover blocks its footprint; a felled tree keeps blocking its stump.
    pub fn rebuild(&mut self, covers: &[Cover], region: Option<Footprint>) {
        self.rebuild_with(covers, region, true);
    }

    /// [`Self::rebuild`]; a region's rebuild with `cull` leaves out the covers whose reach
    /// lies clear of its cells, whose footprints would mark none of them.
    fn rebuild_with(&mut self, covers: &[Cover], region: Option<Footprint>, cull: bool) {
        self.obstacles.clear();
        let window = match region {
            Some(region) if cull => Some(self.window(region)),
            Some(_) => None,
            None => {
                // A whole rebuild comes with a new round or map: its covers are new.
                self.reaches.clear();
                None
            }
        };
        if window.is_some() && self.reaches.len() != covers.len() {
            self.reaches.clear();
            self.reaches.resize(covers.len(), None);
        }
        for (index, cover) in covers.iter().enumerate() {
            if let Some(window) = window
                && !self.may_reach(index, cover, window)
            {
                continue;
            }
            cover_footprints(cover, &mut self.obstacles);
        }
        self.occupy(region);
        self.version += 1;
    }

    /// Whether `cover` (cover `index`) may lay a footprint on a cell of `window`.
    fn may_reach(&mut self, index: usize, cover: &Cover, (x0, x1, z0, z1): CellWindow) -> bool {
        let key = ReachKey::of(cover);
        let reach = match self.reaches[index] {
            Some(reach) if reach.key == key => reach,
            _ => {
                let reach = self.measure_reach(cover, key);
                self.reaches[index] = Some(reach);
                reach
            }
        };
        let bounds = [reach.min_x, reach.max_x, reach.min_z, reach.max_z];
        if !bounds.iter().all(|bound| bound.is_finite()) {
            return true;
        }
        let half = self.half_extent();
        let from_x = reach_cell(reach.min_x - HULL_CLEARANCE, half) - REACH_SLACK_CELLS;
        let to_x = reach_cell(reach.max_x + HULL_CLEARANCE, half) + REACH_SLACK_CELLS;
        let from_z = reach_cell(reach.min_z - HULL_CLEARANCE, half) - REACH_SLACK_CELLS;
        let to_z = reach_cell(reach.max_z + HULL_CLEARANCE, half) + REACH_SLACK_CELLS;
        from_x <= x1 && to_x >= x0 && from_z <= z1 && to_z >= z0
    }

    /// [`CoverReach`] of `cover`: the bounds of the footprints it lays down standing, as a
    /// tree's stump, and as a structure's whole box or any part that blocks the ground.
    /// They go on the end of the obstacle list and come off it again.
    fn measure_reach(&mut self, cover: &Cover, key: ReachKey) -> CoverReach {
        let start = self.obstacles.len();
        match &cover.structure {
            Some(state) => {
                whole_structure_footprints(cover, &mut self.obstacles);
                let layout = &state.layout;
                for (index, part) in layout.parts.iter().enumerate() {
                    if part.blocks_ground {
                        let (min, max) = layout.world_box(index);
                        self.obstacles.push(Footprint {
                            x: cover.x + (min.x + max.x) / 2.0,
                            z: cover.z + (min.z + max.z) / 2.0,
                            w: max.x - min.x,
                            d: max.z - min.z,
                        });
                    }
                }
            }
            None => {
                standing_footprints(cover, &mut self.obstacles);
                if cover.kind == CoverKind::Tree {
                    self.obstacles.push(stump_footprint(cover));
                }
            }
        }
        let mut reach = CoverReach {
            key,
            min_x: f64::INFINITY,
            max_x: f64::NEG_INFINITY,
            min_z: f64::INFINITY,
            max_z: f64::NEG_INFINITY,
        };
        for footprint in self.obstacles.drain(start..) {
            reach.min_x = reach.min_x.min(footprint.x - footprint.w / 2.0);
            reach.max_x = reach.max_x.max(footprint.x + footprint.w / 2.0);
            reach.min_z = reach.min_z.min(footprint.z - footprint.d / 2.0);
            reach.max_z = reach.max_z.max(footprint.z + footprint.d / 2.0);
        }
        reach
    }

    /// The cells a rebuild around `region` clears and marks.
    fn window(&self, r: Footprint) -> CellWindow {
        let half = self.half_extent();
        let last = self.grid as f64 - 1.0;
        (
            0f64.max(((r.x - r.w / 2.0 - REBUILD_PADDING + half) / CELL_SIZE).floor()) as i64,
            last.min(((r.x + r.w / 2.0 + REBUILD_PADDING + half) / CELL_SIZE).ceil()) as i64,
            0f64.max(((r.z - r.d / 2.0 - REBUILD_PADDING + half) / CELL_SIZE).floor()) as i64,
            last.min(((r.z + r.d / 2.0 + REBUILD_PADDING + half) / CELL_SIZE).ceil()) as i64,
        )
    }

    /// Mark the cells of the grid, or of those around `region`, that an obstacle's
    /// inflated footprint covers.
    fn occupy(&mut self, region: Option<Footprint>) {
        self.forget_regions();
        let grid = self.grid;
        let last = grid as i64 - 1;
        let (x0, x1, z0, z1) = match region {
            Some(region) => self.window(region),
            None => (0, last, 0, last),
        };
        for z in z0..=z1 {
            for x in x0..=x1 {
                self.blocked[(z * grid as i64 + x) as usize] = 0;
            }
        }
        // Each obstacle tests only the cells about it (a cell beyond the farthest
        // centre it can reach on each side), not every cell every obstacle.
        let half = self.half_extent();
        let index = |at: f64| reach_cell(at, half);
        for cover in &self.obstacles {
            let (reach_x, reach_z) = (
                cover.w / 2.0 + HULL_CLEARANCE,
                cover.d / 2.0 + HULL_CLEARANCE,
            );
            let from_x = index(cover.x - reach_x).saturating_sub(1);
            let to_x = index(cover.x + reach_x).saturating_add(1);
            let from_z = index(cover.z - reach_z).saturating_sub(1);
            let to_z = index(cover.z + reach_z).saturating_add(1);
            for z in from_z.max(z0)..=to_z.min(z1) {
                for x in from_x.max(x0)..=to_x.min(x1) {
                    let cell = (z * grid as i64 + x) as usize;
                    let position = self.point(cell);
                    if (position.x - cover.x).abs() < reach_x
                        && (position.z - cover.z).abs() < reach_z
                    {
                        self.blocked[cell] = 1;
                    }
                }
            }
        }
    }

    pub fn index(&self, position: Vec2) -> usize {
        self.cell_at(position.x, position.z)
    }

    pub fn is_blocked(&self, position: Vec2) -> bool {
        self.blocked[self.index(position)] != 0
    }

    pub fn point(&self, cell: usize) -> Vec2 {
        Vec2 {
            x: ((cell % self.grid) as f64 + 0.5) * CELL_SIZE - self.half_extent(),
            z: ((cell / self.grid) as f64 + 0.5) * CELL_SIZE - self.half_extent(),
        }
    }

    pub fn nearest(&self, cell: usize) -> usize {
        if self.blocked[cell] == 0 {
            return cell;
        }
        let size = self.grid as i64;
        for r in 1..NEAREST_SEARCH_RADIUS {
            for z in -r..=r {
                for x in -r..=r {
                    let a = (cell % self.grid) as i64 + x;
                    let b = (cell / self.grid) as i64 + z;
                    if a >= 0
                        && a < size
                        && b >= 0
                        && b < size
                        && self.blocked[(b * size + a) as usize] == 0
                    {
                        return (b * size + a) as usize;
                    }
                }
            }
        }
        cell
    }

    /// Conservative grid visibility for shortening routes without cutting corners.
    pub fn clear_line(&self, from: Vec2, to: Vec2) -> bool {
        let steps = ((to.x - from.x).hypot(to.z - from.z) / (CELL_SIZE / 3.0)).ceil() as i64;
        for i in 0..=steps {
            let f = if steps != 0 {
                i as f64 / steps as f64
            } else {
                0.0
            };
            if self.blocked[self.cell_at(from.x + (to.x - from.x) * f, from.z + (to.z - from.z) * f)]
                != 0
            {
                return false;
            }
        }
        true
    }

    /// The allocating form of [`Self::find_into`].
    pub fn find(&mut self, from: Vec2, to: Vec2) -> Vec<Vec2> {
        let mut path = Vec::new();
        self.find_into(from, to, &mut path);
        path
    }

    /// Replace a route while retaining its storage, including when no route is reachable.
    ///
    /// Four-neighbor A*: Manhattan distance is admissible. The open list is a heap ordered by
    /// estimate, then by the order cells were first reached, which is the order a linear scan
    /// of an append-only list picks among equal estimates; seeded routes depend on that order.
    pub fn find_into(&mut self, from: Vec2, to: Vec2, path: &mut Vec<Vec2>) {
        path.clear();
        let start = self.nearest(self.index(from));
        let goal = self.nearest(self.index(to));
        // The search would close the start as the goal at once, or drain its open list
        // without reaching a walled-off goal: either way, no route.
        if start == goal || self.walled_off(start, goal) {
            return;
        }
        self.search = self.search.wrapping_add(1);
        if self.search == 0 {
            self.cells.fill(SearchCell::default());
            self.search = 1;
        }
        let search = self.search;
        self.open.clear();
        let size = self.grid as i64;
        let goal_x = goal as i64 % size;
        let goal_z = goal as i64 / size;
        // Cells travel through the search as their column and row, so no step divides.
        let heuristic = |x: i64, z: i64| (x - goal_x).abs() + (z - goal_z).abs();
        // A cheaper route to an open cell pushes a smaller estimate with the cell's original
        // discovery order, so the outdated entry always pops after the cell has closed.
        let mut discoveries = 0u32;
        let mut reach = |nav: &mut Navigation, (x, z): (i64, i64), cost: i32, parent: usize| {
            let state = &mut nav.cells[(z * size + x) as usize];
            if state.reached != search {
                state.reached = search;
                state.order = discoveries;
                nav.discovered[discoveries as usize] = (x | z << 16) as u32;
                discoveries += 1;
            }
            state.cost = cost;
            state.parent = parent as u32;
            // Estimate first, then discovery order (below the cell count, so below 2^32).
            nav.open.push(Reverse(
                ((cost as i64 + heuristic(x, z)) as u64) << 32 | u64::from(state.order),
            ));
        };
        reach(self, (start as i64 % size, start as i64 / size), 0, start);
        let mut reached = start;
        while let Some(Reverse(key)) = self.open.pop() {
            let place = i64::from(self.discovered[(key & u64::from(u32::MAX)) as usize]);
            let (x, z) = (place & 0xffff, place >> 16);
            let current = (z * size + x) as usize;
            let state = &mut self.cells[current];
            if state.closed == search {
                continue;
            }
            state.closed = search;
            let cost = state.cost + 1;
            if current == goal {
                reached = current;
                break;
            }
            for (dx, dz) in DIRECTIONS {
                let nx = x + dx;
                let nz = z + dz;
                if nx < 0 || nz < 0 || nx >= size || nz >= size {
                    continue;
                }
                let next = (nz * size + nx) as usize;
                if self.blocked[next] != 0 {
                    continue;
                }
                let neighbor = &self.cells[next];
                if neighbor.closed == search {
                    continue;
                }
                if neighbor.reached != search || cost < neighbor.cost {
                    reach(self, (nx, nz), cost, current);
                }
            }
        }
        if reached != goal {
            self.wall_off(start, discoveries as usize);
            return;
        }
        while reached != start {
            path.push(self.point(reached));
            reached = self.cells[reached].parent as usize;
        }
        path.reverse();
    }

    fn cell_at(&self, x: f64, z: f64) -> usize {
        let (last, half) = (self.grid as f64 - 1.0, self.half_extent());
        let column = 0f64.max(last.min(((x + half) / CELL_SIZE).floor()));
        let row = 0f64.max(last.min(((z + half) / CELL_SIZE).floor()));
        row as usize * self.grid + column as usize
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_failed_search_walls_off_its_region_until_the_grid_changes() {
        let mut nav = Navigation::new();
        // A wall down the middle column: the west half cannot reach the east half.
        for z in 0..GRID_SIZE {
            nav.blocked_mut()[z * GRID_SIZE + 40] = 1;
        }
        let (west, east, far_west) = (
            Vec2::new(-20.0, 0.0),
            Vec2::new(20.0, 0.0),
            Vec2::new(-50.0, 30.0),
        );
        let (west_cell, east_cell, far_west_cell) =
            (nav.index(west), nav.index(east), nav.index(far_west));
        assert!(!nav.walled_off(west_cell, east_cell));
        assert!(nav.find(west, east).is_empty());
        assert!(nav.walled_off(west_cell, east_cell));
        assert!(nav.walled_off(far_west_cell, east_cell), "the whole west half");
        assert!(!nav.walled_off(far_west_cell, west_cell));
        assert!(!nav.find(far_west, west).is_empty());
        // The east half was never searched from.
        assert!(!nav.walled_off(east_cell, west_cell));
        // Opening the wall forgets the regions, and the route returns.
        nav.blocked_mut()[20 * GRID_SIZE + 40] = 0;
        assert!(!nav.walled_off(west_cell, east_cell));
        assert!(!nav.find(west, east).is_empty());
        // So does a rebuild from covers.
        nav.blocked_mut()[20 * GRID_SIZE + 40] = 1;
        assert!(nav.find(west, east).is_empty());
        nav.rebuild(&[], None);
        assert!(!nav.walled_off(west_cell, east_cell));
        assert!(!nav.find(west, east).is_empty());
    }

    #[test]
    fn routes_survive_the_search_stamp_wrapping_around() {
        let mut fresh = Navigation::new();
        let mut wrapping = Navigation::new();
        for z in 20..60 {
            fresh.blocked[z * GRID_SIZE + 40] = 1;
            wrapping.blocked[z * GRID_SIZE + 40] = 1;
        }
        wrapping.search = u32::MAX - 1;
        let routes = [
            (Vec2::new(-20.0, 0.0), Vec2::new(20.0, 0.0)),
            (Vec2::new(20.0, 5.0), Vec2::new(-20.0, -5.0)),
            (Vec2::new(-20.0, 0.0), Vec2::new(20.0, 0.0)),
            (Vec2::new(0.0, -50.0), Vec2::new(5.0, 50.0)),
        ];
        for (from, to) in routes {
            let expected = fresh.find(from, to);
            assert!(!expected.is_empty());
            assert_eq!(wrapping.find(from, to), expected);
        }
        assert!(wrapping.search < 4, "the stamp wrapped during the routes");
    }

    /// Every cell any obstacle covers, testing every obstacle at every cell.
    fn occupied_everywhere(obstacles: &[Footprint], nav: &Navigation) -> Vec<u8> {
        (0..CELLS)
            .map(|cell| {
                let position = nav.point(cell);
                obstacles.iter().any(|cover| {
                    (position.x - cover.x).abs() < cover.w / 2.0 + HULL_CLEARANCE
                        && (position.z - cover.z).abs() < cover.d / 2.0 + HULL_CLEARANCE
                }) as u8
            })
            .collect()
    }

    #[test]
    fn occupancy_matches_testing_every_obstacle_at_every_cell() {
        // Footprints of every size, some on cell edges and centres, some reaching past
        // the arena, and degenerate ones.
        let mut random = super::super::math::Random::new(7.0);
        let mut obstacles: Vec<Footprint> = (0..300)
            .map(|_| Footprint {
                x: (random.next() - 0.5) * 140.0,
                z: (random.next() - 0.5) * 140.0,
                w: random.next() * random.next() * 30.0,
                d: random.next() * 4.0,
            })
            .collect();
        obstacles.extend([
            Footprint { x: 0.0, z: 0.0, w: 0.0, d: 0.0 },
            Footprint { x: 1.5, z: -0.75, w: 0.3, d: 3.0 },
            Footprint { x: -60.0, z: 60.0, w: 2.0, d: 2.0 },
            Footprint { x: 10.0, z: 5.0, w: f64::NAN, d: 1.0 },
            Footprint { x: 0.0, z: 20.0, w: f64::INFINITY, d: 1.0 },
        ]);
        let mut nav = Navigation::new();
        nav.obstacles = obstacles.clone();
        nav.occupy(None);
        let expected = occupied_everywhere(&obstacles, &nav);
        assert_eq!(nav.blocked, expected);
        assert!(expected.contains(&0) && expected.contains(&1));
        // A region rebuild clears and marks only its cells.
        nav.blocked.fill(1);
        let region = Footprint { x: 12.0, z: -7.0, w: 9.0, d: 5.0 };
        nav.occupy(Some(region));
        let changed: Vec<usize> = (0..CELLS).filter(|&cell| nav.blocked[cell] != expected[cell]).collect();
        let region_cells = |cell: usize| {
            let p = nav.point(cell);
            (p.x - region.x).abs() < region.w / 2.0 + REBUILD_PADDING
                && (p.z - region.z).abs() < region.d / 2.0 + REBUILD_PADDING
        };
        assert!(changed.iter().all(|&cell| !region_cells(cell)), "{changed:?}");
        assert!(
            (0..CELLS).filter(|&cell| region_cells(cell)).any(|cell| expected[cell] == 0),
            "the region holds an open cell"
        );
    }

    /// A region's rebuild that leaves out the covers clear of it marks exactly the cells
    /// one laying down every cover's footprints marks, on every map, as its structures
    /// lose parts and stand again, its other cover falls and its movable cover moves.
    #[test]
    fn region_rebuilds_leaving_out_far_covers_mark_the_same_cells() {
        use crate::sim::extra_levels::extra_level;
        use crate::sim::level_rules::single_player_rules;
        use crate::sim::map_options::MapId;
        use crate::sim::structure::PartSet;
        use crate::sim::{Simulation, SimulationSetup};

        for id in MapId::ALL {
            let setup = SimulationSetup {
                map_mode: Some(id),
                ..SimulationSetup::default()
            }
            .merged(extra_level(id).map(single_player_rules).unwrap_or_default());
            let simulation = Simulation::new(731.0, setup);
            let mut covers = simulation.covers.clone();
            let (mut culled, mut every) = (Navigation::new(), Navigation::new());
            for nav in [&mut culled, &mut every] {
                nav.size_grid(simulation.nav.grid_size());
                nav.rebuild_with(&covers, None, false);
            }
            assert_eq!(culled.blocked, simulation.nav.blocked, "{id:?}");
            let half = culled.half_extent();
            // Footprints the culled and the whole rebuilds laid, summed.
            let (mut laid, mut laid_by_every) = (0, 0);
            let mut compare = |covers: &[Cover], region: Footprint, what: &str| {
                culled.rebuild_with(covers, Some(region), true);
                every.rebuild_with(covers, Some(region), false);
                assert!(culled.blocked == every.blocked, "{id:?}: {what} at {region:?}");
                laid += culled.obstacles.len();
                laid_by_every += every.obstacles.len();
            };
            let mut changed = 0;
            for index in (0..covers.len()).step_by(2) {
                let before = Footprint::from(&covers[index]);
                let cover = &mut covers[index];
                let what = if let Some(state) = &mut cover.structure {
                    // Every third part goes, then (for every fourth structure) all of
                    // them stand again, as a rebuilt structure does.
                    let parts = state.layout.parts.len();
                    let gone = PartSet::from_indices((index % 3..parts).step_by(3));
                    state.gone = if index % 8 == 0 { PartSet::EMPTY } else { gone };
                    "a structure's parts"
                } else if cover.kind.movable() {
                    cover.x += 2.5;
                    cover.z -= 1.75;
                    "moved cover"
                } else {
                    cover.alive = false;
                    "fallen cover"
                };
                compare(&covers, before, what);
                let after = Footprint::from(&covers[index]);
                if after != before {
                    compare(&covers, after, what);
                }
                changed += 1;
            }
            // Regions anywhere, part over the edge of the grid too.
            for step in 0..64 {
                let at = |k: usize| ((k * 37 + step * 11) % 97) as f64 / 96.0 * 2.2 * half - 1.1 * half;
                let region = Footprint {
                    x: at(step),
                    z: at(step * 7 + 3),
                    w: (step % 5) as f64 * 3.0,
                    d: (step % 3) as f64 * 4.0,
                };
                compare(&covers, region, "a region");
            }
            assert!(changed > 0, "{id:?}");
            assert!(laid > 0 && laid < laid_by_every, "{id:?}: {laid} of {laid_by_every}");
        }
    }
}
