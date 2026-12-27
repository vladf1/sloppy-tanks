//! The browser session state machine against the real host, wired in memory with one
//! clock: joining, arena preparation, baselines, input cadence and acks, pause and resume,
//! reconnects that keep the seat, and every way a connection ends.

use crate::net_support;

use std::collections::{BTreeMap, BTreeSet};
use std::sync::{Arc, Mutex};

use net_support::{
    Sweep, assert_drawn_where_simulated, fire_from, set_linvel, set_translation, test_host,
};

use sloppy_core::net::client::{
    ClientAction, ClientConfig, ClientNotice, EndCause, LocalInput, NetworkClient, SavedSeat,
};
use sloppy_core::net::feel_readings::Samples;
use sloppy_core::net::fixed_step_clock::{HOST_INTERVAL_MS, SIMULATION_STEP_MS};
use sloppy_core::net::match_host::{HostEvent, MatchHost};
use sloppy_core::net::player_controls::{Aim, read_input};
use sloppy_core::net::protocol::{
    FULL_MESSAGE, JoinChoice, Message, RoomPhase, RoomSettings, SNAPSHOT_MESSAGE,
};
use sloppy_core::net::transport_delay::DelaySettings;
use sloppy_core::sim::Tank;
use sloppy_core::sim::combat_rules::COMBAT;
use sloppy_core::sim::difficulty::Difficulty;
use sloppy_core::sim::map_options::MapId;
use sloppy_core::sim::math::{Point3, Vec2, distance};
use sloppy_core::sim::render_state::RenderShot;
use sloppy_core::sim::types::{
    AmmoSelection, Driver, SimEvent, SimEventType, Team, VehicleKind, Weapon,
};

const FRAME_MS: f64 = 1000.0 / 60.0;

struct Peer {
    client: NetworkClient,
    /// The open socket: its id and the host connection behind it.
    socket: Option<(u32, u64)>,
    notices: Vec<ClientNotice>,
    saved: Option<SavedSeat>,
    /// Sockets the page opened but has not yet reported open.
    opening: Vec<(u32, u64)>,
    input: LocalInput,
    frames: usize,
    /// Hold the renderer's reply to PrepareArena while the room keeps running.
    defer_prepare: bool,
    /// The page draws no frames until then, like a tab stalled by garbage collection.
    stalled_until: f64,
    /// Every drawn frame's time, shells and events, while recording.
    recording: bool,
    drawn: Vec<DrawnFrame>,
}

/// What one page frame drew.
struct DrawnFrame {
    now: f64,
    shots: Vec<RenderShot>,
    events: Vec<SimEvent>,
    /// The viewer's hull and the movable cover.
    viewer: Option<Point3>,
    movable: Vec<(u32, Point3)>,
}

struct Network {
    host: MatchHost,
    peers: Vec<Peer>,
    now: f64,
    next_connection: u64,
    /// Host connection → (peer, socket).
    routes: BTreeMap<u64, (usize, u32)>,
    next_host_tick: f64,
    /// Until then the host's messages queue up, as behind a TCP resend, and then arrive
    /// together.
    stalled_until: f64,
    held: Vec<HostEvent>,
    /// Host connections whose path died: it swallows packets both ways, closes included,
    /// and neither side hears of it.
    dead: BTreeSet<u64>,
    /// New sockets never open.
    unreachable: bool,
    /// Page frame intervals, repeated; uneven ones step zero or two ticks some frames.
    frame_ms: Vec<f64>,
    frame: usize,
    /// Whether pages added from now on draw enemy shells toward their present, and ask
    /// the host to judge their shells where they saw the targets.
    dodger_first: bool,
    shooter_first: bool,
}

fn choice(name: &str, create: Option<RoomSettings>) -> JoinChoice {
    JoinChoice {
        name: name.into(),
        kind: VehicleKind::Balanced,
        team: None,
        create,
        existing_room: None,
        bot: false,
    }
}

fn settings(map: MapId) -> RoomSettings {
    RoomSettings {
        map_mode: map,
        difficulty: Difficulty::Normal,
        humans_only: false,
        round_minutes: 5,
    }
}

/// A page's session for room ABCDEFGH on the local server.
fn client(
    saved_seat: Option<SavedSeat>,
    delay: Option<DelaySettings>,
    dodger_first: bool,
    shooter_first: bool,
) -> NetworkClient {
    NetworkClient::new(ClientConfig {
        server_url: "ws://127.0.0.1:8787/".into(),
        room: "ABCDEFGH".into(),
        saved_seat,
        delay,
        seed: 7,
        dodger_first,
        shooter_first,
    })
}

impl Network {
    fn new() -> Self {
        Self {
            host: test_host("epoch-1", 4242, None),
            peers: Vec::new(),
            now: 0.0,
            next_connection: 0,
            routes: BTreeMap::new(),
            next_host_tick: HOST_INTERVAL_MS.ceil(),
            stalled_until: 0.0,
            held: Vec::new(),
            dead: BTreeSet::new(),
            unreachable: false,
            frame_ms: vec![FRAME_MS],
            frame: 0,
            dodger_first: true,
            shooter_first: true,
        }
    }

    fn add(&mut self, saved_seat: Option<SavedSeat>, delay: Option<DelaySettings>) -> usize {
        self.peers.push(Peer {
            client: client(saved_seat, delay, self.dodger_first, self.shooter_first),
            socket: None,
            notices: Vec::new(),
            saved: None,
            opening: Vec::new(),
            input: LocalInput::default(),
            frames: 0,
            defer_prepare: false,
            stalled_until: 0.0,
            recording: false,
            drawn: Vec::new(),
        });
        self.peers.len() - 1
    }

    /// Performs every pending client action and host event until both are quiet.
    fn settle(&mut self) {
        loop {
            let mut busy = false;
            for index in 0..self.peers.len() {
                let actions = self.peers[index].client.take_actions();
                busy |= !actions.is_empty();
                for action in actions {
                    self.perform(index, action);
                }
                let notices = self.peers[index].client.take_notices();
                self.respond(index, &notices);
                self.peers[index].notices.extend(notices);
            }
            let mut events = self.host.take_sends();
            busy |= !events.is_empty();
            if self.now < self.stalled_until {
                self.held.append(&mut events);
            } else {
                events.splice(0..0, std::mem::take(&mut self.held));
            }
            for event in events {
                self.deliver(event);
            }
            if !busy {
                break;
            }
        }
    }

    fn perform(&mut self, index: usize, action: ClientAction) {
        let now = self.now;
        match action {
            ClientAction::OpenSocket { socket, url } => {
                assert_eq!(url, "ws://127.0.0.1:8787/room/ABCDEFGH");
                self.next_connection += 1;
                self.peers[index]
                    .opening
                    .push((socket, self.next_connection));
            }
            ClientAction::Send { socket, text } => {
                let Some((current, connection)) = self.peers[index].socket else {
                    return;
                };
                if current == socket && !self.dead.contains(&connection) {
                    self.host.receive(connection, &text, now as u64);
                }
            }
            ClientAction::CloseSocket { socket } => {
                if let Some((current, connection)) = self.peers[index].socket
                    && current == socket
                {
                    self.peers[index].socket = None;
                    // The closing handshake of a dead path never ends.
                    if !self.dead.contains(&connection) {
                        self.routes.remove(&connection);
                        self.host.disconnect(connection, now as u64);
                        self.peers[index].client.socket_closed(socket, 1005, now);
                    }
                }
                self.peers[index].opening.retain(|(id, _)| *id != socket);
            }
            ClientAction::SaveSeat { token, room_epoch } => {
                self.peers[index].saved = Some(SavedSeat { token, room_epoch });
            }
            ClientAction::ForgetSeat => self.peers[index].saved = None,
        }
    }

    /// The page's renderer: normally prepares arenas and draws baselines at once.
    fn respond(&mut self, index: usize, notices: &[ClientNotice]) {
        let now = self.now;
        for notice in notices {
            match notice {
                ClientNotice::PrepareArena {
                    round_id,
                    room_epoch,
                } if !self.peers[index].defer_prepare => {
                    assert!(self.peers[index].client.arena_state().is_some());
                    self.peers[index]
                        .client
                        .arena_prepared(*round_id, room_epoch, now);
                }
                ClientNotice::ShowBaseline { baseline } => {
                    assert!(self.peers[index].client.display().is_some());
                    self.peers[index].client.baseline_shown(*baseline, now);
                }
                _ => {}
            }
        }
    }

    fn deliver(&mut self, event: HostEvent) {
        let now = self.now;
        if let HostEvent::Send { connection, .. } | HostEvent::Close { connection, .. } = &event
            && self.dead.contains(connection)
        {
            return;
        }
        match event {
            HostEvent::Send {
                connection,
                message,
            } => {
                if let Some(&(peer, socket)) = self.routes.get(&connection) {
                    let client = &mut self.peers[peer].client;
                    match message {
                        Message::Text(text) => client.socket_message(socket, &text, now),
                        Message::Binary(bytes) => client.socket_binary(socket, &bytes, now),
                    }
                }
            }
            HostEvent::Close {
                connection, code, ..
            } => {
                if let Some((peer, socket)) = self.routes.remove(&connection) {
                    // The page may have moved on to another socket meanwhile.
                    if self.peers[peer].socket == Some((socket, connection)) {
                        self.peers[peer].socket = None;
                    }
                    self.host.disconnect(connection, now as u64);
                    self.peers[peer].client.socket_closed(socket, code, now);
                }
            }
            HostEvent::Broadcast { .. } => unreachable!("take_sends writes broadcasts out"),
            HostEvent::Changed => {}
        }
    }

    /// Runs the page and host clocks for `ms`: sockets open after one frame, pages poll and
    /// draw at 60 Hz, and the host's timer fires as the server's does: as each batch of
    /// ticks falls due while a round runs, every `HOST_INTERVAL_MS` otherwise.
    fn run(&mut self, ms: f64) {
        let end = self.now + ms;
        while self.now < end {
            self.now += self.frame_ms[self.frame % self.frame_ms.len()];
            self.frame += 1;
            let now = self.now;
            for index in 0..self.peers.len() {
                let opening = std::mem::take(&mut self.peers[index].opening);
                for (socket, connection) in opening {
                    if self.unreachable {
                        continue;
                    }
                    self.peers[index].socket = Some((socket, connection));
                    self.routes.insert(connection, (index, socket));
                    self.peers[index].client.socket_opened(socket, now);
                }
                if now < self.peers[index].stalled_until {
                    continue;
                }
                self.peers[index].client.poll(now);
                let input = self.peers[index].input;
                let peer = &mut self.peers[index];
                if let Some(frame) = peer.client.frame(now, &input) {
                    peer.frames += 1;
                    if peer.recording {
                        let drawn = DrawnFrame {
                            now,
                            shots: frame.state.shots.clone(),
                            viewer: frame.state.viewer().map(|viewer| viewer.position),
                            movable: frame
                                .state
                                .covers
                                .iter()
                                .filter(|cover| cover.kind.movable())
                                .map(|cover| (cover.id, cover.position))
                                .collect(),
                            events: frame.events.drain(..).map(|shown| shown.event).collect(),
                        };
                        peer.drawn.push(drawn);
                    }
                }
                self.peers[index].input.mine = false;
            }
            self.settle();
            while self.next_host_tick <= self.now {
                let at = self.next_host_tick as u64;
                self.host.advance(at);
                let wait = self
                    .host
                    .until_next_batch_ms(at)
                    .map_or(HOST_INTERVAL_MS, |wait| wait.max(1.0));
                self.next_host_tick += wait.ceil();
                self.settle();
            }
        }
    }

