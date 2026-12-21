//! Command building from `controls.ts` and `touch-input.ts`: the page forwards
//! raw control state once per frame as a packed `f32` array, and this turns it
//! into the tick's `VehicleCommand`. Continuous input (movement, fire) stays
//! held; one-shot actions (a mine, an ammo choice) queue until a simulation
//! tick consumes them, never once per rendered frame.

use sloppy_core::sim::ammunition::{AMMO_ORDER, AMMO_SCROLL_INTERVAL_MS};
use sloppy_core::sim::{AmmoSelection, VehicleCommand};

use super::aim_assist::AimMode;

/// Metres of zoom per Shift + wheel notch or touch zoom key (the page's `ZOOM_STEP`,
/// `controls.ts`).
pub const ZOOM_STEP: f64 = 2.0;

/// The touch drive stick (`touch-input.ts`): CSS pixels (points) from its origin to a
/// full push, how far a touch off its centre moves that origin under the thumb, and the
/// share of a full push that drives nothing, so a resting thumb stays put.
pub const STICK_RADIUS: f32 = 58.0;
pub const STICK_ANCHOR_SHIFT: f32 = 22.0;
pub const STICK_DEAD_ZONE: f64 = 0.12;

/// The drive a stick pushed `(x, y)` stick radii from its origin gives (x right, z
/// down): its direction, at a speed rising from the dead zone's edge to full at the rim.
pub fn stick_push(x: f64, y: f64) -> (f64, f64) {
    let distance = x.hypot(y);
    if distance == 0.0 {
        return (0.0, 0.0);
    }
    let speed = ((distance.min(1.0) - STICK_DEAD_ZONE) / (1.0 - STICK_DEAD_ZONE)).max(0.0);
    (x / distance * speed, y / distance * speed)
}

/// Slots of the packed input frame. Booleans are 0 or 1.
pub mod slot {
    /// W/↑, S/↓, A/←, D/→ held.
    pub const UP: usize = 0;
    pub const DOWN: usize = 1;
    pub const LEFT: usize = 2;
    pub const RIGHT: usize = 3;
    /// Touch drive stick, screen-relative (x right, z down), length ≤ 1.
    pub const TOUCH_MOVE_X: usize = 4;
    pub const TOUCH_MOVE_Z: usize = 5;
    /// Primary button or a finger on the arena.
    pub const FIRE: usize = 6;
    /// Mine presses since the last frame (right button, touch ✹).
    pub const MINE: usize = 7;
    /// Ammo slot chosen since the last frame: 1–5 (keys 1–5, HUD slots), 0 none.
    pub const AMMO_SLOT: usize = 8;
    /// Q/E since the last frame: -1 previous, +1 next, 0 none.
    pub const AMMO_STEP: usize = 9;
    /// Pointer in NDC over the canvas (x right, y up, -1..1).
    pub const POINTER_X: usize = 10;
    pub const POINTER_Y: usize = 11;
    /// First person on touch: the drive stick's sideways push, which turns the view.
    pub const STICK_TURN: usize = 12;
    /// Horizontal mouse travel in CSS pixels since the last frame, for first
    /// person; the page leaves it 0 while a freed cursor waits for a click.
    pub const LOOK_PIXELS: usize = 13;
    /// Zoom change in metres (shift-wheel ±[`ZOOM_STEP`](super::ZOOM_STEP), pinch).
    pub const ZOOM: usize = 14;
    /// 1 when V or the view button toggled first person.
    pub const TOGGLE_VIEW: usize = 15;
    /// Plain wheel since the last frame: -1 previous ammo, +1 next, 0 none.
    /// Throttled here like the TypeScript scroll interval.
    pub const WHEEL_AMMO: usize = 16;
    /// The touch fire stick's direction on screen (x right, y down), and what aims the
    /// turret ([`AimMode`](crate::presentation::aim_assist::AimMode)'s code).
    pub const AIM_STICK_X: usize = 17;
    pub const AIM_STICK_Y: usize = 18;
    pub const AIM_MODE: usize = 19;
    pub const LENGTH: usize = 20;
}

/// One frame of raw control state.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct InputFrame {
    pub up: bool,
    pub down: bool,
    pub left: bool,
    pub right: bool,
    pub touch_move: (f64, f64),
    pub fire: bool,
    pub mine: bool,
    pub ammo_slot: u8,
    pub ammo_step: i8,
    pub pointer: (f32, f32),
    pub stick_turn: f32,
    pub look_pixels: f64,
    pub zoom: f64,
    pub toggle_view: bool,
    pub wheel_ammo: i8,
    pub aim_stick: (f32, f32),
    pub aim_mode: AimMode,
}

