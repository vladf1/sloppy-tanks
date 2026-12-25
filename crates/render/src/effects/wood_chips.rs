//! Wood a shell tears out of a cargo crate: splinters, board shards and chips that
//! burst from the struck face or from the bursting crate, tumble, bounce, tip over
//! flat on the ground, lie a few seconds and shrink away, plus the pale excelsior
//! packing a burst crate spills, which flutters down slowly; and what a shell knocks
//! out of a cottage: lengths of painted board, broken studs, plaster lumps and bent
//! scraps of roofing. Lit by the sun like the falling leaves. One bounded instanced
//! draw per shape (splinters, boards, lumps, scraps) and one for straw; a full pool
//! drops its oldest piece. The crate's big panels, lid halves and skid are simulation
//! fragments; everything here is cosmetic and draws from `CosmeticRandom`.

use std::collections::VecDeque;
use std::f32::consts::PI;
use std::f64::consts::{FRAC_PI_2, TAU};

use glam::{DVec3, Mat3, Mat4, Quat, Vec3};
use sloppy_core::geometry::Mesh;
use sloppy_core::sim::house_structure::CHIMNEY_BRICK;
use sloppy_core::sim::{CoverKind, SimEvent, SimEventType};

use super::pool::{PoolBuffer, record};
use super::random::CosmeticRandom;
use super::walls::{BRICK, Strike};
use crate::color::hex_to_linear;
use crate::draw_list::InstanceRecord;

pub const MAX_WOOD_CHIPS: usize = 512;
pub const MAX_BOARDS: usize = 192;
pub const MAX_LUMPS: usize = 128;
pub const MAX_SCRAPS: usize = 96;
pub const MAX_STRAW: usize = 256;
const GRAVITY: f64 = 9.8;
/// The share of its fall speed a piece keeps bouncing off the ground, and of its
/// slide and tumble a ground contact leaves it.
const RESTITUTION: f64 = 0.25;
const GROUND_FRICTION: f64 = 0.55;
/// A piece bouncing up slower than this, or on its third contact, settles.
const SETTLE_SPEED: f64 = 0.9;
const MAX_BOUNCES: u8 = 3;
/// Seconds a settling piece takes to tip over flat.
const SETTLE_SECONDS: f32 = 0.16;
/// Grounded pieces slide to a stop at this rate (1/s), and count as stopped below
/// this speed (m/s).
const SLIDE_DRAG: f64 = 7.0;
const STOPPED: f64 = 0.02;
/// Landed pieces lie this far above the ground, clear of its decals and the harbor
/// paving.
const CLEARANCE: f64 = 0.03;
/// Seconds a landed piece lies, [minimum, random span], then shrinks away.
const WOOD_REST: [f64; 2] = [16.0, 8.0];
const STRAW_REST: [f64; 2] = [4.0, 3.0];
const SHRINK: f64 = 0.8;
/// Physics never steps further than this at once (a hidden tab's catch-up frame).
const MAX_STEP: f64 = 0.05;
/// A landed piece props up on debris by at most this tilt (radians).
const MAX_LEAN: f64 = 0.14;

/// A shell hit tears [minimum, random span] pieces from the face, the first few long
/// slivers, in a cone this wide (radians) around the face normal; this share skids
/// out along the face instead.
const HIT_PIECES: [usize; 2] = [10, 7];
const HIT_LONG_SLIVERS: usize = 2;
const HIT_CONE: f64 = 1.22;
const HIT_FACE_SPRAY: f64 = 0.22;
/// A shell hit without its height strikes about here.
pub(super) const HIT_HEIGHT: f64 = 1.1;
/// A burst crate throws [minimum, random span] pieces from inside this half width
/// of its footprint (footprints are 2.4-3.1 m square).
const BURST_PIECES: [usize; 2] = [56, 12];
const BURST_HALF_WIDTH: f64 = 1.1;
/// The first pieces of a burst are broken-off lengths of board.
const BURST_BOARDS: usize = 10;
/// A loose board a shell bursts throws this many pieces per metre of its length,
/// within [fewest, most].
const SHATTER_PIECES_PER_METRE: f64 = 7.0;
const SHATTER_PIECES: [usize; 2] = [8, 22];
/// A cottage's broken part throws this many pieces per metre of its size, within
/// [fewest, most], out (m/s) and up (m/s) as [`between`] spans.
const PART_PIECES_PER_METRE: f64 = 3.0;
const PART_PIECES: [usize; 2] = [4, 9];
const PART_SPEED: [f64; 2] = [0.6, 2.2];
const PART_LIFT: [f64; 2] = [0.4, 1.8];
/// Of the pieces of a part broken out of a cottage's outer wall, every second one
/// (its lengths of board) comes out of the face into the yard this fast (m/s), within
/// this cone (radians); the rest go on with the shell into the room.
const BREACH_SPEED: [f64; 2] = [1.2, 3.0];
const BREACH_CONE: f64 = 1.3;
/// Of the pieces of a board, timber or post a shell bursts, this many in every five
/// spring back out of the struck face, this fast (m/s), within this cone (radians):
/// flung on alone, they all vanished behind a wall the gunner stood before.
const SHATTER_BACK: usize = 2;
const SHATTER_BACK_SPEED: [f64; 2] = [1.0, 2.8];
const SHATTER_BACK_CONE: f64 = 1.5;
/// A burst timber longer than this (m) tears into this many long splits first.
const TIMBER_LENGTH: f64 = 2.0;
const TIMBER_SPLITS: usize = 5;
/// A timber knocked out whole, whose event is no larger than this (m), sheds splinters
/// off its struck face alone, all of them back toward the gun, this far (m) out from its
/// middle and this many of them long splits.
const DISLODGED_SIZE: f64 = 1.0;
const DISLODGED_FACE: f64 = 0.4;
const DISLODGED_SPLITS: usize = 3;
/// A destroyed crate without its height stood about this tall.
pub(super) const CRATE_HEIGHT: f64 = 2.4;
/// Of a burst, this share only tumbles out around the crate's foot, this share is
/// spall thrown back out of the struck face toward the gun, and of the rest flung
/// on, this share goes up in high arcs.
const SLUMP: f64 = 0.3;
const SPALL: f64 = 0.12;
const HIGH_ARC: f64 = 0.2;
/// Excelsior tufts a burst spills, each of [minimum, random span] fibres.
const STRAW_TUFTS: usize = 6;
const STRAW_FIBRES: [usize; 2] = [7, 4];

/// Wood colors: split-open fresh wood, tan (any paler, splinters on grass read as scraps
/// of paper), and a crate's weathered boards when the event names none.
const FRESH_WOOD: [u32; 2] = [0xddb57f, 0xcda065];
const CRATE_WOOD: u32 = 0xb47a49;
/// Sawn and split wood's bare grain, and how far a piece's bare wood (its end grain,
/// split sides and a board's back) turns from its own wood's color toward it: a piece
/// keeps its wood's hue with pale ends, never a grey shard.
const END_GRAIN: u32 = 0xe4c494;
const END_GRAIN_SHARE: f32 = 0.6;
/// How much darker a piece's broken heart is than its faces.
const HEART_SHADE: f64 = 0.8;
const STRAW_COLORS: [u32; 2] = [0xd8b45a, 0xe6c97a];

/// What a piece is shaped like, which picks the pool that draws it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Shape {
    /// A splinter tapering to a point (`splinter_mesh`): slivers, shards, chips.
    Splinter,
    /// A length of board, sawn square at one end and broken jagged at the other,
    /// its face lighter than its back and edges (`board_mesh`): siding, trim,
    /// studs and chunks of wall.
    Board,
    /// A rough lump (`lump_mesh`): plaster and mortar.
    Lump,
    /// A bent, torn scrap of sheet (`scrap_mesh`): roofing and shingles.
    Scrap,
}

/// A piece's size in metres, each [minimum, random span]: length along the grain,
/// width and thickness (a scrap's bend follows its width instead), and its shape.
#[derive(Clone, Copy, Debug, PartialEq)]
struct Cut {
    length: [f64; 2],
    width: [f64; 2],
    thickness: [f64; 2],
    shape: Shape,
}

/// How deep a scrap's bend is against its width.
const SCRAP_BEND: f32 = 0.45;

const LONG_SLIVER: Cut = Cut {
    length: [0.45, 0.3],
    width: [0.045, 0.03],
    thickness: [0.022, 0.012],
    shape: Shape::Splinter,
};
const SLIVER: Cut = Cut {
    length: [0.22, 0.3],
    width: [0.035, 0.035],
    thickness: [0.018, 0.012],
    shape: Shape::Splinter,
};
/// Wood splits along its grain: a shard is a short, broad splinter, never a lump
/// as wide as it is long (those read as stone).
const SHARD: Cut = Cut {
    length: [0.2, 0.25],
    width: [0.05, 0.06],
    thickness: [0.02, 0.015],
    shape: Shape::Splinter,
};
const BOARD: Cut = Cut {
    length: [0.5, 0.5],
    width: [0.1, 0.06],
    thickness: [0.035, 0.015],
    shape: Shape::Splinter,
};
const CHIP: Cut = Cut {
    length: [0.08, 0.08],
    width: [0.03, 0.03],
    thickness: [0.012, 0.01],
    shape: Shape::Splinter,
};
/// A long split torn off a squared timber, as thick as a wrist.
const TIMBER_SPLIT: Cut = Cut {
    length: [0.6, 0.7],
    width: [0.09, 0.07],
    thickness: [0.045, 0.03],
    shape: Shape::Splinter,
};
/// A sawn-off length of plank: the struck wood's face, bare back and edges, and
/// end grain at its sawn and broken ends.
const OFFCUT: Cut = Cut {
    length: [0.25, 0.45],
    width: [0.08, 0.06],
    thickness: [0.025, 0.012],
    shape: Shape::Board,
};

