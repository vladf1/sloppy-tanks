//! The quarry's sandstone (`sandstone.wgsl`) as vertex colours: the strata palette
//! per bed (`uv.x`), sun-bleached caps, the boundary blocks' buff bed, desert varnish,
//! chipped lips and cavities by wear (`uv.y`), the iron lean toward red, each
//! outcrop's own tone and the darker, soiled feet. What varies within a face (thin
//! bands, joints, mottle, grit) takes its mean, since a vertex cannot carry it; the
//! Roblox Sandstone material under the colour gives the grain.

use glam::{DVec2, DVec3};

use crate::paint::Corner;

const LUMA: DVec3 = DVec3::new(0.2126, 0.7152, 0.0722);
/// `LAMINA_SHADE`: the beds' value where their cross-bedded laminae were.
const LAMINA_SHADE: f64 = 0.97;
/// The backdrop's calmer stone, which the benches' and mesas' beds lean toward.
const BACKDROP_STONE: u32 = 0xc98a5e;
/// The mean of the shader's per-pixel fields a vertex cannot follow: the caps'
/// mottle and plate tone, and how much of a steep face the varnish streaks cover.
const MEAN_MOTTLE: f64 = 0.5;
const MEAN_VARNISH: f64 = 0.2;
/// The mean grain luma the shader's relief and chipped lips read (`luma`).
const MEAN_LUMA: f64 = 0.37;

