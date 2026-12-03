//! CPU time and heap allocations of pilots in a room: the real host and `--pilots` pilots
//! wired in memory on one clock (as `tests/integration/support` wires them), with
//! `--latency` milliseconds each way, on `--map` with the room's fill bots. After
//! `--warmup` seconds of play it times `--seconds` more.
//!
//! ```sh
//! cargo run --release -p sloppy-pilot --example pilot_benchmark -- \
//!     --map village --pilots 4 --seconds 60 --seed 7 [--latency 40] [--out out.json]
//! ```
//!
//! A counting global allocator tallies every `alloc` and `realloc` made inside the pilots'
//! calls (frames and socket messages: the client's decode, prediction and timeline, the
//! world model's sync and the brain), and the wall clock times the same calls. The host's
//! work is counted apart. `commands` hashes every text a pilot sends (joins and inputs),
//! so two builds that play the seed the same way print the same number: a change meant to
//! leave the pilots' play alone must keep it. `prediction` counts the pilots' own-hull
//! prediction while measured: snapshots that confirmed it, replays, and the physics ticks
//! stepped in replays and in the present, which unlike the times do not depend on what
//! else the machine runs. Then `sync` replays the scenes the first
//! pilot displayed through a fresh `WorldModel` and times its `sync` alone, the part of a
//! frame the model's refresh costs. Manual evidence, not a CI gate.

use std::alloc::{GlobalAlloc, Layout, System};
use std::collections::{BTreeMap, VecDeque};
use std::hash::{DefaultHasher, Hasher};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Instant;

use sloppy_core::net::client::ClientAction;
use sloppy_core::net::fixed_step_clock::HOST_INTERVAL_MS;
use sloppy_core::net::match_host::{HostEvent, MatchHost, MatchHostOptions};
use sloppy_core::net::player_names::NameRule;
use sloppy_core::net::protocol::{Message, RoomSettings};
use sloppy_core::sim::bot_personalities::BotPersonality;
use sloppy_core::sim::difficulty::Difficulty;
use sloppy_core::sim::map_options::MapId;
use sloppy_core::sim::render_state::RenderState;
use sloppy_pilot::orders::{Mission, Orders};
use sloppy_pilot::pilot::{Pilot, PilotConfig};
use sloppy_pilot::world_model::{Perspective, WorldModel, scene_map};

struct Counting;

static ALLOCATIONS: AtomicU64 = AtomicU64::new(0);
static BYTES: AtomicU64 = AtomicU64::new(0);

unsafe impl GlobalAlloc for Counting {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        ALLOCATIONS.fetch_add(1, Ordering::Relaxed);
        BYTES.fetch_add(layout.size() as u64, Ordering::Relaxed);
        unsafe { System.alloc(layout) }
    }

    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        ALLOCATIONS.fetch_add(1, Ordering::Relaxed);
        BYTES.fetch_add(layout.size() as u64, Ordering::Relaxed);
        unsafe { System.alloc_zeroed(layout) }
    }

    unsafe fn realloc(&self, pointer: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        ALLOCATIONS.fetch_add(1, Ordering::Relaxed);
        BYTES.fetch_add(size as u64, Ordering::Relaxed);
        unsafe { System.realloc(pointer, layout, size) }
    }

    unsafe fn dealloc(&self, pointer: *mut u8, layout: Layout) {
        unsafe { System.dealloc(pointer, layout) }
    }
}

#[global_allocator]
static GLOBAL: Counting = Counting;

/// The bots Worker ticks its pilots at about 30 Hz.
const FRAME_MS: f64 = 1000.0 / 30.0;
const ROOM: &str = "ABCD2345";

#[derive(Clone, Copy, Default)]
struct Cost {
    nanos: u128,
    allocations: u64,
    bytes: u64,
}

impl Cost {
    /// Runs `work`, adding its time and allocations.
    fn time<T>(&mut self, work: impl FnOnce() -> T) -> T {
        let (allocations, bytes) = (
            ALLOCATIONS.load(Ordering::Relaxed),
            BYTES.load(Ordering::Relaxed),
        );
        let start = Instant::now();
        let result = work();
        self.nanos += start.elapsed().as_nanos();
        self.allocations += ALLOCATIONS.load(Ordering::Relaxed) - allocations;
        self.bytes += BYTES.load(Ordering::Relaxed) - bytes;
        result
    }
}

