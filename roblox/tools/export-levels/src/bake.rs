//! Flattens the original's model trees into vertex-coloured triangle meshes for the
//! Roblox port, which has one colour per vertex and no materials of its own: each
//! vertex takes its material's colour times its own vertex colour, times the
//! material's texture sampled at a mip whose texels match the triangles round it,
//! plus any emission. Named joints (a tank's hull, turret and barrel) split a model
//! into pieces that keep their rest frames, so the port can move them.

use std::collections::HashMap;
use std::path::{Path, PathBuf};

use glam::{DMat3, DMat4, DVec2, DVec3};
use sloppy_core::scene::{Blending, Material, Node, TextureRef, TextureSource, Wrap};
use sloppy_core::sim::model_data::TEAM_COLORS;

/// A baked mesh in some frame, in metres, colours as linear RGB with the grade's hue
/// steps applied (`grade`), once for a colour and the texture it multiplies. Textured triangles
/// keep their UVs (Roblox's: `v` down from the image's top row) and name their image
/// (`images`, 1-based; 0 is untextured), whose texels their colours multiply.
/// The most vertices a chunk holds: an EditableMesh takes at most 60,000
/// (create.roblox.com, `EditableMesh` "Limitations"); this keeps a fifth clear of it.
pub const MAX_VERTICES: usize = 48_000;

#[derive(Clone, Default)]
pub struct Baked {
    pub positions: Vec<DVec3>,
    pub normals: Vec<DVec3>,
    pub colors: Vec<DVec3>,
    pub uvs: Vec<DVec2>,
    pub indices: Vec<u32>,
    /// Per triangle.
    pub textures: Vec<u16>,
    /// Per vertex, the opacity of the see-through ones (the harbor's foam band,
    /// `native::SEE_THROUGH`); vertices past its end are opaque, so the many builders
    /// that never make one leave it empty.
    pub alphas: Vec<f64>,
}

impl Baked {
    pub fn triangle_count(&self) -> usize {
        self.indices.len() / 3
    }

    /// Vertex `i`'s opacity.
    pub fn alpha(&self, i: usize) -> f64 {
        self.alphas.get(i).copied().unwrap_or(1.0)
    }

    /// Records the opacity of the vertex about to be pushed (call before pushing its
    /// position).
    pub fn push_alpha(&mut self, alpha: f64) {
        if alpha < 1.0 || !self.alphas.is_empty() {
            self.alphas.resize(self.positions.len(), 1.0);
            self.alphas.push(alpha);
        }
    }

    pub fn append(&mut self, other: &Baked) {
        let base = self.positions.len() as u32;
        if !other.alphas.is_empty() {
            self.alphas.resize(base as usize, 1.0);
            self.alphas
                .extend((0..other.positions.len()).map(|i| other.alpha(i)));
        }
        self.positions.extend_from_slice(&other.positions);
        self.normals.extend_from_slice(&other.normals);
        self.colors.extend_from_slice(&other.colors);
        self.uvs.extend_from_slice(&other.uvs);
        self.indices.extend(other.indices.iter().map(|i| i + base));
        self.textures.extend_from_slice(&other.textures);
    }

    fn push_vertex(&mut self, from: &Baked, index: u32) -> u32 {
        let i = index as usize;
        self.push_alpha(from.alpha(i));
        self.positions.push(from.positions[i]);
        self.normals.push(from.normals[i]);
        self.colors.push(from.colors[i]);
        self.uvs.push(from.uvs[i]);
        (self.positions.len() - 1) as u32
    }

    /// The triangles whose centroid `keep` accepts, with only the vertices they use.
    pub fn filter(&self, keep: impl Fn(DVec3) -> bool) -> Baked {
        self.select(|_, centroid| keep(centroid))
    }

    /// Triangle `t`'s centroid.
    pub fn centroid(&self, t: usize) -> DVec3 {
        let tri = &self.indices[t * 3..t * 3 + 3];
        (self.positions[tri[0] as usize]
            + self.positions[tri[1] as usize]
            + self.positions[tri[2] as usize])
            / 3.0
    }

    /// The triangles `keep` accepts by index and centroid, with only the vertices they
    /// use.
    pub fn select(&self, keep: impl Fn(usize, DVec3) -> bool) -> Baked {
        let mut out = Baked::default();
        let mut remap: HashMap<u32, u32> = HashMap::new();
        for (t, tri) in self.indices.as_chunks::<3>().0.iter().enumerate() {
            if !keep(t, self.centroid(t)) {
                continue;
            }
            for &index in tri {
                let mapped = match remap.get(&index) {
                    Some(&mapped) => mapped,
                    None => {
                        let mapped = out.push_vertex(self, index);
                        remap.insert(index, mapped);
                        mapped
                    }
                };
                out.indices.push(mapped);
            }
            out.textures.push(self.textures[t]);
        }
        out
    }

    /// Splits into meshes of one texture each, of at most `max_triangles` triangles and
    /// [`MAX_VERTICES`] vertices, in index order within a texture (the order builders
    /// emit parts, so chunks stay compact).
    pub fn chunks(&self, max_triangles: usize) -> Vec<Baked> {
        let mut textures: Vec<u16> = Vec::new();
        for &texture in &self.textures {
            if !textures.contains(&texture) {
                textures.push(texture);
            }
        }
        let mut out = Vec::new();
        for texture in textures {
            let mut current = Baked::default();
            let mut remap: HashMap<u32, u32> = HashMap::new();
            for (t, tri) in self.indices.as_chunks::<3>().0.iter().enumerate() {
                if self.textures[t] != texture {
                    continue;
                }
                if current.triangle_count() >= max_triangles
                    || current.positions.len() + 3 > MAX_VERTICES
                {
                    out.push(std::mem::take(&mut current));
                    remap.clear();
                }
                for &index in tri {
                    let mapped = match remap.get(&index) {
                        Some(&mapped) => mapped,
                        None => {
                            let mapped = current.push_vertex(self, index);
                            remap.insert(index, mapped);
                            mapped
                        }
                    };
                    current.indices.push(mapped);
                }
                current.textures.push(texture);
            }
            if !current.indices.is_empty() {
                out.push(current);
            }
        }
        out
    }
}

pub fn srgb_to_linear(c: f64) -> f64 {
    if c <= 0.04045 {
        c / 12.92
    } else {
        ((c + 0.055) / 1.055).powf(2.4)
    }
}

pub fn linear_to_srgb(c: f64) -> f64 {
    let c = c.max(0.0);
    if c <= 0.0031308 {
        c * 12.92
    } else {
        1.055 * c.powf(1.0 / 2.4) - 0.055
    }
}

/// The original's vehicle paint shader (`vehicle_paint.wgsl`) paints its team colour
/// itself from the material's params and the vertex data `tank_surfaces.rs` writes
/// (the blue channel codes paint or trim and a value, plus 1 for markings and 2 for
/// lamp lenses); the bake paints the same clean colour into the vertices.
enum PaintMode {
    Paint { paint: DVec3, trim: DVec3 },
    Flat(DVec3),
}

const MARKING_WHITE: u32 = 0xdce7ee;
/// The water's colour from overhead: its scatter colour under the sky's reflection.
/// Calibrated in a playtest so the lit creek samples like the original's (#2b4759 on
/// the Village gameplay camera); the earlier 0x3c5866 rendered a greener #314948.
const CREEK_WATER: u32 = 0x34567d;
/// The harbor's open basin, 15 m off a quay (`harbor_water.rs` shades the rest from
/// it). Calibrated against the original's basin: 0x224d6e under Look.luau's low-sun
/// calibration rendered (7,71,109) where the original's open water reads (22,88,125)
/// and its lee (13,60,83), so it is lifted toward teal by about 15%.
const HARBOR_WATER: u32 = 0x325e7e;
const LAMP_LENS: u32 = 0xe8dcc0;
/// The paint shader's dark link steel for track belts.
const BELT_STEEL: u32 = 0x3b3934;
/// `tank_surfaces.rs` `VALUE_RANGE`.
pub const VALUE_RANGE: f64 = 1.45;

/// Whether `material` is the village creek's water: the water effect whose mirror
/// plane (its one param) lies at the creek's height (`village_landscape::CREEK_HEIGHT`,
/// -2.65), not the harbor's.
fn creek_water(material: &Material) -> bool {
    matches!(&material.effect, sloppy_core::scene::Effect::Custom { name, params }
        if *name == "water" && params.first().is_some_and(|height| *height < -2.4))
}

/// The harbor's basin: water that is not the creek (vehicle paint is flat too).
fn harbor_water(material: &Material) -> bool {
    matches!(&material.effect, sloppy_core::scene::Effect::Custom { name, .. } if *name == "water")
        && !creek_water(material)
}

/// Whether the port fills the water with Roblox terrain (`water.rs`, the server's
/// `TerrainWater`) instead of baking the water surfaces into the scenery: the creek
/// then bakes nothing and the harbor only its foam along the quays, piers and hulls
/// (`harbor_water::bake_foam`), a see-through band over the terrain water.
const TERRAIN_WATER: bool = true;

fn paint_mode(material: &Material) -> Option<PaintMode> {
    let sloppy_core::scene::Effect::Custom { name, params } = &material.effect else {
        return None;
    };
    if *name == "water" {
        // The water pass mirrors the sky over a depth-tinted scatter colour
        // (`water.wgsl`, `WaterSettings`); seen from the overhead camera the creek
        // reads as the sky's blue over its deep green, the harbor basin darker.
        return Some(PaintMode::Flat(hex_linear(if creek_water(material) {
            CREEK_WATER
        } else {
            HARBOR_WATER
        })));
    }
    if *name != sloppy_core::models::VEHICLE_PAINT_EFFECT || params.len() < 16 {
        return None;
    }
    let rgb = |at: usize| {
        DVec3::new(
            params[at] as f64,
            params[at + 1] as f64,
            params[at + 2] as f64,
        )
    };
    match params[15] as i32 {
        1 => Some(PaintMode::Paint {
            paint: round_paint(rgb(0)),
            trim: rgb(4),
        }),
        2 => Some(PaintMode::Flat(rgb(0))),
        3 => Some(PaintMode::Flat(hex_linear(BELT_STEEL))),
        _ => None,
    }
}

