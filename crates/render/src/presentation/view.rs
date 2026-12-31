//! The browser presentation (`presentation.ts` `Presentation`): owns the
//! renderer and runtime effects, keeps one renderer instance per simulation
//! entity, and poses them from each frame's `RenderState`.

use std::collections::VecDeque;
use std::sync::Arc;

use glam::{BVec3, DMat4, DVec3, Mat4, Quat, Vec3};
use sloppy_core::geometry::math::smoothstep;
use sloppy_core::geometry::{Aabb, node_bounds};
use sloppy_core::models::{
    CoverShape, FLAG_CLOTH_NODE, HouseBuild, LOAD_SCALE, PALLET_HEIGHT, SUPPLY_SCALE, TreeShape,
    create_arena_floor, create_spawn_pads, flags_model, part, pickup_cube, pickup_signal,
    pickup_tile_offset, release_tank_models, structure_debris, tank_model, tree_branch_stage,
    tree_debris, tree_foliage, tree_part, wreck_brightness, wreck_model,
};
use sloppy_core::models::{SendaStand, senda_stand, stand_cover};
use sloppy_core::scene::Node;
use sloppy_core::sim::ammunition::AMMO_RESPAWN_SECONDS;
use sloppy_core::sim::crate_structure::crate_structure;
use sloppy_core::sim::data::{ARENA, LASER_DEFENSE, pickup, vehicle};
use sloppy_core::sim::debris_cleanup::debris_cleanup_progress;
use sloppy_core::sim::house_layout::HousePlan;
use sloppy_core::sim::render_state::{RenderCover, RenderFragment, RenderTank};
use sloppy_core::sim::senda_layout::is_street_tree;
use sloppy_core::sim::simulation::WreckView;
use sloppy_core::sim::simulation_rules::FRAGMENT_CAPACITY;
use sloppy_core::sim::structure::PartSet;
use sloppy_core::sim::structure::structural;
use sloppy_core::sim::tank_dimensions::{tank_hull, tank_visual_muzzle};
use sloppy_core::sim::timber_layout::TimberJoin;
use sloppy_core::sim::tower_structure::{LOWER_LEGS, tower_structure};
use sloppy_core::sim::tree_proportions::tree_proportions;
use sloppy_core::sim::veterancy::rank_index;
use sloppy_core::sim::{
    CoverKind, FragmentShape, MatchPhase, PickupKind, RenderState, SimEvent, SimEventType, Team,
    VehicleKind, Weapon, WreckPart,
};

use super::PRESENTATION_EFFECTS;
use super::aim_assist::AimAssist;
use super::aim_line::{AimLine, TouchAim};
use super::camera_rig::{CameraRig, ViewerPose};
use super::cottage_layouts::{CottageLayouts, DebrisSource};
use super::generated::{GeneratedTextures, SOIL_ROWS_PER_STEP};
use super::geometry_cache;
use super::house_rest::HousePiles;
use super::hud::{
    BAR_FADE_RATE, BarSight, BarTrail, TagPoint, approach, bar_scale, health_bar_state,
    name_tag_lift, protection_meters, spawn_pulse,
};
use super::model_catalog::{
    self, CoverModel, MoverPlacement, SceneryModel, SceneryMover, SceneryWater, TreeParts,
    cover_key,
};
use super::models::{self as own, joint};
use super::posing::{JointBasis, dvec3, euler_yxz, joint_world, lerp, quat, vec3};
use super::preparation::Preparation;
use super::shell_flight::GunPivot;
use super::suspension::{MotionInput, TankMotion, engine_shudder};
use super::theme::{
    SHADOW_BIAS, SHADOW_FILTER_RADIUS, SHADOW_MAP_SIZE, SHADOW_NORMAL_BIAS, SHADOW_RECEIVER_FLOOR,
    Theme, ThemeLook, theme_look,
};
use super::view_settings::{
    BAR_HEIGHT, CAMERA, CAMERA_FEEL, FEEDBACK, FIRST_PERSON, OVERHEAD_RETICLE_SCALE,
    PLAYER_BAR_HEIGHT, RETICLE_HEIGHT, TANK_FEEL,
};
use super::wreck_library::{SAMPLE_WRECK, age_materials, library_wrecks};
use crate::camera::PerspectiveCamera;
use crate::color::hex_to_linear;
use crate::effects::leaves::Crown as LeafCrown;
use crate::effects::pickups::{supply_turn, supply_wear};
use crate::effects::spawn_pad_decks::SpawnPadDecks;
use crate::effects::{CosmeticRandom, Effects};
use crate::fixed_hash::{HashMap, HashSet};
use crate::gpu::{
    Environment, Fog, InstanceId, Lifetime, ModelId, PendingModel, PrepareProgress, Renderer,
    SunShadow, WaterSettings,
};
use crate::relief::Relief;

mod build;
mod inspect;
#[cfg(all(test, feature = "stub-gpu"))]
mod keep_round_tests;

/// On touch, the player ring carries the sight's brief hit cue. Only its radius
/// changes, keeping the rim and paint just above the spawn pads.
const RING_HIT_SCALE: f32 = 1.12;

fn player_ring_scale(kind: VehicleKind, confirmed: bool, touch_overhead: bool) -> Vec3 {
    let mut radius = vehicle(kind).scale as f32;
    if confirmed && touch_overhead {
        radius *= RING_HIT_SCALE;
    }
    Vec3::new(radius, 1.0, radius)
}

/// The hit belongs to the viewer who received it. Events arrive before this
/// frame's camera update, so bind the cue to that tank's life at the first draw.
fn same_hit_viewer(bound: &mut Option<(u32, u32)>, viewer: Option<&RenderTank>) -> bool {
    let Some(tank) = viewer.filter(|tank| tank.alive && tank.human && !tank.bot) else {
        return false;
    };
    let current = (tank.id, tank.life);
    *bound.get_or_insert(current) == current
}

/// A dead tank's model hides; the live model rides this far below the body.
const TANK_MODEL_DROP: f64 = 0.4;
/// How far along from the hull's middle to its muzzle a gun turns up and down.
const TRUNNION: f64 = 0.4;
/// A tank takes a supply by driving over it: the load, already pressed down under
/// the hull's edge, bursts open under it. Its lid board pops off and two splinters
/// of it fly out from under the hull's side (`LOOSE_*`), land, hop once and lie
/// there until they fade; and `STOWED` pieces of its own stock (cans, a tube,
/// shells, a tool box) are tossed up from beside the hull, one `STOW_STAGGER`
/// seconds after the other, rising first and then over in an arc `STOW_ARC` metres
/// above the straight line, onto the tank's rear deck over `STOW_FLIGHT` seconds,
/// where they settle with a little bump and ride along until they fade
/// (`STOW_HOLD`, `PIECE_FADE`). The crushed grenade vents one puff of its smoke and
/// the hull dips as it rides over the drop (`COLLECT_ROCK`, rad/s). A pallet under
/// a hull is crushed by up to `PALLET_CRUSH` of its height and springs back once
/// the hull has passed. At most `MAX_SUPPLY_PIECES` pieces are out at once.
const COLLECT_ROCK: f64 = 0.3;
const PALLET_CRUSH: f64 = 0.7;
const STOWED: usize = 2;
const MAX_SUPPLY_PIECES: usize = 15;
const STOW_DELAY: f64 = 0.03;
const STOW_STAGGER: f64 = 0.09;
const STOW_ARC: f64 = 1.25;
const STOW_FLIGHT: f64 = 0.42;
const STOW_HOLD: f64 = 1.5;
/// How hard a stowed piece bumps as it lands (share of its height) and over how
/// long it settles.
const STOW_BUMP: f64 = 0.16;
const STOW_SETTLE: f64 = 0.18;
/// Where pieces stow: in the back of the turret, where crews strap their kit and
/// a bustle rack carries it (`STOW_BACK` of the way from the turret's pivot to
/// its rear, `STOW_ACROSS` of its width either side of its middle), riding round
/// with it, so the overhead camera sees them whichever way the hull faces; on a
/// vehicle with no turret to speak of, on its rear deck `DECK_END` metres in from
/// the hull's end, `STOW_ACROSS` of the hull's width either side. Either way each
/// rests on the highest surface under it.
const STOW_BACK: f64 = 0.62;
const STOW_ACROSS: f64 = 0.2;
const DECK_END: f64 = 0.45;
/// How far outside the hull's footprint pieces leave from, their height there, and
/// the stowed pieces' size against the load's.
const PIECE_MARGIN: f64 = 0.3;
const PIECE_RISE: f64 = 0.35;
const STOW_SCALE: f64 = 0.8;
/// The broken load's lid board and splinters: their launch speed out from the hull
/// and up, how far each splinter's bearing strays from the board's, their size
/// against the board, gravity, what the hop keeps of the landing speed (across,
/// up), how long they lie and how long any piece takes to fade.
const LOOSE_SPEED: [f64; 2] = [2.4, 4.6];
const SPLINTER_SPEED: [f64; 2] = [3.1, 3.8];
const SPLINTER_BEARING: f64 = 0.65;
const SPLINTER_SCALE: [f32; 3] = [0.75, 0.9, 0.22];
const LOOSE_GRAVITY: f64 = 9.8;
const LOOSE_HOP: [f64; 2] = [0.35, 0.22];
const LOOSE_HOLD: f64 = 2.2;
const PIECE_FADE: f64 = 0.4;
/// A tank driving onto a stocked crate presses it down under its hull before it is
/// close enough to take it: from when the crate's centre is `PRESS_REACH` outside
/// the hull's footprint until it is `PRESS_DEPTH` inside it, down to `PRESS_FLOOR`
/// of its height, bulging out by `PRESS_BULGE`.
const PRESS_REACH: f64 = 0.85;
const PRESS_DEPTH: f64 = 0.1;
const PRESS_FLOOR: f64 = 0.3;
const PRESS_BULGE: f64 = 0.12;
/// Tanks further than this from a crate (origin to its centre) cannot reach it.
const TANK_PRESS_RANGE: f32 = 5.5;
/// A restocked supply is dropped onto its fresh pallet from `RESTOCK_DROP` metres,
/// falling for `RESTOCK_FALL` seconds and squashing by `RESTOCK_SQUASH` as it lands.
const RESTOCK_DROP: f64 = 2.4;
const RESTOCK_FALL: f64 = 0.36;
const RESTOCK_SQUASH: f64 = 0.16;
/// An emptied pallet keeps one of its load's lid boards, band and code up, lying
/// on its deck (where, its turn and its size against the board thrown off), so a
/// player can read what will come back there.
const MARKER_AT: [f32; 2] = [0.1, 0.06];
const MARKER_TURN: f32 = 0.2;
const MARKER_SCALE: f32 = 1.55;
/// Felling boughs (`tree-debris.ts`). Their leaves catch the air: linear drag per
/// second slows the fall and the tumble. Landed, they lie until the debris cleanup
/// sinks them out of sight.
const MAX_BRANCHES: usize = 32;
const BRANCH_LIFETIME: f64 = 9.0;
const BRANCH_GRAVITY: f64 = 9.8;
const BRANCH_DRAG: f32 = 1.6;
const BRANCH_TUMBLE: f32 = 1.8;
const BRANCH_REST: f32 = 0.03;
/// A shell hit shudders a tree's crown about the top of its stump: peak lean
/// (rad), decay time (s), swing rate (rad/s), and when it is still again (s).
const TREE_SHUDDER: [f64; 4] = [0.04, 0.5, 9.0, 2.5];
/// How far from a tree's trunk a shell impact still counts as hitting it.
const TREE_HIT_REACH: f64 = 2.5;
/// Debris sinks by its height plus this margin while it fades.
const SINK_MARGIN: f32 = 0.03;
/// Seconds a collapsing cottage's loose boards, rafters and bricks take to grow to
/// their size from where the simulation starts them: they start beside the wall and
/// round the stack, and shown whole on the frame the cottage gave way, a board hung
/// across a window and the chimney burst into bricks before anything had moved.
const LOOSE_EMERGE: f64 = 0.25;
/// Milliseconds of a frame that marked covers may spend rebuilding their looks
/// before the rest wait for the next frame (one is always rebuilt).
const COVER_REBUILD_MS: f64 = 3.0;
/// An extra level's yard floor sits just above the ground plane, its outer apron
/// just below.
const CUSTOM_FLOOR_Y: f64 = 0.008;
const CUSTOM_OUTER_FLOOR_Y: f64 = -0.002;

const DEBRIS_SHAPES: [FragmentShape; 8] = [
    FragmentShape::Armor,
    FragmentShape::Wheel,
    FragmentShape::Track,
    FragmentShape::Shard,
    FragmentShape::Wood,
    FragmentShape::Panel,
    FragmentShape::DrumShell,
    FragmentShape::DrumLid,
];

#[cfg(target_arch = "wasm32")]
thread_local! {
    // Looked up once: the house preparation reads the clock after each step.
    static PERFORMANCE: Option<web_sys::Performance> =
        web_sys::window().and_then(|window| window.performance());
}

/// The page clock (`performance.now()`), in milliseconds.
#[cfg(target_arch = "wasm32")]
fn now_ms() -> f64 {
    PERFORMANCE.with(|performance| performance.as_ref().map_or(0.0, |p| p.now()))
}

/// Milliseconds since the process's first reading.
#[cfg(not(target_arch = "wasm32"))]
fn now_ms() -> f64 {
    static START: std::sync::OnceLock<std::time::Instant> = std::sync::OnceLock::new();
    START
        .get_or_init(std::time::Instant::now)
        .elapsed()
        .as_secs_f64()
        * 1000.0
}

/// World heights of the eight corners of `bounds` under `world`.
fn corner_heights(bounds: &Aabb, world: &Mat4) -> impl Iterator<Item = f32> {
    (0..8).map(move |i| {
        let corner = DVec3::select(
            BVec3::new(i & 1 != 0, i & 2 != 0, i & 4 != 0),
            bounds.max,
            bounds.min,
        );
        world.transform_point3(corner.as_vec3()).y
    })
}

/// Height of `bounds` under `world`, like `Box3.setFromObject` after a pose.
fn world_height(bounds: &Aabb, world: &Mat4) -> f32 {
    let (low, high) = corner_heights(bounds, world)
        .fold((f32::INFINITY, f32::NEG_INFINITY), |(low, high), y| {
            (low.min(y), high.max(y))
        });
    high - low
}

fn lowest(bounds: &Aabb, world: &Mat4) -> f32 {
    corner_heights(bounds, world).fold(f32::INFINITY, f32::min)
}

// ------------------------------------------------------------------ shared models

struct TankModel {
    model: ModelId,
    joints: usize,
    /// The turret's alternative liveries (none on the Humvee); a tank shows the one
    /// its id picks.
    liveries: [Option<usize>; part::LIVERIES.len()],
    hull: JointBasis,
    turret: JointBasis,
    barrel: JointBasis,
    track: JointBasis,
    muzzle_height: f64,
    /// Where the gun turns up and down, in the barrel's own frame.
    trunnion: Vec3,
    /// Where a collected supply's pieces land: two spots in the frame of the
    /// turret (or, without one, the hull) as `stow_on_turret` says.
    stow: [Vec3; 2],
    stow_on_turret: bool,
}

struct BarModel {
    model: ModelId,
    fills: [JointBasis; 3],
    trail: JointBasis,
    ranks: [usize; 3],
    shield: usize,
    shield_fill: JointBasis,
    spawn: JointBasis,
    spawn_fill: JointBasis,
}

/// A pickup kind's supply item, stocked on its pallet.
struct PickupModel {
    gem: ModelId,
}

/// What every supply drop shares: the bare pallet and its grenade in its scuffed
/// ground, each kind's piece a collection sends aboard (by `PickupKind::ALL`'s
/// order) and the board its broken load throws off.
struct PadModels {
    base: ModelId,
    parcels: Vec<BoundedModel>,
    board: BoundedModel,
}

struct MineModel {
    model: ModelId,
    light: usize,
}

struct BoundedModel {
    model: ModelId,
    bounds: Aabb,
}

struct ReticleModel {
    instance: InstanceId,
    ready: usize,
    reloading: usize,
    confirmed: usize,
}

/// Models shared by every round: built on first use and kept.
#[derive(Default)]
struct Library {
    tanks: HashMap<(VehicleKind, Team), TankModel>,
    bars: HashMap<own::BarStyle, BarModel>,
    viewer_team: Option<Team>,
    /// Both teams' vehicles leave the same wrecks; the instance says whose it was.
    wrecks: HashMap<(VehicleKind, WreckPart), BoundedModel>,
    pickups: HashMap<PickupKind, PickupModel>,
    mines: HashMap<Team, MineModel>,
    debris: HashMap<FragmentShape, BoundedModel>,
    pickup_pad: Option<PadModels>,
    /// Every wreck is built and the vehicles' source geometry released.
    complete: bool,
}

/// How far past the screen's edge (NDC) a name tag still counts as shown, so a name
/// slides off the edge rather than vanishing as its foot crosses it.
const TAG_SCREEN_MARGIN: f32 = 1.2;

/// A stowed piece `age` seconds after it left `from`: rising first and then over in
/// its arc onto the stowage spot (`deck`, the hull's turn), tumbling a little as it
/// flies and squaring up to land at `turn` against the hull, then settling with a
/// bump and riding there.
fn stowed_pose(
    from: Vec3,
    (deck, hull): (Vec3, Quat),
    half: f32,
    turn: f32,
    age: f64,
    scale: Vec3,
) -> Mat4 {
    let t = (age / STOW_FLIGHT).min(1.0);
    let to = deck + hull * Vec3::Y * half;
    // Across slowly at first, so it is up over the hull's side before it crosses.
    let run = smoothstep(t, 0.0, 1.0) as f32;
    let lift = (STOW_ARC * 4.0 * t * (1.0 - t)) as f32;
    let mut position = from.lerp(to, run);
    position.y = from.y + (to.y - from.y) * t as f32 + lift;
    let tumble = (1.0 - t) as f32;
    let rotation = hull
        * Quat::from_rotation_y(turn + 0.9 * tumble)
        * Quat::from_rotation_x(1.5 * tumble)
        * Quat::from_rotation_z(-0.6 * tumble);
    let settled = age - STOW_FLIGHT;
    let squash = if settled > 0.0 && settled < STOW_SETTLE * 3.0 {
        (STOW_BUMP
            * (-settled * 3.0 / STOW_SETTLE).exp()
            * (settled * std::f64::consts::TAU / STOW_SETTLE).cos()) as f32
    } else {
        0.0
    };
    // Squashed about its foot, so it stays on the deck.
    let size = scale * Vec3::new(1.0 + squash * 0.5, 1.0 - squash, 1.0 + squash * 0.5);
    Mat4::from_scale_rotation_translation(size, rotation, position - hull * Vec3::Y * half * squash)
}

/// A loose piece `age` seconds after it left `from` at `velocity`: flying and
/// flipping over by `flips` half turns, landing flat on the ground at its `half`
/// thickness, one low hop, then lying still.
fn loose_pose(
    from: Vec3,
    velocity: Vec3,
    scale: Vec3,
    half: f32,
    spin: f32,
    flips: f32,
    age: f64,
) -> Mat4 {
    let gravity = LOOSE_GRAVITY;
    let rise = f64::from(velocity.y);
    let drop = f64::from(from.y - half).max(0.0);
    let land = (rise + (rise * rise + 2.0 * gravity * drop).sqrt()) / gravity;
    let hop_rise = (rise - gravity * land).abs() * LOOSE_HOP[1];
    let hop = 2.0 * hop_rise / gravity;
    let across = Vec3::new(velocity.x, 0.0, velocity.z);
    let landed = from + across * land as f32;
    let position = if age < land {
        from + velocity * age as f32 - Vec3::Y * (0.5 * gravity * age * age) as f32
    } else {
        let a = age.min(land + hop) - land;
        let height = (hop_rise * a - 0.5 * gravity * a * a).max(0.0);
        landed.with_y(half) + across * (LOOSE_HOP[0] * a) as f32 + Vec3::Y * height as f32
    };
    let flight = (age / (land + hop)).min(1.0) as f32;
    let flip = std::f32::consts::PI * flips * (age / land).min(1.0) as f32;
    let heading = velocity.x.atan2(velocity.z);
    let rotation = Quat::from_rotation_y(heading + spin * flight) * Quat::from_rotation_x(flip);
    Mat4::from_scale_rotation_translation(scale, rotation, position)
}

fn joint_index(renderer: &Renderer, model: ModelId, name: &str) -> usize {
    renderer
        .model_node(model, name)
        .unwrap_or_else(|| panic!("model joint {name}"))
}

