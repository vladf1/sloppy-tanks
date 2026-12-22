//! Cargo crates built from sawn boards like the timber walls: sheathing planks
//! with dark seams between framing battens and a diagonal brace on each wall, a
//! boarded lid inside a frame, a floor on skids and two steel straps, around a
//! dark hold.
//!
//! A crate stands as a structure (`crate_structure`): a wall or the lid blown out
//! leaves the model without it, looking into the dark hold. A broken crate's sections
//! ([`crate_piece_model`]) are drawn from the same boards with torn edges.

use std::f64::consts::{FRAC_PI_2, PI};
use std::sync::Arc;

use glam::{DMat3, DQuat, DVec2, DVec3};

use super::batching::batch;
use super::model_primitives::shadowed;
use super::timber_model::{timber_member, timber_member_face, wood as timber_wood, worn_member};
use crate::geometry::math::{scale_hex_color, smoothstep};
use crate::geometry::{Mesh, Shape, box_geometry, shape_geometry};
use crate::scene::Node;
use crate::sim::crate_layout::{
    CRATE_BASE, CRATE_BATTEN, CRATE_BATTEN_WIDTH, CRATE_BOARD_PITCH, CRATE_LID, CRATE_PLANK,
    CRATE_SKID_WIDTH, CratePiece,
};
use crate::sim::crate_structure::{
    CRATE_BASE_PART, CRATE_LID_PART, CRATE_WALLS, WIDE_CRATE, crate_board_part,
};
use crate::sim::math::{Random, js_round, to_int32};
use crate::sim::structure::PartSet;

/// `Pick<Cover, "x" | "z" | "w" | "d" | "h" | "color">`: crates also seed their
/// cosmetic randomness from their position.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct CrateShape {
    pub x: f64,
    pub z: f64,
    pub w: f64,
    pub d: f64,
    pub h: f64,
    pub color: u32,
}

/// Dark gap between neighbouring boards, where the interior shows.
const SEAM: f64 = 0.012;
const FLOOR_THICKNESS: f64 = 0.04;
const BRACE_WIDTH: f64 = 0.13;
const STRAP_WIDTH: f64 = 0.07;
const STRAP_THICKNESS: f64 = 0.012;
/// Straps run over the lid this far either side of the centre, as a share of width.
const STRAP_SPREAD: f64 = 0.3;

const BATTEN_COLOR: u32 = 0xd2b07c;
const SKID_COLOR: u32 = 0x6e5139;
/// Fresh wood where boards tore, and the darker fibres under it.
/// The inside of the walls, out of the sun.
const HOLD_COLOR: u32 = 0x2b1f14;
const RAW_WOOD: u32 = 0xe4c899;
const TORN_WOOD: u32 = 0xc9a26e;
const CRACK_LIP_COLOR: u32 = 0xb98a55;
const CRACK_COLOR: u32 = 0x2b1d12;
/// Splinters, torn fibres, cracks, the hold and the straps sample this one texel
/// of the timber atlas's first plank row, so they share the boards' material and a
/// whole crate batches into a single draw.
const SCRAP_TEXEL: [f32; 2] = [0.3, 0.875];

/// The timber atlas's stencilled lid panels (`scripts/generate-wood-texture.ts`
/// `PANELS`): the first one's left edge, their shared top (v runs up), their size, how
/// many there are and how many of the lid's boards one covers.
const STENCIL_LEFT: f64 = 0.25;
const STENCIL_TOP: f64 = 0.25;
const STENCIL_SIZE: [f64; 2] = [0.25, 224.0 / 1024.0];
const STENCIL_PANELS: usize = 3;
const STENCIL_BOARDS: usize = 4;
/// The share of crates that carry a stencil. Every one reads upright from the camera's
/// side (+z), which the overhead view never leaves.
const STENCILLED: f64 = 2.0 / 3.0;
/// The atlas strip of rusted steel the straps wear, along u, how much of its height is
/// clear of its neighbours' mipmaps, and the metres its length spans.
const STRAP_U: [f64; 2] = [0.25, 1.0];
const STRAP_V: [f64; 2] = [0.0, 32.0 / 1024.0];
const STRAP_CLEAR: f64 = 0.5;
const STRAP_SPAN: f64 = 3.6;
/// The strip is the steel's own colour.
const STRAP_TINT: u32 = 0xba9a74;

/// How a crate's battens are worn back along their arrises (m), and how much paler
/// than their faces that leaves them.
const BATTEN_WEAR: f64 = 0.014;
const EDGE_WEAR: f64 = 1.45;
/// The hues wood ages to against its own grey (linear), over the planks' warm ground:
/// silvered by the sun, or warm where resin and oil keep its colour, which stands out
/// from sand and concrete alike.
const SILVERED: [f64; 3] = [0.88, 0.97, 1.12];
const WARM: [f64; 3] = [1.13, 1.0, 0.82];
/// Dirt thrown up the foot of the walls (linear, against the wood's own grey), solid at
/// the ground and gone by this height (m), and how much of the wood it hides there.
const DIRT: [f64; 3] = [0.34, 0.26, 0.19];
const DIRT_HEIGHT: f64 = 1.3;
const DIRT_COVER: f64 = 0.82;
/// How much darker the lid's outer boards are, where hands, rain and grime gather, and
/// how far in from its edge that reaches (m).
const LID_GRIME: f64 = 0.72;
const LID_GRIME_REACH: f64 = 0.45;

/// A lid's stencilled strips lie this far over its boards, enough to win the depth test
/// from the farthest zoom.
const STENCIL_LIFT: f64 = 0.012;
/// Decals sit this far over the board they mark, enough to win the depth test.
const DECAL_LIFT: f64 = 0.003;

/// One crate face (or a loose section's own frame): the plane's origin, the
/// direction its boards run (`u`), up the face (`v`) and out of it (`n`).
#[derive(Clone, Copy, Debug)]
struct Face {
    origin: DVec3,
    u: DVec3,
    v: DVec3,
    n: DVec3,
    /// Half its length along `u`.
    half: f64,
}

impl Face {
    fn at(&self, u: f64, v: f64, out: f64) -> DVec3 {
        self.origin + self.u * u + self.v * v + self.n * out
    }

    /// The direction a board whose grain runs at `angle` from `u` lies along.
    fn along(&self, angle: f64) -> DVec3 {
        self.u * angle.cos() + self.v * angle.sin()
    }

    /// Rotation of a board (grain along its x, face out along its z) lying at
    /// `angle` from `u`.
    fn turn(&self, angle: f64) -> DQuat {
        let along = self.along(angle);
        DQuat::from_mat3(&DMat3::from_cols(along, self.n.cross(along), self.n))
    }
}

/// A board lying on a face: its centre in face coordinates, grain angle from `u`,
/// size, and how far its centre stands out of the face (sheathing is negative).
#[derive(Clone, Copy, Debug)]
struct Board {
    u: f64,
    v: f64,
    angle: f64,
    length: f64,
    width: f64,
    thickness: f64,
    out: f64,
    color: u32,
    seed: i32,
}

/// Part of a board that springs out of its face: everything on `side` (+1 or -1
/// along the board) of `at` turns about the board's width axis through `at` until
/// its far end stands `angle` radians out of the face.
#[derive(Clone, Copy, Debug)]
struct Bend {
    at: f64,
    side: f64,
    angle: f64,
}