    fn connect(&mut self, index: usize, choice: JoinChoice) {
        let now = self.now;
        self.peers[index].client.connect(choice, now);
        self.settle();
    }

    /// The path under the peer's socket dies: nothing gets through, and nobody is told.
    fn kill_path(&mut self, index: usize) {
        let (_, connection) = self.peers[index].socket.expect("an open socket");
        self.dead.insert(connection);
    }

    /// Runs frame by frame until `test` holds, for at most `limit` ms; returns how long.
    fn run_until(&mut self, limit: f64, test: impl Fn(&Self) -> bool) -> f64 {
        let start = self.now;
        while !test(self) {
            assert!(self.now - start < limit, "not within {limit} ms");
            self.run(1.0);
        }
        self.now - start
    }

    /// The network drops the socket without a close handshake.
    fn drop_socket(&mut self, index: usize) {
        let (socket, connection) = self.peers[index].socket.take().unwrap();
        self.routes.remove(&connection);
        self.host.disconnect(connection, self.now as u64);
        self.peers[index]
            .client
            .socket_closed(socket, 1006, self.now);
    }

    fn ended(&self, index: usize) -> Option<(EndCause, String)> {
        self.peers[index]
            .notices
            .iter()
            .rev()
            .find_map(|notice| match notice {
                ClientNotice::Ended { cause, text } => Some((*cause, text.clone())),
                _ => None,
            })
    }

    /// The host's tank that peer `index` controls.
    fn tank(&self, index: usize) -> &Tank {
        let control = self.peers[index].client.control().unwrap();
        let sim = self.host.simulation.as_ref().unwrap();
        &sim.tanks[sim.tank_index(control.tank_id).unwrap()]
    }
}

#[test]
fn a_created_room_prepares_the_arena_then_drives_with_acknowledged_input() {
    let mut net = Network::new();
    let alice = net.add(None, None);
    net.connect(alice, choice("alice", Some(settings(MapId::Village))));
    net.run(200.0);
    let peer = &net.peers[alice];
    assert!(peer.client.connected);
    assert_eq!(peer.client.phase(), RoomPhase::Playing);
    assert!(peer.saved.is_some(), "the seat is kept for reloads");
    assert!(
        peer.notices
            .iter()
            .any(|notice| matches!(notice, ClientNotice::PrepareArena { round_id: 1, .. }))
    );
    assert!(
        peer.notices
            .iter()
            .any(|notice| matches!(notice, ClientNotice::Reveal)),
        "a created room reveals once its arena draws"
    );
    assert!(net.peers[alice].client.active_input());
    assert_eq!(net.tank(alice).driver, Driver::Human);
    let sim = net.host.simulation.as_ref().unwrap();
    let start = sim.body_translation(net.tank(alice).body);
    net.peers[alice].input = LocalInput {
        move_z: 1.0,
        fire: true,
        aim_angle: 0.3,
        ..LocalInput::default()
    };
    net.run(2000.0);
    let stats = net.peers[alice].client.stats(net.now);
    assert!(
        stats.input_seq > 30,
        "held input goes out at 20 Hz: {stats:?}"
    );
    assert!(stats.input_ack > 0, "the host applied the input");
    assert!(stats.received_updates > 30);
    assert!(net.peers[alice].frames > 100, "frames were drawn");
    let sim = net.host.simulation.as_ref().unwrap();
    assert!(sim.shots_fired > 0);
    let moved = sim.body_translation(net.tank(alice).body);
    assert!(
        (moved.x - start.x).hypot(moved.z - start.z) > 1.0,
        "the tank drove"
    );
    // The display follows the host's scene: same tanks, the viewer near its hull.
    let display = net.peers[alice].client.display().unwrap();
    assert_eq!(display.tanks.len(), sim.tanks.len());
    let viewer = display.viewer().unwrap();
    assert!((viewer.position.x - moved.x).hypot(viewer.position.z - moved.z) < 3.0);
    assert_eq!(viewer.aim, 0.3, "own aim shows at once");
}

/// Two steering changes fill the send allowance. The tap lands on frame three,
/// with no open slot until frame four. A held trigger sent on frame one instead
/// makes the third frame just a refresh.
fn tap_between_sends(held: bool) -> (Network, usize) {
    let mut net = Network::new();
    let alice = net.add(None, None);
    let room = RoomSettings {
        humans_only: true,
        ..settings(MapId::Harbor)
    };
    net.connect(alice, choice("alice", Some(room)));
    net.run(500.0);
    net.frame_ms = vec![17.0];
    let before = net.peers[alice].client.stats(net.now).input_seq;
    for (move_x, fire) in [(1.0, held), (-1.0, held), (-1.0, true)] {
        net.peers[alice].input = LocalInput {
            move_x,
            fire,
            aim_point: Some((3.0, 7.0)),
            ..LocalInput::default()
        };
        net.run(17.0);
    }
    assert_eq!(net.peers[alice].client.stats(net.now).input_seq, before + 2);
    net.peers[alice].input = LocalInput::default();
    (net, alice)
}

#[test]
fn a_tap_between_sends_keeps_its_aim_once_and_a_held_trigger_releases() {
    for held in [false, true] {
        let (mut net, alice) = tap_between_sends(held);
        net.now += 17.0;
        let client = &mut net.peers[alice].client;
        client.frame(net.now, &LocalInput::default());
        let actions = client.take_actions();
        let sent = actions
            .iter()
            .find_map(|action| match action {
                ClientAction::Send { text, .. } => read_input(&serde_json::from_str(text).unwrap()),
                _ => None,
            })
            .expect("a tap or release goes out at the first open slot");
        assert_eq!(sent.fire, !held);
        assert_eq!(sent.move_x, 0.0, "stopping is immediate");
        let aim = if held {
            Aim::Angle(0.0)
        } else {
            Aim::Point { x: 3.0, z: 7.0 }
        };
        assert_eq!(sent.aim, aim);
        for action in actions {
            net.perform(alice, action);
        }
        net.run(1200.0);
        let sim = net.host.simulation.as_ref().unwrap();
        assert_eq!(sim.shots_fired, 1);
        assert_eq!(net.tank(alice).aim, 0.0, "the release took over");
    }
}

#[test]
fn an_unsent_tap_cannot_follow_a_player_into_a_new_control_epoch() {
    for interruption in ["pause", "hidden", "reconnect", "death", "stall"] {
        let (mut net, alice) = tap_between_sends(false);
        match interruption {
            "pause" => {
                net.peers[alice].client.pause(net.now);
                net.settle();
                net.peers[alice].client.resume(net.now);
            }
            "hidden" => {
                net.peers[alice].client.set_hidden(true, net.now);
                net.settle();
                net.peers[alice].client.set_hidden(false, net.now);
            }
            "reconnect" => net.drop_socket(alice),
            "death" => {
                let tank = net.tank(alice).id;
                let sim = net.host.simulation.as_mut().unwrap();
                let index = sim.tank_index(tank).unwrap();
                sim.tanks[index].protection = 0.0;
                sim.damage_tank(index, 10000.0, 0, Team::Red, None, None);
                // Deliver the death before the next frame can send the tap.
                let epoch = net.peers[alice].client.control().unwrap().control_epoch;
                net.peers[alice].stalled_until = net.now + 100.0;
                net.run(51.0);
                assert_ne!(
                    net.peers[alice].client.control().unwrap().control_epoch,
                    epoch
                );
                net.host.simulation.as_mut().unwrap().respawn(index, None);
            }
            "stall" => net.peers[alice].stalled_until = net.now + 500.0,
            _ => unreachable!(),
        }
        net.settle();
        net.run(1200.0);
        assert!(net.peers[alice].client.active_input(), "{interruption}");
        assert_eq!(
            net.host.simulation.as_ref().unwrap().shots_fired,
            0,
            "{interruption}"
        );
    }
}

/// A page draws whenever it likes, so a frame can fall between a snapshot batch and the
/// seat message after it. Its prediction must not restart from the previous batch's hull
/// in the newer batch's scene (`predict_from` asserts this in debug builds).
#[test]
fn a_frame_between_a_batch_and_its_seat_message_waits_for_the_matching_hull() {
    let mut net = Network::new();
    let alice = net.add(None, None);
    net.connect(alice, choice("alice", Some(settings(MapId::Village))));
    net.run(200.0);
    net.peers[alice].input = LocalInput {
        move_z: 1.0,
        aim_angle: 0.3,
        ..LocalInput::default()
    };
    net.run(500.0);
    let acknowledged = net.peers[alice].client.stats(net.now).input_ack;
    let restarts = |net: &Network| {
        let stats = net.peers[alice].client.prediction_stats();
        stats.confirmed + stats.replays
    };
    let received = restarts(&net);
    // Each batch's seat message now arrives after a frame and stays waiting until the
    // next batch has reached the mirror.
    let mut between = 0;
    for _ in 0..120 {
        net.now += SIMULATION_STEP_MS;
        let now = net.now;
        net.peers[alice].client.poll(now);
        for action in net.peers[alice].client.take_actions() {
            net.perform(alice, action);
        }
        net.host.advance(now as u64);
        for event in net.host.take_sends() {
            let snapshot = matches!(
                &event,
                HostEvent::Send { message: Message::Binary(bytes), .. }
                    if bytes.first() == Some(&SNAPSHOT_MESSAGE)
            );
            net.deliver(event);
            let input = net.peers[alice].input;
            if snapshot && net.peers[alice].client.frame(now, &input).is_some() {
                between += 1;
            }
        }
    }
    assert!(
        between > 60,
        "only {between} frames between batches and seats"
    );
    let stats = net.peers[alice].client.stats(net.now);
    assert!(
        stats.input_ack > acknowledged,
        "acks still arrive: {stats:?}"
    );
    // Prediction still restarts from (or is confirmed by) nearly every batch's hull.
    let received = restarts(&net) - received;
    assert!(
        received > 100,
        "prediction took only {received} hulls in 120 batches"
    );
}

