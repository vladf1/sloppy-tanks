//! Models presentation owns: world-space HUD (tank bars, reticle, player ring
//! and spawn pulse), pickup pallets, mines and debris
//! pieces. Ports of `tank-bars.ts`, `reticle.ts` and the model parts of
//! `presentation.ts`; pickup gems, flags, pads, floors and scenery come from
//! `sloppy_core::models`.
//!
//! Named nodes are joints that instances pose or hide; their names are the
//! constants below. Materials are built once per model; presentation caches the
//! prepared models for the whole session.

use std::f64::consts::PI;
use std::sync::Arc;

use glam::{DVec2, DVec3, Mat3, Quat, Vec3};
use sloppy_core::geometry::math::hex_to_linear;
use sloppy_core::geometry::{
    Mesh, Shape, box_geometry, circle_geometry, cylinder_geometry, merge_geometries,
    plane_geometry, ring_geometry, rounded_box_geometry, shape_geometry,
};
use sloppy_core::models::{
    BarrelScrap, DEFAULT_BOX_RADIUS, TEAM_COLORS, barrel_scrap_geometry, paint, pickup_board,
    pickup_pallet, pickup_parcel, put, shadowed, siding_box, vertex_material,
};
use sloppy_core::scene::{Color, Material, Node, Side};
use sloppy_core::sim::data::{MINE_RADIUS, pickup};
use sloppy_core::sim::senda_layout::street_lamp_look;
use sloppy_core::sim::senda_yards::{YARD_GATE_COLOR, YARD_VIEW_COLOR};
use sloppy_core::sim::{FragmentShape, PickupKind, Team};

use super::hud::{CRITICAL_COLOR, HEALTHY_COLOR, METER_LOW_Y, WARNING_COLOR};
use crate::effects::spawn_pad_decks::SpawnPadDecks;

/// Joint names.
pub mod joint {
    /// Tank bar hull fill, one per health color; scaled along x by the ratio.
    pub const BAR_FILLS: [&str; 3] = ["bar-fill-high", "bar-fill-mid", "bar-fill-low"];
    /// The dark warm chunk a hit took, trailing the fill down; scaled along x.
    pub const BAR_TRAIL: &str = "bar-trail";
    pub const BAR_RANKS: [&str; 3] = ["bar-rank-1", "bar-rank-2", "bar-rank-3"];
    pub const BAR_SHIELD: &str = "bar-shield";
    pub const BAR_SHIELD_FILL: &str = "bar-shield-fill";
    pub const BAR_SPAWN: &str = "bar-spawn";
    pub const BAR_SPAWN_FILL: &str = "bar-spawn-fill";
    /// Reticle ink and centre, one set per state.
    pub const RETICLE_READY: &str = "reticle-ready";
    pub const RETICLE_RELOADING: &str = "reticle-reloading";
    pub const RETICLE_CONFIRMED: &str = "reticle-confirmed";
    /// The blinking cap of a mine.
    pub const MINE_LIGHT: &str = "mine-light";
}

/// Custom effects presentation registers (WGSL beside this file).
pub const FLAG_CLOTH_EFFECT: &str = sloppy_core::models::effects_props::FLAG_CLOTH;

pub const SPAWN_PROTECTION_COLOR: u32 = 0xffdf86;
/// The hull fill's full width and height; the track and rim frame it.
const BAR_WIDTH: f64 = 1.7;
const BAR_FILL_HEIGHT: f64 = 0.18;
/// The bar's outer width, which presentation keeps to a share of the screen.
pub const BAR_RIM_WIDTH: f64 = 1.84;
const BAR_RIM_HEIGHT: f64 = 0.32;
/// The team edge round a bar: the teams' colours a shade deeper than their paint, so
/// the unlit edge names the side without glowing louder than the fill it frames.
const BAR_EDGE_COLORS: [u32; 2] = [0x2a78d0, 0xc22c3c];
/// Hull segments, as the page HUD's bar shows them.
const BAR_SEGMENTS: usize = 4;
const METER_FILL_WIDTH: f64 = 1.34;
const METER_FILL_X: f64 = -0.51;

fn arc(mesh: Mesh) -> Arc<Mesh> {
    Arc::new(mesh)
}

/// World-space HUD paint: unlit, drawn over everything in the transparent pass.
fn hud_material(color: u32) -> Arc<Material> {
    Arc::new(Material {
        depth_test: false,
        depth_write: false,
        transparent: true,
        tone_mapped: false,
        ..Material::basic(color)
    })
}

fn mesh(mesh: Arc<Mesh>, material: Arc<Material>, render_order: i32) -> Node {
    let mut node = Node::mesh(mesh, material);
    if let Some(drawable) = &mut node.drawable {
        drawable.render_order = render_order;
    }
    node
}

fn at(mut node: Node, x: f64, y: f64, z: f64) -> Node {
    node.position = DVec3::new(x, y, z);
    node
}

fn named(mut node: Node, name: &str) -> Node {
    node.name = name.into();
    node
}

fn flat(mut node: Node) -> Node {
    node.set_rotation_euler(-PI / 2.0, 0.0, 0.0);
    node
}

fn polygon(points: &[[f64; 2]]) -> Mesh {
    let points: Vec<DVec2> = points.iter().map(|p| DVec2::new(p[0], p[1])).collect();
    shape_geometry(&[Shape::from_points(&points)])
}

