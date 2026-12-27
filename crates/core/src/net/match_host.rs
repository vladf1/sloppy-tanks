//! The authoritative room host (`src/net/match-host.ts`): seats, the lobby protocol, the
//! simulation, per-client baselines and snapshot batches, and the room's own lifetime.
//!
//! It is transport-free: the runtime passes each received text, disconnect and timer
//! tick with its millisecond clock, and drains [`HostEvent`]s (sends, closes, directory
//! changes) with [`MatchHost::take_events`] after every call. Nothing is sent re-entrantly.

use std::collections::{BTreeMap, HashMap};

use serde_json::Value;

use super::fixed_step_clock::FixedStepClock;
use super::multiplayer_simulation::{
    MAX_PLAYERS, MultiplayerOptions, TEAM_SLOTS, claim_player_tank, create_multiplayer_simulation,
    release_player_tank,
};
use super::player_controls::{ControlInput, PlayerControls, read_input_record};
use super::player_names::{
    NameRule, is_player_name, name_seed, numbered_name, player_name, typed_player_name,
};
use super::prediction::{HullState, MovingBodies, MovingBody};
use super::protocol::{
    CONTENT_VERSION, Control, EMPTY_GRACE_MS, JoinRequest, Lobby, MAX_BATCH_FRAMES,
    MAX_BATTLE_OVERRUN_MS, MAX_CLIENT_MESSAGE_BYTES, MAX_ROOM_MS, Message, PROTOCOL_VERSION,
    Player, ROOM_IDLE_MS, RoomPhase, RoomSettings, Welcome, error_message, read_player_kind,
    read_team, room_reset_message,
};
use super::replication::{
    SeatReference, StateStream, TimedEvent, write_seat, write_snapshot_frame,
    write_snapshot_header,
};
use super::room_list::RoomListing;
use super::scene_codec::Scene;
use super::quick_message::QuickMessage;
use super::schema::{
    MAX_SAFE_INTEGER, ReadResult, Record, checked_number, id, id_number, number_in, parse_record,
};
use super::shot_paths::ShotPathRecorder;
use crate::sim::bot_personalities::shuffled_bot_names;
use crate::sim::shooter_rewind::ShooterRewind;
use crate::sim::simulation::Simulation;
use crate::sim::types::{Driver, MatchPhase, PlayerAssignment, SimEventType, Team, VehicleCommand};

const MAX_MESSAGES_PER_SECOND: u32 = 60;
/// A client that sends nothing (not even pings) for this long is dropped.
const CLIENT_TIMEOUT_MS: u64 = 65_000;
/// A client whose acknowledged tick falls this far behind stops receiving state.
const MAX_UNACKNOWLEDGED_TICKS: u64 = 180;
const MAX_RESYNCS_PER_SECOND: u32 = 2;
/// Most distinct players one round may count on its scoreboard.
const MAX_PARTICIPANTS: usize = 128;

/// Mirrors `crates/render/src/effects/explosions.rs`'s `landing` filter: `DebrisImpact`
/// events have no sound or HUD effect and only raise landing dust when they pass these
/// thresholds, so the host drops contacts every client would immediately discard.
use crate::sim::simulation_rules::{
    DEBRIS_LANDING_FORCE_MIN as LANDING_FORCE_MIN, DEBRIS_LANDING_GAP_SECONDS as LANDING_GAP_SECONDS,
    DEBRIS_LANDING_HEIGHT_MAX as LANDING_HEIGHT_MAX, DEBRIS_LANDING_MEMORY as LANDING_MEMORY,
    DEBRIS_LANDING_REPEAT_SECONDS as LANDING_REPEAT_SECONDS,
};

#[derive(Clone, Debug)]
struct LandingFilter {
    last: f64,
    recent: [(u32, f64); LANDING_MEMORY],
    cursor: usize,
}

impl Default for LandingFilter {
    fn default() -> Self {
        Self {
            last: -LANDING_GAP_SECONDS,
            recent: [(0, -LANDING_REPEAT_SECONDS); LANDING_MEMORY],
            cursor: 0,
        }
    }
}

impl LandingFilter {
    fn reset(&mut self) {
        *self = Self::default();
    }

    fn accept(&mut self, clock: f64, id: Option<u32>, height: Option<f64>, force: Option<f64>) -> bool {
        let (Some(id), Some(height), Some(force)) = (id, height, force) else {
            return false;
        };
        if height > LANDING_HEIGHT_MAX
            || force < LANDING_FORCE_MIN
            || clock - self.last < LANDING_GAP_SECONDS
            || self
                .recent
                .iter()
                .any(|&(piece, at)| piece == id && clock - at < LANDING_REPEAT_SECONDS)
        {
            return false;
        }
        self.recent[self.cursor] = (id, clock);
        self.cursor = (self.cursor + 1) % LANDING_MEMORY;
        self.last = clock;
        true
    }
}

/// A socket's identity inside the room, chosen by the runtime and never reused.
pub type ConnectionId = u64;

/// What the host asks the transport to do, in order.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum HostEvent {
    Send {
        connection: ConnectionId,
        message: Message,
    },
    /// The same binary message to each of `connections`, in order with what each gets
    /// otherwise: the room's snapshot batches, which a server may compress once for all.
    Broadcast {
        connections: Vec<ConnectionId>,
        message: Vec<u8>,
    },
    Close {
        connection: ConnectionId,
        code: u16,
        reason: String,
    },
    /// Membership, phase or settings changed: publish the directory listing now.
    Changed,
}

/// Everything a new match needs from the runtime.
pub struct MatchHostOptions {
    /// Random per match; clients use it to tell a restarted room from the one they left.
    pub room_epoch: String,
    /// The runtime's monotonic millisecond clock at creation.
    pub now_ms: u64,
    /// Makes a fresh unguessable seat token or player id.
    pub token: Box<dyn FnMut() -> String + Send>,
    /// Seed of the first round's gameplay stream.
    pub seed: u32,
    /// Content version joins must present; [`CONTENT_VERSION`] when `None`.
    pub content_version: Option<String>,
    /// Whether players play under names they typed or only under drawn ones.
    pub names: NameRule,
}

struct Seat {
    player: Player,
    token: String,
    connection: Option<ConnectionId>,
    disconnected_ms: Option<u64>,
    controls: Option<PlayerControls>,
    control_key: Option<Control>,
    suspended: bool,
    /// A suspended seat whose player still watches the battle behind the in-battle
    /// menu: it keeps receiving snapshots and acknowledging them with its pings.
    watching: bool,
}

struct Client {
    player_id: String,
    last_seen_ms: u64,
    observed_tick: u64,
    window_ms: u64,
    count: u32,
    full_window_ms: u64,
    full_count: u32,
    /// What this connection's last seat message left its reader with; every baseline
    /// starts it again on both ends.
    seat_reference: SeatReference,
}

/// The tank a seat's player claims in the simulation.
fn assignment(player: &Player) -> PlayerAssignment {
    PlayerAssignment {
        player_id: player.player_id.clone(),
        name: player.name.clone(),
        team: player.team,
        slot: player.slot as usize,
        kind: player.kind,
    }
}

/// One identity or lifecycle value `lifecycle_changed` compares between ticks.
#[derive(Clone, Debug, PartialEq)]
enum Note {
    Number(u64),
    Text(Option<String>),
}

