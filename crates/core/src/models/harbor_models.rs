//! Port of `harbor-models.ts`: shipping containers (cover and ship cargo).
//! A cover container is a steel frame (rails, corner posts and castings) carrying
//! modelled trapezoidal corrugation on its walls and roof, cargo doors with
//! locking bars at one end, and a shipping line's livery wrapped over the ribs.
//! Every wall, roof and frame member shares the weathered paint tile
//! (`textures/harbor/container.webp`, `scripts/generate-harbor-textures.ts`) in
//! container space and laid on the ribs, so rust runs from the roof rail, dirt lies in
//! the corrugation's valleys and grime climbs from the floor whatever the size. Meshes
//! are cached per size. Cargo crates are in [`super::crate_model`].

use std::f64::consts::{FRAC_PI_2, PI};
use std::sync::Arc;

use crate::geometry::math::{hex_to_linear, scale_hex_color, smoothstep};
use crate::geometry::{Mesh, box_geometry};
use crate::scene::{Material, Node, TextureRef, Wrap};

use super::effects_scenery::{ApronMode, CONTAINER_LIVERIES, CONTAINER_LIVERY_TEXTURE};
use super::harbor_surfaces::apron_material;
use super::model_primitives::{Cache, adopt_children, box_part, put, rotated, shadowed};

/// `Pick<Cover, "w" | "d" | "h" | "color">`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct CargoShape {
    pub w: f64,
    pub d: f64,
    pub h: f64,
    pub color: u32,
}

const LOCK_SILVER: u32 = 0x8f918a;
/// The liveries' white, dulled by salt and years of sun.
const LIVERY_WHITE: u32 = 0xc9c5b8;
const GASKET: u32 = 0x22282a;
const DATA_PLATE: u32 = 0xe1d9b7;

const CONTAINER_TEXTURE: &str = "textures/harbor/container.webp";
/// The same wear with the corrugation and rails baked in, for stowed boxes.
const RIBBED_TEXTURE: &str = "textures/harbor/container-ribbed.webp";
/// Metres of wall per repeat of the stowed boxes' ribbed tile.
const RIBBED_TILE: f64 = 3.0;
/// The paint wear tile holds this many wall corrugations across its top half and roof
/// corrugations across its bottom half, so its dirt and rust lie on the modelled ribs.
/// The roofs' half outreaches the longest box, so nothing on a roof comes twice.
const TILE_RIBS: f64 = 12.0;
const TILE_ROOF_RIBS: f64 = 16.0;
/// Metres of flat steel (doors, rails, posts) per repeat of the wear tile.
const WEAR_TILE: f64 = TILE_RIBS * WALL_PITCH;
/// Metres of roof per repeat of the wear tile.
const ROOF_TILE: f64 = TILE_ROOF_RIBS * ROOF_PITCH;
/// Kept off the edges of either half of the wear tile, as a fraction of the half, so
/// minified walls and roofs do not read each other's.
const WEAR_INSET: f64 = 0.008;
/// Wall corrugation: pitch and depth, metres. The profile is a trapezoid: outer
/// flat, falling flank, inner flat, rising flank.
const WALL_PITCH: f64 = 0.46;
const WALL_DEPTH: f64 = 0.06;
/// The roof's shallower corrugation.
const ROOF_PITCH: f64 = 0.92;
const ROOF_DEPTH: f64 = 0.06;
/// Fractions of a pitch where the profile's four segments start.
const PROFILE_BREAKS: [f64; 4] = [0.0, 0.4, 0.5, 0.9];
/// How far the normals of a corrugated panel turn toward those across each fold, 0 for
/// hard creases and 1 for a round wave: pressed steel bends over a radius, so each rib
/// shades from a lit side to a dark one rather than in flat bands.
const FOLD_ROUNDING: f64 = 0.8;
/// The same for a roof, seen from far above: only facets with near-hard folds between
/// them still read as ribs there, a rounder shade blurs into waves.
const ROOF_FOLD_ROUNDING: f64 = 0.12;
/// Section of the steel frame's rails and posts, metres.
const RAIL: f64 = 0.16;
const POST: f64 = 0.24;
/// The livery sits this far proud of the ribs so it never fights them for depth.
const LIVERY_LIFT: f64 = 0.012;
/// Share of the wall's rib depth that the livery's own ribs keep. Its crests lie on the
/// wall's and its valleys bridge them, so a view along the wall reads whole letters
/// where full-depth ribs hid half of each one.
const LIVERY_RELIEF: f64 = 0.15;

