//! The tread print's image (`effects_track_print`): crates/render's track_mark.wgsl
//! baked into four variants, so a print reads as one cleat's bar pressed across the
//! belt, its edges broken by the ground's grain, with a pale rim of thrown earth past it,
//! rather than a flat box. The shader takes its grain from the print's place on the ground; here
//! each variant takes it from a place of its own, and Tracks.luau gives the prints the
//! variants in turn.
//!
//! The atlas is 2 × 2 cells, each one print: across the track along the image's width,
//! along it down the height. Its colour is the mark colour's brightening over
//! [`PRINT_TINT`], so the print's tint is the mark colour times that; its alpha is the shader's opacity before the
//! print's strength, TRACK_OPACITY and the age fade, which Tracks.luau applies.

use crate::bake::Image;

/// One print's cell in pixels: across the track, then along it, in the print's 2:1
/// proportion (TrackLook.MARK_WIDTH × MARK_LENGTH).
const CELL: (usize, usize) = (64, 32);
/// The print's size on the ground at vehicle scale 1 (m), which sets the grain's size.
const PRINT_SIZE: (f64, f64) = (0.48, 0.24);
/// Where on the ground each variant takes its grain from (m): far enough apart that
/// the four share no noise cell.
const VARIANT_GROUND: [(f64, f64); 4] = [(3.1, 7.7), (19.4, 2.3), (11.9, 31.6), (40.2, 23.5)];
/// The shader's brightest tint, which the image's colour is a fraction of.
pub const PRINT_TINT: f64 = 3.0;
/// The tint of the rim of earth past a cleat, where its bar ends along the print, and how
/// far (in prints) the bar sweeps back at the belt's edges.
const RIM_TINT: f64 = 2.7;
const BAR_END: f64 = 0.72;
const CHEVRON: f64 = 0.24;

fn fract(x: f64) -> f64 {
    x - x.floor()
}

fn smoothstep(edge0: f64, edge1: f64, x: f64) -> f64 {
    let t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

/// track_mark.wgsl's `track_hash`.
fn hash(x: f64, y: f64) -> f64 {
    let mut q = [fract(x * 0.1031), fract(y * 0.1031), fract(x * 0.1031)];
    let d = q[0] * (q[1] + 33.33) + q[1] * (q[2] + 33.33) + q[2] * (q[0] + 33.33);
    q = q.map(|v| v + d);
    fract((q[0] + q[1]) * q[2])
}

/// track_mark.wgsl's `track_noise`: smoothed value noise.
fn noise(x: f64, y: f64) -> f64 {
    let (cx, cy) = (x.floor(), y.floor());
    let (fx, fy) = (x - cx, y - cy);
    let (ux, uy) = (fx * fx * (3.0 - 2.0 * fx), fy * fy * (3.0 - 2.0 * fy));
    let a = hash(cx, cy);
    let b = hash(cx + 1.0, cy);
    let c = hash(cx, cy + 1.0);
    let d = hash(cx + 1.0, cy + 1.0);
    let bottom = a + (b - a) * ux;
    let top = c + (d - c) * ux;
    bottom + (top - bottom) * uy
}

/// The print's colour fraction and alpha at `(u, v)` (0..1 across and along the print)
/// whose ground is at `(x, z)` m.
fn print_at(u: f64, v: f64, x: f64, z: f64) -> (f64, f64) {
    let across = (u * 2.0 - 1.0).abs();
    let grain = noise(x * 4.5, z * 4.5) * 0.6 + noise(x * 11.0, z * 11.0) * 0.4;
    let side = 1.0 - smoothstep(0.7, 1.0, across + (grain - 0.5) * 0.25);
    // The bar sweeps back a little toward the belt's edges.
    let along = v + across * CHEVRON - CHEVRON * 0.5 + (grain - 0.5) * 0.12;
    let bar =
        smoothstep(0.08, 0.22, along) * (1.0 - smoothstep(BAR_END - 0.08, BAR_END + 0.04, along));
    // Past its end lies the earth it threw up, paler and thin.
    let rim = smoothstep(BAR_END, BAR_END + 0.07, along) * (1.0 - smoothstep(0.86, 0.98, along));
    let tint = 1.05 + (RIM_TINT - 1.05) * rim;
    let alpha = side * (bar * (0.72 + 0.4 * grain)).max(rim * 0.42);
    (tint / PRINT_TINT, alpha.clamp(0.0, 1.0))
}

/// The tread print atlas, named as the exporter's other images are.
pub fn track_print() -> (String, Image) {
    let (width, height) = (CELL.0 * 2, CELL.1 * 2);
    let mut pixels = Vec::with_capacity(width * height * 4);
    for py in 0..height {
        for px in 0..width {
            let variant = (py / CELL.1) * 2 + px / CELL.0;
            let u = ((px % CELL.0) as f64 + 0.5) / CELL.0 as f64;
            let v = ((py % CELL.1) as f64 + 0.5) / CELL.1 as f64;
            let (gx, gz) = VARIANT_GROUND[variant];
            let (shade, alpha) = print_at(u, v, gx + u * PRINT_SIZE.0, gz + v * PRINT_SIZE.1);
            let grey = (shade * 255.0).round() as u8;
            pixels.extend_from_slice(&[grey, grey, grey, (alpha * 255.0).round() as u8]);
        }
    }
    let image = Image {
        width,
        height,
        channels: 4,
        pixels,
    };
    ("effects_track_print".to_string(), image)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn prints_are_densest_in_the_middle_and_fade_toward_their_edges() {
        let (_, image) = track_print();
        let alpha = |x: usize, y: usize| image.pixels[(y * image.width + x) * 4 + 3];
        for variant in 0..4 {
            let (ox, oy) = ((variant % 2) * CELL.0, (variant / 2) * CELL.1);
            let middle = alpha(ox + CELL.0 / 2, oy + CELL.1 / 2);
            let rim = alpha(ox, oy + CELL.1 / 2);
            let end = alpha(ox + CELL.0 / 2, oy);
            assert!(middle > 100, "variant {variant}'s middle is {middle}");
            assert!(
                rim < middle / 2,
                "variant {variant}'s rim {rim} vs {middle}"
            );
            assert!(end < middle, "variant {variant}'s end {end} vs {middle}");
        }
    }
}
