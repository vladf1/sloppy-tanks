//! Port of `quarry-soil.ts` (and its worker): the baked 2048² work-yard soil of
//! Dusty Dig. Pure and deterministic: any row split produces the same pixels, so
//! the page can bake it in bands (workers, or slices between frames) and the
//! result is independent of the split.
//!
//! The bake is heavy (4.2 M pixels), so callers that must keep the menu responsive
//! bake [`bake_quarry_soil`] in bands.

use std::sync::OnceLock;

use crate::geometry::math::{lerp, smoothstep};
use crate::sim::arena::spawn_positions;
use crate::sim::kinds::{CoverKind, Team};
use crate::sim::math::{Random, Vec2};
use crate::sim::model_data::ARENA;
use crate::sim::quarry_layout::quarry_layout;

use super::quarry_terrain::QUARRY_BANK_TOP;

/// Side of the square quarry terrain and soil bake, in metres.
pub const QUARRY_TERRAIN_EXTENT: f64 = 210.0;
/// Side of the soil bake, in pixels (about 10 cm per pixel).
pub const QUARRY_SOIL_SIZE: usize = 2048;
/// Side of the sand accumulation grid (about 2 m per cell).
pub const ACCUM_CELLS: usize = 105;
const EXTENT: f64 = QUARRY_TERRAIN_EXTENT;

/// The 256² value-noise table (seeded, stored as f32 like the Float32Array).
pub(super) fn soil_noise() -> &'static [f32] {
    static NOISE: OnceLock<Vec<f32>> = OnceLock::new();
    NOISE.get_or_init(|| {
        let mut seed = Random::new(38012.0);
        (0..256 * 256).map(|_| seed.next() as f32).collect()
    })
}

/// Smooth deterministic value noise along one row, where z holds still: the two columns of the lattice about
/// the last point, already blended to the row, serve every pixel of their cell.
pub(super) struct RowNoise<'a> {
    table: &'a [f32],
    row: usize,
    blend: f64,
    cell: f64,
    left: f64,
    right: f64,
}

impl<'a> RowNoise<'a> {
    pub(super) fn new(table: &'a [f32], z: f64) -> Self {
        let row = z.floor();
        let f = z - row;
        Self {
            table,
            row: (row as i64 & 255) as usize,
            blend: f * f * (3.0 - 2.0 * f),
            cell: f64::NAN,
            left: 0.0,
            right: 0.0,
        }
    }

    fn enter(&mut self, cell: f64) {
        let column = |cell: f64| {
            let a = (cell as i64 & 255) as usize;
            let below = (self.row + 1) & 255;
            lerp(
                f64::from(self.table[a + self.row * 256]),
                f64::from(self.table[a + below * 256]),
                self.blend,
            )
        };
        (self.left, self.right) = (column(cell), column(cell + 1.0));
        self.cell = cell;
    }

    /// The noise at `x` on the row.
    #[inline(always)]
    pub(super) fn at(&mut self, x: f64) -> f64 {
        let cell = x.floor();
        if cell != self.cell {
            self.enter(cell);
        }
        let f = x - cell;
        self.left + (self.right - self.left) * (f * f * (3.0 - 2.0 * f))
    }
}

/// The length of (a, b): the bake's distances need none of `js_hypot2`'s care.
#[inline(always)]
pub(super) fn length(a: f64, b: f64) -> f64 {
    (a * a + b * b).sqrt()
}

/// A bell curve, 1 at zero, and zero once it is too low to show in a byte.
#[inline(always)]
fn bell(x: f64) -> f64 {
    let square = x * x;
    if square > 18.0 { 0.0 } else { (-square).exp() }
}

/// Move `soil` toward a colour by `amount` (0..1).
#[inline(always)]
fn toward(soil: &mut [f64; 3], colour: [f64; 3], amount: f64) {
    if amount != 0.0 {
        for (soil, colour) in soil.iter_mut().zip(colour) {
            *soil += (colour - *soil) * amount;
        }
    }
}

fn sample_accum(grid: &[f32], x: f64, z: f64) -> f64 {
    let cell = EXTENT / (ACCUM_CELLS - 1) as f64;
    let limit = ACCUM_CELLS as f64 - 1.001;
    let fx = 0.0f64.max(limit.min((x + EXTENT / 2.0) / cell));
    let fz = 0.0f64.max(limit.min((z + EXTENT / 2.0) / cell));
    let i = fx.floor();
    let j = fz.floor();
    let u = fx - i;
    let v = fz - j;
    let (i, j) = (i as usize, j as usize);
    let at = |i: usize, j: usize| f64::from(grid[j * ACCUM_CELLS + i]);
    at(i, j) * (1.0 - u) * (1.0 - v)
        + at(i + 1, j) * u * (1.0 - v)
        + at(i, j + 1) * (1.0 - u) * v
        + at(i + 1, j + 1) * u * v
}

/// Rock covers' footprints as rounded rectangles: centre x/z, half width and
/// depth, corner radius. The rocks are indestructible, so the shade and stone
/// baked round their feet never outlive them.
pub(super) fn rock_footprints() -> &'static [[f64; 5]] {
    static ROCKS: OnceLock<Vec<[f64; 5]>> = OnceLock::new();
    ROCKS.get_or_init(|| {
        quarry_layout()
            .into_iter()
            .filter(|cover| cover.kind == CoverKind::Rock)
            .map(|c| [c.x, c.z, c.w / 2.0, c.d / 2.0, c.w.min(c.d) * 0.3])
            .collect()
    })
}

/// How far the shade pooled at a rock's foot and the stones it sheds reach from
/// its footprint, metres.
const ROCK_CONTACT_REACH: f64 = 2.4;
const ROCK_SHED_REACH: f64 = 3.6;
/// The sun's bearing across the floor (`theme_look`'s quarry sun, toward it):
/// the foot shade pools on the side turned from it.
const SUN_BEARING: [f64; 2] = [-0.865, 0.502];
/// How far the foot shade leans away from the sun, metres.
const CONTACT_LEAN: f64 = 1.1;
/// How far a rock's lee drift trails downwind (+x), metres.
const LEE_TAIL: f64 = 3.2;
/// Rows a rock's lee drift and leaning shade can reach beyond its footprint.
const ROCK_ROW_REACH: f64 = ROCK_SHED_REACH + CONTACT_LEAN;