/// The top of whatever `node` (in `parent`'s frame, without its gun) has over
/// each of `spots` (x, z in the model's frame), found by dropping a ray onto its
/// triangles; `None` where nothing lies under a spot.
fn drop_onto<const N: usize>(node: &Node, parent: DMat4, spots: [[f64; 2]; N]) -> [Option<f64>; N] {
    let mut tops = [None::<f64>; N];
    let world = node.world_matrix(parent);
    let mut visit = |node: &Node, world: DMat4| {
        let Some(drawable) = &node.drawable else {
            return;
        };
        let mesh = &drawable.mesh;
        let point = |index: usize| {
            let [x, y, z] = mesh.positions[index];
            world.transform_point3(DVec3::new(f64::from(x), f64::from(y), f64::from(z)))
        };
        let count = mesh.positions.len();
        let triangles: Vec<[usize; 3]> = match &mesh.indices {
            Some(indices) => indices
                .as_chunks::<3>()
                .0
                .iter()
                .map(|t| t.map(|i| i as usize))
                .collect(),
            None => (0..count / 3)
                .map(|t| [3 * t, 3 * t + 1, 3 * t + 2])
                .collect(),
        };
        for [a, b, c] in triangles {
            let (a, b, c) = (point(a), point(b), point(c));
            let det = (b.z - c.z) * (a.x - c.x) + (c.x - b.x) * (a.z - c.z);
            if det.abs() < 1e-9 {
                continue;
            }
            for ([x, z], top) in spots.iter().zip(&mut tops) {
                // Barycentric weights of the spot in the triangle's plan.
                let wa = ((b.z - c.z) * (x - c.x) + (c.x - b.x) * (z - c.z)) / det;
                let wb = ((c.z - a.z) * (x - c.x) + (a.x - c.x) * (z - c.z)) / det;
                let wc = 1.0 - wa - wb;
                if wa >= 0.0 && wb >= 0.0 && wc >= 0.0 {
                    let y = wa * a.y + wb * b.y + wc * c.y;
                    *top = Some(top.map_or(y, |top: f64| top.max(y)));
                }
            }
        }
    };
    if node.drawable.is_some() {
        visit(node, world);
    }
    for child in node.children.iter().filter(|c| c.name != part::BARREL) {
        child.traverse(world, &mut visit);
    }
    tops
}

/// A vehicle's two stowage spots (see `STOW_BACK`) in the own frame of its turret,
/// or of its hull when the turret has nothing under them, and which.
fn stowage(source: &Node, kind: VehicleKind) -> ([Vec3; 2], bool) {
    let dimensions = tank_hull(kind);
    let back = -(tank_visual_muzzle(kind).z - dimensions.center.z).signum();
    if let Some((turret, parent)) = source.find_with_parent_world(part::TURRET, DMat4::IDENTITY) {
        let world = turret.world_matrix(parent);
        let pivot = world.w_axis.truncate();
        // The turret's reach behind its pivot and its width, without its gun.
        let (mut rear, mut low_x, mut high_x) = (0.0_f64, f64::MAX, f64::MIN);
        for child in turret.children.iter().filter(|c| c.name != part::BARREL) {
            child.traverse(world, &mut |node, world| {
                if let Some(drawable) = &node.drawable {
                    for &[x, y, z] in &drawable.mesh.positions {
                        let p = world.transform_point3(DVec3::new(
                            f64::from(x),
                            f64::from(y),
                            f64::from(z),
                        ));
                        rear = rear.max((p.z - pivot.z) * back);
                        low_x = low_x.min(p.x);
                        high_x = high_x.max(p.x);
                    }
                }
            });
        }
        let z = pivot.z + back * rear * STOW_BACK;
        let across = (high_x - low_x).max(0.0) * STOW_ACROSS;
        let spots = [[pivot.x - across, z], [pivot.x + across, z]];
        if let [Some(left), Some(right)] = drop_onto(turret, parent, spots) {
            let own = world.inverse();
            let spots = [(spots[0], left), (spots[1], right)]
                .map(|([x, z], y)| own.transform_point3(DVec3::new(x, y, z)).as_vec3());
            return (spots, true);
        }
    }
    let Some((hull, parent)) = source.find_with_parent_world(part::HULL, DMat4::IDENTITY) else {
        return ([Vec3::ZERO; 2], false);
    };
    let z = dimensions.center.z + back * (dimensions.size.z / 2.0 - DECK_END);
    let across = dimensions.size.x * STOW_ACROSS;
    let spots = [
        [dimensions.center.x - across, z],
        [dimensions.center.x + across, z],
    ];
    let top = dimensions.center.y + dimensions.size.y / 2.0;
    let tops = drop_onto(hull, parent, spots);
    let own = hull.world_matrix(parent).inverse();
    let spots = [0, 1].map(|i| {
        let [x, z] = spots[i];
        own.transform_point3(DVec3::new(x, tops[i].unwrap_or(top), z))
            .as_vec3()
    });
    (spots, false)
}

/// The point of `source`'s gun it is laid up and down about, behind its muzzle, in the
/// barrel's own frame.
fn trunnion(source: &Node) -> Vec3 {
    let world = |name| {
        let (node, parent) = source
            .find_with_parent_world(name, DMat4::IDENTITY)
            .expect("vehicle models have a gun");
        node.world_matrix(parent)
    };
    let muzzle = world(part::MUZZLE).w_axis.truncate();
    let point = DVec3::new(muzzle.x, muzzle.y, muzzle.z * TRUNNION);
    world(part::BARREL)
        .inverse()
        .transform_point3(point)
        .as_vec3()
}

fn basis(renderer: &Renderer, model: ModelId, source: &Node, name: &str) -> JointBasis {
    JointBasis::new(renderer.model_nodes(model), source, name)
        .unwrap_or_else(|| panic!("model joint {name}"))
}

impl Library {
    fn tank(&mut self, renderer: &mut Renderer, kind: VehicleKind, team: Team) -> &TankModel {
        self.tanks.entry((kind, team)).or_insert_with(|| {
            let source = tank_model(kind, team);
            let model = renderer.add_model(&source, Lifetime::Shared);
            let (stow, stow_on_turret) = stowage(&source, kind);
            TankModel {
                model,
                joints: renderer.model_nodes(model).len(),
                liveries: part::LIVERIES.map(|name| renderer.model_node(model, name)),
                hull: basis(renderer, model, &source, part::HULL),
                turret: basis(renderer, model, &source, part::TURRET),
                barrel: basis(renderer, model, &source, part::BARREL),
                track: basis(renderer, model, &source, part::TRACK_GROUP),
                muzzle_height: tank_visual_muzzle(kind).y,
                trunnion: trunnion(&source),
                stow,
                stow_on_turret,
            }
        })
    }

    fn bar(&mut self, renderer: &mut Renderer, team: Team) -> &BarModel {
        let style = own::BarStyle::new(team, self.viewer_team);
        self.bars.entry(style).or_insert_with(|| {
            let source = own::tank_bar(style);
            // Bars fade out behind cover.
            let model = renderer.add_fading_model(&source, Lifetime::Shared);
            BarModel {
                model,
                fills: joint::BAR_FILLS.map(|name| basis(renderer, model, &source, name)),
                trail: basis(renderer, model, &source, joint::BAR_TRAIL),
                ranks: joint::BAR_RANKS.map(|name| joint_index(renderer, model, name)),
                shield: joint_index(renderer, model, joint::BAR_SHIELD),
                shield_fill: basis(renderer, model, &source, joint::BAR_SHIELD_FILL),
                spawn: basis(renderer, model, &source, joint::BAR_SPAWN),
                spawn_fill: basis(renderer, model, &source, joint::BAR_SPAWN_FILL),
            }
        })
    }

    fn add_bar(&mut self, renderer: &mut Renderer, team: Team) -> InstanceId {
        let model = self.bar(renderer, team).model;
        let bar = renderer
            .add_instance(model, Mat4::IDENTITY, Lifetime::Round)
            .expect("bar model");
        renderer.set_reflected(bar, false);
        bar
    }

    fn wreck(
        &mut self,
        renderer: &mut Renderer,
        kind: VehicleKind,
        part: WreckPart,
    ) -> &BoundedModel {
        self.wrecks.entry((kind, part)).or_insert_with(|| {
            let mut source = (*wreck_model(kind, part)).clone();
            age_materials(&mut source);
            // Wreckage fades as it is cleared away.
            BoundedModel {
                model: renderer.add_fading_model(&source, Lifetime::Shared),
                bounds: node_bounds(&source, DMat4::IDENTITY),
            }
        })
    }

    fn pickup(&mut self, renderer: &mut Renderer, kind: PickupKind) -> &PickupModel {
        // First person sees through the supplies.
        self.pickups.entry(kind).or_insert_with(|| PickupModel {
            gem: renderer.add_fading_model(&pickup_cube(kind), Lifetime::Shared),
        })
    }

    fn mine(&mut self, renderer: &mut Renderer, team: Team) -> &MineModel {
        self.mines.entry(team).or_insert_with(|| {
            let model = renderer.add_model(&own::mine(team), Lifetime::Shared);
            MineModel {
                light: joint_index(renderer, model, joint::MINE_LIGHT),
                model,
            }
        })
    }

    fn debris(&mut self, renderer: &mut Renderer, shape: FragmentShape) -> &BoundedModel {
        self.debris.entry(shape).or_insert_with(|| {
            let source = own::debris_piece(shape);
            // Debris fades as it is cleared away.
            BoundedModel {
                model: renderer.add_fading_model(&source, Lifetime::Shared),
                bounds: node_bounds(&source, DMat4::IDENTITY),
            }
        })
    }

    /// The pallet every supply drop shares, the pieces a collection throws; instance
    /// data paints them by kind.
    fn pickup_pad(&mut self, renderer: &mut Renderer) -> &PadModels {
        self.pickup_pad.get_or_insert_with(|| {
            // The thrown pieces fade once they land.
            let mut bounded = |source: Node| BoundedModel {
                model: renderer.add_fading_model(&source, Lifetime::Shared),
                bounds: node_bounds(&source, DMat4::IDENTITY),
            };
            PadModels {
                parcels: PickupKind::ALL
                    .into_iter()
                    .map(|kind| bounded(own::pickup_parcel_model(kind)))
                    .collect(),
                board: bounded(own::pickup_board_model()),
                base: renderer.add_model(&own::pickup_base(), Lifetime::Shared),
            }
        })
    }
}

// ------------------------------------------------------------------ entity views

struct TankView {
    kind: VehicleKind,
    team: Team,
    human: bool,
    instance: InstanceId,
    bar: InstanceId,
    /// Whether the bar would show without cover in the way: the tank is alive and the
    /// view is not seated in it.
    bar_shown: bool,
    /// The bar's centre above the drawn hull.
    bar_anchor: Vec3,
    /// The bar's opacity, easing out behind cover and back in (0..1).
    bar_fade: f64,
    /// How far over the bar's centre a name tag sits, in the bar's units.
    tag_lift: f32,
    /// Where a name tag over the bar goes on screen, while the bar shows.
    tag: Option<TagPoint>,
    /// The pale chunk of hull the last hit took; `None` until the tank is drawn alive.
    trail: Option<BarTrail>,
    /// Drawn-pose motion (suspension, hit shove and flash, treads); `None` while
    /// destroyed, so a respawn starts level.
    motion: Option<TankMotion>,
    /// Joint overrides this frame (for the first-person eye).
    pose: Vec<Option<Mat4>>,
    world: Mat4,
}

struct BranchView {
    joint: usize,
    drop_stage: u32,
    /// Its index among the source crown's children.
    crown_child: usize,
    shown: bool,
}

/// A bough tree `cover` has just lost: its joint, and its index among the source
/// crown's children.
struct LostBough {
    cover: u32,
    joint: usize,
    crown_child: usize,
}

struct TreeView {
    crown: usize,
    cut: usize,
    branches: Vec<BranchView>,
    branch_stage: u32,
    /// The crown joint's authored transform, and the height it shudders about.
    crown_rest: Mat4,
    pivot: f32,
    /// What the crown sheds when hit or felled.
    leaves: LeafCrown,
    /// The horizontal axis and start time of the shudder from the last hit.
    shudder: Option<(Vec3, f64)>,
}

/// A fingerprint of what a structure shows: its broken parts, and a watchtower's struck
/// legs.
fn look_print(cover: &RenderCover) -> u64 {
    let print = cover
        .broken
        .0
        .iter()
        .fold(0xcbf2_9ce4_8422_2325, |print, &word| {
            (print ^ word).wrapping_mul(0x0100_0000_01b3)
        });
    let struck = LOWER_LEGS
        .into_iter()
        .enumerate()
        .filter(|&(_, leg)| cover.kind == CoverKind::Tower && cover.cracked.contains(leg))
        .fold(0u64, |bits, (corner, _)| bits | 1 << corner);
    (print ^ struck).wrapping_mul(0x0100_0000_01b3)
}

/// What of a cover stays the same all round, however it is hit, pushed, destroyed or
/// rebuilt: a view of the same site needs only its marks and pose brought up to date
/// ([`Presentation::keep_round`]).
#[derive(Clone, Copy, Debug, PartialEq)]
struct CoverSite {
    kind: CoverKind,
    color: u32,
    /// Its footprint as built: centre (x, z) and size (w, h, d).
    place: [f64; 5],
    timber_join: Option<TimberJoin>,
    house_plan: Option<HousePlan>,
    movable: bool,
}

impl CoverSite {
    fn of(cover: &RenderCover) -> Self {
        let built = Presentation::built_cover(cover);
        Self {
            kind: built.kind,
            color: built.color,
            place: [built.x, built.z, built.w, built.h, built.d],
            timber_join: built.timber_join,
            house_plan: built.house_plan,
            movable: built.motion.is_some(),
        }
    }
}

struct CoverView {
    site: CoverSite,
    instance: InstanceId,
    /// The cover's joint when it lives in the round's combined static-cover
    /// model (hidden instead of removed); `None` for its own instance.
    joint: Option<usize>,
    key: String,
    /// What a structure shows ([`look_print`]).
    marks: u64,
    movable: bool,
    scale: Vec3,
    world: Mat4,
    tree: Option<TreeView>,
}

/// A hit cover's new look being built over a few frames while its last one shows.
struct CoverLook {
    cover: u32,
    /// The look being built ([`look_print`]; the rest of a cover's look is fixed for
    /// the round).
    print: u64,
    phase: LookPhase,
}

/// Where a cover's new look has got to. Each phase is a step of its own: a model is
/// uploaded in a separate step from building it, so a slow device spreads the work
/// over frames instead of taking it in one.
enum LookPhase {
    /// Its model still to build.
    Unbuilt,
    /// A cottage's model, built a wall or roof slope a step.
    Building(Box<HouseBuild>),
    /// Ready to upload and show.
    Ready(CoverModel),
}

/// A cover look's model. Once uploaded, only the GPU keeps its meshes: the look's tree
/// is not kept (Wasm memory never shrinks, and a round's covers held tens of MB on the
/// CPU for nothing), save a tree's crown, whose boughs are shed as copies.
struct CoverModelEntry {
    model: ModelId,
    users: u32,
    /// A cover inside the combined static-cover model, which outlives it.
    combined: bool,
    /// Where the model was built; other covers sharing it are offset from here.
    origin: DVec3,
    /// The model root's transform and scale where it was built.
    rest: DMat4,
    scale: DVec3,
    /// A tree's crown ([`tree_part::CROWN`]): its boughs fall as copies of its children.
    crown: Option<Node>,
    tree: Option<TreeParts>,
}

impl CoverModelEntry {
    /// What a look's entry keeps of its model's tree `root`.
    fn kept(
        model: ModelId,
        combined: bool,
        origin: DVec3,
        root: &Node,
        tree: Option<TreeParts>,
    ) -> Self {
        Self {
            model,
            users: 1,
            combined,
            origin,
            rest: root.local_matrix(),
            scale: root.scale,
            crown: tree
                .as_ref()
                .and_then(|_| root.find(tree_part::CROWN))
                .cloned(),
            tree,
        }
    }
}

enum FragmentLook {
    Piece,
    Wreck(VehicleKind, WreckPart),
    Owned(ModelId, Aabb),
    /// A shared structure debris model ([`shared_debris_key`]), which every fragment
    /// of its look shares while any shows it.
    Shared(Aabb, SharedDebrisKey),
}

/// A structure debris look shared by every fragment that looks the same
/// ([`shared_debris_key`]), with the parts' model tree the piles merge while
/// fragments show it. A look built ahead, or one no fragment shows any more, keeps no
/// tree (a harbor's crate looks held 3 MB of meshes on the CPU for the round): the
/// piles draw its parts again when they merge them.
struct SharedDebris {
    look: BoundedModel,
    node: Option<Node>,
    /// The fragments showing it.
    users: usize,
    /// Built ahead (a crate's walls, lid and landing pieces): kept for the round.
    ahead: bool,
}

/// A falling watchtower's landing looks still to cut, and those cut: the bodies its frame
/// breaks into when it lands (`Structure::landing`, no random draw), drawn while it
/// falls rather than all on the frame it lands (27 of them took 4 ms natively). Only the
/// model trees are cut ahead: each is registered with the GPU on the frame its body
/// appears, as before, so nothing is drawn or uploaded any sooner. The trees go with the
/// falling body: once it lands it is gone (broken up) or rests whole, and a round's reset
/// drops them too. A tower's are several MB natively, held for the seconds it falls.
#[derive(Default)]
struct LandingLooks {
    /// The falling body each is for, its tower's shape and the landing body's parts.
    queued: VecDeque<(u32, CoverShape, PartSet)>,
    cut: HashMap<SharedDebrisKey, (u32, Node)>,
    /// Each watchtower's broken parts as of the last frame: a body of parts that stood
    /// then has just come down and has its landing ahead of it, while the bodies a
    /// landing breaks a frame into have landed already.
    broken: Vec<(u32, PartSet)>,
}

/// The time (ms) a frame may spend cutting landing looks ahead: one look at least.
const LANDING_LOOKS_MS: f64 = 0.5;

/// How many shared debris looks no fragment shows any more are kept for the next
/// fragment that looks the same; older ones are released. A Scrap Yard that keeps
/// felling and rebuilding towers otherwise kept a model for every way one came down.
const IDLE_SHARED_DEBRIS: usize = 12;

/// The key a structure's fallen parts' look is shared under for the round: a crate's
/// (by its size and paint) or a watchtower's (by its cabin's paint) parts look alike on
/// every one of its kind, so one model serves every fragment wearing them and is built
/// ahead, a look a frame, before anything breaks. A cottage's and a timber wall's are
/// their own. Building a collapse's pieces on the frame it fell cost a weak device tens
/// of milliseconds.
fn shared_debris_key(shape: &CoverShape, parts: &PartSet) -> Option<SharedDebrisKey> {
    matches!(shape.kind, CoverKind::Cargo | CoverKind::Tower).then(|| SharedDebrisKey {
        kind: shape.kind,
        size: [shape.w, shape.d, shape.h].map(f64::to_bits),
        color: shape.color,
        parts: *parts,
    })
}

/// [`shared_debris_key`]: the structure's kind, size (`w`, `d`, `h` as bits) and paint,
/// and the parts.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
struct SharedDebrisKey {
    kind: CoverKind,
    size: [u64; 3],
    color: u32,
    parts: PartSet,
}

struct FragmentView {
    instance: InstanceId,
    look: FragmentLook,
    sink: Option<f32>,
    /// It fades while it sinks; a felled crown only sinks, so its alpha-tested
    /// foliage never turns into a blended sheet.
    fades: bool,
    /// The body's last pose, to find where a shell struck the piece.
    pose: (Vec3, Quat),
    /// When a cottage's loose board, rafter or brick was first shown (presentation
    /// seconds), for it to grow out of the falling wreck ([`LOOSE_EMERGE`]); None
    /// for every other piece.
    emerges_from: Option<f64>,
    /// The colour a piece's tint was last set from, which a fragment keeps for life:
    /// set again only when it differs.
    tint: Option<u32>,
}

struct PickupView {
    base: InstanceId,
    gem: InstanceId,
    /// The lid board left on the emptied pallet, and where it lies on the deck.
    marker: InstanceId,
    marker_rest: Mat4,
    /// Where the pallet and the item on it stand at rest.
    ground: Mat4,
    rest: Mat4,
    /// Whether the views show the supply stocked (None: not yet set), when it was
    /// last restocked (for the drop onto its pallet) and whether the item is posed
    /// away from rest (dropping or pressed under a hull).
    shown: Option<bool>,
    restocked: f64,
    posed: bool,
    /// How far a hull has crushed the pallet (0..1), as last posed.
    crush: f32,
    /// How far the supply has restocked (0..1, 1 while stocked).
    progress: f32,
}