/// Records each entity's identity and lifecycle state in `seen`, in place, and reports
/// whether anything differed from the previous call: a tank's life, death or occupant,
/// cover destruction or rebuild, pickup availability, or any entity joining or leaving.
fn lifecycle_changed(simulation: &Simulation, seen: &mut Vec<Note>) -> bool {
    struct Recorder<'a> {
        seen: &'a mut Vec<Note>,
        index: usize,
        changed: bool,
    }
    impl Recorder<'_> {
        fn set(&mut self, note: Note) {
            if self.index < self.seen.len() {
                self.seen[self.index] = note;
            } else {
                self.seen.push(note);
            }
            self.changed = true;
        }

        fn number(&mut self, value: u64) {
            if self.seen.get(self.index) != Some(&Note::Number(value)) {
                self.set(Note::Number(value));
            }
            self.index += 1;
        }

        fn text(&mut self, value: Option<&str>) {
            let same = matches!(
                self.seen.get(self.index),
                Some(Note::Text(previous)) if previous.as_deref() == value
            );
            if !same {
                self.set(Note::Text(value.map(str::to_string)));
            }
            self.index += 1;
        }
    }
    let mut note = Recorder {
        seen,
        index: 0,
        changed: false,
    };
    note.number(simulation.tanks.len() as u64);
    for tank in &simulation.tanks {
        note.number(u64::from(tank.id));
        note.number(u64::from(tank.life));
        note.number(u64::from(tank.alive));
        note.text(tank.player_id.as_deref());
    }
    note.number(simulation.covers.len() as u64);
    for cover in &simulation.covers {
        note.number(u64::from(cover.id));
        note.number(u64::from(cover.alive));
    }
    note.number(simulation.fragments.len() as u64);
    for fragment in &simulation.fragments {
        note.number(u64::from(fragment.id));
    }
    note.number(simulation.mines.len() as u64);
    for mine in &simulation.mines {
        note.number(u64::from(mine.id));
    }
    note.number(simulation.pickups.len() as u64);
    for pickup in &simulation.pickups {
        note.number(u64::from(pickup.id));
        note.number(u64::from(pickup.available));
    }
    let total = note.index;
    if note.seen.len() != total {
        note.seen.truncate(total);
        note.changed = true;
    }
    note.changed
}

/// A test or tooling observer run after every simulation step, before its events drain.
pub type TickHook = Box<dyn FnMut(&mut Simulation, u64) + Send>;

/// Owns the simulation and room policy. Call [`advance`](Self::advance) from a timer every
/// [`HOST_INTERVAL_MS`](super::fixed_step_clock::HOST_INTERVAL_MS), or as
/// [`until_next_batch_ms`](Self::until_next_batch_ms) says while a round runs.
pub struct MatchHost {
    pub simulation: Option<Simulation>,
    pub settings: RoomSettings,
    pub phase: RoomPhase,
    pub round_id: u64,
    pub host_id: String,
    pub disposed: bool,
    /// Why the room ended (empty, expired, overload...), for server logs.
    pub dispose_reason: Option<String>,
    /// Runs after each simulation step (see [`TickHook`]).
    pub tick_hook: Option<TickHook>,
    room_epoch: String,
    created_ms: u64,
    token: Box<dyn FnMut() -> String + Send>,
    seed: u32,
    content_version: String,
    names: NameRule,
    seats: Vec<Seat>,
    /// In connection order, like the TypeScript `Map`.
    clients: Vec<(ConnectionId, Client)>,
    /// Everyone who played this round, departed players included, in first-seen order.
    participants: Vec<Player>,
    owners: HashMap<(u32, u32), String>,
    clock: Option<FixedStepClock>,
    /// A round began and the runtime has not yet said when building it ended
    /// ([`round_built`](Self::round_built)).
    build_untimed: bool,
    stream: Option<StateStream>,
    events: Vec<TimedEvent>,
    shot_paths: ShotPathRecorder,
    cursor: u64,
    lifecycle: Vec<Note>,
    /// Frames captured since the last batch: tick, stream seq and body.
    frames: Vec<(u64, u64, Vec<u8>)>,
    /// Bodies of frames already sent, for the next captures to write into.
    spare_frames: Vec<Vec<u8>>,
    /// Each tick's seat commands, kept so a tick with the same seats allocates nothing.
    commands: BTreeMap<u32, VehicleCommand>,
    /// The tanks that gave a command this tick.
    commanded: Vec<u32>,
    /// The bodies moving near one seat's hull, while its batch is written, out of the
    /// tick's awake bodies, read once for every seat.
    moving: Vec<MovingBody>,
    awake: MovingBodies,
    /// The connections a batch goes to, kept between batches.
    streaming: Vec<ConnectionId>,
    empty_since_ms: Option<u64>,
    active_ms: u64,
    scene: Scene,
    landings: LandingFilter,
    out: Vec<HostEvent>,
    input_lapses: u64,
}

type Handled = Result<(), String>;

impl MatchHost {
    pub fn new(options: MatchHostOptions) -> Self {
        Self {
            simulation: None,
            settings: RoomSettings::default(),
            phase: RoomPhase::Lobby,
            round_id: 0,
            host_id: String::new(),
            disposed: false,
            dispose_reason: None,
            tick_hook: None,
            room_epoch: options.room_epoch,
            created_ms: options.now_ms,
            token: options.token,
            seed: options.seed,
            content_version: options
                .content_version
                .unwrap_or_else(|| CONTENT_VERSION.to_string()),
            names: options.names,
            seats: Vec::new(),
            clients: Vec::new(),
            participants: Vec::new(),
            owners: HashMap::new(),
            clock: None,
            build_untimed: false,
            stream: None,
            events: Vec::new(),
            shot_paths: ShotPathRecorder::default(),
            cursor: 0,
            lifecycle: Vec::new(),
            frames: Vec::new(),
            spare_frames: Vec::new(),
            commands: BTreeMap::new(),
            commanded: Vec::new(),
            moving: Vec::new(),
            awake: MovingBodies::default(),
            streaming: Vec::new(),
            empty_since_ms: Some(options.now_ms),
            active_ms: options.now_ms,
            scene: Scene::default(),
            landings: LandingFilter::default(),
            out: Vec::new(),
            input_lapses: 0,
        }
    }

    /// The simulation tick of the current round.
    pub fn tick(&self) -> u64 {
        self.clock.as_ref().map_or(0, |clock| clock.tick)
    }

    /// Elapsed time the fixed-step clock still owes the simulation.
    pub fn debt_ms(&self) -> f64 {
        self.clock.as_ref().map_or(0.0, |clock| clock.debt_ms)
    }

    /// While a round runs, milliseconds from `now_ms` until its next batch of ticks is due;
    /// the runtime's timer should call [`advance`](Self::advance) then. `None` outside
    /// Playing: the clock stops with the round, and its last due time would stay overdue
    /// for the whole Results screen.
    pub fn until_next_batch_ms(&self, now_ms: u64) -> Option<f64> {
        if self.phase != RoomPhase::Playing {
            return None;
        }
        self.clock
            .as_ref()
            .map(|clock| clock.until_next_batch_ms(now_ms as f64))
    }

