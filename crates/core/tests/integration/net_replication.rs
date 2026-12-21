//! Baselines, field deltas and the client mirror (`tests/replication.test.ts`), and the
//! host's scene capture against an independent schema reference
//! (`tests/scene-capture.test.ts`).

use crate::net_support;

use std::collections::{BTreeMap, BTreeSet};

use net_support::{apply_batch, apply_one, assert_same, baseline, batch, same, snapshot_batch};
use serde_json::{Map, Value, json};
use sloppy_core::net::multiplayer_simulation::{MultiplayerOptions, create_multiplayer_simulation};
use sloppy_core::net::player_controls::Ack;
use sloppy_core::net::prediction::{BodyKind, HullState, MovingBody};
use sloppy_core::net::replication::{
    BinaryMessage, PATHS_SECTION, REMOVED_SECTION, SeatReference, SeatState, StateMirror,
    StateStream, TimedEvent, UPDATES_SECTION, read_binary_message, write_seat,
};
use sloppy_core::net::scene_codec::{
    COVER_POSITION_SCALE, ENTITY_FIELDS, ENTITY_TYPES, FRAGMENT_POSITION_SCALE, MINE_FIELDS, MINES,
    MirrorScene, Scene, TANK_AIM_STEPS, TANK_DRIVE_SCALE, TANK_HEADING_STEPS, TANK_POSITION_SCALE,
    TANK_VELOCITY_SCALE, TANKS, TIMER_SCALE, mine, tank,
};
use sloppy_core::net::shot_paths::{PathEntry, ShotLaunch, ShotPath};
use sloppy_core::net::wire::{
    BitWriter, FRAG_QUAT_S3_SCALE, QUAT_S3_SCALE, WireRecord, pack_angle, pack_quat_s3_scaled,
    put_varint, unpack_angle, unpack_quat_s3_scaled, write_value_bits,
};
use sloppy_core::net::wire_view::WireView;
use sloppy_core::sim::Simulation;
use sloppy_core::sim::debris_cleanup::{
    DEBRIS_CLEANUP_SECONDS, WRECK_FIRE_DIE_DOWN_SECONDS, replicated_life,
};
use sloppy_core::sim::map_options::MapId;
use sloppy_core::sim::math::{Point3, Quat4};
use sloppy_core::sim::structure::PartSet;
use sloppy_core::sim::types::{
    AmmoInventory, CoverKind, FragmentShape, PlayerAssignment, Team, VehicleCommand, VehicleKind,
    Weapon,
};
use sloppy_core::sim::types::{SimEvent, SimEventType};

fn one_player() -> Vec<PlayerAssignment> {
    vec![PlayerAssignment {
        player_id: "one".into(),
        name: "One".into(),
        team: Team::Blue,
        slot: 0,
        kind: VehicleKind::Balanced,
    }]
}

fn room(map: MapId, players: &[PlayerAssignment]) -> Simulation {
    create_multiplayer_simulation(
        4242.0,
        players,
        MultiplayerOptions {
            map_mode: Some(map),
            ..MultiplayerOptions::default()
        },
    )
    .unwrap()
}

fn human(sim: &Simulation) -> u32 {
    sim.tanks[sim.human_index().unwrap()].id
}

fn step(sim: &mut Simulation, command: VehicleCommand) {
    let mut commands = BTreeMap::new();
    commands.insert(human(sim), command);
    sim.step_with(&commands);
    sim.events.clear();
}

fn read_scene(scene: &Scene) -> MirrorScene {
    MirrorScene::from_scene(scene.clone()).unwrap()
}

/// A baseline message of the stream's scene, starting the stream with `scene`.
fn full(stream: &mut StateStream, scene: &Scene, tick: u64) -> Vec<u8> {
    stream.full(tick, 0, [], || scene.clone())
}

/// The next frame as a one-frame batch message.
fn frame(stream: &mut StateStream, scene: &mut Scene, tick: u64) -> Vec<u8> {
    let body = stream.snapshot(scene, tick, &[], &[]);
    batch(1, stream.seq, &[(tick, body)])
}

/// A client's JSON view, started from a baseline message.
fn view_from(full: &[u8]) -> WireView {
    let mut view = WireView::default();
    view.binary(full).unwrap();
    view
}

/// A batch's single frame as the former JSON.
fn frame_json(view: &mut WireView, message: &[u8]) -> Value {
    view.binary(message).unwrap()["snapshots"][0].clone()
}

#[test]
fn fill_bots_keep_public_effects_without_driver_updates_but_seats_keep_their_hud() {
    let mut sim = room(MapId::Village, &one_player());
    let fill = sim.tanks.iter().position(|tank| !tank.human).unwrap();
    let seat = sim.human_index().unwrap();
    // A pilot or stand-in still occupies a human seat.
    sim.tanks[seat].bot = true;
    let before = Scene::capture(&sim);
    let update = |tank: &mut sloppy_core::sim::types::Tank| {
        tank.cooldown = 0.5;
        tank.mine_cooldown = 2.0;
        tank.last_combat = 12.0;
        tank.rapid = 6.0;
        tank.respawn = 1.0;
        tank.selected_ammo = Weapon::Rocket;
        tank.ammo = AmmoInventory {
            spread: 1.0,
            rocket: 2.0,
            ricochet: 3.0,
            piercing: 4.0,
        };
    };
    update(&mut sim.tanks[fill]);
    let after = Scene::capture(&sim);
    assert_eq!(before.entities[TANKS][fill], after.entities[TANKS][fill]);

    update(&mut sim.tanks[seat]);
    let bot = &mut sim.tanks[fill];
    bot.shield = 3.0;
    bot.shield_points = 14.0;
    bot.protection = 0.5;
    bot.laser = 4.0;
    bot.speed = 5.0;
    let scene = Scene::capture(&sim);
    let mut stream = StateStream::new("room", 1);
    let mut mirror = StateMirror::default();
    mirror
        .apply_full(&baseline(&full(&mut stream, &before, 0)), "room", 1)
        .unwrap();
    let message = frame(&mut stream, &mut scene.clone(), 1);
    apply_batch(&mut mirror, &message);
    let state = mirror.render(human(&sim)).unwrap();
    assert_eq!(state, read_scene(&scene).render(human(&sim)).unwrap());
    let viewer = state.viewer().unwrap();
    assert_eq!(viewer.selected_ammo, Weapon::Rocket);
    assert_eq!(viewer.ammo, sim.tanks[seat].ammo);
    assert_eq!(
        (viewer.cooldown, viewer.mine_cooldown, viewer.last_combat),
        (0.5, 2.0, 12.0)
    );
    assert_eq!((viewer.rapid, viewer.respawn), (6.0, 1.0));
    let seen = state
        .tanks
        .iter()
        .find(|t| t.id == sim.tanks[fill].id)
        .unwrap();
    assert_eq!(
        (seen.shield, seen.shield_points, seen.protection),
        (3.0, 14.0, 0.5)
    );
    assert_eq!((seen.laser, seen.speed), (4.0, 5.0));
}