struct MineView {
    instance: InstanceId,
    light: usize,
}

/// A piece of a collected supply: one of its stock tossed aboard the tank that
/// took it, or a board of its broken load thrown loose.
struct SupplyPiece {
    instance: InstanceId,
    model: ModelId,
    /// When it left the load (view time) and where from.
    start: f64,
    from: Vec3,
    flight: PieceFlight,
    /// Whether it is out (else it waits, hidden, to be thrown again).
    active: bool,
}

#[derive(Clone, Copy)]
enum PieceFlight {
    /// Tossed onto stowage spot `slot` of tank `tank`: its half height and its
    /// turn against the turret or hull once stowed (rad).
    Stow {
        tank: u32,
        slot: usize,
        half: f32,
        turn: f32,
    },
    /// Thrown loose: its launch velocity, its scale, the half thickness it rests
    /// on, its spin about the vertical over the flight (rad) and the half turns it
    /// flips over before it lands.
    Loose {
        velocity: Vec3,
        scale: Vec3,
        half: f32,
        spin: f32,
        flips: f32,
    },
}

struct FallingBranch {
    model: ModelId,
    instance: InstanceId,
    bounds: Aabb,
    position: Vec3,
    rotation: Quat,
    scale: Vec3,
    velocity: Vec3,
    spin: Vec3,
    life: f64,
    landed: bool,
    resting_y: f32,
    /// How far it sinks to leave sight once landed.
    sink: f32,
}

/// A round's covers being added, in `cover_order`, and the models of the combined
/// models' covers built so far. A combined cover that changes its look later moves out
/// to its own model.
///
/// The static covers join two combined models, each registered once its covers are
/// built: first those with a look of their own (a Neighborhood's houses), then those
/// sharing looks (its yard walls). Registering merges a model's covers into copies the
/// size of all of them at once, and the second's copies then fit where the first's
/// were freed: as one model, the round's covers held the Wasm heap's peak several MB
/// higher for good. Each costs a draw per material it shows.
struct CoverPlan {
    /// The static covers, by index into the round's covers: each combined model's in
    /// turn.
    combined: Vec<usize>,
    /// Where each combined model's covers end in `combined`, the first's first.
    ends: VecDeque<usize>,
    /// The rest, each its own instance, added after the combined models.
    own: Vec<usize>,
    /// The next combined model's root and its covers built so far.
    root: Node,
    built: Vec<BuiltCover>,
    /// How many of `combined` are built, the models registered included.
    done: usize,
    /// The looks ([`cover_key`]) several of the static covers share, each built once:
    /// the covers showing it stand in copies of one tree, sharing its meshes.
    looks: HashMap<String, SharedLook>,
}

/// A cover built into a combined model's tree: its index into the round's covers and,
/// for a tree, its parts and crown ([`CoverModelEntry::crown`]).
struct BuiltCover {
    index: usize,
    tree: Option<TreeParts>,
    crown: Option<Node>,
}

/// A look several static covers share ([`CoverPlan::looks`]).
enum SharedLook {
    /// None of its `covers` built yet.
    Unbuilt { covers: usize },
    /// Built for its first cover, which stands at `origin`, `left` covers still to
    /// build: they join their combined model with copies of `root` (boxed: a `Node` is
    /// far larger than the other looks' records).
    Merged {
        left: usize,
        root: Box<Node>,
        origin: DVec3,
    },
    /// Too large to merge: its covers are instances of its own model, as movable
    /// covers are.
    Instanced,
}

impl CoverPlan {
    fn of(covers: &[RenderCover]) -> Self {
        let (statics, own) = model_catalog::cover_order(covers);
        let mut looks: HashMap<String, SharedLook> = HashMap::default();
        for &index in &statics {
            let look = looks
                .entry(cover_key(&covers[index]))
                .or_insert(SharedLook::Unbuilt { covers: 0 });
            if let SharedLook::Unbuilt { covers } = look {
                *covers += 1;
            }
        }
        looks.retain(|_, look| matches!(look, SharedLook::Unbuilt { covers } if *covers > 1));
        let (mut combined, shared): (Vec<usize>, Vec<usize>) = statics
            .into_iter()
            .partition(|&index| !looks.contains_key(&cover_key(&covers[index])));
        // A model of one cover is not worth one of its own.
        let ends = if combined.len() < 2 || shared.len() < 2 {
            VecDeque::from([combined.len() + shared.len()])
        } else {
            VecDeque::from([combined.len(), combined.len() + shared.len()])
        };
        combined.extend(shared);
        Self {
            built: Vec::new(),
            combined,
            ends,
            own,
            root: Node::group("static-covers"),
            done: 0,
            looks,
        }
    }

    /// The next combined model's tree and covers, once all of them are built, leaving
    /// the plan ready for the model after it.
    fn take_model(&mut self) -> Option<(Node, Vec<BuiltCover>)> {
        if self.ends.front() != Some(&self.done) {
            return None;
        }
        self.ends.pop_front();
        let root = std::mem::replace(&mut self.root, Node::group("static-covers"));
        Some((root, std::mem::take(&mut self.built)))
    }

    /// The model static cover `cover` of look `key` joins its combined model with when
    /// another cover built its look: a copy of that tree, moved to `cover`'s footprint
    /// (a look shows the same wherever it stands, as instances of one model showed
    /// it). The last cover to show it takes the tree itself.
    fn shared_look(&mut self, key: &str, cover: &RenderCover) -> Option<Node> {
        let SharedLook::Merged { left, root, origin } = self.looks.get_mut(key)? else {
            return None;
        };
        *left -= 1;
        let offset = DVec3::new(cover.x, 0.0, cover.z) - *origin;
        let mut model = if *left == 0 {
            match self.looks.remove(key) {
                Some(SharedLook::Merged { root, .. }) => *root,
                _ => unreachable!("looked up"),
            }
        } else {
            (**root).clone()
        };
        model.position += offset;
        Some(model)
    }

    /// Whether look `key` is too large to merge, its covers instances of its model.
    fn instanced_look(&self, key: &str) -> bool {
        matches!(self.looks.get(key), Some(SharedLook::Instanced))
    }

    /// Settle what the other static covers of `cover`'s look `key` show now that
    /// `model` is built for it: copies of it in their combined model, unless it is too
    /// large to merge ([`MAX_MERGED_LOOK_VERTICES`]). False if it is: then `cover` too
    /// is an instance of its own model.
    fn keep_look(&mut self, key: &str, cover: &RenderCover, model: &Node) -> bool {
        let Some(look) = self.looks.get_mut(key) else {
            return true;
        };
        let SharedLook::Unbuilt { covers } = *look else {
            return true;
        };
        *look = if node_vertices(model) > MAX_MERGED_LOOK_VERTICES {
            SharedLook::Instanced
        } else {
            SharedLook::Merged {
                left: covers - 1,
                root: Box::new(model.clone()),
                origin: DVec3::new(cover.x, 0.0, cover.z),
            }
        };
        matches!(look, SharedLook::Merged { .. })
    }
}

/// The most vertices a look several static covers share has to join their combined
/// model: a larger one (a watchtower, a village's long fieldstone wall) stays one model
/// drawn instanced, which merging would copy whole for each cover, onto the GPU and,
/// while registering, into the Wasm heap. The Neighborhood's yard walls have 120-740.
const MAX_MERGED_LOOK_VERTICES: usize = 2048;

/// The vertices of a model tree's drawables.
fn node_vertices(node: &Node) -> usize {
    node.drawable
        .as_ref()
        .map_or(0, |drawable| drawable.mesh.positions.len())
        + node.children.iter().map(node_vertices).sum::<usize>()
}

/// A theme's scenery model whose static parts are batched for upload
/// ([`Presentation::prepare_scenery`]) but not uploaded yet.
struct PendingScenery {
    key: &'static str,
    model: SceneryModel,
    statics: PendingModel,
}

struct SceneryView {
    /// The live core scenery that `update(time)` animates.
    scenery: sloppy_core::models::Scenery,
    statics: InstanceId,
    /// Animated parts and their instances.
    movers: Vec<(InstanceId, MoverPlacement)>,
    water: Option<WaterSettings>,
    /// The village chimney smoke model and its instance.
    smoke: Option<(ModelId, InstanceId)>,
}

/// The team flags (`flags_model`: instanced poles and cloth) and the one arena
/// breeze that ripples them.
struct Flags {
    instance: InstanceId,
    wind_from: (f64, f64),
    wind_to: (f64, f64),
    wind_start: f64,
    wind_duration: f64,
}

/// Round-start preparation (`prepare()`): pipelines, textures, the GPU running the
/// warm-up, then first frames.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct PrepareStatus {
    pub compiled: u32,
    pub remaining: u32,
    pub textures_pending: u32,
    /// Only the GPU is working: compiling pipelines in the background, or running
    /// the submitted warm-up. Poll again after a short timer rather than a task.
    pub gpu_pending: bool,
    /// Everything is compiled and warm; [`Presentation::finish_prepare`] may draw.
    pub ready: bool,
}

/// Counts for diagnostics and Stats for nerds.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct PresentationStats {
    pub tanks: u32,
    pub covers: u32,
    pub cover_models: u32,
    pub fragments: u32,
    pub pickups: u32,
    pub mines: u32,
    pub pickup_effects: u32,
    pub branches: u32,
    /// Library wrecks the page has yet to build ([`Presentation::prebuild_step`]).
    pub library_pending: u32,
}

pub struct Presentation {
    pub renderer: Renderer,
    pub effects: Effects,
    pub rig: CameraRig,
    /// Presentation clock in seconds (effects, water, flags, bobbing).
    pub time: f64,
    pub crosshair_visible: bool,
    pub crosshair: Mat4,
    /// The reticle's resting size: it keeps its size on screen as the overhead
    /// camera closes in, and confirmed hits pulse it larger.
    reticle_size: f64,
    /// Phones aim overhead by touching the arena and draw no overhead reticle; the
    /// first-person gun sight stays.
    pub hide_reticle: bool,
    /// Milliseconds of a frame that marked covers may spend rebuilding their looks
    /// ([`COVER_REBUILD_MS`]). A measurement that compares builds frame by frame sets
    /// 0, one rebuild step a frame, so the machine's speed does not decide which frame
    /// shows a rebuilt look.
    pub cover_rebuild_ms: f64,
    /// The touch fire stick's target.
    pub aim_assist: AimAssist,
    /// The turret's aim when touch aims it this frame: the aim line then shows the
    /// shell's path in place of the reticle.
    pub touch_aim: Option<TouchAim>,
    /// The view's height in CSS pixels (0 until the page says), which keeps the
    /// overhead bars readable on a phone's short screen.
    pub css_height: f64,
    /// Bars step aside while the battle waits behind a menu (pause, settings, the
    /// report), so none floats crisp over the dialog's blur.
    bars_hidden: bool,
    bar_sight: BarSight,
    theme: Option<Theme>,
    library: Library,
    reticle: ReticleModel,
    aim_line: AimLine,
    player_ring: InstanceId,
    pulse: InstanceId,
    scenery: HashMap<&'static str, SceneryView>,
    pads: HashMap<u64, InstanceId>,
    floors: HashMap<String, InstanceId>,
    flags: Flags,
    tanks: HashMap<u32, TankView>,
    covers: HashMap<u32, CoverView>,
    cover_models: HashMap<String, CoverModelEntry>,
    /// Hit cottages', crates' and timber walls' new looks still being built or
    /// uploaded (one per cover at most).
    cover_looks: Vec<CoverLook>,
    /// Whether this frame already rebuilt a cover's look or built a debris model:
    /// work that can wait (debris looks built ahead) then waits for a quieter frame
    /// instead of piling onto this one.
    busy: bool,
    fragments: HashMap<u32, FragmentView>,
    /// Cottages' and watchtowers' loose parts come to rest, merged into chunks.
    piles: HousePiles<(ModelId, InstanceId), DebrisSource>,
    /// Hit cottages' layouts for the round, and a collapsing cottage's pieces for its
    /// fallen bodies.
    layouts: CottageLayouts,
    /// Structure debris looks shared by every fragment that looks the same.
    shared_debris: HashMap<SharedDebrisKey, SharedDebris>,
    /// Shared looks no fragment showed any more, oldest first (one may have come back
    /// into use since).
    idle_debris: VecDeque<SharedDebrisKey>,
    /// Debris looks this round's crates can break into, still to build; one is built a
    /// frame, so a crate breaking builds none.
    debris_warmups: Vec<(CoverShape, PartSet)>,
    landing_looks: LandingLooks,
    /// Whether every cottage chimney that smokes still stands, as the smoke was
    /// last filled.
    chimneys: Vec<(u32, bool)>,
    pickups: HashMap<u32, PickupView>,
    /// Pieces of collected supplies, out or waiting to be thrown (bounded by
    /// `MAX_SUPPLY_PIECES`, reused).
    supply_pieces: Vec<SupplyPiece>,
    mines: HashMap<u32, MineView>,
    /// The spawn pads mines may lie on, for their drawn height.
    pad_decks: SpawnPadDecks,
    branches: VecDeque<FallingBranch>,
    /// The followed tank, for events that shake the camera.
    viewer_id: Option<u32>,
    hit_confirm_until: f64,
    hit_viewer: Option<(u32, u32)>,
    spawn_cue: f64,
    player_was_alive: bool,
    sample_models: Vec<ModelId>,
    random: CosmeticRandom,
    /// Canvas-drawn and baked textures the scenery and cover sample.
    textures: GeneratedTextures,
    /// Ids present this frame, for dropping views of departed entities.
    live: HashSet<u32>,
    /// What building the round's views has still to do (`build.rs`).
    build: build::BuildStage,
    /// When a build stepped over frames began, while it may wait for the page to read
    /// its theme's cached scenery (`geometry_cache::reading`); `None` builds at once.
    cache_wait_since: Option<f64>,
    preparation: Preparation,
}

impl Presentation {
    pub fn new(mut renderer: Renderer, seed: u64) -> Self {
        // Before anything measures or builds a vehicle (the effects take muzzles).
        geometry_cache::offer_vehicles();
        for effect in PRESENTATION_EFFECTS {
            renderer.register_effect(effect);
        }
        let effects = Effects::new(&mut renderer);
        // The spawn pulse fades as it spreads.
        let hud = |renderer: &mut Renderer, node: &Node| {
            let model = renderer.add_fading_model(node, Lifetime::Shared);
            let instance = renderer
                .add_instance(model, Mat4::IDENTITY, Lifetime::Shared)
                .expect("model just added");
            renderer.set_visible(instance, false);
            (model, instance)
        };
        let (reticle_model, reticle) = hud(&mut renderer, &own::reticle());
        // The reticle never appears in water reflections; the player ring and spawn
        // pulse on the ground do.
        renderer.set_reflected(reticle, false);
        let reticle = ReticleModel {
            instance: reticle,
            ready: joint_index(&renderer, reticle_model, joint::RETICLE_READY),
            reloading: joint_index(&renderer, reticle_model, joint::RETICLE_RELOADING),
            confirmed: joint_index(&renderer, reticle_model, joint::RETICLE_CONFIRMED),
        };
        let aim_line = AimLine::new(&mut renderer);
        let (_, player_ring) = hud(&mut renderer, &own::player_ring());
        let (_, pulse) = hud(&mut renderer, &own::spawn_pulse());
        let mut random = CosmeticRandom::seeded(seed);
        let flags = Flags::new(&mut renderer, &mut random);
        let mut presentation = Self {
            renderer,
            effects,
            rig: CameraRig::default(),
            time: 0.0,
            crosshair_visible: false,
            crosshair: Mat4::IDENTITY,
            reticle_size: 1.0,
            hide_reticle: false,
            aim_assist: AimAssist::default(),
            touch_aim: None,
            css_height: 0.0,
            bars_hidden: false,
            bar_sight: BarSight::default(),
            theme: None,
            library: Library::default(),
            reticle,
            aim_line,
            player_ring,
            pulse,
            scenery: HashMap::default(),
            pads: HashMap::default(),
            floors: HashMap::default(),
            flags,
            tanks: HashMap::default(),
            covers: HashMap::default(),
            cover_models: HashMap::default(),
            cover_looks: Vec::new(),
            busy: false,
            cover_rebuild_ms: COVER_REBUILD_MS,
            fragments: HashMap::default(),
            piles: HousePiles::default(),
            layouts: CottageLayouts::default(),
            shared_debris: HashMap::default(),
            idle_debris: VecDeque::new(),
            debris_warmups: Vec::new(),
            landing_looks: LandingLooks::default(),
            chimneys: Vec::new(),
            pickups: HashMap::default(),
            supply_pieces: Vec::with_capacity(MAX_SUPPLY_PIECES),
            mines: HashMap::default(),
            pad_decks: SpawnPadDecks::default(),
            branches: VecDeque::new(),
            viewer_id: None,
            hit_confirm_until: 0.0,
            hit_viewer: None,
            spawn_cue: 0.0,
            player_was_alive: false,
            sample_models: Vec::new(),
            random,
            textures: GeneratedTextures::default(),
            live: HashSet::default(),
            build: build::BuildStage::Done,
            cache_wait_since: None,
            preparation: Preparation::default(),
        };
        presentation
            .flags
            .update(&mut presentation.renderer, 0.0, &mut presentation.random);
        presentation
    }

    /// Canvas drawing-buffer size in device pixels; the camera aspect follows it.
    pub fn resize(&mut self, width: u32, height: u32) {
        self.renderer.resize(width, height);
        let (width, height) = self.renderer.size();
        self.rig.set_aspect(width as f32 / height.max(1) as f32);
    }

    /// Face every tank bar to `camera` (whose orientation is `rotation`), keep it a
    /// sane size on screen however close the lens comes, and fade it out behind solid
    /// cover over `dt` seconds. The drawn camera places them each frame; a fixed debug
    /// pose redraws them for itself.
    pub fn place_bars(
        &mut self,
        covers: &[RenderCover],
        camera: &PerspectiveCamera,
        rotation: Quat,
        dt: f64,
    ) {
        let eye = camera.position;
        let fov_y = f64::from(camera.fov_y_degrees).to_radians();
        let view_projection = camera.view_projection();
        if !self.bars_hidden {
            self.bar_sight.update(covers, eye, self.rig.relief);
        }
        for view in self.tanks.values_mut() {
            view.tag = None;
            if self.bars_hidden {
                self.renderer.set_visible(view.bar, false);
                continue;
            }
            let shown = view.bar_shown && !self.bar_sight.blocked(view.bar_anchor);
            let fade = if view.bar_shown {
                approach(view.bar_fade, f64::from(u8::from(shown)), BAR_FADE_RATE, dt)
            } else {
                0.0
            };
            // An infinite step is a fixed pose's redraw: it shows its own occlusion but
            // leaves the follow camera's fade where it was.
            if dt.is_finite() {
                view.bar_fade = fade;
            }
            self.renderer.set_visible(view.bar, fade > 0.02);
            self.renderer.set_opacity(view.bar, fade as f32);
            if fade <= 0.02 {
                continue;
            }
            let size = bar_scale(
                f64::from(view.bar_anchor.distance(eye)),
                fov_y,
                own::BAR_RIM_WIDTH,
                self.css_height,
            ) as f32;
            self.renderer.set_transform(
                view.bar,
                Mat4::from_scale_rotation_translation(Vec3::splat(size), rotation, view.bar_anchor),
            );
            let foot = view.bar_anchor + rotation * Vec3::Y * (view.tag_lift * size);
            let point = view_projection.project_point3(foot);
            let side = view_projection
                .project_point3(foot + rotation * Vec3::X * (own::BAR_RIM_WIDTH as f32 * size));
            let on_screen = point.z > 0.0
                && point.z < 1.0
                && point.x.abs() < TAG_SCREEN_MARGIN
                && point.y.abs() < TAG_SCREEN_MARGIN;
            view.tag = on_screen.then_some(TagPoint {
                x: point.x,
                y: point.y,
                width: (side.x - point.x).abs(),
                opacity: fade as f32,
            });
        }
    }

    /// Where the name tag over tank `id`'s bar goes this frame; `None` while its bar is
    /// hidden or behind the lens.
    pub fn tag_point(&self, id: u32) -> Option<TagPoint> {
        self.tanks.get(&id).and_then(|view| view.tag)
    }