static PAINT: Cache<u32, Material> = Cache::new("harbor_models::PAINT");
static PANELS: Cache<[u64; 6], Mesh> = Cache::new("harbor_models::PANELS");
static WEAR_BOXES: Cache<[u64; 4], Mesh> = Cache::new("harbor_models::WEAR_BOXES");

/// The wear tile's v on a wall at `height`, a fraction of the container's: the tile's
/// top half, the roof rail at its top.
fn wall_wear(height: f64) -> f64 {
    0.5 + 0.5 * height.clamp(WEAR_INSET, 1.0 - WEAR_INSET)
}

/// The wear tile's v on a roof at `across`, a fraction of the container's width: the
/// tile's bottom half, a rail along each edge.
fn roof_wear(across: f64) -> f64 {
    0.5 * across.clamp(WEAR_INSET, 1.0 - WEAR_INSET)
}

/// Container paint: the wear tile multiplied by the container's color.
fn container_paint(color: u32) -> Arc<Material> {
    PAINT.get_or_insert(color, || Material {
        map: Some(container_wear()),
        ..Material::standard(color, CONTAINER_METALNESS, CONTAINER_ROUGHNESS)
    })
}

/// The paint wear tile, repeated along a container's walls.
pub(super) fn container_wear() -> TextureRef {
    TextureRef {
        wrap: Wrap::Repeat,
        anisotropy: 4,
        ..TextureRef::file(CONTAINER_TEXTURE)
    }
}
pub(super) const CONTAINER_METALNESS: f32 = 0.25;
pub(super) const CONTAINER_ROUGHNESS: f32 = 0.58;

/// How much of its paint's red, green and blue the darkest grime on a rib hides: brown.
const RIB_GRIME: [f64; 3] = [0.36, 0.41, 0.46];
/// The share of a groove's grime that the crest beside it keeps.
const CREST_GRIME: f64 = 0.15;
/// How far grime reaches in from a corrugated panel's ends, metres.
const END_GRIME_REACH: f64 = 1.5;

/// How dirty each vertex of a container's part is, 0 to 1, from its wear-tile coordinates.
/// Dirt lies in the grooves and rain and boots keep the crests clean: on a wall it streaks
/// down each groove from the roof rail, no two alike; on a roof some grooves hold more than
/// others; on both it gathers toward the ends. Flat steel (`corrugated` false) stays clean,
/// its wear is the tile's.
fn rib_grime(uvs: &[[f32; 2]], corrugated: bool) -> impl Iterator<Item = f64> {
    let along = |uv: &[f32; 2]| f64::from(uv[0]);
    let first = uvs.iter().map(along).fold(f64::MAX, f64::min);
    let last = uvs.iter().map(along).fold(f64::MIN, f64::max);
    uvs.iter().map(move |uv| {
        if !corrugated {
            return 0.0;
        }
        let v = f64::from(uv[1]);
        let wall = v >= 0.5;
        let (tile, ribs) = if wall {
            (WEAR_TILE, TILE_RIBS)
        } else {
            (ROOF_TILE, TILE_ROOF_RIBS)
        };
        let from_end = (along(uv) - first).min(last - along(uv)) * tile;
        let ends = 1.0 - smoothstep(from_end, 0.0, END_GRIME_REACH);
        // A value per rib, and whether this vertex stands in its groove: the profile's folds
        // lie at `PROFILE_BREAKS`, so the thresholds between them are never near a vertex.
        let rib = along(uv) * ribs;
        let held = |salt: f64| (rib.floor() * 0.754_877_666 + salt).rem_euclid(1.0);
        let grooved = if (0.45..0.95).contains(&(rib - rib.floor())) {
            1.0
        } else {
            CREST_GRIME
        };
        if wall {
            let height = (v - 0.5) * 2.0;
            let streak = smoothstep(held(0.2), 0.4, 0.9) * 0.95;
            let foot = 0.18 + 0.3 * held(0.55);
            ((foot + (streak - foot) * height) * grooved + ends * (0.6 - 0.3 * height)).min(1.0)
        } else {
            let side = if v < 0.25 { 0.15 } else { 0.62 };
            ((0.25 + 0.75 * smoothstep(held(side), 0.3, 1.0)) * grooved + ends * 0.35).min(1.0)
        }
    })
}

