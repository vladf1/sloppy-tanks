//! wasm-bindgen exports for the page: a thin, coarse-grained API over the shared core
//! and the renderer. Hot loops and game state stay on this side of the boundary.
//! With the `native` feature the same `Game` and `NetGame` serve the desktop shell
//! (`crates/desktop`) as plain Rust.
//!
//! - [`Game`] (`game.rs`): single-player play, one call per frame.
//! - [`NetGame`] (`net_game.rs`): one multiplayer room page, one call per frame.
//! - [`nerd_rows`]: the Stats for nerds rows both shells lay out.
//! - [`WireView`]: binary room messages as the former JSON, for the Node checks.
//! - `RenderLab` (`lab.rs`) and `EffectsLab` (`effects_lab.rs`): the development labs of
//!   `tools/render-lab.html` and `tools/effects-lab.html`, built only with the `labs` feature.

#![recursion_limit = "256"]

pub mod battle_report;
pub mod catalog;
pub mod events;
pub mod feedback;
pub mod frame_clock;
mod frame_slots;
pub mod hud;
pub mod lab_scene;
pub mod nerd_rows;
pub mod recap;
pub mod room_notices;
pub mod room_text;
pub mod sounds;

#[cfg(test)]
mod page_json_tests;
#[cfg(test)]
mod ts_copies_tests;

/// Where the game runs, for the few things a page and the app say differently on purpose
/// ("in this browser" or "on this computer", RELOAD or BATTLE SETUP); everything else
/// they show is the same text from this crate.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, serde::Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Shell {
    /// A browser page: the egui shell built for wasm32 (`crates/desktop`), or the
    /// engine's fixture pages.
    #[default]
    Page,
    /// The native app (`crates/desktop`) on macOS, Windows or iPad.
    Desktop,
}

#[cfg(all(target_arch = "wasm32", feature = "labs"))]
mod effects_lab;
#[cfg(any(target_arch = "wasm32", feature = "native"))]
mod game;
#[cfg(all(target_arch = "wasm32", feature = "labs"))]
mod lab;
#[cfg(any(target_arch = "wasm32", feature = "native"))]
mod net_game;
#[cfg(any(target_arch = "wasm32", feature = "native"))]
mod page;
#[cfg(all(not(target_arch = "wasm32"), feature = "native"))]
mod records;
#[cfg(any(target_arch = "wasm32", feature = "native"))]
mod stats;

#[cfg(all(target_arch = "wasm32", feature = "labs"))]
pub use effects_lab::EffectsLab;
pub use frame_slots::{frame_slot, net_frame_slot};
#[cfg(any(target_arch = "wasm32", feature = "native"))]
pub use game::{Game, GameConfig};
#[cfg(all(target_arch = "wasm32", feature = "labs"))]
pub use lab::RenderLab;
#[cfg(any(target_arch = "wasm32", feature = "native"))]
pub use net_game::{NetConfig, NetGame};
#[cfg(all(not(target_arch = "wasm32"), feature = "native"))]
pub use page::clock_start;
#[cfg(any(target_arch = "wasm32", feature = "native"))]
pub use page::{BakedPixels, HUD_UPDATE_EVERY_FRAMES, PageError, now_ms};
#[cfg(any(target_arch = "wasm32", feature = "native"))]
pub use page::{CameraPreferences, ViewConfig};
#[cfg(all(not(target_arch = "wasm32"), feature = "native"))]
pub use records::set_records_file;

/// One connection's binary room messages as the JSON protocol sent them (see
/// `sloppy_core::net::wire_view`), for the Node checks that follow a room's state
/// (`scripts/state-mirror.mjs`). The page itself never needs it.
#[cfg(all(target_arch = "wasm32", feature = "js-api"))]
#[wasm_bindgen::prelude::wasm_bindgen]
#[derive(Default)]
pub struct WireView(sloppy_core::net::wire_view::WireView);

#[cfg(all(target_arch = "wasm32", feature = "js-api"))]
#[wasm_bindgen::prelude::wasm_bindgen]
impl WireView {
    #[wasm_bindgen::prelude::wasm_bindgen(constructor)]
    pub fn new() -> Self {
        Self::default()
    }