    /// Where the viewer's tank sits on screen (NDC, y up), so the page's damage ring
    /// wraps it; `None` in first person or when it is off screen.
    pub fn viewer_ndc(&self) -> Option<(f32, f32)> {
        if self.rig.seat_blend > 0.0 {
            return None;
        }
        let follow = self.rig.follow;
        let point = self.rig.camera.project(Vec3::new(
            follow.x as f32,
            1.0 + self.rig.ground as f32,
            follow.z as f32,
        ));
        (point.z > 0.0 && point.z < 1.0 && point.x.abs() < 1.0 && point.y.abs() < 1.0)
            .then_some((point.x, point.y))
    }

    pub fn wreck_view(&self) -> WreckView {
        self.rig.wreck_view
    }

    pub fn stats(&self) -> PresentationStats {
        PresentationStats {
            tanks: self.tanks.len() as u32,
            covers: self.covers.len() as u32,
            cover_models: self.cover_models.len() as u32,
            fragments: self.fragments.len() as u32,
            pickups: self.pickups.len() as u32,
            mines: self.mines.len() as u32,
            pickup_effects: self.effects.systems.pickups.len() as u32,
            branches: self.branches.len() as u32,
            library_pending: library_wrecks()
                .filter(|wreck| !self.library.wrecks.contains_key(wreck))
                .count() as u32,
        }
    }

    /// A tank's drawn translation and whether its whole pose is finite (diagnostics: a
    /// health bar over no tank).
    pub fn tank_drawn_pose(&self, id: u32) -> Option<([f32; 3], bool)> {
        self.tanks.get(&id).map(|view| {
            let t = view.world.w_axis;
            let finite =
                view.world.is_finite() && view.pose.iter().flatten().all(|pose| pose.is_finite());
            ([t.x, t.y, t.z], finite)
        })
    }

    /// Whether a tank's model is shown (diagnostics).
    pub fn tank_shown(&self, id: u32) -> Option<bool> {
        self.tanks.get(&id).map(|view| view.world.w_axis.w != 0.0)
    }

    // -------------------------------------------------------------- reset

    /// Build a theme's cached scenery. It needs no physics world, so startup can
    /// do this while the rest loads; `reset` reuses it.
    pub fn build_scenery(&mut self, theme_name: &str) {
        if let Some((key, model)) = self.scenery_model(theme_name) {
            geometry_cache::encode_step();
            let pending = self.prepare_scenery(key, model);
            self.upload_scenery(pending);
        }
    }

    /// The model of a theme's scenery to register, unless it is cached or the theme
    /// has none: the costliest part of [`Self::build_scenery`], which a build step
    /// takes alone.
    fn scenery_model(&self, theme_name: &str) -> Option<(&'static str, SceneryModel)> {
        let theme = Theme::from_name(theme_name);
        if self.scenery.contains_key(theme.name()) {
            return None;
        }
        model_catalog::scenery(theme).map(|model| (theme.name(), model))
    }

    /// Draw a theme's scenery model's generated textures and batch its static parts
    /// for upload.
    fn prepare_scenery(&mut self, key: &'static str, mut model: SceneryModel) -> PendingScenery {
        self.textures
            .request_scenery(&mut self.renderer, &model.root);
        // The batches take the static parts' source meshes (`prepare_pending_scenery`).
        let statics = self
            .renderer
            .prepare_pending_scenery(std::mem::take(&mut model.root));
        PendingScenery {
            key,
            model,
            statics,
        }
    }

    /// Upload a theme's prepared scenery and keep it under the theme's key for its
    /// rounds.
    fn upload_scenery(&mut self, pending: PendingScenery) {
        let PendingScenery {
            key,
            model,
            statics,
        } = pending;
        let statics = self.renderer.add_pending_scenery(statics, Lifetime::Shared);
        self.renderer.set_visible(statics, false);
        let movers = model
            .movers
            .into_iter()
            .map(|SceneryMover { root, placement }| {
                // The subtree drops here: the GPU holds its meshes, and the instance
                // needs only where the mover sits.
                self.textures.request_scenery(&mut self.renderer, &root);
                let model_id = self.renderer.add_model(&root, Lifetime::Shared);
                let (world, _) = placement.pose(&model.scenery);
                let instance = self
                    .renderer
                    .add_instance(model_id, world.as_mat4(), Lifetime::Shared)
                    .expect("model just added");
                self.renderer.set_visible(instance, false);
                (instance, placement)
            })
            .collect();
        let water = model.water.map(|water| match water {
            SceneryWater::Harbor(mesh) => WaterSettings::harbor(Arc::new(mesh)),
            SceneryWater::Creek(mesh) => WaterSettings::creek(Arc::new(mesh)),
        });
        let smoke = model.smoke.map(|smoke| {
            let model_id = self.renderer.add_model(&smoke, Lifetime::Shared);
            let instance = self
                .renderer
                .add_instance(model_id, Mat4::IDENTITY, Lifetime::Shared)
                .expect("model just added");
            // Wisps are screen-space sprites of the sky, not reflected scenery.
            self.renderer.set_reflected(instance, false);
            self.renderer.set_visible(instance, false);
            (model_id, instance)
        });
        self.scenery.insert(
            key,
            SceneryView {
                scenery: model.scenery,
                statics,
                movers,
                water,
                smoke,
            },
        );
    }

    fn custom_pads(&mut self, scale: f64) -> InstanceId {
        *self.pads.entry(scale.to_bits()).or_insert_with(|| {
            self.renderer
                .add_scenery(&create_spawn_pads(scale), Lifetime::Shared)
        })
    }

    fn custom_floor(
        &mut self,
        kind: sloppy_core::sim::maps::GroundKind,
        extent: f64,
        y: f64,
    ) -> InstanceId {
        let key = format!("{kind:?}:{extent}:{y}");
        *self.floors.entry(key).or_insert_with(|| {
            self.renderer
                .add_scenery(&create_arena_floor(kind, extent, y), Lifetime::Shared)
        })
    }

    /// An extra level's pads and floors, shown alone (the themes' hide).
    fn show_floors(&mut self, state: &RenderState) {
        let custom = Theme::from_name(&state.map_theme) == Theme::Custom;
        let pads = custom.then(|| self.custom_pads(state.map_scale));
        for &id in self.pads.values() {
            self.renderer.set_visible(id, Some(id) == pads);
        }
        let outer = state.map_outer_floor.map(|kind| {
            let extent = state.map_outer_floor_extent.unwrap_or(ARENA * 2.0);
            self.custom_floor(kind, extent, CUSTOM_OUTER_FLOOR_Y)
        });
        let floor = state
            .map_floor
            .map(|kind| self.custom_floor(kind, ARENA * 2.0 * state.map_scale, CUSTOM_FLOOR_Y));
        for &id in self.floors.values() {
            self.renderer
                .set_visible(id, Some(id) == floor || Some(id) == outer);
        }
    }

    /// Show the theme's scenery (built by now), water and light.
    fn show_theme(&mut self, state: &RenderState) {
        self.library.viewer_team = state.viewer().map(|viewer| viewer.team);
        let theme = Theme::from_name(&state.map_theme);
        for (&key, view) in &mut self.scenery {
            let shown = key == theme.name();
            self.renderer.set_visible(view.statics, shown);
            for (instance, mover) in &view.movers {
                let (_, visible) = mover.pose(&view.scenery);
                self.renderer.set_visible(*instance, shown && visible);
            }
            if let Some((model, instance)) = view.smoke {
                self.renderer.set_visible(instance, shown);
                if shown
                    && let Some(smoke) =
                        model_catalog::refill_smoke(&mut view.scenery, &state.covers)
                {
                    let wisps = model_catalog::smoke_instances(&smoke);
                    self.renderer.set_part_instances(model, 0, &wisps);
                }
            }
            if shown {
                self.chimneys.clear();
                self.chimneys
                    .extend(model_catalog::standing_chimneys(&state.covers));
            }
        }
        if self.theme != Some(theme) {
            let water = self
                .scenery
                .get(theme.name())
                .and_then(|view| view.water.clone());
            self.renderer.set_water(water);
            self.theme = Some(theme);
        }
        // The team flags stand on the boundary wall, which Senda does not draw.
        self.renderer
            .set_visible(self.flags.instance, theme != Theme::Senda);
        let look = theme_look(theme);
        self.renderer.set_environment(environment(&look));
        self.renderer.set_atmosphere(look.atmosphere);
        self.renderer.set_sun_shadow(SunShadow {
            enabled: true,
            map_size: SHADOW_MAP_SIZE,
            camera: look.shadow,
            bias: SHADOW_BIAS,
            normal_bias: SHADOW_NORMAL_BIAS,
            radius: SHADOW_FILTER_RADIUS,
            receiver_floor: SHADOW_RECEIVER_FLOOR,
        });
    }

    // -------------------------------------------------------------- prepare
    //
    // A round's views and the looks its preparation compiles are built in steps
    // (`begin_build`, `build_step`; `reset` and `begin_prepare` take them at once):
    // `build.rs`.

    /// Create up to `budget` pipelines whose background compile has finished and queue
    /// the rest; yield to the page between calls. Once nothing remains and textures
    /// have loaded, draw every prepared variant offscreen, release the samples and wait
    /// (over later calls) until the GPU has run that warm-up.
    pub fn prepare_step(&mut self, budget: u32) -> Result<PrepareStatus, String> {
        // One band of any soil bake per step keeps the loading screen responsive.
        self.textures.step(&mut self.renderer, SOIL_ROWS_PER_STEP);
        let PrepareProgress {
            compiled,
            remaining,
            compiling,
        } = if self.preparation == Preparation::Compiling {
            self.renderer.prepare_step(budget)
        } else {
            PrepareProgress::default()
        };
        // A soil bake in progress still owes the renderer its texture.
        let textures_pending =
            self.renderer.textures_pending() as u32 + u32::from(self.textures.baking());
        if self.preparation.warm_up_due(remaining, textures_pending) {
            self.renderer.warm_up()?;
            for model in self.sample_models.drain(..) {
                self.renderer.remove_model(model);
            }
            self.renderer.await_gpu();
        }
        self.preparation.gpu_finished(self.renderer.gpu_idle());
        // Nothing to do here but wait for the GPU or the page's bake worker: the page
        // polls on a timer. A band baked here needs the next step at once.
        let waiting = compiling > 0 || self.textures.baking_elsewhere();
        Ok(PrepareStatus {
            compiled,
            remaining,
            textures_pending,
            gpu_pending: self.preparation.awaiting_gpu()
                || (compiled == 0 && waiting && !self.textures.busy()),
            ready: self.preparation.ready(),
        })
    }

    /// Build one of the library's wrecks that preparation left for later; false once
    /// every one is built. Every vehicle and wreck is then uploaded and kept for the
    /// page, so their source geometry goes, leaving room in the Wasm heap for what a
    /// battle builds.
    pub fn prebuild_step(&mut self) -> bool {
        // The page's cache takes the models built for this arena first, now that it is
        // ready.
        if geometry_cache::write_step() {
            return true;
        }
        if self.library.complete {
            return false;
        }
        if let Some((kind, part)) =
            library_wrecks().find(|wreck| !self.library.wrecks.contains_key(wreck))
        {
            self.library.wreck(&mut self.renderer, kind, part);
            return true;
        }
        geometry_cache::write_vehicles();
        release_tank_models();
        self.library.complete = true;
        false
    }