/// The rocks whose footprints come within `reach` of the row at `z`: most rows
/// meet none, so the per-pixel distance below rarely has anything to test.
pub(super) fn rocks_near_row(z: f64, reach: f64) -> Vec<[f64; 5]> {
    rock_footprints()
        .iter()
        .filter(|&&[_, cz, _, half_d, _]| (z - cz).abs() < half_d + reach)
        .copied()
        .collect()
}

/// Distance (metres) from x/z to the nearest of `rocks`' footprint edges,
/// negative inside, capped at `reach`.
pub(super) fn rock_distance(rocks: &[[f64; 5]], x: f64, z: f64, reach: f64) -> f64 {
    let mut best = reach;
    for &[cx, cz, half_w, half_d, round] in rocks {
        let qx = (x - cx).abs() - (half_w - round);
        if qx > best + round {
            continue;
        }
        let qz = (z - cz).abs() - (half_d - round);
        let d = length(qx.max(0.0), qz.max(0.0)) + qx.max(qz).min(0.0) - round;
        best = best.min(d);
    }
    best
}

/// The machines parked on the apron: centre x/z and half extents, metres
/// (the excavator, the haul truck, the drill rig and the wheel loader). The
/// ground they stand on is trodden dark, oil-stained and littered with spill.
const MACHINE_SPOTS: [(f64, f64, f64, f64); 4] = [
    (-24.0, -68.0, 5.0, 4.0),
    (69.0, 18.0, 4.0, 6.5),
    (9.0, 70.2, 4.0, 2.6),
    (-70.6, 29.5, 4.4, 2.8),
];

/// How much a machine's stand marks the ground at (x, z), 0..1: strongest
/// under it, fading out a couple of metres past its footprint.
fn machine_stand(x: f64, z: f64) -> f64 {
    MACHINE_SPOTS
        .iter()
        .map(|&(cx, cz, half_w, half_d)| {
            let d = length((x - cx) / (half_w + 2.0), (z - cz) / (half_d + 2.0));
            1.0 - smoothstep(d, 0.45, 1.0)
        })
        .fold(0.0, f64::max)
}

/// Radius of a spawn pad's hardstand (`SPAWN_PAD_RADIUS`), and how far
/// the ground trodden round it reaches past that, metres.
const PAD_RADIUS: f64 = 2.6;
const PAD_APRON: f64 = 3.2;

/// How the ground round the nearest spawn pad is marked at (x, z): (contact,
/// apron), each 0..1. A shade hugs the slab's edge so the pad sits in the ground,
/// and the tracks of every tank that has rolled off it tread a darker, gravelly
/// apron round it. `pads` are one team's spawn positions (the other's mirror them).
fn spawn_pad_ground(x: f64, z: f64, pads: &[Vec2; 5]) -> (f64, f64) {
    let across = x.abs() - pads[0].x.abs();
    if across.abs() > PAD_RADIUS + PAD_APRON {
        return (0.0, 0.0);
    }
    let along = pads
        .iter()
        .map(|pad| (z - pad.z).abs())
        .fold(f64::INFINITY, f64::min);
    let edge = length(across, along) - PAD_RADIUS;
    if edge > PAD_APRON {
        return (0.0, 0.0);
    }
    let contact = smoothstep(edge, -0.15, 0.05) * (1.0 - smoothstep(edge, 0.05, 0.7));
    let apron = 1.0 - smoothstep(edge, 0.3, PAD_APRON);
    (contact, apron)
}

/// Distance of the apron's haul road from the arena's centre lines, metres.
const HAUL_RING: f64 = 71.6;
/// The haul road's ruts either side of its middle: two lanes of dual-wheel tracks, metres.
const HAUL_RING_RUTS: [f64; 2] = [1.1, 3.4];

/// Blast patterns set out on the open floor: centre x/z, turn (radians), rows
/// and columns of holes. Mirrored like the layout, clear of cover and roads.
pub(super) const BLAST_PATTERNS: [(f64, f64, f64, usize, usize); 2] =
    [(9.0, -19.0, 0.25, 3, 4), (-9.0, 19.0, 0.25, 3, 4)];
/// Spacing of a pattern's holes, metres. The holes and their cuttings are drawn with
/// the floor's detail (`quarry_ground_detail.rs`).
pub(super) const BLAST_SPACING: f64 = 3.0;

/// Distance (metres) from x/z to the centre line of the nearer haul road: the rounded
/// loop, or the east/west crossing, whose wander's sine at `x` is `crossing`.
pub(super) fn road_distance(x: f64, z: f64, crossing: f64) -> f64 {
    let qx = x.abs() - 39.0;
    let qz = z.abs() - 39.0;
    let loop_distance = (length(qx.max(0.0), qz.max(0.0)) + qx.max(qz).min(0.0) - 12.0).abs();
    loop_distance.min((z - crossing * 1.6).abs())
}

/// Half width of a tyre rut's pressed trough, and how far out from a rut's
/// centre the sand it pushed aside crests, metres.
const RUT_HALF: f64 = 0.2;
const RUT_BERM: f64 = 0.4;

/// A tyre rut `offset` metres from its centre line: (trough, berm), each 0..1.
/// The wheel presses a trough and shoves the loose sand into a low, paler ridge
/// along each side of it, so a rut reads by its lit lips as well as its shade.
fn rut_profile(offset: f64) -> (f64, f64) {
    let trough = bell(offset / RUT_HALF);
    let berm = bell((offset.abs() - RUT_BERM) / 0.13) * (1.0 - trough);
    (trough, berm)
}

/// How fresh a rut is along its length on a row, 0.2..1: recent passes cut
/// deep, older ones have half filled with blown sand.
struct RutAge<'a> {
    field: RowNoise<'a>,
    salt: f64,
}

