//! Shell tracers: a glowing streak in the firing team's color behind every shell,
//! pellet and disc in flight, with a hot glow on its head, so shots read from the
//! top-down camera as bright lines across the arena. A tracer grows out of the
//! muzzle rather than reaching back into the tank that fired it. Written into
//! the additive streak pool after the sparks each frame.

use glam::Vec3;
use sloppy_core::sim::Weapon;
use sloppy_core::sim::data::TEAM_COLORS;
use sloppy_core::sim::render_state::RenderShot;

use super::pool::PoolBuffer;
use super::projectiles::{PROJECTILE_CAPACITY, model_scale};
use super::sparks::{glow, tracer_streak};
use crate::color::hex_to_linear;
use crate::presentation::shell_flight::{ShellFlights, ShellPose};
use crate::relief::Relief;

/// How hot a tracer burns over its team's color, and the white it adds. The color says
/// whose shell it is: nothing else may tint it, not even smoke, which as added light
/// turned a red shell's trail gold over grass.
const TRACER_GAIN: f32 = 3.6;
const TRACER_WHITE: f32 = 0.7;
const TRACER_OPACITY: f32 = 0.9;
/// A tracer's width grows with its shell's speed: this many metres per m/s.
const WIDTH_PER_SPEED: f32 = 0.0035;
/// Within this distance of the eye (m) a shell is seen from behind, down its own barrel:
/// its halo and tail draw in to a thin rim of the team's color, and the white-hot point
/// sits on its base, where a tracer burns, rather than behind the shell's dark disc. The
/// overhead camera is always further off.
const CLOSE_VIEW: [f32; 2] = [6.0, 16.0];
const CLOSE_HALO: f32 = 0.36;
const CLOSE_WIDTH: f32 = 0.36;
/// How far behind a shell's middle its base burns (m).
const SHELL_BASE: f32 = 0.36;
/// The head's hot halo, and the white-hot point inside it.
const HALO_OPACITY: f32 = 0.55;
const HEAD_WHITE: [f32; 4] = [3.2, 2.9, 2.4, 0.95];

/// A missile's motor, in the model's units: where the flame leaves it behind the middle,
/// the flame's width and length, the glare's diameter and how far behind the nozzle it
/// sits, off the rocket's own body, and how far and how often (1/m of
/// flight) it flutters.
const MOTOR_NOZZLE: f32 = 0.5;
const MOTOR_WIDTH: f32 = 0.6;
const MOTOR_LENGTH: f32 = 2.6;
const MOTOR_GLARE: f32 = 1.5;
const MOTOR_GLARE_BACK: f32 = 0.7;
const MOTOR_FLUTTER: f32 = 0.16;
const MOTOR_WAVES: f32 = 5.0;
const MOTOR_FLAME: [f32; 4] = [2.6, 0.95, 0.2, 0.85];
const MOTOR_HOT: [f32; 4] = [3.0, 1.5, 0.5, 0.7];

/// A munition's tracer: tail length and width, and head glow diameter (m).
fn tracer(kind: Weapon) -> Option<(f32, f32, f32)> {
    match kind {
        Weapon::Standard => Some((5.5, 0.2, 1.1)),
        Weapon::Spread => Some((2.4, 0.13, 0.65)),
        Weapon::Piercing => Some((7.0, 0.14, 0.9)),
        Weapon::Ricochet => Some((3.0, 0.18, 1.0)),
        // Missiles burn a motor (`motor_flare`) and lay a smoke trail.
        Weapon::Rocket | Weapon::Tow => None,
    }
}

/// A missile's burning motor: the glare round its nozzle and the flame it drags, which
/// the model's own small plume was too little of to see from overhead.
fn motor_flare(
    streaks: &mut PoolBuffer,
    relief: Relief,
    position: Vec3,
    direction: Vec3,
    shot: &RenderShot,
    far: f32,
) {
    let scale = model_scale(shot.weapon) as f32;
    let nozzle = position - direction * (MOTOR_NOZZLE * scale);
    let close = CLOSE_HALO + (1.0 - CLOSE_HALO) * far;
    // It flutters with the distance flown, at one rate.
    let flutter = 1.0 + MOTOR_FLUTTER * (position.dot(direction) * MOTOR_WAVES).sin();
    laid_streak(
        streaks,
        relief,
        nozzle,
        direction,
        MOTOR_WIDTH * scale * close,
        MOTOR_LENGTH * scale * flutter,
        MOTOR_FLAME,
    );
    glow(
        streaks,
        relief.lower(nozzle - direction * (MOTOR_GLARE_BACK * scale)),
        MOTOR_GLARE * scale * close * flutter,
        MOTOR_HOT,
    );
}

