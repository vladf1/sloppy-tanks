//! The original's worn vehicle paint (crates/render's `vehicle_paint.wgsl`), baked into
//! the port's vertex colours as the gameplay camera sees it. The shader works per
//! pixel from data the livery writes per vertex (`tank_surfaces.rs`):
//!
//! - red and green: two edge channels, each `state + 0.04 + 0.92 t` between a pair of
//!   parallel plate borders (t 0 on the near border, 1 on the far one; the integer
//!   state is the near border's kind plus 3 × the far one's: 0 plain, 1 a convex edge,
//!   2 a recess). The shader finds the plate's width from the channel's screen
//!   gradient; the bake from its gradient over the triangle, which is the same thing
//!   in metres.
//! - blue: the paint's value code and coat (team paint or trim, marking, lamp);
//! - alpha: how low the vertex sits in the dusty band, soot, and chamfer strips;
//! - the wear tile (`armor-camo.webp` at the paint UVs): grey the grime field, alpha
//!   the chip field.
//!
//! The bevel highlight, plate borders, rubbed edges and recess grime live within a
//! band about ten centimetres wide along a plate's borders, which vertex colours over
//! a whole plate cannot hold: the bake first cuts each painted triangle along those
//! bands' inner lines (`split`), so a plate's colour ramps from its border to its
//! open middle as the shader's does. The shader's finer marks (rivets, seams, grain,
//! tread plate, scratches, individual chips, streaks and spatter) resolve only below
//! a few centimetres a pixel; the bake takes what the gameplay camera's pixel
//! (`BAKE_PIXEL`) keeps of each, and their average where a mark is a field of specks
//! (chips: the share of the wear tile's chip field under the spot's exposure).
//! Lighting terms (the paint's own fill and team rim) stay with Roblox's lighting.

use std::path::Path;

use glam::{DVec2, DVec3};

use crate::bake::srgb_to_linear;

/// Metres a pixel of the gameplay camera spans on a tank (34 m away, 21.5 degrees of
/// half field over 1080 rows): what the shader's pixel-size fades resolve at.
const BAKE_PIXEL: f64 = 0.025;

const EDGE_MARGIN: f64 = 0.04;
const EDGE_SPAN: f64 = 0.92;
const BEVEL_PIXELS: f64 = 4.5;
const BEVEL_MIN: f64 = 0.024;
const BEVEL_MAX: f64 = 0.12;
const BEVEL_ROLL: f64 = 0.45;
const PANEL_BORDER: f64 = 0.66;
const PANEL_REACH: f64 = 0.3;
const PANEL_MIN: f64 = 0.03;
const PANEL_MAX: f64 = 0.35;
const PANEL_PIXEL: [f64; 2] = [0.018, 0.045];
const CHIP_REACH: f64 = 0.09;
const RECESS_REACH: f64 = 0.12;
const CHIP_PIXEL: [f64; 2] = [0.012, 0.04];
const CHIP_PLATE: [f64; 2] = [0.05, 0.11];
const BEVEL_LIFT: f64 = 1.4;
const BEVEL_PALE: DVec3 = DVec3::new(0.03, 0.022, 0.018);
const BEVEL_TINT: f64 = 0.9;
const DUST: DVec3 = DVec3::new(0.12, 0.092, 0.06);
const DUST_LOCAL: f64 = 0.6;
const MUD: DVec3 = DVec3::new(0.075, 0.053, 0.034);
const DUST_STRENGTH: f64 = 0.82;
const MUD_STRENGTH: f64 = 0.7;
const GRIME: DVec3 = DVec3::new(0.34, 0.29, 0.24);
const GRIME_STRENGTH: f64 = 0.8;
const STREAK_PIXEL: [f64; 2] = [0.02, 0.045];
const STREAK_DARKEN: f64 = 0.3;
const DECK_DUST_FILM: f64 = 0.3;
const DECK_DUST_FAR: f64 = 0.16;
const TURRET_VALUE: [f64; 2] = [0.95, 1.1];
const DECK_DUST_DRIFT: f64 = 0.6;
const DECK_DUST_MIN_PLATE: f64 = 0.25;
const DECK_DUST_PIXEL: [f64; 2] = [0.012, 0.03];
const SPLASH_GRIME: f64 = 0.2;
const SPLASH_EDGE: f64 = 0.3;
const SPLASH_FEATHER: f64 = 0.1;
const DUST_FILM: f64 = 0.1;
const ROAD_FILM: f64 = 0.38;
const CHIP_EXPOSURE: f64 = 0.34;
const CHIP_CORNER: f64 = 0.42;
const CHIP_CORE: DVec3 = DVec3::new(0.028, 0.026, 0.024);
const CHIP_LIP: f64 = 0.045;
const CHIP_HIGH: f64 = 0.45;
const RUB_STRENGTH: f64 = 0.12;
const RUB_LIFT: f64 = 1.55;
const RUB_GREY: f64 = 0.3;
const RUB_PIXEL: [f64; 2] = [0.022, 0.05];
const MARKING: DVec3 = DVec3::new(0.6, 0.57, 0.5);
const MARKING_WEAR: f64 = 0.1;
const MARKING_WEAR_CLUSTER: f64 = 0.22;
const MARKING_DUST: f64 = 0.16;
const SOOT_ALPHA: f64 = 0.08;
const SOOT: DVec3 = DVec3::new(0.014, 0.012, 0.011);
const LIFT_SATURATION: f64 = 0.12;
/// `tank_surfaces.rs` `BARE_STEEL`, the chips' bright lip.
const BARE_STEEL: u32 = 0x6e6a63;

