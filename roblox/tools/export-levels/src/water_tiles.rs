//! The moving water's repeating tiles, drawn from the original's wave page
//! (`crates/render/src/shaders/effects/water_waves.wgsl`), for the port's
//! water.
//!
//! The original shades its waves per pixel. Roblox runs no custom shader and lets no game
//! script set a normal map that is not an uploaded asset, so the port paints them:
//! [`swell`], the still shade the water's own mesh draws through, and [`lace`], the foam's
//! web along the walls and hulls. The water lies still: scrolling a Texture over it, like
//! moving a part, had Roblox draw every shadow map again each frame (5% of the village's).

use glam::{DVec2, DVec3};

use crate::bake::{Image, linear_to_srgb};

/// Texels along a tile's side.
const SIDE: usize = 512;
/// The metres a swell tile spans (`harbor_water`, `bake_creek`), and its mean light.
pub const SWELL_TILE: f64 = 19.0;
pub const SWELL_MEAN: f64 = 0.5;
const SWELL_COLORS: usize = 64;
/// How strongly the slopes' lit and lee sides show, and the sun's way over the tile.
const SLOPE: f64 = 0.036;
const SUNWARD: DVec2 = DVec2::new(-0.8, 0.6);
/// What a crest adds to the light, per channel, and how much of it.
const CREST: DVec3 = DVec3::new(1.5, 1.1, 0.95);
const CREST_GLINT: f64 = 0.55;