fn sign(value: f32) -> i8 {
    if value > 0.0 {
        1
    } else if value < 0.0 {
        -1
    } else {
        0
    }
}

impl InputFrame {
    /// Never spend spawn protection on an automatic shot. Explicit shots still
    /// fire immediately, and CANCEL still suppresses the assisted trigger.
    pub fn fire_with_assist(&self, protection: f64, on_target: impl FnOnce() -> bool) -> bool {
        self.fire || (protection <= 0.0 && !self.aim_mode.cancelled() && on_target())
    }

    /// Read a packed frame; missing slots read as 0 and non-finite values as 0.
    pub fn from_slice(data: &[f32]) -> Self {
        let get = |index: usize| {
            data.get(index)
                .copied()
                .filter(|value| value.is_finite())
                .unwrap_or(0.0)
        };
        let on = |index: usize| get(index) != 0.0;
        Self {
            up: on(slot::UP),
            down: on(slot::DOWN),
            left: on(slot::LEFT),
            right: on(slot::RIGHT),
            touch_move: (
                get(slot::TOUCH_MOVE_X) as f64,
                get(slot::TOUCH_MOVE_Z) as f64,
            ),
            fire: on(slot::FIRE),
            mine: get(slot::MINE) > 0.0,
            ammo_slot: get(slot::AMMO_SLOT).clamp(0.0, AMMO_ORDER.len() as f32) as u8,
            ammo_step: sign(get(slot::AMMO_STEP)),
            pointer: (
                get(slot::POINTER_X).clamp(-1.0, 1.0),
                get(slot::POINTER_Y).clamp(-1.0, 1.0),
            ),
            stick_turn: get(slot::STICK_TURN),
            look_pixels: get(slot::LOOK_PIXELS) as f64,
            zoom: get(slot::ZOOM) as f64,
            toggle_view: on(slot::TOGGLE_VIEW),
            wheel_ammo: sign(get(slot::WHEEL_AMMO)),
            aim_stick: (get(slot::AIM_STICK_X), get(slot::AIM_STICK_Y)),
            aim_mode: AimMode::from_code(get(slot::AIM_MODE)),
        }
    }

    /// The packed frame [`from_slice`](Self::from_slice) reads, for a shell that gathers
    /// its controls in Rust (the desktop app).
    pub fn pack(&self) -> [f32; slot::LENGTH] {
        let flag = |on: bool| if on { 1.0 } else { 0.0 };
        let mut packed = [0.0; slot::LENGTH];
        packed[slot::UP] = flag(self.up);
        packed[slot::DOWN] = flag(self.down);
        packed[slot::LEFT] = flag(self.left);
        packed[slot::RIGHT] = flag(self.right);
        packed[slot::TOUCH_MOVE_X] = self.touch_move.0 as f32;
        packed[slot::TOUCH_MOVE_Z] = self.touch_move.1 as f32;
        packed[slot::FIRE] = flag(self.fire);
        packed[slot::MINE] = flag(self.mine);
        packed[slot::AMMO_SLOT] = f32::from(self.ammo_slot);
        packed[slot::AMMO_STEP] = f32::from(self.ammo_step);
        packed[slot::POINTER_X] = self.pointer.0;
        packed[slot::POINTER_Y] = self.pointer.1;
        packed[slot::STICK_TURN] = self.stick_turn;
        packed[slot::LOOK_PIXELS] = self.look_pixels as f32;
        packed[slot::ZOOM] = self.zoom as f32;
        packed[slot::TOGGLE_VIEW] = flag(self.toggle_view);
        packed[slot::WHEEL_AMMO] = f32::from(self.wheel_ammo);
        packed[slot::AIM_STICK_X] = self.aim_stick.0;
        packed[slot::AIM_STICK_Y] = self.aim_stick.1;
        packed[slot::AIM_MODE] = self.aim_mode.code();
        packed
    }
}

/// Queued one-shot actions between frames and ticks (`Controls` state).
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct CommandBuilder {
    /// Fire pressed since the last tick: a click on a frame that runs no tick (or
    /// waits for the GPU) still fires once after its release.
    fire: bool,
    /// An arena tap can return to automatic tracking before the gun gets a tick.
    /// Keep the tapped point with the queued press until then.
    fire_pointer: Option<(f32, f32)>,
    mine: bool,
    ammo_selection: Option<AmmoSelection>,
    last_ammo_scroll_ms: Option<f64>,
}

