//! Cosmetic, distance-spaced twin vehicle trails in one bounded draw
//! (`tracks.ts`). Each mark stores its birth time and strength in the record's
//! effect data, whether it lies on paving or sand, and its heading, by which the shader
//! knows the edge of its cleat the sun lights; the shader fades it against the trail
//! clock, so a mark is written once and uploaded once.

use glam::{Mat4, Vec3};
use sloppy_core::sim::data::{ARENA, vehicle};
use sloppy_core::sim::math::angle_delta;
use sloppy_core::sim::senda_layout::SENDA_SCALE;
use sloppy_core::sim::{RenderState, VehicleKind};

use super::ground::{Ground, is_paved};
use super::pool::{PoolBuffer, record};
use super::spawn_pad_decks::SpawnPadDecks;

// Thirty boosted scouts can leave about 70,000 marks during the 24-second fade.
// Reserve that lifetime budget so busy scenes do not stop drawing new trails.
pub const TRACK_CAPACITY: usize = 81920;
pub const TRACK_LIFETIME: f64 = 24.0;
/// How long a mark keeps its strength before it starts to fade (s; `track_mark.wgsl`).
const TRACK_FRESH: f64 = 4.0;
const SPACING: f64 = 0.42;
/// From a hull's middle to the middle of each belt, and the band of ground a belt
/// presses: the belt and the shoulder of earth that gives way with it, out to the hull's
/// side (m before the vehicle's scale; `tank_running_gear`).
const TRACK_GAUGE: f64 = 0.92;
const TRACK_BAND: f64 = 0.72;
/// Half the distance between an HMMWV's wheels.
const HUMVEE_GAUGE: f64 = 1.0;
/// HMMWV wheels leave overlapping narrow lines.
const HUMVEE_SPACING: f64 = 0.16;
pub const HUMVEE_TRACK_STRENGTH: f32 = 0.18;
/// Planar travel (m), turn (rad) or height (m) beyond which a pose is a teleport
/// or a jump rather than driving.
pub(super) const TELEPORT_DISTANCE: f64 = 5.0;
pub(super) const TELEPORT_TURN: f64 = 0.8;
pub(super) const AIRBORNE_HEIGHT: f64 = 1.25;
const MARK_HEIGHT: f64 = 0.075;
/// The print grid of soft and paved ground alike: cells of `PRINT_CELL` m, `PRINT_CELLS` a
/// side. It wraps round, so it spans more than the widest arena and a mark at each edge:
/// no two places a tank can reach share a cell.
const PRINT_CELL: f64 = 0.25;
const PRINT_CELLS: usize = 640;
const _: () = assert!(
    PRINT_CELLS as f64 * PRINT_CELL > 2.0 * ARENA * SENDA_SCALE + 2.0 * (TRACK_BAND + SPACING)
);
/// The grid's clock ticks a second. A tick is a byte, so a print's age wraps after 64 s;
/// `Prints::sweep` finds each faded print well before that.
const PRINT_TICKS: f64 = 4.0;
/// Rows of the grid a frame's sweep looks over: the whole grid in under four seconds at 60 fps.
const PRINT_ROWS_SWEPT: usize = 3;
/// A mark that would press less than this share of its ground is not laid.
const LEAST_PRINT: f64 = 0.15;

/// When each patch of ground was last pressed, so a belt that crosses a rut, or turns in
/// its own, presses only ground that is not pressed yet: marks never add up past one.
/// Without it a turning tank, which lays marks by its angle too, stacks them in dark
/// knots.
#[derive(Clone, Debug, Default)]
struct Prints {
    /// The clock tick of each cell's last print, wrapping; empty until a belt needs it.
    pressed: Vec<u8>,
    /// The row the next sweep starts at.
    row: usize,
}

impl Prints {
    fn tick(clock: f64) -> u8 {
        (clock * PRINT_TICKS) as u64 as u8
    }

    /// Hold the faded prints of the next few rows at the age they faded, so none grows
    /// old enough to wrap round and pass for a fresh one.
    fn sweep(&mut self, clock: f64) {
        if self.pressed.is_empty() {
            return;
        }
        let (now, faded) = (Self::tick(clock), Self::tick(TRACK_LIFETIME));
        for _ in 0..PRINT_ROWS_SWEPT {
            let start = self.row * PRINT_CELLS;
            for tick in &mut self.pressed[start..start + PRINT_CELLS] {
                if now.wrapping_sub(*tick) > faded {
                    *tick = now.wrapping_sub(faded);
                }
            }
            self.row = (self.row + 1) % PRINT_CELLS;
        }
    }

