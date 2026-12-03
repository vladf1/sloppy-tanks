//! Snapshot traffic of seeded rooms, for before/after comparisons of the wire format.
//! `cargo run -p sloppy-server --release --example snapshot_bandwidth -- [label] [seconds]
//! [seeds]` (defaults: `run`, 60, `4242`; seeds comma-separated).
//!
//! Each room (the Village with bot fill, the Stress Grid and the Scrap Yard) runs a
//! `MatchHost` on a manual clock that fires as the host's next tick falls due, rounded up
//! to the whole millisecond as the server's room timer does (60 Hz while a round runs),
//! with four scripted players that send input every interval, drive, sweep their turrets
//! and fire like the traffic bots. Every message goes out as the server's session sends
//! it: the room's batches compressed once for every connection (`shared_frames`), seat
//! messages plain and the rest through a server-role WebSocket codec per connection
//! (permessage-deflate with context takeover, as the server negotiates with browsers), and
//! each client inflates what reached it through a client-role codec. The report has raw
//! and on-the-wire bytes per message type, the host's interval time, the encode time (the
//! shared compression and every codec), each client's decode time (parse, apply and
//! project one batch), and the projectile path entries received with their raw
//! bytes. Every projected frame is hashed into `<label>-<room>-<seed>-frames.txt` and every
//! seat message's acknowledgement, hull and bodies into `...-seats.txt`, so two builds can
//! show they replicate identical state. With `SLOPPY_VERIFY=1` every client's mirror is
//! also compared with the host's own capture after every frame and batch, and every hull
//! a seat message brings with the host's;
//! `SLOPPY_DUMP=1` writes every message sent; `SLOPPY_SERVER_WINDOW_BITS=<9-15>` limits
//! the server's compression window as a client's offer can (below 15 each connection
//! compresses the batches itself, as the server then does); `SLOPPY_PLAYERS=<1-8>` seats
//! that many players instead of four. Results land in the ignored
//! `artifacts/performance/snapshot-bandwidth/`. Manual evidence, not a CI gate.

use std::collections::BTreeMap;
use std::hash::{DefaultHasher, Hash, Hasher};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::Instant;

use bytes::BytesMut;
use serde::Serialize;
use serde_json::{Value, json};
use sloppy_core::net::match_host::{HostEvent, MatchHost, MatchHostOptions};
use sloppy_core::net::player_names::NameRule;
use sloppy_core::net::prediction::{HullState, MovingBody};
use sloppy_core::net::protocol::{
    CONTENT_VERSION, MAX_SERVER_MESSAGE_BYTES, Message, PROTOCOL_VERSION,
};
use sloppy_core::net::replication::{
    BinaryMessage, SeatReference, StateMirror, read_binary_message,
};
use sloppy_core::net::scene_codec::Scene;
use sloppy_core::net::schema::parse_record;
use sloppy_core::net::shot_paths::PathEntry;
use sloppy_core::sim::math::Random;
use sloppy_server::session::HOST_INTERVAL_MS;
use sloppy_server::shared_frames::{SharedFrames, Sharing};
use sloppy_server::websocket::codec::worth_compressing;
use sloppy_server::websocket::{Codec, DeflateParams, Event, Role};

const ROOMS: [(&str, &str); 3] = [
    ("standard", "village"),
    ("stress-grid", "stress-test"),
    ("scrap-yard", "superstress"),
];
/// Seated players unless `SLOPPY_PLAYERS` says otherwise (a room seats at most 8).
const DEFAULT_PLAYERS: usize = 4;
const DEFAULT_SEED: u32 = 4242;
const INPUT_SEED: f64 = 77.0;
/// Host intervals before the measured window (joins, lobby, first baseline): 2 s.
const WARMUP_INTERVALS: u64 = 120;
/// Host intervals per measured second: one tick each.
const INTERVALS_PER_SECOND: u64 = 60;
/// How often a player sends input while driving: the page's active cadence
/// (`input_cadence::ACTIVE_INTERVAL_MS`), within the host's message rate limit.
const INPUT_INTERVAL_MS: u64 = 50;

