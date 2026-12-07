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

/// A baked mesh in some frame, in metres, colours as linear RGB. Textured triangles
/// keep their UVs (Roblox's: `v` down from the image's top row) and name their image
/// (`images`, 1-based; 0 is untextured), whose texels their colours multiply.
#[derive(Clone, Default)]
pub struct Baked {
    pub positions: Vec<DVec3>,
    pub normals: Vec<DVec3>,
    pub colors: Vec<DVec3>,
    pub uvs: Vec<DVec2>,
    pub indices: Vec<u32>,
    /// Per triangle.
    pub textures: Vec<u16>,
}

impl Baked {
    pub fn triangle_count(&self) -> usize {
        self.indices.len() / 3
    }

    pub fn append(&mut self, other: &Baked) {
        let base = self.positions.len() as u32;
        self.positions.extend_from_slice(&other.positions);
        self.normals.extend_from_slice(&other.normals);
        self.colors.extend_from_slice(&other.colors);
        self.uvs.extend_from_slice(&other.uvs);
        self.indices.extend(other.indices.iter().map(|i| i + base));
        self.textures.extend_from_slice(&other.textures);
    }

    fn push_vertex(&mut self, from: &Baked, index: u32) -> u32 {
        let i = index as usize;
        self.positions.push(from.positions[i]);
        self.normals.push(from.normals[i]);
        self.colors.push(from.colors[i]);
        self.uvs.push(from.uvs[i]);
        (self.positions.len() - 1) as u32
    }

