//! When the client sends input (`src/net/input-cadence.ts`): 20 Hz while anything is held
//! or changing, a 1 Hz refresh while idle so the seat is kept without renewing held
//! controls at a slower rate. A key press or release goes out at once, without waiting for
//! the next 20 Hz slot: the prediction dates it at the frame it was pressed, so any wait
//! before it is sent makes it reach the host late.

use super::player_controls::{Aim, ControlInput};
use crate::sim::math::angle_delta;

const ACTIVE_INTERVAL_MS: f64 = 50.0;
/// At most this many messages go out in any [`ACTIVE_INTERVAL_MS`]: a control change is
/// sent at once unless the previous two were sent within it. That bounds the rate at 40 a
/// second, clear of the server's 60 input messages a second (`MAX_INPUTS_PER_SECOND`),
/// while a single press never waits.
const SENDS_PER_INTERVAL: usize = 2;
const IDLE_INTERVAL_MS: f64 = 1000.0;
const AIM_POSITION_EPSILON: f64 = 0.01;
const AIM_ANGLE_EPSILON: f64 = 0.001;

#[derive(Clone, Debug)]
pub struct InputCadence {
    previous: Option<ControlInput>,
    /// When the latest sends went out, newest last.
    sent_at: [f64; SENDS_PER_INTERVAL],
}

impl Default for InputCadence {
    fn default() -> Self {
        Self {
            previous: None,
            sent_at: [f64::NEG_INFINITY; SENDS_PER_INTERVAL],
        }
    }
}

impl InputCadence {
    /// A held trigger already sent in this life needs no queued press.
    pub(super) fn firing(&self, control_epoch: u64) -> bool {
        self.previous
            .as_ref()
            .is_some_and(|input| input.control_epoch == control_epoch && input.fire)
    }

    /// Whether `input` should be sent at `now_ms`.
    pub fn due(&self, input: &ControlInput, now_ms: f64) -> bool {
        if now_ms - self.sent_at[0] < ACTIVE_INTERVAL_MS {
            return false;
        }
        let Some(previous) = &self.previous else {
            return true;
        };
        if control_changed(input, previous) {
            return true;
        }
        let elapsed = now_ms - self.sent_at[SENDS_PER_INTERVAL - 1];
        if elapsed < ACTIVE_INTERVAL_MS {
            return false;
        }
        if input.control_epoch != previous.control_epoch
            || input.move_x != 0.0
            || input.move_z != 0.0
            || input.fire
            || input.move_x != previous.move_x
            || input.move_z != previous.move_z
            || elapsed >= IDLE_INTERVAL_MS
        {
            return true;
        }
        match (input.aim, previous.aim) {
            (Aim::Angle(angle), Aim::Angle(old)) => {
                angle_delta(old, angle).abs() >= AIM_ANGLE_EPSILON
            }
            (Aim::Point { x, z }, Aim::Point { x: old_x, z: old_z }) => {
                (x - old_x).hypot(z - old_z) >= AIM_POSITION_EPSILON
            }
            _ => true,
        }
    }

    /// Records that `input` went out at `now_ms`.
    pub fn sent(&mut self, input: &ControlInput, now_ms: f64) {
        self.previous = Some(ControlInput {
            actions: Vec::new(),
            ..input.clone()
        });
        self.sent_at.rotate_left(1);
        self.sent_at[SENDS_PER_INTERVAL - 1] = now_ms;
    }
}

/// A press or release: a one-shot action, fire toggling, or a movement axis starting,
/// stopping or reversing. Aim and a stick's steady drift keep the 20 Hz cadence.
fn control_changed(input: &ControlInput, previous: &ControlInput) -> bool {
    let direction = |value: f64| (value > 0.0, value < 0.0);
    !input.actions.is_empty()
        || input.fire != previous.fire
        || direction(input.move_x) != direction(previous.move_x)
        || direction(input.move_z) != direction(previous.move_z)
}