#[test]
fn full_and_field_deltas_round_trip_through_json_including_destruction_and_late_joins() {
    for map in [MapId::Village, MapId::Harbor, MapId::Quarry] {
        let mut sim = room(map, &one_player());
        sim.start();
        let mut stream = StateStream::new("room", 1);
        let mut mirror = StateMirror::default();
        let full_message = full(&mut stream, &Scene::capture(&sim), 0);
        assert!(full_message.len() < 160_000, "Full-state wire budget");
        mirror
            .apply_full(&baseline(&full_message), "room", 1)
            .unwrap();
        let mut view = view_from(&full_message);
        let mut removed = false;
        for tick in 1..=180 {
            if tick == 30 {
                let targets: Vec<usize> = (0..sim.covers.len())
                    .filter(|&i| sim.covers[i].alive && sim.covers[i].destructible)
                    .take(8)
                    .collect();
                for cover in targets {
                    sim.damage_cover(cover, 10000.0, 0, Team::Blue, None, None);
                }
            }
            if tick == 90 {
                for fragment in &mut sim.fragments {
                    fragment.life = 0.0;
                }
            }
            step(
                &mut sim,
                VehicleCommand {
                    move_x: 1.0,
                    fire: true,
                    ..VehicleCommand::idle()
                },
            );
            if tick % 3 != 0 {
                continue;
            }
            let scene = Scene::capture(&sim);
            let mut next = scene.clone();
            let frame = frame(&mut stream, &mut next, tick);
            assert!(frame.len() < 128_000, "Burst snapshot wire budget");
            removed |= frame_json(&mut view, &frame).get("removed").is_some();
            apply_batch(&mut mirror, &frame);
            // `to_value` is `to_scene().to_json()`, so equal scenes are equal JSON too.
            assert_eq!(mirror.state.as_ref().unwrap().to_scene(), scene);
            let viewer = human(&sim);
            let expected = read_scene(&scene).render(viewer).unwrap();
            assert_eq!(mirror.render(viewer).unwrap(), expected);
            if tick == 60 || tick == 93 {
                let mut late = StateMirror::default();
                late.apply_full(&baseline(&full(&mut stream, &scene, tick)), "room", 1)
                    .unwrap();
                assert_eq!(late.render(viewer).unwrap(), mirror.render(viewer).unwrap());
            }
        }
        assert!(removed, "{map:?} removes entities");
        let view = mirror.render(human(&sim)).unwrap();
        assert!(
            view.covers
                .iter()
                .any(|cover| cover.max_hp == f64::INFINITY)
        );
        let text = mirror.state.as_ref().unwrap().to_value().to_string();
        for forbidden in ["Infinity", "NaN"] {
            assert!(
                !text.contains(forbidden),
                "{forbidden} leaked into the scene"
            );
        }
    }
}

#[test]
fn moving_records_carry_on_for_every_client_including_late_joiners() {
    // Bots drive and fire, cover breaks into falling debris and timers count down. Every
    // frame moves records on by their last change, so a client that started with the
    // stream and clients that joined from a baseline while things moved (which carries
    // the motion) must all hold exactly the host's scene after every frame.
    let mut sim = room(MapId::Village, &one_player());
    sim.start();
    let mut stream = StateStream::new("room", 1);
    let start = full(&mut stream, &Scene::capture(&sim), 0);
    let mut mirrors = vec![StateMirror::default()];
    mirrors[0].apply_full(&baseline(&start), "room", 1).unwrap();
    let mut moving_at_joins = 0;
    for tick in 1..=240u64 {
        if tick == 20 {
            let targets: Vec<usize> = (0..sim.covers.len())
                .filter(|&i| sim.covers[i].alive && sim.covers[i].destructible)
                .take(10)
                .collect();
            for cover in targets {
                sim.damage_cover(cover, 10000.0, 0, Team::Blue, None, None);
            }
        }
        if tick % 50 == 0 {
            let mut late = StateMirror::default();
            late.apply_full(
                &baseline(&full(&mut stream, &Scene::default(), tick)),
                "room",
                1,
            )
            .unwrap();
            let state = late.state.as_ref().unwrap();
            moving_at_joins += state
                .tanks
                .records
                .iter()
                .filter(|stored| !stored.motion.is_empty())
                .count()
                + state
                    .fragments
                    .records
                    .iter()
                    .filter(|stored| !stored.motion.is_empty())
                    .count();
            mirrors.push(late);
        }
        let t = tick as f64;
        step(
            &mut sim,
            VehicleCommand {
                move_x: (t / 40.0).sin(),
                move_z: 1.0,
                aim: t / 25.0,
                fire: true,
                ..VehicleCommand::idle()
            },
        );
        let captured = Scene::capture(&sim);
        let message = frame(&mut stream, &mut captured.clone(), tick);
        for (index, mirror) in mirrors.iter_mut().enumerate() {
            apply_batch(mirror, &message);
            assert!(
                mirror.state.as_ref().unwrap().to_scene() == captured,
                "client {index} differs from the host at tick {tick}"
            );
        }
    }
    assert!(moving_at_joins > 0, "baselines carried motion");
}

#[test]
fn frames_omit_identity_and_unchanged_data_and_scenes_carry_only_presentation_fields() {
    let mut sim = room(MapId::Village, &one_player());
    sim.start();
    step(
        &mut sim,
        VehicleCommand {
            fire: true,
            ..VehicleCommand::idle()
        },
    );
    let scene = Scene::capture(&sim);
    let mut stream = StateStream::new("room", 1);
    let mut view = view_from(&full(&mut stream, &scene, 0));
    let mut same_scene = scene.clone();
    let message = frame(&mut stream, &mut same_scene, 1);
    // Compact header (type, flags, tick) plus a 1-byte empty section header.
    assert_eq!(message.len(), 3 + 1);
    let frame = frame_json(&mut view, &message);
    let keys: Vec<&String> = frame.as_object().unwrap().keys().collect();
    assert_eq!(keys.len(), 3);
    for key in ["seq", "tick", "elapsed"] {
        assert!(frame.get(key).is_some());
    }
    let value = scene.to_json();
    let entities = &value["entities"];
    assert!(
        entities.get("shots").is_none(),
        "shells travel as paths, not records"
    );
    assert!(
        entities["covers"]
            .as_array()
            .unwrap()
            .iter()
            .any(|cover| cover.get("motion").is_some())
    );
    for cover in entities["covers"].as_array().unwrap() {
        if let Some(motion) = cover.get("motion") {
            let keys: BTreeSet<&str> = motion
                .as_object()
                .unwrap()
                .keys()
                .map(String::as_str)
                .collect();
            assert_eq!(keys, BTreeSet::from(["originX", "originZ", "w", "d"]));
        }
    }
    assert!(
        entities["tanks"]
            .as_array()
            .unwrap()
            .iter()
            .all(|tank| tank.get("previous").is_none())
    );
    let viewer = read_scene(&scene).render(human(&sim)).unwrap();
    let viewer = viewer.viewer().unwrap();
    assert_eq!(viewer.previous.x, viewer.position.x);
    assert_eq!(viewer.previous.z, viewer.position.z);
}

