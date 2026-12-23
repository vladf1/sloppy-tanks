//! The original's ground colours worked out on the CPU, for the Roblox port's ground
//! textures.
//!
//! The original draws each map's ground with its own WGSL: still layers baked once
//! on the GPU (`crates/render/src/effects/bakes.rs`) and crisp detail per pixel. The
//! port lights its ground itself, so this module evaluates what those shaders feed
//! into their lighting as the surface's base colour (albedo): the bakes' colours,
//! the tiles' grain sampled at the shaders' UV scales, ruts, treads, puddles, paving
//! and stains, everything that neither moves nor depends on the view. Animated
//! layers (the village's gusts, cloud shadows), view-dependent ones (puddle
//! reflections) and the shaders' normal and roughness work are left out.
//!
//! Each map's ground comes as square images ([`GroundImage`]) laid over world X/Z,
//! sRGB RGB8. The shaders' math is ported to `f64`; their textures are read from
//! `public/` and filtered here (bilinear, mipmapped like the GPU samples them), and
//! the shared noise tile (`crates/render/src/effects/ground_noise.rs`) is rebuilt
//! bit for bit. The output's texel stands in for the shaders' pixel footprint:
//! detail finer than a texel settles to its average, as it does for a distant pixel.

use std::f64::consts::{FRAC_1_SQRT_2, FRAC_PI_8, TAU};
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

use glam::{DVec2, DVec3, DVec4};
use sloppy_core::scene::{Node, Wrap};

/// One square of ground colour over world X/Z. Pixel (`col`, `row`), at byte
/// `(row * pixels + col) * 3` of `rgb`, covers the texel centred at
/// `x = min_x + (col + 0.5) * size / pixels`, `z = min_z + (row + 0.5) * size / pixels`:
/// columns run east (+X) and rows south (+Z), so row 0 is the northern edge.
pub struct GroundImage {
    pub min_x: f64,
    pub min_z: f64,
    /// Metres per side.
    pub size: f64,
    /// Pixels per side.
    pub pixels: usize,
    /// sRGB RGB8, row by row.
    pub rgb: Vec<u8>,
    /// Whether the image already carries what the ground meshes' vertex colours do to
    /// it, so the meshes it lies on take their material's colour alone. The village's
    /// does: the original tints only its grass by the valley's vertex colours, never
    /// the earth.
    pub tinted: bool,
}

impl GroundImage {
    /// Metres per pixel.
    pub fn texel(&self) -> f64 {
        self.size / self.pixels as f64
    }
}

/// Pixels per side of every image, Roblox's largest texture.
const IMAGE_PIXELS: usize = 1024;

/// The ground images of a map by the port's id ("Village", "Harbor", "Quarry",
/// "Neighborhood"); empty for a map whose ground needs none.
///
/// The Neighborhood (Senda) has none: its grounds are the plain dry-grass and
/// packed-dirt tiles (`ground_surfaces::ground_material`, `create_arena_floor`),
/// one 8 m tile repeated under a flat tint and a smooth vertex-colour patchwork
/// with nothing placed per square metre, so a repeating Roblox texture of the same
/// tile over vertex or part colours gives the same picture without any unique
/// image. The extra levels' floors are the same plain tiles.
///
/// `scenery` is the map's scenery root, whose ground meshes the images lie on.
pub fn grounds(map_id: &str, scenery: &Node) -> Vec<GroundImage> {
    let mut images = match map_id {
        "Village" => village::grounds(scenery),
        "Harbor" => harbor::grounds(),
        "Quarry" => quarry::grounds(),
        _ => Vec::new(),
    };
    add_grain(map_id, &mut images);
    images
}

// ------------------------------------------------------------------ grain

/// Relief wider than this (metres) is the ground shaders' own, already in the images;
/// the grain adds only what is finer.
const GRAIN_COARSEST: f64 = 0.45;
/// The coarsest texel (metres) that holds any grain.
const GRAIN_TEXEL: f64 = 0.11;

/// A ground's grain: a texture's fine relief, the metres one repeat of it spans, and how
/// far one deviation of it moves the ground's light (a share of it).
struct Grain {
    texture: Texture,
    span: f64,
    wrap: Wrap,
    strength: f64,
}

impl Grain {
    fn new(path: &str, span: f64, wrap: Wrap, strength: f64) -> Grain {
        Grain {
            texture: Texture::file(path, true, true),
            span,
            wrap,
            strength,
        }
    }

    /// The relief at `p` where one output texel spans `texel` metres. Turned, so that
    /// its repeats do not line up with the ones the ground shaders sample.
    fn relief(&self, p: DVec2, texel: f64) -> f64 {
        let p = turned(p);
        let at = |size: f64, bias: f64| {
            let footprint = size / self.span;
            luma(
                self.texture
                    .sample(p / self.span, footprint, bias, self.wrap)
                    .truncate(),
            )
        };
        at(texel, GRAIN_BIAS) - at(GRAIN_COARSEST, 0.0)
    }

    /// What `relief` is multiplied by to move the light by `strength` a deviation.
    fn gain(&self, texel: f64) -> f64 {
        const SAMPLES: usize = 96;
        let step = self.span / SAMPLES as f64;
        let values = grid(SAMPLES, |col, row| {
            self.relief(DVec2::new(col as f64, row as f64) * step, texel)
        });
        let mean = values.iter().sum::<f64>() / values.len() as f64;
        let variance = values.iter().map(|v| (v - mean).powi(2)).sum::<f64>() / values.len() as f64;
        self.strength / variance.sqrt().max(1e-9)
    }
}

/// How much of an image's `light` is earth, 0-1: soil is a saturated brown, and the
/// village's setts and kerbs are grey, with a relief and a light of their own.
pub fn earthy(light: DVec3) -> f64 {
    let most = light.max_element().max(1e-6);
    smoothstep(0.35, 0.6, (light.x - light.z) / most)
}

/// Gives the images the blades, grit and pits that the original samples from its tiles
/// at every pixel. An image's texel is wider than the gameplay camera's pixel, which
/// takes most of that contrast away, so the grain goes in at a set strength. Baked, it
/// costs no frame time: the same relief as a tiled Texture over the ground took another
/// 0.4 to 0.7 ms of GPU a frame (10 to 20% of it), since Roblox shades the ground twice.
fn add_grain(map_id: &str, images: &mut [GroundImage]) {
    let dirt = |strength| {
        let path = "textures/ground/packed-dirt.webp";
        Grain::new(path, 5.3, Wrap::Repeat, strength)
    };
    // The grain of green ground, and of everything else.
    let (green, bare) = match map_id {
        "Village" => (
            Some(Grain::new(
                "textures/ground/dry-grass.webp",
                8.0,
                Wrap::Mirror,
                0.2,
            )),
            dirt(0.17),
        ),
        "Harbor" => (
            None,
            Grain::new("textures/harbor/dock.webp", 6.2, Wrap::Mirror, 0.13),
        ),
        // The web's own span and mirroring of the tile (`quarry_soil.wgsl`).
        "Quarry" => (
            None,
            Grain::new("textures/ground/packed-dirt.webp", 3.3, Wrap::Mirror, 0.12),
        ),
        _ => return,
    };
    for image in images {
        let texel = image.texel();
        if texel > GRAIN_TEXEL {
            continue;
        }
        let bare_gain = bare.gain(texel);
        let green_gain = green.as_ref().map(|grain| grain.gain(texel));
        let colors = grid(image.pixels, |col, row| {
            let at = (row * image.pixels + col) * 3;
            let light = DVec3::new(
                srgb_to_linear(image.rgb[at] as f64 / 255.0),
                srgb_to_linear(image.rgb[at + 1] as f64 / 255.0),
                srgb_to_linear(image.rgb[at + 2] as f64 / 255.0),
            );
            let p = texel_centre(image.min_x, image.min_z, texel, col, row);
            let mut moved = bare.relief(p, texel) * bare_gain;
            if green.is_some() {
                moved *= earthy(light);
            }
            if let (Some(grain), Some(gain)) = (&green, green_gain) {
                let turf = smoothstep(
                    -0.05,
                    0.12,
                    (light.y - light.x) / light.max_element().max(1e-6),
                );
                moved = mix(moved, grain.relief(p, texel) * gain, turf);
            }
            light * (1.0 + moved.clamp(-0.5, 0.5))
        });
        for (texel, color) in image.rgb.as_chunks_mut::<3>().0.iter_mut().zip(colors) {
            *texel = color
                .to_array()
                .map(|v| (linear_to_srgb(v) * 255.0).round() as u8);
        }
    }
}

/// Writes every map's ground images into `dir` as `<map>-<n>.png`.
pub fn preview(dir: &Path) {
    std::fs::create_dir_all(dir).unwrap();
    use sloppy_core::sim::maps::MapTheme;
    for (map, theme) in [
        ("Village", MapTheme::Village),
        ("Harbor", MapTheme::Harbor),
        ("Quarry", MapTheme::Quarry),
        ("Neighborhood", MapTheme::Neighborhood),
    ] {
        let scenery = sloppy_core::models::build_scenery(theme);
        for (n, image) in grounds(map, scenery.root()).iter().enumerate() {
            let path = dir.join(format!("{map}-{n}.png"));
            let color = image::ExtendedColorType::Rgb8;
            let file = crate::encode::png(&image.rgb, image.pixels, image.pixels, color);
            std::fs::write(&path, file).unwrap();
            println!(
                "{} ({} m square from x {}, z {}, {:.3} m texels)",
                path.display(),
                image.size,
                image.min_x,
                image.min_z,
                image.texel()
            );
        }
    }
}

// ------------------------------------------------------------------ shared math

/// Rec. 709 luminance weights (`VG_LUMA`, `APRON_LUMA`, `LUMA`).
const LUMA: DVec3 = DVec3::new(0.2126, 0.7152, 0.0722);

/// WGSL's `smoothstep`, also for `e0 > e1`.
fn smoothstep(e0: f64, e1: f64, x: f64) -> f64 {
    let t = ((x - e0) / (e1 - e0)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

fn mix(a: f64, b: f64, t: f64) -> f64 {
    a + (b - a) * t
}

fn mix3(a: DVec3, b: DVec3, t: f64) -> DVec3 {
    a + (b - a) * t
}

/// WGSL's `step(edge, x)`: 1 where `x >= edge`.
fn step(edge: f64, x: f64) -> f64 {
    if x >= edge { 1.0 } else { 0.0 }
}

fn fract(x: f64) -> f64 {
    x - x.floor()
}

fn fract2(v: DVec2) -> DVec2 {
    v - v.floor()
}

fn luma(c: DVec3) -> f64 {
    c.dot(LUMA)
}

/// The rotation by (0.6, 0.8) the shaders turn their second tile samples by.
fn turned(p: DVec2) -> DVec2 {
    DVec2::new(p.x * 0.6 + p.y * 0.8, p.y * 0.6 - p.x * 0.8)
}

fn srgb_to_linear(c: f64) -> f64 {
    if c <= 0.04045 {
        c / 12.92
    } else {
        ((c + 0.055) / 1.055).powf(2.4)
    }
}

fn linear_to_srgb(c: f64) -> f64 {
    let c = c.clamp(0.0, 1.0);
    if c <= 0.003_130_8 {
        c * 12.92
    } else {
        1.055 * c.powf(1.0 / 2.4) - 0.055
    }
}

/// An sRGB hex colour as linear RGB (`vg_linear`, `srgb_hex`).
fn hex(hex: u32) -> DVec3 {
    DVec3::new(
        srgb_to_linear(((hex >> 16) & 255) as f64 / 255.0),
        srgb_to_linear(((hex >> 8) & 255) as f64 / 255.0),
        srgb_to_linear((hex & 255) as f64 / 255.0),
    )
}

// ------------------------------------------------------------------ textures

/// One mip level, linear RGBA, rows in the order the GPU addresses them (v = 0 first).
struct Level {
    width: usize,
    height: usize,
    texels: Vec<[f32; 4]>,
}

/// A texture as the GPU samples it: linear RGBA mips (2×2 box filtered), level 0 the
/// file itself, flipped at load when the material flips it so v always indexes rows.
struct Texture {
    levels: Vec<Level>,
}

impl Texture {
    /// From RGBA8 rows as stored: `srgb` decodes the colour (alpha stays linear),
    /// `flip_y` puts the last row at v = 0, as a `TextureRef` with `flip_y` uploads.
    fn from_rgba8(width: usize, height: usize, bytes: &[u8], srgb: bool, flip_y: bool) -> Texture {
        let decode = |b: u8| {
            let c = b as f64 / 255.0;
            (if srgb { srgb_to_linear(c) } else { c }) as f32
        };
        let mut texels = Vec::with_capacity(width * height);
        for row in 0..height {
            let source = if flip_y { height - 1 - row } else { row };
            for pixel in bytes[source * width * 4..(source + 1) * width * 4]
                .as_chunks::<4>()
                .0
            {
                texels.push([
                    decode(pixel[0]),
                    decode(pixel[1]),
                    decode(pixel[2]),
                    pixel[3] as f32 / 255.0,
                ]);
            }
        }
        let mut levels = vec![Level {
            width,
            height,
            texels,
        }];
        loop {
            let last = levels.last().unwrap();
            if last.width == 1 && last.height == 1 {
                break;
            }
            let (w, h) = (last.width, last.height);
            let (nw, nh) = ((w / 2).max(1), (h / 2).max(1));
            let mut next = Vec::with_capacity(nw * nh);
            for y in 0..nh {
                for x in 0..nw {
                    let mut sum = [0.0f32; 4];
                    for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                        let t = last.texels[(y * 2 + dy).min(h - 1) * w + (x * 2 + dx).min(w - 1)];
                        for c in 0..4 {
                            sum[c] += t[c] * 0.25;
                        }
                    }
                    next.push(sum);
                }
            }
            levels.push(Level {
                width: nw,
                height: nh,
                texels: next,
            });
        }
        Texture { levels }
    }

    /// A file under `public/`.
    fn file(path: &str, srgb: bool, flip_y: bool) -> Texture {
        let full = public().join(path);
        let image = image::open(&full)
            .unwrap_or_else(|error| panic!("{}: {error}", full.display()))
            .to_rgba8();
        let (w, h) = (image.width() as usize, image.height() as usize);
        Texture::from_rgba8(w, h, image.as_raw(), srgb, flip_y)
    }

    fn width(&self) -> f64 {
        self.levels[0].width as f64
    }

    /// The texel at whole coordinates of `level`, addressed like the sampler.
    fn texel(&self, level: usize, x: i64, y: i64, wrap: Wrap) -> DVec4 {
        let l = &self.levels[level];
        let address = |i: i64, n: usize| -> usize {
            let n = n as i64;
            (match wrap {
                Wrap::Clamp => i.clamp(0, n - 1),
                Wrap::Repeat => i.rem_euclid(n),
                Wrap::Mirror => {
                    let m = i.rem_euclid(2 * n);
                    if m >= n { 2 * n - 1 - m } else { m }
                }
            }) as usize
        };
        let t = l.texels[address(y, l.height) * l.width + address(x, l.width)];
        DVec4::new(t[0] as f64, t[1] as f64, t[2] as f64, t[3] as f64)
    }

    /// `textureLoad` at level 0, clamped.
    fn load(&self, x: i64, y: i64) -> DVec4 {
        self.texel(0, x, y, Wrap::Clamp)
    }

    /// `textureSampleLevel` at a whole level: bilinear.
    fn bilinear(&self, uv: DVec2, level: usize, wrap: Wrap) -> DVec4 {
        let level = level.min(self.levels.len() - 1);
        let l = &self.levels[level];
        let x = uv.x * l.width as f64 - 0.5;
        let y = uv.y * l.height as f64 - 0.5;
        let (x0, y0) = (x.floor(), y.floor());
        let (fx, fy) = (x - x0, y - y0);
        let (x0, y0) = (x0 as i64, y0 as i64);
        let a = self.texel(level, x0, y0, wrap);
        let b = self.texel(level, x0 + 1, y0, wrap);
        let c = self.texel(level, x0, y0 + 1, wrap);
        let d = self.texel(level, x0 + 1, y0 + 1, wrap);
        (a * (1.0 - fx) + b * fx) * (1.0 - fy) + (c * (1.0 - fx) + d * fx) * fy
    }

    /// `textureSampleLevel` at a fractional level: trilinear.
    fn trilinear(&self, uv: DVec2, lod: f64, wrap: Wrap) -> DVec4 {
        let lod = lod.clamp(0.0, (self.levels.len() - 1) as f64);
        let low = lod.floor();
        let t = lod - low;
        let a = self.bilinear(uv, low as usize, wrap);
        if t < 1e-6 {
            return a;
        }
        a + (self.bilinear(uv, low as usize + 1, wrap) - a) * t
    }

    /// `textureSample` (plus `bias`) where one output texel spans `footprint` in uv
    /// units: the level the GPU picks for a pixel that size.
    fn sample(&self, uv: DVec2, footprint: f64, bias: f64, wrap: Wrap) -> DVec4 {
        let lod = (footprint * self.width()).max(1e-9).log2() + bias;
        self.trilinear(uv, lod, wrap)
    }
}

fn public() -> PathBuf {
    PathBuf::from(concat!(env!("CARGO_MANIFEST_DIR"), "/../../../public"))
}

// ------------------------------------------------------------------ the noise tile

/// The ground effects' shared noise tile (`effects/ground_noise.rs`): 256² texels,
/// red and green value noise on an 8-texel lattice, blue and alpha white noise,
/// linear RGBA8, repeating. Rebuilt with the same hashes, byte for byte.
mod noise_tile {
    use super::*;

    const SIZE: usize = 256;
    const CELL: usize = 8;

    fn hash(x: u32, y: u32, channel: u32) -> u32 {
        let mut h = x
            .wrapping_mul(0x9E37_79B1)
            .wrapping_add(y.wrapping_mul(0x85EB_CA77))
            .wrapping_add(channel.wrapping_mul(0xC2B2_AE3D));
        h ^= h >> 16;
        h = h.wrapping_mul(0x7FEB_352D);
        h ^= h >> 15;
        h = h.wrapping_mul(0x846C_A68B);
        h ^ (h >> 16)
    }

    fn unit(h: u32) -> f32 {
        (h >> 8) as f32 / 16_777_216.0
    }

    fn value(x: usize, y: usize, channel: u32) -> f32 {
        let cells = (SIZE / CELL) as u32;
        let fx = (x as f32 + 0.5) / CELL as f32;
        let fy = (y as f32 + 0.5) / CELL as f32;
        let (ix, iy) = (fx.floor(), fy.floor());
        let (tx, ty) = (fx - ix, fy - iy);
        let (ux, uy) = (tx * tx * (3.0 - 2.0 * tx), ty * ty * (3.0 - 2.0 * ty));
        let corner = |dx: u32, dy: u32| {
            unit(hash(
                (ix as u32 + dx) % cells,
                (iy as u32 + dy) % cells,
                channel,
            ))
        };
        let top = corner(0, 0) + (corner(1, 0) - corner(0, 0)) * ux;
        let bottom = corner(0, 1) + (corner(1, 1) - corner(0, 1)) * ux;
        top + (bottom - top) * uy
    }

    pub(super) fn tile() -> &'static Texture {
        static TILE: OnceLock<Texture> = OnceLock::new();
        TILE.get_or_init(|| {
            let mut pixels = Vec::with_capacity(SIZE * SIZE * 4);
            for y in 0..SIZE {
                for x in 0..SIZE {
                    let white = hash(x as u32, y as u32, 7);
                    pixels.extend_from_slice(&[
                        (value(x, y, 1) * 255.0).round() as u8,
                        (value(x, y, 2) * 255.0).round() as u8,
                        white as u8,
                        (white >> 8) as u8,
                    ]);
                }
            }
            Texture::from_rgba8(SIZE, SIZE, &pixels, false, false)
        })
    }
}

/// `ground_noise` (`ground_noise.wgsl`): two value noises at `p` in lattice units,
/// repeating every 32 cells, from the tile's finest level.
fn ground_noise(p: DVec2) -> DVec2 {
    let t = noise_tile::tile().bilinear(p / 32.0, 0, Wrap::Repeat);
    DVec2::new(t.x, t.y)
}

/// `ground_hash`: two random numbers for the lattice cell holding `cell`.
pub(crate) fn ground_hash(cell: DVec2) -> DVec2 {
    let t = noise_tile::tile().load(
        (cell.x.floor() as i64).rem_euclid(256),
        (cell.y.floor() as i64).rem_euclid(256),
    );
    DVec2::new(t.z, t.w)
}

// ------------------------------------------------------------------ rendering

/// Evaluates `f(col, row)` for every texel of a `pixels`² grid, rows split over
/// the machine's threads.
fn grid<T: Send + Clone + Default>(pixels: usize, f: impl Fn(usize, usize) -> T + Sync) -> Vec<T> {
    let mut out = vec![T::default(); pixels * pixels];
    let threads = std::thread::available_parallelism().map_or(4, |n| n.get());
    let rows_per = pixels.div_ceil(threads);
    std::thread::scope(|scope| {
        for (chunk, rows) in out.chunks_mut(rows_per * pixels).enumerate() {
            let f = &f;
            scope.spawn(move || {
                for (i, value) in rows.iter_mut().enumerate() {
                    let row = chunk * rows_per + i / pixels;
                    *value = f(i % pixels, row);
                }
            });
        }
    });
    out
}