/// A shell through a cottage's wall tears out [minimum, random span] pieces: the
/// first few lengths of painted siding, then painted shards, splinters of its
/// framing, lumps of plaster and a trim board or two, thrown out of the face in a
/// cone this wide (radians), fast enough that a few clear the yard.
const SIDING_PIECES: [usize; 2] = [15, 6];
const SIDING_BOARDS: usize = 5;
/// After the siding and a trim board, this many broken studs of the framing.
const SIDING_STUDS: usize = 2;
/// Plaster lumps fall out of the wall at this share of the boards' speed, so they
/// pile at its foot.
const PLASTER_DROP: f64 = 0.45;
const SIDING_CONE: f64 = 1.4;
const SIDING_SPEED: [f64; 2] = [1.2, 4.5];
/// A heavy chunk of wall: siding still nailed to a scrap of sheathing.
const WALL_CHUNK: Cut = Cut {
    length: [0.6, 0.5],
    width: [0.3, 0.2],
    thickness: [0.06, 0.03],
    shape: Shape::Board,
};
/// A fallen cottage's dust, and how far a pile hit's pieces are dulled toward it:
/// they come off the pile already dusty, but still in their own paint.
const RUBBLE_DUST: u32 = 0x7d7366;
const RUBBLE_DUST_BLEND: f32 = 0.25;
/// A shell in a fallen cottage's pile throws this many pieces and up to this many
/// more, the first few lengths of board, out (m/s) and up (m/s) as
/// [`between`] spans.
const RUBBLE_PIECES: [usize; 2] = [22, 8];
const RUBBLE_BOARDS: usize = 8;
const RUBBLE_SPEED: [f64; 2] = [1.2, 2.2];
const RUBBLE_LIFT: [f64; 2] = [3.2, 3.0];
/// Plaster and lath out of a fallen cottage's walls, dulled by the fall.
const HOUSE_PLASTER: [u32; 2] = [0xa99d89, 0x857a69];
/// A torn-off scrap of roofing sheet, bent where it tore.
const SHEET_SCRAP: Cut = Cut {
    length: [0.35, 0.45],
    width: [0.2, 0.2],
    thickness: [0.01, 0.0],
    shape: Shape::Scrap,
};
/// Plaster and lath from inside the wall: lumps thicker than wood chips, grey with
/// the lath's dirt in them, so the spill under a wall is not paper-white.
const PLASTER_LUMP: Cut = Cut {
    length: [0.06, 0.18],
    width: [0.05, 0.14],
    thickness: [0.04, 0.08],
    shape: Shape::Lump,
};
const PLASTER: [u32; 2] = [0x9d968a, 0x7a7266];
/// Half a brick, snapped across: a chimney or a brick wall breaks into these, never into
/// boards, its broken end and sides the raw fired core inside its weathered face.
const BRICK_BAT: Cut = Cut {
    length: [0.11, 0.13],
    width: [0.1, 0.03],
    thickness: [0.06, 0.02],
    shape: Shape::Board,
};
const BRICK_CORE: u32 = 0xb8745a;
/// Torn roofing felt, for a pile's bent scraps.
const ROOFING_FELT: u32 = 0x4a4640;
/// A cottage hit's pieces are mostly its painted boards and their dark weathered
/// backs, and few freshly split pale ones.
const SIDING_MIX: Mix = Mix {
    slivers: 0.3,
    shards: 0.6,
    fresh: 0.2,
    boards: 0.75,
};
/// How a cottage hit's pieces are shaded: [darkest, range].
const SIDING_SHADE: (f64, f64) = (0.62, 0.26);
/// A torn length of painted clapboard, wider and longer than a crate's board.
const SIDING_BOARD: Cut = Cut {
    length: [0.3, 0.75],
    width: [0.12, 0.07],
    thickness: [0.024, 0.012],
    shape: Shape::Board,
};
/// A length of trim board.
const TRIM_BOARD: Cut = Cut {
    shape: Shape::Board,
    ..BOARD
};
/// A broken length of a wall's framing stud.
const STUD: Cut = Cut {
    length: [0.3, 0.45],
    width: [0.085, 0.015],
    thickness: [0.04, 0.01],
    shape: Shape::Board,
};

/// Which pieces a hit or burst is made of: slivers below `slivers`, shards below
/// `shards`, chips above; and its colors: fresh wood below `fresh`, the crate's
/// boards below `boards`, their darker heart above.
#[derive(Clone, Copy, Debug)]
struct Mix {
    slivers: f64,
    shards: f64,
    fresh: f64,
    boards: f64,
}

/// A struck face's pieces mostly keep the boards' own wood on their faces, their split
/// sides and ends pale; a few split right through show fresh wood all over (with most
/// fresh, splinters in shade read as grey stone).
const HIT_MIX: Mix = Mix {
    slivers: 0.35,
    shards: 0.6,
    fresh: 0.15,
    boards: 0.9,
};
/// The splinters off a timber's struck face are half of them split right through: its
/// weathered brown alone was lost against the ground.
const FACE_MIX: Mix = Mix {
    slivers: 0.5,
    shards: 0.9,
    fresh: 0.5,
    boards: 0.95,
};
const BURST_MIX: Mix = Mix {
    slivers: 0.45,
    shards: 0.8,
    fresh: 0.12,
    boards: 0.85,
};

#[derive(Clone, Copy, Debug, PartialEq)]
enum Stage {
    Flying {
        bounces: u8,
    },
    Settling {
        from: Quat,
        to: Quat,
        progress: f32,
    },
    /// Seconds left lying; negative while shrinking away.
    Lying {
        left: f64,
    },
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Piece {
    pub position: DVec3,
    pub velocity: DVec3,
    rotation: Quat,
    /// The tumble's world axis and rate (rad/s).
    spin_axis: Vec3,
    spin: f32,
    /// The instance scale, and the half extents that meet the ground.
    scale: Vec3,
    half: Vec3,
    /// Linear air drag per second: none for wood, a lot for straw.
    drag: f64,
    /// Straw's sideways flutter: speed (m/s), rate (rad/s) and phase, along a fixed
    /// horizontal direction.
    flutter: [f64; 3],
    flutter_direction: [f64; 2],
    age: f64,
    /// Seconds it lies once landed.
    rest: f64,
    /// The tilt it lands with.
    lean: f32,
    stage: Stage,
    /// Linear RGB: its faces (paint or the struck wood) and its bare wood.
    color: [f32; 3],
    bare: [f32; 3],
    shape: Shape,
    /// Whether its record shows it as it is: false once it moves, and for a new piece.
    drawn: bool,
}

impl Piece {
    pub fn landed(&self) -> bool {
        matches!(self.stage, Stage::Lying { .. })
    }

    /// The share of its size left while shrinking away.
    fn size(&self) -> f32 {
        match self.stage {
            Stage::Lying { left } if left < 0.0 => (1.0 + left / SHRINK).max(0.0) as f32,
            _ => 1.0,
        }
    }

