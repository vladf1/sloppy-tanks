//! The browser's multiplayer session as a transport-free state machine: the logic of
//! `src/net/connection.ts` and `src/net/client.ts` without WebSockets, timers, storage or
//! the DOM.
//!
//! # Driving it (for the web bindings)
//!
//! The page keeps one [`NetworkClient`] per room page and forwards everything with its
//! `performance.now()` clock in milliseconds:
//!
//! 1. [`NetworkClient::new`] with the server address, room code and any seat saved in
//!    `sessionStorage`; then [`connect`](NetworkClient::connect) with the player's
//!    [`JoinChoice`].
//! 2. After every call, drain [`take_actions`](NetworkClient::take_actions) and perform
//!    them in order: [`ClientAction::OpenSocket`] creates a WebSocket (remember its
//!    `socket` id), `Send` writes text to that socket, `CloseSocket` closes it, and
//!    `SaveSeat`/`ForgetSeat` update `sessionStorage`. Before a `Send`, a socket whose
//!    `bufferedAmount` exceeds 16 KiB should be closed instead (as the TypeScript did).
//! 3. Forward socket events: [`socket_opened`](NetworkClient::socket_opened),
//!    [`socket_message`](NetworkClient::socket_message) for text frames,
//!    [`socket_binary`](NetworkClient::socket_binary) for binary ones (game state),
//!    [`socket_closed`](NetworkClient::socket_closed) with the close code. Events for a
//!    socket id that is no longer current are ignored.
//! 4. Call [`poll`](NetworkClient::poll) at least every 250 ms (a `setInterval` or each
//!    animation frame): it runs the 1 s heartbeat, gives up a socket that has gone quiet,
//!    and runs the reconnect backoff and the dev delay. A `CloseSocket` action's socket is
//!    already forgotten: its close event may take a minute on a dead path, or never come.
//! 5. Each animation frame, call [`frame`](NetworkClient::frame) with the local controls
//!    ([`LocalInput`]). It returns the [`RenderState`] to draw (the same type local play
//!    draws) and the events whose display time arrived, and sends input at the browser's
//!    cadence. `None` means nothing new to draw (arena not ready, hidden page).
//! 6. Drain [`take_notices`](NetworkClient::take_notices) for the UI: status lines,
//!    notices, the lobby, round results, the end of the connection, and two requests to
//!    the renderer: [`ClientNotice::PrepareArena`] (build and warm the arena for
//!    [`arena_state`](NetworkClient::arena_state), then call
//!    [`arena_prepared`](NetworkClient::arena_prepared) or
//!    [`arena_failed`](NetworkClient::arena_failed)) and [`ClientNotice::ShowBaseline`]
//!    (rebuild models for [`display`](NetworkClient::display), draw the first frames, then
//!    call [`baseline_shown`](NetworkClient::baseline_shown)). `ClearInput` asks the page to
//!    drop held keys and clicks; `Reveal` means the room page may replace Battle Setup.
//! 7. Menu buttons map to [`choose`](NetworkClient::choose),
//!    [`settings`](NetworkClient::settings), [`start`](NetworkClient::start),
//!    [`pause`](NetworkClient::pause), [`resume`](NetworkClient::resume),
//!    [`end`](NetworkClient::end), [`rejoin`](NetworkClient::rejoin),
//!    [`leave`](NetworkClient::leave) and [`select_ammo`](NetworkClient::select_ammo);
//!    page visibility to [`set_hidden`](NetworkClient::set_hidden), `pagehide` to
//!    [`stop`](NetworkClient::stop).

use std::collections::VecDeque;

use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::feel_readings::{FeelReadings, ShellEnd};
use super::fixed_step_clock::SIMULATION_STEP_MS;
use super::hull_prediction::{
    CorrectionCause, CorrectionStats, HOLD_TICKS, HeldPose, HostUpdate, HullPrediction,
    PredictedInput,
};
use super::input_cadence::InputCadence;
use super::json;
use super::match_host::MAX_UNACKNOWLEDGED_TICKS;
use super::network_timeline::{Dodger, NetworkTimeline, TRAIL_TICKS};
use super::own_shots::{Firing, OwnShots};
use super::player_controls::{
    Ack, Action, Aim, ControlInput, INPUT_LEASE_MS, MAX_QUEUED_ACTIONS, encode_input,
};
use super::prediction::Moved;
use super::protocol::{
    CONTENT_VERSION, Control, JOIN_TIMEOUT_MS, JoinChoice, Lobby, MAX_BATCH_FRAMES, MAX_ROOM_MS,
    MAX_SERVER_MESSAGE_BYTES, Message, PROTOCOL_VERSION, ROOM_IDLE_MS, RoomPhase, RoomSettings,
    client_message,
};
use super::replication::{
    BinaryMessage, SeatReference, StateMirror, TimedEvent, read_binary_message,
};
use super::schema::{ReadResult, id, parse_record, string, text_length};
use super::transport_delay::{DelaySettings, TransportDelay};
use crate::sim::ammunition::{equipped_weapon_for, has_ammo_for, step_ammo};
use crate::sim::math::{Point3, Random, Vec2, angle_delta};
use crate::sim::render_state::RenderState;
use crate::sim::shooter_rewind::{MAX_REWIND_TICKS, present_share};
use crate::sim::types::{
    AmmoSelection, Driver, Match, MatchPhase, SimEvent, SimEventType, Team, VehicleKind, Weapon,
};
use crate::sim::veterancy::rank_stats;
use crate::sim::weapons::fire_interval;

const RECONNECT_WINDOW_MS: f64 = 30_000.0;
/// A shell impact this near a tank the viewer hurt (metres) may be the hit: its hull's
/// reach plus how far it moved in the longest rewind.
const OWN_HIT_REACH: f64 = 6.0;
/// Drawn hull poses kept for incoming players' shells, one a frame at most.
const MAX_HULL_TRAIL: usize = 64;
/// A shell that hurt the viewer ended this close (metres) to the hull's centre: a direct
/// hit at its hit box, or a rocket's blast nearby, which the feel readings tell apart.
const INCOMING_SHELL_REACH: f64 = 6.0;
const HEARTBEAT_MS: f64 = 1000.0;
/// A socket quiet for this long is given up where only pings keep it busy (a lobby, a
/// hidden page, an arena being built) or before its welcome.
const SILENCE_MS: f64 = 10_000.0;
/// The same while a battle streams a snapshot every tick. The host drops a connection
/// this far behind on acknowledging ticks, and the client cannot have acknowledged a tick
/// after the last it heard: past this the host has given the socket up already, so
/// replacing it loses nothing, while a shorter stall still heals by itself.
const STREAM_SILENCE_MS: f64 = MAX_UNACKNOWLEDGED_TICKS as f64 * SIMULATION_STEP_MS;
/// The most one poll adds to a socket's silence. A page that was suspended, throttled or
/// busy could not have heard its messages, which it reads only after waking.
const MAX_SILENCE_STEP_MS: f64 = 2.0 * POLL_MS;
/// The first retry waits a random part of this, so clients that one server fault dropped
/// together do not return in the same instant. The next waits it whole, and each later one
/// twice as long as the last, up to [`MAX_RETRY_MS`].
const FIRST_RETRY_MS: f64 = 500.0;
const MAX_RETRY_MS: f64 = 5000.0;
/// Those later waits are longer or shorter by up to this share.
const RETRY_JITTER: f64 = 0.25;
/// A bot-driven seat asks for its tank back at most this often.
const RESUME_RETRY_MS: f64 = 1000.0;
/// A snapshot batch arriving this long after the previous one counts as late in the
/// network statistics: a stall players see, far past any batch interval (several batches
/// were held up), and the same threshold whatever the send rate.
const LATE_BATCH_MS: f64 = 150.0;
const MAX_FRAME_SECONDS: f64 = 0.1;
/// An explosion this close to the viewer's hull may have pushed it, metres; blast radii
/// are a few metres.
const BLAST_REACH: f64 = 8.0;
/// A crate or piece of debris at rest this close to where the delayed display has it
/// goes back to the display (metres).
const HANDBACK_DISTANCE: f64 = 0.02;

/// Why a connection stopped retrying. Each cause offers its own way back into a game.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EndCause {
    /// The server stayed unreachable for the whole reconnect window.
    Lost,
    /// The room itself is gone: a server restart, a time limit or a server fault.
    RoomEnded,
    /// The server let the seat go; joining again takes a new one.
    SeatExpired,
    /// The same seat connected from another tab, which now drives the tank.
    OtherTab,
    /// This page and the server run different game versions.
    Outdated,
    Rejected,
}

impl EndCause {
    pub fn as_str(self) -> &'static str {
        match self {
            EndCause::Lost => "lost",
            EndCause::RoomEnded => "room-ended",
            EndCause::SeatExpired => "seat-expired",
            EndCause::OtherTab => "other-tab",
            EndCause::Outdated => "outdated",
            EndCause::Rejected => "rejected",
        }
    }
}

/// Server `room-reset` reasons, in words a player can act on.
pub fn room_end_text(reason: &str) -> String {
    match reason {
        "server-restart" => "The game server restarted, which closed every room.".into(),
        "expired" => format!(
            "Rooms close after {} hours, or after {} idle minutes between battles.",
            MAX_ROOM_MS / 3_600_000,
            ROOM_IDLE_MS / 60_000
        ),
        "overload" => "The game server fell behind and had to close this room.".into(),
        "simulation-error" => "The battle hit a server error and the room closed.".into(),
        _ => "The room was closed.".into(),
    }
}

