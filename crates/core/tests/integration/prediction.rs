//! Own-hull prediction against the full host simulation. The host runs first and records
//! what a client would receive; then one predictor replays it the way the client does,
//! restarting from the host's hull at every snapshot (through its wire form and the
//! client's scene mirror) and driving the same commands ahead of it.
//!
//! A replay that continues from the predictor's own state is bit-exact. A restart lands
//! on a tick the predictor has already passed, so its contacts warm-start from a later
//! tick than the host's did: free driving and turning stay within 2 mm, and the moment
//! of hitting or turning against a wall within 3 cm.

use crate::support;

use std::collections::BTreeMap;

use sloppy_core::net::multiplayer_simulation::{MultiplayerOptions, create_multiplayer_simulation};
use sloppy_core::net::prediction::{
    HullContacts, HullState, Moved, MovingBody, TankPredictor, TankReach, top_speed,
};
use sloppy_core::net::scene_codec::{MirrorScene, Scene};
use sloppy_core::net::wire::WireReader;
use sloppy_core::sim::arena::CoverDef;
use sloppy_core::sim::map_options::MapId;
use sloppy_core::sim::math::{Point3, Vec2, angle_delta, distance};
use sloppy_core::sim::structure::PartSet;
use sloppy_core::sim::types::{
    CoverKind, PlayerAssignment, SimEventType, Team, VehicleCommand, VehicleKind,
};
use sloppy_core::sim::{RenderState, Simulation};
use support::{clear_arena, fire_at, place_tank, tank_index};

/// Prediction windows start every third tick: a sample of the snapshots, which arrive
/// every tick.
const SNAPSHOT_TICKS: usize = 3;
/// Ticks the client predicts past a snapshot at 100 ms and 200 ms round trips, about
/// the round trip plus the input margin.
const HORIZON_100_MS: usize = 9;
const HORIZON_200_MS: usize = 15;
/// Prediction errors below this are invisible; above it a window counts as diverged.
const VISIBLE_ERROR: f64 = 0.01;

/// One tick of the host as the viewer's client learns it.
struct HostTick {
    input: (f64, f64),
    hull: Option<HullState>,
    heading: f64,
    /// The scene after this tick, kept at snapshot ticks, with the bodies moving near the
    /// hull that the snapshot carries.
    scene: Option<RenderState>,
    bodies: Vec<MovingBody>,
    /// A blast near the viewer, or a hit on it, this tick.
    blast: bool,
    nearest_tank: f64,
}

fn player(id: &str, team: Team, slot: usize, kind: VehicleKind) -> PlayerAssignment {
    PlayerAssignment {
        player_id: id.into(),
        name: id.into(),
        team,
        slot,
        kind,
    }
}

/// A started room of `players`; `humans_only` leaves out the fill bots.
fn room(map: MapId, players: &[PlayerAssignment], humans_only: bool) -> Simulation {
    let mut sim = create_multiplayer_simulation(
        4242.0,
        players,
        MultiplayerOptions {
            map_mode: Some(map),
            humans_only: Some(humans_only),
            ..MultiplayerOptions::default()
        },
    )
    .unwrap();
    sim.start();
    sim
}

fn human_id(sim: &Simulation, name: &str) -> u32 {
    sim.tanks
        .iter()
        .find(|tank| tank.player_id.as_deref() == Some(name))
        .unwrap()
        .id
}

/// The scene through the wire and the client's mirror.
fn client_scene(sim: &Simulation, viewer: u32) -> RenderState {
    let mut bytes = Vec::new();
    Scene::capture(sim).write(&mut bytes);
    MirrorScene::read(&mut WireReader::new(&bytes))
        .unwrap()
        .render(viewer)
        .unwrap()
}

/// The viewer's hull through its wire form, which keeps its position bit for bit, its
/// velocity to a twentieth of a millimetre per second and its heading to 50 nanoradians.
fn client_hull(sim: &Simulation, viewer: u32, tick: u64) -> Option<HullState> {
    let hull = HullState::capture(sim, tank_index(sim, viewer), tick)?;
    let mut bytes = Vec::new();
    hull.write(None, &mut bytes);
    let read = HullState::read(&mut WireReader::new(&bytes), None, tick).unwrap();
    let apart = |a: Point3, b: Point3| {
        (a.x - b.x)
            .abs()
            .max((a.y - b.y).abs())
            .max((a.z - b.z).abs())
    };
    assert!(
        apart(read.position, hull.position) <= 5e-6,
        "{read:?} {hull:?}"
    );
    assert!(
        apart(read.velocity, hull.velocity) <= 5e-5,
        "{read:?} {hull:?}"
    );
    assert!(
        (read.heading - hull.heading).abs() <= 5e-8,
        "{read:?} {hull:?}"
    );
    assert_eq!(
        (read.tick, read.life, read.kind),
        (hull.tick, hull.life, hull.kind)
    );
    Some(read)
}

/// Replays repeat the host's turns exactly, so a window's heading error is no more than
/// the wire's rounding of the hull's heading (half of its tenth of a microradian).
const HEADING_ROUNDING: f64 = 5e-8 + 1e-12;

type Script = dyn Fn(u64) -> (f64, f64);

fn command((move_x, move_z): (f64, f64)) -> VehicleCommand {
    let mut command = VehicleCommand::idle();
    command.move_x = move_x;
    command.move_z = move_z;
    command
}

