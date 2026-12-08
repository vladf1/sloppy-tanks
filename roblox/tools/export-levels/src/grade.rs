//! The hue-specific steps of the original's colour grade, applied to the colours the
//! port ships.
//!
//! The original grades its whole frame after tone mapping (output.wgsl `grade`): lime
//! foliage turns toward a deeper, cooler green, orange earth gives up some chroma and
//! broad foliage greens a little. Roblox's ColorCorrectionEffect has one saturation
//! and contrast for every colour, so the port grades the albedos instead: lighting
//! keeps a surface's hue, so grading the colour that light multiplies lands close to
//! grading the lit pixel. The steps' strengths are Pine Village's (theme.rs `Grade`:
//! foliage 1, earth 0.45), whose meadows the other maps' palettes share; the theme's
//! overall saturation and contrast stay with the ColorCorrectionEffect (Look.luau).

use glam::DVec3;

const LIME_HUE: f64 = 0.215;
const EARTH_HUE: f64 = 0.088;
const MEADOW_HUE: f64 = 0.27;
const MEADOW_CALM: f64 = 0.2;
/// The share of saturation the grade takes from the most orange earth.
const EARTH_CALM: f64 = 0.32;
const FOLIAGE: f64 = 1.0;
const EARTH: f64 = 0.45;

fn smoothstep(edge0: f64, edge1: f64, x: f64) -> f64 {
    let t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

fn luminance(c: DVec3) -> f64 {
    c.dot(DVec3::new(0.2126, 0.7152, 0.0722))
}

/// output.wgsl `hue_of`: 0..1 around the colour wheel, red at 0.
fn hue_of(c: DVec3) -> f64 {
    let high = c.max_element();
    let chroma = high - c.min_element();
    if chroma <= 1e-5 {
        return 0.0;
    }
    let h = if high == c.x {
        (c.y - c.z) / chroma
    } else if high == c.y {
        (c.z - c.x) / chroma + 2.0
    } else {
        (c.x - c.y) / chroma + 4.0
    };
    (h / 6.0 + 1.0).fract()
}

fn hue_band(hue: f64, center: f64, width: f64) -> f64 {
    let d = ((hue - center + 0.5).rem_euclid(1.0) - 0.5).abs();
    1.0 - smoothstep(width * 0.5, width, d)
}

/// A linear colour with the grade's hue steps applied.
pub fn hues(color: DVec3) -> DVec3 {
    let high = color.max_element();
    let chroma = high - color.min_element();
    let colourful = chroma / high.max(1e-4);
    if colourful <= 0.05 {
        return color;
    }
    let hue = hue_of(color);
    let vivid = smoothstep(0.05, 0.25, colourful);
    let mut c = color;
    let lime = hue_band(hue, LIME_HUE, 0.08) * FOLIAGE * vivid;
    c.x *= 1.0 - 0.32 * lime;
    c.y *= 1.0 - 0.02 * lime;
    c.z += (c.y * 0.3 - c.z) * 0.12 * lime;
    let earth = hue_band(hue, EARTH_HUE, 0.06) * EARTH * smoothstep(0.2, 0.5, colourful);
    let meadow = hue_band(hue, MEADOW_HUE, 0.12) * FOLIAGE * vivid;
    let saturation = (1.0 - EARTH_CALM * earth) * (1.0 - MEADOW_CALM * meadow);
    let grey = DVec3::splat(luminance(c));
    (grey + (c - grey) * saturation).max(DVec3::ZERO)
}

/// The grade for a colour that multiplies a texture's texels, which the export grades
/// on their own: `under` is the texture's ungraded colour there. The port draws this
/// times `hues(under)`, so the product it shows is `hues(color × under)`, graded once
/// as the original grades its lit pixel. Grading both factors took the lime step's red
/// twice off textured foliage, turning its leaves teal.
pub fn hues_over(color: DVec3, under: DVec3) -> DVec3 {
    let product = hues(color * under);
    let texel = hues(under);
    let share = |k: usize| {
        if texel[k] > 1e-5 {
            product[k] / texel[k]
        } else {
            color[k]
        }
    };
    DVec3::new(share(0), share(1), share(2))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn greys_pass_through() {
        let grey = DVec3::splat(0.18);
        assert_eq!(hues(grey), grey);
    }

    #[test]
    fn lime_loses_red() {
        let lime = DVec3::new(0.3, 0.5, 0.05);
        let graded = hues(lime);
        assert!(graded.x / graded.y < lime.x / lime.y * 0.9);
    }

    #[test]
    fn a_textured_product_is_graded_once() {
        // A lime leaf tint over the sprig texture's green, both lime.
        let tint = DVec3::new(0.35, 0.42, 0.2);
        let texel = DVec3::new(0.16, 0.23, 0.056);
        let drawn = hues_over(tint, texel) * hues(texel);
        let once = hues(tint * texel);
        assert!((drawn - once).length() < 1e-12);
        let twice = hues(tint) * hues(texel);
        assert!(
            twice.x < once.x * 0.8,
            "grading both factors takes red twice"
        );
    }
}
