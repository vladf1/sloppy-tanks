//! How shells are drawn over rolling ground. The simulation flies them level over its
//! level floor; drawn at a fixed height over the hills they would dip and climb with
//! them, so here each flies straight from its gun to where it will land, and the gun is
//! laid on that line. Where the ground stands in the way the gun is laid higher: at the
//! top of what it hits, or, past a crest, lobbed just over it. Only the picture changes:
//! what a shell hits and when stays the simulation's. On a level floor all of this is
//! the shell's own pose.

use glam::{DVec2, Vec3};
use sloppy_core::sim::math::Vec2;
use sloppy_core::sim::projectiles::{arena_edge, arena_exit_distance};
use sloppy_core::sim::render_state::{RenderShot, RenderTank};
use sloppy_core::sim::{RenderState, Weapon};

use super::shell_path::{Struck, first_struck};
use crate::effects::projectiles::shot_position;
use crate::fixed_hash::HashMap;
use crate::relief::Relief;

/// How high (m) over the ground a shell lands, and how much higher it may on a tank, on
/// cover (below its top by the margin) and where it leaves the arena.
const LANDING: f64 = 1.0;
const TANK_REACH: f64 = 0.5;
const COVER_REACH: f64 = 1.0;
const COVER_MARGIN: f64 = 0.3;
const OPEN_REACH: f64 = 40.0;
/// How far (m) a shell clears the ground between its gun and its landing, looked at
/// every so many metres, but for this far from either end.
const CLEARANCE: f64 = 0.35;
const LOOK_STEP: f64 = 1.0;
const LOOK_FROM: f64 = 2.0;
/// The steepest (metres up a metre) a gun is raised over the straight line to clear a
/// crest. A shell that would need more dips behind it.
const MOST_LOB: f64 = 0.35;
/// How fast (1/s) a gun is laid on a new line.
const LAY_RATE: f64 = 10.0;
/// How fast (slope a metre flown) a guided missile's line bends.
const GUIDED_BEND: f64 = 0.03;
/// Headings (cosine) this near are one straight flight; a guided missile turns less than
/// the second in a frame, a bounce more.
const STRAIGHT: f64 = 0.99999;
const GUIDED: f64 = 0.95;
/// How far (m) aside of its line and behind it the tank that fired a shell may be.
const GUN_ASIDE: f64 = 1.5;
const GUN_BEHIND: f64 = 9.0;
/// How near (m) a point must be to a shell to be about it.
const NEAR: f64 = 2.5;

/// A shell's drawn line over the ground: from `from` metres high at `start` along the
/// unit `heading` to `to` metres high `length` on, risen `lob` over the straight line at
/// its middle (under it when negative, which only a guided missile's is).
#[derive(Clone, Copy, Debug, PartialEq)]
struct Flight {
    start: DVec2,
    heading: DVec2,
    length: f64,
    from: f64,
    to: f64,
    lob: f64,
}

impl Flight {
    /// The line laid from `from` metres high at `start` to land `length` on, as low as
    /// `LANDING` over the ground there and as much as `reach` higher to clear the ground.
    fn laid(
        relief: Relief,
        (start, heading): (DVec2, DVec2),
        from: f64,
        length: f64,
        reach: f64,
    ) -> Flight {
        let length = length.max(LOOK_FROM);
        let ground = |s: f64| {
            let at = start + heading * s;
            relief.height(at.x, at.y)
        };
        let steps = ((length - LOOK_FROM - LOOK_STEP) / LOOK_STEP).max(0.0) as usize;
        let looks = (0..steps).map(|k| {
            let s = LOOK_FROM + k as f64 * LOOK_STEP;
            (s / length, ground(s) + CLEARANCE)
        });
        let low = ground(length) + LANDING;
        let to = looks
            .clone()
            .map(|(u, over)| (over - from * (1.0 - u)) / u)
            .fold(low, f64::max)
            .min(low + reach);
        let lob = looks
            .map(|(u, over)| (over - from - (to - from) * u) / (4.0 * u * (1.0 - u)))
            .fold(0.0, f64::max)
            .min(MOST_LOB * length / 4.0);
        Flight {
            start,
            heading,
            length,
            from,
            to,
            lob,
        }
    }

