//! Presentation: turns `RenderState` into renderer instances each frame. Port of
//! `presentation.ts` and its helpers (view settings, cameras and first person,
//! suspension, world-space HUD, pickups, mines, debris, wrecks, felling trees,
//! flags, theme lighting and water, warm-up).
//!
//! It never moves simulation state: poses are interpolated copies, and
//! render-only motion (hit shake, suspension, recoil, felling boughs) lives here.
//! Pure calculations compile natively and carry the unit tests; [`Presentation`]
//! drives the browser renderer.
//!
//! Draw-call budget: vehicles, bars, pickups, mines and identical covers are
//! instances of models shared by kind and team, so the renderer batches every
//! instance of a part into one instanced draw; themed scenery is baked static.

pub mod aim_assist;
pub mod camera_rig;
pub mod first_person;
pub mod generated;
pub mod geometry_cache;
pub mod hud;
pub mod input;
pub mod model_catalog;
pub mod models;
pub mod posing;
pub mod preparation;
pub mod shell_flight;
pub mod shell_path;
pub mod suspension;
pub mod theme;
pub mod view_settings;
pub mod wreck_library;

#[cfg(any(target_arch = "wasm32", feature = "native"))]
pub mod aim_line;
// Built natively too, for its tests; only the page and the apps draw with it.
#[cfg_attr(not(any(target_arch = "wasm32", feature = "native")), allow(dead_code))]
mod cottage_layouts;
#[cfg_attr(not(any(target_arch = "wasm32", feature = "native")), allow(dead_code))]
mod house_rest;
#[cfg(any(target_arch = "wasm32", feature = "native"))]
mod view;

#[cfg(any(target_arch = "wasm32", feature = "native"))]
pub use view::{PrepareStatus, Presentation};

use crate::effects::{EffectDefinition, effect};

/// Flag cloth rippling in the arena breeze (`flags.ts`).
pub const FLAG_CLOTH: EffectDefinition = effect(
    models::FLAG_CLOTH_EFFECT,
    wgsl!("presentation/shaders/flag_cloth.wgsl"),
);

/// Every pickup kind of a shape from one mesh: the instance picks the atlas tile,
/// shows its pallet whole or crushed and weathers it a little differently.
pub const PICKUP_FACE: EffectDefinition = effect(
    sloppy_core::models::PICKUP_FACE_EFFECT,
    wgsl!("presentation/shaders/pickup_face.wgsl"),
)
.with_shared_surface(wgsl!("presentation/shaders/pickup_face_surface.wgsl"));

/// Effects presentation registers before building its models.
pub const PRESENTATION_EFFECTS: [EffectDefinition; 2] = [FLAG_CLOTH, PICKUP_FACE];
