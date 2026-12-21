//! Dusty Dig's floor between the grain and the broad relief: what a tank's own length
//! of ground holds. Rough clods and gravel fans, dry washes, pans of dried silt, tongues
//! of pale blown dust and the cones of cuttings round the drilled blast holes. It is
//! baked over the soil and its relief (`quarry_relief.rs`) as one height field, lit by
//! the raking sun, a tint per material and the ground kind (alpha) that turns the
//! shader's own grit and mud cracks up or down, so the floor pays nothing for it.
//!
//! Like the soil it is a pure function of the pixel: any row split gives the same bytes.

use super::quarry_relief::{DIRECT_SHARE, SRGB_EXPONENT, SUN_DIRECTION, smooth};
use super::quarry_soil::{
    BLAST_PATTERNS, BLAST_SPACING, QUARRY_SOIL_SIZE, QUARRY_TERRAIN_EXTENT, noise, road_distance,
    rock_distance, rocks_near_row, soil_noise,
};

/// Metres one soil pixel spans.
const PIXEL: f64 = QUARRY_TERRAIN_EXTENT / (QUARRY_SOIL_SIZE - 1) as f64;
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
type Fields = [f32; 8];

impl Ground {
    /// Packed ground, left as the soil below it is.
    const BARE: Self = Self {
        height: 0.0,
        tint: [1.0; 3],
        kind: 0.0,
    };
}

/// Shade the detail into soil rows starting at `start` (RGBA8, sRGB colour, the
/// ground kind in alpha).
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
        let z = world(r * FIELD_STEP);
        let rocks = rocks_near_row(z, FAN_REACH.1);
        lattice.extend(
            (0..columns).map(|c| fields_at(&rocks, world(c * FIELD_STEP), z, crossings[c])),
        );
    }
    let mut between = vec![Fields::default(); columns];
    let mut ground_row = |row: usize, out: &mut [Ground]| {
        let r = row / FIELD_STEP - first;
        let t = (row % FIELD_STEP) as f32 / FIELD_STEP as f32;
        let (above, below) = lattice[r * columns..(r + 2) * columns].split_at(columns);
        for ((out, a), b) in between.iter_mut().zip(above).zip(below) {
            *out = std::array::from_fn(|k| a[k] + (b[k] - a[k]) * t);
        }
        let z = world(row);
        for (cell, out) in out.chunks_mut(FIELD_STEP).enumerate() {
            let (a, b) = (between[cell], between[cell + 1]);
            if a == Fields::default() && b == Fields::default() {
                out.fill(Ground::BARE);
                continue;
            }
            for (step, out) in out.iter_mut().enumerate() {
                let t = step as f32 / FIELD_STEP as f32;
                let fields = std::array::from_fn(|k| a[k] + (b[k] - a[k]) * t);
                *out = ground_at(&fields, world(cell * FIELD_STEP + step), z);
            }
        }
    };
    let mut above = vec![Ground::BARE; size];
    let mut row_of = vec![Ground::BARE; size];
    ground_row(start.saturating_sub(1), &mut above);
    let [lx, ly, lz] = SUN_DIRECTION.map(|v| v as f32);
    let (exponent, direct) = (SRGB_EXPONENT as f32, DIRECT_SHARE as f32);
    let rate = 1.0 / PIXEL as f32;
    for (offset, out) in pixels.chunks_exact_mut(size * 4).enumerate() {
        ground_row(start + offset, &mut row_of);
        let mut before = row_of[0].height;
        for ((pixel, here), up) in out
            .as_chunks_mut::<4>()
            .0
            .iter_mut()
            .zip(&row_of)
            .zip(&above)
        {
            if *here == Ground::BARE && before == 0.0 && up.height == 0.0 {
                continue;
            }
            let sx = (here.height - before) * rate;
            let sz = (here.height - up.height) * rate;
            before = here.height;
            let facing = (ly - sx * lx - sz * lz) / (1.0 + sx * sx + sz * sz).sqrt() / ly;
            let sun = (1.0 + direct * (facing.max(0.0) - 1.0)).min(1.5);
            for k in 0..3 {
                // The sRGB curve about 1, to its second order: the multipliers stay near it.
                let away = here.tint[k] * sun - 1.0;
                let scale = if away.abs() < 0.4 {
                    1.0 + exponent * away * (1.0 + 0.5 * (exponent - 1.0) * away)
                } else {
                    (1.0 + away).powf(exponent)
                };
                pixel[k] = (f32::from(pixel[k]) * scale).round().clamp(0.0, 255.0) as u8;
            }
            pixel[3] = (f32::from(pixel[3]) + here.kind).round().clamp(0.0, 255.0) as u8;
        }
        std::mem::swap(&mut above, &mut row_of);
    }
}

fn world(i: usize) -> f64 {
    (i as f64 / (QUARRY_SOIL_SIZE - 1) as f64 - 0.5) * QUARRY_TERRAIN_EXTENT
}

/// How far the stone a rock sheds fans out from its foot, metres (range).
const FAN_REACH: (f64, f64) = (1.6, 7.0);
/// Crest to crest of the wind's ripples, and their height, metres.
const RIPPLE_LENGTH: f64 = 0.95;
const RIPPLE_HEIGHT: f32 = 0.045;

/// Noise about a tank's length across, which frays the edges of the fields below.
fn middle_noise(table: &[f32], x: f64, z: f64) -> f64 {
    noise(table, x * 0.42 + 5.0, z * 0.42 - 9.0)
}

