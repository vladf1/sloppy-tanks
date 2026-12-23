//! Port of `timber-model.ts`: a timber wall member's mesh with its chips, cracks
//! and straps. The members and where hits land are gameplay data
//! ([`crate::sim::timber_layout`]): the simulation turns the same members into
//! physical debris.
//!
//! Members are sawn boards: their long faces sample a plank row of the timber
//! atlas at true scale with the grain along the member, their ends an end-grain
//! cell, and the member's paint only tints the wood.

use std::f64::consts::PI;
use std::sync::Arc;

use glam::DVec3;

use super::batching::batch;
use super::building_kit::{textured, tint_over};
use super::model_primitives::{box_part, cylinder_part, put, shadowed};
use crate::geometry::math::{compose, quat_from_euler, smoothstep};
use crate::geometry::Mesh;
use crate::scene::{Material, Node, TextureSource};
use crate::sim::math::Random;
use crate::sim::timber_layout::{TimberPart, TimberPartKind};

const STRAP_COLOR: u32 = 0x3d3934;
const BOLT_COLOR: u32 = 0x5b554c;
/// Height of a post's iron band and the radius of its bolt heads.
const STRAP_HEIGHT: f64 = 0.085;
const BOLT_RADIUS: f64 = 0.032;
/// How much paler a member's worn chamfers are than its faces: the upper ones, which
/// rain, boots and light reach, draw a wall's outline against the ground it stands on.
const EDGE_WEAR: f64 = 1.3;
const TOP_EDGE_WEAR: f64 = 2.0;
/// A member's brightness against its paint, and how silvered most and the other members
/// are: dark and warm enough to stand off the pale dirt round the walls.
const TONE: [f64; 2] = [0.7, 0.94];
const SILVERED: [f64; 2] = [0.32, 0.56];
const LESS_SILVERED: [f64; 2] = [0.08, 0.22];
const MOSTLY_SILVERED: f64 = 0.7;
/// Sun-silvered wood against its own grey (linear): the atlas's planks are warm, so
/// the silver leans cool to come out neutral.
const SILVER: [f64; 3] = [0.76, 0.97, 1.36];
/// Mud splashed up a wall's foot (linear, against the wood's own grey), solid at the
/// ground and gone by this height (m).
const MUD: [f64; 3] = [0.62, 0.5, 0.42];
const MUD_HEIGHT: f64 = 0.62;
/// A post's iron bands, as shares of the height of its top over the ground.
const BAND_HEIGHTS: [f64; 2] = [0.22, 0.78];
/// Where a post snapped: its fibres torn in bundles about [`TORN_BUNDLE`] across, the
/// break running from [`TORN_LOW`] out of the member's end on one face up to
/// [`TORN_HIGH`] on the other (the face that was pulled apart), ragged by
/// [`TORN_RAGGED`]; the end is cut back [`TORN_BACK`] under them. Long splinters stand
/// out of the high side. Fresh-broken wood inside is paler than the weathered faces.
const TORN_BUNDLE: f64 = 0.075;
const TORN_LOW: f64 = 0.02;
const TORN_HIGH: f64 = 0.17;
const TORN_RAGGED: f64 = 0.05;
const TORN_BACK: f64 = 0.05;
const TORN_SPLINTERS: usize = 5;
const FRESH_WOOD: u32 = 0xb98a5a;

/// The timber atlas (`scripts/generate-wood-texture.ts`): [`GRAIN_ROWS`] rows of
/// flat-sawn plank faces, each tileable along the grain, over a row that starts with
/// [`END_CELLS`] end-grain cells, two by two; the rest of it is a cargo crate's
/// stencilled lid panels and strap (`crate_model.rs`).
pub const TIMBER_TEXTURE: &str = "textures/wood/timber.webp";
const GRAIN_ROWS: usize = 3;
const END_CELLS: usize = 4;
/// End-grain cells to a side of their block, and the atlas share one spans.
const END_GRID: usize = 2;
const END_SPAN: f64 = 0.125;
/// Metres of board the atlas width spans along the grain, and one row across it.
const GRAIN_SPAN: f64 = 2.4;
const ROW_SPAN: f64 = 0.6;
/// The share of a row or cell left clear at its edges, so mipmaps stay inside it.
const ATLAS_INSET: f64 = 0.02;
/// The average sRGB colour of the atlas's plank faces. A member's tint is its
/// paint divided by it, so the textured wood averages the paint it replaces:
/// posts stay darker than beams, and beams keep their alternating tones.
const PLANK_AVERAGE: u32 = 0xba9a74;
/// The largest edge chamfer on a member, in metres.
const MEMBER_BEVEL: f64 = 0.03;

