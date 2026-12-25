//! The hue-specific steps of the original's colour grade, applied to the colours the
//! port ships.
//!
//! The original grades its whole frame after tone mapping (output.wgsl `grade`): lime
//! foliage turns toward a deeper, cooler green, orange earth gives up some chroma and
//! broad foliage greens a little. Roblox's ColorCorrectionEffect has one saturation
//! and contrast for every colour, so the port grades the albedos instead. The steps
//! scale an albedo's channels as they would the lit pixel's, but which steps apply is
//! read from the colour the albedo shows in sunlight ([`SUNLIT`]): the sun is warmer
//! than white, so a dry lawn whose albedo sits at the lime band's yellow edge lights
//! well clear of it, and grading the albedo's own hue took its red (the Neighborhood's
//! lawn read hue 58 against the web's 50). Each map's scenery and ground take its own
//! theme's strengths ([`set_map`]); textures several maps share take [`SHARED`]'s, which
//! [`hues_over`] allows for. The theme's overall saturation, contrast and gain stay with
//! the ColorCorrectionEffect (Look.luau).

use std::cell::Cell;

use glam::DVec3;

/// How strongly the hue steps apply (theme.rs `Grade::foliage` and `Grade::earth`).
#[derive(Clone, Copy)]
struct Strength {
    foliage: f64,
    earth: f64,
}

/// What shared textures, covers and vehicles take: theme.rs's `GRADE`.
const SHARED: Strength = Strength {
    foliage: 1.0,
    earth: 0.45,
};

thread_local! {
    static CURRENT: Cell<Strength> = const { Cell::new(SHARED) };
}

/// Grades what this thread bakes from here on as map `id`'s own; `None` as shared.
pub fn set_map(id: Option<&str>) {
    let (foliage, earth) = match id {
        Some("Village") => (1.0, 0.1),
        Some("Harbor") => (0.6, 0.3),
        Some("Quarry") => (0.5, 0.2),
        Some("Neighborhood") => (1.0, 0.5),
        _ => (SHARED.foliage, SHARED.earth),
    };
    CURRENT.set(Strength { foliage, earth });
}

/// The colour of the light on sunlit open ground, linear and red at 1: the sun (theme.rs
/// `Theme::Village` 0xffeacc at 4.0, 41° up) plus the sky fill (0x9eb6da at 1.8). The
/// Neighborhood's sun gives (1, 0.91, 0.86), Dusty Dig's (1, 0.96, 0.99) and Harbor's
/// low golden one (1, 0.8, 0.72); textures shared across maps take one light, the
/// meadow maps'.
const SUNLIT: DVec3 = DVec3::new(1.0, 0.926, 0.879);

const LIME_HUE: f64 = 0.215;
const EARTH_HUE: f64 = 0.088;
const MEADOW_HUE: f64 = 0.27;
const MEADOW_CALM: f64 = 0.2;
/// The share of saturation the grade takes from the most orange earth.
const EARTH_CALM: f64 = 0.32;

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

/// A linear colour with the current map's hue steps applied.
pub fn hues(color: DVec3) -> DVec3 {
    graded(color, CURRENT.get())
}

/// A shared texture's texel with the hue steps every map's copy of it takes.
pub fn shared_hues(color: DVec3) -> DVec3 {
    graded(color, SHARED)
}

fn graded(color: DVec3, strength: Strength) -> DVec3 {
    // Greys stay grey: in the sun's warmth they sit far below the bands' chroma.
    if color.max_element() - color.min_element() <= 0.05 * color.max_element() {
        return color;
    }
    let lit = color * SUNLIT;
    let high = lit.max_element();
    let chroma = high - lit.min_element();
    let colourful = chroma / high.max(1e-4);
    let hue = hue_of(lit);
    let vivid = smoothstep(0.05, 0.25, colourful);
    let mut c = color;
    let lime = hue_band(hue, LIME_HUE, 0.08) * strength.foliage * vivid;
    c.x *= 1.0 - 0.32 * lime;
    c.y *= 1.0 - 0.02 * lime;
    c.z += (c.y * 0.3 - c.z) * 0.12 * lime;
    let earth = hue_band(hue, EARTH_HUE, 0.06) * strength.earth * smoothstep(0.2, 0.5, colourful);
    let meadow = hue_band(hue, MEADOW_HUE, 0.12) * strength.foliage * vivid;
    let saturation = (1.0 - EARTH_CALM * earth) * (1.0 - MEADOW_CALM * meadow);
    let grey = DVec3::splat(luminance(c));
    (grey + (c - grey) * saturation).max(DVec3::ZERO)
}

/// The grade for a colour that multiplies a shared texture's texels, which the export
/// grades on their own: `under` is the texture's ungraded colour there. The port draws
/// this times `shared_hues(under)`, so the product it shows is `hues(color × under)`,
/// graded once as the original grades its lit pixel. Grading both factors took the lime
/// step's red twice off textured foliage, turning its leaves teal.
pub fn hues_over(color: DVec3, under: DVec3) -> DVec3 {
    over(color, under, shared_hues(under))
}

/// [`hues_over`] for a map's own ground image, graded with its map's strengths.
pub fn hues_over_ground(color: DVec3, under: DVec3) -> DVec3 {
    over(color, under, hues(under))
}

fn over(color: DVec3, under: DVec3, texel: DVec3) -> DVec3 {
    let product = hues(color * under);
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

    /// A dry lawn's albedo (the Neighborhood's, linear hue 56) lights warmer than the
    /// lime band, so it keeps its red, as the original's lit lawn does.
    #[test]
    fn sunlit_dry_grass_keeps_its_red() {
        let lawn = DVec3::new(0.12, 0.115, 0.05);
        assert!(hues(lawn).x > lawn.x * 0.97, "{:?}", hues(lawn));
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