    /// The runtime's time once a [`receive`](Self::receive) has returned; it calls this
    /// after each one. Building a round's simulation runs inside the call that begins it,
    /// after its `now_ms` was read, and no tick of the round was due meanwhile: the
    /// round's clock counts from here, or the build would be owed to physics as ticks,
    /// and one longer than the clock allows would end the room as it opened. Only the
    /// first report after a round begins counts; later ones change nothing.
    pub fn round_built(&mut self, now_ms: u64) {
        let untimed = std::mem::take(&mut self.build_untimed);
        if untimed && self.phase == RoomPhase::Playing && self.tick() == 0 {
            self.clock = Some(FixedStepClock::new(now_ms as f64));
        }
    }

    /// Connections that hold a seat.
    pub fn connections(&self) -> usize {
        self.clients.len()
    }

    /// Input lapses over every seat and round of this match, for monitoring: held
    /// movement or fire that ran out before the player's next input arrived (see
    /// [`PlayerControls::take_lapses`]).
    pub fn input_lapses(&self) -> u64 {
        self.input_lapses
    }

    /// The events produced since the last call, in order.
    pub fn take_events(&mut self) -> Vec<HostEvent> {
        std::mem::take(&mut self.out)
    }

    /// [`take_events`](Self::take_events) with every broadcast written out as one `Send`
    /// per recipient, in place, for runtimes and tests that handle each connection's
    /// messages on their own.
    pub fn take_sends(&mut self) -> Vec<HostEvent> {
        let mut sends = Vec::with_capacity(self.out.len());
        for event in self.out.drain(..) {
            match event {
                HostEvent::Broadcast {
                    connections,
                    message,
                } => sends.extend(connections.into_iter().map(|connection| HostEvent::Send {
                    connection,
                    message: Message::Binary(message.clone()),
                })),
                event => sends.push(event),
            }
        }
        sends
    }

