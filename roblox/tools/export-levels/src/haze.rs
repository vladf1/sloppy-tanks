//! The original's aerial haze over the far scenery, baked into its colours as the
//! seated view sees it.
//!
//! The original hazes every surface past its haze start in the shader (common.wgsl
//! `aerial_haze`: `haze_weights`, `haze_kept`, `haze_inscatter`): the far ranges and
//! valley slopes go to a hazed blue-grey and melt into the sky toward the far plane.
//! Roblox's Atmosphere has its own, unpublished law and, at a strength that leaves the
//! overhead field clear, left the ranges green under a saturated sky. The port bakes the
//! original's haze instead, for an eye in the turret at the arena's centre looking along
//! the ground (full strength, `haze_weights` level 1). The overhead camera never sees
//! that far: within the arena and the clear band round it (`clear_half_size`, faded
//! over `clear_fade`) the haze keeps only `arena_share` of its near layer, which over
//! the arena's 60 m comes to a percent or two.
//!
//! The haze adds light, where a vertex colour only multiplies: a vertex takes the
//! surface's colour the haze keeps plus the in-scattered light over the original's
//! lighting of that vertex (standard.wgsl: sun and hemisphere fill over π), and a
//! textured one that over the texture's mean colour round it.

use glam::DVec3;

use crate::bake::{Baked, srgb_to_linear};

/// The parts of a theme (theme.rs `theme_look` and `theme_atmosphere`) the haze reads.
pub struct Haze {
    /// Where the sun stands seen from the arena centre, its colour and intensity.
    sun_position: DVec3,
    sun_color: u32,
    sun_intensity: f64,
    /// The hemisphere fill: sky colour, ground colour and intensity.
    fill_color: u32,
    fill_ground: u32,
    fill_intensity: f64,
    /// `Atmosphere`: the sky's zenith and horizon (times `sky_intensity`), the sun's
    /// glow colour and intensity.
    zenith: u32,
    horizon: u32,
    sky_intensity: f64,
    sun_glow: u32,
    sun_glow_intensity: f64,
    /// `Haze`.
    density: f64,
    falloff: f64,
    start: f64,
    max: f64,
    clear_half_size: f64,
    clear_fade: f64,
    arena_share: f64,
    aerial: u32,
    far_density: f64,
    far_start: f64,
    sun_scatter: f64,
    mist: f64,
}

/// theme.rs `HAZE_CLEAR_HALF_SIZE` (`ARENA` + 8) and `HAZE_CLEAR_FADE`.
const CLEAR_HALF_SIZE: f64 = sloppy_core::sim::model_data::ARENA + 8.0;
const CLEAR_FADE: f64 = 60.0;
/// The far plane every camera draws to (view_settings.rs `CAMERA.far`): surfaces fade
/// into the sky over its last stretch.
const CAMERA_FAR: f64 = 320.0;
/// The eye the haze is baked for: the seat in the turret over the arena's centre.
const SEAT_EYE: DVec3 = DVec3::new(0.0, 2.4, 0.0);

const VILLAGE: Haze = Haze {
    sun_position: DVec3::new(-52.0, 45.0, 20.0),
    sun_color: 0xffe9c5,
    sun_intensity: 5.6,
    fill_color: 0xa4b8d8,
    fill_ground: 0xb0a498,
    fill_intensity: 3.4,
    zenith: 0x2e6cc6,
    horizon: 0xc6dcee,
    sky_intensity: 1.15,
    sun_glow: 0xffeccc,
    sun_glow_intensity: 1.2,
    density: 0.0026,
    falloff: 0.045,
    start: 55.0,
    max: 0.8,
    clear_half_size: CLEAR_HALF_SIZE,
    clear_fade: CLEAR_FADE,
    arena_share: 0.05,
    aerial: 0x86a4c8,
    mist: 0.4,
    far_density: 0.009,
    far_start: 135.0,
    sun_scatter: 0.3,
};

const HARBOR: Haze = Haze {
    sun_position: DVec3::new(-50.0, 30.0, 38.0),
    sun_color: 0xffc88c,
    sun_intensity: 6.2,
    fill_color: 0xb8bac0,
    fill_ground: 0x8e8a82,
    fill_intensity: 2.3,
    zenith: 0x2e68c0,
    horizon: 0xe2dcd4,
    sky_intensity: 1.15,
    sun_glow: 0xffd4a8,
    sun_glow_intensity: 1.05,
    density: 0.002,
    falloff: 0.04,
    start: 55.0,
    max: 0.8,
    clear_half_size: CLEAR_HALF_SIZE,
    clear_fade: CLEAR_FADE,
    arena_share: 0.5,
    aerial: 0x7c9cc4,
    mist: 0.35,
    far_density: 0.009,
    far_start: 125.0,
    sun_scatter: 0.3,
};

