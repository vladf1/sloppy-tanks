//! Dusty Dig's floor between the grain and the broad relief: what a tank's own length
//! of ground holds. Rough clods and gravel fans, dry washes, pans of dried silt, tongues
//! of pale blown dust and the cones of cuttings round the drilled blast holes. It is
//! baked over the soil and its relief (`quarry_relief.rs`) as one height field, lit by
//! the raking sun, a tint per material and the ground kind (alpha) that turns the
//! shader's own grit and mud cracks up or down, so the floor pays nothing for it.
//!
//! Like the soil it is a pure function of the pixel: any row split gives the same bytes.

use std::f64::consts::PI;
use std::sync::OnceLock;

use super::quarry_relief::{DIRECT_SHARE, SRGB_EXPONENT, SUN_DIRECTION, smooth};
use super::quarry_soil::{
    BLAST_PATTERNS, BLAST_SPACING, QUARRY_SOIL_SIZE, QUARRY_TERRAIN_EXTENT, RowNoise, length,
    road_distance, rock_distance, rock_footprints, rocks_near_row, soil_noise,
};
use crate::sim::math::Random;

/// Metres one soil pixel spans.
const PIXEL: f64 = QUARRY_TERRAIN_EXTENT / (QUARRY_SOIL_SIZE - 1) as f64;
/// Cell of the floor that may hold one loose stone, metres.
const STONE_CELL: f64 = 0.7;
/// Radius and height of a drilled hole's cone of cuttings, and the hole's, metres.
const CONE_RADIUS: f64 = 0.95;
const CONE_HEIGHT: f32 = 0.2;
const HOLE_RADIUS: f64 = 0.2;

/// One pixel of the detail: its height and what lies there.
#[derive(Clone, Copy, PartialEq)]
struct Ground {
    /// Metres above the broad relief.
    height: f32,
    /// Linear colour multiplier of the materials.
    tint: [f32; 3],
    /// Added to the ground kind: up for gravel, down for dried mud.
    kind: f32,
}

/// Pixels between the points the broad fields are worked out at: they change over
/// metres, a point spans 0.4 m, and only the clods and lumps are finer.
const FIELD_STEP: usize = 4;
/// The broad fields at a point, 0..1 each unless noted (see [`fields_at`]).
const BROKEN: usize = 0;
const DUST: usize = 1;
const ROUGH: usize = 2;
const RIPPLES: usize = 3;
/// Metres the ripples' crests bend by.
const BEND: usize = 4;
const WASH: usize = 5;
const PAN: usize = 6;
/// Whether a drilled hole's cuttings may lie here.
const DRILLED: usize = 7;
/// How plainly the tracks round a rock show, and where across them the point lies: metres
/// from the middle of the pair.
const CIRCLED: usize = 8;
const ACROSS: usize = 9;
type Fields = [f32; 10];

impl Ground {
    /// Packed ground, left as the soil below it is.
    const BARE: Self = Self {
        height: 0.0,
        tint: [1.0; 3],
        kind: 0.0,
    };
}

/// Shade the detail into soil rows starting at `start` (RGBA8, sRGB colour, the
/// ground kind in alpha). Its steps are functions of their own, called for each row: a
/// Wasm engine only swaps in optimized code between calls (as `quarry_soil::bake_row`).
pub fn shade_detail(pixels: &mut [u8], start: usize) {
    let size = QUARRY_SOIL_SIZE;
    let rows = pixels.len() / (size * 4);
    if rows == 0 {
        return;
    }
    // The broad fields' lattice, from the row above the first (a pixel's slope is
    // measured to the row above and the column before it).
    let columns = (size - 1) / FIELD_STEP + 2;
    let first = start.saturating_sub(1) / FIELD_STEP;
    let last = (start + rows - 1) / FIELD_STEP + 1;
    let crossings: Vec<f64> = (0..columns)
        .map(|c| (world(c * FIELD_STEP) * 0.055).sin())
        .collect();
    let mut lattice: Vec<Fields> = Vec::with_capacity((last + 1 - first) * columns);
    for r in first..=last {
        lattice_row(world(r * FIELD_STEP), &crossings, &mut lattice);
    }
    let mut between = vec![Fields::default(); columns];
    let mut ground = |row: usize, out: &mut [Ground]| {
        let r = row / FIELD_STEP - first;
        let t = (row % FIELD_STEP) as f32 / FIELD_STEP as f32;
        between_rows(&lattice[r * columns..(r + 2) * columns], t, &mut between);
        ground_row(&between, world(row), out);
    };
    let mut above = vec![Ground::BARE; size];
    let mut here = vec![Ground::BARE; size];
    ground(start.saturating_sub(1), &mut above);
    for (offset, out) in pixels.chunks_exact_mut(size * 4).enumerate() {
        ground(start + offset, &mut here);
        shade_row(&here, &above, out);
        std::mem::swap(&mut above, &mut here);
    }
}