    /// [`take_events`](Self::take_events) as a drain, keeping the queue's capacity.
    pub fn drain_output(&mut self) -> std::vec::Drain<'_, HostEvent> {
        self.out.drain(..)
    }

    fn send(&mut self, connection: ConnectionId, text: String) {
        self.out.push(HostEvent::Send {
            connection,
            message: Message::Text(text),
        });
    }

    fn close(&mut self, connection: ConnectionId, code: u16, reason: &str) {
        self.out.push(HostEvent::Close {
            connection,
            code,
            reason: reason.to_string(),
        });
    }

    fn error(&mut self, connection: ConnectionId, code: &str, message: &str, fatal: bool) {
        self.send(connection, error_message(code, message, fatal));
        if fatal {
            self.close(connection, 1008, code);
        }
    }

    fn client_index(&self, connection: ConnectionId) -> Option<usize> {
        self.clients.iter().position(|(id, _)| *id == connection)
    }

    fn seat_index(&self, player_id: &str) -> Option<usize> {
        self.seats
            .iter()
            .position(|seat| seat.player.player_id == player_id)
    }

    /// One text message from a connection.
    pub fn receive(&mut self, connection: ConnectionId, text: &str, now_ms: u64) {
        if self.disposed {
            self.error(
                connection,
                "expired",
                "This room has expired. Create a new room.",
                true,
            );
            return;
        }
        if let Err(message) = self.handle(connection, text, now_ms) {
            self.disconnect(connection, now_ms);
            self.error(connection, "invalid-message", &message, true);
        }
    }

    fn handle(&mut self, connection: ConnectionId, text: &str, now_ms: u64) -> Handled {
        if text.len() > MAX_CLIENT_MESSAGE_BYTES {
            return Err("Message too large".into());
        }
        // The frequent messages first, without building a JSON tree; the rest, and any
        // input or ping in another form, through the general reader below.
        if let Some(message) = QuickMessage::parse(text) {
            let Some(client_index) = self.admit(connection, message.round_id(), now_ms)? else {
                return Ok(());
            };
            if message.is_ping() {
                return self.pong(
                    connection,
                    client_index,
                    id_number(message.observed_tick()),
                    checked_number(message.t(), 0.0, MAX_SAFE_INTEGER, false),
                    now_ms,
                );
            }
            let seat = self.seen_seat(client_index, now_ms)?;
            return self.input(
                client_index,
                seat,
                message.input(),
                message.observed_tick(),
                now_ms,
            );
        }
        let message = parse_record(text)?;
        let kind = message.get("type").and_then(Value::as_str);
        if kind == Some("join") {
            if self.client_index(connection).is_some() {
                return Err("Already joined".into());
            }
            return self.join(connection, &message, now_ms);
        }
        let round_id = message.get("roundId").and_then(Value::as_f64);
        let Some(client_index) = self.admit(connection, round_id, now_ms)? else {
            return Ok(());
        };
        if kind == Some("ping") {
            return self.pong(
                connection,
                client_index,
                id(message.get("observedTick")),
                number_in(message.get("t"), 0.0, MAX_SAFE_INTEGER, false),
                now_ms,
            );
        }
        let seat = self.seen_seat(client_index, now_ms)?;
        let tick = self.tick();
        let is_host = self.host_id == self.clients[client_index].1.player_id;
        let playing = self.phase == RoomPhase::Playing;
        match kind.unwrap_or("") {
            "input" => {
                let observed = message.get("observedTick").and_then(Value::as_f64);
                self.input(
                    client_index,
                    seat,
                    read_input_record(&message),
                    observed,
                    now_ms,
                )?;
            }
            "choose" => {
                if playing {
                    return Err("Choices are locked during a round".into());
                }
                let choice = read_player_kind(message.get("kind"))?;
                let side = match message.get("team") {
                    None => self.auto_team(Some(seat)),
                    some => read_team(some)?,
                };
                let Some(slot) = self.free_slot(side, Some(seat)) else {
                    self.error(
                        connection,
                        "team-full",
                        "That team has six reserved seats.",
                        false,
                    );
                    return Ok(());
                };
                let player = &mut self.seats[seat].player;
                player.team = side;
                player.slot = slot as u32;
                player.kind = choice;
                self.active_ms = now_ms;
                self.broadcast_lobby();
            }
            "settings" => {
                if !is_host || playing {
                    return Err("Only the lobby host can change settings".into());
                }
                self.settings = RoomSettings::read(&message)?;
                self.active_ms = now_ms;
                self.broadcast_lobby();
            }
            "start" => {
                if !is_host || playing {
                    return Err("Only the lobby host can start".into());
                }
                self.start(now_ms)?;
            }
            "end" => {
                if !is_host || !playing {
                    return Err("Only the host can end the round".into());
                }
                if let Some(simulation) = self.simulation.as_mut() {
                    simulation.match_state.phase = MatchPhase::Results;
                    simulation.match_state.ended_early = Some(true);
                }
                self.finish(now_ms);
            }
            "suspend" => {
                self.seats[seat].suspended = true;
                self.seats[seat].watching = message.get("watch") == Some(&Value::Bool(true));
                if let (Some(simulation), Some(controls)) =
                    (self.simulation.as_mut(), self.seats[seat].controls.as_mut())
                {
                    controls.suspend(simulation);
                }
                self.send_control(seat);
            }
            "resume" => {
                self.seats[seat].suspended = false;
                self.seats[seat].watching = false;
                if let (Some(simulation), Some(controls)) =
                    (self.simulation.as_mut(), self.seats[seat].controls.as_mut())
                {
                    controls.resume(simulation, now_ms as f64);
                }
                self.restore_score(seat);
                self.clients[client_index].1.observed_tick = tick;
                self.send_control(seat);
                self.send_full_limited(connection, client_index, now_ms)?;
            }
            "resync" => self.send_full_limited(connection, client_index, now_ms)?,
            "leave" => {
                let player_id = self.clients[client_index].1.player_id.clone();
                self.disconnect(connection, now_ms);
                if let Some(seat) = self.seat_index(&player_id) {
                    self.release(seat);
                }
                self.broadcast_lobby();
                self.close(connection, 1000, "Left room");
                if self.seats.is_empty() {
                    self.dispose("empty");
                }
            }
            _ => return Err("Unknown message".into()),
        }
        Ok(())
    }

    /// Counts a message from a joined connection against its rate limit. Messages from
    /// another round are dropped (`None`): a connection only ever belongs to this room
    /// instance, so messages name just the round.
    fn admit(
        &mut self,
        connection: ConnectionId,
        round_id: Option<f64>,
        now_ms: u64,
    ) -> Result<Option<usize>, String> {
        let client_index = self.client_index(connection).ok_or("Join required")?;
        let client = &mut self.clients[client_index].1;
        if now_ms.saturating_sub(client.window_ms) >= 1000 {
            client.window_ms = now_ms;
            client.count = 0;
        }
        client.count += 1;
        if client.count > MAX_MESSAGES_PER_SECOND {
            return Err("Message rate exceeded".into());
        }
        Ok((round_id == Some(self.round_id as f64)).then_some(client_index))
    }

    /// Answers a `ping` whose `observedTick` and `t` read as given.
    fn pong(
        &mut self,
        connection: ConnectionId,
        client_index: usize,
        observed: ReadResult<u64>,
        t: ReadResult<f64>,
        now_ms: u64,
    ) -> Handled {
        let observed = observed?;
        let t = t?;
        let tick = self.tick();
        if observed > tick {
            return Err("Invalid observed tick".into());
        }
        let client = &mut self.clients[client_index].1;
        client.observed_tick = client.observed_tick.max(observed);
        client.last_seen_ms = now_ms;
        let pong = super::json::object(|writer| {
            writer
                .string("type", "pong")
                .number("t", t)
                .int("tick", tick);
        });
        self.send(connection, pong);
        Ok(())
    }

    /// Marks a client heard from this round and finds its seat.
    fn seen_seat(&mut self, client_index: usize, now_ms: u64) -> Result<usize, String> {
        let client = &mut self.clients[client_index].1;
        client.last_seen_ms = now_ms;
        let player_id = &client.player_id;
        self.seats
            .iter()
            .position(|seat| seat.player.player_id == *player_id)
            .ok_or_else(|| "Join required".into())
    }

    /// An `input` message for `seat`, read as `input` (`None` when malformed) with its
    /// `observedTick` as a number.
    fn input(
        &mut self,
        client_index: usize,
        seat: usize,
        input: Option<ControlInput>,
        observed_tick: Option<f64>,
        now_ms: u64,
    ) -> Handled {
        if self.phase != RoomPhase::Playing {
            return Ok(());
        }
        let tick = self.tick();
        let (Some(simulation), Some(controls)) =
            (self.simulation.as_ref(), self.seats[seat].controls.as_mut())
        else {
            return Ok(());
        };
        let arrival = self
            .clock
            .as_ref()
            .map_or(tick + 1, |clock| clock.arrival_tick(now_ms as f64));
        if controls.accept_input_at(simulation, input, tick, arrival, now_ms as f64) {
            let observed = id_number(observed_tick)?;
            let client = &mut self.clients[client_index].1;
            client.observed_tick = client.observed_tick.max(observed);
        }
        Ok(())
    }

    fn free_slot(&self, side: Team, except: Option<usize>) -> Option<usize> {
        (0..TEAM_SLOTS).find(|&slot| {
            !self.seats.iter().enumerate().any(|(index, seat)| {
                Some(index) != except
                    && seat.player.team == side
                    && seat.player.slot as usize == slot
            })
        })
    }

    fn auto_team(&self, except: Option<usize>) -> Team {
        let count = |side: Team| {
            self.seats
                .iter()
                .enumerate()
                .filter(|(index, seat)| Some(*index) != except && seat.player.team == side)
                .count()
        };
        if count(Team::Blue) <= count(Team::Red) {
            Team::Blue
        } else {
            Team::Red
        }
    }

    fn join(&mut self, connection: ConnectionId, message: &Record, now_ms: u64) -> Handled {
        let request = JoinRequest::read(message)?;
        if request.version != u64::from(PROTOCOL_VERSION)
            || request.content_version != self.content_version
        {
            self.error(
                connection,
                "incompatible",
                "Game updated. Reload this page before joining.",
                true,
            );
            return Ok(());
        }
        let found = request
            .token
            .as_ref()
            .and_then(|token| self.seats.iter().position(|seat| &seat.token == token));
        let create = request.create.is_some() && found.is_none() && request.room_epoch.is_none();
        if create && !self.seats.is_empty() {
            self.error(
                connection,
                "room-exists",
                "That room code is already in use. Create another room.",
                true,
            );
            return Ok(());
        }
        if request.existing_room == Some(true) && found.is_none() && self.seats.is_empty() {
            self.error(connection, "room-gone", "This room has ended.", true);
            return Ok(());
        }
        if request.token.is_some()
            && request.room_epoch.as_deref() == Some(self.room_epoch.as_str())
            && found.is_none()
        {
            self.error(
                connection,
                "seat-expired",
                "Your reserved seat expired. Join again to take a new seat.",
                true,
            );
            return Ok(());
        }
        let reset = request
            .room_epoch
            .as_ref()
            .is_some_and(|epoch| *epoch != self.room_epoch);
        let tick = self.tick();
        let seat = match found {
            None => {
                if self.seats.len() >= MAX_PLAYERS {
                    self.error(
                        connection,
                        "room-full",
                        "This room has eight reserved player seats.",
                        true,
                    );
                    return Ok(());
                }
                if self.participants.len() >= MAX_PARTICIPANTS {
                    self.error(
                        connection,
                        "round-full",
                        "This round has reached its participant limit. Try the next round.",
                        true,
                    );
                    return Ok(());
                }
                let preferred = request.team.unwrap_or_else(|| self.auto_team(None));
                let side = if request.team.is_none() && self.free_slot(preferred, None).is_none() {
                    preferred.opponent()
                } else {
                    preferred
                };
                let Some(slot) = self.free_slot(side, None) else {
                    self.error(
                        connection,
                        "team-full",
                        "That team has six reserved seats.",
                        true,
                    );
                    return Ok(());
                };
                let player_id = (self.token)();
                let bot = request.bot == Some(true);
                let name = if bot {
                    self.bot_seat_name(&player_id)
                } else {
                    self.player_seat_name(&request.name, &player_id)
                };
                let player = Player {
                    player_id,
                    name,
                    kind: request.kind,
                    team: side,
                    slot: slot as u32,
                    connected: true,
                    bot,
                    kills: 0,
                    deaths: 0,
                    tank_id: None,
                };
                let token = (self.token)();
                self.seats.push(Seat {
                    player,
                    token,
                    connection: Some(connection),
                    disconnected_ms: None,
                    controls: None,
                    control_key: None,
                    suspended: false,
                    watching: false,
                });
                let seat = self.seats.len() - 1;
                if self.simulation.is_some() {
                    self.seat_tank(seat, now_ms)?;
                    let player = self.seats[seat].player.clone();
                    self.set_participant(player);
                    self.drain_events(tick);
                }
                seat
            }
            Some(seat) => {
                if let Some(old) = self.seats[seat].connection.take() {
                    self.clients.retain(|(id, _)| *id != old);
                    self.close(old, 4001, "Seat reconnected elsewhere");
                }
                let entry = &mut self.seats[seat];
                entry.connection = Some(connection);
                entry.player.connected = true;
                entry.disconnected_ms = None;
                entry.suspended = false;
                entry.watching = false;
                entry.control_key = None;
                if let (Some(simulation), Some(controls)) =
                    (self.simulation.as_mut(), entry.controls.as_mut())
                {
                    controls.resume(simulation, now_ms as f64);
                }
                self.restore_score(seat);
                seat
            }
        };
        let player_id = self.seats[seat].player.player_id.clone();
        self.clients.push((
            connection,
            Client {
                player_id: player_id.clone(),
                last_seen_ms: now_ms,
                observed_tick: tick,
                window_ms: now_ms,
                count: 0,
                full_window_ms: now_ms,
                full_count: 0,
                seat_reference: SeatReference::default(),
            },
        ));
        self.empty_since_ms = None;
        self.active_ms = now_ms;
        if self.host_id.is_empty() {
            self.host_id.clone_from(&player_id);
        }
        let welcome = Welcome {
            version: PROTOCOL_VERSION,
            content_version: self.content_version.clone(),
            room_epoch: self.room_epoch.clone(),
            player_id,
            token: self.seats[seat].token.clone(),
            host_id: self.host_id.clone(),
            reset,
        };
        self.send(connection, welcome.to_json());
        self.broadcast_lobby();
        self.send_control(seat);
        self.send_full(connection);
        if create {
            self.settings = request.create.expect("create implies settings");
            self.start(now_ms)?;
        }
        Ok(())
    }

    /// A new player seat's name: the join's own if it is one a page draws
    /// ([`is_player_name`]) or, where this room seats typed names, one a player may type
    /// ([`typed_player_name`]); else one drawn for the seat. Numbered when someone in the
    /// room already shows it.
    fn player_seat_name(&self, requested: &str, player_id: &str) -> String {
        let typed = match self.names {
            NameRule::Typed => typed_player_name(requested),
            NameRule::DrawnOnly => None,
        };
        let name = if is_player_name(requested) {
            requested.to_string()
        } else {
            typed.unwrap_or_else(|| player_name(name_seed(player_id)))
        };
        self.numbered(name)
    }

    /// A pilot's seat name: a bot's that nobody in the room shows, whatever it asked for.
    fn bot_seat_name(&self, player_id: &str) -> String {
        let deck = shuffled_bot_names(f64::from(name_seed(player_id) as u32));
        deck.iter()
            .find(|name| !self.name_shown(name))
            .map_or_else(|| self.numbered(deck[0].to_string()), |name| name.to_string())
    }

    /// `name`, or `name 2`, `name 3`... when another seat, tank or departed player of the
    /// round shows it ([`numbered_name`]).
    fn numbered(&self, name: String) -> String {
        if !self.name_shown(&name) {
            return name;
        }
        (2..)
            .map(|number| numbered_name(&name, number))
            .find(|numbered| !self.name_shown(numbered))
            .expect("numbered names never run out")
    }

    fn name_shown(&self, name: &str) -> bool {
        self.seats.iter().any(|seat| seat.player.name == name)
            || self.participants.iter().any(|player| player.name == name)
            || self.simulation.as_ref().is_some_and(|simulation| {
                simulation.tanks.iter().any(|tank| {
                    tank.name == name || tank.away_player.as_deref() == Some(name)
                })
            })
    }

    /// A returning player's tank shows their own score again, not their stand-in's.
    fn restore_score(&mut self, seat: usize) {
        let entry = &self.seats[seat];
        let (Some(simulation), Some(controls)) = (self.simulation.as_mut(), &entry.controls)
        else {
            return;
        };
        if let Some(index) = simulation.tank_index(controls.tank_id) {
            let tank = &mut simulation.tanks[index];
            if tank.away_player.is_none() {
                tank.kills = entry.player.kills;
                tank.deaths = entry.player.deaths;
            }
        }
    }

    /// Claims a tank for a seat that joined a round already built.
    fn seat_tank(&mut self, seat: usize, now_ms: u64) -> Handled {
        let simulation = self.simulation.as_mut().expect("a round is built");
        let index = claim_player_tank(simulation, &assignment(&self.seats[seat].player));
        simulation.tanks[index].bot = self.seats[seat].player.bot;
        let tank_id = simulation.tanks[index].id;
        let controls =
            PlayerControls::new(simulation, tank_id, now_ms as f64, !simulation.humans_only)?;
        self.remember_owner(index);
        let entry = &mut self.seats[seat];
        entry.player.tank_id = Some(tank_id);
        entry.controls = Some(controls);
        Ok(())
    }

    fn set_participant(&mut self, player: Player) {
        match self
            .participants
            .iter_mut()
            .find(|entry| entry.player_id == player.player_id)
        {
            Some(entry) => *entry = player,
            None => self.participants.push(player),
        }
    }

    /// The room's public listing. Valid after disposal, with `players: 0`.
    pub fn directory_entry(&self, room: &str) -> RoomListing {
        let time = self
            .simulation
            .as_ref()
            .map_or(f64::from(self.settings.round_minutes * 60), |simulation| {
                simulation.match_state.time
            });
        RoomListing {
            room: room.to_string(),
            content_version: self.content_version.clone(),
            map_mode: self.settings.map_mode.as_str().to_string(),
            difficulty: self.settings.difficulty.as_str().to_string(),
            humans_only: self.settings.humans_only,
            round_minutes: self.settings.round_minutes,
            players: self.clients.len() as u32,
            reserved: self.seats.len() as u32,
            phase: self.phase,
            round_id: self.round_id,
            time: time.ceil().max(0.0) as u32,
            scores: self
                .simulation
                .as_ref()
                .map_or([0, 0], |simulation| simulation.match_state.scores),
        }
    }

    fn remember_owner(&mut self, tank_index: usize) {
        let Some(simulation) = self.simulation.as_ref() else {
            return;
        };
        let tank = &simulation.tanks[tank_index];
        // A stand-in's lives are its own (`set_driver`): their ordnance credits no player.
        if tank.away_player.is_some() {
            return;
        }
        if let Some(player) = &tank.player_id {
            self.owners
                .entry((tank.id, tank.life))
                .or_insert_with(|| player.clone());
        }
    }

    fn start(&mut self, now_ms: u64) -> Handled {
        // Held until the new round is built: a structure laid out for this map before is
        // taken again rather than laid out anew (`HeldLayouts`).
        let laid_out: Vec<_> = self
            .simulation
            .take()
            .into_iter()
            .flat_map(|last_round| last_round.covers)
            .filter_map(|cover| cover.structure.map(|state| state.layout))
            .collect();
        self.round_id += 1;
        self.cursor = 0;
        self.events.clear();
        self.landings.reset();
        self.shot_paths.clear();
        self.owners.clear();
        self.participants.clear();
        let players: Vec<PlayerAssignment> = self
            .seats
            .iter()
            .map(|seat| assignment(&seat.player))
            .collect();
        let seed = self.seed.wrapping_add(self.round_id as u32).wrapping_sub(1);
        let mut simulation = create_multiplayer_simulation(
            f64::from(seed),
            &players,
            MultiplayerOptions {
                map_mode: Some(self.settings.map_mode),
                difficulty: Some(self.settings.difficulty),
                round: Some(self.round_id as u32),
                humans_only: Some(self.settings.humans_only),
            },
        )?;
        drop(laid_out);
        simulation.match_state.time = f64::from(self.settings.round_minutes * 60);
        simulation.projectile_moves = Some(Vec::new());
        simulation.shooter_rewind = Some(ShooterRewind::default());
        self.clock = Some(FixedStepClock::new(now_ms as f64));
        self.build_untimed = true;
        self.stream = Some(StateStream::new(&self.room_epoch, self.round_id));
        for (_, client) in &mut self.clients {
            client.observed_tick = 0;
        }
        let bot_takeover = !simulation.humans_only;
        self.simulation = Some(simulation);
        for seat in 0..self.seats.len() {
            let simulation = self.simulation.as_ref().expect("just built");
            let player_id = &self.seats[seat].player.player_id;
            let index = simulation
                .tanks
                .iter()
                .position(|tank| tank.player_id.as_deref() == Some(player_id))
                .expect("every seat has a tank");
            let tank_id = simulation.tanks[index].id;
            let pilot = self.seats[seat].player.bot;
            let simulation = self.simulation.as_mut().expect("just built");
            simulation.tanks[index].bot = pilot;
            let mut controls =
                PlayerControls::new(simulation, tank_id, now_ms as f64, bot_takeover)?;
            let entry = &mut self.seats[seat];
            entry.player.tank_id = Some(tank_id);
            entry.player.kills = 0;
            entry.player.deaths = 0;
            let player = entry.player.clone();
            let idle = entry.connection.is_none() || entry.suspended;
            entry.control_key = None;
            if idle {
                controls.suspend(self.simulation.as_mut().expect("just built"));
            }
            self.seats[seat].controls = Some(controls);
            self.set_participant(player);
            self.remember_owner(index);
        }
        let simulation = self.simulation.as_mut().expect("just built");
        simulation.start();
        self.phase = RoomPhase::Playing;
        self.active_ms = now_ms;
        self.lifecycle.clear();
        lifecycle_changed(simulation, &mut self.lifecycle);
        self.frames.clear();
        self.broadcast_lobby();
        for seat in 0..self.seats.len() {
            self.send_control(seat);
            if let Some(connection) = self.seats[seat].connection {
                self.send_full(connection);
            }
        }
        Ok(())
    }

    fn drain_events(&mut self, tick: u64) {
        let Some(simulation) = self.simulation.as_mut() else {
            return;
        };
        // A bot standing in for an away player keeps its own score: its deaths are not the
        // player's, and its kills credit nobody, since its lives have no owner.
        let mut events = std::mem::take(&mut simulation.events);
        let simulation = &*simulation;
        let stand_in = |tank: Option<u32>| {
            tank.and_then(|id| simulation.tank_index(id))
                .is_some_and(|index| simulation.tanks[index].away_player.is_some())
        };
        let elapsed = simulation.elapsed;
        for event in events.drain(..) {
            if event.kind == SimEventType::DebrisImpact
                && !self
                    .landings
                    .accept(elapsed, event.id, event.height, event.force)
            {
                continue;
            }
            if event.kind == SimEventType::Death {
                if let Some(victim) = self
                    .seats
                    .iter_mut()
                    .find(|seat| seat.player.tank_id.is_some() && seat.player.tank_id == event.id)
                    .filter(|_| !stand_in(event.id))
                {
                    victim.player.deaths += 1;
                }
                let owner_id = match (event.owner, event.owner_life) {
                    (Some(owner), Some(life)) => self.owners.get(&(owner, life)).cloned(),
                    _ => None,
                };
                if let Some(owner_id) = owner_id {
                    let credit = event.owner != event.id;
                    let owner = match self
                        .seats
                        .iter_mut()
                        .find(|seat| seat.player.player_id == owner_id)
                    {
                        Some(seat) => Some(&mut seat.player),
                        None => self
                            .participants
                            .iter_mut()
                            .find(|player| player.player_id == owner_id),
                    };
                    if let Some(owner) = owner
                        && credit
                        && Some(owner.team) != event.team
                    {
                        owner.kills += 1;
                    }
                }
            }
            self.cursor += 1;
            self.events.push(TimedEvent {
                event_id: self.cursor,
                tick: tick as f64,
                event,
            });
        }
        // Hand the emptied queue back, keeping its capacity.
        self.simulation
            .as_mut()
            .expect("checked above")
            .events = events;
        for seat in 0..self.seats.len() {
            let player = &self.seats[seat].player;
            // Most ticks leave the scoreboard unchanged; keep its owned strings until
            // a score or seat change actually needs a new participant record.
            if !self.participants.iter().any(|entry| entry == player) {
                self.set_participant(player.clone());
            }
            let Some(tank_id) = self.seats[seat].controls.as_ref().map(|c| c.tank_id) else {
                continue;
            };
            let simulation = self.simulation.as_mut().expect("checked above");
            if let Some(index) = simulation.tank_index(tank_id) {
                let tank = &mut simulation.tanks[index];
                if tank.away_player.is_none() {
                    tank.kills = self.seats[seat].player.kills;
                    tank.deaths = self.seats[seat].player.deaths;
                }
                self.remember_owner(index);
            }
        }
    }

    /// The host timer: expire the room or seats, drop connections that stopped consuming
    /// state, step the simulation by the elapsed fixed steps and send snapshot batches.
    pub fn advance(&mut self, now_ms: u64) {
        if self.disposed {
            return;
        }
        let playing = self.phase == RoomPhase::Playing;
        let age = now_ms.saturating_sub(self.created_ms);
        if self
            .empty_since_ms
            .is_some_and(|since| now_ms.saturating_sub(since) >= EMPTY_GRACE_MS)
            // Past its lifetime a room lets the battle under way finish, then closes
            // instead of hosting another.
            || age >= MAX_ROOM_MS + if playing { MAX_BATTLE_OVERRUN_MS } else { 0 }
            || (!playing && now_ms.saturating_sub(self.active_ms) >= ROOM_IDLE_MS)
        {
            self.dispose("expired");
            return;
        }
        let mut changed = false;
        let expired: Vec<String> = self
            .seats
            .iter()
            .filter(|seat| {
                seat.disconnected_ms
                    .is_some_and(|since| now_ms.saturating_sub(since) >= EMPTY_GRACE_MS)
            })
            .map(|seat| seat.player.player_id.clone())
            .collect();
        for player_id in expired {
            if let Some(seat) = self.seat_index(&player_id) {
                self.release(seat);
                changed = true;
            }
        }
        let tick = self.tick();
        let stale: Vec<ConnectionId> = self
            .clients
            .iter()
            .filter(|(_, client)| {
                // A hidden or preparing seat gets no stream to acknowledge; a watching one does.
                let suspended = self
                    .seat_index(&client.player_id)
                    .is_some_and(|seat| self.seats[seat].suspended && !self.seats[seat].watching);
                now_ms.saturating_sub(client.last_seen_ms) > CLIENT_TIMEOUT_MS
                    || (!suspended
                        && tick.saturating_sub(client.observed_tick) > MAX_UNACKNOWLEDGED_TICKS)
            })
            .map(|(connection, _)| *connection)
            .collect();
        for connection in stale {
            self.disconnect(connection, now_ms);
            self.close(connection, 4002, "Connection is not consuming state");
        }
        if self.phase == RoomPhase::Playing {
            let mut clock = self.clock.take().expect("a playing room has a clock");
            let kept_up = clock.advance(now_ms as f64, |tick| self.step(tick, now_ms));
            self.clock = Some(clock);
            if !kept_up {
                self.dispose("overload");
                return;
            }
            for seat in 0..self.seats.len() {
                // Synchronize post-step deaths/respawns before publishing the next control epoch.
                if let (Some(simulation), Some(controls)) =
                    (self.simulation.as_ref(), self.seats[seat].controls.as_mut())
                {
                    controls.refresh_life(simulation);
                }
                self.send_control(seat);
            }
            self.broadcast_snapshot();
            if self
                .simulation
                .as_ref()
                .is_some_and(|simulation| simulation.match_state.phase == MatchPhase::Results)
            {
                self.finish(now_ms);
            }
        }
        if changed {
            self.broadcast_lobby();
        }
    }

    fn step(&mut self, tick: u64, now_ms: u64) {
        let Some(simulation) = self.simulation.as_mut() else {
            return;
        };
        if simulation.match_state.phase != MatchPhase::Playing {
            return;
        }
        // The map keeps last tick's entries, overwritten in place, so its nodes stay;
        // tanks that gave no command this tick leave it.
        let (commands, commanded) = (&mut self.commands, &mut self.commanded);
        commanded.clear();
        for seat in &mut self.seats {
            if let Some(controls) = seat.controls.as_mut() {
                let command = controls.command(simulation, tick, now_ms as f64);
                self.input_lapses += controls.take_lapses();
                if let Some(command) = command {
                    commands.insert(controls.tank_id, command);
                    commanded.push(controls.tank_id);
                }
            }
        }
        commands.retain(|tank, _| commanded.contains(tank));
        simulation.step_with(commands);
        if let Some(hook) = self.tick_hook.as_mut() {
            hook(simulation, tick);
        }
        self.shot_paths.follow(simulation, tick);
        self.drain_events(tick);
        // Intermediate deaths/respawns and membership changes survive batching several ticks.
        let simulation = self.simulation.as_ref().expect("stepped above");
        if lifecycle_changed(simulation, &mut self.lifecycle) {
            self.capture_frame(tick);
        }
    }

    fn broadcast_snapshot(&mut self) {
        if self.simulation.is_none() || self.stream.is_none() {
            return;
        }
        let tick = self.tick();
        if self.frames.last().map(|(frame_tick, _, _)| *frame_tick) != Some(tick)
            || !self.events.is_empty()
            || !self.shot_paths.entries().is_empty()
        {
            self.capture_frame(tick);
        }
        // Hidden or preparing clients receive a fresh baseline on resume, not an
        // accumulating stream; a client watching behind its menu keeps the stream.
        let mut streaming = std::mem::take(&mut self.streaming);
        streaming.clear();
        streaming.extend(self.clients.iter().filter_map(|(connection, client)| {
            let seat = self.seat_index(&client.player_id)?;
            let seat = &self.seats[seat];
            (!seat.suspended || seat.watching).then_some(*connection)
        }));
        let mut frames = std::mem::take(&mut self.frames);
        if !streaming.is_empty() {
            // Every client gets the same batches, in sequence order; one that took a
            // baseline since some of their frames were captured skips those. Clients read at
            // most MAX_BATCH_FRAMES per message; seats joining between two intervals each
            // add a frame, so a longer run goes out as several batches.
            for chunk in frames.chunks(MAX_BATCH_FRAMES) {
                let (first_seq, last_tick) = (chunk[0].1, chunk[chunk.len() - 1].0);
                // Room for the header, and for each frame its body, tick offset and length.
                let size = 16 + chunk
                    .iter()
                    .map(|(_, _, body)| body.len() + 6)
                    .sum::<usize>();
                let mut message = Vec::with_capacity(size);
                write_snapshot_header(&mut message, self.round_id, last_tick, first_seq, chunk.len());
                for (index, (frame_tick, _, body)) in chunk.iter().enumerate() {
                    let last = index + 1 == chunk.len();
                    write_snapshot_frame(&mut message, last_tick, *frame_tick, body, last);
                }
                self.out.push(HostEvent::Broadcast {
                    connections: streaming.clone(),
                    message,
                });
            }
        }
        let mut moving = std::mem::take(&mut self.moving);
        let mut awake = std::mem::take(&mut self.awake);
        let mut awake_read = false;
        // Then each seat's own message: what the host applied and holds for it.
        for &connection in &streaming {
            let Some(client) = self.client_index(connection) else {
                continue;
            };
            let Some(seat) = self.seat_index(&self.clients[client].1.player_id) else {
                continue;
            };
            let controls = self.seats[seat].controls.as_ref();
            let ack = controls.map(|controls| controls.ack).unwrap_or_default();
            // A watching client still needs the acknowledgement but draws
            // its stand-in from the shared scene. Pilots drive their own hull.
            let simulation = self.simulation.as_ref().expect("checked above");
            let index = controls
                .and_then(|controls| simulation.tank_index(controls.tank_id))
                .filter(|&index| simulation.tanks[index].driver == Driver::Human);
            let hull = index.and_then(|index| HullState::capture(simulation, index, tick));
            // And what moves near it, which prediction carries on.
            moving.clear();
            if let (Some(index), Some(_)) = (index, hull) {
                if !awake_read {
                    awake.collect(simulation);
                    awake_read = true;
                }
                awake.near(simulation, index, &mut moving);
            }
            let mut message = Vec::with_capacity(64);
            write_seat(
                &mut message,
                &ack,
                hull.as_ref().map(|hull| (hull, moving.as_slice())),
                &mut self.clients[client].1.seat_reference,
            );
            self.out.push(HostEvent::Send {
                connection,
                message: Message::Binary(message),
            });
        }
        self.streaming = streaming;
        self.moving = moving;
        self.awake = awake;
        for (_, _, body) in frames.drain(..) {
            if self.spare_frames.len() < MAX_BATCH_FRAMES {
                self.spare_frames.push(body);
            }
        }
        self.frames = frames;
    }

    fn capture_frame(&mut self, tick: u64) {
        let (Some(simulation), Some(stream)) = (self.simulation.as_ref(), self.stream.as_mut())
        else {
            return;
        };
        self.scene.capture_from(simulation);
        let mut frame = self.spare_frames.pop().unwrap_or_default();
        frame.clear();
        stream.snapshot_into(
            &mut self.scene,
            tick,
            &self.events,
            self.shot_paths.entries(),
            &mut frame,
        );
        self.frames.push((tick, stream.seq, frame));
        self.events.clear();
        self.shot_paths.clear_entries();
    }

    fn send_control(&mut self, seat: usize) {
        let entry = &self.seats[seat];
        let (Some(connection), Some(controls), Some(simulation)) = (
            entry.connection,
            entry.controls.as_ref(),
            self.simulation.as_ref(),
        ) else {
            return;
        };
        let Some(index) = simulation.tank_index(controls.tank_id) else {
            return;
        };
        let tank = &simulation.tanks[index];
        if entry.control_key.as_ref().is_some_and(|previous| {
            previous.round_id == self.round_id
                && previous.tank_id == tank.id
                && previous.life == tank.life
                && previous.control_epoch == controls.control_epoch
                && previous.driver == tank.driver
        }) {
            return;
        }
        let control = Control {
            room_epoch: self.room_epoch.clone(),
            round_id: self.round_id,
            tank_id: tank.id,
            life: tank.life,
            control_epoch: controls.control_epoch,
            driver: tank.driver,
        };
        let text = control.to_json();
        self.seats[seat].control_key = Some(control);
        self.send(connection, text);
    }

    fn send_full_limited(
        &mut self,
        connection: ConnectionId,
        client_index: usize,
        now_ms: u64,
    ) -> Handled {
        let client = &mut self.clients[client_index].1;
        if now_ms.saturating_sub(client.full_window_ms) >= 1000 {
            client.full_window_ms = now_ms;
            client.full_count = 0;
        }
        client.full_count += 1;
        if client.full_count > MAX_RESYNCS_PER_SECOND {
            return Err("Too many full-state requests".into());
        }
        self.send_full(connection);
        Ok(())
    }

    fn send_full(&mut self, connection: ConnectionId) {
        let tick = self.tick();
        let (Some(simulation), Some(stream)) = (self.simulation.as_ref(), self.stream.as_ref())
        else {
            return;
        };
        // Frames carry differences from the stream's previous scene, so a baseline must
        // show exactly that scene. Seats and commands can change the simulation between
        // frames; capture those changes as a frame first (the client skips it). Pending
        // events need no frame: the baseline's cursor tells the client which it holds.
        if let Some(previous) = stream.previous() {
            self.scene.capture_from(simulation);
            // Pending path entries must reach the stream too, or the baseline's shells
            // would be launched again by the next frame.
            if self.scene != *previous || !self.shot_paths.entries().is_empty() {
                self.capture_frame(tick);
                if self.phase != RoomPhase::Playing {
                    // No batch follows outside play; nobody needs the frame.
                    self.frames.clear();
                }
            }
        }
        let (Some(simulation), Some(stream)) = (self.simulation.as_ref(), self.stream.as_mut())
        else {
            return;
        };
        let message = stream.full(tick, self.cursor, self.shot_paths.paths(), || {
            Scene::capture(simulation)
        });
        if let Some(index) = self.client_index(connection) {
            // The client starts reading seat messages again from this baseline.
            self.clients[index].1.seat_reference = SeatReference::default();
        }
        self.out.push(HostEvent::Send {
            connection,
            message: Message::Binary(message),
        });
    }

    fn finish(&mut self, now_ms: u64) {
        self.phase = RoomPhase::Results;
        self.active_ms = now_ms;
        // The simulation steps no more, so shells in flight end where they stopped.
        self.shot_paths.end_all();
        // END BATTLE can arrive outside a timer callback, so publish its final state too.
        self.broadcast_snapshot();
        self.broadcast_lobby();
    }

    fn broadcast_lobby(&mut self) {
        let body = Lobby {
            room_epoch: self.room_epoch.clone(),
            round_id: self.round_id,
            phase: self.phase,
            host_id: self.host_id.clone(),
            players: self.seats.iter().map(|seat| seat.player.clone()).collect(),
            scoreboard: self.participants.clone(),
            settings: self.settings,
        }
        .to_json();
        let connections: Vec<ConnectionId> = self.clients.iter().map(|(id, _)| *id).collect();
        for connection in connections {
            self.send(connection, body.clone());
        }
        self.out.push(HostEvent::Changed);
    }

    /// The connection is gone. Its seat, if any, stays reserved for the reconnect grace.
    /// Unknown connections are ignored.
    pub fn disconnect(&mut self, connection: ConnectionId, now_ms: u64) {
        let Some(index) = self.client_index(connection) else {
            return;
        };
        let (_, client) = self.clients.remove(index);
        if let Some(seat) = self.seat_index(&client.player_id) {
            let entry = &mut self.seats[seat];
            entry.connection = None;
            entry.disconnected_ms = Some(now_ms);
            entry.player.connected = false;
            if let (Some(simulation), Some(controls)) =
                (self.simulation.as_mut(), entry.controls.as_mut())
            {
                controls.suspend(simulation);
            }
        }
        if self.host_id == client.player_id {
            self.host_id = self
                .seats
                .iter()
                .find(|seat| seat.connection.is_some())
                .map(|seat| seat.player.player_id.clone())
                .unwrap_or_default();
        }
        if self.clients.is_empty() {
            self.empty_since_ms = Some(now_ms);
        }
        self.broadcast_lobby();
    }

    fn release(&mut self, seat: usize) {
        let entry = self.seats.remove(seat);
        if let (Some(controls), Some(simulation)) = (entry.controls, self.simulation.as_mut()) {
            release_player_tank(simulation, controls.tank_id);
            self.set_participant(Player {
                connected: false,
                ..entry.player
            });
        }
    }

    /// Ends the match now: every connection gets `room-reset` and a 1012 close. Calling it
    /// again does nothing.
    pub fn dispose(&mut self, reason: &str) {
        if self.disposed {
            return;
        }
        self.disposed = true;
        self.dispose_reason = Some(reason.to_string());
        let reset = room_reset_message(&self.room_epoch, reason);
        let connections: Vec<ConnectionId> = self.clients.iter().map(|(id, _)| *id).collect();
        for connection in connections {
            self.send(connection, reset.clone());
            self.close(connection, 1012, reason);
        }
        self.clients.clear();
        self.seats.clear();
        self.events.clear();
        self.shot_paths.clear();
        self.frames.clear();
        self.participants.clear();
        self.owners.clear();
        self.simulation = None;
        self.clock = None;
        self.stream = None;
        self.out.push(HostEvent::Changed);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn landing_filter_drops_silent_and_throttled_debris_impacts() {
        let mut filter = LandingFilter::default();
        // Missing fields, too high, or too weak.
        assert!(!filter.accept(1.0, None, Some(1.0), Some(200.0)));
        assert!(!filter.accept(1.0, Some(1), Some(3.0), Some(200.0)));
        assert!(!filter.accept(1.0, Some(1), Some(1.0), Some(100.0)));
        // First audible landing passes.
        assert!(filter.accept(1.0, Some(1), Some(1.0), Some(200.0)));
        // Within global 60 ms cooldown -> dropped.
        assert!(!filter.accept(1.03, Some(2), Some(1.0), Some(200.0)));
        // Same piece within 4 s repeat window -> dropped; another piece after 60 ms -> kept.
        assert!(!filter.accept(2.0, Some(1), Some(1.0), Some(200.0)));
        assert!(filter.accept(2.0, Some(2), Some(1.0), Some(200.0)));
        // Same piece after 4 s -> kept again.
        assert!(filter.accept(5.1, Some(1), Some(1.0), Some(200.0)));
    }

    #[test]
    fn a_round_that_cannot_be_built_leaves_no_simulation() {
        let mut host = MatchHost::new(MatchHostOptions {
            room_epoch: "test-room".into(),
            now_ms: 0,
            token: Box::new(|| "credential-1".into()),
            seed: 4242,
            content_version: None,
            names: NameRule::Typed,
        });
        let join = serde_json::json!({
            "type": "join",
            "version": PROTOCOL_VERSION,
            "contentVersion": CONTENT_VERSION,
            "name": "alice",
            "kind": "balanced",
        });
        host.receive(1, &join.to_string(), 0);
        host.start(0).expect("a valid seat");
        assert!(host.simulation.is_some());
        host.seats[0].player.name.clear();
        host.start(0).expect_err("a seat without a name");
        assert!(host.simulation.is_none());
    }
}