struct Player {
    name: String,
    /// The server's end of the connection, and the client's, which inflates what it sends.
    codec: Codec,
    client: Codec,
    mirror: StateMirror,
    seat: SeatReference,
    /// The newest batch's tick, which the seat message after it gives the hull at.
    seat_tick: u64,
    /// One line per seat message: the player, the tick and a hash of what it says.
    seats: Vec<String>,
    room_epoch: String,
    round_id: u64,
    tank_id: Option<u32>,
    control_epoch: u64,
    seq: u64,
    aim: f64,
    turret_speed: f64,
    move_x: f64,
    move_z: f64,
    fire: bool,
    maneuver_until: u64,
    last_ping: u64,
    last_input: u64,
    decode_ms: Vec<f64>,
    frames: Vec<String>,
    truth: Truth,
    mismatches: Vec<String>,
    /// Projectile path entries received (launches, new paths, ends) and their raw bytes.
    paths: [u64; 3],
    path_bytes: u64,
}

/// The host's scene after each tick, and each tank's hull as a seat message sends it.
type Truth = std::sync::Arc<std::sync::Mutex<BTreeMap<u64, (Scene, BTreeMap<u32, HullState>)>>>;

#[derive(Default)]
struct Traffic {
    raw: BTreeMap<String, u64>,
    wire: BTreeMap<String, u64>,
    count: BTreeMap<String, u64>,
    encode_ms: Vec<f64>,
}

fn summary(samples: &[f64]) -> Value {
    let mut sorted = samples.to_vec();
    sorted.sort_by(f64::total_cmp);
    let n = sorted.len().max(1);
    let at = |fraction: f64| sorted.get(((fraction * n as f64) as usize).min(n - 1));
    let round = |value: f64| (value * 10_000.0).round() / 10_000.0;
    json!({
        "n": sorted.len(),
        "mean": round(sorted.iter().sum::<f64>() / n as f64),
        "p50": at(0.5).map(|v| round(*v)),
        "p95": at(0.95).map(|v| round(*v)),
        "max": sorted.last().map(|v| round(*v)),
        "total": round(sorted.iter().sum::<f64>()),
    })
}

fn message_type(message: &Message) -> String {
    match message {
        Message::Text(text) => parse_record(text)
            .ok()
            .and_then(|message| message.get("type")?.as_str().map(str::to_string))
            .unwrap_or_else(|| "other".into()),
        Message::Binary(bytes) => Message::binary_type(bytes).to_string(),
    }
}

/// A projected frame's line in the frames file: the player, the tick and a hash of the
/// state the player sees.
fn frame_line(name: &str, tick: u64, state: &impl Serialize) -> String {
    let mut hasher = DefaultHasher::new();
    serde_json::to_string(state)
        .expect("JSON")
        .hash(&mut hasher);
    format!("{name} {tick} {:016x}", hasher.finish())
}

impl Player {
    fn hash_frame(&mut self) {
        let Some(tank) = self.tank_id else { return };
        if let Ok(state) = self.mirror.render(tank) {
            self.frames
                .push(frame_line(&self.name, self.mirror.tick, &state));
        }
    }

    /// What the browser's `NetworkClient` does with a message, minus display timing.
    fn receive(&mut self, message: &Message) {
        let text = match message {
            Message::Text(text) => text,
            Message::Binary(bytes) => return self.receive_binary(bytes),
        };
        let Ok(message) = parse_record(text) else {
            panic!("unreadable message");
        };
        match message.get("type").and_then(Value::as_str) {
            Some("welcome") => {
                self.room_epoch = message["roomEpoch"].as_str().unwrap().to_string();
            }
            Some("lobby") => self.round_id = message["roundId"].as_u64().unwrap(),
            Some("control") => {
                self.tank_id = message["tankId"].as_u64().map(|id| id as u32);
                self.control_epoch = message["controlEpoch"].as_u64().unwrap();
            }
            _ => {}
        }
    }