/// In a round the original keeps this share of team paint's saturation
/// (vehicle_paint.wgsl VEHICLE_ROUND_SATURATION) ...
const VEHICLE_ROUND_SATURATION: f64 = 0.88;
/// ... and its fill light, ACES shoulder and dust film take more: measured against
/// the original's frames, a hull's sunlit blue keeps about this share of the
/// saturation the port's lighting would give the raw paint.
const PAINT_LIGHTING_SATURATION: f64 = 0.8;

/// Team paint as the original's round shows it: less saturated than its swatch.
fn round_paint(paint: DVec3) -> DVec3 {
    let luma = paint.dot(DVec3::new(0.2126, 0.7152, 0.0722));
    let keep = VEHICLE_ROUND_SATURATION * PAINT_LIGHTING_SATURATION;
    DVec3::splat(luma) + (paint - DVec3::splat(luma)) * keep
}

impl PaintMode {
    fn color(&self, vertex: Option<&[f32; 3]>) -> Option<DVec3> {
        match self {
            PaintMode::Flat(color) => Some(*color),
            PaintMode::Paint { paint, trim } => {
                let code = vertex?[2] as f64;
                if code >= 2.0 {
                    return Some(hex_linear(LAMP_LENS));
                }
                if code >= 1.0 {
                    return Some(hex_linear(MARKING_WHITE));
                }
                let is_paint = code >= 0.5;
                let fraction = if is_paint { code - 0.5 } else { code };
                let value = fraction * 2.0 * VALUE_RANGE;
                Some(if is_paint { *paint } else { *trim } * value)
            }
        }
    }
}

fn hex_linear(hex: u32) -> DVec3 {
    DVec3::new(
        srgb_to_linear(((hex >> 16) & 255) as f64 / 255.0),
        srgb_to_linear(((hex >> 8) & 255) as f64 / 255.0),
        srgb_to_linear((hex & 255) as f64 / 255.0),
    )
}

/// A texture as linear RGBA mips, level 0 the file itself.
struct Texture {
    levels: Vec<(usize, usize, Vec<[f32; 4]>)>,
}

impl Texture {
    fn load(path: &Path) -> Option<Texture> {
        let image = image::open(path).ok()?.to_rgba8();
        let (w, h) = (image.width() as usize, image.height() as usize);
        Some(Texture::from_rgba8(w, h, image.as_raw()))
    }

    /// The canvas the original draws in the browser for `key` (signs, liveries),
    /// drawn as the desktop app does. Its clear texels take the mean colour of its
    /// ink, so the mips fade the ink's edges out rather than darkening them.
    fn canvas(key: &str) -> Option<Texture> {
        let canvas = sloppy_core::models::effects_scenery::canvas_texture(key)?;
        let image = sloppy_render::presentation::generated::native::draw_canvas(&canvas)
            .inspect_err(|error| eprintln!("canvas {key}: {error}"))
            .ok()?;
        let mut pixels = image.pixels.to_vec();
        let mut ink = [0u64; 4];
        for pixel in pixels.as_chunks::<4>().0.iter().filter(|p| p[3] > 0) {
            for c in 0..3 {
                ink[c] += u64::from(pixel[c]) * u64::from(pixel[3]);
            }
            ink[3] += u64::from(pixel[3]);
        }
        if ink[3] > 0 {
            let mean = [0, 1, 2].map(|c| (ink[c] / ink[3]) as u8);
            for pixel in pixels
                .as_chunks_mut::<4>()
                .0
                .iter_mut()
                .filter(|p| p[3] == 0)
            {
                pixel[..3].copy_from_slice(&mean);
            }
        }
        Some(Texture::from_rgba8(
            image.width() as usize,
            image.height() as usize,
            &pixels,
        ))
    }

    /// From sRGB RGBA8 rows, top first.
    fn from_rgba8(w: usize, h: usize, bytes: &[u8]) -> Texture {
        let mut base = Vec::with_capacity(w * h);
        for &[r, g, b, a] in bytes.as_chunks::<4>().0 {
            base.push([
                srgb_to_linear(r as f64 / 255.0) as f32,
                srgb_to_linear(g as f64 / 255.0) as f32,
                srgb_to_linear(b as f64 / 255.0) as f32,
                a as f32 / 255.0,
            ]);
        }
        let mut levels = vec![(w, h, base)];
        loop {
            let (w, h, pixels) = levels.last().unwrap();
            if *w == 1 && *h == 1 {
                break;
            }
            let (nw, nh) = ((*w / 2).max(1), (*h / 2).max(1));
            let mut next = vec![[0.0f32; 4]; nw * nh];
            for y in 0..nh {
                for x in 0..nw {
                    let mut sum = [0.0f32; 4];
                    for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                        let sx = (x * 2 + dx).min(w - 1);
                        let sy = (y * 2 + dy).min(h - 1);
                        let p = pixels[sy * w + sx];
                        for c in 0..4 {
                            sum[c] += p[c] / 4.0;
                        }
                    }
                    next[y * nw + x] = sum;
                }
            }
            levels.push((nw, nh, next));
        }
        Texture { levels }
    }

    /// The texture's colour round `uv` for grading what multiplies it: its mip at most
    /// `GRADE_MIP_SIZE` texels a side (the tree atlas's surfaces one texel a column).
    fn broad_color(&self, uv: DVec2, wrap: Wrap, flip_y: bool) -> DVec3 {
        let level = self
            .levels
            .iter()
            .position(|(w, h, _)| *w.max(h) <= GRADE_MIP_SIZE)
            .unwrap_or(self.levels.len() - 1);
        let texel = self.sample(uv, level, wrap, flip_y);
        DVec3::new(texel[0] as f64, texel[1] as f64, texel[2] as f64)
    }

    /// Nearest texel of `level` at `uv`, wrapped like the material samples it (v up, as
    /// flipY images are).
    fn sample(&self, uv: DVec2, level: usize, wrap: Wrap, flip_y: bool) -> [f32; 4] {
        let (w, h, pixels) = &self.levels[level.min(self.levels.len() - 1)];
        let wrap_coord = |t: f64| match wrap {
            Wrap::Clamp => t.clamp(0.0, 1.0),
            Wrap::Repeat => t.rem_euclid(1.0),
            Wrap::Mirror => {
                let m = t.rem_euclid(2.0);
                if m > 1.0 { 2.0 - m } else { m }
            }
        };
        let u = wrap_coord(uv.x);
        let mut v = wrap_coord(uv.y);
        if flip_y {
            v = 1.0 - v;
        }
        let x = ((u * *w as f64) as usize).min(w - 1);
        let y = ((v * *h as f64) as usize).min(h - 1);
        pixels[y * w + x]
    }
}

/// The longest side of the mip whose colour stands for a texture's under a vertex when
/// grading the vertex's colour (`grade::hues_over`).
const GRADE_MIP_SIZE: usize = 8;

/// A texture the port ships (`Meshes/Images`): sRGB bytes, rows from the top, RGB or
/// RGBA when it cuts out.
#[derive(Clone)]
pub struct Image {
    pub width: usize,
    pub height: usize,
    pub channels: usize,
    pub pixels: Vec<u8>,
}

/// The longest side a shipped texture keeps: the gameplay camera sees most surfaces
/// from 30 metres or more, where a larger image only costs download and memory.
const IMAGE_SIZE: usize = 256;

/// Every image meshes name, by file and colour space, across all the groups one
/// export writes: their ids are shared.
static IMAGES: std::sync::Mutex<Vec<(String, bool, Image)>> = std::sync::Mutex::new(Vec::new());

/// The images registered so far, in id order, each with a name that stays the same
/// across exports (its file and colour space, or its map's ground tile), which the
/// uploaded copies (`roblox/assets/images.json`) are known by.
pub fn images() -> Vec<(String, Image)> {
    IMAGES
        .lock()
        .unwrap()
        .iter()
        .map(|(key, srgb, image)| (image_name(key, *srgb), image.clone()))
        .collect()
}

/// `key` (a texture's path, `#opaque` for a cut-out's opaque copy, or `ground:<map>:<n>`)
/// as a file name: its extension dropped, every other character but letters and digits
/// an underscore, and `_linear` for a data texture.
fn image_name(key: &str, srgb: bool) -> String {
    let (path, twin) = key.split_once('#').unwrap_or((key, ""));
    let stem = match path.rsplit_once('.') {
        Some((stem, extension)) if !extension.contains('/') => stem,
        _ => path,
    };
    let mut name: String = stem
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() { c } else { '_' })
        .collect();
    if !twin.is_empty() {
        name.push('_');
        name.push_str(twin);
    }
    if !srgb {
        name.push_str("_linear");
    }
    name
}

/// The least alpha whose texel keeps its own colour when a cut-out bleeds (`bleed`):
/// the texels a card shows.
const BLEED_SOURCE_ALPHA: u8 = 128;

/// Spreads a cut-out image's (RGBA) shown colours into its transparent texels, ring by
/// ring: each texel next to a coloured one takes their mean, until every texel has one.
/// Alpha stays as it is. Filtering and mipmapping mix a transparent texel's colour
/// into its shown neighbours, and Roblox compresses and mipmaps an uploaded image:
/// left black or grey, those texels drew the tree leaf atlas blue-grey.
pub fn bleed(pixels: &mut [u8], width: usize, height: usize) {
    let mut known: Vec<bool> = pixels
        .as_chunks::<4>()
        .0
        .iter()
        .map(|texel| texel[3] >= BLEED_SOURCE_ALPHA)
        .collect();
    if !known.contains(&true) {
        return;
    }
    let mut ring = Vec::new();
    loop {
        ring.clear();
        for y in 0..height {
            for x in 0..width {
                if known[y * width + x] {
                    continue;
                }
                let (mut sum, mut count) = ([0u32; 3], 0u32);
                for ny in y.saturating_sub(1)..(y + 2).min(height) {
                    for nx in x.saturating_sub(1)..(x + 2).min(width) {
                        let n = ny * width + nx;
                        if known[n] {
                            for (total, &c) in sum.iter_mut().zip(&pixels[n * 4..n * 4 + 3]) {
                                *total += c as u32;
                            }
                            count += 1;
                        }
                    }
                }
                if count > 0 {
                    ring.push((y * width + x, sum.map(|c| ((c + count / 2) / count) as u8)));
                }
            }
        }
        if ring.is_empty() {
            return;
        }
        for &(i, color) in &ring {
            pixels[i * 4..i * 4 + 3].copy_from_slice(&color);
            known[i] = true;
        }
    }
}