/// Steps the host with `commands` and records the tick as the viewer's client sees it.
fn record(
    sim: &mut Simulation,
    viewer: u32,
    tick: u64,
    commands: &BTreeMap<u32, VehicleCommand>,
) -> HostTick {
    sim.step_with(commands);
    let index = tank_index(sim, viewer);
    let tank = &sim.tanks[index];
    let at = sim.tank_position(tank).planar();
    let blast = sim.events.drain(..).any(|event| match event.kind {
        SimEventType::Explosion => distance(Vec2::new(event.x, event.z), at) < 8.0,
        SimEventType::Hurt | SimEventType::Death => event.id == Some(viewer),
        _ => false,
    });
    let tank = &sim.tanks[index];
    let nearest_tank = sim
        .tanks
        .iter()
        .filter(|other| other.id != viewer && other.alive)
        .map(|other| distance(sim.tank_position(other).planar(), at))
        .fold(f64::INFINITY, f64::min);
    let snapshot = (tick as usize).is_multiple_of(SNAPSHOT_TICKS);
    let mut bodies = Vec::new();
    if snapshot {
        MovingBody::capture_near(sim, index, &mut bodies);
    }
    HostTick {
        input: (commands[&viewer].move_x, commands[&viewer].move_z),
        hull: client_hull(sim, viewer, tick),
        heading: tank.heading,
        scene: snapshot.then(|| client_scene(sim, viewer)),
        bodies,
        blast,
        nearest_tank,
    }
}

/// Runs the host for `ticks` with the viewer following `script`.
fn host_run(sim: &mut Simulation, viewer: u32, script: &Script, ticks: u64) -> Vec<HostTick> {
    let mut run = vec![HostTick {
        input: (0.0, 0.0),
        hull: client_hull(sim, viewer, 0),
        heading: sim.tanks[tank_index(sim, viewer)].heading,
        scene: Some(client_scene(sim, viewer)),
        bodies: Vec::new(),
        blast: false,
        nearest_tank: f64::INFINITY,
    }];
    for tick in 1..=ticks {
        let commands = BTreeMap::from([(viewer, command(script(tick)))]);
        run.push(record(sim, viewer, tick, &commands));
    }
    run
}

/// The worst divergence of one prediction window, and what the host saw meanwhile.
#[derive(Clone, Copy, Debug)]
struct Window {
    distance: f64,
    heading: f64,
    blast: bool,
    /// Closest any other tank came to the viewer.
    nearest_tank: f64,
}

/// Replays `run` like a client: one predictor, restarted at every snapshot and driven
/// `horizon` ticks ahead. Windows that cross a death or respawn are left out.
fn client_replays(run: &[HostTick], horizon: usize) -> Vec<Window> {
    client_replays_with(run, horizon, true)
}

/// [`client_replays`], with the debris near the hull and the moving bodies' velocities in
/// the predicted world (as clients have them since protocol 5) or without.
fn client_replays_with(run: &[HostTick], horizon: usize, bodies: bool) -> Vec<Window> {
    let mut predictor = TankPredictor::default();
    let mut windows = Vec::new();
    for start in (0..run.len() - horizon).step_by(SNAPSHOT_TICKS) {
        let (Some(scene), Some(hull)) = (&run[start].scene, &run[start].hull) else {
            continue;
        };
        let ahead = &run[start + 1..=start + horizon];
        if ahead
            .iter()
            .any(|tick| tick.hull.is_none_or(|next| next.life != hull.life))
        {
            continue;
        }
        predictor.sync_scene(scene);
        if bodies {
            predictor.sync_bodies(scene, &run[start].bodies, hull.position);
        }
        predictor.reset(hull);
        let mut window = Window {
            distance: 0.0,
            heading: 0.0,
            blast: false,
            nearest_tank: f64::INFINITY,
        };
        for tick in ahead {
            predictor.step(tick.input.0, tick.input.1);
            let pose = predictor.pose().unwrap();
            let host = tick.hull.unwrap().position.planar();
            window.distance = window.distance.max(distance(pose.position.planar(), host));
            window.heading = window
                .heading
                .max(angle_delta(pose.heading, tick.heading).abs());
            window.blast |= tick.blast;
            window.nearest_tank = window.nearest_tank.min(tick.nearest_tank);
        }
        windows.push(window);
    }
    windows
}

fn worst(windows: &[Window]) -> (f64, f64) {
    windows
        .iter()
        .fold((0.0, 0.0), |(distance, heading), window| {
            (distance.max(window.distance), heading.max(window.heading))
        })
}

fn percentile(values: &mut [f64], fraction: f64) -> f64 {
    values.sort_by(f64::total_cmp);
    values[((values.len() - 1) as f64 * fraction).round() as usize]
}

/// Open floor at the centre: the viewer alone, every cover removed.
fn open_field(kind: VehicleKind) -> (Simulation, u32) {
    let mut sim = room(
        MapId::Village,
        &[player("alice", Team::Blue, 0, kind)],
        true,
    );
    let viewer = human_id(&sim, "alice");
    let index = tank_index(&sim, viewer);
    clear_arena(&mut sim, &[index]);
    place_tank(&mut sim, 0, 0.0, 0.0, Some(0.0));
    sim.world.step();
    (sim, viewer)
}