/// The longest a shell may leave between [`NetworkClient::poll`] calls, in milliseconds:
/// the heartbeat, reconnect backoff and development delay run on it.
pub const POLL_MS: f64 = 250.0;
/// A socket this far behind on sends (the page's `bufferedAmount`) is closed and
/// reconnected instead of sent to.
pub const MAX_BUFFERED_BYTES: usize = 16_384;

/// Fatal server error codes that are not a plain rejection.
fn fatal_cause(code: Option<&str>) -> EndCause {
    match code {
        Some("incompatible") => EndCause::Outdated,
        Some("seat-expired") => EndCause::SeatExpired,
        Some("expired") | Some("room-gone") => EndCause::RoomEnded,
        _ => EndCause::Rejected,
    }
}

/// What the page must do with sockets and storage, in order. Serializes as the page reads
/// it: `{"type": "open", "socket", "url"}`, `send`, `close`, `saveSeat`, `forgetSeat`.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
pub enum ClientAction {
    /// Open a WebSocket to `url` and report its events with this `socket` id.
    #[serde(rename = "open")]
    OpenSocket {
        socket: u32,
        url: String,
    },
    Send {
        socket: u32,
        text: String,
    },
    #[serde(rename = "close")]
    CloseSocket {
        socket: u32,
    },
    /// Keep the seat for a reload (`sessionStorage`, keyed by server and room).
    SaveSeat {
        token: String,
        room_epoch: String,
    },
    ForgetSeat,
}

/// UI and renderer notifications, in order.
#[derive(Clone, Debug, PartialEq)]
pub enum ClientNotice {
    /// Progress while (re)connecting; `connected` once the seat is back.
    Status {
        text: String,
        connected: bool,
    },
    /// A server answer to the player's last request, such as a full team.
    Notice(String),
    /// The connection gave up and will not retry on its own.
    Ended {
        cause: EndCause,
        text: String,
    },
    Lobby(Lobby),
    /// The finished round as the viewer's tank played it; precedes its results lobby.
    Result {
        outcome: Match,
        team: Team,
    },
    /// A new room instance or round: clear the kill feed and damage indicators.
    ResetFeedback,
    /// Drop held keys, clicks and pending ammo choices.
    ClearInput,
    /// The room page may replace Battle Setup.
    Reveal,
    /// Build and warm the arena for [`NetworkClient::arena_state`], then call
    /// [`NetworkClient::arena_prepared`].
    PrepareArena {
        round_id: u64,
        room_epoch: String,
    },
    /// Rebuild models for [`NetworkClient::display`] and draw the first frames, then call
    /// [`NetworkClient::baseline_shown`].
    ShowBaseline {
        baseline: u32,
    },
}

/// A seat kept across reloads.
#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SavedSeat {
    pub token: String,
    pub room_epoch: String,
}

pub struct ClientConfig {
    /// The server's WebSocket origin, such as `ws://127.0.0.1:8787`.
    pub server_url: String,
    pub room: String,
    pub saved_seat: Option<SavedSeat>,
    /// Development transport delay (`?latency=&jitter=&stall=`).
    pub delay: Option<DelaySettings>,
    /// Seeds the delay's jitter.
    pub seed: u32,
    /// Draw shells coming at the viewer toward its present ("dodger first", the
    /// default); off draws them on the display clock alone (`?dodge=0`).
    pub dodger_first: bool,
    /// The host judges this player's shells against the tanks where its screen showed
    /// them ("shooter first", the default), and its own shells stay in the present; off
    /// sends no view delay and eases own shells onto the display clock (`?shooter=0`).
    pub shooter_first: bool,
}

/// The local controls for one frame, after the page resolved the camera and pointer.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct LocalInput {
    pub move_x: f64,
    pub move_z: f64,
    pub fire: bool,
    /// A mine click this frame (one-shot).
    pub mine: bool,
    /// An ammo key, wheel step or button this frame (one-shot).
    pub ammo_selection: Option<AmmoSelection>,
    /// Turret angle for immediate display (radians around Y).
    pub aim_angle: f64,
    /// The world point under the pointer, sent instead of the angle when set (not in first
    /// person or touch aiming).
    pub aim_point: Option<(f64, f64)>,
}

/// One displayed event with the viewer-relative flags presentation and audio need.
#[derive(Clone, Debug, PartialEq)]
pub struct FrameEvent {
    pub event: SimEvent,
    /// The viewer hurt or killed an enemy.
    pub player_hit: bool,
    /// The event is about the viewer's own tank.
    pub own: bool,
}

/// What to draw this frame.
pub struct ClientFrame<'a> {
    pub state: &'a RenderState,
    /// The frame's events, in a buffer the client keeps: take them with `drain(..)`.
    pub events: &'a mut Vec<FrameEvent>,
    /// Seconds since the previous frame, capped at 0.1.
    pub dt: f64,
}

/// Rows for the network statistics overlay.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct NetworkStats {
    pub rtt_ms: f64,
    /// Full states and snapshot batches received this page session.
    pub received_updates: u64,
    pub snapshot_age_ms: f64,
    pub buffer_ms: f64,
    pub margin_ms: f64,
    pub underrun: f64,
    pub server_tick: u64,
    pub input_seq: i64,
    pub input_ack: i64,
    pub connected: bool,
    /// Snapshot batches that arrived over [`LATE_BATCH_MS`] after the previous one: the
    /// stream stalled in transit (TCP holds every later message while it resends a lost
    /// one) or the page itself froze.
    pub late_batches: u64,
    /// The longest wait between consecutive batches this page session.
    pub longest_batch_gap_ms: f64,
    /// How far the own hull's prediction runs ahead of the newest host tick.
    pub prediction_lead_ms: f64,
    /// Snapshots that corrected a continuing prediction, the corrections' total and
    /// largest distance, their distance per second of prediction, and the 95th percentile
    /// of recent ones (metres).
    pub corrections: u64,
    pub correction_total_m: f64,
    pub correction_max_m: f64,
    pub correction_m_per_s: f64,
    pub correction_p95_m: f64,
    /// Acknowledged input changes, and those that reached the host after their tick.
    pub input_starts: u64,
    pub late_input_starts: u64,
    /// Noticeable corrections by cause: count and metres per second of prediction, in
    /// [`CorrectionCause::ALL`] order.
    pub correction_causes: [(u64, f64); CorrectionCause::ALL.len()],
    /// Of the snapshots counted in `corrections`, those that confirmed the prediction so
    /// it ran on without a replay.
    pub confirmed_snapshots: u64,
    /// Enemy shells drawn striking the predicted hull that the host flew past instead.
    pub phantom_strikes: u64,
}

struct Socket {
    id: u32,
    open: bool,
}

/// The viewer's gun as the newest snapshot has it, with the pending ammo choice.
#[derive(Clone, Copy, Debug)]
struct Gun {
    kind: VehicleKind,
    weapon: Weapon,
    team: Team,
    /// Seconds between shots.
    interval: f64,
    /// Each shell's damage, with the viewer's rank.
    damage: f64,
}

/// The weapon the player chose, until the display shows what the host made of it: a step
/// taken meanwhile counts from it.
#[derive(Clone, Copy)]
struct PendingWeapon {
    weapon: Weapon,
    /// The input that carries it.
    seq: i64,
    /// The host's tick that has the choice applied, once the host acknowledged the input.
    settled_tick: Option<u64>,
}

pub struct NetworkClient {
    config: ClientConfig,
    // Connection (connection.ts).
    pub room_epoch: String,
    pub round_id: u64,
    pub player_id: String,
    pub observed_tick: u64,
    pub rtt_ms: f64,
    pub connected: bool,
    /// Set once the connection gives up or leaves; until then it retries on its own.
    pub stopped: bool,
    token: Option<String>,
    socket: Option<Socket>,
    next_socket: u32,
    retry_at: Option<f64>,
    heartbeat_at: Option<f64>,
    opened_at: f64,
    retry_started: Option<f64>,
    attempt: u32,
    /// How long the current socket has been quiet while the client was running to hear it,
    /// and until when that is counted.
    quiet_ms: f64,
    quiet_until: f64,
    retry_random: Random,
    choice: Option<JoinChoice>,
    selected_choice: Option<JoinChoice>,
    delay: Option<TransportDelay>,
    // Game state (client.ts).
    mirror: StateMirror,
    timeline: NetworkTimeline,
    /// The viewer's drawn hull over the last frames: predicted present, position, heading.
    hull_trail: VecDeque<(f64, Vec2, f64, f64)>,
    control: Option<Control>,
    display: Option<RenderState>,
    ready_round: u64,
    preparing: bool,
    has_arena: bool,
    active: bool,
    seq: i64,
    pending: Vec<Action>,
    /// The bearing and time of a trigger press waiting for a send slot.
    pending_fire: Option<(Aim, f64)>,
    pending_weapon: Option<PendingWeapon>,
    requested_ammo: Option<Weapon>,
    last_frame_ms: Option<f64>,
    cadence: InputCadence,
    requested_full: bool,
    last_resume_ms: f64,
    phase: RoomPhase,
    lobby: Option<Lobby>,
    menu: bool,
    hidden: bool,
    joining: bool,
    baselines: u32,
    received_updates: u64,
    last_snapshot_ms: f64,
    /// When the stream's previous full state or batch arrived; `None` while no stream is
    /// expected (hidden page, closed socket).
    last_batch_ms: Option<f64>,
    late_batches: u64,
    longest_batch_gap_ms: f64,
    applied_input: i64,
    prediction: HullPrediction,
    /// The newest batch's hull and when it arrived, for prediction to restart from on the
    /// next drawn frame: batches arriving together restart it once.
    pending_hull: Option<(HostUpdate, f64)>,
    /// Set when a frame was drawn while batches waited for their seat message, so it
    /// found no hull to restart from: the next batch then restarts from that seat
    /// message's hull before replacing its scene, rather than dropping it.
    drawn_awaiting_seat: bool,
    /// What the connection's seat messages are read against; the welcome and every
    /// baseline start it again, as the host does.
    seat_reference: SeatReference,
    /// The newest batch's tick, which the seat message after it describes the hull at.
    seat_tick: u64,
    /// Set when batches since the last seat message reached the timeline: whether they
    /// carried a blast near the viewer or a hit on it.
    unacknowledged: Option<bool>,
    /// Where those batches' explosions went off: near the hull, they may have pushed it.
    explosions: Vec<Vec2>,
    /// The newest received scene, refilled for prediction.
    prediction_scene: RenderState,
    /// The predicted bodies held this frame, kept between frames.
    held_poses: Vec<HeldPose>,
    /// The events the display reached this frame, and the same with the viewer's flags,
    /// buffers kept between frames.
    displayed: Vec<SimEvent>,
    frame_events: Vec<FrameEvent>,
    pub feel: FeelReadings,
    /// The viewer's shots, drawn from the frame they are fired.
    pub own_shots: OwnShots,
    actions: Vec<ClientAction>,
    notices: Vec<ClientNotice>,
}