/// Something one side sends, delivered `latency` later.
enum Delivery {
    ToHost { connection: u64, text: String },
    ToPilot { seat: usize, message: Message },
    Close { connection: u64, code: u16 },
}

struct Seat {
    pilot: Pilot,
    socket: Option<(u32, u64)>,
    opening: Vec<(u32, u64)>,
}

struct Room {
    host: MatchHost,
    now: f64,
    latency: f64,
    seats: Vec<Seat>,
    next_connection: u64,
    routes: BTreeMap<u64, (usize, u32)>,
    next_host_tick: f64,
    queue: VecDeque<(f64, Delivery)>,
    /// What the pilots' calls and the host's advances cost while `measuring`.
    pilots: Cost,
    host_cost: Cost,
    frames: u64,
    measuring: bool,
    commands: DefaultHasher,
    sends: u64,
    /// The first pilot's displayed scenes while measuring.
    scenes: Vec<RenderState>,
}

/// The pilots' own-hull prediction counts, summed: physics steps, unlike times, do not
/// depend on what else the machine runs.
#[derive(Clone, Copy, Default)]
struct PredictionCounts {
    confirmed: u64,
    replays: u64,
    replayed_ticks: u64,
    advanced_ticks: u64,
}

impl PredictionCounts {
    fn since(&self, before: &Self) -> Self {
        Self {
            confirmed: self.confirmed.saturating_sub(before.confirmed),
            replays: self.replays.saturating_sub(before.replays),
            replayed_ticks: self.replayed_ticks.saturating_sub(before.replayed_ticks),
            advanced_ticks: self.advanced_ticks.saturating_sub(before.advanced_ticks),
        }
    }
}

impl Room {
    fn prediction(&self) -> PredictionCounts {
        let mut counts = PredictionCounts::default();
        for seat in &self.seats {
            let stats = seat.pilot.prediction_stats();
            counts.confirmed += stats.confirmed;
            counts.replays += stats.replays;
            counts.replayed_ticks += stats.replayed_ticks;
            counts.advanced_ticks += stats.advanced_ticks;
        }
        counts
    }

    fn new(seed: u32, latency: f64) -> Self {
        let mut token = 0;
        Self {
            host: MatchHost::new(MatchHostOptions {
                room_epoch: "pilot-room".into(),
                now_ms: 0,
                token: Box::new(move || {
                    token += 1;
                    format!("credential-{token:020}")
                }),
                seed,
                content_version: None,
                names: NameRule::Typed,
            }),
            now: 0.0,
            latency,
            seats: Vec::new(),
            next_connection: 0,
            routes: BTreeMap::new(),
            next_host_tick: HOST_INTERVAL_MS.ceil(),
            queue: VecDeque::new(),
            pilots: Cost::default(),
            host_cost: Cost::default(),
            frames: 0,
            measuring: false,
            commands: DefaultHasher::new(),
            sends: 0,
            scenes: Vec::new(),
        }
    }

    fn add(&mut self, name: &str, create: Option<RoomSettings>) {
        let mut pilot = Pilot::new(PilotConfig {
            server_url: "ws://127.0.0.1:8787".into(),
            room: ROOM.into(),
            name: name.into(),
            orders: Orders {
                mission: Mission::Skirmish,
                ..Orders::default()
            },
            create,
            saved_seat: None,
            seed: 11 + self.seats.len() as u32,
        });
        pilot.start(self.now);
        self.seats.push(Seat {
            pilot,
            socket: None,
            opening: Vec::new(),
        });
        self.settle();
    }

    fn pilot_call<T>(&mut self, call: impl FnOnce(&mut Self) -> T) -> T {
        if !self.measuring {
            return call(self);
        }
        let mut cost = self.pilots;
        let result = cost.time(|| call(self));
        self.pilots = cost;
        result
    }

