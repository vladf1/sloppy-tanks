//! The desktop shell's screens, drawn with egui each frame from the engine's HUD
//! state (`src/game/ui.ts` and its parts). They never change the game themselves:
//! each returns the [`Action`]s the player chose, which the app applies.

pub mod backdrop;
pub mod hud;
pub mod icons;
pub mod menus;
pub mod nerd_stats;
pub mod paint;
pub mod recap;
pub mod respawn;
pub mod room_menu;
pub mod rooms;
pub mod setup;
pub mod theme;
pub mod touch;
pub mod unchanged;

use std::rc::Rc;

use sloppy_core::net::protocol::RoomSettings;
use sloppy_core::sim::{DamageCause, MatchPhase, SimEventType, Team, VehicleKind};
use sloppy_web::battle_report::PauseReport;
use sloppy_web::events::PendingEvent;
pub use sloppy_web::feedback::{DeathReport, ToastTone};
use sloppy_web::hud::{Hud, NameTag};

use crate::preferences::Preferences;
use crate::room_api::RoomSelection;

/// What the player asked for this frame.
#[derive(Clone, Debug, PartialEq)]
pub enum Action {
    /// GO on Battle Setup, or PLAY AGAIN.
    Start,
    Resume,
    Pause,
    EndBattle,
    /// BATTLE SETUP from the results or the pause menu: a fresh world.
    BattleSetup,
    /// The respawn card picked the next life's tank.
    NextTank(VehicleKind),
    SelectAmmo(u8),
    /// A phone's ammo key: the next stocked round.
    NextAmmo,
    ToggleView,
    ToggleFullscreen,
    OpenSettings,
    /// Settings saved: the preferences changed.
    SettingsSaved(Box<Preferences>),
    Quit,
    /// CREATE ROOM or JOIN ROOM on Battle Setup's Multiplayer tab.
    JoinRoom(Box<RoomSelection>),
    /// The host's START BATTLE or PLAY AGAIN.
    RoomStart,
    /// The host's END BATTLE.
    RoomEnd,
    /// LEAVE ROOM, or BATTLE SETUP from the room between battles.
    RoomLeave,
    /// TRY AGAIN, JOIN AGAIN or PLAY HERE once the connection ended.
    RoomRejoin,
    /// BATTLE SETUP once the connection ended, with the reason to show there.
    RoomSetup(String),
    /// RELOAD once the connection ended where only a new page recovers (a page's).
    Reload,
    /// Team (`None`: the side with fewer humans) and tank for the next battle.
    RoomChoose {
        team: Option<Team>,
        kind: VehicleKind,
    },
    /// The host's rules for the next battle.
    RoomRules(RoomSettings),
}

/// One line of the kill feed: the engine's row (`sloppy_web::feedback::FeedRow`), or a
/// room's notice in the killer's place.
#[derive(Clone, Debug)]
pub struct KillFeedEntry {
    /// The names shown: "YOU" for the viewer, "YARD" for nobody's ordnance.
    pub killer: String,
    pub victim: String,
    /// Each name's side: a team, or neutral for the yard.
    pub killer_team: Option<Team>,
    pub victim_team: Option<Team>,
    /// The names a room tags as bots.
    pub killer_bot: bool,
    pub victim_bot: bool,
    /// The damage cause, for the weapon icon between the names.
    pub cause: Option<DamageCause>,
    /// The viewer destroyed someone else.
    pub own_kill: bool,
    /// The viewer's own wreck.
    pub own_death: bool,
    /// Seconds it has shown.
    pub age: f64,
}

/// A notice over the field: the engine's toast, and how long it has shown.
#[derive(Clone, Debug)]
pub struct Toast {
    pub text: String,
    pub tone: ToastTone,
    /// Seconds it has shown, and how long it stays.
    pub age: f64,
    pub duration: f64,
}

/// Pause's two tabs.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum PauseTab {
    #[default]
    Battle,
    Controls,
}

pub use sloppy_web::feedback::{
    AMMO_NOTICE_SECONDS, DAMAGE_RING_SECONDS, FEED_LINES, FEED_SECONDS, HIT_FLASH_SECONDS,
    PICKUP_TOAST_SECONDS, TOAST_SECONDS,
};
/// The hull bar's ghost waits this long after a hit, then trails down over the next.
const HULL_GHOST_DELAY: f64 = 0.35;
const HULL_GHOST_SECONDS: f64 = 0.55;

/// A HUD's address and how many refills it had: which text written from a HUD is
/// current.
pub type HudKey = (usize, u64);