impl<'a> RutAge<'a> {
    fn new(table: &'a [f32], z: f64, salt: f64) -> Self {
        Self {
            field: RowNoise::new(table, z * 0.045 - salt * 0.7),
            salt,
        }
    }

    fn at(&mut self, x: f64) -> f64 {
        0.2 + 0.8 * smoothstep(self.field.at(x * 0.045 + self.salt), 0.3, 0.7)
    }
}

/// Half width of a haul road's wheel path: the band every truck's dual wheels
/// wear dark and smooth, metres.
const WHEEL_PATH_HALF: f64 = 0.55;
/// How many times wider a wheel path spreads where traffic turns and bunches
/// (the loop's corners, the crossing's junctions).
const WHEEL_PATH_SPREAD: f64 = 0.75;

/// One of a haul road's wheel paths along a row: how fresh it is and how its braided
/// tyre lines wander.
struct WheelPath<'a> {
    age: RutAge<'a>,
    drifts: [RowNoise<'a>; 3],
    salt: f64,
}

impl<'a> WheelPath<'a> {
    fn new(table: &'a [f32], z: f64, salt: f64) -> Self {
        Self {
            age: RutAge::new(table, z, salt),
            drifts: [0.0, 1.0, 2.0].map(|k| RowNoise::new(table, z * 0.05 - salt - k * 3.1)),
            salt,
        }
    }

    /// The path `offset` metres from its centre: (band, treads), each 0..1 and as fresh
    /// as the path. The band is the darker, compacted strip; inside it the latest passes
    /// press a few braided tyre lines that wander a little against each other, so the
    /// path has direction close up without combing the whole road.
    fn at(&mut self, x: f64, offset: f64, spread: f64) -> (f64, f64) {
        let half = WHEEL_PATH_HALF * (1.0 + spread * WHEEL_PATH_SPREAD);
        let band = bell((offset / half).powi(3));
        if band == 0.0 {
            return (0.0, 0.0);
        }
        let mut treads: f64 = 0.0;
        for (k, drift) in (0..3).map(f64::from).zip(&mut self.drifts) {
            let drift = (drift.at(x * 0.05 + self.salt + k * 5.3) - 0.5) * half * 1.4;
            treads = treads.max(bell((offset - drift) / 0.12) * (1.0 - k * 0.22));
        }
        let age = self.age.at(x);
        (band * age, treads * band.sqrt() * age)
    }
}

/// Where haul traffic turns and bunches at (x, z), 0..1: round the loop's four
/// corners and where the crossing meets it, the paths spread and wear deepest.
fn traffic_bunching(x: f64, z: f64) -> f64 {
    let corner = smoothstep(x.abs(), 36.0, 46.0) * smoothstep(z.abs(), 36.0, 46.0);
    let junction = bell(length(x.abs() - 51.0, z) / 9.487);
    corner.max(junction)
}

/// Loader tyre tracks across the open floor at (x, z): two wandering paths,
/// each a pair of ruts 1.9 m apart, as (trough, berm) with a pressed tread.
/// `along_x` holds the sines and cosines of the two paths that curve along x (the
/// first and third), `along_z` the one that curves along z.
fn loader_tracks(
    ages: &mut [RutAge; 3],
    x: f64,
    z: f64,
    along_x: [(f64, f64); 2],
    along_z: (f64, f64),
) -> (f64, f64) {
    let [(sin_a, cos_a), (sin_c, cos_c)] = along_x;
    let (sin_b, cos_b) = along_z;
    // Each path is a gentle curve across the yard: the point's offset from it
    // over the curve's local stretch approximates the distance.
    let paths = [
        (
            z - (14.0 * sin_a + 0.22 * x - 6.0),
            14.0 * 0.043 * cos_a + 0.22,
            1.0,
        ),
        (
            x - (17.0 * sin_b - 0.18 * z + 9.0),
            17.0 * 0.037 * cos_b - 0.18,
            1.0,
        ),
        (
            z - (11.0 * sin_c - 0.3 * x + 28.0),
            11.0 * 0.051 * cos_c - 0.3,
            0.7,
        ),
    ];
    // The tread is only pressed where a rut runs.
    let mut tread = None;
    paths
        .into_iter()
        .enumerate()
        .map(|(k, (offset, slope, strength))| {
            let across = offset / (1.0 + slope * slope).sqrt();
            if (across.abs() - 0.95).abs() > RUT_BERM + 0.4 {
                return (0.0, 0.0);
            }
            let tread = *tread.get_or_insert_with(|| 0.75 + 0.25 * ((x + z) * 7.0).sin());
            let (trough, berm) = rut_profile(across.abs() - 0.95);
            let age = ages[k].at(x) * strength;
            (trough * tread * age, berm * age)
        })
        .fold((0.0, 0.0), |a, b| (a.0.max(b.0), a.1.max(b.1)))
}

/// Random bits for a pixel's grain and pebbles, a pure function of the pixel.
fn pixel_bits(col: usize, row: usize) -> u32 {
    let mut h = (col as u32).wrapping_mul(0x9e37_79b1) ^ (row as u32).wrapping_mul(0x85eb_ca77);
    h ^= h >> 15;
    h = h.wrapping_mul(0x2c1b_3c6d);
    h ^= h >> 12;
    h = h.wrapping_mul(0x297a_2d39);
    h ^= h >> 15;
    h
}

/// The same as a number in [0, 1).
fn pixel_hash(col: usize, row: usize) -> f64 {
    f64::from(pixel_bits(col, row)) / 4_294_967_296.0
}

/// The hue every soil value takes (sRGB, luma 1): the red-orange sand of the
/// Colorado Plateau's sandstone country rather than bleached buff.
const SOIL_HUE: [f64; 3] = [1.25, 0.94, 0.93];
/// How much of its luma a soil value keeps in that hue: the dusty sand stays paler
/// than the red buttes, so dark red tanks and drums still stand out on it.
const SOIL_VALUE: f64 = 0.88;
/// How much of each zone's own tint survives (the road's grey, the spoil's red),
/// so the floor still zones by colour as well as by value.
const SOIL_ZONE_TINT: f64 = 0.3;

