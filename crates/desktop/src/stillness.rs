//! When a still screen stops drawing. Single player's pause and battle report change
//! only when the player does something, so once their picture has settled the shell
//! draws no more frames until something wakes it: an input or window event, a change
//! the shell makes itself ([`Stillness::wake`]), a repaint egui asked for, or work that
//! ends outside the event loop ([`wake_loop`]). While it waits, a timer runs the
//! session's upkeep (the music, a lost GPU), which draws nothing. The arena behind the
//! dialog (water, flags, smoke) holds still meanwhile.

use std::cell::RefCell;
use std::time::Duration;

use web_time::Instant;
use winit::event_loop::EventLoopProxy;

/// Frames in a row that must draw the same menus before the screen rests. They cover a
/// HUD refresh, which is what fills the battle report in, and a changed size, graphics
/// setting or backdrop blur, which show a frame after they are set.
const SETTLED_FRAMES: u32 = 8;
const _: () = assert!(SETTLED_FRAMES as u64 > sloppy_web::HUD_UPDATE_EVERY_FRAMES);
/// How often a resting session's upkeep runs.
const UPKEEP: Duration = Duration::from_millis(250);

/// What one frame says about the next.
#[derive(Clone, Copy, Debug)]
pub struct Drawn {
    /// Nothing but the player changes this screen, and nothing it shows is still on its
    /// way.
    pub still: bool,
    /// The engine drew the frame and the window took it, rather than it being skipped
    /// while the GPU caught up.
    pub shown: bool,
    /// The menus drew exactly what they drew the frame before.
    pub same_menus: bool,
    /// How long until egui wants another frame (`Duration::MAX`: until an event).
    pub repaint_after: Duration,
}

/// What to do now that the event loop has nothing left to handle.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Next {
    Draw,
    /// Draw nothing before `until`; run the upkeep first when it is due.
    Rest {
        until: Instant,
        upkeep: bool,
    },
}

/// Whether the screen has settled, and when it next needs the shell.
#[derive(Debug, Default)]
pub struct Stillness {
    settled: u32,
    repaint_at: Option<Instant>,
    upkeep_at: Option<Instant>,
    rested: bool,
}

impl Stillness {
    /// Something may have changed the screen: draw until it settles again.
    pub fn wake(&mut self) {
        self.settled = 0;
    }

    /// Take in a frame drawn at `now`.
    pub fn drew(&mut self, drawn: Drawn, now: Instant) {
        self.upkeep_at = now.checked_add(UPKEEP);
        if !drawn.still || (drawn.shown && !(drawn.same_menus && !drawn.repaint_after.is_zero())) {
            self.settled = 0;
        } else if drawn.shown {
            self.settled = self.settled.saturating_add(1);
        }
        self.repaint_at = now.checked_add(drawn.repaint_after);
    }

    /// Whether to draw at `now` or how long to wait.
    pub fn next(&mut self, now: Instant) -> Next {
        let due = |at: Option<Instant>| at.is_some_and(|at| at <= now);
        if self.settled < SETTLED_FRAMES || due(self.repaint_at) {
            return Next::Draw;
        }
        self.rested = true;
        let upkeep = due(self.upkeep_at);
        let next_upkeep = self.upkeep_at.filter(|_| !upkeep).unwrap_or(now + UPKEEP);
        self.upkeep_at = Some(next_upkeep);
        Next::Rest {
            until: self
                .repaint_at
                .map_or(next_upkeep, |at| at.min(next_upkeep)),
            upkeep,
        }
    }

    /// Whether the screen rested since the last frame, asked as the next one starts.
    pub fn take_rested(&mut self) -> bool {
        std::mem::take(&mut self.rested)
    }
}

thread_local! {
    static LOOP: RefCell<Option<EventLoopProxy<()>>> = const { RefCell::new(None) };
}

/// Let [`wake_loop`] reach the event loop.
pub fn listen(proxy: EventLoopProxy<()>) {
    LOOP.set(Some(proxy));
}