/// Forward, a held turn, a stop, reverse, a diagonal and turns in place, switching every
/// 20 to 45 ticks so snapshots land mid-acceleration, mid-turn and at rest.
fn driving(tick: u64) -> (f64, f64) {
    const PATTERN: [(f64, f64, u64); 8] = [
        (0.0, 1.0, 40),
        (1.0, 0.0, 31),
        (0.0, 0.0, 20),
        (0.0, -1.0, 35),
        (-0.6, 0.8, 44),
        (0.0, 0.0, 25),
        (-1.0, 0.0, 29),
        (0.0, 1.0, 25),
    ];
    let period: u64 = PATTERN.iter().map(|(_, _, ticks)| ticks).sum();
    let mut at = tick % period;
    for (move_x, move_z, ticks) in PATTERN {
        if at < ticks {
            return (move_x, move_z);
        }
        at -= ticks;
    }
    unreachable!()
}

/// A wandering route that keeps meeting houses, trees and walls.
fn wandering(tick: u64) -> (f64, f64) {
    let angle = (tick / 50) as f64 * 2.3;
    (angle.sin(), angle.cos())
}

#[test]
fn open_field_driving_and_turning_replay_exactly() {
    for kind in VehicleKind::PLAYABLE {
        let (mut sim, viewer) = open_field(kind);
        let run = host_run(&mut sim, viewer, &driving, 900);
        let (distance, heading) = worst(&client_replays(&run, HORIZON_200_MS));
        eprintln!("open field {kind:?}: {distance} m, {heading} rad");
        assert!(distance < 2e-3, "{kind:?} diverged {distance} m");
        assert!(heading <= HEADING_ROUNDING, "{kind:?} {heading}");
    }
}

/// Grinding into a wall head on, then sliding along it at an angle and backing off.
#[test]
fn driving_into_and_along_a_wall_replays_within_three_centimetres() {
    let (mut sim, viewer) = open_field(VehicleKind::Balanced);
    sim.add_cover(&CoverDef {
        kind: CoverKind::Concrete,
        x: 0.0,
        z: 8.0,
        w: 12.0,
        d: 1.0,
        h: 2.0,
        hp: f64::INFINITY,
        color: 0x888888,
        timber_join: None,
        timber_bays: None,
        house_plan: None,
    });
    sim.world.step();
    let script = |tick: u64| match tick {
        0..120 => (0.0, 1.0),
        120..240 => (0.5, 0.866),
        240..300 => (-0.3, 1.0),
        _ => (0.0, -1.0),
    };
    let run = host_run(&mut sim, viewer, &script, 360);
    let (distance, heading) = worst(&client_replays(&run, HORIZON_200_MS));
    eprintln!("wall: {distance} m, {heading} rad");
    assert!(distance < 0.03, "{distance}");
    assert!(heading <= HEADING_ROUNDING, "{heading}");
}

/// Running a thin tree and a lamp post down (`sim::ramming`): the client's hull goes
/// through them as the host's does, a few ticks before the host says they are down.
/// Without the rule in the predicted world its hull stopped at the tree and ended 1.85 m
/// from the host's. A lamp now replays exactly: its fallen pole lies under tracks in both
/// worlds. A tree leaves up to 5 cm: its falling trunk nudges the host's hull before the
/// client hears of it, as any breaking cover's pieces do.
#[test]
fn running_thin_cover_down_replays_within_a_hull_nudge() {
    let tree = CoverDef::new(CoverKind::Tree, 0.2, 8.0, 1.5, 1.5, 4.5, 80.0, 0x169f65);
    let lamp = CoverDef::new(
        CoverKind::Concrete,
        -0.2,
        8.0,
        0.375,
        0.375,
        3.5,
        40.0,
        0x2a3a2e,
    );
    for (name, def, limit) in [("lamp", lamp, 2e-3), ("tree", tree, 0.06)] {
        for kind in VehicleKind::PLAYABLE {
            let (mut sim, viewer) = open_field(kind);
            let cover = sim.add_cover(&def);
            sim.world.step();
            let run = host_run(&mut sim, viewer, &|_| (0.0, 1.0), 150);
            assert!(
                !sim.covers[cover].alive,
                "{kind:?} ran the {name} down on the host"
            );
            for horizon in [HORIZON_100_MS, HORIZON_200_MS] {
                let (distance, heading) = worst(&client_replays(&run, horizon));
                eprintln!("{name} {kind:?} at {horizon} ticks: {distance:.4} m, {heading} rad");
                assert!(
                    distance < limit,
                    "{kind:?} diverged {distance} m at the {name}"
                );
                assert!(heading <= HEADING_ROUNDING, "{kind:?} {heading}");
            }
        }
    }
}

#[test]
fn village_cover_replays_within_two_millimetres() {
    let mut sim = room(
        MapId::Village,
        &[player("alice", Team::Blue, 0, VehicleKind::Scout)],
        true,
    );
    let viewer = human_id(&sim, "alice");
    let run = host_run(&mut sim, viewer, &wandering, 3600);
    let (distance, heading) = worst(&client_replays(&run, HORIZON_200_MS));
    eprintln!("village: {distance} m, {heading} rad");
    assert!(distance < 2e-3, "{distance}");
    assert!(heading <= HEADING_ROUNDING, "{heading}");
}