    fn run(&mut self, ms: f64) {
        let end = self.now + ms;
        while self.now < end {
            self.now += FRAME_MS;
            let now = self.now;
            self.deliver_due();
            for index in 0..self.seats.len() {
                for (socket, connection) in std::mem::take(&mut self.seats[index].opening) {
                    self.seats[index].socket = Some((socket, connection));
                    self.routes.insert(connection, (index, socket));
                    self.pilot_call(|room| room.seats[index].pilot.socket_opened(socket, now));
                }
                self.pilot_call(|room| room.seats[index].pilot.tick(now));
                if self.measuring {
                    self.frames += 1;
                    if index == 0
                        && let Some(scene) = self.seats[0].pilot.scene()
                    {
                        self.scenes.push(scene.clone());
                    }
                }
            }
            self.settle();
            while self.next_host_tick <= self.now {
                let at = self.next_host_tick as u64;
                if self.measuring {
                    let mut cost = self.host_cost;
                    cost.time(|| self.host.advance(at));
                    self.host_cost = cost;
                } else {
                    self.host.advance(at);
                }
                let wait = self
                    .host
                    .until_next_batch_ms(at)
                    .map_or(HOST_INTERVAL_MS, |wait| wait.max(1.0));
                self.next_host_tick += wait.ceil();
                self.settle();
            }
        }
    }

    fn deliver_due(&mut self) {
        while self.queue.front().is_some_and(|(at, _)| *at <= self.now) {
            let (_, delivery) = self.queue.pop_front().expect("checked above");
            let now = self.now;
            match delivery {
                Delivery::ToHost { connection, text } => {
                    if self.routes.contains_key(&connection) {
                        self.host.receive(connection, &text, now as u64);
                    }
                }
                Delivery::ToPilot { seat, message } => {
                    let Some((socket, _)) = self.seats[seat].socket else {
                        continue;
                    };
                    self.pilot_call(|room| {
                        let pilot = &mut room.seats[seat].pilot;
                        match message {
                            Message::Text(text) => pilot.socket_text(socket, &text, now),
                            Message::Binary(bytes) => pilot.socket_binary(socket, &bytes, now),
                        }
                    });
                }
                Delivery::Close { connection, code } => {
                    if let Some((index, socket)) = self.routes.remove(&connection) {
                        self.seats[index].socket = None;
                        self.host.disconnect(connection, now as u64);
                        self.pilot_call(|room| {
                            room.seats[index].pilot.socket_closed(socket, code, now)
                        });
                    }
                }
            }
        }
    }

    fn settle(&mut self) {
        loop {
            self.deliver_due();
            let mut busy = false;
            for index in 0..self.seats.len() {
                let actions = self.seats[index].pilot.take_actions();
                busy |= !actions.is_empty();
                for action in actions {
                    self.perform(index, action);
                }
            }
            let events = self.host.take_sends();
            busy |= !events.is_empty();
            for event in events {
                self.receive(event);
            }
            if !busy {
                break;
            }
        }
    }

    fn perform(&mut self, index: usize, action: ClientAction) {
        let now = self.now;
        match action {
            ClientAction::OpenSocket { socket, .. } => {
                self.next_connection += 1;
                self.seats[index]
                    .opening
                    .push((socket, self.next_connection));
            }
            ClientAction::Send { socket, text } => {
                self.commands.write(text.as_bytes());
                self.sends += 1;
                if let Some((current, connection)) = self.seats[index].socket
                    && current == socket
                {
                    let at = now + self.latency;
                    self.queue
                        .push_back((at, Delivery::ToHost { connection, text }));
                }
            }
            ClientAction::CloseSocket { socket } => {
                if let Some((current, connection)) = self.seats[index].socket
                    && current == socket
                {
                    self.seats[index].socket = None;
                    self.routes.remove(&connection);
                    self.host.disconnect(connection, now as u64);
                    self.seats[index].pilot.socket_closed(socket, 1005, now);
                }
                self.seats[index].opening.retain(|(id, _)| *id != socket);
            }
            ClientAction::SaveSeat { .. } | ClientAction::ForgetSeat => {}
        }
    }

    fn receive(&mut self, event: HostEvent) {
        let at = self.now + self.latency;
        match event {
            HostEvent::Send {
                connection,
                message,
            } => {
                if let Some(&(seat, _)) = self.routes.get(&connection) {
                    self.queue
                        .push_back((at, Delivery::ToPilot { seat, message }));
                }
            }
            HostEvent::Close {
                connection, code, ..
            } => {
                self.queue
                    .push_back((at, Delivery::Close { connection, code }));
            }
            HostEvent::Broadcast { .. } => unreachable!("take_sends writes broadcasts out"),
            HostEvent::Changed => {}
        }
    }
}