    fn world(&self) -> Mat4 {
        let size = self.size();
        let mut position = self.position.as_vec3();
        if size < 1.0 {
            // It sinks as it shrinks, its underside staying on the ground.
            position.y = CLEARANCE as f32 + extent(self.rotation, self.half) as f32 * size;
        }
        Mat4::from_scale_rotation_translation(self.scale * size, self.rotation, position)
    }
}

/// How far below its centre a box with these half extents reaches at `rotation`.
fn extent(rotation: Quat, half: Vec3) -> f64 {
    let axes = Mat3::from_quat(rotation);
    f64::from(
        axes.x_axis.y.abs() * half.x + axes.y_axis.y.abs() * half.y + axes.z_axis.y.abs() * half.z,
    )
}

/// The resting pose nearest `rotation`: lying on its broad face (local Y up or
/// down) along the same heading, propped up by `lean`.
fn lying(rotation: Quat, lean: f32) -> Quat {
    let grain = rotation * Vec3::X;
    let yaw = (-grain.z).atan2(grain.x);
    let roll = if (rotation * Vec3::Y).y < 0.0 {
        PI + lean
    } else {
        lean
    };
    Quat::from_rotation_y(yaw) * Quat::from_rotation_x(roll)
}

fn unit_vector(random: &mut CosmeticRandom) -> Vec3 {
    let z = random.next_f64() * 2.0 - 1.0;
    let angle = random.next_f64() * TAU;
    let ring = (1.0 - z * z).sqrt();
    Vec3::new(
        (ring * angle.cos()) as f32,
        (ring * angle.sin()) as f32,
        z as f32,
    )
}

fn heading(random: &mut CosmeticRandom) -> [f64; 2] {
    let angle = random.next_f64() * TAU;
    [angle.cos(), angle.sin()]
}

/// The unit horizontal direction of (x, z), if it has one.
fn horizontal(x: f64, z: f64) -> Option<[f64; 2]> {
    let length = x.hypot(z);
    (length > 1e-6).then(|| [x / length, z / length])
}

/// `direction` turned by `angle` about the vertical.
fn turned([x, z]: [f64; 2], angle: f64) -> [f64; 2] {
    let (sin, cos) = angle.sin_cos();
    [x * cos - z * sin, x * sin + z * cos]
}

fn between(random: &mut CosmeticRandom, [minimum, span]: [f64; 2]) -> f64 {
    minimum + random.next_f64() * span
}

fn shade(color: [f32; 3], light: f64) -> [f32; 3] {
    color.map(|channel| channel * light as f32)
}

/// The vertex colors of sawn wood under the chip effect (`debris_chip.wgsl`): red
/// shades the face, green is how much of its bare wood shows instead of its tint.
/// A splinter's broad faces keep the wood's skin; its split sides and the broken
/// taper show the fibres; its two ends are bare end grain.
const SKIN: [f32; 3] = [1.0, 0.0, 0.0];
const SPLIT: [f32; 3] = [0.92, 0.65, 0.0];
const TAPER: [f32; 3] = [0.97, 0.4, 0.0];
const END: [f32; 3] = [1.0, 1.0, 0.0];

/// A splinter along local X, inside the unit cube: a full board section that
/// breaks off at a slant at one end and tapers to an off-centre point at the other.
/// Its vertex colors mark its broad faces (local ±Y) skin, its sides and taper split
/// and its ends end grain.
pub fn splinter_mesh() -> Mesh {
    // Rings around the grain, counter-clockwise seen from +X: (y-, z-), (y+, z-),
    // (y+, z+), (y-, z+).
    let ring = |x: [f64; 2], y: f64, z: [f64; 2]| {
        [
            [x[0], -y, z[0]],
            [x[0], y, z[0]],
            [x[1], y, z[1]],
            [x[1], -y, z[1]],
        ]
    };
    let rings = [
        ring([-0.5, -0.32], 0.5, [-0.5, 0.5]),
        ring([0.1, 0.22], 0.5, [-0.5, 0.5]),
        ring([0.5, 0.4], 0.28, [-0.36, 0.02]),
    ];
    let mut positions = Vec::new();
    let mut colors = Vec::new();
    let mut triangle = |a: [f64; 3], b: [f64; 3], c: [f64; 3], color: [f32; 3]| {
        positions.extend(a.into_iter().chain(b).chain(c));
        colors.extend([color; 3]);
    };
    for (section, pair) in rings.windows(2).enumerate() {
        let (back, front) = (pair[0], pair[1]);
        for i in 0..4 {
            let j = (i + 1) % 4;
            // Sides 1 and 3 run across the width (the broad faces), 0 and 2 across
            // the thickness.
            let color = match (section, i % 2) {
                (0, 1) => SKIN,
                (_, 1) => TAPER,
                _ => SPLIT,
            };
            triangle(back[i], back[j], front[j], color);
            triangle(back[i], front[j], front[i], color);
        }
    }
    let [back, _, tip] = rings;
    triangle(back[3], back[2], back[1], END);
    triangle(back[3], back[1], back[0], END);
    triangle(tip[0], tip[1], tip[2], END);
    triangle(tip[0], tip[2], tip[3], END);
    let mut mesh = Mesh::from_f64(&positions, &[], &[], None);
    mesh.colors = colors;
    mesh.compute_vertex_normals();
    mesh
}

/// A board's outline seen from above (x along the grain, z across): sawn square at
/// -x, broken off in a jagged step at +x. Every edge faces away from the origin, so
/// the faces fan from it.
const BOARD_OUTLINE: [[f64; 2]; 6] = [
    [-0.5, -0.5],
    [0.5, -0.5],
    [0.3, -0.2],
    [0.45, 0.05],
    [0.2, 0.5],
    [-0.5, 0.5],
];
/// A board's back and long edges, bare weathered wood darker than its ends.
const BOARD_BACK: [f32; 3] = [0.72, 1.0, 0.0];
const BOARD_EDGE: [f32; 3] = [0.86, 1.0, 0.0];
/// Which edges of [`BOARD_OUTLINE`] (from point `i` to `i + 1`) run along the grain;
/// the rest are its sawn and broken ends.
const BOARD_SIDES: [usize; 2] = [0, 4];

/// A length of board along local X inside the unit cube, its face up (+Y): square
/// at one end, broken jagged at the other. Vertex colors (`SKIN`) mark its face
/// painted or weathered, its back and long edges bare wood, its ends end grain.
pub fn board_mesh() -> Mesh {
    let mut positions = Vec::new();
    let mut colors = Vec::new();
    let mut triangle = |points: [[f64; 3]; 3], color: [f32; 3]| {
        positions.extend(points.into_iter().flatten());
        colors.extend([color; 3]);
    };
    let at = |[x, z]: [f64; 2], y: f64| [x, y, z];
    let n = BOARD_OUTLINE.len();
    for i in 0..n {
        let (a, b) = (BOARD_OUTLINE[i], BOARD_OUTLINE[(i + 1) % n]);
        let edge = if BOARD_SIDES.contains(&i) {
            BOARD_EDGE
        } else {
            END
        };
        triangle([[0.0, 0.5, 0.0], at(b, 0.5), at(a, 0.5)], SKIN);
        triangle([[0.0, -0.5, 0.0], at(a, -0.5), at(b, -0.5)], BOARD_BACK);
        triangle([at(a, -0.5), at(b, 0.5), at(b, -0.5)], edge);
        triangle([at(a, -0.5), at(a, 0.5), at(b, 0.5)], edge);
    }
    let mut mesh = Mesh::from_f64(&positions, &[], &[], None);
    mesh.colors = colors;
    mesh.compute_vertex_normals();
    mesh
}

/// An icosahedron's corners and faces, and how far in (as a share of its radius)
/// each corner of a lump is knocked, so it reads as a broken lump, not a gem.
const LUMP_CORNERS: [[f64; 3]; 12] = [
    [-1.0, 1.618, 0.0],
    [1.0, 1.618, 0.0],
    [-1.0, -1.618, 0.0],
    [1.0, -1.618, 0.0],
    [0.0, -1.0, 1.618],
    [0.0, 1.0, 1.618],
    [0.0, -1.0, -1.618],
    [0.0, 1.0, -1.618],
    [1.618, 0.0, -1.0],
    [1.618, 0.0, 1.0],
    [-1.618, 0.0, -1.0],
    [-1.618, 0.0, 1.0],
];
const LUMP_FACES: [[usize; 3]; 20] = [
    [0, 11, 5],
    [0, 5, 1],
    [0, 1, 7],
    [0, 7, 10],
    [0, 10, 11],
    [1, 5, 9],
    [5, 11, 4],
    [11, 10, 2],
    [10, 7, 6],
    [7, 1, 8],
    [3, 9, 4],
    [3, 4, 2],
    [3, 2, 6],
    [3, 6, 8],
    [3, 8, 9],
    [4, 9, 5],
    [2, 4, 11],
    [6, 2, 10],
    [8, 6, 7],
    [9, 8, 1],
];
const LUMP_DENTS: [f64; 12] = [
    0.0, 0.22, 0.1, 0.3, 0.05, 0.18, 0.28, 0.0, 0.12, 0.25, 0.08, 0.2,
];

/// A rough lump of plaster inside the unit cube.
pub fn lump_mesh() -> Mesh {
    let corners = std::array::from_fn::<_, 12, _>(|i| {
        let [x, y, z] = LUMP_CORNERS[i];
        let length = (x * x + y * y + z * z).sqrt();
        let reach = 0.5 * (1.0 - LUMP_DENTS[i]) / length;
        [x * reach, y * reach, z * reach]
    });
    let mut positions = Vec::with_capacity(LUMP_FACES.len() * 9);
    for face in LUMP_FACES {
        positions.extend(face.into_iter().flat_map(|i| corners[i]));
    }
    let mut mesh = Mesh::from_f64(&positions, &[], &[], None);
    mesh.compute_vertex_normals();
    mesh
}

/// A torn scrap of sheet along local X in the unit cube, bent along its length:
/// each cross-section's x, its height (local Y), and how far it reaches either side
/// (local Z), ragged where it tore.
const SCRAP_SECTIONS: [(f64, f64, [f64; 2]); 4] = [
    (-0.5, 0.5, [-0.42, 0.5]),
    (-0.12, -0.3, [-0.5, 0.38]),
    (0.18, -0.5, [-0.35, 0.5]),
    (0.5, 0.05, [-0.5, 0.3]),
];

/// A bent, torn scrap of roofing sheet, two-sided.
pub fn scrap_mesh() -> Mesh {
    let mut positions = Vec::new();
    for pair in SCRAP_SECTIONS.windows(2) {
        let [(x0, y0, [a0, b0]), (x1, y1, [a1, b1])] = [pair[0], pair[1]];
        let quad = [[x0, y0, a0], [x0, y0, b0], [x1, y1, b1], [x1, y1, a1]];
        for i in [0, 1, 2, 0, 2, 3] {
            positions.extend(quad[i]);
        }
    }
    let mut mesh = Mesh::from_f64(&positions, &[], &[], None);
    mesh.compute_vertex_normals();
    mesh
}

/// Turns of a straw fibre's curl, its radius and the ribbon's half width, per
/// unit of fibre length (fibres scale uniformly).
const STRAW_TURNS: f64 = 1.3;
const STRAW_CURL: f64 = 0.08;
const STRAW_HALF_WIDTH: f64 = 0.05;
const STRAW_SEGMENTS: usize = 10;

/// An excelsior fibre: a thin ribbon one unit long along X, curling around it.
pub fn straw_mesh() -> Mesh {
    let mut positions = Vec::new();
    let mut indices = Vec::new();
    for i in 0..=STRAW_SEGMENTS {
        let t = i as f64 / STRAW_SEGMENTS as f64;
        let angle = TAU * STRAW_TURNS * t;
        let (sin, cos) = angle.sin_cos();
        // The ribbon spans the curl's radius, so it twists like a shaving.
        for side in [-1.0, 1.0] {
            let reach = STRAW_CURL + side * STRAW_HALF_WIDTH;
            positions.extend([t - 0.5, sin * reach, cos * reach]);
        }
        if i > 0 {
            let first = (i as u32 - 1) * 2;
            indices.extend([first, first + 1, first + 3, first, first + 3, first + 2]);
        }
    }
    let mut mesh = Mesh::from_f64(&positions, &[], &[], Some(indices));
    mesh.compute_vertex_normals();
    mesh
}

/// Shells chipping and bursting cargo crates. Each pool's records follow its pieces in
/// their order, and a piece's record is written only while it moves: resting pieces
/// keep theirs, moved up as older pieces go, while others fly and land.
#[derive(Clone, Debug)]
pub struct WoodChips {
    /// Splinters, boards, lumps and scraps, each its own pool.
    wood: VecDeque<Piece>,
    boards: VecDeque<Piece>,
    lumps: VecDeque<Piece>,
    scraps: VecDeque<Piece>,
    straw: VecDeque<Piece>,
    pub wood_records: PoolBuffer,
    pub board_records: PoolBuffer,
    pub lump_records: PoolBuffer,
    pub scrap_records: PoolBuffer,
    pub straw_records: PoolBuffer,
}

/// The splinter, board, lump, scrap and straw pools.
const POOLS: usize = 5;

impl Default for WoodChips {
    fn default() -> Self {
        Self {
            wood: VecDeque::with_capacity(MAX_WOOD_CHIPS),
            boards: VecDeque::with_capacity(MAX_BOARDS),
            lumps: VecDeque::with_capacity(MAX_LUMPS),
            scraps: VecDeque::with_capacity(MAX_SCRAPS),
            straw: VecDeque::with_capacity(MAX_STRAW),
            wood_records: PoolBuffer::new(MAX_WOOD_CHIPS),
            board_records: PoolBuffer::new(MAX_BOARDS),
            lump_records: PoolBuffer::new(MAX_LUMPS),
            scrap_records: PoolBuffer::new(MAX_SCRAPS),
            straw_records: PoolBuffer::new(MAX_STRAW),
        }
    }
}

impl WoodChips {
    pub fn reset(&mut self) {
        for pieces in [
            &mut self.wood,
            &mut self.boards,
            &mut self.lumps,
            &mut self.scraps,
            &mut self.straw,
        ] {
            pieces.clear();
        }
        for records in [
            &mut self.wood_records,
            &mut self.board_records,
            &mut self.lump_records,
            &mut self.scrap_records,
            &mut self.straw_records,
        ] {
            records.clear();
        }
    }