/// The viewer rams a parked tank and pushes it, it drives back, then pivots away. The
/// predictor holds the other tank's replicated input, so pushes replay closely until
/// that input changes.
#[test]
fn the_predicted_hull_reports_the_tank_it_drives_into() {
    let mut sim = room(
        MapId::Village,
        &[
            player("alice", Team::Blue, 0, VehicleKind::Balanced),
            player("bob", Team::Red, 0, VehicleKind::Heavy),
        ],
        true,
    );
    let viewer = human_id(&sim, "alice");
    let bob = human_id(&sim, "bob");
    let (alice_index, bob_index) = (tank_index(&sim, viewer), tank_index(&sim, bob));
    clear_arena(&mut sim, &[alice_index, bob_index]);
    place_tank(&mut sim, 0, 0.0, 0.0, Some(0.0));
    place_tank(&mut sim, 1, 0.0, 6.0, Some(0.0));
    sim.world.step();
    let mut predictor = TankPredictor::default();
    predictor.sync_scene(&client_scene(&sim, viewer));
    predictor.reset(&client_hull(&sim, viewer, 0).unwrap());
    predictor.step(0.0, 0.0);
    assert_eq!(
        predictor.hull_contacts(),
        HullContacts::default(),
        "the ground does not count"
    );
    let mut touched = HullContacts::default();
    for _ in 0..90 {
        predictor.step(0.0, 1.0);
        touched.add(predictor.hull_contacts());
    }
    assert_eq!(
        touched,
        HullContacts {
            tank: true,
            ..HullContacts::default()
        }
    );
}

#[test]
fn pushing_another_tank_replays_until_its_input_changes() {
    let mut sim = room(
        MapId::Village,
        &[
            player("alice", Team::Blue, 0, VehicleKind::Balanced),
            player("bob", Team::Red, 0, VehicleKind::Heavy),
        ],
        true,
    );
    let viewer = human_id(&sim, "alice");
    let bob = human_id(&sim, "bob");
    let (alice_index, bob_index) = (tank_index(&sim, viewer), tank_index(&sim, bob));
    clear_arena(&mut sim, &[alice_index, bob_index]);
    place_tank(&mut sim, 0, 0.0, 0.0, Some(0.0));
    place_tank(&mut sim, 1, 0.0, 8.0, Some(0.0));
    sim.world.step();
    // Bob is parked for two seconds, then drives at alice, then turns away.
    let bob_input = |tick: u64| match tick {
        0..120 => (0.0, 0.0),
        120..200 => (0.0, -1.0),
        _ => (1.0, 0.0),
    };
    let mut run = Vec::new();
    for tick in 0..300 {
        let commands = BTreeMap::from([
            (viewer, command((0.0, 1.0))),
            (bob, command(bob_input(tick))),
        ]);
        run.push(record(&mut sim, viewer, tick, &commands));
    }
    // Bob's input changes at ticks 120 and 200; no client can see them coming.
    let changes = [120, 200];
    for (horizon, label) in [(HORIZON_100_MS, "100 ms"), (HORIZON_200_MS, "200 ms")] {
        let windows = client_replays(&run, horizon);
        let mut steady = Vec::new();
        let mut surprised = Vec::new();
        for (index, window) in windows.iter().enumerate() {
            if window.nearest_tank >= 6.0 {
                continue;
            }
            let start = index * SNAPSHOT_TICKS;
            let span = start + 1..=start + horizon;
            if changes.iter().any(|tick| span.contains(tick)) {
                surprised.push(window.distance);
            } else {
                steady.push(window.distance);
            }
        }
        let steady_max = percentile(&mut steady, 1.0);
        let steady_p95 = percentile(&mut steady, 0.95);
        let surprised_max = percentile(&mut surprised, 1.0);
        eprintln!(
            "bump at {label}: {} windows in contact p95 {steady_p95:.4} m, max {steady_max:.4} m; \
             {} across bob's input changes max {surprised_max:.3} m",
            steady.len(),
            surprised.len()
        );
        // A heavy tank pivoting against the hull is the worst case: chaotic contact
        // amplifies the replicated pose's rounding.
        assert!(steady_p95 < 0.05, "{label}: {steady_p95}");
        assert!(steady_max < 0.3, "{label}: {steady_max}");
        assert!(surprised_max < 1.5, "{label}: {surprised_max}");
    }
}

/// A full room of bots shooting at a wandering viewer: how often prediction misses, by
/// how much, and why.
#[test]
fn battle_divergence_comes_from_blasts_and_other_tanks() {
    let mut sim = room(
        MapId::Village,
        &[player("alice", Team::Blue, 0, VehicleKind::Balanced)],
        false,
    );
    let viewer = human_id(&sim, "alice");
    let run = host_run(&mut sim, viewer, &wandering, 3600);
    for (horizon, label) in [(HORIZON_100_MS, "100 ms"), (HORIZON_200_MS, "200 ms")] {
        let windows = client_replays(&run, horizon);
        let mut errors: Vec<f64> = windows.iter().map(|window| window.distance).collect();
        let p50 = percentile(&mut errors, 0.5);
        let p95 = percentile(&mut errors, 0.95);
        let max = percentile(&mut errors, 1.0);
        let diverged: Vec<&Window> = windows
            .iter()
            .filter(|window| window.distance > VISIBLE_ERROR)
            .collect();
        let blasts = diverged.iter().filter(|window| window.blast).count();
        let tanks = diverged
            .iter()
            .filter(|window| !window.blast && window.nearest_tank < 6.0)
            .count();
        let other = diverged.len() - blasts - tanks;
        eprintln!(
            "battle at {label}: {} windows, p50 {p50:.5} m, p95 {p95:.5} m, max {max:.3} m; \
             {} over {VISIBLE_ERROR} m: {blasts} blasts, {tanks} near tanks, {other} other",
            windows.len(),
            diverged.len()
        );
        // Everything the drive model covers replays exactly; misses need a cause.
        assert!(
            other <= diverged.len() / 4 + 1,
            "{other} unexplained misses"
        );
    }
}

