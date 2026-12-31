//! The browser renderer: device and canvas, resources, per-frame culling and draw
//! lists, and the shadow → reflection → main → output passes.
//!
//! # Drawing model
//!
//! - `add_model` prepares a `Node` tree once (see `crate::model`); `add_instance`
//!   places it any number of times. Per instance: world transform, visibility,
//!   opacity (below 1, for a model added with `add_fading_model`, it draws blended
//!   in the transparent list and its shadow dithers away), tint, four effect
//!   floats, and local transform/visibility
//!   overrides for named joints (turret yaw, barrel pitch/recoil, wheels,
//!   suspension). Every visible part is culled by its bounding sphere per view,
//!   and instances sharing a mesh and material draw as one instanced call.
//! - `add_scenery` bakes static scenery into world-space batches per material and
//!   spatial cell; repeated meshes and `Drawable.instances` become static
//!   instanced draws whose records upload once.
//! - `Lifetime::Round` models, instances and scenery are released by
//!   `reset_round`; `Lifetime::Shared` ones persist. GPU meshes and materials keyed
//!   by `Arc` identity outlive resets while their `Arc` is still held elsewhere.
//! - Meshes have no buffers of their own: they share vertex and index pages
//!   (`crate::mesh_pages`, `resources.rs`) with absolute indices, so every draw
//!   passes `base_vertex` 0 and a pass rebinds only when the page changes. Draws
//!   bind a page's written prefix, never all of it. A general page left empty is
//!   destroyed at the next frame's collection, a batch or own page with its last
//!   mesh.
//! - Pipelines are cached forever. `prepare_step` compiles the scene's variants
//!   in the background (WebGPU `createRenderPipelineAsync`, WebGL
//!   `KHR_parallel_shader_compile`); call it until nothing remains, then `warm_up`,
//!   before the first gameplay frame. A variant first met while drawing compiles
//!   synchronously and counts as a late pipeline.
//!
//! # Backends
//!
//! Everything above is shared. The browser API is one module chosen at build time:
//! `webgpu` (wgpu on the browser's WebGPU) or `webgl` (WebGL2 through glow, with its
//! own GL state cache). Both offer the same few concrete types (`Gpu`, `Frame`,
//! `Pipelines`, mesh pages, material bindings, instance stores, textures), and
//! their `Frame` draws the draw lists this module builds.

mod context;
mod inspect;
mod lut;
mod pools;
mod resources;
mod textures;
#[cfg(feature = "webgl")]
mod webgl;
#[cfg(not(feature = "webgl"))]
mod webgpu;

#[cfg(feature = "webgl")]
use webgl as backend;
#[cfg(not(feature = "webgl"))]
use webgpu as backend;

pub use crate::presentation::theme::Atmosphere;
pub use backend::RenderTarget;
pub use context::GRAPHICS_API;
pub use inspect::InstanceState;
pub use pools::PoolId;
#[cfg(target_arch = "wasm32")]
pub use textures::TexturePrefetch;
#[cfg(not(target_arch = "wasm32"))]
pub use textures::{AssetFiles, set_asset_files};
pub use textures::{FILE_CROPS, FileCrop};
pub use textures::{ImageData, image_data};

use std::collections::HashMap;
use std::sync::Arc;

use bytemuck::{Pod, Zeroable};
use glam::{Mat4, Vec2, Vec3};
use sloppy_core::geometry::Mesh;
use sloppy_core::scene::{Blending, Effect, Node, Side, TextureRef, TextureSource};

use crate::atmosphere_map::cloud_tile_offset;
use crate::camera::{
    Coverage, Frustum, PerspectiveCamera, ShadowCamera, ShadowReach, Sphere, mirror_view,
    transformed_box,
};
use crate::color::{hex_to_linear, hex_to_linear_scaled};
use crate::draw_list::{
    ClassOrder, Draw, DrawListBuilder, DrawState, InstanceRecord, MAIN_VIEW, REFLECTION_VIEW,
    SHADOW_VIEW, VIEW_COUNT, ViewDraws,
};
use crate::effects::bakes::water_pages;
use crate::effects::walls::LightBlocker;
use crate::effects::{EffectDefinition, EffectRegistry};
use crate::material::MaterialInterner;
use crate::mesh_pages::MeshRange;
use crate::model::{
    CullTree, InstanceData, MergedPart, ModelNode, PartMesh, PreparedModel, Segment, cut_scenery,
    prepare_combined, prepare_combined_owned, prepare_merged, prepare_model, prepare_scenery,
    prepare_scenery_owned,
};
use crate::presentation::theme::SHADOW_DEPTH;
use crate::presentation::theme::{Grade, Tone};
use crate::quality::{Tier, TierFeatures};
use crate::reflection_cull::{REFLECTION_SMEAR_REACH, ReflectionMask, WaterFootprint};
use crate::shader::{PipelineKey, ShaderKey};
use crate::shadow_merge::{
    MAX_STILL_GROUP_VERTICES, MIN_CACHED_SHADOW_TRIANGLES, MergeKind, ShadowGroup, ShadowPlan,
    caster_triangles, merged_draw_order, plan_shadows, shadow_merge_kind,
};
use backend::{Frame, Gpu, Pipelines, WaterGpu};
use pools::PoolEntry;
use resources::{MaterialStore, MeshStore};
use textures::TextureStore;

/// MSAA samples of the main view and the water reflection with multisampling on.
/// WebGL takes the most up to this that its float targets support
/// (`webgl/context.rs` `sample_count`). Without multisampling (`Renderer::new`'s
/// `msaa`, touch tablets) both draw single-sampled: WebGPU offers only 1 or 4.
pub const SAMPLE_COUNT: u32 = 4;

/// Whether a resource survives `reset_round`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Lifetime {
    /// Kept across rounds (cached models, themed scenery).
    Shared,
    /// Released by `reset_round` (per-round tanks, cover, effects).
    Round,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct ModelId {
    index: u32,
    generation: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct InstanceId {
    index: u32,
    generation: u32,
}

/// Scenery prepared for upload ([`Renderer::prepare_pending_scenery`]) that is not on
/// the GPU yet ([`Renderer::add_pending_scenery`]).
pub struct PendingModel {
    prepared: PreparedModel,
    merge: ShadowPlan,
}

/// Three linear `Fog`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Fog {
    pub color: u32,
    pub near: f32,
    pub far: f32,
}

/// Background, fog and lights, with Three's conventions: sRGB hex colors,
/// intensities multiply colors without π, the hemisphere light points up.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Environment {
    pub background: u32,
    pub fog: Option<Fog>,
    pub sky_color: u32,
    pub ground_color: u32,
    pub hemisphere_intensity: f32,
    pub sun_color: u32,
    pub sun_intensity: f32,
    pub sun_position: Vec3,
    pub sun_target: Vec3,
    /// Tone-mapping exposure (Three `toneMappingExposure`).
    pub exposure: f32,
    /// Strength of the sky's specular reflection on lit surfaces; 0 keeps
    /// Three's hemisphere-only fill, which the labs' reference frames use.
    pub reflections: f32,
}

impl Default for Environment {
    /// The village theme from `presentation.ts` `reset()`.
    fn default() -> Self {
        Self {
            background: 0xaacbc2,
            fog: Some(Fog {
                color: 0xaacbc2,
                near: 210.0,
                far: 380.0,
            }),
            sky_color: 0xbdd5f5,
            ground_color: 0x75859b,
            hemisphere_intensity: 1.65,
            sun_color: 0xffd59b,
            sun_intensity: 2.8,
            sun_position: Vec3::new(-45.0, 68.0, 25.0),
            sun_target: Vec3::ZERO,
            exposure: 1.0,
            reflections: 0.0,
        }
    }
}

/// The sun's shadow map. The camera's position and target are replaced by the
/// sun's each frame, like Three's `DirectionalLightShadow.updateMatrices`; its box
/// and depth range come from here.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct SunShadow {
    pub enabled: bool,
    pub map_size: u32,
    pub camera: ShadowCamera,
    pub bias: f32,
    pub normal_bias: f32,
    /// PCF filter radius in texels (Three `shadow.radius`).
    pub radius: f32,
    /// No surface that receives the shadow lies below this height, so a caster
    /// matters only when its shadow reaches a view above it ([`ShadowReach`]).
    /// Negative infinity draws every caster in the box.
    pub receiver_floor: f32,
}

impl Default for SunShadow {
    /// `createLighting` + `defaultSunShadow` (arena half 60 + 10).
    fn default() -> Self {
        Self {
            enabled: true,
            map_size: 2048,
            camera: ShadowCamera::square(
                Vec3::new(-45.0, 68.0, 25.0),
                Vec3::ZERO,
                70.0,
                0.5,
                SHADOW_DEPTH,
            ),
            bias: -0.0002,
            normal_bias: 0.05,
            radius: 1.0,
            receiver_floor: f32::NEG_INFINITY,
        }
    }
}

/// Three `PointLight` (muzzle flashes, explosions).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PointLight {
    pub position: Vec3,
    pub color: u32,
    pub intensity: f32,
    /// Cutoff distance; 0 is unlimited.
    pub distance: f32,
    pub decay: f32,
    /// Whether its light wraps past the terminator (a fire's wide glow); a point
    /// flash's does not.
    pub wraps: bool,
    /// The wall box that hides what lies behind it from this light.
    pub blocker: Option<LightBlocker>,
}

pub const MAX_POINT_LIGHTS: usize = 4;

/// Half-extent of the arena apron that hides the water (`waterInView`).
const CALM_EXTENT: f32 = 62.0;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum WaterShore {
    /// The harbor, its quays and hulls laid out in a baked field.
    Basin,
    /// Village creek: shallows along both banks of `uv.x`.
    Creek,
}

/// Planar-reflection water (`water-surface.ts`).
#[derive(Clone, Debug)]
pub struct WaterSettings {
    /// The surface in world XZ at y = 0; drawn at `height`.
    pub mesh: Arc<Mesh>,
    pub height: f32,
    pub distortion_scale: f32,
    /// Wave clock = time × this.
    pub time_scale: f32,
    pub sun_direction: Vec3,
    pub sun_color: u32,
    pub shore: WaterShore,
    pub reflection: bool,
    /// Reflection target edge in pixels (the original Water used 512).
    pub reflection_size: u32,
    /// Skip the reflection while the view's four corner rays all land on the
    /// plane within this half-extent (only the apron is in view,
    /// `WaterSurface.waterInView`); 0 always reflects.
    pub calm_extent: f32,
}

impl WaterSettings {
    pub fn harbor(mesh: Arc<Mesh>) -> Self {
        Self {
            mesh,
            height: -2.2,
            distortion_scale: 1.8,
            time_scale: 0.7,
            sun_direction: Vec3::new(-45.0, 55.0, 25.0).normalize(),
            sun_color: 0xffdcc0,
            shore: WaterShore::Basin,
            reflection: true,
            reflection_size: 512,
            calm_extent: CALM_EXTENT,
        }
    }