/// What the screens show besides the engine's HUD state: transient feedback the
/// events drive, and which dialog is open.
#[derive(Default)]
pub struct UiState {
    /// The engine's HUD as of its last refresh, shared so a frame's screens hold it
    /// while they change the rest of the state without copying it.
    pub hud: Option<Rc<Hud<'static>>>,
    /// How many times [`UiState::keep_hud`] refilled the HUD, which keeps its `Rc`: the
    /// screens' text written from it knows by this when to write itself again.
    pub hud_refreshes: u64,
    /// Pause's facts for the HUD they were written from ([`UiState::pause_report`]).
    pub pause_facts: Option<(HudKey, Rc<PauseReport>)>,
    pub kill_feed: Vec<KillFeedEntry>,
    pub toast: Option<Toast>,
    /// The latest ammunition notice and its age.
    pub ammo_notice: Option<(String, f64)>,
    /// Seconds since the player was hit, while the flash shows.
    pub hit_flash: Option<f64>,
    /// The clockwise screen angle of the latest damage and its age.
    pub damage_ring: Option<(f64, f64)>,
    /// The Settings dialog's draft, while it is open.
    pub settings_draft: Option<Preferences>,
    /// Battle Setup's working copy of the preferences, kept between frames so taking a
    /// fresh copy writes into it rather than allocating one.
    pub setup_prefs: Option<Preferences>,
    /// Battle Setup's status line (preparation progress, errors).
    pub status: String,
    /// The share of the arena's shaders loaded while the status line counts them.
    pub progress: Option<f32>,
    /// The arena for the chosen options is ready.
    pub ready: bool,
    /// GO was pressed and the round is about to start.
    pub starting: bool,
    pub show_nerd_stats: bool,
    /// The engine's latest Stats for nerds rows, while the nerd stats show, and when
    /// they were read (the engine's clock, milliseconds).
    pub stats: Option<Vec<sloppy_web::nerd_rows::StatsSection>>,
    pub stats_read_at: f64,
    /// Stats for nerds' sections the player opened or folded.
    pub nerd_sections: std::collections::BTreeMap<&'static str, bool>,
    /// First person is on (the cockpit compass shows).
    pub cockpit: bool,
    /// First person waits for a click on the arena to lock the cursor again (Esc freed
    /// it): the cockpit says how to take it back.
    pub aim_hint: bool,
    /// The hull's clockwise screen angle (the compass).
    pub hull_angle: f64,
    /// The player's tank on screen (NDC, y up), for the damage ring.
    pub viewer: Option<(f32, f32)>,
    /// The other players' names over their tanks in a room, this frame.
    pub name_tags: Vec<NameTag>,
    /// Battle Setup's Multiplayer tab: the room list and the join choices.
    pub rooms: rooms::RoomsState,
    /// The viewer's latest death, until the tank respawns.
    pub death: Option<DeathReport>,
    /// The respawn countdown's length when it started, so its ring drains to empty.
    pub respawn_total: f64,
    /// The hull share the bar's ghost shows, and how long it has waited to trail.
    pub hull_ghost: f64,
    pub hull_ghost_wait: f64,
    /// The longest mine cooldown seen, so the mine dial fills from empty.
    pub mine_total: f64,
    pub pause_tab: PauseTab,
    pub confirm_solo_end: bool,
    /// Settings were opened from the battle, which carries on when they close.
    pub resume_after_settings: bool,
    /// The Settings dialog showed last frame.
    pub settings_were_open: bool,
    /// The round the feedback belongs to.
    pub round: u32,
    /// The icons and tank renders, made on the first frame.
    pub art: Option<icons::Art>,
    /// The touch controls this frame, while any show on a touch screen.
    pub touch: Option<touch::TouchView>,
    /// Seconds the player's touch controls have shown since they last appeared, for the
    /// fire hint.
    pub touch_shown: f64,
}

/// What the app tells the screens about where things stand.
pub struct View<'a> {
    pub in_round: bool,
    pub phase: MatchPhase,
    pub prefs: &'a Preferences,
    /// The release and commit line under Battle Setup and in Settings.
    pub build: &'a str,
    /// Extra levels may be chosen (`--debug`).
    pub debug: bool,
    /// A multiplayer room: no single-player respawn choice.
    pub room: bool,
}