/// Append the lattice's points along `z`.
#[inline(never)]
fn lattice_row(z: f64, crossings: &[f64], lattice: &mut Vec<Fields>) {
    let mut row = FieldRow::new(z);
    lattice.extend(
        crossings
            .iter()
            .enumerate()
            .map(|(c, &crossing)| row.at(world(c * FIELD_STEP), crossing)),
    );
}

/// The two lattice rows in `pair` blended `t` of the way from the first to the second.
#[inline(never)]
fn between_rows(pair: &[Fields], t: f32, out: &mut [Fields]) {
    let (above, below) = pair.split_at(out.len());
    for ((out, a), b) in out.iter_mut().zip(above).zip(below) {
        for k in 0..out.len() {
            out[k] = a[k] + (b[k] - a[k]) * t;
        }
    }
}

/// The ground of one row of pixels at `z`, whose broad fields are `fields`.
#[inline(never)]
fn ground_row(fields: &[Fields], z: f64, out: &mut [Ground]) {
    let mut row = GroundRow::new(z);
    for (cell, out) in out.chunks_mut(FIELD_STEP).enumerate() {
        let (a, b) = (&fields[cell], &fields[cell + 1]);
        if *a == Fields::default() && *b == Fields::default() {
            out.fill(Ground::BARE);
            continue;
        }
        // Packed ground, most of the floor: at most a film of dust.
        if shapeless(a) && shapeless(b) {
            for (step, out) in out.iter_mut().enumerate() {
                let t = step as f32 / FIELD_STEP as f32;
                let dust = a[DUST] + (b[DUST] - a[DUST]) * t;
                *out = Ground {
                    height: 0.0,
                    tint: [0.15, 0.18, 0.22].map(|pale| 1.0 + pale * dust * 0.85),
                    kind: -dust * 25.0,
                };
            }
            continue;
        }
        for (step, out) in out.iter_mut().enumerate() {
            let t = step as f32 / FIELD_STEP as f32;
            let mut fields = *a;
            for (field, b) in fields.iter_mut().zip(b) {
                *field += (b - *field) * t;
            }
            *out = row.at(&fields, world(cell * FIELD_STEP + step));
        }
    }
}

/// Whether nothing at a point stands up or lies apart from packed ground.
#[inline(always)]
fn shapeless(f: &Fields) -> bool {
    f[BROKEN] + f[RIPPLES] + f[WASH] + f[PAN] + f[DRILLED] + f[CIRCLED] == 0.0
}