/// Wake the main thread's event loop from outside it, as an input event would: an iPad's
/// keyboard, which winit does not hear, and a check's calls on the automation hook.
#[cfg_attr(not(any(target_os = "ios", target_arch = "wasm32")), allow(dead_code))]
pub fn wake_loop() {
    LOOP.with_borrow(|proxy| {
        if let Some(proxy) = proxy {
            let _ = proxy.send_event(());
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    const FRAME: Duration = Duration::from_millis(16);
    const CALM: Drawn = Drawn {
        still: true,
        shown: true,
        same_menus: true,
        repaint_after: Duration::MAX,
    };

    /// Draw `drawn` frame after frame from `now` while asked to, up to `limit`; returns
    /// how many were drawn and the time after them.
    fn draw(
        stillness: &mut Stillness,
        drawn: Drawn,
        mut now: Instant,
        limit: u32,
    ) -> (u32, Instant) {
        let mut frames = 0;
        while frames < limit && stillness.next(now) == Next::Draw {
            stillness.drew(drawn, now);
            frames += 1;
            now += FRAME;
        }
        (frames, now)
    }

    #[test]
    fn a_settled_pause_rests_and_an_event_draws_it_again() {
        let mut stillness = Stillness::default();
        let (frames, now) = draw(&mut stillness, CALM, Instant::now(), 100);
        assert_eq!(frames, SETTLED_FRAMES);
        assert!(stillness.take_rested());
        assert!(!stillness.take_rested());
        stillness.wake();
        assert_eq!(stillness.next(now), Next::Draw);
        assert_eq!(draw(&mut stillness, CALM, now, 100).0, SETTLED_FRAMES);
    }

    #[test]
    fn a_screen_that_moves_or_waits_for_something_never_rests() {
        for moving in [
            // A battle, a room, or a texture still downloading.
            Drawn {
                still: false,
                ..CALM
            },
            // A menu that counts up or fades by itself.
            Drawn {
                same_menus: false,
                ..CALM
            },
            // An animation egui runs.
            Drawn {
                repaint_after: Duration::ZERO,
                ..CALM
            },
            // Frames the GPU had no room for, or that the window did not take.
            Drawn {
                shown: false,
                ..CALM
            },
        ] {
            let mut stillness = Stillness::default();
            let (frames, _) = draw(&mut stillness, moving, Instant::now(), 100);
            assert_eq!(frames, 100, "{moving:?}");
            assert!(!stillness.take_rested());
        }
    }

    #[test]
    fn one_change_starts_the_settling_over_and_a_skipped_frame_does_not() {
        let mut stillness = Stillness::default();
        let (_, now) = draw(&mut stillness, CALM, Instant::now(), SETTLED_FRAMES - 1);
        let skipped = Drawn {
            shown: false,
            same_menus: false,
            ..CALM
        };
        stillness.drew(skipped, now);
        assert_eq!(stillness.next(now), Next::Draw);
        stillness.drew(CALM, now);
        assert_ne!(stillness.next(now), Next::Draw);
        // A menu that changed, and an animation of egui's that has drawn no change yet.
        for change in [
            Drawn {
                same_menus: false,
                ..CALM
            },
            Drawn {
                repaint_after: Duration::ZERO,
                ..CALM
            },
        ] {
            stillness.drew(change, now);
            assert_eq!(draw(&mut stillness, CALM, now, 100).0, SETTLED_FRAMES);
        }
    }

    #[test]
    fn the_upkeep_keeps_its_time_however_often_the_loop_wakes() {
        let mut stillness = Stillness::default();
        let start = Instant::now();
        let (_, now) = draw(&mut stillness, CALM, start, 100);
        let last = now - FRAME;
        // The pointer moving outside the window wakes the loop and changes nothing.
        for wait in [0, 50, 200] {
            assert_eq!(
                stillness.next(now + Duration::from_millis(wait)),
                Next::Rest {
                    until: last + UPKEEP,
                    upkeep: false,
                }
            );
        }
        let due = last + UPKEEP;
        let rest = |upkeep| Next::Rest {
            until: due + UPKEEP,
            upkeep,
        };
        assert_eq!(stillness.next(due), rest(true));
        assert_eq!(stillness.next(due), rest(false));
    }

    #[test]
    fn a_repaint_egui_asked_for_later_is_drawn_on_time() {
        let blink = Duration::from_millis(100);
        let mut stillness = Stillness::default();
        let caret = Drawn {
            repaint_after: blink,
            ..CALM
        };
        let (_, now) = draw(&mut stillness, caret, Instant::now(), 100);
        let due = now - FRAME + blink;
        assert_eq!(
            stillness.next(now),
            Next::Rest {
                until: due,
                upkeep: false,
            }
        );
        assert_eq!(stillness.next(due), Next::Draw);
    }
}