fn translated(mut mesh: Mesh, x: f64, y: f64, z: f64) -> Mesh {
    mesh.translate(x, y, z);
    mesh
}

/// Pickup armor badge or spawn timer: a rimmed badge and a fill bar.
fn protection_meter(name: &str, fill_name: &str, color: u32, segmented: bool) -> Node {
    let paint = hud_material(color);
    let dark = hud_material(0x07141f);
    let badge_shape = arc(polygon(&[
        [-0.13, 0.12],
        [0.13, 0.12],
        [0.11, -0.035],
        [0.0, -0.14],
        [-0.11, -0.035],
    ]));
    let mut group = Node::group(name);
    let mut rim = at(mesh(badge_shape.clone(), dark.clone(), 13), -0.8, 0.0, 0.0);
    rim.scale = DVec3::splat(1.3);
    group.children.push(rim);
    group
        .children
        .push(at(mesh(badge_shape, paint.clone(), 14), -0.8, 0.0, 0.0));
    group.children.push(at(
        mesh(arc(plane_geometry(1.42, 0.18)), dark.clone(), 13),
        0.16,
        0.0,
        0.0,
    ));
    let fill = arc(translated(
        plane_geometry(METER_FILL_WIDTH, 0.1),
        METER_FILL_WIDTH / 2.0,
        0.0,
        0.0,
    ));
    group.children.push(named(
        at(mesh(fill, paint, 14), METER_FILL_X, 0.0, 0.0),
        fill_name,
    ));
    // Three charge sections distinguish pickup armor from the continuous spawn timer.
    if segmented {
        let divider = arc(plane_geometry(0.035, 0.12));
        for fraction in [1.0 / 3.0, 2.0 / 3.0] {
            group.children.push(at(
                mesh(divider.clone(), dark.clone(), 15),
                METER_FILL_X + METER_FILL_WIDTH * fraction,
                0.0,
                0.0,
            ));
        }
    }
    group.visible = false;
    group
}

/// A rectangle with rounded corners, centred on the origin, facing +z.
fn rounded_rect(width: f64, height: f64, radius: f64) -> Mesh {
    shape_geometry(&[rounded_rect_shape(width, height, radius)])
}

fn rounded_rect_shape(width: f64, height: f64, radius: f64) -> Shape {
    const CORNER_STEPS: usize = 4;
    let r = radius.min(height / 2.0).min(width / 2.0);
    let (hw, hh) = (width / 2.0 - r, height / 2.0 - r);
    let mut points = Vec::with_capacity(4 * (CORNER_STEPS + 1));
    for (i, (cx, cy)) in [(hw, hh), (-hw, hh), (-hw, -hh), (hw, -hh)]
        .into_iter()
        .enumerate()
    {
        for step in 0..=CORNER_STEPS {
            let angle = (i as f64 + step as f64 / CORNER_STEPS as f64) * PI / 2.0;
            points.push([cx + r * angle.cos(), cy + r * angle.sin()]);
        }
    }
    let points: Vec<DVec2> = points.iter().map(|p| DVec2::new(p[0], p[1])).collect();
    Shape::from_points(&points)
}

/// World-space HUD paint with its own opacity.
fn hud_paint(color: u32, opacity: f32) -> Arc<Material> {
    Arc::new(Material {
        opacity,
        ..(*hud_material(color)).clone()
    })
}

/// One shared bar per team and silhouette. Without a followed tank neither
/// side is an enemy.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct BarStyle {
    team: Team,
    enemy: bool,
}

impl BarStyle {
    pub fn new(team: Team, viewer: Option<Team>) -> Self {
        Self {
            team,
            enemy: viewer == Some(team.opponent()),
        }
    }
}