/// The textured wood of a member painted `color`; batching bakes the tint into
/// vertex colours, so every member shares one material and draw setup.
pub(super) fn wood(color: u32) -> Arc<Material> {
    textured(TIMBER_TEXTURE, tint_over(color, PLANK_AVERAGE), 0.03, 0.82)
}

/// How a member maps the timber atlas: which plank row and end-grain cell it
/// samples, where along the board it starts and whether the row is mirrored.
struct MemberUvs {
    /// The member's size as an array: coordinates are picked by axis per vertex.
    size: [f64; 3],
    grain: usize,
    row_center: f64,
    start: f64,
    cell: usize,
    mirror: f64,
}

impl MemberUvs {
    fn new(size: DVec3, seed: i32) -> Self {
        let mut rng = Random::new(f64::from(seed));
        let row = (rng.next() * GRAIN_ROWS as f64).floor() as usize;
        let start = rng.next();
        let cell = (rng.next() * END_CELLS as f64).floor() as usize;
        let mirror = if rng.next() < 0.5 { -1.0 } else { 1.0 };
        let rows = (GRAIN_ROWS + 1) as f64;
        Self {
            size: size.to_array(),
            grain: if size.x >= size.y { 0 } else { 1 },
            // The image's top row is at v = 1 (flipped like Three's textures).
            row_center: 1.0 - (row as f64 + 0.5) / rows,
            start,
            cell,
            mirror,
        }
    }

    /// The atlas coordinate of `p` on a face whose normal runs along `axis`: end
    /// grain stretched over the ends, a plank row at true scale on the long faces.
    fn at(&self, p: [f64; 3], axis: usize) -> [f64; 2] {
        let rows = (GRAIN_ROWS + 1) as f64;
        let size = self.size;
        if axis == self.grain {
            let other = |i: usize| (p[i] / size[i] + 0.5) * (1.0 - 2.0 * ATLAS_INSET) + ATLAS_INSET;
            let (u, v) = if self.grain == 0 {
                (other(2), other(1))
            } else {
                (other(0), other(2))
            };
            let (column, line) = (self.cell % END_GRID, self.cell / END_GRID);
            [(column as f64 + u) * END_SPAN, (line as f64 + v) * END_SPAN]
        } else {
            let across = 3 - axis - self.grain;
            let fit = (ROW_SPAN * (1.0 - 2.0 * ATLAS_INSET) / size[across]).min(1.0);
            [
                self.start + p[self.grain] / GRAIN_SPAN,
                self.row_center + self.mirror * p[across] / ROW_SPAN * fit / rows,
            ]
        }
    }

    /// The long face whose mapping a chamfer between faces `i` and `j` borrows.
    fn chamfer_axis(&self, i: usize, j: usize) -> usize {
        if i != self.grain { i } else { j }
    }
}

/// The chamfer a member of `size` gets along every edge: a few centimetres on
/// beams and posts, less on thin boards, so edges catch the light like planed
/// timber.
fn member_bevel(size: DVec3) -> f64 {
    (size.min_element() * 0.16).min(MEMBER_BEVEL)
}

/// Appends a flat polygon (a triangle or a quad), wound to face `normal`. Values are
/// worked in f64 and stored narrowed, as `Mesh::from_f64` stores them.
fn polygon(mesh: &mut Mesh, corners: &[(DVec3, [f64; 2])], normal: DVec3) {
    let base = mesh.positions.len() as u32;
    for (p, uv) in corners {
        mesh.positions.push([p.x as f32, p.y as f32, p.z as f32]);
        mesh.normals
            .push([normal.x as f32, normal.y as f32, normal.z as f32]);
        mesh.uvs.push([uv[0] as f32, uv[1] as f32]);
    }
    let facing = (corners[1].0 - corners[0].0)
        .cross(corners[2].0 - corners[0].0)
        .dot(normal)
        > 0.0;
    let indices = mesh.indices.get_or_insert_with(Vec::new);
    for k in 1..corners.len() as u32 - 1 {
        if facing {
            indices.extend_from_slice(&[base, base + k, base + k + 1]);
        } else {
            indices.extend_from_slice(&[base, base + k + 1, base + k]);
        }
    }
}

/// The unit vector along `axis`.
fn unit(axis: usize) -> DVec3 {
    let mut v = DVec3::ZERO;
    v[axis] = 1.0;
    v
}

