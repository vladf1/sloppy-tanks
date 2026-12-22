//! Custom material effects: named WGSL snippets that replace the TSL node hooks
//! the Three.js materials used (`positionNode`, `vertexNode`, `colorNode`,
//! `opacityNode`, `normalNode`, ...).
//!
//! A snippet may define any of these functions; missing ones become no-ops:
//!
//! ```wgsl
//! // Local space, before the instance transform (positionNode / normalLocal).
//! fn effect_vertex(v: ptr<function, EffectVertex>) { ... }
//! // World space, after it (billboards, world-aligned sway).
//! fn effect_world(w: ptr<function, EffectWorld>, v: EffectVertex) { ... }
//! // Clip space, after the view projection (screen-sized sprites, vertexNode).
//! fn effect_clip(clip: ptr<function, vec4f>, w: EffectWorld, v: EffectVertex) { ... }
//! // Before alpha test, lighting and fog (colorNode, opacityNode, normalNode,
//! // roughness/metalness/emissive nodes). The shadow pass runs it too.
//! fn effect_surface(s: ptr<function, Surface>, f: EffectFragment) { ... }
//! ```
//!
//! Snippets read `material.params` (the `Effect::Custom` params, 16 floats as
//! four vec4s), `frame.camera_position.w` (time in seconds), the frame's camera
//! vectors and per-instance `instance_data`; `extra0`/`extra1` start at zero and
//! carry what a vertex hook writes to the fragment. Shader variants are assembled
//! per material and cached by variant key, so an effect costs one pipeline per
//! distinct material setup.
//!
//! Hooks may instead be shared ones, behind a uniform branch on the material's
//! effect: shared surface hooks (`EffectDefinition::shared_surface`) ride in every
//! lit surface variant without a surface hook of its own, so those materials draw
//! with a plain lit fragment stage (unlit hooks, `shared_unlit`, share one unlit
//! stage among their own effects), and shared vertex hooks (`shared_vertex`) in one
//! vertex stage for every effect that has them (plain variants keep their own, which
//! the branches would slow). WebKit compiles each distinct stage at first use on a cold start,
//! about 0.3 s for a lit fragment stage, 0.1 s for an unlit one and 0.05 s for a
//! vertex stage, and a debris glow, a pallet's wear, a crown's normals, a tread
//! mark's grain or a billboard's corners each cost one for a few lines of their own.
//! Only the particles' few-vertex billboards share vertex hooks: the branches'
//! material read cost every vertex of a tree crown, a flag or a pallet (0.005 ms of
//! an iPad-size village frame). Only short unlit hooks share, and not with plain
//! unlit materials, whose blended pixels the branches changed by a bit, which the
//! output's haze test can turn into a visible step; the smoke puffs, streaks and
//! blast rings, whose pixels overlap many deep, keep stages of their own, sized for
//! themselves.

use std::sync::OnceLock;

use sloppy_core::models::{effects_props, effects_scenery};
use sloppy_core::scene::{Effect, Material};

/// One registered effect.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct EffectDefinition {
    /// The `Effect::Custom` name that selects it.
    pub name: &'static str,
    /// WGSL defining any of `effect_vertex`, `effect_world`, `effect_surface`.
    pub wgsl: &'static str,
    /// WGSL appended after `wgsl` that defines this definition's hooks from
    /// functions its `wgsl` shares with other definitions (the kinds of [`MODES`]),
    /// so the binary holds the shared source once; usually empty.
    pub entry: &'static str,
    /// WGSL defining any of `effect_vertex`, `effect_world` and `effect_clip` (and
    /// only what they use, named for the effect) for the effects with shared vertex
    /// hooks to share one vertex stage, in place of any in `wgsl`
    /// (`shader::shader_source`); usually empty.
    pub shared_vertex: &'static str,
    /// WGSL defining `effect_surface` (and only what it uses, named for the effect)
    /// for lit materials to share, in place of one in `wgsl`; usually empty.
    pub shared_surface: &'static str,
    /// `shared_surface` rides in the unlit variants of the effects sharing unlit
    /// hooks instead of the lit variants.
    pub shared_unlit: bool,
    /// The shadow pass dithers the caster away with the instance opacity, like
    /// the renderer's faded instances (`debris-fade.ts`).
    pub shadow_fade: bool,
    /// The vertex motion is a small cosmetic sway that leaves the cut-out alpha
    /// alone, so the caster may still merge into its model's still shadow.
    pub still_shadow: bool,
    /// Blades too thin and too restless for the quarter-size ambient occlusion: they
    /// draw no occlusion depth, so the ground under them keeps its own steady shade.
    /// Drawn into it, each blade a pixel or two across caught and missed the probes
    /// as it swayed (or as the camera moved), and a soft halo round every tuft
    /// flickered like shimmering light.
    pub skips_occlusion: bool,
    /// The farthest its vertex hooks move a vertex, per metre between the vertex and
    /// its instance's origin: a view culls a static scatter of its instances by boxes
    /// grown by it (`model::cut_scenery`). `None` where nothing bounds the motion,
    /// which leaves such scenery whole.
    pub vertex_reach: Option<f32>,
    /// The hooks it defines, its own (`wgsl` and `entry`) and shared, found once
    /// when the registry takes the definition: every model part registered asks, and
    /// searching a large snippet each time added up.
    hooks: Option<[Hooks; 2]>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Hooks {
    vertex: bool,
    world: bool,
    clip: bool,
    surface: bool,
}