/// The means of the shader's value-noise fields over a hull, for terms that a vertex
/// cannot resolve: `smoothstep(0.45, 0.85, n)` (the chip clusters), `smoothstep(0.25,
/// 0.75, n)` (the markings' rubbed patches), `smoothstep(0.42, 0.58, n)` (rubbed
/// edges), the deck dust's patches and the rain streaks' cover.
const CHIP_CLUSTER_MEAN: f64 = 0.35;
const MARKING_CLUSTER_MEAN: f64 = 0.5;
const RUB_FIELD_MEAN: f64 = 0.5;
const LEDGE_PATCH_MEAN: f64 = 0.5;
const STREAK_MEAN: f64 = 0.1;

/// Pine Village's ground light (theme.rs `fill_ground`), which tints the dust in a
/// round; one export serves every map, and the village's is the meadows' brown.
const DUST_GROUND: u32 = 0x8c8c5e;

/// The wear tile's texels a vertex samples span at least this many metres: the
/// grime field's splashes and streaks, not its fine grain.
const TILE_TEXEL: f64 = 0.08;
/// `tank_surfaces.rs` `PAINT_UV_PER_METRE` (as metres per UV) and `PAINT_REPEAT`.
const METRES_PER_UV: f64 = 4.0;
const TILE_REPEAT: f64 = 1.1;