/// The world position of a texel's centre.
fn texel_centre(min_x: f64, min_z: f64, texel: f64, col: usize, row: usize) -> DVec2 {
    DVec2::new(
        min_x + (col as f64 + 0.5) * texel,
        min_z + (row as f64 + 0.5) * texel,
    )
}

/// Packs linear colours into an image.
fn image(min_x: f64, min_z: f64, size: f64, pixels: usize, colors: &[DVec3]) -> GroundImage {
    let mut rgb = Vec::with_capacity(pixels * pixels * 3);
    for c in colors {
        for v in [c.x, c.y, c.z] {
            rgb.push((linear_to_srgb(v) * 255.0).round() as u8);
        }
    }
    GroundImage {
        min_x,
        min_z,
        size,
        pixels,
        rgb,
        tinted: false,
    }
}

/// A ground mesh's vertex colours over its regular X/Z grid (`plane_geometry_segments`),
/// read back between the vertices bilinearly.
struct VertexTint {
    min: DVec2,
    step: f64,
    side: usize,
    colors: Vec<DVec3>,
}

impl VertexTint {
    /// The first mesh under the node named `group` that carries vertex colours, in
    /// the group's frame, which must only move it.
    fn find(root: &Node, group: &str) -> Option<VertexTint> {
        fn named<'a>(node: &'a Node, name: &str) -> Option<&'a Node> {
            if node.name == name {
                return Some(node);
            }
            node.children.iter().find_map(|child| named(child, name))
        }
        let group = named(root, group)?;
        let node = group.children.iter().find(|child| {
            child
                .drawable
                .as_ref()
                .is_some_and(|d| !d.mesh.colors.is_empty())
        })?;
        let mesh = &node.drawable.as_ref()?.mesh;
        let offset = DVec2::new(
            group.position.x + node.position.x,
            group.position.z + node.position.z,
        );
        let side = (mesh.positions.len() as f64).sqrt().round() as usize;
        if side < 2 || side * side != mesh.positions.len() {
            return None;
        }
        let at = |p: &[f32; 3]| DVec2::new(p[0] as f64, p[2] as f64) + offset;
        let (mut min, mut max) = (DVec2::splat(f64::MAX), DVec2::splat(f64::MIN));
        for p in &mesh.positions {
            min = min.min(at(p));
            max = max.max(at(p));
        }
        let step = (max.x - min.x) / (side - 1) as f64;
        let mut colors = vec![DVec3::ONE; side * side];
        for (p, c) in mesh.positions.iter().zip(&mesh.colors) {
            let cell = ((at(p) - min) / step).round();
            colors[cell.y as usize * side + cell.x as usize] =
                DVec3::new(c[0] as f64, c[1] as f64, c[2] as f64);
        }
        Some(VertexTint {
            min,
            step,
            side,
            colors,
        })
    }

    fn at(&self, p: DVec2) -> DVec3 {
        let last = (self.side - 1) as f64;
        let f = ((p - self.min) / self.step).clamp(DVec2::ZERO, DVec2::splat(last));
        let i = f.floor().min(DVec2::splat(last - 1.0));
        let t = f - i;
        let (x, y) = (i.x as usize, i.y as usize);
        let c = |dx: usize, dy: usize| self.colors[(y + dy) * self.side + x + dx];
        let top = c(0, 0).lerp(c(1, 0), t.x);
        let bottom = c(0, 1).lerp(c(1, 1), t.x);
        top.lerp(bottom, t.y)
    }
}

/// A shaded image: `shade(p, texel)` at every texel centre.
fn shaded(
    min_x: f64,
    min_z: f64,
    size: f64,
    shade: impl Fn(DVec2, f64) -> DVec3 + Sync,
) -> GroundImage {
    let pixels = IMAGE_PIXELS;
    let texel = size / pixels as f64;
    let colors = grid(pixels, |col, row| {
        shade(texel_centre(min_x, min_z, texel, col, row), texel)
    });
    image(min_x, min_z, size, pixels, &colors)
}

/// `fwidth` of a field sampled on a grid: forward differences, backward at the far
/// edges.
fn fwidth(values: &[f64], pixels: usize, col: usize, row: usize) -> f64 {
    let at = |c: usize, r: usize| values[r * pixels + c];
    let here = at(col, row);
    let dx = if col + 1 < pixels {
        at(col + 1, row) - here
    } else {
        here - at(col - 1, row)
    };
    let dy = if row + 1 < pixels {
        at(col, row + 1) - here
    } else {
        here - at(col, row - 1)
    };
    dx.abs() + dy.abs()
}

/// The mip bias the tiles' grain (grass blades, dirt, dock concrete, quarry grit) is
/// sampled with: the level of a pixel half a texel across, about the gameplay camera's
/// pixel, since the port shows each texel about two pixels wide. A texel's own level
/// smooths the grain to a few percent and the ground reads as plastic; half of it
/// keeps the grain the original shows, which the tiles' irregular detail carries
/// without visible aliasing.
const GRAIN_BIAS: f64 = -1.0;

/// Images per side over a map's arena square: 2 gives 6.25 cm texels over 128 m, about
/// twice the gameplay camera's pixel, so the turf's edge, treads, setts and slab joints
/// keep their shapes and the grain (`add_grain`) shows. 3 looked a little crisper but
/// took 17% more of a map's texture memory, against 6%.
pub const ARENA_TILES: usize = 2;

/// A square of `size` metres from (`min`, `min`) cut into `per_side`² squares, as
/// (min x, min z, size), row by row from the north-west.
fn tiles(min: f64, size: f64, per_side: usize) -> Vec<(f64, f64, f64)> {
    let step = size / per_side as f64;
    (0..per_side * per_side)
        .map(|i| {
            let (col, row) = (i % per_side, i / per_side);
            (min + col as f64 * step, min + row as f64 * step, step)
        })
        .collect()
}

// ------------------------------------------------------------------ ground macro

/// The lit shaders' ground variation (`common.wgsl` `ground_macro` and
/// `apply_ground_macro`, `standard.wgsl` after every effect's surface): rough,
/// upward-facing surfaces take broad albedo patches from the atmosphere map's relief
/// (`atmosphere_map.rs`), hollows darker and crests lighter and bleached toward straw,
/// and acid yellow-greens calmed toward sap green. It changes the base colour the
/// lighting sees, so it belongs in the albedo. A map's strengths are its
/// `theme_atmosphere` `Ground` `tone` and `dry_bleach`.
#[derive(Clone, Copy, Debug)]
pub struct GroundMacro {
    tone: f64,
    dry_bleach: f64,
}

/// The Neighborhood's (`senda_atmosphere`): the village's tone, its warm sun already
/// yellowing the crests.
const SENDA_MACRO: GroundMacro = GroundMacro {
    tone: 0.16,
    dry_bleach: 0.06,
};

/// The ground variation of map `map_id`'s lit surfaces, or None where its theme has
/// none (the extra levels draw with the custom theme's `Ground::NONE`).
pub fn ground_macro(map_id: &str) -> Option<GroundMacro> {
    match map_id {
        "Village" => Some(village::MACRO),
        "Harbor" => Some(harbor::MACRO),
        "Quarry" => Some(quarry::MACRO),
        "Neighborhood" => Some(SENDA_MACRO),
        _ => None,
    }
}

/// Metres between the samples [`GroundMacro::apply_around`] averages, on a 3 x 3 grid:
/// a third of the Neighborhood's 2.75 m ground grid, so a vertex carries the relief's
/// mean over the ground round it rather than aliasing its few-metre hummocks.
const MACRO_FOOTPRINT_STEP: f64 = 0.9;

impl GroundMacro {
    /// The colour of flat ground at `p` with this variation, for its `roughness`.
    fn apply(&self, color: DVec3, p: DVec2, roughness: f64) -> DVec3 {
        self.apply_weighted(color, p, smoothstep(0.55, 0.7, roughness))
    }

    /// The colour of a lit surface at `p` facing `normal_y` (world up is 1) with this
    /// variation (`ground_macro`'s weight: flat and rough), averaged over the ground
    /// round `p`, for a vertex colour that stands for a few metres of surface.
    pub fn apply_around(&self, color: DVec3, p: DVec2, normal_y: f64, roughness: f64) -> DVec3 {
        let weight = smoothstep(0.8, 0.95, normal_y) * smoothstep(0.55, 0.7, roughness);
        if weight <= 0.0 {
            return color;
        }
        let mut sum = DVec3::ZERO;
        for dz in -1..=1 {
            for dx in -1..=1 {
                let at = p + DVec2::new(dx as f64, dz as f64) * MACRO_FOOTPRINT_STEP;
                sum += self.apply_weighted(color, at, weight);
            }
        }
        sum / 9.0
    }

    // `ground_macro`'s per-pixel weight, then `apply_ground_macro`.
    fn apply_weighted(&self, color: DVec3, p: DVec2, weight: f64) -> DVec3 {
        if weight <= 0.0 {
            return color;
        }
        let height = relief_height(p);
        let tone = height * self.tone * weight;
        let dry = height.max(0.0) * self.dry_bleach * weight;
        let bleached = DVec3::splat(luma(color)) * DVec3::new(1.06, 1.0, 0.86);
        mix3(calm_yellow_green(color, weight), bleached, dry) * (1.0 + tone)
    }
}

/// `noise_lattice::lattice_hash`: an integer hash of a lattice cell, 0..1.
fn lattice_hash(x: i32, y: i32) -> f64 {
    let mut h = (x as u32).wrapping_mul(1_597_334_677) ^ (y as u32).wrapping_mul(3_812_015_801);
    h = (h ^ (h >> 16)).wrapping_mul(2_246_822_519);
    h ^= h >> 13;
    (h >> 8) as f64 / 16_777_216.0
}

/// Value noise on the hashed lattice (`atmosphere_map::value_noise_gradient`'s value).
fn lattice_value(x: f64, y: f64) -> f64 {
    let (cx, cy) = (x.floor() as i32, y.floor() as i32);
    let (fx, fy) = (x - x.floor(), y - y.floor());
    let (a, b) = (lattice_hash(cx, cy), lattice_hash(cx + 1, cy));
    let (c, d) = (lattice_hash(cx, cy + 1), lattice_hash(cx + 1, cy + 1));
    let (ux, uy) = (fx * fx * (3.0 - 2.0 * fx), fy * fy * (3.0 - 2.0 * fy));
    a + (b - a) * ux + (c - a) * uy + (a - b - c + d) * ux * uy
}

/// `atmosphere_map::relief`'s height at `p`: -1 in the hollows to 1 on the crests,
/// broad swells and finer hummocks, faded out 172-188 m from the centre.
fn relief_height(p: DVec2) -> f64 {
    let span = p.x.abs().max(p.y.abs());
    let share = 1.0 - smoothstep(172.0, 188.0, span);
    let swell = lattice_value(p.x * 0.045 + 13.7, p.y * 0.045 - 5.3);
    let hummock = lattice_value(p.x * 0.16 - 2.9, p.y * 0.16 + 8.1);
    ((swell - 0.5) * 1.4 + (hummock - 0.5) * 0.6) * share
}

/// `common.wgsl` `calm_yellow_green`: acid lime turned toward sap green.
fn calm_yellow_green(color: DVec3, weight: f64) -> DVec3 {
    let ratio = color.y / color.x.max(1e-4);
    let vivid = 1.0 - color.z / color.y.max(1e-4);
    let yellow = smoothstep(0.66, 0.84, ratio)
        * (1.0 - smoothstep(1.25, 1.7, ratio))
        * smoothstep(0.45, 0.7, vivid)
        * weight;
    let mut c = color;
    c.x *= 1.0 - 0.18 * yellow;
    c.z = mix(c.z, c.y * 0.35, 0.06 * yellow);
    c
}

// ------------------------------------------------------------------ Pine Village

/// Pine Village: the meadow worn into dirt roads of `meadow_sway.wgsl`'s ground mode
/// (`village_ground`) over the still layers of `meadow_bake.wgsl`
/// (`village_ground_bake`), evaluated directly at each texel rather than through the
/// bake's pages. Two images: the arena out to the plan's ±64 m, and the valley out to
/// ±170 m (the bake's second row; its middle repeats the arena at a coarser texel).
pub(crate) use village::tuft_color;

mod village {
    use super::*;

    /// The arena's half size (`sim::model_data::ARENA`, the material's params[0].y).
    const EXTENT: f64 = sloppy_core::sim::model_data::ARENA;
    /// The roads (`village_roads::village_roads`, the material's params[1..3]): the
    /// north-south roads' centre x, the east-west ones' centre z, and the half widths
    /// of the outer and centre strips of each family.
    const ALONG_X: [f64; 3] = [-52.0, 0.0, 52.0];
    const ACROSS_Z: [f64; 3] = [-38.0, 0.0, 38.0];
    const ALONG_HALF: (f64, f64) = (5.0, 9.0);
    const ACROSS_HALF: (f64, f64) = (4.0, 6.0);
    /// The village's sun (`presentation::theme`: from (-45, 46, 28)), toward it.
    fn sun() -> DVec3 {
        DVec3::new(-45.0, 46.0, 28.0).normalize()
    }

    // `meadow_sway.wgsl`'s constants.
    const VG_SQUARE_MAIN: DVec2 = DVec2::new(7.4, 26.0);
    const VG_SQUARE_CROSS: DVec2 = DVec2::new(20.5, 4.4);
    const VG_SETT: DVec2 = DVec2::new(0.44, 0.29);
    const VG_KERB_WIDTH: f64 = 0.36;
    const VG_KERB_STONE: f64 = 0.68;
    const VG_KERB_RISE: f64 = 0.07;
    const VG_ARENA_PLAN: f64 = 64.0;
    const VG_VALLEY_PLAN: f64 = 170.0;
    const VG_PLAN_WIDTH: f64 = 1536.0;
    const VG_PLAN_HEIGHT: f64 = 512.0;
    const VG_COVER_RANGE: f64 = 1.5;
    const VG_TREAD_REACH: f64 = 1.0;
    const VG_TREAD_HALF: f64 = 0.27;
    const VG_ROOT_EARTH: DVec3 = DVec3::new(0.135, 0.095, 0.06);
    const VG_ENCLOSURE: f64 = 42.0;
    const VG_HEDGE_HEIGHT: f64 = 1.5;
    const VG_SILT_RANGE: f64 = 1.2;
    /// A lawn's own mid green (linear), and metres between the paths across the lawns.
    const VG_LAWN_EVEN: DVec3 = DVec3::new(0.116, 0.158, 0.074);
    const VG_PATH_GAP: f64 = 23.0;
    /// The grass tile's mean luminance, one over its (part greyed) mean colour, and the
    /// metres its two scales span.
    const VG_GRASS_TILE_LUMA: f64 = 0.221;
    const VG_BLADES_MEAN: DVec3 = DVec3::new(3.742, 4.587, 8.621);
    const VG_BLADE_TILE: f64 = 5.6;
    const VG_TUSSOCK_TILE: f64 = 21.0;
    const VG_BAKE_PAGE: f64 = 512.0;
    /// The plan's arena square: 128 m over 512 texels.
    const PLAN_TEXEL: f64 = 2.0 * VG_ARENA_PLAN / VG_PLAN_HEIGHT;

    /// The lit shader's ground variation over the village (`theme_atmosphere`).
    pub(super) const MACRO: GroundMacro = GroundMacro {
        tone: 0.16,
        dry_bleach: 0.14,
    };

    /// The valley terrain's group (`village_landscape`).
    const LANDSCAPE: &str = "pine-valley-landscape";

    pub(super) fn grounds(scenery: &Node) -> Vec<GroundImage> {
        let village = Village::load(scenery);
        let mut images: Vec<GroundImage> = tiles(-VG_ARENA_PLAN, 2.0 * VG_ARENA_PLAN, ARENA_TILES)
            .into_iter()
            .map(|(min_x, min_z, size)| village.image(min_x, min_z, size))
            .collect();
        images.push(village.image(-VG_VALLEY_PLAN, -VG_VALLEY_PLAN, 2.0 * VG_VALLEY_PLAN));
        for image in &mut images {
            image.tinted = true;
        }
        images
    }

    /// The ground material's textures (`ground_surfaces::village_ground_material`).
    struct Village {
        /// The dry-grass tile, mirrored, at world / 8 m (`ground_uvs`).
        grass: Texture,
        /// The packed-dirt tile, repeated.
        dirt: Texture,
        /// The baked plan (`village_ground.rs`): linear data, rows from the most
        /// negative z, clamped.
        plan: Texture,
        /// The valley terrain's vertex colours: broad patches, and the creek's muddy
        /// bank (`village_landscape`'s `bank`). `meadow_sway.wgsl` multiplies them
        /// into the grass alone (the crops take little of them), so the images carry
        /// them; the arena's floor has white ones.
        valley_tint: VertexTint,
    }

    /// `VgPlan`.
    struct Plan {
        inside: f64,
        worn: f64,
        trampled: f64,
        garden: f64,
        open: f64,
        field: f64,
        field_code: f64,
        wet_bank: f64,
        tracks: DVec4,
    }

    /// The grass and dirt tiles at a point: the blades' two scales, their speckle and
    /// tussocks (1 on average), and the dirt's grain.
    struct Tiles {
        near: DVec3,
        far: DVec3,
        detail: f64,
        tussock: f64,
        dirt_broad: f64,
        dirt_detail: f64,
    }

    impl Tiles {
        /// `village_ground`'s `blades`: both scales in their own colours, quiet out in
        /// a lawn (`cover` high) and fuller toward its edges.
        fn blades(&self, cover: f64, footprint: f64) -> DVec3 {
            let close = 1.0 - smoothstep(0.012, 0.03, footprint);
            let lively = (1.0 - smoothstep(0.1, 0.55, cover)).max(close);
            let hued = |c: DVec3| mix3(DVec3::splat(luma(c)), c, 0.6) * VG_BLADES_MEAN;
            (mix3(DVec3::ONE, hued(self.near), mix(0.22, 0.68, lively))
                * mix3(
                    DVec3::ONE,
                    hued(self.far),
                    mix(0.2, 0.44, lively) - close * 0.15,
                ))
            .clamp(DVec3::splat(0.35), DVec3::splat(1.75))
        }
    }

    /// `VgEdge`.
    struct Edge {
        lawn_side: f64,
        density: f64,
        cover: f64,
        root_damp: f64,
        straw: f64,
    }

    // `vg_hash`, `vg_hash2`'s sibling and the arithmetic value noise the bake uses.
    fn vg_hash(p: DVec2) -> f64 {
        let mut p3 = DVec3::new(p.x, p.y, p.x) * 0.1031;
        p3 -= p3.floor();
        p3 += DVec3::splat(p3.dot(DVec3::new(p3.y, p3.z, p3.x) + 33.33));
        fract((p3.x + p3.y) * p3.z)
    }

    fn vg_noise(p: DVec2) -> f64 {
        let i = p.floor();
        let f = p - i;
        let u = f * f * (DVec2::splat(3.0) - 2.0 * f);
        let a = vg_hash(i);
        let b = vg_hash(i + DVec2::new(1.0, 0.0));
        let c = vg_hash(i + DVec2::new(0.0, 1.0));
        let d = vg_hash(i + DVec2::new(1.0, 1.0));
        mix(mix(a, b, u.x), mix(c, d, u.x), u.y)
    }

    fn vg_fbm(p: DVec2) -> f64 {
        vg_noise(p) * 0.55 + vg_noise(p * 2.07 + 17.3) * 0.3 + vg_noise(p * 4.13 - 9.1) * 0.15
    }

    /// `vg_box`: signed distance outside a rounded box at the origin.
    fn vg_box(p: DVec2, half: DVec2, radius: f64) -> f64 {
        let q = p.abs() - half + radius;
        q.max(DVec2::ZERO).length() + q.x.max(q.y).min(0.0) - radius
    }

    /// `vg_square_edge`: (metres inside the square, coordinate along the nearest
    /// stretch of kerb, that stretch's outward direction).
    fn vg_square_edge(p: DVec2) -> DVec4 {
        let a = p.abs();
        let s = DVec2::new(
            if p.x >= 0.0 { 1.0 } else { -1.0 },
            if p.y >= 0.0 { 1.0 } else { -1.0 },
        );
        let in_main = a.x < VG_SQUARE_MAIN.x && a.y < VG_SQUARE_MAIN.y;
        let in_cross = a.x < VG_SQUARE_CROSS.x && a.y < VG_SQUARE_CROSS.y;
        if in_main && in_cross {
            let inner = (VG_SQUARE_MAIN.x - a.x).max(VG_SQUARE_CROSS.y - a.y);
            return DVec4::new(inner, 0.0, s.x * FRAC_1_SQRT_2, s.y * FRAC_1_SQRT_2);
        }
        if in_main {
            let side = VG_SQUARE_MAIN.x - a.x;
            let end = VG_SQUARE_MAIN.y - a.y;
            if side.max(end) < VG_KERB_WIDTH {
                return DVec4::new(side.min(end), 0.0, s.x * FRAC_1_SQRT_2, s.y * FRAC_1_SQRT_2);
            }
            return if side < end {
                DVec4::new(side, p.y, s.x, 0.0)
            } else {
                DVec4::new(end, p.x, 0.0, s.y)
            };
        }
        if in_cross {
            let side = VG_SQUARE_CROSS.y - a.y;
            let end = VG_SQUARE_CROSS.x - a.x;
            if side.max(end) < VG_KERB_WIDTH {
                return DVec4::new(side.min(end), 0.0, s.x * FRAC_1_SQRT_2, s.y * FRAC_1_SQRT_2);
            }
            return if side < end {
                DVec4::new(side, p.x, 0.0, s.y)
            } else {
                DVec4::new(end, p.y, s.x, 0.0)
            };
        }
        let outside = vg_box(p, VG_SQUARE_MAIN, 0.0).min(vg_box(p, VG_SQUARE_CROSS, 0.0));
        DVec4::new(-outside, 0.0, 0.0, 0.0)
    }