    /// How much of a print `age` s old still shows: the shader's fade.
    fn shown(age: f64) -> f64 {
        let t = ((age - TRACK_FRESH) / (TRACK_LIFETIME - TRACK_FRESH)).clamp(0.0, 1.0);
        1.0 - t * t * (3.0 - 2.0 * t)
    }

    /// Press the `width` by `length` ground centred on (`x`, `z`) and turned by `angle`;
    /// returns the share of it that was still to press.
    fn press(&mut self, clock: f64, x: f64, z: f64, angle: f64, width: f64, length: f64) -> f64 {
        let now = Self::tick(clock);
        if self.pressed.is_empty() {
            let faded = now.wrapping_sub(Self::tick(TRACK_LIFETIME));
            self.pressed = vec![faded; PRINT_CELLS * PRINT_CELLS];
        }
        let (sin, cos) = angle.sin_cos();
        let reach_x = (cos.abs() * width + sin.abs() * length) / 2.0;
        let reach_z = (sin.abs() * width + cos.abs() * length) / 2.0;
        let cell = |v: f64| (v / PRINT_CELL).floor() as i64;
        // Fixed size: a mark covers a handful of cells and this runs for each one laid.
        let mut under = [0; 32];
        let (mut count, mut fresh) = (0, 0.0);
        for row in cell(z - reach_z)..=cell(z + reach_z) {
            for column in cell(x - reach_x)..=cell(x + reach_x) {
                let dx = (column as f64 + 0.5) * PRINT_CELL - x;
                let dz = (row as f64 + 0.5) * PRINT_CELL - z;
                let across = dx * cos - dz * sin;
                let along = dx * sin + dz * cos;
                if across.abs() > width / 2.0 || along.abs() > length / 2.0 || count == under.len()
                {
                    continue;
                }
                let wrap = |v: i64| v.rem_euclid(PRINT_CELLS as i64) as usize;
                let index = wrap(row) * PRINT_CELLS + wrap(column);
                let age = f64::from(now.wrapping_sub(self.pressed[index])) / PRINT_TICKS;
                fresh += 1.0 - Self::shown(age);
                under[count] = index;
                count += 1;
            }
        }
        if count == 0 {
            return 1.0;
        }
        let share = fresh / count as f64;
        if share >= LEAST_PRINT {
            for &index in &under[..count] {
                self.pressed[index] = now;
            }
        }
        share
    }
}

#[derive(Clone, Copy, Debug)]
struct Pose {
    x: f64,
    z: f64,
    heading: f64,
    pending: f64,
}

#[derive(Clone, Debug)]
pub struct TrackTrails {
    pub records: PoolBuffer,
    /// The trail clock (simulation seconds) the shader fades marks against.
    pub clock: f64,
    /// Each live tank's last pose, by tank id: a few dozen tanks are found faster
    /// by scanning than by hashing their ids every frame.
    poses: Vec<(u32, Pose)>,
    /// Spawn pads stand proud of the ground, so prints on them ride on their decks.
    pads: SpawnPadDecks,
    prints: Prints,
    // Expiry order is a ring; render slots stay dense so the draw count excludes
    // dead marks. `slots[queue]` is a mark's slot, `queue_indices[slot]` its queue.
    oldest: usize,
    slots: Vec<u32>,
    queue_indices: Vec<u32>,
}

impl Default for TrackTrails {
    fn default() -> Self {
        Self {
            records: PoolBuffer::new(TRACK_CAPACITY),
            clock: 0.0,
            poses: Vec::new(),
            pads: SpawnPadDecks::default(),
            prints: Prints::default(),
            oldest: 0,
            slots: vec![0; TRACK_CAPACITY],
            queue_indices: vec![0; TRACK_CAPACITY],
        }
    }
}

fn birth(records: &PoolBuffer, slot: usize) -> f64 {
    f64::from(records.records()[slot].data[0])
}

impl TrackTrails {
    pub fn reset(&mut self) {
        self.records.clear();
        self.oldest = 0;
        self.poses.clear();
        self.prints.pressed.clear();
        self.clock = 0.0;
    }