impl NetworkClient {
    pub fn new(config: ClientConfig) -> Self {
        let (token, room_epoch) = match &config.saved_seat {
            Some(seat) => (Some(seat.token.clone()), seat.room_epoch.clone()),
            None => (None, String::new()),
        };
        let retry_random = Random::new(f64::from(config.seed));
        Self {
            config,
            room_epoch,
            round_id: 0,
            player_id: String::new(),
            observed_tick: 0,
            rtt_ms: 0.0,
            connected: false,
            stopped: false,
            token,
            socket: None,
            next_socket: 0,
            retry_at: None,
            heartbeat_at: None,
            opened_at: 0.0,
            retry_started: None,
            attempt: 0,
            quiet_ms: 0.0,
            quiet_until: 0.0,
            retry_random,
            choice: None,
            selected_choice: None,
            delay: None,
            mirror: StateMirror::default(),
            timeline: NetworkTimeline::default(),
            control: None,
            display: None,
            ready_round: 0,
            preparing: false,
            has_arena: false,
            active: false,
            seq: 0,
            pending: Vec::new(),
            pending_fire: None,
            pending_weapon: None,
            requested_ammo: None,
            last_frame_ms: None,
            cadence: InputCadence::default(),
            requested_full: false,
            last_resume_ms: f64::NEG_INFINITY,
            phase: RoomPhase::Lobby,
            lobby: None,
            menu: false,
            hidden: false,
            joining: true,
            baselines: 0,
            received_updates: 0,
            last_snapshot_ms: 0.0,
            last_batch_ms: None,
            late_batches: 0,
            longest_batch_gap_ms: 0.0,
            applied_input: 0,
            prediction: HullPrediction::default(),
            pending_hull: None,
            drawn_awaiting_seat: false,
            seat_reference: SeatReference::default(),
            seat_tick: 0,
            unacknowledged: None,
            explosions: Vec::new(),
            prediction_scene: RenderState::default(),
            held_poses: Vec::new(),
            displayed: Vec::new(),
            frame_events: Vec::new(),
            feel: FeelReadings::default(),
            own_shots: OwnShots::default(),
            hull_trail: VecDeque::new(),
            actions: Vec::new(),
            notices: Vec::new(),
        }
    }

    pub fn take_actions(&mut self) -> Vec<ClientAction> {
        std::mem::take(&mut self.actions)
    }

    /// [`take_actions`](Self::take_actions) into `out`, which is emptied first and whose
    /// buffer the client keeps for the next ones: a session that drains every frame
    /// allocates nothing for the inputs it sends 20 to 40 times a second.
    pub fn take_actions_into(&mut self, out: &mut Vec<ClientAction>) {
        out.clear();
        std::mem::swap(&mut self.actions, out);
    }

    pub fn take_notices(&mut self) -> Vec<ClientNotice> {
        std::mem::take(&mut self.notices)
    }

    /// [`take_notices`](Self::take_notices) into `out`, as
    /// [`take_actions_into`](Self::take_actions_into).
    pub fn take_notices_into(&mut self, out: &mut Vec<ClientNotice>) {
        out.clear();
        std::mem::swap(&mut self.notices, out);
    }

    // ---- Accessors ------------------------------------------------------------------

    pub fn phase(&self) -> RoomPhase {
        self.phase
    }

    pub fn lobby(&self) -> Option<&Lobby> {
        self.lobby.as_ref()
    }

    pub fn control(&self) -> Option<&Control> {
        self.control.as_ref()
    }

    /// The last displayed (or baseline) scene.
    pub fn display(&self) -> Option<&RenderState> {
        self.display.as_ref()
    }

    /// The replicated scene for the controlled tank, for arena preparation.
    pub fn arena_state(&self) -> Option<RenderState> {
        let control = self.control.as_ref()?;
        self.mirror.render(control.tank_id).ok()
    }

    pub fn mirror(&self) -> &StateMirror {
        &self.mirror
    }

    pub fn menu_open(&self) -> bool {
        self.menu
    }

    /// Whether local controls drive the tank now (`activeInput`).
    pub fn active_input(&self) -> bool {
        let viewer_ok = match (&self.display, &self.control) {
            (Some(display), Some(control)) => display
                .viewer()
                .is_some_and(|viewer| viewer.alive && viewer.life == control.life),
            _ => false,
        };
        self.active
            && self.connected
            && !self.menu
            && !self.hidden
            && self.phase == RoomPhase::Playing
            && self
                .control
                .as_ref()
                .is_some_and(|control| control.driver == Driver::Human)
            && viewer_ok
            && !self.mirror.needs_full
    }

    /// The own hull's prediction statistics, replays and physics steps included.
    pub fn prediction_stats(&self) -> &CorrectionStats {
        &self.prediction.stats
    }

    pub fn stats(&self, now_ms: f64) -> NetworkStats {
        let seconds = self.prediction.stats.seconds;
        let per_second = |metres: f64| {
            if seconds > 0.0 { metres / seconds } else { 0.0 }
        };
        NetworkStats {
            rtt_ms: self.rtt_ms,
            received_updates: self.received_updates,
            snapshot_age_ms: now_ms - self.last_snapshot_ms,
            buffer_ms: self.timeline.clock.buffer_ms,
            margin_ms: self.timeline.margin_ms(),
            underrun: self.timeline.clock.underrun,
            server_tick: self.mirror.tick,
            input_seq: self.seq,
            input_ack: self.applied_input,
            connected: self.connected,
            late_batches: self.late_batches,
            longest_batch_gap_ms: self.longest_batch_gap_ms,
            prediction_lead_ms: self.prediction.lead_ms(now_ms, self.mirror.tick),
            corrections: self.prediction.stats.count,
            correction_total_m: self.prediction.stats.total,
            correction_max_m: self.prediction.stats.largest,
            correction_m_per_s: per_second(self.prediction.stats.total),
            correction_p95_m: self.prediction.stats.p95(),
            input_starts: self.prediction.stats.changes,
            late_input_starts: self.prediction.stats.late_changes,
            correction_causes: CorrectionCause::ALL.map(|cause| {
                let tally = self.prediction.stats.cause(cause);
                (tally.count, per_second(tally.total))
            }),
            confirmed_snapshots: self.prediction.stats.confirmed,
            phantom_strikes: self.timeline.phantom_strikes,
        }
    }

    // ---- Connection -----------------------------------------------------------------

    fn socket_url(&self) -> String {
        format!(
            "{}/room/{}",
            self.config.server_url.trim_end_matches('/'),
            self.config.room
        )
    }

    fn is_current(&self, socket: u32) -> bool {
        self.socket
            .as_ref()
            .is_some_and(|current| current.id == socket)
    }

    /// Joins (or rejoins) the room with `choice`, replacing any current socket.
    pub fn connect(&mut self, choice: JoinChoice, now_ms: f64) {
        self.stop();
        if self.selected_choice.is_none() {
            self.selected_choice = Some(choice.clone());
        }
        self.choice = Some(choice);
        self.stopped = false;
        self.retry_started = None;
        self.attempt = 0;
        if let Some(settings) = self.config.delay {
            self.delay = Some(TransportDelay::new(settings, self.config.seed));
        }
        self.open(now_ms);
    }

    /// Changes the development transport delay mid-session (the page's latency slider).
    /// Messages already queued keep their delivery times, and a channel never delivers
    /// before the message ahead of it, so lowering the delay cannot reorder them.
    pub fn set_delay(&mut self, settings: DelaySettings) {
        self.config.delay = Some(settings);
        match self.delay.as_mut() {
            Some(delay) => delay.settings = settings,
            None => self.delay = Some(TransportDelay::new(settings, self.config.seed)),
        }
    }

    fn open(&mut self, now_ms: f64) {
        if self.stopped || self.choice.is_none() {
            return;
        }
        let text = if self.attempt > 0 {
            "Still trying to reach the game server. Your seat is held for 30 seconds."
        } else {
            "Connecting to the room…"
        };
        self.status(text, false);
        self.next_socket += 1;
        let id = self.next_socket;
        self.socket = Some(Socket { id, open: false });
        self.actions.push(ClientAction::OpenSocket {
            socket: id,
            url: self.socket_url(),
        });
        self.opened_at = now_ms;
        self.heard(now_ms);
        self.heartbeat_at = Some(now_ms + HEARTBEAT_MS);
    }