/// The hull bar with its three health colors, the shield
/// and spawn meters, and one to three rank chevrons. Billboarded by the instance.
/// The fill is green, amber or red like the page HUD's hull bar, whatever the team: a
/// team-coloured edge names the side. Only enemies have a pointer under the bar,
/// part of the existing rim and edge meshes so it costs no extra draw. A
/// dark rounded rim keeps it legible on bright grass and pale concrete; the empty track
/// stays a visible navy so lost hull reads at a glance, a dark ember trail shows the
/// chunk the last hit took, and a sheen and segment notches give the fill the page
/// HUD's look.
pub fn tank_bar(style: BarStyle) -> Node {
    let mut bar = Node::group("tank-bar");
    let below = -BAR_RIM_HEIGHT / 2.0;
    let rim = rounded_rect_shape(BAR_RIM_WIDTH, BAR_RIM_HEIGHT, 0.08);
    let frame = |shape, half_width: f64, top, depth| {
        if !style.enemy {
            return arc(shape_geometry(&[shape]));
        }
        let pointer = Shape::from_points(&[
            DVec2::new(-half_width, below + top),
            DVec2::new(0.0, below - depth),
            DVec2::new(half_width, below + top),
        ]);
        arc(shape_geometry(&[shape, pointer]))
    };
    bar.children.push(mesh(
        frame(rim, 0.15, 0.01, 0.15),
        hud_paint(0x050a12, 0.9),
        10,
    ));
    let mut edge = rounded_rect_shape(BAR_RIM_WIDTH + 0.11, BAR_RIM_HEIGHT + 0.11, 0.135);
    edge.holes
        .push(rounded_rect_shape(BAR_RIM_WIDTH - 0.02, BAR_RIM_HEIGHT - 0.02, 0.07).outline);
    bar.children.push(at(
        mesh(
            frame(edge, 0.095, -0.005, 0.105),
            hud_material(BAR_EDGE_COLORS[style.team.index()]),
            12,
        ),
        0.0,
        0.0,
        0.006,
    ));
    bar.children.push(at(
        mesh(
            arc(rounded_rect(BAR_WIDTH + 0.06, BAR_FILL_HEIGHT + 0.06, 0.06)),
            hud_paint(0x1a2638, 0.96),
            11,
        ),
        0.0,
        0.0,
        0.005,
    ));
    let fill = arc(translated(
        rounded_rect(BAR_WIDTH, BAR_FILL_HEIGHT, 0.045),
        BAR_WIDTH / 2.0,
        0.0,
        0.0,
    ));
    let mut trail = named(
        at(
            mesh(fill.clone(), hud_paint(0xa8432a, 0.95), 12),
            -BAR_WIDTH / 2.0,
            0.0,
            0.008,
        ),
        joint::BAR_TRAIL,
    );
    trail.visible = false;
    bar.children.push(trail);
    let colors = [HEALTHY_COLOR, WARNING_COLOR, CRITICAL_COLOR];
    // A glassy highlight along the top of the fill, scaled with it.
    let sheen = arc(translated(
        rounded_rect(BAR_WIDTH - 0.03, 0.035, 0.0175),
        BAR_WIDTH / 2.0,
        BAR_FILL_HEIGHT / 2.0 - 0.032,
        0.002,
    ));
    let sheen_paint = hud_paint(0xffffff, 0.3);
    for (name, color) in joint::BAR_FILLS.iter().zip(colors) {
        let mut node = named(
            at(
                mesh(fill.clone(), hud_material(color), 13),
                -BAR_WIDTH / 2.0,
                0.0,
                0.01,
            ),
            name,
        );
        node.children
            .push(mesh(sheen.clone(), sheen_paint.clone(), 14));
        node.visible = false;
        bar.children.push(node);
    }
    let notches: Vec<Shape> = (1..BAR_SEGMENTS)
        .map(|i| {
            let x = -BAR_WIDTH / 2.0 + BAR_WIDTH * i as f64 / BAR_SEGMENTS as f64;
            let (hw, hh) = (0.016, BAR_FILL_HEIGHT / 2.0 + 0.01);
            Shape::from_points(&[
                DVec2::new(x - hw, -hh),
                DVec2::new(x + hw, -hh),
                DVec2::new(x + hw, hh),
                DVec2::new(x - hw, hh),
            ])
        })
        .collect();
    bar.children.push(at(
        mesh(arc(shape_geometry(&notches)), hud_paint(0x050a12, 0.7), 15),
        0.0,
        0.0,
        0.014,
    ));
    bar.children.push(at(
        protection_meter(
            joint::BAR_SHIELD,
            joint::BAR_SHIELD_FILL,
            pickup(PickupKind::Shield).color,
            true,
        ),
        0.0,
        METER_LOW_Y,
        0.0,
    ));
    bar.children.push(protection_meter(
        joint::BAR_SPAWN,
        joint::BAR_SPAWN_FILL,
        SPAWN_PROTECTION_COLOR,
        false,
    ));
    let chevron = arc(polygon(&[
        [-0.16, -0.015],
        [0.0, 0.075],
        [0.16, -0.015],
        [0.16, -0.075],
        [0.0, 0.015],
        [-0.16, -0.075],
    ]));
    let gold = hud_material(0xffd477);
    for (i, name) in joint::BAR_RANKS.iter().enumerate() {
        let mut node = named(
            at(
                mesh(chevron.clone(), gold.clone(), 16),
                -1.2,
                0.15 - i as f64 * 0.15,
                0.015,
            ),
            name,
        );
        node.visible = false;
        bar.children.push(node);
    }
    bar
}

fn reticle_material(color: u32, opacity: f32) -> Arc<Material> {
    Arc::new(Material {
        side: Side::Double,
        opacity,
        ..(*hud_material(color)).clone()
    })
}

/// Ring, ticks and centre in one paint (`createReticle`), lying flat. The ring and its
/// four ticks are one mesh, so each paint is a single draw.
fn reticle_layer(outline: bool, ink: Arc<Material>, center: Option<Arc<Material>>) -> Vec<Node> {
    let order = if outline { 50 } else { 51 };
    // The ink is bold enough to hold against a bright sky in the turret seat, and the dark
    // outline frames it on every side.
    let (inner, outer) = if outline {
        (0.35, 0.69)
    } else {
        (0.445, 0.585)
    };
    let (length, width) = if outline { (0.49, 0.24) } else { (0.31, 0.095) };
    let ring = ring_geometry(inner, outer, 40);
    let ticks: Vec<Mesh> = [(-0.83, 0.0), (0.83, 0.0), (0.0, -0.83), (0.0, 0.83)]
        .into_iter()
        .map(|(x, y)| {
            let (w, h) = if x == 0.0 {
                (width, length)
            } else {
                (length, width)
            };
            translated(plane_geometry(w, h), x, y, 0.0)
        })
        .collect();
    let parts: Vec<&Mesh> = std::iter::once(&ring).chain(ticks.iter()).collect();
    let mut sight = merge_geometries(&parts).expect("ring and ticks share a layout");
    sight.rotate_x(-PI / 2.0);
    let mut nodes = vec![mesh(arc(sight), ink, order)];
    if let Some(center) = center {
        nodes.push(flat(mesh(arc(circle_geometry(0.075, 16)), center, 52)));
    }
    nodes
}