/// What breaks a board: torn spans and cracks along it
/// (board coordinates: a span, or a centre, half-length and seed) and an optional
/// bend. `skin` marks a board over the hold whose outer face alone can show, so
/// its unbroken lengths are drawn as that face; `coarse` a loose, tumbling one,
/// whose breaks carry only their stepped strip and a splinter or two.
#[derive(Default)]
struct Damage {
    gaps: Vec<(f64, f64)>,
    cracks: Vec<(f64, f64, i32)>,
    bend: Option<Bend>,
    skin: bool,
    coarse: bool,
}

fn hash(seed: i32, salt: i32) -> i32 {
    seed ^ salt.wrapping_add(1).wrapping_mul(0x45d9f3b)
}

fn random(seed: i32, salt: i32) -> Random {
    Random::new(f64::from(hash(seed, salt)))
}

/// Shades a crate's boards vary between: a few old and dark, most alike, the odd one
/// replaced. Each paint is a material the shared cache keeps for good, so the shades
/// are few rather than drawn continuously.
const BOARD_TONES: [f64; 5] = [0.76, 0.88, 0.94, 1.0, 1.12];

fn board_tone(color: u32, rng: &mut Random) -> u32 {
    let tone = BOARD_TONES[(rng.next() * BOARD_TONES.len() as f64) as usize];
    scale_hex_color(color, tone)
}

/// A crate's cosmetic seed from its position, never the combat RNG.
fn crate_seed(c: &CrateShape) -> i32 {
    to_int32(js_round(c.x * 100.0)).wrapping_mul(73_856_093)
        ^ to_int32(js_round(c.z * 100.0)).wrapping_mul(19_349_663)
}

/// A scrap of `mesh` painted `color` over the boards' wood (see [`SCRAP_TEXEL`]).
fn scrap(mut mesh: Mesh, color: u32) -> Node {
    mesh.uvs.fill(SCRAP_TEXEL);
    shadowed(Arc::new(mesh), timber_wood(color))
}

/// The dark, splintered wood where an arris has been knocked away, how long a scar is and how deep it goes (m),
/// and how many each edge toward the camera carries.
const SCAR_COLOR: u32 = 0x4a2f1a;
const SCAR_LENGTH: [f64; 2] = [0.16, 0.42];
const SCAR_DEPTH: [f64; 2] = [0.05, 0.12];
const SCARS: usize = 3;
const SCAR_STREAM: i32 = 731;

/// Scars along an arris of a face's battens, from `start` over `run` (face coordinates),
/// biting `inward` from it: two triangles each.
fn scars(face: &Face, start: DVec2, run: DVec2, inward: DVec2, rng: &mut Random) -> Node {
    let (mut positions, mut normals, mut indices) = (Vec::new(), Vec::new(), Vec::new());
    let along = run.normalize();
    let flipped = along.perp_dot(inward) < 0.0;
    for scar in 0..SCARS {
        let at = start + run * ((scar as f64 + rng.range(0.15, 0.85)) / SCARS as f64);
        let length = rng.range(SCAR_LENGTH[0], SCAR_LENGTH[1]);
        let depth = rng.range(SCAR_DEPTH[0], SCAR_DEPTH[1]);
        let first = (positions.len() / 3) as u32;
        for (share, bite) in [(-0.5, 0.0), (0.5, 0.0), (0.22, 1.0), (-0.3, 0.7)] {
            let p = at + along * (length * share) + inward * (depth * bite);
            positions.extend(face.at(p.x, p.y, CRATE_BATTEN + DECAL_LIFT).to_array());
            normals.extend(face.n.to_array());
        }
        for [a, b, c] in [[0, 1, 2], [0, 2, 3]] {
            let (b, c) = if flipped { (c, b) } else { (b, c) };
            indices.extend([first + a, first + b, first + c]);
        }
    }
    let uvs = vec![0.0; positions.len() / 3 * 2];
    scrap(
        Mesh::from_f64(&positions, &normals, &uvs, Some(indices)),
        SCAR_COLOR,
    )
}

/// Salts of the streams a crate's age and its lid's marks are drawn from, picked so the
/// crates standing side by side on the maps come out different.
const AGE_STREAM: i32 = 424;
const LID_STREAM: i32 = 162;

/// How one crate has aged: its boards' tone, and the hue they have turned to and how far.
#[derive(Clone, Copy, Debug)]
struct Age {
    tone: f64,
    hue: [f64; 3],
    turned: f64,
}

impl Age {
    /// A crate's own, from its cosmetic `seed`: warm pine, greyed stock and dark, oiled
    /// boxes stand side by side.
    fn of_crate(seed: i32) -> Self {
        let mut rng = random(seed, AGE_STREAM);
        let pick = rng.next();
        let (tone, hue) = if pick < 0.35 {
            ((0.78, 0.9), WARM)
        } else if pick < 0.65 {
            ((0.7, 0.82), SILVERED)
        } else {
            ((0.42, 0.52), WARM)
        };
        Self {
            tone: rng.range(tone.0, tone.1),
            hue,
            turned: rng.range(0.6, 0.8),
        }
    }

    /// The broken sections', which every crate of a size shares.
    const SECTION: Self = Self {
        tone: 0.7,
        hue: WARM,
        turned: 0.7,
    };

    /// Ages a painted colour of a surface: turned, toned, and paler along an arris.
    fn weather(self, color: [f32; 3], arris: bool) -> [f64; 3] {
        let grey = color.iter().map(|&c| f64::from(c)).sum::<f64>() / 3.0;
        let tone = self.tone * if arris { EDGE_WEAR } else { 1.0 };
        std::array::from_fn(|k| {
            let own = f64::from(color[k]);
            (own + (grey * self.hue[k] - own) * self.turned) * tone
        })
    }
}

/// Ages a batched crate's vertex colours; `dirt` is how much of a vertex at a position
/// the dirt covers, and how dark grime leaves it.
fn weather_crate(group: &mut Node, age: Age, dirt: impl Fn(DVec3, DVec3) -> (f64, f64)) {
    for child in &mut group.children {
        let Some(drawable) = &mut child.drawable else {
            continue;
        };
        let mesh = Arc::make_mut(&mut drawable.mesh);
        for (((color, position), normal), uv) in mesh
            .colors
            .iter_mut()
            .zip(&mesh.positions)
            .zip(&mesh.normals)
            .zip(&mesh.uvs)
        {
            let normal = DVec3::from_array(normal.map(f64::from));
            // Steel does not silver.
            let steel = f64::from(uv[1]) < STRAP_V[1] && f64::from(uv[0]) > STRAP_U[0];
            let arris = normal.abs().max_element() < 0.97;
            let aged = if steel {
                color.map(f64::from)
            } else {
                age.weather(*color, arris)
            };
            let grey = aged.iter().sum::<f64>() / 3.0;
            let (cover, grime) = dirt(DVec3::from_array(position.map(f64::from)), normal);
            *color = std::array::from_fn(|k| {
                ((aged[k] + (grey * DIRT[k] - aged[k]) * cover) * grime) as f32
            });
        }
    }
}

