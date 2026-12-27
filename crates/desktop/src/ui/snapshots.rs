//! Pictures of every screen for looking at them without playing to them: each scenario
//! fabricates a HUD state, lays the screens out with egui and draws them with egui-wgpu
//! into a PNG over a flat arena-coloured backdrop. It needs a GPU, so it is ignored by
//! default: `SLOPPY_UI_SNAPSHOTS=<dir> cargo test -p sloppy-desktop --release
//! snapshots -- --ignored`.

use std::borrow::Cow;

use egui_wgpu::ScreenDescriptor;
use serde_json::json;
use sloppy_core::net::protocol::RoomPhase;
use sloppy_core::net::room_list::HostedRoom;
use sloppy_core::sim::difficulty::Difficulty;
use sloppy_core::sim::map_options::MapId;
use sloppy_core::sim::round_recap::{Feat, Metric, RecapStats};
use sloppy_core::sim::{
    AmmoInventory, DamageCause, GameMode, MatchPhase, Team, VehicleKind, Weapon,
};
use sloppy_render::presentation::hud::health_bar_state;
use sloppy_render::wgpu;
use sloppy_web::Shell;
use sloppy_web::battle_report::{battle_report, pause_report};
use sloppy_web::feedback::cause_icon;
use sloppy_web::hud::{
    EffectTimers, Hud, HudHuman, HudScore, HullTone, Loading, ScorePill, Scoreboard, hud_ammo,
    hull_ramp, rank_title,
};
use sloppy_web::nerd_rows::{
    GameStats, NetworkRates, NetworkSampler, RoomStats, game_sections, room_sections,
};
use sloppy_web::recap::RoundRecap;

use super::{DeathReport, KillFeedEntry, PauseTab, Toast, ToastTone, UiState, View};
use crate::preferences::Preferences;

/// The window's size in points, and its pixels per point.
const SIZE: [f32; 2] = [1280.0, 800.0];
const SCALE: f32 = 2.0;

fn metrics(values: &[(Metric, f64)]) -> RecapStats {
    let mut stats = RecapStats::default();
    for &(metric, value) in values {
        stats.set(metric, value);
    }
    stats
}