    /// The message as JSON text; frames advance this view's mirror.
    pub fn json(&mut self, bytes: &[u8]) -> Result<String, wasm_bindgen::JsValue> {
        self.0
            .binary(bytes)
            .map(|value| value.to_string())
            .map_err(|error| wasm_bindgen::JsValue::from_str(&error))
    }
}

/// The generated textures the arena of Battle Setup map `map` will have the page bake
/// (`bake_texture` keys). The page may start them as soon as the engine has loaded,
/// before the arena is built and claims them (`Game::claim_texture_bake`).
#[cfg(all(target_arch = "wasm32", feature = "js-api"))]
#[wasm_bindgen::prelude::wasm_bindgen]
pub fn map_texture_bakes(map: &str) -> Vec<String> {
    use sloppy_core::sim::map_options::MapId;
    use sloppy_core::sim::maps::MAPS;
    let theme = MapId::parse(map)
        .and_then(|id| MAPS.iter().find(|candidate| candidate.id == id))
        .and_then(|map| map.theme);
    theme.map_or_else(Vec::new, |theme| {
        sloppy_render::presentation::generated::theme_bakes(theme.as_str())
            .iter()
            .map(|key| key.to_string())
            .collect()
    })
}

/// The strips of rows, top first, that make up band `band` of a bake's `bands`. A
/// band's strips lie all over the ground: the quarry's worked floor costs more a row
/// than the sand round it, and the arena waits for the slowest band.
#[cfg(any(target_arch = "wasm32", test))]
pub fn bake_strips(band: u32, bands: u32) -> impl Iterator<Item = std::ops::Range<usize>> {
    const STRIPS_PER_BAND: u32 = 5;
    let strips = bands * STRIPS_PER_BAND;
    let row =
        move |strip: u32| sloppy_core::models::QUARRY_SOIL_SIZE * strip as usize / strips as usize;
    (band..strips)
        .step_by(bands as usize)
        .map(move |strip| row(strip)..row(strip + 1))
}

/// Band `band` of `bands` of a generated texture key as RGBA8, its strips
/// ([`bake_strips`]) one after another, for the page's bake workers: further instances
/// of this module that run only this call, off the main thread
/// (`Game::claim_texture_bake`). `None` for a key the engine does not bake.
#[cfg(target_arch = "wasm32")]
#[wasm_bindgen::prelude::wasm_bindgen]
pub fn bake_texture(key: &str, band: u32, bands: u32) -> Option<js_sys::Uint8Array> {
    use sloppy_core::models::effects_scenery::QUARRY_SOIL_TEXTURE;
    use sloppy_core::models::{QUARRY_SOIL_SIZE, sand_accum, write_quarry_ground};
    if key != QUARRY_SOIL_TEXTURE || band >= bands {
        return None;
    }
    let row_bytes = QUARRY_SOIL_SIZE * 4;
    let rows: usize = bake_strips(band, bands).map(|strip| strip.len()).sum();
    let mut pixels = vec![0; rows * row_bytes];
    let mut rest = &mut pixels[..];
    for strip in bake_strips(band, bands) {
        let (out, after) = rest.split_at_mut(strip.len() * row_bytes);
        write_quarry_ground(sand_accum(), strip.start, out);
        rest = after;
    }
    Some(js_sys::Uint8Array::from(&pixels[..]))
}

#[cfg(test)]
mod tests {
    use super::bake_strips;

    #[test]
    fn a_bakes_bands_cover_every_row_once() {
        for bands in 1..=6 {
            let mut strips: Vec<_> = (0..bands).flat_map(|b| bake_strips(b, bands)).collect();
            strips.sort_by_key(|strip| strip.start);
            assert_eq!(strips[0].start, 0);
            assert!(strips.windows(2).all(|pair| pair[0].end == pair[1].start));
            let last = strips.last().map(|strip| strip.end);
            assert_eq!(last, Some(sloppy_core::models::QUARRY_SOIL_SIZE));
        }
    }
}