/// The share of its saturation team paint (`TEAM_COLORS`: spawn pads, flags, markings)
/// gives up. The original's filmic curve calms the pure team colours; Roblox's tone
/// mapper kept them neon (a blue pad #05a8fa against the original's #4490e2), and the
/// theme's saturation boost then pushed them further. A quarter toward grey puts the
/// blue at about #488be9.
const TEAM_PAINT_CALM: f64 = 0.25;

fn calm_team_paint(color: DVec3) -> DVec3 {
    let grey = DVec3::splat(color.dot(DVec3::new(0.2126, 0.7152, 0.0722)));
    color + (grey - color) * TEAM_PAINT_CALM
}

/// One ground image's square over world X/Z (row 0 at its northern, -Z edge).
pub struct GroundTile {
    pub min_x: f64,
    pub min_z: f64,
    pub size: f64,
    pub image: u16,
    /// The image's mean linear colour before the grade, for grading what tints it.
    pub mean: DVec3,
    /// The image carries the meshes' vertex colours (`GroundImage::tinted`).
    pub tinted: bool,
    /// Drawn with Roblox materials (`native::native_ground_tile`): its image is not
    /// shipped, only sampled into vertex colours, and `image` is 0.
    pub native: bool,
    /// Pixels per side, and the image before the grade (sRGB RGB8), for what stands
    /// on the ground and takes its colour.
    pub pixels: usize,
    pub ungraded: Vec<u8>,
}

impl GroundTile {
    /// Where (`x`, `z`) samples the tile's image, kept half a texel inside it. Roblox
    /// repeats a texture, so its filter at an edge texel blends in the opposite edge, and
    /// a triangle whose centroid picked this tile may reach past it: unclamped, the
    /// seams between the village arena's tiles drew as thin green lines across the field.
    fn uv(&self, x: f64, z: f64) -> DVec2 {
        let inset = 0.5 / self.pixels.max(1) as f64;
        DVec2::new((x - self.min_x) / self.size, (z - self.min_z) / self.size)
            .clamp(DVec2::splat(inset), DVec2::splat(1.0 - inset))
    }

    fn contains(&self, x: f64, z: f64) -> bool {
        x >= self.min_x
            && x < self.min_x + self.size
            && z >= self.min_z
            && z < self.min_z + self.size
    }

    /// The ground's mean linear colour, before the grade, over the square `reach`
    /// metres either side of (`x`, `z`).
    pub(crate) fn mean_around(&self, x: f64, z: f64, reach: f64) -> DVec3 {
        let texel = self.size / self.pixels as f64;
        let at = |v: f64, min: f64| ((v - min) / texel).floor() as i64;
        let (col, row) = (at(x, self.min_x), at(z, self.min_z));
        let span = (reach / texel).round().max(0.0) as i64;
        let last = self.pixels as i64 - 1;
        let mut sum = DVec3::ZERO;
        let mut count = 0.0f64;
        for r in (row - span).max(0)..=(row + span).min(last) {
            for c in (col - span).max(0)..=(col + span).min(last) {
                let i = (r as usize * self.pixels + c as usize) * 3;
                let p = &self.ungraded[i..i + 3];
                sum += DVec3::new(
                    srgb_to_linear(p[0] as f64 / 255.0),
                    srgb_to_linear(p[1] as f64 / 255.0),
                    srgb_to_linear(p[2] as f64 / 255.0),
                );
                count += 1.0;
            }
        }
        sum / count.max(1.0)
    }
}

/// Whether `material` is the village meadow's tufts: the meadow effect reading the
/// ground's bake rather than painting the ground (`village_vegetation`).
fn is_tuft(material: &Material) -> bool {
    matches!(&material.effect, sloppy_core::scene::Effect::Custom { name, .. }
        if *name == sloppy_core::models::effects_scenery::MEADOW_SWAY)
        && material
            .extra_textures
            .iter()
            .any(|(key, _)| *key == "bake")
        && !material
            .extra_textures
            .iter()
            .any(|(key, _)| *key == "plan")
}

/// How far round a tuft its meadow colour is gathered, metres: `vg_tuft_surface`
/// samples the bake's grass page at level 2, 1 m texels over the arena.
const TUFT_MEADOW_REACH: f64 = 1.0;

/// Where a cut-out image is opaque, so triangles sampling only its opaque texels (the
/// tree atlas's bark, birch and cut-wood columns) take an RGB copy of it: Roblox draws
/// those as opaque parts, sorted, shadowed and casting shadows like any solid, and
/// only the foliage cards as cut-outs.
struct Opacity {
    width: usize,
    height: usize,
    /// Summed-area table of texels below full alpha, `(width + 1) × (height + 1)`.
    clear: Vec<u32>,
    /// The opaque copy's id once registered.
    twin: u16,
}

/// The least alpha (of 255) a texel needs to count as opaque.
const OPAQUE_ALPHA: u8 = 250;

/// A square RGB8 image at half its size, each pixel the mean of four.
/// Applies the grade's hue steps (`grade::hues`) to sRGB RGB8 pixels in place.
fn grade_srgb(rgb: &mut [u8]) {
    let decode = |b: u8| srgb_to_linear(b as f64 / 255.0);
    let encode = |v: f64| (linear_to_srgb(v).clamp(0.0, 1.0) * 255.0).round() as u8;
    for p in rgb.as_chunks_mut::<3>().0 {
        let graded = crate::grade::hues(DVec3::new(decode(p[0]), decode(p[1]), decode(p[2])));
        p.copy_from_slice(&[encode(graded.x), encode(graded.y), encode(graded.z)]);
    }
}

/// The coarsest texel (metres) a ground image is halved to: the village bake's over
/// its arena (`meadow_bake.wgsl`, 128 m on a 512-texel page).
const MAX_HALVED_TEXEL: f64 = 0.25;

/// How far round a far vertex the ground image's colour is gathered when hazing it
/// (`haze`), metres: about the spacing of the valley mesh's vertices.
const GROUND_MEAN_REACH: f64 = 4.0;

fn halve(pixels: usize, rgb: &[u8]) -> (usize, Vec<u8>) {
    let half = pixels / 2;
    let mut out = Vec::with_capacity(half * half * 3);
    for row in 0..half {
        for col in 0..half {
            for c in 0..3 {
                let at = |r: usize, k: usize| rgb[(r * pixels + k) * 3 + c] as u32;
                let sum = at(row * 2, col * 2)
                    + at(row * 2, col * 2 + 1)
                    + at(row * 2 + 1, col * 2)
                    + at(row * 2 + 1, col * 2 + 1);
                out.push(((sum + 2) / 4) as u8);
            }
        }
    }
    (half, out)
}

/// Whether `material` is a map's ground, which the original paints in its ground
/// shaders (the village meadow with its plan, the harbor apron, the quarry soil) and
/// the port draws from the ground images.
fn is_ground(material: &Material) -> bool {
    let sloppy_core::scene::Effect::Custom { name, params } = &material.effect else {
        return false;
    };
    match *name {
        "meadow-sway" => material
            .extra_textures
            .iter()
            .any(|(key, _)| *key == "plan"),
        // Only the apron's concrete and lanes (`ApronMode` 0-2); its paint, quay walls,
        // pads and parapet keep their own colours.
        "harbor-apron" => params.first().is_some_and(|mode| *mode <= 2.0),
        "quarry-soil" => true,
        _ => false,
    }
}

/// Whether `material` is the harbor's lane and bay paint (`ApronMode::Marking`):
/// transparent and without depth writes in the original only so its chips blend
/// away, so the port draws it as the opaque strips it mostly is.
fn apron_marking(material: &Material) -> bool {
    matches!(&material.effect, sloppy_core::scene::Effect::Custom { name, params }
        if *name == "harbor-apron" && params.first() == Some(&3.0))
}

/// The harbor apron effect's mode (`ApronMode`, its one param) for `material`.
fn apron_mode(material: &Material) -> Option<f32> {
    match &material.effect {
        sloppy_core::scene::Effect::Custom { name, params } if *name == "harbor-apron" => {
            params.first().copied()
        }
        _ => None,
    }
}

/// How far (metres) past an image's edge a triangle must reach to be cut there.
const GROUND_CUT_EPSILON: f64 = 1e-6;

/// `ApronMode::Pad` and `ApronMode::Parapet`.
const APRON_PAD: f32 = 8.0;
const APRON_PARAPET: f32 = 11.0;

/// The quarry's sandstone (`sandstone.wgsl`), coloured by `crate::sandstone`.
fn is_sandstone(material: &Material) -> bool {
    matches!(&material.effect, sloppy_core::scene::Effect::Custom { name, .. } if *name == "sandstone")
}

/// The soil a sandstone vertex off every ground image stands on (linear), and how far
/// round a vertex the ground image's soil is gathered.
const SANDSTONE_SOIL: DVec3 = DVec3::new(0.42, 0.2, 0.1);
const SANDSTONE_SOIL_REACH: f64 = 1.0;

/// Whether a ground material's colour is already in the ground image: the harbor
/// apron's shader multiplies its concrete or asphalt colour in itself
/// (`harbor_apron.wgsl`), and so does the image's bake, so the vertices stay white
/// rather than darkening it twice (which left the lanes black).
fn ground_holds_color(material: &Material) -> bool {
    matches!(&material.effect, sloppy_core::scene::Effect::Custom { name, .. } if *name == "harbor-apron")
}