/// A length of steel strap, `size` metres with its longest side along the strap,
/// wearing the atlas's rusted strip from a point `seed` picks.
fn strap(size: DVec3, seed: i32) -> Node {
    let long = if size.y > size.z { 1 } else { 2 };
    let mut mesh = box_geometry(size.x, size.y, size.z);
    let share = (size[long] / STRAP_SPAN).min(1.0);
    let start = random(seed, 5).next() * (1.0 - share);
    for (uv, p) in mesh.uvs.iter_mut().zip(&mesh.positions) {
        let along = start + (f64::from(p[long]) / size[long] + 0.5) * share;
        let across = f64::from(p[0]) / size.x * STRAP_CLEAR + 0.5;
        *uv = [
            (STRAP_U[0] + (STRAP_U[1] - STRAP_U[0]) * along) as f32,
            (STRAP_V[0] + (STRAP_V[1] - STRAP_V[0]) * across) as f32,
        ];
    }
    shadowed(Arc::new(mesh), timber_wood(STRAP_TINT))
}

/// One board's strip of stencilled panel `panel`: the `slice`-th from its foot, `width`
/// long and `height` across the grain, facing +z.
fn stencil_strip(panel: usize, slice: usize, width: f64, height: f64) -> Mesh {
    let [span, rise] = STENCIL_SIZE;
    let foot = STENCIL_TOP - rise;
    let at = |x: f64, y: f64| {
        [
            (STENCIL_LEFT + (panel as f64 + x) * span) as f32,
            (foot + rise * y) as f32,
        ]
    };
    let boards = STENCIL_BOARDS as f64;
    let (low, high) = (slice as f64 / boards, (slice + 1) as f64 / boards);
    let (w, h) = (width / 2.0, height / 2.0);
    let mut mesh = Mesh::from_f64(
        &[-w, -h, 0.0, w, -h, 0.0, w, h, 0.0, -w, h, 0.0],
        &[0.0, 0.0, 1.0, 0.0, 0.0, 1.0, 0.0, 0.0, 1.0, 0.0, 0.0, 1.0],
        &[],
        Some(vec![0, 1, 2, 0, 2, 3]),
    );
    mesh.uvs = vec![at(0.0, low), at(1.0, low), at(1.0, high), at(0.0, high)];
    mesh
}

/// A splinter: a thin three-sided spike from its base at the origin to its tip
/// along +x, in four triangles.
fn spike(length: f64, width: f64, thickness: f64) -> Mesh {
    let base = [
        DVec3::new(0.0, -width / 2.0, -thickness / 2.0),
        DVec3::new(0.0, width / 2.0, -thickness / 2.0),
        DVec3::new(0.0, 0.0, thickness / 2.0),
    ];
    let tip = DVec3::new(length, 0.0, 0.0);
    let center = (base[0] + base[1] + base[2] + tip) / 4.0;
    let (mut positions, mut normals) = (Vec::with_capacity(36), Vec::with_capacity(36));
    for [a, b, c] in [
        [base[0], base[1], base[2]],
        [base[0], base[1], tip],
        [base[1], base[2], tip],
        [base[2], base[0], tip],
    ] {
        let mut normal = (b - a).cross(c - a).normalize();
        // Wind every face outwards.
        let (b, c) = if normal.dot((a + b + c) / 3.0 - center) < 0.0 {
            normal = -normal;
            (c, b)
        } else {
            (b, c)
        };
        for p in [a, b, c] {
            positions.extend_from_slice(&[p.x, p.y, p.z]);
            normals.extend_from_slice(&[normal.x, normal.y, normal.z]);
        }
    }
    let uvs = vec![0.0; positions.len() / 3 * 2];
    Mesh::from_f64(&positions, &normals, &uvs, None)
}