    pub fn creek(mesh: Arc<Mesh>) -> Self {
        Self {
            mesh,
            height: -2.65,
            distortion_scale: 0.65,
            time_scale: 0.65,
            // The bearing and height of the village sun (`presentation::theme`).
            sun_direction: Vec3::new(-52.0, 45.0, 20.0).normalize(),
            sun_color: 0xffebce,
            shore: WaterShore::Creek,
            reflection: true,
            reflection_size: 512,
            calm_extent: CALM_EXTENT,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct PrepareProgress {
    /// Pipelines compiled by this call.
    pub compiled: u32,
    /// Pipelines the registered scene still needs.
    pub remaining: u32,
    /// Pipelines compiling in the background; later calls create them.
    pub compiling: u32,
}

/// Counters for "Stats for nerds". Draw calls and triangles cover every pass of
/// the last frame; resource counts and bytes are current allocations.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct RenderStats {
    pub draw_calls: u32,
    pub triangles: u64,
    pub shadow_draw_calls: u32,
    pub reflection_draw_calls: u32,
    pub shadow_triangles: u64,
    pub reflection_triangles: u64,
    /// Ambient occlusion's depth pass (`OCCLUSION_DEPTH_PASS`): a depth draw per
    /// opaque draw of the main view, apart from the main pass's own.
    pub occlusion_draw_calls: u32,
    pub occlusion_triangles: u64,
    pub main_triangles: u64,
    /// Instance records written this frame.
    pub instance_records: u32,
    pub pipelines: u32,
    pub shader_modules: u32,
    /// Pipelines compiled while drawing (a warm-up miss if nonzero after prepare).
    pub late_pipelines: u32,
    pub meshes: u32,
    /// Shared meshes nothing draws or holds; zero after a frame.
    pub unused_meshes: u32,
    pub materials: u32,
    pub textures: u32,
    pub textures_pending: u32,
    pub buffers: u32,
    pub models: u32,
    pub instances: u32,
    pub draw_classes: u32,
    /// Estimated GPU bytes: mesh pages, textures, attachments, shadow map, instances.
    pub gpu_bytes: u64,
    /// Mesh page bytes no mesh uses (included in `gpu_bytes`).
    pub mesh_slack_bytes: u64,
    /// Instance pools registered, and the instances they drew last frame.
    pub pools: u32,
    pub pool_instances: u32,
}

/// WGSL `Frame`.
#[repr(C)]
#[derive(Clone, Copy, Debug, Pod, Zeroable)]
struct FrameUniform {
    view_projection: [f32; 16],
    view: [f32; 16],
    shadow_matrix: [f32; 16],
    camera_position: [f32; 4],
    fog_color: [f32; 4],
    fog_range: [f32; 4],
    sky_color: [f32; 4],
    ground_color: [f32; 4],
    sun_direction: [f32; 4],
    sun_color: [f32; 4],
    shadow: [f32; 4],
    viewport: [f32; 4],
    camera_right: [f32; 4],
    camera_up: [f32; 4],
    point_lights: [[f32; 8]; MAX_POINT_LIGHTS],
    sky_rays: [f32; 16],
    sky_zenith: [f32; 4],
    sky_horizon: [f32; 4],
    sky_sun: [f32; 4],
    cloud_lit: [f32; 4],
    cloud_shade: [f32; 4],
    haze: [f32; 4],
    haze_shape: [f32; 4],
    aerial: [f32; 4],
    ridge: [f32; 4],
    ridge_shape: [f32; 4],
    ridge_near: [f32; 4],
    ridge_summit: [f32; 4],
    haze_far: [f32; 4],
    ground: [f32; 4],
    quality: [f32; 4],
    penumbra_u: [f32; 4],
    penumbra_v: [f32; 4],
    penumbra_depth: [f32; 4],
    penumbra_steps: [f32; 4],
    sun_heading: [f32; 4],
    bounce: [f32; 4],
    rim: [f32; 4],
    cloud_tiles: [f32; 4],
    light_blocks: [[f32; 4]; 5],
}

/// WGSL `Output` (`output.wgsl`): exposure, bloom, occlusion, the grade, the
/// upscale from the scene's size to the canvas's and the dialog backdrop's blur. The
/// backend fills in the row mapping (`settings.y`, `settings.z`).
#[repr(C)]
#[derive(Clone, Copy, Debug, Pod, Zeroable)]
struct OutputUniform {
    settings: [f32; 4],
    lift: [f32; 4],
    gamma: [f32; 4],
    gain: [f32; 4],
    effects: [f32; 4],
    tone: [f32; 4],
    hues: [f32; 4],
    shadows: [f32; 4],
    highlights: [f32; 4],
    detail: [f32; 4],
    curve: [f32; 4],
    backdrop: [f32; 4],
    backdrop_offsets: [f32; 4],
    backdrop_weights: [f32; 4],
}

/// The page's dialog backdrop, `backdrop-filter: blur(2px) saturate(0.9)`: the arena
/// behind pause, the results, Settings and a room's menu blurs by a Gaussian of this
/// standard deviation in CSS pixels, then keeps this share of its saturation (CSS
/// `saturate()`).
pub const BACKDROP_BLUR_CSS_PX: f32 = 2.0;
const BACKDROP_SATURATION: f32 = 0.9;
/// The widest backdrop blur, in canvas pixels, whose taps read every texel pair.
const BACKDROP_EXACT_SIGMA: f32 = 3.0;

/// The backdrop blur's weights for one of its separable passes (`backdrop_blur` in
/// `output.wgsl`): the centre texel's, and for each of the bilinear taps either side
/// the distance in texels and weight of the texel pair it reads, so two texels cost
/// one tap. Four pairs reach eight texels, over 2.8 standard deviations of a blur up
/// to [`BACKDROP_EXACT_SIGMA`]; a wider one (a 2x canvas: 4 pixels) spreads the same
/// taps over a coarser grid, which a blur hides. The weights sum to one.
fn backdrop_kernel(sigma: f32) -> ([f32; 4], [f32; 4], [f32; 4]) {
    let stride = (sigma / BACKDROP_EXACT_SIGMA).max(1.0);
    let sigma = sigma / stride;
    let gaussian = |x: f32| (-0.5 * (x / sigma).powi(2)).exp();
    let mut offsets = [0.0; 4];
    let mut weights = [0.0; 4];
    for (pair, (offset, weight)) in offsets.iter_mut().zip(&mut weights).enumerate() {
        let near = (2 * pair + 1) as f32;
        let (a, b) = (gaussian(near), gaussian(near + 1.0));
        *weight = a + b;
        *offset = stride * (near * a + (near + 1.0) * b) / (a + b);
    }
    let total = 1.0 + 2.0 * weights.iter().sum::<f32>();
    let centre = 1.0 / total;
    (
        [centre, BACKDROP_SATURATION, 0.0, 0.0],
        offsets,
        weights.map(|weight| weight / total),
    )
}

/// The cast shadow's blocker search (`standard.wgsl` `search_casters`): the steepest
/// receiver slope it follows, metres of depth per texel; the depth gap it ignores and
/// the depth steps that sort casters by how far up the sun's ray they stand, metres.
const RECEIVER_SLOPE_LIMIT: f32 = 0.6;
const BLOCKER_TOLERANCE: f32 = 0.06;
const BLOCKER_STEPS: [f32; 3] = [1.0, 2.5, 5.0];

/// The blocker search's terms in the sun's shadow map (`Frame` `penumbra_*`), the
/// same for every receiver, from `shadow_matrix` (world to map UV and depth) and the
/// map's size in texels. The light's projection is orthographic, so its rows are
/// orthogonal and a receiving plane's depth slope per map texel follows from their
/// dot products with the plane's normal: each row over its squared length (u negated
/// and both over the size, for texels along u and the flipped v), and one metre in
/// depth units for the limit, the tolerance and the steps.
fn penumbra_terms(shadow_matrix: Mat4, size: f32) -> [[f32; 4]; 4] {
    let row = |index| shadow_matrix.row(index).truncate();
    let (u, v, depth) = (row(0), row(1), row(2));
    let metre = depth.length();
    let u = -u / (u.length_squared() * size);
    let v = v / (v.length_squared() * size);
    let depth = depth / depth.length_squared();
    [
        [u.x, u.y, u.z, RECEIVER_SLOPE_LIMIT * metre],
        [v.x, v.y, v.z, BLOCKER_TOLERANCE * metre],
        [depth.x, depth.y, depth.z, 0.0],
        [
            BLOCKER_STEPS[0] * metre,
            BLOCKER_STEPS[1] * metre,
            BLOCKER_STEPS[2] * metre,
            0.0,
        ],
    ]
}

/// The filmic curve's terms for `output.wgsl` `filmic`: x its toe power, y the
/// shoulder, zw the curve's b and c, which land scene mid grey on `tone.mid` and
/// `tone.white` on 1 (all zero for ACES).
fn tone_curve(tone: &Tone) -> [f32; 4] {
    if tone.contrast <= 0.0 {
        return [0.0; 4];
    }
    const SCENE_MID: f32 = 0.18;
    let (a, d) = (tone.contrast, tone.shoulder);
    let mid = SCENE_MID.powf(a);
    let mid_shoulder = SCENE_MID.powf(a * d);
    let white = tone.white.powf(a);
    let white_shoulder = tone.white.powf(a * d);
    let b = (white - mid / tone.mid) / (white_shoulder - mid_shoulder);
    let c = white - white_shoulder * b;
    [a, d, b, c]
}

/// WGSL `Occlusion` (`occlusion.wgsl`).
#[repr(C)]
#[derive(Clone, Copy, Debug, Pod, Zeroable)]
struct OcclusionUniform {
    view_projection: [f32; 16],
    inverse_view_projection: [f32; 16],
    settings: [f32; 4],
    depth_terms: [f32; 4],
}

/// Levels of the bloom chain, from a quarter of the canvas size down to a sixteenth:
/// a glow reaching a few tank lengths at most, so a blast never veils the whole
/// frame, in five small passes. The prefilter reads the full-size frame straight
/// into the quarter level (each of its four bilinear taps averages 2×2 texels), so no
/// pass fills half the canvas. Level `n` is the canvas size shifted right by
/// `BLOOM_FIRST_SHIFT + n`.
const BLOOM_LEVELS: usize = 3;
const BLOOM_FIRST_SHIFT: usize = 2;
/// The ambient occlusion target is the canvas size divided by this. Occlusion is soft,
/// low-frequency shade and the output pass spreads it over a tent six texels wide, so a
/// quarter-size target looks the same as a half-size one at a quarter of the probes
/// (about 1 ms less GPU time at 3840×2160).
const OCCLUSION_DOWNSCALE: u32 = 4;
/// The occlusion's blur (`output.wgsl` `occlusion_blur`) for an occlusion of
/// `width` × `height` texels: one texel per corner the output pass reads, the
/// corner nearest each scene pixel, which can lie a whole texel past the last when
/// the scene's size is no multiple of the downscale.
fn blurred_occlusion_size(width: u32, height: u32) -> (u32, u32) {
    (width + 2, height + 2)
}

/// Ambient occlusion: the reach of its probes and the depth gap they ignore, in
/// metres; where it fades out with view distance; and its contrast power.
const OCCLUSION_RADIUS: f32 = 1.8;
const OCCLUSION_BIAS: f32 = 0.05;
const OCCLUSION_FADE: (f32, f32) = (110.0, 200.0);
const OCCLUSION_POWER: f32 = 1.8;
/// The clouds' strength in the water's mirror: faint, as a rippled surface seen
/// from above would blur them into the sky's tone rather than mirror their contrast.
const REFLECTED_CLOUDS: f32 = 0.22;
/// Output dither amplitude in 8-bit steps, against banding in the sky gradient.
const OUTPUT_DITHER: f32 = 1.0;
/// The output's gamut fit (`output.wgsl` `fit_gamut`): how much of the way colors
/// beyond the gamut desaturate rather than clip, and where the brightest channel's
/// shoulder begins.
const GAMUT_LIFT: f32 = 0.15;
const GAMUT_SHOULDER: f32 = 0.8;
/// How quickly a bright bloom saturates: its share halves at this reciprocal luminance.
const BLOOM_LIMIT: f32 = 0.4;
/// Sharpening the output adds per unit of scale below 1 when it upsamples a smaller
/// scene, against the bilinear filter's softness (at most fully sharpened).
const UPSCALE_SHARPEN: f32 = 0.8;

/// WGSL `Water`.
#[repr(C)]
#[derive(Clone, Copy, Debug, Pod, Zeroable)]
struct WaterUniform {
    sun_direction: [f32; 4],
    sun_color: [f32; 4],
    settings: [f32; 4],
}

/// A linear tint scaled to unit luminance, so it shifts hue without brightening.
fn unit_luminance(color: u32) -> [f32; 3] {
    let [r, g, b] = hex_to_linear(color);
    let luminance = (0.2126 * r + 0.7152 * g + 0.0722 * b).max(1e-4);
    [r / luminance, g / luminance, b / luminance]
}

fn rgb4(rgb: [f32; 3], w: f32) -> [f32; 4] {
    [rgb[0], rgb[1], rgb[2], w]
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
struct ClassKey {
    mesh: u32,
    material: u32,
    receive_shadow: bool,
    faded: bool,
    /// The instance pool that owns this class, whose draws read the pool's own
    /// instance buffer; `None` for model parts.
    pool: Option<u32>,
    /// Whether it draws into ambient occlusion's depth pass.
    occludes: bool,
}

/// A mesh + material + pipeline combination that instances batch under.
struct ClassEntry {
    key: ClassKey,
    transparent: bool,
    main_key: PipelineKey,
    /// Transparent double-sided materials draw back faces first, then front
    /// faces, like Three's two-pass `DoubleSide` transparency.
    back_key: Option<PipelineKey>,
    shadow_key: PipelineKey,
    /// An opaque class that writes depth draws into ambient occlusion's depth pass
    /// (backends with `OCCLUSION_DEPTH_PASS`) with its depth-only shadow shader, but
    /// the faces the main view draws.
    depth_key: Option<PipelineKey>,
    /// Its effect stays out of ambient occlusion (`EffectDefinition::skips_occlusion`):
    /// it has no depth draws, and on WebGL2 its main draws follow the depth copy.
    skips_occlusion: bool,
    main: Option<u32>,
    back: Option<u32>,
    shadow: Option<u32>,
    depth: Option<u32>,
    /// Whether its shadow and occlusion-depth draws need its own material bound
    /// ([`ShaderKey::reads_own_material`]); most depth-only casters do not. WebGL
    /// reads it from the linked program instead.
    #[cfg_attr(feature = "webgl", allow(dead_code))]
    shadow_material: bool,
    #[cfg_attr(feature = "webgl", allow(dead_code))]
    depth_material: bool,
    /// Parts using this class that cast shadows.
    casters: u32,
    users: u32,
}

impl ClassEntry {
    /// Its pipeline slots and the keys that fill them: main always, back for
    /// two-pass transparency, shadow while a part casts, depth for ambient
    /// occlusion. Warm-up draws occlusion whatever the quality tier, and Auto may
    /// raise the tier to one with occlusion mid-round, so its depth variants are
    /// prepared with the rest.
    fn pipeline_slots(&mut self) -> [(&mut Option<u32>, Option<&PipelineKey>); 4] {
        [
            (&mut self.main, Some(&self.main_key)),
            (&mut self.back, self.back_key.as_ref()),
            (
                &mut self.shadow,
                (self.casters > 0).then_some(&self.shadow_key),
            ),
            (&mut self.depth, self.depth_key.as_ref()),
        ]
    }
}

struct PartEntry {
    node: usize,
    local: Mat4,
    class: u32,
    faded_class: Option<u32>,
    /// Whether `class` draws blended (the faded class always does), kept here so
    /// building the draw lists reads no class.
    transparent: bool,
    cast_shadow: bool,
    render_order: i32,
    frustum_culled: bool,
    /// Mesh-space bounds.
    bounds: Sphere,
    instances: Option<Vec<InstanceData>>,
    /// A part merged across a combined model's fixed joints: each joint's share of
    /// its mesh, drawn in runs of the joints that show and are in view.
    segments: Option<Vec<Segment>>,
    /// A static scenery part's ranges by place, drawn in runs of those in view.
    cull: Option<CullTree>,
    /// Its shadow draws from the model's merged casters (unless faded).
    merged_shadow: bool,
    fixed_shadow: bool,
}

/// Merged shadow-caster pipelines by drawn side (see `shadow_merge.rs`).
const SHADOW_MERGED_SIDES: [Side; 3] = [Side::Front, Side::Back, Side::Double];

/// The merged shadow pipeline for a drawn side; cutout pipelines follow the
/// depth-only ones.
fn shadow_merged_index(side: Side, cutout: bool) -> usize {
    let side = match side {
        Side::Front => 0,
        Side::Back => 1,
        Side::Double => 2,
    };
    side + if cutout { SHADOW_MERGED_SIDES.len() } else { 0 }
}

/// The output and merged shadow pipelines every arena draws with, as the backend's
/// pipeline type. The water's are made only for arenas with water (`set_water`).
struct FixedPipelines<P> {
    output: P,
    /// The far-plane sky of the main view and the reflection.
    sky: P,
    /// Bloom prefilter and downsample, then additive upsample
    /// ([`BloomPass::pipeline`]): one fragment stage (`fs_bloom`) that the instance
    /// index tells which pass it draws, so the first two are one pipeline.
    bloom: [P; 2],
    /// Screen-space ambient occlusion, and its blur for the output pass.
    occlusion: P,
    occlusion_blur: P,
    /// The dialog backdrop's blur passes, into the canvas's format.
    backdrop: P,
    /// Merged casters, depth-only then alpha-tested, indexed by
    /// `shadow_merged_index`.
    shadow_merged: Vec<P>,
}

impl<P> FixedPipelines<P> {
    fn count(&self) -> usize {
        7 + self.shadow_merged.len()
    }
}

/// The bloom chain's passes, the instance index each draws with (`fs_bloom` in
/// `output.wgsl`).
#[derive(Clone, Copy)]
enum BloomPass {
    Prefilter = 0,
    Down = 1,
    Up = 2,
    /// The occlusion's blur for the output pass (`FixedPipelines::occlusion_blur`),
    /// which shares the stage.
    OcclusionBlur = 3,
    /// The dialog backdrop's blur along the rows of the output pass's picture, then
    /// down its columns and desaturated into the canvas (`FixedPipelines::backdrop`).
    BackdropRows = 4,
    BackdropColumns = 5,
}

impl BloomPass {
    /// Its pipeline in `FixedPipelines::bloom`: the prefilter and downsample write
    /// alike, the upsample adds onto its target.
    #[cfg(feature = "webgl")]
    fn pipeline(self) -> usize {
        match self {
            Self::Up => 1,
            _ => 0,
        }
    }
}

/// A merged, depth-only caster mesh (`shadow_merge.rs`).
struct ShadowMesh {
    /// Its `ShadowVertex` vertices and absolute indices in the mesh pages.
    range: MeshRange,
    /// Index into `Pipelines::shadow_merged`.
    pipeline: usize,
    /// Cutout groups: the material (store index) whose map and cutoff apply.
    material: Option<u32>,
    /// World bounds (scenery only; models cull per instance).
    bounds: Sphere,
}

/// Where a merged shadow draw's records start.
#[derive(Clone, Copy)]
enum MergedBase {
    /// An absolute record (static scenery reads the identity record 0).
    Static(u32),
    /// An offset into this frame's merged records.
    Dynamic(u32),
}

#[derive(Clone, Copy)]
struct MergedItem {
    /// Its place in draw order, from its pipeline, the caster's mesh pages, model
    /// and group (`merged_draw_order`), the cached items of a group before the rest.
    order: u128,
    model: u32,
    group: u32,
    base: MergedBase,
    /// It draws into the cached fixed-scenery shadow rather than this frame's.
    cached: bool,
}

impl MergedItem {
    fn new(mesh: &ShadowMesh, model: u32, group: usize, base: MergedBase, cached: bool) -> Self {
        let group = group as u32;
        Self {
            // A handful of merged pipelines (`shadow_merged_index`). A group's posed
            // joints draw apart from its cached records (`InstanceEntry::posed`).
            order: merged_draw_order(
                mesh.pipeline as u32,
                mesh.range.vertex_page,
                mesh.range.index_page,
                model,
                group,
            ) << 1
                | u128::from(!cached),
            model,
            group,
            base,
            cached,
        }
    }
}

/// One merged shadow draw: instances `first..first + count` of the bases buffer.
#[derive(Clone, Copy)]
struct MergedDraw {
    model: u32,
    group: u32,
    first: u32,
    count: u32,
    cached: bool,
}

/// `FrameUniform::quality[0]` for a view whose shadows skip the blocker search for
/// their sky fill (`standard.wgsl` `search_casters`): the water reflection, where the
/// ripples blur it away. It moves the picture by at most 1/255 in a few hundred pixels.
const SKIP_BLOCKER_SEARCH: f32 = 1.0;

/// Shadow merge cells for static scenery, in metres.
const SHADOW_MERGE_CELL: f32 = 60.0;

/// The most indices of a static scenery part outside a view that a run draws through
/// to reach the next range in view (`CullTree::runs`): a draw saved for at most this
/// many indices of vertex work, which clipping then discards.
const CULL_BRIDGE_INDICES: u32 = 3 * 1024;

/// The record of a hidden part among a model's merged shadow slots: it moves every
/// vertex to the world origin, so the part's triangles have no area.
const ZERO_RECORD: InstanceRecord = InstanceRecord {
    world_rows: [[0.0; 4]; 3],
    tint: [0.0; 4],
    data: [0.0; 4],
};

/// Which of a still instance's merged shadow slots a block of records places
/// (`InstanceEntry::posed`); the others take [`ZERO_RECORD`].
#[derive(Clone, Copy, PartialEq, Eq)]
enum PosedSlots {
    All,
    /// Those of joints no pose moves, for the cached map.
    Still,
    /// Those of posed joints, for each frame's map.
    Posed,
}

struct ModelEntry {
    skeleton: PreparedModel,
    /// Its joints' world transforms at rest at the origin, the pose of every frame for
    /// an instance placed there and never posed (the round's combined covers, the
    /// scenery): worked out once, at the first such instance's draw.
    rest_joints: std::cell::OnceCell<Vec<Mat4>>,
    parts: Vec<PartEntry>,
    /// Merged shadow casters, and for movable models the parts (entry indices) and
    /// segments whose posed records fill slots 0.. (`None`: a part that was skipped).
    shadow: Vec<ShadowMesh>,
    shadow_slots: Vec<Option<(usize, Option<usize>)>>,
    /// Per slot: the group of `shadow` its vertices are in.
    shadow_slot_groups: Vec<u32>,
    owned_meshes: Vec<u32>,
    lifetime: Lifetime,
    scenery: bool,
    /// Its instances stand still and only show or hide their joints (a round's
    /// combined static covers), so its merged shadow is fixed between those changes:
    /// it draws into the cached fixed-scenery shadow with the scenery's.
    still: bool,
}

#[derive(Clone, Copy)]
struct StaticRange {
    first: u32,
    count: u32,
    bounds: Sphere,
}

struct InstanceEntry {
    model: u32,
    /// Its model is baked scenery (`ModelEntry::scenery`).
    scenery: bool,
    /// Its model's shadow is cached while nothing of it changes (`ModelEntry::still`).
    still: bool,
    lifetime: Lifetime,
    world: Mat4,
    visible: bool,
    opacity: f32,
    tint: [f32; 3],
    data: [f32; 4],
    reflected: bool,
    /// Per joint: the local transform replacing its rest pose. Empty until a joint is
    /// first posed (most instances never are: debris, wreck parts, pickups), and a
    /// joint past its end keeps its rest pose.
    overrides: Vec<Option<Mat4>>,
    /// How many joints `overrides` poses. A still instance's posed joints (a tree's
    /// crown shuddering from a hit) cast their merged shadow into each frame's map,
    /// and the cached one leaves them out, so it is rebuilt only when a joint starts
    /// or stops being posed, not on every frame of the motion.
    posed: u32,
    /// Per joint: whether it draws. Empty until a joint is first shown or hidden, and
    /// a joint past its end draws as its model's node says.
    node_visible: Vec<bool>,
    /// Scenery only: persistent records of its instanced parts.
    static_ranges: Vec<Option<StaticRange>>,
}

/// Generational slots, so a stale id never reaches a reused entry.
struct Slab<T> {
    slots: Vec<(u32, Option<T>)>,
    free: Vec<u32>,
}

impl<T> Default for Slab<T> {
    fn default() -> Self {
        Self {
            slots: Vec::new(),
            free: Vec::new(),
        }
    }
}

impl<T> Slab<T> {
    fn insert(&mut self, value: T) -> (u32, u32) {
        match self.free.pop() {
            Some(index) => {
                let slot = &mut self.slots[index as usize];
                slot.0 += 1;
                slot.1 = Some(value);
                (index, slot.0)
            }
            None => {
                self.slots.push((0, Some(value)));
                (self.slots.len() as u32 - 1, 0)
            }
        }
    }
    fn get(&self, index: u32, generation: u32) -> Option<&T> {
        self.slots
            .get(index as usize)
            .filter(|slot| slot.0 == generation)
            .and_then(|slot| slot.1.as_ref())
    }
    fn get_mut(&mut self, index: u32, generation: u32) -> Option<&mut T> {
        self.slots
            .get_mut(index as usize)
            .filter(|slot| slot.0 == generation)
            .and_then(|slot| slot.1.as_mut())
    }
    fn remove(&mut self, index: u32) -> Option<T> {
        let value = self.slots.get_mut(index as usize)?.1.take();
        if value.is_some() {
            self.free.push(index);
        }
        value
    }
    fn at(&self, index: u32) -> Option<&T> {
        self.slots
            .get(index as usize)
            .and_then(|slot| slot.1.as_ref())
    }
    fn at_mut(&mut self, index: u32) -> Option<&mut T> {
        self.slots
            .get_mut(index as usize)
            .and_then(|slot| slot.1.as_mut())
    }
    fn iter(&self) -> impl Iterator<Item = (u32, &T)> {
        self.slots
            .iter()
            .enumerate()
            .filter_map(|(index, slot)| slot.1.as_ref().map(|value| (index as u32, value)))
    }
    fn iter_mut(&mut self) -> impl Iterator<Item = &mut T> {
        self.slots.iter_mut().filter_map(|slot| slot.1.as_mut())
    }
    fn len(&self) -> usize {
        self.slots.iter().filter(|slot| slot.1.is_some()).count()
    }
}

struct Water {
    settings: WaterSettings,
    mesh: u32,
    normals: TextureRef,
    /// Its baked pages (`effects::bakes::water_pages`).
    pages: [TextureRef; 2],
    /// Its uniform, reflection target and bindings.
    gpu: WaterGpu,
    /// The texture store's generation its textures were bound at.
    generation: u64,
    bounds: Sphere,
    footprint: WaterFootprint,
}

struct ViewCull {
    active: bool,
    frustum: Frustum,
    /// For the reflection, the cells of it that water samples. They drop what the
    /// frustum, cropped to a rectangle around them all, keeps between a creek's bends.
    mask: Option<ReflectionMask>,
    origin: Vec3,
    forward: Vec3,
}

impl ViewCull {
    fn inactive() -> Self {
        Self {
            active: false,
            frustum: Frustum::from_view_projection(&Mat4::IDENTITY),
            mask: None,
            origin: Vec3::ZERO,
            forward: Vec3::NEG_Z,
        }
    }

    fn sees(&self, sphere: &Sphere) -> bool {
        self.frustum.intersects_sphere(sphere)
            && self.mask.as_ref().is_none_or(|mask| mask.covers(sphere))
    }
}

const INITIAL_INSTANCE_CAPACITY: u32 = 4096;
/// Merged shadow record bases the frame's buffer first holds.
const INITIAL_SHADOW_BASES: u32 = 1024;
const RECORD_SIZE: u64 = size_of::<InstanceRecord>() as u64;

pub struct Renderer {
    gpu: Gpu,
    /// The main view, shadow maps, view uniforms and instance records.
    frame: Frame,
    pipelines: Pipelines,
    /// A number per pipeline key ever named ([`pipeline_rank`]).
    ranks: HashMap<PipelineKey, u32>,
    effects: EffectRegistry,
    interner: MaterialInterner,
    textures: TextureStore,
    meshes: MeshStore,
    materials: MaterialStore,
    classes: Slab<ClassEntry>,
    class_index: HashMap<ClassKey, u32>,
    /// Opaque draws group by the GPU state their class binds, so consecutive draws
    /// skip pipeline, material, mesh page and pool changes
    /// (`backend::DRAW_GROUPING`). The order for the main and reflection views, which
    /// bind a class's main pipeline, and for the shadow view.
    class_order: [ClassOrder; 2],
    models: Slab<ModelEntry>,
    instances: Slab<InstanceEntry>,
    pools: Slab<PoolEntry>,
    /// Scratch for a pool's records raised over the ground (`sync_pool`).
    raised_records: Vec<InstanceRecord>,

    static_shadow_dirty: bool,
    cache_static_shadow: bool,
    static_shadow_draws: Vec<Draw>,
    static_merged_draws: Vec<MergedDraw>,
    static_records: Vec<InstanceRecord>,
    static_dirty: bool,
    /// A still model's instance came or went: the cached shadow's casters changed.
    still_changed: bool,

    environment: Environment,
    atmosphere: Atmosphere,
    sun_shadow: SunShadow,
    point_lights: [Option<PointLight>; MAX_POINT_LIGHTS],
    camera: PerspectiveCamera,
    water: Option<Water>,
    time: f32,

    builder: DrawListBuilder,
    /// Whether the parts of the model being registered draw into ambient
    /// occlusion's depth pass ([`Renderer::add_falling_debris_model`] clears it).
    occluding: bool,
    views: [ViewDraws; VIEW_COUNT],
    joints: Vec<Mat4>,
    joint_visible: Vec<bool>,
    /// Per joint of a posed still instance: whether it or a parent is posed.
    joint_posed: Vec<bool>,
    /// Per merged shadow group of a posed still instance: whether a posed slot is in it.
    posed_groups: Vec<bool>,
    culls: [ViewCull; VIEW_COUNT],
    shadow_reach: ShadowReach,
    /// The texels of the reflection the water samples this frame (`scissor`).
    reflection_scissor: [u32; 4],
    /// Merged shadow casters this frame: records, items, draws and their bases.
    merged_records: Vec<InstanceRecord>,
    merged_items: Vec<MergedItem>,
    merged_draws: Vec<MergedDraw>,
    shadow_bases: Vec<u32>,
    stats: RenderStats,
    /// The graphics tier's optional features (`crate::quality`).
    tier: Tier,
    features: TierFeatures,
    /// Scene pixels per canvas pixel along each axis; the output pass upsamples.
    render_scale: f32,
    /// The scene's size at full render scale against the canvas's (`set_scene_cap`).
    scene_cap: f32,
    /// The sun shadow map edge the arena asked for, before the tier's cap.
    requested_shadow_size: u32,
    /// A development multiplier on the scene's size, to make the GPU the bottleneck
    /// in a measurement (`debug_set_scene_load`); 1 otherwise.
    scene_load: f32,
    /// The quality controller asked for a canvas pacing reset that the next frame
    /// free of queued ones performs.
    pacing_reset_due: bool,
    /// The dialog backdrop's blur in canvas pixels of standard deviation; 0 while no
    /// dialog blurs the arena.
    backdrop_blur: f32,
    /// The output pass's uniform as last written (`write_output`).
    written_output: Option<OutputUniform>,
    /// Development switches a measurement flips within one page (`debug_set_off`).
    pub debug_off: DebugOff,
}

/// Passes, lights and effect pools a same-page A/B measurement turns off.
#[derive(Clone, Debug, Default)]
pub struct DebugOff {
    /// Labels of pools not drawn.
    pub pools: Vec<String>,
    pub bloom: bool,
    pub occlusion: bool,
    pub sky: bool,
    pub lights: bool,
    /// The whole atmosphere: sky, haze, cloud shadows, bloom, occlusion and grade.
    pub atmosphere: bool,
    /// The ground's macro relief, tone and bounce (`ground_macro`).
    pub ground: bool,
    /// The dialog backdrop's blur: the arena shows sharp behind a dialog.
    pub backdrop: bool,
    /// Custom effects whose draws the main view skips; "lit" and "unlit" name
    /// the plain standard and basic materials, "shadowed" every receiver.
    pub effects: Vec<String>,
}

/// What one frame draws, for the backend's passes: the draw lists of every view and
/// what their classes bind.
struct Scene<'a> {
    classes: &'a Slab<ClassEntry>,
    meshes: &'a MeshStore,
    materials: &'a MaterialStore,
    pipelines: &'a Pipelines,
    pools: &'a Slab<PoolEntry>,
    models: &'a Slab<ModelEntry>,
    views: &'a [ViewDraws; VIEW_COUNT],
    /// The main view's opaque draws before the first that stays out of ambient
    /// occlusion, which sort last (`DrawState::skips_occlusion`): WebGL2 copies the
    /// depth its occlusion reads after these.
    #[cfg_attr(not(feature = "webgl"), allow(dead_code))]
    main_occluders: usize,
    merged_draws: &'a [MergedDraw],
    static_shadow_draws: &'a [Draw],
    static_merged_draws: &'a [MergedDraw],
    water: Option<&'a Water>,
    /// Linear clear color of the main view and the reflection.
    background: [f32; 3],
    /// Redraw the cached fixed-scenery shadow first.
    rebuild_static: bool,
    /// Start the sun shadow from the cached fixed-scenery shadow instead of clearing it.
    copy_static: bool,
    reflection: bool,
    /// What the reflection pass draws into: the texels the water samples, as
    /// (x, y, width, height) with rows from the top (`ReflectionBounds::scissor`).
    reflection_scissor: [u32; 4],
    /// Draw the sky behind the main view and the reflection.
    sky: bool,
    /// Run the bloom chain, and the ambient occlusion pass.
    bloom: bool,
    occlusion: bool,
}

impl Renderer {
    /// Create the device and canvas context. `asset_base` prefixes `TextureSource::File`
    /// paths (the page's `BASE_URL`; natively, of the embedded files). `msaa` multisamples the main view and the water
    /// reflection; it is fixed for the renderer's life, since every pipeline is made
    /// for it. Fails when the build's graphics API is unavailable.
    pub async fn new(
        canvas: RenderTarget,
        asset_base: String,
        msaa: bool,
    ) -> Result<Renderer, String> {
        let (gpu, canvas) = Gpu::new(canvas, msaa).await?;
        // The texture store's mip blits queue to compile ahead of the fixed pipelines:
        // no texture uploads, and no bake draws, until they are ready, and Safari's
        // pipeline workers take their jobs in order.
        let textures = TextureStore::new(&gpu, asset_base);
        let pipelines = Pipelines::new(&gpu);
        let sun_shadow = SunShadow::default();
        let frame = Frame::new(&gpu, canvas, sun_shadow.map_size, INITIAL_INSTANCE_CAPACITY);
        // A target the browser cannot draw into fails here, where the page can tell
        // an unavailable API from other errors.
        if let Some(error) = gpu.error.get() {
            return Err(error);
        }
        Ok(Renderer {
            pipelines,
            ranks: HashMap::new(),
            effects: EffectRegistry::default(),
            interner: MaterialInterner::default(),
            textures,
            meshes: MeshStore::default(),
            materials: MaterialStore::default(),
            classes: Slab::default(),
            class_index: HashMap::new(),
            class_order: [0, 1].map(|_| ClassOrder::new(backend::DRAW_GROUPING)),
            models: Slab::default(),
            instances: Slab::default(),
            pools: Slab::default(),
            raised_records: Vec::new(),
            static_shadow_dirty: true,
            cache_static_shadow: false,
            static_shadow_draws: Vec::new(),
            static_merged_draws: Vec::new(),
            static_records: vec![InstanceRecord::IDENTITY],
            static_dirty: true,
            still_changed: false,
            environment: Environment::default(),
            atmosphere: Atmosphere::default(),
            sun_shadow,
            point_lights: [None; MAX_POINT_LIGHTS],
            camera: PerspectiveCamera::new(43.0, 0.1, 320.0),
            water: None,
            time: 0.0,
            builder: DrawListBuilder::default(),
            occluding: true,
            views: Default::default(),
            joints: Vec::new(),
            joint_visible: Vec::new(),
            joint_posed: Vec::new(),
            posed_groups: Vec::new(),
            culls: std::array::from_fn(|_| ViewCull::inactive()),
            shadow_reach: ShadowReach::everywhere(),
            reflection_scissor: [0; 4],
            merged_records: Vec::new(),
            merged_items: Vec::new(),
            merged_draws: Vec::new(),
            shadow_bases: Vec::new(),
            stats: RenderStats::default(),
            tier: Tier::High,
            features: Tier::High.features(),
            render_scale: 1.0,
            scene_cap: 1.0,
            requested_shadow_size: sun_shadow.map_size,
            scene_load: 1.0,
            pacing_reset_due: false,
            backdrop_blur: 0.0,
            written_output: None,
            debug_off: DebugOff::default(),
            frame,
            gpu,
        })
    }

    // ---------------------------------------------------------------- setup

    /// Resize the canvas drawing buffer (device pixels). Superseded attachments
    /// are destroyed immediately.
    pub fn resize(&mut self, width: u32, height: u32) {
        let scene = self.scene_size_for((width, height));
        self.frame.resize(&self.gpu, (width, height), scene);
    }

    /// The canvas drawing buffer's size in device pixels.
    pub fn size(&self) -> (u32, u32) {
        self.frame.size()
    }

    /// The size the scene renders at before the output pass upsamples it.
    pub fn scene_size(&self) -> (u32, u32) {
        self.frame.scene_size()
    }

    /// Draw the scene at most `cap` scene pixels per canvas pixel at full render scale
    /// (the scene's pixel ratio over the canvas's): the menus over it need a sharper
    /// canvas than the scene is worth. Takes effect at the next resize.
    pub fn set_scene_cap(&mut self, cap: f32) {
        self.scene_cap = cap.clamp(0.05, 1.0);
    }

    /// The scene's size for a canvas of `canvas` pixels at the render scale.
    fn scene_size_for(&self, canvas: (u32, u32)) -> (u32, u32) {
        let scale = f64::from(self.scene_cap * self.render_scale * self.scene_load);
        let side = |pixels: u32| ((f64::from(pixels) * scale).round() as u32).max(1);
        (side(canvas.0), side(canvas.1))
    }

    /// Draw with `tier`'s optional features, the scene at `scale` times the canvas's
    /// size (at most 1). A changed scale reallocates the scene's targets; a changed
    /// shadow cap, the shadow maps.
    pub fn set_quality(&mut self, tier: Tier, scale: f32) {
        self.tier = tier;
        self.features = tier.features();
        self.apply_shadow_size();
        let scale = scale.clamp(0.05, 1.0);
        if scale != self.render_scale {
            self.render_scale = scale;
            let (width, height) = self.size();
            self.resize(width, height);
        }
    }

    /// The tier and render scale in effect.
    pub fn quality(&self) -> (Tier, f32) {
        (self.tier, self.render_scale)
    }

    /// Blur the arena behind a dialog by a Gaussian of `sigma` canvas pixels
    /// ([`BACKDROP_BLUR_CSS_PX`] times the canvas's pixel ratio) and desaturate it, as
    /// the page's dialog backdrop did; 0 shows it sharp, and costs nothing. It takes
    /// effect at the next canvas frame, with or without a new scene: a dialog's first
    /// frame shows it blurred.
    pub fn set_backdrop_blur(&mut self, sigma: f32) {
        if sigma != self.backdrop_blur {
            self.backdrop_blur = sigma;
            self.write_output();
        }
    }

    /// Leave the scene out of the window's frames while the overlay covers all of it with
    /// opaque menus (Battle Setup), which saves the full-screen output pass. The last
    /// scene is kept, and shows again from the first frame that is not covered.
    pub fn set_scene_covered(&mut self, covered: bool) {
        self.frame.scene_covered = covered;
    }

    /// The largest texture edge the GPU offers.
    pub fn max_texture_size(&self) -> u32 {
        self.gpu.max_texture_size()
    }

    /// MSAA samples of the main view (0 or 1 without multisampling).
    pub fn samples(&self) -> u32 {
        self.gpu.samples
    }

    /// Multiply the scene's size by `load` on top of the render scale (development:
    /// makes the GPU the bottleneck so the quality controller has work to do).
    pub fn debug_set_scene_load(&mut self, load: f32) {
        self.scene_load = load.clamp(0.1, 4.0);
        let (width, height) = self.size();
        self.resize(width, height);
    }

    /// The first GPU validation error or device loss, if any.
    pub fn error(&self) -> Option<String> {
        self.gpu.error.get()
    }

    /// Add or replace a custom material effect; returns its id.
    pub fn register_effect(&mut self, effect: EffectDefinition) -> u16 {
        self.effects.register(effect)
    }

    pub fn set_environment(&mut self, environment: Environment) {
        // The sun places the shadow camera that the fixed scenery cache used.
        if environment.sun_position != self.environment.sun_position
            || environment.sun_target != self.environment.sun_target
        {
            self.static_shadow_dirty = true;
        }
        self.environment = environment;
    }

    pub fn environment(&self) -> &Environment {
        &self.environment
    }

    /// The sky, haze, bloom, occlusion and grade (off by default).
    pub fn set_atmosphere(&mut self, atmosphere: Atmosphere) {
        self.atmosphere = atmosphere;
    }

    pub fn atmosphere(&self) -> &Atmosphere {
        &self.atmosphere
    }

    pub fn set_sun_shadow(&mut self, shadow: SunShadow) {
        self.requested_shadow_size = shadow.map_size;
        let map_size = self.sun_shadow.map_size;
        self.sun_shadow = SunShadow { map_size, ..shadow };
        self.static_shadow_dirty = true;
        self.apply_shadow_size();
    }

    /// Size the shadow maps to the arena's request within the tier's cap.
    fn apply_shadow_size(&mut self) {
        let size = self
            .requested_shadow_size
            .min(self.features.max_shadow_map)
            .max(1);
        if size != self.sun_shadow.map_size {
            self.sun_shadow.map_size = size;
            self.frame.set_shadow_size(&self.gpu, size);
            self.rebuild_pool_groups();
            self.static_shadow_dirty = true;
        }
    }

    /// The point lights set for the next frame, for diagnostics.
    pub fn point_lights(&self) -> &[Option<PointLight>] {
        &self.point_lights
    }

    pub fn set_point_light(&mut self, index: usize, light: Option<PointLight>) {
        if let Some(slot) = self.point_lights.get_mut(index) {
            *slot = light;
        }
    }

    /// The camera's aspect follows the canvas at draw time.
    pub fn set_camera(&mut self, camera: PerspectiveCamera) {
        self.camera = camera;
    }

    pub fn camera(&self) -> PerspectiveCamera {
        let mut camera = self.camera;
        let (width, height) = self.size();
        camera.aspect = width as f32 / height as f32;
        camera
    }

    /// The ground point under a canvas pixel (device pixels, origin top-left).
    pub fn pick_ground(&self, pixel: Vec2, height: f32) -> Option<Vec3> {
        let (width, h) = self.size();
        let ndc = PerspectiveCamera::pixel_to_ndc(pixel, Vec2::new(width as f32, h as f32));
        self.camera().pick_ground(ndc, height)
    }

    /// Show or remove the planar-reflection water.
    pub fn set_water(&mut self, settings: Option<WaterSettings>) {
        if let Some(water) = self.water.take() {
            self.meshes.remove_user(water.mesh);
            // Dropping it destroys its uniform and reflection target and releases the
            // settings' surface mesh, which the collection below can then free.
            drop(water);
            // The surface mesh is usually rebuilt per map; free it now if unused.
            self.meshes.collect_unused();
        }
        let Some(settings) = settings else {
            return;
        };
        let mesh = self.meshes.shared(&self.gpu, &settings.mesh);
        self.meshes.get_mut(mesh).users += 1;
        let normals = sloppy_core::models::water_normals();
        self.textures.request(&normals);
        let pages = water_pages(matches!(settings.shore, WaterShore::Basin));
        for page in &pages {
            self.textures.request(page);
        }
        let size = settings.reflection_size.max(1);
        let mut bounds = self.meshes.get(mesh).bounds;
        bounds.center.y += settings.height;
        let sampler = self.textures.sampler(&self.gpu, Some(&normals));
        let views = [&normals, &pages[0], &pages[1]].map(|t| self.textures.view(Some(t)));
        let gpu = WaterGpu::new(&self.gpu, &self.frame, size, views, sampler);
        // Its pipelines compile while the arena builds, like the fixed ones.
        self.pipelines.start_water(&self.gpu);
        let footprint = WaterFootprint::new(&settings.mesh, settings.height, settings.calm_extent);
        self.water = Some(Water {
            footprint,
            settings,
            mesh,
            normals,
            pages,
            gpu,
            generation: self.textures.generation,
            bounds,
        });
    }

    /// Enable or pause reflection updates; while paused the water keeps showing
    /// the last reflection (`WaterSurface.reflectionEnabled` / `waterInView`).
    pub fn set_water_reflection(&mut self, enabled: bool) {
        if let Some(water) = &mut self.water {
            water.settings.reflection = enabled;
        }
    }

    /// Supply pixels for `TextureSource::Generated(name)` (rows top to bottom;
    /// see [`image_data`]). Materials using it pick it up on the next frame.
    pub fn set_generated_texture(&mut self, name: &'static str, image: ImageData) {
        self.textures.set_generated(name, image);
    }

    /// Upload the gameplay soil without retaining a copy for other texture formats.
    pub(crate) fn set_quarry_soil(&mut self, image: ImageData) {
        self.textures.set_quarry_soil(image);
    }

    /// Fetch the texture files of `paths` not yet loaded ahead of the models that will
    /// ask for them ([`TextureStore::prefetch`]).
    pub fn prefetch_textures(&mut self, paths: &[&'static str]) {
        self.textures.prefetch(paths);
    }

    /// Keep the pending browser downloads alive during an engine switch.
    #[cfg(target_arch = "wasm32")]
    pub fn hold_texture_prefetch(&mut self) -> Option<TexturePrefetch> {
        self.textures.hold_prefetch()
    }

    /// Report what the last prefetch missed ([`TextureStore::end_prefetch`]).
    pub fn end_texture_prefetch(&mut self) {
        self.textures.end_prefetch();
    }

    /// Upload the textures that have arrived, and start compiling the bakes the
    /// registered materials ask for, while an arena builds: otherwise both waited for
    /// the first [`Self::prepare_step`], behind every pipeline the build queued. The
    /// bakes draw there as before, once the arena's light is set.
    pub fn load_textures(&mut self) {
        self.update_textures();
        for (_, bake) in self.textures.bakes_due() {
            self.textures.bake_ready(&self.gpu, bake);
        }
    }

    /// Textures still loading; wait for 0 before the warm-up frame.
    pub fn textures_pending(&self) -> usize {
        self.textures.pending()
    }

    /// Texture load failures so far (missing files, decode errors).
    pub fn texture_failures(&self) -> &[String] {
        &self.textures.failures
    }

    // ---------------------------------------------------------------- models

    fn class(
        &mut self,
        mesh: u32,
        material: u32,
        receive_shadow: bool,
        faded: bool,
        cast: bool,
        pool: Option<u32>,
    ) -> u32 {
        let key = ClassKey {
            mesh,
            material,
            receive_shadow,
            faded,
            pool,
            occludes: self.occluding,
        };
        let index = match self.class_index.get(&key) {
            Some(&index) => index,
            None => {
                let gpu = self.materials.get(material);
                let range = self.meshes.get(mesh).range;
                let source = &gpu.material;
                let transparent = source.transparent || faded;
                let multisampled = self.gpu.samples > 1;
                let main_key = |material: &sloppy_core::scene::Material| {
                    let mut shader = ShaderKey::main(material, gpu.effect);
                    // The WebGL build's shadow reception is a variant (`ShaderKey::main`).
                    shader.receive_shadow = cfg!(feature = "webgl") && shader.lit && receive_shadow;
                    // Without samples to cover, a soft cutout edge would draw its faint
                    // fringe opaque: a plain alpha test instead.
                    shader.alpha_to_coverage &= multisampled;
                    PipelineKey::main(shader, material, faded)
                };
                // Three draws double-sided transparent materials as back faces, then
                // front, so a closed shape's far side shows through its near one. A
                // flat mesh (a ring, a card) never has a face behind another, so it
                // draws both sides at once in half the draws.
                let two_pass =
                    transparent && source.side == Side::Double && !self.meshes.planar(mesh);
                let face = |side| sloppy_core::scene::Material {
                    side,
                    ..(**source).clone()
                };
                let dithered = faded || self.effects.get(gpu.effect).is_some_and(|e| e.shadow_fade);
                let shadow_shader = ShaderKey::shadow(source, gpu.effect, dithered, &self.effects);
                let main = if two_pass {
                    main_key(&face(Side::Front))
                } else {
                    main_key(source)
                };
                let shadow = PipelineKey::shadow(shadow_shader, source);
                // Without the shadow's dither, which only fades a caster's shadow.
                let depth_shader = ShaderKey::shadow(source, gpu.effect, false, &self.effects);
                let skips_occlusion = self
                    .effects
                    .get(gpu.effect)
                    .is_some_and(|e| e.skips_occlusion);
                let depth_key = (backend::OCCLUSION_DEPTH_PASS
                    && key.occludes
                    && !skips_occlusion
                    && !transparent
                    && source.depth_write
                    && source.depth_test)
                    .then(|| PipelineKey::occlusion_depth(depth_shader, source));
                // Classes are created before their pipelines compile, and draw lists
                // sort by these.
                let ranks = [main, shadow].map(|key| pipeline_rank(&mut self.ranks, &key));
                let entry = ClassEntry {
                    key,
                    transparent,
                    main_key: main,
                    back_key: two_pass.then(|| main_key(&face(Side::Back))),
                    shadow_key: shadow,
                    depth_key,
                    skips_occlusion,
                    main: None,
                    back: None,
                    shadow: None,
                    depth: None,
                    shadow_material: shadow_shader.reads_own_material(),
                    depth_material: depth_shader.reads_own_material(),
                    casters: 0,
                    users: 0,
                };
                self.meshes.get_mut(mesh).users += 1;
                self.materials.get_mut(material).users += 1;
                let (index, _) = self.classes.insert(entry);
                self.class_index.insert(key, index);
                // What its opaque draws bind in the main and shadow views, by which the
                // draw lists sort them.
                for (order, pipeline) in self.class_order.iter_mut().zip(ranks) {
                    let state = DrawState {
                        skips_occlusion,
                        pipeline,
                        vertex_page: u32::from(range.vertex_page),
                        pool: key.pool.unwrap_or(u32::MAX),
                        material,
                        index_page: u32::from(range.index_page),
                    };
                    order.insert(index, state);
                }
                index
            }
        };
        let class = self.classes.at_mut(index).expect("live class");
        class.users += 1;
        class.casters += cast as u32;
        index
    }

    fn release_class(&mut self, index: u32, cast: bool) {
        let class = self.classes.at_mut(index).expect("live class");
        class.users -= 1;
        class.casters -= cast as u32;
        if class.users == 0 {
            let class = self.classes.remove(index).expect("live class");
            self.class_index.remove(&class.key);
            self.meshes.remove_user(class.key.mesh);
            self.materials.get_mut(class.key.material).users -= 1;
            for order in &mut self.class_order {
                order.remove(index);
            }
        }
    }

    /// `fades`: instances may draw with an opacity below 1 (`add_fading_model`).
    fn register(
        &mut self,
        prepared: PreparedModel,
        lifetime: Lifetime,
        scenery: bool,
        fades: bool,
    ) -> ModelId {
        let merge = self.merge_for(&prepared, scenery, usize::MAX);
        self.register_merged(prepared, merge, lifetime, scenery, fades)
    }

    /// A prepared model's merged shadow casters, in groups of up to `group_vertices`
    /// ([`plan_shadows`]), filled as they upload.
    fn merge_for(
        &self,
        prepared: &PreparedModel,
        scenery: bool,
        group_vertices: usize,
    ) -> ShadowPlan {
        let effects = &self.effects;
        plan_shadows(
            prepared,
            |index| shadow_merge_kind(effects, &prepared.parts[index].material),
            scenery,
            SHADOW_MERGE_CELL,
            group_vertices,
        )
    }

    /// [`Self::register`] with the model's shadow merge already planned.
    ///
    /// The merged casters are filled a group at a time through one buffer the size of
    /// the largest, each uploaded before the next: filled all at once, every group sat
    /// in the Wasm heap beside the model's meshes, at the peak it keeps for good. The
    /// uploads keep their order (merged meshes, then the parts' shared meshes, then
    /// the casters), so every mesh lands where it did.
    fn register_merged(
        &mut self,
        mut prepared: PreparedModel,
        merge: ShadowPlan,
        lifetime: Lifetime,
        scenery: bool,
        fades: bool,
    ) -> ModelId {
        let gpu = self.gpu.clone();
        // The whole model is known before anything uploads, so a large one gets batch
        // pages of its own.
        let reservation = self.meshes.reserve(&gpu, &prepared.meshes, &merge.groups);
        let mut entry_of = vec![None; prepared.parts.len()];
        // Whether a double-sided material draws each owned mesh, the only kind that
        // asks whether it is planar.
        let mut double_sided = vec![false; prepared.meshes.len()];
        for part in &prepared.parts {
            if let PartMesh::Owned(index) = part.mesh {
                double_sided[index] |= part.material.side == Side::Double;
            }
        }
        // The merged meshes stay until the casters are filled from them.
        let owned: Vec<u32> = prepared
            .meshes
            .iter()
            .zip(reservation.owned)
            .zip(double_sided)
            .map(|((data, placement), double_sided)| {
                self.meshes.owned(&gpu, data, placement, double_sided)
            })
            .collect();
        let mut parts = Vec::with_capacity(prepared.parts.len());
        for (prepared_index, part) in prepared.parts.iter().enumerate() {
            let material = self.materials.get_or_create(
                &gpu,
                &mut self.textures,
                &self.effects,
                &part.material,
                part.receive_shadow,
            );
            let mesh = match &part.mesh {
                PartMesh::Shared(mesh) => self.meshes.shared(&gpu, mesh),
                PartMesh::Owned(index) => owned[*index],
            };
            if self.meshes.get(mesh).range.is_empty() {
                continue;
            }
            let class = self.class(
                mesh,
                material,
                part.receive_shadow,
                false,
                part.cast_shadow,
                None,
            );
            // A fading model's opaque parts get their blended variant up front so
            // warm-up compiles it. Only those that fade: on Apple GPUs blending is
            // part of the fragment binary, so each blended variant is a whole second
            // compile of its stage, and every movable model having one cost Safari
            // about a second of a cold start.
            let fadeable = fades
                && !scenery
                && !part.material.transparent
                && part.material.blending == Blending::Normal;
            let faded_class = fadeable.then(|| {
                self.class(
                    mesh,
                    material,
                    part.receive_shadow,
                    true,
                    part.cast_shadow,
                    None,
                )
            });
            entry_of[prepared_index] = Some(parts.len());
            parts.push(PartEntry {
                node: part.node,
                local: part.local,
                class,
                faded_class,
                transparent: self
                    .classes
                    .at(class)
                    .is_some_and(|class| class.transparent),
                cast_shadow: part.cast_shadow,
                render_order: part.render_order,
                frustum_culled: part.frustum_culled,
                bounds: self.meshes.get(mesh).bounds,
                // Moved in below, once the casters no longer read them.
                instances: None,
                segments: None,
                cull: None,
                merged_shadow: merge.merged[prepared_index],
                fixed_shadow: shadow_merge_kind(&self.effects, &part.material)
                    != MergeKind::Separate,
            });
        }
        let (most_vertices, most_indices) = merge.largest();
        let mut scratch = ShadowGroup {
            vertices: Vec::with_capacity(most_vertices),
            indices: Vec::with_capacity(most_indices),
            ..ShadowGroup::default()
        };
        let mut shadow = Vec::with_capacity(merge.groups.len());
        for (group, placement) in reservation.shadow.into_iter().enumerate() {
            merge.fill(&prepared, group, &mut scratch);
            let material = scratch.cutout.as_ref().map(|material| {
                let index = self.materials.get_or_create(
                    &gpu,
                    &mut self.textures,
                    &self.effects,
                    material,
                    false,
                );
                self.materials.get_mut(index).users += 1;
                index
            });
            shadow.push(ShadowMesh {
                range: self.meshes.shadow(&gpu, &scratch, placement),
                pipeline: shadow_merged_index(scratch.side, material.is_some()),
                material,
                bounds: scratch.bounds,
            });
        }
        drop(scratch);
        drop(std::mem::take(&mut prepared.meshes));
        // The parts' instance lists move into the entries: only the joints outlive
        // registration.
        for (prepared_index, part) in std::mem::take(&mut prepared.parts).into_iter().enumerate() {
            if let Some(entry) = entry_of[prepared_index] {
                let entry: &mut PartEntry = &mut parts[entry];
                entry.instances = part.instances;
                entry.segments = part.segments;
                entry.cull = part.cull;
            }
        }
        let shadow_slots = merge
            .slots
            .iter()
            .map(|slot| entry_of[slot.part].map(|entry| (entry, slot.segment)))
            .collect();
        let shadow_slot_groups = merge.slots.iter().map(|slot| slot.group).collect();
        let skeleton = PreparedModel {
            nodes: prepared.nodes,
            ..Default::default()
        };
        let (index, generation) = self.models.insert(ModelEntry {
            skeleton,
            rest_joints: std::cell::OnceCell::new(),
            parts,
            shadow,
            shadow_slots,
            shadow_slot_groups,
            owned_meshes: owned,
            lifetime,
            scenery,
            still: false,
        });
        ModelId { index, generation }
    }

    /// Prepare a movable model (tanks, pickups, props). Named nodes become joints
    /// that instances can pose; the root's transform comes from each instance. Its
    /// instances draw opaque whatever their opacity: a model that fades is added
    /// with `add_fading_model`.
    pub fn add_model(&mut self, root: &Node, lifetime: Lifetime) -> ModelId {
        let prepared = prepare_model(root, &mut self.interner);
        self.register(prepared, lifetime, false, false)
    }

    /// `add_model` for a model whose instances fade (an opacity below 1 draws them
    /// blended), with the blended variants of its opaque parts compiled up front.
    pub fn add_fading_model(&mut self, root: &Node, lifetime: Lifetime) -> ModelId {
        let prepared = prepare_model(root, &mut self.interner);
        self.register(prepared, lifetime, false, true)
    }

    /// A one-off model the caller merged into the upload layout (a settled pile of
    /// debris, `model::prepare_merged`): each part its own mesh, gone from the Wasm
    /// heap once uploaded. Its instances never fade.
    pub fn add_merged_model(&mut self, parts: Vec<MergedPart>, lifetime: Lifetime) -> ModelId {
        let prepared = prepare_merged(parts, &mut self.interner);
        self.register(prepared, lifetime, false, false)
    }

    /// Prepare a model whose root's named children are fixed, only ever shown or
    /// hidden (`model::prepare_combined`): their plain opaque parts merge across them
    /// per material and draw in runs of the joints that show.
    ///
    /// Its instances are placed once and stand still, so while none of their joints
    /// changes their merged shadow stays in the cached fixed-scenery shadow
    /// (`ModelEntry::still`) rather than being drawn again every frame.
    ///
    /// It takes the tree to drop each drawable as its merge takes it in
    /// (`model::prepare_combined_owned`): the merged parts copy its meshes, and the Wasm
    /// heap keeps its peak, so the tree and its copies should not all be alive at once
    /// (a round's covers). Its shadow merges in bounded groups
    /// ([`MAX_STILL_GROUP_VERTICES`]).
    pub fn add_combined_model(&mut self, root: Node, lifetime: Lifetime) -> ModelId {
        let prepared = prepare_combined_owned(root, &mut self.interner);
        // Its groups split only where the cached fixed shadow will hold them: drawn
        // every frame (a Stress Grid's), each would be a draw.
        let effects = &self.effects;
        let triangles = caster_triangles(&prepared, |index| {
            shadow_merge_kind(effects, &prepared.parts[index].material)
        });
        let cached = self.fixed_shadow_triangles() + triangles >= MIN_CACHED_SHADOW_TRIANGLES;
        let group_vertices = if cached {
            MAX_STILL_GROUP_VERTICES
        } else {
            usize::MAX
        };
        let merge = self.merge_for(&prepared, false, group_vertices);
        let model = self.register_merged(prepared, merge, lifetime, false, false);
        if let Some(entry) = self.models.get_mut(model.index, model.generation) {
            entry.still = true;
        }
        model
    }

    /// A piece of debris falling for a few seconds (a collapsing cottage's shard),
    /// fading as it is cleared away, [combined](Self::add_combined_model) when its
    /// root has named children. It draws no ambient occlusion depth: a collapse
    /// brings down dozens of pieces at once, each its own draw, and their depth
    /// draws doubled that while they fell; once a pile rests its merged chunks
    /// occlude again.
    pub fn add_falling_debris_model(&mut self, root: &Node, lifetime: Lifetime) -> ModelId {
        let combined = root.children.iter().any(|child| !child.name.is_empty());
        let prepared = if combined {
            prepare_combined(root, &mut self.interner)
        } else {
            prepare_model(root, &mut self.interner)
        };
        self.occluding = false;
        let model = self.register(prepared, lifetime, false, true);
        self.occluding = true;
        model
    }

    /// [`Self::add_combined_model`] for debris whose instances fade as they are
    /// cleared away.
    pub fn add_fading_combined_model(&mut self, root: &Node, lifetime: Lifetime) -> ModelId {
        let prepared = prepare_combined(root, &mut self.interner);
        self.register(prepared, lifetime, false, true)
    }

    /// Joint index for a named node of a model.
    pub fn model_node(&self, model: ModelId, name: &str) -> Option<usize> {
        self.models
            .get(model.index, model.generation)?
            .skeleton
            .node(name)
    }

    /// Joint names and rest transforms relative to their parent joint.
    pub fn model_nodes(&self, model: ModelId) -> &[ModelNode] {
        self.models
            .get(model.index, model.generation)
            .map_or(&[], |entry| &entry.skeleton.nodes)
    }

    /// Release a model and every instance of it.
    pub fn remove_model(&mut self, model: ModelId) {
        if self.models.get(model.index, model.generation).is_none() {
            return;
        }
        let users: Vec<u32> = self
            .instances
            .iter()
            .filter(|(_, instance)| instance.model == model.index)
            .map(|(index, _)| index)
            .collect();
        for index in users {
            if let Some(instance) = self.instances.remove(index) {
                self.still_changed |= instance.still;
            }
        }
        self.release_model(model.index);
    }

    fn release_model(&mut self, index: u32) {
        let Some(entry) = self.models.remove(index) else {
            return;
        };
        for part in &entry.parts {
            self.release_class(part.class, part.cast_shadow);
            if let Some(faded) = part.faded_class {
                self.release_class(faded, part.cast_shadow);
            }
        }
        for mesh in entry.owned_meshes {
            self.meshes.release(mesh);
        }
        for mesh in &entry.shadow {
            self.meshes.free_range(mesh.range);
            if let Some(material) = mesh.material {
                self.materials.get_mut(material).users -= 1;
            }
        }
        if entry.scenery {
            self.static_dirty = true;
        }
    }

    /// Place a model. Instances start visible, opaque and untinted.
    pub fn add_instance(
        &mut self,
        model: ModelId,
        world: Mat4,
        lifetime: Lifetime,
    ) -> Option<InstanceId> {
        let entry = self.models.get(model.index, model.generation)?;
        if entry.scenery {
            self.static_dirty = true;
        }
        let (scenery, still) = (entry.scenery, entry.still);
        self.still_changed |= still;
        let (index, generation) = self.instances.insert(InstanceEntry {
            model: model.index,
            scenery,
            still,
            lifetime,
            world,
            visible: true,
            opacity: 1.0,
            tint: [1.0; 3],
            data: [0.0; 4],
            reflected: true,
            overrides: Vec::new(),
            posed: 0,
            node_visible: Vec::new(),
            static_ranges: Vec::new(),
        });
        Some(InstanceId { index, generation })
    }

    /// Bake static scenery (world transforms as authored) into batches.
    pub fn add_scenery(&mut self, root: &Node, lifetime: Lifetime) -> InstanceId {
        let mut prepared = prepare_scenery(root, &mut self.interner);
        self.cut(&mut prepared);
        let merge = self.merge_for(&prepared, true, usize::MAX);
        let pending = PendingModel { prepared, merge };
        self.add_pending_scenery(pending, lifetime)
    }

    /// The CPU half of [`Self::add_scenery`]: the scenery prepared for upload and its
    /// shadow casters merged, so a caller building an arena over frames uploads it in a
    /// later one.
    /// It takes the scenery: each source mesh goes as its batch takes it in
    /// (`model::prepare_scenery_owned`), before the shadow merge copies the casters
    /// again, so a theme's 20 MB of source geometry and every merge of it never all
    /// sit in the Wasm heap at once.
    pub fn prepare_pending_scenery(&mut self, root: Node) -> PendingModel {
        let mut prepared = prepare_scenery_owned(root, &mut self.interner);
        self.cut(&mut prepared);
        let merge = self.merge_for(&prepared, true, usize::MAX);
        PendingModel { prepared, merge }
    }

    /// Give prepared scenery's parts their cull trees (`model::cut_scenery`): a tree's
    /// bounds hold the mesh as it is, so an effect that moves the vertices leaves its
    /// part whole, unless it bounds how far ([`EffectDefinition::vertex_reach`]) and the
    /// part is instanced, whose boxes grow by that.
    fn cut(&self, prepared: &mut PreparedModel) {
        let effects = &self.effects;
        cut_scenery(prepared, |material| match &material.effect {
            Effect::None => Some(0.0),
            Effect::Custom { name, params } => effects
                .id_for(name, params)
                .and_then(|id| effects.get(id))
                .and_then(|effect| {
                    if effect.has_vertex() || effect.has_world() || effect.has_clip() {
                        effect.vertex_reach
                    } else {
                        Some(0.0)
                    }
                }),
        });
    }

    /// Upload scenery [`Self::prepare_pending_scenery`] prepared, as `add_scenery`
    /// would have.
    pub fn add_pending_scenery(&mut self, pending: PendingModel, lifetime: Lifetime) -> InstanceId {
        let PendingModel { prepared, merge } = pending;
        let model = self.register_merged(prepared, merge, lifetime, true, false);
        let id = self
            .add_instance(model, Mat4::IDENTITY, lifetime)
            .expect("model just registered");
        self.static_dirty = true;
        id
    }

    /// Remove an instance; scenery also releases its baked batches.
    pub fn remove_instance(&mut self, id: InstanceId) {
        if self.instances.get(id.index, id.generation).is_none() {
            return;
        }
        let instance = self.instances.remove(id.index).expect("checked");
        self.still_changed |= instance.still;
        if instance.scenery {
            self.release_model(instance.model);
        }
    }

    fn instance_mut(&mut self, id: InstanceId) -> Option<&mut InstanceEntry> {
        let instance = self.instances.get_mut(id.index, id.generation)?;
        // Scenery bakes its instance state into the static records.
        self.static_dirty |= instance.scenery;
        self.static_shadow_dirty |= instance.still;
        Some(instance)
    }

    pub fn set_transform(&mut self, id: InstanceId, world: Mat4) {
        if let Some(instance) = self.instance_mut(id) {
            instance.world = world;
        }
    }

    pub fn set_visible(&mut self, id: InstanceId, visible: bool) {
        if let Some(instance) = self.instance_mut(id) {
            instance.visible = visible;
        }
    }

    /// Below 1 the instance draws blended (transparent list) and its shadow
    /// dithers out, like `debris-fade.ts`.
    pub fn set_opacity(&mut self, id: InstanceId, opacity: f32) {
        if let Some(instance) = self.instance_mut(id) {
            instance.opacity = opacity.clamp(0.0, 1.0);
        }
    }

    /// Linear RGB multiplier on the base color (damage darkening, instance color).
    pub fn set_tint(&mut self, id: InstanceId, tint: [f32; 3]) {
        if let Some(instance) = self.instance_mut(id) {
            instance.tint = tint;
        }
    }

    /// Four floats effects read as `instance_data`.
    pub fn set_instance_data(&mut self, id: InstanceId, data: [f32; 4]) {
        if let Some(instance) = self.instance_mut(id) {
            instance.data = data;
        }
    }

    /// Whether the instance appears in water reflections (false for HUD-like
    /// world objects, Three's `HUD_LAYER`).
    pub fn set_reflected(&mut self, id: InstanceId, reflected: bool) {
        if let Some(instance) = self.instance_mut(id) {
            instance.reflected = reflected;
        }
    }

    /// Replace a joint's local transform (relative to its parent joint), or
    /// restore the rest pose with `None`.
    pub fn set_node_transform(&mut self, id: InstanceId, node: usize, local: Option<Mat4>) {
        let Some(instance) = self.instances.get_mut(id.index, id.generation) else {
            return;
        };
        let Some(joints) = self
            .models
            .at(instance.model)
            .map(|model| model.skeleton.nodes.len())
        else {
            return;
        };
        if node >= joints {
            return;
        }
        if instance.overrides.len() < joints {
            if local.is_none() {
                return;
            }
            instance.overrides.resize(joints, None);
        }
        let was_posed = instance.overrides[node].is_some();
        instance.overrides[node] = local;
        match (was_posed, local.is_some()) {
            (false, true) => instance.posed += 1,
            (true, false) => instance.posed -= 1,
            _ => {}
        }
        // Scenery bakes its instance state into the static records.
        self.static_dirty |= instance.scenery;
        // A still instance's posed joints are left out of the cached shadow and
        // drawn each frame: only starting or ending a pose changes the cached map.
        self.static_shadow_dirty |= instance.still && was_posed != local.is_some();
    }

    pub fn set_node_visible(&mut self, id: InstanceId, node: usize, visible: bool) {
        let Some(instance) = self.instances.get_mut(id.index, id.generation) else {
            return;
        };
        let Some(model) = self.models.at(instance.model) else {
            return;
        };
        let nodes = &model.skeleton.nodes;
        if node >= nodes.len() {
            return;
        }
        if instance.node_visible.len() < nodes.len() {
            if nodes[node].visible == visible {
                return;
            }
            instance.node_visible.clear();
            instance
                .node_visible
                .extend(nodes.iter().map(|node| node.visible));
        }
        if instance.node_visible[node] == visible {
            return;
        }
        instance.node_visible[node] = visible;
        self.static_dirty |= instance.scenery;
        self.static_shadow_dirty |= instance.still;
    }

    /// Replace the instances of an InstancedMesh part of a model instance's model
    /// (for example the chimney smoke wisps). Affects every instance of that model.
    pub fn set_part_instances(&mut self, model: ModelId, part: usize, instances: &[InstanceData]) {
        if let Some(entry) = self.models.get_mut(model.index, model.generation)
            && let Some(part) = entry.parts.get_mut(part)
        {
            let list = part.instances.get_or_insert_with(Vec::new);
            list.clear();
            list.extend_from_slice(instances);
            if entry.scenery {
                self.static_dirty = true;
            }
        }
    }

    /// Release everything created with `Lifetime::Round`, then free GPU meshes and
    /// materials that nothing uses and no caller still holds.
    pub fn reset_round(&mut self) {
        let round: Vec<u32> = self
            .instances
            .iter()
            .filter(|(_, instance)| instance.lifetime == Lifetime::Round)
            .map(|(index, _)| index)
            .collect();
        for index in round {
            let generation = self.instances.slots[index as usize].0;
            self.remove_instance(InstanceId { index, generation });
        }
        let models: Vec<u32> = self
            .models
            .iter()
            .filter(|(_, model)| model.lifetime == Lifetime::Round)
            .map(|(index, _)| index)
            .collect();
        for index in models {
            let generation = self.models.slots[index as usize].0;
            self.remove_model(ModelId { index, generation });
        }
        // General pages this empties stay for the next round's uploads, which
        // follow at once (`Presentation::reset`); the next frame's `collect_released`
        // trims the ones those leave empty.
        self.meshes.collect_unused();
        self.materials.collect_unused();
        self.interner.retain_used();
        self.static_dirty = true;
    }

    // ---------------------------------------------------------------- warm-up

    /// Create up to `budget` of the pipelines the registered scene needs whose
    /// background compile has finished, and queue the compiles of the rest. Yield to
    /// the page between calls (a short timer while only `compiling` remains).
    pub fn prepare_step(&mut self, budget: u32) -> PrepareProgress {
        self.update_textures();
        self.run_bakes();
        let fixed_pending = !self.pipelines.fixed_ready(&self.gpu)
            || (self.water.is_some() && !self.pipelines.water_ready(&self.gpu));
        let mut compiled = 0;
        // Distinct pipelines the registered scene still lacks. Many draw classes share
        // one pipeline (every opaque textured mesh, say), so progress counts keys, not
        // class slots: the scene's shaders, as the player sees them.
        let mut missing = std::collections::HashSet::new();
        let gpu = &self.gpu;
        for class in self.classes.iter_mut() {
            for (slot, key) in class.pipeline_slots() {
                if slot.is_none()
                    && let Some(key) = key
                {
                    // Another class already made this pipeline: sharing it is free and
                    // must not use up the budget meant for real compiles.
                    if let Some(index) = self.pipelines.find(key) {
                        *slot = Some(index);
                        continue;
                    }
                    *slot = self
                        .pipelines
                        .request(gpu, &self.effects, key, compiled < budget);
                    compiled += slot.is_some() as u32;
                    if slot.is_none() {
                        missing.insert(*key);
                    }
                }
            }
        }
        PrepareProgress {
            compiled,
            remaining: missing.len() as u32 + u32::from(fixed_pending),
            compiling: self.pipelines.compiling() + u32::from(fixed_pending),
        }
    }

    /// Queue the background compile of every pipeline the registered scene still lacks,
    /// creating none: an arena's preparation asks for its pipelines as soon as it has
    /// registered them, so the browser compiles them while the page still sets up (its
    /// HUD, texture decodes and uploads) rather than from the first `prepare_step`.
    pub fn request_pipelines(&mut self) {
        let gpu = &self.gpu;
        for class in self.classes.iter_mut() {
            for (slot, key) in class.pipeline_slots() {
                if slot.is_none()
                    && let Some(key) = key
                {
                    *slot = self.pipelines.request(gpu, &self.effects, key, false);
                }
            }
        }
    }

    /// Create every pipeline the scene still needs, synchronously for any whose
    /// background compile has not finished.
    fn complete_pipelines(&mut self) {
        let gpu = &self.gpu;
        self.pipelines.ensure_fixed(gpu);
        if self.water.is_some() {
            self.pipelines.ensure_water(gpu);
        }
        for class in self.classes.iter_mut() {
            for (slot, key) in class.pipeline_slots() {
                if slot.is_none()
                    && let Some(key) = key
                {
                    *slot = Some(self.pipelines.ensure(gpu, &self.effects, key));
                }
            }
        }
    }

    /// Ask to be told when the GPU has run everything submitted so far, including the
    /// compilation of every pipeline created before; [`Self::gpu_idle`] turns true then.
    pub fn await_gpu(&mut self) {
        self.frame.await_gpu(&self.gpu);
    }

    pub fn gpu_idle(&self) -> bool {
        self.frame.gpu_idle(&self.gpu)
    }

    /// Natively, and in the browser once [`Self::present_late`] asked for it, show the
    /// frame `render` drew once `overlay` has drawn the window's menus and HUD over it
    /// (with the device, the queue, the frame's encoder and the attachment to draw into).
    /// Without a new frame it draws over the last scene again, or before any on `clear`.
    #[cfg(not(feature = "webgl"))]
    pub fn present(
        &mut self,
        clear: wgpu::Color,
        overlay: impl FnOnce(
            &wgpu::Device,
            &wgpu::Queue,
            &mut wgpu::CommandEncoder,
            wgpu::RenderPassColorAttachment,
        ),
    ) {
        self.frame
            .present(&self.gpu, &self.pipelines, clear, overlay);
    }

    /// The browser's canvas shows each frame [`Self::present`] shows, with what the
    /// shell drew over it, rather than as soon as `render` drew it: the desktop shell's
    /// egui menus and HUD in a page.
    #[cfg(target_arch = "wasm32")]
    pub fn present_late(&mut self) {
        self.frame.late_present = true;
    }

    /// On WebGL, show the frame `render` drew (or before any, the canvas cleared to
    /// `clear`) once `overlay` has drawn the shell's menus and HUD over it into the
    /// canvas, given at its size in pixels; see [`Self::present_late`].
    #[cfg(feature = "webgl")]
    pub fn present(&mut self, clear: [f32; 3], overlay: impl FnOnce((u32, u32))) {
        self.frame
            .present(&self.gpu, &self.pipelines, clear, overlay);
    }

    /// A WebGL canvas takes every frame.
    #[cfg(feature = "webgl")]
    pub fn frame_shown(&self) -> bool {
        true
    }

    /// The canvas's WebGL2 context, for the shell's overlay to draw with.
    #[cfg(feature = "webgl")]
    pub fn webgl_context(&self) -> web_sys::WebGl2RenderingContext {
        self.gpu.raw_context()
    }

    /// Whether the window took the last frame; a covered window takes none.
    #[cfg(not(feature = "webgl"))]
    pub fn frame_shown(&self) -> bool {
        self.frame.shown
    }

    /// The window surface's texture format, which an overlay draws in.
    #[cfg(not(feature = "webgl"))]
    pub fn surface_format(&self) -> wgpu::TextureFormat {
        self.gpu.canvas_format
    }

    /// The device and queue, for an overlay's own resources.
    #[cfg(not(feature = "webgl"))]
    pub fn device(&self) -> (&wgpu::Device, &wgpu::Queue) {
        (&self.gpu.device, &self.gpu.queue)
    }

    /// Start the canvas's frame pacing afresh (`crate::quality`: WebKit keeps a lowered
    /// rate for good otherwise), at the start of the next frame that finds no earlier
    /// one on the GPU.
    pub fn reset_canvas_pacing(&mut self) {
        self.pacing_reset_due = true;
    }

    /// The GPU time of the latest finished frame in milliseconds, once per sample; never
    /// on WebGL, which cannot time it.
    pub fn take_gpu_frame_ms(&self) -> Option<f64> {
        self.frame.take_gpu_frame_ms()
    }

    /// Frames drawn into the canvas whose GPU work has not finished.
    pub fn frames_in_flight(&self) -> u32 {
        self.frame.frames_in_flight()
    }

    /// Draw every prepared variant once offscreen (shadow, main, water and output
    /// passes) so the browser finishes compiling before gameplay needs them.
    pub fn warm_up(&mut self) -> Result<(), String> {
        self.update_textures();
        self.complete_pipelines();
        self.upload_static();
        self.write_view_uniforms();
        for draws in &mut self.views {
            draws.clear();
        }
        for (index, class) in self.classes.iter() {
            let draw = Draw {
                class: index,
                first_instance: 0,
                instance_count: 1,
                ..Draw::default()
            };
            if class.transparent {
                self.views[MAIN_VIEW].transparent.push(draw);
            } else {
                self.views[MAIN_VIEW].opaque.push(draw);
            }
            if class.casters > 0 {
                self.views[SHADOW_VIEW].opaque.push(draw);
            }
        }
        // One draw per merged shadow pipeline in use, reading static records.
        self.merged_draws.clear();
        let mut warmed = [false; 6];
        for (index, model) in self.models.iter() {
            for (group, mesh) in model.shadow.iter().enumerate() {
                if !std::mem::replace(&mut warmed[mesh.pipeline], true) {
                    self.merged_draws.push(MergedDraw {
                        model: index,
                        group: group as u32,
                        first: 0,
                        count: 1,
                        cached: false,
                    });
                }
            }
        }
        self.shadow_bases.clear();
        self.shadow_bases.push(0);
        self.frame.write_shadow_bases(&self.gpu, &self.shadow_bases);
        self.draw_frame(false, true)?;
        // Warm-up uses representative draws, not the complete fixed scenery.
        self.static_shadow_dirty = true;
        for draws in &mut self.views {
            draws.clear();
        }
        self.merged_draws.clear();
        self.error().map_or(Ok(()), Err)
    }

    // ---------------------------------------------------------------- frame

    fn update_textures(&mut self) {
        if self.textures.drain(&self.gpu) {
            self.static_shadow_dirty = true;
            self.materials.refresh(&self.gpu, &mut self.textures);
            self.rebind_water();
        }
    }

    /// Bind the water's textures again, like the materials, once one has loaded, been
    /// baked or been replaced.
    fn rebind_water(&mut self) {
        if let Some(water) = &mut self.water
            && water.generation != self.textures.generation
        {
            let sampler = self.textures.sampler(&self.gpu, Some(&water.normals));
            let views = [&water.normals, &water.pages[0], &water.pages[1]]
                .map(|texture| self.textures.view(Some(texture)));
            water.gpu.rebind(&self.gpu, &self.frame, views, sampler);
            water.generation = self.textures.generation;
        }
    }

    /// Draw the requested texture bakes (`effects::bakes`) whose pipelines have
    /// compiled (starting the rest), a bake that reads a material once that material
    /// exists with its other textures loaded. Until then the materials naming one
    /// sample the white placeholder and it counts as pending, so preparation waits.
    fn run_bakes(&mut self) {
        let mut baked = false;
        for (key, bake) in self.textures.bakes_due() {
            if !self.textures.bake_ready(&self.gpu, bake) {
                continue;
            }
            let Some(source) = bake.source else {
                self.textures.bake(&self.gpu, &key, bake, None);
                baked = true;
                continue;
            };
            let Some(material) = self
                .effects
                .id(source)
                .and_then(|effect| self.materials.with_effect(effect))
            else {
                continue;
            };
            let inputs = self.materials.get(material).material.clone();
            let loaded = resources::texture_slots(&inputs)
                .into_iter()
                .flatten()
                .filter(|texture| !matches!(texture.source, TextureSource::Generated(_)))
                .all(|texture| self.textures.loaded(texture));
            if !loaded {
                continue;
            }
            // The bake reads the main view's frame uniform (the sun).
            self.write_view_uniforms();
            let binding = &self.materials.get(material).binding;
            self.textures
                .bake(&self.gpu, &key, bake, Some((&self.frame, binding)));
            baked = true;
        }
        if baked {
            self.static_shadow_dirty = true;
            self.materials.refresh(&self.gpu, &mut self.textures);
            self.rebind_water();
        }
    }

    fn ensure_capacity(&mut self, records: u32) {
        if records <= self.frame.instances().capacity() {
            return;
        }
        self.frame
            .grow_instances(&self.gpu, records.next_power_of_two());
        // The static records are current (uploaded earlier this frame); keep them.
        self.frame
            .instances()
            .write(&self.gpu, 0, &self.static_records);
        self.rebuild_pool_groups();
    }

    /// The triangles the cached fixed-scenery shadow would hold: the shown scenery's
    /// fixed casters and the still models' merged ones.
    fn fixed_shadow_triangles(&self) -> u64 {
        self.instances
            .iter()
            // Themes hide other maps' shared scenery; only shown sets cast.
            .filter(|(_, instance)| instance.visible)
            .filter_map(|(_, instance)| {
                self.models
                    .at(instance.model)
                    .filter(|model| model.scenery || model.still)
            })
            .map(|model| {
                let merged: u64 = model
                    .shadow
                    .iter()
                    .map(|mesh| u64::from(mesh.range.index_count / 3))
                    .sum();
                if model.still {
                    return merged;
                }
                let separate: u64 = model
                    .parts
                    .iter()
                    .filter(|part| part.cast_shadow && part.fixed_shadow && !part.merged_shadow)
                    .map(|part| {
                        let class = self.classes.at(part.class).expect("live class");
                        u64::from(self.meshes.get(class.key.mesh).range.index_count / 3)
                            * part.instances.as_ref().map_or(1, |list| list.len() as u64)
                    })
                    .sum();
                merged + separate
            })
            .sum()
    }

    /// Rebuild the persistent records of static instanced scenery.
    fn upload_static(&mut self) {
        if self.static_dirty || self.still_changed {
            self.still_changed = false;
            self.static_shadow_dirty = true;
            self.cache_static_shadow = self.fixed_shadow_triangles() >= MIN_CACHED_SHADOW_TRIANGLES;
        }
        if !self.static_dirty {
            return;
        }
        self.static_dirty = false;
        self.static_records.truncate(1);
        for instance in self.instances.iter_mut() {
            let Some(model) = self.models.at(instance.model).filter(|m| m.scenery) else {
                continue;
            };
            let mut ranges = Vec::with_capacity(model.parts.len());
            for part in &model.parts {
                let Some(list) = &part.instances else {
                    ranges.push(None);
                    continue;
                };
                let first = self.static_records.len() as u32;
                let mut bounds: Option<Sphere> = None;
                let base = instance.world * part.local;
                for item in list {
                    let world = base * item.matrix;
                    let sphere = part.bounds.transformed(&world);
                    bounds = Some(bounds.map_or(sphere, |b| b.union(&sphere)));
                    self.static_records.push(InstanceRecord::new(
                        &world,
                        [item.color[0], item.color[1], item.color[2], 1.0],
                        item.data.unwrap_or([0.0; 4]),
                    ));
                }
                ranges.push(bounds.map(|bounds| StaticRange {
                    first,
                    count: list.len() as u32,
                    bounds,
                }));
            }
            instance.static_ranges = ranges;
        }
        self.ensure_capacity(self.static_records.len() as u32);
        self.frame
            .instances()
            .write(&self.gpu, 0, &self.static_records);
    }

    /// The tier's shader switch (`common.wgsl` `fine_detail`) and the scene's scale
    /// against the canvas. Only the reflection sets x ([`SKIP_BLOCKER_SEARCH`]).
    fn quality_uniform(&self) -> [f32; 4] {
        let fine_detail = if self.features.fine_detail { 1.0 } else { 0.0 };
        [0.0, fine_detail, 0.0, self.render_scale * self.scene_load]
    }

    /// `shared` ([`Self::shared_frame_uniform`]) as one view's uniform; `sky_rays` is
    /// its plain view projection, which the sky inverts for view rays (the mirror's
    /// oblique one would bend them).
    fn view_uniform(
        &self,
        shared: &FrameUniform,
        view_projection: Mat4,
        view: Mat4,
        eye: Vec3,
        size: (u32, u32),
        sky_rays: Mat4,
    ) -> FrameUniform {
        let world = view.inverse();
        FrameUniform {
            view_projection: view_projection.to_cols_array(),
            view: view.to_cols_array(),
            camera_position: [eye.x, eye.y, eye.z, self.time],
            viewport: [
                size.0 as f32,
                size.1 as f32,
                1.0 / size.0 as f32,
                1.0 / size.1 as f32,
            ],
            camera_right: rgb4(world.x_axis.truncate().into(), 0.0),
            camera_up: rgb4(world.y_axis.truncate().into(), 0.0),
            // Zero, like the rest of the atmosphere's fields, while it is off.
            sky_rays: if self.atmosphere.enabled {
                sky_rays.inverse().to_cols_array()
            } else {
                [0.0; 16]
            },
            ..*shared
        }
    }

    /// The fields of a frame uniform that every view shares (lights, fog, sky, the
    /// sun's shadow and the atmosphere), worked out once a frame rather than per view:
    /// their colours alone take about fifty `powf`.
    fn shared_frame_uniform(&self) -> FrameUniform {
        let env = &self.environment;
        let shadow = self.shadow_camera();
        let shadow_matrix = Mat4::from_cols_array(&[
            0.5, 0.0, 0.0, 0.0, 0.0, 0.5, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.5, 0.5, 0.0, 1.0,
        ]) * shadow.view_projection();
        let [penumbra_u, penumbra_v, penumbra_depth, penumbra_steps] =
            penumbra_terms(shadow_matrix, self.sun_shadow.map_size as f32);
        let mut point_lights = [[0.0; 8]; MAX_POINT_LIGHTS];
        // Each light's blocking wall box, one light per lane: west, south, east and
        // north sides and its top, which is zero where a light has none.
        let mut light_blocks = [[0.0; 4]; 5];
        for (lane, (slot, light)) in point_lights.iter_mut().zip(&self.point_lights).enumerate() {
            if let (Some(light), false) = (light, self.debug_off.lights) {
                if let Some(blocker) = light.blocker {
                    let sides = [
                        blocker.min[0],
                        blocker.min[1],
                        blocker.max[0],
                        blocker.max[1],
                        blocker.top,
                    ];
                    for (row, side) in light_blocks.iter_mut().zip(sides) {
                        row[lane] = side;
                    }
                }
                let [r, g, b] = hex_to_linear_scaled(light.color, light.intensity);
                *slot = [
                    light.position.x,
                    light.position.y,
                    light.position.z,
                    light.distance,
                    r,
                    g,
                    b,
                    // The decay's sign carries whether it wraps (the shader takes
                    // its magnitude).
                    if light.wraps {
                        light.decay
                    } else {
                        -light.decay
                    },
                ];
            }
        }
        let (fog_color, fog_range) = match env.fog {
            Some(fog) => (
                rgb4(hex_to_linear(fog.color), 1.0),
                [fog.near, fog.far, 0.0, 0.0],
            ),
            None => ([0.0; 4], [0.0; 4]),
        };
        // The view's own fields stay zero until `view_uniform` places it.
        FrameUniform {
            shadow_matrix: shadow_matrix.to_cols_array(),
            fog_color,
            fog_range,
            sky_color: rgb4(
                hex_to_linear_scaled(env.sky_color, env.hemisphere_intensity),
                env.reflections,
            ),
            ground_color: rgb4(
                hex_to_linear_scaled(env.ground_color, env.hemisphere_intensity),
                0.0,
            ),
            sun_direction: rgb4(
                (env.sun_position - env.sun_target)
                    .normalize_or_zero()
                    .into(),
                0.0,
            ),
            sun_color: rgb4(hex_to_linear_scaled(env.sun_color, env.sun_intensity), 0.0),
            shadow: [
                self.sun_shadow.bias,
                self.sun_shadow.normal_bias,
                self.sun_shadow.map_size as f32,
                self.sun_shadow.radius,
            ],
            point_lights,
            light_blocks,
            quality: self.quality_uniform(),
            penumbra_u,
            penumbra_v,
            penumbra_depth,
            penumbra_steps,
            ..self.atmosphere_uniform()
        }
    }

    /// The atmosphere's fields of a view uniform, all zero while it is off; its view
    /// rays (`sky_rays`) are each view's own.
    fn atmosphere_uniform(&self) -> FrameUniform {
        let a = &self.atmosphere;
        if !a.enabled {
            return FrameUniform::zeroed();
        }
        let sky = |color| hex_to_linear_scaled(color, a.sky_intensity);
        let env = &self.environment;
        let sun = (env.sun_position - env.sun_target).normalize_or_zero();
        let heading = (Vec2::new(sun.x, sun.z) + Vec2::splat(1e-4)).normalize();
        let horizon = Vec3::from(sky(a.horizon));
        let glow = Vec3::from(hex_to_linear_scaled(a.sun_glow, a.sun_glow_intensity));
        let rim = (horizon * 0.6 + glow * 0.4) * a.rim;
        // The bounce at full strength: the ground fill's hue at the sun's luminance.
        let luminance = |color: Vec3| color.dot(Vec3::new(0.2126, 0.7152, 0.0722));
        let ground = Vec3::from(hex_to_linear_scaled(
            env.ground_color,
            env.hemisphere_intensity,
        ));
        let sun_level = luminance(Vec3::from(hex_to_linear_scaled(
            env.sun_color,
            env.sun_intensity,
        )));
        let bounce_strength = if self.debug_off.ground {
            0.0
        } else {
            a.ground.bounce
        };
        let bounce = ground / luminance(ground).max(1e-4)
            * (bounce_strength * sun_level * std::f32::consts::FRAC_1_PI);
        let slant = Vec2::new(sun.x, sun.z) / sun.y.max(0.2);
        let [drift_x, drift_z] = cloud_tile_offset(self.time);
        FrameUniform {
            sun_heading: [heading.x, heading.y, 0.0, 0.0],
            cloud_tiles: [slant.x, slant.y, drift_x, drift_z],
            bounce: rgb4(bounce.into(), 0.0),
            rim: rgb4(rim.into(), 0.0),
            sky_zenith: rgb4(sky(a.zenith), 1.0),
            sky_horizon: rgb4(sky(a.horizon), a.sun_radius.cos()),
            sky_sun: rgb4(hex_to_linear_scaled(a.sun_glow, a.sun_glow_intensity), 0.0),
            cloud_lit: rgb4(sky(a.clouds.lit), a.clouds.coverage),
            cloud_shade: rgb4(sky(a.clouds.shade), a.clouds.shadow),
            haze: [a.haze.density, a.haze.falloff, a.haze.start, a.haze.max],
            haze_shape: [
                a.haze.clear_half_size,
                a.haze.clear_fade,
                1.0,
                self.camera().far,
            ],
            aerial: rgb4(sky(a.haze.aerial), a.haze.arena_share),
            ridge: rgb4(sky(a.ridges.color), a.ridges.height),
            ridge_shape: [a.ridges.features, a.ridges.mesa, a.ridges.gaps, 0.0],
            ridge_near: a.ridges.near.map_or([0.0; 4], |near| rgb4(sky(near), 1.0)),
            ridge_summit: a.ridges.summit.map_or([0.0; 4], |summit| {
                let toward = Vec2::from(summit.toward).normalize_or_zero();
                [toward.x, toward.y, summit.height, summit.separation / 2.0]
            }),
            haze_far: [
                a.haze.far_density,
                a.haze.far_start,
                a.haze.sun_scatter,
                a.haze.mist,
            ],
            ground: if self.debug_off.ground {
                [0.0; 4]
            } else {
                [
                    a.ground.relief,
                    a.ground.tone,
                    a.ground.dry_bleach,
                    a.ground.bounce,
                ]
            },
            ..FrameUniform::zeroed()
        }
    }

    /// The output pass's exposure, bloom, occlusion, grade, upscale and backdrop blur.
    fn output_uniform(&self) -> OutputUniform {
        let a = &self.atmosphere;
        let on = a.enabled;
        let grade = if on { a.grade } else { Grade::NEUTRAL };
        let (width, height) = self.size();
        let upscale = self.scene_size() != (width, height);
        let sharpen = if upscale {
            (grade.sharpen + (1.0 - self.render_scale).max(0.0) * UPSCALE_SHARPEN).min(1.0)
        } else {
            grade.sharpen
        };
        let [lr, lg, lb] = grade.lift;
        let [gr, gg, gb] = grade.gamma;
        let [nr, ng, nb] = grade.gain;
        let (backdrop, backdrop_offsets, backdrop_weights) =
            if self.backdrop_blur > 0.0 && !self.debug_off.backdrop {
                backdrop_kernel(self.backdrop_blur)
            } else {
                ([0.0; 4], [0.0; 4], [0.0; 4])
            };
        OutputUniform {
            settings: [
                self.environment.exposure * if on { a.exposure } else { 1.0 },
                0.0,
                1.0,
                if self.bloom_on() {
                    a.bloom.strength
                } else {
                    0.0
                },
            ],
            lift: [lr, lg, lb, grade.saturation],
            gamma: [gr, gg, gb, grade.contrast],
            gain: [nr, ng, nb, grade.vignette],
            effects: [
                a.bloom.threshold,
                a.bloom.knee,
                if self.occlusion_on() {
                    a.occlusion
                } else {
                    0.0
                },
                if on { OUTPUT_DITHER } else { 0.0 },
            ],
            tone: [grade.vibrance, grade.black, GAMUT_LIFT, GAMUT_SHOULDER],
            hues: [grade.foliage, grade.earth, grade.red_hold, BLOOM_LIMIT],
            shadows: rgb4(unit_luminance(grade.shadow_tint), grade.shadow_toning),
            highlights: rgb4(unit_luminance(grade.highlight_tint), grade.highlight_toning),
            detail: [
                sharpen,
                1.0 / width.max(1) as f32,
                1.0 / height.max(1) as f32,
                if upscale { 1.0 } else { 0.0 },
            ],
            curve: if on {
                tone_curve(&a.tone)
            } else {
                tone_curve(&Tone::ACES)
            },
            backdrop,
            backdrop_offsets,
            backdrop_weights,
        }
    }

    fn occlusion_on(&self) -> bool {
        self.atmosphere.enabled && self.atmosphere.occlusion > 0.0 && self.features.occlusion
    }

    fn bloom_on(&self) -> bool {
        self.atmosphere.enabled && self.atmosphere.bloom.strength > 0.0 && self.features.bloom
    }

    /// Whether this frame draws ambient occlusion.
    fn occlusion_drawn(&self) -> bool {
        self.occlusion_on() && !self.debug_off.occlusion
    }

    fn occlusion_uniform(&self) -> OcclusionUniform {
        let camera = self.camera();
        let view_projection = camera.view_projection();
        // View distance from depth for Three's perspective in WebGPU depth:
        // depth = r + r·near / -z with r = far / (near - far).
        let r = camera.far / (camera.near - camera.far);
        OcclusionUniform {
            view_projection: view_projection.to_cols_array(),
            inverse_view_projection: view_projection.inverse().to_cols_array(),
            settings: [
                OCCLUSION_RADIUS,
                OCCLUSION_BIAS,
                OCCLUSION_FADE.0,
                OCCLUSION_FADE.1,
            ],
            depth_terms: [r * camera.near, r, OCCLUSION_POWER, 0.0],
        }
    }

    fn shadow_camera(&self) -> ShadowCamera {
        ShadowCamera {
            position: self.environment.sun_position,
            target: self.environment.sun_target,
            ..self.sun_shadow.camera
        }
    }

    fn mirror(&self) -> Option<(Mat4, Mat4)> {
        let water = self.water.as_ref()?;
        mirror_view(&self.camera(), water.settings.height)
    }

    fn write_view_uniforms(&mut self) {
        let views = self.view_uniforms();
        self.frame.write_views(&self.gpu, &views);
        self.write_output();
        if self.occlusion_on() {
            self.frame
                .write_occlusion(&self.gpu, &self.occlusion_uniform());
        }
        if let (Some(uniform), Some(water)) = (self.water_uniform(), &self.water) {
            water.gpu.write(&self.gpu, &uniform);
        }
    }

    /// Write the output pass's uniform when it differs from the one written last: it
    /// changes with the theme, the quality, the canvas and a dialog's blur, not from
    /// frame to frame.
    fn write_output(&mut self) {
        let output = self.output_uniform();
        let written = self
            .written_output
            .is_some_and(|written| bytemuck::bytes_of(&written) == bytemuck::bytes_of(&output));
        if !written {
            self.frame.write_output(&self.gpu, output);
            self.written_output = Some(output);
        }
    }

    /// The frame uniform of each view (`MAIN_VIEW`, `REFLECTION_VIEW`, `SHADOW_VIEW`).
    fn view_uniforms(&self) -> [FrameUniform; VIEW_COUNT] {
        let camera = self.camera();
        let size = self.scene_size();
        let shared = self.shared_frame_uniform();
        let main = self.view_uniform(
            &shared,
            camera.view_projection(),
            camera.view(),
            camera.position,
            size,
            camera.view_projection(),
        );
        let shadow_camera = self.shadow_camera();
        let shadow = self.view_uniform(
            &shared,
            shadow_camera.view_projection(),
            shadow_camera.view(),
            shadow_camera.position,
            (self.sun_shadow.map_size, self.sun_shadow.map_size),
            shadow_camera.view_projection(),
        );
        let reflection = match (self.mirror(), &self.water) {
            (Some((view, projection)), Some(water)) => {
                let eye = view.inverse().w_axis.truncate();
                let size = water.settings.reflection_size.max(1);
                let rays = camera.projection() * view;
                let mut mirrored =
                    self.view_uniform(&shared, projection * view, view, eye, (size, size), rays);
                mirrored.haze_shape[2] *= REFLECTED_CLOUDS;
                mirrored
            }
            _ => main,
        };
        let mut views = [main; VIEW_COUNT];
        views[REFLECTION_VIEW] = reflection;
        views[SHADOW_VIEW] = shadow;
        // Only the main view renders at the dynamic scale.
        views[REFLECTION_VIEW].quality[3] = 1.0;
        views[SHADOW_VIEW].quality[3] = 1.0;
        // The rippled reflection gets no blocker search for its shadows' sky fill,
        // and no ground macro variation (`common.wgsl` `ground_macro`: its relief
        // map's fetch), which moves its pixels by at most 1/255.
        views[REFLECTION_VIEW].quality[0] = SKIP_BLOCKER_SEARCH;
        views[REFLECTION_VIEW].ground = [0.0; 4];
        views
    }

    /// The water's uniform, if the scene has water.
    fn water_uniform(&self) -> Option<WaterUniform> {
        let water = self.water.as_ref()?;
        let s = &water.settings;
        let shore = match s.shore {
            WaterShore::Basin => 0.0,
            WaterShore::Creek => 1.0,
        };
        Some(WaterUniform {
            sun_direction: rgb4(s.sun_direction.normalize_or_zero().into(), 0.0),
            sun_color: rgb4(hex_to_linear(s.sun_color), 0.0),
            settings: [
                shore,
                s.distortion_scale,
                s.height,
                self.time * s.time_scale,
            ],
        })
    }

    fn update_culls(&mut self) {
        let camera = self.camera();
        let forward = (camera.target - camera.position).normalize_or_zero();
        self.culls[MAIN_VIEW] = ViewCull {
            active: true,
            frustum: Frustum::from_view_projection(&camera.view_projection()),
            mask: None,
            origin: camera.position,
            forward,
        };
        let shadow = self.shadow_camera();
        self.culls[SHADOW_VIEW] = ViewCull {
            active: self.sun_shadow.enabled,
            frustum: Frustum::from_view_projection(&shadow.view_projection()),
            mask: None,
            origin: shadow.position,
            forward: (shadow.target - shadow.position).normalize_or_zero(),
        };
        self.culls[REFLECTION_VIEW].active = false;
        let mut reflection_shadow_view = None;
        if let Some(water) = &self.water
            && water.settings.reflection
            && self.culls[MAIN_VIEW]
                .frustum
                .intersects_sphere(&water.bounds)
            && water_in_view(&camera, &water.settings)
            && let Some((view, _)) = self.mirror()
            && let Some(bounds) = water.footprint.reflection_bounds(
                &camera,
                water.settings.distortion_scale,
                water.settings.reflection_size,
            )
        {
            let world = view.inverse();
            // Only the harbor's far water streaks its reflection (`water.wgsl`).
            let reach = match water.settings.shore {
                WaterShore::Basin => REFLECTION_SMEAR_REACH,
                WaterShore::Creek => Vec2::ZERO,
            };
            self.reflection_scissor = bounds.scissor(water.settings.reflection_size.max(1), reach);
            // Cull with the plain projection: the oblique near plane also skews
            // the far plane, which would reject most of the reflected scene.
            let plain = camera.projection() * view;
            // A shadow reaches the reflection only where its pass draws.
            reflection_shadow_view = Some(bounds.widened(reach).frustum(plain));
            self.culls[REFLECTION_VIEW] = ViewCull {
                active: true,
                frustum: bounds.frustum(plain),
                mask: Some(bounds.mask(plain)),
                origin: world.w_axis.truncate(),
                forward: -world.z_axis.truncate(),
            };
        }
        self.shadow_reach = ShadowReach {
            light: self.culls[SHADOW_VIEW].forward,
            floor: self.sun_shadow.receiver_floor,
            views: [Some(self.culls[MAIN_VIEW].frustum), reflection_shadow_view],
        };
    }

    fn build_draws(&mut self) {
        let Self {
            instances,
            models,
            classes,
            builder,
            joints,
            joint_visible,
            joint_posed,
            posed_groups,
            culls,
            shadow_reach,
            static_shadow_dirty,
            cache_static_shadow,
            static_shadow_draws,
            merged_records,
            merged_items,
            ..
        } = self;
        builder.clear();
        static_shadow_draws.clear();
        self.static_merged_draws.clear();
        merged_records.clear();
        merged_items.clear();
        for (_, instance) in instances.iter() {
            if !instance.visible || instance.opacity <= 0.0 {
                continue;
            }
            let Some(model) = models.at(instance.model) else {
                continue;
            };
            // The same products `joint_transforms` would make again, bit for bit.
            let at_rest =
                instance.world == Mat4::IDENTITY && instance.overrides.iter().all(Option::is_none);
            let joints: &[Mat4] = if at_rest {
                model.rest_joints.get_or_init(|| {
                    let mut rest = Vec::new();
                    model
                        .skeleton
                        .joint_transforms(Mat4::IDENTITY, &[], &mut rest);
                    rest
                })
            } else {
                model
                    .skeleton
                    .joint_transforms(instance.world, &instance.overrides, joints);
                joints
            };
            joint_visible.clear();
            for (index, node) in model.skeleton.nodes.iter().enumerate() {
                let parent = node.parent.is_none_or(|parent| joint_visible[parent]);
                let shown = instance
                    .node_visible
                    .get(index)
                    .copied()
                    .unwrap_or(node.visible);
                joint_visible.push(parent && shown);
            }
            let faded = instance.opacity < 1.0;
            let tint = [
                instance.tint[0],
                instance.tint[1],
                instance.tint[2],
                instance.opacity,
            ];
            // Faded instances keep per-part shadows for their dither.
            let merged = !model.shadow.is_empty() && !faded && culls[SHADOW_VIEW].active;
            for (part_index, part) in model.parts.iter().enumerate() {
                if !joint_visible[part.node] {
                    continue;
                }
                let (class_index, transparent) = match (faded, part.faded_class) {
                    (true, Some(faded)) => (faded, true),
                    _ => (part.class, part.transparent),
                };
                // The views the part may enter before its bounds are culled, decided
                // once rather than per instance of an instanced part.
                let candidate: [bool; VIEW_COUNT] = std::array::from_fn(|view| {
                    culls[view].active
                        && match view {
                            SHADOW_VIEW => {
                                part.cast_shadow
                                    && !(merged && part.merged_shadow)
                                    && !(*cache_static_shadow
                                        && model.scenery
                                        && part.fixed_shadow
                                        && !faded)
                            }
                            // Instanced scenery that casts no shadow is detail
                            // on the ground (Village's flowers and vegetable
                            // beds), hidden from the mirror by the banks; the
                            // meadow's tufts, which hold the reeds, stay.
                            REFLECTION_VIEW => {
                                instance.reflected
                                    && !(model.scenery
                                        && part.instances.is_some()
                                        && !part.cast_shadow
                                        && !classes
                                            .at(part.class)
                                            .is_some_and(|class| class.skips_occlusion))
                            }
                            _ => true,
                        }
                });
                let in_view = |view: usize, sphere: &Sphere| -> bool {
                    candidate[view]
                        && (!part.frustum_culled
                            || (culls[view].sees(sphere)
                                && (view != SHADOW_VIEW || shadow_reach.reaches(sphere))))
                };
                // Only blended draws sort by depth; opaque draws ignore it.
                let depth = |view: usize, sphere: &Sphere| {
                    if transparent && view != SHADOW_VIEW {
                        (sphere.center - culls[view].origin).dot(culls[view].forward)
                    } else {
                        0.0
                    }
                };
                // How a view sees a node of the part's cull tree, whose bounds have the
                // part's `local` applied: only the joint moves them (never, for the
                // scenery's identity instance). The main view tests boxes, accepting a
                // subtree wholly in view; the reflection's mask and the shadow's reach
                // take spheres.
                let joint = joints[part.node];
                let moved = joint != Mat4::IDENTITY;
                let coverage = |view: usize, node: &crate::model::CullNode| {
                    let (center, half) = if moved {
                        transformed_box(&joint, node.center, node.half)
                    } else {
                        (node.center, node.half)
                    };
                    let sphere = || Sphere {
                        center,
                        radius: half.length(),
                    };
                    if view == MAIN_VIEW {
                        culls[view].frustum.box_coverage(center, half)
                    } else if in_view(view, &sphere()) {
                        Coverage::Crossing
                    } else {
                        Coverage::Outside
                    }
                };
                // The shadow view draws only the casters its tests let in: one its
                // reach test leaves out may still write the map.
                let bridge = |view: usize, tree: &CullTree| {
                    if view == SHADOW_VIEW {
                        0
                    } else {
                        CULL_BRIDGE_INDICES / tree.unit_indices.max(1)
                    }
                };
                if let Some(Some(range)) = instance.static_ranges.get(part_index) {
                    if *cache_static_shadow
                        && *static_shadow_dirty
                        && model.scenery
                        && part.fixed_shadow
                        && !faded
                        && part.cast_shadow
                        && !part.merged_shadow
                        && culls[SHADOW_VIEW].active
                        && (!part.frustum_culled
                            || culls[SHADOW_VIEW].frustum.intersects_sphere(&range.bounds))
                    {
                        static_shadow_draws.push(Draw {
                            class: class_index,
                            first_instance: range.first,
                            instance_count: range.count,
                            ..Draw::default()
                        });
                    }
                    for (view, &enters) in candidate.iter().enumerate() {
                        match &part.cull {
                            // Runs of the stretches of instances the view sees, their
                            // records in the tree's order from the range's first.
                            Some(tree) if enters => tree.runs(
                                bridge(view, tree),
                                |node| coverage(view, node),
                                |first, count| {
                                    builder.push_range(
                                        view,
                                        class_index,
                                        transparent && view != SHADOW_VIEW,
                                        part.render_order,
                                        0.0,
                                        range.first + first,
                                        count,
                                    );
                                },
                            ),
                            Some(_) => {}
                            None if in_view(view, &range.bounds) => builder.push_range(
                                view,
                                class_index,
                                transparent && view != SHADOW_VIEW,
                                part.render_order,
                                depth(view, &range.bounds),
                                range.first,
                                range.count,
                            ),
                            None => {}
                        }
                    }
                    continue;
                }
                let transform = joints[part.node] * part.local;
                // An instanced part's tree ranges over static records; without them
                // (not yet uploaded) its instances draw one by one below.
                if let Some(tree) = part.cull.as_ref().filter(|_| part.instances.is_none()) {
                    // Runs of the ranges each view sees.
                    let mut record = None;
                    for (view, &enters) in candidate.iter().enumerate() {
                        if !enters {
                            continue;
                        }
                        tree.runs(
                            bridge(view, tree),
                            |node| coverage(view, node),
                            |first, count| {
                                let index = *record.get_or_insert_with(|| {
                                    builder.record(InstanceRecord::new(
                                        &transform,
                                        tint,
                                        instance.data,
                                    ))
                                });
                                builder.push_run(
                                    view,
                                    class_index,
                                    transparent && view != SHADOW_VIEW,
                                    part.render_order,
                                    0.0,
                                    index,
                                    first,
                                    count,
                                );
                            },
                        );
                    }
                    continue;
                }
                if let Some(segments) = &part.segments {
                    // Runs of the segments each view shows: consecutive ones are
                    // contiguous in the mesh, so a run is one draw of one record.
                    let mut record = None;
                    let mut runs: [Option<(u32, u32)>; VIEW_COUNT] = [None; VIEW_COUNT];
                    let mut flush = |view: usize, run: Option<(u32, u32)>| {
                        // An empty run draws nothing (a zero count means the whole mesh).
                        let Some((first, end)) = run.filter(|(first, end)| end > first) else {
                            return;
                        };
                        let index = *record.get_or_insert_with(|| {
                            builder.record(InstanceRecord::new(&transform, tint, instance.data))
                        });
                        builder.push_run(
                            view,
                            class_index,
                            transparent && view != SHADOW_VIEW,
                            part.render_order,
                            0.0,
                            index,
                            first,
                            end - first,
                        );
                    };
                    // A combined model's merged parts sit at its root, at rest at the
                    // origin: their segments' bounds are already where they stand.
                    let moved = transform != Mat4::IDENTITY;
                    for segment in segments {
                        // A hidden joint's segment (a destroyed cover's) shows in no view.
                        let sphere = joint_visible[segment.node].then(|| {
                            if moved {
                                segment.bounds.transformed(&transform)
                            } else {
                                segment.bounds
                            }
                        });
                        for (view, run) in runs.iter_mut().enumerate() {
                            if sphere.as_ref().is_some_and(|sphere| in_view(view, sphere)) {
                                match run {
                                    Some((_, end)) if *end == segment.indices.start => {
                                        *end = segment.indices.end;
                                    }
                                    _ => {
                                        flush(view, run.take());
                                        *run = Some((segment.indices.start, segment.indices.end));
                                    }
                                }
                            } else {
                                flush(view, run.take());
                            }
                        }
                    }
                    for (view, run) in runs.into_iter().enumerate() {
                        flush(view, run);
                    }
                    continue;
                }
                let mut emit = |world: Mat4, color: [f32; 3], data: [f32; 4]| {
                    let sphere = part.bounds.transformed(&world);
                    let mut record = None;
                    for view in 0..VIEW_COUNT {
                        if !in_view(view, &sphere) {
                            continue;
                        }
                        let index = *record.get_or_insert_with(|| {
                            builder.record(InstanceRecord::new(
                                &world,
                                [
                                    tint[0] * color[0],
                                    tint[1] * color[1],
                                    tint[2] * color[2],
                                    tint[3],
                                ],
                                data,
                            ))
                        });
                        builder.push(
                            view,
                            class_index,
                            transparent && view != SHADOW_VIEW,
                            part.render_order,
                            depth(view, &sphere),
                            index,
                        );
                    }
                };
                match &part.instances {
                    Some(list) => {
                        for item in list {
                            emit(
                                transform * item.matrix,
                                item.color,
                                item.data.unwrap_or(instance.data),
                            );
                        }
                    }
                    None => emit(transform, [1.0; 3], instance.data),
                }
            }
            if merged {
                let shadow = &culls[SHADOW_VIEW].frustum;
                if model.scenery {
                    if *cache_static_shadow && !*static_shadow_dirty {
                        continue;
                    }
                    for (group, mesh) in model.shadow.iter().enumerate() {
                        // Fixed scenery must cover every camera, including future views.
                        if shadow.intersects_sphere(&mesh.bounds)
                            && (*cache_static_shadow || shadow_reach.reaches(&mesh.bounds))
                        {
                            merged_items.push(MergedItem::new(
                                mesh,
                                instance.model,
                                group,
                                MergedBase::Static(0),
                                *cache_static_shadow,
                            ));
                        }
                    }
                } else {
                    // A still model's shadow is in the cached map until something of
                    // it changes; like the scenery's, it must then cover every camera.
                    // Its posed joints stay out of the cached map and draw into each
                    // frame's: the depth both leave is the same.
                    let cached = model.still && *cache_static_shadow;
                    let posed = cached && instance.posed > 0;
                    if posed {
                        joint_posed.clear();
                        for (index, node) in model.skeleton.nodes.iter().enumerate() {
                            let parent = node.parent.is_some_and(|parent| joint_posed[parent]);
                            let own = instance.overrides.get(index).is_some_and(Option::is_some);
                            joint_posed.push(parent || own);
                        }
                    }
                    let mut block = |slots: PosedSlots, into_cache: bool| {
                        let first = merged_records.len();
                        let mut sphere: Option<Sphere> = None;
                        if slots == PosedSlots::Posed {
                            posed_groups.clear();
                            posed_groups.resize(model.shadow.len(), false);
                        }
                        for (slot_index, slot) in model.shadow_slots.iter().enumerate() {
                            // A segment hides with its fixed joint; its vertices lie in
                            // its part's space.
                            let placed = slot.map(|(index, segment)| {
                                let part = &model.parts[index];
                                match segment
                                    .and_then(|s| part.segments.as_ref().map(|all| &all[s]))
                                {
                                    Some(segment) => (part, segment.node, segment.bounds),
                                    None => (part, part.node, part.bounds),
                                }
                            });
                            let record = match placed {
                                Some((part, node, bounds))
                                    if joint_visible[part.node]
                                        && joint_visible[node]
                                        && match slots {
                                            PosedSlots::All => true,
                                            PosedSlots::Still => !joint_posed[part.node],
                                            PosedSlots::Posed => joint_posed[part.node],
                                        } =>
                                {
                                    let world = joints[part.node] * part.local;
                                    let bounds = bounds.transformed(&world);
                                    sphere = Some(sphere.map_or(bounds, |s| s.union(&bounds)));
                                    if slots == PosedSlots::Posed {
                                        posed_groups
                                            [model.shadow_slot_groups[slot_index] as usize] = true;
                                    }
                                    InstanceRecord::new(&world, tint, instance.data)
                                }
                                _ => ZERO_RECORD,
                            };
                            merged_records.push(record);
                        }
                        match sphere {
                            Some(sphere)
                                if shadow.intersects_sphere(&sphere)
                                    && (into_cache || shadow_reach.reaches(&sphere)) =>
                            {
                                for (group, mesh) in model.shadow.iter().enumerate() {
                                    if slots == PosedSlots::Posed && !posed_groups[group] {
                                        continue;
                                    }
                                    merged_items.push(MergedItem::new(
                                        mesh,
                                        instance.model,
                                        group,
                                        MergedBase::Dynamic(first as u32),
                                        into_cache,
                                    ));
                                }
                            }
                            _ => merged_records.truncate(first),
                        }
                    };
                    match (cached, posed) {
                        (false, _) => block(PosedSlots::All, false),
                        (true, false) => {
                            if *static_shadow_dirty {
                                block(PosedSlots::All, true);
                            }
                        }
                        (true, true) => {
                            if *static_shadow_dirty {
                                block(PosedSlots::Still, true);
                            }
                            block(PosedSlots::Posed, false);
                        }
                    }
                }
            }
        }
        self.push_pool_draws();
        let base = self.static_records.len() as u32;
        let [main, shadow] = [0, 1].map(|view| self.class_order[view].positions());
        self.builder
            .finish(base, &mut self.views, [main, main, shadow]);
        self.finish_merged(base + self.builder.records.len() as u32);
        self.merged_draws.retain(|draw| {
            if draw.cached {
                self.static_merged_draws.push(*draw);
                false
            } else {
                true
            }
        });
    }

    /// Group merged shadow items into instanced draws (by pipeline, mesh page, model
    /// and group) and lay out their record bases; dynamic records start at `dynamic`.
    fn finish_merged(&mut self, dynamic: u32) {
        // Depth-only casters: order changes nothing. A group's pages follow from its
        // model and group, so each group's items stay together.
        self.merged_items.sort_unstable_by_key(|item| item.order);
        self.shadow_bases.clear();
        self.merged_draws.clear();
        for item in &self.merged_items {
            let at = self.shadow_bases.len() as u32;
            self.shadow_bases.push(match item.base {
                MergedBase::Static(record) => record,
                MergedBase::Dynamic(offset) => dynamic + offset,
            });
            match self.merged_draws.last_mut() {
                Some(last)
                    if last.model == item.model
                        && last.group == item.group
                        && last.cached == item.cached =>
                {
                    last.count += 1;
                }
                _ => self.merged_draws.push(MergedDraw {
                    model: item.model,
                    group: item.group,
                    first: at,
                    count: 1,
                    cached: item.cached,
                }),
            }
        }
    }

    /// Drop main-view draws of the effects `debug_off.effects` names.
    fn skip_debug_effects(&mut self) {
        let hidden: Vec<u16> = self
            .debug_off
            .effects
            .iter()
            .flat_map(|name| self.effects.ids_named(name))
            .collect();
        let names = &self.debug_off.effects;
        let skip = |class: &ClassEntry| {
            let shader = class.main_key.shader;
            let receives = shader.lit && class.key.receive_shadow;
            (shader.effect != 0 && hidden.contains(&shader.effect))
                || (shader.effect == 0 && shader.lit && names.iter().any(|n| n == "lit"))
                || (shader.effect == 0 && !shader.lit && names.iter().any(|n| n == "unlit"))
                || (receives && names.iter().any(|n| n == "shadowed"))
        };
        let classes = &self.classes;
        let view = &mut self.views[MAIN_VIEW];
        for list in [&mut view.opaque, &mut view.transparent] {
            list.retain(|draw| classes.at(draw.class).is_none_or(|class| !skip(class)));
        }
    }

    /// Compile pipelines for any class drawn this frame that warm-up missed.
    fn ensure_frame_pipelines(&mut self) {
        let gpu = &self.gpu;
        if self.pipelines.ensure_fixed(gpu) {
            self.stats.late_pipelines += 1;
        }
        if self.water.is_some() && self.pipelines.ensure_water(gpu) {
            self.stats.late_pipelines += 1;
        }
        if self.occlusion_drawn() {
            for draw in &self.views[MAIN_VIEW].opaque {
                let class = self.classes.at_mut(draw.class).expect("live class");
                if let (Some(key), None) = (&class.depth_key, class.depth) {
                    if self.pipelines.find(key).is_none() {
                        self.stats.late_pipelines += 1;
                    }
                    class.depth = Some(self.pipelines.ensure(gpu, &self.effects, key));
                }
            }
        }
        for (view, draws) in self.views.iter().enumerate() {
            for draw in draws.opaque.iter().chain(&draws.transparent) {
                let class = self.classes.at_mut(draw.class).expect("live class");
                let (slot, key) = if view == SHADOW_VIEW {
                    (&mut class.shadow, &class.shadow_key)
                } else {
                    (&mut class.main, &class.main_key)
                };
                if slot.is_none() {
                    // Only a real compile counts; a new class may reuse a cached one.
                    if self.pipelines.find(key).is_none() {
                        self.stats.late_pipelines += 1;
                    }
                    *slot = Some(self.pipelines.ensure(gpu, &self.effects, key));
                }
                if view != SHADOW_VIEW
                    && let (Some(key), None) = (&class.back_key, class.back)
                {
                    if self.pipelines.find(key).is_none() {
                        self.stats.late_pipelines += 1;
                    }
                    class.back = Some(self.pipelines.ensure(gpu, &self.effects, key));
                }
            }
        }
    }

    /// Draw one frame at `time` seconds (the effect and water clock).
    pub fn render(&mut self, time: f32) -> Result<(), String> {
        let atmosphere = self.atmosphere.enabled;
        self.atmosphere.enabled &= !self.debug_off.atmosphere;
        let result = self.render_frame(time);
        self.atmosphere.enabled = atmosphere;
        result
    }

    fn render_frame(&mut self, time: f32) -> Result<(), String> {
        if let Some(error) = self.error() {
            return Err(error);
        }
        // Configuring the canvas replaces its drawing buffer, so it waits for a frame
        // that has not taken the canvas's texture yet and finds every earlier frame
        // done: one still on the GPU would be lost instead of shown.
        if self.pacing_reset_due && self.frame.frames_in_flight() == 0 {
            self.frame.reset_canvas_pacing(&self.gpu);
            self.pacing_reset_due = false;
        }
        self.time = time;
        self.meshes.collect_released();
        self.update_textures();
        self.run_bakes();
        self.upload_static();
        self.update_culls();
        self.build_draws();
        if !self.debug_off.effects.is_empty() {
            self.skip_debug_effects();
        }
        self.ensure_frame_pipelines();
        let base = self.static_records.len() as u32;
        let dynamic = base + self.builder.records.len() as u32;
        self.ensure_capacity(dynamic + self.merged_records.len() as u32);
        if !self.builder.records.is_empty() {
            self.frame
                .instances()
                .write(&self.gpu, base, &self.builder.records);
        }
        if !self.merged_records.is_empty() {
            self.frame
                .instances()
                .write(&self.gpu, dynamic, &self.merged_records);
        }
        self.frame.write_shadow_bases(&self.gpu, &self.shadow_bases);
        self.write_view_uniforms();
        self.draw_frame(self.culls[REFLECTION_VIEW].active, false)?;
        self.stats.instance_records = dynamic + self.merged_records.len() as u32;
        Ok(())
    }

    /// Draw the sun shadow, water reflection and main view passes, then the output:
    /// into the canvas, or for `warm_up` into an offscreen probe.
    fn draw_frame(&mut self, reflection: bool, warm_up: bool) -> Result<(), String> {
        let copy_static = self.sun_shadow.enabled && self.cache_static_shadow;
        // Most maps redraw their fixed scenery each frame; only a cached set holds the
        // second shadow map's memory, and a newly allocated one starts unrendered.
        if self.frame.keep_static_shadow(&self.gpu, copy_static) {
            self.static_shadow_dirty = true;
        }
        let scene = Scene {
            classes: &self.classes,
            meshes: &self.meshes,
            materials: &self.materials,
            pipelines: &self.pipelines,
            pools: &self.pools,
            models: &self.models,
            views: &self.views,
            main_occluders: self.views[MAIN_VIEW]
                .opaque
                .iter()
                .position(|draw| {
                    self.classes
                        .at(draw.class)
                        .is_some_and(|class| class.skips_occlusion)
                })
                .unwrap_or(self.views[MAIN_VIEW].opaque.len()),
            merged_draws: &self.merged_draws,
            static_shadow_draws: &self.static_shadow_draws,
            static_merged_draws: &self.static_merged_draws,
            water: self.water.as_ref(),
            background: hex_to_linear(self.environment.background),
            rebuild_static: copy_static && self.static_shadow_dirty,
            copy_static,
            reflection,
            reflection_scissor: self.reflection_scissor,
            // Warm-up draws every pass, so their pipelines are ready either way.
            sky: warm_up || (self.atmosphere.enabled && !self.debug_off.sky),
            bloom: warm_up || (self.bloom_on() && !self.debug_off.bloom),
            occlusion: warm_up || self.occlusion_drawn(),
        };
        let stats = &mut self.stats;
        stats.draw_calls = 0;
        stats.triangles = 0;
        stats.reflection_draw_calls = 0;
        stats.reflection_triangles = 0;
        stats.occlusion_draw_calls = 0;
        stats.occlusion_triangles = 0;
        let result = if warm_up {
            self.frame.warm_up(&self.gpu, &scene, stats);
            Ok(())
        } else {
            self.frame.draw(&self.gpu, &scene, stats)
        };
        stats.main_triangles = stats.triangles
            - stats.shadow_triangles
            - stats.reflection_triangles
            - stats.occlusion_triangles;
        if copy_static {
            self.static_shadow_dirty = false;
        }
        result
    }

    /// Counters for the last frame and current allocations.
    pub fn stats(&self) -> RenderStats {
        let mut stats = self.stats;
        stats.pipelines = self.pipelines.count() as u32;
        stats.shader_modules = self.pipelines.module_count() as u32;
        stats.meshes = self.meshes.count() as u32;
        stats.unused_meshes = self.meshes.unused() as u32;
        stats.materials = self.materials.count() as u32;
        stats.textures = self.textures.count() as u32;
        stats.textures_pending = self.textures.pending() as u32;
        stats.models = self.models.len() as u32;
        stats.instances = self.instances.len() as u32;
        stats.draw_classes = self.classes.len() as u32;
        let (pools, pool_instances) = self.pool_totals();
        stats.pools = pools;
        stats.pool_instances = pool_instances;
        // Mesh pages, material uniforms, 3 view uniforms, instance buffer, output,
        // occlusion and water uniforms, and a record store per pool.
        stats.buffers = (self.meshes.buffers()
            + self.materials.count()
            + VIEW_COUNT
            + 3
            + self.water.is_some() as usize
            + pools as usize) as u32;
        let (width, height) = self.size();
        stats.gpu_bytes = self.meshes.bytes()
            + self.textures.bytes()
            + self.frame.target_bytes()
            + self.water.as_ref().map_or(0, |w| w.gpu.target_bytes())
            + u64::from(self.frame.instances().capacity()) * RECORD_SIZE
            + self.pool_bytes()
            + width as u64 * height as u64 * 4;
        stats.mesh_slack_bytes = self.meshes.slack_bytes();
        stats
    }
}

/// `WaterSurface.waterInView`: whether any view corner ray misses the calm
/// square of the water plane (or the plane itself), so open water shows.
fn water_in_view(camera: &PerspectiveCamera, settings: &WaterSettings) -> bool {
    if settings.calm_extent <= 0.0 {
        return true;
    }
    [(-1.0, -1.0), (1.0, -1.0), (-1.0, 1.0), (1.0, 1.0)]
        .into_iter()
        .any(|(x, y)| {
            camera
                .pick_ground(Vec2::new(x, y), settings.height)
                .is_none_or(|hit| hit.x.abs().max(hit.z.abs()) > settings.calm_extent)
        })
}

/// A number for `key`, the same for the page's lifetime and known before the pipeline
/// exists, by which opaque draws sort (`DrawState::pipeline`).
fn pipeline_rank(ranks: &mut HashMap<PipelineKey, u32>, key: &PipelineKey) -> u32 {
    let next = ranks.len() as u32;
    *ranks.entry(*key).or_insert(next)
}