impl Hooks {
    fn of(wgsl: &str, entry: &str) -> Self {
        let defines = |hook: &str| wgsl.contains(hook) || entry.contains(hook);
        Self {
            vertex: defines("fn effect_vertex("),
            world: defines("fn effect_world("),
            clip: defines("fn effect_clip("),
            surface: defines("fn effect_surface("),
        }
    }
}

/// An effect with the default flags.
pub(crate) const fn effect(name: &'static str, wgsl: &'static str) -> EffectDefinition {
    EffectDefinition {
        name,
        wgsl,
        entry: "",
        shared_vertex: "",
        shared_surface: "",
        shared_unlit: false,
        shadow_fade: false,
        still_shadow: false,
        skips_occlusion: false,
        vertex_reach: None,
        hooks: None,
    }
}

impl EffectDefinition {
    /// The definition with `wgsl` as its shared vertex hooks.
    pub(crate) const fn with_shared_vertex(self, wgsl: &'static str) -> Self {
        Self {
            shared_vertex: wgsl,
            ..self
        }
    }

    /// The definition with `wgsl` as its shared surface hook.
    pub(crate) const fn with_shared_surface(self, wgsl: &'static str) -> Self {
        Self {
            shared_surface: wgsl,
            ..self
        }
    }

    /// The definition with `wgsl` as a shared surface hook for unlit materials.
    pub(crate) const fn with_shared_unlit_surface(self, wgsl: &'static str) -> Self {
        Self {
            shared_surface: wgsl,
            shared_unlit: true,
            ..self
        }
    }

    /// The definition with its hooks looked up.
    fn with_hooks(self) -> Self {
        Self {
            hooks: Some(self.find_hooks()),
            ..self
        }
    }

    fn find_hooks(&self) -> [Hooks; 2] {
        [
            Hooks::of(self.wgsl, self.entry),
            Hooks::of(self.shared_vertex, self.shared_surface),
        ]
    }

    /// Its own hooks and its shared ones.
    fn hooks(&self) -> [Hooks; 2] {
        self.hooks.unwrap_or_else(|| self.find_hooks())
    }

    // Whether it has each hook, its own or a shared one.
    pub fn has_vertex(&self) -> bool {
        self.hooks().iter().any(|hooks| hooks.vertex)
    }
    pub fn has_world(&self) -> bool {
        self.hooks().iter().any(|hooks| hooks.world)
    }
    pub fn has_clip(&self) -> bool {
        self.hooks().iter().any(|hooks| hooks.clip)
    }
    pub fn has_surface(&self) -> bool {
        self.hooks().iter().any(|hooks| hooks.surface)
    }

    /// Whether it defines vertex-stage hooks of its own, in `wgsl` or `entry`.
    pub fn has_own_vertex_hooks(&self) -> bool {
        let [own, _] = self.hooks();
        own.vertex || own.world || own.clip
    }
    /// Whether its surface hook is its own, in `wgsl` or `entry`.
    pub fn has_own_surface(&self) -> bool {
        self.hooks()[0].surface
    }
    pub fn has_shared_vertex(&self) -> bool {
        !self.shared_vertex.is_empty()
    }
    pub fn has_shared_surface(&self) -> bool {
        !self.shared_surface.is_empty()
    }
    /// Whether its shared surface hook rides in the dispatch of a `lit` or unlit
    /// variant (`shader::surface_hook`).
    pub fn shares_surface_with(&self, lit: bool) -> bool {
        self.has_shared_surface() && self.shared_unlit != lit
    }
    /// Whether its materials name it to the shared hooks (`MaterialUniform::features`).
    pub fn shares_hooks(&self) -> bool {
        self.has_shared_vertex() || self.has_shared_surface()
    }
}