pub struct Baker {
    public: PathBuf,
    textures: HashMap<&'static str, Option<Texture>>,
    /// Drop drawables that only make sense with the original's shaders: transparent
    /// cards, additive glows, decals. Opaque geometry only.
    pub skip_translucent: bool,
    /// The instance data's `xy` for the `pickup-face` effect: where the kind's atlas
    /// tile lies from the first one (`pickup_tile_offset`).
    pub pickup_tile: [f32; 2],
    /// Ship texture maps as images that textured triangles sample, rather than
    /// sampling them into vertex colours.
    pub textured: bool,
    /// The current map's ground images, arena tiles before wider ones.
    pub ground: Vec<GroundTile>,
    /// The current map's ground variation (`ground::ground_macro`), which the
    /// original's lit shader gives every flat, rough surface; the ground images carry
    /// it already, so it colours only the vertex-coloured surfaces.
    ground_macro: Option<crate::ground::GroundMacro>,
    /// Cut-out images by id, with where they are opaque.
    opacity: HashMap<u16, Opacity>,
    /// The vehicle paint's wear tiles by file.
    paint_tiles: HashMap<&'static str, Option<std::sync::Arc<crate::paint::Tile>>>,
}

/// `tank_surfaces.rs` `PAINT_WEAR_TILE`: the key of the vehicle paint's wear tile
/// among its material's extra textures.
const PAINT_WEAR_TILE: &str = "wear";