fn smoothstep(edge0: f64, edge1: f64, x: f64) -> f64 {
    let t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

fn mix(a: DVec3, b: DVec3, t: f64) -> DVec3 {
    a + (b - a) * t
}

fn luma(c: DVec3) -> f64 {
    c.dot(DVec3::new(0.2126, 0.7152, 0.0722))
}

fn hex_linear(hex: u32) -> DVec3 {
    DVec3::new(
        srgb_to_linear(((hex >> 16) & 255) as f64 / 255.0),
        srgb_to_linear(((hex >> 8) & 255) as f64 / 255.0),
        srgb_to_linear((hex & 255) as f64 / 255.0),
    )
}

/// How much of a fade from `pixel.0` to `pixel.1` metres a pixel the gameplay camera
/// still resolves.
fn resolved(pixel: [f64; 2]) -> f64 {
    1.0 - smoothstep(pixel[0], pixel[1], BAKE_PIXEL)
}

fn bevel_width() -> f64 {
    (BAKE_PIXEL * BEVEL_PIXELS).clamp(BEVEL_MIN, BEVEL_MAX)
}

/// The map's dust: `VEHICLE_DUST` taking `DUST_LOCAL` of its hue from the ground.
fn dust() -> DVec3 {
    let ground = hex_linear(DUST_GROUND);
    let local = ground * (luma(DUST) / luma(ground));
    mix(DUST, local, DUST_LOCAL)
}

/// The wear tile: its grime field (the raw grey) and chip field (alpha), as mips, and
/// the chip field's distribution for the share of a spot that chips.
pub struct Tile {
    levels: Vec<(usize, usize, Vec<[f64; 2]>)>,
    /// `chip_cdf[k]`: the share of texels whose chip field lies below k / 256.
    chip_cdf: Vec<f64>,
}

impl Tile {
    pub fn load(path: &Path) -> Option<Tile> {
        let image = image::open(path).ok()?.to_rgba8();
        let (w, h) = (image.width() as usize, image.height() as usize);
        // A data texture: its bytes are the values, with no sRGB decode.
        let base: Vec<[f64; 2]> = image
            .pixels()
            .map(|p| [p.0[0] as f64 / 255.0, p.0[3] as f64 / 255.0])
            .collect();
        let mut histogram = [0usize; 256];
        for p in image.pixels() {
            histogram[p.0[3] as usize] += 1;
        }
        let mut chip_cdf = Vec::with_capacity(257);
        let mut below = 0;
        for count in histogram {
            chip_cdf.push(below as f64 / (w * h) as f64);
            below += count;
        }
        chip_cdf.push(1.0);
        let mut levels = vec![(w, h, base)];
        while levels.last().unwrap().0 > 1 && levels.last().unwrap().1 > 1 {
            let (w, h, pixels) = levels.last().unwrap();
            let (nw, nh) = (w / 2, h / 2);
            let mut next = vec![[0.0; 2]; nw * nh];
            for y in 0..nh {
                for x in 0..nw {
                    for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                        let p = pixels[(y * 2 + dy) * w + x * 2 + dx];
                        next[y * nw + x][0] += p[0] / 4.0;
                        next[y * nw + x][1] += p[1] / 4.0;
                    }
                }
            }
            levels.push((nw, nh, next));
        }
        Some(Tile { levels, chip_cdf })
    }

    /// The grime field at paint UV `uv`, at a mip of `TILE_TEXEL` metres a texel.
    fn grime(&self, uv: DVec2) -> f64 {
        let size = self.levels[0].0 as f64;
        let texel = METRES_PER_UV / (TILE_REPEAT * size);
        let level =
            ((TILE_TEXEL / texel).max(1.0).log2().round() as usize).min(self.levels.len() - 1);
        let (w, h, pixels) = &self.levels[level];
        let t = uv * TILE_REPEAT;
        let x = ((t.x.rem_euclid(1.0) * *w as f64) as usize).min(w - 1);
        // The tile is sampled flipped, as images with flipY are.
        let y = (((1.0 - t.y.rem_euclid(1.0)) * *h as f64) as usize).min(h - 1);
        pixels[y * w + x][0]
    }

    /// The share of a spot whose chip field lies below `exposure`: what of it chips.
    fn below(&self, exposure: f64) -> f64 {
        let at = (exposure.clamp(0.0, 1.0) * 256.0).clamp(0.0, 256.0);
        let k = at.floor() as usize;
        if k >= 256 {
            return 1.0;
        }
        let f = at - k as f64;
        self.chip_cdf[k] * (1.0 - f) + self.chip_cdf[k + 1] * f
    }
}

/// One corner of a painted triangle: its place (metres), normal, paint UV, the
/// livery's vertex colour and alpha.
#[derive(Clone, Copy)]
pub struct Corner {
    pub position: DVec3,
    pub normal: DVec3,
    pub uv: DVec2,
    pub channels: DVec3,
    pub alpha: f64,
}

impl Corner {
    fn lerp(&self, other: &Corner, t: f64) -> Corner {
        Corner {
            position: self.position.lerp(other.position, t),
            normal: self.normal.lerp(other.normal, t),
            uv: self.uv.lerp(other.uv, t),
            channels: self.channels.lerp(other.channels, t),
            alpha: self.alpha + (other.alpha - self.alpha) * t,
        }
    }
}

/// An edge channel over one triangle: its border kinds, and its gradient in metres.
#[derive(Clone, Copy)]
struct Channel {
    index: usize,
    near: f64,
    far: f64,
    state: f64,
    /// The plate's width between the two borders, and the unit direction across it.
    width: f64,
    across: DVec3,
}

impl Channel {
    fn t(&self, corner: &Corner) -> f64 {
        ((corner.channels[self.index] - self.state - EDGE_MARGIN) / EDGE_SPAN).clamp(0.0, 1.0)
    }
}