/// What the client cannot foresee, sized: a rocket blast beside the hull, and timber the
/// hull is pushing against breaking under it. Each costs the windows that span it; after
/// it, the fresh timber fragments are in the predicted world with the velocities the
/// snapshots carry, so the hull shoves them aside as the host's does (without them it
/// drove through and was corrected by up to 20 cm).
#[test]
fn unseen_blasts_and_breaking_cover_cost_their_windows() {
    let timber = CoverDef {
        kind: CoverKind::Timber,
        x: 0.0,
        z: 6.0,
        w: 8.0,
        d: 0.6,
        h: 2.0,
        hp: 40.0,
        color: 0x8b5a2b,
        timber_join: None,
        timber_bays: None,
        house_plan: None,
    };
    // A wall's beams falling against the hull cost the windows of their fall as well; after
    // it the hull shoves them along, held to the host's loose-piece speed.
    for (event, label, later_bound) in [(60, "rocket blast", 0.05), (150, "timber breaking", 0.05)]
    {
        let (mut sim, viewer) = open_field(VehicleKind::Balanced);
        sim.add_cover(&timber);
        sim.world.step();
        let mut run = Vec::new();
        for tick in 0..240 {
            if tick == event {
                if label == "rocket blast" {
                    // Beside the hull, from an enemy, so it pushes and hurts.
                    let at = support::tank_xz(&sim, tank_index(&sim, viewer));
                    sim.explode(
                        Vec2::new(at.x + 1.5, at.z),
                        3.0,
                        5.0,
                        999,
                        Team::Red,
                        None,
                        sloppy_core::sim::types::DamageCause::Rocket,
                    );
                } else {
                    let index = sim
                        .covers
                        .iter()
                        .position(|cover| cover.kind == CoverKind::Timber)
                        .unwrap();
                    sim.damage_cover(index, 1000.0, 999, Team::Red, None, None);
                }
            }
            let commands = BTreeMap::from([(viewer, command((0.0, 1.0)))]);
            run.push(record(&mut sim, viewer, tick, &commands));
        }
        for (horizon, name) in [(HORIZON_100_MS, "100 ms"), (HORIZON_200_MS, "200 ms")] {
            let windows = client_replays(&run, horizon);
            let without: Vec<f64> = client_replays_with(&run, horizon, false)
                .iter()
                .map(|window| window.distance)
                .collect();
            let mut spanning = Vec::new();
            let mut others = Vec::new();
            for (index, window) in windows.iter().enumerate() {
                let start = index * SNAPSHOT_TICKS;
                if (start + 1..=start + horizon).contains(&(event as usize + 1)) {
                    spanning.push(window.distance);
                } else {
                    others.push(window.distance);
                }
            }
            let spanning_max = percentile(&mut spanning, 1.0);
            let others_max = percentile(&mut others, 1.0);
            let without_max = without
                .iter()
                .enumerate()
                .filter(|(index, _)| {
                    let start = index * SNAPSHOT_TICKS;
                    !(start + 1..=start + horizon).contains(&(event as usize + 1))
                })
                .map(|(_, distance)| *distance)
                .fold(0.0, f64::max);
            eprintln!(
                "{label} at {name}: {} windows spanning it, max {spanning_max:.3} m; others max \
                 {others_max:.4} m ({without_max:.3} m without the debris)",
                spanning.len()
            );
            assert!(
                spanning_max > VISIBLE_ERROR,
                "{label} should be unpredictable"
            );
            assert!(others_max < later_bound, "{label} {name}: {others_max}");
        }
    }
}

/// The worst divergence of windows the hull spends near something, with the predicted
/// world as clients have it and without debris or the moving bodies' velocities.
fn near_divergence(run: &[HostTick], horizon: usize, near: impl Fn(usize) -> bool) -> (f64, f64) {
    let worst = |bodies: bool| {
        client_replays_with(run, horizon, bodies)
            .iter()
            .enumerate()
            .filter(|(index, _)| near(index * SNAPSHOT_TICKS))
            .map(|(_, window)| window.distance)
            .fold(0.0, f64::max)
    };
    (worst(true), worst(false))
}