#[test]
fn feel_readings_time_a_click_to_its_flash_and_find_where_the_hit_target_was_drawn() {
    let mut net = Network::new();
    let delay = DelaySettings {
        half_ms: 50.0,
        jitter_ms: 0.0,
        stall_ms: 0.0,
    };
    let alice = net.add(None, Some(delay));
    let bob = net.add(None, None);
    let humans_only = RoomSettings {
        humans_only: true,
        ..settings(MapId::Harbor)
    };
    net.connect(alice, choice("alice", Some(humans_only)));
    net.run(300.0);
    net.connect(
        bob,
        JoinChoice {
            team: Some(Team::Red),
            ..choice("bob", None)
        },
    );
    net.run(1500.0);
    // Bob parks in clear view a few metres from alice, who turns her gun to him.
    let alice_id = net.peers[alice].client.control().unwrap().tank_id;
    let bob_id = net.peers[bob].client.control().unwrap().tank_id;
    let sim = net.host.simulation.as_mut().unwrap();
    let (alice_index, bob_index) = (
        sim.tank_index(alice_id).unwrap(),
        sim.tank_index(bob_id).unwrap(),
    );
    let from = sim.body_translation(sim.tanks[alice_index].body).planar();
    let aim = (0..16)
        .map(|step| f64::from(step) * std::f64::consts::TAU / 16.0)
        .find(|angle| {
            let to = Vec2::new(from.x + 7.0 * angle.sin(), from.z + 7.0 * angle.cos());
            sim.visible(from, to)
        })
        .expect("some direction is clear");
    set_translation(
        sim,
        bob_index,
        from.x + 7.0 * aim.sin(),
        0.65,
        from.z + 7.0 * aim.cos(),
    );
    set_linvel(sim, bob_index, 0.0, 0.0, 0.0);
    net.peers[alice].input.aim_angle = aim;
    net.run(1000.0);
    // One click.
    net.peers[alice].input.fire = true;
    net.run(4.0 * FRAME_MS);
    net.peers[alice].input.fire = false;
    net.run(1500.0);
    let feel = &net.peers[alice].client.feel;
    assert_eq!(feel.fire_to_flash.count, 1, "{feel:?}");
    let flash = feel.fire_to_flash.mean();
    let report = feel.fire_to_report.mean();
    eprintln!(
        "fire to flash {flash:.0} ms ({report:.0} ms to the report), view delay {:.0} ms, \
         hit offsets {} up to {:.3} m",
        feel.view_delay.mean(),
        feel.hit_offset.count,
        feel.hit_offset.largest
    );
    // The flash draws in the frame of the click; the host's report takes the round trip.
    assert!(flash < FRAME_MS, "{feel:?}");
    assert!((100.0..300.0).contains(&report), "{feel:?}");
    assert!(feel.view_delay.mean() > 100.0, "{feel:?}");
    // A parked target is drawn where it was hit.
    assert!(feel.hit_offset.count >= 1, "{feel:?}");
    assert!(feel.hit_offset.largest < 0.25, "{feel:?}");
}

/// Render ids of shells the client predicted, above any the host issues.
const PREDICTED_SHELLS: u32 = 0xf000_0000;

/// Alice alone in a humans-only harbor room behind a 100 ms round trip, aiming down a
/// clear 25 m lane; returns the network, her peer and her tank id.
fn alone_with_a_clear_lane() -> (Network, usize, u32) {
    let mut net = Network::new();
    let delay = DelaySettings {
        half_ms: 50.0,
        jitter_ms: 0.0,
        stall_ms: 0.0,
    };
    let alice = net.add(None, Some(delay));
    let humans_only = RoomSettings {
        humans_only: true,
        ..settings(MapId::Harbor)
    };
    net.connect(alice, choice("alice", Some(humans_only)));
    net.run(1500.0);
    let tank_id = net.peers[alice].client.control().unwrap().tank_id;
    let sim = net.host.simulation.as_ref().unwrap();
    let from = sim
        .body_translation(sim.tanks[sim.tank_index(tank_id).unwrap()].body)
        .planar();
    let aim = (0..32)
        .map(|step| f64::from(step) * std::f64::consts::TAU / 32.0)
        .find(|angle| {
            sim.visible(
                from,
                Vec2::new(from.x + 25.0 * angle.sin(), from.z + 25.0 * angle.cos()),
            )
        })
        .expect("some lane is clear");
    net.peers[alice].input.aim_angle = aim;
    net.run(500.0);
    (net, alice, tank_id)
}

#[test]
fn own_shots_fire_at_once_and_follow_the_hosts_shells_without_jumping_back() {
    let (mut net, alice, tank_id) = alone_with_a_clear_lane();
    net.peers[alice].recording = true;
    let pressed = net.now;
    // Held fire: the first shot and the reloads after it.
    net.peers[alice].input.fire = true;
    net.run(1300.0);
    net.peers[alice].input.fire = false;
    net.run(2000.0);
    let peer = &net.peers[alice];
    let stats = &peer.client.own_shots.stats;
    assert!(stats.predicted >= 2, "{stats:?}");
    assert_eq!(
        stats.confirmed, stats.predicted,
        "the host fired every predicted shot"
    );
    assert_eq!(stats.unpredicted, 0, "{stats:?}");
    assert_eq!(stats.unconfirmed_shells, 0, "{stats:?}");
    assert!(stats.error.largest < 0.05, "{stats:?}");
    let first = peer.drawn.iter().find(|frame| frame.now > pressed).unwrap();
    assert!(
        first
            .events
            .iter()
            .any(|event| event.kind == SimEventType::Shot && event.id == Some(tank_id)),
        "the muzzle flashes in the first frame after the press"
    );
    assert!(
        first.shots.iter().any(|shot| shot.id >= PREDICTED_SHELLS),
        "the shell leaves the barrel in the same frame"
    );
    let flashes = peer
        .drawn
        .iter()
        .flat_map(|frame| &frame.events)
        .filter(|event| event.kind == SimEventType::Shot && event.id == Some(tank_id))
        .count();
    assert_eq!(
        flashes as u64, stats.predicted,
        "the host's own flashes are not shown again"
    );
    assert!(
        peer.drawn
            .iter()
            .flat_map(|frame| &frame.shots)
            .all(|shot| shot.id >= PREDICTED_SHELLS),
        "own shells are only ever drawn under their predicted ids"
    );
    // Each shell moves on along its flight every frame, through the host's handover.
    let mut checked = 0;
    for pair in peer.drawn.windows(2) {
        for shot in &pair[1].shots {
            let Some(before) = pair[0].shots.iter().find(|old| old.id == shot.id) else {
                continue;
            };
            let speed = shot.vx.hypot(shot.vz);
            let moved = ((shot.x - before.x) * shot.vx + (shot.z - before.z) * shot.vz) / speed;
            let seconds = (pair[1].now - pair[0].now) / 1000.0;
            assert!(
                moved > 0.0 && moved <= speed * seconds * 1.01,
                "shell {} moved {moved} m in {seconds} s at {speed} m/s",
                shot.id
            );
            checked += 1;
        }
    }
    assert!(checked > 60, "{checked} frame pairs");
    let feel = &peer.client.feel;
    eprintln!(
        "{} own shots, all confirmed, shells within {:.1} mm of the host's; fire to flash \
         {:.0} ms, to the host's report {:.0} ms",
        stats.predicted,
        stats.error.largest * 1000.0,
        feel.fire_to_flash.mean(),
        feel.fire_to_report.mean()
    );
}

#[test]
fn an_own_shell_strikes_near_cover_close_to_when_it_is_drawn_there() {
    let (mut net, alice, tank_id) = alone_with_a_clear_lane();
    // A concrete block across the lane 7 m out.
    let aim = net.peers[alice].input.aim_angle;
    let sim = net.host.simulation.as_mut().unwrap();
    let from = sim
        .body_translation(sim.tanks[sim.tank_index(tank_id).unwrap()].body)
        .planar();
    sim.add_cover(&sloppy_core::sim::arena::CoverDef {
        kind: sloppy_core::sim::types::CoverKind::Concrete,
        x: from.x + 7.0 * aim.sin(),
        z: from.z + 7.0 * aim.cos(),
        w: 4.0,
        d: 4.0,
        h: 2.0,
        hp: f64::INFINITY,
        color: 0x888888,
        timber_join: None,
        timber_bays: None,
        house_plan: None,
    });
    net.run(500.0);
    net.peers[alice].recording = true;
    net.peers[alice].input.fire = true;
    net.run(FRAME_MS);
    net.peers[alice].input.fire = false;
    net.run(1500.0);
    let peer = &net.peers[alice];
    let last_drawn = peer
        .drawn
        .iter()
        .rev()
        .find(|frame| !frame.shots.is_empty())
        .unwrap()
        .now;
    let impacts: Vec<f64> = peer
        .drawn
        .iter()
        .filter(|frame| {
            frame
                .events
                .iter()
                .any(|event| event.kind == SimEventType::Impact)
        })
        .map(|frame| frame.now)
        .collect();
    assert_eq!(impacts.len(), 1, "one impact: {impacts:?}");
    let view_delay = peer.client.feel.view_delay.mean();
    let gap = impacts[0] - last_drawn;
    eprintln!("impact {gap:.0} ms after the shell's last frame, view delay {view_delay:.0} ms");
    // The prediction foresaw the strike: it shows as the shell reaches the cover, not a
    // round trip later when the host reports it, and the host's own is not shown again.
    assert!(
        gap > 0.0 && gap <= 2.0 * FRAME_MS,
        "{gap} ms, view delay {view_delay} ms"
    );
}

/// Stands an unbreakable drum 6 m down Alice's lane; returns its id.
fn drum_down_the_lane(net: &mut Network, alice: usize, tank_id: u32) -> u32 {
    let aim = net.peers[alice].input.aim_angle;
    let sim = net.host.simulation.as_mut().unwrap();
    let from = sim
        .body_translation(sim.tanks[sim.tank_index(tank_id).unwrap()].body)
        .planar();
    let index = sim.add_cover(&sloppy_core::sim::arena::CoverDef {
        kind: sloppy_core::sim::types::CoverKind::Drum,
        x: from.x + 6.0 * aim.sin(),
        z: from.z + 6.0 * aim.cos(),
        w: 1.0,
        d: 1.0,
        h: 1.2,
        hp: f64::INFINITY,
        color: 0xaa3322,
        timber_join: None,
        timber_bays: None,
        house_plan: None,
    });
    sim.covers[index].id
}

#[test]
fn a_pushed_drum_is_drawn_ahead_of_the_hull_and_handed_back_without_a_jump() {
    let (mut net, alice, tank_id) = alone_with_a_clear_lane();
    let aim = net.peers[alice].input.aim_angle;
    let drum_id = drum_down_the_lane(&mut net, alice, tank_id);
    net.run(500.0);
    net.peers[alice].recording = true;
    net.peers[alice].input.move_x = aim.sin();
    net.peers[alice].input.move_z = aim.cos();
    net.run(1500.0);
    net.peers[alice].input.move_x = 0.0;
    net.peers[alice].input.move_z = 0.0;
    net.run(2500.0);
    let peer = &net.peers[alice];
    let gaps: Vec<f64> = peer
        .drawn
        .iter()
        .filter_map(|frame| {
            let viewer = frame.viewer?;
            let (_, drum) = frame.movable.iter().find(|(id, _)| *id == drum_id)?;
            Some((drum.x - viewer.x).hypot(drum.z - viewer.z))
        })
        .collect();
    let closest = gaps.iter().copied().fold(f64::INFINITY, f64::min);
    // Drawn from the delayed display, the drum would sink about a metre into the pushing
    // hull, which is drawn in the present.
    assert!(
        closest > 1.6,
        "the drum stays ahead of the hull: {closest} m"
    );
    let mut steps = peer
        .drawn
        .windows(2)
        .filter_map(|pair| {
            let (_, a) = pair[0].movable.iter().find(|(id, _)| *id == drum_id)?;
            let (_, b) = pair[1].movable.iter().find(|(id, _)| *id == drum_id)?;
            Some((b.x - a.x).hypot(b.z - a.z))
        })
        .collect::<Vec<f64>>();
    let largest = percentile_of(&mut steps, 1.0);
    eprintln!("drum drawn: closest {closest:.2} m to the hull, largest step {largest:.3} m");
    assert!(
        largest < 0.25,
        "the drum never jumps between frames: {largest} m"
    );
}