    fn along(&self, at: DVec2) -> f64 {
        (at - self.start).dot(self.heading)
    }

    /// The height (m) `s` metres along; past its end, on along its last slope.
    fn height(&self, s: f64) -> f64 {
        let u = (s / self.length).min(1.0);
        self.from
            + (self.to - self.from) * u
            + 4.0 * self.lob * u * (1.0 - u)
            + self.slope(self.length) * (s - self.length).max(0.0)
    }

    /// Metres up a metre, `s` metres along.
    fn slope(&self, s: f64) -> f64 {
        let u = (s / self.length).min(1.0);
        (self.to - self.from + 4.0 * self.lob * (1.0 - 2.0 * u)) / self.length
    }
}

/// Where a tank's gun turns up and down: its world height (m), and how far (m) ahead of
/// the hull's middle along the gun.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct GunPivot {
    pub height: f64,
    pub ahead: f64,
}

#[derive(Clone, Copy, Debug)]
struct Gun {
    at: DVec2,
    pivot: GunPivot,
    /// The slope the gun is drawn at, on its way to its line's.
    slope: f64,
    /// How far its line falls below that slope (m over a metre squared): a lob's curve.
    drop: f64,
}

/// A shell as it is drawn: its world position and the slope it flies at.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ShellPose {
    pub position: Vec3,
    pub slope: f32,
}

#[derive(Clone, Debug, Default)]
pub struct ShellFlights {
    pub relief: Relief,
    /// Every shell's line by its id, and where it was last drawn.
    flights: HashMap<u32, (Flight, ShellPose)>,
    /// Every living tank's gun by the tank's id.
    guns: HashMap<u32, Gun>,
}

impl ShellFlights {
    pub fn reset(&mut self) {
        self.flights.clear();
        self.guns.clear();
    }

    /// Lay `tank`'s gun, its hull drawn at `at` and turning about `pivot`, on what it
    /// aims at along `aim`. Returns the slope the gun is drawn at.
    pub fn lay_gun(
        &mut self,
        state: &RenderState,
        tank: &RenderTank,
        at: (f64, f64),
        pivot: GunPivot,
        aim: f64,
        dt: f64,
    ) -> f64 {
        if self.relief.is_flat() {
            return 0.0;
        }
        let at = DVec2::new(at.0, at.1);
        let heading = DVec2::new(aim.sin(), aim.cos());
        let speed = sloppy_core::sim::data::weapon(tank.selected_ammo).speed;
        let start = at + heading * pivot.ahead;
        let line = self.line(state, Some(tank.id), start, heading * speed, pivot.height);
        let (mut slope, mut drop) = (line.slope(0.0), 4.0 * line.lob / line.length.powi(2));
        if let Some(gun) = self.guns.get(&tank.id) {
            let gone = 1.0 - (-LAY_RATE * dt).exp();
            slope = gun.slope + (slope - gun.slope) * gone;
            drop = gun.drop + (drop - gun.drop) * gone;
        }
        let gun = Gun {
            at,
            pivot,
            slope,
            drop,
        };
        self.guns.insert(tank.id, gun);
        slope
    }

    /// The height (m) of tank `id`'s line of fire `ahead` metres from its hull's middle,
    /// as its gun is drawn. `None` on a level floor.
    pub fn line_height(&self, id: u32, ahead: f64) -> Option<f64> {
        let gun = self.guns.get(&id)?;
        let s = ahead - gun.pivot.ahead;
        Some(gun.pivot.height + (gun.slope - gun.drop * s) * s)
    }

