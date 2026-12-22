//! Replaces `loading-assets.ts`, which waited for whatever textures scenery
//! construction had started loading: here the textures a scene needs are read
//! from its built node tree, so presentation can generate them before the first
//! frame.

use crate::scene::{Node, TextureSource};
use crate::sim::maps::MapTheme;

/// The texture files of `theme`'s scenery (`build_scenery`), which a page fetches as an
/// arena's build begins rather than once that model, the build's costliest piece, has
/// been built (a test keeps each list equal to what its scenery draws).
pub fn scenery_texture_files(theme: MapTheme) -> &'static [&'static str] {
    match theme {
        MapTheme::Village => &[
            "textures/ground/dry-grass.webp",
            "textures/ground/packed-dirt.webp",
            "textures/ground/village-ground.webp",
            "textures/water/normals.webp",
            "textures/trees/atlas.webp",
            "textures/walls/weathered-concrete.webp",
            "textures/houses/siding.webp",
            "textures/houses/shingles.webp",
            "textures/houses/clapboard.webp",
            "textures/houses/stone.webp",
            "textures/houses/brick.webp",
        ],
        MapTheme::Harbor => &[
            "textures/water/normals.webp",
            "textures/harbor/steel.webp",
            "textures/harbor/dock.webp",
            "textures/harbor/container-ribbed.webp",
            "textures/harbor/container.webp",
        ],
        MapTheme::Neighborhood => &[
            "textures/ground/dry-grass.webp",
            "textures/ground/turf.webp",
            "textures/ground/paving.webp",
            "textures/trees/atlas.webp",
            "textures/walls/weathered-concrete.webp",
        ],
        MapTheme::Quarry => &[
            "textures/ground/packed-dirt.webp",
            "textures/tanks/armor-wear.webp",
            "textures/tanks/armor-camo.webp",
            "textures/quarry/sandstone.webp",
            "textures/walls/weathered-concrete.webp",
            "textures/harbor/steel.webp",
        ],
    }
}

/// The texture files every round's build loads beside its scenery's: the vehicles,
/// supplies, covers, wrecks and the debris they break into.
const ROUND_TEXTURE_FILES: &[&str] = &[
    "textures/tanks/armor-camo.webp",
    "textures/tanks/armor-wear.webp",
    "textures/tanks/armor-scorch.webp",
    "textures/pickups/atlas.webp",
    "textures/houses/siding.webp",
];

/// The standard maps' concrete walls, timber walls, crates and drums.
const STANDARD_COVER_TEXTURE_FILES: &[&str] = &[
    "textures/walls/weathered-concrete.webp",
    "textures/wood/timber.webp",
    "textures/barrels/painted-drum.webp",
];

/// Harbor Havoc's crates and drums. Its barriers and sea wall are drawn from the dock
/// tile its scenery already fetches.
const HARBOR_COVER_TEXTURE_FILES: &[&str] = &[
    "textures/wood/timber.webp",
    "textures/barrels/painted-drum.webp",
];

/// The village's trees beside them, the one cover a theme alone has: their bark, birch
/// bark, and the rings of a felled tree's cut.
const VILLAGE_COVER_TEXTURE_FILES: &[&str] = &[
    "textures/walls/weathered-concrete.webp",
    "textures/wood/timber.webp",
    "textures/barrels/painted-drum.webp",
    "textures/trees/bark.webp",
    "textures/trees/birch.webp",
    "textures/trees/rings.webp",
];

/// Senda's cover: its houses' stucco and solar cells, the Craftsman wings' and porches' brick, the
/// stacked stone (sandstone) of the Prairie porches' piers and the buff wings, the lot
/// walls' split-face block, and its oaks and the parkways' young birches: their bark,
/// birch bark, and the rings of a felled tree's cut. Its tile roofs need no file the
/// round's scenery does not already fetch.
const SENDA_COVER_TEXTURE_FILES: &[&str] = &[
    "textures/houses/brick.webp",
    "textures/houses/solar.webp",
    "textures/houses/stucco.webp",
    "textures/quarry/sandstone.webp",
    "textures/trees/bark.webp",
    "textures/trees/birch.webp",
    "textures/trees/rings.webp",
    "textures/walls/weathered-concrete.webp",
];

/// Every texture file a round on `theme` loads while its arena builds, each once. The
/// renderer reports a build that asks for a file this leaves out, or none for one it
/// names.
pub fn round_texture_files(theme: MapTheme) -> Vec<&'static str> {
    let covers = match theme {
        MapTheme::Village => VILLAGE_COVER_TEXTURE_FILES,
        MapTheme::Harbor => HARBOR_COVER_TEXTURE_FILES,
        MapTheme::Quarry => STANDARD_COVER_TEXTURE_FILES,
        MapTheme::Neighborhood => SENDA_COVER_TEXTURE_FILES,
    };
    let mut files: Vec<&'static str> = Vec::new();
    for &file in [scenery_texture_files(theme), ROUND_TEXTURE_FILES, covers]
        .into_iter()
        .flatten()
    {
        if !files.contains(&file) {
            files.push(file);
        }
    }
    files
}

/// Every texture drawn by `root` (visible or not), in first-use order without
/// duplicates: material maps, bump maps, emissive maps and effect inputs
/// (`extra_textures`). File sources are paths
/// under `public/`; generated ones are baked in Rust or drawn by the browser (see
/// `bake_quarry_ground` and `effects_scenery::canvas_texture`).
pub fn node_textures(root: &Node) -> Vec<TextureSource> {
    let mut textures = Vec::new();
    let mut add = |source: &TextureSource| {
        if !textures.contains(source) {
            textures.push(source.clone());
        }
    };
    root.traverse(glam::DMat4::IDENTITY, &mut |node, _| {
        let Some(drawable) = &node.drawable else {
            return;
        };
        let material = &drawable.material;
        let maps = [&material.map, &material.bump_map, &material.emissive_map];
        for texture in maps.into_iter().flatten() {
            add(&texture.source);
        }
        for (_, texture) in &material.extra_textures {
            add(&texture.source);
        }
    });
    textures
}