impl UiState {
    /// Advance the HUD's own timers by `dt` seconds.
    pub fn tick(&mut self, dt: f64) {
        for entry in &mut self.kill_feed {
            entry.age += dt;
        }
        self.kill_feed.retain(|entry| entry.age < FEED_SECONDS);
        if let Some(toast) = &mut self.toast {
            toast.age += dt;
        }
        if self
            .toast
            .as_ref()
            .is_some_and(|toast| toast.age > toast.duration)
        {
            self.toast = None;
        }
        if let Some((_, age)) = &mut self.ammo_notice {
            *age += dt;
        }
        if self
            .ammo_notice
            .as_ref()
            .is_some_and(|(_, age)| *age > AMMO_NOTICE_SECONDS)
        {
            self.ammo_notice = None;
        }
        if let Some(age) = &mut self.hit_flash {
            *age += dt;
        }
        if self.hit_flash.is_some_and(|age| age > HIT_FLASH_SECONDS) {
            self.hit_flash = None;
        }
        if let Some((_, age)) = &mut self.damage_ring {
            *age += dt;
        }
        if self
            .damage_ring
            .is_some_and(|(_, age)| age > DAMAGE_RING_SECONDS)
        {
            self.damage_ring = None;
        }
        self.trail_hull_ghost(dt);
        self.touch_shown = if self.touch.is_some_and(|touch| touch.acting) {
            self.touch_shown + dt
        } else {
            0.0
        };
        if let Some(hud) = &self.hud {
            let human = &hud.human;
            if !human.alive {
                self.respawn_total = self.respawn_total.max(human.respawn);
            }
            if human.mine_cooldown > 0.0 {
                self.mine_total = self.mine_total.max(human.mine_cooldown);
            }
        }
    }

    /// The ghost behind the hull bar trails it down after a hit; a repair moves it up
    /// at once (it sits under the bar, hidden).
    fn trail_hull_ghost(&mut self, dt: f64) {
        let Some(hud) = &self.hud else { return };
        let ratio = hud.human.health_ratio.clamp(0.0, 1.0);
        if ratio >= self.hull_ghost {
            self.hull_ghost = ratio;
            self.hull_ghost_wait = 0.0;
            return;
        }
        self.hull_ghost_wait += dt;
        if self.hull_ghost_wait > HULL_GHOST_DELAY {
            let step = dt / HULL_GHOST_SECONDS;
            self.hull_ghost = (self.hull_ghost - step).max(ratio);
        }
    }

    /// Show an engine event's feedback (`UI.event` in `ui.ts`): the kill feed row, toast
    /// and death report the engine attached, the ammunition notice, the hit flash and
    /// the damage ring.
    pub fn event(&mut self, pending: &PendingEvent) {
        let Some(hud) = &self.hud else { return };
        let alive = hud.human.alive;
        if self.round != hud.match_state.round {
            self.round = hud.match_state.round;
            self.reset_feedback();
        }
        let event = &pending.event;
        let feedback = &pending.feedback;
        if pending.own {
            match event.kind {
                SimEventType::Hurt => self.hit_flash = Some(0.0),
                SimEventType::Notice if alive => {
                    if let Some(label) = &event.label {
                        self.ammo_notice = Some((label.clone(), 0.0));
                    }
                }
                SimEventType::Respawn => {
                    self.death = None;
                    self.damage_ring = None;
                }
                _ => {}
            }
            if matches!(event.kind, SimEventType::Hurt | SimEventType::Death)
                && let Some(angle) = pending.damage_angle
            {
                self.damage_ring = Some((angle, 0.0));
            }
            if let Some(report) = &feedback.death_report {
                self.death = Some(report.clone());
                self.respawn_total = 0.0;
                self.ammo_notice = None;
            }
        }
        if let Some(toast) = &feedback.toast {
            self.toast = Some(Toast {
                text: toast.text.clone(),
                tone: toast.tone,
                age: 0.0,
                duration: if toast.tone == ToastTone::Pickup {
                    PICKUP_TOAST_SECONDS
                } else {
                    TOAST_SECONDS
                },
            });
        }
        if let Some(row) = &feedback.feed {
            let [killer, victim] = row.names.clone();
            self.push_feed(KillFeedEntry {
                killer,
                victim,
                killer_team: row.sides[0].team(),
                victim_team: row.sides[1].team(),
                killer_bot: row.bots[0],
                victim_bot: row.bots[1],
                cause: row.cause,
                own_kill: row.own_kill,
                own_death: row.own_death,
                age: 0.0,
            });
        }
    }

    /// Keep the engine's latest HUD, refilling the kept one in place: its rows and names
    /// reuse their text, so a refresh allocates nothing once they have grown. The screens
    /// hold their `Rc` clones only while they draw.
    pub fn keep_hud(&mut self, hud: Hud<'_>) {
        if let Some(kept) = &mut self.hud {
            Rc::make_mut(kept).refill(hud);
        } else {
            self.hud = Some(Rc::new(hud.into_owned()));
        }
        self.hud_refreshes += 1;
    }