    /// Tank `id`'s muzzle, `ahead` metres from its hull's middle, and the way it points,
    /// over the level floor its flash is written on: `origin` and the level `direction`
    /// laid along its gun. `None` on a level floor.
    pub fn muzzle(
        &self,
        id: u32,
        origin: Vec3,
        direction: Vec3,
        ahead: f64,
    ) -> Option<(Vec3, Vec3)> {
        let height = self.line_height(id, ahead)? as f32;
        let slope = self.guns.get(&id)?.slope as f32;
        let at = Vec3::new(origin.x, height, origin.z);
        let along = direction + Vec3::Y * slope;
        Some((
            self.relief.lower(at),
            self.relief.lower_slope(at, along).normalize(),
        ))
    }

    /// The line of a shell leaving `start`, `from` metres high, at `velocity`.
    fn line(
        &self,
        state: &RenderState,
        gunner: Option<u32>,
        start: DVec2,
        velocity: DVec2,
        from: f64,
    ) -> Flight {
        let speed = velocity.length();
        let heading = velocity / speed;
        let direction = Vec2 {
            x: heading.x,
            z: heading.y,
        };
        let open = arena_exit_distance(start.x, start.y, direction, arena_edge(state.map_scale));
        let open = open.max(LOOK_FROM);
        let end = start + heading * open;
        let struck = first_struck(
            state,
            (start.x, start.y),
            (end.x, end.y),
            gunner,
            open / speed,
        );
        let (length, reach) = match struck {
            None => (open, OPEN_REACH),
            Some((t, Struck::Tank(_))) => (open * t, TANK_REACH),
            Some((t, Struck::Cover { top, .. })) => (
                open * t,
                (top - COVER_MARGIN - LANDING).clamp(0.0, COVER_REACH),
            ),
        };
        Flight::laid(self.relief, (start, heading), from, length, reach)
    }

    /// The gun that has just fired a shell now at `at` along `heading`.
    fn gun_behind(&self, at: DVec2, heading: DVec2) -> Option<(u32, Gun)> {
        self.guns
            .iter()
            .filter_map(|(&id, &gun)| {
                let back = at - gun.at;
                let (ahead, aside) = (back.dot(heading), back.perp_dot(heading).abs());
                (aside < GUN_ASIDE && (0.0..GUN_BEHIND).contains(&ahead)).then_some((
                    id,
                    gun,
                    ahead + aside,
                ))
            })
            .min_by(|a, b| a.2.total_cmp(&b.2).then(a.0.cmp(&b.0)))
            .map(|(id, gun, _)| (id, gun))
    }

    /// Follow every shell in flight to where it is drawn this frame.
    pub fn track(&mut self, state: &RenderState, alpha: f64) {
        if self.relief.is_flat() {
            return;
        }
        self.guns
            .retain(|id, _| state.tanks.iter().any(|tank| tank.id == *id && tank.alive));
        self.flights
            .retain(|id, _| state.shots.iter().any(|shot| shot.id == *id));
        for shot in &state.shots {
            let level = shot_position(shot, alpha);
            let at = DVec2::new(f64::from(level.x), f64::from(level.z));
            let velocity = DVec2::new(shot.vx, shot.vz);
            let Some(heading) = velocity.try_normalize() else {
                continue;
            };
            let flight = match self.flights.get(&shot.id) {
                None => self.fired(state, shot, at, velocity),
                Some(&(flight, _)) => {
                    let straight = flight.heading.dot(heading);
                    let s = flight.along(at);
                    if straight > STRAIGHT && s <= flight.length + LOOK_STEP {
                        flight
                    } else if shot.weapon == Weapon::Tow && straight > GUIDED {
                        self.guided(state, flight, at, velocity)
                    } else {
                        // It bounced, or passed the tank it was to land on: a new line
                        // from where the old one has brought it.
                        let from = flight.height(s.clamp(0.0, flight.length));
                        self.line(state, None, at, velocity, from)
                    }
                }
            };
            let s = flight.along(at);
            let pose = ShellPose {
                position: Vec3::new(level.x, flight.height(s) as f32, level.z),
                slope: flight.slope(s) as f32,
            };
            self.flights.insert(shot.id, (flight, pose));
        }
    }