/// `createReticle()`: a two-tone reticle, legible over bright ground, paint and
/// cover. The ink has three looks (ready, reloading, hit confirmed), toggled by
/// joint visibility.
pub fn reticle() -> Node {
    let mut root = Node::group("reticle");
    root.children
        .extend(reticle_layer(true, reticle_material(0x081626, 1.0), None));
    for (name, ink, center, opacity) in [
        (joint::RETICLE_READY, 0xfff9da, 0xffdf38, 1.0),
        (joint::RETICLE_RELOADING, 0xfff9da, 0xffdf38, 0.3),
        (joint::RETICLE_CONFIRMED, 0xffffff, 0xffffff, 1.0),
    ] {
        let mut group = Node::group(name);
        group.children = reticle_layer(
            false,
            reticle_material(ink, opacity),
            Some(reticle_material(center, opacity)),
        );
        group.visible = name == joint::RETICLE_READY;
        root.children.push(group);
    }
    root
}

/// The aim marks' ink is white, which presentation tints (pale, or hot on a target);
/// the dark outline frames it on sand and snow alike, as the reticle's does.
const AIM_OUTLINE: f64 = 0.07;

/// A touch aim mark lying flat, from the ink's outline on the ground plane (x, z),
/// with the outline drawn `AIM_OUTLINE` wider beneath it.
fn aim_mark(name: &str, outline: &[[f64; 2]], ink: &[[f64; 2]]) -> Node {
    // `flat` lays the shape's -y along +z.
    let ground = |points: &[[f64; 2]]| {
        let points: Vec<[f64; 2]> = points.iter().map(|&[x, z]| [x, -z]).collect();
        arc(polygon(&points))
    };
    let mut root = Node::group(name);
    for (shape, color, opacity, order) in [
        (ground(outline), 0x081626, 0.7, 50),
        (ground(ink), 0xffffff, 1.0, 51),
    ] {
        root.children
            .push(flat(mesh(shape, reticle_material(color, opacity), order)));
    }
    root
}

/// A chevron pointing along +z, `w` wide each side, from `back` to `tip`, its arms
/// `t` thick along z.
fn chevron_outline(w: f64, back: f64, tip: f64, t: f64) -> [[f64; 2]; 6] {
    [
        [-w, back],
        [-w, back + t],
        [0.0, tip],
        [w, back + t],
        [w, back],
        [0.0, tip - t],
    ]
}

/// The touch aim line's mark, a chevron pointing the way the shell flies (+z), about
/// three quarters of a metre across: presentation strings them along the shell's path.
pub fn aim_chevron() -> Node {
    let g = AIM_OUTLINE;
    let (w, back, tip, t) = (0.375, -0.3, 0.3, 0.26);
    aim_mark(
        "aim-chevron",
        &chevron_outline(w + g, back - g, tip + g, t + 2.0 * g),
        &chevron_outline(w, back, tip, t),
    )
}

/// Where the aim line's shell ricochets: a small diamond.
pub fn aim_bounce() -> Node {
    let diamond = |r: f64| [[0.0, r], [r, 0.0], [0.0, -r], [-r, 0.0]];
    aim_mark("aim-bounce", &diamond(0.3 + AIM_OUTLINE), &diamond(0.3))
}

/// Where the aim line's shell stops against a wall or a friendly hull: a bar across
/// the way it flies (+z).
pub fn aim_stop() -> Node {
    let bar = |w: f64, d: f64| [[-w, -d], [w, -d], [w, d], [-w, d]];
    aim_mark(
        "aim-stop",
        &bar(0.62 + AIM_OUTLINE, 0.1 + AIM_OUTLINE),
        &bar(0.62, 0.1),
    )
}

/// One corner of the brackets round a targeted tank: an L whose corner sits at the
/// origin and whose arms run back along -x and -z, so a quarter turn places the next.
pub fn aim_bracket() -> Node {
    let corner = |a: f64, t: f64, g: f64| {
        [
            [g, g],
            [-a - g, g],
            [-a - g, -t - g],
            [-t - g, -t - g],
            [-t - g, -a - g],
            [g, -a - g],
        ]
    };
    aim_mark(
        "aim-bracket",
        &corner(1.0, 0.24, AIM_OUTLINE),
        &corner(1.0, 0.24, 0.0),
    )
}

/// World heights of the player ring's dark rim and yellow paint. The player spawns
/// on a pad, so both clear the tallest spawn-pad deck (the village and extra-level
/// badge tops out at 0.2325 m) by more than the depth precision of the farthest
/// camera: at the TypeScript heights (0.1 and 0.12, also scaled by the vehicle) the
/// ring sat just under the harbor deck and z-fought with it, and it was buried in
/// the village and quarry pads. Presentation scales the ring's radius, not these.
pub const PLAYER_RING_RIM_HEIGHT: f64 = 0.26;
pub const PLAYER_RING_PAINT_HEIGHT: f64 = 0.28;
/// The spawn pulse spreads just above the ring, clear of the pad it marks.
pub const SPAWN_PULSE_HEIGHT: f64 = 0.3;