impl CommandBuilder {
    /// Queue this frame's one-shot actions and return the frame to aim with.
    /// Inactive presses (out of play or dead) are dropped.
    pub fn queue(&mut self, input: &InputFrame, active: bool, now_ms: f64) -> InputFrame {
        if !active {
            return *input;
        }
        if input.fire {
            self.fire = true;
            self.fire_pointer = input.aim_mode.uses_pointer().then_some(input.pointer);
        }
        if input.mine {
            self.mine = true;
        }
        if input.ammo_slot > 0 {
            self.ammo_selection = Some(AmmoSelection::Weapon(
                AMMO_ORDER[input.ammo_slot as usize - 1],
            ));
        } else if input.ammo_step != 0 {
            self.ammo_selection = Some(AmmoSelection::Step(input.ammo_step));
        } else if input.wheel_ammo != 0
            && self
                .last_ammo_scroll_ms
                .is_none_or(|last| now_ms - last >= AMMO_SCROLL_INTERVAL_MS)
        {
            self.ammo_selection = Some(AmmoSelection::Step(input.wheel_ammo));
            self.last_ammo_scroll_ms = Some(now_ms);
        }
        // A live mouse or manual drag still steers. Only idle tracking would
        // redirect the queued shot. The trigger itself stays a one-shot.
        if matches!(input.aim_mode, AimMode::Track | AimMode::Cancelled)
            && let Some(pointer) = self.fire_pointer
        {
            return InputFrame {
                aim_mode: if input.aim_mode == AimMode::Cancelled {
                    AimMode::CancelledPointer
                } else {
                    AimMode::Pointer
                },
                pointer,
                ..*input
            };
        }
        *input
    }

    /// Drop queued actions (pause, death, results, a new round).
    pub fn clear(&mut self) {
        *self = Self::default();
    }