/// A cover container's part in its paint: the wear tile through the apron
/// effect's container mode, which gives each box in the yard its own shade of the
/// color. The color is baked into the part's vertex colors, so every container
/// shares the one material as plain container paint did.
fn in_cover_paint(mut part: Node, color: u32) -> Node {
    static TINTED: Cache<(usize, u32), Mesh> = Cache::private();
    if let Some(drawable) = &mut part.drawable {
        let source = drawable.mesh.clone();
        // The source meshes are cached for good, so their addresses are stable keys.
        drawable.mesh = TINTED.get_or_insert((Arc::as_ptr(&source) as usize, color), || {
            let mut mesh = (*source).clone();
            mesh.colors = rib_grime(&mesh.uvs, mesh.indices.is_none())
                .map(|grime| {
                    let paint = hex_to_linear(color);
                    std::array::from_fn(|k| (paint[k] * (1.0 - grime * RIB_GRIME[k])) as f32)
                })
                .collect();
            mesh
        });
        drawable.material = apron_material(ApronMode::Container, 0xffffff);
    }
    part
}

/// The livery decals of every container: the browser-drawn logo sheet.
fn livery_paint() -> Arc<Material> {
    static LIVERY: crate::models::shared_values::SharedOnce<Material> =
        crate::models::shared_values::SharedOnce::new("harbor_models::LIVERY");
    LIVERY
        .get_or_init(|| {
            Arc::new(Material {
                // Read at grazing angles from above, where a lower filter thins the
                // strokes to flecks.
                map: Some(TextureRef {
                    anisotropy: 16,
                    ..TextureRef::generated(CONTAINER_LIVERY_TEXTURE)
                }),
                alpha_test: 0.3,
                ..Material::standard(LIVERY_WHITE, 0.0, 0.8)
            })
        })
        .clone()
}

/// Depth of the corrugation profile at `x`, for ribs starting at `origin`.
fn profile(x: f64, origin: f64, pitch: f64, depth: f64) -> f64 {
    let t = ((x - origin) / pitch).rem_euclid(1.0);
    if t < 0.4 {
        depth
    } else if t < 0.5 {
        depth * (0.5 - t) / 0.1
    } else if t < 0.9 {
        0.0
    } else {
        depth * (t - 0.9) / 0.1
    }
}

/// Where a corrugated panel lies in its own frame, facing +z: the span
/// `x0..x1` by `y0..y1`, ribs of `pitch` and `depth` starting at `origin`, lifted
/// `lift` off the profile. `uv` maps a point of the panel to texture coordinates.
struct Panel {
    x: [f64; 2],
    y: [f64; 2],
    origin: f64,
    pitch: f64,
    depth: f64,
    lift: f64,
}