/// A thin dark rim reads on sand; the yellow ring identifies the player on either team.
pub fn player_ring() -> Node {
    let mut root = Node::group("player-ring");
    for (inner, outer, color, y) in [
        (1.48, 1.9, 0x172f4a, PLAYER_RING_RIM_HEIGHT),
        (1.56, 1.8, 0xffe522, PLAYER_RING_PAINT_HEIGHT),
    ] {
        let material = Arc::new(Material {
            side: Side::Double,
            tone_mapped: false,
            ..Material::basic(color)
        });
        root.children.push(at(
            flat(mesh(arc(ring_geometry(inner, outer, 48)), material, 0)),
            0.0,
            y,
            0.0,
        ));
    }
    root
}

/// The spawn cue: a yellow ring pulsing outward; instance opacity fades it.
pub fn spawn_pulse() -> Node {
    let material = Arc::new(Material {
        transparent: true,
        depth_write: false,
        side: Side::Double,
        tone_mapped: false,
        ..Material::basic(0xffe522)
    });
    let mut root = Node::group("spawn-pulse");
    root.children
        .push(flat(mesh(arc(ring_geometry(1.8, 1.96, 48)), material, 0)));
    root
}

/// The pallet under every pickup, shared by every kind: bare planks, the smoke
/// grenade and the scuffed ground round them (`sloppy_core::models::pickup_pallet`).
pub fn pickup_base() -> Node {
    let mut root = Node::group("pickup");
    root.children.push(pickup_pallet());
    root
}

/// The piece of `kind`'s stock a collected drop sends aboard the tank that took it
/// (`sloppy_core::models::pickup_parcel`).
pub fn pickup_parcel_model(kind: PickupKind) -> Node {
    let mut root = Node::group("pickup-parcel");
    root.children.push(pickup_parcel(kind));
    root
}

/// A board a collected drop's load throws off as it breaks open
/// (`sloppy_core::models::pickup_board`).
pub fn pickup_board_model() -> Node {
    let mut root = Node::group("pickup-board");
    root.children.push(pickup_board());
    root
}

/// How far to raise a mine at `(x, z)` so it lies on a spawn pad's deck rather
/// than inside it; zero on open ground. Only the drawn model moves: the mine's
/// simulated position and trigger radius stay on the ground plane.
pub fn mine_lift(pads: &SpawnPadDecks, x: f64, z: f64) -> f64 {
    pads.top_within(x, z, MINE_RADIUS).unwrap_or(0.0)
}

/// A mine's section from its foot to the middle of its plate: (radius, height, sRGB
/// colour of the band from there to the next), metres. Dug earth lies dark round its foot,
/// where it also stands for the shade under it. The mine is dark all over, to stand out on
/// pale cobbles, sand and concrete, but for the worn edge of its steel lip, a thin bright
/// line that finds it on dark ground and in shade (a wide one matched the cobbles).
const MINE_SECTION: [(f64, f64, u32); 8] = [
    (0.6, 0.036, 0x1c1814),
    (MINE_RADIUS, 0.055, 0x161512),
    (MINE_RADIUS, 0.15, 0x22261f),
    (0.44, 0.198, 0xa8a79b),
    (0.39, 0.205, 0x262b25),
    (0.36, 0.182, 0x141613),
    (0.33, 0.198, 0x2b342c),
    (0.0, 0.205, 0x2b342c),
];
const MINE_SIDES: usize = 20;
/// The section's band that is the lip's top, and how far its sides differ from its
/// colour where tracks and boots scuffed it.
const MINE_LIP: usize = 3;
const MINE_LIP_WEAR: [f64; 5] = [1.0, 0.86, 1.04, 0.72, 0.95];
/// The unlit lens on the plate, which shows the team between blinks by its shape, the
/// lamp's own disc or diamond, this far out from the middle. It is plain dark glass: any
/// team colour in it took from the flash.
const MINE_MARK: [f64; 2] = [0.265, 0.31];
const MINE_MARK_HEIGHT: f64 = 0.212;
const MINE_LENS: u32 = 0x10140f;
/// The lamp's half width: a disc's radius or half a square's side.
const MINE_LAMP: f64 = 0.21;
/// The lit lamp's own light by team and its strength, so that it flashes as hard in
/// shade as in the sun. Red stays pure: any paler, it turned salmon in the sun.
const MINE_LAMP_LIGHT: [u32; 2] = [0x3aa4ff, 0xff1010];
const MINE_LAMP_STRENGTH: f32 = 0.9;