/// Cloth ripple for flags and banners (vertex hook). The mesh lies in its local
/// XY plane, pinned at `uv.x = 0`. params[0] = (amplitude m, wavelength m,
/// speed rad/s, unused).
pub const WAVE: EffectDefinition = effect("wave", wgsl!("shaders/effects/wave.wgsl"));

/// A glowing band that scrolls up the surface and thins its opacity (surface
/// hook). params[0] = (glow rgb linear, speed rad/s); params[1] = (bands per
/// metre × 2π, minimum opacity, unused, unused).
pub const PULSE: EffectDefinition = effect("pulse", wgsl!("shaders/effects/pulse.wgsl"));

/// Smoke, fire and dust puffs: a camera-facing quad sized by the instance's X/Y
/// scale, shaded as a sun-lit billow with a boiling noise rim that glows by its
/// heat. Instance tint is the linear smoke color and opacity; `instance_data` =
/// (seed, heat, erosion, softness). No params.
pub const PUFF: EffectDefinition = effect("puff", wgsl!("shaders/effects/puff.wgsl"))
    .with_shared_vertex(wgsl!("shaders/effects/puff_vertex.wgsl"));

/// Additive sparks, tracers, glows and flame tongues. `instance_data` =
/// (direction xyz, kind). No params.
pub const STREAK: EffectDefinition = effect("streak", wgsl!("shaders/effects/streak.wgsl"))
    .with_shared_vertex(wgsl!("shaders/effects/streak_vertex.wgsl"));

/// Firelight on the ground, drawn brightening what it covers ([`brightens`]). Tint = the
/// light's colour and strength. No params.
pub const GROUND_LIGHT: EffectDefinition =
    effect("ground-light", wgsl!("shaders/effects/ground_light.wgsl"));

/// Whether `material` multiplies the light on what it covers (`BlendMode::Brighten`)
/// instead of adding its own.
pub fn brightens(material: &Material) -> bool {
    matches!(&material.effect, Effect::Custom { name, .. } if *name == GROUND_LIGHT.name)
}

/// Baked fuel and soot in a wreck opening. One record per visible vent.
pub const WRECK_FLAME: EffectDefinition =
    effect("wreck-flame", wgsl!("shaders/effects/wreck_flame.wgsl"))
        .with_shared_vertex(wgsl!("shaders/effects/wreck_flame_vertex.wgsl"));

/// A blast's ground decals: dust ring, shockwave and scorch. `instance_data` =
/// (age s, phase rad, kind, strength). No params.
pub const BLAST_RING: EffectDefinition =
    effect("blast-ring", wgsl!("shaders/effects/blast_ring.wgsl"));

/// Fading tread marks (`tracks.ts`). `instance_data` = (birth s, strength);
/// params[0].x is the trail clock, which the track pool writes every frame.
pub const TRACK_MARK: EffectDefinition =
    effect("track-mark", "").with_shared_unlit_surface(wgsl!("shaders/effects/track_mark.wgsl"));

/// Lit debris chips with a per-instance glow for hot clods, and sawn wood with its bare
/// wood paler than its faces. `instance_data` = (glow rgb linear, 0) or (second rgb
/// linear, 1), the vertex colours a piece's shade and the mask of that second colour. No params.
pub const DEBRIS_CHIP: EffectDefinition = EffectDefinition {
    shared_surface: wgsl!("shaders/effects/debris_chip.wgsl"),
    ..effect("debris-chip", "")
};

/// Soft dust billboards (`effect-materials.ts` `dustMaterial`): track dust and
/// quarry wisps. Instance tint is the linear color and opacity. No params.
pub const DUST: EffectDefinition = effect("dust", "")
    .with_shared_vertex(wgsl!("shaders/effects/dust_vertex.wgsl"))
    .with_shared_unlit_surface(wgsl!("shaders/effects/dust.wgsl"));