/// How much of the graded roads and gravel beds shows its grey crushed stone
/// rather than taking the sand's hue, so they still zone apart from the sand.
const SOIL_GREY_KEEP: f64 = 0.95;
/// That stone's hue (sRGB, luma 1). Half-covered ground blends from the sand straight to
/// it: blending to the ground's own buff instead turned the roads' edges yellow.
const SOIL_STONE_HUE: [f64; 3] = [1.084, 0.9755, 0.993];

/// The floor's colours, laid out above as buff zones, recast in the hue of
/// red desert sand: each zone keeps its value and part of its own tint, and
/// `grey` (0..1, the crushed-stone roads and gravel) takes that much of the stone's
/// hue.
fn arizona_soil([r, g, b]: [f64; 3], grey: f64) -> [f64; 3] {
    let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b;
    let value = luma * SOIL_VALUE;
    let keep = grey.clamp(0.0, 1.0) * SOIL_GREY_KEEP;
    let channel = |own: f64, hue: f64, stone: f64| {
        let recast = value * hue + (own - luma) * SOIL_ZONE_TINT;
        recast + (luma * stone - recast) * keep
    };
    [
        channel(r, SOIL_HUE[0], SOIL_STONE_HUE[0]),
        channel(g, SOIL_HUE[1], SOIL_STONE_HUE[1]),
        channel(b, SOIL_HUE[2], SOIL_STONE_HUE[2]),
    ]
}

/// `Uint8ClampedArray` element assignment (ECMAScript ToUint8Clamp): round half to
/// even, then clamp; the saturating cast clamps to 0..=255 and maps NaN to 0.
fn to_uint8_clamp(value: f64) -> u8 {
    value.round_ties_even() as u8
}

/// `bakeQuarrySoil(accum, start, end)`: sRGBA rows `[start, end)` of the soil.
/// Every pixel is worked out from its own place alone, so bands need nothing from the
/// rows before them. Alpha carries how gritty the soil is (128 fine
/// sand ... 255 loose gravel) for the world-space detail shader; it never blends.
pub fn bake_quarry_soil(accum: &[f32], start: usize, end: usize) -> Vec<u8> {
    let mut pixels = vec![0; (end - start) * QUARRY_SOIL_SIZE * 4];
    write_quarry_soil(accum, start, &mut pixels);
    pixels
}

/// Fill whole rows of soil, starting at `start`.
pub(super) fn write_quarry_soil(accum: &[f32], start: usize, pixels: &mut [u8]) {
    let size = QUARRY_SOIL_SIZE;
    assert!(pixels.len().is_multiple_of(size * 4));
    let table = soil_noise();
    let columns = SoilColumns::new();
    for (row, out) in (start..).zip(pixels.chunks_exact_mut(size * 4)) {
        let z = (row as f64 / (size - 1) as f64 - 0.5) * EXTENT;
        bake_row(accum, table, &columns, row, z, out);
    }
}

/// World x across the soil's pixel columns.
fn column_x(col: usize) -> f64 {
    (col as f64 / (QUARRY_SOIL_SIZE - 1) as f64 - 0.5) * EXTENT
}

/// The terms of a pixel that depend on its column alone, worked out once per bake
/// rather than for every row: in Wasm each sine is a call into software libm.
struct SoilColumns {
    x: Vec<f64>,
    /// The sand warp's sine along x.
    warp: Vec<f64>,
    /// Sines and cosines of the three waves that also turn with z: the two drift bands'
    /// and the apron road's ([`turned_sine`]).
    waves: Vec<[(f64, f64); 3]>,
    /// The crossing road's wander.
    crossing: Vec<f64>,
    /// The apron haul road's wander.
    haul: Vec<f64>,
    /// The two loader paths that curve along x: their sines and cosines.
    loader: Vec<[(f64, f64); 2]>,
}

impl SoilColumns {
    fn new() -> Self {
        let x: Vec<f64> = (0..QUARRY_SOIL_SIZE).map(column_x).collect();
        Self {
            warp: x.iter().map(|x| (x * 0.021 + 1.7).sin()).collect(),
            waves: x
                .iter()
                .map(|x| [x * 0.045, x * -0.013, x * 0.05].map(f64::sin_cos))
                .collect(),
            crossing: x.iter().map(|x| (x * 0.055).sin()).collect(),
            haul: x.iter().map(|x| (x * 0.085 + 0.6).sin()).collect(),
            loader: x
                .iter()
                .map(|x| {
                    [
                        ((x * 0.043 + 0.7).sin(), (x * 0.043 + 0.7).cos()),
                        ((x * 0.051 - 1.3).sin(), (x * 0.051 - 1.3).cos()),
                    ]
                })
                .collect(),
            x,
        }
    }
}

/// The sine of a + b from the sine and cosine of each: a wave crossing the floor aslant
/// costs a pixel two products instead of a sine.
#[inline(always)]
fn turned_sine((sin_a, cos_a): (f64, f64), (sin_b, cos_b): (f64, f64)) -> f64 {
    sin_a * cos_b + cos_a * sin_b
}