    /// The tick's command, consuming queued one-shot actions. Keys win over the
    /// touch stick on each axis.
    pub fn command(&mut self, input: &InputFrame, aim: f64, active: bool) -> VehicleCommand {
        let axis = |positive: bool, negative: bool, touch: f64| {
            let keys = f64::from(positive as u8) - f64::from(negative as u8);
            if keys != 0.0 { keys } else { touch }
        };
        // Taken even while fire is held, so a click held over ticks fires no extra
        // shot after its release.
        let fire_pressed = std::mem::take(&mut self.fire);
        self.fire_pointer = None;
        let mine = std::mem::take(&mut self.mine);
        let ammo_selection = self.ammo_selection.take().filter(|_| active);
        VehicleCommand {
            move_x: axis(input.right, input.left, input.touch_move.0),
            move_z: axis(input.down, input.up, input.touch_move.1),
            aim,
            fire: input.fire || fire_pressed,
            mine,
            ammo_selection,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use sloppy_core::sim::Weapon;

    fn packed(values: &[(usize, f32)]) -> Vec<f32> {
        let mut data = vec![0.0; slot::LENGTH];
        for &(index, value) in values {
            data[index] = value;
        }
        data
    }

    #[test]
    fn a_packed_frame_reads_back_as_itself() {
        let input = InputFrame {
            right: true,
            up: true,
            touch_move: (0.5, -0.25),
            fire: true,
            mine: true,
            ammo_slot: 4,
            ammo_step: -1,
            pointer: (0.5, -0.75),
            stick_turn: 0.25,
            look_pixels: -12.0,
            zoom: 2.0,
            toggle_view: true,
            wheel_ammo: 1,
            aim_stick: (0.5, -1.0),
            aim_mode: AimMode::Manual,
            ..InputFrame::default()
        };
        assert_eq!(InputFrame::from_slice(&input.pack()), input);
        assert_eq!(
            InputFrame::from_slice(&InputFrame::default().pack()),
            InputFrame::default()
        );
    }

    #[test]
    fn keys_win_over_the_touch_stick_and_one_shots_fire_once() {
        let input = InputFrame::from_slice(&packed(&[
            (slot::UP, 1.0),
            (slot::TOUCH_MOVE_X, 0.5),
            (slot::TOUCH_MOVE_Z, 0.25),
            (slot::MINE, 1.0),
            (slot::AMMO_SLOT, 3.0),
            (slot::FIRE, 1.0),
        ]));
        let mut builder = CommandBuilder::default();
        builder.queue(&input, true, 0.0);
        let command = builder.command(&input, 1.5, true);
        assert_eq!(command.move_x, 0.5);
        assert_eq!(command.move_z, -1.0);
        assert!(command.fire && command.mine);
        assert_eq!(command.aim, 1.5);
        assert_eq!(
            command.ammo_selection,
            Some(AmmoSelection::Weapon(Weapon::Rocket))
        );
        // A second tick in the same frame keeps held input but not the one-shots.
        let again = builder.command(&input, 1.5, true);
        assert!(!again.mine && again.ammo_selection.is_none() && again.fire);
    }

    #[test]
    fn a_click_released_before_a_tick_fires_once() {
        let pressed = InputFrame::from_slice(&packed(&[(slot::FIRE, 1.0)]));
        let released = InputFrame::default();
        let mut builder = CommandBuilder::default();
        // Pressed on a frame that ran no tick, released before the next one.
        builder.queue(&pressed, true, 0.0);
        builder.queue(&released, true, 8.0);
        assert!(builder.command(&released, 0.0, true).fire);
        assert!(!builder.command(&released, 0.0, true).fire);
        // Held over a tick, then released: no extra shot.
        builder.queue(&pressed, true, 16.0);
        assert!(builder.command(&pressed, 0.0, true).fire);
        builder.queue(&released, true, 32.0);
        assert!(!builder.command(&released, 0.0, true).fire);
        // A cleared builder (pause, death) forgets the click.
        builder.queue(&pressed, true, 48.0);
        builder.clear();
        assert!(!builder.command(&released, 0.0, true).fire);
    }

    #[test]
    fn a_tap_keeps_its_aim_until_a_tick_even_across_skipped_frames() {
        let tap = InputFrame {
            fire: true,
            pointer: (0.5, -0.75),
            ..InputFrame::default()
        };
        let released = InputFrame {
            aim_mode: AimMode::Track,
            ..InputFrame::default()
        };
        let mut builder = CommandBuilder::default();
        // The GPU skips the tap, the next frame runs no simulation tick.
        builder.queue(&tap, true, 0.0);
        builder.queue(&released, true, 8.0);
        let frame = builder.queue(&released, true, 16.0);
        assert_eq!(frame.aim_mode, AimMode::Pointer);
        assert_eq!(frame.pointer, tap.pointer);
        assert!(builder.command(&frame, 1.5, true).fire);
        assert!(!builder.command(&frame, 1.5, true).fire);
        assert_eq!(builder.queue(&released, true, 24.0), released);

        // A mouse still follows the cursor, and a pause drops aim and shot.
        builder.queue(&tap, true, 32.0);
        let mouse = InputFrame::default();
        assert_eq!(builder.queue(&mouse, true, 40.0), mouse);
        builder.clear();
        assert_eq!(builder.queue(&released, true, 48.0), released);
        assert!(!builder.command(&released, 0.0, true).fire);
    }

    #[test]
    fn a_queued_field_tap_fires_once_while_cancel_is_held() {
        let mut builder = CommandBuilder::default();
        let tap = InputFrame {
            fire: true,
            pointer: (0.5, -0.75),
            ..InputFrame::default()
        };
        builder.queue(&tap, true, 0.0);
        let cancelled = InputFrame {
            aim_mode: AimMode::Cancelled,
            ..InputFrame::default()
        };
        let mut frame = builder.queue(&cancelled, true, 16.0);
        assert!(frame.aim_mode.uses_pointer());
        assert_eq!(frame.pointer, tap.pointer);
        frame.fire = frame.fire_with_assist(0.0, || true);
        assert!(builder.command(&frame, 1.5, true).fire);
        assert!(!builder.command(&frame, 1.5, true).fire);
    }

    #[test]
    fn only_a_deliberate_shot_can_drop_spawn_protection() {
        let mut input = InputFrame::default();
        assert!(!input.fire_with_assist(0.01, || panic!("traced while protected")));
        assert!(input.fire_with_assist(0.0, || true));
        input.fire = true;
        assert!(input.fire_with_assist(2.0, || panic!("traced a manual shot")));
    }

    #[test]
    fn inactive_players_queue_nothing_and_the_wheel_is_throttled() {
        let wheel = InputFrame::from_slice(&packed(&[(slot::WHEEL_AMMO, 3.0), (slot::MINE, 1.0)]));
        let mut builder = CommandBuilder::default();
        builder.queue(&wheel, false, 0.0);
        assert_eq!(builder, CommandBuilder::default());
        builder.queue(&wheel, true, 1000.0);
        assert_eq!(
            builder.command(&wheel, 0.0, true).ammo_selection,
            Some(AmmoSelection::Step(1))
        );
        builder.queue(&wheel, true, 1050.0);
        assert!(builder.command(&wheel, 0.0, true).ammo_selection.is_none());
        builder.queue(&wheel, true, 1130.0);
        assert!(builder.command(&wheel, 0.0, true).ammo_selection.is_some());
        assert!(InputFrame::from_slice(&[f32::NAN]) == InputFrame::default());
    }
}