fn smoothstep(edge0: f64, edge1: f64, x: f64) -> f64 {
    let t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

fn srgb_hex(hex: u32) -> DVec3 {
    let channel = |shift: u32| {
        let c = ((hex >> shift) & 255) as f64 / 255.0;
        if c <= 0.04045 {
            c / 12.92
        } else {
            ((c + 0.055) / 1.055).powf(2.4)
        }
    };
    DVec3::new(channel(16), channel(8), channel(0))
}

/// `strata_hash`: Hoskins' hash11, in f32 like the shader so beds pick the same.
fn strata_hash(n: f64) -> f64 {
    let mut x = (n as f32 * 0.1031).fract();
    x *= x + 33.33;
    x *= x + x;
    x.fract() as f64
}

/// Smooth value noise in [0, 1] on a unit lattice (the shader samples a noise tile;
/// any smooth field broad enough gives each outcrop one tone).
fn value_noise(p: DVec2) -> f64 {
    let hash = |c: DVec2| strata_hash(c.x * 127.1 + c.y * 311.7 + 0.5);
    let i = p.floor();
    let f = p - i;
    let u = f * f * (DVec2::splat(3.0) - 2.0 * f);
    let a = hash(i);
    let b = hash(i + DVec2::X);
    let c = hash(i + DVec2::Y);
    let d = hash(i + DVec2::ONE);
    let top = a + (b - a) * u.x;
    let bottom = c + (d - c) * u.x;
    top + (bottom - top) * u.y
}

/// `bed_color`: the Colorado Plateau's sandstone beds, pale orange, brick red (the
/// most common), deeper red, maroon shale and a rare cream.
fn bed_color(layer: f64) -> DVec3 {
    let h = strata_hash(layer);
    let shade = strata_hash(layer + 17.3);
    let hex = if h > 0.92 {
        0xe0cdb0
    } else if h > 0.8 {
        0x945442
    } else if h > 0.55 {
        0xad5638
    } else if h > 0.2 {
        0xb85e3a
    } else {
        0xcf8c62
    };
    srgb_hex(hex) * (0.94 + 0.1 * shade)
}

/// The linear colour the original's sandstone shader gives a vertex at `p` with
/// world normal `n` and the mesh's `uv` (bed, wear), over soil `ground` (the floor's
/// ungraded linear colour there), before lighting.
pub fn color(p: DVec3, n: DVec3, uv: DVec2, ground: DVec3) -> DVec3 {
    let sand = ground * DVec3::new(1.06, 1.03, 0.98) * 1.02;
    // The sand skirt round a rock's toe is the floor's own soil.
    if uv.y < -1.5 {
        return ground.lerp(sand, smoothstep(0.0, 0.18, p.y) * 0.45);
    }
    let rock_layer = uv.x.abs();
    let cover_rock = uv.x > 0.5 && uv.x < 99.5;
    let worked = if rock_layer > 99.5 && rock_layer < 199.5 {
        1.0
    } else {
        0.0
    };
    let rocky = rock_layer > 0.5;
    let backdrop = uv.x < -0.5;
    let mesa = uv.x < -299.5;
    let loose = uv.y > 4.5;
    let outcrop = rocky && !backdrop;
    let rock_body = if outcrop { 1.0 } else { 0.0 };
    let upright = smoothstep(0.5, 0.2, n.y.abs());
    let sawn_cut = if uv.y > 1.5 && !loose { 1.0 } else { 0.0 };
    let sawn = if cover_rock { 0.0 } else { sawn_cut };
    let top = smoothstep(0.6, 0.9, n.y);

    let lean = if backdrop {
        if mesa { 0.3 } else { 0.15 }
    } else {
        0.0
    };
    let mut layered = bed_color(rock_layer).lerp(srgb_hex(BACKDROP_STONE), lean);
    if !rocky {
        let warp = (p.x * 0.061 + p.z * 0.047).sin() * 0.9 + (p.x * 0.19 - p.z * 0.23).sin() * 0.35;
        let bench_bed = (p.y + warp) / 1.05;
        let bench_layer = bench_bed.floor() + 200.0;
        let bench_edge = smoothstep(0.86, 1.0, bench_bed.fract());
        layered = bed_color(bench_layer)
            .lerp(bed_color(bench_layer + 1.0), bench_edge)
            .lerp(srgb_hex(BACKDROP_STONE), 0.25);
    }
    // Sun-bleached caprock, each outcrop's cap weathering its own way.
    let bleached = smoothstep(0.7, 0.95, n.y) * if outcrop { 0.42 } else { 0.0 };
    let cap_pick = strata_hash(rock_layer.floor() * 3.7 + 3.0);
    let cap_tone = srgb_hex(if cap_pick > 0.86 {
        0xb89c80
    } else if cap_pick > 0.55 {
        0xcfb498
    } else {
        0xdccdb4
    });
    layered = layered.lerp(cap_tone, (bleached * 2.0).min(0.95));
    layered *= LAMINA_SHADE;
    layered *= 1.0 + (0.84 + 0.3 * strata_hash(rock_layer * 2.3 + 5.1) - 1.0) * rock_body * upright;
    // The boundary's blocks are cut from a paler buff bed.
    layered = layered.lerp(srgb_hex(0xc89c74), worked * 0.6);
    let tone = (p.x * 0.043 + (p.z * 0.031).sin() * 2.0).sin()
        * (p.z * 0.057 + p.y * 0.11 - p.x * 0.02).sin()
        * 0.5
        + 0.5;
    layered = layered.lerp(
        layered * DVec3::new(0.92, 0.9, 0.88),
        smoothstep(0.6, 0.9, tone) * 0.5,
    );

    let mut rock = layered;
    rock = rock.lerp(rock * DVec3::new(1.08, 1.06, 1.03), sawn);
    // Desert varnish streaks down steep faces, at their mean cover.
    let steep = if cover_rock {
        smoothstep(0.35, 0.08, n.y.abs())
    } else {
        smoothstep(0.55, 0.15, n.y.abs())
    };
    let varnish_weathered = 1.0 - sawn * (1.0 - worked * 0.6);
    let varnish_reach = if backdrop || !rocky { 0.7 } else { 0.4 };
    let varnish = MEAN_VARNISH * steep * 0.8 * varnish_reach * varnish_weathered;
    rock = rock.lerp(rock * DVec3::new(0.55, 0.47, 0.42), varnish);
    rock *= 1.0 + (0.82 + 0.34 * strata_hash(rock_layer.floor() * 1.7 + 0.4) - 1.0) * worked;
    // Chipped lips are fresh, paler stone; partings and joints hold shade.
    let face_wear = uv.y - sawn_cut * 3.0 - if loose { 6.0 } else { 0.0 };
    let lip = face_wear.clamp(0.0, 1.0);
    let cavity = (-face_wear).clamp(0.0, 1.0);
    let chipped =
        smoothstep(0.2, 0.8, lip * (0.6 + MEAN_LUMA)) * if cover_rock { 0.48 } else { 0.68 };
    rock = rock.lerp(rock.lerp(srgb_hex(0xf0e2c4), 0.5) * 1.1, chipped * 0.5);
    rock *= 1.0 - cavity * 0.48;
    rock = rock.lerp(rock * DVec3::new(1.0, 0.9, 0.82), cavity * 0.15);
    // Caprock tops: mottled and aged by weathering, at the fields' means.
    rock *= 1.0 + (0.72 + MEAN_MOTTLE * 0.42 - 1.0) * top;
    if outcrop {
        let aged = smoothstep(0.3, 0.75, 1.0 - MEAN_MOTTLE);
        rock = rock.lerp(rock * DVec3::new(0.8, 0.76, 0.72), aged * top * 0.55);
    }
    // Sandstone leans from yellow toward iron-stained red.
    let iron = DVec3::splat(rock.dot(LUMA)) * DVec3::new(1.26, 0.86, 0.76);
    rock = rock.lerp(iron, rock_body * (0.2 + 0.16 * upright));
    // Each outcrop comes from its own part of the bed.
    if cover_rock {
        let outcrop_tone = value_noise(DVec2::new(p.x, p.z) / 23.0 + DVec2::new(5.3, -2.1));
        rock *= DVec3::new(1.05, 1.02, 0.97).lerp(
            DVec3::new(0.96, 0.89, 0.85),
            smoothstep(0.25, 0.75, outcrop_tone),
        );
    }
    // A film of fine dust dulls every top.
    let dust_film = top * if outcrop { 0.45 } else { 0.3 };
    let dusted = DVec3::splat(rock.dot(LUMA)) * DVec3::new(1.09, 0.97, 0.9);
    rock = rock.lerp(dusted, dust_film) * (1.0 + top * if outcrop { 0.07 } else { -0.08 });
    // Ledge undersides sit in their own shade.
    rock *= 1.0 - 0.28 * smoothstep(-0.05, -0.7, n.y);
    // The feet: soiled where they meet the floor, and darker where the sky is half
    // hidden (`quarry_ground_drop` gives the floor's height).
    let floor_y = -((p.x.abs().max(p.z.abs()) - 62.0).max(0.0) * 0.45).min(1.8);
    let lift = p.y - floor_y;
    let foot = 1.0 - smoothstep(0.02, 0.9, lift);
    let splash = (1.0 - smoothstep(0.0, 0.35, lift)) * 0.25;
    rock = rock.lerp(ground * 0.86, foot * if loose { 0.2 } else { 0.55 });
    rock *= 1.0 - splash * if loose { 0.3 } else { 1.0 };
    if outcrop {
        rock *= 0.86 + 0.14 * smoothstep(0.0, 3.0, lift);
    }
    // Loose stones are the floor's own stone under a film of its dust.
    if loose {
        rock = rock.lerp(
            ground * DVec3::new(1.04, 1.0, 0.95) * (0.82 + 0.4 * MEAN_LUMA),
            0.28,
        );
    }
    // The original trades the sky fill's blue for warmth on rock and bounces the
    // sunlit floor into its faces; Roblox's sky stays cool, which left the caps
    // grey-mauve and the faces salmon. Measured against the web's caps and faces.
    let up = smoothstep(0.5, 0.9, n.y);
    rock * ROBLOX_FACE_WARMTH.lerp(ROBLOX_CAP_WARMTH, up)
}

/// Metres between an outcrop's beds, and the height of the lit ledge on some.
const BED_HEIGHT: f64 = 0.46;
const LEDGE: f64 = 0.09;

/// Where `p` lies up an outcrop's beds: they dip and roll across the rock.
fn bed_height(p: DVec3) -> f64 {
    p.y + (p.x * 0.55 + p.z * 0.4).sin() * 0.14
}

/// How bed `k` shades against the rock's own colour: light and dark beds by turns, no two
/// alike.
fn bed_shade(k: f64) -> DVec3 {
    let odd = k.rem_euclid(2.0) >= 1.0;
    let own = strata_hash(k + 40.0);
    if odd {
        DVec3::new(0.72, 0.66, 0.62) * (0.9 + 0.2 * own)
    } else {
        DVec3::new(1.14, 1.16, 1.18) * (0.92 + 0.2 * own)
    }
}

/// An outcrop's side, in beds: the original draws them per pixel, which a rock's corners
/// are too far apart to carry, so each triangle is cut along them. A pale ledge tops
/// every light bed.
pub fn beds(tri: [Corner; 3]) -> Vec<([Corner; 3], DVec3)> {
    let heights = tri.map(|c| bed_height(c.position));
    let low = heights.iter().copied().fold(f64::INFINITY, f64::min);
    let high = heights.iter().copied().fold(f64::NEG_INFINITY, f64::max);
    let mut pieces = vec![tri];
    // Each corner carries its height, so a piece cut from a piece keeps the same beds.
    for piece in &mut pieces {
        for (corner, height) in piece.iter_mut().zip(heights) {
            corner.alpha = height;
        }
    }
    for k in (low / BED_HEIGHT).floor() as i64..=(high / BED_HEIGHT).ceil() as i64 {
        let top = k as f64 * BED_HEIGHT;
        for level in [top - LEDGE, top] {
            let mut next = Vec::with_capacity(pieces.len() + 2);
            for piece in pieces {
                crate::paint::cut(piece, piece.map(|c| c.alpha), level, &mut next);
            }
            pieces = next;
        }
    }
    pieces
        .into_iter()
        .map(|piece| {
            let at = piece.iter().map(|c| c.alpha).sum::<f64>() / 3.0 / BED_HEIGHT;
            let shade = bed_shade(at.floor());
            let ledge = at.fract() > 1.0 - LEDGE / BED_HEIGHT && shade.x > 0.85;
            (
                piece,
                if ledge {
                    DVec3::new(1.5, 1.72, 1.9)
                } else {
                    shade
                },
            )
        })
        .collect()
}

/// The warmth the original's lighting gives sandstone over Roblox's (linear, per
/// channel): on its caps, and on its faces.
const ROBLOX_CAP_WARMTH: DVec3 = DVec3::new(1.27, 1.09, 0.9);
const ROBLOX_FACE_WARMTH: DVec3 = DVec3::new(1.42, 1.13, 0.84);

#[cfg(test)]
mod tests {
    use super::*;

    /// A side cut into beds keeps its area and carries both light and dark ones.
    #[test]
    fn a_side_is_cut_into_beds() {
        let corner = |x: f64, y: f64| Corner {
            position: DVec3::new(x, y, 0.0),
            normal: DVec3::Z,
            uv: DVec2::ZERO,
            channels: DVec3::ZERO,
            alpha: 0.0,
        };
        let pieces = beds([corner(0.0, 0.0), corner(3.0, 0.0), corner(0.0, 3.0)]);
        let area: f64 = pieces
            .iter()
            .map(|(t, _)| {
                let [a, b, c] = t.map(|c| c.position);
                (b - a).cross(c - a).length() / 2.0
            })
            .sum();
        assert!((area - 4.5).abs() < 1e-6, "{area}");
        for dark in [true, false] {
            assert!(pieces.iter().any(|(_, s)| (s.x < 0.85) == dark));
        }
    }

    /// Cover rocks read as red-orange sandstone, not the photo's pale beige: their
    /// faces are warmer (red well over blue) and their caps paler than their faces.
    #[test]
    fn cover_rocks_are_red_sandstone_with_pale_caps() {
        let ground = srgb_hex(0xb07a52);
        let (mut faces, mut caps) = (DVec3::ZERO, DVec3::ZERO);
        for bed in 1..40 {
            let p = DVec3::new(10.0 + bed as f64, 2.0, -6.0);
            let uv = DVec2::new(bed as f64, 0.0);
            faces += color(p, DVec3::X, uv, ground);
            caps += color(p, DVec3::Y, uv, ground);
        }
        assert!(faces.x > faces.z * 2.5, "faces {faces}");
        assert!(
            caps.dot(LUMA) > faces.dot(LUMA),
            "caps {caps} faces {faces}"
        );
        assert!(caps.x > caps.z * 1.3, "caps {caps}");
    }
}