/// One row of the soil at `z` into `out`. A function of its own,
/// called per row: a Wasm engine only swaps in optimized code between calls, so one
/// call baking the whole texture would run in its baseline tier throughout.
#[inline(never)]
fn bake_row(
    accum: &[f32],
    table: &[f32],
    columns: &SoilColumns,
    row: usize,
    z: f64,
    out: &mut [u8],
) {
    let size = QUARRY_SOIL_SIZE;
    let rocks = rocks_near_row(z, ROCK_ROW_REACH);
    let warp_z = (z * 0.023 - 0.6).sin();
    // The loader path that curves along z.
    let loader_z = ((z * 0.037 + 2.1).sin(), (z * 0.037 + 2.1).cos());
    let waves_z = [z * 0.031 + 1.2, z * 0.052 + 0.4, z * 0.037].map(f64::sin_cos);
    let pads = spawn_positions(Team::Red, 1.0);
    let row_noise = |scale: f64, shift: f64| RowNoise::new(table, z * scale + shift);
    let mut macro_noise = row_noise(0.085, 0.0);
    let mut grit_noise = row_noise(0.75, 0.0);
    let mut edge_noise = row_noise(0.11, -2.0);
    let mut fray_noise = row_noise(0.9, 0.0);
    let mut breach_noise = row_noise(0.19, -8.0);
    let mut inner_path = WheelPath::new(table, z, 3.0);
    let mut outer_path = WheelPath::new(table, z, 9.0);
    let mut blown_noise = row_noise(0.85, -4.0);
    let mut oil_noise = row_noise(0.7, -13.0);
    let mut stain_noise = row_noise(0.034, -17.0);
    let mut damp_noise = row_noise(0.13, -29.0);
    let mut spill_noise = row_noise(0.09, -5.0);
    let mut loader_ages = [13.0, 20.0, 27.0].map(|salt| RutAge::new(table, z, salt));
    let mut clump_noise = row_noise(0.31, -9.0);
    let mut ripple_noise = row_noise(0.11, -3.0);
    let mut wall_noise = row_noise(1.3, 0.0);
    let mut scree_noise = row_noise(0.6, 0.0);
    let mut breakup_noise = row_noise(0.8, 61.0);
    for col in 0..size {
        let x = columns.x[col];
        let waves = &columns.waves[col];
        // Stretched along the +x wind, so sand sheets and deflated ground lie in
        // streaks behind the obstacles instead of round blotches.
        let macro_field = macro_noise.at(x * 0.034);
        let grit = grit_noise.at(x * 0.75);
        // Broad irregular sheets: windblown sand where the macro field runs high,
        // exposed stony soil where it runs low. A sine warp plus two fixed diagonal
        // drift bands break any hint of cellular repetition without another octave.
        let warp = columns.warp[col] * warp_z;
        let bands = turned_sine(waves[0], waves_z[0]) * turned_sine(waves[1], waves_z[1]);
        let sand = smoothstep(macro_field + warp * 0.18 + bands * 0.1, 0.54, 0.68);
        let rocky = 1.0 - smoothstep(macro_field - warp * 0.15, 0.31, 0.43);
        // Rounded outer haul loop and a gently wandering east/west crossing: a
        // graded, compacted bed with crisp shoulders and a windrow of loose spill.
        let distance = road_distance(x, z, columns.crossing[col]);
        let mut road = 0.0;
        let mut windrow = 0.0;
        let mut rut = 0.0;
        let mut treads = 0.0;
        let mut road_edge = 0.0;
        let mut shoulder_gravel = 0.0;
        let mut crown = 0.0;
        if distance < 9.5 {
            // The grader's line wanders in long, uneven runs with the odd bite
            // where a wheel has broken the shoulder, never a regular scallop that
            // reads as a cast shadow.
            let edge = (edge_noise.at(x * 0.11 + 5.0) - 0.5) * 0.8;
            // The compacted bed runs on unbroken; outside the wheels its stone thins
            // out into the dust, frayed grain by grain and in short feathers.
            let fray = (fray_noise.at(x * 0.9) - 0.5) * 0.9 + (grit - 0.5) * 0.7;
            let bed = distance + edge + fray + (pixel_hash(col, row) - 0.5) * 0.7;
            road = 1.0 - smoothstep(bed, 3.7, 5.9);
            // The bladed edge: a faint, broken step of shade where the bed was cut.
            let cut = (distance + edge - 4.7) / 0.3;
            road_edge = bell(cut) * 0.35 * smoothstep(fray, -0.1, 0.3);
            // A shoulder of crushed stone the grader left outside the cut, then
            // its windrow: a ridge of pale spill, its crest broken where tyres
            // have cut through it.
            shoulder_gravel = smoothstep(distance + edge, 4.4, 4.8)
                * (1.0 - smoothstep(distance + edge * 0.7, 5.6, 6.6));
            let w = (distance + edge * 0.7 - 6.0) / 0.8;
            let breach = smoothstep(breach_noise.at(x * 0.19 + 31.0), 0.18, 0.3);
            windrow = bell(w) * breach * 0.7;
            // Two lanes, each with the two wheel paths every truck runs in: broad
            // dark compacted bands carrying the road's direction, spreading and
            // wearing deepest where traffic turns and bunches.
            let spread = traffic_bunching(x, z);
            let (inner, inner_treads) = inner_path.at(x, distance - 0.85, spread);
            let (outer, outer_treads) = outer_path.at(x, distance - 3.35, spread);
            let bunched = 0.8 + 0.35 * spread;
            rut = inner.max(outer * 0.3) * road * bunched;
            treads = inner_treads.max(outer_treads * 0.3) * road;
            // Graded to shed water: the bed stands a little proud down its middle.
            crown = road * (1.0 - distance / 2.2).max(0.0);
        }
        // Trampled work floor: one broad central apron plus two midfield patches
        // between the rock shoulders. Fixed smooth shapes, no extra noise.
        let wear = if x.abs() < 38.0 && z.abs() < 23.0 {
            (1.0 - smoothstep(length(x / 30.0, z / 23.0), 0.55, 1.0))
                .max(1.0 - smoothstep(length((x.abs() - 25.0) / 13.0, z / 16.0), 0.5, 1.0))
        } else {
            0.0
        };
        // Beyond the wall the ground falls to the machinery apron: loose fill on
        // the embankment, then a working floor of darker quarry fines.
        let reach = x.abs().max(z.abs());
        let apron = smoothstep(reach, QUARRY_BANK_TOP + 0.2, QUARRY_BANK_TOP + 1.5);
        let fill = apron * (1.0 - smoothstep(reach, 65.0, 67.5));
        let bits = pixel_bits(col, row + 4099);
        let grain =
            [bits & 1023, bits >> 10 & 1023, bits >> 20 & 1023].map(|b| f64::from(b) / 1024.0);
        let fine = (grain[0] - 0.5) * 6.0;
        let aggregate = if grain[1] > 0.975 {
            grain[2] * 23.4 - 13.2
        } else {
            0.0
        };
        // sRGB bytes: buff soil -> pale sand -> stony soil -> compacted grey-tan road,
        // laid out in buff and recast in red sand's hue at the end (`arizona_soil`).
        let mut soil = [186.0, 165.0, 134.0];
        let off_road = 1.0 - road;
        let worn_sand = sand * (1.0 - wear * 0.55) * (1.0 - apron * 0.6);
        toward(&mut soil, [212.0, 192.0, 156.0], worn_sand);
        // Spoil: darker, redder crushed rock, so the floor zones by value as well
        // as by grain: pale loose sand, the mid haul roads, dark spoil.
        let stony = (rocky + fill * 0.7).min(1.0) * off_road;
        toward(&mut soil, [150.0, 123.0, 95.0], stony * (0.3 + 0.7 * fill));
        // The compacted bed: grey crushed-stone fines rolled smooth by the
        // trucks, near the sand's own value so the road reads by its cooler colour,
        // its gravel and its ruts rather than as a shadow across the lane, with
        // thin tongues of sand drawn out along the wind between the wheel paths.
        let blown = if road > 0.0 {
            smoothstep(blown_noise.at(x * 0.09 + 17.0) + warp * 0.1, 0.6, 0.86)
                * (1.0 - rut * 1.6).max(0.0)
        } else {
            0.0
        };
        let packed = road * (1.0 - blown * 0.08);
        toward(&mut soil, [190.0, 171.0, 174.0], packed);
        // The wheel paths: rolled harder and darker still, a cooler grey where
        // the fines have been ground and the water truck's damp lingers.
        toward(&mut soil, [146.0, 130.0, 130.0], rut * 0.62);
        // The crushed-stone shoulder: grey-buff grit a shade off the bed.
        toward(&mut soil, [187.0, 169.0, 164.0], shoulder_gravel * 0.6);
        toward(&mut soil, [201.0, 188.0, 163.0], windrow * 0.7);
        toward(&mut soil, [171.0, 151.0, 122.0], wear * 0.45 * off_road);
        // Machinery apron: darker fines, spattered with the same stony patches.
        let working = apron * (1.0 - fill);
        toward(&mut soil, [158.0, 141.0, 118.0], working * 0.6);
        // The loading floor between the stockpile and the excavator: trodden dark
        // with crushed fines, cut by the loader's ruts running out east along the
        // apron and fading as they go.
        let loading = if working > 0.0 && (z + 70.0).abs() < 6.5 {
            (1.0 - smoothstep(length((x + 32.0) / 17.0, (z + 70.0) / 6.5), 0.45, 1.0)) * working
        } else {
            0.0
        };
        toward(&mut soil, [142.0, 126.0, 104.0], loading * 0.55);
        // Under and round each parked machine: compacted dark fines, blotched
        // with oil and hydraulic leaks, so the steel stands on worked ground.
        let stand = if working > 0.0 {
            machine_stand(x, z) * working
        } else {
            0.0
        };
        let oil = if stand > 0.0 {
            smoothstep(oil_noise.at(x * 0.7 + 51.0), 0.55, 0.75) * stand
        } else {
            0.0
        };
        toward(&mut soil, [128.0, 116.0, 100.0], stand * 0.5);
        toward(&mut soil, [74.0, 68.0, 62.0], oil * 0.55);
        let haul = z - (-70.5 + 2.2 * columns.haul[col]);
        let haul_fade = smoothstep(x, -58.0, -48.0) * (1.0 - smoothstep(x, -6.0, 6.0)) * working;
        // Off the loading floor's run the fade is zero, and so are the ruts.
        let haul_ruts = if haul_fade > 0.0 {
            bell((haul.abs() - 1.2) / 0.3) * haul_fade
        } else {
            0.0
        };
        // The apron's haul road rings the pit between the wall and the benches,
        // tying the trucks, the ramp and the loading floor together: a compacted
        // bed with two sets of dual-wheel ruts, wandering a little as it goes.
        // Only the apron carries it, so the arena's pixels skip the work.
        let (haul_bed, ring_ruts) = if working > 0.0 {
            let ring_corner = 14.0;
            let (rx, rz) = (
                x.abs() - (HAUL_RING - ring_corner),
                z.abs() - (HAUL_RING - ring_corner),
            );
            let ring = (rx.max(0.0).powi(2) + rz.max(0.0).powi(2)).sqrt() + rx.max(rz).min(0.0)
                - ring_corner
                + 0.9 * turned_sine(waves[2], waves_z[2]);
            let haul_bed = working * (1.0 - smoothstep(ring.abs(), 3.6, 5.0));
            let [near, far] = HAUL_RING_RUTS.map(|lane| (ring.abs() - lane).abs());
            let rut = bell(near.min(far) / 0.34);
            let ruts = if haul_bed > 0.0 && rut > 0.0 {
                rut * haul_bed * (0.8 + 0.3 * ((x - z) * 6.0).sin() * ((x + z) * 6.0).sin())
            } else {
                0.0
            };
            (haul_bed, ruts)
        } else {
            (0.0, 0.0)
        };
        toward(&mut soil, [150.0, 135.0, 112.0], haul_bed * 0.5);
        // Iron-stained ochre ground where one slow field runs high and dark damp
        // hollows where it runs low, away from traffic.
        let stain = stain_noise.at(x * 0.034 + 40.0);
        let iron = smoothstep(stain + warp * 0.12, 0.6, 0.74) * off_road * (1.0 - worn_sand * 0.5);
        toward(&mut soil, [204.0, 150.0, 106.0], iron * 0.3);
        // Ruts hold the last of the water truck's damp in long dark patches,
        // drying to cracked fines at their edges.
        let rut_damp = if rut > 0.05 {
            rut * smoothstep(damp_noise.at(x * 0.13 + 71.0), 0.58, 0.72)
        } else {
            0.0
        };
        let damp =
            ((1.0 - smoothstep(stain - bands * 0.08, 0.27, 0.41)) * (1.0 - worn_sand) * off_road)
                .max(rut_damp * 0.9);
        toward(&mut soil, [152.0, 130.0, 118.0], damp * 0.28 * road);
        // Beds of loose grey gravel where spill has been graded out.
        let gravel_room = off_road * (1.0 - worn_sand) * (1.0 - apron);
        let gravel_bed = if gravel_room > 0.0 {
            smoothstep(spill_noise.at(x * 0.09 + 11.0), 0.62, 0.74) * gravel_room
        } else {
            0.0
        };
        toward(&mut soil, [166.0, 148.0, 126.0], gravel_bed * 0.45);
        // Twin tyre ruts of loaders that cut across the open floor between the
        // haul roads, wandering, fading where sand has blown over them.
        let (tyres, tyre_berm) = if apron < 1.0 {
            let (trough, berm) =
                loader_tracks(&mut loader_ages, x, z, columns.loader[col], loader_z);
            let keep = off_road * (1.0 - worn_sand * 0.6) * (1.0 - apron);
            (trough * keep, berm * keep)
        } else {
            (0.0, 0.0)
        };
        toward(&mut soil, [150.0, 132.0, 108.0], tyres * 0.4);
        // The sand a wheel shoved aside is loose and dry: a touch paler.
        toward(&mut soil, [210.0, 194.0, 162.0], tyre_berm * 0.15);
        // Loose stone gathers in clusters a few metres across, with clean sand
        // between them, instead of an even sprinkle.
        let pebble = pixel_hash(col, row);
        let bar = 0.84 - gravel_bed * 0.25 - stony * 0.08;
        let pebbles = if pebble > bar - 0.25
            && pebble > bar - (clump_noise.at(x * 0.31 + 23.0) - 0.5) * 0.5
        {
            (pixel_hash(row + 7919, col) - 0.55) * (22.0 + gravel_bed * 26.0)
        } else {
            0.0
        };
        // Wind ripples: sub-metre crests across the prevailing +x wind, in
        // patches on open sand rather than combed over every sheet.
        let ripple = if worn_sand * off_road > 0.02 {
            let patch = smoothstep(ripple_noise.at(x * 0.11 + 7.0), 0.42, 0.7);
            (x * 8.3 + (z * 0.9 + x * 0.21).sin() * 2.4 + macro_field * 9.0).sin()
                * worn_sand
                * off_road
                * patch
                * 3.5
        } else {
            0.0
        };
        let shade = (macro_field - 0.5) * 7.0 + (grit - 0.5) * 15.0 + fine + aggregate
            - rut * 6.0
            - treads * 17.0
            + crown * 7.0
            - road_edge * 16.0
            - tyres * 13.0
            + tyre_berm * 4.0
            - haul_ruts * 20.0
            - ring_ruts * 18.0
            - loading * 5.0
            + ripple
            + pebbles
            - damp * 4.0 * road;
        // Drifted sand against cover bases and along the quiet outer shoulders.
        // Sand banks up against the inside of the boundary wall.
        let shoulder = (smoothstep(reach, 48.0, 58.0) * 0.6 + smoothstep(reach, 56.0, 59.3) * 0.9)
            * (1.0 - apron)
            * off_road;
        let drift = 0.5f64.min(sample_accum(accum, x, z) * 0.55 + shoulder * 0.3);
        // The foot of the block wall: a dark line where the stone meets the
        // floor, then a band of chips knocked off the blocks.
        let to_wall = ARENA - reach;
        let wall_shade = if to_wall > -0.2 {
            (1.0 - smoothstep(to_wall, 0.0, 0.9)) * (0.7 + 0.6 * wall_noise.at(x * 1.3))
        } else {
            0.0
        };
        let wall_scree = if to_wall > -0.2 {
            (1.0 - smoothstep(to_wall, 0.5, 2.2))
                * smoothstep(scree_noise.at(x * 0.6 + 9.0), 0.3, 0.6)
        } else {
            0.0
        };
        toward(&mut soil, [216.0, 199.0, 167.0], drift);
        let (pad_contact, pad_apron) = spawn_pad_ground(x, z, &pads);
        toward(&mut soil, [154.0, 136.0, 111.0], pad_apron * 0.55);
        // Shade pools at the rocks' feet, where the sky is half hidden, and the
        // stones they shed lie in a ring round them.
        let (rock_edge, shade_edge, lee_edge) = if rocks.is_empty() {
            (ROCK_SHED_REACH, ROCK_SHED_REACH, ROCK_SHED_REACH)
        } else {
            (
                rock_distance(&rocks, x, z, ROCK_SHED_REACH),
                // Measured from a point moved toward the sun: ground on the shaded
                // side lies nearer the rock than it is.
                rock_distance(
                    &rocks,
                    x + SUN_BEARING[0] * CONTACT_LEAN,
                    z + SUN_BEARING[1] * CONTACT_LEAN,
                    ROCK_SHED_REACH,
                ),
                rock_distance(&rocks, x - LEE_TAIL, z, ROCK_SHED_REACH),
            )
        };
        // Under the rock itself (its caprock pans sample this bake) stays clear.
        // The foot shade leans away from the sun and breaks up over the ground.
        let lean_reach = rock_edge.min(shade_edge + 0.4);
        let contact = if lean_reach < ROCK_CONTACT_REACH {
            let breakup = 0.55 + 0.9 * breakup_noise.at(x * 0.8 + 3.0);
            ((1.0 - smoothstep(lean_reach, -0.2, ROCK_CONTACT_REACH)).powi(2)
                * smoothstep(rock_edge, -1.6, -0.6)
                * breakup)
                .min(1.0)
        } else {
            0.0
        };
        // The line of shade where the stone meets the ground, against it all round.
        let foot_line = if rock_edge < 1.1 {
            smoothstep(rock_edge, -1.6, -0.6) * (1.0 - smoothstep(rock_edge, 0.0, 1.1))
        } else {
            0.0
        };
        let shed = 1.0 - smoothstep(rock_edge, 0.2, ROCK_SHED_REACH);
        // Sand trails off each rock's lee in a tapering tongue; the windward foot
        // is scoured to bare gravel.
        let lee = (1.0 - smoothstep(lee_edge, -0.4, 1.4))
            * smoothstep(rock_edge, -0.3, 0.4)
            * (1.0 - road);
        toward(&mut soil, [220.0, 203.0, 170.0], lee * 0.45);
        // Gravel shows through stony ground and spill; sand and traffic bury it, and the
        // lanes stay rolled smooth between their stony shoulders.
        let gravel = 0.0f64.max(1.0f64.min(
            0.5 + stony * 0.45
                + windrow * 0.85
                + shoulder_gravel * 0.6
                + gravel_bed * 0.5
                + shed * 0.45
                + wall_scree * 0.7
                + pad_apron * 0.35
                + stand * 0.4
                - lee * 0.8
                - worn_sand * 0.4
                + road * 0.22
                - rut * 0.6
                - drift * 0.5 * (1.0 - shed),
        ));
        // Under the wall line the joints between the blocks open onto shaded,
        // trodden fines, so each block stands apart on a dark seam rather than
        // floating on bright sand.
        let under_wall = smoothstep(reach, ARENA - 0.15, ARENA + 0.1)
            * (1.0 - smoothstep(reach, QUARRY_BANK_TOP - 0.1, QUARRY_BANK_TOP + 0.15));
        let occlusion = 1.0
            - contact * 0.16
            - foot_line * 0.1
            - wall_shade.min(1.0) * 0.26
            - under_wall * 0.55
            - pad_contact * 0.3;
        let [r, g, b] = soil;
        let [r, g, b] = arizona_soil(
            [
                (r + shade) * occlusion,
                (g + shade) * occlusion,
                (b + shade) * (occlusion - contact * 0.015),
            ],
            packed + gravel_bed * 0.2 + shoulder_gravel * 0.5,
        );
        let i = col * 4;
        out[i] = to_uint8_clamp(r);
        out[i + 1] = to_uint8_clamp(g);
        out[i + 2] = to_uint8_clamp(b);
        // Damp hollows dry out into cracked mud plates (alpha below 128).
        let mud = smoothstep(damp, 0.25, 0.55);
        out[i + 3] = to_uint8_clamp(128.0 + gravel * 127.0 * (1.0 - mud) - mud * 127.0);
    }
}

