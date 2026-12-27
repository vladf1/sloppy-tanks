//! A player away from a battle comes back to kept views ([`Presentation::keep_round`])
//! that show what views built afresh for the same state show ([`Presentation::reset`]),
//! whatever happened meanwhile. Seeded matches are played on, with blasts and tears of
//! their own, while one presentation is away; it then keeps its round while another
//! builds it again, and what the two would draw is compared.
//!
//! ```sh
//! cargo test -p sloppy-render --features stub-gpu --lib keep_round
//! ```

use std::collections::BTreeMap;
use std::future::Future;
use std::task::{Context, Poll, Waker};

use sloppy_core::sim::DamageCause;
use sloppy_core::sim::data::STEP;
use sloppy_core::sim::extra_levels::extra_level;
use sloppy_core::sim::level_rules::{single_player_rules, standard_rules};
use sloppy_core::sim::map_options::MapId;
use sloppy_core::sim::math::{Point3, Vec2};
use sloppy_core::sim::{Mine, Simulation, SimulationSetup, VehicleCommand};

use super::*;
use crate::gpu::RenderTarget;

const FRAME: f64 = 1.0 / 60.0;
/// Seconds of still frames after which piles have merged and pieces grown to size.
const SETTLE_SECONDS: f64 = 4.0;

fn ready<T>(future: impl Future<Output = T>) -> T {
    let mut future = std::pin::pin!(future);
    match future
        .as_mut()
        .poll(&mut Context::from_waker(Waker::noop()))
    {
        Poll::Ready(value) => value,
        Poll::Pending => panic!("the stub device answers at once"),
    }
}

fn presentation() -> Presentation {
    let target = RenderTarget::stub(640, 400);
    let renderer = ready(Renderer::new(target, String::new(), true)).expect("a stub renderer");
    Presentation::new(renderer, 7)
}

/// A view of a match, and the match.
struct Away {
    sim: Simulation,
    state: RenderState,
    view: Presentation,
}

impl Away {
    /// A match on `map` with its arena shown.
    fn new(map: MapId, seed: f64) -> Self {
        let rules = extra_level(map).map_or_else(standard_rules, single_player_rules);
        let setup = SimulationSetup {
            map_mode: Some(map),
            round: Some(3),
            ..SimulationSetup::default()
        };
        let mut sim = Simulation::new(seed, setup.merged(rules));
        let state = sim.render_state(None);
        sim.start();
        let mut view = presentation();
        view.build_scenery(&state.map_theme);
        view.reset(&state);
        Self { sim, state, view }
    }

    fn step(&mut self) {
        self.sim.step(VehicleCommand::idle(), true);
        self.sim.fill_render_state(&mut self.state, None);
    }

    /// Play `seconds` on screen, every frame and event shown.
    fn watch(&mut self, seconds: f64) {
        for _ in 0..(seconds / STEP) as usize {
            self.step();
            for event in std::mem::take(&mut self.sim.events) {
                self.view.event(&event, false);
            }
            self.view.update(&self.state, 1.0, FRAME, false);
        }
    }

    /// Play `seconds` unseen.
    fn miss(&mut self, seconds: f64) {
        for _ in 0..(seconds / STEP) as usize {
            self.step();
            self.sim.events.clear();
        }
    }

    fn blast(&mut self, at: Vec2) {
        let (id, team) = (self.sim.tanks[0].id, self.sim.tanks[0].team);
        let cause = DamageCause::Drum;
        self.sim.explode(at, 5.0, 400.0, id, team, None, cause);
    }

    fn covers(&self, kind: CoverKind) -> Vec<usize> {
        let covers = self.sim.covers.iter().enumerate();
        covers
            .filter(|(_, cover)| cover.kind == kind)
            .map(|(index, _)| index)
            .collect()
    }