impl Panel {
    fn mesh(&self, rounding: f64, uv: impl Fn(f64, f64) -> [f64; 2]) -> Mesh {
        let [x0, x1] = self.x;
        let mut breaks = vec![x0];
        let first = ((x0 - self.origin) / self.pitch).floor() as i64;
        let last = ((x1 - self.origin) / self.pitch).ceil() as i64;
        for k in first..=last {
            for t in PROFILE_BREAKS {
                let x = self.origin + (k as f64 + t) * self.pitch;
                if x > x0 + 1e-6 && x < x1 - 1e-6 {
                    breaks.push(x);
                }
            }
        }
        breaks.push(x1);
        let [y0, y1] = self.y;
        let (mut positions, mut normals, mut uvs) = (Vec::new(), Vec::new(), Vec::new());
        let height = |x| profile(x, self.origin, self.pitch, self.depth) + self.lift;
        // Each strip's normal in the panel's x and z, then turned toward its neighbours'
        // at its ends.
        let flat: Vec<[f64; 2]> = breaks
            .windows(2)
            .map(|pair| {
                let (dx, dz) = (pair[1] - pair[0], height(pair[1]) - height(pair[0]));
                let length = dx.hypot(dz);
                [-dz / length, dx / length]
            })
            .collect();
        let folded = |strip: usize, beside: Option<&[f64; 2]>| {
            let [x, z] = flat[strip];
            let [bx, bz] = *beside.unwrap_or(&flat[strip]);
            let share = rounding / 2.0;
            let (x, z) = (x + (bx - x) * share, z + (bz - z) * share);
            let length = x.hypot(z);
            [x / length, 0.0, z / length]
        };
        for (strip, pair) in breaks.windows(2).enumerate() {
            let (xa, xb) = (pair[0], pair[1]);
            let (za, zb) = (height(xa), height(xb));
            let na = folded(strip, strip.checked_sub(1).and_then(|k| flat.get(k)));
            let nb = folded(strip, flat.get(strip + 1));
            // Counter-clockwise seen from +z.
            for (x, y, z, normal) in [
                (xa, y0, za, na),
                (xb, y0, zb, nb),
                (xb, y1, zb, nb),
                (xa, y0, za, na),
                (xb, y1, zb, nb),
                (xa, y1, za, na),
            ] {
                positions.extend([x, y, z]);
                normals.extend(normal);
                uvs.extend(uv(x, y));
            }
        }
        Mesh::from_f64(&positions, &normals, &uvs, None)
    }
}

fn panel_key(panel: &Panel, kind: u64) -> [u64; 6] {
    [
        panel.x[0].to_bits() ^ kind,
        panel.x[1].to_bits(),
        panel.y[0].to_bits(),
        panel.y[1].to_bits(),
        panel.origin.to_bits() ^ panel.lift.to_bits(),
        panel.pitch.to_bits() ^ panel.depth.to_bits(),
    ]
}

/// A corrugated wall in container paint; `height` is the container's, so the wear
/// tile runs from the floor to the roof rail, and its ribs lie on the panel's.
fn wall_panel(panel: &Panel, height: f64, color: u32) -> Node {
    let mesh = PANELS.get_or_insert(panel_key(panel, 1), || {
        panel.mesh(FOLD_ROUNDING, |x, y| {
            [
                (x - panel.origin) / (panel.pitch * TILE_RIBS),
                wall_wear(y / height),
            ]
        })
    });
    shadowed(mesh, container_paint(color))
}

/// A box in container paint, its faces mapped to the wear tile in container space
/// (`height` again the container's, `floor` the box's bottom above the floor).
fn wear_box(w: f64, h: f64, d: f64, height: f64, floor: f64, color: u32) -> Node {
    let key = [w, h, d, height + floor * 7.0].map(f64::to_bits);
    let mesh = WEAR_BOXES.get_or_insert(key, || {
        box_mapped(w, h, d, |along, y, across| match across {
            // Rail tops and door sills: the rusty edge of the roof.
            Some(across) => [along / ROOF_TILE, roof_wear(across.abs() * 0.4)],
            None => [along / WEAR_TILE, wall_wear((y + h / 2.0 + floor) / height)],
        })
    });
    shadowed(mesh, container_paint(color))
}