    fn receive_binary(&mut self, bytes: &[u8]) {
        let start = Instant::now();
        match read_binary_message(bytes).expect("readable state") {
            BinaryMessage::Full(baseline) => {
                self.seat = SeatReference::default();
                self.mirror
                    .apply_full(&baseline, &self.room_epoch, self.round_id)
                    .expect("valid baseline");
                self.hash_frame();
            }
            BinaryMessage::Snapshot(mut batch) => {
                let mut rendered = Vec::new();
                let batch_tick = batch.tick;
                self.seat_tick = batch_tick;
                let mut entries = Vec::new();
                batch.skip_through(self.mirror.seq).expect("frame lengths");
                while batch.remaining() > 0 {
                    let extras = self
                        .mirror
                        .apply_snapshot(&mut batch)
                        .expect("contiguous frames");
                    entries.extend(extras.paths);
                    if let Some((scene, _)) = self.truth.lock().unwrap().get(&self.mirror.tick)
                        && self.mirror.state.as_ref().unwrap().to_scene() != *scene
                    {
                        self.mismatches
                            .push(format!("{} frame tick {}", self.name, self.mirror.tick));
                    }
                    if let Some(tank) = self.tank_id {
                        rendered
                            .push((self.mirror.tick, self.mirror.render(tank).expect("viewer")));
                    }
                }
                self.decode_ms.push(start.elapsed().as_secs_f64() * 1000.0);
                let mut bytes = Vec::new();
                for entry in &entries {
                    let kind = match entry {
                        PathEntry::Launch(_) => 0,
                        PathEntry::Change(_) => 1,
                        PathEntry::End { .. } => 2,
                    };
                    self.paths[kind] += 1;
                    entry.write_binary(&mut bytes, batch_tick);
                }
                self.path_bytes += bytes.len() as u64;
                for (tick, state) in rendered {
                    self.frames.push(frame_line(&self.name, tick, &state));
                }
            }
            BinaryMessage::Seat(message) => {
                let seat = message
                    .read(&mut self.seat, self.seat_tick)
                    .expect("valid seat message");
                if let (Some(hull), Some((_, hulls))) =
                    (&seat.hull, self.truth.lock().unwrap().get(&self.seat_tick))
                    && hulls.get(&self.tank_id.unwrap_or(u32::MAX)) != Some(hull)
                {
                    self.mismatches
                        .push(format!("{} hull tick {}", self.name, self.seat_tick));
                }
                let said = json!({
                    "ack": seat.ack,
                    "ackTick": seat.ack_tick,
                    "ackArrival": seat.ack_arrival,
                    "hull": seat.hull.as_ref().map(HullState::to_json),
                    "bodies": seat.bodies.iter().map(MovingBody::to_json).collect::<Vec<_>>(),
                });
                self.seats
                    .push(frame_line(&self.name, self.seat_tick, &said));
            }
        }
    }

    /// Bot-like driving: random maneuvers, a sweeping turret, input at the page's active
    /// cadence while the player has a tank, and a ping every second.
    fn update(&mut self, random: &mut Random, now: u64, out: &mut Vec<String>) {
        if now >= self.maneuver_until {
            self.maneuver_until = now + 400 + (random.next() * 2600.0) as u64;
            let heading = random.next() * std::f64::consts::TAU;
            let moving = random.next() >= 0.15;
            self.move_x = if moving { heading.sin() } else { 0.0 };
            self.move_z = if moving { heading.cos() } else { 0.0 };
            self.fire = random.next() < 0.6;
            self.turret_speed = (random.next() * 2.0 - 1.0) * 2.5;
        }
        if now >= self.last_ping + 1000 {
            self.last_ping = now;
            out.push(
                json!({"type": "ping", "roundId": self.round_id, "t": now, "observedTick": self.mirror.tick})
                    .to_string(),
            );
        }
        if self.tank_id.is_some() && now >= self.last_input + INPUT_INTERVAL_MS {
            // `turret_speed` is in radians per second.
            let turn = self.turret_speed * (now - self.last_input) as f64 / 1000.0;
            self.last_input = now;
            self.aim = (self.aim + turn).sin().atan2((self.aim + turn).cos());
            let round = |value: f64, scale: f64| (value * scale).round() / scale;
            self.seq += 1;
            let mut input = json!({
                "type": "input",
                "roundId": self.round_id,
                "controlEpoch": self.control_epoch,
                "moveX": round(self.move_x, 100.0),
                "moveZ": round(self.move_z, 100.0),
                "seq": self.seq,
                "observedTick": self.mirror.tick,
                "aim": {"angle": round(self.aim, 10_000.0)},
            });
            if self.fire {
                input["fire"] = json!(true);
            }
            out.push(input.to_string());
        }
    }
}