// ------------------------------------------------------------------ model effects
// The `Effect::Custom` names of `sloppy_core::models::effects_props` and
// `effects_scenery`, with the semantics documented there.

/// Burnt wreck darkening of base and emissive color (`wreck-aging.ts`).
pub const WRECK_AGING: EffectDefinition = EffectDefinition {
    shared_surface: wgsl!("shaders/effects/wreck_aging.wgsl"),
    ..effect(effects_props::WRECK_AGING, "")
};

/// The Pine Village meadow's functions, which its three kinds and the ground's bake
/// (`bakes::VILLAGE_GROUND_BAKE`) share, after the noise tile's lookups
/// (`ground_noise`), which only the kinds drawn per pixel read.
pub(crate) const MEADOW_WGSL: &str = wgsl!(
    "shaders/effects/ground_noise.wgsl",
    "shaders/effects/meadow_sway.wgsl",
);

/// Meadow tufts swaying in the wind (`village-vegetation.ts`), the meadow effect's
/// kind 0 ([`MODES`]).
pub const MEADOW_SWAY: EffectDefinition = EffectDefinition {
    entry:
        "fn effect_world(w: ptr<function, EffectWorld>, v: EffectVertex) { vg_tuft_world(w, v); }
fn effect_surface(s: ptr<function, Surface>, f: EffectFragment) { vg_tuft_surface(s, f); }
",
    skips_occlusion: true,
    // `vg_tuft_world` stretches a blade to at most 1.61 times its height over the
    // tuft's root (1.4 × 1.15) and leans it by at most 0.2 and 0.12 of that across:
    // at most 0.72 of the height.
    vertex_reach: Some(0.75),
    ..effect(effects_scenery::MEADOW_SWAY, MEADOW_WGSL)
};

/// The village ground (`ground_surfaces.rs`), the meadow effect's kind 1, drawn from
/// its bake (`bakes::VILLAGE_GROUND_BAKE`).
pub const VILLAGE_GROUND: EffectDefinition = EffectDefinition {
    entry:
        "fn effect_surface(s: ptr<function, Surface>, f: EffectFragment) { village_ground(s, f); }
",
    ..effect("meadow-sway:ground", MEADOW_WGSL)
};

/// The village's mountain ranges (`village_landscape.rs`), the meadow effect's kind 2.
pub const VILLAGE_RANGES: EffectDefinition = EffectDefinition {
    entry:
        "fn effect_surface(s: ptr<function, Surface>, f: EffectFragment) { village_ranges(s, f); }
",
    ..effect("meadow-sway:ranges", MEADOW_WGSL)
};

/// Effects whose one name serves materials of different kinds, told apart by
/// `params[0]`: each kind is a definition of its own, so a pipeline holds only the
/// code its kind runs (the meadow tufts and ranges compiled the whole village ground
/// beside their own code). Per name, the definition taken when `params[0]` exceeds
/// each bound, highest first; below them all the name's own definition.
const MODES: [(&str, &[(f32, &str)]); 1] = [(
    effects_scenery::MEADOW_SWAY,
    &[(1.5, VILLAGE_RANGES.name), (0.5, VILLAGE_GROUND.name)],
)];

/// Tree crowns swaying in the wind, shaded as rounded masses.
pub const FOLIAGE: EffectDefinition = EffectDefinition {
    still_shadow: true,
    shared_surface: wgsl!("shaders/effects/foliage_surface.wgsl"),
    ..effect(
        effects_scenery::FOLIAGE,
        wgsl!("shaders/effects/foliage.wgsl"),
    )
};

/// Screen-sized chimney wisps (`village-atmosphere.ts`).
pub const CHIMNEY_SMOKE: EffectDefinition = effect(effects_scenery::CHIMNEY_SMOKE, "")
    .with_shared_vertex(wgsl!("shaders/effects/chimney_smoke_vertex.wgsl"))
    .with_shared_unlit_surface(wgsl!("shaders/effects/chimney_smoke.wgsl"));

/// Baked quarry soil with world-space grit (`quarry-terrain.ts`).
pub const QUARRY_SOIL: EffectDefinition = effect(
    effects_scenery::QUARRY_SOIL,
    wgsl!(
        "shaders/effects/ground_noise.wgsl",
        "shaders/effects/quarry_common.wgsl",
        "shaders/effects/quarry_soil.wgsl",
    ),
);