#[cfg(test)]
mod tests {
    use super::{RowNoise, arizona_soil, soil_noise, to_uint8_clamp};
    use crate::geometry::math::lerp;

    /// The value noise at one point, straight from its four lattice values.
    fn noise(x: f64, z: f64) -> f64 {
        let table = soil_noise();
        let cell = |a: f64| (a as i64 & 255) as usize;
        let at = |a: f64, b: f64| f64::from(table[cell(a) + cell(b) * 256]);
        let ease = |f: f64| f * f * (3.0 - 2.0 * f);
        let (ix, iz) = (x.floor(), z.floor());
        let (u, v) = (ease(x - ix), ease(z - iz));
        lerp(
            lerp(at(ix, iz), at(ix + 1.0, iz), u),
            lerp(at(ix, iz + 1.0), at(ix + 1.0, iz + 1.0), u),
            v,
        )
    }

    #[test]
    fn row_noise_matches_the_noise_at_a_point() {
        for z in [-300.4, -1.0, 0.0, 0.37, 41.9, 255.5] {
            let mut row = RowNoise::new(soil_noise(), z);
            for step in -90..90 {
                let x = f64::from(step) * 3.17;
                assert!((row.at(x) - noise(x, z)).abs() < 1e-12, "{x}, {z}");
            }
        }
    }

