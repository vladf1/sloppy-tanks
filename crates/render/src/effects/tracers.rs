//! Shell tracers: every shell, pellet and disc in flight burns as hot metal with a
//! small halo in the firing team's colour, and draws a thin thread of smoke that hangs
//! where it flew and thins away, so shots read from the top-down camera as bright
//! points with a line behind them. The thread grows out of the muzzle rather than
//! reaching back into the tank that fired it, and outlasts the shell for a moment.
//! Written into the additive streak pool after the sparks each frame.

use glam::Vec3;
use sloppy_core::sim::Weapon;
use sloppy_core::sim::data::TEAM_COLORS;
use sloppy_core::sim::render_state::RenderShot;

use super::pool::PoolBuffer;
use super::projectiles::{PROJECTILE_CAPACITY, shot_position};
use super::sparks::{glow, shell_smoke, tracer_streak};
use crate::color::hex_to_linear;

/// The burning base's light, and how much of the team's colour tints it.
const HOT: [f32; 3] = [3.4, 1.55, 0.36];
const HOT_TEAM_SHARE: f32 = 0.12;
const TRACER_OPACITY: f32 = 0.95;
/// A tracer's width grows with its shell's speed: this many metres per m/s.
const WIDTH_PER_SPEED: f32 = 0.0035;
/// The glow of the burning base: how much of it is the team's colour, how hot that
/// burns, its opacity, and how far behind the shell's middle it sits, in its diameters.
const HALO_TEAM_SHARE: f32 = 0.3;
const HALO_TEAM_GAIN: f32 = 2.4;
const HALO_OPACITY: f32 = 0.62;
const HALO_BEHIND: f32 = 0.6;
/// The smoke thread: its light (linear, added), its width (m) and longest reach (m),
/// and how long (s) it hangs once its shell is gone.
const SMOKE: [f32; 3] = [0.62, 0.57, 0.5];
const SMOKE_OPACITY: f32 = 0.26;
const SMOKE_WIDTH: f32 = 0.62;
const SMOKE_REACH: f32 = 10.0;
const SMOKE_LINGER: f32 = 0.4;

/// A munition's tracer: tail length and width, and head glow diameter (m).
fn tracer(kind: Weapon) -> Option<(f32, f32, f32)> {
    match kind {
        Weapon::Standard => Some((2.6, 0.22, 0.95)),
        Weapon::Spread => Some((1.4, 0.14, 0.6)),
        Weapon::Piercing => Some((3.8, 0.16, 0.85)),
        Weapon::Ricochet => Some((1.7, 0.2, 0.9)),
        // Missiles carry their own flame and smoke trail.
        Weapon::Rocket | Weapon::Tow => None,
    }
}

/// A shell's flight since the muzzle or its last bounce, or, `spent`, the smoke that
/// flight left.
#[derive(Clone, Copy, Debug)]
struct Flight {
    id: u32,
    start: Vec3,
    head: Vec3,
    direction: Vec3,
    /// Seconds since the shell left this flight; `None` while it flies it.
    spent: Option<f32>,
}

impl Flight {
    fn draw_smoke(&self, streaks: &mut PoolBuffer) {
        let length = self.head.distance(self.start).min(SMOKE_REACH);
        let left = 1.0 - self.spent.unwrap_or(0.0) / SMOKE_LINGER;
        if length < SMOKE_WIDTH || left <= 0.0 {
            return;
        }
        let [r, g, b] = SMOKE;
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
    /// Per team, the hot streak's and the halo's colours.
    colors: [[[f32; 3]; 2]; 2],
}

impl Default for Tracers {
    fn default() -> Self {
        let mix = |a: f32, b: f32, share: f32| a + (b - a) * share;
        Self {
            flights: Vec::with_capacity(PROJECTILE_CAPACITY),
            colors: TEAM_COLORS.map(|hex| {
                let team = hex_to_linear(hex).map(|c| c * HALO_TEAM_GAIN);
                [HOT_TEAM_SHARE, HALO_TEAM_SHARE]
                    .map(|share| [0, 1, 2].map(|i| mix(HOT[i], team[i], share)))
            }),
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
            let [[r, g, b], [hr, hg, hb]] = self.colors[shot.team.index()];
            tracer_streak(
                streaks,
                position,
                direction,
                width,
                length,
                [r, g, b, TRACER_OPACITY],
            );
            let base = position - direction * (head * HALO_BEHIND);
            glow(streaks, base, head, [hr, hg, hb, HALO_OPACITY]);
        }
        for flight in &self.flights {
            flight.draw_smoke(streaks);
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
        assert_eq!(streaks.len(), 2, "one shell's tail and head, no smoke yet");
        let first = streaks.records()[0].world().y_axis.length();
        streaks.clear();
        let shots = [shell(1, Weapon::Standard, 2.0)];
        tracers.update(&shots, 1.0, 0.0, &mut streaks);
        assert_eq!(streaks.len(), 3, "its tail, head and smoke");
        for slot in [0, 2] {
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
            3,
            "the turned shell's tail and head, the old smoke"
        );
        streaks.clear();
        tracers.update(&[], 1.0, 0.01, &mut streaks);
        assert_eq!(streaks.len(), 1, "only the smoke is left");
        tracers.update(&[], 1.0, f64::from(SMOKE_LINGER), &mut streaks);
        assert!(tracers.flights.is_empty());
    }
}