/// Light and tint one row of pixels by its ground, `above` the row before it.
#[inline(never)]
fn shade_row(ground: &[Ground], above: &[Ground], out: &mut [u8]) {
    let [lx, ly, lz] = SUN_DIRECTION.map(|v| v as f32);
    let (exponent, direct) = (SRGB_EXPONENT as f32, DIRECT_SHARE as f32);
    let rate = 1.0 / PIXEL as f32;
    let mut before = ground[0].height;
    let pixels = out.as_chunks_mut::<4>().0;
    for ((pixel, here), up) in pixels.iter_mut().zip(ground).zip(above) {
        if *here == Ground::BARE && before == 0.0 && up.height == 0.0 {
            continue;
        }
        let sx = (here.height - before) * rate;
        let sz = (here.height - up.height) * rate;
        before = here.height;
        let sun = if sx == 0.0 && sz == 0.0 {
            1.0
        } else {
            let facing = (ly - sx * lx - sz * lz) / (1.0 + sx * sx + sz * sz).sqrt() / ly;
            (1.0 + direct * (facing.max(0.0) - 1.0)).min(1.5)
        };
        for k in 0..3 {
            // The sRGB curve about 1, to its second order: the multipliers stay near it.
            let away = here.tint[k] * sun - 1.0;
            let scale = if away.abs() < 0.4 {
                1.0 + exponent * away * (1.0 + 0.5 * (exponent - 1.0) * away)
            } else {
                (1.0 + away).powf(exponent)
            };
            pixel[k] = to_byte(f32::from(pixel[k]) * scale);
        }
        pixel[3] = to_byte(f32::from(pixel[3]) + here.kind);
    }
}

/// The nearest byte (the cast clamps).
#[inline(always)]
pub(super) fn to_byte(value: f32) -> u8 {
    (value + 0.5) as u8
}

fn world(i: usize) -> f64 {
    (i as f64 / (QUARRY_SOIL_SIZE - 1) as f64 - 0.5) * QUARRY_TERRAIN_EXTENT
}

/// Vehicles skirting a rock pass this far from its face (to the middle of their tracks) on
/// a wide turn of this radius, metres, and the turn shows for so much of a circle, radians;
/// how far apart their tracks lie and half the width of one.
const TRACKS_OUT: (f64, f64) = (2.6, 4.2);
const TURN_RADIUS: (f64, f64) = (13.0, 34.0);
const TURN_ARC: (f64, f64) = (0.5, 0.95);
const TRACK_SPREAD: f32 = 1.05;
const TRACK_HALF: f32 = 0.27;
/// Depth of a track, metres.
const TRACK_DEPTH: f32 = 0.11;
/// How far the stone a rock sheds fans out from its foot, metres (range).
const FAN_REACH: (f64, f64) = (1.4, 6.0);
/// Crest to crest of the wind's ripples, and their height, metres.
const RIPPLE_LENGTH: f64 = 0.95;
const RIPPLE_HEIGHT: f32 = 0.045;

/// Four numbers in [0, 1) for a stone's cell.
fn cell_hash(x: i64, z: i64) -> [f32; 4] {
    let mut h = (x as u32).wrapping_mul(0x9e37_79b1) ^ (z as u32).wrapping_mul(0x85eb_ca77);
    h = (h ^ (h >> 15)).wrapping_mul(0x2c1b_3c6d);
    h = (h ^ (h >> 12)).wrapping_mul(0x297a_2d39);
    h ^= h >> 15;
    h.to_le_bytes().map(|byte| f32::from(byte) / 256.0)
}

/// Where the ground is broken along a row.
struct BrokenRow {
    z: f64,
    /// The footprints whose fans may reach the row.
    rocks: Vec<[f64; 5]>,
    /// Noise about a tank's length across, which frays the edges of every broad field.
    middle: RowNoise<'static>,
    field: RowNoise<'static>,
    run: RowNoise<'static>,
}

impl BrokenRow {
    fn new(z: f64) -> Self {
        let table = soil_noise();
        Self {
            z,
            rocks: rocks_near_row(z, FAN_REACH.1),
            middle: RowNoise::new(table, z * 0.42 - 9.0),
            field: RowNoise::new(table, z * 0.09 + 12.0),
            run: RowNoise::new(table, z * 0.13 + 27.0),
        }
    }