#[test]
fn debris_life_reaches_clients_only_once_its_final_fade_begins() {
    let mut sim = room(MapId::Village, &one_player());
    sim.fragment(0.0, 0.0, 0xffffff, 0.5, FragmentShape::Shard, 1.0);
    let piece = sim.fragments[0].id;
    sim.fragments[0].life = 5.0;
    let mut stream = StateStream::new("room", 1);
    let mut view = view_from(&full(&mut stream, &Scene::capture(&sim), 0));
    let mut life_update = |stream: &mut StateStream, sim: &Simulation, tick| {
        let message = frame(stream, &mut Scene::capture(sim), tick);
        frame_json(&mut view, &message)["updates"]["fragments"][piece.to_string()]["life"].clone()
    };
    sim.fragments[0].life = 4.0;
    assert_eq!(life_update(&mut stream, &sim, 1), Value::Null);
    sim.fragments[0].life = DEBRIS_CLEANUP_SECONDS / 2.0;
    assert_eq!(
        life_update(&mut stream, &sim, 2).as_f64(),
        Some(DEBRIS_CLEANUP_SECONDS / 2.0)
    );
    // A wreck piece's life arrives early enough for its fire to die down first.
    sim.fragments[0].wreck = Some(VehicleKind::default());
    sim.fragments[0].life = 4.0;
    life_update(&mut stream, &sim, 3);
    sim.fragments[0].life = DEBRIS_CLEANUP_SECONDS + WRECK_FIRE_DIE_DOWN_SECONDS / 2.0;
    assert_eq!(
        life_update(&mut stream, &sim, 4).as_f64(),
        Some(DEBRIS_CLEANUP_SECONDS + WRECK_FIRE_DIE_DOWN_SECONDS / 2.0)
    );
}

/// A hand-written frame body: elapsed unchanged, then `sections` and their bytes.
fn read_seat(
    message: &[u8],
    reference: &mut SeatReference,
    tick: u64,
) -> Result<SeatState, String> {
    match read_binary_message(message).map_err(|error| error.to_string())? {
        BinaryMessage::Seat(seat) => seat
            .read(reference, tick)
            .map_err(|error| error.to_string()),
        _ => Err("not a seat message".into()),
    }
}

fn hull(tick: u64, life: u32, x: f64, vx: f64, heading: f64) -> HullState {
    HullState {
        tick,
        life,
        kind: VehicleKind::Balanced,
        position: Point3::new(x, 0.61, -12.3),
        velocity: Point3::new(vx, -0.02, 0.4),
        spin: 0.3,
        heading,
        speed: 2.5,
    }
}

#[test]
fn seat_messages_code_acks_and_hulls_against_the_previous_one_and_reset_at_baselines() {
    let body = MovingBody {
        kind: BodyKind::Cover,
        id: 7,
        velocity: Point3::new(1.25, 0.0, -0.5),
        spin: Point3::new(0.0, 0.125, 0.0),
    };
    let ack = |input_seq, applied_tick, arrival_tick| Ack {
        input_seq,
        applied_tick,
        arrival_tick,
    };
    // The same life rolling on, a pause in input, a respawn, a dead tank, and back.
    let seats: Vec<(u64, Ack, Option<HullState>, Vec<MovingBody>)> = vec![
        (
            10,
            ack(3, 9, 8),
            Some(hull(10, 1, 4.0, 6.0, 1.0)),
            vec![body],
        ),
        (
            11,
            ack(4, 11, 10),
            Some(hull(11, 1, 4.1, 6.1, 1.005)),
            vec![],
        ),
        (
            12,
            ack(4, 11, 10),
            Some(hull(12, 1, 4.2017, 6.1, 1.01)),
            vec![],
        ),
        (
            13,
            ack(5, 13, 12),
            Some(hull(13, 2, -30.0, 0.0, 0.0)),
            vec![body],
        ),
        (14, ack(5, 13, 12), None, vec![]),
        (
            15,
            ack(6, 15, 15),
            Some(hull(15, 3, 30.0, 0.0, 3.0)),
            vec![],
        ),
    ];
    let (mut host, mut client) = (SeatReference::default(), SeatReference::default());
    let mut sizes = Vec::new();
    for (tick, ack, hull, bodies) in &seats {
        let mut message = Vec::new();
        write_seat(
            &mut message,
            ack,
            hull.as_ref().map(|hull| (hull, &bodies[..])),
            &mut host,
        );
        sizes.push(message.len());
        let seat = read_seat(&message, &mut client, *tick).unwrap();
        assert_eq!(
            (seat.ack as i64, seat.ack_tick, seat.ack_arrival),
            (ack.input_seq, ack.applied_tick, ack.arrival_tick)
        );
        assert_eq!(seat.hull, hull.map(|hull| hull.as_sent()), "tick {tick}");
        assert_eq!(&seat.bodies, bodies);
        assert_eq!(client, host, "both ends hold the same reference");
    }
    assert!(
        sizes[2] < sizes[0] / 2,
        "a hull rolling on costs a fraction of a whole one: {sizes:?}"
    );
    assert_eq!(
        sizes[4], 2,
        "nothing changed but the hull's death: {sizes:?}"
    );

    // A change from a hull the reader no longer holds (it took a baseline since) fails
    // whole and leaves its reference as it was.
    let mut message = Vec::new();
    write_seat(
        &mut message,
        &ack(7, 16, 16),
        Some((&hull(16, 3, 30.1, 0.5, 3.0), &[])),
        &mut host,
    );
    let mut fresh = SeatReference::default();
    assert_eq!(
        read_seat(&message, &mut fresh, 16),
        Err("No previous hull".to_string())
    );
    assert_eq!(fresh, SeatReference::default());
    let mut longer = message.clone();
    longer.push(0);
    assert_eq!(
        read_seat(&longer, &mut client, 16),
        Err("Trailing data".to_string())
    );
    read_seat(&message, &mut client, 16).unwrap();
    assert_eq!(client, host);
}