    /// Live wood pieces (of every shape) and straw fibres.
    pub fn len(&self) -> usize {
        self.wood.len()
            + self.boards.len()
            + self.lumps.len()
            + self.scraps.len()
            + self.straw.len()
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Every piece but the straw, splinters first.
    pub fn wood(&self) -> impl Iterator<Item = &Piece> {
        self.wood
            .iter()
            .chain(&self.boards)
            .chain(&self.lumps)
            .chain(&self.scraps)
    }

    /// Drop every piece over the box `half_w` × `half_d` about `(x, z)`, flying or
    /// lying: a rebuilt cottage's footprint and yard.
    pub fn clear_round(&mut self, x: f64, z: f64, half_w: f64, half_d: f64) {
        let outside = |piece: &Piece| {
            (piece.position.x - x).abs() > half_w || (piece.position.z - z).abs() > half_d
        };
        for (pieces, records) in self.pools() {
            let mut index = 0;
            pieces.retain(|piece| {
                let keep = outside(piece);
                if !keep {
                    records.forget(index);
                }
                index += 1;
                keep
            });
            records.compact();
        }
    }

    /// Put a new piece in its shape's pool, dropping that pool's oldest when full.
    fn add(&mut self, piece: Piece) {
        let (pieces, records, capacity) = match piece.shape {
            Shape::Splinter => (&mut self.wood, &mut self.wood_records, MAX_WOOD_CHIPS),
            Shape::Board => (&mut self.boards, &mut self.board_records, MAX_BOARDS),
            Shape::Lump => (&mut self.lumps, &mut self.lump_records, MAX_LUMPS),
            Shape::Scrap => (&mut self.scraps, &mut self.scrap_records, MAX_SCRAPS),
        };
        push(pieces, records, capacity, piece);
    }

    pub fn straw(&self) -> impl Iterator<Item = &Piece> {
        self.straw.iter()
    }

    /// Splinter a crate's or a fallen timber's struck face, burst a destroyed crate, or shatter a loose
    /// crate board a shell flew through or a watchtower part that broke; other events
    /// throw nothing.
    /// `breached` is the cottage wall the event's part broke out of, if it stood in one.
    pub fn event(
        &mut self,
        event: &SimEvent,
        breached: Option<Strike>,
        random: &mut CosmeticRandom,
    ) {
        match (event.kind, event.cover_kind) {
            (SimEventType::Impact, Some(CoverKind::Cargo | CoverKind::Timber)) => {
                self.splinter_face(event, random)
            }
            (SimEventType::Destroy, Some(CoverKind::Cargo)) => self.burst(event, random),
            (SimEventType::Impact, Some(CoverKind::House)) => self.rubble_hit(event, random),
            (SimEventType::Shatter, Some(CoverKind::House)) => {
                self.house_shatter(event, breached, random)
            }
            (
                SimEventType::Shatter,
                Some(CoverKind::Cargo | CoverKind::Tower | CoverKind::Timber),
            ) => self.shatter(event, random),
            _ => {}
        }
    }

    /// A shell's hit on a cottage at `point`, out of the face with `normal`: lengths
    /// and shards of its painted siding (`paint`), a trim board (`trim`), splinters
    /// of fresh framing and pale plaster from inside the wall, thrown out of the
    /// face and dropping at its foot.
    pub fn siding_hit(
        &mut self,
        point: Vec3,
        normal: Vec3,
        [paint, trim]: [u32; 2],
        random: &mut CosmeticRandom,
    ) {
        let out = horizontal(f64::from(normal.x), f64::from(normal.z)).unwrap_or([1.0, 0.0]);
        let along = turned(out, FRAC_PI_2);
        let count = SIDING_PIECES[0] + (random.next_f64() * SIDING_PIECES[1] as f64) as usize;
        for i in 0..count {
            let roll = random.next_f64();
            let (cut, color) = if i < SIDING_BOARDS {
                (face_cut(paint), hex_to_linear(paint))
            } else if i == SIDING_BOARDS {
                (TRIM_BOARD, hex_to_linear(trim))
            } else if i <= SIDING_BOARDS + SIDING_STUDS {
                (STUD, fresh_wood(random))
            } else if roll < 0.3 {
                (
                    if is_brick(paint) { BRICK_BAT } else { SHARD },
                    hex_to_linear(paint),
                )
            } else if roll < 0.5 {
                (
                    pick_cut(random, SIDING_MIX),
                    wood_color(random, SIDING_MIX, paint),
                )
            } else {
                let [pale, dark] = PLASTER.map(hex_to_linear);
                let k = random.next_f64() as f32;
                (
                    PLASTER_LUMP,
                    [0, 1, 2].map(|c| pale[c] + (dark[c] - pale[c]) * k),
                )
            };
            let color = shade(color, SIDING_SHADE.0 + random.next_f64() * SIDING_SHADE.1);
            let direction = turned(out, (random.next_f64() - 0.5) * SIDING_CONE);
            let elevation = 0.1 + random.next_f64() * 0.8;
            // Most drop at the wall's foot, plaster most of all; a few boards fly
            // out across the yard.
            let drop = if cut.shape == Shape::Lump {
                PLASTER_DROP
            } else {
                1.0
            };
            let speed =
                between(random, SIDING_SPEED) * (0.4 + 0.6 * random.next_f64().powi(2)) * drop;
            let offset = (random.next_f64() - 0.5) * 0.6;
            let position = DVec3::new(
                f64::from(point.x) + out[0] * 0.1 + along[0] * offset,
                f64::from(point.y) + (random.next_f64() - 0.5) * 0.5,
                f64::from(point.z) + out[1] * 0.1 + along[1] * offset,
            );
            let velocity = DVec3::new(
                direction[0] * speed * elevation.cos(),
                speed * elevation.sin(),
                direction[1] * speed * elevation.cos(),
            );
            let piece = wood_piece(random, cut, position, velocity, color, bare(cut));
            self.add(piece);
        }
    }

    /// A shell bursting in a fallen cottage's pile: lengths of its painted boards
    /// (`event.color`), splinters, plaster and scraps of roofing thrown up and out
    /// all round the burst, most dropping back within a couple of metres, while
    /// the simulation throws the pile's own pieces near it.
    fn rubble_hit(&mut self, event: &SimEvent, random: &mut CosmeticRandom) {
        let paint = event.color.unwrap_or(CRATE_WOOD);
        let height = event.height.unwrap_or(HIT_HEIGHT);
        let count = RUBBLE_PIECES[0] + (random.next_f64() * RUBBLE_PIECES[1] as f64) as usize;
        for i in 0..count {
            let roll = random.next_f64();
            let (cut, color) = if i < RUBBLE_BOARDS {
                (face_cut(paint), hex_to_linear(paint))
            } else if roll < 0.3 && !is_brick(paint) {
                (
                    pick_cut(random, BURST_MIX),
                    wood_color(random, BURST_MIX, paint),
                )
            } else if roll < 0.45 {
                (STUD, fresh_wood(random))
            } else if roll < 0.7 {
                (SHEET_SCRAP, hex_to_linear(ROOFING_FELT))
            } else {
                let [pale, dark] = HOUSE_PLASTER.map(hex_to_linear);
                let k = random.next_f64() as f32;
                (
                    PLASTER_LUMP,
                    [0, 1, 2].map(|c| pale[c] + (dark[c] - pale[c]) * k),
                )
            };
            let color = dusted(shade(color, 0.66 + random.next_f64() * 0.22));
            let out = heading(random);
            // Burst up out of the pile round the hit, so they are already in the
            // air in the frames after it.
            let reach = random.next_f64() * 0.6;
            let position = DVec3::new(
                event.x + out[0] * reach,
                (height + random.next_f64() * 0.7).max(0.15),
                event.z + out[1] * reach,
            );
            // Up more than out, so most land within a couple of metres.
            let speed = between(random, RUBBLE_SPEED);
            let velocity = DVec3::new(out[0] * speed, between(random, RUBBLE_LIFT), out[1] * speed);
            let bare = dusted(bare(cut));
            let piece = wood_piece(random, cut, position, velocity, color, bare);
            self.add(piece);
        }
    }

    /// A cottage's part broken out where it stood: a few pieces sized to what broke
    /// (lengths of its painted boards, a chunk of wall still nailed together, a
    /// broken stud, a lump of plaster), thrown on the way the shell went and mostly
    /// falling within a few metres of it; the boards of a part broken out of an outer
    /// wall drop into the yard before it instead.
    fn house_shatter(
        &mut self,
        event: &SimEvent,
        breached: Option<Strike>,
        random: &mut CosmeticRandom,
    ) {
        let size = event.size.unwrap_or(1.0);
        let height = event.height.unwrap_or(HIT_HEIGHT);
        let along = event
            .from
            .and_then(|from| horizontal(event.x - from.x, event.z - from.z));
        let paint = match breached {
            Some(wall) if wall.color == BRICK => BRICK,
            _ => event.color.unwrap_or(CRATE_WOOD),
        };
        let count =
            ((size * PART_PIECES_PER_METRE).round() as usize).clamp(PART_PIECES[0], PART_PIECES[1]);
        for i in 0..count {
            let mut offset = heading(random).map(|v| v * size * 0.4 * random.next_f64());
            let mut speed = between(random, PART_SPEED);
            let mut spread = turned(
                along.unwrap_or_else(|| heading(random)),
                (random.next_f64() - 0.5) * 2.0,
            );
            if let Some(wall) = breached.filter(|_| i % 2 == 0) {
                let out = [f64::from(wall.normal.x), f64::from(wall.normal.z)];
                // From just outside the face, where the part stood along it.
                let face = (f64::from(wall.point.x) - event.x) * out[0]
                    + (f64::from(wall.point.z) - event.z) * out[1]
                    + 0.1
                    - (offset[0] * out[0] + offset[1] * out[1]);
                offset = [offset[0] + out[0] * face, offset[1] + out[1] * face];
                speed = between(random, BREACH_SPEED);
                spread = turned(out, (random.next_f64() - 0.5) * BREACH_CONE);
            }
            let position = DVec3::new(
                event.x + offset[0],
                (height + (random.next_f64() - 0.5) * size * 0.4).max(0.1),
                event.z + offset[1],
            );
            let velocity = DVec3::new(
                spread[0] * speed,
                between(random, PART_LIFT),
                spread[1] * speed,
            );
            let painted = |random: &mut CosmeticRandom| {
                shade(
                    hex_to_linear(paint),
                    between(random, [SIDING_SHADE.0, SIDING_SHADE.1]),
                )
            };
            let (cut, color) = match i % 4 {
                0..=2 if is_brick(paint) => (BRICK_BAT, painted(random)),
                1 if i == 1 => (WALL_CHUNK, painted(random)),
                0 | 2 => (SIDING_BOARD, painted(random)),
                1 => (STUD, wood_color(random, SIDING_MIX, FRESH_WOOD[1])),
                _ => (
                    PLASTER_LUMP,
                    shade(hex_to_linear(PLASTER[(i / 4) % PLASTER.len()]), 1.0),
                ),
            };
            let piece = wood_piece(random, cut, position, velocity, color, bare(cut));
            self.add(piece);
        }
    }

    /// A loose board a shell flew through bursts into splinters and chips across its
    /// length, most carried on with the shell, a few dropping where it stood.
    fn shatter(&mut self, event: &SimEvent, random: &mut CosmeticRandom) {
        let size = event.size.unwrap_or(1.5);
        let height = event.height.unwrap_or(HIT_HEIGHT);
        let along = event
            .from
            .and_then(|from| horizontal(event.x - from.x, event.z - from.z));
        let boards = event.color.unwrap_or(CRATE_WOOD);
        let timber = event.cover_kind == Some(CoverKind::Timber);
        let dislodged = timber && size <= DISLODGED_SIZE;
        let splits = match timber {
            true if dislodged => DISLODGED_SPLITS,
            true if size > TIMBER_LENGTH => TIMBER_SPLITS,
            _ => 0,
        };
        let mix = if dislodged { FACE_MIX } else { BURST_MIX };
        let count = ((size * SHATTER_PIECES_PER_METRE).round() as usize)
            .clamp(SHATTER_PIECES[0], SHATTER_PIECES[1]);
        for i in 0..count {
            let reach = size * 0.45;
            let mut offset = heading(random).map(|v| v * reach * random.next_f64());
            if let Some([x, z]) = along.filter(|_| dislodged) {
                offset = [
                    offset[0] - x * DISLODGED_FACE,
                    offset[1] - z * DISLODGED_FACE,
                ];
            }
            let position = DVec3::new(
                event.x + offset[0],
                (height + (random.next_f64() - 0.5) * size * 0.4).max(0.1),
                event.z + offset[1],
            );
            let (speed, spread) = match along.filter(|_| dislodged || i % 5 < SHATTER_BACK) {
                Some([x, z]) => (
                    between(random, SHATTER_BACK_SPEED),
                    turned([-x, -z], (random.next_f64() - 0.5) * SHATTER_BACK_CONE),
                ),
                None => (
                    1.5 + random.next_f64() * 4.5,
                    turned(
                        along.unwrap_or_else(|| heading(random)),
                        (random.next_f64() - 0.5) * 1.6,
                    ),
                ),
            };
            let velocity = DVec3::new(
                spread[0] * speed,
                0.8 + random.next_f64() * 3.2,
                spread[1] * speed,
            );
            let cut = match i {
                _ if i < splits => TIMBER_SPLIT,
                0 => OFFCUT,
                1 => BOARD,
                _ => pick_cut(random, mix),
            };
            let color = wood_color(random, mix, boards);
            let piece = wood_piece(
                random,
                cut,
                position,
                velocity,
                color,
                end_grain(hex_to_linear(boards)),
            );
            self.add(piece);
        }
    }

    /// A shell hit: pieces burst out of the face back toward the gun, `from`.
    fn splinter_face(&mut self, event: &SimEvent, random: &mut CosmeticRandom) {
        let height = event.height.unwrap_or(HIT_HEIGHT);
        // Without the shell's direction any side may be the face.
        let out = event
            .from
            .and_then(|from| horizontal(from.x - event.x, from.z - event.z))
            .unwrap_or_else(|| heading(random));
        let along = turned(out, FRAC_PI_2);
        let boards = event.color.unwrap_or(CRATE_WOOD);
        let count = HIT_PIECES[0] + (random.next_f64() * HIT_PIECES[1] as f64) as usize;
        for i in 0..count {
            let cut = if i < HIT_LONG_SLIVERS {
                LONG_SLIVER
            } else if i == HIT_LONG_SLIVERS {
                OFFCUT
            } else {
                pick_cut(random, HIT_MIX)
            };
            let turn = if random.next_f64() < HIT_FACE_SPRAY {
                let side = if random.next_f64() < 0.5 { -1.0 } else { 1.0 };
                side * (1.05 + random.next_f64() * 0.4)
            } else {
                (random.next_f64() - 0.5) * HIT_CONE
            };
            let direction = turned(out, turn);
            let elevation = 0.15 + random.next_f64() * 0.75;
            // Most drop at the crate's foot; a few fly a few metres.
            let speed = 1.0 + random.next_f64().powi(2) * 4.0;
            let offset = (random.next_f64() - 0.5) * 0.3;
            let position = DVec3::new(
                event.x + out[0] * 0.06 + along[0] * offset,
                height + (random.next_f64() - 0.5) * 0.18,
                event.z + out[1] * 0.06 + along[1] * offset,
            );
            let velocity = DVec3::new(
                direction[0] * speed * elevation.cos(),
                speed * elevation.sin(),
                direction[1] * speed * elevation.cos(),
            );
            let color = wood_color(random, HIT_MIX, boards);
            let piece = wood_piece(
                random,
                cut,
                position,
                velocity,
                color,
                end_grain(hex_to_linear(boards)),
            );
            self.add(piece);
        }
    }

    /// A destroyed crate: its boards splinter throughout and fly on along the
    /// killing shot (when known), some spalling back out of the struck face, and
    /// its packing spills out in tufts.
    fn burst(&mut self, event: &SimEvent, random: &mut CosmeticRandom) {
        let height = event.height.unwrap_or(CRATE_HEIGHT);
        let shot = event
            .from
            .and_then(|from| horizontal(event.x - from.x, event.z - from.z));
        let boards = event.color.unwrap_or(CRATE_WOOD);
        let count = BURST_PIECES[0] + (random.next_f64() * BURST_PIECES[1] as f64) as usize;
        for i in 0..count {
            let dx = (random.next_f64() * 2.0 - 1.0) * BURST_HALF_WIDTH;
            let dz = (random.next_f64() * 2.0 - 1.0) * BURST_HALF_WIDTH;
            let y = 0.3 + random.next_f64() * (height - 0.3);
            let outward = horizontal(dx, dz).unwrap_or_else(|| heading(random));
            let roll = random.next_f64();
            let slump = roll < SLUMP;
            let [vx, vz] = if slump {
                let speed = 0.4 + random.next_f64() * 1.8;
                outward.map(|v| v * speed)
            } else {
                match shot {
                    Some(along) if roll < SLUMP + SPALL => {
                        let back = [-along[0], -along[1]];
                        let away = turned(back, (random.next_f64() - 0.5) * 1.4);
                        let speed = 2.5 + random.next_f64() * 3.0;
                        away.map(|v| v * speed)
                    }
                    Some(along) => {
                        let push = 2.5 + random.next_f64() * 3.5;
                        let spread = 0.8 + random.next_f64() * 1.4;
                        [0, 1].map(|i| along[i] * push + outward[i] * spread)
                    }
                    None => {
                        let speed = 3.0 + random.next_f64() * 4.0;
                        outward.map(|v| v * speed)
                    }
                }
            };
            let vy = if slump {
                0.5 + random.next_f64() * 2.0
            } else if random.next_f64() < HIGH_ARC {
                6.0 + random.next_f64() * 3.5
            } else {
                1.5 + random.next_f64() * 4.0
            };
            let position = DVec3::new(event.x + dx, y, event.z + dz);
            let (cut, color) = if i < BURST_BOARDS {
                // Weathered outside, a board's faces show the crate's color: long
                // splinters of it and sawn-off lengths.
                let light = 0.85 + random.next_f64() * 0.25;
                let cut = if i % 2 == 0 { BOARD } else { OFFCUT };
                (cut, shade(hex_to_linear(boards), light))
            } else {
                (
                    pick_cut(random, BURST_MIX),
                    wood_color(random, BURST_MIX, boards),
                )
            };
            let piece = wood_piece(
                random,
                cut,
                position,
                DVec3::new(vx, vy, vz),
                color,
                end_grain(hex_to_linear(boards)),
            );
            self.add(piece);
        }
        for _ in 0..STRAW_TUFTS {
            let dx = (random.next_f64() * 2.0 - 1.0) * BURST_HALF_WIDTH * 0.8;
            let dz = (random.next_f64() * 2.0 - 1.0) * BURST_HALF_WIDTH * 0.8;
            let y = 0.6 + random.next_f64() * (height * 0.8 - 0.6).max(0.0);
            let outward = horizontal(dx, dz).unwrap_or_else(|| heading(random));
            let [vx, vz] = match shot {
                Some(along) => {
                    let push = 3.0 + random.next_f64() * 3.0;
                    let spread = 1.2 + random.next_f64() * 1.8;
                    [0, 1].map(|i| along[i] * push + outward[i] * spread)
                }
                None => {
                    let speed = 3.5 + random.next_f64() * 3.0;
                    outward.map(|v| v * speed)
                }
            };
            let vy = 3.0 + random.next_f64() * 3.5;
            let fibres = STRAW_FIBRES[0] + (random.next_f64() * STRAW_FIBRES[1] as f64) as usize;
            for _ in 0..fibres {
                let mut jitter = || (random.next_f64() - 0.5) * 2.0;
                let position = DVec3::new(
                    event.x + dx + jitter() * 0.2,
                    y + jitter() * 0.15,
                    event.z + dz + jitter() * 0.2,
                );
                let velocity = DVec3::new(vx + jitter(), vy + jitter() * 0.8, vz + jitter());
                let piece = straw_piece(random, position, velocity);
                push(&mut self.straw, &mut self.straw_records, MAX_STRAW, piece);
            }
        }
    }

    /// Each pool's pieces beside its records.
    fn pools(&mut self) -> [(&mut VecDeque<Piece>, &mut PoolBuffer); POOLS] {
        [
            (&mut self.wood, &mut self.wood_records),
            (&mut self.boards, &mut self.board_records),
            (&mut self.lumps, &mut self.lump_records),
            (&mut self.scraps, &mut self.scrap_records),
            (&mut self.straw, &mut self.straw_records),
        ]
    }

    /// Advance every piece and bring each pool's records up to date: those of pieces
    /// that went are dropped, and only the pieces that came or moved are written (most
    /// of a pool lies still after the first seconds).
    pub fn update(&mut self, dt: f64, random: &mut CosmeticRandom) {
        let step = dt.min(MAX_STEP);
        for (pieces, records) in self.pools() {
            let mut index = 0;
            pieces.retain_mut(|piece| {
                index += 1;
                let (live, moving) = advance(piece, dt, step, random);
                if !live {
                    records.forget(index - 1);
                }
                piece.drawn &= !moving;
                live
            });
            write(records, pieces);
        }
    }
}

/// Add `piece` to a pool, dropping its oldest piece when full.
fn push(pieces: &mut VecDeque<Piece>, records: &mut PoolBuffer, capacity: usize, piece: Piece) {
    if pieces.len() >= capacity && pieces.pop_front().is_some() {
        records.remove_first();
    }
    pieces.push_back(piece);
}

/// Drop the records of a pool's pieces that went, then write those of the pieces
/// whose records no longer show them.
fn write(records: &mut PoolBuffer, pieces: &mut VecDeque<Piece>) {
    records.compact();
    for (index, piece) in pieces.iter_mut().enumerate() {
        if !piece.drawn {
            records.write(index, piece_record(piece));
            piece.drawn = true;
        }
    }
}

fn piece_record(piece: &Piece) -> InstanceRecord {
    let [r, g, b] = piece.color;
    let [br, bg, bb] = piece.bare;
    // The chip effect's sawn wood (`debris_chip.wgsl`); straw draws plain.
    record(piece.world(), [r, g, b, 1.0], [br, bg, bb, 1.0])
}

fn pick_cut(random: &mut CosmeticRandom, mix: Mix) -> Cut {
    let roll = random.next_f64();
    if roll < mix.slivers {
        SLIVER
    } else if roll < mix.shards {
        SHARD
    } else {
        CHIP
    }
}

fn wood_color(random: &mut CosmeticRandom, mix: Mix, boards: u32) -> [f32; 3] {
    let roll = random.next_f64();
    let light = 0.85 + random.next_f64() * 0.25;
    let base = if roll < mix.fresh {
        let [pale, warm] = FRESH_WOOD.map(hex_to_linear);
        let k = random.next_f64() as f32;
        [0, 1, 2].map(|i| pale[i] + (warm[i] - pale[i]) * k)
    } else if roll < mix.boards {
        hex_to_linear(boards)
    } else {
        shade(hex_to_linear(boards), HEART_SHADE)
    };
    shade(base, light)
}

/// Freshly split framing timber, between pale and warm.
fn fresh_wood(random: &mut CosmeticRandom) -> [f32; 3] {
    let [pale, warm] = FRESH_WOOD.map(hex_to_linear);
    let k = random.next_f64() as f32;
    [0, 1, 2].map(|i| pale[i] + (warm[i] - pale[i]) * k)
}

/// The pale end grain of wood this color.
fn end_grain(wood: [f32; 3]) -> [f32; 3] {
    let pale = hex_to_linear(END_GRAIN);
    [0, 1, 2].map(|c| wood[c] + (pale[c] - wood[c]) * END_GRAIN_SHARE)
}

/// The bare wood under a cottage's paint: its framing's end grain.
fn under_paint() -> [f32; 3] {
    end_grain(hex_to_linear(FRESH_WOOD[1]))
}

/// Whether a cottage part's paint is a chimney's or a brick wall's brick.
fn is_brick(paint: u32) -> bool {
    paint == CHIMNEY_BRICK || paint == BRICK
}

/// What a wall in `paint` sheds from its face: lengths of siding, or broken bricks.
fn face_cut(paint: u32) -> Cut {
    if is_brick(paint) {
        BRICK_BAT
    } else {
        SIDING_BOARD
    }
}

/// What a cottage's piece shows where it broke: a brick's core, or bare wood.
fn bare(cut: Cut) -> [f32; 3] {
    if cut == BRICK_BAT {
        hex_to_linear(BRICK_CORE)
    } else {
        under_paint()
    }
}

/// `color` dulled by a fallen cottage's dust.
fn dusted(color: [f32; 3]) -> [f32; 3] {
    let dust = hex_to_linear(RUBBLE_DUST);
    [0, 1, 2].map(|c| color[c] + (dust[c] - color[c]) * RUBBLE_DUST_BLEND)
}

/// A piece of `cut` with faces `color` and bare wood `bare` (linear RGB).
fn wood_piece(
    random: &mut CosmeticRandom,
    cut: Cut,
    position: DVec3,
    velocity: DVec3,
    color: [f32; 3],
    bare: [f32; 3],
) -> Piece {
    let length = between(random, cut.length) as f32;
    let width = between(random, cut.width) as f32;
    let thickness = between(random, cut.thickness) as f32;
    let scale = match cut.shape {
        Shape::Scrap => Vec3::new(length, width * SCRAP_BEND, width),
        _ => Vec3::new(length, thickness, width),
    };
    Piece {
        position,
        velocity,
        rotation: Quat::from_axis_angle(unit_vector(random), (random.next_f64() * TAU) as f32),
        spin_axis: unit_vector(random),
        // Longer pieces tumble slower.
        spin: ((8.0 + random.next_f64() * 17.0) / (1.0 + 3.0 * f64::from(length))) as f32,
        scale,
        half: scale * 0.5,
        drag: 0.0,
        flutter: [0.0; 3],
        flutter_direction: [1.0, 0.0],
        age: 0.0,
        rest: between(random, WOOD_REST),
        lean: ((random.next_f64() - 0.5) * 2.0 * MAX_LEAN) as f32,
        stage: Stage::Flying { bounces: 0 },
        color,
        bare,
        shape: cut.shape,
        drawn: false,
    }
}

fn straw_piece(random: &mut CosmeticRandom, position: DVec3, velocity: DVec3) -> Piece {
    let length = (0.2 + random.next_f64() * 0.2) as f32;
    let [pale, gold] = STRAW_COLORS.map(hex_to_linear);
    let k = random.next_f64() as f32;
    let color = shade(
        [0, 1, 2].map(|i| gold[i] + (pale[i] - gold[i]) * k),
        0.85 + random.next_f64() * 0.25,
    );
    let reach = (STRAW_CURL + STRAW_HALF_WIDTH) as f32;
    Piece {
        position,
        velocity,
        rotation: Quat::from_axis_angle(unit_vector(random), (random.next_f64() * TAU) as f32),
        spin_axis: unit_vector(random),
        spin: (3.0 + random.next_f64() * 5.0) as f32,
        scale: Vec3::splat(length),
        half: Vec3::new(0.5, reach, reach) * length,
        drag: 3.5 + random.next_f64() * 1.5,
        flutter: [
            0.4 + random.next_f64() * 0.5,
            5.0 + random.next_f64() * 5.0,
            random.next_f64() * TAU,
        ],
        flutter_direction: heading(random),
        age: 0.0,
        rest: between(random, STRAW_REST),
        lean: 0.0,
        stage: Stage::Flying { bounces: 0 },
        color,
        bare: color,
        shape: Shape::Splinter,
        drawn: false,
    }
}

/// Advance one piece by `dt` (its physics by `step`); returns whether it remains
/// and whether its pose changed.
fn advance(piece: &mut Piece, dt: f64, step: f64, random: &mut CosmeticRandom) -> (bool, bool) {
    piece.age += dt;
    match piece.stage {
        Stage::Flying { bounces } => {
            fly(piece, step);
            let floor = CLEARANCE + extent(piece.rotation, piece.half);
            if piece.position.y < floor && piece.velocity.y < 0.0 {
                piece.position.y = floor;
                let rebound = -piece.velocity.y * RESTITUTION;
                piece.velocity.x *= GROUND_FRICTION;
                piece.velocity.z *= GROUND_FRICTION;
                // A knock on the ground changes how it tumbles.
                piece.spin *= GROUND_FRICTION as f32;
                piece.spin_axis = (piece.spin_axis + unit_vector(random)).normalize_or(Vec3::Y);
                let bounces = bounces + 1;
                if piece.drag > 0.0 || rebound < SETTLE_SPEED || bounces >= MAX_BOUNCES {
                    piece.velocity.y = 0.0;
                    piece.stage = Stage::Settling {
                        from: piece.rotation,
                        to: lying(piece.rotation, piece.lean),
                        progress: 0.0,
                    };
                } else {
                    piece.velocity.y = rebound;
                    piece.stage = Stage::Flying { bounces };
                }
            }
            (true, true)
        }
        Stage::Settling { from, to, progress } => {
            slide(piece, step);
            let progress = (progress + dt as f32 / SETTLE_SECONDS).min(1.0);
            // Ease over onto its face.
            let eased = progress * progress * (3.0 - 2.0 * progress);
            piece.rotation = from.slerp(to, eased);
            piece.position.y = CLEARANCE + extent(piece.rotation, piece.half);
            piece.stage = if progress >= 1.0 {
                Stage::Lying { left: piece.rest }
            } else {
                Stage::Settling { from, to, progress }
            };
            (true, true)
        }
        Stage::Lying { left } => {
            let sliding = slide(piece, step);
            let left = left - dt;
            piece.stage = Stage::Lying { left };
            (left > -SHRINK, sliding || left < 0.0)
        }
    }
}

/// Fall under gravity (and air drag), flutter and tumble.
fn fly(piece: &mut Piece, step: f64) {
    let velocity = &mut piece.velocity;
    if piece.drag > 0.0 {
        // Exact linear-drag step toward the terminal fall speed.
        let keep = (-piece.drag * step).exp();
        let terminal = -GRAVITY / piece.drag;
        velocity.x *= keep;
        velocity.z *= keep;
        velocity.y = terminal + (velocity.y - terminal) * keep;
    } else {
        velocity.y -= GRAVITY * step;
    }
    let [speed, rate, phase] = piece.flutter;
    let sway = speed * (piece.age * rate + phase).cos();
    let [fx, fz] = piece.flutter_direction;
    piece.position += DVec3::new(velocity.x + fx * sway, velocity.y, velocity.z + fz * sway) * step;
    let turn = Quat::from_axis_angle(piece.spin_axis, piece.spin * step as f32);
    piece.rotation = (turn * piece.rotation).normalize();
}

/// Slide along the ground to a stop; returns whether it moved.
fn slide(piece: &mut Piece, step: f64) -> bool {
    let velocity = &mut piece.velocity;
    if velocity.x.hypot(velocity.z) < STOPPED {
        velocity.x = 0.0;
        velocity.z = 0.0;
        return false;
    }
    piece.position.x += velocity.x * step;
    piece.position.z += velocity.z * step;
    let keep = (-SLIDE_DRAG * step).exp();
    velocity.x *= keep;
    velocity.z *= keep;
    true
}

#[cfg(test)]
mod tests {
    use super::super::walls::WallMaterial;
    use super::*;
    use sloppy_core::sim::Point3;