/// Where the ground is broken: in fans of stone below the rocks (footprints `rocks`)
/// and a few fields out on the yard. The rest lies smooth, packed by wind and wheels.
fn broken_field(table: &[f32], rocks: &[[f64; 5]], x: f64, z: f64, middle: f64) -> f64 {
    let field = noise(table, x * 0.07 + 63.0, z * 0.09 + 12.0);
    let yard = smooth(0.6, 0.8, field + (middle - 0.5) * 0.45);
    // A fan runs far out on some sides of a rock and hardly at all on others.
    let run = smooth(0.35, 0.75, noise(table, x * 0.13 - 51.0, z * 0.13 + 27.0));
    let reach = FAN_REACH.0 + (FAN_REACH.1 - FAN_REACH.0) * run;
    let away = rock_distance(rocks, x, z, FAN_REACH.1) + (middle - 0.5) * 2.0;
    yard.max(1.0 - smooth(0.2 * reach, reach, away))
}

/// How broken the open ground is at x/z, 0..1: where loose stone gathers.
pub(super) fn broken_ground(x: f64, z: f64) -> f64 {
    let table = soil_noise();
    let rocks = rocks_near_row(z, FAN_REACH.1);
    broken_field(table, &rocks, x, z, middle_noise(table, x, z))
}

/// The broad fields at x/z. `rocks` are the footprints near the row, `crossing` the sine
/// of the east/west road's wander at `x`.
fn fields_at(rocks: &[[f64; 5]], x: f64, z: f64, crossing: f64) -> Fields {
    let table = soil_noise();
    let road = 1.0 - smooth(3.4, 5.2, road_distance(x, z, crossing));
    let open = 1.0 - road;
    let middle = middle_noise(table, x, z);
    let broken = broken_field(table, rocks, x, z, middle) * open;
    // Pale dust the wind has drawn out along x, smoothing what it covers.
    let tongue = noise(table, x * 0.055 + 29.0, z * 0.3 - 71.0) * 0.72 + middle * 0.28;
    let dust = smooth(0.52, 0.72, tongue) * (1.0 - broken * 0.7) * (0.35 + 0.65 * open);
    // Clods crowd together and thin out; packed ground has none.
    let crowd = smooth(0.25, 0.75, noise(table, x * 0.7 - 5.0, z * 0.7 + 44.0));
    let rough = broken * (0.25 + 0.75 * crowd) * (1.0 - dust * 0.75) * (0.3 + 0.7 * open);
    // Loose sand rippled across the wind, in fields between the packed ground, each
    // crest dying out along its run.
    let field = noise(table, x * 0.06 + 91.0, z * 0.075 - 33.0) + (middle - 0.5) * 0.3;
    let ripples = smooth(0.54, 0.72, field) * (1.0 - broken) * open * (0.35 + 0.65 * crowd);
    // Dry washes: shallow channels winding down the yard, floored with coarse grit.
    let run = (noise(table, x * 0.045 - 13.0, z * 0.06 + 81.0) - 0.5).abs()
        + (middle - 0.5).abs() * 0.012;
    let wash = smooth(0.034, 0.012, run)
        * smooth(0.45, 0.62, noise(table, x * 0.028 + 3.0, z * 0.028 + 57.0))
        * open;
    // Pans: puddled silt that dried pale, smooth and cracked.
    let puddle = noise(table, x * 0.05 - 37.0, z * 0.05 + 101.0) + (middle - 0.5) * 0.12;
    let pan = smooth(0.66, 0.73, puddle) * (1.0 - dust * 0.6) * open;
    let mut fields = Fields::default();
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

/// The floor's own detail at x/z, where the broad fields are `fields`.
fn ground_at(fields: &Fields, x: f64, z: f64) -> Ground {
    let table = soil_noise();
    let [broken, dust, rough, ripples, bend, wash, pan, drilled] = *fields;
    if broken + ripples + wash + pan + drilled == 0.0 {
        // Packed ground, most of the floor: at most a film of dust.
        return Ground {
            height: 0.0,
            tint: [0.15, 0.18, 0.22].map(|pale| 1.0 + pale * dust * 0.85),
            kind: -dust * 25.0,
        };
    }
    let lump = noise(table, x * 3.9 + 17.0, z * 3.9) as f32;
    let clod = noise(table, x * 1.6, z * 1.6 + 33.0) as f32;
    let mut height = ((clod - 0.5) + (lump - 0.5)) * 0.1 * rough;
    if ripples > 0.0 {
        let along = x + z * 0.35 + f64::from(bend + (clod - 0.5) * 0.35);
        let phase = (along * std::f64::consts::TAU / RIPPLE_LENGTH) as f32;
        // Long backs and short lee faces.
        let wave = phase.sin() + 0.3 * (phase * 2.0 + 0.9).sin();
        height += wave * RIPPLE_HEIGHT * 0.5 * ripples;
    }
    let mut tint = [1.0f32; 3];
    let mut blend = |colour: [f32; 3], amount: f32| {
        for (tint, colour) in tint.iter_mut().zip(colour) {
            *tint += (*tint * colour - *tint) * amount;
        }
    };
    // Gravel: darker, greyer stone among pale chips.
    if broken > 0.0 {
        let chips = ((lump - 0.35) / 0.3).clamp(0.0, 1.0);
        blend([0.74, 0.78, 0.84], broken * (0.35 + 0.65 * chips) * 0.8);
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
        kind: (broken * 70.0 + wash * 60.0) * (1.0 - pan) - dust * 25.0 - pan * 150.0,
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
                along
                    - ((along / BLAST_SPACING + half)
                        .round()
                        .clamp(0.0, half * 2.0)
                        - half)
                        * BLAST_SPACING
            };
            let d = crate::geometry::math::js_hypot2(
                nearest(dx * cos + dz * sin, columns),
                nearest(dz * cos - dx * sin, rows),
            );
            (d < reach).then_some(d)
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