/// A stowed box's walls: [`wear_box`] in the ribbed paint, whose tile carries the
/// pressed corrugation and the rails a flat box lacks.
fn stowed_box(w: f64, h: f64, d: f64, height: f64, color: u32) -> Node {
    static RIBBED: Cache<u32, Material> = Cache::new("harbor_models::RIBBED");
    let paint = RIBBED.get_or_insert(color, || Material {
        map: Some(TextureRef {
            wrap: Wrap::Repeat,
            anisotropy: 4,
            ..TextureRef::file(RIBBED_TEXTURE)
        }),
        ..Material::standard(color, CONTAINER_METALNESS, CONTAINER_ROUGHNESS)
    });
    static STOWED: Cache<[u64; 4], Mesh> = Cache::new("harbor_models::STOWED");
    let mesh = STOWED.get_or_insert([w, h, d, height].map(f64::to_bits), || {
        box_mapped(w, h, d, |along, y, across| match across {
            // Roofs read the mid wall, mottled but clean of rails.
            Some(across) => [along / RIBBED_TILE, 0.45 + across / (RIBBED_TILE * 4.0)],
            None => [along / RIBBED_TILE, (y + h / 2.0 + 0.05) / height],
        })
    });
    shadowed(mesh, paint)
}

/// A box whose texture coordinates `uv` maps from metres along a face, the height, and
/// on its top and underside metres across it (their long axis is `along`).
fn box_mapped(w: f64, h: f64, d: f64, uv: impl Fn(f64, f64, Option<f64>) -> [f64; 2]) -> Mesh {
    let mut geometry = box_geometry(w, h, d);
    for i in 0..geometry.positions.len() {
        let [x, y, z] = geometry.positions[i].map(f64::from);
        let [nx, ny, _] = geometry.normals[i].map(f64::from);
        let mapped = if ny.abs() > 0.5 {
            if d > w {
                uv(z, y, Some(x))
            } else {
                uv(x, y, Some(z))
            }
        } else if nx.abs() > 0.5 {
            uv(z, y, None)
        } else {
            uv(x, y, None)
        };
        geometry.uvs[i] = mapped.map(|v| v as f32);
    }
    geometry
}

/// A building's corrugated steel cladding in weathered paint, facing +z from
/// `x = ±length / 2`, `y = 0..height`, with a shipping line's livery
/// `livery_width` wide centred on it when given.
pub(super) fn cladding(
    group: &mut Node,
    length: f64,
    height: f64,
    color: u32,
    livery: Option<(usize, f64)>,
) {
    let wall = Panel {
        x: [-length / 2.0, length / 2.0],
        y: [0.0, height],
        origin: -length / 2.0,
        pitch: WALL_PITCH * 1.5,
        depth: WALL_DEPTH * 1.5,
        lift: 0.0,
    };
    group.children.push(wall_panel(&wall, height, color));
    if let Some((row, width)) = livery {
        let livery = Panel {
            x: [-width / 2.0, width / 2.0],
            y: [height * 0.62 - width / 8.0, height * 0.62 + width / 8.0],
            depth: wall.depth * LIVERY_RELIEF,
            lift: wall.depth * (1.0 - LIVERY_RELIEF) + LIVERY_LIFT * 2.0,
            ..wall
        };
        group.children.push(livery_strip(&livery, row));
    }
}

/// One row of the livery sheet wrapped over a corrugated panel.
fn livery_strip(livery: &Panel, row: usize) -> Node {
    let rows = CONTAINER_LIVERIES as f64;
    let mesh = PANELS.get_or_insert(panel_key(livery, 2 + row as u64), || {
        let [x0, x1] = livery.x;
        let [y0, y1] = livery.y;
        // Row 0 of the sheet is its top, uploaded at v = 1.
        livery.mesh(FOLD_ROUNDING, |x, y| {
            [
                (x - x0) / (x1 - x0),
                1.0 - (row as f64 + 1.0 - (y - y0) / (y1 - y0)) / rows,
            ]
        })
    });
    Node::mesh(mesh, livery_paint())
}

/// A shipping line's livery painted flat, facing +z: row `row` of the sheet,
/// `width` metres wide (a quarter as tall) and centred on the origin.
pub(super) fn livery_decal(width: f64, row: usize) -> Node {
    let decal = Panel {
        x: [-width / 2.0, width / 2.0],
        y: [-width / 8.0, width / 8.0],
        origin: -width / 2.0,
        pitch: width,
        depth: 0.0,
        lift: 0.0,
    };
    livery_strip(&decal, row)
}

