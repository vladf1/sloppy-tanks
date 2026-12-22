//! Shell tracers: a glowing streak in the firing team's colour behind every shell,
//! pellet and disc in flight, with a halo of that colour and a white-hot point on its
//! head, so a player sees from the top-down camera that a shot is coming and whose it
//! is. A faint thread of smoke in the same colour hangs where it flew and thins away.
//! Both grow out of the muzzle rather than reaching back into the tank that fired, and
//! the smoke outlasts the shell for a moment. Written into the additive streak pool
//! after the sparks each frame.

use glam::Vec3;
use sloppy_core::sim::Weapon;
use sloppy_core::sim::data::TEAM_COLORS;
use sloppy_core::sim::render_state::RenderShot;

use super::pool::PoolBuffer;
use super::projectiles::{PROJECTILE_CAPACITY, shot_position};
use super::sparks::{glow, shell_smoke, tracer_streak};
use crate::color::hex_to_linear;

/// How hot a tracer burns over its team's colour, and the white it adds. The colour
/// says whose shell it is, so nothing else may tint it.
const TRACER_GAIN: f32 = 3.6;
const TRACER_WHITE: f32 = 0.7;
const TRACER_OPACITY: f32 = 0.9;
/// A tracer's width grows with its shell's speed: this many metres per m/s.
const WIDTH_PER_SPEED: f32 = 0.0035;
/// The head's halo in the team's colour, and the white-hot point inside it: its size
/// as a share of the halo's, and its light.
const HALO_OPACITY: f32 = 0.55;
const HEAD_SHARE: f32 = 0.35;
const HEAD_WHITE: [f32; 4] = [3.2, 2.9, 2.4, 0.95];
/// The smoke thread: its share of the tracer's light, its opacity, its width (m) and
/// longest reach (m), and how long (s) it hangs once its shell is gone.
const SMOKE_LIGHT: f32 = 0.45;
const SMOKE_OPACITY: f32 = 0.13;
const SMOKE_WIDTH: f32 = 0.62;
const SMOKE_REACH: f32 = 10.0;
const SMOKE_LINGER: f32 = 0.4;

/// A munition's tracer: tail length and width, and head glow diameter (m).
fn tracer(kind: Weapon) -> Option<(f32, f32, f32)> {
    match kind {
        Weapon::Standard => Some((5.5, 0.2, 1.1)),
        Weapon::Spread => Some((2.4, 0.13, 0.65)),
        Weapon::Piercing => Some((7.0, 0.14, 0.9)),
        Weapon::Ricochet => Some((3.0, 0.18, 1.0)),
        // Missiles carry their own flame and smoke trail.
        Weapon::Rocket | Weapon::Tow => None,
    }
}

/// A shell's flight since the muzzle or its last bounce, or, `spent`, the smoke that
/// flight left.
#[derive(Clone, Copy, Debug)]
struct Flight {
    id: u32,
    team: usize,
    start: Vec3,
    head: Vec3,
    direction: Vec3,
    /// Seconds since the shell left this flight; `None` while it flies it.
    spent: Option<f32>,
}

impl Flight {
    fn draw_smoke(&self, color: [f32; 3], streaks: &mut PoolBuffer) {
        let length = self.head.distance(self.start).min(SMOKE_REACH);
        let left = 1.0 - self.spent.unwrap_or(0.0) / SMOKE_LINGER;
        if length < SMOKE_WIDTH || left <= 0.0 {
            return;
        }
        let [r, g, b] = color.map(|c| c * SMOKE_LIGHT);
        shell_smoke(
            streaks,
            self.head,
            self.direction,
            SMOKE_WIDTH,
            length,
            [r, g, b, SMOKE_OPACITY * left],
        );
    }
}

#[derive(Clone, Debug)]
pub struct Tracers {
    /// Shells in flight and the smoke of those just gone; reused every frame.
    flights: Vec<Flight>,
    /// Each team's light.
    colors: [[f32; 3]; 2],
}

impl Default for Tracers {
    fn default() -> Self {
        Self {
            flights: Vec::with_capacity(PROJECTILE_CAPACITY),
            colors: TEAM_COLORS
                .map(|hex| hex_to_linear(hex).map(|c| c * TRACER_GAIN + TRACER_WHITE)),
        }
    }
}

impl Tracers {
    pub fn reset(&mut self) {
        self.flights.clear();
    }