const QUARRY: Haze = Haze {
    sun_position: DVec3::new(-50.0, 34.0, 29.0),
    sun_color: 0xfff0d2,
    sun_intensity: 5.4,
    fill_color: 0x9cb8dc,
    fill_ground: 0xdcc2a2,
    fill_intensity: 2.65,
    zenith: 0x2a68c8,
    horizon: 0xd6dde4,
    sky_intensity: 1.1,
    sun_glow: 0xfff0d4,
    sun_glow_intensity: 1.1,
    density: 0.0022,
    falloff: 0.035,
    start: 55.0,
    max: 0.78,
    clear_half_size: CLEAR_HALF_SIZE,
    clear_fade: CLEAR_FADE,
    arena_share: 0.05,
    aerial: 0xb69c86,
    mist: 0.3,
    far_density: 0.0026,
    far_start: 110.0,
    sun_scatter: 0.45,
};

/// `senda_atmosphere` over the village's, under Senda's sun and fill.
const SENDA: Haze = Haze {
    sun_position: DVec3::new(-50.0, 40.0, 32.0),
    sun_color: 0xffe2c0,
    sun_intensity: 6.9,
    fill_ground: 0x9a968e,
    fill_color: 0xa4b1c7,
    fill_intensity: 3.7,
    zenith: 0x3270c4,
    horizon: 0xe6d8c4,
    sun_glow: 0xffdcb0,
    sun_glow_intensity: 1.15,
    aerial: 0xa8a4a8,
    density: 0.0016,
    mist: 0.2,
    far_density: 0.007,
    sun_scatter: 0.4,
    clear_half_size: CLEAR_HALF_SIZE * sloppy_core::sim::senda_layout::SENDA_SCALE,
    clear_fade: CLEAR_FADE * sloppy_core::sim::senda_layout::SENDA_SCALE,
    ..VILLAGE
};

/// The haze of the port's map `id`; extra levels take the village's, as their look does.
pub fn for_map(id: &str) -> &'static Haze {
    match id {
        "Harbor" => &HARBOR,
        "Quarry" => &QUARRY,
        "Neighborhood" => &SENDA,
        _ => &VILLAGE,
    }
}

// common.wgsl's constants.
const SKY_HORIZON_EXPONENT: f64 = 3.2;
const SKY_SUNWARD_GAIN: f64 = 0.35;
const SKY_SUNWARD_WARMTH: f64 = 0.04;
const HALO_WARMING: f64 = 2.5;
const NO_MAUVE_GREEN: f64 = 0.3;
const HAZE_DRAIN: f64 = 0.4;
const HAZE_SUN_BRIGHTENING: f64 = 0.2;
const HAZE_SKY_MOST: f64 = 0.55;
const HAZE_AWAY_COOL: f64 = 0.35;
const FAR_HAZE_THINNING: f64 = 1.0;
const FAR_HAZE_CREST_SHARE: f64 = 0.6;
const FAR_HAZE_MOST: f64 = 0.78;
const MIST_HEIGHT: f64 = 10.0;
const FAR_FADE_START: f64 = 0.965;
const FAR_FADE_END: f64 = 0.998;

fn hex_linear(hex: u32, scale: f64) -> DVec3 {
    DVec3::new(
        srgb_to_linear(((hex >> 16) & 255) as f64 / 255.0),
        srgb_to_linear(((hex >> 8) & 255) as f64 / 255.0),
        srgb_to_linear((hex & 255) as f64 / 255.0),
    ) * scale
}

fn luminance(c: DVec3) -> f64 {
    c.dot(DVec3::new(0.2126, 0.7152, 0.0722))
}