#[test]
fn a_resting_drum_near_the_hull_costs_no_replay_until_the_hull_pushes_it() {
    let (mut net, alice, tank_id) = alone_with_a_clear_lane();
    let aim = net.peers[alice].input.aim_angle;
    drum_down_the_lane(&mut net, alice, tank_id);
    net.run(500.0);
    let counts = |net: &Network| {
        let stats = net.peers[alice].client.prediction_stats();
        (stats.confirmed, stats.replays)
    };
    // The drum rests 6 m away, where it stands in the predicted world as in the scene:
    // each snapshot confirms the idle hull, replaying nothing.
    let (confirmed, replays) = counts(&net);
    net.run(1000.0);
    let (idle_confirmed, idle_replays) = counts(&net);
    assert_eq!(idle_replays, replays, "the resting drum replays nothing");
    assert!(
        idle_confirmed - confirmed > 30,
        "{}",
        idle_confirmed - confirmed
    );
    // Driven into, it is pushed in the predicted world, and pushed again from where the
    // host has it by every snapshot's replay, so the hull barely corrects.
    net.peers[alice].input.move_x = aim.sin();
    net.peers[alice].input.move_z = aim.cos();
    net.run(1500.0);
    let (_, pushed_replays) = counts(&net);
    let stats = net.peers[alice].client.stats(net.now);
    eprintln!(
        "{} snapshots confirmed by the resting drum, {} replays pushing it, largest \
         correction {:.4} m",
        idle_confirmed - confirmed,
        pushed_replays - idle_replays,
        stats.correction_max_m
    );
    assert!(
        pushed_replays - idle_replays > 20,
        "pushing the drum replays"
    );
    assert!(stats.correction_max_m < 0.05, "{stats:?}");
}

#[test]
fn a_resting_drum_that_moves_while_it_sleeps_replays_the_prediction() {
    let (mut net, alice, tank_id) = alone_with_a_clear_lane();
    let aim = net.peers[alice].input.aim_angle;
    let drum_id = drum_down_the_lane(&mut net, alice, tank_id);
    net.run(1500.0);
    let replays = |net: &Network| net.peers[alice].client.prediction_stats().replays;
    let before = replays(&net);
    net.run(500.0);
    assert_eq!(replays(&net), before, "the resting drum replays nothing");
    // The drum turns up 3 m down the lane, asleep (as a Scrap Yard drum rebuilds), so
    // the host reports it in no snapshot's moving bodies. The ticks the client predicted
    // ahead of the host ran without it there.
    let sim = net.host.simulation.as_mut().unwrap();
    let from = sim
        .body_translation(sim.tanks[sim.tank_index(tank_id).unwrap()].body)
        .planar();
    let index = sim
        .covers
        .iter()
        .position(|cover| cover.id == drum_id)
        .unwrap();
    let body = &mut sim.world.bodies[sim.covers[index].body];
    let height = body.translation().y;
    body.set_translation(
        sloppy_core::sim::physics::vector(
            from.x + 3.0 * aim.sin(),
            f64::from(height),
            from.z + 3.0 * aim.cos(),
        ),
        false,
    );
    body.sleep();
    net.run(500.0);
    assert!(
        replays(&net) > before,
        "a drum that moved near the hull replays the prediction"
    );
}

fn percentile_of(values: &mut [f64], fraction: f64) -> f64 {
    values.sort_by(f64::total_cmp);
    values[((values.len() - 1) as f64 * fraction).round() as usize]
}

#[test]
fn a_weapon_picked_in_the_frame_of_a_shot_fires_that_shot() {
    let (mut net, alice, tank_id) = alone_with_a_clear_lane();
    let sim = net.host.simulation.as_mut().unwrap();
    let index = sim.tank_index(tank_id).unwrap();
    sim.tanks[index].ammo.rocket = 3.0;
    net.run(500.0);
    net.peers[alice].recording = true;
    net.peers[alice].input.ammo_selection = Some(AmmoSelection::Weapon(Weapon::Rocket));
    net.peers[alice].input.fire = true;
    net.run(FRAME_MS);
    net.peers[alice].input.ammo_selection = None;
    net.peers[alice].input.fire = false;
    net.run(1500.0);
    let peer = &net.peers[alice];
    let flash = peer.drawn[0]
        .events
        .iter()
        .find(|event| event.kind == SimEventType::Shot && event.id == Some(tank_id))
        .expect("the shot flashes at once");
    assert_eq!(
        flash.weapon,
        Some(Weapon::Rocket),
        "with the weapon just picked"
    );
    let stats = &peer.client.own_shots.stats;
    assert_eq!((stats.predicted, stats.confirmed), (1, 1), "{stats:?}");
}

#[test]
fn a_predicted_shot_the_host_never_fires_is_dropped() {
    let (mut net, alice, _) = alone_with_a_clear_lane();
    net.peers[alice].recording = true;
    net.peers[alice].input.fire = true;
    net.run(FRAME_MS);
    net.peers[alice].input.fire = false;
    // The host's gun turns out to be reloading when the click arrives.
    let tank_id = net.peers[alice].client.control().unwrap().tank_id;
    let sim = net.host.simulation.as_mut().unwrap();
    let index = sim.tank_index(tank_id).unwrap();
    sim.tanks[index].cooldown = 10.0;
    net.run(1500.0);
    let peer = &net.peers[alice];
    let stats = &peer.client.own_shots.stats;
    assert_eq!((stats.predicted, stats.confirmed), (1, 0), "{stats:?}");
    assert_eq!(stats.unconfirmed_shells, 1, "{stats:?}");
    assert!(
        peer.drawn.first().unwrap().shots.len() == 1,
        "it was drawn at once"
    );
    assert!(peer.drawn.last().unwrap().shots.is_empty(), "and dropped");
}

#[test]
fn a_baseline_shows_until_the_next_frame_draws_the_timeline_with_the_own_aim() {
    let mut net = Network::new();
    let alice = net.add(None, None);
    net.connect(alice, choice("alice", Some(settings(MapId::Village))));
    net.run(500.0);
    net.peers[alice].client.resume(net.now);
    net.settle();
    let client = &net.peers[alice].client;
    assert!(client.active_input(), "the fresh baseline was drawn");
    assert_eq!(
        client.display(),
        client.arena_state().as_ref(),
        "no frame has read the timeline since the baseline"
    );
    let input = LocalInput {
        aim_angle: 0.3,
        ..LocalInput::default()
    };
    let now = net.now + FRAME_MS;
    let shown = net.peers[alice]
        .client
        .frame(now, &input)
        .unwrap()
        .state
        .clone();
    assert_eq!(shown.viewer().unwrap().aim, 0.3, "own aim shows at once");
    assert_eq!(net.peers[alice].client.display(), Some(&shown));
}

#[test]
fn late_snapshot_batches_count_only_while_the_stream_should_flow() {
    let mut net = Network::new();
    let alice = net.add(None, None);
    net.connect(alice, choice("alice", Some(settings(MapId::Harbor))));
    net.run(1000.0);
    let stats = net.peers[alice].client.stats(net.now);
    // Batches leave every tick and the page reads them on its next 60 Hz frame.
    assert_eq!(stats.late_batches, 0, "{stats:?}");
    assert!(stats.longest_batch_gap_ms < 70.0, "{stats:?}");
    // A lost packet holds up the stream for 200 ms; then everything arrives at once.
    net.stalled_until = net.now + 200.0;
    net.run(1000.0);
    let stats = net.peers[alice].client.stats(net.now);
    assert_eq!(stats.late_batches, 1, "{stats:?}");
    assert!(
        (200.0..270.0).contains(&stats.longest_batch_gap_ms),
        "{stats:?}"
    );
    // A hidden page and the menu change what is sent, not how late it is.
    net.peers[alice].client.set_hidden(true, net.now);
    net.run(2000.0);
    net.peers[alice].client.set_hidden(false, net.now);
    net.run(1000.0);
    net.peers[alice].client.pause(net.now);
    net.run(1000.0);
    assert_eq!(net.peers[alice].client.stats(net.now).late_batches, 1);
}

#[test]
fn the_battle_keeps_playing_behind_the_menu_and_a_hidden_page_stops_the_stream() {
    let mut net = Network::new();
    let alice = net.add(None, None);
    net.connect(alice, choice("alice", Some(settings(MapId::Harbor))));
    net.run(300.0);
    let shown_time = |net: &Network| net.peers[alice].client.display().unwrap().match_state.time;
    net.peers[alice].client.pause(net.now);
    let (time, frames) = (shown_time(&net), net.peers[alice].frames);
    // Longer than the host waits for an unacknowledged stream: pings acknowledge it.
    net.run(4000.0);
    assert!(net.peers[alice].client.menu_open());
    assert_eq!(net.tank(alice).driver, Driver::Bot);
    assert!(
        net.peers[alice].client.connected,
        "the watching seat stays connected"
    );
    assert!(
        net.peers[alice].frames > frames + 200,
        "frames keep drawing"
    );
    assert!(
        time - shown_time(&net) > 3.0,
        "the shown match clock keeps running"
    );
    // A hidden page gets no stream; shown again behind the menu, it watches once more.
    net.peers[alice].client.set_hidden(true, net.now);
    net.run(1000.0);
    let frames = net.peers[alice].frames;
    net.run(1000.0);
    assert_eq!(
        net.peers[alice].frames, frames,
        "a hidden page draws nothing"
    );
    net.peers[alice].client.set_hidden(false, net.now);
    net.run(1000.0);
    let time = shown_time(&net);
    net.run(1000.0);
    assert!(
        time - shown_time(&net) > 0.5,
        "the battle plays behind the menu again"
    );
    assert!(net.peers[alice].client.menu_open());
    assert_eq!(net.tank(alice).driver, Driver::Bot);
    // Hidden and shown again before a snapshot goes missing: the display still resumes.
    net.peers[alice].client.set_hidden(true, net.now);
    net.peers[alice].client.set_hidden(false, net.now);
    net.run(1000.0);
    let time = shown_time(&net);
    net.run(1000.0);
    assert!(
        time - shown_time(&net) > 0.5,
        "a quick hide and show still plays behind the menu"
    );
}

/// Bob joins Alice mid-round and has not finished loading the arena yet.
fn joining_during_battle() -> (Network, [usize; 2], ClientNotice) {
    let mut net = Network::new();
    let alice = net.add(None, None);
    let bob = net.add(None, None);
    net.connect(alice, choice("alice", Some(settings(MapId::Village))));
    net.run(100.0);
    net.peers[bob].defer_prepare = true;
    net.connect(bob, choice("bob", None));
    net.run(100.0);
    let prepare = net.peers[bob]
        .notices
        .iter()
        .find(|notice| matches!(notice, ClientNotice::PrepareArena { .. }))
        .unwrap()
        .clone();
    assert_eq!(net.tank(bob).driver, Driver::Bot);
    net.peers[bob].defer_prepare = false;
    (net, [alice, bob], prepare)
}