fn hud(phase: MatchPhase, solo: bool, alive: bool, ratio: f64) -> Hud<'static> {
    const NAMES: [&str; 12] = [
        "YOU", "Rusty", "Dozer", "Spud", "Gravel", "Boomer", "Mortar", "Tusk", "Crank", "Biscuit",
        "Hatch", "Dent",
    ];
    const KILLS: [u32; 12] = [7, 9, 3, 2, 1, 0, 8, 4, 4, 2, 1, 0];
    const DEATHS: [u32; 12] = [3, 2, 4, 5, 2, 6, 3, 3, 4, 5, 2, 7];
    const KINDS: [VehicleKind; 3] = [
        VehicleKind::Balanced,
        VehicleKind::Heavy,
        VehicleKind::Scout,
    ];
    let rows = (0..12)
        .map(|index| HudScore {
            id: index as u32 + 1,
            name: Cow::Borrowed(NAMES[index]),
            kills: KILLS[index],
            deaths: DEATHS[index],
            bot: false,
            team: Team::from_index(usize::from(index >= 6)),
            kind: KINDS[index % 3],
        })
        .collect();
    let results = phase == MatchPhase::Results;
    let carried = AmmoInventory {
        spread: 6.0,
        rocket: 3.0,
        ..AmmoInventory::default()
    };
    let ammo = hud_ammo(VehicleKind::Balanced, &carried, Weapon::Rocket);
    let mut hud = Hud {
        elapsed: 312.0,
        game_mode: if solo { GameMode::Solo } else { GameMode::Team },
        map_name: "Pine Village",
        active_enemies: 6,
        human: HudHuman {
            id: 1,
            kind: VehicleKind::Balanced,
            vehicle_name: "BRUISER",
            alive,
            hp: 100.0 * ratio,
            max_hp: 100.0,
            health_ratio: ratio,
            rank: 2,
            rank_name: "Veteran",
            ammo,
            mine_cooldown: 4.2,
            shield: 9.0,
            shield_points: 24.0,
            rapid: 6.0,
            respawn: 2.4,
            kills: 7,
            deaths: 3,
            self_repair: true,
            ..HudHuman::default()
        },
        scoreboard: Scoreboard::Kept(rows),
        ..Hud::default()
    };
    hud.match_state.phase = phase;
    hud.match_state.time = 187.4;
    hud.match_state.scores = if solo { [0, 0] } else { [42, 37] };
    hud.match_state.ended_early = Some(results && !solo);
    hud.match_state.winner = (!solo).then_some(Team::Blue);
    hud.match_state.round = 1;
    // What the engine reads from the values above.
    let human = &mut hud.human;
    human.hull_tone = HullTone::of(health_bar_state(human.hp, human.max_hp).tone);
    human.hull_ramp = hull_ramp(ratio);
    human.rank_title = rank_title(human.rank);
    human.effects = EffectTimers::default().effects(human);
    hud.score_pill = ScorePill::local(
        &hud.match_state,
        hud.game_mode,
        hud.endless_match,
        hud.elapsed,
        hud.score_limit,
    );
    if results {
        let mut recap = RoundRecap {
            stats: metrics(&[
                (Metric::Kills, 7.0),
                (Metric::Damage, 1840.0),
                (Metric::BestLife, 4.0),
                (Metric::Rank, 2.0),
                (Metric::LongestLife, 154.0),
                (Metric::Multikill, 3.0),
                (Metric::ClutchKills, 1.0),
                (Metric::MineKills, 1.0),
                (Metric::Pickups, 5.0),
            ]),
            best: metrics(&[
                (Metric::Kills, 11.0),
                (Metric::Damage, 1500.0),
                (Metric::BestLife, 5.0),
                (Metric::LongestLife, 200.0),
            ]),
            improved: vec![Metric::Damage],
            persisted: true,
            feats: vec![Feat {
                title: "Last stand".into(),
                detail: "A kill at 12% hull".into(),
            }],
            shots: 31,
            direct_hits: 19,
            rank_names: vec!["Rookie", "Gunner", "Veteran", "Ace"],
            ..RoundRecap::default()
        };
        recap.report = battle_report(&hud, &recap, Shell::Desktop);
        hud.recap = Some(recap.into());
    }
    hud
}

fn feedback(state: &mut UiState) {
    // The viewer's kill, another tank's, and a drum's that nobody owns.
    let line = |killer: &str, victim: &str, teams: [Option<Team>; 2], cause, age| KillFeedEntry {
        killer: killer.into(),
        victim: victim.into(),
        killer_team: teams[0],
        victim_team: teams[1],
        killer_bot: false,
        victim_bot: false,
        cause: Some(cause),
        own_kill: killer == "YOU",
        own_death: false,
        age,
    };
    let (blue, red) = (Some(Team::Blue), Some(Team::Red));
    state.kill_feed = vec![
        line("YOU", "Tusk", [blue, red], DamageCause::Rocket, 0.8),
        line("Crank", "Dozer", [red, blue], DamageCause::Standard, 2.0),
        line("YARD", "Biscuit", [None, red], DamageCause::Drum, 3.0),
    ];
    state.toast = Some(Toast {
        text: "+3 ROCKETS".into(),
        tone: ToastTone::Pickup,
        age: 0.5,
        duration: 1.5,
    });
    state.ammo_notice = Some(("Out of spread shells: back to Standard".into(), 0.5));
    state.damage_ring = Some((0.9, 0.3));
    state.viewer = Some((0.0, -0.1));
    // The shield and rapid fire have run a while: their rings have drained.
    if let Some(hud) = &mut state.hud {
        let hud = std::rc::Rc::make_mut(hud);
        let mut timers = EffectTimers {
            longest: [0.0, 15.0, 10.0, 0.0, 0.0],
        };
        hud.human.effects = timers.effects(&hud.human);
    }
    state.mine_total = 8.0;
    state.hull_ghost = 0.62;
}