fn smoothstep(edge0: f64, edge1: f64, x: f64) -> f64 {
    let t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

/// `wave_hash`.
fn hash(cell: DVec2, period: DVec2) -> DVec2 {
    let c = cell - (cell / period).floor() * period;
    let q = (DVec3::new(c.x, c.y, c.x) * DVec3::new(0.1031, 0.1030, 0.0973) + 0.137).fract();
    let r = q + q.dot(DVec3::new(q.y, q.z, q.x) + 33.33);
    ((DVec2::splat(r.x) + DVec2::new(r.y, r.z)) * DVec2::new(r.z, r.y)).fract()
}

/// `wave_noise`: gradient noise repeating every `period` cells.
pub fn noise(p: DVec2, period: DVec2) -> f64 {
    let i = p.floor();
    let f = p - i;
    let u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    let at = |corner: DVec2| (hash(i + corner, period) * 2.0 - 1.0).dot(f - corner);
    let mix = |a: f64, b: f64, t: f64| a + (b - a) * t;
    mix(
        mix(at(DVec2::ZERO), at(DVec2::X), u.x),
        mix(at(DVec2::Y), at(DVec2::ONE), u.x),
        u.y,
    )
}

/// The surface's height, about -0.5 to 0.5: long rollers across the wind, bent, with two
/// sizes of chop on them. The original's ridged trains (`wave_height`) read as chop under
/// its own lighting; painted, their sharp crests drew white strands like marble's.
fn height(uv: DVec2) -> f64 {
    let bend = DVec2::new(
        noise(uv * 3.0 + 1.7, DVec2::splat(3.0)),
        noise(uv * 3.0 + DVec2::new(5.2, 8.1), DVec2::splat(3.0)),
    ) * 0.07;
    let q = uv + bend;
    let train = |cells: DVec2, shift: f64| noise(q * cells + shift, cells);
    train(DVec2::new(5.0, 9.0), 0.0) * 0.6
        + train(DVec2::new(13.0, 21.0), 3.0) * 0.45
        + train(DVec2::new(31.0, 43.0), 7.0) * 0.3
}

/// `lace_seam`.
fn seam(p: DVec2, period: DVec2) -> f64 {
    let cell = p.floor();
    let (mut nearest, mut second) = (9.0f64, 9.0f64);
    for y in -1..=1 {
        for x in -1..=1 {
            let at = cell + DVec2::new(x as f64, y as f64);
            let d = (p - at - 0.1 - 0.8 * hash(at + 11.0, period)).length();
            second = second.min(d.max(nearest));
            nearest = nearest.min(d);
        }
    }
    second - nearest
}

/// `wave_lace`: 1 along the threads of the web foam leaves as it breaks up.
fn web(uv: DVec2) -> f64 {
    let bend = DVec2::new(
        noise(uv * 11.0 + 2.3, DVec2::splat(11.0)),
        noise(uv * 11.0 + DVec2::new(7.9, 4.4), DVec2::splat(11.0)),
    ) * 0.05;
    let q = uv + bend;
    let broad = 1.0 - smoothstep(0.0, 0.62, seam(q * 7.0, DVec2::splat(7.0)));
    let fine = 1.0 - smoothstep(0.0, 0.7, seam(q * 17.0 + 0.4, DVec2::splat(17.0)));
    let drift = 0.5 + 0.8 * noise(uv * 5.0, DVec2::splat(5.0));
    (broad.max(fine * 0.8) * 0.72 + broad * fine * 0.3 + (drift - 0.5) * 0.35).clamp(0.0, 1.0)
}

fn tile(channels: usize, texel: impl Fn(DVec2) -> [f64; 4]) -> Image {
    let mut pixels = Vec::with_capacity(SIDE * SIDE * channels);
    for row in 0..SIDE {
        for col in 0..SIDE {
            let uv = (DVec2::new(col as f64, row as f64) + 0.5) / SIDE as f64;
            let texel = texel(uv);
            pixels.extend(texel[..channels].iter().map(|v| (v * 255.0).round() as u8));
        }
    }
    Image {
        width: SIDE,
        height: SIDE,
        channels,
        pixels,
    }
}

/// The water's still shade, an opaque tile the water's own mesh draws through: each slope
/// lighter toward the sun and darker away from it, small crests a little paler. It
/// averages [`SWELL_MEAN`], which the mesh's colours are divided by, and is painted in
/// few colours so it downloads small.
pub fn swell() -> Image {
    let step = SUNWARD / SIDE as f64;
    let mut image = tile(3, |uv| {
        let toward_sun = (height(uv - step) - height(uv + step)) / (2.0 * step.length());
        let h = height(uv);
        let shade = 1.0 + (toward_sun * SLOPE).clamp(-0.3, 0.42) + h * 0.32;
        let crest = smoothstep(0.2, 0.42, h + toward_sun * 0.012) * CREST_GLINT;
        let light = (DVec3::splat(shade) + CREST * crest) * SWELL_MEAN;
        let c = |v: f64| linear_to_srgb(v.clamp(0.0, 1.0));
        [c(light.x), c(light.y), c(light.z), 1.0]
    });
    crate::palette::limit(&mut [&mut image.pixels], SWELL_COLORS);
    image
}

/// The foam's web: white, covering along its threads.
pub fn lace() -> (String, Image) {
    let image = tile(4, |uv| [1.0, 1.0, 1.0, smoothstep(0.3, 0.8, web(uv))]);
    ("water_lace".into(), image)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A sheet repeats dozens of times: its tile must meet itself on both axes.
    #[test]
    fn the_tiles_meet_themselves() {
        for k in 0..32 {
            let along = k as f64 / 32.0;
            for field in [height as fn(DVec2) -> f64, web] {
                let across = field(DVec2::new(0.0, along)) - field(DVec2::new(1.0, along));
                let down = field(DVec2::new(along, 0.0)) - field(DVec2::new(along, 1.0));
                assert!(across.abs() < 1e-6 && down.abs() < 1e-6, "seam at {along}");
            }
        }
    }

    /// The swell keeps the mesh's colour on average, in few colours, without glare.
    #[test]
    fn the_swell_averages_its_mean() {
        let image = swell();
        let light: Vec<f64> = image
            .pixels
            .iter()
            .map(|&v| crate::bake::srgb_to_linear(v as f64 / 255.0))
            .collect();
        let mean = light.iter().sum::<f64>() / light.len() as f64;
        assert!((mean / SWELL_MEAN - 1.0).abs() < 0.12, "mean {mean}");
        assert!(crate::palette::png(&image.pixels, SIDE, SIDE).is_some());
    }
}