    pub fn socket_opened(&mut self, socket: u32, now_ms: f64) {
        if !self.is_current(socket) {
            return;
        }
        if let Some(current) = self.socket.as_mut() {
            current.open = true;
        }
        let choice = self.choice.as_ref().expect("an open socket has a choice");
        let text = choice.join_message(self.token.as_deref(), &self.room_epoch);
        self.raw(text, now_ms);
    }

    pub fn socket_message(&mut self, socket: u32, text: &str, now_ms: f64) {
        if self.is_current(socket) && text_length(text) <= MAX_SERVER_MESSAGE_BYTES {
            // Without a development delay the message is read where it lies.
            if self.delay.is_some() {
                self.arrive(Message::Text(text.to_string()), now_ms);
            } else if self.handle(text, now_ms).is_err() {
                self.receive_failure();
            }
        } else if self.is_current(socket) {
            self.unreadable();
        }
    }

    /// A binary frame: a baseline or a snapshot batch.
    pub fn socket_binary(&mut self, socket: u32, bytes: &[u8], now_ms: f64) {
        if self.is_current(socket) && bytes.len() <= MAX_SERVER_MESSAGE_BYTES {
            // Without a development delay the message is read where it lies.
            if self.delay.is_some() {
                self.arrive(Message::Binary(bytes.to_vec()), now_ms);
            } else if self.handle_binary(bytes, now_ms).is_err() {
                self.receive_failure();
            }
        } else if self.is_current(socket) {
            self.unreadable();
        }
    }

    fn unreadable(&mut self) {
        self.fail(
            EndCause::Rejected,
            "The server sent a message this page can't read.",
        );
    }

    fn arrive(&mut self, message: Message, now_ms: f64) {
        match self.delay.as_mut() {
            Some(delay) => {
                if delay.receive(message, now_ms).is_err() {
                    self.unreadable();
                }
            }
            None => self.receive(&message, now_ms),
        }
    }

    pub fn socket_closed(&mut self, socket: u32, code: u16, now_ms: f64) {
        if !self.is_current(socket) {
            return;
        }
        let welcomed = self.connected;
        self.release_socket();
        if code == 4001 {
            self.fail(
                EndCause::OtherTab,
                "Your seat is now playing in another tab or window.",
            );
            return;
        }
        // The host explains a refusal in an error message first, which ends the session
        // before this close arrives. A bare one before the welcome is the server's join
        // timeout: a stalled path held the join up, and it may get through now.
        let join_timed_out =
            code == 1008 && !welcomed && now_ms - self.opened_at >= JOIN_TIMEOUT_MS as f64;
        if code == 1008 && !join_timed_out {
            self.fail(EndCause::Rejected, "The server closed the connection.");
            return;
        }
        if join_timed_out {
            // The server's close came through: the path carries packets again, so the
            // backoff for a dead one is over. A connection that failed here proves nothing.
            self.attempt = 0;
        }
        self.reconnect(now_ms);
    }

    /// Forgets the current socket: its later events are ignored.
    fn release_socket(&mut self) -> Option<Socket> {
        self.connected = false;
        self.last_batch_ms = None;
        if let Some(delay) = self.delay.as_mut() {
            delay.clear();
        }
        self.heartbeat_at = None;
        self.socket.take()
    }

    /// Schedules the next attempt after losing a socket, or gives up once the reconnect
    /// window has passed.
    fn reconnect(&mut self, now_ms: f64) {
        let started = *self.retry_started.get_or_insert(now_ms);
        if now_ms - started >= RECONNECT_WINDOW_MS {
            self.fail(
                EndCause::Lost,
                "The game server hasn't answered for 30 seconds, so your seat may be gone.",
            );
            return;
        }
        self.status("Reconnecting…", false);
        let backoff = if self.attempt == 0 {
            self.retry_random.range(0.0, FIRST_RETRY_MS)
        } else {
            let doubled = FIRST_RETRY_MS * 2f64.powi(self.attempt as i32 - 1);
            let jitter = self.retry_random.range(1.0 - RETRY_JITTER, 1.0 + RETRY_JITTER);
            doubled.min(MAX_RETRY_MS) * jitter
        };
        self.retry_at = Some(now_ms + backoff);
    }

    /// The current socket has just spoken, or has just been opened or asked for the stream.
    fn heard(&mut self, now_ms: f64) {
        self.quiet_ms = 0.0;
        self.quiet_until = now_ms;
    }

    /// Whether the host sends this seat snapshots now, or was just asked to.
    fn expects_stream(&self) -> bool {
        self.connected
            && self.phase == RoomPhase::Playing
            && self.ready_round == self.round_id
            && !self.hidden
            && !self.preparing
    }

    /// Gives up a socket that has been quiet for too long, without waiting for its close
    /// event: on a path that stopped carrying packets the browser reports that only when
    /// the closing handshake times out, 60 s later in Chrome.
    fn drop_silent_socket(&mut self, now_ms: f64) {
        self.quiet_ms += (now_ms - self.quiet_until).clamp(0.0, MAX_SILENCE_STEP_MS);
        self.quiet_until = now_ms;
        let limit = if self.expects_stream() {
            STREAM_SILENCE_MS
        } else {
            SILENCE_MS
        };
        if self.quiet_ms > limit
            && let Some(socket) = self.release_socket()
        {
            self.actions
                .push(ClientAction::CloseSocket { socket: socket.id });
            self.reconnect(now_ms);
        }
    }

    /// Timers: giving up a silent socket, reconnect backoff, the 1 s heartbeat and the
    /// development delay's deliveries.
    pub fn poll(&mut self, now_ms: f64) {
        self.drop_silent_socket(now_ms);
        if self.retry_at.is_some_and(|at| at <= now_ms) {
            self.retry_at = None;
            self.attempt += 1;
            self.open(now_ms);
        }
        if let Some(at) = self.heartbeat_at
            && at <= now_ms
        {
            let next = at + HEARTBEAT_MS;
            self.heartbeat_at = Some(if next <= now_ms {
                now_ms + HEARTBEAT_MS
            } else {
                next
            });
            if self.connected {
                let t = crate::sim::math::js_round(now_ms);
                let observed = self.observed_tick;
                self.send("ping", now_ms, |writer| {
                    writer.number("t", t).int("observedTick", observed);
                });
            }
        }
        if let Some(delay) = self.delay.as_mut() {
            let outbound = delay.outbound.receive(now_ms);
            let inbound = delay.inbound.receive(now_ms);
            for text in outbound {
                if let Some(socket) = self.socket.as_ref().filter(|socket| socket.open) {
                    self.actions.push(ClientAction::Send {
                        socket: socket.id,
                        text,
                    });
                }
            }
            for message in inbound {
                if self.socket.is_some() {
                    self.receive(&message, now_ms);
                }
            }
        }
    }

    fn receive(&mut self, message: &Message, now_ms: f64) {
        let handled = match message {
            Message::Text(text) => self.handle(text, now_ms),
            Message::Binary(bytes) => self.handle_binary(bytes, now_ms),
        };
        if handled.is_err() {
            // Anything the page cannot read means the page and server disagree.
            self.receive_failure();
        }
    }