/// Stats for nerds' readings in `stats_json`'s shape, single player's and a room's, which
/// both shells' panels write their rows from.
fn nerd_readings() -> (GameStats, RoomStats) {
    let stats = json!({
        "fps": 60, "frameMs": 16.7, "simMs": 0.82, "renderMs": 2.31, "graphicsApi": "WebGPU",
        "quality": {"setting": "auto", "tier": "high", "scale": 1.0, "scene": [2560, 1600], "gpuMs": 4.2, "renderRatio": 2.0, "changes": 0},
        "drawCalls": 412, "shadowDrawCalls": 96, "reflectionDrawCalls": 0, "triangles": 812345,
        "shadowTriangles": 210000, "reflectionTriangles": 0, "mainTriangles": 602345,
        "pipelines": 58, "latePipelines": 0, "meshes": 340, "textures": 61,
        "gpuBytes": 187654321.0, "meshSlackBytes": 3456789.0, "bodies": 412, "fixedBodies": 300,
        "dynamicBodies": 112, "sleepingBodies": 70, "colliders": 640, "tanksAlive": 11, "tanks": 12,
        "mines": 3, "pickupsReady": 4, "pickups": 6, "shots": 9, "particles": 230,
        "fragments": 12, "maxFragments": 80, "elapsed": 187.4, "pixelRatio": 2,
    });
    let summary = |count: u32, mean: f64, p95: f64, max: f64| serde_json::json!({"count": count, "mean": mean, "p50": mean, "p95": p95, "max": max});
    let mut room_stats = stats.clone();
    room_stats["scene"] = serde_json::json!({
        "tanks": 8, "alive": 7, "mines": 2, "pickups": 6, "pickupsReady": 5, "shots": 4,
        "fragments": 9, "elapsed": 412.6,
    });
    room_stats["network"] = serde_json::json!({
        "rttMs": 38.4, "receivedUpdates": 12408, "snapshotAgeMs": 21.0, "bufferMs": 62.0,
        "marginMs": 18.0, "underrun": 0.004, "serverTick": 24756, "inputSeq": 24790,
        "inputAck": 24781, "connected": true, "lateBatches": 3, "longestBatchGapMs": 71.0,
        "predictionLeadMs": 54.0, "correctionMPerS": 0.031, "correctionP95M": 0.042,
        "inputStarts": 211, "lateInputStarts": 2, "receiveMs": 2480.0, "corrections": 96,
        "confirmedSnapshots": 12390, "phantomStrikes": 0,
        "correctionCauses": {
            "blast": {"count": 12, "mPerS": 0.012}, "tank": {"count": 30, "mPerS": 0.009},
            "cover": {"count": 4, "mPerS": 0.003}, "debris": {"count": 9, "mPerS": 0.004},
            "crate": {"count": 1, "mPerS": 0.001}, "lateInput": {"count": 2, "mPerS": 0.001},
            "other": {"count": 38, "mPerS": 0.001},
        },
    });
    room_stats["feel"] = serde_json::json!({
        "viewDelayMs": summary(240, 91.0, 104.0, 130.0),
        "fireToFlashMs": summary(46, 17.0, 25.0, 33.0),
        "fireToReportMs": summary(46, 58.0, 70.0, 88.0),
        "unansweredPresses": 0,
        "hitOffsetM": summary(21, 0.08, 0.19, 0.31),
        "incomingOffsetM": summary(14, 0.11, 0.24, 0.4),
        "incomingBehindM": summary(14, 0.35, 0.62, 0.9),
        "unseenIncoming": 1,
        "ownShots": {"predicted": 46, "confirmed": 45, "unconfirmedShells": 1, "unpredicted": 0,
            "phantomStrikes": 0, "errorM": summary(45, 0.03, 0.07, 0.12)},
    });
    (
        serde_json::from_value(stats).expect("single player's readings"),
        serde_json::from_value(room_stats).expect("a room's readings"),
    )
}

/// A room's update rates from two readings a second apart.
fn room_rates(latest: &RoomStats) -> NetworkRates {
    let mut earlier = latest.network.clone();
    earlier.received_updates = 12_378;
    earlier.receive_ms = 2_478.0;
    let mut sampler = NetworkSampler::default();
    sampler.sample(0.0, &earlier);
    sampler.sample(1_000.0, &latest.network)
}

pub(super) struct Scenario {
    pub(super) name: &'static str,
    pub(super) in_round: bool,
    pub(super) phase: MatchPhase,
    pub(super) state: UiState,
}