    /// Come back to the state as it is now: the kept view must show, at once and once
    /// settled, what one built afresh shows, and must have built nothing it had.
    fn come_back(&mut self, what: &str) {
        let Self { state, view, .. } = self;
        let before: HashMap<u32, (InstanceId, u64)> = view
            .covers
            .iter()
            .map(|(&id, cover)| (id, (cover.instance, cover.marks)))
            .collect();
        assert!(view.keep_round(state), "{what}: the round is kept");
        assert!(view.branches.is_empty(), "{what}: no bough falls late");
        for cover in &state.covers {
            let (instance, marks) = before[&cover.id];
            if marks == look_print(cover) {
                assert_eq!(
                    view.covers[&cover.id].instance, instance,
                    "{what}: cover {} looks as it did and was not built again",
                    cover.id
                );
            }
        }
        let mut fresh = presentation();
        fresh.time = view.time;
        fresh.build_scenery(&state.map_theme);
        fresh.reset(state);
        let frames = [1, (SETTLE_SECONDS / FRAME) as usize];
        for (moment, frames) in ["at once", "settled"].into_iter().zip(frames) {
            for _ in 0..frames {
                let dt = if moment == "at once" { 0.0 } else { FRAME };
                view.update(state, 1.0, dt, false);
                fresh.update(state, 1.0, dt, false);
            }
            let settled = moment == "settled";
            let (kept, fresh) = (picture(view, settled), picture(&fresh, settled));
            for (id, shown) in &fresh {
                assert_eq!(
                    kept.get(id),
                    Some(shown),
                    "{what}, {moment}: {id} (kept, then fresh)"
                );
            }
            assert_eq!(
                kept.len(),
                fresh.len(),
                "{what}, {moment}: nothing left over"
            );
        }
        // A view built afresh drops again the boughs its trees lost before.
        for bough in fresh.branches.drain(..) {
            fresh.renderer.remove_model(bough.model);
        }
        // The same models, whole: every triangle of the arena's picture, from high above.
        let triangles = [&mut *view, &mut fresh].map(|view| {
            view.render(state, 1.0, 0.0, true).expect("a frame");
            // Dust blows by each view's own cosmetic randomness, a quad a puff.
            let dust = view.effects.systems.clone().stats().quarry_dust;
            view.renderer.stats().main_triangles - 2 * u64::from(dust)
        });
        assert_eq!(triangles[0], triangles[1], "{what}: as many triangles");
    }
}

/// Run `test` on every case, each on its own thread: the arenas are slow to build one
/// after another without optimization.
fn on_each<T: Send, const N: usize>(cases: [T; N], test: impl Fn(T) + Sync) {
    let test = &test;
    std::thread::scope(|scope| {
        for case in cases {
            scope.spawn(move || test(case));
        }
    });
}

/// Numbers as drawn, to a tenth of a millimetre (and no negative zero).
fn round(values: &[f32]) -> Vec<f32> {
    values
        .iter()
        .map(|value| (value * 1e4).round() / 1e4 + 0.0)
        .collect()
}

/// What instance `id` draws: whether it shows, and then where, how and which joints.
fn drawn(view: &Presentation, id: InstanceId) -> String {
    let state = view.renderer.instance_state(id).expect("a live instance");
    if !state.visible {
        return "hidden".into();
    }
    let joints: Vec<_> = state
        .overrides
        .iter()
        .map(|joint| joint.map(|pose| round(&pose.to_cols_array())))
        .collect();
    format!(
        "{:?} {:?} {:?} {:?} {joints:?}",
        round(&state.world.to_cols_array()),
        round(&[state.opacity]),
        round(&state.data),
        state.node_visible,
    )
}