fn smoothstep(edge0: f64, edge1: f64, x: f64) -> f64 {
    let t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

/// `water.wgsl`'s creek branch: `shore`, metres in from the ribbon's edge, is
/// `(1 - |2 uv.x - 1|)` times this.
const CREEK_SHORE_SPAN: f64 = 6.5;
/// The creek's foam colour there, mixed in at half the foam's strength.
const CREEK_FOAM: DVec3 = DVec3::new(0.54, 0.67, 0.61);
/// The original's creek as its gameplay camera shows it, which `CREEK_WATER` was
/// calibrated against: the foam takes the same step per channel from the original's
/// colour to the port's.
const CREEK_SEEN: u32 = 0x2b4759;
/// Shore distances (metres) the ribbon is cut along, so its vertex colours carry the
/// wash's ramp from the bank (it fades out between 0.12 and 0.85 m, plus the swell).
const CREEK_FOAM_CUTS: [f64; 4] = [0.15, 0.4, 0.65, 0.95];

/// The creek's wash `shore` metres from the ribbon's edge (`water.wgsl`:
/// `1 - smoothstep(0.12, 0.85, shore + sin(t * 1.8 + ..) * 0.18)`), averaged over the
/// swell's phase.
fn creek_wash(shore: f64) -> f64 {
    const PHASES: usize = 16;
    let sum: f64 = (0..PHASES)
        .map(|k| {
            let swell = (std::f64::consts::TAU * (k as f64 + 0.5) / PHASES as f64).sin() * 0.18;
            1.0 - smoothstep(0.12, 0.85, shore + swell)
        })
        .sum();
    sum / PHASES as f64
}

/// The creek's ribbon in the flat `water` colour with the original's foam along its
/// banks: each triangle cut along the ribbon at `CREEK_FOAM_CUTS` and coloured by its
/// wash times `breakup`, the share of the water its lace covers.
fn bake_creek(
    mesh: &sloppy_core::geometry::Mesh,
    indices: &[u32],
    positions: &[DVec3],
    mirrored: bool,
    water: DVec3,
    breakup: f64,
    out: &mut Baked,
) {
    let foam_color =
        (CREEK_FOAM * hex_linear(CREEK_WATER) / hex_linear(CREEK_SEEN)).min(DVec3::ONE);
    for tri in indices.as_chunks::<3>().0 {
        let corners = [tri[0], tri[1], tri[2]].map(|i| {
            let i = i as usize;
            crate::paint::Corner {
                position: positions[i],
                normal: DVec3::Y,
                uv: DVec2::new(mesh.uvs[i][0] as f64, mesh.uvs[i][1] as f64),
                channels: DVec3::ZERO,
                alpha: 0.0,
            }
        });
        let mut pieces = vec![corners];
        for shore in CREEK_FOAM_CUTS {
            let across = shore / (2.0 * CREEK_SHORE_SPAN);
            for level in [across, 1.0 - across] {
                let mut next = Vec::with_capacity(pieces.len() + 2);
                for piece in pieces {
                    crate::paint::cut(piece, piece.map(|c| c.uv.x), level, &mut next);
                }
                pieces = next;
            }
        }
        for piece in pieces {
            let [a, b, c] = piece.map(|corner| corner.position);
            let mut normal = (b - a).cross(c - a).normalize_or_zero();
            if mirrored {
                normal = -normal;
            }
            let start = out.positions.len() as u32;
            let order = if mirrored { [0, 2, 1] } else { [0, 1, 2] };
            for k in order {
                let corner = piece[k];
                let shore = (1.0 - (corner.uv.x * 2.0 - 1.0).abs()) * CREEK_SHORE_SPAN;
                let foam = creek_wash(shore) * breakup * 0.5;
                out.positions.push(corner.position);
                out.normals.push(normal);
                out.colors
                    .push(crate::grade::hues(water.lerp(foam_color, foam)));
                out.uvs.push(DVec2::ZERO);
            }
            out.indices.extend([start, start + 1, start + 2]);
            out.textures.push(0);
        }
    }
}

/// Adds back faces for the triangles from `first_index` on: Roblox culls them, where
/// the original draws double-sided materials from both sides. They share the front's
/// vertices; their lighting uses the front normal, which reads as a darker inside,
/// close enough for leaves and cloth.
/// The id of the hazard paint's stripe tile (`harbor_surfaces::hazard_stripes`),
/// registering it the first time.
fn hazard_image() -> u16 {
    const KEY: &str = "generated:hazard-stripes";
    let mut images = IMAGES.lock().unwrap();
    if let Some(index) = images.iter().position(|(key, _, _)| key == KEY) {
        return index as u16 + 1;
    }
    images.push((
        KEY.to_string(),
        true,
        crate::harbor_surfaces::hazard_stripes(),
    ));
    images.len() as u16
}

fn add_back_faces(out: &mut Baked, first_index: usize) {
    let back: Vec<u32> = out.indices[first_index..]
        .as_chunks::<3>()
        .0
        .iter()
        .flat_map(|t| [t[0], t[2], t[1]])
        .collect();
    out.indices.extend(back);
    out.textures.extend_from_within(first_index / 3..);
}

impl Baker {
    pub fn new(public: PathBuf) -> Baker {
        Baker {
            public,
            textures: HashMap::new(),
            skip_translucent: true,
            pickup_tile: [0.0, 0.0],
            textured: true,
            ground: Vec::new(),
            ground_macro: None,
            opacity: HashMap::new(),
            paint_tiles: HashMap::new(),
        }
    }

    /// A file under `public/`, or a canvas the original draws in the browser (keyed
    /// by its generated key, which no file path matches).
    fn texture(&mut self, reference: &TextureRef) -> Option<&Texture> {
        let public = &self.public;
        match reference.source {
            TextureSource::File(path) => self
                .textures
                .entry(path)
                .or_insert_with(|| Texture::load(&public.join(path))),
            TextureSource::Generated(key) => self
                .textures
                .entry(key)
                .or_insert_with(|| Texture::canvas(key)),
        }
        .as_ref()
    }

    /// The id of `reference`'s image (registering it), or 0 if it has none.
    fn image(&mut self, reference: &TextureRef) -> u16 {
        let path = match reference.source {
            TextureSource::File(path) => path.to_string(),
            TextureSource::Generated(key) => format!("generated:{key}"),
        };
        let path = path.as_str();
        let srgb = reference.srgb;
        let known = IMAGES
            .lock()
            .unwrap()
            .iter()
            .position(|(p, s, _)| p == path && *s == srgb);
        if let Some(index) = known {
            let id = index as u16 + 1;
            if !self.opacity.contains_key(&id) && IMAGES.lock().unwrap()[index].2.channels == 4 {
                self.note_opacity(id);
            }
            return id;
        }
        let Some(texture) = self.texture(reference) else {
            return 0;
        };
        let (width, height, pixels) = texture
            .levels
            .iter()
            .find(|(w, h, _)| *w.max(h) <= IMAGE_SIZE)
            .unwrap_or(texture.levels.last().unwrap());
        // The loader decoded sRGB to linear; a data texture's raw values are what the
        // original shades with as linear colour.
        let encode = |c: f32| {
            let c = c as f64;
            let srgb_value = if srgb {
                linear_to_srgb(c)
            } else {
                linear_to_srgb(linear_to_srgb(c))
            };
            (srgb_value.clamp(0.0, 1.0) * 255.0).round() as u8
        };
        let cuts_out = pixels.iter().any(|p| p[3] < 0.98);
        let channels = if cuts_out { 4 } else { 3 };
        let mut bytes = Vec::with_capacity(width * height * channels);
        for p in pixels {
            let p = if srgb {
                let graded = crate::grade::hues(DVec3::new(p[0] as f64, p[1] as f64, p[2] as f64));
                [graded.x as f32, graded.y as f32, graded.z as f32, p[3]]
            } else {
                *p
            };
            bytes.extend([encode(p[0]), encode(p[1]), encode(p[2])]);
            if cuts_out {
                bytes.push((p[3].clamp(0.0, 1.0) * 255.0).round() as u8);
            }
        }
        if cuts_out {
            bleed(&mut bytes, *width, *height);
        }
        let image = Image {
            width: *width,
            height: *height,
            channels,
            pixels: bytes,
        };
        let mut images = IMAGES.lock().unwrap();
        images.push((path.to_string(), srgb, image));
        let id = images.len() as u16;
        drop(images);
        if cuts_out {
            self.note_opacity(id);
        }
        id
    }

    /// Records where cut-out image `id` is opaque, finding a twin another baker of
    /// this export registered.
    fn note_opacity(&mut self, id: u16) {
        let images = IMAGES.lock().unwrap();
        let (path, srgb, image) = &images[id as usize - 1];
        let (w, h) = (image.width, image.height);
        let mut clear = vec![0u32; (w + 1) * (h + 1)];
        for y in 0..h {
            for x in 0..w {
                let below = (image.pixels[(y * w + x) * 4 + 3] < OPAQUE_ALPHA) as u32;
                clear[(y + 1) * (w + 1) + x + 1] =
                    below + clear[y * (w + 1) + x + 1] + clear[(y + 1) * (w + 1) + x]
                        - clear[y * (w + 1) + x];
            }
        }
        let twin_key = format!("{path}#opaque");
        let twin = images
            .iter()
            .position(|(p, s, _)| *p == twin_key && s == srgb)
            .map_or(0, |index| index as u16 + 1);
        drop(images);
        self.opacity.insert(
            id,
            Opacity {
                width: w,
                height: h,
                clear,
                twin,
            },
        );
    }

    /// The image a triangle sampling `image` at `uvs` (Roblox's) takes: the opaque
    /// copy of a cut-out image when every texel under it is opaque, else `image`.
    fn triangle_image(&mut self, image: u16, uvs: [DVec2; 3]) -> u16 {
        let Some(opacity) = self.opacity.get(&image) else {
            return image;
        };
        let lo = uvs[0].min(uvs[1]).min(uvs[2]);
        let hi = uvs[0].max(uvs[1]).max(uvs[2]);
        if lo.x < 0.0 || lo.y < 0.0 || hi.x > 1.0 || hi.y > 1.0 {
            return image;
        }
        let (w, h) = (opacity.width, opacity.height);
        // Every texel the triangle's box touches, and the next one round it, which
        // filtering reaches.
        let x0 = ((lo.x * w as f64).floor() as usize).saturating_sub(1);
        let y0 = ((lo.y * h as f64).floor() as usize).saturating_sub(1);
        let x1 = ((hi.x * w as f64).ceil() as usize + 1).min(w);
        let y1 = ((hi.y * h as f64).ceil() as usize + 1).min(h);
        let at = |x: usize, y: usize| opacity.clear[y * (w + 1) + x];
        if at(x1, y1) + at(x0, y0) - at(x0, y1) - at(x1, y0) != 0 {
            return image;
        }
        if opacity.twin != 0 {
            return opacity.twin;
        }
        let mut images = IMAGES.lock().unwrap();
        let (path, srgb, source) = &images[image as usize - 1];
        let mut pixels = Vec::with_capacity(source.width * source.height * 3);
        for texel in source.pixels.as_chunks::<4>().0 {
            pixels.extend_from_slice(&texel[..3]);
        }
        let twin = Image {
            width: source.width,
            height: source.height,
            channels: 3,
            pixels,
        };
        let key = (format!("{path}#opaque"), *srgb);
        images.push((key.0, key.1, twin));
        let id = images.len() as u16;
        self.opacity.get_mut(&image).unwrap().twin = id;
        id
    }

    /// Registers the map's ground images (`ground::grounds`) for its ground
    /// material's triangles to sample by world position; replaces earlier ones.
    pub fn set_ground(&mut self, map_id: &str, grounds: Vec<crate::ground::GroundImage>) {
        self.ground.clear();
        self.ground_macro = crate::ground::ground_macro(map_id);
        for (n, ground) in grounds.into_iter().enumerate() {
            // Halved: a 12.5 cm texel still reads at the gameplay camera, at a quarter
            // of the download. Not where that would leave texels coarser than the
            // original's own bake over its arena: halved, the village valley's 66 cm
            // texels smeared its grass and creek banks into smudges.
            let (pixels, mut rgb) = if ground.texel() * 2.0 <= MAX_HALVED_TEXEL {
                halve(ground.pixels, &ground.rgb)
            } else {
                (ground.pixels, ground.rgb.clone())
            };
            let mut mean = DVec3::ZERO;
            for p in rgb.as_chunks::<3>().0 {
                mean += DVec3::new(
                    srgb_to_linear(p[0] as f64 / 255.0),
                    srgb_to_linear(p[1] as f64 / 255.0),
                    srgb_to_linear(p[2] as f64 / 255.0),
                );
            }
            mean /= (rgb.len() / 3).max(1) as f64;
            let ungraded = rgb.clone();
            let native = crate::native::native_ground_tile(map_id, n);
            if native {
                self.ground.push(GroundTile {
                    min_x: ground.min_x,
                    min_z: ground.min_z,
                    size: ground.size,
                    image: 0,
                    mean,
                    tinted: ground.tinted,
                    native,
                    pixels,
                    ungraded,
                });
                continue;
            }
            grade_srgb(&mut rgb);
            let image = Image {
                width: pixels,
                height: pixels,
                channels: 3,
                pixels: rgb,
            };
            let mut images = IMAGES.lock().unwrap();
            images.push((format!("ground:{map_id}:{n}"), true, image));
            let id = images.len() as u16;
            self.ground.push(GroundTile {
                min_x: ground.min_x,
                min_z: ground.min_z,
                size: ground.size,
                image: id,
                mean,
                tinted: ground.tinted,
                native,
                pixels,
                ungraded,
            });
        }
    }

    /// The mean linear colour image `image` shows round `at`, as shipped (graded): a
    /// ground image's over `GROUND_MEAN_REACH` metres there, any other's over its opaque
    /// texels.
    pub fn image_mean(&self, image: u16, at: DVec3) -> DVec3 {
        if let Some(tile) = self.ground.iter().find(|t| t.image == image) {
            return crate::grade::hues(tile.mean_around(at.x, at.z, GROUND_MEAN_REACH));
        }
        let images = IMAGES.lock().unwrap();
        let Some((_, _, shipped)) = images.get(image as usize - 1) else {
            return DVec3::ONE;
        };
        let mut sum = DVec3::ZERO;
        let mut weight = 0.0;
        for texel in shipped.pixels.chunks_exact(shipped.channels) {
            let alpha = if shipped.channels == 4 {
                texel[3] as f64 / 255.0
            } else {
                1.0
            };
            sum += DVec3::new(
                srgb_to_linear(texel[0] as f64 / 255.0),
                srgb_to_linear(texel[1] as f64 / 255.0),
                srgb_to_linear(texel[2] as f64 / 255.0),
            ) * alpha;
            weight += alpha;
        }
        if weight > 0.0 {
            sum / weight
        } else {
            DVec3::ONE
        }
    }

    /// Bakes a ground mesh's triangles, each sampling the ground image under its
    /// centroid at world-planar UVs, tinted by the mesh's vertex colours unless the
    /// image carries them.
    #[allow(clippy::too_many_arguments)]
    fn bake_ground(
        &self,
        mesh: &sloppy_core::geometry::Mesh,
        material: &Material,
        indices: &[u32],
        positions: &[DVec3],
        normal_matrix: DMat3,
        mirrored: bool,
        out: &mut Baked,
    ) {
        let count = positions.len();
        let base = if ground_holds_color(material) {
            DVec3::ONE
        } else {
            hex_linear(material.color.0)
        };
        let vertex_colors = material.vertex_colors && mesh.colors.len() == count;
        let smooth = mesh.normals.len() == count && !material.flat_shading;
        for tri in indices.as_chunks::<3>().0 {
            let corners = if mirrored {
                [tri[0], tri[2], tri[1]]
            } else {
                [tri[0], tri[1], tri[2]]
            };
            let [a, b, c] = corners.map(|i| positions[i as usize]);
            let centroid = (a + b + c) / 3.0;
            let tile = self
                .ground
                .iter()
                .find(|t| t.contains(centroid.x, centroid.z));
            let face = (b - a).cross(c - a).normalize_or_zero();
            if let Some(t) = tile.filter(|t| t.native)
                && let Some(native) = crate::native::ground(material)
            {
                let native_corners = corners.map(|i| {
                    let i = i as usize;
                    let mut tint = base;
                    if vertex_colors && !t.tinted {
                        let v = mesh.colors[i];
                        tint *= DVec3::new(v[0] as f64, v[1] as f64, v[2] as f64);
                    }
                    crate::native::GroundVertex {
                        position: positions[i],
                        normal: if smooth {
                            let n = mesh.normals[i];
                            (normal_matrix * DVec3::new(n[0] as f64, n[1] as f64, n[2] as f64))
                                .normalize_or_zero()
                        } else {
                            face
                        },
                        tint,
                    }
                });
                // Each cut cell samples the image under it: the apron's few triangles
                // span all four of the harbor's images, and a cell read from the image
                // that holds its triangle's centroid fell outside it and drew black.
                let ground = &self.ground;
                crate::native::push_ground(
                    native_corners,
                    &native,
                    |p| {
                        ground
                            .iter()
                            .find(|g| g.native && g.contains(p.x, p.z))
                            .unwrap_or(t)
                            .mean_around(p.x, p.z, native.reach)
                    },
                    out,
                );
                continue;
            }
            let image_corners = corners.map(|i| {
                let i = i as usize;
                let mut tint = base;
                if vertex_colors && !tile.is_some_and(|t| t.tinted) {
                    let v = mesh.colors[i];
                    tint *= DVec3::new(v[0] as f64, v[1] as f64, v[2] as f64);
                }
                crate::native::GroundVertex {
                    position: positions[i],
                    normal: if smooth {
                        let n = mesh.normals[i];
                        (normal_matrix * DVec3::new(n[0] as f64, n[1] as f64, n[2] as f64))
                            .normalize_or_zero()
                    } else {
                        face
                    },
                    tint,
                }
            });
            // Cut along the images' edges, each piece sampling the image under it: the
            // harbor apron's few big triangles span all four of its images, and a
            // triangle drawn from the one under its centroid smeared that image's edge
            // texels over the rest (its concrete slabs came out as dark streaks).
            for piece in self.split_at_ground_edges(image_corners) {
                let centroid = piece.iter().map(|v| v.position).sum::<DVec3>() / piece.len() as f64;
                let tile = self
                    .ground
                    .iter()
                    .find(|t| !t.native && t.contains(centroid.x, centroid.z));
                let start = out.positions.len() as u32;
                for v in &piece {
                    out.positions.push(v.position);
                    out.normals.push(v.normal);
                    out.colors.push(match tile {
                        Some(t) => crate::grade::hues_over(v.tint, t.mean),
                        None => crate::grade::hues(v.tint),
                    });
                    out.uvs.push(match tile {
                        Some(t) => t.uv(v.position.x, v.position.z),
                        None => DVec2::ZERO,
                    });
                }
                for k in 1..piece.len() as u32 - 1 {
                    out.indices.extend([start, start + k, start + k + 1]);
                    out.textures.push(tile.map_or(0, |t| t.image));
                }
            }
        }
    }

    /// Splits triangle `corners` along the edges of the map's shipped ground images
    /// into convex pieces that each lie within one image (or outside them all).
    fn split_at_ground_edges(
        &self,
        corners: [crate::native::GroundVertex; 3],
    ) -> Vec<Vec<crate::native::GroundVertex>> {
        use crate::native::{GroundVertex, clip};
        let mut pieces = vec![corners.to_vec()];
        let edges = |axis: fn(&GroundTile) -> f64| {
            let mut levels: Vec<f64> = self
                .ground
                .iter()
                .filter(|t| !t.native)
                .flat_map(|t| [axis(t), axis(t) + t.size])
                .collect();
            levels.sort_by(f64::total_cmp);
            levels.dedup();
            levels
        };
        let x_edges = edges(|t| t.min_x);
        let z_edges = edges(|t| t.min_z);
        let cut = |pieces: Vec<Vec<GroundVertex>>, along: fn(&GroundVertex) -> f64, level: f64| {
            pieces
                .into_iter()
                .flat_map(|piece| {
                    let below = piece.iter().any(|v| along(v) < level - GROUND_CUT_EPSILON);
                    let above = piece.iter().any(|v| along(v) > level + GROUND_CUT_EPSILON);
                    if below && above {
                        vec![
                            clip(&piece, along, level, false),
                            clip(&piece, along, level, true),
                        ]
                    } else {
                        vec![piece]
                    }
                })
                .filter(|piece| piece.len() >= 3)
                .collect()
        };
        for &level in &x_edges {
            pieces = cut(pieces, |v| v.position.x, level);
        }
        for &level in &z_edges {
            pieces = cut(pieces, |v| v.position.z, level);
        }
        pieces
    }

    fn drawn(&self, material: &Material) -> bool {
        if TERRAIN_WATER && creek_water(material) {
            return false;
        }
        if !self.skip_translucent {
            return true;
        }
        if apron_marking(material) {
            return true;
        }
        material.blending == Blending::Normal
            && !(material.transparent && material.opacity < 0.75)
            && material.depth_write
    }

    /// Bakes one drawable mesh into `out` through `matrix`, optionally tinted per
    /// instance.
    pub(crate) fn bake_mesh(
        &mut self,
        mesh: &sloppy_core::geometry::Mesh,
        material: &Material,
        matrix: DMat4,
        tint: Option<[f32; 3]>,
        out: &mut Baked,
    ) {
        let count = mesh.positions.len();
        if count == 0 {
            return;
        }
        let indices: Vec<u32> = match &mesh.indices {
            Some(indices) => indices.clone(),
            None => (0..count as u32).collect(),
        };
        let normal_matrix = DMat3::from_mat4(matrix).inverse().transpose();
        let mirrored = DMat3::from_mat4(matrix).determinant() < 0.0;
        let positions: Vec<DVec3> = mesh
            .positions
            .iter()
            .map(|p| matrix.transform_point3(DVec3::new(p[0] as f64, p[1] as f64, p[2] as f64)))
            .collect();
        let flat = material.flat_shading || mesh.normals.len() != count;
        if !self.ground.is_empty() && is_ground(material) {
            self.bake_ground(
                mesh,
                material,
                &indices,
                &positions,
                normal_matrix,
                mirrored,
                out,
            );
            return;
        }
        if let Some(PaintMode::Flat(water)) = paint_mode(material)
            && creek_water(material)
            && mesh.uvs.len() == count
        {
            let first_index = out.indices.len();
            let share = self.creek_breakup_share(material);
            bake_creek(mesh, &indices, &positions, mirrored, water, share, out);
            if material.side != sloppy_core::scene::Side::Front {
                add_back_faces(out, first_index);
            }
            return;
        }
        if apron_mode(material) == Some(APRON_PAD)
            && mesh.colors.len() == count
            && mesh.uvs.len() == count
            && mesh.normals.len() == count
        {
            let first_index = out.indices.len();
            let normals: Vec<DVec3> = mesh
                .normals
                .iter()
                .map(|n| {
                    (normal_matrix * DVec3::new(n[0] as f64, n[1] as f64, n[2] as f64))
                        .normalize_or_zero()
                })
                .collect();
            let uvs: Vec<DVec2> = mesh
                .uvs
                .iter()
                .map(|uv| DVec2::new(uv[0] as f64, uv[1] as f64))
                .collect();
            let teams: Vec<DVec3> = mesh
                .colors
                .iter()
                .map(|c| DVec3::new(c[0] as f64, c[1] as f64, c[2] as f64))
                .collect();
            crate::harbor_surfaces::bake_pad(
                &positions,
                &normals,
                &uvs,
                &teams,
                hex_linear(material.color.0),
                &indices,
                mirrored,
                out,
            );
            if material.side != sloppy_core::scene::Side::Front {
                add_back_faces(out, first_index);
            }
            return;
        }
        if let Some(PaintMode::Flat(water)) = paint_mode(material)
            && harbor_water(material)
        {
            let first_index = out.indices.len();
            if TERRAIN_WATER {
                crate::harbor_water::bake_foam(&positions, &indices, out);
            } else {
                crate::harbor_water::bake(&positions, &indices, water, out);
            }
            if material.side != sloppy_core::scene::Side::Front {
                add_back_faces(out, first_index);
            }
            return;
        }
        if let Some(PaintMode::Paint { paint, trim }) = paint_mode(material)
            && let Some(alpha) = mesh.vertex_alpha()
            && mesh.colors.len() == count
            && alpha.len() == count
        {
            let corners: Vec<crate::paint::Corner> = (0..count)
                .map(|i| {
                    let n = mesh.normals.get(i).copied().unwrap_or([0.0; 3]);
                    let uv = mesh.uvs.get(i).copied().unwrap_or([0.0; 2]);
                    let c = mesh.colors[i];
                    crate::paint::Corner {
                        position: positions[i],
                        normal: (normal_matrix * DVec3::new(n[0] as f64, n[1] as f64, n[2] as f64))
                            .normalize_or_zero(),
                        uv: DVec2::new(uv[0] as f64, uv[1] as f64),
                        channels: DVec3::new(c[0] as f64, c[1] as f64, c[2] as f64),
                        alpha: alpha[i] as f64,
                    }
                })
                .collect();
            let first_index = out.indices.len();
            self.bake_paint(
                &corners, &indices, flat, mirrored, paint, trim, material, out,
            );
            if material.side != sloppy_core::scene::Side::Front {
                add_back_faces(out, first_index);
            }
            return;
        }

        let mut base = hex_linear(material.color.0);
        if TEAM_COLORS.contains(&material.color.0) {
            base = calm_team_paint(base);
        }
        if let Some(t) = tint {
            base *= DVec3::new(t[0] as f64, t[1] as f64, t[2] as f64);
        }
        let emissive = if TEAM_COLORS.contains(&material.color.0) {
            calm_team_paint(hex_linear(material.emissive.0))
        } else {
            hex_linear(material.emissive.0)
        } * material.emissive_intensity as f64;
        let vertex_colors = material.vertex_colors && mesh.colors.len() == count;

        // Mip level per vertex: the texture's texels across the triangles round it,
        // so a wall's brick averages out and an atlas cell keeps its colour; or, when
        // textured, the image and its UVs.
        let map = material.map.clone().filter(|_| mesh.uvs.len() == count);
        let tile = DVec2::new(self.pickup_tile[0] as f64, self.pickup_tile[1] as f64);
        let mut texel_color: Vec<DVec3> = vec![DVec3::ONE; count];
        let mut image = 0u16;
        let mut vertex_uvs: Vec<DVec2> = vec![DVec2::ZERO; count];
        // The shipped image's ungraded colour under each vertex, which its colour's
        // grade allows for (`grade::hues_over`).
        let mut under: Vec<DVec3> = Vec::new();
        if let Some(map) = &map {
            let repeat = DVec2::new(map.repeat[0] as f64, map.repeat[1] as f64);
            let offset = DVec2::new(map.offset[0] as f64, map.offset[1] as f64);
            let wrap = map.wrap;
            let flip_y = map.flip_y;
            // `pickup_face.wgsl`: kind faces map to the first tile and move into the
            // instance's.
            let pickup = matches!(&material.effect,
                sloppy_core::scene::Effect::Custom { name, .. } if *name == sloppy_core::models::PICKUP_FACE_EFFECT);
            let uv = |i: usize| {
                let mut uv = DVec2::new(mesh.uvs[i][0] as f64, mesh.uvs[i][1] as f64);
                if pickup && uv.x < 0.25 && uv.y > 0.75 {
                    uv += tile;
                }
                uv * repeat + offset
            };
            // Surfaces the original paints in its own shader (water, vehicle paint)
            // read their map as data, not colour.
            if self.textured && map.srgb && paint_mode(material).is_none() {
                image = crate::native::tile_material(map).unwrap_or_else(|| self.image(map));
            }
            let native = crate::native::is_material(image);
            if image != 0 {
                for (i, out_uv) in vertex_uvs.iter_mut().enumerate() {
                    let t = uv(i);
                    *out_uv = DVec2::new(t.x, if flip_y { 1.0 - t.y } else { t.y });
                }
                if !native && let Some(texture) = self.texture(map) {
                    under = (0..count)
                        .map(|i| texture.broad_color(uv(i), wrap, flip_y))
                        .collect();
                }
            }
            if (image == 0 || native)
                && let Some(texture) = self.texture(map)
            {
                let (w, h, _) = texture.levels[0];
                let mut footprint = vec![0.0f64; count];
                for tri in indices.as_chunks::<3>().0 {
                    let (a, b, c) = (
                        uv(tri[0] as usize),
                        uv(tri[1] as usize),
                        uv(tri[2] as usize),
                    );
                    let span = ((b - a) * DVec2::new(w as f64, h as f64))
                        .length()
                        .max(((c - a) * DVec2::new(w as f64, h as f64)).length())
                        .max(((c - b) * DVec2::new(w as f64, h as f64)).length());
                    for &i in tri {
                        footprint[i as usize] = footprint[i as usize].max(span);
                    }
                }
                for i in 0..count {
                    let level = footprint[i].max(1.0).log2().ceil() as usize;
                    let texel = texture.sample(uv(i), level, wrap, flip_y);
                    texel_color[i] = DVec3::new(texel[0] as f64, texel[1] as f64, texel[2] as f64);
                }
            }
        }

        // The quarry's sandstone colours itself by bed and wear (`uv`), which are no
        // texture coordinates: the photo is sampled triplanar in world space, so the
        // Roblox material under it tiles the same way.
        let sandstone = is_sandstone(material) && mesh.uvs.len() == count;
        // The floor's soil under each sandstone vertex, which its feet and skirt take.
        let soils: Vec<DVec3> = if sandstone {
            positions
                .iter()
                .map(|p| {
                    self.ground
                        .iter()
                        .find(|t| t.contains(p.x, p.z))
                        .map_or(SANDSTONE_SOIL, |t| {
                            t.mean_around(p.x, p.z, SANDSTONE_SOIL_REACH)
                        })
                })
                .collect()
        } else {
            Vec::new()
        };
        let world_normal = |i: usize| {
            mesh.normals.get(i).map_or(DVec3::Y, |n| {
                (normal_matrix * DVec3::new(n[0] as f64, n[1] as f64, n[2] as f64))
                    .normalize_or_zero()
            })
        };
        if sandstone {
            for (i, out_uv) in vertex_uvs.iter_mut().enumerate() {
                let (p, n) = (positions[i], world_normal(i).abs());
                let plane = if n.y >= n.x && n.y >= n.z {
                    DVec2::new(p.x, p.z)
                } else if n.x >= n.z {
                    DVec2::new(p.z, p.y)
                } else {
                    DVec2::new(p.x, p.y)
                };
                *out_uv = plane / crate::native::GROUND_TILE;
            }
        }
        let paint = paint_mode(material);
        // A meadow tuft takes most of its colour from the ground it stands on.
        let origin = DVec2::new(matrix.w_axis.x, matrix.w_axis.z);
        let meadow = is_tuft(material)
            .then(|| self.ground.iter().find(|t| t.contains(origin.x, origin.y)))
            .flatten()
            .map(|tile| tile.mean_around(origin.x, origin.y, TUFT_MEADOW_REACH));
        let parapet = apron_mode(material) == Some(APRON_PARAPET);
        let instance_tint = tint.map_or(DVec3::ONE, |t| {
            DVec3::new(t[0] as f64, t[1] as f64, t[2] as f64)
        });
        let ground_macro = self.ground_macro.filter(|_| {
            material.shading == sloppy_core::scene::Shading::Standard && meadow.is_none()
        });
        let roughness = material.roughness as f64;
        let color_of = |i: usize| {
            if let Some(paint) = &paint
                && let Some(color) = paint.color(mesh.colors.get(i))
            {
                return crate::grade::hues(color);
            }
            let mut color = if sandstone {
                let p = positions[i];
                let soil = soils[i];
                let uv = DVec2::new(mesh.uvs[i][0] as f64, mesh.uvs[i][1] as f64);
                base * crate::sandstone::color(p, world_normal(i), uv, soil)
            } else {
                base * texel_color[i]
            };
            let mut vertex = DVec3::ONE;
            if vertex_colors {
                let c = mesh.colors[i];
                vertex = DVec3::new(c[0] as f64, c[1] as f64, c[2] as f64);
                color *= vertex;
            }
            if let Some(meadow) = meadow {
                color = crate::ground::tuft_color(color, vertex, instance_tint, meadow, origin);
            }
            if parapet && let Some(n) = mesh.normals.get(i) {
                let normal = (normal_matrix * DVec3::new(n[0] as f64, n[1] as f64, n[2] as f64))
                    .normalize_or_zero();
                color = crate::harbor_surfaces::parapet_color(color, positions[i], normal);
            }
            if let Some(ground_macro) = ground_macro
                && let Some(n) = mesh.normals.get(i)
            {
                let normal = (normal_matrix * DVec3::new(n[0] as f64, n[1] as f64, n[2] as f64))
                    .normalize_or_zero();
                let at = DVec2::new(positions[i].x, positions[i].z);
                color = ground_macro.apply_around(color, at, normal.y, roughness);
            }
            match under.get(i) {
                Some(&under) => crate::grade::hues_over(color + emissive, under),
                None => crate::grade::hues(color + emissive),
            }
        };

        let first_index = out.indices.len();
        if flat {
            for tri in indices.as_chunks::<3>().0 {
                let (i0, i1, i2) = (tri[0] as usize, tri[1] as usize, tri[2] as usize);
                let (a, b, c) = (positions[i0], positions[i1], positions[i2]);
                let mut normal = (b - a).cross(c - a).normalize_or_zero();
                if mirrored {
                    normal = -normal;
                }
                let start = out.positions.len() as u32;
                let order = if mirrored { [i0, i2, i1] } else { [i0, i1, i2] };
                for i in order {
                    out.positions.push(positions[i]);
                    out.normals.push(normal);
                    out.colors.push(color_of(i));
                    out.uvs.push(vertex_uvs[i]);
                }
                out.indices.extend([start, start + 1, start + 2]);
                let uvs = [vertex_uvs[i0], vertex_uvs[i1], vertex_uvs[i2]];
                out.textures.push(self.triangle_image(image, uvs));
            }
        } else {
            let start = out.positions.len() as u32;
            for i in 0..count {
                let n = mesh.normals[i];
                out.positions.push(positions[i]);
                out.normals.push(
                    (normal_matrix * DVec3::new(n[0] as f64, n[1] as f64, n[2] as f64))
                        .normalize_or_zero(),
                );
                out.colors.push(color_of(i));
                out.uvs.push(vertex_uvs[i]);
            }
            for tri in indices.as_chunks::<3>().0 {
                let uvs = [0, 1, 2].map(|k| vertex_uvs[tri[k] as usize]);
                out.textures.push(self.triangle_image(image, uvs));
                if mirrored {
                    out.indices
                        .extend([start + tri[0], start + tri[2], start + tri[1]]);
                } else {
                    out.indices
                        .extend([start + tri[0], start + tri[1], start + tri[2]]);
                }
            }
        }
        if parapet && self.textured {
            crate::harbor_surfaces::paint_hazard(out, first_index, hazard_image());
        }
        if material.side != sloppy_core::scene::Side::Front {
            add_back_faces(out, first_index);
        }
    }

    /// The tank livery's painted triangles (`paint`): each cut along its plate's
    /// border bands and coloured with the original's worn paint at every corner.
    #[allow(clippy::too_many_arguments)]
    fn bake_paint(
        &mut self,
        corners: &[crate::paint::Corner],
        indices: &[u32],
        flat: bool,
        mirrored: bool,
        paint: DVec3,
        trim: DVec3,
        material: &Material,
        out: &mut Baked,
    ) {
        let tile = self.paint_tile(material);
        let livery = crate::paint::Livery { paint };
        let mode = PaintMode::Paint { paint, trim };
        for tri in indices.as_chunks::<3>().0 {
            let order = if mirrored {
                [tri[0], tri[2], tri[1]]
            } else {
                [tri[0], tri[1], tri[2]]
            };
            let mut source = order.map(|i| corners[i as usize]);
            if flat {
                let face = (source[1].position - source[0].position)
                    .cross(source[2].position - source[0].position)
                    .normalize_or_zero();
                for corner in &mut source {
                    corner.normal = face;
                }
            }
            for piece in crate::paint::split(source) {
                let start = out.positions.len() as u32;
                for corner in &piece {
                    let channels = corner.channels.to_array().map(|c| c as f32);
                    let base = mode.color(Some(&channels)).unwrap_or(DVec3::ZERO);
                    let (color, normal) =
                        crate::paint::shade(&source, corner, base, &livery, tile.as_deref());
                    out.positions.push(corner.position);
                    out.normals.push(normal);
                    out.colors.push(crate::grade::hues(color));
                    out.uvs.push(DVec2::ZERO);
                }
                out.indices.extend([start, start + 1, start + 2]);
                out.textures.push(0);
            }
        }
    }

    /// The vehicle paint's wear tile (its extra texture `PAINT_WEAR_TILE`), loaded once.
    fn paint_tile(&mut self, material: &Material) -> Option<std::sync::Arc<crate::paint::Tile>> {
        let (_, reference) = material
            .extra_textures
            .iter()
            .find(|(key, _)| *key == PAINT_WEAR_TILE)?;
        let TextureSource::File(path) = reference.source else {
            return None;
        };
        let public = &self.public;
        self.paint_tiles
            .entry(path)
            .or_insert_with(|| {
                crate::paint::Tile::load(&public.join(path)).map(std::sync::Arc::new)
            })
            .clone()
    }

    /// The share of the creek that breaks into foam (`water.wgsl`: `smoothstep(0.46,
    /// 0.64, breakup)`, `breakup` the red of its ripple tile, its map), averaged over
    /// the tile: the foam's lace drifts with the ripples, so the vertex colours carry
    /// its mean.
    fn creek_breakup_share(&mut self, material: &Material) -> f64 {
        let Some(texture) = material.map.as_ref().and_then(|map| self.texture(map)) else {
            return 0.0;
        };
        let (_, _, texels) = &texture.levels[0];
        let sum: f64 = texels
            .iter()
            // The tile is data: `Texture` decoded it as sRGB, so encode it back.
            .map(|t| smoothstep(0.46, 0.64, linear_to_srgb(t[0] as f64)))
            .sum();
        sum / texels.len().max(1) as f64
    }

    /// Bakes `node` and its subtree in `parent`'s frame into `out`, leaving out
    /// subtrees `stop` claims (named joints baked as their own pieces).
    pub fn bake_into(
        &mut self,
        node: &Node,
        parent: DMat4,
        out: &mut Baked,
        stop: &dyn Fn(&Node) -> bool,
    ) {
        if !node.visible {
            return;
        }
        let world = node.world_matrix(parent);
        if let Some(drawable) = &node.drawable
            && self.drawn(&drawable.material)
        {
            match &drawable.instances {
                Some(instances) => {
                    for instance in instances {
                        self.bake_mesh(
                            &drawable.mesh,
                            &drawable.material,
                            world * instance.matrix,
                            instance.color,
                            out,
                        );
                    }
                }
                None => self.bake_mesh(&drawable.mesh, &drawable.material, world, None, out),
            }
        }
        for child in &node.children {
            if !stop(child) {
                self.bake_into(child, world, out, stop);
            }
        }
    }
}

/// A piece of a model: a named joint's subtree (or the model's root), baked in the
/// joint's own frame, with that frame's rest transform relative to its parent piece.
pub struct Piece {
    pub name: String,
    pub parent: Option<usize>,
    /// The joint's frame in its parent piece's frame.
    pub local: DMat4,
    pub mesh: Baked,
    /// Drawn only when the port picks it (a tank's other liveries).
    pub hidden: bool,
    /// How much the port stretches the piece's mesh along the piece's own axes: covers
    /// whose models differ only in size share one mesh (`meshes::covers`).
    pub stretch: DVec3,
}

/// Splits `root` at every node `split` names into pieces, the root first.
pub fn pieces(baker: &mut Baker, root: &Node, split: &dyn Fn(&str) -> bool) -> Vec<Piece> {
    let mut out = vec![Piece {
        name: "root".into(),
        parent: None,
        local: DMat4::IDENTITY,
        mesh: Baked::default(),
        hidden: false,
        stretch: DVec3::ONE,
    }];
    let stop = |node: &Node| split(&node.name);
    let mut root_mesh = Baked::default();
    // The root node's own transform stays in its piece, like any other.
    baker.bake_into(root, DMat4::IDENTITY, &mut root_mesh, &stop);
    out[0].mesh = root_mesh;
    collect_joints(
        baker,
        root,
        DMat4::IDENTITY,
        0,
        DMat4::IDENTITY,
        &mut out,
        split,
        true,
    );
    out
}

#[allow(clippy::too_many_arguments)]
fn collect_joints(
    baker: &mut Baker,
    node: &Node,
    parent: DMat4,
    piece: usize,
    piece_world: DMat4,
    out: &mut Vec<Piece>,
    split: &dyn Fn(&str) -> bool,
    is_root: bool,
) {
    let joint = !is_root && split(&node.name);
    // A hidden joint is a choice the port makes (a livery); anything else hidden stays out.
    if !node.visible && !joint {
        return;
    }
    let world = node.world_matrix(parent);
    let (mut piece, mut piece_world) = (piece, piece_world);
    if joint {
        // A Roblox frame carries no scale, so a joint's frame is its world rotation and
        // translation alone, and its mesh keeps every scale above it: the joint's own
        // and its ancestors', the model root's vehicle scale among them. The frames'
        // translations and the meshes are then both in metres, the vehicle's size.
        let (_, rotation, translation) = world.to_scale_rotation_translation();
        let frame = DMat4::from_rotation_translation(rotation, translation);
        let mut mesh = Baked::default();
        let stop = |n: &Node| split(&n.name);
        // Bake the joint's subtree (its drawable too) through what of its world
        // matrix the frame leaves: its scale, and any shear a parent's uneven scale
        // gives it.
        let joint_only = Node {
            position: DVec3::ZERO,
            rotation: glam::DQuat::IDENTITY,
            scale: DVec3::ONE,
            visible: true,
            ..node.clone()
        };
        baker.bake_into(&joint_only, frame.inverse() * world, &mut mesh, &stop);
        out.push(Piece {
            name: node.name.clone(),
            parent: Some(piece),
            local: piece_world.inverse() * frame,
            mesh,
            hidden: !node.visible,
            stretch: DVec3::ONE,
        });
        piece = out.len() - 1;
        piece_world = frame;
    }
    for child in &node.children {
        collect_joints(baker, child, world, piece, piece_world, out, split, false);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A ground tile's UVs stay half a texel inside its image, at its own edges and past
    /// them, so the repeating filter never blends in the image's opposite edge.
    #[test]
    fn ground_uvs_stay_inside_their_tile() {
        let tile = GroundTile {
            min_x: -64.0,
            min_z: -64.0,
            size: 64.0,
            image: 1,
            mean: DVec3::ONE,
            tinted: false,
            native: false,
            pixels: 512,
            ungraded: Vec::new(),
        };
        let inset = 0.5 / 512.0;
        assert_eq!(tile.uv(-32.0, -32.0), DVec2::splat(0.5));
        for (x, z) in [(0.0, 0.0), (1.5, -64.0), (-64.0, -70.0)] {
            let uv = tile.uv(x, z);
            assert!(
                uv.min_element() >= inset && uv.max_element() <= 1.0 - inset,
                "{uv}"
            );
        }
    }

    /// A cut-out's transparent texels take the colour of the shown texels beside them,
    /// however far away, and keep their alpha; shown texels keep their colour.
    #[test]
    fn cut_outs_bleed_their_colours_into_transparent_texels() {
        // A 4 × 2 image: red and blue shown at the left, black transparent texels and
        // a faint grey edge texel elsewhere.
        let mut pixels = vec![
            255, 0, 0, 255, /**/ 0, 0, 0, 0, /**/ 0, 0, 0, 0, /**/ 0, 0, 0,
            0, //
            0, 0, 255, 200, /**/ 90, 90, 90, 40, /**/ 0, 0, 0, 0, /**/ 0, 0, 0, 0,
        ];
        let alpha: Vec<u8> = pixels.chunks(4).map(|t| t[3]).collect();
        bleed(&mut pixels, 4, 2);
        let texel = |x: usize, y: usize| &pixels[(y * 4 + x) * 4..(y * 4 + x) * 4 + 3];
        assert_eq!(texel(0, 0), [255, 0, 0]);
        assert_eq!(texel(0, 1), [0, 0, 255]);
        // Next to both shown texels: their mean.
        assert_eq!(texel(1, 0), [128, 0, 128]);
        assert_eq!(texel(1, 1), [128, 0, 128]);
        // Further out, the ring before's colour; no texel stays black.
        for x in 2..4 {
            for y in 0..2 {
                assert_eq!(texel(x, y), [128, 0, 128], "texel {x}, {y}");
            }
        }
        assert_eq!(pixels.chunks(4).map(|t| t[3]).collect::<Vec<_>>(), alpha);
        // Nothing shown: nothing to spread.
        let mut clear = vec![7, 8, 9, 0];
        bleed(&mut clear, 1, 1);
        assert_eq!(clear, [7, 8, 9, 0]);
    }

    #[test]
    fn image_names_are_file_names() {
        assert_eq!(
            image_name("textures/trees/leaf-atlas.webp", true),
            "textures_trees_leaf_atlas"
        );
        assert_eq!(
            image_name("textures/trees/leaf-atlas.webp#opaque", true),
            "textures_trees_leaf_atlas_opaque"
        );
        assert_eq!(image_name("ground:Harbor:2", true), "ground_Harbor_2");
        assert_eq!(image_name("textures/x.png", false), "textures_x_linear");
    }

    /// The harbor apron's concrete and lanes draw from the ground images in white,
    /// since the images hold their colour; its paint and walls keep their own.
    #[test]
    fn the_apron_ground_is_not_tinted_twice() {
        let apron = |mode: f32| Material {
            effect: sloppy_core::scene::Effect::Custom {
                name: "harbor-apron",
                params: vec![mode],
            },
            ..Material::standard(0x4b5052, 0.0, 1.0)
        };
        for lane in [0.0, 1.0, 2.0] {
            assert!(is_ground(&apron(lane)) && ground_holds_color(&apron(lane)));
        }
        for own in [3.0, 5.0, 8.0, 11.0] {
            assert!(!is_ground(&apron(own)));
        }
        // The lane paint is drawn, though the original blends it without depth writes.
        let marking = Material {
            transparent: true,
            depth_write: false,
            ..apron(3.0)
        };
        assert!(Baker::new(PathBuf::new()).drawn(&marking));
    }

    /// The creek's ribbon is cut along its banks and pales into foam at them, the
    /// open water keeping its flat colour.
    #[test]
    fn the_creek_foams_along_its_banks() {
        assert!(creek_wash(0.0) > 0.9);
        assert_eq!(creek_wash(1.2), 0.0);
        // A ribbon 1 m long, 13 m across, as `stream_geometry` lays it out.
        let positions = [
            [0.0, 0.0, 0.0],
            [13.0, 0.0, 0.0],
            [0.0, 0.0, 1.0],
            [13.0, 0.0, 1.0],
        ];
        let uvs = [[0.0, 0.0], [1.0, 0.0], [0.0, 1.0], [1.0, 1.0]];
        let mesh = sloppy_core::geometry::Mesh::from_f64(
            &positions.concat(),
            &[],
            &uvs.concat(),
            Some(vec![0, 1, 2, 1, 3, 2]),
        );
        let world: Vec<DVec3> = positions.iter().map(|&p| DVec3::from(p)).collect();
        let water = hex_linear(CREEK_WATER);
        let mut out = Baked::default();
        bake_creek(
            &mesh,
            &[0, 1, 2, 1, 3, 2],
            &world,
            false,
            water,
            0.4,
            &mut out,
        );
        assert!(out.indices.len() > 6 * 4, "the bank bands cut the ribbon");
        let open = crate::grade::hues(water);
        let at = |x: f64| {
            let i = out
                .positions
                .iter()
                .position(|p| (p.x - x).abs() < 1e-9)
                .unwrap();
            (out.colors[i] - open).length()
        };
        assert!(at(0.0) > 0.05 && (at(0.0) - at(13.0)).abs() < 1e-9);
        assert!(at(0.95) < at(0.4) && at(0.4) < at(0.0));
    }

    #[test]
    fn the_container_liveries_draw_white_ink_on_clear() {
        let liveries =
            Texture::canvas(sloppy_core::models::effects_scenery::CONTAINER_LIVERY_TEXTURE)
                .expect("the liveries are a canvas");
        let (_, _, texels) = &liveries.levels[0];
        let inked = texels.iter().filter(|t| t[3] > 0.5).count();
        assert!(inked > texels.len() / 50 && inked < texels.len() / 2);
        // Clear texels carry the ink's colour, so mips fade the ink out, not to black.
        assert!(
            texels
                .iter()
                .filter(|t| t[3] == 0.0)
                .all(|t| t[0] > 0.5 && t[1] > 0.5 && t[2] > 0.5)
        );
    }
}