/// A screen in `phase` with [`hud`]'s HUD for it, in a round unless Battle Setup shows.
fn screen(name: &'static str, phase: MatchPhase, solo: bool, alive: bool, ratio: f64) -> Scenario {
    Scenario {
        name,
        in_round: phase != MatchPhase::Ready,
        phase,
        state: UiState {
            hud: Some(std::rc::Rc::new(hud(phase, solo, alive, ratio))),
            ..UiState::default()
        },
    }
}

pub(super) fn scenarios() -> Vec<Scenario> {
    let mut list = Vec::new();
    let loading = Loading::Shaders {
        loaded: 31,
        total: 40,
    };
    let mut setup = screen("battle-setup", MatchPhase::Ready, false, true, 1.0);
    setup.state.status = loading.to_string();
    setup.state.progress = loading.progress();
    list.push(setup);
    let mut setup_ready = screen("battle-setup-ready", MatchPhase::Ready, false, true, 1.0);
    setup_ready.state.ready = true;
    list.push(setup_ready);
    let room = |code: &str, map: MapId, players: u32, reserved: u32, phase: RoomPhase| HostedRoom {
        room: code.into(),
        content_version: sloppy_core::net::protocol::CONTENT_VERSION.into(),
        map_mode: map,
        difficulty: Difficulty::Normal,
        humans_only: players > 3,
        round_minutes: 20,
        players,
        reserved,
        phase,
        round_id: 1,
        time: 754.0,
        scores: vec![14, 9],
        server: "wss://example.test".into(),
    };
    for (name, rooms) in [
        ("multiplayer-empty", Vec::new()),
        (
            "multiplayer-rooms",
            vec![
                room("KQ7M2XHP", MapId::Harbor, 8, 8, RoomPhase::Playing),
                room("TR4WNB9C", MapId::Village, 3, 3, RoomPhase::Playing),
                room("ZP2HDA7L", MapId::Quarry, 1, 1, RoomPhase::Lobby),
            ],
        ),
    ] {
        let mut multiplayer = screen(name, MatchPhase::Ready, false, true, 1.0);
        multiplayer.state.ready = true;
        multiplayer.state.rooms = super::rooms::answered(rooms);
        list.push(multiplayer);
    }
    let mut playing = screen("hud", MatchPhase::Playing, false, true, 0.48);
    feedback(&mut playing.state);
    list.push(playing);
    let mut critical = screen(
        "hud-solo-first-person-critical",
        MatchPhase::Playing,
        true,
        true,
        0.18,
    );
    let state = &mut critical.state;
    feedback(state);
    state.cockpit = true;
    state.hull_angle = 0.6;
    state.hit_flash = Some(0.1);
    state.toast = None;
    list.push(critical);
    let mut respawn = screen("respawn", MatchPhase::Playing, false, false, 0.0);
    let dead = &mut respawn.state;
    feedback(dead);
    dead.respawn_total = 4.0;
    dead.toast = None;
    dead.death = Some(DeathReport {
        killer: Some("Crank".into()),
        own_goal: false,
        weapon: Some("Rocket blast"),
        icon: "rocket",
        killer_vehicle: Some("BIG RIG"),
        killer_team: Some(Team::Red),
        killer_tally: Some("Their 3rd kill".into()),
        sentence: "Crank destroyed you with a rocket blast.".into(),
    });
    list.push(respawn);
    list.push(screen("pause", MatchPhase::Paused, false, true, 0.7));
    let mut controls = screen("pause-controls", MatchPhase::Paused, false, true, 0.7);
    controls.state.pause_tab = PauseTab::Controls;
    list.push(controls);
    let mut settings = screen("settings", MatchPhase::Paused, false, true, 0.7);
    settings.state.settings_draft = Some(Preferences::default());
    list.push(settings);
    let team_results = screen("results-team", MatchPhase::Results, false, true, 0.7);
    let solo_results = screen("results-solo", MatchPhase::Results, true, false, 0.0);
    list.extend([team_results, solo_results]);
    let (game_stats, room_stats) = nerd_readings();
    let rates = room_rates(&room_stats);
    for (name, sections) in [
        ("hud-nerd-stats", game_sections(&game_stats, Shell::Desktop)),
        (
            "room-nerd-stats",
            room_sections(&room_stats, rates, Shell::Desktop),
        ),
    ] {
        let mut nerd = screen(name, MatchPhase::Playing, false, true, 0.9);
        nerd.state.show_nerd_stats = true;
        nerd.state.stats = Some(sections);
        nerd.state.hull_ghost = 0.9;
        list.push(nerd);
    }
    for name in [
        "room-lobby",
        "room-lobby-guest",
        "room-lobby-rules",
        "room-lobby-choice",
        "room-pause",
        "room-results",
        "room-joining",
        "room-reconnecting",
        "room-connection-ended",
        "room-respawn",
        "room-controls",
        "room-settings",
    ] {
        let menu = super::room_menu::snapshot_menu(name);
        let phase = super::room_menu::hud_phase(&menu);
        let dead = name == "room-respawn";
        let mut room = screen(name, phase, false, !dead, if dead { 0.0 } else { 0.7 });
        room.in_round = menu.in_battle();
        if dead {
            // A room tags its bots in the feed: the pilot Crank and the fill bots.
            feedback(&mut room.state);
            for entry in &mut room.state.kill_feed {
                entry.killer_bot = entry.killer == "Crank";
                entry.victim_bot = entry.victim != "Tusk";
            }
        }
        room.state.settings_draft = (name == "room-settings").then(Preferences::default);
        list.push(room);
    }
    // A room's score pill has no goal line under its clock.
    for scenario in &mut list {
        if scenario.name.starts_with("room-")
            && let Some(hud) = &mut scenario.state.hud
        {
            let hud = std::rc::Rc::make_mut(hud);
            hud.score_pill = ScorePill::room(&hud.match_state);
        }
    }
    list
}