    const DT: f64 = 1.0 / 60.0;

    fn crate_event(kind: SimEventType, from: Option<Point3>) -> SimEvent {
        SimEvent {
            cover_kind: Some(CoverKind::Cargo),
            color: Some(0xb47a49),
            height: Some(if kind == SimEventType::Destroy {
                2.4
            } else {
                1.1
            }),
            from,
            ..SimEvent::at(kind, 2.0, -1.0)
        }
    }

    fn run(chips: &mut WoodChips, random: &mut CosmeticRandom, seconds: f64) {
        for _ in 0..(seconds / DT).round() as usize {
            chips.update(DT, random);
        }
    }

    #[test]
    fn a_timber_hit_throws_its_own_wood_with_pale_ends() {
        let mut random = CosmeticRandom::seeded(7);
        let mut chips = WoodChips::default();
        // A shell into a fallen timber post, painted darker than a crate.
        let post = 0x6e4a30;
        chips.event(
            &SimEvent {
                cover_kind: Some(CoverKind::Timber),
                color: Some(post),
                height: Some(0.6),
                from: Some(Point3::new(2.0, 1.0, 9.0)),
                ..SimEvent::at(SimEventType::Impact, 2.0, -1.0)
            },
            None,
            &mut random,
        );
        assert!(chips.wood().count() >= HIT_PIECES[0]);
        assert!(
            chips.boards.len() == 1,
            "a sawn-off length among the splinters"
        );
        let wood = hex_to_linear(post);
        let luma = |c: [f32; 3]| 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
        for piece in chips.wood() {
            assert!(luma(piece.bare) > luma(wood), "pale end grain");
            // Its hue is the post's: redder than green, greener than blue.
            assert!(piece.bare[0] > piece.bare[1] && piece.bare[1] > piece.bare[2]);
        }
        chips.update(DT, &mut random);
        for records in [&chips.wood_records, &chips.board_records] {
            assert!(
                records.records().iter().all(|r| r.data[3] == 1.0),
                "sawn wood"
            );
        }
        // Both meshes mark their skin, bare sides and end grain.
        for mesh in [splinter_mesh(), board_mesh()] {
            assert_eq!(mesh.colors.len(), mesh.positions.len());
            assert!(mesh.colors.contains(&SKIN) && mesh.colors.contains(&END));
        }
    }