    pub fn len(&self) -> usize {
        self.records.len()
    }

    pub fn is_empty(&self) -> bool {
        self.records.is_empty()
    }

    pub fn update(&mut self, state: &RenderState, alpha: f64) {
        let elapsed = state.elapsed;
        self.clock = elapsed;
        self.pads.sync(state);
        self.prints.sweep(elapsed);
        // Retire only expired entries, not a scan of every live mark each frame.
        // Moving the last live slot into each hole keeps a single compact draw.
        while !self.records.is_empty() {
            let slot = self.slots[self.oldest] as usize;
            if elapsed - birth(&self.records, slot) < TRACK_LIFETIME {
                break;
            }
            let last = self.records.len() - 1;
            self.records.swap_remove(slot);
            if slot != last {
                let queue = self.queue_indices[last];
                self.queue_indices[slot] = queue;
                self.slots[queue as usize] = slot as u32;
            }
            self.oldest = (self.oldest + 1) % TRACK_CAPACITY;
        }
        // Humans-only rooms remove departed tanks from the roster outright.
        self.poses
            .retain(|(id, _)| state.tanks.iter().any(|tank| tank.id == *id && tank.alive));
        for tank in &state.tanks {
            if !tank.alive {
                continue;
            }
            let position = tank.position;
            let x = tank.previous.x + (position.x - tank.previous.x) * alpha;
            let z = tank.previous.z + (position.z - tank.previous.z) * alpha;
            let Some(slot) = self.poses.iter().position(|(id, _)| *id == tank.id) else {
                self.poses.push((
                    tank.id,
                    Pose {
                        x,
                        z,
                        heading: tank.heading,
                        pending: 0.0,
                    },
                ));
                continue;
            };
            let previous = self.poses[slot].1;
            let mut next = previous;
            let distance = (x - previous.x).hypot(z - previous.z);
            let turn = angle_delta(previous.heading, tank.heading);
            let scale = vehicle(tank.kind).scale;
            let humvee = tank.kind == VehicleKind::Humvee;
            // Tracked vehicles keep the separated tread-pad rhythm.
            let spacing = if humvee { HUMVEE_SPACING } else { SPACING } * scale;
            let length = distance + turn.abs() * 1.5 * scale;
            if distance > TELEPORT_DISTANCE
                || turn.abs() > TELEPORT_TURN
                || position.y > AIRBORNE_HEIGHT
            {
                next.pending = 0.0;
            } else if length > 1e-6 {
                // Subdivide travel so marks stay evenly spaced at any frame rate.
                let mut d = spacing - previous.pending;
                while d <= length {
                    let u = d / length;
                    let angle = previous.heading + turn * u;
                    let (sin, cos) = angle.sin_cos();
                    let cx = previous.x + (x - previous.x) * u - sin * 1.1 * scale;
                    let cz = previous.z + (z - previous.z) * u - cos * 1.1 * scale;
                    // Capacity pressure must not erase marks before they finish fading.
                    if !self.records.is_full() {
                        let gauge = if humvee { HUMVEE_GAUGE } else { TRACK_GAUGE } * scale;
                        for side in [-1.0, 1.0] {
                            let mx = cx + cos * side * gauge;
                            let mz = cz - sin * side * gauge;
                            self.lay(&state.map_theme, mx, mz, angle, scale, humvee);
                        }
                    }
                    d += spacing;
                }
                next.pending = (previous.pending + length) % spacing;
            }
            next.x = x;
            next.z = z;
            next.heading = tank.heading;
            self.poses[slot].1 = next;
        }
    }