/// The four corners of a member's flat face whose normal runs along `axis` on the
/// `sign` side, inset to `inner` across it. Coordinates are picked by axis from
/// arrays: models build size-optimised, where `DVec3`'s indexing stays a call.
fn face_corners(
    map: &MemberUvs,
    half: [f64; 3],
    inner: [f64; 3],
    axis: usize,
    sign: f64,
) -> [(DVec3, [f64; 2]); 4] {
    let (a, b) = ((axis + 1) % 3, (axis + 2) % 3);
    [(-1.0, -1.0), (1.0, -1.0), (1.0, 1.0), (-1.0, 1.0)].map(|(sa, sb)| {
        let mut p = [0.0; 3];
        p[axis] = sign * half[axis];
        p[a] = sa * inner[a];
        p[b] = sb * inner[b];
        (DVec3::from_array(p), map.at(p, axis))
    })
}

/// Vertices in a member mesh with chamfers: six faces and twelve edge chamfers of
/// four, eight corner facets of three.
const MEMBER_VERTICES: usize = 6 * 4 + 12 * 4 + 8 * 3;
const MEMBER_INDICES: usize = 6 * 6 + 12 * 6 + 8 * 3;

/// A member's box with the grain along the longer of its width (beams) and height
/// (posts), its edges chamfered by `bevel`. Long faces map one plank row at true
/// scale, starting at a seeded point along the board; the two ends map one
/// end-grain cell. `seed` picks the row, the start, the cell and a mirror, so
/// neighbouring members never repeat. The six faces come first (x-, x+, y-, y+,
/// z-, z+, four corners each), then the chamfers and corner facets.
fn member_mesh(size: DVec3, seed: i32, bevel: f64) -> Mesh {
    let map = MemberUvs::new(size, seed);
    let half = (size / 2.0).to_array();
    let inner = half.map(|h| h - bevel);
    let mut mesh = Mesh {
        positions: Vec::with_capacity(MEMBER_VERTICES),
        normals: Vec::with_capacity(MEMBER_VERTICES),
        uvs: Vec::with_capacity(MEMBER_VERTICES),
        indices: Some(Vec::with_capacity(MEMBER_INDICES)),
        ..Mesh::default()
    };
    for axis in 0..3 {
        for sign in [-1.0, 1.0] {
            let corners = face_corners(&map, half, inner, axis, sign);
            polygon(&mut mesh, &corners, unit(axis) * sign);
        }
    }
    if bevel <= 0.0 {
        return mesh;
    }
    // Edge chamfers between faces i and j, running along the third axis k.
    for (i, j) in [(0, 1), (0, 2), (1, 2)] {
        let k = 3 - i - j;
        let face = map.chamfer_axis(i, j);
        for si in [-1.0, 1.0] {
            for sj in [-1.0, 1.0] {
                let corner = |on_i: bool, sk: f64| {
                    let mut p = [0.0; 3];
                    p[i] = si * if on_i { half[i] } else { inner[i] };
                    p[j] = sj * if on_i { inner[j] } else { half[j] };
                    p[k] = sk * inner[k];
                    (DVec3::from_array(p), map.at(p, face))
                };
                let corners = [
                    corner(true, -1.0),
                    corner(true, 1.0),
                    corner(false, 1.0),
                    corner(false, -1.0),
                ];
                let normal = (unit(i) * si + unit(j) * sj).normalize();
                polygon(&mut mesh, &corners, normal);
            }
        }
    }
    // Corner facets.
    let face = map.chamfer_axis(0, 1);
    for sx in [-1.0, 1.0] {
        for sy in [-1.0, 1.0] {
            for sz in [-1.0, 1.0] {
                let s = [sx, sy, sz];
                let corners: [(DVec3, [f64; 2]); 3] = std::array::from_fn(|axis| {
                    let mut p = [inner[0] * sx, inner[1] * sy, inner[2] * sz];
                    p[axis] = s[axis] * half[axis];
                    (DVec3::from_array(p), map.at(p, face))
                });
                polygon(&mut mesh, &corners, DVec3::from_array(s).normalize());
            }
        }
    }
    mesh
}

/// A sawn member of `size` (grain along the longer of x and y) painted `color`,
/// for framing outside the timber walls: the watchtower's posts, braces and deck.
pub(super) fn timber_member(size: DVec3, seed: i32, color: u32) -> Node {
    shadowed(
        Arc::new(member_mesh(size, seed, member_bevel(size))),
        wood(color),
    )
}

/// A [`timber_member`] whose arrises are worn back by `bevel`, wide enough to catch the
/// light from the gameplay camera: a crate's battens.
pub(super) fn worn_member(size: DVec3, seed: i32, color: u32, bevel: f64) -> Node {
    shadowed(Arc::new(member_mesh(size, seed, bevel)), wood(color))
}