/// Lay `board` on `face`, broken by `damage`: the spans its gaps remove, stepped and
/// splintered ends where it broke, cracks along the grain, and its far part bent out of
/// the face.
fn lay_board(group: &mut Node, face: &Face, board: &Board, damage: &Damage) {
    let half = board.length / 2.0;
    let mut removed: Vec<(f64, f64)> = damage.gaps.clone();
    removed.sort_by(|a, b| a.0.total_cmp(&b.0));
    // Keep what the removed spans leave; scraps too short to hold a nail fall out.
    let mut kept = Vec::new();
    let mut start = -half;
    for &(from, to) in &removed {
        if from > start {
            kept.push((start, from.min(half)));
        }
        start = start.max(to);
    }
    if start < half {
        kept.push((start, half));
    }
    kept.retain(|&(a, b)| b - a > 0.08);
    // A bend splits the board where it springs; that end breaks too.
    if let Some(bend) = damage.bend {
        let mut split = Vec::with_capacity(kept.len() + 1);
        for (a, b) in kept {
            if a < bend.at - 0.04 && b > bend.at + 0.04 {
                split.push((a, bend.at - 0.012));
                split.push((bend.at + 0.012, b));
            } else {
                split.push((a, b));
            }
        }
        kept = split;
    }
    let center = face.at(board.u, board.v, board.out);
    let along = face.along(board.angle);
    let across = face.n.cross(along);
    let rotation = face.turn(board.angle);
    for (index, &(a, b)) in kept.iter().enumerate() {
        let mut rng = random(board.seed, index as i32 + 11);
        // The bent part turns about the board's width axis through the bend.
        let transform = damage
            .bend
            .filter(|bend| ((a + b) / 2.0 > bend.at) == (bend.side > 0.0))
            .map(|bend| {
                let pivot = center + along * bend.at;
                (
                    pivot,
                    DQuat::from_axis_angle(across, -bend.side * bend.angle),
                )
            });
        let place = |group: &mut Node, mut node: Node, t: f64, s: f64, z: f64, local: DQuat| {
            let mut position = center + along * t + across * s + face.n * z;
            let mut turn = rotation * local;
            if let Some((pivot, bent)) = transform {
                position = pivot + bent * (position - pivot);
                turn = bent * turn;
            }
            node.position = position;
            node.rotation = turn;
            group.children.push(node);
        };
        let broken = [a > -half + 1e-6, b < half - 1e-6];
        // A broken end splits along the grain: one strip of the board reaches past
        // the rest, so the break is stepped rather than sawn.
        let mut ends = [a, b];
        // One strip at each broken end at most.
        let mut strips = [(0.0, 0.0, 0.0, 0.0); 2];
        let mut stripped = 0;
        for (end, sign) in [(0usize, 1.0), (1, -1.0)] {
            if !broken[end] {
                continue;
            }
            let step = rng.range(0.05, 0.16).min((b - a) * 0.3);
            let share = rng.range(0.35, 0.6);
            let edge = if rng.next() < 0.5 { -1.0 } else { 1.0 };
            let tip = ends[end];
            ends[end] = tip + sign * step;
            strips[stripped] = (tip, ends[end], share, edge);
            stripped += 1;
        }
        let strips = &strips[..stripped];
        let length = ends[1] - ends[0];
        let whole = damage.skin && strips.is_empty() && transform.is_none();
        let size = DVec3::new(length, board.width, board.thickness);
        let seed = hash(board.seed, index as i32);
        // Battens stand proud of the boards and take the knocks.
        let member = if whole {
            timber_member_face(size, seed, board.color)
        } else if board.out > 0.0 {
            worn_member(size, seed, board.color, BATTEN_WEAR)
        } else {
            timber_member(size, seed, board.color)
        };
        place(
            group,
            member,
            (ends[0] + ends[1]) / 2.0,
            0.0,
            0.0,
            DQuat::IDENTITY,
        );
        for (strip, &(tip, base, share, edge)) in strips.iter().enumerate() {
            let width = board.width * share;
            place(
                group,
                timber_member(
                    DVec3::new((base - tip).abs(), width, board.thickness),
                    hash(board.seed, index as i32 + 50),
                    board.color,
                ),
                (tip + base) / 2.0,
                edge * (board.width - width) / 2.0,
                0.0,
                DQuat::IDENTITY,
            );
            // Splinters: from the strip's tip and the main board's end, mostly bent
            // into the hole, the odd one peeled outwards.
            let outward = if tip < base { -1.0 } else { 1.0 };
            let count = if damage.coarse {
                1 + (rng.next() * 2.0) as usize
            } else {
                2 + (rng.next() * 3.0) as usize
            };
            for i in 0..count {
                let on_strip = i % 2 == 0;
                let (from, low, high) = if on_strip {
                    (
                        tip,
                        edge * (board.width / 2.0 - width),
                        edge * board.width / 2.0,
                    )
                } else {
                    (
                        base,
                        -edge * board.width / 2.0,
                        edge * (board.width / 2.0 - width),
                    )
                };
                let s = rng.range(low.min(high) + 0.008, low.max(high) - 0.008);
                let length = rng.range(0.06, 0.2);
                let bend = if rng.next() < 0.25 {
                    -rng.range(0.1, 0.4)
                } else {
                    rng.range(0.2, 0.95)
                };
                let yaw = rng.range(-0.3, 0.3);
                let local = DQuat::from_rotation_z(if outward > 0.0 { yaw } else { PI + yaw })
                    * DQuat::from_rotation_y(bend);
                let color = if rng.next() < 0.6 {
                    RAW_WOOD
                } else {
                    TORN_WOOD
                };
                let splinter = spike(length, rng.range(0.015, 0.04), rng.range(0.01, 0.018));
                place(group, scrap(splinter, color), from, s, 0.0, local);
            }
            if damage.coarse {
                continue;
            }
            // Torn fibres on the face just behind the break.
            let depth = rng.range(0.03, 0.09);
            let points: Vec<DVec2> = (0..=6)
                .map(|i| {
                    let across = -board.width / 2.0 + board.width * f64::from(i) / 6.0;
                    DVec2::new(base - outward * depth * rng.range(0.3, 1.0), across * 0.96)
                })
                .chain([
                    DVec2::new(base + outward * 0.002, board.width * 0.48),
                    DVec2::new(base + outward * 0.002, -board.width * 0.48),
                ])
                .collect();
            let fibres = scrap(shape_geometry(&[Shape::from_points(&points)]), TORN_WOOD);
            place(
                group,
                fibres,
                0.0,
                0.0,
                board.thickness / 2.0 + DECAL_LIFT,
                DQuat::IDENTITY,
            );
            // Wood splits on along the grain from a break.
            if rng.next() < 0.65 {
                let reach = rng.range(0.12, 0.35).min(length * 0.7);
                let s = rng.range(-0.3, 0.3) * board.width;
                let seed = hash(board.seed, 200 + 2 * index as i32 + strip as i32);
                for (node, lift) in crack_decals(base - outward * reach / 2.0, s, reach / 2.0, seed)
                {
                    place(
                        group,
                        node,
                        0.0,
                        0.0,
                        board.thickness / 2.0 + lift,
                        DQuat::IDENTITY,
                    );
                }
            }
        }
        for &(t, reach, seed) in &damage.cracks {
            if t > ends[0] + 0.05 && t < ends[1] - 0.05 {
                let reach = reach.min((t - ends[0]).min(ends[1] - t));
                let s = random(seed, 3).range(-0.25, 0.25) * board.width;
                for (node, lift) in crack_decals(t, s, reach, seed) {
                    place(
                        group,
                        node,
                        0.0,
                        0.0,
                        board.thickness / 2.0 + lift,
                        DQuat::IDENTITY,
                    );
                }
            }
        }
    }
}

/// A crack along the grain centred at `t`, `s` across the board: a light lip
/// around a dark split, tapering at both ends, in board coordinates, each with
/// how far over the board it lies.
fn crack_decals(t: f64, s: f64, reach: f64, seed: i32) -> Vec<(Node, f64)> {
    let mut rng = random(seed, 7);
    let count = 4;
    let path: Vec<DVec2> = (0..=count)
        .map(|i| {
            let x = t - reach + 2.0 * reach * f64::from(i) / f64::from(count);
            DVec2::new(x, s + rng.range(-0.012, 0.012))
        })
        .collect();
    [
        (0.009, CRACK_LIP_COLOR, DECAL_LIFT),
        (0.004, CRACK_COLOR, DECAL_LIFT + 0.002),
    ]
    .into_iter()
    .map(|(thickness, color, lift)| {
        let mut outline = Vec::with_capacity(path.len() * 2);
        for side in [1.0, -1.0] {
            for j in 0..path.len() {
                let i = if side > 0.0 { j } else { path.len() - 1 - j };
                let taper = (PI * i as f64 / (path.len() - 1) as f64).sin();
                outline.push(DVec2::new(path[i].x, path[i].y + side * thickness * taper));
            }
        }
        (
            scrap(shape_geometry(&[Shape::from_points(&outline)]), color),
            lift,
        )
    })
    .collect()
}

/// The four walls and the lid: front (+z), back, right (+x), left, lid (+y).
fn crate_faces(c: &CrateShape) -> [Face; 5] {
    let wall = |origin: DVec3, u: DVec3, n: DVec3, half: f64| Face {
        origin,
        u,
        v: DVec3::Y,
        n,
        half,
    };
    [
        wall(
            DVec3::new(0.0, 0.0, c.d / 2.0),
            DVec3::X,
            DVec3::Z,
            c.w / 2.0,
        ),
        wall(
            DVec3::new(0.0, 0.0, -c.d / 2.0),
            -DVec3::X,
            -DVec3::Z,
            c.w / 2.0,
        ),
        wall(
            DVec3::new(c.w / 2.0, 0.0, 0.0),
            -DVec3::Z,
            DVec3::X,
            c.d / 2.0,
        ),
        wall(
            DVec3::new(-c.w / 2.0, 0.0, 0.0),
            DVec3::Z,
            -DVec3::X,
            c.d / 2.0,
        ),
        Face {
            origin: DVec3::new(0.0, c.h, 0.0),
            u: DVec3::X,
            v: -DVec3::Z,
            n: DVec3::Y,
            half: c.w / 2.0,
        },
    ]
}