/// The texts `scenario` shows with the pointer resting on the one that reads `label`.
fn hovering(scenario: &mut Scenario, label: &str) -> Vec<String> {
    fn texts(shape: &egui::Shape, found: &mut Vec<(String, egui::Rect)>) {
        match shape {
            egui::Shape::Text(text) => {
                let rect = text.visual_bounding_rect();
                found.push((text.galley.job.text.to_string(), rect));
            }
            egui::Shape::Vec(shapes) => shapes.iter().for_each(|shape| texts(shape, found)),
            _ => {}
        }
    }
    let context = egui::Context::default();
    super::theme::install(&context);
    let prefs = Preferences::default();
    let view = View {
        in_round: scenario.in_round,
        phase: scenario.phase,
        prefs: &prefs,
        build: "test",
        debug: false,
        room: false,
    };
    let mut found: Vec<(String, egui::Rect)> = Vec::new();
    // Areas size themselves first; then the pointer comes to rest and the tip's delay runs.
    for frame in 0..60 {
        let pointer = (frame == 10).then(|| {
            let (_, rect) = found
                .iter()
                .find(|(text, _)| text == label)
                .unwrap_or_else(|| panic!("no {label} in {found:?}"));
            egui::Event::PointerMoved(rect.center())
        });
        let input = egui::RawInput {
            screen_rect: Some(egui::Rect::from_min_size(egui::Pos2::ZERO, SIZE.into())),
            time: Some(10.0 + f64::from(frame) / 30.0),
            events: pointer.into_iter().collect(),
            ..Default::default()
        };
        let mut output = context.run_pass(input, |context| {
            super::draw(context, &mut scenario.state, &view);
        });
        output.textures_delta.clear();
        found.clear();
        for shape in &output.shapes {
            texts(&shape.shape, &mut found);
        }
    }
    found.into_iter().map(|(text, _)| text).collect()
}

#[test]
fn hovering_explains_the_ammo_and_the_report_metrics() {
    let (playing, results) = (MatchPhase::Playing, MatchPhase::Results);
    for (phase, label, tip) in [
        (
            playing,
            "ROCKET",
            "3: Breaching rockets · 3 remaining\nAccelerates in flight · explosive blast · can hurt you",
        ),
        (results, "KILLS", "Enemy tanks destroyed"),
        (
            results,
            "ACCURACY",
            "Direct hits / projectiles fired, splash excluded",
        ),
        (results, "CLUTCH KILLS", "Kills at 25% hull or less"),
    ] {
        let mut scenario = screen("hovering", phase, false, true, 0.9);
        let shown = hovering(&mut scenario, label);
        assert!(shown.iter().any(|text| text == tip), "{label}: {shown:?}");
    }
}