/// Everything the entity views draw, by name. The pieces of a fallen cottage grow from
/// nothing in a view built afresh, and which of a pile's bodies have merged differs until
/// they are `settled`.
fn picture(view: &Presentation, settled: bool) -> BTreeMap<String, String> {
    let mut shown = BTreeMap::new();
    for (id, tank) in &view.tanks {
        let look = (tank.kind, tank.team, tank.human);
        let (hull, bar) = (drawn(view, tank.instance), drawn(view, tank.bar));
        shown.insert(format!("tank {id}"), format!("{look:?} {hull} bar {bar}"));
    }
    for (id, cover) in &view.covers {
        let state = view.renderer.instance_state(cover.instance);
        let state = state.expect("a live cover");
        let joint = |joint: usize| state.node_visible[joint];
        let visible = state.visible && cover.joint.is_none_or(joint);
        // A stump's boughs hide with its crown.
        let tree = cover.tree.as_ref().map(|tree| {
            let boughs: Vec<bool> = tree.branches.iter().map(|b| joint(b.joint)).collect();
            let crown = joint(tree.crown);
            let lean = state.overrides[tree.crown].map(|pose| pose.to_cols_array());
            (joint(tree.cut), crown.then_some((boughs, lean)))
        });
        let pose = (cover.movable && visible).then(|| round(&state.world.to_cols_array()));
        shown.insert(
            format!("cover {id}"),
            format!("{visible} look {:x} {tree:?} {pose:?}", cover.marks),
        );
    }
    for (id, fragment) in &view.fragments {
        let look = match &fragment.look {
            FragmentLook::Piece if !settled => {
                shown.insert(format!("fragment {id}"), "piece".into());
                continue;
            }
            FragmentLook::Piece => "piece".into(),
            FragmentLook::Wreck(kind, part) => format!("wreck {kind:?} {part:?}"),
            FragmentLook::Owned(_, bounds) => format!("owned {bounds:?}"),
            FragmentLook::Shared(_, key) => format!("shared {key:?}"),
        };
        let merged = view.piles.merged(*id);
        let drawn = if view.piles.tracks(*id) {
            let (position, rotation) = fragment.pose;
            let shown = view.renderer.instance_state(fragment.instance);
            let shown = shown.expect("a live fragment");
            assert_eq!(shown.visible, !merged, "drawn once: alone or in its pile");
            let pose = [position.to_array().to_vec(), rotation.to_array().to_vec()].concat();
            format!("{:?} {:?}", round(&pose), round(&[shown.opacity]))
        } else {
            drawn(view, fragment.instance)
        };
        shown.insert(format!("fragment {id}"), format!("{look} {drawn}"));
    }
    for (id, pickup) in &view.pickups {
        let parts = [pickup.base, pickup.gem, pickup.marker].map(|part| drawn(view, part));
        shown.insert(format!("pickup {id}"), parts.join(" "));
    }
    for (id, mine) in &view.mines {
        shown.insert(format!("mine {id}"), drawn(view, mine.instance));
    }
    let camera = view.rig.camera;
    for (name, value) in [
        ("eye", format!("{:?}", round(&camera.position.to_array()))),
        ("ring", drawn(view, view.player_ring)),
        ("spawn cue", drawn(view, view.pulse)),
        ("reticle", drawn(view, view.reticle.instance)),
        ("chimneys", format!("{:?}", view.chimneys)),
        (
            "supplies",
            view.supply_pieces
                .iter()
                .filter(|p| p.active)
                .count()
                .to_string(),
        ),
        ("effects", {
            let mut stats = view.effects.systems.clone().stats();
            if settled {
                // Each view's cosmetic randomness decides when dust blows.
                stats.instances -= stats.quarry_dust;
                stats.quarry_dust = 0;
            }
            format!("{stats:?}")
        }),
    ] {
        shown.insert(name.into(), value);
    }
    shown
}

#[test]
fn a_battle_missed_on_every_map_looks_as_if_built_afresh() {
    on_each(MapId::ALL, |map| {
        let mut away = Away::new(map, 4242.0);
        away.watch(3.0);
        // Long enough for tanks to die and respawn, and for what fell to settle.
        away.miss(if map == MapId::Village { 1.0 } else { 12.0 });
        away.come_back(&format!("{map:?}"));
    });
}