/// Which livery a container color wears.
fn livery_for(color: u32) -> usize {
    (color.wrapping_mul(0x9e37_79b9) >> 28) as usize % CONTAINER_LIVERIES
}

/// `shippingContainer(group, c)`: append a container's parts to `group`, long
/// axis along x unless `d > w`.
pub fn shipping_container(group: &mut Node, c: CargoShape) {
    let along_z = c.d > c.w;
    let (length, depth) = if along_z { (c.d, c.w) } else { (c.w, c.d) };
    let mut body = Node::group("");
    container_parts(&mut body, length, depth, c.h, c.color);
    if along_z {
        body = rotated(body, 0.0, FRAC_PI_2, 0.0);
    }
    adopt_children(group, body);
}

/// The yard's paint for a cover container's line color: the slate-blue line is
/// painted a deeper cobalt, so from the air its boxes stand off the grey apron as
/// clearly as the orange and teal ones do.
fn yard_paint_for(color: u32) -> u32 {
    match color {
        0x6689ad => 0x2f74b0,
        _ => color,
    }
}

fn container_parts(group: &mut Node, length: f64, depth: f64, h: f64, line: u32) {
    let color = yard_paint_for(line);
    let dark = scale_hex_color(color, 0.62);
    let (half_l, half_d) = (length / 2.0, depth / 2.0);
    // Steel frame in the box's own paint, a shade darker: floor and roof rails along
    // both sides and across both ends, corner posts, and castings standing just proud
    // of the roof (coplanar tops flicker as the camera moves).
    let member = |w, height, d, floor| in_cover_paint(wear_box(w, height, d, h, floor, dark), dark);
    for s in [-1.0, 1.0] {
        put(
            group,
            member(length, 0.24, RAIL, 0.0),
            0.0,
            0.12,
            s * (half_d - RAIL / 2.0),
        );
        put(
            group,
            member(length, RAIL, RAIL, h - RAIL),
            0.0,
            h - RAIL / 2.0,
            s * (half_d - RAIL / 2.0),
        );
        put(
            group,
            member(RAIL, 0.24, depth, 0.0),
            s * (half_l - RAIL / 2.0),
            0.12,
            0.0,
        );
        put(
            group,
            member(RAIL, 0.26, depth, h - 0.26),
            s * (half_l - RAIL / 2.0),
            h - 0.13,
            0.0,
        );
        for t in [-1.0, 1.0] {
            let (x, z) = (s * (half_l - POST / 2.0), t * (half_d - POST / 2.0));
            put(group, member(POST, h, POST, 0.0), x, h / 2.0, z);
            for y in [0.13, h - 0.11] {
                put(group, box_part(0.28, 0.26, 0.28, LOCK_SILVER, 0.0), x, y, z);
            }
        }
    }

    // Corrugated side walls with the livery wrapped over their ribs.
    let wall = Panel {
        x: [-half_l + POST, half_l - POST],
        y: [0.24, h - RAIL],
        origin: -half_l + POST,
        pitch: WALL_PITCH,
        depth: WALL_DEPTH,
        lift: 0.0,
    };
    let livery_width = (length * 0.55).min(7.5);
    let livery_height = (livery_width / 4.0).min(h * 0.4);
    let livery = Panel {
        x: [-livery_width / 2.0, livery_width / 2.0],
        y: [h * 0.6 - livery_height / 2.0, h * 0.6 + livery_height / 2.0],
        depth: WALL_DEPTH * LIVERY_RELIEF,
        lift: WALL_DEPTH * (1.0 - LIVERY_RELIEF) + LIVERY_LIFT,
        ..wall
    };
    let row = livery_for(line);
    let wall_z = half_d - RAIL / 2.0 - WALL_DEPTH;
    for (yaw, side) in [(0.0, 1.0), (PI, -1.0)] {
        put(
            group,
            rotated(
                in_cover_paint(wall_panel(&wall, h, color), color),
                0.0,
                yaw,
                0.0,
            ),
            0.0,
            0.0,
            side * wall_z,
        );
        put(
            group,
            rotated(livery_strip(&livery, row), 0.0, yaw, 0.0),
            0.0,
            0.0,
            side * wall_z,
        );
    }

    // Roof: shallow ribs across the container.
    let roof = Panel {
        x: [-half_l + RAIL, half_l - RAIL],
        y: [-half_d + RAIL, half_d - RAIL],
        origin: -half_l + RAIL,
        pitch: ROOF_PITCH,
        depth: ROOF_DEPTH,
        lift: 0.0,
    };
    // Each line's roofs read the tile from a rib of their own, some of them turned.
    let first_rib = line.wrapping_mul(0x9e37_79b9) >> 28;
    let turned = first_rib.is_multiple_of(2);
    let roof_mesh = PANELS.get_or_insert(panel_key(&roof, 9 + (u64::from(first_rib) << 8)), || {
        roof.mesh(ROOF_FOLD_ROUNDING, |x, y| {
            let across = (y + half_d) / depth;
            [
                (x - roof.origin) / ROOF_TILE + f64::from(first_rib) / TILE_ROOF_RIBS,
                roof_wear(if turned { 1.0 - across } else { across }),
            ]
        })
    });
    put(
        group,
        rotated(
            in_cover_paint(shadowed(roof_mesh, container_paint(color)), color),
            -FRAC_PI_2,
            0.0,
            0.0,
        ),
        0.0,
        h - 0.07,
        0.0,
    );

    // Front end wall, corrugated across the container.
    let front = Panel {
        x: [-half_d + POST, half_d - POST],
        y: [0.24, h - 0.26],
        origin: -half_d + POST,
        pitch: WALL_PITCH,
        depth: WALL_DEPTH,
        lift: 0.0,
    };
    put(
        group,
        rotated(
            in_cover_paint(wall_panel(&front, h, color), color),
            0.0,
            -FRAC_PI_2,
            0.0,
        ),
        -half_l + RAIL / 2.0 + WALL_DEPTH,
        0.0,
        0.0,
    );

    // Cargo doors: two leaves, each with two locking bars, cam keepers, handles
    // and hinges; a rubber gasket between them and a data plate on the right.
    let door_x = half_l - 0.07;
    let leaf_width = depth / 2.0 - POST - 0.02;
    let leaf_height = h - 0.24 - 0.26;
    for side in [-1.0, 1.0] {
        let leaf_z = side * (leaf_width / 2.0 + 0.02);
        put(
            group,
            in_cover_paint(
                wear_box(0.06, leaf_height, leaf_width, h, 0.24, color),
                color,
            ),
            door_x,
            0.24 + leaf_height / 2.0,
            leaf_z,
        );
        for y in [0.24 + leaf_height * 0.2, 0.24 + leaf_height * 0.8] {
            put(
                group,
                box_part(0.04, 0.09, leaf_width - 0.1, dark, 0.0),
                door_x + 0.04,
                y,
                leaf_z,
            );
        }
        for bar in [0.27, 0.73] {
            let z = side * (0.02 + leaf_width * bar);
            put(
                group,
                box_part(0.06, h - 0.3, 0.06, LOCK_SILVER, 0.0),
                door_x + 0.08,
                h / 2.0,
                z,
            );
            put(
                group,
                box_part(0.06, 0.16, 0.38, LOCK_SILVER, 0.0),
                door_x + 0.12,
                1.15,
                z - side * 0.16,
            );
            for y in [0.3, h - 0.3] {
                put(
                    group,
                    box_part(0.1, 0.12, 0.14, dark, 0.0),
                    door_x + 0.07,
                    y,
                    z,
                );
            }
        }
        for y in [0.6, h / 2.0, h - 0.6] {
            put(
                group,
                box_part(0.08, 0.2, 0.12, dark, 0.0),
                door_x + 0.03,
                y,
                side * (half_d - POST - 0.04),
            );
        }
    }
    put(
        group,
        box_part(0.05, leaf_height, 0.05, GASKET, 0.0),
        door_x + 0.02,
        0.24 + leaf_height / 2.0,
        0.0,
    );
    put(
        group,
        box_part(0.03, 0.35, 0.55, DATA_PLATE, 0.0),
        door_x + 0.045,
        h * 0.7,
        -(leaf_width * 0.5 + 0.02),
    );
}