    #[test]
    fn meshes_face_outward_and_fit_their_extents() {
        let mesh = splinter_mesh();
        let centroid = mesh
            .positions
            .iter()
            .fold(Vec3::ZERO, |sum, p| sum + Vec3::from(*p))
            / mesh.positions.len() as f32;
        for triangle in mesh.positions.chunks(3) {
            let [a, b, c] = [0, 1, 2].map(|i| Vec3::from(triangle[i]));
            let normal = (b - a).cross(c - a);
            assert!(normal.length() > 1e-4, "degenerate triangle");
            assert!(
                normal.dot((a + b + c) / 3.0 - centroid) > 0.0,
                "inward face"
            );
        }
        // The board and the lump fan out from the origin.
        for mesh in [board_mesh(), lump_mesh()] {
            for triangle in mesh.positions.chunks(3) {
                let [a, b, c] = [0, 1, 2].map(|i| Vec3::from(triangle[i]));
                let normal = (b - a).cross(c - a);
                assert!(normal.length() > 1e-4, "degenerate triangle");
                assert!(normal.dot(a + b + c) > 0.0, "inward face");
            }
        }
        let board = board_mesh();
        assert_eq!(board.colors.len(), board.positions.len());
        for mesh in [
            splinter_mesh(),
            board,
            lump_mesh(),
            scrap_mesh(),
            straw_mesh(),
        ] {
            assert!(mesh.positions.iter().flatten().all(|v| v.abs() <= 0.5));
        }
        let reach = (STRAW_CURL + STRAW_HALF_WIDTH) as f32 + 1e-6;
        assert!(
            straw_mesh()
                .positions
                .iter()
                .all(|p| p[1].abs() <= reach && p[2].abs() <= reach)
        );
    }