    pub fn update(&mut self, shots: &[RenderShot], alpha: f64, dt: f64, streaks: &mut PoolBuffer) {
        let dt = dt.max(0.0) as f32;
        self.flights.retain_mut(|flight| {
            if flight.spent.is_none() && !shots.iter().any(|shot| shot.id == flight.id) {
                flight.spent = Some(0.0);
            }
            if let Some(spent) = &mut flight.spent {
                *spent += dt;
            }
            flight.spent.is_none_or(|spent| spent < SMOKE_LINGER)
        });
        for shot in shots.iter().take(PROJECTILE_CAPACITY) {
            let Some((length, width, head)) = tracer(shot.weapon) else {
                continue;
            };
            let speed = shot.vx.hypot(shot.vz);
            if speed <= 0.0 {
                continue;
            }
            let direction = Vec3::new((shot.vx / speed) as f32, 0.0, (shot.vz / speed) as f32);
            let position = shot_position(shot, alpha);
            let known = self
                .flights
                .iter_mut()
                .find(|flight| flight.id == shot.id && flight.spent.is_none());
            let start = match known {
                // A ricochet keeps its id: a sharp turn starts a new flight at the
                // bounce and leaves the old one's smoke hanging.
                Some(flight) if flight.direction.dot(direction) >= 0.9 => {
                    flight.head = position;
                    flight.start
                }
                known => {
                    if let Some(old) = known {
                        old.spent = Some(0.0);
                    }
                    if self.flights.len() < PROJECTILE_CAPACITY {
                        self.flights.push(Flight {
                            id: shot.id,
                            team: shot.team.index(),
                            start: position,
                            head: position,
                            direction,
                            spent: None,
                        });
                    }
                    position
                }
            };
            let length = length.min(position.distance(start)).max(width);
            let width = width + speed as f32 * WIDTH_PER_SPEED;
            let [r, g, b] = self.colors[shot.team.index()];
            tracer_streak(
                streaks,
                position,
                direction,
                width,
                length,
                [r, g, b, TRACER_OPACITY],
            );
            glow(streaks, position, head, [r, g, b, HALO_OPACITY]);
            glow(streaks, position, head * HEAD_SHARE, HEAD_WHITE);
        }
        for flight in &self.flights {
            flight.draw_smoke(self.colors[flight.team], streaks);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use sloppy_core::sim::Team;

    fn shell(id: u32, weapon: Weapon, x: f64) -> RenderShot {
        RenderShot {
            id,
            weapon,
            team: Team::Red,
            x,
            z: 0.0,
            y: Some(1.0),
            visual_y: None,
            vx: 40.0,
            vz: 0.0,
        }
    }

    #[test]
    fn tracers_grow_from_the_muzzle_and_skip_missiles() {
        let mut tracers = Tracers::default();
        let mut streaks = PoolBuffer::new(64);
        let shots = [
            shell(1, Weapon::Standard, 0.0),
            shell(2, Weapon::Rocket, 0.0),
        ];
        tracers.update(&shots, 1.0, 0.0, &mut streaks);
        assert_eq!(streaks.len(), 3, "one shell's tail and head, no smoke yet");
        let first = streaks.records()[0].world().y_axis.length();
        streaks.clear();
        let shots = [shell(1, Weapon::Standard, 2.0)];
        tracers.update(&shots, 1.0, 0.0, &mut streaks);
        assert_eq!(streaks.len(), 4, "its tail, head and smoke");
        for slot in [0, 3] {
            let grown = streaks.records()[slot].world().y_axis.length();
            assert!(
                grown > first && (grown - 2.0).abs() < 1e-4,
                "{first} {grown}"
            );
        }
    }

    #[test]
    fn a_shells_smoke_outlasts_it_briefly_where_it_flew() {
        let mut tracers = Tracers::default();
        let mut streaks = PoolBuffer::new(64);
        for x in [0.0, 6.0] {
            tracers.update(&[shell(1, Weapon::Ricochet, x)], 1.0, 0.0, &mut streaks);
        }
        // A bounce leaves the old flight's smoke and starts a new one.
        let mut back = shell(1, Weapon::Ricochet, 5.0);
        back.vx = -40.0;
        streaks.clear();
        tracers.update(&[back], 1.0, 0.01, &mut streaks);
        assert_eq!(
            streaks.len(),
            4,
            "the turned shell's tail and head, the old smoke"
        );
        streaks.clear();
        tracers.update(&[], 1.0, 0.01, &mut streaks);
        assert_eq!(streaks.len(), 1, "only the smoke is left");
        tracers.update(&[], 1.0, f64::from(SMOKE_LINGER), &mut streaks);
        assert!(tracers.flights.is_empty());
    }
}