/// The triangle's edge channels with a gradient (smooth surfaces hold 0.5 flat).
fn channels(tri: &[Corner; 3]) -> Vec<Channel> {
    let e1 = tri[1].position - tri[0].position;
    let e2 = tri[2].position - tri[0].position;
    let n = e1.cross(e2);
    let area = n.length_squared();
    if area < 1e-16 {
        return Vec::new();
    }
    let mut out = Vec::new();
    for index in 0..2 {
        let c = [0, 1, 2].map(|k| tri[k].channels[index]);
        let gradient = ((c[1] - c[0]) * e2.cross(n) + (c[2] - c[0]) * n.cross(e1)) / area;
        let g = gradient.length();
        if g < 1e-6 {
            continue;
        }
        let state = ((c[0] + c[1] + c[2]) / 3.0).floor();
        let far = (state / 3.0).floor();
        out.push(Channel {
            index,
            near: state - far * 3.0,
            far,
            state,
            width: EDGE_SPAN / g,
            across: gradient / g,
        });
    }
    out
}

/// Cuts `tri` where `level` crosses the affine `f` (its values at the corners).
pub(crate) fn cut(tri: [Corner; 3], f: [f64; 3], level: f64, out: &mut Vec<[Corner; 3]>) {
    let side = f.map(|v| v > level);
    if side[0] == side[1] && side[1] == side[2] {
        out.push(tri);
        return;
    }
    // The corner alone on its side, then the other two in winding order.
    let lone = (0..3)
        .find(|&k| side[k] != side[(k + 1) % 3] && side[k] != side[(k + 2) % 3])
        .unwrap();
    let (a, b, c) = (lone, (lone + 1) % 3, (lone + 2) % 3);
    let at = |i: usize, j: usize| {
        let t = ((level - f[i]) / (f[j] - f[i])).clamp(0.0, 1.0);
        tri[i].lerp(&tri[j], t)
    };
    let ab = at(a, b);
    let ac = at(a, c);
    out.push([tri[a], ab, ac]);
    out.push([ab, tri[b], tri[c]]);
    out.push([ab, tri[c], ac]);
}

/// A painted triangle cut along the inner lines of its border bands (the bevel,
/// chip and recess reach and the panel shading's), so vertex colours can ramp across
/// them.
pub fn split(tri: [Corner; 3]) -> Vec<[Corner; 3]> {
    let found = channels(&tri);
    let narrowest = found.iter().map(|c| c.width).fold(1e3, f64::min);
    let panel = (narrowest * PANEL_REACH).clamp(PANEL_MIN, PANEL_MAX);
    let mut pieces = vec![tri];
    for channel in &found {
        for (kind, from_far) in [(channel.near, false), (channel.far, true)] {
            let reach = if kind > 1.5 {
                vec![RECESS_REACH, panel]
            } else if kind > 0.5 {
                vec![bevel_width(), panel]
            } else {
                continue;
            };
            for (n, &level) in reach.iter().enumerate() {
                if n > 0 && (level - reach[0]).abs() < 0.03 {
                    continue;
                }
                if level * 2.0 >= channel.width {
                    continue;
                }
                let mut next = Vec::with_capacity(pieces.len() + 2);
                for piece in pieces {
                    let f = piece.map(|corner| {
                        let t = channel.t(&corner);
                        (if from_far { 1.0 - t } else { t }) * channel.width
                    });
                    cut(piece, f, level, &mut next);
                }
                pieces = next;
            }
        }
    }
    pieces
}

/// What the edge channels say about one point: the shader's `VehicleEdges`.
#[derive(Default)]
struct Edges {
    near_edge: f64,
    corner: f64,
    bevel: f64,
    recess: f64,
    roll: DVec3,
    nearest: f64,
    narrowest: f64,
}

fn edges(found: &[Channel], corner: &Corner) -> Edges {
    let mut e = Edges {
        nearest: 1e3,
        narrowest: 1e3,
        ..Edges::default()
    };
    let width = bevel_width();
    for channel in found {
        e.narrowest = e.narrowest.min(channel.width);
        let t = channel.t(corner);
        for (kind, distance, outward) in [
            (channel.near, t * channel.width, -channel.across),
            (channel.far, (1.0 - t) * channel.width, channel.across),
        ] {
            if kind > 0.5 {
                e.nearest = e.nearest.min(distance);
            }
            if kind > 1.5 {
                e.recess = e.recess.max(1.0 - smoothstep(0.0, RECESS_REACH, distance));
            } else if kind > 0.5 {
                let band = 1.0 - smoothstep(0.0, width, distance);
                e.bevel = e.bevel.max(band);
                e.roll += outward * band;
                let near = 1.0 - smoothstep(0.0, CHIP_REACH, distance);
                e.corner = e.corner.max(e.near_edge.min(near));
                e.near_edge = e.near_edge.max(near);
            }
        }
    }
    e
}