    /// Which HUD `hud` is: the one kept, as of its latest refill.
    fn hud_key(&self, hud: &Rc<Hud<'static>>) -> HudKey {
        (Rc::as_ptr(hud) as usize, self.hud_refreshes)
    }

    /// Pause's facts for `hud`, written again only once the HUD changed.
    pub fn pause_report(&mut self, hud: &Rc<Hud<'static>>) -> Rc<PauseReport> {
        let key = self.hud_key(hud);
        match &self.pause_facts {
            Some((kept, report)) if *kept == key => Rc::clone(report),
            _ => {
                let report = Rc::new(sloppy_web::battle_report::pause_report(hud));
                self.pause_facts = Some((key, Rc::clone(&report)));
                report
            }
        }
    }

    /// Put a line on top of the kill feed, the newest first, and let the oldest go past
    /// its last line (`showFeed`).
    pub fn push_feed(&mut self, entry: KillFeedEntry) {
        self.kill_feed.insert(0, entry);
        self.kill_feed.truncate(FEED_LINES);
    }

    /// Whether the open Stats for nerds panel wants fresh rows now: at once when it
    /// opens, then every `REFRESH_MS`, as the page's panel refreshes.
    pub fn stats_due(&mut self, now: f64, debug: bool) -> bool {
        if !(self.show_nerd_stats && debug) {
            self.stats_read_at = f64::NEG_INFINITY;
            return false;
        }
        let due = now - self.stats_read_at >= sloppy_web::nerd_rows::REFRESH_MS;
        if due {
            self.stats_read_at = now;
        }
        due
    }

    /// Forget a round's feedback.
    pub fn reset_feedback(&mut self) {
        self.kill_feed.clear();
        self.toast = None;
        self.ammo_notice = None;
        self.hit_flash = None;
        self.damage_ring = None;
        self.death = None;
        self.respawn_total = 0.0;
        self.mine_total = 0.0;
        self.hull_ghost = 1.0;
        self.hull_ghost_wait = 0.0;
        self.pause_tab = PauseTab::Battle;
        self.confirm_solo_end = false;
    }
}

/// Draw every screen for this frame and return what the player chose.
pub fn draw(context: &egui::Context, state: &mut UiState, view: &View) -> Vec<Action> {
    let mut actions = Vec::new();
    let mut art = state.art.take().unwrap_or_else(|| icons::Art::new(context));
    art.refresh(context);
    if !view.in_round {
        setup::battle_setup(context, state, &art, view, &mut actions);
        state.rooms.remember_tab();
    } else {
        match view.phase {
            MatchPhase::Paused => menus::pause(context, state, &art, view, &mut actions),
            MatchPhase::Results => recap::results(context, state, &art, view, &mut actions),
            MatchPhase::Playing | MatchPhase::Ready => {
                hud::hud(context, state, &art, view, &mut actions);
            }
        }
    }
    if state.settings_draft.is_some() {
        menus::settings(context, state, &art, view, &mut actions);
    }
    state.art = Some(art);
    let settings_open = state.settings_draft.is_some();
    if state.settings_were_open && !settings_open && state.resume_after_settings {
        // Settings opened from the battle's toolbar paused it; closing them, however
        // they closed, carries it on.
        state.resume_after_settings = false;
        if view.in_round && view.phase == MatchPhase::Paused {
            actions.push(Action::Resume);
        }
    }
    state.settings_were_open = settings_open;
    if state.show_nerd_stats && view.debug {
        nerd_stats::panel(context, state);
    } else if view.debug && view.in_round {
        nerd_stats::link(context, state);
    }
    actions
}

#[cfg(test)]
mod frame_cost;
#[cfg(test)]
mod snapshots;

#[cfg(test)]
mod tests {
    use super::*;