    /// The triangles whose centroid `keep` accepts, with only the vertices they use.
    pub fn filter(&self, keep: impl Fn(DVec3) -> bool) -> Baked {
        let mut out = Baked::default();
        let mut remap: HashMap<u32, u32> = HashMap::new();
        for (t, tri) in self.indices.chunks_exact(3).enumerate() {
            let centroid = (self.positions[tri[0] as usize]
                + self.positions[tri[1] as usize]
                + self.positions[tri[2] as usize])
                / 3.0;
            if !keep(centroid) {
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
    /// 65535 vertices, in index order within a texture (the order builders emit parts,
    /// so chunks stay compact).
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
            for (t, tri) in self.indices.chunks_exact(3).enumerate() {
                if self.textures[t] != texture {
                    continue;
                }
                if current.triangle_count() >= max_triangles || current.positions.len() + 3 > 65535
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
const CREEK_WATER: u32 = 0x3c5866;
const HARBOR_WATER: u32 = 0x2a4752;
const LAMP_LENS: u32 = 0xe8dcc0;
/// The paint shader's dark link steel for track belts.
const BELT_STEEL: u32 = 0x3b3934;
/// `tank_surfaces.rs` `VALUE_RANGE`.
const VALUE_RANGE: f64 = 1.45;

fn paint_mode(material: &Material) -> Option<PaintMode> {
    let sloppy_core::scene::Effect::Custom { name, params } = &material.effect else {
        return None;
    };
    if *name == "water" {
        // The water pass mirrors the sky over a depth-tinted scatter colour
        // (`water.wgsl`, `WaterSettings`); seen from the overhead camera the creek
        // reads as the sky's blue over its deep green, the harbor basin darker.
        let creek = params.first().is_some_and(|height| *height < -2.4);
        return Some(PaintMode::Flat(hex_linear(if creek {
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
        let mut base = Vec::with_capacity(w * h);
        for pixel in image.pixels() {
            let [r, g, b, a] = pixel.0;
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
        Some(Texture { levels })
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

/// The images registered so far, in id order.
pub fn images() -> Vec<Image> {
    IMAGES
        .lock()
        .unwrap()
        .iter()
        .map(|(_, _, image)| image.clone())
        .collect()
}

/// One ground image's square over world X/Z (row 0 at its northern, -Z edge).
pub struct GroundTile {
    pub min_x: f64,
    pub min_z: f64,
    pub size: f64,
    pub image: u16,
}

/// A square RGB8 image at half its size, each pixel the mean of four.
/// Applies the grade's hue steps (`grade::hues`) to sRGB RGB8 pixels in place.
fn grade_srgb(rgb: &mut [u8]) {
    let decode = |b: u8| srgb_to_linear(b as f64 / 255.0);
    let encode = |v: f64| (linear_to_srgb(v).clamp(0.0, 1.0) * 255.0).round() as u8;
    for p in rgb.chunks_exact_mut(3) {
        let graded = crate::grade::hues(DVec3::new(decode(p[0]), decode(p[1]), decode(p[2])));
        p.copy_from_slice(&[encode(graded.x), encode(graded.y), encode(graded.z)]);
    }
}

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
    let sloppy_core::scene::Effect::Custom { name, .. } = &material.effect else {
        return false;
    };
    match *name {
        "meadow-sway" => material
            .extra_textures
            .iter()
            .any(|(key, _)| *key == "plan"),
        "harbor-apron" | "quarry-soil" => true,
        _ => false,
    }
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
        }
    }

    fn texture(&mut self, reference: &TextureRef) -> Option<&Texture> {
        let TextureSource::File(path) = reference.source else {
            return None;
        };
        let public = &self.public;
        self.textures
            .entry(path)
            .or_insert_with(|| Texture::load(&public.join(path)))
            .as_ref()
    }

    /// The id of `reference`'s image (registering it), or 0 if it has none.
    fn image(&mut self, reference: &TextureRef) -> u16 {
        let TextureSource::File(path) = reference.source else {
            return 0;
        };
        let srgb = reference.srgb;
        if let Some(index) = IMAGES
            .lock()
            .unwrap()
            .iter()
            .position(|(p, s, _)| p == path && *s == srgb)
        {
            return index as u16 + 1;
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
        let image = Image {
            width: *width,
            height: *height,
            channels,
            pixels: bytes,
        };
        let mut images = IMAGES.lock().unwrap();
        images.push((path.to_string(), srgb, image));
        images.len() as u16
    }

    /// Registers the map's ground images (`ground::grounds`) for its ground
    /// material's triangles to sample by world position; replaces earlier ones.
    pub fn set_ground(&mut self, map_id: &str, grounds: Vec<crate::ground::GroundImage>) {
        self.ground.clear();
        for (n, ground) in grounds.into_iter().enumerate() {
            // Halved: a 12.5 cm texel still reads at the gameplay camera, at a quarter
            // of the download.
            let (pixels, mut rgb) = halve(ground.pixels, &ground.rgb);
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
            });
        }
    }

    /// Bakes a ground mesh's triangles, each sampling the ground image under its
    /// centroid at world-planar UVs, tinted by the mesh's vertex colours.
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
        let base = hex_linear(material.color.0);
        let vertex_colors = material.vertex_colors && mesh.colors.len() == count;
        let smooth = mesh.normals.len() == count && !material.flat_shading;
        for tri in indices.chunks_exact(3) {
            let corners = if mirrored {
                [tri[0], tri[2], tri[1]]
            } else {
                [tri[0], tri[1], tri[2]]
            };
            let [a, b, c] = corners.map(|i| positions[i as usize]);
            let centroid = (a + b + c) / 3.0;
            let tile = self.ground.iter().find(|t| {
                centroid.x >= t.min_x
                    && centroid.x < t.min_x + t.size
                    && centroid.z >= t.min_z
                    && centroid.z < t.min_z + t.size
            });
            let face = (b - a).cross(c - a).normalize_or_zero();
            for i in corners {
                let i = i as usize;
                let p = positions[i];
                out.positions.push(p);
                out.normals.push(if smooth {
                    let n = mesh.normals[i];
                    (normal_matrix * DVec3::new(n[0] as f64, n[1] as f64, n[2] as f64))
                        .normalize_or_zero()
                } else {
                    face
                });
                let mut color = base;
                if vertex_colors {
                    let v = mesh.colors[i];
                    color *= DVec3::new(v[0] as f64, v[1] as f64, v[2] as f64);
                }
                out.colors.push(color);
                out.uvs.push(match tile {
                    Some(t) => DVec2::new((p.x - t.min_x) / t.size, (p.z - t.min_z) / t.size),
                    None => DVec2::ZERO,
                });
            }
            let start = out.positions.len() as u32 - 3;
            out.indices.extend([start, start + 1, start + 2]);
            out.textures.push(tile.map_or(0, |t| t.image));
        }
    }

    fn drawn(&self, material: &Material) -> bool {
        if !self.skip_translucent {
            return true;
        }
        material.blending == Blending::Normal
            && !(material.transparent && material.opacity < 0.75)
            && material.depth_write
    }

    /// Bakes one drawable mesh into `out` through `matrix`, optionally tinted per
    /// instance.
    fn bake_mesh(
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

        let mut base = hex_linear(material.color.0);
        if let Some(t) = tint {
            base *= DVec3::new(t[0] as f64, t[1] as f64, t[2] as f64);
        }
        let emissive = hex_linear(material.emissive.0) * material.emissive_intensity as f64;
        let vertex_colors = material.vertex_colors && mesh.colors.len() == count;

        // Mip level per vertex: the texture's texels across the triangles round it,
        // so a wall's brick averages out and an atlas cell keeps its colour; or, when
        // textured, the image and its UVs.
        let map = material.map.clone().filter(|_| mesh.uvs.len() == count);
        let tile = DVec2::new(self.pickup_tile[0] as f64, self.pickup_tile[1] as f64);
        let mut texel_color: Vec<DVec3> = vec![DVec3::ONE; count];
        let mut image = 0u16;
        let mut vertex_uvs: Vec<DVec2> = vec![DVec2::ZERO; count];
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
                image = self.image(map);
            }
            if image != 0 {
                for (i, out_uv) in vertex_uvs.iter_mut().enumerate() {
                    let t = uv(i);
                    *out_uv = DVec2::new(t.x, if flip_y { 1.0 - t.y } else { t.y });
                }
            } else if let Some(texture) = self.texture(map) {
                let (w, h, _) = texture.levels[0];
                let mut footprint = vec![0.0f64; count];
                for tri in indices.chunks_exact(3) {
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

        let paint = paint_mode(material);
        let color_of = |i: usize| {
            if let Some(paint) = &paint {
                if let Some(color) = paint.color(mesh.colors.get(i)) {
                    return color;
                }
            }
            let mut color = base * texel_color[i];
            if vertex_colors {
                let c = mesh.colors[i];
                color *= DVec3::new(c[0] as f64, c[1] as f64, c[2] as f64);
            }
            color + emissive
        };

        let first_index = out.indices.len();
        if flat {
            for tri in indices.chunks_exact(3) {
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
                out.textures.push(image);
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
            for tri in indices.chunks_exact(3) {
                out.textures.push(image);
                if mirrored {
                    out.indices
                        .extend([start + tri[0], start + tri[2], start + tri[1]]);
                } else {
                    out.indices
                        .extend([start + tri[0], start + tri[1], start + tri[2]]);
                }
            }
        }
        // Double-sided materials get their back faces too: Roblox culls them.
        if material.side != sloppy_core::scene::Side::Front {
            let back: Vec<u32> = out.indices[first_index..]
                .chunks_exact(3)
                .flat_map(|t| [t[0], t[2], t[1]])
                .collect();
            // Back faces share the front's vertices; their lighting uses the front
            // normal, which reads as a darker inside, close enough for leaves and cloth.
            let back_triangles = back.len() / 3;
            out.indices.extend(back);
            out.textures
                .extend(std::iter::repeat_n(image, back_triangles));
        }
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
        if let Some(drawable) = &node.drawable {
            if self.drawn(&drawable.material) {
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
}

/// Splits `root` at every node `split` names into pieces, the root first.
pub fn pieces(baker: &mut Baker, root: &Node, split: &dyn Fn(&str) -> bool) -> Vec<Piece> {
    let mut out = vec![Piece {
        name: "root".into(),
        parent: None,
        local: DMat4::IDENTITY,
        mesh: Baked::default(),
        hidden: false,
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
        let mut mesh = Baked::default();
        let stop = |n: &Node| split(&n.name);
        // Bake the joint's children in the joint's own frame (its drawable too).
        let joint_only = Node {
            position: DVec3::ZERO,
            rotation: glam::DQuat::IDENTITY,
            scale: DVec3::ONE,
            visible: true,
            ..node.clone()
        };
        baker.bake_into(&joint_only, DMat4::IDENTITY, &mut mesh, &stop);
        // Undo the joint's own scale in its frame: Roblox frames carry none, so the
        // mesh keeps it.
        let scale = DMat4::from_scale(node.scale);
        for p in &mut mesh.positions {
            *p = scale.transform_point3(*p);
        }
        let unscaled = world * DMat4::from_scale(node.scale).inverse();
        out.push(Piece {
            name: node.name.clone(),
            parent: Some(piece),
            local: piece_world.inverse() * unscaled,
            mesh,
            hidden: !node.visible,
        });
        piece = out.len() - 1;
        piece_world = unscaled;
    }
    for child in &node.children {
        collect_joints(baker, child, world, piece, piece_world, out, split, false);
    }
}