    #[test]
    fn only_crate_hits_and_bursts_throw_wood() {
        let mut random = CosmeticRandom::seeded(5);
        let mut chips = WoodChips::default();
        for cover in [CoverKind::Timber, CoverKind::Tree, CoverKind::Drum] {
            let mut event = crate_event(SimEventType::Destroy, None);
            event.cover_kind = Some(cover);
            chips.event(&event, None, &mut random);
        }
        chips.event(&crate_event(SimEventType::Hurt, None), None, &mut random);
        assert!(chips.is_empty());
        chips.event(&crate_event(SimEventType::Impact, None), None, &mut random);
        let hit = chips.len();
        assert!((HIT_PIECES[0]..HIT_PIECES[0] + HIT_PIECES[1]).contains(&hit));
        assert_eq!(chips.straw().count(), 0, "a hit spills no packing");
        chips.event(&crate_event(SimEventType::Destroy, None), None, &mut random);
        let wood = chips.wood().count() - hit;
        assert!((BURST_PIECES[0]..BURST_PIECES[0] + BURST_PIECES[1]).contains(&wood));
        let straw = chips.straw().count();
        let most = STRAW_TUFTS * (STRAW_FIBRES[0] + STRAW_FIBRES[1] - 1);
        assert!((STRAW_TUFTS * STRAW_FIBRES[0]..=most).contains(&straw));
    }

    #[test]
    fn a_cottage_throws_its_own_paint_out_of_the_struck_face_and_lands_it() {
        let mut random = CosmeticRandom::seeded(9);
        let mut chips = WoodChips::default();
        let paints = [0xe8dcc0, 0x2f5040];
        chips.siding_hit(Vec3::new(3.0, 1.0, 0.0), Vec3::X, paints, &mut random);
        let hit = chips.len();
        assert!((SIDING_PIECES[0]..SIDING_PIECES[0] + SIDING_PIECES[1]).contains(&hit));
        // The first lengths are the wall's siding, the next its trim.
        let siding = hex_to_linear(paints[0]);
        for piece in chips.boards.iter().take(SIDING_BOARDS) {
            assert!((0..3).all(|c| piece.color[c] <= siding[c] * 1.05));
        }
        // Boards (siding, trim, studs) and plaster lumps, not only splinters.
        assert_eq!(chips.boards.len() - SIDING_STUDS - 1, SIDING_BOARDS);
        assert!(!chips.lumps.is_empty());
        // They burst out of the face, not back into the wall.
        let wood: Vec<&Piece> = chips.wood().collect();
        assert!(wood.iter().all(|piece| piece.velocity.x > -1e-9));
        run(&mut chips, &mut random, 3.0);
        assert!(chips.wood().all(Piece::landed));
        // Over many hits the plaster drops at the wall's foot, nearer it than the
        // boards fly.
        let mut many = WoodChips::default();
        for _ in 0..12 {
            many.siding_hit(Vec3::new(3.0, 1.0, 0.0), Vec3::X, paints, &mut random);
        }
        run(&mut many, &mut random, 3.0);
        let mean_reach = |pieces: &VecDeque<Piece>| {
            pieces
                .iter()
                .map(|piece| piece.position.x - 3.0)
                .sum::<f64>()
                / pieces.len() as f64
        };
        assert!(mean_reach(&many.lumps) < mean_reach(&many.boards));
    }

    #[test]
    fn a_shell_through_a_wall_throws_boards_back_out_of_it() {
        let mut random = CosmeticRandom::seeded(5);
        let shell = |kind, size, color| SimEvent {
            cover_kind: Some(kind),
            color: Some(color),
            height: Some(1.2),
            size: Some(size),
            from: Some(Point3::new(0.0, 1.0, 12.0)),
            ..SimEvent::at(SimEventType::Shatter, 0.0, 3.3)
        };
        let wall = Strike {
            material: WallMaterial::Siding,
            point: Vec3::new(0.0, 1.2, 3.5),
            normal: Vec3::Z,
            room: 0.65,
            marked: false,
            color: 0xe8dcc0,
            trim: 0xe8dcc0,
        };
        // A window broken out of the wall facing the gun: its boards come out into the
        // yard, from the face, the rest goes on into the room.
        let window = shell(CoverKind::House, 1.4, 0xe8dcc0);
        let mut chips = WoodChips::default();
        chips.event(&window, Some(wall), &mut random);
        let out = chips.wood().filter(|piece| piece.velocity.z > 0.0);
        let yard: Vec<&Piece> = out.collect();
        assert_eq!(yard.len(), chips.len().div_ceil(2));
        assert!(yard.iter().all(|piece| piece.position.z > 3.5));
        // A part from inside the cottage throws all of its on, and as many.
        let mut inside = WoodChips::default();
        inside.event(&window, None, &mut random);
        assert_eq!(inside.len(), chips.len());
        // A timber wall's: long splits, two in five back toward the gun.
        let mut timber = WoodChips::default();
        timber.event(&shell(CoverKind::Timber, 3.7, 0x8a6a4a), None, &mut random);
        let back = timber.wood().filter(|piece| piece.velocity.z > 0.0).count();
        assert!((6..=11).contains(&back), "{back} of {}", timber.len());
        // Brick breaks into bats, never boards of brick.
        let mut chimney = WoodChips::default();
        chimney.event(
            &shell(CoverKind::House, 2.5, CHIMNEY_BRICK),
            None,
            &mut random,
        );
        assert!(chimney.boards.iter().all(|bat| bat.scale.x < 0.25));
        assert!(chimney.wood.is_empty());
    }