    fn handle(&mut self, text: &str, now_ms: f64) -> ReadResult<()> {
        let message = parse_record(text)?;
        self.heard(now_ms);
        match message.get("type").and_then(Value::as_str).unwrap_or("") {
            "welcome" => {
                if message.get("version").and_then(Value::as_f64)
                    != Some(f64::from(PROTOCOL_VERSION))
                    || message.get("contentVersion").and_then(Value::as_str)
                        != Some(CONTENT_VERSION)
                {
                    self.fail(
                        EndCause::Outdated,
                        "Sloppy Tanks was updated. Reload to get the new version.",
                    );
                    return Ok(());
                }
                self.room_epoch = string(message.get("roomEpoch"), 128, 1)?;
                self.player_id = string(message.get("playerId"), 128, 1)?;
                let token = string(message.get("token"), 128, 16)?;
                self.token = Some(token.clone());
                self.connected = true;
                self.retry_started = None;
                self.attempt = 0;
                self.observed_tick = 0;
                self.clear_input();
                self.actions.push(ClientAction::SaveSeat {
                    token,
                    room_epoch: self.room_epoch.clone(),
                });
                self.status("Connected", true);
                if message.get("reset").and_then(Value::as_bool) == Some(true) {
                    self.notices.push(ClientNotice::Notice(
                        "The server restarted the room. This is a fresh lobby.".into(),
                    ));
                }
                if self.mirror.room_epoch != self.room_epoch {
                    self.ready_round = 0;
                    self.notices.push(ClientNotice::ResetFeedback);
                }
                self.prediction.reset();
                self.pending_hull = None;
                self.seat_reference = SeatReference::default();
                self.unacknowledged = None;
                self.explosions.clear();
                self.own_shots.reset();
                self.mirror.needs_full = true;
                self.active = false;
                self.control = None;
                self.requested_full = false;
            }
            "pong" => {
                let sent = message
                    .get("t")
                    .and_then(Value::as_f64)
                    .filter(|t| t.is_finite())
                    .ok_or("Invalid pong")?;
                self.rtt_ms = (now_ms - sent).max(0.0);
                id(message.get("tick"))?;
            }
            "error" => {
                let text = string(message.get("message"), 200, 0)?;
                if message.get("fatal").and_then(Value::as_bool) == Some(true) {
                    let cause = fatal_cause(message.get("code").and_then(Value::as_str));
                    if cause == EndCause::SeatExpired {
                        self.forget_seat();
                    }
                    self.fail(cause, &text);
                    return Ok(());
                }
                self.notices.push(ClientNotice::Notice(text));
            }
            "room-reset" => {
                self.forget_seat();
                let reason = string(message.get("reason"), 80, 0)?;
                self.fail(EndCause::RoomEnded, &room_end_text(&reason));
            }
            "lobby" => {
                let lobby = Lobby::read(&message)?;
                if lobby.room_epoch != self.room_epoch {
                    return Ok(());
                }
                if lobby.round_id != self.round_id {
                    self.round_id = lobby.round_id;
                    self.prediction.reset();
                    self.pending_hull = None;
                    self.own_shots.reset();
                    self.observed_tick = 0;
                    self.mirror.needs_full = true;
                    self.active = false;
                    self.control = None;
                    self.clear_input();
                    self.notices.push(ClientNotice::ResetFeedback);
                }
                self.phase = lobby.phase;
                // The final snapshot precedes the results lobby. A suspended seat (menu open)
                // receives no snapshots, so its mirror may still hold the round in play.
                if self.phase == RoomPhase::Results
                    && let Some(control) = &self.control
                    && self
                        .mirror
                        .state
                        .as_ref()
                        .is_some_and(|state| state.match_state.phase == MatchPhase::Results)
                {
                    let last = self.mirror.render(control.tank_id)?;
                    let team = last.viewer().map_or(Team::Blue, |viewer| viewer.team);
                    self.notices.push(ClientNotice::Result {
                        outcome: last.match_state,
                        team,
                    });
                }
                if self.phase == RoomPhase::Results {
                    self.menu = false;
                }
                let phase = self.phase;
                self.lobby = Some(lobby.clone());
                self.notices.push(ClientNotice::Lobby(lobby));
                if phase != RoomPhase::Playing {
                    self.clear_input();
                    // A room between battles needs its menu now. A new room starts its battle
                    // right after this first lobby, so it keeps loading behind Battle Setup.
                    let creating = self
                        .selected_choice
                        .as_ref()
                        .is_some_and(|choice| choice.create.is_some());
                    if phase == RoomPhase::Results || !creating {
                        self.reveal();
                    }
                }
            }
            "control" => {
                let next = Control::read(&message)?;
                if next.room_epoch != self.room_epoch || next.round_id != self.round_id {
                    return Ok(());
                }
                let changed = self.control.as_ref().is_none_or(|control| {
                    next.control_epoch != control.control_epoch || next.life != control.life
                });
                if changed {
                    self.clear_input();
                    self.prediction.clear();
                    self.pending_hull = None;
                }
                let driver = next.driver;
                self.control = Some(next);
                if driver != Driver::Human
                    && !self.menu
                    && !self.hidden
                    && self.ready_round == self.round_id
                    && now_ms - self.last_resume_ms > RESUME_RETRY_MS
                {
                    self.last_resume_ms = now_ms;
                    self.send("resume", now_ms, |_| {});
                }
            }
            _ => {}
        }
        Ok(())
    }

    fn handle_binary(&mut self, bytes: &[u8], now_ms: f64) -> ReadResult<()> {
        self.heard(now_ms);
        match read_binary_message(bytes)? {
            BinaryMessage::Full(baseline) => {
                // The host starts the seat messages again with every baseline it sends.
                self.seat_reference = SeatReference::default();
                self.unacknowledged = None;
                self.explosions.clear();
                self.last_snapshot_ms = now_ms;
                self.last_batch_ms = Some(now_ms);
                self.applied_input = 0;
                self.mirror
                    .apply_full(&baseline, &self.room_epoch, self.round_id)?;
                self.received_updates += 1;
                self.observed_tick = self.mirror.tick;
                self.requested_full = false;
                self.clear_input();
                self.prediction.clear();
                self.pending_hull = None;
                self.own_shots.reset();
                self.feel.restart();
                self.reset_display(now_ms)?;
                if self.ready_round != self.round_id && !self.preparing {
                    self.prepare(now_ms);
                } else if self.hidden || self.preparing {
                    // A reconnect gives the seat back even if the window is still
                    // hidden or the first baseline's arena is still compiling.
                    self.send("suspend", now_ms, |_| {});
                } else if self.has_arena && self.display.is_some() {
                    // Reconnecting gives the player control even behind an open
                    // menu. Keep the stream live but let the stand-in drive.
                    if self.menu
                        && self
                            .control
                            .as_ref()
                            .is_some_and(|control| control.driver == Driver::Human)
                    {
                        self.watch(now_ms);
                    }
                    self.show_baseline();
                }
            }
            BinaryMessage::Snapshot(mut batch) => {
                let mut blast = false;
                self.last_snapshot_ms = now_ms;
                if let Some(previous) = self.last_batch_ms.replace(now_ms) {
                    let gap = now_ms - previous;
                    self.longest_batch_gap_ms = self.longest_batch_gap_ms.max(gap);
                    if gap > LATE_BATCH_MS {
                        self.late_batches += 1;
                    }
                }
                if batch.count > MAX_BATCH_FRAMES as u64 {
                    return Err("Invalid frame batch".into());
                }
                self.received_updates += 1;
                self.seat_tick = batch.tick;
                if batch.round_id != self.round_id {
                    return Ok(());
                }
                // Frames captured before this round's baseline was taken came with it.
                if self.mirror.round_id == batch.round_id && !self.mirror.needs_full {
                    batch.skip_through(self.mirror.seq)?;
                }
                // Drawing between every batch and its seat message would otherwise leave
                // each hull to be dropped by the next batch, and prediction would never
                // restart; so a hull a frame has waited for restarts it here, while the
                // mirror still holds its scene. Batches arriving together still restart
                // it once, at the next frame.
                if batch.remaining() > 0
                    && std::mem::take(&mut self.drawn_awaiting_seat)
                    && let Some((host, arrived_ms)) = self.pending_hull.take()
                {
                    self.predict_from(host, arrived_ms)?;
                }
                let mut pushed = false;
                let gun = self.gun();
                while batch.remaining() > 0 {
                    let Some(mut extras) = self.mirror.apply_snapshot(&mut batch) else {
                        self.request_full(now_ms);
                        break;
                    };
                    self.observed_tick = self.mirror.tick;
                    if let Some(control) = &self.control
                        && self.ready_round == self.round_id
                        && !self.hidden
                    {
                        // The sample refills one the timeline dropped, buffers and all.
                        let mut state = self.timeline.spare_state();
                        let rendered = self
                            .mirror
                            .fill_render(&mut state, control.tank_id)
                            .map(|()| state);
                        if let Ok(state) = &rendered {
                            self.feel.received(self.mirror.tick as f64, state);
                        }
                        blast |= read_own_events(
                            &mut self.feel,
                            &extras.events,
                            control.tank_id,
                            self.display.as_ref(),
                            &mut self.explosions,
                            now_ms,
                        );
                        if let Some(gun) = gun {
                            for timed in &extras.events {
                                if timed.event.kind == SimEventType::Shot
                                    && timed.event.id == Some(control.tank_id)
                                {
                                    self.prediction.host_fired(timed.tick as u64, gun.interval);
                                }
                            }
                            self.own_shots.claim(
                                &mut extras.paths,
                                &mut extras.events,
                                gun.team,
                                control.tank_id,
                                &self.prediction,
                            );
                        }
                        let incoming = shell_hits(&extras.events, control.tank_id);
                        let pushed_frame = rendered.and_then(|state| {
                            self.timeline.push_from(
                                state,
                                self.mirror.tick,
                                &mut extras.events,
                                &mut extras.paths,
                                &self.prediction,
                            )
                        });
                        if pushed_frame.is_err() {
                            self.request_full(now_ms);
                            break;
                        }
                        for (tick, at) in incoming {
                            let ends: Vec<ShellEnd> = self
                                .timeline
                                .shells_ending_near(tick, at, INCOMING_SHELL_REACH)
                                .map(|(path, end)| ShellEnd {
                                    shell: path.id,
                                    origin: Vec2::new(path.x, path.z),
                                    rewind: path.launch.rewind,
                                    at: end,
                                })
                                .collect();
                            self.feel.incoming_hit(tick, control.tank_id, &ends);
                        }
                        pushed = true;
                    }
                    self.mirror.recycle(extras);
                }
                if pushed {
                    self.timeline.arrive(self.last_snapshot_ms);
                    // A hull no frame has restarted from yet belongs to the scene this
                    // batch replaced: a frame drawn before the seat message must not pair
                    // the two. The seat message brings this batch's hull; a blast stays
                    // noted for it.
                    let replaced = self.pending_hull.take();
                    let blast = blast || replaced.is_some_and(|(pending, _)| pending.blast);
                    self.unacknowledged = Some(self.unacknowledged.unwrap_or(false) || blast);
                }
            }
            BinaryMessage::Seat(message) => {
                let seat = message.read(&mut self.seat_reference, self.seat_tick)?;
                self.applied_input = i64::try_from(seat.ack).map_err(|_| "Invalid ack")?;
                if let Some(pending) = &mut self.pending_weapon
                    && self.applied_input >= pending.seq
                {
                    // The host applies an input's actions one a tick.
                    pending
                        .settled_tick
                        .get_or_insert(seat.ack_tick + MAX_QUEUED_ACTIONS as u64);
                }
                // A seat message completes the batches before it; without new frames there
                // is nothing to acknowledge.
                let near_blast = seat.hull.as_ref().is_some_and(|hull| {
                    let at = hull.position.planar();
                    let near = |blast: &Vec2| crate::sim::math::distance(at, *blast) < BLAST_REACH;
                    self.explosions.iter().any(near)
                });
                self.explosions.clear();
                if let Some(blast) = self.unacknowledged.take() {
                    self.prediction.acknowledge(&Ack {
                        input_seq: self.applied_input,
                        applied_tick: seat.ack_tick,
                        arrival_tick: seat.ack_arrival,
                    });
                    let host = HostUpdate {
                        hull: seat.hull,
                        bodies: seat.bodies,
                        blast: blast || near_blast,
                    };
                    self.pending_hull = Some((host, now_ms));
                }
            }
        }
        Ok(())
    }