    /// How broken the ground is at `x`, 0..1, and the middle noise there: in fans of stone
    /// below the rocks and a few fields out on the yard. The rest lies smooth, packed by
    /// wind and wheels.
    fn at(&mut self, x: f64) -> (f64, f64) {
        let middle = self.middle.at(x * 0.42 + 5.0);
        let field = self.field.at(x * 0.07 + 63.0);
        let yard = smooth(0.72, 0.9, field + (middle - 0.5) * 0.45) * 0.7;
        let near = rock_distance(&self.rocks, x, self.z, FAN_REACH.1);
        let away = near + (middle - 0.5) * 2.0;
        if away >= FAN_REACH.1 {
            return (yard, middle);
        }
        // A fan runs far out on some sides of a rock and hardly at all on others.
        let run = smooth(0.35, 0.75, self.run.at(x * 0.13 - 51.0));
        let reach = FAN_REACH.0 + (FAN_REACH.1 - FAN_REACH.0) * run;
        (yard.max(1.0 - smooth(0.15 * reach, reach, away)), middle)
    }
}

/// The turns vehicles have worn past the rocks, one or two each: centre x/z, radius, the
/// bearing of their middle and how far either side of it they show, metres and radians.
fn passing_turns() -> &'static [[f64; 5]] {
    static TURNS: OnceLock<Vec<[f64; 5]>> = OnceLock::new();
    TURNS.get_or_init(|| {
        let mut rng = Random::new(5381.0);
        let mut turns = Vec::new();
        for [cx, cz, half_w, half_d, _] in rock_footprints() {
            let first = rng.range(0.0, PI * 2.0);
            for pass in 0..2 {
                let bearing = first + f64::from(pass) * rng.range(1.9, 3.4);
                let (sin, cos) = bearing.sin_cos();
                // Where the rock's ellipse stands farthest out that way.
                let face = length(half_w * cos, half_d * sin);
                let out = face + rng.range(TRACKS_OUT.0, TRACKS_OUT.1);
                let radius = rng.range(TURN_RADIUS.0, TURN_RADIUS.1);
                let arc = rng.range(TURN_ARC.0, TURN_ARC.1) * TURN_RADIUS.0 / radius;
                // The turn bends round the rock, its middle passing the face.
                turns.push([
                    cx + cos * (out - radius),
                    cz + sin * (out - radius),
                    radius,
                    bearing,
                    arc,
                ]);
            }
        }
        turns
    })
}

/// The track the nearest passing turn has worn at x/z: how plainly it shows, 0..1, and the
/// metres from the middle of its pair. Where two cross, both have been churned away.
/// `turns` are those near the row.
fn passing_track(turns: &[[f64; 5]], x: f64, z: f64) -> (f64, f64) {
    let (mut shows, mut across, mut second) = (0.0, 0.0, 0.0);
    for &[cx, cz, radius, bearing, arc] in turns {
        let (dx, dz) = (x - cx, z - cz);
        let off = length(dx, dz) - radius;
        if off.abs() > 3.0 {
            continue;
        }
        let (sin, cos) = bearing.sin_cos();
        let turned = (dz * cos - dx * sin).atan2(dx * cos + dz * sin).abs();
        let here = smooth(3.0, 2.0, off.abs()) * smooth(arc, arc * 0.45, turned);
        if here > shows {
            (second, shows, across) = (shows, here, off);
        } else {
            second = f64::max(second, here);
        }
    }
    (shows * (1.0 - second), across)
}

/// How broken the open ground is at x/z, 0..1: where loose stone gathers.
pub(super) fn broken_ground(x: f64, z: f64) -> f64 {
    BrokenRow::new(z).at(x).0
}

/// The broad fields along one row of their lattice.
struct FieldRow {
    z: f64,
    broken: BrokenRow,
    /// The passing turns whose tracks may cross the row.
    turns: Vec<[f64; 5]>,
    tongue: RowNoise<'static>,
    crowd: RowNoise<'static>,
    sheet: RowNoise<'static>,
    wash: RowNoise<'static>,
    wash_field: RowNoise<'static>,
    puddle: RowNoise<'static>,
}

