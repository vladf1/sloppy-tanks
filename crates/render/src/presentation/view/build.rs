//! A round's views, and the looks its preparation compiles, built a piece at a time
//! ([`Presentation::begin_build`], then [`Presentation::build_step`] until it says
//! done), so a page builds the arena behind Battle Setup between frames instead of
//! in one task of a few hundred milliseconds. [`Presentation::reset`] and
//! [`Presentation::begin_prepare`] take the same steps at once, in the same order, so
//! an arena comes out the same either way.

use sloppy_core::models::round_texture_files;
use sloppy_core::models::{CoverShape, structure_debris};
use sloppy_core::sim::render_state::RenderCover;
use sloppy_core::sim::structure::PartSet;
use sloppy_core::sim::structure::structural;
use sloppy_core::sim::tower_structure::tower_structure;
use sloppy_core::sim::{CoverKind, PickupKind, RenderState, Team, VehicleKind};

use super::{
    CoverPlan, CoverSite, DEBRIS_SHAPES, Lifetime, PendingScenery, Preparation, Presentation,
    SAMPLE_WRECK, SceneryModel, model_catalog,
};
use crate::presentation::geometry_cache;
use crate::presentation::theme::Theme;
use crate::relief::Relief;

/// What building the round's views has still to do, in order.
#[derive(Default)]
pub(super) enum BuildStage {
    /// Built, and the arena's pipelines asked for.
    #[default]
    Done,
    /// The theme's scenery model, unless a round of the theme built it before: the
    /// costliest piece, which only the core models can split further.
    SceneryModel,
    /// That model's static parts batched for upload.
    SceneryBatches(Box<(&'static str, SceneryModel)>),
    /// The scenery uploaded and kept for the theme.
    SceneryUpload(Box<PendingScenery>),
    /// The scenery's pipelines queued to compile while the rest builds.
    SceneryPipelines,
    /// The theme's scenery, water and light shown, and the effects cleared.
    Theme,
    /// The static covers, one model a step, and each of their combined models in a step
    /// once its covers are built.
    CombinedCovers(Box<CoverPlan>),
    /// The other covers, one a step from this index of the plan's.
    OwnCovers(Vec<usize>, usize),
    /// The debris looks the covers can break into queued, and the covers' pipelines.
    CoverDebris,
    /// The round's tanks, one a step from this index.
    Tanks(usize),
    /// The supplies, and the camera placed on the viewer.
    Pickups,
    /// The views are built (where [`Presentation::reset`] stops). Then come the looks
    /// a round can show that it does not yet: the library's vehicles, bars, mines,
    /// the sample wreck, supplies and debris pieces.
    Library,
    /// One model of each damaged cover look and timber beam this round's covers can
    /// break into.
    CoverSamples,
    /// The arena's whole look is registered: the rest of its pipelines are queued to
    /// compile.
    Pipelines,
}

impl Presentation {
    /// Drop the old round's views and begin building `state`'s round
    /// ([`Self::build_step`]).
    pub fn begin_build(&mut self, state: &RenderState) {
        self.turn_to_viewer(state);
        // The old round's views go before its renderer resources: tree cover models
        // hold their crowns' meshes, which `reset_round` can then free at once, before this
        // round and a new theme upload into the mesh pages they leave.
        self.tanks.clear();
        self.covers.clear();
        self.cover_models.clear();
        self.cover_looks.clear();
        self.fragments.clear();
        // Their chunks' models are the round's; `reset_round` frees them.
        self.piles.clear();
        self.layouts.clear();
        self.shared_debris.clear();
        self.idle_debris.clear();
        self.landing_looks = Default::default();
        self.pickups.clear();
        self.supply_pieces.clear();
        self.mines.clear();
        self.branches.clear();
        self.sample_models.clear();
        self.renderer.reset_round();
        self.show_floors(state);
        // The round's texture files download from now, not as each model that draws
        // them is registered: the scenery's come only after its model, a build's
        // costliest piece.
        // A plain yard has no list but can still replace a half-built themed map.
        let files = Theme::from_name(&state.map_theme)
            .map_theme()
            .map(round_texture_files)
            .unwrap_or_default();
        self.renderer.prefetch_textures(&files);
        let relief = Relief::of(Theme::from_name(&state.map_theme));
        self.rig.relief = relief;
        self.effects.relief = relief;
        self.effects.systems.flights.relief = relief;
        self.aim_line.relief = relief;
        self.build = BuildStage::SceneryModel;
        self.cache_wait_since = Some(geometry_cache::now());
    }

    /// Whether to leave the scenery model for a later step: the page is reading the
    /// theme's cached scenery, and has not kept this build waiting long. A scenery this
    /// presentation built or read before is not read again.
    fn awaiting_cached_scenery(&self, state: &RenderState) -> bool {
        let shown = Theme::from_name(&state.map_theme);
        let (Some(since), Some(theme)) = (self.cache_wait_since, shown.map_theme()) else {
            return false;
        };
        if self.scenery.contains_key(shown.name()) {
            geometry_cache::prefer(theme);
            return false;
        }
        geometry_cache::reading(theme, geometry_cache::now() - since)
    }

    /// Build the next piece of the round [`Self::begin_build`] began, each a few
    /// milliseconds but the scenery's; true once it is built and its preparation has
    /// begun ([`Self::prepare_step`] may run). `state` is the one the build began with.
    pub fn build_step(&mut self, state: &RenderState) -> bool {
        self.build = match std::mem::take(&mut self.build) {
            BuildStage::Done => BuildStage::Done,
            BuildStage::SceneryModel if self.awaiting_cached_scenery(state) => {
                BuildStage::SceneryModel
            }
            BuildStage::SceneryModel => match self.scenery_model(&state.map_theme) {
                // Read back in a few milliseconds, a scenery is batched and uploaded in
                // the same task, still shorter than building one: its source meshes and
                // their batches never stay in the heap across a frame, where whatever
                // else lands then (a decoded preview, the simulation's world) would grow
                // the heap's peak on top of them.
                Some((key, model)) if model.read_back => {
                    let pending = self.prepare_scenery(key, model);
                    self.upload_scenery(pending);
                    BuildStage::SceneryPipelines
                }
                Some(model) => BuildStage::SceneryBatches(Box::new(model)),
                None => BuildStage::Theme,
            },
            // A built scenery goes to the page's cache in a step of its own.
            BuildStage::SceneryBatches(model) if geometry_cache::encode_step() => {
                BuildStage::SceneryBatches(model)
            }
            BuildStage::SceneryBatches(model) => {
                let (key, model) = *model;
                BuildStage::SceneryUpload(Box::new(self.prepare_scenery(key, model)))
            }
            BuildStage::SceneryUpload(pending) => {
                self.upload_scenery(*pending);
                BuildStage::SceneryPipelines
            }
            BuildStage::SceneryPipelines => {
                self.renderer.request_pipelines();
                BuildStage::Theme
            }
            BuildStage::Theme => {
                self.show_theme(state);
                self.clear_feedback();
                BuildStage::CombinedCovers(Box::new(CoverPlan::of(&state.covers)))
            }
            BuildStage::CombinedCovers(mut plan) => {
                if self.build_combined_cover(&mut plan, &state.covers) {
                    BuildStage::CombinedCovers(plan)
                } else {
                    BuildStage::OwnCovers(plan.own, 0)
                }
            }
            BuildStage::OwnCovers(own, next) => match own.get(next) {
                Some(&index) => {
                    self.add_cover(&state.covers[index]);
                    BuildStage::OwnCovers(own, next + 1)
                }
                None => BuildStage::CoverDebris,
            },
            BuildStage::CoverDebris => {
                self.queue_debris(&state.covers);
                self.renderer.request_pipelines();
                BuildStage::Tanks(0)
            }
            BuildStage::Tanks(index) => match state.tanks.get(index) {
                Some(tank) => {
                    self.add_tank(tank);
                    BuildStage::Tanks(index + 1)
                }
                None => BuildStage::Pickups,
            },
            BuildStage::Pickups => {
                for pickup in &state.pickups {
                    self.add_pickup(pickup.id, pickup.kind, pickup.x, pickup.z);
                }
                self.update_camera(state, 1.0, 0.0, false);
                self.renderer.request_pipelines();
                BuildStage::Library
            }
            BuildStage::Library => {
                self.preparation = Preparation::default();
                self.add_library();
                BuildStage::CoverSamples
            }
            BuildStage::CoverSamples => {
                self.add_cover_samples(&state.covers);
                BuildStage::Pipelines
            }
            BuildStage::Pipelines => {
                self.renderer.request_pipelines();
                self.renderer.end_texture_prefetch();
                BuildStage::Done
            }
        };
        // Once the scenery is uploaded, its textures (and later the rest's) upload as
        // they arrive, and its bakes compile, while the round builds.
        if !matches!(
            self.build,
            BuildStage::SceneryModel | BuildStage::SceneryBatches(_) | BuildStage::SceneryUpload(_)
        ) {
            self.renderer.load_textures();
        }
        !self.building()
    }

    /// Immediately after a build step, only a pending cache read can leave
    /// the build at its first stage. Its Promise needs a turn of the event loop.
    pub fn waiting_for_scenery(&self) -> bool {
        matches!(self.build, BuildStage::SceneryModel)
    }

    /// Let a joining room keep its menu responsive while it builds the arena.
    /// A cache read in progress needs another turn of the page's event loop.
    pub fn build_slice(&mut self, state: &RenderState, yield_now: impl Fn() -> bool) -> bool {
        while !self.build_step(state) {
            if self.waiting_for_scenery() || yield_now() {
                return false;
            }
        }
        // Yield once for a newly discovered soil bake. The shell can only
        // hand it to a worker before prepare_step generates the first row.
        !self.textures.busy()
    }

    /// A build [`Self::begin_build`] began is still under way.
    pub fn building(&self) -> bool {
        !matches!(self.build, BuildStage::Done)
    }

    /// Rebuild every entity view for a new round (`reset()`) at once.
    pub fn reset(&mut self, state: &RenderState) {
        self.begin_build(state);
        // At once: the page's read cannot finish while this loop runs.
        self.cache_wait_since = None;
        while !matches!(self.build, BuildStage::Library) {
            self.build_step(state);
        }
        self.build = BuildStage::Done;
    }

    /// Show `state`, a full state of the round these views already show (the player came
    /// back to the window, closed the menu or reconnected), without building the round
    /// again: false, leaving the views alone, if they are not of its arena, which then
    /// takes [`Self::reset`].
    ///
    /// What costs a build stays, and is matched to `state` as every frame matches it:
    /// the scenery, the covers and the structures' fallen pieces. Only covers that broke
    /// or were rebuilt since are built, all now, so no frame shows one as it was.
    /// Everything else is instances of models that outlive rounds, and starts afresh as
    /// in a reset, so nothing that happened unseen plays out late: no tank lurches, no
    /// supply drops in, no bough falls, and no smoke or mark is left where a tank was.
    pub fn keep_round(&mut self, state: &RenderState) -> bool {
        if self.building() || !self.shows_arena(state) {
            return false;
        }
        self.turn_to_viewer(state);
        self.clear_feedback();
        self.drop_actors();
        self.library.viewer_team = state.viewer().map(|viewer| viewer.team);
        for tree in self
            .covers
            .values_mut()
            .filter_map(|view| view.tree.as_mut())
        {
            // Long settled: the next update stands the crown upright.
            if let Some((_, start)) = &mut tree.shudder {
                *start = f64::NEG_INFINITY;
            }
        }
        let budget = std::mem::replace(&mut self.cover_rebuild_ms, f64::INFINITY);
        // The boughs its trees lost meanwhile have long fallen.
        self.update_covers(state);
        self.cover_rebuild_ms = budget;
        self.update_fragments(state);
        // Loose pieces of a cottage that fell meanwhile lie there whole.
        for view in self.fragments.values_mut() {
            view.emerges_from = None;
        }
        for tank in &state.tanks {
            self.add_tank(tank);
        }
        for pickup in &state.pickups {
            self.add_pickup(pickup.id, pickup.kind, pickup.x, pickup.z);
        }
        self.update_camera(state, 1.0, 0.0, false);
        true
    }

    /// Whether the views are of `state`'s arena: its theme, and its covers standing
    /// where they were built.
    fn shows_arena(&self, state: &RenderState) -> bool {
        self.theme == Some(Theme::from_name(&state.map_theme))
            && self.covers.len() == state.covers.len()
            && state.covers.iter().all(|cover| {
                self.covers
                    .get(&cover.id)
                    .is_some_and(|view| view.site == CoverSite::of(cover))
            })
    }

    /// The camera starts on `state`'s viewer rather than flying there.
    fn turn_to_viewer(&mut self, state: &RenderState) {
        self.rig.snap_seat = true;
        self.aim_assist.clear();
        if let Some(viewer) = state.viewer() {
            self.rig.first_person.yaw = viewer.aim;
        }
    }

    /// Forget what the last frames' events left: shake, hit cue, spawn cue and effects.
    fn clear_feedback(&mut self) {
        self.rig.settle();
        self.hit_confirm_until = 0.0;
        self.player_was_alive = false;
        self.effects.reset(&mut self.renderer);
    }

    /// Remove the views of everything but the covers and the fallen pieces.
    fn drop_actors(&mut self) {
        let renderer = &mut self.renderer;
        for (_, tank) in self.tanks.drain() {
            renderer.remove_instance(tank.instance);
            renderer.remove_instance(tank.bar);
        }
        for (_, pickup) in self.pickups.drain() {
            renderer.remove_instance(pickup.base);
            renderer.remove_instance(pickup.gem);
            renderer.remove_instance(pickup.marker);
        }
        for piece in self.supply_pieces.drain(..) {
            renderer.remove_instance(piece.instance);
        }
        for (_, mine) in self.mines.drain() {
            renderer.remove_instance(mine.instance);
        }
        for branch in self.branches.drain(..) {
            renderer.remove_model(branch.model);
        }
    }

    /// Register one model per first-use look this round can show (the wrecks' looks,
    /// broken structures and their fallen parts, mines, pickup glows, debris pieces), so `prepare_step` compiles their pipelines before combat instead of
    /// mid-fight, at once after [`Self::reset`]. Of the wrecks only the sample is built
    /// now (`wreck_library`); the page builds the rest once the arena is ready
    /// ([`Self::prebuild_step`]).
    pub fn begin_prepare(&mut self, state: &RenderState) {
        self.build = BuildStage::Library;
        while !self.build_step(state) {}
    }

    fn add_library(&mut self) {
        for kind in VehicleKind::ALL {
            for team in [Team::Blue, Team::Red] {
                self.library.tank(&mut self.renderer, kind, team);
                self.library.bar(&mut self.renderer, team);
                self.library.mine(&mut self.renderer, team);
            }
        }
        let (kind, part) = SAMPLE_WRECK;
        self.library.wreck(&mut self.renderer, kind, part);
        for kind in PickupKind::ALL {
            self.library.pickup(&mut self.renderer, kind);
        }
        for shape in DEBRIS_SHAPES {
            self.library.debris(&mut self.renderer, shape);
        }
        self.library.pickup_pad(&mut self.renderer);
    }

    fn add_cover_samples(&mut self, covers: &[RenderCover]) {
        let mut seen = crate::fixed_hash::HashSet::default();
        for cover in covers {
            if !structural(cover.kind, cover.color) || !seen.insert(cover.kind) {
                continue;
            }
            // A structure with parts broken out registers its torn edges and lining, and
            // its fallen parts their fading look. From the smallest of its kind: the
            // sample only registers the looks, and a bigger cottage's build raised the
            // page's peak heap for good.
            let cover = covers
                .iter()
                .filter(|other| other.kind == cover.kind)
                .min_by(|a, b| (a.w * a.d * a.h).total_cmp(&(b.w * b.d * b.h)))
                .unwrap_or(cover);
            let broken = match cover.kind {
                CoverKind::House => PartSet::from_indices(5..12),
                CoverKind::Tower => tower_structure().all(),
                _ => PartSet::from_indices([0, 1]),
            };
            let damaged = RenderCover { broken, ..*cover };
            if cover.kind != CoverKind::Tower {
                let model = model_catalog::cover_model(&damaged);
                self.sample_models
                    .push(self.renderer.add_model(&model.root, Lifetime::Round));
            }
            let debris = structure_debris(&CoverShape::from(cover), &broken);
            self.sample_models
                .push(self.renderer.add_fading_model(&debris, Lifetime::Round));
            // Falling crowns and boughs reuse the live tree's materials, whose faded
            // variants every movable model registers up front.
        }
    }
}