    /// How many ticks the other tanks are drawn behind the predicted present, for the host
    /// to rewind them by when it judges this player's shells; zero opts out.
    fn view_ticks(&self, now_ms: f64) -> u32 {
        let Some(present) = self
            .prediction
            .predicted_present(now_ms)
            .filter(|_| self.config.shooter_first)
        else {
            return 0;
        };
        (present - self.timeline.display_tick()).round().max(0.0) as u32
    }

    /// The viewer's predicted hull, for drawing shells coming at it, after recording it in
    /// the trail of its recent past.
    fn dodger(&mut self, now_ms: f64) -> Option<Dodger> {
        let present = self.prediction.predicted_present(now_ms)?;
        let drawn = self.prediction.drawn(now_ms)?;
        let control = self.control.as_ref()?;
        let viewer = self.display.as_ref()?.viewer()?;
        let position = drawn.position.planar();
        self.hull_trail
            .retain(|(tick, ..)| *tick > present - TRAIL_TICKS as f64 - 1.0);
        if self
            .hull_trail
            .back()
            .is_none_or(|(tick, ..)| *tick < present)
        {
            self.hull_trail
                .push_back((present, position, drawn.heading, drawn.position.y));
        }
        self.hull_trail.retain_back(MAX_HULL_TRAIL);
        let mut trail = [None; TRAIL_TICKS];
        for (back, past) in trail.iter_mut().enumerate() {
            let tick = present - back as f64;
            *past = self
                .hull_trail
                .iter()
                .min_by(|a, b| (a.0 - tick).abs().total_cmp(&(b.0 - tick).abs()))
                .filter(|(at, ..)| (at - tick).abs() <= 0.5)
                .map(|&(_, position, heading, y)| (position, heading, y));
        }
        Some(Dodger {
            present,
            position,
            heading: drawn.heading,
            y: drawn.position.y,
            kind: viewer.kind,
            team: viewer.team,
            tank_id: control.tank_id,
            trail,
        })
    }

    /// The weapon the player chose last, `shown` once the display has caught up with it.
    fn selected_weapon(&self, shown: Weapon) -> Weapon {
        self.pending_weapon.map_or(shown, |pending| pending.weapon)
    }

    /// Forgets the chosen weapon once the display shows it, or shows the host past the
    /// input that carried it (which can refuse a weapon that has just run out).
    fn settle_weapon(&mut self) {
        let Some(settled_tick) = self.pending_weapon.and_then(|pending| pending.settled_tick)
        else {
            return;
        };
        let shown = self.display.as_ref().and_then(RenderState::viewer);
        if self.timeline.display_tick() >= settled_tick as f64
            || shown.map(|viewer| viewer.selected_ammo)
                == self.pending_weapon.map(|pending| pending.weapon)
        {
            self.pending_weapon = None;
        }
    }

    /// The viewer's gun as the newest snapshot has it.
    fn gun(&self) -> Option<Gun> {
        let viewer = self.display.as_ref()?.viewer()?;
        let selected = self.selected_weapon(viewer.selected_ammo);
        let weapon = equipped_weapon_for(viewer.kind, &viewer.ammo, selected);
        Some(Gun {
            kind: viewer.kind,
            weapon,
            team: viewer.team,
            interval: fire_interval(weapon, viewer.rapid, viewer.human, viewer.xp),
            damage: crate::sim::data::weapon(weapon).damage * rank_stats(viewer.xp).damage,
        })
    }

    /// Restarts the own hull's prediction from the host's hull in a snapshot batch that
    /// arrived at `now_ms`. A bot-driven seat or another life's hull predicts nothing.
    fn predict_from(&mut self, mut host: HostUpdate, now_ms: f64) -> ReadResult<()> {
        let Some(control) = &self.control else {
            return Ok(());
        };
        debug_assert!(
            self.mirror.needs_full || host.hull.is_none_or(|hull| hull.tick == self.mirror.tick),
            "a restart's hull belongs to the scene it restarts in"
        );
        host.hull = host
            .hull
            .filter(|hull| control.driver == Driver::Human && hull.life == control.life);
        // Without a hull, receive clears prediction without reading the scene.
        if host.hull.is_some() {
            self.mirror
                .fill_render_state(&mut self.prediction_scene, control.tank_id)?;
        }
        self.prediction
            .receive(&host, &self.prediction_scene, now_ms, self.rtt_ms);
        Ok(())
    }