    fn lay(&mut self, theme: &str, x: f64, z: f64, angle: f64, scale: f64, humvee: bool) {
        let (width, length) = if humvee {
            (0.18, 0.3)
        } else {
            (TRACK_BAND, SPACING)
        };
        let y = self.pads.decal_height(x, z, 0.0, MARK_HEIGHT);
        // A spawn pad's steel deck takes no print either.
        let paved = y > MARK_HEIGHT || is_paved(theme, x, z);
        let sand = !paved && Ground::from_theme(theme) == Ground::Quarry;
        // An HMMWV's faint lines overlap by design.
        let strength = if humvee {
            HUMVEE_TRACK_STRENGTH
        } else {
            let share = self
                .prints
                .press(self.clock, x, z, angle, width * scale, length * scale);
            if share < LEAST_PRINT {
                return;
            }
            share as f32
        };
        let world = Mat4::from_translation(Vec3::new(x as f32, y as f32, z as f32))
            * Mat4::from_rotation_y(angle as f32)
            * Mat4::from_scale(Vec3::new(
                (width * scale) as f32,
                1.0,
                (length * scale) as f32,
            ));
        let slot = self.records.len();
        if self.records.push(record(
            world,
            [1.0; 4],
            [
                self.clock as f32,
                strength,
                f32::from(i8::from(paved) - i8::from(sand)),
                angle as f32,
            ],
        )) {
            let queue = (self.oldest + slot) % TRACK_CAPACITY;
            self.slots[queue] = slot as u32;
            self.queue_indices[slot] = queue as u32;
        }
    }
}

#[cfg(test)]
#[allow(clippy::field_reassign_with_default)]
mod tests {
    use super::*;
    use sloppy_core::sim::render_state::RenderTank;
    use sloppy_core::sim::{MatchPhase, Point3, Vec2};

    fn state(kind: VehicleKind) -> RenderState {
        let mut state = RenderState::default();
        state.map_theme = "village".into();
        state.match_state.phase = MatchPhase::Playing;
        state.tanks.push(RenderTank {
            id: 1,
            kind,
            alive: true,
            position: Point3 {
                x: 0.0,
                y: 0.65,
                z: 0.0,
            },
            ..RenderTank::default()
        });
        state
    }

    fn place(state: &mut RenderState, x: f64, z: f64) {
        let tank = &mut state.tanks[0];
        tank.position.x = x;
        tank.position.z = z;
    }

    /// Moves with `previous` equal to the new position (alpha 1), like the TS fixture.
    fn step(trails: &mut TrackTrails, state: &mut RenderState, x: f64) {
        place(state, x, 0.0);
        trails.update(state, 1.0);
    }

    fn origin(records: &PoolBuffer, slot: usize) -> Vec3 {
        records.records()[slot].translation()
    }

    #[test]
    fn departed_tanks_release_history_without_erasing_their_marks() {
        let mut state = state(VehicleKind::Balanced);
        let mut trails = TrackTrails::default();
        step(&mut trails, &mut state, 0.0);
        step(&mut trails, &mut state, 1.0);
        let marks = trails.records.records().to_vec();
        assert!(!marks.is_empty());

        for id in 2..=100 {
            state.tanks[0].id = id;
            trails.update(&state, 1.0);
            assert_eq!(trails.poses.len(), 1, "only the current tank keeps history");
            assert_eq!(trails.poses[0].0, id);
        }
        state.tanks.clear();
        trails.update(&state, 1.0);
        assert!(trails.poses.is_empty());
        assert_eq!(
            trails.records.records(),
            marks,
            "departed tanks' marks still fade normally"
        );

        state.tanks.push(RenderTank {
            id: 1,
            alive: true,
            ..RenderTank::default()
        });
        trails.update(&state, 1.0);
        state.tanks[0].alive = false;
        trails.update(&state, 1.0);
        assert!(trails.poses.is_empty(), "dead tanks also release history");
        state.elapsed = TRACK_LIFETIME;
        trails.update(&state, 1.0);
        assert!(trails.records.is_empty());
    }

    #[test]
    fn prints_ride_on_top_of_every_themes_spawn_pads() {
        for theme in ["quarry", "village", "harbor", "stress-test"] {
            let mut s = state(VehicleKind::Balanced);
            s.map_theme = theme.into();
            s.tanks[0].heading = std::f64::consts::FRAC_PI_2;
            place(&mut s, -58.0, -23.0);
            let mut trails = TrackTrails::default();
            let dt = 1.0 / 60.0;
            for _ in 0..240 {
                if s.tanks[0].position.x >= -44.0 {
                    break;
                }
                s.elapsed += dt;
                let x = s.tanks[0].position.x + 8.0 * dt;
                place(&mut s, x, -23.0);
                trails.update(&s, 1.0);
            }
            let decks = SpawnPadDecks::new(theme, 1.0);
            let (mut pad, mut ground) = (0, 0);
            for slot in 0..trails.len() {
                let p = origin(&trails.records, slot);
                let y = f64::from(p.y);
                match decks.top_within(f64::from(p.x), f64::from(p.z), 0.0) {
                    Some(deck) => {
                        pad += 1;
                        assert!(
                            y > deck + 0.015 && y < deck + 0.03,
                            "{theme} print {y} on {deck}"
                        );
                    }
                    None => {
                        ground += 1;
                        assert!((y - MARK_HEIGHT).abs() < 1e-6, "{theme} print at {y}");
                    }
                }
            }
            assert!(
                pad > 10 && ground > 10,
                "{theme}: {pad} on the pad, {ground} off it"
            );
        }
    }