fn assert_stream_suspended(net: &mut Network, bob: usize) {
    net.settle();
    let updates = net.peers[bob].client.stats(net.now).received_updates;
    net.run(100.0);
    assert_eq!(net.tank(bob).driver, Driver::Bot);
    assert_eq!(
        net.peers[bob].client.stats(net.now).received_updates,
        updates
    );
    assert!(!net.peers[bob].client.active_input());
}

fn assert_joined(net: &mut Network, bob: usize) {
    net.run(100.0);
    assert_eq!(net.tank(bob).driver, Driver::Human);
    assert!(net.peers[bob].client.active_input());
    let baselines = net.peers[bob]
        .notices
        .iter()
        .filter(|notice| matches!(notice, ClientNotice::ShowBaseline { .. }))
        .count();
    assert_eq!(baselines, 1);
}

#[test]
fn joining_waits_for_the_arena_when_the_window_returns_first() {
    let (mut net, [_, bob], prepare) = joining_during_battle();
    net.peers[bob].client.set_hidden(true, net.now);
    net.peers[bob].client.set_hidden(false, net.now);
    assert_stream_suspended(&mut net, bob);
    net.respond(bob, &[prepare]);
    assert_joined(&mut net, bob);
}

#[test]
fn joining_keeps_the_stand_in_across_a_reconnect_while_preparing() {
    let (mut net, [_, bob], prepare) = joining_during_battle();
    net.drop_socket(bob);
    net.run(800.0);
    assert!(net.peers[bob].client.connected);
    assert_stream_suspended(&mut net, bob);
    net.respond(bob, &[prepare]);
    assert_joined(&mut net, bob);
}

#[test]
fn a_reconnect_waits_for_the_new_baseline_when_the_old_map_finishes_loading() {
    let (mut net, [alice, bob], village) = joining_during_battle();
    net.drop_socket(bob);
    net.peers[alice].client.end(net.now);
    net.settle();
    net.peers[alice]
        .client
        .settings(settings(MapId::Harbor), net.now);
    net.settle();
    net.peers[alice].client.start(net.now);
    net.settle();

    // The reconnect's welcome, lobby and control arrive before the larger
    // baseline. In that gap the renderer finishes the Village build.
    net.stalled_until = net.now + 1000.0;
    net.run(600.0);
    let (_, connection) = net.peers[bob].socket.unwrap();
    let full = net
        .held
        .iter()
        .position(|event| {
            matches!(event,
                HostEvent::Send { connection: id, message: Message::Binary(bytes) }
                    if *id == connection && bytes.first() == Some(&FULL_MESSAGE)
            )
        })
        .unwrap();
    for event in net.held.drain(..full).collect::<Vec<_>>() {
        net.deliver(event);
    }
    let client = &mut net.peers[bob].client;
    assert_eq!(client.lobby().unwrap().settings.map_mode, MapId::Harbor);
    assert!(client.control().is_some());
    assert_ne!(client.mirror().round_id, client.round_id);
    let ClientNotice::PrepareArena {
        round_id,
        room_epoch,
    } = village
    else {
        unreachable!()
    };
    client.arena_prepared(round_id, &room_epoch, net.now);
    assert!(
        !client
            .take_notices()
            .iter()
            .any(|notice| matches!(notice, ClientNotice::PrepareArena { .. })),
        "requested Harbor while the mirror still held Village"
    );

    net.peers[bob].defer_prepare = true;
    net.peers[bob].notices.clear();
    net.stalled_until = 0.0;
    net.run(100.0);
    let harbor = net.peers[bob]
        .notices
        .iter()
        .find(|notice| matches!(notice, ClientNotice::PrepareArena { .. }))
        .unwrap()
        .clone();
    assert_eq!(
        net.peers[bob].client.arena_state().unwrap().map_theme,
        "harbor"
    );
    assert_stream_suspended(&mut net, bob);
    net.peers[bob].defer_prepare = false;
    net.peers[bob].client.set_hidden(true, net.now);
    net.respond(bob, &[harbor]);
    assert_stream_suspended(&mut net, bob);
    net.peers[bob].client.set_hidden(false, net.now);
    assert_joined(&mut net, bob);
}

#[test]
fn reconnecting_behind_the_menu_keeps_the_stand_in_until_resume() {
    for (hidden, next_round) in [(false, false), (true, false), (false, true)] {
        let mut net = Network::new();
        let alice = net.add(None, None);
        let bob = net.add(None, None);
        net.connect(alice, choice("alice", Some(settings(MapId::Harbor))));
        net.connect(bob, choice("bob", None));
        net.run(300.0);
        net.peers[bob].client.pause(net.now);
        if hidden {
            net.peers[bob].client.set_hidden(true, net.now);
        }
        net.settle();
        assert_eq!(net.tank(bob).driver, Driver::Bot);
        net.drop_socket(bob);
        if next_round {
            net.peers[bob].defer_prepare = true;
            net.peers[alice].client.end(net.now);
            net.settle();
            net.peers[alice].client.start(net.now);
            net.settle();
        }
        net.run(800.0);
        assert!(net.peers[bob].client.connected);
        assert_eq!(
            net.tank(bob).driver,
            Driver::Bot,
            "hidden={hidden} next_round={next_round}"
        );
        let life = net.tank(bob).life;
        if hidden || next_round {
            assert_stream_suspended(&mut net, bob);
        }
        if hidden {
            net.peers[bob].client.set_hidden(false, net.now);
        }
        if next_round {
            let prepare = net.peers[bob]
                .notices
                .iter()
                .rev()
                .find(|notice| matches!(notice, ClientNotice::PrepareArena { .. }))
                .unwrap()
                .clone();
            net.peers[bob].defer_prepare = false;
            net.respond(bob, &[prepare]);
        }
        net.run(100.0);
        let updates = net.peers[bob].client.stats(net.now).received_updates;
        let frames = net.peers[bob].frames;
        net.run(200.0);
        let client = &net.peers[bob].client;
        assert!(client.menu_open() && !client.active_input());
        assert!(client.stats(net.now).received_updates > updates);
        assert!(net.peers[bob].frames > frames);
        assert_eq!(net.tank(bob).driver, Driver::Bot);
        assert_eq!(net.tank(bob).life, life, "watching must not swap drivers");
        net.peers[bob].client.resume(net.now);
        net.run(100.0);
        assert_eq!(net.tank(bob).driver, Driver::Human);
        assert!(net.peers[bob].client.active_input());
    }
}

#[test]
fn a_dropped_socket_reconnects_within_the_grace_and_keeps_its_seat() {
    let mut net = Network::new();
    let alice = net.add(None, None);
    let bob = net.add(None, None);
    net.connect(alice, choice("alice", Some(settings(MapId::Quarry))));
    net.connect(bob, choice("bob", None));
    net.run(300.0);
    let player = net.peers[bob].client.player_id.clone();
    let tank = net.peers[bob].client.control().unwrap().tank_id;
    net.drop_socket(bob);
    net.settle();
    assert!(!net.peers[bob].client.connected);
    assert!(net.peers[bob].notices.iter().any(|notice| matches!(
        notice,
        ClientNotice::Status { text, connected: false } if text == "Reconnecting…"
    )));
    net.run(1500.0);
    let client = &net.peers[bob].client;
    assert!(client.connected, "the backoff retried");
    assert_eq!(client.player_id, player, "the seat was kept");
    assert_eq!(client.control().unwrap().tank_id, tank);
    assert_eq!(net.host.connections(), 2);
    assert_eq!(net.tank(bob).driver, Driver::Human);
    assert!(net.peers[bob].client.active_input());
}

#[test]
fn a_page_reload_rejoins_its_saved_seat() {
    let mut net = Network::new();
    let alice = net.add(None, None);
    net.connect(alice, choice("alice", Some(settings(MapId::Village))));
    net.run(200.0);
    let saved = net.peers[alice].saved.clone().unwrap();
    let player = net.peers[alice].client.player_id.clone();
    // The old page goes away; its socket closes.
    net.peers[alice].client.stop();
    net.settle();
    net.run(100.0);
    let reloaded = net.add(Some(saved), None);
    net.connect(
        reloaded,
        JoinChoice {
            existing_room: Some(true),
            ..choice("alice", None)
        },
    );
    net.run(300.0);
    assert_eq!(net.peers[reloaded].client.player_id, player);
    assert!(net.peers[reloaded].client.active_input());
}

/// Alice alone in a battle, driving.
fn in_battle() -> (Network, usize) {
    let mut net = Network::new();
    let alice = net.add(None, None);
    net.connect(alice, choice("alice", Some(settings(MapId::Village))));
    net.run(1000.0);
    assert!(net.peers[alice].client.active_input());
    (net, alice)
}

/// The id of the peer's open socket.
fn socket_id(net: &Network, index: usize) -> u32 {
    net.peers[index].socket.expect("an open socket").0
}

/// A path that stops carrying packets tells neither side: the client replaces the socket
/// itself, without the close event its browser reports a minute later, and still has its seat.
#[test]
fn a_dead_path_in_battle_is_replaced_within_seconds_and_keeps_the_seat() {
    let (mut net, alice) = in_battle();
    let player = net.peers[alice].client.player_id.clone();
    let tank = net.peers[alice].client.control().unwrap().tank_id;
    let old = socket_id(&net, alice);
    net.peers[alice].notices.clear();
    net.kill_path(alice);
    let noticed = net.run_until(3300.0, |net| !net.peers[alice].client.connected);
    assert!(noticed > 2900.0, "gave up after {noticed} ms");
    assert!(net.peers[alice].notices.iter().any(|notice| matches!(
        notice,
        ClientNotice::Status {
            connected: false,
            ..
        }
    )));
    net.run_until(1000.0, |net| net.peers[alice].client.active_input());
    let client = &net.peers[alice].client;
    assert_eq!(client.player_id, player);
    assert_eq!(client.control().unwrap().tank_id, tank);
    assert_eq!(net.tank(alice).driver, Driver::Human);

    // The browser reports the old socket at last, after whatever it still had queued.
    let now = net.now;
    let client = &mut net.peers[alice].client;
    client.socket_opened(old, now);
    client.socket_message(old, "not a message", now);
    client.socket_binary(old, &[255], now);
    client.socket_closed(old, 1008, now);
    client.socket_closed(old, 4001, now);
    net.run(500.0);
    assert_eq!(net.ended(alice), None);
    assert!(net.peers[alice].client.active_input());
}

/// The client gives a streaming socket up only once the host has: a shorter stall heals on
/// the same socket, and a longer one would have ended in the host's own close.
#[test]
fn a_stalled_stream_keeps_its_socket_until_the_host_has_dropped_it() {
    let (mut net, alice) = in_battle();
    let old = socket_id(&net, alice);
    net.stalled_until = net.now + 2900.0;
    net.run(4000.0);
    assert_eq!(socket_id(&net, alice), old);
    assert!(net.peers[alice].client.active_input());

    net.stalled_until = net.now + 3200.0;
    net.run_until(3100.0, |net| !net.peers[alice].client.connected);
    assert_eq!(net.host.connections(), 0, "the host gave it up first");
    net.run(2000.0);
    assert_ne!(socket_id(&net, alice), old);
    assert!(net.peers[alice].client.active_input());
    assert_eq!(net.ended(alice), None);
}