    fn send(
        &mut self,
        kind: &str,
        now_ms: f64,
        fields: impl FnOnce(&mut super::json::ObjectWriter<'_>),
    ) {
        let text = client_message(kind, self.round_id, fields);
        self.raw(text, now_ms);
    }

    fn raw(&mut self, text: String, now_ms: f64) -> bool {
        let Some(socket) = self.socket.as_ref().filter(|socket| socket.open) else {
            return false;
        };
        let socket = socket.id;
        match self.delay.as_mut() {
            Some(delay) => delay.send(text, now_ms).is_ok(),
            None => {
                self.actions.push(ClientAction::Send { socket, text });
                true
            }
        }
    }

    fn forget_seat(&mut self) {
        self.token = None;
        self.room_epoch.clear();
        self.actions.push(ClientAction::ForgetSeat);
    }

    fn fail(&mut self, cause: EndCause, text: &str) {
        self.stop();
        self.active = false;
        self.notices.push(ClientNotice::Ended {
            cause,
            text: text.to_string(),
        });
    }

    /// Stops retrying and closes the socket (`pagehide`, or before a new connect).
    pub fn stop(&mut self) {
        self.stopped = true;
        self.connected = false;
        self.retry_at = None;
        self.heartbeat_at = None;
        if let Some(delay) = self.delay.as_mut() {
            delay.clear();
        }
        self.clear_input();
        if let Some(socket) = self.socket.take() {
            self.actions
                .push(ClientAction::CloseSocket { socket: socket.id });
        }
    }

    fn status(&mut self, text: &str, connected: bool) {
        if !connected {
            self.active = false;
            self.clear_input();
        }
        self.notices.push(ClientNotice::Status {
            text: text.to_string(),
            connected,
        });
    }

    // ---- Arena lifecycle --------------------------------------------------------------

    fn clear_input(&mut self) {
        self.pending.clear();
        self.pending_fire = None;
        self.pending_weapon = None;
        self.requested_ammo = None;
        if self.notices.last() != Some(&ClientNotice::ClearInput) {
            self.notices.push(ClientNotice::ClearInput);
        }
    }

    fn reveal(&mut self) {
        if self.joining {
            self.joining = false;
            self.notices.push(ClientNotice::Reveal);
        }
    }

    fn reset_display(&mut self, now_ms: f64) -> ReadResult<()> {
        let Some(control) = &self.control else {
            return Ok(());
        };
        if self.mirror.state.is_none() {
            return Ok(());
        }
        let display = self.mirror.render(control.tank_id)?;
        self.timeline
            .reset(&display, self.mirror.tick, now_ms, &self.mirror.shots);
        self.display = Some(display);
        Ok(())
    }

    fn request_full(&mut self, now_ms: f64) {
        if !self.requested_full {
            self.requested_full = true;
            self.active = false;
            self.clear_input();
            self.send("resync", now_ms, |_| {});
        }
    }

    fn prepare(&mut self, now_ms: f64) {
        if self.preparing || self.control.is_none() || self.mirror.state.is_none() {
            return;
        }
        self.preparing = true;
        self.active = false;
        self.send("suspend", now_ms, |_| {});
        self.status("Preparing the arena…", true);
        self.notices.push(ClientNotice::PrepareArena {
            round_id: self.round_id,
            room_epoch: self.room_epoch.clone(),
        });
    }

    /// The renderer finished preparing the arena requested by
    /// [`ClientNotice::PrepareArena`] for `round_id` and `room_epoch`.
    pub fn arena_prepared(&mut self, round_id: u64, room_epoch: &str, now_ms: f64) {
        self.preparing = false;
        self.has_arena = true;
        let current = round_id == self.round_id && room_epoch == self.room_epoch;
        if current && self.mirror.state.is_some() && self.control.is_some() {
            self.ready_round = round_id;
            if self.reset_display(now_ms).is_err() {
                self.receive_failure();
                return;
            }
            // A hidden window takes the seat back when shown. A disconnected
            // one gets its fresh baseline when it rejoins.
            if self.hidden || !self.connected {
                return;
            }
            self.status("Connected", true);
            self.restart_stream(now_ms);
        }
        // A new round's control may arrive while the old arena is compiling.
        // Until the new baseline replaces the old map, let Full start the build.
        if !current && self.connected && !self.mirror.needs_full {
            self.prepare(now_ms);
        }
    }

    /// The renderer could not build the arena; the page returns to Battle Setup.
    pub fn arena_failed(&mut self) {
        self.preparing = false;
        self.active = false;
        self.clear_input();
    }

    fn receive_failure(&mut self) {
        self.fail(
            EndCause::Outdated,
            "This page couldn't read the game state. Reload to get the latest version.",
        );
    }

    /// A full state makes the renderer rebuild every model, and drawing new models the
    /// first time stalls; input waits until the first frames are drawn.
    fn show_baseline(&mut self) {
        self.baselines += 1;
        self.active = false;
        self.notices.push(ClientNotice::ShowBaseline {
            baseline: self.baselines,
        });
    }

    /// The renderer drew the first frames of baseline `baseline`.
    pub fn baseline_shown(&mut self, baseline: u32, now_ms: f64) {
        if baseline != self.baselines || self.ready_round != self.round_id || self.control.is_none()
        {
            return;
        }
        // Snapshots kept arriving while the frames were drawn.
        if self.reset_display(now_ms).is_err() {
            self.receive_failure();
            return;
        }
        self.active = true;
        self.reveal();
    }

    // ---- UI intents -------------------------------------------------------------------

    /// Change team (`None`: auto) or tank between battles.
    pub fn choose(
        &mut self,
        team: Option<Team>,
        kind: crate::sim::types::VehicleKind,
        now_ms: f64,
    ) {
        self.send("choose", now_ms, |writer| {
            if let Some(team) = team {
                writer.int("team", team.index() as u64);
            }
            writer.string("kind", kind.as_str());
        });
    }

    /// The host's rules for the next battle.
    pub fn settings(&mut self, settings: RoomSettings, now_ms: f64) {
        self.send("settings", now_ms, |writer| settings.write_fields(writer));
    }

    pub fn start(&mut self, now_ms: f64) {
        self.clear_input();
        self.send("start", now_ms, |_| {});
    }

    /// Opens the in-battle menu; a bot (or idle, humans-only) drives meanwhile and the
    /// battle keeps playing behind the menu.
    pub fn pause(&mut self, now_ms: f64) {
        if self.phase != RoomPhase::Playing || self.menu || self.joining {
            return;
        }
        self.menu = true;
        self.clear_input();
        self.watch(now_ms);
    }

    /// Hand the tank over but keep the snapshot stream, so the menu shows a live battle.
    fn watch(&mut self, now_ms: f64) {
        self.send("suspend", now_ms, |writer| {
            writer.boolean("watch", true);
        });
    }

    /// The arena is visible again. Both modes need a fresh baseline, but
    /// taking control behind the menu would interrupt the stand-in's life.
    fn restart_stream(&mut self, now_ms: f64) {
        self.heard(now_ms);
        if self.menu {
            self.watch(now_ms);
            self.request_full(now_ms);
        } else {
            self.last_resume_ms = now_ms;
            self.send("resume", now_ms, |_| {});
        }
    }

    /// Closes the menu and asks for the tank back with a fresh baseline.
    pub fn resume(&mut self, now_ms: f64) {
        if !self.connected {
            return;
        }
        self.clear_input();
        self.menu = false;
        self.active = false;
        self.restart_stream(now_ms);
    }

    pub fn end(&mut self, now_ms: f64) {
        self.clear_input();
        self.send("end", now_ms, |_| {});
    }

    /// Joins this room again after the connection ended: a seat the server still holds
    /// resumes; otherwise this takes a new one.
    pub fn rejoin(&mut self, now_ms: f64) {
        let Some(choice) = self.selected_choice.clone() else {
            return;
        };
        self.connect(
            JoinChoice {
                create: None,
                existing_room: Some(true),
                ..choice
            },
            now_ms,
        );
    }

    /// Gives the seat up and closes the socket; the page then leaves.
    pub fn leave(&mut self, now_ms: f64) {
        self.send("leave", now_ms, |_| {});
        self.forget_seat();
        self.stop();
    }

    /// An ammo button in the HUD.
    pub fn select_ammo(&mut self, weapon: Weapon) {
        if self.active_input() {
            self.requested_ammo = Some(weapon);
        }
    }

    /// Page visibility: a hidden page suspends its seat; showing it resumes a battle.
    pub fn set_hidden(&mut self, hidden: bool, now_ms: f64) {
        self.hidden = hidden;
        self.clear_input();
        if hidden {
            self.send("suspend", now_ms, |_| {});
            self.active = false;
            self.last_batch_ms = None;
        } else if self.connected
            && self.phase == RoomPhase::Playing
            && self.ready_round == self.round_id
        {
            self.active = false;
            self.restart_stream(now_ms);
        }
    }

    // ---- Frames -----------------------------------------------------------------------

    /// Advances the display and returns what to draw, sending input due at this frame.
    pub fn frame(&mut self, now_ms: f64, input: &LocalInput) -> Option<ClientFrame<'_>> {
        let dt = self.last_frame_ms.map_or(0.0, |last| {
            ((now_ms - last) / 1000.0).clamp(0.0, MAX_FRAME_SECONDS)
        });
        self.last_frame_ms = Some(now_ms);
        if !self.active
            || !self.has_arena
            || self.control.is_none()
            || self.mirror.state.is_none()
            || self.hidden
        {
            return None;
        }
        if let Some((host, arrived_ms)) = self.pending_hull.take()
            && self.predict_from(host, arrived_ms).is_err()
        {
            self.receive_failure();
            return None;
        }
        self.drawn_awaiting_seat = self.unacknowledged.is_some();
        // This frame's input drives the predicted hull and gun before they are drawn,
        // rounded as the host will read it.
        let active = self.active_input();
        let drive = if active {
            Vec2::new(json::value(input.move_x), json::value(input.move_z))
        } else {
            Vec2::ZERO
        };
        // A weapon picked this frame loads before this frame's shot is predicted, as the
        // host applies the selection before it fires.
        self.settle_weapon();
        let queued = active && self.queue_actions(input);
        let gun = self.gun();
        let fired = self.prediction.advance(
            now_ms,
            PredictedInput {
                drive,
                fire: active && input.fire,
            },
            gun.map_or(0.0, |gun| gun.interval),
        );
        let mut flashes = Vec::new();
        if let (Some(gun), Some(control)) = (gun, &self.control) {
            for shot in fired {
                // The host aims at the pointer's ground point from its own hull.
                let aim = match input.aim_point {
                    Some((x, z)) => (x - shot.position.x).atan2(z - shot.position.z),
                    None => input.aim_angle,
                };
                let firing = Firing {
                    tick: shot.tick,
                    position: shot.position,
                    aim,
                    kind: gun.kind,
                    weapon: gun.weapon,
                    team: gun.team,
                    tank_id: control.tank_id,
                    damage: gun.damage,
                };
                flashes.push((shot.tick, self.own_shots.fire(firing, &self.prediction)));
            }
        }
        self.own_shots.recover(dt);
        // Incoming shells are drawn toward the hull's present while it is predicted.
        let dodger = if self.config.dodger_first {
            self.dodger(now_ms)
        } else {
            None
        };
        // The battle keeps playing behind the in-battle menu too. The timeline overwrites
        // the baseline or last frame in place.
        let display = self.display.get_or_insert_with(RenderState::default);
        let mut displayed = std::mem::take(&mut self.displayed);
        displayed.clear();
        self.timeline.read(
            now_ms,
            self.rtt_ms,
            dt,
            display,
            dodger.as_ref(),
            &mut displayed,
        );
        let display_tick = self.timeline.display_tick();
        // The own hull is drawn where prediction has it while the displayed tank lives
        // the predicted life; deaths and respawns still wait for the display clock.
        if let Some(drawn) = self.prediction.drawn(now_ms) {
            let viewer_id = display.viewer_id;
            if let Some(viewer) = display
                .tanks
                .iter_mut()
                .find(|tank| tank.id == viewer_id && tank.alive && tank.life == drawn.life)
            {
                viewer.position = drawn.position;
                viewer.previous = Vec2::new(drawn.position.x, drawn.position.z);
                viewer.velocity = drawn.velocity;
                viewer.heading = drawn.heading;
                viewer.recoil = self.own_shots.recoil;
            }
        }
        // What the hull touches is drawn where the predicted world moves it.
        self.prediction.held_into(now_ms, &mut self.held_poses);
        let released = draw_held(
            display,
            &self.held_poses,
            self.prediction.predicted_tick(),
        );
        for moved in released {
            self.prediction.release(moved);
        }
        // Own shells settle where the host judges them: in the present while it rewinds the
        // tanks they meet by the whole view delay, else on the display clock plus the
        // rewind; they strike the enemy hulls as drawn, where it judges them.
        let own_clock_present = self.prediction.present(now_ms).unwrap_or(display_tick);
        let rewound = if self.config.shooter_first {
            (own_clock_present - display_tick).clamp(0.0, f64::from(MAX_REWIND_TICKS))
        } else {
            0.0
        };
        let RenderState { shots, tanks, .. } = display;
        let impacts = self.own_shots.draw(
            own_clock_present,
            display_tick + rewound,
            self.mirror.tick as f64,
            if self.config.shooter_first {
                tanks
            } else {
                &[]
            },
            shots,
        );
        let viewer_id = display.viewer_id;
        let viewer_team = display.viewer().map(|viewer| viewer.team);
        let present = self.prediction.predicted_present(now_ms);
        // The gun is ready if its newest known reload ends before a shot sent now arrives.
        let ready = present.is_some_and(|present| {
            display.viewer().is_some_and(|viewer| {
                viewer.cooldown * 1000.0 <= (present - self.mirror.tick as f64) * SIMULATION_STEP_MS
            })
        });
        let firing = input.fire && self.active_input();
        let display = self.display.as_ref().expect("filled above");
        self.feel.frame(
            now_ms,
            present,
            display_tick,
            firing,
            ready,
            display,
            &self.timeline.ended,
        );
        // Own shots the prediction missed still show when the display reaches them.
        for event in &displayed {
            if event.kind == SimEventType::Shot && event.id == Some(viewer_id) {
                self.feel.own_shot_flashed(display_tick, now_ms);
                self.own_shots.recoil = 1.0;
            }
        }
        displayed.extend(impacts);
        for (tick, flash) in flashes {
            self.feel.own_shot_flashed(tick as f64, now_ms);
            displayed.push(flash);
        }
        self.frame_events.clear();
        self.frame_events
            .extend(displayed.drain(..).map(|event| FrameEvent {
                player_hit: event.is_enemy_hit_by(viewer_id, viewer_team),
                own: event.id == Some(viewer_id),
                event,
            }));
        self.displayed = displayed;
        self.collect(now_ms, input, queued);
        Some(ClientFrame {
            state: self.display.as_ref().expect("checked above"),
            events: &mut self.frame_events,
            dt,
        })
    }