/// A tracer streak where the shell really is: the streak pool is raised over the ground
/// under each streak's middle, so it is written that much lower.
fn laid_streak(
    streaks: &mut PoolBuffer,
    relief: Relief,
    head: Vec3,
    direction: Vec3,
    width: f32,
    length: f32,
    tint: [f32; 4],
) {
    let middle = head - direction * (length * 0.5);
    let laid = relief.lower_slope(middle, direction);
    let head = relief.lower(middle) + laid * (length * 0.5);
    tracer_streak(streaks, head, laid, width, length, tint);
}

#[derive(Clone, Debug)]
pub struct Tracers {
    /// Where each shell in flight was first drawn, by shot id, so its tracer
    /// grows from there; reused every frame.
    starts: Vec<(u32, Vec3)>,
    colors: [[f32; 3]; 2],
}

impl Default for Tracers {
    fn default() -> Self {
        Self {
            starts: Vec::with_capacity(PROJECTILE_CAPACITY),
            colors: TEAM_COLORS
                .map(|hex| hex_to_linear(hex).map(|c| c * TRACER_GAIN + TRACER_WHITE)),
        }
    }
}

impl Tracers {
    pub fn reset(&mut self) {
        self.starts.clear();
    }

    pub fn update(
        &mut self,
        shots: &[RenderShot],
        flights: &ShellFlights,
        alpha: f64,
        eye: Option<Vec3>,
        streaks: &mut PoolBuffer,
    ) {
        // Forget shells no longer in flight; a ricochet keeps its id and is
        // re-anchored where it bounced (a sharp turn in its velocity).
        self.starts
            .retain(|(id, _)| shots.iter().any(|shot| shot.id == *id));
        for shot in shots.iter().take(PROJECTILE_CAPACITY) {
            let speed = shot.vx.hypot(shot.vz);
            if speed <= 0.0 {
                continue;
            }
            let ShellPose { position, slope } = flights.pose(shot, alpha);
            let direction = Vec3::new((shot.vx / speed) as f32, slope, (shot.vz / speed) as f32);
            // 0 beside the eye, 1 from overhead.
            let far = eye.map_or(1.0, |eye| {
                let [near, clear] = CLOSE_VIEW;
                ((position.distance(eye) - near) / (clear - near)).clamp(0.0, 1.0)
            });
            let Some((length, width, head)) = tracer(shot.weapon) else {
                motor_flare(streaks, flights.relief, position, direction, shot, far);
                continue;
            };
            let start = match self.starts.iter_mut().find(|(id, _)| *id == shot.id) {
                Some((_, start)) => {
                    // A bounce leaves the start off the shell's line: start over.
                    let back = position - *start;
                    if back.normalize_or_zero().dot(direction) < 0.9 * direction.length() {
                        *start = position;
                    }
                    *start
                }
                None => {
                    if self.starts.len() < PROJECTILE_CAPACITY {
                        self.starts.push((shot.id, position));
                    }
                    position
                }
            };
            let length = length.min(position.distance(start)).max(width);
            let width = (width + speed as f32 * WIDTH_PER_SPEED)
                * (CLOSE_WIDTH + (1.0 - CLOSE_WIDTH) * far);
            let [r, g, b] = self.colors[shot.team.index()];
            laid_streak(
                streaks,
                flights.relief,
                position,
                direction,
                width,
                length,
                [r, g, b, TRACER_OPACITY],
            );
            let burning = flights
                .relief
                .lower(position - direction * (SHELL_BASE * (1.0 - far)));
            let halo = head * (CLOSE_HALO + (1.0 - CLOSE_HALO) * far);
            glow(streaks, burning, halo, [r, g, b, HALO_OPACITY]);
            glow(streaks, burning, head * 0.35, HEAD_WHITE);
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
    fn tracers_grow_from_the_muzzle_and_missiles_burn_their_motor() {
        let level = ShellFlights::default();
        let mut tracers = Tracers::default();
        let mut streaks = PoolBuffer::new(64);
        let shots = [
            shell(1, Weapon::Standard, 0.0),
            shell(2, Weapon::Rocket, 0.0),
        ];
        tracers.update(&shots, &level, 1.0, None, &mut streaks);
        assert_eq!(
            streaks.len(),
            5,
            "a shell's tail, halo and hot head, a rocket's flame and glare"
        );
        let first = streaks.records()[0].world().y_axis.length();
        streaks.clear();
        let shots = [shell(1, Weapon::Standard, 2.0)];
        tracers.update(&shots, &level, 1.0, None, &mut streaks);
        let grown = streaks.records()[0].world().y_axis.length();
        assert!(
            grown > first && (grown - 2.0).abs() < 1e-4,
            "{first} {grown}"
        );
        tracers.update(&[], &level, 1.0, None, &mut streaks);
        assert!(tracers.starts.is_empty());
    }
}