/// The mine but for its lamp, one vertex-coloured mesh.
fn mine_body(team: Team) -> Mesh {
    let mut body = Mesh::default();
    let mut indices = Vec::new();
    let mut vertex = |p: DVec3, normal: DVec3, color: [f64; 3]| {
        body.positions.push(p.as_vec3().to_array());
        body.normals.push(normal.as_vec3().to_array());
        body.uvs.push([0.0, 0.0]);
        body.colors.push(color.map(|c| c as f32));
        body.positions.len() as u32 - 1
    };
    let around = |k: usize, sides: usize| {
        let angle = k as f64 / sides as f64 * 2.0 * PI;
        DVec3::new(angle.cos(), 0.0, angle.sin())
    };
    for (band, edges) in MINE_SECTION.windows(2).enumerate() {
        let [(r0, y0, color), (r1, y1, _)] = [edges[0], edges[1]];
        let color = hex_to_linear(color);
        // Outward and up: the section climbs toward the middle.
        let slope = DVec2::new(y1 - y0, r0 - r1).normalize();
        for k in 0..MINE_SIDES {
            let worn = if band == MINE_LIP {
                MINE_LIP_WEAR[k * 7 % MINE_LIP_WEAR.len()]
            } else {
                1.0
            };
            let color = color.map(|c| c * worn);
            let [a, b] = [k, k + 1].map(|k| around(k, MINE_SIDES));
            let mut corner = |out: DVec3, r: f64, y: f64| {
                let normal = out * slope.x + DVec3::Y * slope.y;
                vertex(out * r + DVec3::Y * y, normal, color)
            };
            let quad = [
                corner(a, r0, y0),
                corner(b, r0, y0),
                corner(b, r1, y1),
                corner(a, r1, y1),
            ];
            indices.extend([quad[0], quad[2], quad[1]]);
            if r1 > 0.0 {
                indices.extend([quad[0], quad[3], quad[2]]);
            }
        }
    }
    let (sides, radius) = match team {
        Team::Blue => (MINE_SIDES, MINE_MARK[0]),
        Team::Red => (4, MINE_MARK[1]),
    };
    let color = hex_to_linear(MINE_LENS);
    let mark: Vec<u32> = (0..sides)
        .map(|k| {
            let p = around(k, sides) * radius + DVec3::Y * MINE_MARK_HEIGHT;
            vertex(p, DVec3::Y, color)
        })
        .collect();
    for pair in mark[1..].windows(2) {
        indices.extend([mark[0], pair[1], pair[0]]);
    }
    body.indices = Some(indices);
    body
}

/// A mine lying in scraped earth, a blinking lamp in its team's shape on its plate.
pub fn mine(team: Team) -> Node {
    let mut root = Node::group("mine");
    let body = shadowed(arc(mine_body(team)), vertex_material(&paint(0xffffff)));
    root.children.push(body);
    // The same round blue and diamond red lights as Roblox, so the
    // flashing silhouette identifies the team even without colour.
    let lit = Arc::new(Material {
        emissive: Color(MINE_LAMP_LIGHT[team.index()]),
        emissive_intensity: MINE_LAMP_STRENGTH,
        ..(*paint(TEAM_COLORS[team.index()])).clone()
    });
    let size = MINE_LAMP * 2.0;
    let cap = match team {
        Team::Blue => shadowed(arc(cylinder_geometry(MINE_LAMP, MINE_LAMP, 0.07, 12)), lit),
        Team::Red => {
            let mut diamond = shadowed(arc(box_geometry(size, 0.07, size)), lit);
            diamond.rotation = glam::DQuat::from_rotation_y(PI / 4.0);
            diamond
        }
    };
    put(&mut root, named(cap, joint::MINE_LIGHT), 0.0, 0.24, 0.0);
    root
}

/// A box's corners and how far each is knocked off square (shares of its half extents).
const CHUNK_DENTS: [[f64; 3]; 8] = [
    [0.05, 0.2, 0.3],
    [0.3, 0.0, 0.05],
    [0.0, 0.35, 0.1],
    [0.25, 0.1, 0.4],
    [0.35, 0.05, 0.0],
    [0.1, 0.3, 0.25],
    [0.3, 0.15, 0.1],
    [0.0, 0.0, 0.35],
];

/// A lump broken out of a unit cube, no two of its sides square: as it is, a chunk of
/// block; stretched ([`LooseLook`]), a snapped bar or board.
fn broken_chunk() -> Mesh {
    let mut mesh = box_geometry(1.0, 1.0, 1.0).to_non_indexed();
    for corner in &mut mesh.positions {
        let side = corner.map(|c| usize::from(c > 0.0));
        let dents = CHUNK_DENTS[side[0] * 4 + side[1] * 2 + side[2]];
        for (c, dent) in corner.iter_mut().zip(dents) {
            *c *= (1.0 - dent) as f32;
        }
    }
    mesh.compute_vertex_normals();
    mesh
}

/// How a loose piece of a cover without pieces of its own is drawn: its proportions
/// (shares of its size) and paint. Such covers are the Neighborhood's lamps and yard
/// walls, whose colour names what they are built of.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct LooseLook {
    pub scale: Vec3,
    pub color: u32,
}

impl LooseLook {
    pub fn of(color: u32) -> Self {
        let (scale, color) = match color {
            // Painted steel bar: its broken pieces show worn metal, since the paint
            // alone, near black, read as holes in the ground.
            YARD_VIEW_COLOR => (Vec3::new(1.9, 0.12, 0.12), 0x50545a),
            _ if street_lamp_look(color).is_some() => (Vec3::new(1.7, 0.2, 0.2), 0x56645a),
            YARD_GATE_COLOR => (Vec3::new(1.7, 0.09, 0.34), color),
            _ => (Vec3::new(1.0, 0.75, 0.85), color),
        };
        Self { scale, color }
    }

    /// Whether it is a bar or board, which lies flat however its body landed.
    pub fn thin(&self) -> bool {
        self.scale.y < 0.5
    }
}

/// Metres over which a falling bar or board turns from its body's pose to flat.
const LAY_FLAT: f32 = 0.6;