    #[test]
    fn tracks_are_distance_spaced_and_skip_stationary_tanks_and_teleports() {
        let mut counts = Vec::new();
        for fps in [30, 120] {
            let mut s = state(VehicleKind::Balanced);
            let mut trails = TrackTrails::default();
            for i in 0..=fps * 2 {
                let x = (i * 6) as f64 / fps as f64;
                s.tanks[0].previous = Vec2 { x, z: 0.0 };
                s.elapsed = i as f64 / fps as f64;
                step(&mut trails, &mut s, x);
            }
            let count = trails.len();
            counts.push(count);
            for _ in 0..10 {
                trails.update(&s, 1.0);
            }
            assert_eq!(trails.len(), count, "a stationary tank adds nothing");
            step(&mut trails, &mut s, 50.0);
            assert_eq!(trails.len(), count, "a teleport adds nothing");
        }
        assert_eq!(counts[0], counts[1]);
    }

    #[test]
    fn stationary_pivots_leave_curved_marks_without_filling_the_pool() {
        let mut s = state(VehicleKind::Balanced);
        let mut trails = TrackTrails::default();
        trails.update(&s, 1.0);
        for _ in 0..60 {
            s.tanks[0].heading += 2.4 / 60.0;
            s.elapsed += 1.0 / 60.0;
            trails.update(&s, 1.0);
        }
        let count = trails.len();
        assert!(count > 4);
        for _ in 0..60 {
            s.elapsed += 1.0 / 60.0;
            trails.update(&s, 1.0);
        }
        assert_eq!(trails.len(), count);
    }

    #[test]
    fn a_full_buffer_keeps_visible_marks_reuses_faded_ones_and_empties_on_reset() {
        let mut s = state(VehicleKind::Balanced);
        let mut trails = TrackTrails::default();
        let fill_steps = TRACK_CAPACITY / 2;
        for i in 0..fill_steps {
            // This straight field never ends, but the print grid wraps round.
            if i % 100 == 0 {
                trails.prints.pressed.clear();
            }
            step(&mut trails, &mut s, i as f64);
        }
        assert_eq!(trails.len(), TRACK_CAPACITY);
        let before = trails.records.records().to_vec();
        for i in fill_steps..fill_steps + 10 {
            step(&mut trails, &mut s, i as f64);
        }
        assert_eq!(trails.records.records(), &before[..]);
        s.elapsed = TRACK_LIFETIME + 0.1;
        step(&mut trails, &mut s, (fill_steps + 10) as f64);
        assert_ne!(trails.records.records(), &before[..]);
        trails.reset();
        assert_eq!(trails.len(), 0);
        trails.update(&s, 1.0);
        assert_eq!(
            trails.len(),
            0,
            "the first pose after a reset is only a reference"
        );
    }

    #[test]
    fn expiry_compacts_live_marks_and_uploads_only_changed_slots() {
        let mut s = state(VehicleKind::Balanced);
        let mut trails = TrackTrails::default();
        step(&mut trails, &mut s, 0.0);
        step(&mut trails, &mut s, 1.0);
        let old_count = trails.len();
        s.elapsed = 10.0;
        step(&mut trails, &mut s, 2.0);
        let live_count = trails.len() - old_count;
        let mut expected: Vec<_> = trails.records.records()[old_count..]
            .iter()
            .map(|r| r.world_rows)
            .collect();
        trails.records.take_dirty(|_, _| {});
        s.elapsed = TRACK_LIFETIME - 0.001;
        trails.update(&s, 1.0);
        assert_eq!(
            trails.len(),
            old_count + live_count,
            "keep marks until completely faded"
        );
        s.elapsed = TRACK_LIFETIME;
        trails.update(&s, 1.0);
        assert_eq!(trails.len(), live_count);
        let mut actual: Vec<_> = trails
            .records
            .records()
            .iter()
            .map(|r| r.world_rows)
            .collect();
        for r in trails.records.records() {
            assert_eq!(r.data[0], 10.0, "moving a slot preserves its fade age");
        }
        let key = |w: &[[f32; 4]; 3]| w.map(|row| row.map(f32::to_bits));
        expected.sort_by_key(key);
        actual.sort_by_key(key);
        assert_eq!(actual, expected, "expiry preserves every younger mark");
        let mut uploaded = 0;
        trails
            .records
            .take_dirty(|_, records| uploaded += records.len());
        assert!(uploaded <= old_count);
        s.elapsed = 10.0 + TRACK_LIFETIME;
        trails.update(&s, 1.0);
        assert_eq!(trails.len(), 0, "no expired instances remain in the draw");
        step(&mut trails, &mut s, 3.0);
        assert!(
            !trails.is_empty(),
            "new tracks resume after all marks expire"
        );
    }