    /// A new shell's line, from the gun that fired it.
    fn fired(&self, state: &RenderState, shot: &RenderShot, at: DVec2, velocity: DVec2) -> Flight {
        let heading = velocity.normalize();
        match self.gun_behind(at, heading) {
            Some((id, gun)) => {
                let ahead = (at - gun.at).dot(heading);
                let start = at - heading * (ahead - gun.pivot.ahead);
                self.line(state, Some(id), start, velocity, gun.pivot.height)
            }
            None => {
                let over = shot.visual_y.or(shot.y).unwrap_or(LANDING);
                let from = self.relief.height(at.x, at.y) + over;
                self.line(state, None, at, velocity, from)
            }
        }
    }

    /// A guided missile's line, turned with it: it leaves at the old line's slope, bent a
    /// little toward the new one's, and curves evenly from there down to its landing, so
    /// a missile that turns no more still comes down on what it hits.
    fn guided(&self, state: &RenderState, old: Flight, at: DVec2, velocity: DVec2) -> Flight {
        let s = old.along(at);
        let floor = self.relief.height(at.x, at.y) + CLEARANCE;
        let from = old.height(s).max(floor);
        let line = self.line(state, None, at, velocity, from);
        let bend = GUIDED_BEND * s.max(0.0);
        let slope = old.slope(s) + (line.slope(0.0) - old.slope(s)).clamp(-bend, bend);
        Flight {
            lob: (slope * line.length - (line.to - line.from)) / 4.0,
            ..line
        }
    }

    /// Where `shot` is drawn.
    pub fn pose(&self, shot: &RenderShot, alpha: f64) -> ShellPose {
        match self.flights.get(&shot.id) {
            Some((_, pose)) if !self.relief.is_flat() => *pose,
            _ => ShellPose {
                position: self.relief.raise(shot_position(shot, alpha)),
                slope: 0.0,
            },
        }
    }