fn run(label: &str, room: &str, map: &str, seed: u32, seconds: u64, output: &Path) -> Value {
    let players_count = std::env::var("SLOPPY_PLAYERS")
        .ok()
        .map_or(DEFAULT_PLAYERS, |count| {
            count.parse().expect("a player count")
        });
    let mut token = 0;
    let mut host = MatchHost::new(MatchHostOptions {
        room_epoch: "traffic-room".into(),
        now_ms: 0,
        token: Box::new(move || {
            token += 1;
            format!("credential-{token:020}")
        }),
        seed,
        content_version: None,
        names: NameRule::Typed,
    });
    let verify = std::env::var_os("SLOPPY_VERIFY").is_some();
    let truth = Truth::default();
    if verify {
        let truth = truth.clone();
        host.tick_hook = Some(Box::new(move |simulation, tick| {
            let hulls = (0..simulation.tanks.len())
                .filter_map(|index| {
                    let hull = HullState::capture(simulation, index, tick)?;
                    Some((simulation.tanks[index].id, hull.as_sent()))
                })
                .collect();
            truth
                .lock()
                .unwrap()
                .insert(tick, (Scene::capture(simulation), hulls));
        }));
    }
    // A client may limit the server's compression window, as a browser's offer can.
    let deflate = DeflateParams {
        server_max_window_bits: std::env::var("SLOPPY_SERVER_WINDOW_BITS")
            .ok()
            .map(|bits| bits.parse().expect("window bits are 9 to 15")),
        ..DeflateParams::default()
    };
    let mut players: Vec<Player> = (0..players_count)
        .map(|index| Player {
            name: format!("p{index}"),
            codec: Codec::new(Role::Server, Some(&deflate), usize::MAX),
            client: Codec::new(Role::Client, Some(&deflate), MAX_SERVER_MESSAGE_BYTES),
            mirror: StateMirror::default(),
            seat: SeatReference::default(),
            seat_tick: 0,
            seats: Vec::new(),
            room_epoch: String::new(),
            round_id: 0,
            tank_id: None,
            control_epoch: 0,
            seq: 0,
            aim: 0.0,
            turret_speed: 0.0,
            move_x: 0.0,
            move_z: 0.0,
            fire: false,
            maneuver_until: 0,
            last_ping: 0,
            last_input: 0,
            decode_ms: Vec::new(),
            frames: Vec::new(),
            truth: truth.clone(),
            mismatches: Vec::new(),
            paths: [0; 3],
            path_bytes: 0,
        })
        .collect();
    let mut random = Random::new(INPUT_SEED);
    let mut traffic = Traffic::default();
    let mut advance_ms = Vec::new();
    let mut now = 0;
    let mut measuring;
    let mut dump = std::env::var_os("SLOPPY_DUMP").map(|_| {
        std::io::BufWriter::new(
            std::fs::File::create(output.join(format!("{label}-{room}-{seed}-messages.jsonl")))
                .unwrap(),
        )
    });
    // The room's batches, compressed once for every connection that can share them, as
    // the server's session sends them.
    let sharing = Sharing::negotiated(Some(&deflate));
    let mut shared = SharedFrames::new();
    let mut deliver =
        |host: &mut MatchHost, players: &mut [Player], traffic: &mut Traffic, measuring: bool| {
            for event in host.take_events() {
                let (connections, message, frame, mut encode) = match event {
                    HostEvent::Close {
                        connection,
                        code,
                        reason,
                    } => panic!("the host closed connection {connection}: {code} {reason}"),
                    HostEvent::Changed => continue,
                    HostEvent::Send {
                        connection,
                        message,
                    } => (vec![connection], message, None, 0.0),
                    HostEvent::Broadcast {
                        connections,
                        message,
                    } => {
                        let start = Instant::now();
                        let frame = (sharing == Sharing::Shared)
                            .then(|| shared.frame(&connections, &message));
                        let encode = start.elapsed().as_secs_f64() * 1000.0;
                        (connections, Message::Binary(message), frame, encode)
                    }
                };
                for connection in connections {
                    if let Some(dump) = dump.as_mut() {
                        let payload = match &message {
                            Message::Text(text) => json!(text),
                            Message::Binary(bytes) => json!(bytes),
                        };
                        writeln!(
                            dump,
                            "{}",
                            json!({"c": connection, "m": measuring, "t": payload})
                        )
                        .unwrap();
                    }
                    let player = &mut players[connection as usize - 1];
                    let mut framed = BytesMut::new();
                    let start = Instant::now();
                    match (&message, &frame) {
                        (Message::Binary(_), Some(frame)) => player.codec.encode_encoded_binary(
                            &frame.payload,
                            frame.compressed,
                            &mut framed,
                        ),
                        (Message::Binary(bytes), None) if Message::binary_type(bytes) == "seat" => {
                            player.codec.encode_plain_binary(bytes, &mut framed)
                        }
                        (message, None) => {
                            let compressed = match message {
                                Message::Text(text) => worth_compressing(false, text.len()),
                                Message::Binary(bytes) => worth_compressing(true, bytes.len()),
                            };
                            if compressed && sharing == Sharing::Shared {
                                shared.diverged(connection);
                            }
                            match message {
                                Message::Text(text) => player.codec.encode_text(text, &mut framed),
                                Message::Binary(bytes) => {
                                    player.codec.encode_binary(bytes, &mut framed)
                                }
                            }
                        }
                        (Message::Text(_), Some(_)) => unreachable!("batches are binary"),
                    }
                    encode += start.elapsed().as_secs_f64() * 1000.0;
                    if measuring {
                        let kind = message_type(&message);
                        *traffic.raw.entry(kind.clone()).or_default() += message.len() as u64;
                        *traffic.wire.entry(kind.clone()).or_default() += framed.len() as u64;
                        *traffic.count.entry(kind).or_default() += 1;
                    }
                    // The client reads exactly what it was sent, through its own inflater.
                    let received = match player.client.decode(&mut framed).expect("readable frame")
                    {
                        Some(Event::Text(text)) => Message::Text(text),
                        Some(Event::Binary(bytes)) => Message::Binary(bytes),
                        other => panic!("unexpected frame {other:?}"),
                    };
                    assert_eq!(received, message, "the client inflates what the host sent");
                    player.receive(&received);
                }
                if measuring {
                    traffic.encode_ms.push(encode);
                }
            }
        };
    for index in 0..players_count {
        let mut join = json!({
            "type": "join",
            "version": PROTOCOL_VERSION,
            "contentVersion": CONTENT_VERSION,
            "name": format!("p{index}"),
            "kind": (["scout", "balanced", "heavy"][index % 3]),
            "team": index % 2,
        });
        if index == 0 {
            join["create"] = json!({
                "mapMode": map, "difficulty": "normal", "humansOnly": false, "roundMinutes": 20
            });
        }
        host.receive(index as u64 + 1, &join.to_string(), now);
        deliver(&mut host, &mut players, &mut traffic, false);
    }
    let mut mismatches: Vec<String> = Vec::new();
    let intervals = WARMUP_INTERVALS + seconds * INTERVALS_PER_SECOND;
    let mut measured_from = now;
    for interval in 0..intervals {
        measuring = interval >= WARMUP_INTERVALS;
        if interval == WARMUP_INTERVALS {
            measured_from = now;
        }
        // The server's room timer: when the next tick falls due, in whole milliseconds.
        now += host
            .until_next_batch_ms(now)
            .map_or(HOST_INTERVAL_MS, |wait| (wait.ceil() as u64).max(1));
        for (index, player) in players.iter_mut().enumerate() {
            let mut out = Vec::new();
            player.update(&mut random, now, &mut out);
            for text in out {
                host.receive(index as u64 + 1, &text, now);
            }
        }
        deliver(&mut host, &mut players, &mut traffic, measuring);
        let start = Instant::now();
        host.advance(now);
        if measuring {
            advance_ms.push(start.elapsed().as_secs_f64() * 1000.0);
        }
        deliver(&mut host, &mut players, &mut traffic, measuring);
        if verify {
            let truth = Scene::capture(host.simulation.as_ref().unwrap());
            for player in &players {
                if let Some(state) = &player.mirror.state
                    && state.to_scene() != truth
                {
                    mismatches.push(format!("{} after tick {}", player.name, player.mirror.tick));
                }
            }
        }
    }
    if verify {
        let frames: Vec<String> = players.iter().flat_map(|p| p.mismatches.clone()).collect();
        println!(
            "{room} seed {seed}: {} mirror mismatches with the host after a batch, {} after a frame: {:?}",
            mismatches.len(),
            frames.len(),
            &frames[..frames.len().min(5)]
        );
    }
    let measured_seconds = (now - measured_from) as f64 / 1000.0;
    let mut frames =
        std::fs::File::create(output.join(format!("{label}-{room}-{seed}-frames.txt")))
            .expect("frames file");
    for player in &players {
        for line in &player.frames {
            writeln!(frames, "{line}").expect("write");
        }
    }
    let mut seats = std::fs::File::create(output.join(format!("{label}-{room}-{seed}-seats.txt")))
        .expect("seats file");
    for player in &players {
        for line in &player.seats {
            writeln!(seats, "{line}").expect("write");
        }
    }
    let decode: Vec<f64> = players.iter().flat_map(|p| p.decode_ms.clone()).collect();
    let per_client = |totals: &BTreeMap<String, u64>| {
        totals
            .iter()
            .map(|(kind, bytes)| {
                (
                    kind.clone(),
                    json!((*bytes as f64 / players_count as f64 / measured_seconds).round()),
                )
            })
            .collect::<serde_json::Map<_, _>>()
    };
    let sum = |totals: &BTreeMap<String, u64>| totals.values().sum::<u64>() as f64;
    let simulation = host.simulation.as_ref().expect("a round");
    let per_client_second = |count: u64| count as f64 / players_count as f64 / measured_seconds;
    let paths: [u64; 3] = std::array::from_fn(|kind| players.iter().map(|p| p.paths[kind]).sum());
    let path_bytes: u64 = players.iter().map(|p| p.path_bytes).sum();
    let report = json!({
        "room": room,
        "map": map,
        "seed": seed,
        "players": players_count,
        "tanks": simulation.tanks.len(),
        "covers": simulation.covers.len(),
        "fragments": simulation.fragments.len(),
        "seconds": measured_seconds,
        "rawBytesPerClientSecond": (sum(&traffic.raw) / players_count as f64 / measured_seconds).round(),
        "wireBytesPerClientSecond": (sum(&traffic.wire) / players_count as f64 / measured_seconds).round(),
        "rawByType": per_client(&traffic.raw),
        "wireByType": per_client(&traffic.wire),
        "messages": traffic.count,
        "advanceMs": summary(&advance_ms),
        "encodeMs": summary(&traffic.encode_ms),
        "encodeMsPerInterval": (traffic.encode_ms.iter().sum::<f64>() / advance_ms.len() as f64 * 10_000.0).round() / 10_000.0,
        "decodeMsPerBatch": summary(&decode),
        "frameHashes": players.iter().map(|p| p.frames.len()).sum::<usize>(),
        "seatHashes": players.iter().map(|p| p.seats.len()).sum::<usize>(),
        "sharedRestarts": shared.restarts,
        "pathsPerClientSecond": {
            "launch": per_client_second(paths[0]),
            "change": per_client_second(paths[1]),
            "end": per_client_second(paths[2]),
        },
        "projectileRawBytesPerClientSecond": per_client_second(path_bytes).round(),
        "projectileRawShare": path_bytes as f64 / traffic.raw.get("snapshot").copied().unwrap_or(1) as f64,
    });
    println!(
        "{room} seed {seed}, {players_count} players: raw {} B/s, wire {} B/s per client ({:.1}% projectile paths raw); advance {} ms, encode {} ms/interval, decode {} ms/batch",
        report["rawBytesPerClientSecond"],
        report["wireBytesPerClientSecond"],
        report["projectileRawShare"].as_f64().unwrap_or(0.0) * 100.0,
        report["advanceMs"]["mean"],
        report["encodeMsPerInterval"],
        report["decodeMsPerBatch"]["mean"]
    );
    report
}

fn main() {
    let label = std::env::args().nth(1).unwrap_or_else(|| "run".into());
    let seconds = std::env::args()
        .nth(2)
        .and_then(|text| text.parse().ok())
        .unwrap_or(60);
    let seeds: Vec<u32> = std::env::args().nth(3).map_or(vec![DEFAULT_SEED], |text| {
        text.split(',')
            .map(|seed| seed.parse().expect("seeds are whole numbers"))
            .collect()
    });
    let output = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../artifacts/performance/snapshot-bandwidth");
    std::fs::create_dir_all(&output).expect("output directory");
    let mut results = serde_json::Map::new();
    for (room, map) in ROOMS {
        let runs: Vec<Value> = seeds
            .iter()
            .map(|seed| run(&label, room, map, *seed, seconds, &output))
            .collect();
        results.insert(room.to_string(), Value::Array(runs));
    }
    let path = output.join(format!("{label}-traffic.json"));
    std::fs::write(
        &path,
        serde_json::to_string_pretty(&Value::Object(results)).unwrap(),
    )
    .expect("write report");
    println!("Wrote {}", path.display());
}