    #[test]
    fn a_shell_in_a_pile_throws_boards_and_scraps_out_round_it() {
        let mut random = CosmeticRandom::seeded(29);
        let mut chips = WoodChips::default();
        let event = SimEvent {
            cover_kind: Some(CoverKind::House),
            color: Some(0xe8dcc0),
            height: Some(0.8),
            ..SimEvent::at(SimEventType::Impact, 0.0, 0.0)
        };
        chips.event(&event, None, &mut random);
        assert!(chips.len() >= RUBBLE_PIECES[0]);
        assert!(chips.boards.len() >= RUBBLE_BOARDS && !chips.scraps.is_empty());
        run(&mut chips, &mut random, 3.0);
        assert!(chips.wood().all(Piece::landed));
        // Every board lands clear of the burst, round it on every side.
        let reach = |piece: &Piece| piece.position.x.hypot(piece.position.z);
        let boards: Vec<&Piece> = chips.boards.iter().collect();
        assert!(boards.iter().all(|piece| reach(piece) > 0.8));
        assert!(boards.iter().any(|piece| piece.position.x > 0.0));
        assert!(boards.iter().any(|piece| piece.position.x < 0.0));
    }

    #[test]
    fn hit_splinters_burst_back_toward_the_gun() {
        let mut random = CosmeticRandom::seeded(11);
        let mut chips = WoodChips::default();
        // The shell came from -x, so the struck face looks toward -x.
        let from = Point3::new(1.0, 1.1, -1.0);
        chips.event(
            &crate_event(SimEventType::Impact, Some(from)),
            None,
            &mut random,
        );
        let toward = chips.wood().filter(|piece| piece.velocity.x < 0.0).count();
        assert!(
            toward * 10 >= chips.len() * 7,
            "{toward} of {}",
            chips.len()
        );
        assert!(chips.wood().all(|piece| piece.velocity.y > 0.0));
        run(&mut chips, &mut random, 2.0);
        let landed = chips.wood().filter(|piece| piece.position.x < 2.0).count();
        assert!(
            landed * 10 >= chips.len() * 7,
            "they land at the face's foot"
        );
    }

    #[test]
    fn bursts_fly_on_along_the_killing_shot() {
        let mut random = CosmeticRandom::seeded(13);
        let mut chips = WoodChips::default();
        // A metre back toward +z: the shell flew toward -z.
        let from = Point3::new(2.0, 1.2, 0.0);
        chips.event(
            &crate_event(SimEventType::Destroy, Some(from)),
            None,
            &mut random,
        );
        let on = chips.wood().filter(|piece| piece.velocity.z < -2.0).count();
        let back = chips.wood().filter(|piece| piece.velocity.z > 2.0).count();
        assert!(on > 3 * back, "{on} fly on, {back} back");
        assert!(
            chips.wood().any(|piece| piece.velocity.z > 0.0),
            "some spall flies back out of the struck face"
        );
    }

    #[test]
    fn pieces_bounce_settle_flat_above_the_ground_and_go() {
        let mut random = CosmeticRandom::seeded(17);
        let mut chips = WoodChips::default();
        let from = Point3::new(2.0, 1.2, 0.0);
        chips.event(
            &crate_event(SimEventType::Destroy, Some(from)),
            None,
            &mut random,
        );
        chips.event(
            &crate_event(SimEventType::Impact, Some(from)),
            None,
            &mut random,
        );
        let count = chips.len();
        let mut lowest = f32::MAX;
        for _ in 0..(3.4 / DT) as usize {
            chips.update(DT, &mut random);
            for record in chips.wood_records.records() {
                lowest = lowest.min(record.translation().y);
            }
        }
        assert!(lowest > 0.0, "no piece sinks below the ground in flight");
        assert_eq!(chips.len(), count, "nothing is gone before it rests");
        assert!(chips.wood().chain(chips.straw()).all(Piece::landed));
        for piece in chips.wood().chain(chips.straw()) {
            // Flat on its face (up to its lean), resting on its half thickness.
            let up = piece.rotation * Vec3::Y;
            assert!(up.y.abs() > (MAX_LEAN as f32).cos() - 1e-3);
            let rest = CLEARANCE + extent(piece.rotation, piece.half);
            assert!((piece.position.y - rest).abs() < 1e-6);
            assert!(piece.position.y < 0.2);
        }
        assert_eq!(
            chips.wood_records.len() + chips.board_records.len(),
            chips.wood().count()
        );
        assert_eq!(chips.straw_records.len(), chips.straw().count());
        run(
            &mut chips,
            &mut random,
            WOOD_REST.iter().sum::<f64>() + SHRINK,
        );
        assert_eq!(chips.wood().count(), 0);
        run(&mut chips, &mut random, STRAW_REST.iter().sum::<f64>());
        assert!(chips.is_empty());
        assert!(chips.wood_records.is_empty() && chips.straw_records.is_empty());
    }

    #[test]
    fn pieces_lying_still_upload_nothing() {
        let mut random = CosmeticRandom::seeded(23);
        let mut chips = WoodChips::default();
        let from = Point3::new(1.0, 1.1, -1.0);
        chips.event(
            &crate_event(SimEventType::Impact, Some(from)),
            None,
            &mut random,
        );
        run(&mut chips, &mut random, 2.6);
        assert!(
            chips
                .wood()
                .all(|piece| piece.landed() && piece.velocity == DVec3::ZERO)
        );
        chips.wood_records.take_dirty(|_, _| {});
        chips.board_records.take_dirty(|_, _| {});
        chips.update(DT, &mut random);
        assert!(chips.wood_records.dirty().is_empty() && chips.board_records.dirty().is_empty());
        assert_eq!(
            chips.wood_records.len() + chips.board_records.len(),
            chips.len()
        );
    }

    #[test]
    fn a_new_burst_leaves_other_pools_resting_pieces_unsent() {
        let mut random = CosmeticRandom::seeded(29);
        let mut chips = WoodChips::default();
        chips.event(&crate_event(SimEventType::Destroy, None), None, &mut random);
        run(&mut chips, &mut random, 2.6);
        assert!(chips.straw().count() > 0);
        assert!(
            chips
                .straw()
                .all(|piece| piece.landed() && piece.velocity == DVec3::ZERO)
        );
        chips.straw_records.take_dirty(|_, _| {});
        let from = Point3::new(1.0, 1.1, -1.0);
        chips.event(
            &crate_event(SimEventType::Impact, Some(from)),
            None,
            &mut random,
        );
        for _ in 0..30 {
            chips.update(DT, &mut random);
            assert!(chips.straw_records.dirty().is_empty());
            for (pieces, records) in chips.pools() {
                assert_eq!(records.len(), pieces.len());
                for (held, piece) in records.records().iter().zip(pieces.iter()) {
                    assert_eq!(*held, piece_record(piece));
                }
            }
        }
    }

    #[test]
    fn resting_pieces_keep_their_records_as_pieces_come_and_go() {
        let mut random = CosmeticRandom::seeded(31);
        let mut chips = WoodChips::default();
        let (mut uploaded, mut full) = (0, 0);
        for frame in 0..1500 {
            // Crates keep bursting and taking hits, past the pools' capacities.
            if frame % 45 == 0 {
                let kind = if frame % 90 == 0 {
                    SimEventType::Destroy
                } else {
                    SimEventType::Impact
                };
                let from = Point3::new(1.0 + (frame % 7) as f64, 1.1, -1.0);
                chips.event(&crate_event(kind, Some(from)), None, &mut random);
            }
            chips.update(DT, &mut random);
            for (pieces, records) in chips.pools() {
                assert_eq!(records.len(), pieces.len());
                for (held, piece) in records.records().iter().zip(pieces.iter()) {
                    assert!(
                        bytemuck::bytes_of(held) == bytemuck::bytes_of(&piece_record(piece)),
                        "frame {frame}: a record differs from its piece's own"
                    );
                }
                records.take_dirty(|_, records| uploaded += records.len());
                full += pieces.len();
            }
        }
        assert!(
            uploaded * 3 < full,
            "resting pieces stay unsent: {uploaded} of {full} records uploaded"
        );
    }

    #[test]
    fn pools_stay_bounded_and_reset_clears_them() {
        let mut random = CosmeticRandom::seeded(19);
        let mut chips = WoodChips::default();
        for i in 0..40 {
            let kind = if i % 2 == 0 {
                SimEventType::Destroy
            } else {
                SimEventType::Impact
            };
            chips.event(&crate_event(kind, None), None, &mut random);
            chips.update(DT, &mut random);
        }
        assert_eq!(chips.wood.len(), MAX_WOOD_CHIPS);
        assert!(chips.boards.len() <= MAX_BOARDS);
        assert_eq!(chips.straw().count(), MAX_STRAW);
        assert_eq!(chips.wood_records.len(), MAX_WOOD_CHIPS);
        assert!(chips.wood_records.records().iter().all(|r| {
            r.world_rows.as_flattened().iter().all(|v| v.is_finite()) && r.translation().y > 0.0
        }));
        chips.reset();
        assert!(chips.is_empty());
        assert!(chips.wood_records.is_empty() && chips.straw_records.is_empty());
        chips.update(DT, &mut random);
        assert!(chips.wood_records.is_empty());
    }
}