    fn vg_square(p: DVec2) -> f64 {
        vg_square_edge(p).x
    }

    /// `vg_strip`: one road family's nearest strip (signed metres inside it, offset
    /// across it, half width).
    fn vg_strip(across: f64, along: f64, centres: [f64; 3], outer: f64, centre: f64) -> DVec3 {
        let mut best = DVec3::new(-1000.0, 0.0, 1.0);
        for (i, c) in centres.iter().enumerate() {
            let half = if i == 1 { centre } else { outer };
            let offset = across - c;
            let inside = (half - offset.abs()).min(EXTENT - 1.0 - along.abs());
            if inside > best.x {
                best = DVec3::new(inside, offset, half);
            }
        }
        best
    }

    fn vg_long_grass(p: DVec2) -> f64 {
        (p.x * 0.083 + p.y * 0.041).sin() * (p.y * 0.067 - p.x * 0.029).cos() * 0.65
            + (p.x * 0.19 - p.y * 0.16 + 1.3).sin() * 0.35
    }

    fn vg_swell(p: DVec2) -> f64 {
        (vg_noise(p * 0.075 + 90.0) - 0.5) * 1.9
            + (vg_noise(DVec2::new(p.x * 0.17 - p.y * 0.12, p.y * 0.17 + p.x * 0.12) + 4.0) - 0.5)
                * 0.55
    }

    /// `vg_lawn_tone`: the meadow's broad colour (xyz) and how much has dried (w).
    fn vg_lawn_tone(p: DVec2) -> DVec4 {
        let warp = DVec2::new(vg_noise(p * 0.021 + 1.7), vg_noise(p * 0.021 + 8.3)) - 0.5;
        let q = p + warp * 26.0;
        let broad = vg_noise(q * 0.034);
        let turned = DVec2::new(q.x * 0.6 - q.y * 0.8, q.x * 0.8 + q.y * 0.6);
        let patches = vg_noise(turned * 0.13 + 5.0);
        let swell = vg_swell(p);
        let sward = vg_noise(q * 0.052 + 11.0) * 0.75 + patches * 0.25;
        let lush = (smoothstep(0.36, 0.72, broad * 0.7 + patches * 0.3) * 0.6
            + smoothstep(-0.05, -0.8, swell) * 0.45)
            .max(smoothstep(0.4, 0.28, sward) * 0.9)
            .clamp(0.0, 1.0);
        let fresh = smoothstep(0.45, 0.78, patches) * (1.0 - lush);
        let dry = (smoothstep(0.3, 0.95, swell) * 0.8
            + smoothstep(0.62, 0.84, vg_noise(DVec2::new(q.y, -q.x) * 0.052 + 20.0)) * 0.3)
            .max(smoothstep(0.6, 0.72, sward) * 0.85)
            .clamp(0.0, 1.0)
            * (1.0 - lush * 0.85);
        let mut tone = mix3(hex(0x66823c), hex(0x3f6230), lush);
        tone = mix3(tone, hex(0x869c4a), fresh * 0.55);
        tone = mix3(tone, hex(0x9a9268), dry * 0.72);
        tone = mix3(
            tone,
            tone * DVec3::new(0.9, 0.99, 1.08),
            smoothstep(0.5, 0.8, patches) * 0.3 * (1.0 - dry),
        );
        tone = mix3(DVec3::splat(luma(tone)), tone, 0.64);
        (tone * mix(0.82, 1.1, patches) * mix(0.84, 1.12, broad)).extend(dry)
    }

    /// `vg_enclosure_hedge`: a hedge's coverage round the valley's fields.
    fn vg_enclosure_hedge(p: DVec2, aa: f64) -> f64 {
        let lean = DVec2::new(p.x * 0.96 - p.y * 0.28, p.x * 0.28 + p.y * 0.96);
        let bend = (DVec2::new(vg_noise(p * 0.011 + 3.0), vg_noise(p * 0.011 + 9.0)) - 0.5) * 22.0;
        let inner = fract2((lean + bend) / VG_ENCLOSURE);
        let to_edge = inner.x.min(1.0 - inner.x).min(inner.y.min(1.0 - inner.y)) * VG_ENCLOSURE;
        let gap = smoothstep(0.24, 0.32, vg_noise(p * 0.07 + 13.0));
        let hedge_half = 1.1 + (vg_noise(p * 0.45 + 8.0) - 0.5) * 0.7;
        (1.0 - smoothstep(hedge_half - aa, hedge_half + aa * 2.0 + 0.15, to_edge))
            * gap
            * (1.0
                - smoothstep(
                    VG_VALLEY_PLAN - 22.0,
                    VG_VALLEY_PLAN - 8.0,
                    p.x.abs().max(p.y.abs()),
                ))
    }

    /// `vg_plan_uv`: the plan's uv at `p` in square `square` of half size `half`.
    fn vg_plan_uv(p: DVec2, half: f64, square: f64) -> DVec2 {
        let edge = 0.5 / VG_PLAN_HEIGHT;
        let uv = (p / half * 0.5 + 0.5).clamp(DVec2::splat(edge), DVec2::splat(1.0 - edge));
        DVec2::new((square + uv.x) / 3.0, uv.y)
    }

    /// `vg_crop`: a crop field's colour (the furrow height is relief, dropped).
    fn vg_crop(p: DVec2, code: f64, footprint: f64) -> DVec3 {
        let crop = (code / 64.0).floor();
        let bin = ((code - crop * 64.0) / 8.0).floor();
        let angle = bin * FRAC_PI_8;
        let across = p.dot(DVec2::new(-angle.sin(), angle.cos()));
        let along = p.dot(DVec2::new(angle.cos(), angle.sin()));
        let rows_visible = 1.0 - smoothstep(0.08, 0.22, footprint);
        let sway = vg_fbm(p * 0.07 + crop * 13.0);
        if crop < 0.5 {
            let row = (across * 9.0).sin() * 0.5 + 0.5;
            let mut color = mix3(hex(0xa88a43), hex(0xcdb46a), smoothstep(0.25, 0.8, sway));
            color = mix3(
                color,
                hex(0x8f8a46),
                smoothstep(0.6, 0.9, vg_noise(p * 0.3 + 4.0)) * 0.5,
            );
            let ripple = vg_noise(DVec2::new(along * 0.12, across * 0.7)) * 0.6
                + vg_noise(DVec2::new(along * 0.4, across * 2.1)) * 0.4;
            color *= mix(0.86, 1.1, ripple);
            color *= mix(1.0, mix(0.86, 1.06, row), rows_visible);
            let tram = 1.0 - smoothstep(0.25, 0.45, (fract(across / 12.0) - 0.5).abs() * 12.0);
            mix3(color, hex(0x8f7a3e), tram * 0.55)
        } else if crop < 1.5 {
            let row = (across * 8.4).sin() * 0.5 + 0.5;
            let leaf = smoothstep(
                0.35,
                0.7,
                row + (vg_noise(DVec2::new(across * 8.0, along * 3.0)) - 0.5) * 0.4,
            );
            let soil = hex(0x6e543b);
            let green = mix3(hex(0x4f7d2c), hex(0x77a03c), sway);
            let average = mix3(soil, green, 0.58);
            mix3(average, mix3(soil, green, leaf), rows_visible)
        } else if crop < 2.5 {
            let row = (across * 10.5).sin() * 0.5 + 0.5;
            let clod = vg_noise(p * 6.0);
            let mut color = mix3(hex(0x504232), hex(0x88724f), row * 0.7 + clod * 0.3);
            color = mix3(mix3(hex(0x5b4a37), hex(0x78644a), 0.5), color, rows_visible);
            color * mix(0.92, 1.05, sway)
        } else {
            let windrow = 1.0 - smoothstep(0.35, 0.8, (fract(across / 4.5) - 0.5).abs() * 4.5);
            let mut color = mix3(hex(0x9da35b), hex(0xc2bb72), sway);
            color = mix3(color, hex(0xb79a4e), windrow * 0.8);
            let stubble = (across * 14.0).sin() * 0.5 + 0.5;
            color * mix(1.0, mix(0.94, 1.04, stubble), rows_visible)
        }
    }

    /// The texel of the bake page that holds `p` (`vg_bake_row`): the softest edge the
    /// original's hedgerows are drawn with there.
    fn bake_texel(p: DVec2) -> f64 {
        let half = if p.x.abs().max(p.y.abs()) < VG_ARENA_PLAN * (1.0 - 2.0 / VG_BAKE_PAGE) {
            VG_ARENA_PLAN
        } else {
            VG_VALLEY_PLAN
        };
        2.0 * half / VG_BAKE_PAGE
    }

    /// `vg_in_square`.
    fn vg_in_square(p: DVec2) -> bool {
        p.x.abs() < 22.0 && p.y.abs() < 27.5 && vg_square(p) > -0.5
    }

    /// `vg_paved`.
    fn vg_paved(p: DVec2, inside: f64) -> f64 {
        if inside <= 0.0 || p.x.abs() > 22.0 || p.y.abs() > 27.5 {
            return 0.0;
        }
        1.0 - smoothstep(-0.06, 0.06, -vg_square(p))
    }

    /// `vg_road_berm`.
    fn vg_road_berm(p: DVec2, plan: &Plan, packed: f64) -> f64 {
        if plan.worn <= 0.42 || plan.worn >= 0.9 || plan.inside <= 0.0 {
            return 0.0;
        }
        smoothstep(0.42, 0.6, plan.worn)
            * (1.0 - smoothstep(0.68, 0.9, plan.worn))
            * plan.inside
            * (1.0 - packed * 0.7)
            * smoothstep(0.25, 0.55, vg_noise(p * 0.3 + 61.0))
    }

    impl Village {
        fn load(scenery: &Node) -> Village {
            Village {
                grass: Texture::file("textures/ground/dry-grass.webp", true, true),
                dirt: Texture::file("textures/ground/packed-dirt.webp", true, true),
                plan: Texture::file("textures/ground/village-ground.webp", false, false),
                valley_tint: VertexTint::find(scenery, LANDSCAPE)
                    .expect("the village scenery has its valley terrain"),
            }
        }

        /// The vertex colour of the ground mesh showing at `p`: the arena's floor
        /// (white) within the arena, the valley terrain beyond it.
        fn vertex_tint(&self, p: DVec2) -> DVec3 {
            if p.x.abs().max(p.y.abs()) < EXTENT {
                DVec3::ONE
            } else {
                self.valley_tint.at(p)
            }
        }

        fn plan_level(&self, uv: DVec2, level: usize) -> DVec4 {
            self.plan.bilinear(uv, level, Wrap::Clamp)
        }

        /// `vg_arena_worn`: the arena plan's worn dirt through a cubic B-spline.
        fn vg_arena_worn(&self, p: DVec2) -> f64 {
            let texel = (p / VG_ARENA_PLAN * 0.5 + 0.5).clamp(DVec2::ZERO, DVec2::ONE)
                * VG_PLAN_HEIGHT
                - 0.5;
            let i = texel.floor();
            let f = texel - i;
            let f2 = f * f;
            let f3 = f2 * f;
            let one = DVec2::ONE;
            let w0 = (one - 3.0 * f + 3.0 * f2 - f3) / 6.0;
            let w1 = (4.0 * one - 6.0 * f2 + 3.0 * f3) / 6.0;
            let w2 = (one + 3.0 * f + 3.0 * f2 - 3.0 * f3) / 6.0;
            let w3 = f3 / 6.0;
            let g0 = w0 + w1;
            let g1 = w2 + w3;
            let low =
                (i - 0.5 + w1 / g0).clamp(DVec2::splat(0.5), DVec2::splat(VG_PLAN_HEIGHT - 0.5));
            let high =
                (i + 1.5 + w3 / g1).clamp(DVec2::splat(0.5), DVec2::splat(VG_PLAN_HEIGHT - 0.5));
            let scale = DVec2::new(1.0 / VG_PLAN_WIDTH, 1.0 / VG_PLAN_HEIGHT);
            let a = self.plan_level(DVec2::new(low.x, low.y) * scale, 0).x;
            let b = self.plan_level(DVec2::new(high.x, low.y) * scale, 0).x;
            let c = self.plan_level(DVec2::new(low.x, high.y) * scale, 0).x;
            let d = self.plan_level(DVec2::new(high.x, high.y) * scale, 0).x;
            g0.y * (g0.x * a + g1.x * b) + g1.y * (g0.x * c + g1.x * d)
        }

        /// `vg_plan_at`.
        fn plan_at(&self, p: DVec2) -> Plan {
            let inside = 1.0 - smoothstep(EXTENT + 2.0, EXTENT + 3.0, p.x.abs().max(p.y.abs()));
            let arena = self.plan_level(vg_plan_uv(p, VG_ARENA_PLAN, 0.0), 0);
            let valley = self.plan_level(vg_plan_uv(p, VG_VALLEY_PLAN, 1.0), 0);
            let tracks = self.plan_level(vg_plan_uv(p, VG_ARENA_PLAN, 2.0), 0);
            let mut arena_worn = arena.x;
            let smooth_weight = (1.0 - smoothstep(0.2, 0.28, (arena_worn - 0.5).abs())) * inside;
            if smooth_weight > 0.0 {
                arena_worn = mix(arena_worn, self.vg_arena_worn(p), smooth_weight);
            }
            let valley_texel = (vg_plan_uv(p, VG_VALLEY_PLAN, 1.0)
                * DVec2::new(VG_PLAN_WIDTH, VG_PLAN_HEIGHT))
            .clamp(DVec2::new(512.0, 0.0), DVec2::new(1023.0, 511.0));
            Plan {
                inside,
                worn: mix(valley.x, arena_worn, inside),
                trampled: arena.y * inside,
                garden: arena.z * inside,
                open: mix(1.0, arena.w, inside),
                field: valley.y * (1.0 - inside),
                field_code: self
                    .plan
                    .load(valley_texel.x as i64, valley_texel.y as i64)
                    .z
                    * 255.0,
                wet_bank: (1.0 - valley.w) * (1.0 - inside),
                tracks: (tracks.truncate() * inside).extend(mix(1.0, tracks.w, inside)),
            }
        }

        /// Standing water as it looks from overhead: the original mirrors the sky over
        /// its dark mud, which an image cannot, and the mud alone drew as black holes.
        const PUDDLE_SKY: DVec3 = DVec3::new(0.08, 0.088, 0.098);

        /// `vg_edge`: where the turf gives way to the earth.
        fn edge(&self, p: DVec2, plan: &Plan) -> Edge {
            let mut edge = Edge {
                lawn_side: 0.5 - plan.worn,
                density: if plan.worn < 0.5 { 1.0 } else { 0.0 },
                cover: 0.0,
                root_damp: 0.0,
                straw: 0.0,
            };
            let mut breadth = 0.0;
            let mut tuft_height = 0.5;
            if (plan.worn > 0.004 && plan.worn < 0.996) || plan.trampled > 0.4 {
                let wander = (vg_noise(p * 0.7 + 31.0) - 0.5) * 0.07;
                breadth = smoothstep(
                    0.34,
                    0.74,
                    vg_noise(p * 0.035 + 5.0) * 0.8 + vg_noise(p * 0.12 + 2.0) * 0.2,
                )
                .max(smoothstep(0.3, 0.8, plan.trampled) * 0.85);
                edge.lawn_side = 0.5 - plan.worn - wander;
                let spread = mix(0.08, 0.36, breadth);
                edge.density = smoothstep(-spread, spread, edge.lawn_side);
                if plan.trampled > 0.4 {
                    edge.density *= 1.0
                        - smoothstep(
                            0.8,
                            1.1,
                            plan.trampled + (vg_fbm(p * 0.5 + 9.0) - 0.5) * 0.7,
                        ) * 0.45;
                }
                tuft_height = vg_noise(p * 0.85 + 29.0) * 0.5 + 0.25;
                edge.root_damp = smoothstep(-0.45, 0.05, edge.lawn_side)
                    * mix(0.35, 0.8, smoothstep(0.3, 0.7, vg_noise(p * 0.08 + 61.0)));
                edge.straw = smoothstep(0.45, 0.8, vg_noise(p * 0.06 + 50.0));
            }
            // Worn patches where the traffic spills off the lanes and at the feet of what
            // stands on the turf.
            let traffic = smoothstep(0.12, 0.55, plan.trampled)
                .max(smoothstep(0.04, 0.35, plan.worn) * 0.8)
                .max(smoothstep(0.12, 0.5, 1.0 - plan.open) * 0.85);
            let mut bald = 0.0;
            if traffic > 0.0 {
                bald = smoothstep(
                    0.34,
                    0.6,
                    vg_noise(p * 0.2 + 83.0) * 0.55
                        + vg_noise(p * 0.55 + 53.0) * 0.3
                        + vg_noise(p * 1.5 + 29.0) * 0.15,
                ) * traffic
                    * plan.inside;
            }
            edge.cover = (edge.density - 0.5) * 1.2 - bald * 0.95
                + (tuft_height - 0.5) * mix(0.25, 0.75, breadth);
            edge
        }

        /// The fields page's alpha (`village_ground_bake`): the crop fields
        /// (`vg_field_encode`), or on the square the silted earth.
        fn fields_alpha(&self, p: DVec2, plan: &Plan) -> f64 {
            let extra = if plan.inside > 0.0 && vg_in_square(p) {
                let packed = smoothstep(0.2, 0.85, plan.tracks.z);
                let inward = vg_square(p);
                let reach = mix(0.12, 2.6, smoothstep(0.35, 0.8, vg_noise(p * 0.16 + 3.0)));
                let against =
                    1.0 - smoothstep(0.0, reach, inward + (vg_noise(p * 1.3 + 5.0) - 0.5) * 0.3);
                let trodden = smoothstep(
                    0.58,
                    0.86,
                    vg_noise(p * 0.18 + 9.0) * 0.7 + vg_noise(p * 0.9 + 2.0) * 0.3,
                ) * (1.0 - packed * 0.4);
                (against * mix(0.75, 1.15, vg_noise(p * 0.6 + 11.0))).max(trodden * 0.8)
                    / VG_SILT_RANGE
            } else {
                0.5 - 0.5 * plan.field
            };
            extra.clamp(0.0, 1.0)
        }