/// Where only pings keep a socket busy the host waits a minute, so a stall may take longer
/// to heal by itself.
#[test]
fn a_quiet_lobby_or_hidden_page_keeps_its_socket_for_ten_seconds() {
    for hidden in [false, true] {
        let mut net = Network::new();
        let alice = net.add(None, None);
        let create = hidden.then(|| settings(MapId::Village));
        net.connect(alice, choice("alice", create));
        net.run(1000.0);
        net.peers[alice].client.set_hidden(hidden, net.now);
        net.run(1500.0);
        let old = socket_id(&net, alice);
        net.stalled_until = net.now + 8900.0;
        net.run(10_000.0);
        assert_eq!(socket_id(&net, alice), old, "hidden {hidden}");
        assert!(net.peers[alice].client.connected);

        net.kill_path(alice);
        net.run_until(10_300.0, |net| !net.peers[alice].client.connected);
        net.run_until(1000.0, |net| net.peers[alice].client.connected);
        assert_eq!(net.ended(alice), None);
    }
}

/// A hidden page's path dies: shown again, it asks for the stream and hears nothing.
#[test]
fn a_page_shown_on_a_dead_path_reconnects_as_fast_as_a_battle() {
    let (mut net, alice) = in_battle();
    net.peers[alice].client.set_hidden(true, net.now);
    net.run(1500.0);
    net.kill_path(alice);
    net.run(2500.0);
    assert!(net.peers[alice].client.connected);
    net.peers[alice].client.set_hidden(false, net.now);
    let back = net.run_until(4000.0, |net| net.peers[alice].client.active_input());
    assert!(back > 2900.0, "a full wait for the stream: {back}");
}

/// A page suspended for a minute reads its messages only after it wakes, and its first
/// poll may come before them. It counts only the time it could have heard them.
#[test]
fn a_page_suspended_for_a_minute_does_not_drop_its_socket_on_waking() {
    let (mut net, alice) = in_battle();
    let client = &mut net.peers[alice].client;
    client.poll(net.now);
    client.take_actions();
    let closes = |client: &mut NetworkClient| {
        client
            .take_actions()
            .iter()
            .any(|action| matches!(action, ClientAction::CloseSocket { .. }))
    };
    let mut now = net.now + 60_000.0;
    client.poll(now);
    assert!(!closes(client), "the first poll after waking");
    // Awake and still hearing nothing, it gives the socket up in the usual time.
    let mut heard_nothing = 0.0;
    while client.connected {
        now += 250.0;
        heard_nothing += 250.0;
        client.poll(now);
    }
    assert!((2500.0..3300.0).contains(&heard_nothing), "{heard_nothing}");
    assert!(closes(client));
}

/// A path that stays dead ends the session once the seat is gone, as an unreachable
/// server does, and not before.
#[test]
fn a_link_dead_for_longer_than_the_seat_hold_ends_as_lost() {
    let (mut net, alice) = in_battle();
    net.kill_path(alice);
    net.unreachable = true;
    let ended = net.run_until(60_000.0, |net| net.ended(alice).is_some());
    assert_eq!(net.ended(alice).unwrap().0, EndCause::Lost);
    assert!((33_000.0..48_000.0).contains(&ended), "ended after {ended}");
}

/// The server closes a socket that has not joined in five seconds with 1008, the code of a
/// refusal. Behind a stalled path that is no refusal: the client tries again.
#[test]
fn a_join_the_server_timed_out_is_retried_and_a_refusal_is_not() {
    let open = |client: &mut NetworkClient| {
        client
            .take_actions()
            .iter()
            .find_map(|action| match action {
                ClientAction::OpenSocket { socket, .. } => Some(*socket),
                _ => None,
            })
    };
    let refused = |client: &mut NetworkClient| {
        client.take_notices().iter().any(|notice| {
            matches!(
                notice,
                ClientNotice::Ended {
                    cause: EndCause::Rejected,
                    ..
                }
            )
        })
    };
    let mut joining = client(None, None, true, true);
    joining.connect(choice("alice", None), 0.0);
    let socket = open(&mut joining).unwrap();
    joining.poll(5100.0);
    joining.socket_opened(socket, 5100.0);
    joining.socket_closed(socket, 1008, 5110.0);
    assert!(!refused(&mut joining));
    joining.poll(5700.0);
    let slow = open(&mut joining).expect("it tries again");
    joining.socket_closed(slow, 1008, 10_800.0);
    joining.poll(11_400.0);
    let retry = open(&mut joining).expect("without a longer backoff");
    joining.socket_opened(retry, 11_410.0);
    joining.socket_closed(retry, 1008, 11_420.0);
    assert!(refused(&mut joining), "too soon to be the join timeout");

    let (mut net, alice) = in_battle();
    let seated = socket_id(&net, alice);
    net.run(6000.0);
    let now = net.now;
    let client = &mut net.peers[alice].client;
    client.socket_closed(seated, 1008, now);
    assert!(refused(client), "a seated player's 1008 is final");
}

/// A connection that fails on this side after the join timeout heard nothing from the
/// server: its retries keep backing off.
#[test]
fn connections_that_fail_slowly_back_off_like_any_other() {
    let opened = |client: &mut NetworkClient| {
        client
            .take_actions()
            .iter()
            .find_map(|action| match action {
                ClientAction::OpenSocket { socket, .. } => Some(*socket),
                _ => None,
            })
    };
    let mut joining = client(None, None, true, true);
    joining.connect(choice("alice", None), 0.0);
    let mut now = 0.0;
    for _ in 0..2 {
        let socket = opened(&mut joining).expect("another attempt");
        now += 6000.0;
        joining.socket_closed(socket, 1006, now);
        now += 1000.0;
        joining.poll(now);
    }
    // The third failure: a first retry comes within half a second, this one does not.
    let socket = opened(&mut joining).expect("a third attempt");
    now += 6000.0;
    joining.socket_closed(socket, 1006, now);
    joining.poll(now + 500.0);
    assert_eq!(
        opened(&mut joining),
        None,
        "retried as if it were the first"
    );
    joining.poll(now + 2000.0);
    assert!(opened(&mut joining).is_some(), "but it does try again");
}

/// Clients that one fault dropped at the same instant come back spread out, none later
/// than the fixed half second they once all waited.
#[test]
fn clients_dropped_together_retry_apart() {
    let retries: Vec<f64> = (0..200)
        .map(|seed| {
            let mut client = NetworkClient::new(ClientConfig {
                server_url: "ws://127.0.0.1:8787/".into(),
                room: "ABCDEFGH".into(),
                saved_seat: None,
                delay: None,
                seed,
                dodger_first: true,
                shooter_first: true,
            });
            client.connect(choice("alice", None), 0.0);
            client.take_actions();
            client.socket_closed(1, 1006, 0.0);
            (0..=500)
                .map(f64::from)
                .find(|now| {
                    client.poll(*now);
                    !client.take_actions().is_empty()
                })
                .expect("a retry within half a second")
        })
        .collect();
    let busiest = retries
        .iter()
        .map(|from| {
            let together = |at: &&f64| (*from..from + 50.0).contains(*at);
            retries.iter().filter(together).count()
        })
        .max()
        .unwrap();
    assert!(busiest < 50, "{busiest} of 200 in one 50 ms");
}

/// Heartbeats measure the round trip of a delay the page joins with, and of one it
/// changes to mid-session, both ways, without reconnecting.
#[test]
fn heartbeats_measure_round_trips_as_the_transport_delay_changes_mid_session() {
    let delayed = |half_ms| DelaySettings {
        half_ms,
        ..DelaySettings::default()
    };
    let mut net = Network::new();
    let alice = net.add(None, Some(delayed(40.0)));
    net.connect(alice, choice("alice", Some(settings(MapId::Village))));
    net.run(3000.0);
    assert!(net.peers[alice].client.connected);
    let rtt = net.peers[alice].client.stats(net.now).rtt_ms;
    assert!(
        (80.0..120.0).contains(&rtt),
        "a 40 ms each way delay measures ~80 ms: {rtt}"
    );
    assert!(net.peers[alice].client.active_input());
    net.peers[alice].client.set_delay(delayed(0.0));
    net.run(3000.0);
    let rtt = net.peers[alice].client.stats(net.now).rtt_ms;
    assert!(rtt < 40.0, "the delay is gone: {rtt}");
    net.peers[alice].client.set_delay(delayed(40.0));
    net.run(3000.0);
    let rtt = net.peers[alice].client.stats(net.now).rtt_ms;
    assert!((80.0..120.0).contains(&rtt), "40 ms each way again: {rtt}");
    assert!(net.peers[alice].client.connected);
    assert!(net.ended(alice).is_none());
}

#[test]
fn a_room_reset_ends_the_connection_and_forgets_the_seat() {
    let mut net = Network::new();
    let alice = net.add(None, None);
    net.connect(alice, choice("alice", Some(settings(MapId::Village))));
    net.run(200.0);
    net.host.dispose("server-restart");
    net.settle();
    assert_eq!(
        net.ended(alice),
        Some((
            EndCause::RoomEnded,
            "The game server restarted, which closed every room.".into()
        ))
    );
    assert!(net.peers[alice].saved.is_none());
    assert!(net.peers[alice].client.stopped);
}

#[test]
fn a_second_tab_takes_the_seat_and_the_first_ends_as_other_tab() {
    let mut net = Network::new();
    let first = net.add(None, None);
    net.connect(first, choice("alice", Some(settings(MapId::Village))));
    net.run(200.0);
    let saved = net.peers[first].saved.clone().unwrap();
    let second = net.add(Some(saved), None);
    net.connect(second, choice("alice", None));
    net.run(200.0);
    assert_eq!(
        net.ended(first).map(|(cause, _)| cause),
        Some(EndCause::OtherTab)
    );
    assert!(net.peers[second].client.connected);
}

#[test]
fn an_expired_seat_or_a_gone_room_ends_with_its_own_cause() {
    let mut net = Network::new();
    let stale = net.add(
        Some(SavedSeat {
            token: "credential-never-issued".into(),
            room_epoch: "epoch-1".into(),
        }),
        None,
    );
    net.connect(stale, choice("zed", None));
    net.run(100.0);
    assert_eq!(
        net.ended(stale).map(|(cause, _)| cause),
        Some(EndCause::SeatExpired)
    );
    let gone = net.add(None, None);
    net.connect(
        gone,
        JoinChoice {
            existing_room: Some(true),
            ..choice("late", None)
        },
    );
    net.run(100.0);
    assert_eq!(
        net.ended(gone),
        Some((EndCause::RoomEnded, "This room has ended.".into()))
    );
}