    /// Red over blue, the warmth a colour carries.
    fn warmth([r, _, b]: [f64; 3]) -> f64 {
        r / b
    }

    #[test]
    fn soil_is_recast_as_red_sand_and_roads_stay_greyer() {
        // The bake's pale sand and its graded road, laid out in buff.
        let sand = [212.0, 192.0, 156.0];
        let road = [160.0, 146.0, 126.0];
        let red_sand = arizona_soil(sand, 0.0);
        assert!(red_sand[0] > red_sand[1] && red_sand[1] > red_sand[2]);
        assert!(warmth(red_sand) > warmth(sand) * 1.05, "{red_sand:?}");
        // The road keeps part of its crushed stone's grey.
        let graded = arizona_soil(road, 1.0);
        assert!(
            warmth(graded) < warmth(arizona_soil(road, 0.0)),
            "{graded:?}"
        );
        assert!(warmth(graded) < warmth(red_sand));
    }

    #[test]
    fn road_edges_run_from_sand_to_stone_without_turning_yellow() {
        // Yellow is a dip in blue on the way, green a dip in red against green.
        for soil in [[186.0, 165.0, 134.0], [201.0, 188.0, 163.0]] {
            let blue = |grey: f64| {
                let [r, g, b] = arizona_soil(soil, grey);
                assert!(r > g * 1.1, "{soil:?} at {grey}: {r} {g}");
                b / (r + g + b)
            };
            let shares: Vec<f64> = (0..=10).map(|step| blue(f64::from(step) / 10.0)).collect();
            assert!(shares.is_sorted(), "{soil:?}: {shares:?}");
        }
    }

    #[test]
    fn clamped_bytes_round_half_to_even() {
        assert_eq!(to_uint8_clamp(2.5), 2);
        assert_eq!(to_uint8_clamp(3.5), 4);
        assert_eq!(to_uint8_clamp(3.4), 3);
        assert_eq!(to_uint8_clamp(-1.0), 0);
        assert_eq!(to_uint8_clamp(300.0), 255);
        assert_eq!(to_uint8_clamp(254.5), 254);
    }
}