/// The livery's team paint for one material (linear, as a round shows it), which
/// its markings flake through to.
pub struct Livery {
    pub paint: DVec3,
}

/// `vehicle_dirt`: streaks, thrown dust and mud, road film and settled deck dust over
/// `color`, with their fields at their means. Returns the colour and the dirt cover.
#[allow(clippy::too_many_arguments)]
fn dirt(
    color: DVec3,
    n_y: f64,
    low: f64,
    grime: f64,
    recess_edge: f64,
    recess: f64,
    narrowest: f64,
    chamfer: f64,
    bevel: f64,
    hull_deck: f64,
) -> (DVec3, f64) {
    let deck = smoothstep(0.55, 0.8, n_y);
    let upright = 1.0 - smoothstep(0.3, 0.6, n_y.abs());
    let streak = STREAK_MEAN * upright * resolved(STREAK_PIXEL);
    let mut color = mix(
        color,
        color * GRIME,
        streak * STREAK_DARKEN / (1.0 - GRIME.y),
    );
    let ledge = smoothstep(0.55, 0.85, n_y) * smoothstep(0.3, 0.7, low);
    let line = low + (grime - 0.5) * SPLASH_GRIME;
    let caked = smoothstep(
        SPLASH_EDGE - SPLASH_FEATHER,
        SPLASH_EDGE + SPLASH_FEATHER,
        line,
    );
    let band = (caked * (0.82 + 0.18 * smoothstep(0.5, 0.8, line)) * (0.4 + 0.6 * upright))
        .max(smoothstep(-0.05, 0.2, line) * DUST_FILM);
    let drifted = recess_edge * smoothstep(0.08, 0.5, low) * (0.6 + 0.8 * grime);
    let ledge_dust =
        ledge * (0.08 + 0.5 * smoothstep(0.45, 0.65, LEDGE_PATCH_MEAN * 0.7 + grime * 0.3));
    let dusty = band.max(drifted).max(ledge_dust).clamp(0.0, 1.0) * DUST_STRENGTH;
    let muddy = smoothstep(0.74, 0.94, low + (grime - 0.5) * 0.3) * MUD_STRENGTH;
    let dust = dust();
    color = mix(color, dust * (0.8 + 0.4 * grime), dusty);
    color = mix(color, MUD, muddy);
    let road = smoothstep(0.05, 0.65, low) * ROAD_FILM * upright;
    color = mix(color, dust * (0.75 + 0.35 * grime), road);
    let broad = smoothstep(DECK_DUST_MIN_PLATE, DECK_DUST_MIN_PLATE * 2.0, narrowest);
    let near = resolved(DECK_DUST_PIXEL);
    let film = DECK_DUST_FILM * broad * near * (0.7 + 0.3 * hull_deck)
        + DECK_DUST_FAR * hull_deck * (1.0 - near);
    let sand = 0.5 * 0.7 + grime * 0.3;
    let settled = deck
        * (1.0 - chamfer)
        * (1.0 - bevel)
        * (film * (0.7 + 0.3 * sand) + DECK_DUST_DRIFT * recess * (0.55 + 0.45 * sand));
    color = mix(color, dust * (0.95 + 0.3 * grime), settled);
    (color, dusty.max(muddy).max(settled * 0.8).max(road))
}