    #[test]
    fn upload_ranges_stay_bounded_through_multiple_lifetimes() {
        let mut s = state(VehicleKind::Balanced);
        let mut trails = TrackTrails::default();
        for i in 0..3000 {
            s.elapsed = i as f64 / 60.0;
            step(&mut trails, &mut s, (i % 300) as f64 * 0.1 - 15.0);
            // One tank appends one span and relocates at most two expired marks.
            assert!(trails.records.dirty().len() <= 3);
            trails.records.take_dirty(|_, _| {});
        }
        assert!(!trails.is_empty());
    }

    #[test]
    fn thirty_boosted_scouts_keep_laying_fresh_tracks_through_buffer_wraps() {
        let mut s = RenderState::default();
        s.map_theme = "village".into();
        let speed = vehicle(VehicleKind::Scout).speed * 1.5;
        for i in 0..30 {
            s.tanks.push(RenderTank {
                id: i,
                kind: VehicleKind::Scout,
                alive: true,
                heading: std::f64::consts::FRAC_PI_2,
                ..RenderTank::default()
            });
        }
        let mut trails = TrackTrails::default();
        for frame in 0..=60 * 60 {
            s.elapsed = frame as f64 / 60.0;
            for (i, tank) in s.tanks.iter_mut().enumerate() {
                tank.position = Point3 {
                    x: s.elapsed * speed,
                    y: 0.65,
                    z: i as f64 * 3.0,
                };
                tank.previous = Vec2 {
                    x: tank.position.x,
                    z: tank.position.z,
                };
            }
            // This straight field never ends, but the print grid wraps round.
            if frame % 240 == 0 {
                trails.prints.pressed.clear();
            }
            trails.update(&s, 1.0);
            trails.records.take_dirty(|_, _| {});
            if frame > 0 && frame % 60 == 0 {
                let fresh = (0..trails.len())
                    .filter(|&slot| s.elapsed - birth(&trails.records, slot) < 1.0)
                    .count();
                assert!(
                    fresh > 2500,
                    "fresh trails stalled at {}s: {fresh}",
                    s.elapsed
                );
            }
        }
        assert!(trails.len() > 50000 && trails.len() < TRACK_CAPACITY);
        for slot in 0..trails.len() {
            assert!(
                s.elapsed - birth(&trails.records, slot) < TRACK_LIFETIME,
                "expired marks must not be submitted"
            );
        }
    }

    #[test]
    fn marks_know_paving_from_soft_ground() {
        for (theme, x, paved) in [
            ("harbor", 30.0, true),
            ("quarry", 30.0, false),
            ("village", 0.0, true),
            ("village", 12.0, false),
            ("stress-test", 0.0, false),
        ] {
            let mut s = state(VehicleKind::Balanced);
            s.map_theme = theme.into();
            let mut trails = TrackTrails::default();
            for step in 0..=4 {
                // Clear of the crossing, so the village's second case is its lawn.
                place(&mut s, x, 10.0 + f64::from(step) * 0.5);
                trails.update(&s, 1.0);
            }
            assert!(!trails.is_empty());
            for mark in trails.records.records() {
                assert_eq!(mark.data[2] > 0.5, paved, "{theme} at x {x}");
            }
        }
    }