/// The pose of a thin loose piece `thick` high whose body, a block `size` across, is at
/// `position` turned by `rotation`: in the air its body's own, and on the ground laid
/// flat on it along the body's heading (the block stands on any of its sides, so the
/// piece would float or stand on end).
pub fn lay_flat(position: Vec3, rotation: Quat, size: f32, thick: f32) -> (Vec3, Quat) {
    let aloft = ((position.y - size * 0.5) / LAY_FLAT).clamp(0.0, 1.0);
    if aloft == 1.0 {
        return (position, rotation);
    }
    let level = |axis: Vec3| Vec3::new(axis.x, axis.y * aloft, axis.z);
    let along = level(rotation * Vec3::X).try_normalize().unwrap_or(Vec3::X);
    let own_up = rotation * Vec3::Y;
    let up = own_up * aloft + Vec3::Y * (1.0 - aloft).copysign(own_up.y);
    let side = along
        .cross(up)
        .try_normalize()
        .unwrap_or(rotation * Vec3::Z);
    let turned = Quat::from_mat3(&Mat3::from_cols(along, side.cross(along), side));
    let low = thick * 0.5;
    let y = low + (position.y - low) * aloft;
    (Vec3::new(position.x, y, position.z), turned)
}

/// The instanced debris pieces (`presentation.ts`), unit-colored (white) so the
/// instance tint paints each piece. Wood, panels, beams and logs use scenery
/// surfaces: `sidingBox(1.5, 0.18, 0.45)`, `sidingBox(1, 1, 1)` and
/// `trunkFragment()`.
pub fn debris_piece(shape: FragmentShape) -> Node {
    let piece = |geometry: Mesh| shadowed(arc(geometry), paint(0xffffff));
    let node = match shape {
        FragmentShape::Armor => piece(rounded_box_geometry(
            1.25,
            0.16,
            0.85,
            1,
            DEFAULT_BOX_RADIUS,
        )),
        FragmentShape::Wheel => piece(cylinder_geometry(0.48, 0.48, 0.28, 10)),
        FragmentShape::Track => piece(rounded_box_geometry(0.5, 0.2, 1.5, 1, DEFAULT_BOX_RADIUS)),
        FragmentShape::Shard => piece(broken_chunk()),
        FragmentShape::DrumShell => piece(barrel_scrap_geometry(BarrelScrap::Shell)),
        FragmentShape::DrumLid => piece(barrel_scrap_geometry(BarrelScrap::Lid)),
        FragmentShape::Wood => siding_box(1.5, 0.18, 0.45, 0xffffff),
        FragmentShape::Panel => siding_box(1.0, 1.0, 1.0, 0xffffff),
    };
    let mut root = Node::group("debris");
    root.children.push(node);
    root
}

#[cfg(test)]
mod tests {
    use super::*;

    fn names(node: &Node, out: &mut Vec<String>) {
        if !node.name.is_empty() {
            out.push(node.name.clone());
        }
        for child in &node.children {
            names(child, out);
        }
    }

    #[test]
    fn only_enemy_bars_have_a_pointer_and_it_adds_no_draw_parts() {
        use crate::material::MaterialInterner;
        use crate::model::prepare_model;
        use glam::DMat4;
        use sloppy_core::geometry::node_bounds;

        for team in [Team::Blue, Team::Red] {
            let mut interner = MaterialInterner::default();
            let ally = tank_bar(BarStyle::new(team, Some(team)));
            assert_eq!(BarStyle::new(team, None), BarStyle::new(team, Some(team)));
            let flat = prepare_model(&ally, &mut interner);
            for viewer in [None, Some(team), Some(team.opponent())] {
                let bar = tank_bar(BarStyle::new(team, viewer));
                let prepared = prepare_model(&bar, &mut interner);
                assert_eq!(prepared.nodes, flat.nodes);
                assert_eq!(prepared.parts.len(), flat.parts.len());
                // Both the dark notch and the coloured tip extend past the edge.
                for layer in &bar.children[..2] {
                    let bottom = node_bounds(layer, DMat4::IDENTITY).min.y;
                    assert_eq!(
                        bottom < -BAR_RIM_HEIGHT / 2.0 - 0.08,
                        viewer == Some(team.opponent())
                    );
                }
            }
        }
    }

    #[test]
    fn thin_loose_pieces_lie_flat_on_the_ground_and_tumble_in_the_air() {
        let bar = LooseLook::of(YARD_VIEW_COLOR);
        assert!(bar.thin() && LooseLook::of(YARD_GATE_COLOR).thin());
        assert!(!LooseLook::of(0x8f7762).thin());
        let size = 0.6;
        let thick = bar.scale.y * size;
        for body in [
            Quat::IDENTITY,
            Quat::from_rotation_z(1.57),
            Quat::from_euler(glam::EulerRot::XYZ, 1.6, 0.7, 1.5),
            Quat::from_rotation_x(3.1),
        ] {
            let at = Vec3::new(3.0, size * 0.4, -2.0);
            let (down, turned) = lay_flat(at, body, size, thick);
            assert!((down.y - thick / 2.0).abs() < 1e-5 && turned.is_normalized());
            assert!((turned * Vec3::X).y.abs() < 1e-4);
            assert!((turned * Vec3::Y).y.abs() > 0.999);
            let up = Vec3::new(3.0, 4.0, -2.0);
            assert_eq!(lay_flat(up, body, size, thick), (up, body));
        }
    }