const LID: usize = 4;
/// `cargoStack(group, c, damageStage)`'s replacement: a framed, strapped crate of
/// boards on skids, drawn without the parts of its structure in `broken`
/// (`crate_structure`: the four walls, the lid with the straps over it, and the base of
/// skids, floor and hold). Every part draws the same whatever else is gone.
pub fn cargo_crate(group: &mut Node, c: CrateShape, broken: &PartSet) {
    let seed = crate_seed(&c);
    let mut rng = random(seed, 1);
    let faces = crate_faces(&c);
    let top = c.h - CRATE_LID;
    // Each node goes into the model only while the part it belongs to stands.
    let standing = |part: usize| !broken.contains(part);
    let add = |group: &mut Node, part: usize, node: Node| {
        if standing(part) {
            group.children.push(node);
        }
    };
    let lay = |group: &mut Node, part: usize, face: &Face, board: &Board, damage: &Damage| {
        if standing(part) {
            lay_board(group, face, board, damage);
        }
    };
    // Once drawn for a snapped strap; still drawn so every crate's boards keep their tones.
    let _snapped = rng.next();
    let tone = |rng: &mut Random| board_tone(c.color, rng);

    // Skids under the crate. A gone part's nodes are not built at all.
    let skids: &[f64] = if !standing(CRATE_BASE_PART) {
        &[]
    } else if c.w >= WIDE_CRATE {
        &[-0.36, 0.0, 0.36]
    } else {
        &[-0.34, 0.34]
    };
    for (i, &share) in skids.iter().enumerate() {
        let mut skid = timber_member(
            DVec3::new(c.d, CRATE_BASE, CRATE_SKID_WIDTH),
            hash(seed, i as i32 + 400),
            SKID_COLOR,
        );
        skid.rotation = DQuat::from_rotation_y(FRAC_PI_2);
        skid.position = DVec3::new(c.w * share, CRATE_BASE / 2.0, 0.0);
        add(group, CRATE_BASE_PART, skid);
    }
    // The floor; through a gone wall the walls' and lid's own inner faces show, shaded by
    // the lid.
    if standing(CRATE_BASE_PART) {
        let mut floor = timber_member(
            DVec3::new(
                c.w - 2.0 * CRATE_PLANK,
                FLOOR_THICKNESS,
                c.d - 2.0 * CRATE_PLANK,
            ),
            hash(seed, 450),
            scale_hex_color(c.color, 0.7),
        );
        floor.position = DVec3::new(0.0, CRATE_BASE + FLOOR_THICKNESS / 2.0, 0.0);
        add(group, CRATE_BASE_PART, floor);
    }
    // An opened crate has no liner: its boards are drawn whole, their backs lit in the
    // daylight let in, so a hole shows the far wall's boards and battens from inside
    // and two holes in line show the day through.
    let opened = !broken.is_empty();
    if !opened {
        // A liner turned inside out just within the walls: only its far side shows, so
        // seams and a gone wall look into the crate's dark hold, not out of the other
        // side.
        let mut liner = box_geometry(
            c.w - 2.0 * CRATE_PLANK - 0.006,
            top - CRATE_BASE - FLOOR_THICKNESS,
            c.d - 2.0 * CRATE_PLANK - 0.006,
        );
        if let Some(indices) = &mut liner.indices {
            for triangle in indices.chunks_mut(3) {
                triangle.swap(1, 2);
            }
        }
        for normal in &mut liner.normals {
            *normal = normal.map(|n| -n);
        }
        let middle = DVec3::new(0.0, (CRATE_BASE + FLOOR_THICKNESS + top) / 2.0, 0.0);
        let mut hold = scrap(liner, HOLD_COLOR);
        hold.position = middle;
        add(group, CRATE_BASE_PART, hold);
    }

    // Walls: sheathing planks, then the frame and brace over them.
    for (index, face) in faces[..4].iter().enumerate() {
        let wall = CRATE_WALLS[index];
        // Long walls cover the ends' plank edges and frames at the corners.
        let long = index < 2;
        let plank_half = if long {
            face.half
        } else {
            face.half - CRATE_PLANK
        };
        let rows = ((top - CRATE_BASE) / CRATE_BOARD_PITCH)
            .round()
            .clamp(3.0, 10.0);
        let pitch = (top - CRATE_BASE) / rows;
        for row in 0..rows as usize {
            let board = Board {
                u: 0.0,
                v: CRATE_BASE + pitch * (row as f64 + 0.5),
                angle: 0.0,
                length: plank_half * 2.0,
                width: pitch - SEAM,
                thickness: CRATE_PLANK,
                out: -CRATE_PLANK / 2.0,
                color: tone(&mut rng),
                seed: hash(seed, (index * 40 + row) as i32),
            };
            let skin = Damage {
                skin: !opened,
                ..Damage::default()
            };
            lay(
                group,
                crate_board_part(c.h, index, row),
                face,
                &board,
                &skin,
            );
        }
        let reach = if long {
            face.half + CRATE_BATTEN
        } else {
            face.half
        };
        let frame = |u: f64, v: f64, angle: f64, length: f64, salt: usize| Board {
            u,
            v,
            angle,
            length,
            width: CRATE_BATTEN_WIDTH,
            thickness: CRATE_BATTEN,
            out: CRATE_BATTEN / 2.0,
            color: BATTEN_COLOR,
            seed: hash(seed, (index * 40 + 20 + salt) as i32),
        };
        let bottom = frame(
            0.0,
            CRATE_BASE + CRATE_BATTEN_WIDTH / 2.0,
            0.0,
            reach * 2.0,
            0,
        );
        lay(group, wall, face, &bottom, &Damage::default());
        let top_batten = frame(0.0, c.h - CRATE_BATTEN_WIDTH / 2.0, 0.0, reach * 2.0, 1);
        lay(group, wall, face, &top_batten, &Damage::default());
        let post = c.h - CRATE_BASE - 2.0 * CRATE_BATTEN_WIDTH;
        for (salt, side) in [(2, -1.0), (3, 1.0)] {
            let edge = frame(
                side * (reach - CRATE_BATTEN_WIDTH / 2.0),
                (CRATE_BASE + c.h) / 2.0,
                FRAC_PI_2,
                post,
                salt,
            );
            lay(group, wall, face, &edge, &Damage::default());
        }
        // The brace rises corner to corner inside the frame, tucked under it.
        let (run, rise) = (2.0 * (reach - CRATE_BATTEN_WIDTH), post);
        let lean = if index % 2 == 0 { 1.0 } else { -1.0 };
        let brace = Board {
            width: BRACE_WIDTH,
            thickness: CRATE_BATTEN - 0.008,
            out: (CRATE_BATTEN - 0.008) / 2.0,
            ..frame(
                0.0,
                (CRATE_BASE + c.h) / 2.0,
                lean * rise.atan2(run),
                run.hypot(rise) + CRATE_BATTEN_WIDTH * 0.6,
                4,
            )
        };
        lay(group, wall, face, &brace, &Damage::default());
    }

    // The lid: boards across the top inside a frame along its long edges.
    let lid = &faces[LID];
    let rows = (c.d / CRATE_BOARD_PITCH).round().clamp(4.0, 12.0);
    let pitch = c.d / rows;
    let strap_x = c.w * STRAP_SPREAD;
    // Once drawn for a sprung board; still drawn so the lid's boards keep their tones.
    let _sprung = rng.next();
    // What sets this lid apart from its neighbours, drawn apart from the boards' stream.
    let mut own = random(seed, LID_STREAM);
    let stencil = (own.next() < STENCILLED).then(|| (own.next() * STENCIL_PANELS as f64) as usize);
    // The panel lies between the straps, whose edges hide its ends.
    let first_stencilled = (rows as usize - STENCIL_BOARDS) / 2;
    // Boards split along the grain, in from one end or the other.
    let splits = [own.next(), own.next(), own.next()].map(|at| (at * rows) as usize);
    for row in 0..rows as usize {
        let v = -c.d / 2.0 + pitch * (row as f64 + 0.5);
        let board = Board {
            u: 0.0,
            v,
            angle: 0.0,
            length: c.w,
            width: pitch - SEAM,
            thickness: CRATE_LID,
            out: -CRATE_LID / 2.0,
            color: tone(&mut rng),
            seed: hash(seed, 300 + row as i32),
        };
        let mut skin = Damage {
            skin: !opened,
            ..Damage::default()
        };
        for (index, _) in splits.iter().enumerate().filter(|&(_, &at)| at == row) {
            let crack = hash(board.seed, index as i32);
            let reach = random(crack, 10).range(0.2, 0.5);
            let end = if index == 1 { -1.0 } else { 1.0 };
            skin.cracks.push((end * (c.w * 0.4 - reach), reach, crack));
        }
        lay(group, CRATE_LID_PART, lid, &board, &skin);
        let Some(panel) = stencil else {
            continue;
        };
        if (first_stencilled..first_stencilled + STENCIL_BOARDS).contains(&row) {
            let slice = row - first_stencilled;
            let strip = stencil_strip(panel, slice, 2.0 * strap_x, board.width);
            let mut marked = shadowed(Arc::new(strip), timber_wood(board.color));
            marked.position = lid.at(0.0, v, STENCIL_LIFT);
            marked.rotation = lid.turn(0.0);
            add(group, CRATE_LID_PART, marked);
        }
    }
    for (salt, side) in [(0, -1.0), (1, 1.0)] {
        let board = Board {
            u: 0.0,
            v: side * (c.d / 2.0 - CRATE_BATTEN_WIDTH / 2.0),
            angle: 0.0,
            length: c.w,
            width: CRATE_BATTEN_WIDTH,
            thickness: CRATE_BATTEN,
            out: CRATE_BATTEN / 2.0,
            color: BATTEN_COLOR,
            seed: hash(seed, 350 + salt),
        };
        lay(group, CRATE_LID_PART, lid, &board, &Damage::default());
    }

    // Two steel straps over the lid and down the long walls, bridging between the
    // battens like tensioned bands: each length goes with the wall or lid it lies on.
    let over = c.h + CRATE_BATTEN + STRAP_THICKNESS / 2.0;
    let wrap = c.d / 2.0 + CRATE_BATTEN + STRAP_THICKNESS / 2.0;
    let rise = over + STRAP_THICKNESS / 2.0 - CRATE_BASE;
    for side in [-1.0, 1.0] {
        let x = side * strap_x;
        for wall in [-1.0, 1.0] {
            // The front wall faces +z, the back -z.
            let part = if wall > 0.0 {
                CRATE_WALLS[0]
            } else {
                CRATE_WALLS[1]
            };
            if standing(part) {
                let size = DVec3::new(STRAP_WIDTH, rise, STRAP_THICKNESS);
                let mut down = strap(size, hash(seed, (500.0 + side + 3.0 * wall) as i32));
                down.position = DVec3::new(x, CRATE_BASE + rise / 2.0, wall * wrap);
                add(group, part, down);
            }
        }
        // Drawn whether the lid stands or not, so later draws keep their values.
        let buckle_at = rng.range(-0.2, 0.2) * c.d;
        if standing(CRATE_LID_PART) {
            let span = 2.0 * wrap + STRAP_THICKNESS;
            let size = DVec3::new(STRAP_WIDTH, STRAP_THICKNESS, span);
            let mut across = strap(size, hash(seed, 510 + side as i32));
            across.position = DVec3::new(x, over, 0.0);
            add(group, CRATE_LID_PART, across);
            let size = DVec3::new(STRAP_WIDTH + 0.025, 0.014, 0.1);
            let mut buckle = strap(size, hash(seed, 520 + side as i32));
            buckle.position = DVec3::new(x, over + STRAP_THICKNESS, buckle_at);
            add(group, CRATE_LID_PART, buckle);
        }
    }
    // The arrises toward the camera, knocked by forks and hulls: the front wall's top and
    // corners and the lid's front edge.
    let mut knocks = random(seed, SCAR_STREAM);
    let front = &faces[0];
    let reach = front.half + CRATE_BATTEN;
    let post = DVec2::new(0.0, c.h - CRATE_BASE);
    for (part, face, start, run, inward) in [
        (
            CRATE_WALLS[0],
            front,
            DVec2::new(-reach, c.h),
            DVec2::new(2.0 * reach, 0.0),
            DVec2::NEG_Y,
        ),
        (
            CRATE_WALLS[0],
            front,
            DVec2::new(-reach, CRATE_BASE),
            post,
            DVec2::X,
        ),
        (
            CRATE_WALLS[0],
            front,
            DVec2::new(reach, CRATE_BASE),
            post,
            DVec2::NEG_X,
        ),
        (
            CRATE_LID_PART,
            lid,
            DVec2::new(-c.w / 2.0, -c.d / 2.0),
            DVec2::new(c.w, 0.0),
            DVec2::Y,
        ),
    ] {
        let marks = scars(face, start, run, inward, &mut knocks);
        add(group, part, marks);
    }
    batch(group);
    let edge = DVec2::new(c.w, c.d) / 2.0;
    weather_crate(group, Age::of_crate(seed), |p, normal| {
        let splash = DIRT_COVER * (1.0 - smoothstep(p.y, 0.0, DIRT_HEIGHT));
        let grime = if normal.y > 0.5 && p.y > top {
            let inside = (edge.y - p.z.abs()).clamp(0.0, LID_GRIME_REACH);
            LID_GRIME + (1.0 - LID_GRIME) * inside / LID_GRIME_REACH
        } else {
            1.0
        };
        (splash, grime)
    });
}