        /// `vg_bake_grass`: the meadow's colour without the tile's blades.
        fn bake_grass(
            &self,
            p: DVec2,
            plan: &Plan,
            edge: &Edge,
            long_grass: f64,
            wear: f64,
        ) -> DVec3 {
            let lawn = vg_lawn_tone(p).truncate();
            // Out in a lawn the tones draw together, so what lies on it shows.
            let calm = plan.inside * (1.0 - smoothstep(0.05, 0.4, plan.worn.max(plan.trampled)));
            let even = VG_LAWN_EVEN * mix(0.92, 1.08, smoothstep(0.08, 0.22, luma(lawn)));
            let stretch = smoothstep(
                0.2,
                0.8,
                vg_noise(p * 0.1 + 37.0) * 0.7 + vg_noise(p * 0.21 + 71.0) * 0.3,
            );
            let sward = mix3(lawn, even, calm * 0.4)
                * mix3(
                    DVec3::ONE,
                    mix3(
                        DVec3::new(0.72, 0.84, 0.79),
                        DVec3::new(1.27, 1.13, 1.06),
                        stretch,
                    ),
                    calm,
                );
            let mut grass = mix3(
                sward,
                sward * DVec3::new(0.8, 0.92, 0.86),
                long_grass * 0.75,
            );
            let verge_gate = smoothstep(
                0.42,
                0.72,
                vg_noise(p * 0.05 + 19.0) * 0.75 + vg_noise(p * 0.19 + 4.0) * 0.25,
            );
            let walk_drive =
                (plan.trampled * 0.9).max(smoothstep(0.15, 0.7, plan.worn) * 0.35 * verge_gate);
            let mut walked = 0.0;
            if walk_drive > 0.0 {
                let scuff = vg_noise(p * 1.1 + 31.0) * 0.6 + 0.2;
                walked = smoothstep(0.35, 0.7, walk_drive + (scuff - 0.5) * 0.8);
                let khaki = DVec3::splat(luma(grass))
                    * DVec3::new(1.14, 0.965, 0.93)
                    * mix(0.84, 0.98, scuff);
                grass = mix3(grass, khaki, walked * 0.4);
            }
            grass *= mix(
                1.0,
                mix(0.8, 1.16, vg_noise(p * 0.55 + 77.0))
                    * mix(0.86, 1.12, vg_noise(p * 1.25 + 7.0)),
                1.0 - calm * 0.4,
            );
            let tussock_field = vg_noise(p * 0.62 + 17.0);
            grass = mix3(
                grass,
                grass * DVec3::new(0.84, 0.9, 0.82),
                smoothstep(0.55, 0.75, tussock_field) * 0.8 * (1.0 - walked) * (1.0 - calm * 0.5),
            );
            grass = mix3(
                grass,
                grass * DVec3::new(1.13, 1.07, 0.98),
                smoothstep(0.42, 0.22, tussock_field)
                    * 0.7
                    * (1.0 - long_grass)
                    * (1.0 - calm * 0.6),
            );
            let clover =
                smoothstep(0.66, 0.82, vg_noise(p * 1.3 + 2.0)) * (1.0 - wear) * (1.0 - long_grass);
            grass = mix3(grass, hex(0x3f6a36), clover * mix(0.55, 0.2, calm));
            // Drifts of clover with pale heads, coarse clumps and trodden paths.
            if calm > 0.0 {
                let drift = vg_noise(p * 0.12 + 91.0) * 0.64 + vg_noise(p * 0.5 + 12.0) * 0.36;
                let clover_drift = smoothstep(0.5, 0.58, drift) * calm;
                let heads = smoothstep(0.66, 0.8, vg_noise(p * 3.1 + 44.0));
                grass = mix3(
                    grass,
                    mix3(
                        grass * DVec3::new(0.68, 0.87, 0.7),
                        grass * DVec3::new(1.05, 1.08, 1.25),
                        heads * 0.6,
                    ),
                    clover_drift * 0.85,
                );
                let clump = smoothstep(0.62, 0.74, vg_noise(p * 0.9 + 57.0)) * (1.0 - clover_drift);
                grass = mix3(
                    grass,
                    grass * DVec3::new(0.74, 0.84, 0.72),
                    clump * calm * 0.7,
                );
                let bend = (vg_noise(p * 0.045 + 15.0) - 0.5) * 9.0
                    + (vg_noise(p * 0.2 + 66.0) - 0.5) * 1.6;
                let off_path = (fract((p.x * 0.55 + p.y * 0.835 + bend) / VG_PATH_GAP) - 0.5).abs()
                    * VG_PATH_GAP;
                let path = (1.0
                    - smoothstep(0.35, 1.0, off_path + (vg_noise(p * 1.4 + 9.0) - 0.5) * 0.5))
                    * calm;
                // Warmer than the web's: no blades lie over it here to keep it from reading as grey.
                let flattened = DVec3::splat(luma(grass)) * DVec3::new(1.46, 0.95, 0.62);
                grass = mix3(grass, flattened, path * 0.6);
            }
            let thin = (1.0 - edge.density) * smoothstep(-0.15, 0.15, edge.cover);
            grass = mix3(
                grass,
                mix3(grass, VG_ROOT_EARTH, 0.45),
                thin * (1.0 - edge.straw * 0.5) * 0.55,
            );
            grass = mix3(
                grass,
                DVec3::splat(luma(grass)) * DVec3::new(1.05, 0.98, 0.78),
                thin * edge.straw * 0.12,
            );
            let verge_band = (1.0 - smoothstep(0.02, mix(0.06, 0.4, verge_gate), edge.lawn_side))
                * plan.inside
                * mix(0.2, 1.0, verge_gate);
            if verge_band > 0.0 {
                let verge_mottle = mix(0.45, 1.0, smoothstep(0.25, 0.75, vg_noise(p * 0.7 + 13.0)));
                let verge_tone = mix3(
                    DVec3::splat(luma(grass)) * DVec3::new(1.12, 0.93, 0.98) * 0.86,
                    VG_ROOT_EARTH * 2.2,
                    0.5,
                );
                grass = mix3(grass, verge_tone, verge_band * verge_mottle * 0.6);
            }
            let foot = smoothstep(0.0, 0.45, 1.0 - plan.open) * plan.inside;
            grass = mix3(
                grass,
                mix3(
                    grass * DVec3::new(0.78, 0.76, 0.74),
                    DVec3::new(0.15, 0.13, 0.105),
                    0.3,
                ),
                foot * 0.75,
            );
            let valley = 1.0 - plan.inside;
            if valley > 0.0 {
                let meso = vg_noise(p * 0.15 - 11.0) * 0.62 + vg_noise(p * 0.31 + 6.0) * 0.38;
                let rough = smoothstep(0.42, 0.68, vg_noise(p * 0.045 + 13.0) * 0.8 + meso * 0.2);
                grass = mix3(
                    grass,
                    grass * DVec3::new(0.84, 0.88, 0.8),
                    rough * 0.55 * valley,
                );
                grass = mix3(
                    grass,
                    grass * DVec3::new(0.62, 0.7, 0.58),
                    rough * 0.12 * valley,
                );
                let bracken =
                    smoothstep(0.6, 0.78, vg_noise(p * 0.026 + 70.0) + (meso - 0.5) * 0.25)
                        * valley;
                grass = mix3(grass, hex(0x7d6a3e) * mix(0.8, 1.1, meso), bracken * 0.4);
                let lean = DVec2::new(p.x * 0.96 - p.y * 0.28, p.x * 0.28 + p.y * 0.96);
                let bend =
                    (DVec2::new(vg_noise(p * 0.011 + 3.0), vg_noise(p * 0.011 + 9.0)) - 0.5) * 22.0;
                let q = (lean + bend) / VG_ENCLOSURE;
                let kind = vg_hash(q.floor() + 41.0);
                let parcel_tone = if kind > 0.82 {
                    DVec3::new(0.86, 0.92, 0.84)
                } else if kind > 0.55 {
                    DVec3::new(1.09, 1.06, 0.84)
                } else {
                    DVec3::ONE
                };
                grass *= mix3(DVec3::ONE, parcel_tone, valley);
                let mown = if kind > 0.55 && kind <= 0.82 {
                    1.0
                } else {
                    0.0
                };
                grass *= mix(
                    1.0,
                    mix(0.95, 1.05, step(0.5, fract(fract(q.x) * 7.0))),
                    mown * valley,
                );
            }
            grass
        }

        /// `vg_bake_earth`: the earth's colour without the tile's grain.
        fn bake_earth(&self, p: DVec2, plan: &Plan, edge: &Edge, damp_field: f64) -> DVec3 {
            let packed = smoothstep(0.2, 0.85, plan.tracks.z);
            let along = vg_strip(p.x, p.y, ALONG_X, ALONG_HALF.0, ALONG_HALF.1);
            let across = vg_strip(p.y, p.x, ACROSS_Z, ACROSS_HALF.0, ACROSS_HALF.1);
            let lane = if along.x > across.x {
                DVec2::new(along.y, p.y)
            } else {
                DVec2::new(across.y, p.x)
            };
            let loose = mix3(
                hex(0x64564a),
                hex(0x7e6e5d),
                smoothstep(0.25, 0.8, vg_fbm(p * 0.07 + 21.0)),
            );
            let hard = mix3(hex(0x887c6a), hex(0x9e917c), 0.5);
            let mut soil = mix3(loose, hard, smoothstep(0.0, 1.0, packed) * 0.9);
            let rolled = smoothstep(0.55, 0.95, packed)
                * smoothstep(
                    0.35,
                    0.65,
                    vg_noise(DVec2::new(lane.x * 0.9, lane.y * 0.06) + 13.0),
                );
            soil = mix3(soil, soil * DVec3::new(0.74, 0.71, 0.69), rolled * 0.75);
            // Wheel ruts along the lane, then clods and scattered stones.
            let streak = vg_noise(DVec2::new(lane.x * 2.3, lane.y * 0.07) + 47.0) * 0.65
                + vg_noise(DVec2::new(lane.x * 1.1, lane.y * 0.16) + 5.0) * 0.35;
            soil *= mix(
                1.0,
                mix(0.74, 1.2, smoothstep(0.25, 0.75, streak)),
                0.35 + packed * 0.65,
            );
            soil *= mix(0.88, 1.12, vg_noise(p * 2.1 + 19.0));
            let region = vg_noise(p * 0.035 + 7.0);
            soil *= mix(1.0, mix(0.9, 1.06, region), packed);
            soil = mix3(
                soil,
                soil * DVec3::new(1.1, 0.95, 0.82),
                smoothstep(0.58, 0.85, region) * 0.75,
            );
            soil = mix3(
                soil,
                soil * DVec3::new(0.92, 0.95, 1.0),
                smoothstep(0.42, 0.15, region) * 0.8,
            );
            let lie = smoothstep(-0.9, 0.9, vg_swell(p));
            soil *= mix3(
                DVec3::new(0.82, 0.79, 0.76),
                DVec3::new(1.1, 1.07, 1.02),
                lie,
            );
            let clay = smoothstep(
                0.55,
                0.78,
                vg_noise(DVec2::new(p.x * 0.6 - p.y * 0.8, p.x * 0.8 + p.y * 0.6) * 0.03 + 27.0),
            );
            soil = mix3(
                soil,
                soil * DVec3::new(1.1, 0.92, 0.8),
                clay * 0.5 * (1.0 - packed * 0.5),
            );
            soil = mix3(
                soil,
                soil * DVec3::new(0.88, 0.84, 0.8),
                vg_road_berm(p, plan, packed) * 0.55,
            );
            let loam = vg_noise(p * 0.85 + 41.0);
            let stride =
                vg_noise(DVec2::new(p.x * 0.6 + p.y * 0.8, p.y * 0.6 - p.x * 0.8) * 0.33 + 3.0);
            soil = soil
                * mix(0.88, 1.08, smoothstep(0.25, 0.75, loam))
                * mix(0.86, 1.08, stride)
                * 0.99
                * 0.98;
            soil = mix3(
                soil,
                soil * DVec3::new(0.8, 0.77, 0.74),
                edge.root_damp * 0.7,
            );
            let damp = smoothstep(0.57, 0.59, damp_field);
            let baked = smoothstep(0.55, 0.72, vg_noise(p * 0.09 + 71.0)) * packed * (1.0 - damp);
            soil = mix3(soil, soil * DVec3::new(1.06, 1.05, 1.02), baked * 0.5);
            soil = mix3(soil, hex(0x9d917a) * 0.985, (1.0 - plan.inside) * 0.35);
            soil = mix3(
                soil,
                soil * DVec3::new(0.33, 0.31, 0.29),
                smoothstep(0.02, 0.3, plan.wet_bank),
            );
            let runoff = vg_noise(p * 0.12 + 33.0);
            let gravel_patch = smoothstep(0.5, 0.7, (1.0 - runoff) * 0.75 + vg_swell(p) * 0.3)
                * (1.0 - packed * 0.6)
                * (1.0 - vg_paved(p, plan.inside));
            mix3(
                soil,
                mix3(soil, hex(0x8e8676) * 0.975 * 0.92, 0.5),
                gravel_patch * 0.55,
            )
        }

        /// `vg_damp_field`, as the bake stores it (`vg_damp_encode`'s range).
        fn damp_field(&self, p: DVec2, plan: &Plan) -> f64 {
            let packed = smoothstep(0.2, 0.85, plan.tracks.z);
            let standing = ((1.0 - plan.tracks.w) / 0.6).clamp(0.0, 1.0);
            (vg_noise(p * 0.12 + 33.0) * 0.6 - vg_swell(p) * 0.45
                + (1.0 - packed) * 0.08
                + standing * 0.3)
                .clamp(-0.5, 1.5)
        }

        /// `vg_bake_finish`: the wall's gravel verge, gardens, crop fields, hedgerows
        /// and their shade, and the contact shade at the foot of what stands.
        fn bake_finish(&self, color_in: DVec3, p: DVec2, plan: &Plan, texel: f64) -> DVec3 {
            let mut color = color_in;
            let sun = sun();
            let sun_flat = (DVec2::new(sun.x, sun.z) + DVec2::new(1e-4, 0.0)).normalize();
            let sun_run = (DVec2::new(sun.x, sun.z).length() / sun.y.max(0.2)).min(2.6);
            let gravel_tone = hex(0x8e8676) * 0.975;
            let wall_gap = EXTENT - p.x.abs().max(p.y.abs());
            if (-0.5..1.35).contains(&wall_gap) {
                let verge = 1.0 - smoothstep(0.35, 1.1, wall_gap + (vg_noise(p * 1.7) - 0.5) * 0.5);
                color = mix3(color, gravel_tone, verge * 0.85);
            }
            if plan.garden > 0.08 {
                let flower_bed = smoothstep(0.72, 0.9, plan.garden);
                let veg_plot =
                    smoothstep(0.3, 0.42, plan.garden) * (1.0 - smoothstep(0.6, 0.72, plan.garden));
                let edging = smoothstep(0.08, 0.16, plan.garden)
                    * (1.0 - smoothstep(0.24, 0.32, plan.garden));
                let bed = mix3(hex(0x46653a), hex(0xc0806a), 0.25);
                let veg = mix3(hex(0x6b5440) * 0.975, hex(0x6a9a3a), 0.4);
                color = mix3(color, veg, veg_plot);
                color = mix3(color, bed, flower_bed);
                color = mix3(color, hex(0x7a5a3a) * 0.975, edging * 0.85);
            }
            let toward = p + sun_flat * sun_run * VG_HEDGE_HEIGHT;
            let (mut field_near, mut field_near_sun, mut field_sun) = (0.0, 0.0, 0.0);
            if plan.inside < 1.0 {
                let outside = 1.0 - plan.inside;
                field_near = self.plan_level(vg_plan_uv(p, VG_VALLEY_PLAN, 1.0), 2).y * outside;
                field_near_sun = self
                    .plan_level(vg_plan_uv(toward, VG_VALLEY_PLAN, 1.0), 2)
                    .y
                    * outside;
                field_sun = self
                    .plan_level(vg_plan_uv(toward, VG_VALLEY_PLAN, 1.0), 0)
                    .y
                    * outside;
            }
            if plan.field > 0.0 {
                let crop = vg_crop(p, plan.field_code, 1.0);
                let headland = 1.0 - smoothstep(0.55, 0.9, field_near);
                let turning = headland
                    * smoothstep(0.35, 0.6, field_near)
                    * (1.0 - smoothstep(0.6, 0.75, field_near));
                let mut crop_color = crop * 0.95;
                crop_color = mix3(
                    crop_color,
                    mix3(crop_color, hex(0x8f8350), 0.45) * mix(0.9, 1.05, vg_noise(p * 0.4 + 7.0)),
                    headland * 0.6,
                );
                crop_color = mix3(crop_color, hex(0x6f5e45) * 0.95, turning * 0.55);
                crop_color *= mix(0.88, 1.08, vg_noise(p * 0.06 + plan.field_code * 0.1));
                color = mix3(color, crop_color, plan.field);
            }
            let valley = 1.0 - plan.inside;
            let (mut hedge, mut hedge_sunward, mut shade_cast, mut enclosure_hedge) =
                (0.0, 0.0, 0.0, 0.0);
            if valley > 0.0 {
                enclosure_hedge = vg_enclosure_hedge(p, texel) * valley;
                hedge_sunward = 1.0 - vg_enclosure_hedge(p + sun_flat * 0.8, texel);
                shade_cast =
                    vg_enclosure_hedge(toward, texel * 2.0) * valley * (1.0 - enclosure_hedge);
                hedge = enclosure_hedge * (1.0 - plan.field) * (1.0 - plan.worn);
            }
            if field_near > 0.06 && plan.field < 0.35 {
                hedge = hedge.max(
                    smoothstep(0.06, 0.26, field_near)
                        * (1.0 - smoothstep(0.02, 0.35, plan.field))
                        * smoothstep(0.28, 0.42, vg_noise(p * 0.11 + 5.0))
                        * (1.0 - plan.worn),
                );
            }
            if field_near_sun > 0.06 && field_sun < 0.35 {
                let field_hedge = smoothstep(0.06, 0.26, field_near_sun)
                    * (1.0 - smoothstep(0.02, 0.35, field_sun))
                    * smoothstep(0.28, 0.42, vg_noise(toward * 0.11 + 5.0));
                shade_cast = shade_cast.max(field_hedge * (1.0 - hedge) * (1.0 - plan.field));
            }
            color = mix3(color, color * DVec3::new(0.5, 0.54, 0.64), shade_cast * 0.7);
            if hedge > 0.0 {
                let shrubs = vg_noise(p * 1.4 + 3.0) * 0.6 + 0.2;
                let lit = (hedge_sunward * enclosure_hedge).max(smoothstep(0.5, 0.8, shrubs) * 0.6);
                let leaves = mix3(
                    hex(0x203b1d),
                    hex(0x56783a),
                    smoothstep(0.25, 0.85, shrubs * 0.6 + lit * 0.55),
                );
                color = mix3(
                    color,
                    leaves,
                    smoothstep(0.0, 0.5, hedge) * smoothstep(0.15, 0.35, shrubs + hedge * 0.3),
                );
            }
            color * mix(0.52, 1.0, plan.open)
        }

        /// The bake's grass page at `p` (`village_ground_bake`): its colour (clamped
        /// as its sqrt-encoded RGBA8 holds it).
        fn grass_bake(&self, p: DVec2, plan: &Plan, edge: &Edge, texel: f64) -> DVec3 {
            let wear = smoothstep(0.0, 0.9, plan.worn.max(plan.trampled * 0.85));
            let stand_field = vg_long_grass(p) + (vg_noise(p * 0.31 + 23.0) - 0.5) * 0.5;
            let long_grass = smoothstep(0.08, 0.4, stand_field)
                * (1.0 - smoothstep(0.05, 0.45, wear))
                * (1.0 - plan.field);
            let grass = self.bake_finish(
                self.bake_grass(p, plan, edge, long_grass, wear),
                p,
                plan,
                texel,
            );
            // Wildflower drifts tint the meadows.
            let flowers = vg_noise(p * 0.08 + 61.0) * 0.65 + vg_noise(p * 0.17 + 3.0) * 0.35;
            let meadow = smoothstep(0.45, 0.72, flowers)
                * (1.0 - smoothstep(0.1, 0.4, wear))
                * (1.0 - plan.field);
            let grass = mix3(grass, hex(0xe0d8a8), meadow * 0.08);
            grass.clamp(DVec3::ZERO, DVec3::ONE)
        }

        /// The bake's earth page at `p`: colour and damp field.
        fn earth_bake(&self, p: DVec2, plan: &Plan, edge: &Edge, texel: f64) -> (DVec3, f64) {
            let damp_field = self.damp_field(p, plan);
            let earth =
                self.bake_finish(self.bake_earth(p, plan, edge, damp_field), p, plan, texel);
            (earth.clamp(DVec3::ZERO, DVec3::ONE), damp_field)
        }

        /// The tiles' grain at `p` (`village_ground`'s texture section), the seat's
        /// single blades aside: the images' texels are centimetres.
        fn tiles(&self, p: DVec2, footprint: f64) -> Tiles {
            let mid = 1.0 - smoothstep(0.07, 0.16, footprint);
            let t = turned(p);
            let sample = |texture: &Texture, at: DVec2, span: f64, wrap: Wrap| {
                texture
                    .sample(at / span, footprint / span, GRAIN_BIAS, wrap)
                    .truncate()
            };
            let near = sample(&self.grass, p, VG_BLADE_TILE, Wrap::Mirror);
            let far = sample(&self.grass, t, VG_TUSSOCK_TILE, Wrap::Mirror);
            let dirt_luma = luma(sample(&self.dirt, p, 3.1, Wrap::Repeat));
            let dirt_broad = luma(sample(&self.dirt, t, 13.0, Wrap::Repeat)) / 0.333;
            Tiles {
                detail: mix(
                    1.0,
                    luma(near) / 0.3 * mix(1.0, luma(far) / 0.3, 0.45),
                    mix(0.55, 1.0, mid),
                ),
                tussock: luma(far) / VG_GRASS_TILE_LUMA,
                near,
                far,
                dirt_broad,
                dirt_detail: dirt_luma / 0.36 * mix(1.0, dirt_broad, 0.5),
            }
        }

        /// The cover drive with its fray (`village_ground`), whose `fwidth` cuts the
        /// turf's edge.
        fn cover_drive(&self, p: DVec2, footprint: f64) -> f64 {
            let plan = self.plan_at(p);
            let edge = self.edge(p, &plan);
            let cover_static = edge.cover.clamp(-VG_COVER_RANGE, VG_COVER_RANGE);
            let fine = 1.0 - smoothstep(0.02, 0.06, footprint);
            let coarse = 1.0 - smoothstep(0.1, 0.24, footprint);
            if coarse <= 0.0 {
                return cover_static;
            }
            let tiles = self.tiles(p, footprint);
            let lift = (tiles.tussock - 1.0).clamp(-0.5, 0.6) * 0.8 * coarse;
            cover_static + (lift + (tiles.detail - 1.0).clamp(-0.5, 0.5) * 0.2 * fine) * 0.5
        }

        fn tracks(&self, p: DVec2, footprint: f64) -> DVec4 {
            let lod = (footprint / PLAN_TEXEL).max(1e-9).log2();
            self.plan
                .trilinear(vg_plan_uv(p, VG_ARENA_PLAN, 2.0), lod, Wrap::Clamp)
        }

        /// One image of the ground over `size` metres from (`min_x`, `min_z`).
        fn image(&self, min_x: f64, min_z: f64, size: f64) -> GroundImage {
            let pixels = IMAGE_PIXELS;
            let texel = size / pixels as f64;
            let at = |col, row| texel_centre(min_x, min_z, texel, col, row);
            let covers = grid(pixels, |col, row| self.cover_drive(at(col, row), texel));
            let treads = grid(pixels, |col, row| self.tracks(at(col, row), texel).x);
            let colors = grid(pixels, |col, row| {
                self.shade(
                    at(col, row),
                    texel,
                    covers[row * pixels + col],
                    fwidth(&covers, pixels, col, row),
                    fwidth(&treads, pixels, col, row),
                )
            });
            image(min_x, min_z, size, pixels, &colors)
        }