fn argument(name: &str) -> Option<String> {
    let mut arguments = std::env::args();
    while let Some(argument) = arguments.next() {
        if argument == name {
            return arguments.next();
        }
    }
    None
}

fn main() {
    let map = argument("--map")
        .map(|map| MapId::parse(&map).expect("a map id"))
        .unwrap_or(MapId::Village);
    let pilots: usize = argument("--pilots").map_or(4, |value| value.parse().unwrap());
    let seconds: f64 = argument("--seconds").map_or(60.0, |value| value.parse().unwrap());
    let warmup: f64 = argument("--warmup").map_or(10.0, |value| value.parse().unwrap());
    let seed: u32 = argument("--seed").map_or(7, |value| value.parse().unwrap());
    let latency: f64 = argument("--latency").map_or(0.0, |value| value.parse().unwrap());

    let mut room = Room::new(seed, latency);
    let settings = RoomSettings {
        map_mode: map,
        difficulty: Difficulty::Normal,
        humans_only: false,
        round_minutes: 10,
    };
    room.add("pilot-0", Some(settings));
    room.run(1000.0);
    for index in 1..pilots {
        room.add(&format!("pilot-{index}"), None);
    }
    room.run(warmup * 1000.0);
    let tanks = room
        .host
        .simulation
        .as_ref()
        .map_or(0, |simulation| simulation.tanks.len());
    let seated = room
        .seats
        .iter()
        .filter(|seat| {
            seat.pilot
                .scene()
                .and_then(|scene| scene.viewer())
                .is_some()
        })
        .count();
    let before = room.prediction();
    room.measuring = true;
    room.run(seconds * 1000.0);
    room.measuring = false;
    let prediction = room.prediction().since(&before);

    // The model's refresh alone, over the first pilot's displayed scenes.
    let mut sync = Cost::default();
    let mut model: Option<WorldModel> = None;
    let mut syncs = 0u64;
    for scene in &room.scenes {
        let Some(me) = scene.viewer() else {
            continue;
        };
        let map = scene_map(scene, Some(map));
        if model.as_ref().is_none_or(|model| model.map() != map) {
            model = Some(WorldModel::new(
                map,
                Difficulty::Normal,
                BotPersonality::Guard,
                1.0,
            ));
        }
        let model = model.as_mut().expect("built above");
        let perspective = Perspective {
            own: me.id,
            leader: None,
        };
        sync.time(|| model.sync(scene, perspective));
        syncs += 1;
    }
    let mut build = Cost::default();
    build.time(|| WorldModel::new(map, Difficulty::Normal, BotPersonality::Guard, 1.0));

    let pilot_seconds = seconds * pilots as f64;
    let report = serde_json::json!({
        "map": map.as_str(),
        "seed": seed,
        "pilots": pilots,
        "seated": seated,
        "tanks": tanks,
        "latencyMs": latency,
        "seconds": seconds,
        "frames": room.frames,
        "pilotMsPerPilotSecond": room.pilots.nanos as f64 / 1e6 / pilot_seconds,
        "pilotAllocationsPerFrame": room.pilots.allocations as f64 / room.frames as f64,
        "pilotBytesPerFrame": room.pilots.bytes as f64 / room.frames as f64,
        "pilotAllocations": room.pilots.allocations,
        "pilotBytes": room.pilots.bytes,
        "hostMsPerSecond": room.host_cost.nanos as f64 / 1e6 / seconds,
        "commands": format!("{:016x}", room.commands.finish()),
        "prediction": {
            "confirmed": prediction.confirmed,
            "replays": prediction.replays,
            "replayedTicks": prediction.replayed_ticks,
            "advancedTicks": prediction.advanced_ticks,
            "stepsPerFrame": (prediction.replayed_ticks + prediction.advanced_ticks) as f64
                / room.frames.max(1) as f64,
        },
        "sends": room.sends,
        "sync": {
            "calls": syncs,
            "usPerCall": sync.nanos as f64 / 1e3 / syncs.max(1) as f64,
            "allocations": sync.allocations,
            "bytes": sync.bytes,
        },
        "build": {
            "ms": build.nanos as f64 / 1e6,
            "allocations": build.allocations,
            "bytes": build.bytes,
        },
    });
    let text = serde_json::to_string_pretty(&report).expect("a report serializes");
    match argument("--out") {
        Some(path) => std::fs::write(path, &text).expect("the report is written"),
        None => println!("{text}"),
    }
}