    /// The strength of all marks lying on each print cell, at its strongest.
    fn deepest(trails: &TrackTrails) -> f32 {
        let mut cells = std::collections::HashMap::<(i32, i32), f32>::new();
        for mark in trails.records.records() {
            let p = mark.translation();
            let cell = |v: f32| (f64::from(v) / 0.2).floor() as i32;
            *cells.entry((cell(p.x), cell(p.z))).or_default() += mark.data[1];
        }
        cells.into_values().fold(0.0, f32::max)
    }

    #[test]
    fn faded_prints_never_come_back_when_the_grid_clock_wraps() {
        let mut prints = Prints::default();
        assert!(prints.press(1.0, 3.0, -7.0, 0.4, 0.72, 0.42) > 0.99);
        assert!(prints.press(1.5, 3.0, -7.0, 0.4, 0.72, 0.42) < 0.01);
        for frame in 90..=65 * 60 {
            prints.sweep(f64::from(frame) / 60.0);
        }
        assert!(prints.press(65.0, 3.0, -7.0, 0.4, 0.72, 0.42) > 0.99);
    }

    #[test]
    fn ground_takes_one_print_however_often_a_tank_turns_or_crosses_it() {
        let drive = |theme: &str| {
            let mut s = state(VehicleKind::Balanced);
            s.map_theme = theme.into();
            let mut trails = TrackTrails::default();
            // Straight on, a jog to and fro on the spot, then back over the same ruts.
            for step in 0..=20 {
                place(&mut s, 30.0, 10.0 + f64::from(step) * 0.5);
                trails.update(&s, 1.0);
            }
            let straight = trails.len();
            for step in 0..60 {
                s.tanks[0].heading += if step / 10 % 2 == 0 { 0.1 } else { -0.1 };
                trails.update(&s, 1.0);
            }
            for step in 0..=20 {
                place(&mut s, 30.0, 20.0 - f64::from(step) * 0.5);
                trails.update(&s, 1.0);
            }
            (straight, trails)
        };
        // Sand, a lawn and paving.
        for theme in ["quarry", "village", "harbor"] {
            let (straight, marks) = drive(theme);
            for mark in &marks.records.records()[..straight] {
                assert!(mark.data[1] > 0.99, "a fresh rut is at full strength");
            }
            assert!(deepest(&marks) < 1.7, "{theme}: {}", deepest(&marks));
        }
    }

    #[test]
    fn opposite_edges_of_the_widest_arena_are_pressed_apart() {
        let edge = ARENA * SENDA_SCALE;
        for (from, to) in [(-64.0, 64.0), (-edge, edge), (-edge, edge - 128.0)] {
            for along_x in [true, false] {
                let mut prints = Prints::default();
                let mut press = |v: f64| {
                    let (x, z) = if along_x { (v, 3.0) } else { (3.0, v) };
                    prints.press(1.0, x, z, 0.4, 0.72, 0.42)
                };
                assert_eq!(press(from), 1.0);
                assert_eq!(press(to), 1.0, "{from} m and {to} m share their cells");
            }
        }
    }

    #[test]
    fn sand_can_be_pressed_again_once_its_print_has_faded() {
        let mut prints = Prints::default();
        let mut press = |clock: f64| prints.press(clock, 3.0, -7.0, 0.4, 0.72, 0.42);
        assert_eq!(press(0.0), 1.0);
        assert_eq!(press(2.0), 0.0);
        let half = press(14.0);
        assert!((half - 0.5).abs() < 0.05, "{half}");
        assert_eq!(press(14.0 + TRACK_LIFETIME + 0.5), 1.0);
    }

    #[test]
    fn humvees_leave_denser_fainter_wheel_trails() {
        let trail = |kind| {
            let mut s = state(kind);
            let mut trails = TrackTrails::default();
            for i in 0..=60 {
                s.tanks[0].previous = Vec2 {
                    x: i as f64 * 0.5 - 0.5,
                    z: 0.0,
                };
                s.elapsed = i as f64 / 60.0;
                step(&mut trails, &mut s, i as f64 * 0.5);
            }
            (trails.len(), trails.records.records()[0].data[1])
        };
        let humvee = trail(VehicleKind::Humvee);
        let scout = trail(VehicleKind::Scout);
        assert!(humvee.0 as f64 > scout.0 as f64 * 1.8);
        assert!((humvee.1 - HUMVEE_TRACK_STRENGTH).abs() < 1e-6);
        assert_eq!(scout.1, 1.0);
    }
}