/// Paint of the shipping lines whose boxes a ship's cargo mixes in
/// (`harbor_vessels::CARGO_PAINT`).
const FREIGHT_LINES: [u32; 5] = [0xb97a4a, 0x3b9394, 0x6e8eae, 0xbaad7c, 0x94584c];
/// How much of its brightness a stowed box's paint has kept.
const STOWED_FADE: [f64; 4] = [0.8, 0.55, 0.68, 0.92];
/// A twenty-foot box's length and width, metres: a block of ship's cargo is stowed
/// as boxes of about this size.
const BOX_LENGTH: f64 = 6.1;
const BOX_WIDTH: f64 = 2.44;
/// The gap between stowed boxes, metres: wide enough to read as a dark seam from
/// across the basin.
const STOW_GAP: f64 = 0.14;

/// The paint of box `index` of a block of cargo in `color`: the first box and most
/// of the rest its own line's, with other lines' boxes mixed in, as a ship loads at
/// many terminals. Each has weathered its own amount: fresh paint on every box
/// outshone the yard's.
fn stowed_paint(color: u32, index: u32) -> u32 {
    let mixed = (color ^ index.wrapping_mul(0x9e37_79b9)).wrapping_mul(0x85eb_ca6b) >> 27;
    let paint = if index == 0 || mixed.is_multiple_of(3) {
        color
    } else {
        FREIGHT_LINES[mixed as usize % FREIGHT_LINES.len()]
    };
    scale_hex_color(paint, STOWED_FADE[(mixed / 5) as usize % STOWED_FADE.len()])
}