/// Triplanar layered sandstone (`quarry-surfaces.ts`).
pub const SANDSTONE: EffectDefinition = effect(
    effects_scenery::SANDSTONE,
    wgsl!(
        "shaders/effects/ground_noise.wgsl",
        "shaders/effects/quarry_common.wgsl",
        "shaders/effects/quarry_rock_pages.wgsl",
        "shaders/effects/sandstone.wgsl",
    ),
);

/// Sand drifted around rock cover (`quarry-surfaces.ts`).
pub const SAND_DRIFT: EffectDefinition = effect(
    effects_scenery::SAND_DRIFT,
    wgsl!(
        "shaders/effects/ground_noise.wgsl",
        "shaders/effects/quarry_common.wgsl",
        "shaders/effects/sand_drift.wgsl",
    ),
);

/// The harbor apron's functions, which its three kinds share (and its wear bake,
/// `bakes::HARBOR_APRON_WEAR`).
pub(crate) const HARBOR_APRON_WGSL: &str = wgsl!(
    "shaders/effects/ground_noise.wgsl",
    "shaders/effects/harbor_apron.wgsl",
);

/// Harbor quay concrete and asphalt in world space (`harbor_surfaces`), over the
/// baked wear, the paint on it, and its quay walls, hulls, spawn pads, cover
/// containers and parapet: every apron material, so they share one shader (WebKit
/// compiles each distinct shader on a cold start, and a lit one's lighting costs
/// about as much as the apron's own code).
pub const HARBOR_APRON: EffectDefinition = EffectDefinition {
    entry: "fn effect_surface(s: ptr<function, Surface>, f: EffectFragment) {
    let mode = material.params[0].x;
    if mode < 2.5 {
        apron_ground(s, f);
    } else if mode < 4.5 {
        apron_paint(s, f);
    } else {
        apron_structure(s, f);
    }
}
",
    ..effect(effects_scenery::HARBOR_APRON, HARBOR_APRON_WGSL)
};

/// Harbor Havoc's far shore, lit and hazed in the effect (`harbor_backdrop`).
pub const HARBOR_SHORE: EffectDefinition = effect(
    effects_scenery::HARBOR_SHORE,
    wgsl!("shaders/effects/harbor_shore.wgsl"),
);

/// Worn, dirt-splashed vehicle paint with a team rim (`tank_surfaces.rs`).
pub const VEHICLE_PAINT: EffectDefinition = effect(
    sloppy_core::models::VEHICLE_PAINT_EFFECT,
    wgsl!("shaders/effects/vehicle_paint.wgsl"),
);

/// Effects available before any registration: the lab samples, the game's
/// runtime effect looks and the model effects. The planar-reflecting water
/// (`effects_scenery::WATER`) is the renderer's own water pass instead.
pub const BUILTIN_EFFECTS: [EffectDefinition; 22] = [
    WAVE,
    PULSE,
    PUFF,
    STREAK,
    BLAST_RING,
    TRACK_MARK,
    DUST,
    WRECK_AGING,
    MEADOW_SWAY,
    VILLAGE_GROUND,
    VILLAGE_RANGES,
    FOLIAGE,
    CHIMNEY_SMOKE,
    QUARRY_SOIL,
    SANDSTONE,
    SAND_DRIFT,
    HARBOR_APRON,
    VEHICLE_PAINT,
    DEBRIS_CHIP,
    HARBOR_SHORE,
    WRECK_FLAME,
    GROUND_LIGHT,
];

/// The renderer's effect table. Index 0 means no effect; effect `i` has id `i + 1`.
#[derive(Clone, Debug)]
pub struct EffectRegistry {
    effects: Vec<EffectDefinition>,
    /// [`Self::fingerprint`], worked out at its first use after a registration: the
    /// page checks it at every variant it reads from the shader tables.
    fingerprint: OnceLock<u64>,
}

impl Default for EffectRegistry {
    fn default() -> Self {
        Self {
            effects: BUILTIN_EFFECTS.map(EffectDefinition::with_hooks).to_vec(),
            fingerprint: OnceLock::new(),
        }
    }
}