    /// The height (m) over the ground of the shell last drawn by `(x, z)`.
    pub fn height_near(&self, x: f64, z: f64) -> Option<f64> {
        let at = DVec2::new(x, z);
        self.flights
            .values()
            .map(|(_, pose)| {
                let shell = DVec2::new(f64::from(pose.position.x), f64::from(pose.position.z));
                (shell.distance(at), pose.position)
            })
            .filter(|(gap, _)| *gap < NEAR)
            .min_by(|a, b| a.0.total_cmp(&b.0))
            .map(|(_, position)| f64::from(self.relief.lower(position).y))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use sloppy_core::sim::data::STEP;
    use sloppy_core::sim::{Point3, Simulation, extra_levels, level_rules, map_options::MapId};

    const SPEED: f64 = 40.0;
    /// A gun's height (m) over the ground under its tank.
    const GUN: GunPivot = GunPivot {
        height: 1.3,
        ahead: 1.0,
    };

    /// The Neighborhood's scene without its tanks.
    fn hillside() -> RenderState {
        let level = extra_levels::extra_level(MapId::Neighborhood).expect("the Neighborhood");
        let rules = level_rules::standard_rules().merged(level);
        let mut state = Simulation::new(1.0, rules).render_state(None);
        state.tanks.clear();
        state
    }

    fn flights() -> ShellFlights {
        ShellFlights {
            relief: Relief::Senda,
            ..ShellFlights::default()
        }
    }

    fn shell(at: DVec2, heading: DVec2) -> RenderShot {
        RenderShot {
            id: 1,
            weapon: Weapon::Standard,
            team: sloppy_core::sim::Team::Blue,
            x: at.x,
            z: at.y,
            y: Some(1.0),
            visual_y: None,
            vx: heading.x * SPEED,
            vz: heading.y * SPEED,
        }
    }

    /// Ways across the map from points on a grid, with the open length of each.
    fn ways(state: &RenderState) -> Vec<(DVec2, DVec2, f64)> {
        let edge = arena_edge(state.map_scale);
        let mut ways = Vec::new();
        for i in -3..=3 {
            for j in -3..=3 {
                let at = DVec2::new(f64::from(i), f64::from(j)) * edge * 0.25;
                for turn in 0..8 {
                    let angle = f64::from(turn) * 0.8;
                    let heading = DVec2::new(angle.sin(), angle.cos());
                    let direction = Vec2::new(heading.x, heading.y);
                    let open = arena_exit_distance(at.x, at.y, direction, edge);
                    if open > 10.0 {
                        ways.push((at, heading, open));
                    }
                }
            }
        }
        ways
    }

    #[test]
    fn a_shell_never_follows_the_ground_and_clears_it() {
        let mut state = hillside();
        let (mut straight, mut lobbed) = (0, 0);
        for (start, heading, _) in ways(&state) {
            let mut flights = flights();
            let relief = flights.relief;
            let mut heights = Vec::new();
            let mut at = start;
            loop {
                state.shots = vec![shell(at, heading)];
                flights.track(&state, 1.0);
                let (flight, pose) = flights.flights[&1];
                if flight.along(at) > flight.length {
                    break;
                }
                heights.push(f64::from(pose.position.y));
                let steep = flight.lob >= MOST_LOB * flight.length / 4.0 - 1e-9;
                let (gone, left) = (flight.along(at), flight.length - flight.along(at));
                if gone > LOOK_FROM && left > LOOK_FROM + LOOK_STEP && !steep {
                    let over = heights[heights.len() - 1] - relief.height(at.x, at.y);
                    assert!(over > 0.0, "{over} m over the ground at {at}");
                }
                if flight.lob == 0.0 {
                    straight += 1;
                } else {
                    lobbed += 1;
                }
                at += heading * SPEED * STEP;
            }
            // One even bend at most, always downward: a line or a lob, never a wave.
            let bends: Vec<f64> = heights
                .windows(3)
                .map(|h| h[0] - 2.0 * h[1] + h[2])
                .collect();
            for bend in &bends {
                assert!(*bend < 1e-4 && (bend - bends[0]).abs() < 1e-4, "{bend}");
            }
        }
        assert!(
            straight > 4 * lobbed,
            "{straight} straight, {lobbed} lobbed"
        );
        assert!(lobbed > 0, "a crest stands in some shell's way");
    }

    /// A missile that turns once and then holds its heading comes down on the tank it hits.
    #[test]
    fn a_guided_missile_lands_on_its_target_after_its_last_turn() {
        let mut state = hillside();
        let mut met = 0;
        let crest = (DVec2::new(68.0, -2.0), DVec2::NEG_Y, 60.0);
        for (start, heading, open) in std::iter::once(crest).chain(ways(&state)) {
            let relief = Relief::Senda;
            let target = start + heading * open.min(30.0);
            state.tanks = vec![RenderTank {
                id: 2,
                alive: true,
                position: Point3::new(target.x, 0.65, target.y),
                previous: Vec2::new(target.x, target.y),
                ..RenderTank::default()
            }];
            let turned = DVec2::from_angle(0.01).rotate(heading);
            let mut flights = flights();
            let (mut at, mut flown) = (start, 0.0);
            loop {
                let along = if flown < 3.0 { heading } else { turned };
                state.shots = vec![RenderShot {
                    weapon: Weapon::Tow,
                    ..shell(at, along)
                }];
                flights.track(&state, 1.0);
                let (flight, _) = flights.flights[&1];
                if flown > 3.0 + SPEED * STEP {
                    // It turns no more: this line is flown to its end.
                    let end = flight.start + flight.heading * flight.length;
                    if end.distance(target) < 4.0 {
                        met += 1;
                        let over = flight.height(flight.length) - relief.height(end.x, end.y);
                        assert!(
                            (LANDING - 1e-6..=LANDING + TANK_REACH + 1e-6).contains(&over),
                            "from {start} along {heading}: {over} m over the ground"
                        );
                    }
                    break;
                }
                at += along * SPEED * STEP;
                flown += SPEED * STEP;
            }
            state.shots.clear();
        }
        assert!(met > 20, "{met} targets met");
    }

    #[test]
    fn a_bounced_shell_flies_on_from_where_it_struck() {
        let mut state = hillside();
        let mut flights = flights();
        let (mut at, heading, _) = ways(&state)[0];
        for _ in 0..4 {
            state.shots = vec![shell(at, heading)];
            flights.track(&state, 1.0);
            at += heading * SPEED * STEP;
        }
        let before = flights.flights[&1].1.position.y;
        state.shots = vec![shell(at, -heading)];
        flights.track(&state, 1.0);
        let after = flights.flights[&1].1.position.y;
        assert!((after - before).abs() < 0.3, "{before} to {after}");
        assert_eq!(flights.flights[&1].0.heading, -heading);
        state.shots.clear();
        flights.track(&state, 1.0);
        assert!(flights.flights.is_empty());
    }

    #[test]
    fn a_gun_lays_itself_on_its_target_and_its_shell_leaves_along_it() {
        let mut state = hillside();
        let mut met = 0;
        for (start, heading, open) in ways(&state) {
            let relief = Relief::Senda;
            let mut flights = flights();
            let target = start + heading * open.min(18.0);
            let tank = |id: u32, at: DVec2| RenderTank {
                id,
                alive: true,
                position: Point3::new(at.x, 0.65, at.y),
                previous: Vec2::new(at.x, at.y),
                ..RenderTank::default()
            };
            state.tanks = vec![tank(1, start), tank(2, target)];
            let height = relief.height(start.x, start.y) + GUN.height;
            let pivot = GunPivot { height, ..GUN };
            let gunner = state.tanks[0].clone();
            let aim = heading.x.atan2(heading.y);
            let slope = flights.lay_gun(
                &state,
                &gunner,
                (start.x, start.y),
                pivot,
                aim,
                f64::INFINITY,
            );
            let muzzle = start + heading * 3.0;
            state.shots = vec![shell(muzzle, heading)];
            flights.track(&state, 1.0);
            let (flight, pose) = flights.flights[&1];
            let line = flights.line_height(1, 3.0).expect("a gun over a hillside");
            assert!((f64::from(pose.position.y) - line).abs() < 1e-4);
            assert!((flight.slope(0.0) - slope).abs() < 1e-3);
            if matches!(
                first_struck(
                    &state,
                    (muzzle.x, muzzle.y),
                    (target.x, target.y),
                    Some(1),
                    0.0
                ),
                Some((_, Struck::Tank(2)))
            ) {
                met += 1;
                let end = start + heading * (flight.length + GUN.ahead);
                let over = flight.height(flight.length) - relief.height(end.x, end.y);
                assert!(
                    (LANDING - 1e-6..=LANDING + TANK_REACH + 1e-6).contains(&over),
                    "{over}"
                );
            }
        }
        assert!(met > 20, "{met} targets met");
        state.shots.clear();
    }

    #[test]
    fn a_level_floor_keeps_every_shells_own_height() {
        let mut state = hillside();
        let mut flights = ShellFlights::default();
        let shot = shell(DVec2::new(3.0, 4.0), DVec2::X);
        state.shots = vec![shot];
        flights.track(&state, 1.0);
        let pose = flights.pose(&shot, 0.5);
        assert_eq!(
            (pose.position, pose.slope),
            (shot_position(&shot, 0.5), 0.0)
        );
        assert_eq!(flights.line_height(1, 5.0), None);
    }
}
