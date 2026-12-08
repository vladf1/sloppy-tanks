//! The smoke puff's image (`effects_puff`): crates/render's puff.wgsl baked into four
//! billows, so a blast's soot reads as the shader's lumpy, sun-lit cauliflower balls
//! with their rims pushed in and out by noise, rather than Roblox's soft round smoke
//! texture, which stacked into one smooth disc. The shader turns its noise by each
//! puff's seed and boils it slowly; here each variant takes a seed of its own and holds
//! still, and Blasts.luau gives the puffs the variants at random.
//!
//! The atlas is 2 × 2 cells, each a whole puff card (the shader's quad, its corners
//! at ±1). Its colour is the puff's lighting with a grey albedo: the sun on its
//! billows' upper faces, the sky's and ground's fill in its folds and its shaded belly,
//! as a fraction of the brightest the four reach; Blasts.luau tints it with the puff's
//! smoke colour. Its alpha is the shader's density for a billow (softness 0, no
//! erosion), before the puff's opacity.

use crate::bake::Image;

/// One puff's cell in pixels.
const CELL: usize = 256;
/// Each variant's seed (puff.wgsl's per-instance `seed`, 0..1).
const SEEDS: [f64; 4] = [0.137, 0.389, 0.618, 0.874];
/// The sun as the gameplay camera sees a puff card: from above and a little to the
/// right, mostly toward the camera, which looks down on the field (camera right, up,
/// toward the camera).
const SUN: [f64; 3] = [0.3, 0.55, 0.78];
/// The fill's brightness against the sun's (the sky and ground light the folds).
const FILL: f64 = 0.6;

fn fract(x: f64) -> f64 {
    x - x.floor()
}