/// Only the +z face of [`timber_member`] (2 triangles instead of 12), for boards
/// whose other faces nothing can see: the face an unchamfered member mesh would
/// have last of its six, built alone.
pub(super) fn timber_member_face(size: DVec3, seed: i32, color: u32) -> Node {
    let map = MemberUvs::new(size, seed);
    let half = (size / 2.0).to_array();
    let mut mesh = Mesh {
        positions: Vec::with_capacity(4),
        normals: Vec::with_capacity(4),
        uvs: Vec::with_capacity(4),
        ..Mesh::default()
    };
    let corners = face_corners(&map, half, half, 2, 1.0);
    polygon(&mut mesh, &corners, unit(2));
    mesh.indices = Some(vec![0, 1, 2, 0, 2, 3]);
    shadowed(Arc::new(mesh), wood(color))
}

/// `timberPartModel(p)`: a batched member with its chips and cracks, reused for
/// standing walls and detached pieces. Posts carry two iron bands, each fixed by
/// a hex-headed through bolt.
pub fn timber_part_model(p: &TimberPart) -> Node {
    let mut group = Node::default();
    // A stump's top and a post's foot off the ground are where the post snapped.
    let torn = match p.kind {
        TimberPartKind::Stump => Some(1.0),
        TimberPartKind::Post if p.y - p.h / 2.0 > 1e-6 => Some(-1.0),
        _ => None,
    };
    let body = match torn {
        Some(end) => {
            let body = p.h - TORN_BACK;
            put(
                &mut group,
                timber_member(DVec3::new(p.w, body, p.d), p.seed, p.color),
                0.0,
                -end * TORN_BACK / 2.0,
                0.0,
            );
            torn_end(&mut group, p, end);
            None
        }
        None => Some(timber_member(DVec3::new(p.w, p.h, p.d), p.seed, p.color)),
    };
    group.children.extend(body);
    if p.kind == TimberPartKind::Post {
        // The bands stay where they were on the whole post, however it snapped.
        let top = p.y + p.h / 2.0;
        for height in BAND_HEIGHTS {
            let mut band = Node::group("");
            band.children.push(box_part(
                p.w + 0.024,
                STRAP_HEIGHT,
                p.d + 0.025,
                STRAP_COLOR,
                0.0,
            ));
            for side in [-1.0, 1.0] {
                let mut head = cylinder_part(BOLT_RADIUS, 0.035, BOLT_COLOR, 6);
                head.set_rotation_euler(PI / 2.0, 0.0, 0.0);
                put(&mut band, head, 0.0, 0.0, side * (p.d / 2.0 + 0.0125));
            }
            band.position = DVec3::new(0.0, top * height - p.y, 0.0);
            // Flatten the band into the member's frame so it batches with it.
            let transform = compose(band.position, band.rotation, band.scale);
            for mut part in band.children {
                let local = compose(part.position, part.rotation, part.scale);
                let (scale, rotation, position) =
                    (transform * local).to_scale_rotation_translation();
                part.position = position;
                part.rotation = rotation;
                part.scale = scale;
                group.children.push(part);
            }
        }
    }
    batch(&mut group);
    weather_wood(&mut group, p.y, p.seed);
    group
}

/// The end of upright member `p` where it snapped, at its top (`end` 1) or foot (-1):
/// its fibres in bundles torn off along a slanting, ragged break, the inner ones fresh,
/// and long splinters leaning out of the high side.
fn torn_end(group: &mut Node, p: &TimberPart, end: f64) {
    let mut rng = Random::new(f64::from(p.seed) * 0.73 + 5.0);
    let base = end * (p.h / 2.0 - TORN_BACK);
    // The break slants across the member's depth, its high side either way.
    let rise = if rng.next() < 0.5 { 1.0 } else { -1.0 };
    let across = ((p.w / TORN_BUNDLE).round() as usize).max(3);
    let through = ((p.d / TORN_BUNDLE).round() as usize).max(3);
    let (cell_w, cell_d) = (p.w / across as f64, p.d / through as f64);
    let height = |z: f64, rng: &mut Random| {
        let t = 0.5 + rise * z / p.d;
        (TORN_BACK + TORN_LOW + (TORN_HIGH - TORN_LOW) * t + rng.range(-TORN_RAGGED, TORN_RAGGED)).max(0.01)
    };
    for i in 0..across {
        for k in 0..through {
            let x = -p.w / 2.0 + cell_w * (i as f64 + 0.5);
            let z = -p.d / 2.0 + cell_d * (k as f64 + 0.5);
            let reach = height(z, &mut rng);
            let inner = i > 0 && i + 1 < across && k > 0 && k + 1 < through;
            put(
                group,
                timber_member(
                    DVec3::new(cell_w - 0.003, reach, cell_d - 0.003),
                    p.seed ^ (i * through + k + 1) as i32,
                    if inner { FRESH_WOOD } else { p.color },
                ),
                x,
                base + end * reach / 2.0,
                z,
            );
        }
    }
    for n in 0..TORN_SPLINTERS {
        let length = rng.range(0.14, 0.3);
        // On the high side of the break, out of its top.
        let z = rise * p.d * rng.range(0.15, 0.45);
        let x = rng.range(-0.4, 0.4) * p.w;
        let root = height(z, &mut rng) - 0.03;
        let mut splinter = timber_member(
            DVec3::new(rng.range(0.025, 0.045), length, rng.range(0.012, 0.02)),
            p.seed ^ (40 + n as i32),
            FRESH_WOOD,
        );
        // Leaning out over the high face, and a little to one side.
        let lean = rng.range(0.12, 0.45);
        splinter.set_rotation_euler(rise * lean * end, 0.0, rng.range(-0.25, 0.25));
        put(group, splinter, x, base + end * (root + length * 0.45), z);
    }
}