        /// `village_ground`'s base colour at `p`, for a pixel `footprint` metres across
        /// (its relief, gusts, puddle mirror and cloud shadows left out), with the lit
        /// shader's ground variation, which its roughness gates.
        fn shade(
            &self,
            p: DVec2,
            footprint: f64,
            cover_drive: f64,
            cover_fwidth: f64,
            tread_fwidth: f64,
        ) -> DVec3 {
            let aa = footprint * 0.75;
            let mid = 1.0 - smoothstep(0.07, 0.16, footprint);
            let inside = 1.0 - smoothstep(EXTENT + 2.0, EXTENT + 3.0, p.x.abs().max(p.y.abs()));
            let plan = self.plan_at(p);
            let edge = self.edge(p, &plan);
            let fields_a = self.fields_alpha(p, &plan);
            let square_edge = if inside > 0.0 && p.x.abs() < 22.0 && p.y.abs() < 27.5 {
                vg_square_edge(p)
            } else {
                DVec4::new(-1.0, 0.0, 0.0, 0.0)
            };
            let on_square = square_edge.x > -0.5;
            let tiles = self.tiles(p, footprint);

            // Treads (`village_tracks.rs`).
            let tracks = self.tracks(p, footprint);
            let tread_aa = (tread_fwidth * VG_TREAD_REACH).max(aa);
            let mut tread_distance = (1.0 - tracks.x) * VG_TREAD_REACH;
            let mut tread_break = 1.0;
            let mut tread_bite = 1.0;
            if tracks.x > 0.3 {
                let ground = ground_noise(p * 0.3 + 19.0);
                tread_distance -= (ground.y - 0.5) * 0.1;
                tread_break = smoothstep(0.32, 0.6, ground.x * 0.8 + 0.1 + tracks.y * 0.35);
                tread_bite = mix(0.35, 1.0, smoothstep(0.25, 0.7, ground.y));
            }
            let fresh = tracks.y * inside;
            let packed = smoothstep(0.2, 0.85, tracks.z * inside);
            let mut standing = ((1.0 - tracks.w) / 0.6).clamp(0.0, 1.0) * inside;
            // The broad tile gives the plan's coarse shores an outline of their own: broken on
            // the dirt, smooth between the square's stones.
            let shore = if on_square { 0.08 } else { 0.5 };
            standing = (standing
                + (tiles.tussock - 1.0).clamp(-0.6, 0.6) * shore * smoothstep(0.02, 0.3, standing))
            .clamp(0.0, 1.0);
            let tread_bed =
                (1.0 - smoothstep(
                    VG_TREAD_HALF - tread_aa,
                    VG_TREAD_HALF + tread_aa,
                    tread_distance,
                )) * tread_break;
            let tread_berm = smoothstep(VG_TREAD_HALF - 0.02, VG_TREAD_HALF + 0.08, tread_distance)
                * (1.0 - smoothstep(VG_TREAD_HALF + 0.1, VG_TREAD_HALF + 0.34, tread_distance))
                * tread_break;
            let rut = tread_bed * smoothstep(0.05, 0.6, fresh) * tread_bite;
            let berm = tread_berm * smoothstep(0.35, 0.9, fresh);
            let puddle = smoothstep(0.4, 0.68, standing);
            let mud_rim = smoothstep(0.01, 0.24, standing);
            let wet = (standing * 0.85).max(rut * fresh * 0.35);

            // Where the grass wears through.
            let cover_aa = (cover_fwidth * 0.8).max(0.012);
            let cover_soft = (cover_aa * 1.5).max(0.06);
            let far_cover = smoothstep(-cover_soft, cover_soft, cover_drive);
            let dirt = (1.0 - far_cover).max(rut).max(mud_rim);

            let mut grass = DVec3::ZERO;
            if dirt < 1.0 {
                grass = self.grass_bake(p, &plan, &edge, bake_texel(p))
                    * tiles.blades(edge.cover.clamp(-VG_COVER_RANGE, VG_COVER_RANGE), footprint);
                // The valley's patches and creek bank tint the grass, the crops only a
                // little; the earth keeps its own colour.
                let field = if on_square {
                    0.0
                } else {
                    (1.0 - fields_a * 2.0).max(0.0)
                };
                let tint = self.vertex_tint(p);
                grass *= mix3(tint, DVec3::splat(mix(0.9, 1.0, tint.y)), field);
            }

            let mut soil = DVec3::ZERO;
            let mut damp = 0.0;
            if dirt > 0.0 || on_square {
                let (earth, damp_field) = self.earth_bake(p, &plan, &edge, bake_texel(p));
                soil = earth;
                let damp_aa = (footprint * 0.2).max(0.004);
                damp = smoothstep(0.58 - damp_aa, 0.58 + damp_aa, damp_field) * dirt;
                soil = soil
                    * (1.0 + (tiles.dirt_detail / 0.8 - 1.0) * mix(1.15, 0.9, packed))
                        .clamp(0.6, 1.4)
                    * (1.0 + (tiles.dirt_broad - 1.0) * 0.45).clamp(0.62, 1.4);
                // Roblox's sun bleaches the open earth to straw.
                soil *= DVec3::new(0.84, 0.83, 0.95);
                let damp_rim =
                    (1.0 - smoothstep(0.0, 0.025, (damp_field - 0.58).abs())) * dirt * (1.0 - damp);
                soil = mix3(soil, soil * DVec3::new(0.8, 0.79, 0.8), damp);
                soil = mix3(soil, soil * DVec3::new(0.68, 0.65, 0.62), mud_rim * 0.95);
                soil = mix3(soil, soil * DVec3::new(0.9, 0.88, 0.86), damp_rim * 0.5);
                soil = mix3(soil, soil * DVec3::new(1.14, 1.11, 1.05), berm * 0.75);
                soil = mix3(
                    soil,
                    soil * DVec3::new(1.04, 1.035, 1.02),
                    tread_bed * (1.0 - smoothstep(0.2, 0.6, fresh)) * 0.5,
                );
                soil = mix3(
                    soil,
                    soil * DVec3::new(0.6, 0.57, 0.6),
                    rut * smoothstep(0.25, 0.85, fresh) * 0.85,
                );
                soil = mix3(soil, soil * DVec3::new(0.66, 0.64, 0.62), wet);
            }

            let mut color = mix3(grass, soil, dirt);
            color *= 1.0 - dirt * (1.0 - dirt) * 0.7;

            let mut paving = Paving::default();
            if on_square {
                paving = self.paving(
                    color,
                    p,
                    square_edge,
                    footprint,
                    aa,
                    mid,
                    fields_a,
                    packed,
                    wet,
                    soil,
                    tiles.dirt_detail,
                );
                color = paving.color;
            }

            if puddle > 0.0 {
                let depth = smoothstep(0.45, 1.0, standing);
                let water = mix3(
                    color * DVec3::new(0.72, 0.72, 0.72),
                    Self::PUDDLE_SKY,
                    // The square's clear water shines from shore to shore.
                    0.15 + depth * 0.5 + 0.15 * paving.paved,
                );
                color = mix3(color, water, puddle);
            }
            let mut roughness = mix(
                mix(
                    mix(mix(0.95, mix(0.92, 0.82, packed), dirt), 0.68, wet * 0.6),
                    0.55,
                    damp * 0.8,
                ),
                0.62,
                puddle,
            );
            roughness = mix(
                roughness,
                mix(0.8, 0.6, smoothstep(0.15, 0.75, packed) * paving.crown),
                paving.paved * paving.stone * (1.0 - puddle),
            );
            MACRO.apply(color, p, roughness)
        }

        /// The village square's setts and kerb (`village_ground`'s square section),
        /// and the kerb's shade on the road beside it.
        #[allow(clippy::too_many_arguments)]
        fn paving(
            &self,
            color_in: DVec3,
            p: DVec2,
            square_edge: DVec4,
            footprint: f64,
            aa: f64,
            mid: f64,
            fields_a: f64,
            packed: f64,
            wet: f64,
            soil: DVec3,
            dirt_detail: f64,
        ) -> Paving {
            let mut out = Paving::default();
            let mut color = color_in;
            let inward = square_edge.x;
            let mut paved = 0.0;
            if inward > -aa.max(0.06) {
                paved = 1.0 - smoothstep(-aa, aa, -inward);
                let joint_view = 1.0 - smoothstep(0.025, 0.075, footprint);
                // The images' 6 cm texels are about two of the camera's pixels: at their
                // full footprint the setts had half faded to a plain grey.
                let footprint = footprint * 0.5;
                let sett_view = 1.0 - smoothstep(0.03, 0.09, footprint);
                let joint_aa = (aa * 0.8).max(0.004);
                let kerb = if inward < VG_KERB_WIDTH { 1.0 } else { 0.0 };
                let arm = p.x.abs() > VG_SQUARE_MAIN.x;
                let straight = if arm { DVec2::new(p.y, p.x) } else { p };
                let bowed =
                    straight + (ground_noise(straight * 0.09 + 5.0) - 0.5) * DVec2::new(0.8, 1.2);
                let row_index = (bowed.y / VG_SETT.y).floor();
                let shift = ground_hash(DVec2::new(row_index, 7.0)).x * VG_SETT.x;
                let column = ((bowed.x + shift) / VG_SETT.x).floor();
                let mut pick =
                    ground_hash(DVec2::new(column, row_index) + if arm { 508.0 } else { 5.0 });
                let mut local = bowed
                    - DVec2::new(
                        (column + 0.5) * VG_SETT.x - shift,
                        (row_index + 0.5) * VG_SETT.y,
                    );
                let mut reach = VG_SETT.x * 0.5;
                if pick.y > 0.58 {
                    let cut = (pick.x - 0.5) * 0.08;
                    let right = local.x > cut;
                    local.x -= if right {
                        cut * 0.5 + reach * 0.5
                    } else {
                        cut * 0.5 - reach * 0.5
                    };
                    reach = reach * 0.5 + if right { -cut * 0.5 } else { cut * 0.5 };
                    pick = fract2(pick * DVec2::new(7.31, 3.17) + if right { 0.71 } else { 0.37 });
                }
                let jitter = fract2(DVec2::new(pick.y, pick.x) * DVec2::new(5.3, 9.1) + 0.27);
                local -= (jitter - 0.5) * 0.01;
                let mut half = DVec2::new(reach, VG_SETT.y * 0.5)
                    - DVec2::new(0.01, 0.009)
                    - jitter * DVec2::new(0.014, 0.012);
                let mut radius = mix(0.028, 0.055, pick.y);
                if kerb > 0.0 {
                    let run = square_edge.y
                        + DVec2::new(square_edge.z, square_edge.w).dot(DVec2::new(13.7, 29.3));
                    pick = ground_hash(DVec2::new((run / VG_KERB_STONE).floor() + 5.0, 216.0));
                    local = (DVec2::new(fract(run / VG_KERB_STONE), inward / VG_KERB_WIDTH) - 0.5)
                        * DVec2::new(VG_KERB_STONE, VG_KERB_WIDTH);
                    half = DVec2::new(VG_KERB_STONE, VG_KERB_WIDTH) * 0.5 - 0.012;
                    radius = 0.035;
                }
                let gap = -vg_box(local, half, radius);
                let stone = smoothstep(-joint_aa, joint_aa, gap);
                let crown = smoothstep(0.0, 0.09, gap);
                // One stone in nine has sunk under the traffic.
                let sunk = if fract(pick.x * 29.3 + pick.y * 3.1) < 0.11 {
                    1.0 - kerb
                } else {
                    0.0
                };
                let lean = local / half.max(DVec2::splat(0.05)) * (1.0 - crown) * 0.95
                    + (pick - 0.5) * 0.22;
                let height =
                    stone * mix(0.45, 1.0, pick.x) * mix(0.75, 1.0, crown) * (1.0 - 0.45 * sunk);
                let level = mix(0.5, height, joint_view);
                let silted = smoothstep(
                    level - 0.1,
                    level + 0.1,
                    fields_a * VG_SILT_RANGE * 1.3 - 0.18 - kerb * 0.55,
                );
                let lane = smoothstep(0.15, 0.75, packed);
                // Lit toward the sun, dim away from it and down into the joint.
                let lean = if arm {
                    DVec2::new(lean.y, lean.x)
                } else {
                    lean
                };
                let facing = lean.dot(DVec2::new(sun().x, sun().z)) * (1.0 - kerb);
                let shoulder = (1.0 + facing.clamp(-0.4, 0.4) * 0.6)
                    * mix(0.7, 1.0, smoothstep(0.0, 0.045, gap))
                    * (1.0 - 0.26 * sunk);
                let kind = fract(pick.x * 13.1);
                let mut granite = mix3(hex(0x7e7870), hex(0xa1988a), pick.y);
                if kind > 0.76 {
                    granite = mix3(hex(0x94846b), hex(0xa9977a), pick.y);
                }
                if kind > 0.94 {
                    granite = hex(0x846e5b);
                }
                if fract(pick.x * 5.7) < 0.12 {
                    granite = mix3(hex(0x606162), hex(0x707070), pick.y);
                }
                // Kin from one quarry: their paints keep only part of their difference.
                granite = mix3(hex(0x89816f), granite, 0.62);
                granite = mix3(granite, mix3(hex(0x9f9686), hex(0xb5ac99), pick.x), kerb);
                granite = mix3(
                    mix3(hex(0x807b73), hex(0x9a9486), kerb * 0.8),
                    granite,
                    mix(0.15, 1.0, joint_view),
                );
                granite *= mix(1.0, mix(0.9, 1.08, dirt_detail * 0.5), mid);
                granite *= mix(1.0, mix(0.88, 1.08 + lane * 0.06, crown), sett_view);
                granite *= mix(
                    1.0,
                    mix(0.86, 1.08, fract(pick.y * 7.9 + pick.x * 2.3)) * shoulder,
                    joint_view,
                );
                granite = mix3(granite, granite * DVec3::new(0.84, 0.82, 0.8), lane * 0.45);
                // The bake's drifts of loam and dust stain the stones too.
                granite *= (luma(soil) / 0.16).clamp(0.6, 1.3);
                let dust = (0.1 + (1.0 - lane) * 0.2 + (1.0 - crown) * 0.35).clamp(0.0, 0.75)
                    * (1.0 - lane * 0.5);
                let soil_grey = DVec3::splat(luma(soil));
                granite = mix3(granite, mix3(soil_grey, soil, 0.6) * 1.15, dust * 0.42);
                let joint = mix3(
                    granite * 0.78,
                    mix3(hex(0x2c2219), hex(0x2c301b), (1.0 - lane) * 0.3),
                    joint_view,
                );
                let mut paving = mix3(joint, granite, mix(0.8, stone, joint_view));
                paving = mix3(paving, soil * mix(0.82, 1.0, silted), silted);
                paving = mix3(
                    paving,
                    paving * DVec3::new(0.55, 0.53, 0.51),
                    smoothstep(0.0, 0.45, wet) * 0.8,
                );
                color = mix3(color, paving, paved);
                out.crown = crown;
                out.stone = stone * (1.0 - silted);
            }
            if inward < 0.0 && inward > -0.6 {
                let sun = sun();
                let sun_flat = (DVec2::new(sun.x, sun.z) + DVec2::new(1e-4, 0.0)).normalize();
                let sun_run = (DVec2::new(sun.x, sun.z).length() / sun.y.max(0.2)).min(2.6);
                let foot = 1.0 - smoothstep(0.0, 0.12, -inward);
                let shaded = if vg_square(p + sun_flat * sun_run * VG_KERB_RISE) > 0.0 {
                    1.0
                } else {
                    0.0
                };
                color = mix3(
                    color,
                    color * DVec3::new(0.56, 0.56, 0.62),
                    (foot * 0.5).max(shaded) * 0.55 * (1.0 - paved),
                );
            }
            out.color = color;
            out.paved = paved;
            out
        }
    }

    /// The square's paving at a texel: the colour over it, and how much of it is
    /// paved, how near a sett's crown and how much bare stone (for the roughness).
    #[derive(Default)]
    struct Paving {
        color: DVec3,
        paved: f64,
        crown: f64,
        stone: f64,
    }

    /// `meadow_sway.wgsl`'s `VG_TUFT_LUMA` and `VG_TUFT_ROOT_SHADE`.
    const VG_TUFT_LUMA: f64 = 0.27;
    const VG_TUFT_ROOT_SHADE: f64 = 0.72;

    /// A meadow tuft's colour (`vg_tuft_surface`): most of it from the `meadow` it
    /// stands in (the ground's grass round its `origin`, linear), keeping its own
    /// shade (its instance `tint`), the root-to-tip ramp of its blades (`vertex`) and
    /// the seeded or fresher clumps; `own` is the plain standard colour.
    pub(crate) fn tuft_color(
        own: DVec3,
        vertex: DVec3,
        tint: DVec3,
        meadow: DVec3,
        origin: DVec2,
    ) -> DVec3 {
        let shade = luma(tint) / VG_TUFT_LUMA;
        let turf = meadow * vertex * shade;
        let mut tuft = mix3(own, turf, 0.65);
        let pick = vg_hash(origin * 0.731 + 11.0);
        let tip = smoothstep(0.7, 1.1, vertex.y);
        let seeded = smoothstep(0.62, 0.81, pick) * tip;
        tuft = mix3(tuft, hex(0x9c9160) * shade * vertex, seeded * 0.55);
        tuft = mix3(
            tuft,
            tuft * DVec3::new(0.86, 0.98, 1.02),
            smoothstep(0.25, 0.08, pick) * 0.6,
        );
        tuft * mix(VG_TUFT_ROOT_SHADE, 1.0, smoothstep(0.68, 1.13, vertex.y))
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        /// The valley's vertex colours, read back from the scenery, warm toward the
        /// creek's muddy bank; the images tint only the grass with them, so bare
        /// earth on the bank keeps the bake's own colour, as the original's does.
        #[test]
        fn the_valley_tints_its_grass_and_not_its_earth() {
            let scenery =
                sloppy_core::models::build_scenery(sloppy_core::sim::maps::MapTheme::Village);
            let village = Village::load(scenery.root());
            assert_eq!(village.valley_tint.side, 113);
            // On the creek's line at its third control point, and well clear of it.
            let bank = village.vertex_tint(DVec2::new(15.0, -82.0));
            let meadow = village.vertex_tint(DVec2::new(15.0, -110.0));
            assert!(bank.z / bank.x < 0.75, "bank tint {bank}");
            assert!(meadow.z / meadow.x > 0.9, "meadow tint {meadow}");
            assert_eq!(village.vertex_tint(DVec2::ZERO), DVec3::ONE);
            let mut untinted = Village::load(scenery.root());
            untinted.valley_tint.colors.fill(DVec3::ONE);
            // Bare earth on the bank, then grass up the slope.
            let earth = DVec2::new(15.0, -75.0);
            let grass = DVec2::new(15.0, -71.0);
            let shade = |v: &Village, p: DVec2| v.shade(p, 0.33, v.cover_drive(p, 0.33), 0.0, 0.0);
            assert!((shade(&village, earth) - shade(&untinted, earth)).length() < 0.02);
            let tint = village.vertex_tint(grass);
            let tinted = shade(&village, grass);
            assert!((tinted - shade(&untinted, grass) * tint).length() < 0.02);
        }

        /// A tuft takes most of its colour from the meadow under it.
        #[test]
        fn tufts_take_the_meadow_colour() {
            let own = DVec3::new(0.3, 0.05, 0.05);
            let meadow = DVec3::new(0.08, 0.16, 0.04);
            let tint = DVec3::splat(VG_TUFT_LUMA);
            // Below the blades' tips, which some clumps dry to straw.
            let blade = DVec3::splat(0.6);
            let tuft = tuft_color(own, blade, tint, meadow, DVec2::new(3.0, 4.0));
            assert!(tuft.y / tuft.x > own.y / own.x * 3.0, "{tuft}");
        }
    }
}

// ------------------------------------------------------------------ Dusty Dig

/// Dusty Dig: the core's soil bake with its floor relief (`quarry_relief::
/// bake_quarry_ground`, 2048² over the 210 m terrain) under `quarry_soil.wgsl`'s
/// world-space grit and dried-mud cracks. Four images tile the arena at 6 cm texels, so
/// its tracks, pits and pebbles read and its grit needs no second pass over the ground
/// (a tiled Texture took 0.7 ms of a 3.9 ms frame); a fifth lies under the rest of the
/// terrain at about the bake's own texel. The ramp's and spoil's vertex tints are the meshes'.
mod quarry {
    use super::*;
    use sloppy_core::models::{QUARRY_SOIL_SIZE, bake_quarry_ground, sand_accum};

    /// Side of the square terrain and its soil bake (`quarry_soil::QUARRY_TERRAIN_EXTENT`).
    const EXTENT: f64 = 210.0;
    /// Half the square the gameplay camera sees up close.
    const ARENA_HALF: f64 = 64.0;
    /// What the open sand and the crushed stone of the roads keep of their colour under
    /// Roblox's light (linear). The bake is cool, since the original's shader gives most of
    /// the blue sky fill back on this ground (`quarry_common.wgsl`'s `quarry_shade`), which
    /// no material here can.
    const WARM_SAND: DVec3 = DVec3::new(0.91, 0.85, 0.57);
    const WARM_STONE: DVec3 = DVec3::new(0.89, 0.785, 0.48);
    /// Metres over which the stony ground's own stones average out.
    const STONY_BLUR: f64 = 1.6;
    /// `SOIL_PLATE_CELL`.
    const SOIL_PLATE_CELL: f64 = 0.55;
    /// The lit shader's ground variation over the quarry (`theme_atmosphere`).
    pub(super) const MACRO: GroundMacro = GroundMacro {
        tone: 0.14,
        dry_bleach: 0.1,
    };