fn smoothstep(edge0: f64, edge1: f64, x: f64) -> f64 {
    let t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

fn mix(a: f64, b: f64, t: f64) -> f64 {
    a + (b - a) * t
}

/// puff.wgsl's `puff_hash`.
fn hash(x: f64, y: f64) -> f64 {
    let mut q = [fract(x * 0.1031), fract(y * 0.1031), fract(x * 0.1031)];
    let d = q[0] * (q[1] + 33.33) + q[1] * (q[2] + 33.33) + q[2] * (q[0] + 33.33);
    q = q.map(|v| v + d);
    fract((q[0] + q[1]) * q[2])
}

/// puff.wgsl's `puff_noise`: smoothed value noise.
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

fn normalize(v: [f64; 3]) -> [f64; 3] {
    let length = (v[0] * v[0] + v[1] * v[1] + v[2] * v[2]).sqrt();
    [v[0] / length, v[1] / length, v[2] / length]
}

/// The puff's light (unscaled) and density at card point `(x, y)` (-1..1, y up) of the
/// puff seeded `seed`: puff.wgsl's `effect_surface` and `puff_color` for a cool billow.
fn puff_at(x: f64, y: f64, seed: f64) -> (f64, f64) {
    let radius = (x * x + y * y).sqrt();
    if radius >= 1.0 {
        return (0.0, 0.0);
    }
    let turn = seed * std::f64::consts::TAU;
    let (c, s) = (turn.cos(), turn.sin());
    let (px, py) = (c * x - s * y, s * x + c * y);
    let (ox, oy) = (seed * 37.1, seed * 91.7);
    let lumpiness = 0.56;
    let rim = 0.8;
    let n1 = noise(px * 2.1 + ox, py * 2.1 + oy);
    let n2 = noise(px * 4.6 + ox * 1.7, py * 4.6 + oy * 1.7);
    let n3 = noise(px * 9.3 + ox * 2.3, py * 9.3 + oy * 2.3);
    let grain = n1 * 0.55 + n2 * 0.3 + n3 * 0.15;
    let edge = radius + (grain - 0.5) * lumpiness + (n3 - 0.5) * 0.04;
    let feather = 0.2;
    let window = 1.0 - smoothstep(0.8, 1.0, radius);
    let density = (1.0 - smoothstep(rim - feather, rim, edge)) * window;
    if density <= 0.0 {
        return (0.0, 0.0);
    }
    // A lumpy ball: noise tilts the sphere normal into billows.
    let bulge = (1.0 - radius * radius).max(0.0).sqrt();
    let normal = normalize([x + (n2 - 0.5) * 1.2, y + (n1 - 0.5) * 1.2, bulge + 0.3]);
    let sun_dir = normalize(SUN);
    let sun = normal[0] * sun_dir[0] + normal[1] * sun_dir[1] + normal[2] * sun_dir[2];
    let direct = smoothstep(-0.25, 0.85, sun) * (0.55 + 0.45 * grain);
    let belly = mix(0.35, 1.0, smoothstep(-0.55, 0.65, normal[1]));
    let self_shadow = mix(0.62, 1.08, smoothstep(-0.9, 0.7, y + (n1 - 0.5) * 0.6));
    let occlusion = (0.5 + 0.5 * smoothstep(0.2, 0.75, grain)) * belly * self_shadow;
    let mut light = direct * 1.6 * mix(0.7, 1.0, self_shadow) + FILL * occlusion * 0.85;
    // The shade side cools (here only darkens: the tint carries the hue), and a
    // billow's sunlit rim catches a silver lining.
    light *= mix(0.9, 1.0, smoothstep(-0.2, 0.5, sun));
    light += smoothstep(0.45, 0.95, radius) * smoothstep(0.1, 0.7, sun) * 0.22;
    (light, density)
}

/// The puff atlas, named as the exporter's other images are.
pub fn puff() -> (String, Image) {
    let size = CELL * 2;
    let mut lit = vec![(0.0, 0.0); size * size];
    let mut brightest: f64 = 0.0;
    for py in 0..size {
        for px in 0..size {
            let variant = (py / CELL) * 2 + px / CELL;
            let x = ((px % CELL) as f64 + 0.5) / CELL as f64 * 2.0 - 1.0;
            // Image rows run down; the card's y runs up.
            let y = 1.0 - ((py % CELL) as f64 + 0.5) / CELL as f64 * 2.0;
            let (light, density) = puff_at(x, y, SEEDS[variant]);
            if density > 0.05 {
                brightest = brightest.max(light);
            }
            lit[py * size + px] = (light, density);
        }
    }
    let mut pixels = Vec::with_capacity(size * size * 4);
    for (light, density) in lit {
        let grey = ((light / brightest).clamp(0.0, 1.0) * 255.0).round() as u8;
        pixels.extend_from_slice(&[
            grey,
            grey,
            grey,
            (density.clamp(0.0, 1.0) * 255.0).round() as u8,
        ]);
    }
    let image = Image {
        width: size,
        height: size,
        channels: 4,
        pixels,
    };
    ("effects_puff".to_string(), image)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn puffs_are_lumpy_balls_lit_from_above() {
        let (_, image) = puff();
        let size = image.width;
        let at = |x: usize, y: usize| &image.pixels[(y * size + x) * 4..(y * size + x) * 4 + 4];
        for variant in 0..4 {
            let (ox, oy) = ((variant % 2) * CELL, (variant / 2) * CELL);
            let middle = at(ox + CELL / 2, oy + CELL / 2);
            assert!(
                middle[3] > 200,
                "variant {variant}'s middle alpha {}",
                middle[3]
            );
            // The card's corners are clear.
            assert_eq!(at(ox + 2, oy + 2)[3], 0);
            // Lit on top, shaded below.
            let top = at(ox + CELL / 2, oy + CELL / 4);
            let bottom = at(ox + CELL / 2, oy + CELL * 3 / 4);
            if top[3] > 100 && bottom[3] > 100 {
                assert!(
                    top[0] > bottom[0],
                    "variant {variant}: top {} bottom {}",
                    top[0],
                    bottom[0]
                );
            }
            // The rim is lumpy: along a ring at 0.7 of the radius, the alpha varies.
            let alphas: Vec<u8> = (0..32)
                .map(|k| {
                    let a = k as f64 / 32.0 * std::f64::consts::TAU;
                    let r = 0.7 * CELL as f64 / 2.0;
                    let x = ox as f64 + CELL as f64 / 2.0 + r * a.cos();
                    let y = oy as f64 + CELL as f64 / 2.0 + r * a.sin();
                    at(x as usize, y as usize)[3]
                })
                .collect();
            let (low, high) = (alphas.iter().min().unwrap(), alphas.iter().max().unwrap());
            assert!(
                high - low > 120,
                "variant {variant}'s rim is round: {low}..{high}"
            );
        }
    }
}