#[test]
fn a_server_that_never_answers_ends_as_lost_after_the_reconnect_window() {
    let mut client = client(None, None, true, true);
    let mut now = 0.0;
    client.connect(choice("alice", None), now);
    let mut opened = 0;
    let mut lost = None;
    while now < 60_000.0 && lost.is_none() {
        for action in client.take_actions() {
            if let ClientAction::OpenSocket { socket, .. } = action {
                opened += 1;
                // Every attempt fails before the socket opens.
                client.socket_closed(socket, 1006, now);
            }
        }
        for notice in client.take_notices() {
            if let ClientNotice::Ended { cause, .. } = notice {
                lost = Some((cause, now));
            }
        }
        now += 100.0;
        client.poll(now);
    }
    let (cause, at) = lost.expect("the client gives up");
    assert_eq!(cause, EndCause::Lost);
    assert!((30_000.0..36_000.0).contains(&at), "gave up at {at}");
    assert!(opened >= 6, "backoff retried {opened} times");
}

/// The own hull, predicted: a press moves it on the next frames whatever the round trip,
/// the prediction runs about a round trip ahead of the host, and in open driving the
/// host's snapshots correct it by millimetres.
#[test]
fn the_own_hull_responds_at_once_and_snapshots_barely_correct_it() {
    for (rtt, jitter, stall) in [
        (0.0, 0.0, 0.0),
        (100.0, 0.0, 0.0),
        (200.0, 0.0, 0.0),
        (100.0, 10.0, 0.0),
        (100.0, 0.0, 100.0),
        (100.0, 0.0, -1.0),
    ] {
        let mut net = Network::new();
        // A negative stall marks the uneven-frames case: about 60 Hz, drifting against
        // the ticks, so some frames step no tick and others two.
        let stall = if stall < 0.0 {
            net.frame_ms = vec![9.0, 24.0];
            0.0
        } else {
            stall
        };
        let delay = DelaySettings {
            half_ms: rtt / 2.0,
            jitter_ms: jitter,
            stall_ms: 0.0,
        };
        let alice = net.add(None, Some(delay));
        let mut room = settings(MapId::Harbor);
        room.humans_only = true;
        net.connect(alice, choice("alice", Some(room)));
        net.run(3000.0);
        assert!(net.peers[alice].client.active_input());
        let mut responses = Vec::new();
        // Presses, holds, turns and releases, each long enough to settle.
        let script = [
            (0.0, 1.0, 700.0),
            (0.0, 0.0, 500.0),
            (1.0, 0.0, 600.0),
            (0.0, -1.0, 600.0),
            (0.0, 0.0, 500.0),
            (-0.6, 0.8, 700.0),
            (0.0, 0.0, 500.0),
        ];
        for (move_x, move_z, hold) in script.iter().cycle().take(14) {
            let viewer = |net: &Network| {
                let viewer = net.peers[alice].client.display().unwrap().viewer().unwrap();
                (viewer.position.x, viewer.position.z, viewer.heading)
            };
            let before = viewer(&net);
            let was_idle =
                net.peers[alice].input.move_x == 0.0 && net.peers[alice].input.move_z == 0.0;
            net.peers[alice].input.move_x = *move_x;
            net.peers[alice].input.move_z = *move_z;
            // The key goes down while the page is stalled; its first frame comes late.
            net.peers[alice].stalled_until = net.now + stall;
            net.run(stall);
            let mut frames = 0;
            while frames < 60 {
                net.run(FRAME_MS);
                frames += 1;
                let (x, z, heading) = viewer(&net);
                if (x - before.0).hypot(z - before.1) > 0.02 || (heading - before.2).abs() > 0.02 {
                    break;
                }
            }
            if was_idle {
                responses.push(frames);
            }
            net.run(hold - frames as f64 * FRAME_MS);
        }
        let stats = net.peers[alice].client.stats(net.now);
        eprintln!(
            "rtt {rtt} jitter {jitter} stall {stall}: response frames {responses:?}, lead {:.0} ms, \
             {} corrections, {:.4} m/s, p95 {:.4} m, max {:.4} m",
            stats.prediction_lead_ms,
            stats.corrections,
            stats.correction_m_per_s,
            stats.correction_p95_m,
            stats.correction_max_m
        );
        assert!(
            responses.iter().all(|frames| *frames <= 3),
            "a press shows within three frames: {responses:?}"
        );
        assert!(stats.corrections > 100);
        assert!(stats.correction_p95_m < 0.002, "{stats:?}");
        assert!(stats.correction_max_m < 0.01, "{stats:?}");
        assert!(
            stats.prediction_lead_ms > rtt && stats.prediction_lead_ms < rtt + 150.0,
            "{stats:?}"
        );
    }
}

#[test]
fn a_mid_round_joiner_draws_every_shell_in_flight_where_the_host_flies_it() {
    let mut net = Network::new();
    let alice = net.add(None, None);
    net.connect(alice, choice("alice", Some(settings(MapId::Village))));
    net.run(300.0);
    let shooter = net.peers[alice].client.control().unwrap().tank_id;
    // The host records every sweep. Bots fire their own shells; alice's tank also fires a
    // ricochet and a rocket in turn, sweeping round the compass.
    let sweeps = Arc::new(Mutex::new(Vec::new()));
    let log = sweeps.clone();
    net.host.tick_hook = Some(Box::new(move |sim, tick| {
        let moves = sim
            .projectile_moves
            .as_ref()
            .expect("a room records sweeps");
        log.lock().unwrap().extend(Sweep::record(moves, tick));
        if tick % 10 == 0 {
            let weapon = if tick % 20 == 0 {
                Weapon::Ricochet
            } else {
                Weapon::Rocket
            };
            if let Some(index) = sim.tank_index(shooter)
                && sim.tanks[index].alive
            {
                fire_from(sim, index, weapon, tick as f64 * 2.4);
            }
        }
    }));
    // Join once a ricochet that has bounced, a rocket and a few other shells are airborne.
    let airborne = |net: &Network| {
        let shots = &net.host.simulation.as_ref().unwrap().shots;
        let flying = || shots.iter().filter(|shot| shot.life > 0.0);
        let bounced = flying().any(|shot| shot.weapon == Weapon::Ricochet && shot.ricocheted);
        let rocket = flying().any(|shot| shot.weapon == Weapon::Rocket);
        (bounced && rocket && flying().count() >= 4)
            .then(|| flying().map(|shot| shot.id).collect::<Vec<_>>())
    };
    let mut waited = 0.0;
    let in_flight = loop {
        if let Some(ids) = airborne(&net) {
            break ids;
        }
        assert!(
            waited < 20_000.0,
            "the room never had a bounced ricochet and a rocket airborne"
        );
        net.run(FRAME_MS);
        waited += FRAME_MS;
    };
    // Bob draws every shell on the display clock, where the host's sweeps are compared.
    net.dodger_first = false;
    let bob = net.add(None, None);
    net.connect(
        bob,
        JoinChoice {
            existing_room: Some(true),
            ..choice("bob", None)
        },
    );
    // What bob draws at each frame's display tick.
    let mut reads: Vec<(f64, Vec<RenderShot>)> = Vec::new();
    let mut baseline = None;
    let mut frames = net.peers[bob].frames;
    // Long enough for every shell in flight at the join to end, plus a display buffer.
    let watch = (COMBAT.projectile_lifetime * 1000.0 / FRAME_MS) as usize + 60;
    for _ in 0..watch {
        net.run(FRAME_MS);
        let peer = &net.peers[bob];
        if baseline.is_none() && peer.client.mirror().state.is_some() {
            // At least the baseline's tick: frames may already have followed it.
            baseline = Some(peer.client.mirror().tick as f64);
        }
        if peer.frames > frames {
            frames = peer.frames;
            let shots = peer.client.display().unwrap().shots.clone();
            // The margin is how far the newest frame, the mirror's, is ahead of the display.
            let stats = peer.client.stats(net.now);
            let display = stats.server_tick as f64 - stats.margin_ms / SIMULATION_STEP_MS;
            reads.push((display, shots));
        }
    }
    let baseline = baseline.expect("bob received a baseline");
    assert!(reads.len() > 200, "bob drew {} frames", reads.len());
    let sweeps = sweeps.lock().unwrap();
    for id in &in_flight {
        assert!(
            sweeps
                .iter()
                .any(|sweep| sweep.id == *id && sweep.end >= baseline),
            "shell {id} was still flying at bob's baseline"
        );
    }
    let newest = net.host.tick() as f64;
    // Every drawn shell flies there, at the host's position and heights, and from the
    // baseline on every shell flying well inside a sweep is drawn. The display starts a
    // buffer behind the baseline, which holds only each shell's current path (and only the
    // baseline pose for tanks): until the display reaches the baseline, a shell that turned
    // or ended just before it is missing, never misplaced.
    let (compared, _) = assert_drawn_where_simulated(&sweeps, &reads, newest, baseline);
    assert!(compared > 100, "compared {compared} drawn shells");
    // Each shell in flight at the join is drawn on until its last sweep.
    for id in &in_flight {
        let end = sweeps
            .iter()
            .rfind(|sweep| sweep.id == *id)
            .map(|sweep| sweep.end)
            .unwrap();
        let last_drawn = reads
            .iter()
            .filter(|(_, shots)| shots.iter().any(|shot| shot.id == *id))
            .map(|(tick, _)| *tick)
            .reduce(f64::max)
            .unwrap_or_else(|| panic!("bob never draws shell {id}, in flight at the join"));
        assert!(
            end < newest - 3.0 && last_drawn > end - 1.5,
            "shell {id} ends at tick {end} but is last drawn at {last_drawn}"
        );
    }
}

/// Alice in a village room with bots, behind a 100 ms round trip, drives at the nearest
/// enemy and circles it from 18 m for a minute: how close the shells that hit her were
/// drawn to her hull as her present reached each hit, and how many hit before they were
/// drawn at all.
/// Steps of 100 ms the battle lasts: long enough for several hits whatever cover the
/// shells meet on the way (cottage walls now stop some and let others through).
const BATTLE_STEPS: usize = 900;

fn shells_that_hit(dodger_first: bool) -> (Samples, u64) {
    let mut net = Network::new();
    net.dodger_first = dodger_first;
    let delay = DelaySettings {
        half_ms: 50.0,
        jitter_ms: 0.0,
        stall_ms: 0.0,
    };
    let alice = net.add(None, Some(delay));
    net.connect(alice, choice("alice", Some(settings(MapId::Village))));
    net.run(300.0);
    let tank_id = net.peers[alice].client.control().unwrap().tank_id;
    for step in 0..BATTLE_STEPS {
        let sim = net.host.simulation.as_ref().unwrap();
        let me = &sim.tanks[sim.tank_index(tank_id).unwrap()];
        let target = me.alive.then(|| {
            let here = sim.body_translation(me.body).planar();
            sim.tanks
                .iter()
                .filter(|tank| tank.alive && tank.team != me.team)
                .map(|tank| sim.body_translation(tank.body).planar())
                .map(|there| (there.x - here.x, there.z - here.z))
                .min_by(|a, b| a.0.hypot(a.1).total_cmp(&b.0.hypot(b.1)))
        });
        if let Some(Some((dx, dz))) = target {
            let gap = dx.hypot(dz).max(0.1);
            let side = if (step / 20) % 2 == 0 { 1.0 } else { -1.0 };
            let (x, z) = if gap > 18.0 {
                (dx / gap, dz / gap)
            } else {
                (dz / gap * side, -dx / gap * side)
            };
            net.peers[alice].input.move_x = x;
            net.peers[alice].input.move_z = z;
        }
        net.run(100.0);
    }
    let feel = &net.peers[alice].client.feel;
    (feel.incoming_offset.clone(), feel.unseen_incoming)
}