fn smoothstep(edge0: f64, edge1: f64, x: f64) -> f64 {
    let t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

fn no_mauve(c: DVec3) -> DVec3 {
    let low = c.x.min(c.z);
    let least_green = low + (c.x.max(c.z) - low) * NO_MAUVE_GREEN;
    DVec3::new(c.x, c.y.max(least_green), c.z)
}

impl Haze {
    fn sun(&self) -> DVec3 {
        self.sun_position.normalize()
    }

    fn sun_heading(&self) -> glam::DVec2 {
        let sun = self.sun();
        (glam::DVec2::new(sun.x, sun.z) + glam::DVec2::splat(1e-4)).normalize()
    }

    fn sky_sun(&self) -> DVec3 {
        hex_linear(self.sun_glow, self.sun_glow_intensity)
    }

    /// common.wgsl `sky_dome`.
    fn sky_dome(&self, ray: DVec3) -> DVec3 {
        let up = ray.y.clamp(0.0, 1.0);
        let toward_horizon = (1.0 - up).powf(SKY_HORIZON_EXPONENT);
        let sky = hex_linear(self.zenith, self.sky_intensity)
            .lerp(hex_linear(self.horizon, self.sky_intensity), toward_horizon);
        let flat = (glam::DVec2::new(ray.x, ray.z) + glam::DVec2::splat(1e-5)).normalize();
        let sunward = flat.dot(self.sun_heading()) * 0.5 + 0.5;
        sky * (1.0 + SKY_SUNWARD_GAIN * (sunward * sunward - 0.4) * (0.35 + 0.65 * toward_horizon))
    }

    /// common.wgsl `sky_gradient`: the dome and the sun's halo.
    fn sky_gradient(&self, ray: DVec3) -> DVec3 {
        let sky = self.sky_dome(ray);
        let toward_horizon = (1.0 - ray.y.clamp(0.0, 1.0)).powf(SKY_HORIZON_EXPONENT);
        let sun = ray.dot(self.sun()).max(0.0);
        let halo = sun.powf(8.0) * (0.1 + 0.4 * toward_horizon)
            + sun.powf(48.0) * 0.5
            + SKY_SUNWARD_WARMTH * sun.powf(1.5) * toward_horizon;
        let sky_sun = self.sky_sun();
        let sun_hue = sky_sun / luminance(sky_sun).max(1e-4);
        let warmed = sky.lerp(sun_hue * luminance(sky), (halo * HALO_WARMING).min(0.9));
        no_mauve(warmed + sky_sun * halo)
    }

    /// common.wgsl `haze_tint_over`.
    fn tint_over(&self, sky: DVec3, ray: DVec3, amount: f64) -> DVec3 {
        let aerial = hex_linear(self.aerial, self.sky_intensity);
        let toward_sun = ray.dot(self.sun()).max(0.0);
        let flat = (glam::DVec2::new(ray.x, ray.z) + glam::DVec2::splat(1e-5)).normalize();
        let away = (-flat.dot(self.sun_heading())).clamp(0.0, 1.0);
        let thick = sky.lerp(aerial, HAZE_AWAY_COOL * away);
        let base = aerial.lerp(thick, amount * amount * HAZE_SKY_MOST);
        let glow = self.sun_scatter * toward_sun * toward_sun * amount;
        let sky_sun = self.sky_sun();
        let sun_hue = sky_sun / luminance(sky_sun).max(1e-4);
        no_mauve(base.lerp(
            sun_hue * luminance(base) * (1.0 + HAZE_SUN_BRIGHTENING),
            glow.clamp(0.0, 1.0),
        ))
    }

    /// common.wgsl `haze_weights` from `eye` to `world` at level 1 (a ray along the
    /// ground), with the view depth taken as the distance: the haze and the far fade.
    fn weights(&self, eye: DVec3, world: DVec3) -> (f64, f64) {
        let offset = world - eye;
        let distance = offset.length();
        let ray = offset / distance.max(1e-4);
        let travelled = distance - self.start;
        let near_amount = if travelled <= 0.0 {
            0.0
        } else {
            let rise = ray.y * travelled * self.falloff;
            let column = if rise.abs() > 1e-4 {
                travelled * (1.0 - (-rise).exp()) / rise
            } else {
                travelled
            };
            let begin_height = eye.y + ray.y * self.start;
            let depth = self.density * (-self.falloff * begin_height.max(0.0)).exp() * column;
            (1.0 - (-depth).exp()).min(self.max)
        };
        if travelled <= 0.0 {
            return (0.0, 0.0);
        }
        let outside = glam::DVec2::new(
            (world.x.abs() - self.clear_half_size).max(0.0),
            (world.z.abs() - self.clear_half_size).max(0.0),
        )
        .length();
        let beyond = smoothstep(0.0, self.clear_fade, outside);
        let backdrop = self.arena_share + (1.0 - self.arena_share) * beyond;
        let far_travel = (distance - self.far_start).max(0.0);
        let crest = (-world.y.max(0.0) * self.falloff * FAR_HAZE_THINNING).exp();
        let far_depth = self.far_density * far_travel * far_travel / (far_travel + 40.0)
            * (FAR_HAZE_CREST_SHARE + (1.0 - FAR_HAZE_CREST_SHARE) * crest);
        let near_amount = near_amount * backdrop;
        let far_amount = (1.0 - (-far_depth).exp()) * FAR_HAZE_MOST * beyond;
        let mist = self.mist
            * (-world.y.max(0.0) / MIST_HEIGHT).exp()
            * beyond
            * smoothstep(self.far_start * 0.7, self.far_start * 1.4, distance);
        let clear = (1.0 - near_amount) * (1.0 - far_amount) * (1.0 - mist);
        let amount = (1.0 - clear).min(self.max).max(0.0);
        let fade = smoothstep(
            CAMERA_FAR * FAR_FADE_START,
            CAMERA_FAR * FAR_FADE_END,
            distance,
        );
        (amount, fade)
    }

    /// The light the original's sun and hemisphere fill give a surface facing `normal`,
    /// per unit albedo (standard.wgsl, shadows and the sky's finer terms aside).
    fn light(&self, normal: DVec3) -> DVec3 {
        let sun = hex_linear(self.sun_color, self.sun_intensity) * normal.dot(self.sun()).max(0.0);
        let fill = hex_linear(self.fill_ground, self.fill_intensity).lerp(
            hex_linear(self.fill_color, self.fill_intensity),
            normal.y * 0.5 + 0.5,
        );
        (sun + fill) / std::f64::consts::PI
    }

    /// `color` (an albedo, times `under`, the texture's mean colour where it is
    /// textured) at `world` facing `normal`, hazed as the seat sees it: the albedo
    /// that, lit as the original lights it, shows the original's hazed colour.
    pub fn hazed(&self, color: DVec3, under: DVec3, world: DVec3, normal: DVec3) -> DVec3 {
        let (amount, fade) = self.weights(SEAT_EYE, world);
        if amount <= 0.0 && fade <= 0.0 {
            return color;
        }
        let ray = (world - SEAT_EYE).normalize();
        let surface = color * under;
        // `haze_kept`.
        let drained = surface.lerp(DVec3::splat(luminance(surface)), amount * HAZE_DRAIN);
        let kept = drained * ((1.0 - amount) * (1.0 - fade));
        // `haze_inscatter`: the haze's tint, toward the far plane the sky behind (its
        // drawn ranges aside).
        let sky = self.sky_gradient(ray);
        let light = (self.tint_over(sky, ray, amount) * amount).lerp(sky, fade);
        let lit = self.light(normal).max(DVec3::splat(1e-3));
        ((kept + light / lit) / under.max(DVec3::splat(1e-3))).min(DVec3::ONE)
    }
}

/// Hazes `mesh`'s vertices in place; `under` gives a vertex's texture mean (white
/// where it has none) from its triangle's image and its position.
pub fn apply(haze: &Haze, mesh: &mut Baked, under: impl Fn(u16, DVec3) -> DVec3) {
    let mut image_of = vec![0u16; mesh.positions.len()];
    for (t, tri) in mesh.indices.as_chunks::<3>().0.iter().enumerate() {
        for &i in tri {
            image_of[i as usize] = mesh.textures[t];
        }
    }
    for i in 0..mesh.positions.len() {
        let p = mesh.positions[i];
        if haze.weights(SEAT_EYE, p) == (0.0, 0.0) {
            continue;
        }
        let texel = if image_of[i] == 0 {
            DVec3::ONE
        } else {
            under(image_of[i], p)
        };
        mesh.colors[i] = haze.hazed(mesh.colors[i], texel, p, mesh.normals[i]);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The arena and its walls stay as they are; the far ranges step back toward the
    /// aerial blue-grey and, at the far plane, the sky.
    #[test]
    fn the_far_ranges_haze_and_the_arena_stays_clear() {
        let haze = for_map("Village");
        let green = DVec3::new(0.05, 0.12, 0.03);
        let up = DVec3::Y;
        let near = haze.hazed(green, DVec3::ONE, DVec3::new(40.0, 0.0, 40.0), up);
        assert!(
            (near - green).length() < 0.005,
            "the arena keeps its colour"
        );
        let (amount, fade) = haze.weights(SEAT_EYE, DVec3::new(0.0, 20.0, -200.0));
        assert!(
            amount > 0.3 && fade == 0.0,
            "a slope 200 m out is hazed ({amount})"
        );
        let far = haze.hazed(green, DVec3::ONE, DVec3::new(0.0, 20.0, -200.0), up);
        assert!(far.z > far.y * 0.8, "it turns blue-grey: {far}");
        let (_, gone) = haze.weights(SEAT_EYE, DVec3::new(0.0, 40.0, -330.0));
        assert!(gone > 0.99, "past the far plane it is the sky");
        // Lit as the original lights it, a slope 250 m out shows the hazed blue-grey
        // (scene-linear, before exposure and the tone curve).
        let slope = DVec3::new(0.0, 0.8, 0.6).normalize();
        let at = DVec3::new(-75.0, 15.0, -250.0);
        let shown = haze.hazed(green, DVec3::ONE, at, slope) * haze.light(slope);
        assert!(shown.z > shown.x && shown.z > shown.y, "blue-grey: {shown}");
    }
}