impl FieldRow {
    fn new(z: f64) -> Self {
        let table = soil_noise();
        Self {
            z,
            broken: BrokenRow::new(z),
            turns: passing_turns()
                .iter()
                .filter(|&&[_, cz, radius, bearing, arc]| {
                    // The turn shows for a short arc about its middle.
                    let middle = cz + bearing.sin() * radius;
                    (z - middle).abs() < 3.0 + radius * arc
                })
                .copied()
                .collect(),
            tongue: RowNoise::new(table, z * 0.3 - 71.0),
            crowd: RowNoise::new(table, z * 0.7 + 44.0),
            sheet: RowNoise::new(table, z * 0.075 - 33.0),
            wash: RowNoise::new(table, z * 0.06 + 81.0),
            wash_field: RowNoise::new(table, z * 0.028 + 57.0),
            puddle: RowNoise::new(table, z * 0.05 + 101.0),
        }
    }

    /// The fields at `x`, where the east/west road's wander has the sine `crossing`.
    fn at(&mut self, x: f64, crossing: f64) -> Fields {
        let z = self.z;
        let road = 1.0 - smooth(3.4, 5.2, road_distance(x, z, crossing));
        let open = 1.0 - road;
        let (broken, middle) = self.broken.at(x);
        let broken = broken * open;
        // Pale dust the wind has drawn out along x, smoothing what it covers.
        let tongue = self.tongue.at(x * 0.055 + 29.0) * 0.72 + middle * 0.28;
        let dust = smooth(0.52, 0.72, tongue) * (1.0 - broken * 0.7) * (0.35 + 0.65 * open);
        // Clods crowd together and thin out; packed ground has none.
        let crowd = smooth(0.25, 0.75, self.crowd.at(x * 0.7 - 5.0));
        let rough = broken * (0.25 + 0.75 * crowd) * (1.0 - dust * 0.75) * (0.3 + 0.7 * open);
        // Loose sand rippled across the wind, in fields between the packed ground, each
        // crest dying out along its run.
        let field = self.sheet.at(x * 0.06 + 91.0) + (middle - 0.5) * 0.3;
        let ripples =
            smooth(0.47, 0.68, field) * (1.0 - broken * 0.6) * open * (0.35 + 0.65 * crowd);
        // Dry washes: shallow channels winding down the yard, floored with coarse grit.
        let run = (self.wash.at(x * 0.045 - 13.0) - 0.5).abs() + (middle - 0.5).abs() * 0.012;
        let wash = smooth(0.034, 0.012, run)
            * smooth(0.45, 0.62, self.wash_field.at(x * 0.028 + 3.0))
            * open;
        // Pans: puddled silt that dried pale, smooth and cracked.
        let puddle = self.puddle.at(x * 0.05 - 37.0) + (middle - 0.5) * 0.12;
        let pan = smooth(0.66, 0.73, puddle) * (1.0 - dust * 0.6) * open;
        let (circled, across) = passing_track(&self.turns, x, z);
        let circled = circled * open * (1.0 - dust * 0.6);
        let mut fields = Fields::default();
        fields[CIRCLED] = circled as f32;
        fields[ACROSS] = across as f32;
        fields[BROKEN] = broken as f32;
        fields[DUST] = dust as f32;
        fields[ROUGH] = rough as f32;
        fields[RIPPLES] = ripples as f32;
        fields[BEND] = ((middle - 0.5) * 1.5) as f32;
        fields[WASH] = wash as f32;
        fields[PAN] = pan as f32;
        fields[DRILLED] = f32::from(u8::from(near_pattern(x, z)));
        fields
    }
}

/// The floor's own detail along one row of pixels.
struct GroundRow {
    z: f64,
    lump: RowNoise<'static>,
    clod: RowNoise<'static>,
    /// The cell of loose stone last met, and its [`cell_hash`].
    stone_cell: f64,
    stone: [f32; 4],
}

impl GroundRow {
    fn new(z: f64) -> Self {
        let table = soil_noise();
        Self {
            z,
            lump: RowNoise::new(table, z * 3.9),
            clod: RowNoise::new(table, z * 1.6 + 33.0),
            stone_cell: f64::NAN,
            stone: [0.0; 4],
        }
    }