#[test]
fn enemy_shells_reach_a_dodger_where_its_hull_is_drawn() {
    // The two minutes of battle are independent, so they play at once.
    let ((dodging, unseen), (delayed, unseen_delayed)) = std::thread::scope(|scope| {
        let dodging = scope.spawn(|| shells_that_hit(true));
        let delayed = shells_that_hit(false);
        (dodging.join().expect("the dodger-first battle"), delayed)
    });
    let describe = |samples: &Samples| {
        format!(
            "{} hits, p50 {:.2} m, p90 {:.2} m, largest {:.2} m",
            samples.count,
            samples.percentile(0.5),
            samples.percentile(0.9),
            samples.largest
        )
    };
    eprintln!(
        "incoming offset: dodger first {} ({unseen} unseen), display clock {} ({unseen_delayed} unseen)",
        describe(&dodging),
        describe(&delayed)
    );
    // Seven to ten hits, depending on the platform's floating point.
    assert!(
        dodging.count >= 5,
        "enough hits to judge: {}",
        dodging.count
    );
    // Drawn toward the present, a shell meets the hull as the present reaches its hit (its
    // strike drawn there)...
    assert!(dodging.percentile(0.9) < 0.5, "{}", describe(&dodging));
    // ...where on the display clock alone it is still about a view delay of flight away.
    assert!(delayed.percentile(0.5) > 2.0, "{}", describe(&delayed));
}

/// Alice in a village room with bots, behind a 100 ms round trip, circles the nearest
/// enemy from 18 m for a minute and holds fire at it as her page draws it: how far the
/// host's impacts were from where her page drew the tanks she hit.
fn shots_that_hit(shooter_first: bool) -> Samples {
    let mut net = Network::new();
    net.shooter_first = shooter_first;
    let delay = DelaySettings {
        half_ms: 50.0,
        jitter_ms: 0.0,
        stall_ms: 0.0,
    };
    let alice = net.add(None, Some(delay));
    net.connect(alice, choice("alice", Some(settings(MapId::Village))));
    net.run(300.0);
    let tank_id = net.peers[alice].client.control().unwrap().tank_id;
    for step in 0..BATTLE_STEPS {
        let sim = net.host.simulation.as_ref().unwrap();
        let me = &sim.tanks[sim.tank_index(tank_id).unwrap()];
        let target = me.alive.then(|| {
            let here = sim.body_translation(me.body).planar();
            sim.tanks
                .iter()
                .filter(|tank| tank.alive && tank.team != me.team)
                .map(|tank| sim.body_translation(tank.body).planar())
                .map(|there| (there.x - here.x, there.z - here.z))
                .min_by(|a, b| a.0.hypot(a.1).total_cmp(&b.0.hypot(b.1)))
        });
        if let Some(Some((dx, dz))) = target {
            let gap = dx.hypot(dz).max(0.1);
            let side = if (step / 20) % 2 == 0 { 1.0 } else { -1.0 };
            let (x, z) = if gap > 18.0 {
                (dx / gap, dz / gap)
            } else {
                (dz / gap * side, -dx / gap * side)
            };
            net.peers[alice].input.move_x = x;
            net.peers[alice].input.move_z = z;
        }
        // Aim at the nearest enemy where Alice's page draws it.
        let aim = net.peers[alice].client.display().and_then(|state| {
            let viewer = state.viewer()?;
            state
                .tanks
                .iter()
                .filter(|tank| tank.alive && tank.team != viewer.team)
                .map(|tank| {
                    (
                        tank.position.x - viewer.position.x,
                        tank.position.z - viewer.position.z,
                    )
                })
                .min_by(|a, b| a.0.hypot(a.1).total_cmp(&b.0.hypot(b.1)))
        });
        if let Some((dx, dz)) = aim {
            net.peers[alice].input.aim_angle = dx.atan2(dz);
            net.peers[alice].input.fire = true;
        }
        net.run(100.0);
    }
    net.peers[alice].client.feel.hit_offset.clone()
}

#[test]
fn a_shooter_hits_tanks_where_its_page_drew_them() {
    // The two minutes of battle are independent, so they play at once.
    let (favored, judged_now) = std::thread::scope(|scope| {
        let favored = scope.spawn(|| shots_that_hit(true));
        let judged_now = shots_that_hit(false);
        (
            favored.join().expect("the shooter-first battle"),
            judged_now,
        )
    });
    let describe = |samples: &Samples| {
        format!(
            "{} hits, p50 {:.2} m, p90 {:.2} m, largest {:.2} m",
            samples.count,
            samples.percentile(0.5),
            samples.percentile(0.9),
            samples.largest
        )
    };
    eprintln!(
        "hit offset: shooter first {}, host's present {}",
        describe(&favored),
        describe(&judged_now)
    );
    // Aimed at the tanks as drawn, with no lead for the view delay, shells strike where
    // the tanks were drawn. Judged in the host's present, a tank on the move is struck a
    // view delay's travel away, a metre or more, while most bots hit stand or crawl and
    // are struck where drawn either way. How many hit, and how many of those were on the
    // move, follows the match and the platform's floating point (19 to 31 hits in a
    // minute, a few of them far), so the furthest hit is compared, not a share.
    for samples in [&favored, &judged_now] {
        assert!(
            samples.count >= 5,
            "enough hits to judge: {}",
            describe(samples)
        );
    }
    assert!(favored.percentile(0.9) < 0.3, "{}", describe(&favored));
    assert!(favored.largest < 0.5, "{}", describe(&favored));
    assert!(judged_now.largest > 1.0, "{}", describe(&judged_now));
}

#[test]
fn a_tank_that_stopped_far_away_is_not_drawn_driving_in_on_its_old_input() {
    let mut net = Network::new();
    let delay = DelaySettings {
        half_ms: 50.0,
        jitter_ms: 0.0,
        stall_ms: 0.0,
    };
    let alice = net.add(None, Some(delay));
    let bob = net.add(None, None);
    let humans_only = RoomSettings {
        humans_only: true,
        ..settings(MapId::Harbor)
    };
    net.connect(alice, choice("alice", Some(humans_only)));
    net.run(300.0);
    net.connect(
        bob,
        JoinChoice {
            team: Some(Team::Red),
            ..choice("bob", None)
        },
    );
    net.run(1500.0);
    let alice_id = net.peers[alice].client.control().unwrap().tank_id;
    let bob_id = net.peers[bob].client.control().unwrap().tank_id;
    // Bob waits 32 m down a clear lane from Alice, who stays parked.
    let sim = net.host.simulation.as_mut().unwrap();
    let (alice_index, bob_index) = (
        sim.tank_index(alice_id).unwrap(),
        sim.tank_index(bob_id).unwrap(),
    );
    let from = sim.body_translation(sim.tanks[alice_index].body).planar();
    let lane = (0..32)
        .map(|step| f64::from(step) * std::f64::consts::TAU / 32.0)
        .find(|angle| {
            sim.visible(
                from,
                Vec2::new(from.x + 34.0 * angle.sin(), from.z + 34.0 * angle.cos()),
            )
        })
        .expect("some lane is clear");
    let toward = Vec2::new(-lane.sin(), -lane.cos());
    set_translation(
        sim,
        bob_index,
        from.x - toward.x * 32.0,
        0.65,
        from.z - toward.z * 32.0,
    );
    set_linvel(sim, bob_index, 0.0, 0.0, 0.0);
    // He drives toward her, and a nudge to her hull makes her prediction replay, placing
    // him driving in her predicted world...
    net.peers[bob].input.move_x = toward.x;
    net.peers[bob].input.move_z = toward.z;
    net.run(400.0);
    let sim = net.host.simulation.as_mut().unwrap();
    let at = sim.body_translation(sim.tanks[alice_index].body);
    set_translation(sim, alice_index, at.x + 0.5, at.y, at.z);
    set_linvel(sim, alice_index, 0.0, 0.0, 0.0);
    net.run(200.0);
    // ...then stops far away, while every snapshot confirms her prediction.
    net.peers[bob].input.move_x = 0.0;
    net.peers[bob].input.move_z = 0.0;
    net.run(500.0);
    let sim = net.host.simulation.as_ref().unwrap();
    let stopped = sim.body_translation(sim.tanks[bob_index].body).planar();
    assert!(distance(stopped, from) > 22.0, "bob stopped far away");
    let mut nearest = f64::INFINITY;
    for _ in 0..180 {
        net.run(FRAME_MS);
        let display = net.peers[alice].client.display().unwrap();
        let viewer = display.viewer().unwrap().position.planar();
        let drawn = display.tanks.iter().find(|tank| tank.id == bob_id).unwrap();
        nearest = nearest.min(distance(drawn.position.planar(), viewer));
    }
    assert!(
        nearest > 20.0,
        "bob is drawn {nearest} m from alice, though he stopped {} m away",
        distance(stopped, from)
    );
}

/// The second of two quick steps counts from the first one's weapon, however long the host
/// takes to show it.
#[test]
fn quick_ammo_steps_each_move_one_weapon_on_a_slow_connection() {
    for half_ms in [15.0, 50.0, 100.0] {
        for apart in [60.0, 130.0, 250.0, 500.0] {
            let mut net = Network::new();
            let delay = DelaySettings {
                half_ms,
                jitter_ms: 0.0,
                stall_ms: 0.0,
            };
            let alice = net.add(None, Some(delay));
            let room = RoomSettings {
                humans_only: true,
                ..settings(MapId::Harbor)
            };
            net.connect(alice, choice("alice", Some(room)));
            net.run(1500.0);
            let id = net.tank(alice).id;
            let sim = net.host.simulation.as_mut().unwrap();
            let index = sim.tank_index(id).unwrap();
            sim.tanks[index].ammo.spread = 3.0;
            sim.tanks[index].ammo.rocket = 3.0;
            sim.tanks[index].ammo.piercing = 3.0;
            net.run(500.0);
            assert_eq!(net.tank(alice).selected_ammo, Weapon::Standard);
            for _ in 0..2 {
                net.peers[alice].input.ammo_selection = Some(AmmoSelection::Step(1));
                net.run(FRAME_MS);
                net.peers[alice].input.ammo_selection = None;
                net.run(apart - FRAME_MS);
            }
            net.run(1000.0);
            assert_eq!(
                net.tank(alice).selected_ammo,
                Weapon::Rocket,
                "{half_ms} ms each way, {apart} ms apart"
            );
            // Once settled, a step counts from what the host selected since.
            let sim = net.host.simulation.as_mut().unwrap();
            sim.tanks[index].selected_ammo = Weapon::Standard;
            net.run(500.0);
            net.peers[alice].input.ammo_selection = Some(AmmoSelection::Step(1));
            net.run(FRAME_MS);
            net.peers[alice].input.ammo_selection = None;
            net.run(1000.0);
            assert_eq!(net.tank(alice).selected_ammo, Weapon::Spread);
        }
    }
}