fn frame_body(sections: u64, write: impl FnOnce(&mut BitWriter<'_>)) -> Vec<u8> {
    let mut body = vec![sections as u8];
    let mut bw = BitWriter::new(&mut body);
    write(&mut bw);
    bw.finish();
    body
}

/// Writes an existing tank's rare-field HP delta in Protocol 10 bit-packed form.
fn write_tank_hp_delta(bw: &mut BitWriter<'_>, hp_delta: i64) {
    bw.put_bits(8, 4); // low: ext follows
    bw.put_bits(4, 3); // ext: rare fields changed
    let offset = tank::HP - 8;
    bw.put_varint(1u64 << (offset + 1));
    bw.put_compact_signed(hp_delta);
}

/// Writes an existing-record update for tank index `idx` (out of `prev_len`) with no adds.
fn write_single_tank_update(
    bw: &mut BitWriter<'_>,
    idx: usize,
    write_delta: impl FnOnce(&mut BitWriter<'_>),
) {
    bw.put_bit(true); // has existing
    bw.put_bit(false); // sparse index list
    bw.put_varint(1); // count = 1
    bw.put_rice_unsigned(idx as u64, 3);
    write_delta(bw);
    bw.put_bit(false); // no added
}

/// Writes a full record's bit-packed fields (matching `write_full_record_bits`).
fn write_full_bits(
    fields: &[sloppy_core::net::wire::Field],
    record: &WireRecord,
    bw: &mut BitWriter<'_>,
) {
    let mut mask = 0u64;
    for (i, slot) in record.slots.iter().enumerate() {
        if !slot.is_absent() {
            mask |= 1 << i;
        }
    }
    bw.put_varint(mask);
    for (i, (field, slot)) in fields.iter().zip(&record.slots).enumerate() {
        if mask & (1 << i) != 0 {
            write_value_bits(field, None, slot, bw);
        }
    }
}

#[test]
fn mirror_rejects_corrupt_or_skipped_deltas_atomically_and_a_full_baseline_repairs_it() {
    let sim = room(MapId::Village, &[]);
    let state = Scene::capture(&sim);
    let mut stream = StateStream::new("r", 1);
    let mut mirror = StateMirror::default();
    let full_message = full(&mut stream, &state, 0);
    mirror.apply_full(&baseline(&full_message), "r", 1).unwrap();
    let before = mirror.state.as_ref().unwrap().to_value();
    // A team outside 0..=1 fails the tank reader after the hp change already decoded.
    let bad = frame_body(UPDATES_SECTION, |bw| {
        bw.put_bits(1 << TANKS, 5);
        write_single_tank_update(bw, 0, |bw| {
            bw.put_bits(8, 4);
            bw.put_bits(4, 3);
            let hp_off = tank::HP - 8;
            let team_off = tank::TEAM - 8;
            bw.put_varint((1u64 << (hp_off + 1)) | (1u64 << (team_off + 1)));
            bw.put_compact_signed(-100);
            bw.put_varint(5);
        });
    });
    assert!(apply_one(&mut mirror, &batch(1, 1, &[(3, bad.clone())])).is_none());
    assert_eq!(mirror.state.as_ref().unwrap().to_value(), before);
    assert!(mirror.needs_full);
    mirror.apply_full(&baseline(&full_message), "r", 1).unwrap();
    let good = frame_body(UPDATES_SECTION, |bw| {
        bw.put_bits(1 << TANKS, 5);
        write_single_tank_update(bw, 0, |bw| write_tank_hp_delta(bw, -100));
    });
    assert!(apply_one(&mut mirror, &batch(1, 9, &[(3, good.clone())])).is_none());
    assert_eq!(mirror.state.as_ref().unwrap().to_value(), before);
    mirror.apply_full(&baseline(&full_message), "r", 1).unwrap();
    let mut truncated = batch(1, 1, &[(3, good)]);
    truncated.pop();
    assert!(apply_one(&mut mirror, &truncated).is_none());
    assert_eq!(mirror.state.as_ref().unwrap().to_value(), before);
    mirror.apply_full(&baseline(&full_message), "r", 1).unwrap();
    assert!(!mirror.needs_full);
}

#[test]
fn record_counts_that_would_overflow_their_sum_reject_the_frame() {
    let sim = room(MapId::Village, &[]);
    let state = Scene::capture(&sim);
    let mut mirror = StateMirror::default();
    let full_message = full(&mut StateStream::new("r", 1), &state, 0);
    mirror.apply_full(&baseline(&full_message), "r", 1).unwrap();
    // One tank, then a mine count that wraps the running total back under the limit
    // when added unchecked (and that a 32-bit cast would read as 0).
    for mines in [u64::MAX, 1 << 32] {
        let body = frame_body(UPDATES_SECTION, |bw| {
            bw.put_bits((1 << TANKS) | (1 << MINES), 5);
            write_single_tank_update(bw, 0, |bw| write_tank_hp_delta(bw, -1));
            bw.put_bit(false); // no existing mines
            bw.put_bit(true); // has added mines
            bw.put_varint(mines);
        });
        let message = batch(1, 1, &[(1, body)]);
        let error = mirror
            .decode(&mut snapshot_batch(&message), false)
            .unwrap_err();
        assert_eq!(error, "Invalid changes", "{mines} mines");
    }
}

/// A frame of path entries alone, as a one-frame batch.
fn paths_frame(seq: u64, tick: u64, entries: &[PathEntry]) -> Vec<u8> {
    let mut body = vec![PATHS_SECTION as u8];
    put_varint(&mut body, entries.len() as u64);
    for entry in entries {
        entry.write_binary(&mut body, tick);
    }
    batch(1, seq, &[(tick, body)])
}

fn path(id: u32, tick: f64, x: f64, z: f64, vx: f64, vz: f64, launch: ShotLaunch) -> ShotPath {
    ShotPath {
        id,
        tick,
        x,
        z,
        vx,
        vz,
        launch,
    }
}

#[test]
fn projectile_paths_apply_in_order_inherit_their_launch_and_a_bad_entry_rejects_the_frame() {
    let sim = room(MapId::Village, &[]);
    let state = Scene::capture(&sim);
    let viewer = sim.tanks[0].id;
    let mut mirror = StateMirror::default();
    let full_message = full(&mut StateStream::new("r", 1), &state, 0);
    mirror.apply_full(&baseline(&full_message), "r", 1).unwrap();
    let ricochet = ShotLaunch {
        team: Team::Red,
        weapon: Weapon::Ricochet,
        y: Some(1.2),
        visual_y: Some(1.6),
        thrust: None,
        rewind: 0,
    };
    let launch = PathEntry::Launch(path(900, 0.5, 0.0, 0.0, 30.0, 0.0, ricochet));
    let extras = apply_one(&mut mirror, &paths_frame(1, 3, &[launch])).unwrap();
    let path_buffer = extras.paths.as_ptr();
    mirror.recycle(extras);
    let shot = mirror.render(viewer).unwrap().shots[0];
    assert_eq!(
        (shot.x, shot.z),
        (30.0 * 2.5 / 60.0, 0.0),
        "drawn at the frame tick"
    );
    // A change sends no launch fields; the reader's placeholder launch must not survive.
    let blank = ShotLaunch {
        team: Team::Blue,
        weapon: Weapon::Standard,
        y: None,
        visual_y: None,
        thrust: None,
        rewind: 0,
    };
    let bounce = PathEntry::Change(path(900, 4.0, 1.75, 0.0, -30.0, 0.0, blank));
    let extras = apply_one(&mut mirror, &paths_frame(2, 6, &[bounce])).unwrap();
    assert_eq!(extras.paths.as_ptr(), path_buffer);
    let PathEntry::Change(changed) = extras.paths[0] else {
        panic!("a new path for a flying shell");
    };
    assert_eq!(
        (
            changed.launch.weapon,
            changed.launch.team,
            changed.launch.visual_y
        ),
        (Weapon::Ricochet, Team::Red, Some(1.6)),
        "later paths keep the launch fields"
    );
    let shells = |mirror: &StateMirror| mirror.shots.paths.clone();
    let before = shells(&mirror);
    let change = |id, tick| PathEntry::Change(path(id, tick, 0.0, 0.0, 1.0, 0.0, blank));
    for (bad, why) in [
        (launch, "a second launch"),
        (change(901, 5.0), "an unknown shell"),
        (
            PathEntry::End { id: 901, tick: 5.0 },
            "the end of an unknown shell",
        ),
        (change(900, 3.5), "an earlier path"),
        (
            PathEntry::End { id: 900, tick: 3.9 },
            "an end before the path",
        ),
        (
            PathEntry::End { id: 900, tick: 9.5 },
            "an end after the frame",
        ),
        (change(900, 9.5), "a future path"),
    ] {
        // A valid launch first: the frame is rejected whole, not up to the bad entry.
        let standard = ShotLaunch {
            team: Team::Blue,
            ..blank
        };
        let other = PathEntry::Launch(path(950, 7.0, 5.0, 5.0, 0.0, 9.0, standard));
        let mut probe = mirror.clone();
        assert!(
            apply_one(&mut probe, &paths_frame(3, 9, &[other, bad])).is_none(),
            "{why}"
        );
        assert_eq!(shells(&probe), before, "{why} leaves the shells");
        assert_eq!(probe.seq, 2, "{why} leaves the stream");
    }
    let end = PathEntry::End { id: 900, tick: 7.0 };
    assert!(apply_one(&mut mirror, &paths_frame(3, 9, &[end])).is_some());
    assert!(mirror.render(viewer).unwrap().shots.is_empty());
}

#[test]
fn mirror_allows_one_change_per_entity_of_each_kind_in_a_frame() {
    let sim = room(MapId::Village, &[]);
    let state = Scene::capture(&sim);
    let mut mirror = StateMirror::default();
    let full_message = full(&mut StateStream::new("r", 1), &state, 0);
    mirror.apply_full(&baseline(&full_message), "r", 1).unwrap();
    let before = mirror.state.as_ref().unwrap().to_value();
    let tank = sim.tanks[0].id;
    let hp = mirror.state.as_ref().unwrap().tanks.records[0].value.hp;
    let conflicting = frame_body(UPDATES_SECTION | REMOVED_SECTION, |bw| {
        bw.put_bits(1 << TANKS, 5);
        write_single_tank_update(bw, 0, |bw| {
            write_tank_hp_delta(bw, 100 - (hp * 100.0) as i64)
        });
        bw.put_bits(1 << TANKS, 5);
        bw.put_varint(1);
        bw.put_varint(u64::from(tank));
    });
    let message = batch(1, 1, &[(1, conflicting)]);
    assert!(apply_one(&mut mirror, &message).is_none());
    assert_eq!(mirror.state.as_ref().unwrap().to_value(), before);
    assert!(mirror.needs_full);
    mirror.apply_full(&baseline(&full_message), "r", 1).unwrap();
    // Ids are claimed per kind, so another kind may reuse a tank's id in the same frame.
    let mut mine_record = WireRecord::default();
    mine_record.reset(tank, MINE_FIELDS.len());
    mine_record.set_fixed(mine::ARM, 0.0, TIMER_SCALE);
    mine_record.set_fixed(mine::LIFE, 1.0, TIMER_SCALE);
    mine_record.set_fixed(mine::X, 0.0, 1000.0);
    mine_record.set_fixed(mine::Z, 0.0, 1000.0);
    mine_record.set_count(mine::OWNER, u64::from(tank));
    mine_record.set_count(mine::TEAM, 0);
    let shared = frame_body(UPDATES_SECTION, |bw| {
        bw.put_bits((1 << TANKS) | (1 << MINES), 5);
        write_single_tank_update(bw, 0, |bw| {
            write_tank_hp_delta(bw, 100 - (hp * 100.0) as i64)
        });
        bw.put_bit(false); // no existing mines
        bw.put_bit(true); // has added mines
        bw.put_varint(1);
        bw.put_varint(u64::from(tank));
        write_full_bits(MINE_FIELDS, &mine_record, bw);
    });
    apply_batch(&mut mirror, &batch(1, 1, &[(1, shared)]));
    let scene = mirror.state.as_ref().unwrap();
    assert_eq!(scene.tanks.records[0].value.hp, 1.0);
    assert_eq!(scene.mines.records.last().unwrap().wire, mine_record);
    // The removal that conflicted with the update above is valid in a frame of its own.
    let removal = frame_body(REMOVED_SECTION, |bw| {
        bw.put_bits(1 << TANKS, 5);
        bw.put_varint(1);
        bw.put_varint(u64::from(tank));
    });
    apply_batch(&mut mirror, &batch(1, 2, &[(1, removal)]));
    assert!(!mirror.state.as_ref().unwrap().tanks.contains(tank));
}

// ---- The capture against an independent reference ----------------------------------

/// Entity timers counted down every step travel in steps (including `match.time`).
const TIMERS: [&str; 11] = [
    "cooldown",
    "speed",
    "mineCooldown",
    "shield",
    "protection",
    "laser",
    "respawn",
    "rapid",
    "life",
    "arm",
    "time",
];
const VALUES: [&str; 20] = [
    "hp",
    "maxHp",
    "xp",
    "shield",
    "shieldPoints",
    "protection",
    "laser",
    "recoil",
    "cooldown",
    "mineCooldown",
    "respawn",
    "rapid",
    "speed",
    "lastCombat",
    "life",
    "arm",
    "createdAt",
    "expiresAt",
    "cooldownDuration",
    "time",
];

/// Reference quantization matching Protocol 10's per-kind wire scales.
fn round(value: &mut Value, key: &str, parent: &str, section: &str) {
    match value {
        Value::Number(number) => {
            let x = number.as_f64().unwrap();
            let r = if section == "tanks" && key == "heading" {
                unpack_angle(pack_angle(x, TANK_HEADING_STEPS), TANK_HEADING_STEPS)
            } else if section == "tanks" && key == "aim" {
                unpack_angle(pack_angle(x, TANK_AIM_STEPS), TANK_AIM_STEPS)
            } else {
                let scale = if section == "tanks" && parent == "position" {
                    TANK_POSITION_SCALE
                } else if section == "tanks" && parent == "velocity" {
                    TANK_VELOCITY_SCALE
                } else if section == "tanks" && parent == "drive" {
                    TANK_DRIVE_SCALE
                } else if section == "covers" && parent == "position" {
                    COVER_POSITION_SCALE
                } else if section == "fragments" && parent == "position" {
                    FRAGMENT_POSITION_SCALE
                } else if TIMERS.contains(&key) {
                    TIMER_SCALE
                } else if VALUES.contains(&key) {
                    100.0
                } else {
                    1000.0
                };
                sloppy_core::sim::math::js_round(x * scale) / scale
            };
            *value = json!(if r == 0.0 { 0.0 } else { r });
        }
        Value::Array(items) => {
            let next_section = if parent == "entities" { key } else { section };
            for item in items {
                round(item, key, parent, next_section);
            }
        }
        Value::Object(fields) => {
            if key == "rotation" && (section == "covers" || section == "fragments") {
                let scale = if section == "fragments" {
                    FRAG_QUAT_S3_SCALE
                } else {
                    QUAT_S3_SCALE
                };
                let q = Quat4 {
                    x: fields["x"].as_f64().unwrap(),
                    y: fields["y"].as_f64().unwrap(),
                    z: fields["z"].as_f64().unwrap(),
                    w: fields["w"].as_f64().unwrap(),
                };
                let u = unpack_quat_s3_scaled(pack_quat_s3_scaled(q, scale), scale).unwrap();
                fields.insert("x".into(), json!(if u.x == 0.0 { 0.0 } else { u.x }));
                fields.insert("y".into(), json!(if u.y == 0.0 { 0.0 } else { u.y }));
                fields.insert("z".into(), json!(if u.z == 0.0 { 0.0 } else { u.z }));
                fields.insert("w".into(), json!(if u.w == 0.0 { 0.0 } else { u.w }));
                return;
            }
            let next_section = if parent.is_empty() && key == "match" {
                "match"
            } else {
                section
            };
            for (field, item) in fields.iter_mut() {
                round(item, field, key, next_section);
            }
        }
        _ => {}
    }
}

/// The readers' field selection over plain render views: undefined (null) optionals and
/// fields outside the schema are dropped.
fn select(mut record: Map<String, Value>, fields: &[&str], nullable: &[&str]) -> Value {
    let mut out = Map::new();
    for field in fields {
        match record.remove(*field) {
            Some(Value::Null) if nullable.contains(field) => {
                out.insert((*field).to_string(), Value::Null);
            }
            Some(Value::Null) | None => {}
            Some(mut value) => {
                strip_nulls(&mut value);
                out.insert((*field).to_string(), value);
            }
        }
    }
    Value::Object(out)
}

/// A kind's top-level wire fields, `id` first, as the JSON records named them.
fn field_names(kind: usize) -> Vec<&'static str> {
    let mut names = vec!["id"];
    for field in ENTITY_FIELDS[kind] {
        let name = field.name.split('.').next().unwrap();
        if !names.contains(&name) {
            names.push(name);
        }
    }
    names
}

fn strip_nulls(value: &mut Value) {
    match value {
        Value::Object(fields) => {
            fields.retain(|_, item| !item.is_null());
            fields.values_mut().for_each(strip_nulls);
        }
        Value::Array(items) => items.iter_mut().for_each(strip_nulls),
        _ => {}
    }
}

/// The reference scene, built from `sim`'s render view. The view is taken apart rather
/// than copied: deep copies of every record once took most of this test's time.
fn reference_scene(sim: &Simulation) -> Value {
    let Value::Object(mut view) =
        serde_json::to_value(sim.render_state(Some(sim.tanks[0].id))).unwrap()
    else {
        panic!("a render view is an object");
    };
    let mut kind_records =
        |kind: usize, nullable: &[&str], adjust: &dyn Fn(&mut Map<String, Value>)| {
            let Some(Value::Array(records)) = view.remove(ENTITY_TYPES[kind]) else {
                panic!("the render view lists {}", ENTITY_TYPES[kind]);
            };
            let fields = field_names(kind);
            let records = records
                .into_iter()
                .map(|record| {
                    let Value::Object(mut record) = record else {
                        panic!("{} records are objects", ENTITY_TYPES[kind]);
                    };
                    adjust(&mut record);
                    select(record, &fields, nullable)
                })
                .collect();
            Value::Array(records)
        };
    let mut entities = Map::new();
    let tanks = kind_records(TANKS, &[], &|tank| {
        if tank["human"] == false {
            // No seat sees the fill bot's private HUD.
            for field in ["cooldown", "mineCooldown", "lastCombat", "rapid", "respawn"] {
                tank.insert(field.into(), json!(0));
            }
            if tank["selectedAmmo"] != "tow" {
                tank.insert("selectedAmmo".into(), json!("standard"));
            }
            tank.insert("ammo".into(), json!(AmmoInventory::default()));
        }
    });
    entities.insert("tanks".into(), tanks);
    let covers = kind_records(1, &["hp", "maxHp"], &|cover| {
        // Timber joins keep only their set ends, and unmarked walls carry no hit list.
        if let Some(Value::Object(join)) = cover.get_mut("timberJoin") {
            join.retain(|_, flag| flag == &Value::Bool(true));
        }
        if cover
            .get("timberHits")
            .and_then(Value::as_array)
            .is_some_and(Vec::is_empty)
        {
            cover.remove("timberHits");
        }
    });
    entities.insert("covers".into(), covers);
    let fragments = kind_records(2, &[], &|fragment| {
        let life = replicated_life(
            fragment["life"].as_f64().unwrap(),
            fragment.get("wreck").is_some_and(|wreck| !wreck.is_null()),
        );
        fragment.insert("life".into(), json!(life));
        // A piece passing through what stands is flagged; the rest carry no flag.
        if fragment.get("passesThrough") == Some(&Value::Bool(false)) {
            fragment.remove("passesThrough");
        }
    });
    entities.insert("fragments".into(), fragments);
    entities.insert("mines".into(), kind_records(3, &[], &|_| {}));
    entities.insert("pickups".into(), kind_records(4, &[], &|_| {}));
    let mut take = |key: &str| view.remove(key).unwrap_or(Value::Null);
    let mut map = Map::new();
    map.insert("theme".into(), take("mapTheme"));
    for (from, to) in [
        ("mapFloor", "floor"),
        ("mapOuterFloor", "outerFloor"),
        ("mapOuterFloorExtent", "outerFloorExtent"),
    ] {
        let value = take(from);
        if !value.is_null() {
            map.insert(to.into(), value);
        }
    }
    let scale = take("mapScale");
    if scale.as_f64() != Some(1.0) {
        map.insert("scale".into(), scale);
    }
    let Value::Object(mut match_state) = take("match") else {
        panic!("the render view has a match");
    };
    match_state.retain(|key, item| !item.is_null() || key == "winner");
    let mut scene = Map::new();
    scene.insert("entities".into(), Value::Object(entities));
    scene.insert("elapsed".into(), take("elapsed"));
    scene.insert("match".into(), Value::Object(match_state));
    scene.insert("map".into(), Value::Object(map));
    let mut scene = Value::Object(scene);
    round(&mut scene, "", "", "");
    scene
}

/// Fields whose JSON differs, deletions as null.
fn reference_changes(previous: Option<&Value>, next: &Value) -> Option<Value> {
    let next = next.as_object().unwrap();
    let Some(previous) = previous else {
        return (!next.is_empty()).then(|| Value::Object(next.clone()));
    };
    let before = previous.as_object().unwrap();
    let mut changes = Map::new();
    for (key, new) in next {
        if !before.get(key).is_some_and(|old| same(old, new)) {
            changes.insert(key.clone(), new.clone());
        }
    }
    for key in before.keys().filter(|key| !next.contains_key(*key)) {
        changes.insert(key.clone(), Value::Null);
    }
    (!changes.is_empty()).then_some(Value::Object(changes))
}

fn reference_delta(previous: &Value, next: &Value) -> Value {
    let mut delta = Map::new();
    if let Some(changes) = reference_changes(Some(&previous["match"]), &next["match"]) {
        delta.insert("match".into(), changes);
    }
    let mut updates = Map::new();
    let mut removed = Map::new();
    for kind in ENTITY_TYPES {
        let earlier: BTreeMap<u64, &Value> = previous["entities"][kind]
            .as_array()
            .unwrap()
            .iter()
            .map(|entity| (entity["id"].as_u64().unwrap(), entity))
            .collect();
        let mut kind_updates = Map::new();
        for entity in next["entities"][kind].as_array().unwrap() {
            let id = entity["id"].as_u64().unwrap();
            if let Some(changes) = reference_changes(earlier.get(&id).copied(), entity) {
                kind_updates.insert(id.to_string(), changes);
            }
        }
        if !kind_updates.is_empty() {
            updates.insert(kind.into(), Value::Object(kind_updates));
        }
        let ids: BTreeSet<u64> = next["entities"][kind]
            .as_array()
            .unwrap()
            .iter()
            .map(|entity| entity["id"].as_u64().unwrap())
            .collect();
        let gone: Vec<Value> = previous["entities"][kind]
            .as_array()
            .unwrap()
            .iter()
            .map(|entity| entity["id"].as_u64().unwrap())
            .filter(|id| !ids.contains(id))
            .map(Value::from)
            .collect();
        if !gone.is_empty() {
            removed.insert(kind.into(), Value::Array(gone));
        }
    }
    if !updates.is_empty() {
        delta.insert("updates".into(), Value::Object(updates));
    }
    if !removed.is_empty() {
        delta.insert("removed".into(), Value::Object(removed));
    }
    Value::Object(delta)
}

/// Drops from `missing` the optional fields (`kind.field`, or `covers.hp=null` for an
/// indestructible cover) that `scene` carries.
fn find_fields(scene: &Value, missing: &mut BTreeSet<&str>) {
    let entities = |kind: &str| scene["entities"][kind].as_array().unwrap();
    missing.retain(|expected| {
        if *expected == "covers.hp=null" {
            return !entities("covers").iter().any(|cover| cover["hp"].is_null());
        }
        let (kind, field) = expected.split_once('.').unwrap();
        !entities(kind)
            .iter()
            .any(|entity| entity.get(field).is_some())
    });
}

const EXPECTED_FIELDS: [&str; 16] = [
    "covers.broken",
    "covers.timberJoin",
    "covers.motion",
    "covers.hp=null",
    "fragments.shape",
    "fragments.dimensions",
    "fragments.material",
    "fragments.sourceKind",
    "fragments.structureParts",
    "fragments.damping",
    "fragments.createdAt",
    "fragments.wreck",
    "fragments.part",
    "fragments.team",
    "mines.ownerLife",
    "pickups.cooldownDuration",
];

/// Ticks between compared frames, so each delta spans several simulated ticks. Building
/// the reference costs far more than a tick; the wreck fragments of the Scrap Yard,
/// which appear last, are still seen on four compared frames.
const COMPARED_EVERY: u64 = 9;

#[test]
fn captured_scenes_and_field_deltas_match_the_schema_reference() {
    let mut missing: BTreeSet<&str> = EXPECTED_FIELDS.into_iter().collect();
    let mut removals = 0;
    for (map, ticks) in [
        (MapId::Village, 450),
        (MapId::Harbor, 450),
        (MapId::Quarry, 450),
        (MapId::Superstress, 300),
    ] {
        let mut sim = room(map, &one_player());
        sim.start();
        let mut stream = StateStream::new("room", 1);
        let mut previous = Scene::capture(&sim).to_json();
        assert_same(&previous, &reference_scene(&sim), &format!("{map:?} start"));
        let mut view = view_from(&full(&mut stream, &Scene::capture(&sim), 0));
        for tick in 1..=ticks {
            if tick == 30 {
                // Collapsed towers and cottages leave their parts falling as bodies; the
                // rest leave debris and removals.
                let destructible: Vec<usize> = (0..sim.covers.len())
                    .filter(|&i| sim.covers[i].alive && sim.covers[i].destructible)
                    .collect();
                let towers = destructible
                    .iter()
                    .copied()
                    .filter(|&i| sim.covers[i].kind == CoverKind::Tower);
                let targets: Vec<usize> = towers
                    .chain(destructible.iter().copied().take(12))
                    .collect();
                for cover in targets {
                    if sim.covers[cover].alive {
                        sim.damage_cover(cover, 10000.0, 0, Team::Blue, None, None);
                    }
                }
                // A cottage brought down from its footing drops its upper parts as
                // bodies, and a bot's wreck lies with them.
                if let Some(house) = (0..sim.covers.len())
                    .find(|&i| sim.covers[i].kind == CoverKind::House && sim.covers[i].alive)
                {
                    crate::support::fell_cottage(&mut sim, house);
                }
                if let Some(bot) = sim.tanks.iter().position(|tank| !tank.human && tank.alive) {
                    let team = sim.tanks[bot].team.opponent();
                    sim.damage_tank(bot, 1.0e6, 0, team, None, None);
                }
            }
            if tick == 240 && !sim.mines.is_empty() {
                // Shells no longer travel as records, so make sure a removal is encoded.
                sim.mines.remove(0);
            }
            let t = tick as f64;
            step(
                &mut sim,
                VehicleCommand {
                    move_x: (t / 40.0).sin(),
                    move_z: (t / 55.0).cos(),
                    aim: t / 25.0,
                    fire: true,
                    mine: tick % 60 == 0,
                    ammo_selection: None,
                },
            );
            if tick % COMPARED_EVERY != 0 {
                continue;
            }
            let mut scene = Scene::capture(&sim);
            let captured = scene.to_json();
            assert_same(
                &captured,
                &reference_scene(&sim),
                &format!("{map:?} scene at tick {tick}"),
            );
            let message = frame(&mut stream, &mut scene, tick);
            let mut frame = frame_json(&mut view, &message);
            let mut delta = Map::new();
            for key in ["match", "updates", "removed"] {
                if let Some(value) = frame.as_object_mut().unwrap().remove(key) {
                    delta.insert(key.into(), value);
                }
            }
            removals += delta.get("removed").map_or(0, |removed| {
                removed
                    .as_object()
                    .unwrap()
                    .values()
                    .map(|ids| ids.as_array().unwrap().len())
                    .sum()
            });
            assert_same(
                &Value::Object(delta),
                &reference_delta(&previous, &captured),
                &format!("{map:?} delta at tick {tick}"),
            );
            find_fields(&captured, &mut missing);
            previous = captured;
        }
    }
    assert!(removals > 0, "Seeded matches remove entities");
    assert!(
        missing.is_empty(),
        "Seeded matches exercise optional wire fields; missing {missing:?}"
    );
}

#[test]
fn optional_fields_can_appear_and_disappear_between_unchanged_fields() {
    let mut sim = room(MapId::Village, &one_player());
    let tower = (0..sim.covers.len())
        .find(|&i| sim.covers[i].kind == CoverKind::Tower)
        .expect("a watchtower");
    let cover_id = sim.covers[tower].id.to_string();
    let mut stream = StateStream::new("room", 1);
    let mut view = view_from(&full(&mut stream, &Scene::capture(&sim), 0));
    for (index, broken) in [Some(12), None, Some(31)].into_iter().enumerate() {
        sim.covers[tower].structure.as_mut().unwrap().gone = PartSet::from_indices(broken);
        let mut scene = Scene::capture(&sim);
        let message = frame(&mut stream, &mut scene, index as u64 + 1);
        let frame = frame_json(&mut view, &message);
        assert_same(
            &frame["updates"],
            &json!({"covers": {&cover_id: {"broken": broken.map(|part| vec![part])}}}),
            "only the optional field changes",
        );
    }
}

#[test]
fn snapshot_scratch_does_not_leak_updates_removals_or_events_into_the_next_frame() {
    let mut sim = room(MapId::Village, &one_player());
    let mut scene = Scene::capture(&sim);
    let mut stream = StateStream::new("room", 1);
    let full_message = full(&mut stream, &scene, 0);
    let mut view = view_from(&full_message);
    let mut mirror = StateMirror::default();
    mirror
        .apply_full(&baseline(&full_message), "room", 1)
        .unwrap();
    let removed = sim.tanks.pop().unwrap().id;
    sim.tanks.reverse(); // Frames still list records by ascending id.
    for tank in &mut sim.tanks {
        tank.hp -= 1.0;
    }
    sim.match_state.scores[0] = 2;
    scene.capture_from(&sim);
    let events: Vec<TimedEvent> = ["one", "two"]
        .into_iter()
        .enumerate()
        .map(|(index, label)| TimedEvent {
            event_id: index as u64 + 1,
            tick: 1.0,
            event: SimEvent {
                label: Some(label.into()),
                ..SimEvent::at(SimEventType::Notice, 0.0, 0.0)
            },
        })
        .collect();
    let body = stream.snapshot(&mut scene, 1, &events, &[]);
    let message = batch(1, 1, &[(1, body)]);
    let decoded = mirror.decode(&mut snapshot_batch(&message), true).unwrap();
    let ids: Vec<u32> = decoded.changed.iter().map(|change| change.id).collect();
    assert!(ids.windows(2).all(|pair| pair[0] < pair[1]));
    let changes = frame_json(&mut view, &message);
    assert_eq!(changes["removed"]["tanks"], json!([removed]));
    let labels: Vec<&Value> = changes["events"]
        .as_array()
        .unwrap()
        .iter()
        .map(|event| &event["event"]["label"])
        .collect();
    assert_eq!(labels, [&json!("one"), &json!("two")]);
    for tick in 2..5 {
        scene.capture_from(&sim);
        let message = frame(&mut stream, &mut scene, tick);
        assert_same(
            &frame_json(&mut view, &message),
            &json!({ "seq": tick, "tick": tick, "elapsed": sim.elapsed }),
            "unchanged frames contain no stale scratch data",
        );
    }
}

/// A scene the stream must diff record by record: `scene`'s records without what they
/// were written from.
fn unremembered(scene: &Scene) -> Scene {
    let mut copy = Scene::default();
    copy.entities.clone_from(&scene.entities);
    copy.elapsed = scene.elapsed;
    copy.match_record.clone_from(&scene.match_record);
    copy.map.clone_from(&scene.map);
    copy
}

#[test]
fn kept_cover_records_and_skipped_cover_diffs_match_a_full_capture_every_tick() {
    use sloppy_core::sim::physics::vector;
    for map in [MapId::Village, MapId::Superstress, MapId::Neighborhood] {
        let mut sim = room(map, &one_player());
        sim.start();
        // One stream captures into reused scenes, as the host does, and may keep cover
        // records and skip their diffs; the other diffs fresh captures in full.
        let mut kept = StateStream::new("room", 1);
        let mut reference = StateStream::new("room", 1);
        let first = Scene::capture(&sim);
        assert_eq!(full(&mut kept, &first, 0), full(&mut reference, &first, 0));
        let mut scene = Scene::default();
        let (mut damaged, mut destroyed, mut restored, mut moved) = (0, 0, 0, 0);
        let mut was_alive: Vec<bool> = sim.covers.iter().map(|cover| cover.alive).collect();
        let idle = BTreeMap::new();
        for tick in 1..=900u64 {
            if tick % 20 == 0 {
                // Damage on a schedule, partial and whole, with and without a point.
                let index = (tick as usize / 20 * 7) % sim.covers.len();
                let cover = &sim.covers[index];
                if cover.alive && cover.destructible {
                    let impact = (tick % 40 == 0)
                        .then(|| sloppy_core::sim::math::Point3::new(cover.x, 1.0, cover.z));
                    let amount = if tick % 60 == 0 { 10_000.0 } else { 30.0 };
                    sim.damage_cover(index, amount, 0, Team::Blue, None, impact);
                    damaged += 1;
                }
            }
            if tick % 45 == 0 {
                // Knock a movable cover about.
                let movable = sim.movable_covers.clone();
                if let Some(&index) = movable.get(tick as usize / 45 % movable.len().max(1)) {
                    let body = sim.covers[index].body;
                    if let Some(body) = sim.world.bodies.get_mut(body) {
                        body.apply_impulse(vector(40.0, 20.0, -30.0), true);
                        moved += 1;
                    }
                }
            }
            if tick == 600 {
                sim.reset(None);
                sim.start();
                was_alive = sim.covers.iter().map(|cover| cover.alive).collect();
            }
            sim.step_with(&idle);
            sim.events.clear();
            for (index, cover) in sim.covers.iter().enumerate() {
                match (was_alive.get(index), cover.alive) {
                    (Some(true), false) => destroyed += 1,
                    (Some(false), true) => restored += 1,
                    _ => {}
                }
            }
            was_alive = sim.covers.iter().map(|cover| cover.alive).collect();
            scene.capture_from(&sim);
            let fresh = Scene::capture(&sim);
            assert!(
                scene == fresh,
                "{map:?} tick {tick}: kept records are current"
            );
            let mut plain = unremembered(&fresh);
            let skipped = kept.snapshot(&mut scene, tick, &[], &[]);
            let whole = reference.snapshot(&mut plain, tick, &[], &[]);
            assert_eq!(skipped, whole, "{map:?} tick {tick}: the same frame");
        }
        assert!(
            damaged > 20 && destroyed > 5 && moved > 5,
            "{map:?}: {damaged} {destroyed} {moved}"
        );
        if map == MapId::Superstress {
            assert!(restored > 0, "the Scrap Yard rebuilds cover");
        }
    }
}