#[test]
fn pushing_a_drum_and_driving_into_a_wreck_replay_with_their_velocities() {
    // A drum 5 m ahead, shoved along for three seconds.
    let (mut sim, viewer) = open_field(VehicleKind::Heavy);
    sim.add_cover(&CoverDef {
        kind: CoverKind::Drum,
        x: 0.0,
        z: 5.0,
        w: 1.0,
        d: 1.0,
        h: 1.2,
        hp: f64::INFINITY,
        color: 0xaa3322,
        timber_join: None,
        timber_bays: None,
        house_plan: None,
    });
    sim.world.step();
    let run = host_run(&mut sim, viewer, &|_| (0.0, 1.0), 180);
    let (with, without) = near_divergence(&run, HORIZON_100_MS, |tick| tick > 20);
    eprintln!("drum: {with:.4} m, {without:.4} m without its velocity");
    assert!(
        with < 0.005 && without > 0.01,
        "drum {with} against {without}"
    );

    // Bob's tank is destroyed 7 m ahead; once its wreck has landed, alice drives into it.
    let mut sim = room(
        MapId::Village,
        &[
            player("alice", Team::Blue, 0, VehicleKind::Balanced),
            player("bob", Team::Red, 0, VehicleKind::Heavy),
        ],
        true,
    );
    let viewer = human_id(&sim, "alice");
    let bob = human_id(&sim, "bob");
    let (alice_index, bob_index) = (tank_index(&sim, viewer), tank_index(&sim, bob));
    clear_arena(&mut sim, &[alice_index, bob_index]);
    place_tank(&mut sim, 0, 0.0, 0.0, Some(0.0));
    place_tank(&mut sim, 1, 0.0, 7.0, Some(0.0));
    sim.world.step();
    let bob_index = tank_index(&sim, bob);
    // Past the spawn protection.
    sim.tanks[bob_index].protection = 0.0;
    sim.tanks[bob_index].shield = 0.0;
    sim.damage_tank(bob_index, 1000.0, viewer, Team::Blue, None, None);
    assert!(!sim.tanks[bob_index].alive);
    let mut run = host_run(&mut sim, viewer, &|_| (0.0, 0.0), 150);
    let from = support::tank_xz(&sim, tank_index(&sim, viewer));
    let hull = sim
        .fragments
        .iter()
        .find(|fragment| {
            matches!(
                fragment.part,
                Some(
                    sloppy_core::sim::types::WreckPart::Hull
                        | sloppy_core::sim::types::WreckPart::Intact
                )
            )
        })
        .map(|fragment| sim.body_translation(fragment.body).planar())
        .expect("the wreck has a hull");
    let toward = Vec2::new(hull.x - from.x, hull.z - from.z);
    let toward = (
        toward.x / distance(hull, from),
        toward.z / distance(hull, from),
    );
    for tick in 151..=330 {
        let commands = BTreeMap::from([(viewer, command(toward))]);
        run.push(record(&mut sim, viewer, tick, &commands));
    }
    let (with, without) = near_divergence(&run, HORIZON_100_MS, |tick| tick > 150);
    eprintln!("wreck: {with:.4} m, {without:.4} m without the debris");
    assert!(
        with < 0.1 && without > 0.2,
        "wreck {with} against {without}"
    );
}

#[test]
fn a_cottages_fallen_parts_stand_in_the_predicted_world_where_the_host_has_them() {
    // A cottage 9 m ahead whose walls are all shot out at once: its roof and floors
    // come down inside its footprint, and alice drives into them.
    let (mut sim, viewer) = open_field(VehicleKind::Heavy);
    let house = sim.add_cover(&CoverDef::house(0.0, 9.0, 7.0, 5.0, 4.9, 0xb87b4c));
    sim.world.step();
    let layout = sim.covers[house].structure.as_ref().unwrap().layout.clone();
    let walls = PartSet::from_indices(
        (0..layout.parts.len()).filter(|&index| layout.parts[index].grounded),
    );
    sim.break_structure(house, walls, PartSet::EMPTY, None, None);
    let mut run = host_run(&mut sim, viewer, &|_| (0.0, 0.0), 240);
    let settled = run.len() - 1;
    let scene = run[settled].scene.clone().expect("a snapshot");
    let hull = run[settled].hull.expect("alice's hull");
    let mut predictor = TankPredictor::default();
    predictor.sync_scene(&scene);
    predictor.sync_bodies(&scene, &run[settled].bodies, hull.position);
    let loose: Vec<_> = scene
        .fragments
        .iter()
        .filter(|fragment| fragment.structure_parts.is_some())
        // Within a hull's reach of the debris it keeps, by their bodies' origins.
        .filter(|fragment| distance(fragment.position.planar(), hull.position.planar()) < 12.0)
        .collect();
    assert!(loose.len() > 5, "the roof lies in pieces: {}", loose.len());
    for fragment in loose {
        let pose = predictor
            .body_pose(Moved::Fragment(fragment.id))
            .expect("a body for each loose part");
        assert!(distance(pose.position.planar(), fragment.position.planar()) < 1e-3);
    }
    // Driving into the pile, its pieces shoved about, the prediction stays close.
    for tick in 241..=450 {
        let commands = BTreeMap::from([(viewer, command((0.0, 1.0)))]);
        run.push(record(&mut sim, viewer, tick, &commands));
    }
    let (with, without) = near_divergence(&run, HORIZON_100_MS, |tick| tick > 240);
    eprintln!("cottage parts: {with:.4} m, {without:.4} m without them");
    assert!(with < 0.4, "cottage parts {with} against {without}");
}