impl EffectRegistry {
    /// Register or replace an effect by name; returns its id.
    pub fn register(&mut self, effect: EffectDefinition) -> u16 {
        let effect = effect.with_hooks();
        self.fingerprint = OnceLock::new();
        if let Some(index) = self.effects.iter().position(|e| e.name == effect.name) {
            self.effects[index] = effect;
            return index as u16 + 1;
        }
        self.effects.push(effect);
        self.effects.len() as u16
    }

    /// The id for an effect name, `None` when unknown.
    pub fn id(&self, name: &str) -> Option<u16> {
        self.effects
            .iter()
            .position(|e| e.name == name)
            .map(|index| index as u16 + 1)
    }

    /// The id for a material's `Effect::Custom { name, params }`: the definition of
    /// the kind `params[0]` selects for an effect with [`MODES`], else the name's.
    pub fn id_for(&self, name: &str, params: &[f32]) -> Option<u16> {
        let selector = params.first().copied().unwrap_or(0.0);
        let mode = MODES
            .iter()
            .find(|(effect, _)| *effect == name)
            .and_then(|(_, modes)| modes.iter().find(|(above, _)| selector > *above))
            .map(|&(_, mode)| mode);
        self.id(mode.unwrap_or(name))
    }

    /// Every id an effect name stands for: its own and its kinds' ([`MODES`]).
    pub fn ids_named(&self, name: &str) -> Vec<u16> {
        let modes = MODES
            .iter()
            .filter(|(effect, _)| *effect == name)
            .flat_map(|(_, modes)| modes.iter().map(|&(_, mode)| mode));
        std::iter::once(name)
            .chain(modes)
            .filter_map(|name| self.id(name))
            .collect()
    }

    /// The effects with shared hooks, by id.
    pub fn sharing_hooks(&self) -> impl Iterator<Item = (u16, &EffectDefinition)> {
        (1..=self.effects.len() as u16)
            .zip(&self.effects)
            .filter(|(_, effect)| effect.shares_hooks())
    }

    pub fn get(&self, id: u16) -> Option<&EffectDefinition> {
        id.checked_sub(1)
            .and_then(|index| self.effects.get(index as usize))
    }

    /// A hash of what its effects give the variants' code: each one's id, name, hooks
    /// and how it shares them. The generated shader tables carry the fingerprint of the
    /// registry they were generated for (`shader/tables.rs`); a page whose registry
    /// differs would draw other effects' code.
    pub fn fingerprint(&self) -> u64 {
        *self.fingerprint.get_or_init(|| self.hash_effects())
    }