    /// A generated texture the page should bake off the main thread with the
    /// engine's `bake_texture`, handed out once (see `generated.rs`).
    pub fn claim_texture_bake(&mut self) -> Option<&'static str> {
        self.textures.claim_bake()
    }

    /// The pixels of a claimed bake; `false` when the key was no longer awaited.
    #[cfg(target_arch = "wasm32")]
    pub fn supply_texture(&mut self, key: &str, rgba: js_sys::Uint8Array) -> Result<bool, String> {
        self.textures.supply(&mut self.renderer, key, rgba)
    }

    /// The pixels of a claimed bake; `false` when the key was no longer awaited.
    #[cfg(not(target_arch = "wasm32"))]
    pub fn supply_texture(&mut self, key: &str, rgba: Vec<u8>) -> Result<bool, String> {
        self.textures.supply(&mut self.renderer, key, rgba)
    }

    /// Bake a claimed texture here after all (the page's worker failed).
    pub fn release_texture_bake(&mut self, key: &str) {
        self.textures.release_bake(key);
    }

    /// Draw the actual first frames once [`PrepareStatus::ready`], so combat starts
    /// without a compile stall.
    pub fn finish_prepare(&mut self, state: &RenderState) -> Result<(), String> {
        for _ in 0..2 {
            self.render(state, 1.0, 0.0, false)?;
        }
        Ok(())
    }

    // -------------------------------------------------------------- views

    fn add_tank(&mut self, tank: &RenderTank) {
        let (model, joints, liveries) = {
            let tank_model = self.library.tank(&mut self.renderer, tank.kind, tank.team);
            (tank_model.model, tank_model.joints, tank_model.liveries)
        };
        let instance = self
            .renderer
            .add_instance(model, Mat4::IDENTITY, Lifetime::Round)
            .expect("tank model");
        // Team-mates of one chassis wear different unit numbers and stowage; a
        // human player's tank wears the crew livery.
        let worn = if tank.human {
            part::CREW_LIVERY
        } else {
            tank.id as usize % part::CREW_LIVERY
        };
        for (index, joint) in liveries.into_iter().enumerate() {
            if let Some(joint) = joint {
                self.renderer
                    .set_node_visible(instance, joint, index == worn);
            }
        }
        let bar = self.library.add_bar(&mut self.renderer, tank.team);
        if let Some(old) = self.tanks.insert(
            tank.id,
            TankView {
                kind: tank.kind,
                team: tank.team,
                human: tank.human,
                instance,
                bar,
                bar_shown: false,
                bar_anchor: Vec3::ZERO,
                bar_fade: 0.0,
                tag_lift: 0.0,
                tag: None,
                trail: None,
                motion: None,
                pose: vec![None; joints],
                world: Mat4::IDENTITY,
            },
        ) {
            self.renderer.remove_instance(old.instance);
            self.renderer.remove_instance(old.bar);
        }
    }

    /// The cover as its model is built: movable cover at its original footprint.
    fn built_cover(cover: &RenderCover) -> std::borrow::Cow<'_, RenderCover> {
        match cover.motion {
            Some(motion) => std::borrow::Cow::Owned(RenderCover {
                x: motion.origin_x,
                z: motion.origin_z,
                w: motion.w,
                d: motion.d,
                ..*cover
            }),
            None => std::borrow::Cow::Borrowed(cover),
        }
    }

    /// The shared model of a cover's look, building it on first use (or taking
    /// `built_model`, built ahead). Returns its key and the cover's world placement.
    fn cover_entry(
        &mut self,
        cover: &RenderCover,
        built_model: Option<CoverModel>,
    ) -> (String, Mat4) {
        let movable = cover.motion.is_some();
        let built = Self::built_cover(cover);
        let relief = self.rig.relief;
        let shaped = !movable && shaped_by_ground(cover);
        let key = Self::cover_model_key(cover, relief);
        if let Some(entry) = self.cover_models.get_mut(&key) {
            entry.users += 1;
        } else {
            let CoverModel { mut root, tree } =
                built_model.unwrap_or_else(|| model_catalog::cover_model(&built));
            if movable {
                // The body's centre is half the cover's height up; drop the parts.
                let drop = cover.h / (2.0 * root.scale.y);
                for child in &mut root.children {
                    child.position.y -= drop;
                }
            }
            if shaped && !relief.is_flat() {
                stand_cover(&mut root, &CoverShape::from(&*built));
            }
            self.textures.request_scenery(&mut self.renderer, &root);
            let model = self.renderer.add_model(&root, Lifetime::Round);
            let origin = DVec3::new(built.x, 0.0, built.z);
            let entry = CoverModelEntry::kept(model, false, origin, &root, tree);
            self.cover_models.insert(key.clone(), entry);
        }
        // Covers sharing a look share its model; each stands at its own footprint.
        let entry = &self.cover_models[&key];
        let rise = if shaped {
            0.0
        } else {
            relief.height(built.x, built.z)
        };
        let offset = DVec3::new(built.x, rise, built.z) - entry.origin;
        let world = (DMat4::from_translation(offset) * entry.rest).as_mat4();
        (key, world)
    }

    /// The key a cover's look's model is kept under in `cover_models`: covers that look
    /// the same share it, movable ones apart (their parts are dropped to the body's
    /// centre), and none shaped by rolling ground.
    fn cover_model_key(cover: &RenderCover, relief: Relief) -> String {
        let mut key = cover_key(&Self::built_cover(cover));
        if cover.motion.is_some() {
            key += "/movable";
        } else if !relief.is_flat() && shaped_by_ground(cover) {
            // Shaped by the ground where it stands.
            key += &format!("/ground{}", cover.id);
        }
        key
    }

    fn release_cover_model(&mut self, key: &str) {
        if let Some(entry) = self.cover_models.get_mut(key) {
            entry.users -= 1;
            if entry.users == 0 {
                let entry = self.cover_models.remove(key).expect("present");
                if !entry.combined {
                    self.renderer.remove_model(entry.model);
                }
            }
        }
    }

    fn add_cover(&mut self, cover: &RenderCover) {
        self.add_cover_with(cover, None);
    }

    /// [`add_cover`](Self::add_cover) with its look's model when it was built ahead.
    fn add_cover_with(&mut self, cover: &RenderCover, built_model: Option<CoverModel>) {
        let (key, world) = self.cover_entry(cover, built_model);
        let entry = &self.cover_models[&key];
        let model = entry.model;
        let scale = entry.scale.as_vec3();
        let nodes = self.renderer.model_nodes(model);
        let tree = entry
            .tree
            .as_ref()
            .map(|parts| tree_view(nodes, parts, 0..nodes.len(), cover));
        let instance = self
            .renderer
            .add_instance(model, world, Lifetime::Round)
            .expect("cover model");
        self.replace_cover(
            cover.id,
            CoverView {
                site: CoverSite::of(cover),
                instance,
                joint: None,
                key,
                marks: look_print(cover),
                movable: cover.motion.is_some(),
                scale,
                world,
                tree,
            },
        );
    }

    /// Install a cover's view, retiring the look it replaces. A tree's new look keeps the
    /// boughs it already shed off it: they fell on their own, and stay shed on its fallen
    /// pieces too, which read its stage.
    fn replace_cover(&mut self, id: u32, mut view: CoverView) {
        let shed = self
            .covers
            .get(&id)
            .and_then(|old| old.tree.as_ref())
            .map_or(0, |tree| tree.branch_stage);
        if let Some(tree) = view.tree.as_mut().filter(|_| shed > 0) {
            tree.branch_stage = shed;
            for branch in &mut tree.branches {
                branch.shown = branch.drop_stage > shed;
                self.renderer
                    .set_node_visible(view.instance, branch.joint, branch.shown);
            }
        }
        if let Some(old) = self.covers.insert(id, view) {
            match old.joint {
                Some(joint) => self.renderer.set_node_visible(old.instance, joint, false),
                None => self.renderer.remove_instance(old.instance),
            }
            self.release_cover_model(&old.key);
        }
    }

    /// The round's covers. Static covers with a look of their own join one
    /// combined model (a joint each), so their shadows merge into a couple of
    /// draws; covers sharing a look stay instanced, movable ones get their own
    /// instance. A combined cover that changes its look moves out to its own.
    /// Queue every shared debris look this round's crates break into: each wall and
    /// the lid alone, and each piece a landing breaks them into.
    fn queue_debris(&mut self, covers: &[RenderCover]) {
        self.debris_warmups.clear();
        let mut seen = HashSet::default();
        for cover in covers.iter().filter(|cover| cover.kind == CoverKind::Cargo) {
            let shape = CoverShape::from(cover);
            let layout = crate_structure(cover.w, cover.d, cover.h);
            let first = layout.parts.len();
            let bodies = (0..first.min(5)).chain(first..first + layout.pieces.len());
            for index in bodies {
                let parts = PartSet::from_indices([index]);
                if let Some(key) = shared_debris_key(&shape, &parts)
                    && seen.insert(key)
                {
                    self.debris_warmups.push((shape.clone(), parts));
                }
            }
        }
    }

    /// Queue the landing looks of watchtower `tower`'s body `fragment` of `parts`
    /// ([`LandingLooks`]) not shared already, when it has just come down whole.
    fn queue_landing_looks(
        &mut self,
        fragment: u32,
        tower: u32,
        shape: &CoverShape,
        parts: &PartSet,
    ) {
        if shape.kind != CoverKind::Tower || parts.len() < 2 {
            return;
        }
        let looks = &self.landing_looks;
        let stood = looks
            .broken
            .iter()
            .find(|(id, _)| *id == tower)
            .is_none_or(|(_, broken)| parts.iter().all(|part| !broken.contains(part)));
        if !stood {
            return;
        }
        for body in tower_structure().landing(parts, false) {
            if let Some(key) = shared_debris_key(shape, &body)
                && !self.shared_debris.contains_key(&key)
                && !self.landing_looks.cut.contains_key(&key)
            {
                self.landing_looks
                    .queued
                    .push_back((fragment, shape.clone(), body));
            }
        }
    }

    /// Cut queued landing looks while this frame's [`LANDING_LOOKS_MS`] lasts, on a frame
    /// that rebuilt no cover and built no debris (the tower's fall, for one), and drop
    /// those of bodies gone (landed), whether or not their pieces used them.
    fn cut_landing_looks(&mut self, state: &RenderState) {
        // A body still falling: one that landed whole (caught on something) comes to
        // rest instead of breaking up, and its pieces' looks are not wanted.
        let falling = |id: &u32| {
            state
                .fragments
                .iter()
                .any(|fragment| fragment.id == *id && !fragment.rested)
        };
        let looks = &mut self.landing_looks;
        looks.broken.clear();
        looks.broken.extend(
            state
                .covers
                .iter()
                .filter(|cover| cover.kind == CoverKind::Tower)
                .map(|cover| (cover.id, cover.broken)),
        );
        looks.queued.retain(|(id, ..)| falling(id));
        looks.cut.retain(|_, (id, _)| falling(id));
        if self.busy {
            return;
        }
        let start = now_ms();
        while let Some((id, shape, parts)) = looks.queued.pop_front() {
            if let Some(key) = shared_debris_key(&shape, &parts)
                && !self.shared_debris.contains_key(&key)
            {
                looks
                    .cut
                    .entry(key)
                    .or_insert_with(|| (id, structure_debris(&shape, &parts)));
            }
            if now_ms() - start >= LANDING_LOOKS_MS {
                break;
            }
        }
    }

    /// Build one queued debris look, on a frame that rebuilt no cover and built no
    /// debris (the look is ahead of need, so it waits for a quieter frame).
    fn warm_debris(&mut self) {
        if self.busy {
            return;
        }
        if let Some((shape, parts)) = self.debris_warmups.pop()
            && let Some(key) = shared_debris_key(&shape, &parts)
        {
            let shared = self.shared_structure_debris(&shape, &parts, key);
            shared.ahead = true;
            if shared.users == 0 {
                shared.node = None;
            }
        }
    }

    /// The shared look of a structure's fallen parts under `key`
    /// ([`shared_debris_key`]), built on first use.
    fn shared_structure_debris(
        &mut self,
        shape: &CoverShape,
        parts: &PartSet,
        key: SharedDebrisKey,
    ) -> &mut SharedDebris {
        let renderer = &mut self.renderer;
        let cut = &mut self.landing_looks.cut;
        self.shared_debris.entry(key).or_insert_with(|| {
            let node = cut
                .remove(&key)
                .map_or_else(|| structure_debris(shape, parts), |(_, node)| node);
            let look = BoundedModel {
                bounds: node_bounds(&node, DMat4::IDENTITY),
                model: renderer.add_falling_debris_model(&node, Lifetime::Round),
            };
            SharedDebris {
                look,
                node: Some(node),
                users: 0,
                ahead: false,
            }
        })
    }

    /// A fragment showing shared look `key` left: once no fragment shows it, it waits
    /// among the idle looks, and the oldest idle ones beyond [`IDLE_SHARED_DEBRIS`]
    /// release their models.
    fn release_shared_debris(&mut self, key: SharedDebrisKey) {
        let Some(shared) = self.shared_debris.get_mut(&key) else {
            return;
        };
        shared.users -= 1;
        if shared.users > 0 {
            return;
        }
        shared.node = None;
        if shared.ahead {
            return;
        }
        self.idle_debris.push_back(key);
        while self.idle_debris.len() > IDLE_SHARED_DEBRIS {
            let oldest = self.idle_debris.pop_front().expect("over the bound");
            if self
                .shared_debris
                .get(&oldest)
                .is_some_and(|shared| shared.users == 0)
            {
                let shared = self.shared_debris.remove(&oldest).expect("looked up");
                self.renderer.remove_model(shared.look.model);
            }
        }
    }

    /// Build the next of `plan`'s combined covers' models into its root, or register
    /// the combined model whose covers are all built; false once every one is.
    fn build_combined_cover(&mut self, plan: &mut CoverPlan, covers: &[RenderCover]) -> bool {
        if let Some((root, built)) = plan.take_model() {
            self.add_combined_covers(root, built, covers);
            return !plan.ends.is_empty();
        }
        let Some(&index) = plan.combined.get(plan.done) else {
            return false;
        };
        plan.done += 1;
        let cover = &covers[index];
        let key = cover_key(cover);
        if plan.instanced_look(&key) {
            self.add_cover(cover);
            return true;
        }
        let (mut model, tree) = match plan.shared_look(&key, cover) {
            Some(model) => (model, None),
            None => {
                let built = model_catalog::cover_model(cover);
                // A tree's look is where it stands: no other shares it.
                if built.tree.is_none() && !plan.keep_look(&key, cover, &built.root) {
                    self.add_cover_with(cover, Some(built));
                    return true;
                }
                self.textures
                    .request_scenery(&mut self.renderer, &built.root);
                (built.root, built.tree)
            }
        };
        if !self.rig.relief.is_flat() {
            stand_cover(&mut model, &CoverShape::from(cover));
        }
        let crown = tree
            .as_ref()
            .and_then(|_| model.find(tree_part::CROWN))
            .cloned();
        let mut joint = Node::group(combined_joint(cover.id));
        joint.children.push(model);
        plan.root.children.push(joint);
        plan.built.push(BuiltCover { index, tree, crown });
        true
    }

    /// A combined model of covers once each is built ([`Self::build_combined_cover`]):
    /// its tree `root` and the covers `built`, and their views.
    fn add_combined_covers(&mut self, root: Node, built: Vec<BuiltCover>, covers: &[RenderCover]) {
        if built.is_empty() {
            return;
        }
        // Each cover joint only ever shows or hides (a cover that changes its look
        // moves out to its own model), so their parts merge across covers. The tree
        // goes once prepared: only the GPU keeps the covers' meshes.
        let model = self.renderer.add_combined_model(root, Lifetime::Round);
        let instance = self
            .renderer
            .add_instance(model, Mat4::IDENTITY, Lifetime::Round)
            .expect("combined cover model");
        for BuiltCover { index, tree, crown } in built {
            let cover = &covers[index];
            let nodes = self.renderer.model_nodes(model);
            let name = combined_joint(cover.id);
            let joint = joint_index(&self.renderer, model, &name);
            let end = nodes[joint + 1..]
                .iter()
                .position(|node| node.name.starts_with(COMBINED_JOINT))
                .map_or(nodes.len(), |offset| joint + 1 + offset);
            let tree_view = tree
                .as_ref()
                .map(|parts| tree_view(nodes, parts, joint..end, cover));
            let key = format!("combined/{}", cover.id);
            // A combined cover stands in the model where it was built.
            self.cover_models.insert(
                key.clone(),
                CoverModelEntry {
                    model,
                    users: 1,
                    combined: true,
                    origin: DVec3::new(cover.x, 0.0, cover.z),
                    rest: DMat4::IDENTITY,
                    scale: DVec3::ONE,
                    crown,
                    tree,
                },
            );
            self.replace_cover(
                cover.id,
                CoverView {
                    site: CoverSite::of(cover),
                    instance,
                    joint: Some(joint),
                    key,
                    marks: look_print(cover),
                    movable: false,
                    scale: Vec3::ONE,
                    world: Mat4::IDENTITY,
                    tree: tree_view,
                },
            );
        }
    }

    fn add_pickup(&mut self, id: u32, kind: PickupKind, x: f64, z: f64) {
        let gem_model = self.library.pickup(&mut self.renderer, kind).gem;
        let base_model = self.library.pickup_pad(&mut self.renderer).base;
        let turn = Quat::from_rotation_y(supply_turn(id) as f32);
        let at = Vec3::new(x as f32, 0.0, z as f32);
        let scale = Vec3::splat(SUPPLY_SCALE as f32);
        let frame = self.rig.relief.frame(x, z);
        let ground = frame * Mat4::from_scale_rotation_translation(scale, turn, at);
        // The load is drawn larger than its pallet, standing on the same deck.
        let rest = frame
            * Mat4::from_scale_rotation_translation(
                scale * LOAD_SCALE as f32,
                turn,
                at + Vec3::Y * (PALLET_HEIGHT * SUPPLY_SCALE) as f32,
            );
        let renderer = &mut self.renderer;
        let base = renderer
            .add_instance(base_model, ground, Lifetime::Round)
            .expect("pallet model");
        let gem = renderer
            .add_instance(gem_model, rest, Lifetime::Round)
            .expect("supply model");
        let board = &self.library.pickup_pad.as_ref().expect("pickup pad").board;
        let half = board.bounds.size().y as f32 / 2.0;
        let marker_rest = Mat4::from_scale_rotation_translation(
            Vec3::splat(MARKER_SCALE),
            Quat::from_rotation_y(MARKER_TURN),
            Vec3::new(
                MARKER_AT[0],
                PALLET_HEIGHT as f32 + half * MARKER_SCALE,
                MARKER_AT[1],
            ),
        );
        let marker = renderer
            .add_instance(board.model, ground * marker_rest, Lifetime::Round)
            .expect("marker model");
        renderer.set_visible(marker, false);
        let [u, v] = pickup_tile_offset(kind);
        let wear = supply_wear(id);
        renderer.set_instance_data(gem, [u, v, 1.0, wear]);
        renderer.set_instance_data(marker, [u, v, 1.0, wear]);
        // The pallet's deck, stringer ends and smoke grenade wear the kind's paint.
        renderer.set_instance_data(base, [u, v, 1.0, wear]);
        self.pickups.insert(
            id,
            PickupView {
                base,
                gem,
                marker,
                marker_rest,
                ground,
                rest,
                shown: None,
                restocked: f64::NEG_INFINITY,
                posed: false,
                crush: 0.0,
                progress: 1.0,
            },
        );
    }

    // -------------------------------------------------------------- events

    /// One simulation event; `player_hit` marks hurt/death events the viewer caused.
    pub fn event(&mut self, event: &SimEvent, player_hit: bool) {
        // Debris contacts only raise landing dust (the effects' own filter).
        if event.kind == SimEventType::DebrisImpact {
            self.effects.systems.event(event);
            return;
        }
        if event.kind == SimEventType::Notice {
            return;
        }
        self.effects.systems.event(event);
        if event.kind == SimEventType::Pickup {
            self.collect_supply(event);
        }
        if event.cover_kind == Some(CoverKind::Tree) {
            self.tree_event(event);
        }
        if player_hit {
            self.hit_confirm_until = self.time + FEEDBACK.hit_confirmation_seconds;
            self.hit_viewer = None;
        }
        self.feel_event(event);
    }

    /// Weight for the battle's knocks: a shot rocks its tank back, a hit shoves
    /// and flashes its victim, and blasts rock nearby tanks. The viewer's camera
    /// shakes only when it is hit or destroyed, never for its own shots, kills or
    /// other explosions. The action never pauses or slows for a kill or a hit.
    fn feel_event(&mut self, event: &SimEvent) {
        let viewer = event.id.is_some() && event.id == self.viewer_id;
        match event.kind {
            SimEventType::Shot => {
                let rocket = event.weapon == Some(Weapon::Rocket);
                if let Some(view) = event.id.and_then(|id| self.tanks.get_mut(&id)) {
                    view.motion
                        .get_or_insert_with(TankMotion::default)
                        .pending_fire = if rocket {
                        TANK_FEEL.rocket_rock
                    } else {
                        TANK_FEEL.fire_rock
                    };
                }
            }
            SimEventType::Hurt => {
                let damage = event.size.unwrap_or(0.0);
                let origin = event
                    .damage_source
                    .map(|source| (source.origin.x, source.origin.z));
                if let Some(view) = event.id.and_then(|id| self.tanks.get_mut(&id)) {
                    view.motion.get_or_insert_with(TankMotion::default).hit(
                        (event.x, event.z),
                        origin,
                        damage,
                    );
                }
                if viewer {
                    let (dx, dz) = origin.map_or((0.0, 0.0), |(x, z)| (event.x - x, event.z - z));
                    self.rig.hurt(dx, dz, damage);
                }
            }
            SimEventType::Explosion => {
                let radius = event.size.unwrap_or(2.0);
                self.rock_tanks(event.x, event.z, radius);
            }
            SimEventType::Death => {
                let radius = event.size.unwrap_or(3.0);
                self.rock_tanks(event.x, event.z, radius);
                if viewer {
                    self.rig.shake.add_trauma(CAMERA_FEEL.death_trauma);
                }
            }
            _ => {}
        }
    }

    /// Every drawn tank near a blast at `(x, z)` rocks on its springs.
    fn rock_tanks(&mut self, x: f64, z: f64, radius: f64) {
        for view in self.tanks.values_mut() {
            let Some(motion) = view.motion.as_mut() else {
                continue;
            };
            let at = view.world.w_axis;
            motion.blast((f64::from(at.x), f64::from(at.z)), (x, z), radius);
        }
    }

    /// A shell hit shudders a tree's crown and shakes leaves loose; a felled tree
    /// sheds leaves as it goes over. Impacts name no cover, so the hit tree is the
    /// nearest one within reach.
    fn tree_event(&mut self, event: &SimEvent) {
        let tree = match event.kind {
            SimEventType::Destroy | SimEventType::Landing | SimEventType::Rustle => event
                .id
                .and_then(|id| self.covers.get_mut(&id))
                .and_then(|view| view.tree.as_mut()),
            SimEventType::Impact => self
                .covers
                .values_mut()
                .filter_map(|view| view.tree.as_mut())
                .map(|tree| {
                    let distance = (tree.leaves.x - event.x).hypot(tree.leaves.z - event.z);
                    (distance, tree)
                })
                .filter(|(distance, _)| *distance <= TREE_HIT_REACH)
                .min_by(|a, b| a.0.total_cmp(&b.0))
                .map(|(_, tree)| tree),
            _ => None,
        };
        let Some(tree) = tree else {
            return;
        };
        self.effects.systems.shed_leaves(event, &tree.leaves);
        if matches!(event.kind, SimEventType::Impact | SimEventType::Rustle) {
            // The crown leans away from the shell first.
            let push = Vec3::new(
                (tree.leaves.x - event.x) as f32,
                0.0,
                (tree.leaves.z - event.z) as f32,
            )
            .normalize_or(Vec3::X);
            tree.shudder = Some((Vec3::Y.cross(push).normalize_or(Vec3::X), self.time));
        }
    }

    /// Screen angle of damage for the HUD's direction indicator.
    pub fn damage_angle(&self, event: &SimEvent) -> Option<f64> {
        let origin = event.damage_source?.origin;
        self.rig
            .damage_angle((event.x, event.z), (origin.x, origin.z))
    }

    // -------------------------------------------------------------- frame

    /// Whether a shell along the touch aim line from the current hull would
    /// hit or lead an enemy, so the gun can fire as it reloads.
    pub fn touch_fires(&mut self, state: &RenderState, from: (f64, f64)) -> bool {
        let (Some(aim), Some(viewer)) = (self.touch_aim, state.viewer()) else {
            return false;
        };
        aim.trace(state, viewer, from, &mut self.aim_line.path)
            .is_some()
    }

    /// Synchronize entity visuals, then draw. `alpha` blends the previous and
    /// current physics poses; `dt` is the frame time.
    pub fn render(
        &mut self,
        state: &RenderState,
        alpha: f64,
        dt: f64,
        overview: bool,
    ) -> Result<(), String> {
        self.update(state, alpha, dt, overview);
        self.renderer.render(self.time as f32)
    }

    /// Synchronize entity visuals with `state` without drawing: the first half of
    /// [`Self::render`].
    pub fn update(&mut self, state: &RenderState, alpha: f64, dt: f64, overview: bool) {
        self.time += dt;
        self.busy = false;
        self.textures.step(&mut self.renderer, SOIL_ROWS_PER_STEP);
        self.flags
            .update(&mut self.renderer, self.time, &mut self.random);
        self.update_scenery();
        self.update_camera(state, alpha, dt, overview);
        // A destroyed player keeps the view without aiming, in either camera, and
        // neither reticle fits the view while the camera flies between them.
        let rig = &self.rig;
        let viewer_alive = state.viewer().is_some_and(|viewer| viewer.alive);
        let aiming = state.match_state.phase == MatchPhase::Playing && viewer_alive;
        let overhead = !rig.first_person.enabled && rig.seat_blend == 0.0;
        self.crosshair_visible = aiming
            && (rig.in_first_person
                || (!self.hide_reticle && self.touch_aim.is_none() && overhead));
        let touch_overhead = aiming && overhead && !self.crosshair_visible;
        self.update_player_indicators(state, dt, overview, touch_overhead);
        self.update_tanks(state, alpha, dt);
        self.place_first_person_eye(state);
        // Bars face and size for the final camera, seated in the turret or overhead.
        self.bars_hidden = state.match_state.phase != MatchPhase::Playing;
        let camera = self.rig.camera;
        self.place_bars(&state.covers, &camera, self.rig.rotation, dt);
        self.update_branches(dt);
        for bough in self.update_covers(state) {
            self.shed_branch(bough);
        }
        self.update_pickups(state);
        self.update_supply_pieces();
        self.update_fragments(state);
        self.cut_landing_looks(state);
        self.warm_debris();
        self.update_mines(state);
        // The camera is final here; the effects order smoke by this frame's eye.
        self.renderer.set_camera(self.rig.camera);
        self.effects
            .update(&mut self.renderer, state, alpha, dt, self.time);
        self.renderer
            .set_visible(self.reticle.instance, self.crosshair_visible);
        self.renderer
            .set_transform(self.reticle.instance, self.crosshair);
        let aim = self.touch_aim.filter(|_| aiming && overhead);
        let follow = self.rig.follow;
        let scale = (self.rig.view_zoom / CAMERA.default_zoom).clamp(0.5, 1.6);
        self.aim_line.update(
            &mut self.renderer,
            state,
            aim,
            (follow.x, follow.z),
            scale,
            alpha,
            dt,
        );
    }

    fn update_scenery(&mut self) {
        let Some(theme) = self.theme else { return };
        if let Some(view) = self.scenery.get_mut(theme.name()) {
            view.scenery.update(self.time);
            for (instance, mover) in &view.movers {
                let (world, visible) = mover.pose(&view.scenery);
                self.renderer.set_transform(*instance, world.as_mat4());
                self.renderer.set_visible(*instance, visible);
            }
        }
    }

    fn viewer_pose(state: &RenderState) -> ViewerPose {
        match state.viewer() {
            Some(tank) => ViewerPose {
                kind: tank.kind,
                alive: tank.alive,
                previous: DVec3::new(tank.previous.x, 0.0, tank.previous.z),
                position: dvec3(tank.position),
                velocity: DVec3::new(tank.velocity.x, 0.0, tank.velocity.z),
                aim: tank.aim,
            },
            None => ViewerPose::default(),
        }
    }

    fn update_camera(&mut self, state: &RenderState, alpha: f64, dt: f64, overview: bool) {
        let has_model = self.tanks.contains_key(&state.viewer_id);
        self.viewer_id = Some(state.viewer_id);
        self.rig.frame_map(state.map_scale);
        self.rig
            .update(&Self::viewer_pose(state), alpha, dt, overview, has_model);
    }

    fn update_player_indicators(
        &mut self,
        state: &RenderState,
        dt: f64,
        overview: bool,
        touch_overhead: bool,
    ) {
        let viewer = Self::viewer_pose(state);
        let tank = state.viewer();
        let cooldown = tank.map_or(0.0, |tank| tank.cooldown);
        if self.hit_confirm_until > self.time && !same_hit_viewer(&mut self.hit_viewer, tank) {
            self.hit_confirm_until = 0.0;
        }
        let confirmed = self.hit_confirm_until > self.time;
        let ready = cooldown <= 0.0;
        let instance = self.reticle.instance;
        for (joint, shown) in [
            (self.reticle.confirmed, confirmed),
            (self.reticle.ready, !confirmed && ready),
            (self.reticle.reloading, !confirmed && !ready),
        ] {
            self.renderer.set_node_visible(instance, joint, shown);
        }
        let in_first_person = self.rig.in_first_person;
        self.reticle_size = if in_first_person {
            FIRST_PERSON.reticle_scale
        } else {
            (self.rig.view_zoom / CAMERA.default_zoom).clamp(0.5, 1.6) * OVERHEAD_RETICLE_SCALE
        };
        let scale = if confirmed { 1.2 } else { 1.0 } * self.reticle_size;
        let scale = Vec3::splat(scale as f32);
        if !in_first_person {
            let aim = self.rig.aim_point;
            self.crosshair = self.rig.relief.frame(f64::from(aim.x), f64::from(aim.z))
                * Mat4::from_scale_rotation_translation(
                    scale,
                    Quat::IDENTITY,
                    Vec3::new(aim.x, RETICLE_HEIGHT as f32, aim.z),
                );
        } else {
            // Placed after the turret is posed; keep the scale for now.
            self.crosshair = Mat4::from_scale(scale);
        }
        if viewer.alive && !self.player_was_alive {
            self.spawn_cue = FEEDBACK.spawn_cue_seconds;
        }
        self.player_was_alive = viewer.alive;
        self.spawn_cue = (self.spawn_cue - dt).max(0.0);
        let ring_visible = viewer.alive && !overview && !in_first_person;
        // The camera rig has just interpolated the viewer's pose (the overview, where
        // it follows nothing, hides the ring).
        let follow = self.rig.follow;
        let at = Vec3::new(follow.x as f32, 0.0, follow.z as f32);
        let ground = self.rig.relief.frame(follow.x, follow.z);
        let ring_scale = player_ring_scale(viewer.kind, confirmed, touch_overhead);
        self.renderer.set_visible(self.player_ring, ring_visible);
        self.renderer.set_transform(
            self.player_ring,
            ground * Mat4::from_scale_rotation_translation(ring_scale, Quat::IDENTITY, at),
        );
        let pulse_visible = ring_visible && self.spawn_cue > 0.0;
        self.renderer.set_visible(self.pulse, pulse_visible);
        if pulse_visible {
            let (size, opacity) = spawn_pulse(self.spawn_cue);
            self.renderer.set_transform(
                self.pulse,
                ground
                    * Mat4::from_scale_rotation_translation(
                        Vec3::splat(size as f32),
                        Quat::IDENTITY,
                        Vec3::new(at.x, own::SPAWN_PULSE_HEIGHT as f32, at.z),
                    ),
            );
            self.renderer.set_opacity(self.pulse, opacity as f32);
        }
    }

    fn update_tanks(&mut self, state: &RenderState, alpha: f64, dt: f64) {
        // Following another side mid-round swaps only the bar instances. The
        // tanks keep their motion and the bars keep their trails and fades.
        let viewer_team = state.viewer().map(|viewer| viewer.team);
        if viewer_team != self.library.viewer_team {
            self.library.viewer_team = viewer_team;
            for view in self.tanks.values_mut() {
                self.renderer.remove_instance(view.bar);
                view.bar = self.library.add_bar(&mut self.renderer, view.team);
            }
        }
        let seat_blend = self.rig.seat_blend;
        let seat_wanted = self.rig.seat_wanted;
        let look_yaw = self.rig.first_person.yaw;
        let relief = self.rig.relief;
        let playing = state.match_state.phase == MatchPhase::Playing;
        for tank in &state.tanks {
            // A room can hand an existing tank to a new driver with a different livery.
            let rebuild = self.tanks.get(&tank.id).is_none_or(|view| {
                view.kind != tank.kind || view.team != tank.team || view.human != tank.human
            });
            if rebuild {
                self.add_tank(tank);
            }
            let model = &self.library.tanks[&(tank.kind, tank.team)];
            let bar = &self.library.bars[&own::BarStyle::new(tank.team, viewer_team)];
            let view = self.tanks.get_mut(&tank.id).expect("tank view");
            let renderer = &mut self.renderer;
            let viewer = tank.id == state.viewer_id;
            let seated = viewer && seat_wanted;
            renderer.set_visible(view.instance, tank.alive);
            let bar_height = if viewer {
                PLAYER_BAR_HEIGHT
            } else {
                BAR_HEIGHT
            } as f32;
            // The camera flies through the player's bar on the way into the turret.
            view.bar_shown = tank.alive && !(viewer && seat_blend > 0.0);
            let meters =
                protection_meters(tank.alive, tank.shield, tank.shield_points, tank.protection);
            view.tag_lift = name_tag_lift(&meters);
            renderer.set_node_visible(view.bar, bar.shield, meters.shield_visible);
            renderer.set_node_transform(
                view.bar,
                bar.shield_fill.index,
                Some(
                    bar.shield_fill
                        .with_scale(Vec3::new(meters.shield_fill as f32, 1.0, 1.0)),
                ),
            );
            renderer.set_node_visible(view.bar, bar.spawn.index, meters.spawn_visible);
            renderer.set_node_transform(
                view.bar,
                bar.spawn.index,
                Some(bar.spawn.with_position(Vec3::new(
                    bar.spawn.position.x,
                    meters.spawn_y as f32,
                    bar.spawn.position.z,
                ))),
            );
            renderer.set_node_transform(
                view.bar,
                bar.spawn_fill.index,
                Some(
                    bar.spawn_fill
                        .with_scale(Vec3::new(meters.spawn_fill as f32, 1.0, 1.0)),
                ),
            );
            if !tank.alive {
                view.motion = None;
                view.trail = None;
                view.world = Mat4::ZERO;
                continue;
            }
            let position = tank.position;
            let aim = if seated { look_yaw } else { tank.aim };
            let motion = view.motion.get_or_insert_with(TankMotion::default);
            motion.update(
                &MotionInput {
                    vx: tank.velocity.x,
                    vz: tank.velocity.z,
                    heading: tank.heading,
                    aim,
                    time: state.elapsed,
                },
                if playing { dt } else { 0.0 },
            );
            // Render-only weight: physics, steering and the camera keep the true pose.
            let x = lerp(tank.previous.x, position.x, alpha) + motion.shove.x;
            let y = position.y - TANK_MODEL_DROP;
            let z = lerp(tank.previous.z, position.z, alpha) + motion.shove.z;
            let suspension = motion.suspension;
            let scale = vehicle(tank.kind).scale as f32;
            let (stand, lean) =
                relief.settle(Vec3::new(x as f32, y as f32, z as f32), Quat::IDENTITY);
            let world = Mat4::from_scale_rotation_translation(Vec3::splat(scale), lean, stand);
            view.world = world;
            renderer.set_transform(view.instance, world);
            renderer.set_tint(view.instance, motion.tint());
            // The turret rides the hull's tilted ring, then turns to its own aim;
            // the barrel inherits the tilt and keeps its recoil.
            let (hull, turret, barrel, track) =
                (&model.hull, &model.turret, &model.barrel, &model.track);
            // The engine trembles through every other hull, each tank to its own beat;
            // the viewer's own tank holds still under them.
            let (shudder_pitch, shudder_roll) = if viewer {
                (0.0, 0.0)
            } else {
                let speed = tank.velocity.x.hypot(tank.velocity.z) / CAMERA_FEEL.full_speed;
                engine_shudder(state.elapsed, f64::from(tank.id) * 0.618, speed)
            };
            let hull_rotation = euler_yxz(
                (suspension.pitch.angle + shudder_pitch) as f32,
                tank.heading as f32,
                (suspension.roll.angle + shudder_roll) as f32,
            );
            let turret_rotation =
                hull_rotation * Quat::from_rotation_y((aim - tank.heading) as f32);
            let hull_pose = hull.with_rotation(hull_rotation);
            let turret_pose = turret.with_rotation(turret_rotation);
            // The gun slams back, holds a beat and runs out again, its muzzle
            // climbing with the kick.
            let recoil = motion.gun_recoil(tank.recoil);
            let barrel_pose = barrel.pose(
                Vec3::new(
                    barrel.position.x,
                    barrel.position.y,
                    barrel.position.z - (recoil * TANK_FEEL.recoil_travel) as f32,
                ),
                barrel.rotation * Quat::from_rotation_x(-(recoil * TANK_FEEL.recoil_climb) as f32),
                barrel.scale,
            );
            let barrel_pose = if relief.is_flat() {
                barrel_pose
            } else {
                // The gun lays itself on its line of fire, whatever the hull leans, and
                // slides and climbs with its recoil about that.
                let rest = barrel.pose(barrel.position, barrel.rotation, barrel.scale);
                view.pose[hull.index] = Some(hull_pose);
                view.pose[turret.index] = Some(turret_pose);
                view.pose[barrel.index] = Some(rest);
                let nodes = renderer.model_nodes(model.model);
                let gun = joint_world(nodes, &view.pose, world, barrel.index);
                let pivot = gun.transform_point3(model.trunnion);
                let (sin, cos) = aim.sin_cos();
                let ahead = (f64::from(pivot.x) - x) * sin + (f64::from(pivot.z) - z) * cos;
                let height = f64::from(pivot.y);
                let slope = self.effects.systems.flights.lay_gun(
                    state,
                    tank,
                    (x, z),
                    GunPivot { height, ahead },
                    aim,
                    dt,
                );
                let line = Vec3::new(sin as f32, slope as f32, cos as f32);
                let line = gun.inverse().transform_vector3(line).normalize();
                rest * Mat4::from_translation(model.trunnion)
                    * Mat4::from_quat(Quat::from_rotation_arc(Vec3::Z, line))
                    * Mat4::from_translation(-model.trunnion)
                    * rest.inverse()
                    * barrel_pose
            };
            let track_pose = if tank.kind == VehicleKind::Humvee {
                // The wheels stay planted while the body rocks on its springs: the
                // wheel group takes back the hull's pitch and roll.
                track.with_rotation(
                    track.rotation
                        * euler_yxz(
                            (suspension.pitch.angle + shudder_pitch) as f32,
                            0.0,
                            (suspension.roll.angle + shudder_roll) as f32,
                        )
                        .inverse(),
                )
            } else {
                // The belts scroll in their shader (instance data x).
                renderer
                    .set_instance_data(view.instance, [motion.belt_scroll() as f32, 0.0, 0.0, 0.0]);
                track.with_position(Vec3::new(
                    track.position.x,
                    track.position.y,
                    motion.tread_scroll() as f32,
                ))
            };
            for (joint, pose) in [
                (hull.index, hull_pose),
                (turret.index, turret_pose),
                (barrel.index, barrel_pose),
                (track.index, track_pose),
            ] {
                view.pose[joint] = Some(pose);
                renderer.set_node_transform(view.instance, joint, Some(pose));
            }
            let ground = relief.seat(x, z) as f32;
            view.bar_anchor = Vec3::new(x as f32, bar_height + ground, z as f32);
            let health = health_bar_state(tank.hp, tank.max_hp);
            let trail = view
                .trail
                .get_or_insert_with(|| BarTrail::new(health.ratio, state.elapsed))
                .update(health.ratio, state.elapsed);
            let trailing = trail > health.ratio + 0.002;
            renderer.set_node_visible(view.bar, bar.trail.index, trailing);
            if trailing {
                renderer.set_node_transform(
                    view.bar,
                    bar.trail.index,
                    Some(bar.trail.with_scale(Vec3::new(trail as f32, 1.0, 1.0))),
                );
            }
            let tone = health.tone as usize;
            for (index, fill) in bar.fills.iter().enumerate() {
                let shown = index == tone && health.ratio > 0.0;
                renderer.set_node_visible(view.bar, fill.index, shown);
                if shown {
                    renderer.set_node_transform(
                        view.bar,
                        fill.index,
                        Some(fill.with_scale(Vec3::new(health.ratio as f32, 1.0, 1.0))),
                    );
                }
            }
            let rank = rank_index(tank.xp);
            for (i, joint) in bar.ranks.iter().enumerate() {
                renderer.set_node_visible(view.bar, *joint, i < rank);
            }
        }
        // Tanks that left the roster (never in single player, but in rooms).
        self.live.clear();
        self.live.extend(state.tanks.iter().map(|tank| tank.id));
        for (_, view) in self.tanks.extract_if(|id, _| !self.live.contains(id)) {
            self.renderer.remove_instance(view.instance);
            self.renderer.remove_instance(view.bar);
        }
    }

    /// Seat the first-person camera in the posed turret, so it rides the hull's
    /// suspension, and float the reticle along the view.
    fn place_first_person_eye(&mut self, state: &RenderState) {
        let Some(viewer) = state.viewer() else { return };
        let Some(view) = self.tanks.get(&state.viewer_id) else {
            return;
        };
        if self.rig.seat_blend == 0.0 || view.world == Mat4::ZERO {
            return;
        }
        let model = &self.library.tanks[&(view.kind, view.team)];
        let turret = joint_world(
            self.renderer.model_nodes(model.model),
            &view.pose,
            view.world,
            model.turret.index,
        );
        self.rig.place_eye(&turret, viewer.kind);
        if self.rig.in_first_person {
            let muzzle = f64::from(view.world.w_axis.y) - self.rig.ground + model.muzzle_height;
            let flights = &self.effects.systems.flights;
            let laid = flights.line_height(state.viewer_id, FIRST_PERSON.reticle_range);
            let scale = self.crosshair.x_axis.length();
            self.crosshair =
                self.rig.first_person_reticle(muzzle, laid) * Mat4::from_scale(Vec3::splat(scale));
        }
    }

    /// Stop the smoke of a cottage whose chimney has toppled or fallen, and start it
    /// again when the cottage stands again.
    fn update_chimney_smoke(&mut self, state: &RenderState) {
        if model_catalog::standing_chimneys(&state.covers).eq(self.chimneys.iter().copied()) {
            return;
        }
        self.chimneys.clear();
        self.chimneys
            .extend(model_catalog::standing_chimneys(&state.covers));
        let Some(theme) = self.theme else {
            return;
        };
        if let Some(view) = self.scenery.get_mut(theme.name())
            && let Some((model, _)) = view.smoke
            && let Some(smoke) = model_catalog::refill_smoke(&mut view.scenery, &state.covers)
        {
            let wisps = model_catalog::smoke_instances(&smoke);
            self.renderer.set_part_instances(model, 0, &wisps);
        }
    }

    /// Build a hit cover's new look a step at a time while this frame's rebuild time
    /// (from `start`) lasts, installing it once done; a newer look starts over. A step
    /// takes up to a few milliseconds on a slow device, so one that would not fit in
    /// what is left of the time waits for the next frame (`longest` is the longest
    /// step this frame has taken): the time bounds the frame rather than when its last
    /// step starts.
    fn build_cover_look(&mut self, cover: &RenderCover, start: f64, longest: &mut f64) {
        let print = look_print(cover);
        let relief = self.rig.relief;
        let found = self
            .cover_looks
            .iter()
            .position(|look| look.cover == cover.id);
        let index = match found {
            Some(index) if self.cover_looks[index].print == print => index,
            found => {
                let phase = LookPhase::Unbuilt;
                let look = CoverLook {
                    cover: cover.id,
                    print,
                    phase,
                };
                match found {
                    Some(index) => {
                        self.cover_looks[index] = look;
                        index
                    }
                    None => {
                        self.cover_looks.push(look);
                        self.cover_looks.len() - 1
                    }
                }
            }
        };
        // Whether another cover already shows this look: decided once, as the cover's
        // models change only when this look installs.
        let mut shown_elsewhere = None;
        loop {
            let before = now_ms();
            let phase = &mut self.cover_looks[index].phase;
            let installed = match phase {
                // A look another cover already shows needs no model of its own.
                LookPhase::Unbuilt
                    if cover.kind == CoverKind::House
                        && !*shown_elsewhere.get_or_insert_with(|| {
                            self.cover_models
                                .contains_key(&Self::cover_model_key(cover, relief))
                        }) =>
                {
                    let layout = self.layouts.layout(cover.id, &CoverShape::from(cover));
                    *phase = LookPhase::Building(Box::new(HouseBuild::new(
                        layout,
                        cover.x,
                        cover.z,
                        &cover.broken,
                    )));
                    false
                }
                // Its pieces, shared with its fallen bodies and its next looks.
                LookPhase::Building(build) if build.needs_pieces() => {
                    let shape = CoverShape::from(cover);
                    build.use_pieces(self.layouts.pieces(cover.id, &shape, self.time));
                    false
                }
                LookPhase::Building(build) => {
                    if build.step()
                        && let LookPhase::Building(build) =
                            std::mem::replace(phase, LookPhase::Unbuilt)
                    {
                        *phase = LookPhase::Ready(model_catalog::house_cover_model(*build));
                    }
                    false
                }
                LookPhase::Unbuilt
                    if !*shown_elsewhere.get_or_insert_with(|| {
                        self.cover_models
                            .contains_key(&Self::cover_model_key(cover, relief))
                    }) =>
                {
                    let model = model_catalog::cover_model(&Self::built_cover(cover));
                    *phase = LookPhase::Ready(model);
                    false
                }
                LookPhase::Unbuilt | LookPhase::Ready(..) => {
                    let look = self.cover_looks.swap_remove(index);
                    match look.phase {
                        LookPhase::Ready(model) => self.add_cover_with(cover, Some(model)),
                        _ => self.add_cover(cover),
                    }
                    true
                }
            };
            let after = now_ms();
            *longest = longest.max(after - before);
            if installed || after - start + *longest >= self.cover_rebuild_ms {
                return;
            }
        }
    }

    /// Match the covers' views to `state`; returns the boughs its trees have lost since
    /// they were last shown, for [`Self::shed_branch`] to drop.
    fn update_covers(&mut self, state: &RenderState) -> Vec<LostBough> {
        self.update_chimney_smoke(state);
        let mut shed = Vec::new();
        let start = now_ms();
        let mut rebuilt = false;
        let mut longest = 0.0_f64;
        for cover in &state.covers {
            let stump = cover.kind == CoverKind::Tree && !cover.alive;
            let shown = self.covers.get(&cover.id);
            // A structure changes as its parts break, levelled or not.
            let structure = structural(cover.kind, cover.color);
            let rebuild = shown.is_none_or(|view| structure && view.marks != look_print(cover));
            // A blast that breaks several structures at once rebuilds them over a few
            // frames on a slow device: one step a frame at least, more while this frame's
            // rebuild time lasts. A cover keeps its last look meanwhile; one without a
            // view is always built. A broken structure builds its new look in a step,
            // uploading it in a step of its own.
            let shown = shown.is_some();
            let wait = shown && rebuilt && now_ms() - start + longest >= self.cover_rebuild_ms;
            if rebuild && !wait {
                if shown && structure {
                    self.build_cover_look(cover, start, &mut longest);
                } else {
                    let before = now_ms();
                    self.add_cover(cover);
                    longest = longest.max(now_ms() - before);
                }
                rebuilt = true;
                self.busy = true;
            } else if !rebuild && !self.cover_looks.is_empty() {
                self.cover_looks.retain(|look| look.cover != cover.id);
            }
            let view = self.covers.get_mut(&cover.id).expect("cover view");
            // Destruction removes a movable cover's body; its last pose stays.
            if view.movable && cover.alive {
                let (x, z) = (cover.position.x, cover.position.z);
                view.world = self.rig.relief.frame(x, z)
                    * Mat4::from_scale_rotation_translation(
                        view.scale,
                        quat(cover.rotation),
                        vec3(cover.position),
                    );
                self.renderer.set_transform(view.instance, view.world);
            }
            if let Some(tree) = &mut view.tree {
                if cover.alive {
                    let stage = tree_branch_stage(cover.hp / cover.max_hp);
                    if stage != tree.branch_stage {
                        tree.branch_stage = stage;
                        for branch in &mut tree.branches {
                            let visible = branch.drop_stage > stage;
                            if branch.shown && !visible {
                                shed.push(LostBough {
                                    cover: cover.id,
                                    joint: branch.joint,
                                    crown_child: branch.crown_child,
                                });
                            }
                            branch.shown = visible;
                            self.renderer
                                .set_node_visible(view.instance, branch.joint, visible);
                        }
                    }
                }
                if let Some((axis, start)) = tree.shudder {
                    let [lean, decay, rate, settled] = TREE_SHUDDER;
                    let age = self.time - start;
                    let pose = (age < settled && cover.alive).then(|| {
                        let angle = lean * (-age / decay).exp() * (age * rate).sin();
                        let pivot = Vec3::Y * tree.pivot;
                        tree.crown_rest
                            * Mat4::from_translation(pivot)
                            * Mat4::from_axis_angle(axis, angle as f32)
                            * Mat4::from_translation(-pivot)
                    });
                    if pose.is_none() {
                        tree.shudder = None;
                    }
                    self.renderer
                        .set_node_transform(view.instance, tree.crown, pose);
                }
                self.renderer
                    .set_node_visible(view.instance, tree.crown, !stump);
                self.renderer
                    .set_node_visible(view.instance, tree.cut, stump);
            }
            // A structure shows what still stands of it for good (a cottage its plinth,
            // a watchtower its footings).
            let shown = cover.alive || stump || structure;
            match view.joint {
                Some(joint) => self.renderer.set_node_visible(view.instance, joint, shown),
                None => self.renderer.set_visible(view.instance, shown),
            }
        }
        shed
    }

    /// Drop a bough from a damaged tree: a detached copy falls, tumbles, lands and
    /// fades (`TreeDebris.shed`).
    fn shed_branch(&mut self, bough: LostBough) {
        let LostBough {
            cover,
            joint,
            crown_child,
        } = bough;
        let Some(view) = self.covers.get(&cover) else {
            return;
        };
        let Some(entry) = self.cover_models.get(&view.key) else {
            return;
        };
        let Some(source) = entry
            .crown
            .as_ref()
            .and_then(|crown| crown.children.get(crown_child))
        else {
            return;
        };
        let nodes = self.renderer.model_nodes(entry.model);
        let world = joint_world(nodes, &[], view.world, joint);
        let crown = view.tree.as_ref().map_or(view.world, |tree| {
            joint_world(nodes, &[], view.world, tree.crown)
        });
        let mut branch = source.clone();
        branch.position = DVec3::ZERO;
        branch.rotation = glam::DQuat::IDENTITY;
        branch.scale = DVec3::ONE;
        branch.visible = true;
        let bounds = node_bounds(&branch, DMat4::IDENTITY);
        if self.branches.len() == MAX_BRANCHES
            && let Some(oldest) = self.branches.pop_front()
        {
            self.renderer.remove_model(oldest.model);
        }
        let model = self.renderer.add_model(&branch, Lifetime::Round);
        let instance = self
            .renderer
            .add_instance(model, world, Lifetime::Round)
            .expect("branch model");
        let (scale, rotation, position) = world.to_scale_rotation_translation();
        let mut outward = position - crown.w_axis.truncate();
        outward.y = 0.0;
        let outward = outward.normalize_or_zero();
        let random = &mut self.random;
        let speed = 1.2 + random.next_f64() as f32;
        let spin = Vec3::new(
            random.next_f64() as f32 - 0.5,
            random.next_f64() as f32 - 0.5,
            random.next_f64() as f32 - 0.5,
        );
        self.branches.push_back(FallingBranch {
            model,
            instance,
            bounds,
            position,
            rotation,
            scale,
            velocity: Vec3::new(outward.x * speed, -0.5, outward.z * speed),
            spin,
            life: BRANCH_LIFETIME,
            landed: false,
            resting_y: 0.0,
            sink: 0.0,
        });
    }

    fn update_branches(&mut self, dt: f64) {
        let dt32 = dt as f32;
        let relief = self.rig.relief;
        let renderer = &mut self.renderer;
        self.branches.retain_mut(|branch| {
            branch.life -= dt;
            if branch.life <= 0.0 {
                renderer.remove_model(branch.model);
                return false;
            }
            if !branch.landed {
                branch.velocity.y -= (BRANCH_GRAVITY * dt) as f32;
                branch.velocity *= (-BRANCH_DRAG * dt32).exp();
                branch.position += branch.velocity * dt32;
                let turn = branch.spin * dt32 * BRANCH_TUMBLE;
                branch.rotation = (branch.rotation
                    * Quat::from_rotation_x(turn.x)
                    * Quat::from_rotation_y(turn.y)
                    * Quat::from_rotation_z(turn.z))
                .normalize();
                let world = Mat4::from_scale_rotation_translation(
                    branch.scale,
                    branch.rotation,
                    branch.position,
                );
                let bottom = lowest(&branch.bounds, &world);
                let at = branch.position;
                let rest = BRANCH_REST + relief.height(f64::from(at.x), f64::from(at.z)) as f32;
                if bottom <= rest {
                    branch.position.y += rest - bottom;
                    branch.resting_y = branch.position.y;
                    branch.landed = true;
                    branch.sink = world_height(&branch.bounds, &world) + SINK_MARGIN;
                }
            }
            // Sinking out of sight instead of fading keeps the alpha-tested leaves
            // opaque (a blended copy draws them as a ghostly sheet).
            let cleanup = debris_cleanup_progress(branch.life) as f32;
            if branch.landed {
                branch.position.y = branch.resting_y - cleanup * branch.sink;
            }
            renderer.set_transform(
                branch.instance,
                Mat4::from_scale_rotation_translation(
                    branch.scale,
                    branch.rotation,
                    branch.position,
                ),
            );
            true
        });
    }

    fn update_pickups(&mut self, state: &RenderState) {
        // Supplies stand at a turret's eye height; first person sees through them.
        let opacity = if self.rig.in_first_person {
            FIRST_PERSON.pickup_opacity
        } else {
            1.0
        } as f32;
        // Pickups that left the arena (rules and fixtures may replace them).
        self.live.clear();
        self.live
            .extend(state.pickups.iter().map(|pickup| pickup.id));
        for (_, view) in self.pickups.extract_if(|id, _| !self.live.contains(id)) {
            self.renderer.remove_instance(view.base);
            self.renderer.remove_instance(view.gem);
            self.renderer.remove_instance(view.marker);
        }
        for supply in &state.pickups {
            if !self.pickups.contains_key(&supply.id) {
                self.add_pickup(supply.id, supply.kind, supply.x, supply.z);
            }
            // A hull rolling onto the drop presses its load down and crushes the
            // pallet under it; both spring back once it has passed.
            let over = self.hull_press(supply.x, supply.z);
            let press = if supply.available { over } else { 0.0 };
            let crush = (over * PALLET_CRUSH) as f32;
            let view = self.pickups.get_mut(&supply.id).expect("pickup view");
            let renderer = &mut self.renderer;
            let stocked = supply.available;
            renderer.set_opacity(view.gem, opacity);
            if view.shown != Some(stocked) {
                // A supply seen coming back is dropped onto its fresh pallet.
                if stocked && view.shown == Some(false) {
                    view.restocked = state.elapsed;
                    self.effects
                        .systems
                        .pickups
                        .land(supply.x, supply.z, RESTOCK_FALL);
                }
                view.shown = Some(stocked);
                renderer.set_visible(view.gem, stocked);
                renderer.set_visible(view.marker, !stocked);
            }
            view.progress = if stocked {
                1.0
            } else {
                let fallback = if supply.kind == PickupKind::Laser {
                    LASER_DEFENSE.initial_delay
                } else {
                    AMMO_RESPAWN_SECONDS
                };
                let duration = if supply.cooldown_duration != 0.0 {
                    supply.cooldown_duration
                } else {
                    fallback
                };
                (1.0 - supply.cooldown / duration).clamp(0.0, 1.0) as f32
            };
            if (crush - view.crush).abs() > 0.01 || (crush == 0.0) != (view.crush == 0.0) {
                view.crush = crush;
                let flatten = Mat4::from_scale(Vec3::new(1.0, 1.0 - crush, 1.0));
                renderer.set_transform(view.base, view.ground * flatten);
                // The marker board rides down with the crushed deck.
                let lowered = Mat4::from_translation(Vec3::Y * -crush * PALLET_HEIGHT as f32);
                renderer.set_transform(view.marker, view.ground * lowered * view.marker_rest);
            }
            if !stocked {
                continue;
            }
            // Dropped in from above, landing with a squash; or pressed down under
            // a hull driving onto it.
            let since = state.elapsed - view.restocked;
            let fall = since / RESTOCK_FALL;
            let (drop, squash) = if fall < 1.0 {
                (RESTOCK_DROP * (1.0 - fall * fall), 0.0)
            } else {
                let landed = since - RESTOCK_FALL;
                let squash = RESTOCK_SQUASH
                    * (-landed * 12.0).exp()
                    * (landed * std::f64::consts::TAU * 2.5).cos();
                (0.0, if landed < 0.6 { squash } else { 0.0 })
            };
            let height = (1.0 - squash) * (1.0 - press * (1.0 - PRESS_FLOOR));
            let width = 1.0 + squash * 0.5 + press * PRESS_BULGE;
            // The load rides down with the crushed deck under it.
            let drop = drop - f64::from(crush) * PALLET_HEIGHT * SUPPLY_SCALE;
            if drop != 0.0 || height != 1.0 || width != 1.0 {
                let pose = Mat4::from_translation(Vec3::Y * drop as f32)
                    * view.rest
                    * Mat4::from_scale(Vec3::new(width as f32, height as f32, width as f32));
                renderer.set_transform(view.gem, pose);
                view.posed = true;
            } else if view.posed {
                renderer.set_transform(view.gem, view.rest);
                view.posed = false;
            }
        }
    }

    /// How far a hull driving onto the stocked crate at (x, z) presses it down
    /// (0..1): by how deep the crate's centre lies inside the footprint of the
    /// nearest live tank's hull, as drawn.
    fn hull_press(&self, x: f64, z: f64) -> f64 {
        self.hull_over(x, z).0
    }

    /// [`hull_press`](Self::hull_press) at (x, z), and the ground point under the
    /// centre of the hull pressing it hardest (the point itself when none does).
    fn hull_over(&self, x: f64, z: f64) -> (f64, Vec3) {
        let at = Vec3::new(x as f32, 0.0, z as f32);
        let ground = self.rig.relief.raise(at);
        let mut press = 0.0_f64;
        let mut center = at;
        for view in self.tanks.values() {
            if view.world == Mat4::ZERO
                || view.world.w_axis.truncate().distance(ground) > TANK_PRESS_RANGE
            {
                continue;
            }
            let hull = tank_hull(view.kind);
            let local = view.world.inverse().transform_point3(ground);
            let outside = (f64::from(local.x) - hull.center.x).abs() - hull.size.x / 2.0;
            let outside =
                outside.max((f64::from(local.z) - hull.center.z).abs() - hull.size.z / 2.0);
            let this = 1.0 - smoothstep(outside, -PRESS_DEPTH, PRESS_REACH);
            if this > press {
                press = this;
                center = view.world.transform_point3(Vec3::new(
                    hull.center.x as f32,
                    0.0,
                    hull.center.z as f32,
                ));
                center.y = 0.0;
            }
        }
        (press, center)
    }

    /// A tank drove over a supply and took it: the load bursts open under the hull,
    /// its lid board and splinters fly out and two pieces of its stock are tossed
    /// onto the tank's rear deck, the crushed grenade vents a puff of its smoke and
    /// the hull dips as it rides over; the bare pallet stays behind. The event names
    /// the kind only by its colour, which is unique per kind, the pallet by where it
    /// stands and the tank by its id.
    fn collect_supply(&mut self, event: &SimEvent) {
        let Some(kind) = PickupKind::ALL
            .into_iter()
            .find(|&kind| Some(pickup(kind).color) == event.color)
        else {
            return;
        };
        let at = Vec3::new(event.x as f32, 0.0, event.z as f32);
        let hull = event
            .id
            .and_then(|id| self.tanks.get(&id))
            .filter(|view| view.world != Mat4::ZERO)
            .map(|view| view.world.w_axis.truncate());
        // The load bursts out from under the hull on the side away from it: the
        // crushed grenade vents there once and the ground's dust kicks up round it.
        let away = hull
            .map(|hull| Vec3::new(at.x - hull.x, 0.0, at.z - hull.z))
            .filter(|away| away.length() > 1e-3)
            .map_or(Vec3::X, Vec3::normalize);
        let burst = event.id.map_or(at, |id| self.beside_hull(id, at));
        self.effects.systems.pickups.vent(
            f64::from(burst.x),
            f64::from(burst.z),
            [away.x, away.z],
            pickup_signal(kind),
        );
        let from = burst.with_y((PALLET_HEIGHT * SUPPLY_SCALE + PIECE_RISE) as f32);
        self.throw_loose(kind, from, away);
        if let (Some(id), Some(hull)) = (event.id, hull) {
            self.stow_pieces(kind, from, id);
            // The hull dips as it rides over the drop.
            if let Some(motion) = self
                .tanks
                .get_mut(&id)
                .and_then(|view| view.motion.as_mut())
            {
                let (dx, dz) = (f64::from(hull.x) - event.x, f64::from(hull.z) - event.z);
                let length = dx.hypot(dz).max(1e-3);
                motion
                    .pending_hit
                    .get_or_insert((dx / length, dz / length, COLLECT_ROCK));
            }
        }
    }

    /// Where a load at `at` under or beside tank `id` bursts out: the point where
    /// the line from the hull's middle out over the load leaves its footprint (and
    /// a margin), or the load itself when it lies further out, so nothing thrown
    /// passes through the hull.
    fn beside_hull(&self, id: u32, at: Vec3) -> Vec3 {
        let Some(view) = self.tanks.get(&id).filter(|view| view.world != Mat4::ZERO) else {
            return at;
        };
        let hull = tank_hull(view.kind);
        let Some(model) = self.library.tanks.get(&(view.kind, view.team)) else {
            return at;
        };
        // The hull's frame on the ground: its heading without its rocking.
        let nodes = self.renderer.model_nodes(model.model);
        let frame = joint_world(nodes, &view.pose, view.world, model.hull.index);
        let (_, rotation, _) = frame.to_scale_rotation_translation();
        let (heading, _, _) = rotation.to_euler(glam::EulerRot::YXZ);
        let (scale, _, origin) = view.world.to_scale_rotation_translation();
        let ground = Mat4::from_scale_rotation_translation(
            scale,
            Quat::from_rotation_y(heading),
            Vec3::new(origin.x, 0.0, origin.z),
        );
        let inverse = ground.inverse();
        let center = Vec3::new(hull.center.x as f32, 0.0, hull.center.z as f32);
        let local = (inverse.transform_point3(at) - center) * Vec3::new(1.0, 0.0, 1.0);
        let half = Vec3::new(
            (hull.size.x / 2.0 + PIECE_MARGIN) as f32,
            0.0,
            (hull.size.z / 2.0 + PIECE_MARGIN) as f32,
        );
        let direction = local.try_normalize().unwrap_or(Vec3::X);
        let exit = (half.x / direction.x.abs().max(1e-4)).min(half.z / direction.z.abs().max(1e-4));
        let edge = ground.transform_point3(center + direction * exit.max(local.length()));
        Vec3::new(edge.x, 0.0, edge.z)
    }

    /// A free piece of the pool for an instance of `model`: an idle one of that
    /// model, a new one while the pool has room, an idle one of another model
    /// remade for this one, or else the oldest piece of this model still out.
    fn supply_piece(&mut self, model: ModelId) -> Option<usize> {
        let pieces = &mut self.supply_pieces;
        if let Some(slot) = pieces.iter().position(|p| !p.active && p.model == model) {
            return Some(slot);
        }
        let fresh = |renderer: &mut Renderer| {
            let instance = renderer.add_instance(model, Mat4::IDENTITY, Lifetime::Round)?;
            Some(SupplyPiece {
                instance,
                model,
                start: 0.0,
                from: Vec3::ZERO,
                flight: PieceFlight::Stow {
                    tank: 0,
                    slot: 0,
                    half: 0.0,
                    turn: 0.0,
                },
                active: false,
            })
        };
        if pieces.len() < MAX_SUPPLY_PIECES {
            pieces.push(fresh(&mut self.renderer)?);
            return Some(pieces.len() - 1);
        }
        if let Some(slot) = pieces.iter().position(|p| !p.active) {
            self.renderer.remove_instance(pieces[slot].instance);
            pieces[slot] = fresh(&mut self.renderer)?;
            return Some(slot);
        }
        pieces
            .iter()
            .enumerate()
            .filter(|(_, p)| p.model == model)
            .min_by(|a, b| a.1.start.total_cmp(&b.1.start))
            .map(|(slot, _)| slot)
    }

    /// Send a piece of `model` painted for `kind` off from `from` now plus `delay`.
    fn throw_piece(
        &mut self,
        model: ModelId,
        kind: PickupKind,
        from: Vec3,
        delay: f64,
        flight: PieceFlight,
    ) {
        let Some(slot) = self.supply_piece(model) else {
            return;
        };
        let [u, v] = pickup_tile_offset(kind);
        let piece = &mut self.supply_pieces[slot];
        piece.start = self.time + delay;
        piece.from = from;
        piece.flight = flight;
        piece.active = true;
        self.renderer
            .set_instance_data(piece.instance, [u, v, 1.0, 0.37 * slot as f32]);
        self.renderer.set_opacity(piece.instance, 1.0);
        self.renderer.set_visible(piece.instance, false);
    }

    /// The broken load's lid board, popped off out and up away from the hull, and
    /// two splinters of it thrown either side.
    fn throw_loose(&mut self, kind: PickupKind, from: Vec3, away: Vec3) {
        let board = &self.library.pickup_pad(&mut self.renderer).board;
        let (model, half) = (board.model, board.bounds.size().y as f32 / 2.0);
        let scale = (SUPPLY_SCALE * STOW_SCALE) as f32;
        let throws = [
            (0.0, LOOSE_SPEED, Vec3::splat(scale), 1.0_f32, 2.0_f32),
            (
                -SPLINTER_BEARING,
                SPLINTER_SPEED,
                Vec3::from(SPLINTER_SCALE) * scale,
                -2.6,
                1.0,
            ),
            (
                SPLINTER_BEARING * 0.8,
                SPLINTER_SPEED,
                Vec3::from(SPLINTER_SCALE) * scale,
                3.1,
                3.0,
            ),
        ];
        for (bearing, [out, up], size, spin, flips) in throws {
            let direction = Quat::from_rotation_y(bearing as f32) * away;
            let velocity = direction * out as f32 + Vec3::Y * up as f32;
            self.throw_piece(
                model,
                kind,
                from,
                0.0,
                PieceFlight::Loose {
                    velocity,
                    scale: size,
                    half: half * size.y,
                    spin,
                    flips,
                },
            );
        }
    }

    /// Toss `STOWED` pieces of `kind`'s stock from `from` onto tank `id`, one to
    /// each stowage spot.
    fn stow_pieces(&mut self, kind: PickupKind, from: Vec3, id: u32) {
        let parcel = &self.library.pickup_pad(&mut self.renderer).parcels[kind as usize];
        let (model, half) = (parcel.model, parcel.bounds.size().y as f32 / 2.0);
        let half = half * (SUPPLY_SCALE * STOW_SCALE) as f32;
        for index in 0..STOWED {
            let turn = [0.08, -0.12][index % 2];
            self.throw_piece(
                model,
                kind,
                from,
                STOW_DELAY + STOW_STAGGER * index as f64,
                PieceFlight::Stow {
                    tank: id,
                    slot: index,
                    half,
                    turn,
                },
            );
        }
    }

    /// Move every piece out one frame: stowed pieces arcing onto their tank's rear
    /// deck, wherever it has driven, and riding there; loose ones flying, landing,
    /// hopping once and lying; each fading at the end. A stowed piece whose tank is
    /// gone just drops from view.
    fn update_supply_pieces(&mut self) {
        let relief = self.rig.relief;
        let stow_scale = Vec3::splat((SUPPLY_SCALE * STOW_SCALE) as f32);
        for index in 0..self.supply_pieces.len() {
            let piece = &self.supply_pieces[index];
            if !piece.active {
                continue;
            }
            let age = self.time - piece.start;
            if age < 0.0 {
                continue;
            }
            let pose = match piece.flight {
                PieceFlight::Stow {
                    tank,
                    slot,
                    half,
                    turn,
                } => self.stow_spot(tank, slot).map(|spot| {
                    stowed_pose(relief.raise(piece.from), spot, half, turn, age, stow_scale)
                }),
                PieceFlight::Loose {
                    velocity,
                    scale,
                    half,
                    spin,
                    flips,
                } => {
                    let pose = loose_pose(piece.from, velocity, scale, half, spin, flips, age);
                    let at = pose.w_axis;
                    Some(relief.frame(f64::from(at.x), f64::from(at.z)) * pose)
                }
            };
            let span = match piece.flight {
                PieceFlight::Stow { .. } => STOW_FLIGHT + STOW_HOLD,
                PieceFlight::Loose { .. } => LOOSE_HOLD,
            };
            let instance = piece.instance;
            let Some(pose) = pose.filter(|_| age < span + PIECE_FADE) else {
                self.supply_pieces[index].active = false;
                self.renderer.set_visible(instance, false);
                continue;
            };
            let fade = 1.0 - smoothstep(age, span, span + PIECE_FADE);
            self.renderer.set_transform(instance, pose);
            self.renderer.set_opacity(instance, fade as f32);
            self.renderer.set_visible(instance, true);
        }
    }

    /// Stowage spot `slot` on tank `id` as drawn: where it is and the turn of the
    /// turret (or hull) it rides on, rocking and all.
    fn stow_spot(&self, id: u32, slot: usize) -> Option<(Vec3, Quat)> {
        let view = self
            .tanks
            .get(&id)
            .filter(|view| view.world != Mat4::ZERO)?;
        let model = self.library.tanks.get(&(view.kind, view.team))?;
        let nodes = self.renderer.model_nodes(model.model);
        let joint = if model.stow_on_turret {
            model.turret.index
        } else {
            model.hull.index
        };
        let frame = joint_world(nodes, &view.pose, view.world, joint);
        let (_, rotation, _) = frame.to_scale_rotation_translation();
        Some((frame.transform_point3(model.stow[slot]), rotation))
    }

    fn update_fragments(&mut self, state: &RenderState) {
        let mut gone_shared = Vec::new();
        self.live.clear();
        self.live.extend(state.fragments.iter().map(|f| f.id));
        for (_, view) in self.fragments.extract_if(|id, _| !self.live.contains(id)) {
            self.renderer.remove_instance(view.instance);
            match view.look {
                FragmentLook::Owned(model, _) => self.renderer.remove_model(model),
                FragmentLook::Shared(_, key) => gone_shared.push(key),
                _ => {}
            }
        }
        for key in gone_shared.drain(..) {
            self.release_shared_debris(key);
        }
        for (model, instance) in self.piles.retain(&self.live) {
            self.renderer.remove_instance(instance);
            self.renderer.remove_model(model);
        }
        // Pieces drawn so far this frame, per shape.
        let mut pieces = [0_usize; DEBRIS_SHAPES.len()];
        let relief = self.rig.relief;
        for fragment in &state.fragments {
            if !self.fragments.contains_key(&fragment.id) {
                match self.fragment_view(fragment, &state.covers) {
                    Some(view) => {
                        // A debris model of its own (or a shared look not built ahead).
                        self.busy |= matches!(
                            view.look,
                            FragmentLook::Owned(..) | FragmentLook::Shared(..)
                        );
                        self.fragments.insert(fragment.id, view);
                    }
                    None => continue,
                }
            }
            let cleanup = debris_cleanup_progress(fragment.life) as f32;
            let view = self.fragments.get_mut(&fragment.id).expect("fragment view");
            let mut rotation = quat(fragment.rotation);
            let mut position = vec3(fragment.position);
            let level = position;
            if fragment.structure_parts.is_some() {
                (position, rotation) = settle_structure(relief, position, rotation);
            } else {
                (position, rotation) = relief.settle(position, rotation);
            }
            view.pose = (position, rotation);
            match view.look {
                FragmentLook::Piece => {
                    let shape = fragment.shape.unwrap_or(FragmentShape::Shard);
                    pieces[shape as usize] += 1;
                    let count = pieces[shape as usize];
                    // The piece pool is sized for the largest debris budget.
                    self.renderer
                        .set_visible(view.instance, count <= FRAGMENT_CAPACITY);
                    let emerged = view.emerges_from.map_or(1.0, |from| {
                        let t = ((self.time - from) / LOOSE_EMERGE).clamp(0.0, 1.0);
                        (t * t * (3.0 - 2.0 * t)) as f32
                    });
                    let size = fragment.size as f32 * emerged;
                    let loose =
                        (shape == FragmentShape::Shard).then(|| own::LooseLook::of(fragment.color));
                    let scale = fragment
                        .dimensions
                        .map_or(loose.map_or(Vec3::ONE, |look| look.scale) * size, |d| {
                            vec3(d) * size
                        });
                    let mut rotation = rotation;
                    if loose.is_some_and(|look| look.thin()) {
                        // Flat on the level floor first, then on the ground as that lies.
                        let turn = quat(fragment.rotation);
                        let (laid, turn) = own::lay_flat(level, turn, size, scale.y);
                        (position, rotation) = relief.settle(laid, turn);
                    }
                    let mut matrix =
                        Mat4::from_scale_rotation_translation(scale, rotation, position);
                    // Sinking only moves the matrix's translation.
                    if cleanup != 0.0 {
                        // Project the piece's bounds onto world Y at its resting
                        // rotation: a flat panel descends by its thickness.
                        let bounds = &self.library.debris[&shape].bounds;
                        let extent = (bounds.max - bounds.min).as_vec3();
                        let height = matrix.x_axis.y.abs() * extent.x
                            + matrix.y_axis.y.abs() * extent.y
                            + matrix.z_axis.y.abs() * extent.z;
                        position.y -= cleanup * (height + SINK_MARGIN);
                        matrix.w_axis.y = position.y;
                    }
                    self.renderer.set_transform(view.instance, matrix);
                    let color = loose.map_or(fragment.color, |look| look.color);
                    if view.tint != Some(color) {
                        self.renderer.set_tint(view.instance, hex_to_linear(color));
                        view.tint = Some(color);
                    }
                }
                FragmentLook::Wreck(..) | FragmentLook::Owned(..) | FragmentLook::Shared(..) => {
                    let (scale, bounds) = match &view.look {
                        FragmentLook::Wreck(kind, part) => (
                            vehicle(*kind).scale as f32,
                            self.library.wrecks[&(*kind, *part)].bounds,
                        ),
                        FragmentLook::Owned(_, bounds) | FragmentLook::Shared(bounds, _) => {
                            (1.0, *bounds)
                        }
                        FragmentLook::Piece => unreachable!("handled above"),
                    };
                    let scale = Vec3::splat(scale);
                    let mut world =
                        Mat4::from_scale_rotation_translation(scale, rotation, position);
                    // Sinking only moves the matrix's translation.
                    if cleanup > 0.0 {
                        let sink = *view
                            .sink
                            .get_or_insert_with(|| world_height(&bounds, &world) + SINK_MARGIN);
                        position.y -= cleanup * sink;
                        world.w_axis.y = position.y;
                    }
                    self.renderer.set_transform(view.instance, world);
                    if let FragmentLook::Wreck(..) = view.look {
                        // Burnt paint and team glow darken over the first seconds
                        // (`wreck-aging.ts`), fed per instance to the aging effect.
                        let since = state.elapsed - fragment.created_at.unwrap_or(state.elapsed);
                        let brightness = wreck_brightness(since) as f32;
                        // How upright the piece lies, so embers glow only in a
                        // hull resting on its tracks, never out of an upturned belly.
                        let upright = (rotation * Vec3::Y).y;
                        // Whose paint is left on it.
                        let team = fragment.team.unwrap_or(Team::Blue).index() as f32;
                        self.renderer
                            .set_instance_data(view.instance, [brightness, 1.0, upright, team]);
                    }
                }
            }
            if view.fades {
                self.renderer.set_opacity(view.instance, 1.0 - cleanup);
            }
            if self.piles.tracks(fragment.id) {
                self.piles
                    .observe(fragment.id, view.pose, cleanup > 0.0, self.time);
            }
        }
        self.settle_piles();
        self.layouts.end_frame(self.time);
    }

    /// Bake resting cottage parts into merged chunks, one a frame, and hide their own
    /// views; show again the ones whose chunk broke up. The merges are one-off models,
    /// merged straight into the upload layout and not kept once uploaded.
    fn settle_piles(&mut self) {
        let (layouts, shared, now) = (&mut self.layouts, &self.shared_debris, self.time);
        let plan = self.piles.plan(self.time, |source| {
            let node = shared_debris_key(&source.shape, &source.parts)
                .and_then(|key| shared.get(&key)?.node.clone());
            node.unwrap_or_else(|| layouts.body(source, now))
        });
        for (model, instance) in plan.freed {
            self.renderer.remove_instance(instance);
            self.renderer.remove_model(model);
        }
        if let Some((chunk, parts)) = plan.build {
            let model = self.renderer.add_merged_model(parts, Lifetime::Round);
            if let Some(instance) =
                self.renderer
                    .add_instance(model, Mat4::IDENTITY, Lifetime::Round)
            {
                self.piles.built(chunk, (model, instance));
            }
        }
        for (&id, view) in &self.fragments {
            if self.piles.tracks(id) {
                self.renderer
                    .set_visible(view.instance, !self.piles.merged(id));
            }
        }
    }

    /// A physical debris view: an instanced piece, a wreck part, a timber member,
    /// a watchtower or cottage piece, a section of a crate or a falling crown.
    fn fragment_view(
        &mut self,
        fragment: &RenderFragment,
        covers: &[RenderCover],
    ) -> Option<FragmentView> {
        // A felled tree's fallen parts carry leaves: they sink away rather than fade, so
        // their alpha-tested leaves never turn into a blended sheet.
        let mut leafy = false;
        let (model, look) = if let (Some(parts), Some(structure)) =
            (fragment.structure_parts, fragment.structure_id)
        {
            // A structure's parts that fell together, drawn as they stood about its
            // ground centre, where the body started.
            let cover = covers.iter().find(|cover| cover.id == structure)?;
            let source = DebrisSource {
                cover: structure,
                shape: CoverShape::from(cover),
                parts,
            };
            if let Some(key) = shared_debris_key(&source.shape, &parts) {
                let shared = self.shared_structure_debris(&source.shape, &parts, key);
                shared.users += 1;
                let (model, bounds) = (shared.look.model, shared.look.bounds);
                self.queue_landing_looks(fragment.id, structure, &source.shape, &parts);
                self.piles
                    .track(fragment.id, structure, source, None, self.time);
                (model, FragmentLook::Shared(bounds, key))
            } else if source.shape.kind == CoverKind::Tree {
                leafy = true;
                // The boughs it dropped as it was hit fell on their own: they stay off it.
                let shed = self
                    .covers
                    .get(&structure)
                    .and_then(|view| view.tree.as_ref())
                    .map_or(0, |tree| tree.branch_stage);
                let node = tree_debris(&source.shape, &parts, shed);
                owned_look(&mut self.renderer, &node, false)
            } else {
                // A cottage's bodies falling over a collapse are cut from one build of
                // its pieces.
                let node = self.layouts.body(&source, self.time);
                let look = structure_debris_look(&mut self.renderer, &node);
                self.piles
                    .track(fragment.id, structure, source, Some(node), self.time);
                look
            }
        } else if let Some(kind) = fragment.wreck {
            let part = fragment.part.unwrap_or(WreckPart::Hull);
            let model = self.library.wreck(&mut self.renderer, kind, part).model;
            (model, FragmentLook::Wreck(kind, part))
        } else {
            let shape = fragment.shape.unwrap_or(FragmentShape::Shard);
            let model = self.library.debris(&mut self.renderer, shape).model;
            (model, FragmentLook::Piece)
        };
        let instance = self
            .renderer
            .add_instance(model, Mat4::IDENTITY, Lifetime::Round)?;
        Some(FragmentView {
            instance,
            look,
            // A watchtower's pieces fade where they lie, its tangle's top first, rather
            // than sinking through what lies under them; other structures' pieces sink
            // away, each once nothing lies over it.
            sink: (fragment.structure_parts.is_some()
                && fragment.source_kind == Some(CoverKind::Tower))
            .then_some(0.0),
            fades: !leafy,
            pose: (vec3(fragment.position), quat(fragment.rotation)),
            emerges_from: (fragment.source_kind == Some(CoverKind::House)
                && fragment.structure_parts.is_none())
            .then_some(self.time),
            tint: None,
        })
    }

    fn update_mines(&mut self, state: &RenderState) {
        self.live.clear();
        self.live.extend(state.mines.iter().map(|mine| mine.id));
        for (_, view) in self.mines.extract_if(|id, _| !self.live.contains(id)) {
            self.renderer.remove_instance(view.instance);
        }
        let blink = (self.time * 10.0).sin() > 0.0;
        self.pad_decks.sync(state);
        for mine in &state.mines {
            if !self.mines.contains_key(&mine.id) {
                let (model, light) = {
                    let model = self.library.mine(&mut self.renderer, mine.team);
                    (model.model, model.light)
                };
                let instance = self
                    .renderer
                    .add_instance(
                        model,
                        self.rig.relief.frame(mine.x, mine.z)
                            * Mat4::from_translation(Vec3::new(
                                mine.x as f32,
                                own::mine_lift(&self.pad_decks, mine.x, mine.z) as f32,
                                mine.z as f32,
                            )),
                        Lifetime::Round,
                    )
                    .expect("mine model");
                self.mines.insert(mine.id, MineView { instance, light });
            }
            let view = &self.mines[&mine.id];
            self.renderer
                .set_node_visible(view.instance, view.light, mine.arm > 0.0 || blink);
        }
    }
}