#[test]
fn structures_that_fell_broke_or_stood_up_again_unseen_look_so() {
    let arenas: [(MapId, &[CoverKind]); 4] = [
        (
            MapId::Village,
            &[
                CoverKind::House,
                CoverKind::Tree,
                CoverKind::Drum,
                CoverKind::Timber,
            ],
        ),
        (
            MapId::Neighborhood,
            &[CoverKind::House, CoverKind::Concrete, CoverKind::Tree],
        ),
        (MapId::Harbor, &[CoverKind::Cargo]),
        (MapId::Superstress, &[CoverKind::Tower]),
    ];
    on_each(arenas, |(map, kinds)| {
        let mut away = Away::new(map, 99.0);
        away.watch(0.5);
        let at = |away: &Away, cover: usize| {
            let c = &away.sim.covers[cover];
            Vec2::new(c.x + c.w / 2.0, c.z)
        };
        // Of each kind, one is seen damaged, then levelled unseen; another only broken
        // unseen.
        let mut targets = Vec::new();
        for &kind in kinds {
            let covers = away.covers(kind);
            assert!(!covers.is_empty(), "{map:?} has {kind:?}");
            targets.push((covers[0], covers[covers.len() / 2]));
        }
        for &(levelled, _) in &targets {
            away.blast(at(&away, levelled));
        }
        away.watch(0.7);
        for _ in 0..4 {
            for &(levelled, _) in &targets {
                away.sim.damage_every_part(levelled, 500.0, None);
                away.blast(at(&away, levelled));
            }
            away.miss(0.2);
        }
        for &(_, broken) in &targets {
            away.blast(at(&away, broken));
        }
        away.come_back(&format!("{map:?} still falling"));
        away.miss(9.0);
        let gone = away.state.covers.iter().any(|cover| !cover.alive);
        assert!(gone, "{map:?}: a cover fell");
        away.come_back(&format!("{map:?} piled up"));
        // Rebuilt in place, as the Scrap Yard's cover is.
        for cover in 0..away.sim.covers.len() {
            away.sim.restore_cover(cover);
        }
        away.miss(0.1);
        away.come_back(&format!("{map:?} standing again"));
    });
}

#[test]
fn tanks_supplies_and_mines_that_changed_unseen_look_so() {
    let mut away = Away::new(MapId::Village, 11.0);
    away.watch(5.0);
    let mine = |id: u32, x: f64| Mine {
        id,
        x,
        z: 3.0,
        owner: 1,
        owner_life: None,
        owner_fill_bot: false,
        damage: None,
        team: Team::Red,
        arm: 0.0,
        life: 30.0,
    };
    away.state.mines = vec![mine(90_001, 2.0), mine(90_002, 6.0)];
    away.view.update(&away.state, 1.0, FRAME, false);

    // The viewer died; an enemy was destroyed and one respawned elsewhere; one tank
    // changed vehicle, one team, one driver and name; one left and one joined.
    let state = &mut away.state;
    let viewer = state.viewer_id;
    let others: Vec<usize> = (0..state.tanks.len())
        .filter(|&index| state.tanks[index].id != viewer)
        .collect();
    let seat = state.tanks.iter().position(|tank| tank.id == viewer);
    let seat = seat.expect("the viewer's tank");
    state.tanks[seat].alive = false;
    state.tanks[others[0]].alive = false;
    let other = &mut state.tanks[others[1]];
    (other.kind, other.life) = (VehicleKind::Heavy, other.life + 1);
    other.position.x += 20.0;
    (other.previous.x, other.hp) = (other.position.x, other.max_hp / 3.0);
    let other = &mut state.tanks[others[2]];
    other.team = match other.team {
        Team::Blue => Team::Red,
        Team::Red => Team::Blue,
    };
    let other = &mut state.tanks[others[3]];
    (other.human, other.name) = (!other.human, "Another".into());
    let mut joined = state.tanks[others[4]].clone();
    (joined.id, joined.position.z) = (77, joined.position.z + 4.0);
    state.tanks.remove(others[4]);
    state.tanks.push(joined);
    // A supply was taken, another one restocked, a mine spent and another laid.
    let taken = !state.pickups[0].available;
    state.pickups[0].available = taken;
    state.pickups[0].cooldown = 4.0;
    state.mines = vec![mine(90_002, 6.0), mine(90_003, 9.0)];
    away.come_back("another roster");

    let state = &mut away.state;
    state.pickups[0].available = !taken;
    state.tanks[seat].alive = true;
    state.tanks[seat].position.x -= 12.0;
    state.tanks[seat].previous.x -= 12.0;
    state.mines.clear();
    away.come_back("the viewer respawned");

    // In first person the camera sits in the viewer's turret at once.
    let aim = away.state.tanks[seat].aim;
    away.view.rig.first_person.toggle(aim);
    away.view.update(&away.state, 1.0, 1.0, false);
    away.state.tanks[seat].position.x += 9.0;
    away.state.tanks[seat].previous.x += 9.0;
    away.state.tanks[seat].aim += 1.0;
    assert!(away.view.keep_round(&away.state));
    away.view.update(&away.state, 1.0, 0.0, false);
    let (eye, tank) = (away.view.rig.camera.position, &away.state.tanks[seat]);
    assert!(away.view.rig.in_first_person);
    assert!((f64::from(eye.x) - tank.position.x).abs() < 4.0, "{eye}");

    // Another player's seat: the bars' colours follow its team.
    away.view.rig.first_person.toggle(aim);
    let red = away.state.tanks.iter().find(|tank| tank.team == Team::Red);
    away.state.viewer_id = red.expect("a red tank").id;
    away.come_back("another seat");
}