    fn hash_effects(&self) -> u64 {
        use crate::shader::tables::{FNV_OFFSET, fnv};
        self.effects.iter().fold(FNV_OFFSET, |hash, effect| {
            let [own, shared] = effect.hooks();
            let flags = [own, shared]
                .into_iter()
                .flat_map(|hooks| [hooks.vertex, hooks.world, hooks.clip, hooks.surface])
                .chain([
                    effect.has_shared_vertex(),
                    effect.has_shared_surface(),
                    effect.shared_unlit,
                ])
                .map(u8::from)
                .collect::<Vec<_>>();
            let hash = fnv(hash, effect.name.as_bytes());
            fnv(fnv(hash, &[0]), &flags)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::presentation::PRESENTATION_EFFECTS;
    use crate::shader::webgl_check::validate_effect;

    /// The kept fingerprint follows registrations: a new effect, or one replaced by
    /// name, gives what a fresh registry of the same effects does.
    #[test]
    fn the_fingerprint_follows_registrations() {
        let mut effects = EffectRegistry::default();
        let builtin = effects.fingerprint();
        assert_eq!(builtin, EffectRegistry::default().hash_effects());
        effects.register(PRESENTATION_EFFECTS[0]);
        let registered = effects.fingerprint();
        assert_ne!(registered, builtin);
        assert_eq!(registered, effects.hash_effects());
        let mut replaced = effects.clone();
        replaced.register(EffectDefinition {
            shared_unlit: !PRESENTATION_EFFECTS[0].shared_unlit,
            ..PRESENTATION_EFFECTS[0]
        });
        assert_eq!(replaced.fingerprint(), replaced.hash_effects());
        assert_ne!(replaced.fingerprint(), registered);
    }

    /// A registered definition knows its hooks, and a shared snippet replaces the
    /// effect's own hooks of its stage and defines no other stage's.
    #[test]
    fn registered_hooks_match_the_snippet() {
        let mut registry = EffectRegistry::default();
        for effect in PRESENTATION_EFFECTS {
            registry.register(effect);
        }
        for id in 1..=(BUILTIN_EFFECTS.len() + PRESENTATION_EFFECTS.len()) as u16 {
            let effect = registry.get(id).expect("registered");
            assert!(effect.hooks.is_some());
            let vertex_hooks = ["fn effect_vertex(", "fn effect_world(", "fn effect_clip("];
            if effect.has_shared_vertex() {
                assert!(!effect.has_own_vertex_hooks(), "{}", effect.name);
                assert!(
                    vertex_hooks
                        .iter()
                        .any(|hook| effect.shared_vertex.contains(hook))
                );
                assert!(!effect.shared_vertex.contains("fn effect_surface("));
            }
            if effect.has_shared_surface() {
                assert!(!effect.has_own_surface(), "{}", effect.name);
                assert!(effect.shared_surface.contains("fn effect_surface("));
                for hook in vertex_hooks {
                    assert!(!effect.shared_surface.contains(hook), "{}", effect.name);
                }
            }
        }
    }

    /// Each kind of meadow material takes its own definition, and only the tufts sway.
    #[test]
    fn meadow_kinds_take_their_own_definitions() {
        let registry = EffectRegistry::default();
        let name = effects_scenery::MEADOW_SWAY;
        let kind = |selector: f32| {
            let id = registry
                .id_for(name, &[selector, 60.0])
                .expect("registered");
            registry.get(id).expect("registered")
        };
        assert_eq!(kind(0.0).name, MEADOW_SWAY.name);
        assert_eq!(kind(1.0).name, VILLAGE_GROUND.name);
        assert_eq!(kind(2.0).name, VILLAGE_RANGES.name);
        assert!(kind(0.0).has_world());
        assert!(!kind(1.0).has_world() && kind(1.0).has_surface());
        assert!(!kind(2.0).has_world() && kind(2.0).has_surface());
        assert_eq!(registry.ids_named(name).len(), 3);
        assert_eq!(registry.id_for("puff", &[2.0]), registry.id("puff"));
    }

    /// Every builtin and presentation effect compiles in the variants its materials use.
    #[test]
    fn every_builtin_effect_is_valid_wgsl() {
        let mut registry = EffectRegistry::default();
        for effect in PRESENTATION_EFFECTS {
            registry.register(effect);
        }
        let registry = &registry;
        // Each effect's variants on a thread of their own: they are independent and
        // this is the crate's longest test.
        std::thread::scope(|scope| {
            for id in 1..=(BUILTIN_EFFECTS.len() + PRESENTATION_EFFECTS.len()) as u16 {
                scope.spawn(move || validate_effect(registry, id));
            }
        });
    }

    /// A build without the specializer embeds only the lines of each WGSL file that
    /// declare a hook (`build.rs`), so it finds the same hooks only if every shared
    /// snippet, which counts by being non-empty, declares one: its fingerprint then
    /// matches the shader tables generated with the whole text.
    #[test]
    fn every_shared_snippet_declares_a_hook() {
        let hooks = [
            "fn effect_vertex(",
            "fn effect_world(",
            "fn effect_clip(",
            "fn effect_surface(",
        ];
        let declares = |code: &str| hooks.iter().any(|hook| code.contains(hook));
        for effect in BUILTIN_EFFECTS.iter().chain(&PRESENTATION_EFFECTS) {
            for shared in [effect.shared_vertex, effect.shared_surface] {
                assert_eq!(!shared.is_empty(), declares(shared), "{}", effect.name);
            }
        }
    }

    /// The fingerprint changes with the effects a registry holds and their order.
    #[test]
    fn the_fingerprint_follows_the_registry() {
        let builtin = EffectRegistry::default();
        let mut page = EffectRegistry::default();
        for effect in PRESENTATION_EFFECTS {
            page.register(effect);
        }
        assert_ne!(builtin.fingerprint(), page.fingerprint());
        let mut again = EffectRegistry::default();
        for effect in PRESENTATION_EFFECTS {
            again.register(effect);
        }
        assert_eq!(again.fingerprint(), page.fingerprint());
        let mut reversed = EffectRegistry::default();
        for effect in PRESENTATION_EFFECTS.into_iter().rev() {
            reversed.register(effect);
        }
        assert_ne!(reversed.fingerprint(), page.fingerprint());
    }
}