#[test]
fn a_knocked_out_timber_passes_through_the_wall_in_the_predicted_world_as_on_the_host() {
    use sloppy_core::sim::structure_physics::passes_through;
    use sloppy_core::sim::timber_layout::TIMBER_HEALTH;
    // A timber wall 6 m ahead of alice; a shell knocks a beam out of its posts.
    let (mut sim, viewer) = open_field(VehicleKind::Heavy);
    let wall = sim.add_cover(&CoverDef::new(
        CoverKind::Timber,
        0.0,
        6.0,
        3.7,
        0.9,
        2.8,
        TIMBER_HEALTH,
        0xb47a49,
    ));
    sim.world.step();
    fire_at(
        &mut sim,
        Vec2::new(0.3, 3.0),
        Vec2::new(0.3, 20.0),
        1.0,
        sloppy_core::sim::Weapon::Standard,
    );
    let mut predictor = TankPredictor::default();
    let hull = Point3::new(0.0, 0.0, 0.0);
    // Each of the wall's fallen pieces: whether it passes through on the host, as the
    // wire carries it and in the predicted world.
    let predicted = |sim: &Simulation, predictor: &mut TankPredictor| {
        let scene = client_scene(sim, viewer);
        predictor.sync_scene(&scene);
        predictor.sync_bodies(&scene, &[], hull);
        sim.fragments
            .iter()
            .filter(|fragment| fragment.of_structure(wall))
            .map(|fragment| {
                let seen = scene
                    .fragments
                    .iter()
                    .find(|seen| seen.id == fragment.id)
                    .expect("replicated");
                let pose = predictor
                    .body_pose(Moved::Fragment(fragment.id))
                    .expect("in the predicted world");
                (
                    passes_through(&sim.world, fragment.body),
                    seen.passes_through,
                    pose.passes_through,
                )
            })
            .collect::<Vec<_>>()
    };
    let mut through = false;
    for _ in 0..60 {
        sim.step_with(&BTreeMap::from([(viewer, VehicleCommand::idle())]));
        let pieces = predicted(&sim, &mut predictor);
        for &(host, wire, client) in &pieces {
            assert_eq!((host, host), (wire, client), "replicated and predicted");
        }
        through |= pieces.iter().any(|&(host, ..)| host);
        if through && pieces.iter().all(|&(host, ..)| !host) {
            break;
        }
    }
    assert!(through, "the knocked-out beam passed through the wall");
    assert!(
        predicted(&sim, &mut predictor)
            .iter()
            .all(|&(.., client)| !client),
        "and meets it again, on the host and in the predicted world"
    );
}

/// Another tank this close (centre to centre, metres) may be touching the hull.
const TOUCHING_TANK: f64 = 6.0;

/// What a client's sync keeps of the other tanks: those its hull could come near within
/// `horizon` ticks and a quarter second more, as `HullPrediction` asks.
fn reach_for(hull: &HullState, horizon: usize) -> TankReach<'static> {
    TankReach {
        around: hull.position,
        near: 12.0,
        speed: top_speed(hull.kind, hull.speed > 0.0, hull.velocity),
        seconds: horizon as f64 / 60.0 + 0.25,
        held: &[],
    }
}

/// One prediction window replayed with every live tank in the predicted world and with
/// only those in reach.
#[derive(Clone, Copy, Debug)]
struct CulledWindow {
    /// The largest gap between the two predicted hulls (metres, or radians of heading).
    gap: f64,
    /// Each one's worst distance from the host's hull.
    full: f64,
    culled: f64,
    /// Closest another tank came to the viewer on the host.
    nearest_tank: f64,
}

/// Replays `run` twice like a client, with every live tank in the predicted world and with
/// only those in reach.
fn culled_against_full(run: &[HostTick], horizon: usize) -> Vec<CulledWindow> {
    let mut full = TankPredictor::default();
    let mut culled = TankPredictor::default();
    let mut windows = Vec::new();
    for start in (0..run.len() - horizon).step_by(SNAPSHOT_TICKS) {
        let (Some(scene), Some(hull)) = (&run[start].scene, &run[start].hull) else {
            continue;
        };
        let ahead = &run[start + 1..=start + horizon];
        if ahead
            .iter()
            .any(|tick| tick.hull.is_none_or(|next| next.life != hull.life))
        {
            continue;
        }
        full.sync_scene(scene);
        culled.sync_scene_ahead(scene, 0.0, Some(&reach_for(hull, horizon)));
        for predictor in [&mut full, &mut culled] {
            predictor.sync_bodies(scene, &run[start].bodies, hull.position);
            predictor.reset(hull);
        }
        let mut window = CulledWindow {
            gap: 0.0,
            full: 0.0,
            culled: 0.0,
            nearest_tank: f64::INFINITY,
        };
        for tick in ahead {
            full.step(tick.input.0, tick.input.1);
            culled.step(tick.input.0, tick.input.1);
            let (a, b) = (full.pose().unwrap(), culled.pose().unwrap());
            window.gap = window
                .gap
                .max(distance(a.position.planar(), b.position.planar()))
                .max((a.position.y - b.position.y).abs())
                .max(angle_delta(a.heading, b.heading).abs());
            let host = tick.hull.unwrap().position.planar();
            window.full = window.full.max(distance(a.position.planar(), host));
            window.culled = window.culled.max(distance(b.position.planar(), host));
            window.nearest_tank = window.nearest_tank.min(tick.nearest_tank);
            // Every tank the full world would draw in the present, the culled one has.
            full.tanks_near(10.0, |moved| {
                assert!(
                    culled.body_pose(moved).is_some(),
                    "{moved:?} came within 10 m of the hull but was left out"
                );
            });
        }
        windows.push(window);
    }
    windows
}