    /// The detail at `x`, where the broad fields are `fields`.
    #[inline(always)]
    fn at(&mut self, fields: &Fields, x: f64) -> Ground {
        let z = self.z;
        let [
            broken,
            dust,
            rough,
            ripples,
            bend,
            wash,
            pan,
            drilled,
            circled,
            across,
        ] = *fields;
        let lump = self.lump.at(x * 3.9 + 17.0) as f32;
        let clod = self.clod.at(x * 1.6) as f32;
        let mut height = ((clod - 0.5) + (lump - 0.5)) * 0.035 * rough;
        if ripples > 0.0 {
            let along = x + z * 0.35 + f64::from(bend + (clod - 0.5) * 0.35);
            let phase = (along * std::f64::consts::TAU / RIPPLE_LENGTH) as f32;
            // Long backs and short lee faces.
            let (sin, cos) = phase.sin_cos();
            // The sine of twice the phase and 0.9, from the phase's own.
            let twice = 2.0 * sin * cos * 0.621_61 + (1.0 - 2.0 * sin * sin) * 0.783_327;
            let wave = sin + 0.3 * twice;
            height += wave * RIPPLE_HEIGHT * 0.5 * ripples;
        }
        let mut tint = [1.0f32; 3];
        let mut blend = |colour: [f32; 3], amount: f32| {
            for (tint, colour) in tint.iter_mut().zip(colour) {
                *tint += (*tint * colour - *tint) * amount;
            }
        };
        // Gravel: iron-dark stone among pale chips, as bright together as the sand round
        // them, so a fan reads by its stones and never as a dark cloud. It thins out through
        // smaller and smaller drifts with single stones beyond them, so no fan has an outline.
        let mut gravel = 0.0;
        if broken > 0.0 {
            gravel = ((broken * 1.75 - 1.0 + lump * 0.45 + clod * 0.55) * 1.6).clamp(0.0, 1.0)
                * (broken * 2.5).min(1.0);
            let chips = ((lump - 0.35) / 0.3).clamp(0.0, 1.0);
            let chip = 1.09 - 0.21 * chips;
            blend([chip, chip * 1.02, chip * 1.05], gravel * 0.9);
            // Single stones, one to three texels across, each somewhere in its own cell and
            // no two cells alike: a lit back and a shaded lee, pale or iron-dark.
            let (cx, cz) = ((x / STONE_CELL).floor(), (z / STONE_CELL).floor());
            if cx != self.stone_cell {
                self.stone_cell = cx;
                self.stone = cell_hash(cx as i64, cz as i64);
            }
            let [here, dx, dz, own] = self.stone;
            let radius = 0.1 + 0.26 * own * own * own;
            let off = || {
                let ox = (x / STONE_CELL - cx) as f32 - 0.3 - 0.4 * dx;
                let oz = (z / STONE_CELL - cz) as f32 - 0.3 - 0.4 * dz;
                (ox * ox + oz * oz * 1.7).sqrt() * STONE_CELL as f32 / radius
            };
            if let Some(off) = (here < rough * 0.42 + (broken * 5.0).min(1.0) * 0.05)
                .then(off)
                .filter(|off| *off < 1.0)
            {
                let proud = ((1.0 - off) * 2.5).min(1.0);
                height += proud * radius * 0.26;
                let pale = if dx > 0.25 { 1.32 } else { 0.8 };
                blend([pale, pale * 1.02, pale * 1.06], proud * 0.7);
            }
        }
        // Tracks pressed into the ground, a paler lip shoved up along each.
        if circled > 0.0 {
            let off = (across.abs() - TRACK_SPREAD).abs() / TRACK_HALF;
            if off < 2.2 {
                let trough = 1.0 - ((off - 0.75) / 0.35).clamp(0.0, 1.0);
                let lip = (1.0 - ((off - 1.4) / 0.5).abs()).clamp(0.0, 1.0);
                height += (lip * 0.35 - trough * (0.8 + 0.4 * lump)) * TRACK_DEPTH * circled;
                blend([0.74, 0.74, 0.76], trough * circled * 0.75);
                blend([1.1, 1.12, 1.14], lip * circled * 0.6);
            }
        }
        blend([1.15, 1.18, 1.22], dust * 0.85);
        if wash > 0.0 {
            height -= wash * 0.16;
            blend([0.8, 0.82, 0.85], wash * (0.45 + 0.5 * lump));
        }
        if pan > 0.0 {
            height *= 1.0 - pan * 0.8;
            blend([1.02, 1.08, 1.16], pan * 0.8);
        }
        // The cuttings blown out of each drilled hole, heaped round it.
        if let Some(d) = (drilled > 0.0).then(|| nearest_hole(x, z)).flatten() {
            let cone = smooth(CONE_RADIUS, HOLE_RADIUS, d + f64::from(lump - 0.5) * 0.3) as f32;
            let hole = smooth(HOLE_RADIUS, HOLE_RADIUS * 0.5, d) as f32;
            height += cone * CONE_HEIGHT * (1.0 - hole);
            blend([1.12, 1.17, 1.24], cone);
            blend([0.16, 0.14, 0.14], hole);
        }
        Ground {
            height,
            tint,
            kind: (gravel * 125.0 + wash * 80.0) * (1.0 - pan) - dust * 25.0 - pan * 150.0,
        }
    }
}