/// Whether a cover's model is shaped by the rolling ground where it stands
/// (`models::stand_cover`), rather than raised whole.
fn shaped_by_ground(cover: &RenderCover) -> bool {
    senda_stand(cover.kind, cover.color) != SendaStand::Post
}

/// A structure's falling part on rolling ground. It starts out about the structure's
/// ground centre, upright as the structure stood, and lies along the slope once fallen.
fn settle_structure(relief: Relief, position: Vec3, rotation: Quat) -> (Vec3, Quat) {
    if relief.is_flat() {
        return (position, rotation);
    }
    let fallen = (1.0 - (rotation * Vec3::Y).y).clamp(0.0, 1.0);
    let lean = relief.lean(f64::from(position.x), f64::from(position.z));
    let rotation = Quat::IDENTITY.slerp(lean, fallen) * rotation;
    (relief.raise(position), rotation)
}

/// Joint names of covers in the combined static-cover model.
const COMBINED_JOINT: &str = "cover:";

fn combined_joint(id: u32) -> String {
    format!("{COMBINED_JOINT}{id}")
}

/// A tree's damage joints among `nodes[range]` (its model, or its cover joint's
/// span in the combined model; joints of one tree are contiguous, crown order).
fn tree_view(
    nodes: &[crate::model::ModelNode],
    parts: &TreeParts,
    range: std::ops::Range<usize>,
    cover: &RenderCover,
) -> TreeView {
    let shape = TreeShape {
        x: cover.x,
        z: cover.z,
        w: cover.w,
        d: cover.d,
        h: cover.h,
    };
    let find = |name: &str| {
        range
            .clone()
            .find(|&index| nodes[index].name == name)
            .unwrap_or_else(|| panic!("tree joint {name}"))
    };
    let crown = find(tree_part::CROWN);
    let joints = range
        .clone()
        .filter(|&index| TreeParts::is_branch(&nodes[index].name));
    TreeView {
        crown,
        cut: find(tree_part::CUT_SURFACE),
        branches: parts
            .branches
            .iter()
            .zip(joints)
            .map(|(branch, joint)| BranchView {
                joint,
                drop_stage: branch.drop_stage,
                crown_child: branch.crown_child,
                shown: true,
            })
            .collect(),
        branch_stage: 0,
        crown_rest: nodes[crown].rest,
        pivot: tree_proportions(shape.x, shape.z, shape.w, shape.d, shape.h).stump_height as f32,
        leaves: LeafCrown {
            x: cover.x,
            z: cover.z,
            foliage: {
                let mut foliage = tree_foliage(&shape);
                // The Neighborhood's parkway sycamores shed the tan leaves they wear.
                if is_street_tree(cover.color) {
                    foliage.color = cover.color;
                }
                foliage
            },
        },
        shudder: None,
    }
}