    #[test]
    fn mine_lights_distinguish_teams_by_silhouette_without_extra_parts() {
        use crate::material::MaterialInterner;
        use crate::model::prepare_model;
        use glam::DMat4;
        use sloppy_core::geometry::node_bounds;

        for team in [Team::Blue, Team::Red] {
            let model = mine(team);
            assert_eq!(
                prepare_model(&model, &mut MaterialInterner::default())
                    .parts
                    .len(),
                2
            );
            let cap = &model.children[1];
            assert_eq!(cap.name, joint::MINE_LIGHT);
            let bounds = node_bounds(cap, DMat4::IDENTITY);
            let width = bounds.max.x - bounds.min.x;
            let span = match team {
                Team::Blue => MINE_LAMP * 2.0,
                Team::Red => MINE_LAMP * 2.0 * 2.0_f64.sqrt(),
            };
            assert!((width - span).abs() < 1e-5, "{team:?} light spans {width}");
            assert!(bounds.max.x < MINE_RADIUS);
        }
    }

    #[test]
    fn a_mine_is_closed_from_above_and_lit_as_it_faces() {
        for team in [Team::Blue, Team::Red] {
            let body = mine_body(team);
            for t in body.indices.as_ref().unwrap().as_chunks::<3>().0 {
                let [a, b, c] =
                    t.map(|i| DVec3::from_array(body.positions[i as usize].map(f64::from)));
                let face = (b - a).cross(c - a).normalize();
                let normal = DVec3::from_array(body.normals[t[0] as usize].map(f64::from));
                assert!(face.dot(normal) > 0.9, "{team:?}: {face} against {normal}");
            }
        }
    }

    #[test]
    fn hud_models_name_their_joints() {
        let mut found = Vec::new();
        names(
            &tank_bar(BarStyle::new(Team::Red, Some(Team::Blue))),
            &mut found,
        );
        for name in joint::BAR_FILLS.iter().chain(&joint::BAR_RANKS).chain(&[
            joint::BAR_TRAIL,
            joint::BAR_SHIELD,
            joint::BAR_SHIELD_FILL,
            joint::BAR_SPAWN,
            joint::BAR_SPAWN_FILL,
        ]) {
            assert!(found.iter().any(|n| n == name), "{name}");
        }
        let mut found = Vec::new();
        names(&reticle(), &mut found);
        assert!(found.iter().any(|n| n == joint::RETICLE_CONFIRMED));
    }

    #[test]
    fn player_ring_and_spawn_pulse_clear_every_spawn_pad_deck() {
        use glam::DMat4;
        use sloppy_core::geometry::node_bounds;
        use sloppy_core::models::SPAWN_PAD_TOP;
        // The hardstand; the harbor's plate (0.1) is lower.
        let deck = SPAWN_PAD_TOP;
        // Several depth-buffer steps at the farthest overhead zoom.
        const CLEARANCE: f64 = 0.02;
        let ring = node_bounds(&player_ring(), DMat4::IDENTITY);
        assert!(
            ring.min.y > deck + CLEARANCE,
            "ring {} deck {deck}",
            ring.min.y
        );
        assert!(SPAWN_PULSE_HEIGHT > ring.max.y, "pulse under the ring");
    }

    #[test]
    fn mines_lie_on_every_spawn_pad_deck_and_on_open_ground_as_before() {
        use crate::effects::spawn_pad_decks::tests::theme_deck_surfaces;
        use glam::DMat4;
        use sloppy_core::geometry::node_bounds;
        use sloppy_core::sim::arena::spawn_positions;
        const STEP: f64 = 0.3;
        const SPAN: i32 = 11;
        // Samples around a mine's rim can miss the smallest pad fittings.
        const MAX_FLOAT: f64 = 0.06;
        let bottom = node_bounds(&mine(Team::Red), DMat4::IDENTITY).min.y;
        assert!(bottom > 0.0, "the mine sits on the ground");
        // Every sample, with the mine's rim around it, lies within the surfaces.
        for (theme, surfaces) in theme_deck_surfaces() {
            let decks = SpawnPadDecks::new(theme, 1.0);
            for (team, surface) in [Team::Blue, Team::Red].into_iter().zip(surfaces) {
                let center = spawn_positions(team, 1.0)[1];
                let mut on_pad = 0;
                for i in -SPAN..=SPAN {
                    for j in -SPAN..=SPAN {
                        let x = center.x + f64::from(i) * STEP + 0.013;
                        let z = center.z + f64::from(j) * STEP + 0.017;
                        // The highest deck anywhere under the mine's disc.
                        let mut deck = surface.top(x, z).unwrap_or(0.0_f64).max(0.0);
                        for ring in 1..=3 {
                            let r = MINE_RADIUS * f64::from(ring) / 3.0;
                            for k in 0..32 {
                                let a = f64::from(k) * std::f64::consts::TAU / 32.0;
                                let top = surface.top(x + r * a.sin(), z + r * a.cos());
                                deck = deck.max(top.unwrap_or(0.0));
                            }
                        }
                        let lift = mine_lift(&decks, x, z);
                        if deck <= 0.05 {
                            // Off the pads a mine stays where it always was, unless its
                            // rim grazes a deck corner between the samples.
                            let graze = decks.top_within(x, z, MINE_RADIUS - 0.05).is_none();
                            assert!(lift == 0.0 || graze, "{theme} lifted {lift} at {x} {z}");
                            continue;
                        }
                        on_pad += 1;
                        assert!(
                            lift + bottom > deck + 0.01 && lift < deck + MAX_FLOAT,
                            "{theme} mine lifted {lift} over deck {deck} at {x} {z}"
                        );
                    }
                }
                assert!(on_pad > 150, "{theme}: {on_pad} mines on the pad");
            }
            assert_eq!(mine_lift(&decks, 0.0, 0.0), 0.0);
        }
    }
}