/// Nothing that happened unseen plays out on the return, and what was playing when the
/// player left does not go on.
#[test]
fn a_return_starts_no_motion_and_leaves_none() {
    let mut away = Away::new(MapId::Village, 5.0);
    away.watch(8.0);
    let tree = away.covers(CoverKind::Tree)[0];
    let id = away.sim.covers[tree].id;
    away.view
        .covers
        .get_mut(&id)
        .unwrap()
        .tree
        .as_mut()
        .unwrap()
        .shudder = Some((Vec3::X, away.view.time));
    // A tree that lost its boughs unseen: they do not fall now.
    let cover = away.state.covers.iter_mut().find(|cover| cover.id == id);
    let cover = cover.unwrap();
    cover.hp = cover.max_hp * 0.2;
    // A board of a cottage that fell unseen lies there, rather than growing out of it.
    let board = 90_001;
    away.state.fragments.push(RenderFragment {
        id: board,
        life: 60.0,
        size: 1.0,
        shape: Some(FragmentShape::Panel),
        dimensions: Some(Point3::new(1.0, 0.1, 0.4)),
        source_kind: Some(CoverKind::House),
        ..RenderFragment::default()
    });
    assert!(away.view.keep_round(&away.state));
    away.view.update(&away.state, 1.0, 0.0, false);
    let view = &away.view;
    let board = view.fragments[&board].instance;
    let board = view.renderer.instance_state(board).unwrap().world;
    assert!(board.x_axis.length() > 0.9, "the board is full size");
    assert!(view.branches.is_empty(), "no bough falls");
    let tree = view.covers[&id].tree.as_ref().unwrap();
    assert!(tree.shudder.is_none(), "the crown stands still");
    assert!(
        tree.branches.iter().any(|bough| !bough.shown),
        "its boughs are gone"
    );
    assert!(view.supply_pieces.is_empty());
    assert_eq!(view.effects.systems.clone().stats().track_marks, 0);
    let speeds = view.tanks.values().filter_map(|tank| tank.motion.as_ref());
    for motion in speeds {
        assert_eq!(motion.suspension.pitch.angle, 0.0, "no lurch");
    }
}

#[test]
fn another_arena_is_not_kept() {
    let mut away = Away::new(MapId::Village, 3.0);
    away.watch(0.1);
    let shown: Vec<_> = away.view.tanks.keys().copied().collect();
    let harbor = Away::new(MapId::Harbor, 3.0).state;
    assert!(!away.view.keep_round(&harbor));
    let mut moved = away.state.clone();
    moved.covers[0].x += 1.0;
    assert!(!away.view.keep_round(&moved));
    let mut fewer = away.state.clone();
    fewer.covers.pop();
    assert!(!away.view.keep_round(&fewer));
    assert_eq!(
        away.view.tanks.len(),
        shown.len(),
        "the views are left alone"
    );
    away.view.begin_build(&harbor);
    assert!(!away.view.keep_round(&harbor), "nor one still being built");
}

#[test]
fn many_returns_hold_no_more_than_one() {
    let mut away = Away::new(MapId::Superstress, 8.0);
    away.watch(4.0);
    let mut held = Vec::new();
    for _ in 0..10 {
        assert!(away.view.keep_round(&away.state));
        away.view.render(&away.state, 1.0, 0.0, false).unwrap();
        let stats = away.view.renderer.stats();
        held.push((stats.models, stats.instances, stats.meshes, stats.gpu_bytes));
    }
    assert!(held.iter().all(|now| *now == held[0]), "{held:?}");
}