/// The model of a broken crate's section, centred on its body: `size` is along
/// its boards, up its face and through it (see [`CratePiece`]), `color` the
/// crate's paint and `look` picks how it tore. Batched like the watchtower's
/// pieces; the renderer shares one model between sections that look alike.
pub fn crate_piece_model(piece: CratePiece, size: DVec3, color: u32, look: u32) -> Node {
    let seed = to_int32(f64::from(look) + 1.0).wrapping_mul(0x2c1b_3c6d);
    let mut rng = random(seed, 0);
    let mut group = Node::default();
    let (length, height) = (size.x, size.y);
    let half = length / 2.0;
    // The section's own frame: boards along x, outside towards +z. Sheathing lies
    // behind z = 0 and the frame in front of it, as on the standing crate.
    let face = Face {
        origin: DVec3::new(0.0, 0.0, size.z / 2.0 - CRATE_BATTEN),
        u: DVec3::X,
        v: DVec3::Y,
        n: DVec3::Z,
        half,
    };
    let tone = |rng: &mut Random| board_tone(color, rng);
    let loose = || Damage {
        coarse: true,
        ..Damage::default()
    };
    match piece {
        CratePiece::Wall
        | CratePiece::WallLeft
        | CratePiece::WallMiddle
        | CratePiece::WallRight => {
            // Torn sides are ragged; at a clean side the boards met a corner.
            let (low, high) = piece.torn();
            let ragged = |rng: &mut Random, deepest: f64| {
                let mut gaps = Vec::new();
                for (torn, side) in [(low, -1.0), (high, 1.0)] {
                    if torn {
                        let depth = rng.range(0.03, deepest).min(length * 0.35);
                        gaps.push(if side > 0.0 {
                            (half - depth, half + 1.0)
                        } else {
                            (-half - 1.0, -half + depth)
                        });
                    }
                }
                gaps
            };
            let rows = (height / CRATE_BOARD_PITCH).round().max(3.0);
            let pitch = height / rows;
            // A board or two knocked clean out somewhere; a wall that came away
            // whole always shows the blast.
            let knocked = if low || high { 1 } else { 2 };
            let missing: Vec<usize> = (0..knocked)
                .map(|_| (rng.next() * rows * 1.6) as usize)
                .collect();
            for row in 0..rows as usize {
                let board = Board {
                    u: 0.0,
                    v: -height / 2.0 + pitch * (row as f64 + 0.5),
                    angle: 0.0,
                    length,
                    width: pitch - SEAM,
                    thickness: CRATE_PLANK,
                    out: -CRATE_PLANK / 2.0,
                    color: tone(&mut rng),
                    seed: hash(seed, row as i32),
                };
                let mut damage = Damage {
                    gaps: ragged(&mut rng, 0.42),
                    ..loose()
                };
                if missing.contains(&row) {
                    let at = rng.range(-0.3, 0.3) * length;
                    damage
                        .gaps
                        .push((at - rng.range(0.12, 0.3), at + rng.range(0.1, 0.3)));
                }
                lay_board(&mut group, &face, &board, &damage);
            }
            let frame = |u: f64, v: f64, angle: f64, length: f64, salt: i32| Board {
                u,
                v,
                angle,
                length,
                width: CRATE_BATTEN_WIDTH,
                thickness: CRATE_BATTEN,
                out: CRATE_BATTEN / 2.0,
                color: BATTEN_COLOR,
                seed: hash(seed, 40 + salt),
            };
            for (salt, side) in [(0, -1.0), (1, 1.0)] {
                let batten = frame(
                    0.0,
                    side * (height / 2.0 - CRATE_BATTEN_WIDTH / 2.0),
                    0.0,
                    length,
                    salt,
                );
                let damage = Damage {
                    gaps: ragged(&mut rng, 0.6),
                    ..loose()
                };
                lay_board(&mut group, &face, &batten, &damage);
            }
            let post = height - 2.0 * CRATE_BATTEN_WIDTH;
            for (torn, side, salt) in [(low, -1.0, 2), (high, 1.0, 3)] {
                if !torn {
                    let corner = frame(
                        side * (half - CRATE_BATTEN_WIDTH / 2.0),
                        0.0,
                        FRAC_PI_2,
                        post,
                        salt,
                    );
                    lay_board(&mut group, &face, &corner, &loose());
                }
            }
            // The brace: corner to corner on a whole wall, a stub climbing from the
            // corner on a wall's end, a broken length across a middle.
            let lean = if rng.next() < 0.5 { -1.0 } else { 1.0 };
            let (start, run, kept) = match (low, high) {
                (false, false) => {
                    let run = length - 2.0 * CRATE_BATTEN_WIDTH;
                    (
                        -lean * (half - CRATE_BATTEN_WIDTH),
                        lean * run,
                        run.hypot(post),
                    )
                }
                (false, true) => {
                    let run = 2.0 * length;
                    let kept = run.hypot(post) * rng.range(0.32, 0.45);
                    (-half + CRATE_BATTEN_WIDTH, run, kept)
                }
                (true, false) => {
                    let run = 2.0 * length;
                    let kept = run.hypot(post) * rng.range(0.32, 0.45);
                    (half - CRATE_BATTEN_WIDTH, -run, kept)
                }
                (true, true) => (-half, 3.0 * length, length * 1.05),
            };
            let angle = post.atan2(run) * if low && high { lean } else { 1.0 };
            let direction = DVec2::new(angle.cos(), angle.sin());
            let from = if low && high {
                DVec2::new(-half, -direction.y * length / 2.0)
            } else {
                DVec2::new(start, -post / 2.0)
            };
            let middle = from + direction * (kept / 2.0);
            let brace = Board {
                u: middle.x,
                v: middle.y,
                angle,
                length: kept + CRATE_BATTEN_WIDTH * 0.3,
                width: BRACE_WIDTH,
                thickness: CRATE_BATTEN - 0.008,
                out: (CRATE_BATTEN - 0.008) / 2.0,
                color: BATTEN_COLOR,
                seed: hash(seed, 45),
            };
            let end = kept / 2.0 + CRATE_BATTEN_WIDTH * 0.15;
            let mut gaps = Vec::new();
            if high || low {
                gaps.push((end - 0.02, end + 1.0));
            }
            if low && high {
                gaps.push((-end - 1.0, -end + 0.02));
            }
            lay_board(&mut group, &face, &brace, &Damage { gaps, ..loose() });
        }
        CratePiece::Lid | CratePiece::LidFront | CratePiece::LidMiddle | CratePiece::LidBack => {
            // Boards along x. Along each torn edge (-y, +y) the outermost boards
            // broke part way along; each clean edge keeps its frame batten.
            let (low, high) = piece.torn();
            let lid_face = Face {
                origin: DVec3::new(0.0, 0.0, size.z / 2.0 - CRATE_BATTEN),
                ..face
            };
            let rows = (height / CRATE_BOARD_PITCH).round().max(2.0);
            let pitch = height / rows;
            for row in 0..rows as usize {
                let v = -height / 2.0 + pitch * (row as f64 + 0.5);
                let board = Board {
                    u: 0.0,
                    v,
                    angle: 0.0,
                    length,
                    width: pitch - SEAM,
                    thickness: CRATE_LID,
                    out: -CRATE_LID / 2.0,
                    color: tone(&mut rng),
                    seed: hash(seed, row as i32),
                };
                let near = |side: f64| side * v > height / 2.0 - pitch * 1.5;
                let mut damage = loose();
                if (low && near(-1.0)) || (high && near(1.0)) {
                    let at = rng.range(-0.35, 0.35) * length;
                    damage.gaps.push(if rng.next() < 0.5 {
                        (at, half + 1.0)
                    } else {
                        (-half - 1.0, at)
                    });
                }
                lay_board(&mut group, &lid_face, &board, &damage);
            }
            for (torn, side) in [(low, -1.0), (high, 1.0)] {
                if torn {
                    continue;
                }
                let frame = Board {
                    u: 0.0,
                    v: side * (height / 2.0 - CRATE_BATTEN_WIDTH / 2.0),
                    angle: 0.0,
                    length,
                    width: CRATE_BATTEN_WIDTH,
                    thickness: CRATE_BATTEN,
                    out: CRATE_BATTEN / 2.0,
                    color: BATTEN_COLOR,
                    seed: hash(seed, 60 + side as i32),
                };
                lay_board(&mut group, &lid_face, &frame, &loose());
            }
            // The straps' ends: anchored at a clean edge, lying over the lid and
            // curling up where they tore. A middle piece lost its straps.
            let anchor = match (low, high) {
                (true, true) => None,
                (true, false) => Some(1.0),
                _ => Some(-1.0),
            };
            if let Some(edge_side) = anchor {
                let toward = -edge_side;
                for side in [-1.0, 1.0] {
                    let reach = height * rng.range(0.55, 0.95);
                    let curled = rng.range(0.15, 0.3).min(reach * 0.5);
                    let flat = reach - curled;
                    let x = side * length * STRAP_SPREAD;
                    let edge = edge_side * height / 2.0;
                    let rest = size.z / 2.0 + STRAP_THICKNESS / 2.0;
                    let band =
                        |long: f64| strap(DVec3::new(STRAP_WIDTH, long, STRAP_THICKNESS), seed);
                    let mut lying = band(flat);
                    lying.position = DVec3::new(x, edge + toward * flat / 2.0, rest);
                    group.children.push(lying);
                    let mut tip = band(curled);
                    let bend = DVec3::new(x, edge + toward * flat, rest);
                    let curl = DQuat::from_rotation_x(toward * rng.range(0.5, 1.0));
                    tip.position = bend + curl * DVec3::new(0.0, toward * curled / 2.0, 0.0);
                    tip.rotation = curl;
                    group.children.push(tip);
                }
            }
        }
        CratePiece::Skid => {
            let face = Face {
                origin: DVec3::ZERO,
                ..face
            };
            let board = Board {
                u: 0.0,
                v: 0.0,
                angle: 0.0,
                length,
                width: height,
                thickness: size.z,
                out: 0.0,
                color: SKID_COLOR,
                seed,
            };
            let at = half - rng.range(0.0, 0.25);
            lay_board(
                &mut group,
                &face,
                &board,
                &Damage {
                    gaps: vec![(at, half + 1.0)],
                    ..loose()
                },
            );
        }
        CratePiece::Plank => {
            let face = Face {
                origin: DVec3::ZERO,
                ..face
            };
            let board = Board {
                u: 0.0,
                v: 0.0,
                angle: 0.0,
                length,
                width: height,
                thickness: size.z,
                out: 0.0,
                color: tone(&mut rng),
                seed,
            };
            let (left, right) = (rng.range(0.0, 0.2), rng.range(0.0, 0.2));
            lay_board(
                &mut group,
                &face,
                &board,
                &Damage {
                    gaps: vec![(-half - 1.0, -half + left), (half - right, half + 1.0)],
                    ..loose()
                },
            );
        }
    }
    batch(&mut group);
    weather_crate(&mut group, Age::SECTION, |_, _| (0.0, 1.0));
    group
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::node_bounds;
    use crate::sim::crate_structure::crate_structure;
    use crate::sim::structure::Role;

    /// The nearest front-facing wood a ray from `origin` along `dir` meets, as the
    /// distance along it (Möller–Trumbore over the batched triangles).
    fn first_board(node: &Node, origin: DVec3, dir: DVec3) -> Option<f64> {
        let mut group = node.clone();
        batch(&mut group);
        group
            .children
            .iter()
            .filter_map(|child| child.drawable.as_ref())
            .filter(|drawable| drawable.material.map.is_some())
            .flat_map(|drawable| drawable.mesh.positions.chunks(3))
            .filter_map(|triangle| {
                let [a, b, c] = [0, 1, 2].map(|i| {
                    let p = triangle[i];
                    DVec3::new(f64::from(p[0]), f64::from(p[1]), f64::from(p[2]))
                });
                let (e1, e2) = (b - a, c - a);
                let p = dir.cross(e2);
                // Back faces are culled, as the GPU does (the hold is inside out).
                let det = e1.dot(p);
                if det < 1e-12 {
                    return None;
                }
                let t0 = origin - a;
                let u = t0.dot(p) / det;
                let q = t0.cross(e1);
                let v = dir.dot(q) / det;
                let t = e2.dot(q) / det;
                (u >= 0.0 && v >= 0.0 && u + v <= 1.0 && t > 0.0).then_some(t)
            })
            .min_by(f64::total_cmp)
    }

    #[test]
    fn a_blown_out_wall_opens_the_crate_to_its_far_wall() {
        let c = CrateShape {
            x: 4.0,
            z: -20.0,
            w: 3.0,
            d: 3.0,
            h: 2.6,
            color: 0xb88b53,
        };
        // Looking straight into the front, and into the back opposite it.
        let front = DVec3::new(0.3, 1.1, c.d);
        let back = DVec3::new(0.3, 1.1, -c.d);
        let mut intact = Node::default();
        cargo_crate(&mut intact, c, &PartSet::EMPTY);
        let wall = first_board(&intact, front, -DVec3::Z).expect("the front is boarded");
        assert!((wall - c.d / 2.0).abs() < 1e-3, "the sheathing: {wall}");
        let mut blown = Node::default();
        let (rows, _) = crate::sim::crate_layout::crate_wall_rows(c.h);
        let front_wall = (0..rows).map(|row| crate_board_part(c.h, 0, row));
        cargo_crate(
            &mut blown,
            c,
            &PartSet::from_indices(std::iter::once(CRATE_WALLS[0]).chain(front_wall)),
        );
        let through = first_board(&blown, front, -DVec3::Z).expect("the back wall");
        assert!(through > c.d, "the front is gone: {through}");
        let far = first_board(&blown, back, DVec3::Z).expect("the back is boarded");
        assert!(
            (far - c.d / 2.0).abs() < 1e-3,
            "the back wall is whole: {far}"
        );
    }

    #[test]
    fn two_holes_in_line_show_the_day_through_an_opened_crate() {
        let c = CrateShape {
            x: 4.0,
            z: 20.0,
            w: 3.0,
            d: 3.0,
            h: 2.6,
            color: 0xb88b53,
        };
        let (_, pitch) = crate::sim::crate_layout::crate_wall_rows(c.h);
        let row = 1;
        let y = CRATE_BASE + pitch * (row as f64 + 0.5);
        let holed = PartSet::from_indices([0, 1].map(|face| crate_board_part(c.h, face, row)));
        let mut node = Node::default();
        cargo_crate(&mut node, c, &holed);
        let origin = DVec3::new(0.3, y, c.d);
        // Nothing inside the crate stops the line: past its back wall it meets at most
        // the back's brace on the outside.
        let first = first_board(&node, origin, -DVec3::Z);
        assert!(
            first.is_none_or(|t| t > 1.5 * c.d - 1e-3),
            "the line through both holes stops at {first:?}"
        );
    }

    #[test]
    fn every_section_look_fits_the_body_it_rides() {
        for (w, d, h) in [(3.1, 3.0, 2.6), (2.4, 2.8, 2.1), (2.0, 2.0, 2.0)] {
            let layout = crate_structure(w, d, h);
            let sections = layout
                .parts
                .iter()
                .chain(&layout.pieces)
                .filter_map(|part| match part.role {
                    Role::Crate(crate_part) => crate_part.section,
                    _ => None,
                });
            for section in sections {
                let piece = section.piece;
                for look in 0..3 {
                    let size = DVec3::from_array(section.size);
                    let node = crate_piece_model(piece, size, 0xb47a49, look);
                    let bounds = node_bounds(&node, glam::DMat4::IDENTITY);
                    // Splinters and a curled strap end may poke a little past the box.
                    let slack = DVec3::splat(0.25);
                    assert!(
                        bounds.min.cmpge(-size / 2.0 - slack).all()
                            && bounds.max.cmple(size / 2.0 + slack).all(),
                        "{piece:?} {size:?}: {bounds:?}"
                    );
                    assert!(
                        bounds.max.x - bounds.min.x > size.x * 0.6,
                        "{piece:?} keeps its length"
                    );
                }
            }
        }
    }
}