    pub(super) fn grounds() -> Vec<GroundImage> {
        let size = QUARRY_SOIL_SIZE;
        // sRGB colour, alpha the ground kind; the material flips it like any file.
        let bake = bake_quarry_ground(sand_accum(), 0, size);
        let soil = Texture::from_rgba8(size, size, &bake, true, true);
        let grit = Texture::file("textures/ground/packed-dirt.webp", true, true);
        let mut squares = tiles(-ARENA_HALF, 2.0 * ARENA_HALF, ARENA_TILES);
        squares.push((-EXTENT / 2.0, -EXTENT / 2.0, EXTENT));
        squares
            .into_iter()
            .map(|(min_x, min_z, size)| {
                shaded(min_x, min_z, size, |p, texel| shade(&soil, &grit, p, texel))
            })
            .collect()
    }

    /// `quarry_cracks`: (crack, rim) of the plates on a `cell` metre lattice.
    fn quarry_cracks(p: DVec2, cell: f64, width_scale: f64, footprint: f64) -> DVec2 {
        let g0 = p / cell;
        let g = g0 + DVec2::new((g0.y * 2.3 + 1.7).sin(), (g0.x * 1.9 + 0.4).sin()) * 0.22;
        let id = g.floor();
        let (mut f1, mut f2) = (8.0f64, 8.0f64);
        for j in -1..=1 {
            for i in -1..=1 {
                let o = DVec2::new(i as f64, j as f64);
                let h = ground_hash(id + o + 71.0);
                let d = (id + o + 0.05 + h * 0.9 - g).length();
                if d < f1 {
                    f2 = f1;
                    f1 = d;
                } else if d < f2 {
                    f2 = d;
                }
            }
        }
        let edge = (f2 - f1) * cell;
        let width = (0.012 + 0.01 * ground_hash(id + 29.0).x) * width_scale;
        let soft = footprint.max(0.004);
        let visible = width / width.max(footprint);
        let crack = (1.0 - smoothstep(width - soft, width + soft, edge)) * visible;
        let rim = smoothstep(width * 2.0 + 0.06, width, edge) * (1.0 - crack);
        DVec2::new(crack, rim)
    }

    /// `quarry_soil.wgsl`'s `effect_surface` colour at `p`.
    fn shade(soil: &Texture, grit: &Texture, p: DVec2, footprint: f64) -> DVec3 {
        let uv = DVec2::new(p.x / EXTENT + 0.5, 0.5 - p.y / EXTENT);
        let baked = soil.sample(uv, footprint / EXTENT, 0.0, Wrap::Clamp);
        let stony = ((baked.w - 0.5) * 2.0).clamp(0.0, 1.0);
        let dried = ((0.5 - baked.w) * 2.0).clamp(0.0, 1.0);
        // The bake's single-texel stones and dents crowd the stony ground, where they read
        // as mould from the play view: that ground keeps under half of them.
        let broad = soil.sample(uv, STONY_BLUR / EXTENT, 0.0, Wrap::Clamp);
        let kept = mix(0.9, 0.4, smoothstep(0.05, 0.5, stony));
        let earth = mix3(broad.truncate(), baked.truncate(), kept);
        let near = luma(
            grit.sample(p / 3.3, footprint / 3.3, GRAIN_BIAS, Wrap::Mirror)
                .truncate(),
        );
        let t = turned(p) / 11.7;
        let far = grit
            .sample(t, footprint / 11.7, GRAIN_BIAS, Wrap::Mirror)
            .truncate();
        let detail = near * (luma(far) + 0.327) / (0.327 * 0.327 * 2.0);
        // Where stone gathers, the broad tile's own pebbles stand out of the sand.
        // Only as pale specks, and faint: at 6 cm a texel they have no shape, and dark ones
        // read as stains.
        let pebbles = ((luma(far) - 0.36) * 4.0).clamp(0.0, 0.22) * smoothstep(0.6, 0.95, stony);
        let mut cracks = DVec2::ZERO;
        if dried > 0.02 {
            let cell = SOIL_PLATE_CELL * mix(1.6, 1.0, smoothstep(0.1, 0.6, dried));
            cracks = quarry_cracks(
                p,
                cell,
                mix(0.35, 1.0, smoothstep(0.15, 0.7, dried)),
                footprint,
            ) * smoothstep(0.02, 0.55, dried);
        }
        // Fitted on screen: open sand to rgb 199, 134, 77 and the roads to 197, 157, 109.
        let open = broad.truncate();
        let sandy = smoothstep(0.3, 0.55, (open.x - open.z) / open.x.max(1e-4));
        let earth = earth * mix3(WARM_STONE, WARM_SAND, sandy);
        let mut color = earth * mix(1.0, detail, 0.45) * (1.0 + pebbles);
        color *= 1.0 + cracks.y * 0.12;
        color = mix3(color, color * DVec3::new(0.55, 0.5, 0.46), cracks.x * 0.65);
        // The soil material's roughness is 1 and the effect leaves it.
        MACRO.apply(color, p, 1.0)
    }
}

// ------------------------------------------------------------------ Harbor Havoc

/// Harbor Havoc: the apron's concrete slabs and asphalt lanes (`harbor_apron.wgsl`,
/// `apron_ground`) times their wear (`harbor_apron_wear.wgsl`, evaluated at each
/// texel rather than through its 1024² bake, which has the same texel). One image
/// over the wear bake's 128 m square. The lane and bay paint are meshes of their own
/// (`ApronMode::Marking`) and stay out of it.
mod harbor {
    use super::*;

    const APRON_SLAB: f64 = 6.0;
    const APRON_EXPANSION: f64 = 18.0;
    const APRON_JOINT: f64 = 0.014;
    const APRON_SEALANT: f64 = 0.022;
    const APRON_GRAIN_BLUR: f64 = 5.0;
    const APRON_STAIN_CELL: f64 = 7.0;
    const APRON_COVER_CELL: f64 = 13.0;
    const APRON_OLD_STAIN_CELL: f64 = 17.0;
    const APRON_SCUFF_CELL: f64 = 15.0;
    const APRON_GHOST_CELL: f64 = 11.0;
    const APRON_TRACK_CELL: f64 = 9.0;
    const APRON_FOOTPRINT_CELL: f64 = 16.0;
    const APRON_FOOTPRINT_HALF_WIDTH: f64 = 1.22;
    const APRON_FOOTPRINT_HALF_LENGTHS: DVec2 = DVec2::new(3.03, 6.1);
    const APRON_TAR: DVec3 = DVec3::new(0.028, 0.027, 0.028);
    const APRON_SECTION: f64 = 23.0;
    const APRON_CASTING_REACH: f64 = 1.25;
    const APRON_ARENA: f64 = 60.0;
    const APRON_POLISH_REACH: f64 = 9.0;
    const APRON_WHEEL_OFFSET: f64 = 0.9;
    const APRON_GUTTER: f64 = 0.26;
    const APRON_GRATE_PITCH: f64 = 13.0;
    /// Traffic lanes as (centre, half width): along z (centre x), then along x.
    const APRON_LANES_Z: [DVec2; 3] = [
        DVec2::new(-52.0, 5.0),
        DVec2::new(0.0, 7.5),
        DVec2::new(52.0, 5.0),
    ];
    const APRON_LANES_X: [DVec2; 3] = [
        DVec2::new(-45.0, 5.0),
        DVec2::new(0.0, 5.0),
        DVec2::new(45.0, 5.0),
    ];
    const APRON_LANE_REACH: f64 = 59.0;
    const APRON_CONTAINER_QUADRANT: [DVec4; 3] = [
        DVec4::new(30.0, 12.0, 3.0, 7.0),
        DVec4::new(30.0, 32.0, 3.0, 7.0),
        DVec4::new(13.0, 8.0, 6.0, 2.5),
    ];
    const APRON_SIDE_BARRIER: DVec4 = DVec4::new(43.0, 0.0, 0.6, 5.0);
    const APRON_END_BARRIERS: [DVec4; 2] = [
        DVec4::new(10.0, 55.0, 4.0, 0.55),
        DVec4::new(34.0, 55.0, 4.0, 0.55),
    ];
    const APRON_WEAR_EXTENT: f64 = 128.0;
    const APRON_WEAR_RANGE: f64 = 2.0;
    const WEAR_ALBEDO: f64 = 0.33;
    /// `WEAR_CRACK`, `WEAR_PATCH_CELL`, `WEAR_DRIP_CELL` and `WEAR_TYRE_CELL`.
    const WEAR_CRACK: f64 = 0.07;
    const WEAR_PATCH_CELL: f64 = 8.5;
    const WEAR_DRIP_CELL: f64 = 2.7;
    const WEAR_TYRE_CELL: f64 = 0.66;
    /// `APRON_GRIT`.
    const APRON_GRIT: f64 = 0.65;
    /// `WEAR_CONCRETE_ROUGHNESS`, the bare concrete's.
    const WEAR_CONCRETE_ROUGHNESS: f64 = 0.92;
    /// The lit shader's ground variation over the harbor (`theme_atmosphere`).
    pub(super) const MACRO: GroundMacro = GroundMacro {
        tone: 0.1,
        dry_bleach: 0.0,
    };
    /// The apron's and the lanes' colours (`harbor_scenery::APRON_COLOR`, `ASPHALT_COLOR`).
    const APRON_COLOR: u32 = 0xa5a7a1;
    const ASPHALT_COLOR: u32 = 0x4b5052;

    pub(super) fn grounds() -> Vec<GroundImage> {
        // The dock concrete tile, repeated (`harbor_surfaces::dock_tile`).
        let dock = Texture::file("textures/harbor/dock.webp", true, true);
        let half = APRON_WEAR_EXTENT / 2.0;
        tiles(-half, APRON_WEAR_EXTENT, ARENA_TILES)
            .into_iter()
            .map(|(min_x, min_z, size)| {
                shaded(min_x, min_z, size, |p, texel| shade(&dock, p, texel))
            })
            .collect()
    }

    /// `apron_hash`: four values from one arithmetic hash.
    fn apron_hash(cell: DVec2) -> DVec4 {
        let v =
            DVec4::new(cell.x, cell.y, cell.x, cell.y) * DVec4::new(0.1031, 0.1030, 0.0973, 0.1099);
        let mut p = v - v.floor();
        p += DVec4::splat(p.dot(DVec4::new(p.w, p.z, p.x, p.y) + 33.33));
        let r = (DVec4::new(p.x, p.x, p.y, p.z) + DVec4::new(p.y, p.z, p.z, p.w))
            * DVec4::new(p.z, p.y, p.w, p.x);
        r - r.floor()
    }

    /// `apron_cell_hash`: four bytes of one integer hash of a whole cell.
    fn apron_cell_hash(cell: DVec2) -> DVec4 {
        let (x, y) = (cell.x as i32 as u32, cell.y as i32 as u32);
        let mut h = x.wrapping_mul(1_597_334_677) ^ y.wrapping_mul(3_812_015_801);
        h = (h ^ (h >> 16)).wrapping_mul(2_246_822_519);
        h = (h ^ (h >> 13)).wrapping_mul(3_266_489_917);
        h ^= h >> 16;
        let byte = |shift: u32| ((h >> shift) & 255) as f64 / 256.0 + 0.5 / 256.0;
        DVec4::new(byte(0), byte(8), byte(16), byte(24))
    }

    fn apron_noise(p: DVec2) -> f64 {
        let i = p.floor();
        let f = p - i;
        let u = f * f * (DVec2::splat(3.0) - 2.0 * f);
        let a = apron_hash(i).x;
        let b = apron_hash(i + DVec2::new(1.0, 0.0)).x;
        let c = apron_hash(i + DVec2::new(0.0, 1.0)).x;
        let d = apron_hash(i + DVec2::new(1.0, 1.0)).x;
        mix(mix(a, b, u.x), mix(c, d, u.x), u.y)
    }

    fn apron_box_distance(p: DVec2, b: DVec4) -> f64 {
        let q = (p - DVec2::new(b.x, b.y)).abs() - DVec2::new(b.z, b.w);
        q.max(DVec2::ZERO).length() + q.x.max(q.y).min(0.0)
    }

    /// `apron_traffic`: wheel polish and the oil strip between the wheel paths.
    fn apron_traffic(across: f64, half: f64) -> DVec2 {
        let offset = (across.abs() - half * 0.5).abs();
        let wheels = (offset - APRON_WHEEL_OFFSET) / 0.4;
        let strip = offset / 0.3;
        DVec2::new((-wheels * wheels).exp(), (-strip * strip).exp()) * step(across.abs(), half)
    }

    /// `apron_lane_offsets`: offsets from the nearest lane along z (x) and along x
    /// (y), and their half widths (z, w).
    fn apron_lane_offsets(p: DVec2) -> DVec4 {
        let mut out = DVec4::new(1e3, 1e3, 1.0, 1.0);
        for i in 0..3 {
            let along_z = APRON_LANES_Z[i];
            if (p.x - along_z.x).abs() < out.x.abs() {
                out.x = p.x - along_z.x;
                out.z = along_z.y;
            }
            let along_x = APRON_LANES_X[i];
            if (p.y - along_x.x).abs() < out.y.abs() {
                out.y = p.y - along_x.x;
                out.w = along_x.y;
            }
        }
        out
    }

    /// The centre of the lane a point lies `offset` metres from: the lane's own
    /// coordinate, exact, where the shader's `p - offset` rounds to it.
    fn lane_centre(lanes: &[DVec2; 3], at: f64, offset: f64) -> f64 {
        lanes
            .iter()
            .map(|lane| lane.x)
            .find(|c| (at - offset - c).abs() < 1e-6)
            .unwrap_or(at - offset)
    }

    fn apron_blotch(p: DVec2, at: DVec2, dir: DVec2, stretch: f64, radius: f64, warp: f64) -> f64 {
        let rel = p - at;
        let local = DVec2::new(rel.dot(dir) / stretch, rel.dot(DVec2::new(-dir.y, dir.x)));
        local.length() / radius + warp
    }

    /// `apron_grain`: the dock tile's grain with its blotches divided out.
    fn apron_grain(dock: &Texture, p: DVec2, footprint: f64) -> DVec3 {
        let turned = DVec2::new(p.x * 0.8 - p.y * 0.6, p.x * 0.6 + p.y * 0.8);
        let (uv_a, uv_b) = (p / 4.7, turned / 9.3 + 0.31);
        let grain_a = dock
            .sample(uv_a, footprint / 4.7, GRAIN_BIAS, Wrap::Repeat)
            .truncate();
        let grain_b = dock
            .sample(uv_b, footprint / 9.3, GRAIN_BIAS, Wrap::Repeat)
            .truncate();
        let blur_a = dock
            .sample(
                uv_a,
                footprint / 4.7,
                APRON_GRAIN_BLUR + GRAIN_BIAS,
                Wrap::Repeat,
            )
            .truncate();
        let blur_b = dock
            .sample(
                uv_b,
                footprint / 9.3,
                APRON_GRAIN_BLUR + GRAIN_BIAS,
                Wrap::Repeat,
            )
            .truncate();
        grain_a / blur_a.max(DVec3::splat(0.02)) * 0.6
            + grain_b / blur_b.max(DVec3::splat(0.02)) * 0.4
    }

    /// `apron_fixture`: metres to the nearest fixed cover or the wall (x) and the
    /// containers' casting rust (y).
    fn apron_fixture(p: DVec2, mottle: f64) -> DVec2 {
        let outside = p.x.abs().max(p.y.abs()) - APRON_ARENA;
        let mut fixture = if outside > 0.0 { 1e3 } else { -outside };
        let mut castings = 0.0f64;
        let mirrored = p.abs();
        let north = if p.y < 0.0 { -p } else { p };
        for b in APRON_CONTAINER_QUADRANT {
            let distance = apron_box_distance(mirrored, b);
            fixture = fixture.min(distance);
            if distance < APRON_CASTING_REACH {
                let centre = DVec2::new(b.x, b.y);
                let corner = centre + (mirrored - centre).signum() * (DVec2::new(b.z, b.w) - 0.1);
                castings = castings
                    .max(1.0 - smoothstep(0.05, 0.6 + mottle * 0.6, (mirrored - corner).length()));
            }
        }
        fixture = fixture.min(apron_box_distance(mirrored, APRON_SIDE_BARRIER));
        fixture = fixture.min(apron_box_distance(north, APRON_END_BARRIERS[0]));
        fixture = fixture.min(apron_box_distance(north, APRON_END_BARRIERS[1]));
        DVec2::new(fixture, castings)
    }

    /// `wear_standing`: metres to the nearest cargo crate (x) and drum (y).
    fn wear_standing(p: DVec2) -> DVec2 {
        let q = p.abs();
        let crates = apron_box_distance(q, DVec4::new(4.0, 20.0, 1.5, 1.5))
            .min(apron_box_distance(q, DVec4::new(30.0, 22.0, 3.15, 1.5)));
        DVec2::new(crates, (q - DVec2::new(24.0, 22.0)).length() - 0.45)
    }

    fn wear_tint(k: DVec3, w: f64) -> DVec3 {
        mix3(DVec3::ONE, k, w)
    }

    fn xy(h: DVec4) -> DVec2 {
        DVec2::new(h.x, h.y)
    }

    /// `wear_crack`: a wandering crack, `scale` metres between bends.
    fn wear_crack(p: DVec2, scale: f64, seed: f64) -> f64 {
        let q = p / scale + seed;
        let ridge = apron_noise(q + (apron_noise(q * 3.1) - 0.5) * 0.24)
            + (apron_noise(p * 2.7 + seed) - 0.5) * 0.07;
        let line = 1.0 - smoothstep(0.35, 1.3, (ridge - 0.5).abs() * scale / WEAR_CRACK * 0.8);
        line * smoothstep(0.34, 0.5, apron_noise(p * 0.33 + seed * 1.7))
    }

    /// `wear_crazing`: the net of cracks of a failed patch of asphalt.
    fn wear_crazing(p: DVec2, size: f64) -> f64 {
        let q = p / size;
        let cell = q.floor();
        let (mut nearest, mut second) = (9.0f64, 9.0f64);
        for y in -1..=1 {
            for x in -1..=1 {
                let at = cell + DVec2::new(x as f64, y as f64);
                let d = (q - at - 0.15 - 0.7 * xy(apron_hash(at + 7.0))).length();
                second = second.min(d.max(nearest));
                nearest = nearest.min(d);
            }
        }
        1.0 - smoothstep(0.04, 0.2, second - nearest)
    }

    /// `wear_worked`: the few bays the yard has worked hardest.
    fn wear_worked(p: DVec2) -> f64 {
        smoothstep(0.55, 0.63, apron_noise(p / 17.0 + 41.0))
    }

    /// `wear_turning`: tyre scrub round the lane crossings' corners.
    fn wear_turning(p: DVec2, offsets: DVec4) -> f64 {
        let offset = xy(offsets);
        let side = offset.signum();
        let from_corner = offset.abs() - DVec2::new(offsets.z, offsets.w);
        let corner =
            apron_hash(((p - offset) * 0.25).round() + side * 3.0 + DVec2::new(67.0, 29.0));
        let radius = 4.6 + 2.6 * corner.x;
        let rel = from_corner - radius;
        let d = rel.length();
        let span = (1.0 - smoothstep(-1.5, 2.5, rel.x)) * (1.0 - smoothstep(-1.5, 2.5, rel.y));
        if span <= 0.0 || d > radius + 9.0 {
            return 0.0;
        }
        let around = rel.y.atan2(rel.x);
        let waver = (apron_noise(DVec2::new(around * 2.6, corner.y * 40.0)) - 0.5) * 0.9;
        let mut arcs = 0.0f64;
        for i in 0..3 {
            let i = i as f64;
            let swing = apron_hash(DVec2::new(i * 5.0 + 1.0, (corner.z * 97.0).floor()));
            let at = radius + 0.5 + 1.75 * i + swing.x * 1.1 + waver * (0.5 + swing.y);
            let near = (d - at).abs().min((d - at - 1.95).abs());
            let half = 0.1 + 0.12 * swing.z;
            arcs = arcs.max(
                (1.0 - smoothstep(half, half + 0.16, near))
                    * mix(0.4, 1.0, swing.w)
                    * smoothstep(
                        0.3,
                        0.6,
                        apron_noise(DVec2::new(around * 5.0 + swing.x * 30.0, i * 3.7)) + 0.12,
                    ),
            );
        }
        arcs * span * mix(0.55, 1.0, corner.w)
    }

    /// `wear_parked`: drips under trucks parked at the containers' sides.
    fn wear_parked(p: DVec2, fixture: f64) -> f64 {
        let berth = smoothstep(1.2, 1.9, fixture) * (1.0 - smoothstep(4.4, 6.0, fixture));
        let stand = smoothstep(0.52, 0.64, apron_noise(p / 3.4 + 113.0));
        if berth * stand <= 0.0 {
            return 0.0;
        }
        let mut spots = 0.0f64;
        for i in 0..2 {
            let size = 0.62 + 0.55 * i as f64;
            let q = p / size + i as f64 * 17.3;
            let hash = apron_hash(q.floor() + DVec2::new(151.0, 47.0));
            let r = 0.12 + 0.3 * hash.z * hash.z;
            // Smeared one way or the other by tyres, and ragged.
            let spot = fract2(q) - 0.3 - 0.4 * xy(hash);
            let spot = if hash.z > 0.5 {
                DVec2::new(spot.y, spot.x)
            } else {
                spot
            };
            let smear = DVec2::new(1.0, 1.0 + 1.6 * fract(hash.w * 7.7));
            let d = (spot * smear).length() + (apron_noise(p * 6.0) - 0.5) * 0.3;
            spots = spots.max((1.0 - smoothstep(r * 0.6, r + 0.05, d)) * step(0.6, hash.w));
        }
        let soaked = smoothstep(0.66, 0.82, apron_noise(p / 1.3 + 71.0) * 0.7 + stand * 0.3);
        berth * stand * (spots * 0.85).max(soaked * 0.75)
    }