#[test]
#[ignore = "needs a GPU; writes PNGs to SLOPPY_UI_SNAPSHOTS"]
fn snapshots() {
    let Ok(directory) = std::env::var("SLOPPY_UI_SNAPSHOTS") else {
        return;
    };
    std::fs::create_dir_all(&directory).expect("the snapshot folder");
    let size = std::env::var("SLOPPY_UI_SIZE")
        .ok()
        .and_then(|value| {
            let (width, height) = value.split_once('x')?;
            Some([width.parse::<f32>().ok()?, height.parse::<f32>().ok()?])
        })
        .unwrap_or(SIZE);
    assert!(
        size.iter()
            .all(|value| value.is_finite() && (320.0..=4096.0).contains(value))
    );
    // `SLOPPY_UI_PHONE=1`: the phone edition's screens, its touch controls showing.
    let phone = std::env::var_os("SLOPPY_UI_PHONE").is_some();
    if phone {
        crate::touch::detect(true);
    }
    let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle());
    let adapter =
        pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions::default()))
            .expect("a GPU adapter");
    let (device, queue) =
        pollster::block_on(adapter.request_device(&wgpu::DeviceDescriptor::default()))
            .expect("a GPU device");
    let format = wgpu::TextureFormat::Rgba8UnormSrgb;
    let width = (size[0] * SCALE) as u32;
    let height = (size[1] * SCALE) as u32;
    let prefs = Preferences {
        debug: false,
        player_name: "Swift Falcon".into(),
        ..Preferences::default()
    };
    let (game_stats, room_stats) = nerd_readings();
    for mut scenario in scenarios() {
        // The page's capture fills its own panel with the page's rows for the same
        // readings and rates.
        let stats = match scenario.name {
            "hud-nerd-stats" => Some(game_sections(&game_stats, Shell::Page)),
            "room-nerd-stats" => Some(room_sections(
                &room_stats,
                room_rates(&room_stats),
                Shell::Page,
            )),
            _ => None,
        };
        let is_room = scenario.name.starts_with("room-");
        let mut room_menu = is_room.then(|| super::room_menu::snapshot_menu(scenario.name));
        let alive = scenario
            .state
            .hud
            .as_ref()
            .is_some_and(|hud| hud.human.alive);
        // A wreck keeps only the zoom pair.
        if phone && scenario.phase == MatchPhase::Playing {
            scenario.state.touch = Some(super::touch::TouchView {
                input: Default::default(),
                first_person: scenario.state.cockpit,
                learned: false,
                acting: alive,
            });
        }
        let state = &scenario.state;
        let fixture = json!({
            "name": scenario.name,
            "room": room_menu.as_ref().map(super::room_menu::RoomMenu::snapshot_fixture),
            "rooms": state.rooms.snapshot_rooms(),
            "playerName": state.rooms.snapshot_player_name(),
            "size": size,
            "scale": SCALE,
            "hud": state.hud.as_deref(),
            "pause": state.hud.as_deref().map(pause_report),
            "stats": stats,
            "ready": state.ready,
            "status": state.status,
            "cockpit": state.cockpit,
            "hullAngle": state.hull_angle,
            "hullGhost": state.hull_ghost,
            "respawnTotal": state.respawn_total,
            "mineTotal": state.mine_total,
            "ammoNotice": state.ammo_notice,
            "hitFlash": state.hit_flash,
            "damageRing": state.damage_ring,
            "viewer": state.viewer,
            "death": state.death,
            "toast": state.toast.as_ref().map(|toast| json!({
                "text": toast.text, "tone": toast.tone, "age": toast.age, "duration": toast.duration,
            })),
            "feed": state.kill_feed.iter().map(|entry| json!({
                "killer": entry.killer, "victim": entry.victim, "killerTeam": entry.killer_team,
                "victimTeam": entry.victim_team, "cause": entry.cause,
                "icon": cause_icon(entry.cause), "ownKill": entry.own_kill,
                "ownDeath": entry.own_death, "age": entry.age,
            })).collect::<Vec<_>>(),
        });
        std::fs::write(
            std::path::Path::new(&directory).join(format!("{}.json", scenario.name)),
            serde_json::to_vec_pretty(&fixture).expect("a fixture"),
        )
        .expect("the fixture saved");
        let context = egui::Context::default();
        super::theme::install(&context);
        let mut painter = egui_wgpu::Renderer::new(&device, format, Default::default());
        let view = View {
            in_round: scenario.in_round,
            phase: scenario.phase,
            prefs: &prefs,
            build: "v0.1.0 · dev",
            // Stats for nerds show only with the debug tools on.
            debug: scenario.name.ends_with("nerd-stats"),
            room: is_room,
        };
        // A few passes: new areas size themselves on their first frame.
        let mut output = None;
        for frame in 0..30 {
            let input = egui::RawInput {
                screen_rect: Some(egui::Rect::from_min_size(
                    egui::Pos2::ZERO,
                    egui::vec2(size[0], size[1]),
                )),
                time: Some(10.0 + f64::from(frame) / 30.0),
                ..Default::default()
            };
            context.set_pixels_per_point(SCALE);
            // As the app's frame loop runs its passes (`overlay.rs`), so each scenario
            // fills the meshes the one before drew.
            output = Some(super::paint::run_pass(&context, input, |context| {
                if let Some(menu) = &mut room_menu {
                    super::room_menu::draw(context, menu, &mut scenario.state, &view, 0.0);
                } else {
                    super::draw(context, &mut scenario.state, &view);
                }
            }));
            if let Some(output) = &mut output {
                for (id, deltas) in &output.textures_delta.set {
                    for delta in deltas {
                        painter.update_texture(&device, &queue, *id, delta);
                    }
                }
                output.textures_delta.clear();
            }
        }
        let output = output.expect("a pass ran");
        let primitives = context.tessellate(output.shapes, SCALE);
        let target = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("snapshot"),
            size: wgpu::Extent3d {
                width,
                height,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
        });
        let texture_view = target.create_view(&Default::default());
        let screen = ScreenDescriptor {
            size_in_pixels: [width, height],
            pixels_per_point: SCALE,
        };
        let mut encoder = device.create_command_encoder(&Default::default());
        let mut buffers =
            painter.update_buffers(&device, &queue, &mut encoder, &primitives, &screen);
        {
            // The arena's stand-in: a muted field colour.
            let arena = if scenario.in_round {
                wgpu::Color {
                    r: 0.16,
                    g: 0.22,
                    b: 0.13,
                    a: 1.0,
                }
            } else {
                wgpu::Color {
                    r: 0.004,
                    g: 0.008,
                    b: 0.02,
                    a: 1.0,
                }
            };
            let pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("snapshot"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: &texture_view,
                    depth_slice: None,
                    resolve_target: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(arena),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                ..Default::default()
            });
            painter.render(&mut pass.forget_lifetime(), &primitives, &screen);
        }
        let row = (width * 4).next_multiple_of(256);
        let readback = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("snapshot readback"),
            size: u64::from(row * height),
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });
        encoder.copy_texture_to_buffer(
            target.as_image_copy(),
            wgpu::TexelCopyBufferInfo {
                buffer: &readback,
                layout: wgpu::TexelCopyBufferLayout {
                    offset: 0,
                    bytes_per_row: Some(row),
                    rows_per_image: Some(height),
                },
            },
            wgpu::Extent3d {
                width,
                height,
                depth_or_array_layers: 1,
            },
        );
        buffers.push(encoder.finish());
        queue.submit(buffers);
        readback.slice(..).map_async(wgpu::MapMode::Read, |_| {});
        device
            .poll(wgpu::PollType::Wait {
                submission_index: None,
                timeout: None,
            })
            .expect("the GPU finished");
        let mapped = readback
            .slice(..)
            .get_mapped_range()
            .expect("the readback mapped");
        let mut pixels = Vec::with_capacity((width * height * 4) as usize);
        for y in 0..height {
            let start = (y * row) as usize;
            pixels.extend_from_slice(&mapped[start..start + (width * 4) as usize]);
        }
        let path = std::path::Path::new(&directory).join(format!("{}.png", scenario.name));
        image::RgbaImage::from_raw(width, height, pixels)
            .expect("a whole image")
            .save(&path)
            .expect("the PNG saved");
    }
}