/// A full room of bots fighting around a wandering viewer. Away from other tanks the hull
/// predicted among only the tanks in reach is the hull predicted among all of them, bit
/// for bit. Pressed against another tank, the contact's solver order (which the bodies
/// that came and went before decide) makes the two differ by what contact amplifies from
/// rounding, which is no further from the host than the full world's prediction is.
#[test]
fn culling_far_tanks_leaves_the_predicted_hull_alone() {
    let mut sim = room(
        MapId::Village,
        &[player("alice", Team::Blue, 0, VehicleKind::Balanced)],
        false,
    );
    let viewer = human_id(&sim, "alice");
    let run = host_run(&mut sim, viewer, &wandering, 2400);
    for horizon in [HORIZON_100_MS, HORIZON_200_MS] {
        let windows = culled_against_full(&run, horizon);
        let (apart, touching): (Vec<CulledWindow>, Vec<CulledWindow>) = windows
            .iter()
            .partition(|window| window.nearest_tank >= TOUCHING_TANK);
        let worst = |windows: &[CulledWindow], of: fn(&CulledWindow) -> f64| {
            windows.iter().map(of).fold(0.0, f64::max)
        };
        let differing = touching.iter().filter(|window| window.gap > 0.0).count();
        eprintln!(
            "culled at {horizon} ticks: {} windows apart, worst gap {:e}; {} touching, \
             {differing} differ by up to {:.4} m; worst from the host: full {:.4} m, \
             culled {:.4} m",
            apart.len(),
            worst(&apart, |window| window.gap),
            touching.len(),
            worst(&touching, |window| window.gap),
            worst(&touching, |window| window.full),
            worst(&touching, |window| window.culled),
        );
        assert!(
            !touching.is_empty(),
            "the run brings tanks against the hull"
        );
        assert_eq!(worst(&apart, |window| window.gap), 0.0);
        assert!(
            worst(&touching, |window| window.culled)
                <= worst(&touching, |window| window.full) * 1.5 + 0.01
        );
    }
}

/// Alice and bob alone on open ground, `apart` metres apart along z, facing each other.
fn facing(apart: f64) -> (Simulation, u32, u32) {
    let mut sim = room(
        MapId::Village,
        &[
            player("alice", Team::Blue, 0, VehicleKind::Balanced),
            player("bob", Team::Red, 0, VehicleKind::Scout),
        ],
        true,
    );
    let viewer = human_id(&sim, "alice");
    let bob = human_id(&sim, "bob");
    let (alice_index, bob_index) = (tank_index(&sim, viewer), tank_index(&sim, bob));
    clear_arena(&mut sim, &[alice_index, bob_index]);
    place_tank(&mut sim, 0, 0.0, 0.0, Some(0.0));
    place_tank(&mut sim, 1, 0.0, apart, Some(std::f64::consts::PI));
    sim.world.step();
    (sim, viewer, bob)
}

#[test]
fn a_far_tank_stays_out_of_the_predicted_world() {
    let (sim, viewer, bob) = facing(45.0);
    let scene = client_scene(&sim, viewer);
    let hull = client_hull(&sim, viewer, 0).unwrap();
    let mut full = TankPredictor::default();
    full.sync_scene(&scene);
    let mut culled = TankPredictor::default();
    culled.sync_scene_ahead(&scene, 0.0, Some(&reach_for(&hull, HORIZON_200_MS)));
    assert!(full.body_pose(Moved::Tank(bob)).is_some());
    assert!(
        culled.body_pose(Moved::Tank(bob)).is_none(),
        "45 m away, bob cannot reach the hull before the next snapshot"
    );
    // Held (drawn from the predicted world), it stays wherever it is.
    let held = TankReach {
        held: &[bob],
        ..reach_for(&hull, HORIZON_200_MS)
    };
    culled.sync_scene_ahead(&scene, 0.0, Some(&held));
    assert!(culled.body_pose(Moved::Tank(bob)).is_some());
}

/// Two tanks driving head on into each other: the other one joins the predicted world
/// from the replicated scene well before the hull can meet it or draw it in the present,
/// and the hull then rams it as it would with every tank in the world.
#[test]
fn an_approaching_tank_joins_the_predicted_world_before_it_arrives() {
    let (mut sim, viewer, bob) = facing(60.0);
    let mut run = Vec::new();
    for tick in 0..240 {
        let commands = BTreeMap::from([(viewer, command((0.0, 1.0))), (bob, command((0.0, -1.0)))]);
        run.push(record(&mut sim, viewer, tick, &commands));
    }
    let mut culled = TankPredictor::default();
    let mut joined_at = None;
    for start in (0..run.len()).step_by(SNAPSHOT_TICKS) {
        let (Some(scene), Some(hull)) = (&run[start].scene, &run[start].hull) else {
            continue;
        };
        culled.sync_scene_ahead(scene, 0.0, Some(&reach_for(hull, HORIZON_200_MS)));
        if culled.body_pose(Moved::Tank(bob)).is_some() {
            joined_at.get_or_insert(run[start].nearest_tank);
        }
    }
    let joined_at = joined_at.expect("bob joined");
    eprintln!("bob joined {joined_at:.1} m away");
    assert!(joined_at > 12.0, "bob joined only {joined_at} m away");
    let windows = culled_against_full(&run, HORIZON_200_MS);
    assert!(
        windows
            .iter()
            .any(|window| window.nearest_tank < TOUCHING_TANK),
        "the tanks met"
    );
    let worst = |of: fn(&CulledWindow) -> f64| windows.iter().map(of).fold(0.0, f64::max);
    eprintln!(
        "head on: worst gap {:e}, from the host: full {:.4} m, culled {:.4} m",
        worst(|window| window.gap),
        worst(|window| window.full),
        worst(|window| window.culled)
    );
    assert!(worst(|window| window.culled) <= worst(|window| window.full) * 1.5 + 0.01);
}