/// A container stacked on a moored ship or in an outer quay's stacks. Seen only
/// across the basin, a block of cargo is stowed as boxes of about twenty-foot size,
/// each a painted box between its two dark end frames, with dark seams between
/// them: modelled ribs on every cargo container made each ship tens of thousands
/// of triangles, drawn again for shadows and the water reflection, for no visible
/// difference.
pub fn ship_container(group: &mut Node, c: CargoShape) {
    let along_z = c.d > c.w;
    let (length, depth) = if along_z { (c.d, c.w) } else { (c.w, c.d) };
    let mut body = Node::group("");
    let bays = (length / BOX_LENGTH).round().max(1.0);
    let rows = (depth / BOX_WIDTH).round().max(1.0);
    let (box_length, box_depth) = (length / bays, depth / rows);
    let gap = if bays * rows > 1.0 { STOW_GAP } else { 0.1 };
    let mut index = 0;
    for bay in 0..bays as u32 {
        for row in 0..rows as u32 {
            let color = stowed_paint(c.color, index);
            index += 1;
            let dark = scale_hex_color(color, 0.62);
            let x = -length / 2.0 + box_length * (f64::from(bay) + 0.5);
            let z = -depth / 2.0 + box_depth * (f64::from(row) + 0.5);
            put(
                &mut body,
                stowed_box(box_length - gap, c.h - 0.1, box_depth - gap, c.h, color),
                x,
                c.h / 2.0,
                z,
            );
            for s in [-1.0, 1.0] {
                put(
                    &mut body,
                    box_part(RAIL, c.h, box_depth - gap * 0.5, dark, 0.0),
                    x + s * (box_length / 2.0 - RAIL / 2.0 - gap * 0.25),
                    c.h / 2.0,
                    z,
                );
            }
        }
    }
    if along_z {
        body = rotated(body, 0.0, FRAC_PI_2, 0.0);
    }
    adopt_children(group, body);
}