    /// Queues this frame's mine and ammo selection as actions for the next input. False,
    /// queuing nothing, while no viewer is displayed.
    fn queue_actions(&mut self, input: &LocalInput) -> bool {
        let Some(viewer) = self.display.as_ref().and_then(RenderState::viewer) else {
            return false;
        };
        let (kind, ammo, shown) = (viewer.kind, viewer.ammo, viewer.selected_ammo);
        if input.mine {
            self.pending.push(Action::Mine);
        }
        let selection = input
            .ammo_selection
            .or(self.requested_ammo.take().map(AmmoSelection::Weapon));
        if let Some(selection) = selection {
            let weapon = match selection {
                AmmoSelection::Weapon(weapon) => weapon,
                AmmoSelection::Step(step) => {
                    let current = self.selected_weapon(shown);
                    step_ammo(kind, &ammo, current, step).unwrap_or(current)
                }
            };
            // The host keeps the weapon it has when the chosen one is empty.
            if has_ammo_for(kind, &ammo, weapon) {
                self.pending_weapon = Some(PendingWeapon {
                    weapon,
                    seq: self.seq + 1,
                    settled_tick: None,
                });
            }
            self.pending.push(Action::Ammo(weapon));
        }
        true
    }

    /// Sends this frame's input; `queued` says its actions were queued before the shot
    /// was predicted.
    fn collect(&mut self, now_ms: f64, input: &LocalInput, queued: bool) {
        if !self.active_input() {
            self.pending_fire = None;
            return;
        }
        let (Some(display), Some(control)) = (self.display.as_mut(), self.control.as_ref()) else {
            return;
        };
        // Aim is immediate presentation feedback; only the server decides what the shot hits.
        let viewer_id = display.viewer_id;
        for tank in &mut display.tanks {
            if tank.id == viewer_id {
                tank.aim = input.aim_angle;
            }
        }
        let control_epoch = control.control_epoch;
        if !queued {
            self.queue_actions(input);
        }
        self.pending
            .drain(..self.pending.len().saturating_sub(MAX_QUEUED_ACTIONS));
        // A one-frame tap can fall between two allowed sends. Keep its aim
        // for the wire only: prediction already saw it on the frame it landed.
        let aim = match input.aim_point {
            Some((x, z)) => Aim::Point { x, z },
            None => Aim::Angle(input.aim_angle),
        };
        if input.fire && !self.cadence.firing(control_epoch) {
            self.pending_fire = Some((aim, now_ms));
        }
        self.pending_fire = self
            .pending_fire
            .filter(|(_, at)| now_ms - at < INPUT_LEASE_MS);
        let message = ControlInput {
            control_epoch,
            seq: self.seq + 1,
            observed_tick: self.mirror.tick as i64,
            tick: self.prediction.requested_tick(),
            move_x: input.move_x,
            move_z: input.move_z,
            aim: self.pending_fire.map_or(aim, |(pressed, _)| pressed),
            fire: input.fire || self.pending_fire.is_some(),
            actions: self.pending.clone(),
            view: self.view_ticks(now_ms),
        };
        if !self.cadence.due(&message, now_ms) {
            return;
        }
        if self.raw(encode_input(&message, self.round_id), now_ms) {
            self.seq += 1;
            self.prediction.sent(self.seq, now_ms);
            self.cadence.sent(&message, now_ms);
            self.pending.clear();
            self.pending_fire = None;
        }
    }
}

/// The ticks and places other tanks' shells hit the viewer `viewer_id` (hurt or killed it).
fn shell_hits(events: &[TimedEvent], viewer_id: u32) -> Vec<(f64, Vec2)> {
    events
        .iter()
        .filter(|timed| {
            let event = &timed.event;
            // The viewer's own rocket hurting it flew as an own shell.
            matches!(event.kind, SimEventType::Hurt | SimEventType::Death)
                && event.id == Some(viewer_id)
                && event.owner != Some(viewer_id)
                && fired(event)
        })
        .map(|timed| (timed.tick, Vec2::new(timed.event.x, timed.event.z)))
        .collect()
}

/// Whether a hurt came from a fired round, not a mine, a drum or another blast.
fn fired(event: &SimEvent) -> bool {
    event
        .damage_source
        .is_some_and(|source| source.cause.fired())
}

/// Feeds the viewer's own shots and hits in one received frame to the feel readings, and
/// says whether the frame holds a hit on the viewer, which may have pushed its hull. Its
/// explosions go to `explosions`, to compare with the hull the seat message brings.
fn read_own_events(
    feel: &mut FeelReadings,
    events: &[TimedEvent],
    viewer_id: u32,
    display: Option<&RenderState>,
    explosions: &mut Vec<Vec2>,
    now_ms: f64,
) -> bool {
    let viewer_team = display
        .and_then(RenderState::viewer)
        .map(|viewer| viewer.team);
    let mut blast = false;
    for TimedEvent { tick, event, .. } in events {
        match event.kind {
            SimEventType::Shot if event.id == Some(viewer_id) => {
                feel.own_shot_reported(*tick, now_ms);
            }
            SimEventType::Hurt | SimEventType::Death
                if event.owner == Some(viewer_id)
                    && event.id.is_some_and(|id| id != viewer_id)
                    && event.team != viewer_team
                    && fired(event) =>
            {
                // The shell impacts near the hull it hurt; the readings take the one on it,
                // rewound or not.
                let victim = Vec2::new(event.x, event.z);
                let impacts: Vec<Vec2> = events
                    .iter()
                    .filter(|other| {
                        other.event.kind == SimEventType::Impact
                            && (other.tick - *tick).abs() <= 1.0
                    })
                    .map(|other| Vec2::new(other.event.x, other.event.z))
                    .filter(|at| crate::sim::math::distance(*at, victim) <= OWN_HIT_REACH)
                    .collect();
                feel.own_hit(*tick, event.id.expect("checked"), &impacts);
            }
            SimEventType::Hurt if event.id == Some(viewer_id) => blast = true,
            SimEventType::Explosion => explosions.push(Vec2::new(event.x, event.z)),
            _ => {}
        }
    }
    blast
}

/// Draws the bodies the predicted hull holds where the predicted world has them, the
/// newest predicted tick being `tick`: crates and debris outright, other tanks blended in
/// by how near the viewer's drawn hull they are. Returns the crates and debris that came
/// to rest where the delayed display has them, which go back to it without a jump.
fn draw_held(display: &mut RenderState, held: &[HeldPose], tick: u64) -> Vec<Moved> {
    let mut released = Vec::new();
    let viewer = display.viewer().map(|viewer| viewer.position.planar());
    for held in held {
        let pose = &held.pose;
        let settled = |drawn: Point3| {
            tick > held.touched + HOLD_TICKS
                && pose.resting
                && crate::sim::math::distance(drawn.planar(), pose.position.planar())
                    < HANDBACK_DISTANCE
        };
        match held.moved {
            Moved::Tank(id) => {
                let (Some(viewer), Some(tank)) = (
                    viewer,
                    display
                        .tanks
                        .iter_mut()
                        .find(|tank| tank.id == id && tank.alive),
                ) else {
                    continue;
                };
                let share =
                    present_share(crate::sim::math::distance(viewer, pose.position.planar()));
                tank.position = tank.position.lerp(pose.position, share);
                tank.heading += angle_delta(tank.heading, pose.heading) * share;
                tank.velocity = tank.velocity.lerp(pose.velocity, share);
                tank.previous = tank.position.planar();
            }
            Moved::Cover(id) => {
                let Some(cover) = display
                    .covers
                    .iter_mut()
                    .find(|cover| cover.id == id && cover.alive)
                else {
                    continue;
                };
                if settled(cover.position) {
                    released.push(held.moved);
                } else {
                    cover.position = pose.position;
                    cover.rotation = pose.rotation;
                }
            }
            Moved::Fragment(id) => {
                let Some(fragment) = display
                    .fragments
                    .iter_mut()
                    .find(|fragment| fragment.id == id)
                else {
                    continue;
                };
                if settled(fragment.position) {
                    released.push(held.moved);
                } else {
                    fragment.position = pose.position;
                    fragment.rotation = pose.rotation;
                }
            }
        }
    }
    released
}