/// Weathers a batched member's wood in its vertex colours: worn, paler chamfers
/// catch the light along every edge, its upper faces bleach in the sun, and the wood
/// darkens toward the ground where rain splashes it, muddy at the very foot. Each
/// member (`seed`) has its own age, so neighbouring boards differ in tone, most
/// have gone silver and a few newer ones keep their warmth. `centre` is the
/// member's height above the ground.
fn weather_wood(group: &mut Node, centre: f64, seed: i32) {
    let mut rng = Random::new(f64::from(seed) * 1.37 + 11.0);
    let tone = rng.range(TONE[0], TONE[1]);
    let [low, high] = if rng.next() < MOSTLY_SILVERED {
        SILVERED
    } else {
        LESS_SILVERED
    };
    let silvered = rng.range(low, high);
    for child in &mut group.children {
        let Some(drawable) = &mut child.drawable else {
            continue;
        };
        let wood_map = drawable
            .material
            .map
            .as_ref()
            .is_some_and(|map| map.source == TextureSource::File(TIMBER_TEXTURE));
        if !wood_map {
            continue;
        }
        let mesh = Arc::make_mut(&mut drawable.mesh);
        for ((color, position), normal) in mesh
            .colors
            .iter_mut()
            .zip(&mesh.positions)
            .zip(&mesh.normals)
        {
            let edge = normal.iter().filter(|n| n.abs() > 0.05).count() > 1;
            let height = centre + f64::from(position[1]);
            let splash = 0.6 + 0.4 * smoothstep(height, 0.0, 0.8);
            let mud = 0.6 * (1.0 - smoothstep(height, 0.0, MUD_HEIGHT));
            let bleached = silvered + 0.12 * f64::from(normal[1]).max(0.0);
            let wear = match edge {
                true if normal[1] > 0.05 => TOP_EDGE_WEAR,
                true => EDGE_WEAR,
                false => 1.0,
            };
            let grey = (f64::from(color[0]) + f64::from(color[1]) + f64::from(color[2])) / 3.0;
            for (k, c) in color.iter_mut().enumerate() {
                let aged = f64::from(*c) * (1.0 - bleached) + grey * SILVER[k] * bleached;
                let worn = aged * tone * splash * wear;
                *c = (worn * (1.0 - mud) + grey * MUD[k] * mud) as f32;
            }
        }
    }
}

/// `addTimberParts(group, parts)`: every member's batched meshes, placed in the
/// cover's frame. Beams are lengthened to hide their debris clearance inside the
/// posts while the wall stands.
pub fn add_timber_parts<'a>(group: &mut Node, parts: impl IntoIterator<Item = &'a TimberPart> + Clone) {
    let wall_height = parts
        .clone()
        .into_iter()
        .map(|part| part.h)
        .fold(f64::NEG_INFINITY, f64::max);
    let end_overlap = 0.04 + wall_height * 0.02 + 0.01;
    for part in parts {
        let assembly = if part.kind == TimberPartKind::Beam {
            timber_part_model(&TimberPart {
                w: part.w + end_overlap * 2.0,
                ..*part
            })
        } else {
            timber_part_model(part)
        };
        // Batched meshes have identity transforms, so each takes the assembly's.
        let rotation = quat_from_euler(0.0, part.yaw, 0.0);
        for mut child in assembly.children {
            child.position = DVec3::new(part.x, part.y, part.z);
            child.rotation = rotation;
            group.children.push(child);
        }
    }
}