    fn menu_text(settings: bool) -> String {
        fn collect(shape: &egui::Shape, text: &mut String) {
            match shape {
                egui::Shape::Text(shape) => {
                    text.push_str(&shape.galley.job.text);
                    text.push('\n');
                }
                egui::Shape::Vec(shapes) => {
                    for shape in shapes {
                        collect(shape, text);
                    }
                }
                _ => {}
            }
        }
        let context = egui::Context::default();
        theme::install(&context);
        let prefs = Preferences::default();
        let mut state = UiState {
            ready: true,
            settings_draft: settings.then(|| prefs.clone()),
            ..UiState::default()
        };
        let view = View {
            prefs: &prefs,
            in_round: false,
            phase: MatchPhase::Ready,
            build: "test",
            debug: false,
            room: false,
        };
        let mut text = String::new();
        for _ in 0..3 {
            let mut output = context.run_pass(
                egui::RawInput {
                    screen_rect: Some(egui::Rect::from_min_size(
                        egui::Pos2::ZERO,
                        egui::vec2(1280.0, 800.0),
                    )),
                    ..Default::default()
                },
                |context| {
                    draw(context, &mut state, &view);
                },
            );
            // This CPU layout check has no GPU texture consumer.
            output.textures_delta.clear();
            text.clear();
            for shape in &output.shapes {
                collect(&shape.shape, &mut text);
            }
        }
        text
    }

    #[test]
    fn setup_offers_both_play_tabs() {
        let text = menu_text(false);
        assert!(text.contains("MAP"));
        assert!(text.contains("SINGLE PLAYER"));
        assert!(text.contains("MULTIPLAYER"));
    }

    #[test]
    fn store_settings_omit_the_developer_section() {
        let text = menu_text(true);
        assert!(text.contains("ABOUT"));
        assert_eq!(text.contains("DEVELOPER"), !cfg!(feature = "app-store"));
        assert_eq!(text.contains("Debug tools"), !cfg!(feature = "app-store"));
    }

    /// Whether the menus hide `point`: some triangle over it is opaque at every corner.
    fn hidden(shapes: &[egui::epaint::ClippedShape], point: egui::Pos2) -> bool {
        let side = |a: egui::Pos2, b: egui::Pos2| {
            (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
        };
        shapes.iter().any(|clipped| {
            let egui::Shape::Mesh(mesh) = &clipped.shape else {
                return false;
            };
            clipped.clip_rect.contains(point)
                && mesh.texture_id == egui::TextureId::default()
                && mesh.indices.as_chunks::<3>().0.iter().any(|triangle| {
                    let corners = triangle.map(|index| &mesh.vertices[index as usize]);
                    let [a, b, c] = corners.map(|corner| corner.pos);
                    let sides = [side(a, b), side(b, c), side(c, a)];
                    corners.iter().all(|corner| corner.color.is_opaque())
                        && (sides.iter().all(|&side| side >= 0.0)
                            || sides.iter().all(|&side| side <= 0.0))
                })
        })
    }

    /// The renderer leaves the arena out of Battle Setup's frames
    /// (`Renderer::set_scene_covered`), so the menu must hide all of the window, from its
    /// first frame and under Settings too.
    #[test]
    fn battle_setup_covers_the_whole_window() {
        let context = egui::Context::default();
        theme::install(&context);
        let prefs = Preferences::default();
        let view = View {
            prefs: &prefs,
            in_round: false,
            phase: MatchPhase::Ready,
            build: "test",
            debug: false,
            room: false,
        };
        let mut state = UiState::default();
        for (width, height) in [(1280.0, 800.0), (3840.0, 2160.0), (390.0, 844.0)] {
            let window = egui::Rect::from_min_size(egui::Pos2::ZERO, egui::vec2(width, height));
            for settings in [false, true] {
                state.settings_draft = settings.then(|| prefs.clone());
                let input = egui::RawInput {
                    screen_rect: Some(window),
                    ..Default::default()
                };
                let mut output = context.run_pass(input, |context| {
                    draw(context, &mut state, &view);
                });
                output.textures_delta.clear();
                for (across, down) in (0..25).map(|spot| (spot % 5, spot / 5)) {
                    let point =
                        window.lerp_inside(egui::vec2(across as f32 / 4.0, down as f32 / 4.0));
                    assert!(
                        hidden(&output.shapes, point),
                        "{point:?} of {window:?} shows through, Settings {settings}"
                    );
                }
            }
        }
    }

    fn line(name: &str) -> KillFeedEntry {
        KillFeedEntry {
            killer: name.to_owned(),
            victim: String::new(),
            killer_team: None,
            victim_team: None,
            killer_bot: false,
            victim_bot: false,
            cause: None,
            own_kill: false,
            own_death: false,
            age: 0.0,
        }
    }

    #[test]
    fn the_newest_feed_line_is_on_top_and_the_oldest_leaves() {
        let mut state = UiState::default();
        for name in ["first", "second", "third", "arrival"] {
            state.push_feed(line(name));
        }
        let names: Vec<&str> = state
            .kill_feed
            .iter()
            .map(|entry| entry.killer.as_str())
            .collect();
        assert_eq!(names, ["arrival", "third", "second"]);
    }
}