/// A structure's fallen parts' model, fading as it is cleared away and drawing no
/// ambient occlusion depth while it falls.
fn structure_debris_look(renderer: &mut Renderer, node: &Node) -> (ModelId, FragmentLook) {
    let bounds = node_bounds(node, DMat4::IDENTITY);
    let model = renderer.add_falling_debris_model(node, Lifetime::Round);
    (model, FragmentLook::Owned(model, bounds))
}

/// A debris look with a model of its own, built for this round: one that fades as it
/// is cleared away, unless `fades` is false (a felled crown only sinks).
fn owned_look(renderer: &mut Renderer, node: &Node, fades: bool) -> (ModelId, FragmentLook) {
    let bounds = node_bounds(node, DMat4::IDENTITY);
    let model = if fades {
        renderer.add_fading_model(node, Lifetime::Round)
    } else {
        renderer.add_model(node, Lifetime::Round)
    };
    (model, FragmentLook::Owned(model, bounds))
}

fn environment(look: &ThemeLook) -> Environment {
    Environment {
        background: look.sky,
        fog: Some(Fog {
            color: look.sky,
            near: look.fog_near,
            far: look.fog_far,
        }),
        sky_color: look.fill_color,
        ground_color: look.fill_ground,
        hemisphere_intensity: look.fill_intensity,
        sun_color: look.sun_color,
        sun_intensity: look.sun_intensity,
        sun_position: look.sun_position,
        sun_target: Vec3::ZERO,
        exposure: 1.0,
        // Every theme reflects its sky at full strength (see `environment_radiance`).
        reflections: 1.0,
    }
}