    /// `wear_concrete`'s colour multiplier.
    fn wear_concrete(
        p: DVec2,
        grime: f64,
        mottle: f64,
        offsets: DVec4,
        fixture: DVec2,
        outside: f64,
    ) -> (DVec3, f64) {
        let lane_edge = (offsets.x.abs() - offsets.z).min(offsets.y.abs() - offsets.w);
        let slab_uv = p / APRON_SLAB;
        let cell = slab_uv.floor();
        let to_edge = (DVec2::splat(0.5) - (fract2(slab_uv) - 0.5).abs()) * APRON_SLAB;
        let edge = to_edge.x.min(to_edge.y);
        let slab = apron_cell_hash(cell + DVec2::new(17.0, 5.0));
        // Each slab a shade of its own, a few poured again or left from the first apron.
        let era = apron_cell_hash(cell + DVec2::new(139.0, 77.0));
        let mut m = DVec3::splat(grime * mix(0.985, 1.015, slab.w));
        if era.x > 0.95 {
            m *= mix3(
                DVec3::new(0.945, 0.965, 0.995),
                DVec3::new(0.975, 0.995, 1.025),
                era.y,
            );
        } else if era.x < 0.05 {
            m *= mix3(
                DVec3::new(0.9, 0.89, 0.88),
                DVec3::new(0.945, 0.935, 0.92),
                era.y,
            );
        }
        let mut roughness = WEAR_CONCRETE_ROUGHNESS;
        // Ghosts of bay lines.
        let ghost_cell = (p / APRON_GHOST_CELL).floor();
        let ghost_hash = apron_hash(ghost_cell + DVec2::new(23.0, 51.0));
        let ghost_local = p - (ghost_cell + 0.5) * APRON_GHOST_CELL;
        let ghost_along_x = ghost_hash.x > 0.5;
        let ghost_run = if ghost_along_x {
            ghost_local.x
        } else {
            ghost_local.y
        };
        let ghost_across = if ghost_along_x {
            ghost_local.y
        } else {
            ghost_local.x
        } - (ghost_hash.y - 0.5) * 6.0;
        let ghost = (1.0 - smoothstep(0.06, 0.1, ghost_across.abs()))
            * step(ghost_run.abs(), 1.5 + 3.0 * ghost_hash.z)
            * step(0.62, ghost_hash.w)
            * smoothstep(0.3, 0.6, apron_noise(p * 1.3 + 4.0) + 0.2);
        m *= wear_tint(
            DVec3::new(1.08, 1.07, 1.03) + 0.012 / WEAR_ALBEDO,
            ghost * 0.55,
        );
        // Grime in the joints.
        let fringe = (1.0 - smoothstep(0.0, 0.38 + mottle * 0.4, edge)) * (0.45 + mottle);
        m *= wear_tint(DVec3::new(0.66, 0.62, 0.56), fringe * 0.28);
        // The joints packed dark with dirt, and grit drifted into them.
        let packed = smoothstep(0.3, 0.55, apron_noise(p * 0.45 + 29.0));
        m *= wear_tint(
            DVec3::new(0.34, 0.31, 0.27),
            (1.0 - smoothstep(0.035, 0.13, edge)) * mix(0.14, 0.54, packed),
        );
        let drift = smoothstep(0.5, 0.72, apron_noise(p * 0.8 + 53.0));
        let grit =
            (1.0 - smoothstep(
                0.05,
                0.2 + 0.4 * drift,
                edge + (apron_noise(p * 4.4 + 3.0) - 0.5) * 0.2,
            )) * drift;
        m *= wear_tint(DVec3::new(0.5, 0.45, 0.38), grit * 0.5);
        // Slabs cracked across or patched, most where the yard works hardest.
        let worked = wear_worked(p) * (1.0 - smoothstep(4.0, 11.0, lane_edge));
        if slab.z > 0.86 {
            let crack = wear_crack(p, 5.5, 13.0 + slab.x * 30.0);
            m *= mix(1.0, mix(0.68, 0.45, worked), crack);
        } else if slab.z > 0.8 && worked > 0.5 {
            let patch_half = 1.1 + 1.1 * xy(slab);
            let patch_rel = ((fract2(slab_uv) - 0.5) * APRON_SLAB
                - (DVec2::new(slab.y, slab.w) - 0.5) * 1.6)
                .abs()
                - patch_half;
            let patch_d = patch_rel.x.max(patch_rel.y) + (apron_noise(p * 3.0) - 0.5) * 0.04;
            let shade =
                if slab.w > 0.45 { 1.05 } else { 0.9 } * mix(0.9, 1.1, apron_noise(p * 4.1 + 9.0));
            m *= mix(1.0, shade, 1.0 - smoothstep(-0.04, 0.03, patch_d));
            m *= 1.0
                - 0.2
                    * (1.0 - smoothstep(0.02, 0.09, patch_d.abs()))
                    * smoothstep(0.25, 0.6, apron_noise(p * 1.9 + 5.0));
        }
        // Corners broken off where wheels cross the joints.
        let half_slab = fract2(slab_uv);
        let corner_hash = apron_cell_hash(
            (slab_uv + 0.5).floor() * 2.0
                + DVec2::new(step(0.5, half_slab.x), step(0.5, half_slab.y))
                + DVec2::new(211.0, 83.0),
        );
        if corner_hash.x > 0.86 {
            let reach = 0.45 + 0.9 * corner_hash.y;
            let cut = to_edge.x * mix(0.7, 1.3, corner_hash.z)
                + to_edge.y * mix(1.3, 0.7, corner_hash.z)
                + (apron_noise(p * 2.6) - 0.5) * 0.4
                + (apron_noise(p * 8.0) - 0.5) * 0.12
                - reach;
            let piece = 1.0 - smoothstep(-0.05, 0.03, cut);
            m *= mix(1.0, mix(0.7, 0.86, corner_hash.w), piece)
                * (1.0 - 0.6 * (1.0 - smoothstep(0.02, 0.09, cut.abs())));
        }
        // Chips spalled out of the joints' arrises.
        let spall = smoothstep(0.66, 0.78, apron_noise(p * 3.4 + 61.0))
            * (1.0 - smoothstep(0.03, 0.17, edge));
        m *= mix(1.0, 0.56, spall);
        let speckle = apron_noise(p * 6.5 + 19.0) * 0.6 + apron_noise(p * 2.9 + 47.0) * 0.4;
        m *= mix(0.96, 1.03, smoothstep(0.25, 0.75, speckle));
        // Run-off stains, dark within a darker tide line.
        let stain_level = apron_noise(p / 11.0 + 87.0) * 0.74
            + apron_noise(p / 2.3 + 23.0) * 0.2
            + apron_noise(p * 1.4) * 0.06;
        let stained = smoothstep(0.6, 0.64, stain_level);
        let tide =
            smoothstep(0.585, 0.605, stain_level) * (1.0 - smoothstep(0.605, 0.65, stain_level));
        m *= wear_tint(
            DVec3::new(0.7, 0.69, 0.68),
            stained * mix(0.6, 0.85, worked),
        );
        m *= wear_tint(DVec3::new(0.6, 0.56, 0.5), tide * mix(0.4, 0.6, worked));
        roughness = mix(roughness, 0.8, stained * 0.6);
        // Old stains.
        let old_cell = (p / APRON_OLD_STAIN_CELL).floor();
        let old_hash = apron_hash(old_cell + DVec2::new(71.0, 13.0));
        let old_at =
            (old_cell + 0.25 + 0.5 * DVec2::new(old_hash.x, old_hash.y)) * APRON_OLD_STAIN_CELL;
        let old_dir = DVec2::new((old_hash.w * TAU).cos(), (old_hash.w * TAU).sin());
        let old_kind = fract(old_hash.y * 5.3 + old_hash.w * 2.1);
        let rusty = old_kind > 0.62;
        let has_old = step(fract(old_hash.x * 7.3 + old_hash.y * 3.1), 0.55);
        if has_old != 0.0 {
            let stretch_t = fract(old_hash.z * 3.7);
            let old_stretch = if rusty {
                2.8 + 2.2 * stretch_t
            } else {
                1.0 + 1.8 * stretch_t
            };
            let old_radius = if rusty {
                0.9 + 1.4 * old_hash.z
            } else {
                1.4 + 2.6 * old_hash.z
            };
            let old_shape = apron_blotch(
                p,
                old_at,
                old_dir,
                old_stretch,
                old_radius,
                (apron_noise(p * 0.7 + DVec2::new(old_hash.x, old_hash.y) * 30.0) - 0.5) * 0.9,
            );
            let old_stain = 1.0 - smoothstep(0.55, 1.0, old_shape);
            let old_line =
                smoothstep(0.75, 0.92, old_shape) * (1.0 - smoothstep(0.92, 1.05, old_shape));
            let mut old_tint = if old_kind < 0.3 {
                DVec3::new(0.74, 0.74, 0.75)
            } else {
                DVec3::new(1.07, 1.05, 1.0)
            };
            let mut old_rim = DVec3::new(0.66, 0.62, 0.57);
            if rusty && old_stain > 0.0 {
                let old_rel = p - old_at;
                let run_u = old_rel.dot(old_dir);
                let run_v = old_rel.dot(DVec2::new(-old_dir.y, old_dir.x));
                let rivulets = apron_noise(
                    DVec2::new(run_v * 4.6, run_u * 0.3)
                        + DVec2::new(old_hash.x, old_hash.y) * 50.0,
                );
                let core =
                    (1.0 - smoothstep(0.05, 0.7, old_shape)) * smoothstep(0.42, 0.72, rivulets);
                old_tint = mix3(
                    DVec3::new(0.95, 0.8, 0.66),
                    DVec3::new(0.5, 0.31, 0.19),
                    core,
                ) * mix(0.86, 1.08, rivulets);
                old_rim = DVec3::new(0.84, 0.66, 0.5);
            }
            m *= wear_tint(old_tint, old_stain * if rusty { 0.7 } else { 0.45 });
            m *= wear_tint(
                old_rim,
                old_line * if rusty { 0.35 } else { 0.6 } + old_stain * 0.15,
            );
        }
        // Soaked slabs.
        let soaked = step(0.9, slab.y)
            * smoothstep(
                0.2,
                0.7,
                apron_noise(p / 2.3 + DVec2::new(slab.z, slab.w) * 11.0) + 0.25,
            );
        m *= wear_tint(DVec3::new(0.62, 0.56, 0.5), soaked * 0.3);
        roughness = mix(roughness, 0.8, soaked * 0.5);
        // Container prints.
        let print_cell = (p / APRON_FOOTPRINT_CELL).floor();
        let print_hash = apron_hash(print_cell + DVec2::new(13.0, 61.0));
        if print_hash.w > 0.5 {
            let half_length = if print_hash.z > 0.45 {
                APRON_FOOTPRINT_HALF_LENGTHS.y
            } else {
                APRON_FOOTPRINT_HALF_LENGTHS.x
            };
            let along_x = print_hash.y > 0.5;
            let half = if along_x {
                DVec2::new(half_length, APRON_FOOTPRINT_HALF_WIDTH)
            } else {
                DVec2::new(APRON_FOOTPRINT_HALF_WIDTH, half_length)
            };
            let centre = (print_cell + 0.5 + (DVec2::new(print_hash.x, print_hash.y) - 0.5) * 0.35)
                * APRON_FOOTPRINT_CELL;
            let lanes = apron_lane_offsets(centre);
            let clear = step(half.x + 0.6, lanes.x.abs() - lanes.z)
                * step(half.y + 0.6, lanes.y.abs() - lanes.w)
                * step(
                    (centre.x.abs() + half.x).max(centre.y.abs() + half.y),
                    APRON_ARENA - 2.0,
                )
                * smoothstep(0.5, 1.5, fixture.x);
            if clear > 0.0 {
                let rel = p - centre;
                let q = rel.abs() - half;
                let box_d = q.x.max(q.y);
                let fray = (apron_noise(p * 3.3) - 0.5) * 0.08;
                let inside = (1.0 - smoothstep(-0.12, 0.02, box_d + fray)) * clear;
                let rim_d = (box_d - 0.05 + fray) / 0.11;
                let rim = (-rim_d * rim_d).exp()
                    * clear
                    * smoothstep(0.25, 0.6, apron_noise(p * 1.7 + 9.0) + 0.2);
                let corner = rel.signum() * (half - 0.1);
                let to_corner = (rel - corner).abs();
                let casting_d = to_corner.x.max(to_corner.y);
                let casting = (1.0 - smoothstep(0.07, 0.1, casting_d)).max(
                    (1.0 - smoothstep(0.1, 0.32 + mottle * 0.2, casting_d))
                        * 0.45
                        * smoothstep(0.35, 0.65, mottle),
                ) * clear;
                m *= wear_tint(DVec3::new(1.03, 1.03, 1.02) / grime.max(0.5), inside * 0.3);
                m *= wear_tint(DVec3::new(0.6, 0.55, 0.48), rim * 0.6);
                m *= wear_tint(DVec3::new(0.62, 0.36, 0.2), casting * 0.8);
            }
        }
        // Tyre dirt across the lane corners.
        let corner_dirt = (1.0 - smoothstep(0.0, 2.4, lane_edge)) * 0.72;
        m *= wear_tint(DVec3::new(0.58, 0.54, 0.49), corner_dirt * 0.6);
        // Straddle carriers' wheel paths.
        let track_along_z = offsets.x.abs() - offsets.z < offsets.y.abs() - offsets.w;
        let track_across = if track_along_z { p.x } else { p.y };
        let track_run = if track_along_z { p.y } else { p.x };
        let track_cell = (track_across / APRON_TRACK_CELL).floor();
        let track_hash = apron_hash(DVec2::new(
            track_cell,
            if track_along_z { 7.0 } else { 3.0 },
        ));
        let track_centre = (track_cell + 0.3 + 0.4 * track_hash.x) * APRON_TRACK_CELL;
        let track_off = ((track_across - track_centre).abs() - (1.5 + 0.5 * track_hash.y)).abs()
            / (0.42 + 0.3 * track_hash.z);
        let track_clear = smoothstep(1.0, 2.5, fixture.x);
        let tracks = (-track_off * track_off).exp()
            * step(0.25, track_hash.w)
            * track_clear
            * 0.71
            * smoothstep(
                0.2,
                0.5,
                apron_noise(DVec2::new(track_run / 13.0, track_cell * 3.1 + 0.5)),
            );
        m *= wear_tint(DVec3::new(0.46, 0.44, 0.42), tracks * 0.85);
        roughness = mix(roughness, 0.8, tracks * 0.6);
        // Rubber polish beside the lanes.
        let pull_off = lane_edge.max(0.0);
        if pull_off < APRON_POLISH_REACH {
            let band = apron_noise(DVec2::new(track_run / 19.0, track_across / 4.5) + 41.0);
            let tyre = apron_noise(DVec2::new(track_run / 7.0, track_across * 2.1) + 3.0);
            let polish = (1.0
                - smoothstep(0.6, APRON_POLISH_REACH, pull_off + (mottle - 0.5) * 2.0))
                * smoothstep(0.38, 0.68, band)
                * mix(0.55, 1.0, smoothstep(0.35, 0.75, tyre))
                * track_clear;
            m *= wear_tint(DVec3::new(0.6, 0.58, 0.56), polish * 0.65);
            roughness = mix(roughness, 0.82, polish * 0.5);
        }
        // Grime banked against cover and casting rust.
        let banked =
            (1.0 - smoothstep(0.0, 1.6 + mottle * 1.4, fixture.x)) * smoothstep(0.35, 0.6, mottle);
        m *= wear_tint(DVec3::new(0.66, 0.6, 0.52), banked * 0.5);
        m *= wear_tint(DVec3::new(0.85, 0.55, 0.34), fixture.y * 0.75);
        // Rubber arcs of turning carriers.
        let scuff_cell = (p / APRON_SCUFF_CELL).floor();
        let scuff_hash = apron_hash(scuff_cell + DVec2::new(91.0, 37.0));
        if fract(scuff_hash.z * 5.7) >= 0.5 {
            let scuff_at =
                (scuff_cell + 0.5 + (DVec2::new(scuff_hash.x, scuff_hash.y) - 0.5) * 0.15)
                    * APRON_SCUFF_CELL;
            let scuff_radius = 3.0 + 2.6 * scuff_hash.z;
            let scuff_rel = p - scuff_at;
            let scuff_d = scuff_rel.length();
            let scuff_dir = DVec2::new((scuff_hash.w * TAU).cos(), (scuff_hash.w * TAU).sin());
            let scuff_span = smoothstep(0.45, 0.9, (scuff_rel / scuff_d.max(1e-3)).dot(scuff_dir));
            let inner_track = (scuff_d - scuff_radius) / 0.2;
            let outer_track = (scuff_d - scuff_radius - 1.7) / 0.2;
            let scuff = ((-inner_track * inner_track).exp() + (-outer_track * outer_track).exp())
                * scuff_span
                * smoothstep(
                    0.3,
                    0.7,
                    apron_noise(DVec2::new(
                        scuff_d * 4.0,
                        scuff_rel.y.atan2(scuff_rel.x) * 9.0,
                    )) + 0.3,
                );
            m *= wear_tint(DVec3::new(0.38, 0.37, 0.36), scuff.clamp(0.0, 1.0) * 0.72);
            roughness = mix(roughness, 0.82, scuff.clamp(0.0, 1.0));
        }
        let parked = wear_parked(p, fixture.x);
        m *= wear_tint(DVec3::new(0.3, 0.28, 0.26), parked * 0.8);
        roughness = mix(roughness, 0.72, parked);
        // Fresh oil.
        let stain_cell = (p / APRON_STAIN_CELL).floor();
        let spill = apron_hash(stain_cell + DVec2::new(5.0, 29.0));
        let near_cover = 1.0 - smoothstep(1.0, 7.0, fixture.x);
        if fract(spill.x * 13.7 + spill.y * 7.1) <= 0.05 + 0.28 * near_cover {
            let spill_xy = DVec2::new(spill.x, spill.y);
            let spill_at = (stain_cell + 0.2 + 0.6 * spill_xy) * APRON_STAIN_CELL;
            let spill_dir = DVec2::new((spill.w * TAU).cos(), (spill.w * TAU).sin());
            let spill_radius = 0.25 + 0.9 * spill.z * spill.z;
            let shape = apron_blotch(
                p,
                spill_at,
                spill_dir,
                1.4 + 1.5 * fract(spill.w * 9.7),
                spill_radius,
                (apron_noise(p * 1.9 + spill_xy * 40.0) - 0.5) * 0.9
                    + (apron_noise(p * 5.3 + spill_xy * 40.0) - 0.5) * 0.5,
            );
            let drip_at = spill_at + spill_dir * spill_radius * (1.6 + spill.y);
            let drip = apron_blotch(
                p,
                drip_at,
                spill_dir,
                1.0,
                0.12 + 0.12 * spill.x,
                (apron_noise(p * 6.0) - 0.5) * 0.5,
            );
            let oil =
                (1.0 - smoothstep(0.55, 1.0, shape)).max((1.0 - smoothstep(0.6, 1.0, drip)) * 0.8);
            let oil_core = 1.0 - smoothstep(0.0, 0.7, shape);
            let film = smoothstep(0.2, 0.42, shape) * (1.0 - smoothstep(0.42, 0.62, shape));
            let film_tint = (DVec3::splat(shape * 2.6) + DVec3::new(0.0, 0.33, 0.67)) * TAU;
            let film_tint = DVec3::splat(0.9)
                + 0.3 * DVec3::new(film_tint.x.cos(), film_tint.y.cos(), film_tint.z.cos());
            m *= wear_tint(DVec3::new(0.24, 0.23, 0.22), oil * mix(0.55, 0.8, spill.z));
            m *= wear_tint(film_tint * 1.25, film * 0.3);
            m *= 1.0 - oil_core * 0.5;
            roughness = mix(roughness, 0.72, oil);
            roughness = mix(roughness, 0.66, oil_core);
        }
        // Salt bloom along the wall's foot.
        let salt_reach = 1.0 - smoothstep(0.0, 2.2 + mottle * 2.0, -outside - 0.8);
        if salt_reach > 0.0 {
            let salt = salt_reach * smoothstep(0.45, 0.7, apron_noise(p * 0.9 + 17.0));
            m *= wear_tint(
                DVec3::new(1.12, 1.12, 1.1) + 0.03 / WEAR_ALBEDO,
                salt * 0.45,
            );
        }
        (m, roughness)
    }