/// The worn paint at `corner` of a triangle cut from `source` (whose edge channels'
/// gradients it reads), its clean colour `base` (the team paint or trim at the plate's
/// value, from the blue code), and the normal Roblox should light it by (rolled over
/// bevels, as the shader rolls it). Lamp lenses keep `base`.
pub fn shade(
    source: &[Corner; 3],
    corner: &Corner,
    base: DVec3,
    livery: &Livery,
    tile: Option<&Tile>,
) -> (DVec3, DVec3) {
    let found = channels(source);
    let e = edges(&found, corner);
    let code_full = corner.channels.z;
    let coat = code_full.floor();
    let normal = corner.normal.normalize_or_zero();
    if coat > 1.5 {
        return (base, normal);
    }
    let code = code_full - coat;
    let team = if code >= 0.5 { 1.0 } else { 0.0 };
    let value = (code - 0.5 * team) * 2.0 * crate::bake::VALUE_RANGE;
    let alpha = corner.alpha;
    let chamfer = if alpha >= 0.51 { 1.0 } else { 0.0 };
    let alpha_rest = alpha - 0.2 - 0.4 * chamfer;
    let low = (alpha_rest / 0.3).clamp(0.0, 1.0);
    let soot = (-alpha_rest / SOOT_ALPHA).clamp(0.0, 1.0);
    let (grime, below) = match tile {
        Some(tile) => (
            tile.grime(corner.uv),
            Box::new(|x: f64| tile.below(x)) as Box<dyn Fn(f64) -> f64>,
        ),
        None => (
            0.5,
            Box::new(|x: f64| x.clamp(0.0, 1.0)) as Box<dyn Fn(f64) -> f64>,
        ),
    };
    let hull_deck = 1.0 - smoothstep(TURRET_VALUE[0], TURRET_VALUE[1], value);
    let steel = hex_linear(BARE_STEEL);

    if coat > 0.5 {
        // A marking: stencil white flaking to the paint under it, under the dust.
        let exposure = MARKING_WEAR + MARKING_WEAR_CLUSTER * MARKING_CLUSTER_MEAN;
        let resolved_now = resolved(CHIP_PIXEL);
        let flaked = exposure * 0.5 * (1.0 - resolved_now) + below(exposure) * resolved_now;
        let white = MARKING * value * (0.9 + 0.2 * grime);
        let mut color = mix(white, livery.paint * value, flaked);
        color = mix(color, dust(), MARKING_DUST * (0.6 + 0.8 * grime));
        let marking_deck = hull_deck;
        let (weathered, _) = dirt(
            color,
            normal.y,
            low,
            grime,
            0.0,
            0.0,
            e.narrowest,
            0.0,
            0.0,
            marking_deck,
        );
        let color = mix(weathered, SOOT * (0.7 + 0.6 * grime), soot * 0.85);
        return (color, normal);
    }

    let lift = 1.0 + LIFT_SATURATION * (value - 1.0).max(0.0) * team;
    let lit_base = DVec3::splat(luma(base)) + (base - DVec3::splat(luma(base))) * lift;
    let base = lit_base.max(DVec3::ZERO);
    let bevel = e.bevel * (1.0 - chamfer);
    let rolled = (normal + e.roll * (1.0 - chamfer) * BEVEL_ROLL).normalize_or(normal);
    // Each plate darker along its borders.
    let panel_reach = (e.narrowest * PANEL_REACH).clamp(PANEL_MIN, PANEL_MAX);
    let panel = 1.0
        + (PANEL_BORDER + (1.0 - PANEL_BORDER) * smoothstep(0.0, panel_reach, e.nearest) - 1.0)
            * resolved(PANEL_PIXEL);
    let mut color = base * panel;
    // Rubbed edges: a lighter band on each bevel and chamfer strip (the gameplay camera
    // resolves no sunlit edge highlight, `VEHICLE_BEVEL_LIT_PIXEL_*`).
    let lifted = color * BEVEL_LIFT + BEVEL_PALE;
    color = mix(color, lifted, bevel.max(chamfer * 0.45) * BEVEL_TINT);
    let rub_plate = smoothstep(CHIP_PLATE[0], CHIP_PLATE[1], e.narrowest);
    let rub = e.near_edge
        * e.near_edge
        * RUB_FIELD_MEAN
        * resolved(RUB_PIXEL)
        * rub_plate
        * (1.0 - chamfer)
        * RUB_STRENGTH;
    let grey = DVec3::splat(luma(color));
    color = mix(
        color,
        mix(color, grey, RUB_GREY) * RUB_LIFT + BEVEL_PALE * 0.5,
        rub,
    );
    // Grime in recesses.
    let recess = (e.recess * (0.75 + (0.5 - grime) * 0.9)).clamp(0.0, 1.0);
    color = mix(color, color * GRIME, recess * GRIME_STRENGTH);
    let (weathered, dirt) = dirt(
        color,
        normal.y,
        low,
        grime,
        e.recess,
        recess,
        e.narrowest,
        chamfer,
        bevel,
        hull_deck,
    );
    color = weathered;
    // Chips to bare steel along convex edges: the share of the spot the chip field
    // exposes, with its bright lip.
    let plate = smoothstep(CHIP_PLATE[0], CHIP_PLATE[1], e.narrowest);
    let low_wear = CHIP_HIGH + (1.0 - CHIP_HIGH) * smoothstep(0.0, 0.7, low);
    let rubbed = CHIP_CLUSTER_MEAN;
    let edge_wear = (e.near_edge * e.near_edge * CHIP_EXPOSURE * (0.12 + 1.3 * rubbed)
        + e.corner * CHIP_CORNER * (0.45 + 0.8 * rubbed))
        * low_wear;
    let exposure = (edge_wear + low * 0.04) * (1.0 - dirt * 0.6) * resolved(CHIP_PIXEL) * plate;
    let chip = below(exposure);
    let chip_lip = (below(exposure + CHIP_LIP) - chip) * smoothstep(0.0, 0.05, exposure);
    color = mix(color, steel * (0.85 + 0.4 * grime), chip_lip * 0.85);
    color = mix(color, CHIP_CORE * (0.8 + 0.5 * grime), chip);
    color = mix(color, SOOT * (0.7 + 0.6 * grime), soot * 0.9);
    (color, rolled)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn corner(position: DVec3, r: f64) -> Corner {
        Corner {
            position,
            normal: DVec3::Y,
            uv: DVec2::ZERO,
            channels: DVec3::new(r, 0.5, 0.75),
            alpha: 0.2,
        }
    }

    /// A deck plate 1 m wide between a convex edge (x = 0) and a plain border (x = 1).
    fn plate() -> [Corner; 3] {
        // state 1 (near convex, far plain); t runs 0..1 over x 0..1.
        let c = |x: f64| 1.0 + EDGE_MARGIN + EDGE_SPAN * x;
        [
            corner(DVec3::new(0.0, 0.0, 0.0), c(0.0)),
            corner(DVec3::new(0.0, 0.0, -1.0), c(0.0)),
            corner(DVec3::new(1.0, 0.0, 0.0), c(1.0)),
        ]
    }

    #[test]
    fn a_plate_is_cut_along_its_edge_band() {
        let pieces = split(plate());
        assert!(pieces.len() > 1);
        // Some cut corner lies on the bevel band's inner line.
        let width = bevel_width();
        assert!(
            pieces
                .iter()
                .flatten()
                .any(|c| (c.position.x - width).abs() < 1e-9)
        );
        let area: f64 = pieces
            .iter()
            .map(|t| {
                (t[1].position - t[0].position)
                    .cross(t[2].position - t[0].position)
                    .length()
                    / 2.0
            })
            .sum();
        assert!((area - 0.5).abs() < 1e-9, "the cuts keep the area: {area}");
    }

    #[test]
    fn convex_edges_lighten_and_open_plates_keep_their_paint() {
        let source = plate();
        let livery = Livery {
            paint: DVec3::new(0.05, 0.1, 0.3),
        };
        let base = DVec3::new(0.05, 0.1, 0.3);
        let at = |x: f64| {
            let mut c = source[0].lerp(&source[2], x);
            c.position.z = -0.3;
            shade(&source, &c, base, &livery, None).0
        };
        let edge = at(0.0);
        let middle = at(0.5);
        assert!(luma(edge) > luma(middle) * 1.05, "{edge} vs {middle}");
        assert!((luma(middle) - luma(base)).abs() < luma(base) * 0.1);
    }

    #[test]
    fn the_lower_hull_takes_the_dust() {
        let source = plate();
        let livery = Livery {
            paint: DVec3::new(0.05, 0.1, 0.3),
        };
        let base = DVec3::new(0.05, 0.1, 0.3);
        let mut c = source[0].lerp(&source[2], 0.5);
        c.normal = DVec3::X;
        let clean = shade(&source, &c, base, &livery, None).0;
        c.alpha = 0.2 + 0.3 * 0.7;
        let dusty = shade(&source, &c, base, &livery, None).0;
        // Dust is warm: red over blue, where the clean paint is blue.
        assert!(clean.z > clean.x);
        assert!(dusty.x > dusty.z * 0.9, "{dusty}");
    }
}