impl Flags {
    fn new(renderer: &mut Renderer, random: &mut CosmeticRandom) -> Self {
        let flags = flags_model();
        debug_assert!(flags.find(FLAG_CLOTH_NODE).is_some());
        let model = renderer.add_model(&flags, Lifetime::Shared);
        let instance = renderer
            .add_instance(model, Mat4::IDENTITY, Lifetime::Shared)
            .expect("flag model");
        Self {
            instance,
            wind_from: random_wind(random),
            wind_to: random_wind(random),
            wind_start: 0.0,
            wind_duration: 3.0 + random.next_f64() * 4.0,
        }
    }

    /// One breeze for the whole arena, easing toward a new random target every
    /// 3–7 seconds.
    fn update(&mut self, renderer: &mut Renderer, time: f64, random: &mut CosmeticRandom) {
        while time >= self.wind_start + self.wind_duration {
            self.wind_start += self.wind_duration;
            self.wind_from = self.wind_to;
            self.wind_to = random_wind(random);
            self.wind_duration = 3.0 + random.next_f64() * 4.0;
        }
        let progress = ((time - self.wind_start) / self.wind_duration).max(0.0);
        let blend = smoothstep(progress, 0.0, 1.0);
        let gust = lerp(self.wind_from.0, self.wind_to.0, blend) as f32;
        let direction = lerp(self.wind_from.1, self.wind_to.1, blend);
        let (sin, cos) = direction.sin_cos();
        renderer.set_instance_data(self.instance, [gust, sin as f32, cos as f32, 0.0]);
    }
}

fn random_wind(random: &mut CosmeticRandom) -> (f64, f64) {
    (
        0.15 + random.next_f64() * 0.85,
        (random.next_f64() - 0.5) * 1.3,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_hit_widens_the_ring_only_in_place_of_a_hidden_overhead_sight() {
        let kind = VehicleKind::Balanced;
        let normal = player_ring_scale(kind, false, true);
        let hit = player_ring_scale(kind, true, true);
        assert!(hit.x > normal.x && hit.z > normal.z);
        assert_eq!(hit.y, 1.0, "keep both layers just above the spawn pad");
        assert_eq!(player_ring_scale(kind, true, false), normal);
    }

    #[test]
    fn a_hit_cannot_follow_another_viewer_or_life() {
        let mut viewer = RenderTank {
            id: 1,
            life: 7,
            alive: true,
            human: true,
            ..Default::default()
        };
        let mut bound = None;
        assert!(same_hit_viewer(&mut bound, Some(&viewer)));
        assert!(same_hit_viewer(&mut bound, Some(&viewer)));
        viewer.id = 2;
        assert!(!same_hit_viewer(&mut bound, Some(&viewer)));
        viewer.id = 1;
        viewer.life += 1;
        assert!(!same_hit_viewer(&mut bound, Some(&viewer)));
        assert!(same_hit_viewer(&mut None, Some(&viewer)));
        viewer.bot = true;
        assert!(!same_hit_viewer(&mut None, Some(&viewer)));
        viewer.bot = false;
        viewer.alive = false;
        assert!(!same_hit_viewer(&mut None, Some(&viewer)));
        assert!(!same_hit_viewer(&mut None, None));
    }
}