    /// `wear_asphalt`'s colour multiplier.
    fn wear_asphalt(
        p: DVec2,
        along_z: bool,
        grime: f64,
        mottle: f64,
        offsets: DVec4,
        fixture: DVec2,
    ) -> (DVec3, f64) {
        let across = if along_z { offsets.x } else { offsets.y };
        let half = if along_z { offsets.z } else { offsets.w };
        let lane_along = if along_z { p.y } else { p.x };
        let traffic = apron_traffic(across, half);
        let worn = apron_noise(p / 11.0 + 5.0);
        let ravel = smoothstep(half - 1.1, half - 0.15, across.abs()) * (0.5 + 0.5 * mottle);
        // Lines of rubber laid by single tyres, thickest on the wheel paths.
        let steer = across + (apron_noise(DVec2::new(lane_along / 17.0, 3.7)) - 0.5) * 0.9;
        let tyre_cell = (steer / WEAR_TYRE_CELL).floor();
        let tyre_hash = apron_hash(DVec2::new(
            tyre_cell + 31.0,
            (lane_along / 41.0).floor() + if along_z { 23.0 } else { 9.0 },
        ));
        let tyre_off = (steer - (tyre_cell + 0.3 + 0.4 * tyre_hash.x) * WEAR_TYRE_CELL).abs();
        let tyre_half = 0.05 + 0.08 * tyre_hash.y;
        let tyre_runs = smoothstep(
            0.46,
            0.62,
            apron_noise(DVec2::new(lane_along / 6.5, tyre_cell * 7.3 + 1.5)) + traffic.x * 0.12,
        );
        let tyre = (1.0 - smoothstep(tyre_half * 0.6, tyre_half + 0.05, tyre_off))
            * tyre_runs
            * step(0.4, tyre_hash.z + traffic.x * 0.3)
            * mix(0.35, 1.0, tyre_hash.w)
            * mix(
                0.7,
                1.0,
                apron_noise(DVec2::new(across * 14.0, lane_along * 1.1)),
            );
        // Oil dripped down the middle of each traffic half, spot by spot.
        let drip_cell = (p / WEAR_DRIP_CELL).floor();
        let drip_hash = apron_hash(drip_cell + DVec2::new(57.0, 19.0));
        let worked = wear_worked(p);
        let mut drips = 0.0;
        if drip_hash.w > 0.94 - traffic.y * 0.12 - worked * 0.35 {
            let drip_at = (drip_cell + 0.25 + 0.5 * xy(drip_hash)) * WEAR_DRIP_CELL;
            let drip_shape = (p - drip_at).length() / (0.1 + 0.34 * drip_hash.z * drip_hash.z)
                + (apron_noise(p * 5.0) - 0.5) * 0.9;
            drips = 1.0 - smoothstep(0.55, 1.15, drip_shape);
        }
        let lane_centre = if along_z {
            lane_centre(&APRON_LANES_Z, p.x, offsets.x)
        } else {
            lane_centre(&APRON_LANES_X, p.y, offsets.y)
        };
        let lane_seed = apron_cell_hash(DVec2::new(lane_centre, 71.0));
        let section = apron_cell_hash(DVec2::new(
            (lane_along / APRON_SECTION + lane_seed.x).floor(),
            lane_centre * 0.37 + 5.0,
        ));
        let oxidised = (worn * (1.0 - traffic.x * 0.7) + (section.y - 0.5) * 0.6).clamp(0.0, 1.0);
        let mut m = mix(0.88, 1.1, section.x)
            * mix3(DVec3::splat(0.96), DVec3::new(1.3, 1.285, 1.25), oxidised)
            * mix(1.0, 1.2, ravel)
            * grime;
        let crossing_off = if along_z { offsets.y } else { offsets.x };
        let crossing_half = if along_z { offsets.w } else { offsets.z };
        let braking = 1.0 - smoothstep(0.0, 9.0, crossing_off.abs() - crossing_half);
        m = m * mix(1.0, 0.93, traffic.x) * mix(1.0, 0.88, braking * traffic.x);
        // Cracks down the lane, and crazing where its base has failed.
        let failed = smoothstep(0.76, 0.86, apron_noise(p / 4.3 + 71.0));
        let mut cracks = wear_crack(p, 4.6, 29.0) * step(0.3, section.w);
        if failed > 0.0 {
            cracks = cracks
                .max(wear_crazing(p + (apron_noise(p * 2.3) - 0.5) * 0.35, 0.52) * failed * 0.6);
        }
        m *= mix(1.0, mix(0.72, 0.52, worked), cracks);
        // Repairs cut square into the lane, tar run round the saw cut.
        let patch_uv = DVec2::new(lane_along, across + half) / WEAR_PATCH_CELL;
        let patch_cell = patch_uv.floor();
        let patch_hash = apron_hash(
            patch_cell + DVec2::new(lane_centre * 0.7 + 3.0, if along_z { 57.0 } else { 131.0 }),
        );
        if patch_hash.w > 0.3
            && wear_worked((patch_cell + 0.5) * WEAR_PATCH_CELL + lane_centre) > 0.5
        {
            let patch_half = DVec2::new(
                1.6 + 1.9 * patch_hash.z,
                0.8 + 0.8 * fract(patch_hash.z * 7.3),
            );
            let patch_rel =
                ((patch_uv - patch_cell - 0.3 - 0.4 * xy(patch_hash)) * WEAR_PATCH_CELL).abs()
                    - patch_half
                    + (apron_noise(p * 3.0) - 0.5) * 0.05;
            let patch_d = patch_rel.x.max(patch_rel.y);
            let fresh = fract(patch_hash.x * 9.1) > 0.4;
            let patch_in = 1.0 - smoothstep(-0.04, 0.03, patch_d);
            m = mix3(
                m,
                DVec3::splat(if fresh { 0.72 } else { 1.2 }) * grime,
                patch_in * 0.85,
            );
            m *= 1.0 - 0.3 * (1.0 - smoothstep(0.03, 0.1, patch_d.abs()));
        }
        m *= wear_tint(DVec3::new(0.5, 0.49, 0.48), tyre * 0.75);
        m *= wear_tint(DVec3::new(0.36, 0.35, 0.34), drips * 0.85);
        m *= mix(
            0.9,
            1.1,
            smoothstep(0.25, 0.75, apron_noise(p * 5.5 + 11.0)),
        );
        m *= wear_tint(DVec3::new(0.85, 0.55, 0.34), fixture.y * 0.5);
        let mut roughness = mix(0.9, 0.82, oxidised);
        roughness = mix(roughness, 0.76, traffic.x * 0.8);
        roughness = mix(roughness, 0.74, tyre);
        roughness = mix(roughness, 0.7, drips);
        let edge_d = half - across.abs();
        let open_edge = smoothstep(0.0, 0.25, crossing_off.abs() - crossing_half);
        let gutter =
            (1.0 - smoothstep(APRON_GUTTER - 0.06, APRON_GUTTER + 0.06, edge_d)) * open_edge;
        let channel = grime * mix(0.72, 1.0, smoothstep(0.3, 0.7, mottle));
        (
            mix3(m, DVec3::splat(channel), gutter),
            mix(roughness, WEAR_CONCRETE_ROUGHNESS, gutter),
        )
    }

    /// The wear bake's texel at `p` (`harbor_apron_wear.wgsl`'s `fs_bake`): its
    /// colour multiplier as the shader reads it back, and the roughness.
    fn apron_wear(p: DVec2) -> (DVec3, f64) {
        let mottle = apron_noise(p / 9.0) * 0.6 + apron_noise(p / 2.7 + 7.0) * 0.4;
        let broad = apron_noise(p / 43.0 + 3.0) * 0.65 + apron_noise(p / 15.0 + 8.0) * 0.35;
        let vast = apron_noise(p / 71.0 + 21.0) * 0.7 + apron_noise(p / 29.0 + 5.0) * 0.3;
        let grime = mix(0.93, 1.04, smoothstep(0.25, 0.75, mottle))
            * mix(0.84, 1.1, smoothstep(0.28, 0.72, broad))
            * mix(0.84, 1.14, smoothstep(0.25, 0.75, vast));
        let offsets = apron_lane_offsets(p);
        let lane_edge = (offsets.x.abs() - offsets.z).min(offsets.y.abs() - offsets.w);
        let fixture = apron_fixture(p, mottle);
        let outside = p.x.abs().max(p.y.abs()) - APRON_ARENA;
        let (along_x, along_z) = lanes_at(p, offsets);
        let asphalt = along_x || along_z;
        let (wear, wear_roughness) = if asphalt {
            wear_asphalt(p, !along_x, grime, mottle, offsets, fixture)
        } else {
            wear_concrete(p, grime, mottle, offsets, fixture, outside)
        };
        // Rubber scrubbed off in the turns, over slabs and lanes alike.
        let turning = wear_turning(p, offsets);
        let wear = wear
            * wear_tint(
                DVec3::new(0.36, 0.35, 0.34),
                turning * if asphalt { 0.55 } else { 0.7 },
            );
        let wear_roughness = mix(wear_roughness, 0.8, turning);
        // Crates and drums shade less far out, and darkest at the line where they stand.
        let standing = wear_standing(p);
        let near_standing = standing.x.min(standing.y).max(0.0);
        let contact = ((1.0 - smoothstep(0.0, 0.8, fixture.x)) * 0.42
            + (1.0 - smoothstep(0.0, 3.2, fixture.x)) * 0.16)
            .max(
                (1.0 - smoothstep(0.05, 0.4, near_standing)) * 0.4
                    + (1.0 - smoothstep(0.0, 1.5, near_standing)) * 0.3,
            );
        let hollow = apron_noise(p / 7.0 + 3.3) * 0.7 + apron_noise(p / 2.1) * 0.3;
        let slab_uv = p / APRON_SLAB;
        let to_edge = (DVec2::splat(0.5) - (fract2(slab_uv) - 0.5).abs()) * APRON_SLAB;
        let edge = to_edge.x.min(to_edge.y);
        let cover_cell = (p / APRON_COVER_CELL).floor();
        let cover_hash = apron_cell_hash(cover_cell + DVec2::new(41.0, 7.0));
        let cover_d = (p
            - (cover_cell + 0.25 + 0.5 * DVec2::new(cover_hash.x, cover_hash.y))
                * APRON_COVER_CELL)
            .length();
        let has_cover =
            step(0.72, cover_hash.w) * step(0.9, lane_edge.abs()) * step(1.5, fixture.x);
        let low = (1.0 - smoothstep(0.12, 0.7, edge))
            .max(1.0 - smoothstep(0.25, 1.4, lane_edge.abs()))
            .max(
                ((1.0 - smoothstep(0.6, 2.4, cover_d)) * has_cover)
                    .max(1.0 - smoothstep(0.3, 2.0, -outside)),
            );
        // Whole patches of the yard dry late, soaked through dark.
        let sodden = apron_noise(p / 8.5 + 171.0) * 0.72
            + apron_noise(p / 1.9 + 83.0) * 0.2
            + apron_noise(p * 1.7 + 7.0) * 0.08;
        let mut damp = (smoothstep(0.79, 0.86, hollow) * low)
            .max(smoothstep(0.565, 0.6, sodden) * mix(0.8, 1.0, low));
        let mut puddle = smoothstep(0.86, 0.9, hollow) * low;
        if !asphalt {
            let gutter_run = apron_noise(p / 5.5 + 31.0);
            let gutter =
                (1.0 - smoothstep(
                    0.04,
                    0.16 + gutter_run * 0.2,
                    lane_edge.abs() + (mottle - 0.5) * 0.12,
                )) * smoothstep(0.62, 0.78, gutter_run)
                    * smoothstep(0.4, 1.2, fixture.x);
            damp = damp.max(smoothstep(0.0, 0.45, gutter));
            puddle = puddle.max(smoothstep(0.5, 0.8, gutter));
        }
        let mut m = wear * (1.0 - contact * if asphalt { 0.8 } else { 1.0 });
        let roughness = mix(mix(wear_roughness, 0.86, damp), 0.74, puddle);
        m = m
            * mix(1.0, if asphalt { 0.82 } else { 0.68 }, damp)
            * mix(1.0, if asphalt { 0.72 } else { 0.66 }, puddle);
        let cover_radius = 0.34 + 0.12 * cover_hash.z;
        let cover_rust = (1.0
            - smoothstep(cover_radius, cover_radius + 0.25 + mottle * 0.3, cover_d))
            * step(cover_radius, cover_d)
            * has_cover
            * smoothstep(0.3, 0.6, mottle);
        m *= wear_tint(
            DVec3::new(0.8, 0.55, 0.38),
            cover_rust * if asphalt { 0.5 } else { 0.6 },
        );
        // The ring a drum rusts into the ground round its foot.
        let drum_rust = 1.0 - smoothstep(0.02, 0.2 + mottle * 0.3, standing.y.abs());
        m *= wear_tint(DVec3::new(0.85, 0.55, 0.35), drum_rust * 0.6);
        (
            m.clamp(DVec3::ZERO, DVec3::splat(APRON_WEAR_RANGE)),
            roughness,
        )
    }

    /// Which lane meshes cover `p`: those along x lie over those along z.
    fn lanes_at(p: DVec2, offsets: DVec4) -> (bool, bool) {
        let along_x = offsets.y.abs() < offsets.w && p.x.abs() < APRON_LANE_REACH;
        let along_z = offsets.x.abs() < offsets.z && p.y.abs() < APRON_LANE_REACH;
        (along_x, along_z)
    }

    /// `apron_ground`'s colour at `p` on whichever surface lies on top there.
    fn shade(dock: &Texture, p: DVec2, texel: f64) -> DVec3 {
        let offsets = apron_lane_offsets(p);
        let (along_x, along_z_lane) = lanes_at(p, offsets);
        let asphalt = along_x || along_z_lane;
        let along_z = !along_x;
        let grain = apron_grain(dock, p, texel);
        let grain_luma = luma(grain);
        let (wear, mut roughness) = apron_wear(p);
        // Without the original's relief to carry them, the slabs' stains read as mould.
        let wear = DVec3::ONE + (wear - 1.0) * if asphalt { 0.8 } else { 0.5 };
        // `length(abs(dpdx) + abs(dpdy))` of a texel seen from above.
        let footprint = texel * std::f64::consts::SQRT_2;
        let aa = (footprint * 0.7).max(1e-4);
        let slab_uv = p / APRON_SLAB;
        let to_edge = (DVec2::splat(0.5) - (fract2(slab_uv) - 0.5).abs()) * APRON_SLAB;
        let edge = to_edge.x.min(to_edge.y);
        let to_expansion =
            (DVec2::splat(0.5) - (fract2(p / APRON_EXPANSION) - 0.5).abs()) * APRON_EXPANSION;
        let expansion = to_expansion.x.min(to_expansion.y);
        let color = if !asphalt {
            let slab = apron_cell_hash(slab_uv.floor() + DVec2::new(17.0, 5.0));
            let patched = step(slab.y, 0.09);
            let tone = mix(0.86, 0.976, slab.x) * mix(1.0, 1.035, patched);
            let hue = mix3(
                DVec3::new(1.018, 1.0, 0.97),
                DVec3::new(0.97, 0.998, 1.025),
                slab.w,
            );
            let pour = 1.0 + (fract2(slab_uv) - 0.5).dot(DVec2::new(slab.z, slab.w) - 0.5) * 0.16;
            let grit = (1.0 + (grain - 1.0) * APRON_GRIT).max(DVec3::splat(0.2));
            let mut color = hex(APRON_COLOR) * grit * tone * hue * pour;
            let groove = ((APRON_JOINT - edge) / aa + 0.5).clamp(0.0, 1.0)
                * (2.0 * APRON_JOINT / aa).min(1.0);
            let sealant = ((APRON_SEALANT - expansion) / aa + 0.5).clamp(0.0, 1.0)
                * (2.0 * APRON_SEALANT / aa).min(1.0)
                * step(0.35, slab.z);
            color *= 1.0 - groove * 0.85;
            // Dirt lies along the joints, which draws the slabs from the play view.
            color *= 1.0 - 0.2 * (1.0 - smoothstep(0.02, 0.22, edge));
            color = mix3(color, APRON_TAR * 1.6, sealant * 0.6);
            roughness = mix(roughness, 0.75, sealant);
            // A cast-iron utility cover in some cells, clear of the lanes.
            let cover_cell = (p / APRON_COVER_CELL).floor();
            let cover_hash = apron_cell_hash(cover_cell + DVec2::new(41.0, 7.0));
            if cover_hash.w >= 0.72 {
                let cover_d = (p
                    - (cover_cell + 0.25 + 0.5 * DVec2::new(cover_hash.x, cover_hash.y))
                        * APRON_COVER_CELL)
                    .length();
                let cover_radius = 0.34 + 0.12 * cover_hash.z;
                let clear = step(
                    0.9,
                    (offsets.x.abs() - offsets.z).min(offsets.y.abs() - offsets.w),
                );
                let cover = ((cover_radius - cover_d) / aa + 0.5).clamp(0.0, 1.0) * clear;
                let gap = (0.5 - (cover_d - cover_radius - 0.02).abs() / aa * 0.7).clamp(0.0, 1.0)
                    * clear;
                let rim = ((cover_d - cover_radius + 0.05) / aa + 0.5).clamp(0.0, 1.0);
                color = mix3(
                    color,
                    DVec3::new(0.05, 0.048, 0.046) * mix(1.0, 1.4, rim)
                        / wear.max(DVec3::splat(0.2)),
                    cover,
                ) * (1.0 - gap * 0.7);
                roughness = mix(roughness, 0.5, cover);
            }
            color
        } else {
            let t = DVec2::new(p.x * 0.8 - p.y * 0.6, p.x * 0.6 + p.y * 0.8);
            let fine = luma(
                dock.sample(t / 1.3 + 0.17, footprint / 1.3, GRAIN_BIAS, Wrap::Repeat)
                    .truncate(),
            ) / 0.2;
            let across = if along_z { offsets.x } else { offsets.y };
            let half = if along_z { offsets.z } else { offsets.w };
            let lane_along = if along_z { p.y } else { p.x };
            let aggregate = smoothstep(1.25, 2.0, fine) - smoothstep(0.6, 0.25, fine) * 0.6;
            let lane_centre = if along_z {
                lane_centre(&APRON_LANES_Z, p.x, offsets.x)
            } else {
                lane_centre(&APRON_LANES_X, p.y, offsets.y)
            };
            let lane_seed = apron_cell_hash(DVec2::new(lane_centre, 71.0));
            let section_at = lane_along / APRON_SECTION + lane_seed.x;
            let section = apron_cell_hash(DVec2::new(section_at.floor(), lane_centre * 0.37 + 5.0));
            let section_edge = (0.5 - (fract(section_at) - 0.5).abs()) * APRON_SECTION;
            let section_joint =
                (1.0 - smoothstep(0.01, 0.05 + footprint, section_edge)) * step(0.35, section.z);
            let centre_joint = (1.0 - smoothstep(0.015, 0.05, across.abs())) * step(0.5, section.x);
            let base =
                hex(ASPHALT_COLOR) * mix(0.9, 1.06, grain_luma * 0.5) * mix(0.96, 1.04, section.y);
            let mut color = base
                * (1.0
                    + aggregate
                        * mix(
                            0.55,
                            0.85,
                            smoothstep(half - 1.1, half - 0.15, across.abs()),
                        ));
            color = color * (1.0 - centre_joint * 0.45) * (1.0 - section_joint * 0.4);
            let edge_d = half - across.abs();
            let crossing_off = if along_z { offsets.y } else { offsets.x };
            let crossing_half = if along_z { offsets.w } else { offsets.z };
            let open_edge = smoothstep(0.0, 0.25, crossing_off.abs() - crossing_half);
            let gutter =
                (1.0 - smoothstep(APRON_GUTTER - aa, APRON_GUTTER + aa, edge_d)) * open_edge;
            if gutter > 0.0 {
                let slot =
                    1.0 - smoothstep(0.025, 0.025 + aa * 1.5, (edge_d - APRON_GUTTER * 0.6).abs());
                let grate_at = fract(lane_along / APRON_GRATE_PITCH + lane_seed.y)
                    * APRON_GRATE_PITCH
                    - APRON_GRATE_PITCH * 0.5;
                let grate = step(grate_at.abs(), 0.45) * step(edge_d, APRON_GUTTER - 0.04);
                let mut channel = DVec3::new(0.3, 0.29, 0.27)
                    * mix(0.88, 1.06, grain_luma * 0.5 + 0.25)
                    * (1.0 - slot * 0.75);
                channel = mix3(channel, DVec3::new(0.03, 0.03, 0.032), grate);
                color = mix3(color, channel, gutter);
            }
            color
        };
        MACRO.apply(color * wear, p, roughness)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The lit shader's ground variation reaches only flat, rough surfaces: walls and
    /// smooth paint keep their colour, while a lawn's swings between hollows and crests.
    #[test]
    fn the_ground_variation_keeps_to_flat_rough_surfaces() {
        let grass = DVec3::new(0.2, 0.22, 0.08);
        let senda = ground_macro("Neighborhood").expect("the neighbourhood's variation");
        let at = DVec2::new(12.0, -30.0);
        assert_eq!(senda.apply_around(grass, at, 0.0, 1.0), grass);
        assert_eq!(senda.apply_around(grass, at, 1.0, 0.3), grass);
        let lawn: Vec<f64> = (0..40)
            .map(|k| luma(senda.apply_around(grass, DVec2::new(k as f64 * 4.0, 0.0), 1.0, 1.0)))
            .collect();
        let (low, high) = lawn
            .iter()
            .fold((f64::INFINITY, 0.0f64), |(l, h), &v| (l.min(v), h.max(v)));
        assert!(high - low > 0.01 * luma(grass), "flat: {low}..{high}");
        assert!(ground_macro("StressTest").is_none());
    }
}