/// Whether x/z lies in or right beside a blast pattern's square.
fn near_pattern(x: f64, z: f64) -> bool {
    let reach = BLAST_SPACING * 3.0 + 1.0;
    BLAST_PATTERNS
        .iter()
        .any(|&(cx, cz, ..)| (x - cx).abs() < reach && (z - cz).abs() < reach)
}

/// Distance to the nearest drilled blast hole within a cone's reach.
fn nearest_hole(x: f64, z: f64) -> Option<f64> {
    let reach = CONE_RADIUS + 0.2;
    BLAST_PATTERNS
        .iter()
        .find_map(|&(cx, cz, turn, rows, columns)| {
            let (dx, dz) = (x - cx, z - cz);
            let span = BLAST_SPACING * 3.0;
            if dx.abs() > span || dz.abs() > span {
                return None;
            }
            let (sin, cos) = turn.sin_cos();
            let nearest = |along: f64, count: usize| {
                let half = (count as f64 - 1.0) / 2.0;
                let hole = (along / BLAST_SPACING + half)
                    .round()
                    .clamp(0.0, half * 2.0);
                (hole, along - (hole - half) * BLAST_SPACING)
            };
            let (column, along) = nearest(dx * cos + dz * sin, columns);
            let (row, across) = nearest(dz * cos - dx * sin, rows);
            // Half have been filled in again, and none of the rest was drilled dead on its
            // mark or left as large a heap as the next.
            let [kept, off_x, off_z, size] =
                cell_hash(column as i64 + (cx * 8.0) as i64, row as i64).map(f64::from);
            let d = length(along + (off_x - 0.5) * 0.9, across + (off_z - 0.5) * 0.9)
                * (1.0 + size * 0.7);
            (kept < 0.5 && d < reach).then_some(d)
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Any band split gives the same pixels.
    #[test]
    fn detail_is_independent_of_the_band_split() {
        let size = QUARRY_SOIL_SIZE;
        let base = vec![160u8; 24 * size * 4];
        let mut whole = base.clone();
        shade_detail(&mut whole, 900);
        let mut split = base;
        let (upper, lower) = split.split_at_mut(11 * size * 4);
        shade_detail(upper, 900);
        shade_detail(lower, 911);
        assert_eq!(whole, split);
    }

    /// The floor gains light and dark at a tank's scale without drifting in value.
    #[test]
    fn detail_varies_the_floor_and_keeps_its_value() {
        let size = QUARRY_SOIL_SIZE;
        let mut pixels = vec![160u8; 96 * size * 4];
        shade_detail(&mut pixels, 700);
        let reds: Vec<f64> = pixels
            .as_chunks::<4>()
            .0
            .iter()
            .map(|p| f64::from(p[0]))
            .collect();
        let mean = reds.iter().sum::<f64>() / reds.len() as f64;
        let spread =
            (reds.iter().map(|r| (r - mean).powi(2)).sum::<f64>() / reds.len() as f64).sqrt();
        assert!((145.0..175.0).contains(&mean), "{mean}");
        assert!((4.0..30.0).contains(&spread), "{spread}");
    }
}
