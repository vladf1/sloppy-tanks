//! Runtime visual effects: particles, blasts and scorches, sparks, muzzle
//! flashes, shell tracers, burning wrecks, tread marks and dust, gravel,
//! quarry wind dust, crate splinters and packing straw, falling leaves,
//! projectiles in flight, laser defense and supply drop smoke, plus
//! the explosion and muzzle light flashes, and the WGSL effect registry their
//! materials use.
//!
//! Every effect is a bounded CPU system that writes instance records into a
//! [`PoolBuffer`]; the renderer draws each pool as one instanced call from a
//! fixed-size GPU buffer, uploading only changed ranges (`gpu::Renderer::sync_pool`).
//! Effects are cosmetic: they read `RenderState` and `SimEvent`s, never move
//! simulation state, and draw from their own [`CosmeticRandom`], never from the
//! seeded simulation stream. `EffectSystems` is the whole CPU side (native, unit
//! tested); `Effects` binds it to the renderer's pools.

pub mod bakes;
pub mod ease;
pub mod explosions;
pub mod ground;
pub mod ground_noise;
pub mod laser;
pub mod leaves;
pub mod looks;
pub mod muzzle;
pub mod particles;
pub mod pickups;
pub mod pool;
pub mod projectiles;
pub mod quarry_dust;
pub mod random;
pub mod registry;
pub mod rocket_smoke;
pub mod sparks;
pub mod spawn_pad_decks;
pub mod tracers;
pub mod track_dust;
pub mod track_gravel;
pub mod tracks;
pub mod walls;
pub mod wood_chips;
pub mod wreck_fire;

use glam::{Mat4, Vec3};
use sloppy_core::sim::{RenderState, SimEvent, SimEventType};

use crate::camera::{Frustum, Sphere};
use crate::presentation::shell_flight::ShellFlights;
use crate::relief::Relief;

pub use pool::{PoolBuffer, PoolDesc};
pub use random::CosmeticRandom;
pub use registry::*;

use ground::Ground;
use laser::LaserVisuals;
use leaves::LeafFall;
use muzzle::MuzzleFlashes;
use particles::ParticleEffects;
use pickups::PickupEffects;
use projectiles::ProjectileVisuals;
use quarry_dust::QuarryDust;
use rocket_smoke::RocketSmoke;
use tracers::Tracers;
use track_dust::TrackDust;
use tracks::TrackTrails;
use wood_chips::WoodChips;
use wreck_fire::WreckFires;

/// Blasts, hits and burning wrecks light their surroundings through this many
/// point lights, the brightest of them each frame (`EffectSystems::lights`).
pub const FIRE_LIGHTS: usize = 3;
pub const FLASH_DECAY: f32 = 2.0;
/// Below this a light is switched off rather than shading every pixel.
pub const LIGHT_CUTOFF: f32 = 0.05;
/// Default pickup color when an event carries none.
const WHITE: u32 = 0xffffff;
/// How far (m) round rebuilt cover its old splinters, boards and chips are cleared: a
/// cottage's yard, where the critics saw last round's boards round a new cottage, and
/// the ground round a Scrap Yard timber bay or crate standing again.
const REBUILT_CLEARANCE: f64 = 3.0;
/// The muzzle flash light's color.
pub const MUZZLE_FLASH_COLOR: u32 = 0xffc070;
/// Every puff the shared puff pool may hold: blasts, muzzle smoke, burning wrecks.
pub const PUFF_CAPACITY: usize = explosions::MAX_EXPLOSIONS * explosions::PUFFS_PER_BLAST
    + muzzle::MAX_MUZZLE_FLASHES * muzzle::PUFFS_PER_MUZZLE
    + wreck_fire::MAX_BURNING_WRECKS * wreck_fire::PUFFS_PER_WRECK;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Flash {
    pub position: Vec3,
    pub intensity: f32,
    pub color: u32,
    /// A shell's hit: a point flash at the face it struck, whose light does not
    /// wrap round onto the faces turned from it as a fire's rolling glow does
    /// (wrapped, a hit on a cottage's wall lit the gable round the corner).
    pub point: bool,
    /// The wall hiding what lies behind it from this light.
    pub blocker: Option<walls::LightBlocker>,
}

/// What this frame's views can show, so an effect can leave out smoke no view draws:
/// the camera's frustum and, while the water's reflection draws, the water plane. The
/// reflection's mirrored camera sees exactly what the camera sees of the scene
/// mirrored in that plane. Effect pools draw in the main view and the reflection only.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct EffectView {
    /// `None` shows everything (before the first camera, and in native tests).
    frustum: Option<Frustum>,
    /// The reflecting water's height.
    mirror: Option<f32>,
    relief: Relief,
}

impl EffectView {
    pub fn new(view_projection: &Mat4, mirror: Option<f32>, relief: Relief) -> Self {
        Self {
            frustum: Some(Frustum::from_view_projection(view_projection)),
            mirror,
            relief,
        }
    }

    /// Whether a sphere over the level floor shows, raised over the ground.
    pub fn sees(&self, sphere: &Sphere) -> bool {
        let Some(frustum) = &self.frustum else {
            return true;
        };
        let sphere = &Sphere {
            center: self.relief.raise(sphere.center),
            radius: sphere.radius,
        };
        frustum.intersects_sphere(sphere)
            || self.mirror.is_some_and(|height| {
                let mut mirrored = *sphere;
                mirrored.center.y = 2.0 * height - sphere.center.y;
                frustum.intersects_sphere(&mirrored)
            })
    }
}

/// Keep `light` in `lights` if it outshines the dimmest one there.
pub fn offer_light(lights: &mut [Flash], light: Flash) {
    if light.intensity <= LIGHT_CUTOFF {
        return;
    }
    let dimmest = lights
        .iter_mut()
        .min_by(|a, b| a.intensity.total_cmp(&b.intensity));
    if let Some(slot) = dimmest.filter(|slot| slot.intensity < light.intensity) {
        *slot = light;
    }
}

/// Whether [`offer_light`] would take a light of `intensity`: a light's costlier
/// parts (its wall blocker) need only be found for one it keeps.
pub fn light_admitted(lights: &[Flash], intensity: f32) -> bool {
    intensity > LIGHT_CUTOFF && lights.iter().any(|slot| slot.intensity < intensity)
}

/// Live effect counts, for tests and "Stats for nerds".
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct EffectStats {
    /// Chips, clods and falling leaves: every exported "particles" count
    /// (glowing sparks are streak instances).
    pub particles: u32,
    /// Crate splinters and packing straw (their pools' instances).
    pub wood_chips: u32,
    pub blasts: u32,
    pub puffs: u32,
    pub blast_rings: u32,
    pub track_marks: u32,
    pub track_dust: u32,
    pub gravel: u32,
    pub quarry_dust: u32,
    pub projectiles: u32,
    pub laser_beams: u32,
    pub pickup_effects: u32,
    /// Instances across every pool.
    pub instances: u32,
}

/// Every effect's CPU state.
#[derive(Clone, Debug, Default)]
pub struct EffectSystems {
    pub random: CosmeticRandom,
    pub particles: ParticleEffects,
    pub leaves: LeafFall,
    pub wood: WoodChips,
    pub tracks: TrackTrails,
    pub track_dust: TrackDust,
    pub quarry_dust: QuarryDust,
    /// Every shell's line over the ground; the view lays the guns on it.
    pub flights: ShellFlights,
    pub projectiles: ProjectileVisuals,
    pub tracers: Tracers,
    pub rocket_smoke: RocketSmoke,
    pub muzzle: MuzzleFlashes,
    pub wrecks: WreckFires,
    pub laser: LaserVisuals,
    pub pickups: PickupEffects,
    /// This frame's brightest fire lights.
    pub lights: [Flash; FIRE_LIGHTS],
    /// The camera's place (set before each update); `None` stands for far off.
    pub eye: Option<Vec3>,
    /// What the frame's views show (set before each update).
    pub view: EffectView,
}

impl EffectSystems {
    pub fn reset(&mut self) {
        self.particles.reset();
        self.leaves.reset();
        self.wood.reset();
        self.tracks.reset();
        self.track_dust.reset();
        self.quarry_dust.reset();
        self.flights.reset();
        self.projectiles.reset();
        self.tracers.reset();
        self.rocket_smoke.reset();
        self.muzzle.reset();
        self.wrecks.reset();
        self.laser.reset();
        self.pickups.reset();
        self.lights = [Flash::default(); FIRE_LIGHTS];
    }

    /// The visual response to one simulation event (`presentation.ts` `event`).
    pub fn event(&mut self, event: &SimEvent) {
        use SimEventType as T;
        // A hard landing raises dust; notices have no visual response.
        if event.kind == T::DebrisImpact {
            self.particles.explosions.landing(event);
            return;
        }
        if event.kind == T::Notice {
            return;
        }
        // Scrap Yard cover standing again sends an impact naming it, with no shell's
        // size (`superstress_level::rebuild_cover`): nothing struck it, so it throws no chips
        // or dust, and the old ones round it are cleared (`Walls::rebuilt`).
        if event.kind == T::Impact && event.id.is_some() && event.size.is_none() {
            return;
        }
        self.laser.event(event, &self.flights);
        if event.kind == T::Hurt && (event.id.is_none() || event.size.unwrap_or(0.0) <= 0.0) {
            return;
        }
        if event.kind == T::Respawn {
            return;
        }
        if event.kind == T::Promotion {
            self.pickups
                .add(event.x, event.z, event.color.unwrap_or(WHITE));
        }
        // A cottage levelled throws nothing of its own: its parts broke and fell where
        // they were struck, each throwing its pieces then.
        let breached = self.particles.explosions.walls.breached(event);
        self.wood.event(event, breached, &mut self.random);
        if let Some(strike) = self.siding_strike(event) {
            self.wood.siding_hit(
                strike.point,
                strike.normal,
                [strike.color, strike.trim],
                &mut self.random,
            );
        }
        self.muzzle.event(event);
        self.wrecks.event(event, &mut self.random);
        self.particles.event(event, &mut self.random);
    }

    /// The cottage wall a shell's impact (naming no cover or height) struck.
    fn siding_strike(&self, event: &SimEvent) -> Option<walls::Strike> {
        (event.kind == SimEventType::Impact && event.cover_kind.is_none() && event.height.is_none())
            .then(|| {
                self.particles
                    .explosions
                    .walls
                    .strike(event.x, 1.0, event.z)
            })
            .flatten()
            .filter(|strike| strike.material == walls::WallMaterial::Siding)
    }

    /// Leaves shaken from `crown` by a tree hit or felling, once presentation knows
    /// which tree the event belongs to.
    pub fn shed_leaves(&mut self, event: &SimEvent, crown: &leaves::Crown) {
        self.leaves.event(event, crown, &mut self.random);
    }

    /// Advance one rendered frame, in the order `presentation.ts` `render` used.
    pub fn update(&mut self, state: &RenderState, alpha: f64, dt: f64, time: f64) {
        self.pickups.update(dt);
        self.tracks.update(state, alpha);
        self.particles.explosions.pads.sync(state);
        self.particles.explosions.walls.sync(state);
        // Rebuilt cover stands clear of its old splinters, boards and chips.
        let rebuilt = std::mem::take(&mut self.particles.explosions.walls.rebuilt);
        for &[x, z, half_w, half_d] in &rebuilt {
            let (half_w, half_d) = (half_w + REBUILT_CLEARANCE, half_d + REBUILT_CLEARANCE);
            self.wood.clear_round(x, z, half_w, half_d);
            self.particles.clear_round(x, z, half_w, half_d);
        }
        self.particles.explosions.walls.rebuilt = rebuilt;
        let ground = Ground::from_theme(&state.map_theme);
        self.particles.explosions.ground = ground;
        self.track_dust.update(state, &mut self.random);
        self.quarry_dust.update(state, dt, &mut self.random);
        self.flights.track(state, alpha);
        self.projectiles
            .update(&state.shots, &self.flights, time, alpha);
        self.rocket_smoke
            .update(&state.shots, &self.flights, alpha, dt, &mut self.random);
        self.laser.update(state, alpha, dt);
        // The sparks and blasts rebuild the streak and puff pools; tracers,
        // muzzle flashes and burning wrecks add theirs after them.
        self.particles.update(dt, time);
        let particles = &mut self.particles;
        self.tracers.update(
            &state.shots,
            &self.flights,
            alpha,
            self.eye,
            &mut particles.sparks.records,
        );
        self.muzzle.update(
            state,
            &self.flights,
            alpha,
            dt,
            ground,
            &mut particles.sparks,
            &mut particles.explosions.puffs,
            &mut self.random,
        );
        self.wrecks.update(
            state,
            dt,
            &mut particles.explosions.puffs,
            &mut particles.sparks,
            &mut self.random,
        );
        self.wrecks
            .light_ground(time, &mut particles.explosions.ground_glows);
        self.pickups
            .draw(state, &self.view, &mut particles.explosions.puffs);
        // Every puff is written: keep the billows clear of the walls beside them.
        let explosions = &mut self.particles.explosions;
        explosions.walls.keep_puffs_clear(&mut explosions.puffs);
        self.leaves.update(dt, &mut self.random);
        self.wood.update(dt, &mut self.random);
        self.lights = [Flash::default(); FIRE_LIGHTS];
        self.particles.explosions.lights(&mut self.lights);
        self.wrecks.lights(&mut self.lights);
    }

    /// Every pool buffer, in `looks::pool_descs` order.
    pub fn for_each_pool(&mut self, mut visit: impl FnMut(&mut PoolBuffer)) {
        visit(&mut self.tracks.records);
        visit(&mut self.track_dust.records);
        visit(&mut self.track_dust.gravel.records);
        visit(&mut self.quarry_dust.records);
        for batch in &mut self.projectiles.batches {
            visit(&mut batch.body);
            visit(&mut batch.team);
            if let Some(exhaust) = &mut batch.exhaust {
                visit(exhaust);
            }
        }
        visit(&mut self.rocket_smoke.records);
        visit(&mut self.laser.halo);
        visit(&mut self.laser.core);
        visit(&mut self.laser.mount);
        visit(&mut self.laser.lens);
        visit(&mut self.particles.records);
        visit(&mut self.leaves.records);
        visit(&mut self.wood.wood_records);
        visit(&mut self.wood.board_records);
        visit(&mut self.wood.lump_records);
        visit(&mut self.wood.scrap_records);
        visit(&mut self.wood.straw_records);
        visit(&mut self.particles.explosions.rings);
        visit(&mut self.particles.explosions.ground_glows);
        visit(&mut self.wrecks.flames);
        visit(&mut self.particles.explosions.puffs);
        visit(&mut self.particles.sparks.records);
    }

    pub fn stats(&mut self) -> EffectStats {
        let mut instances = 0;
        self.for_each_pool(|pool| instances += pool.len() as u32);
        let explosions = &self.particles.explosions;
        EffectStats {
            particles: (self.particles.particles.len() + self.leaves.len()) as u32,
            wood_chips: self.wood.len() as u32,
            blasts: explosions.active() as u32,
            puffs: explosions.puffs.len() as u32,
            blast_rings: explosions.rings.len() as u32,
            track_marks: self.tracks.len() as u32,
            track_dust: self.track_dust.len() as u32,
            gravel: self.track_dust.gravel.len() as u32,
            quarry_dust: self.quarry_dust.len() as u32,
            projectiles: self
                .projectiles
                .batches
                .iter()
                .map(|batch| batch.body.len() as u32)
                .sum(),
            laser_beams: self.laser.beams() as u32,
            pickup_effects: self.pickups.len() as u32,
            instances,
        }
    }
}

#[cfg(any(target_arch = "wasm32", feature = "native"))]
pub use browser::Effects;

#[cfg(any(target_arch = "wasm32", feature = "native"))]
mod browser {
    use sloppy_core::sim::RenderState;

    use super::muzzle::MUZZLE_LIGHT_DISTANCE;
    use glam::Vec3;

    use super::explosions::{BLAST_LIGHT_DISTANCE, HIT_LIGHT_DISTANCE};
    use super::{EffectSystems, EffectView, FLASH_DECAY, LIGHT_CUTOFF, MUZZLE_FLASH_COLOR};
    use crate::gpu::{PointLight, PoolId, Renderer};
    use crate::relief::Relief;

    /// The point-light slots the fire lights and the muzzle flash use.
    const FIRE_LIGHT_SLOTS: [usize; super::FIRE_LIGHTS] = [0, 2, 3];
    const MUZZLE_LIGHT: usize = 1;

    /// The effect systems bound to renderer pools (created once, kept across rounds).
    pub struct Effects {
        /// The CPU side; callers send it events and read its stats directly.
        pub systems: EffectSystems,
        pools: Vec<PoolId>,
        /// The smoke puffs' pool, whose params carry the walls it softens against.
        puffs: PoolId,
        /// The walls last written to those params: they rarely change, and each write
        /// is a buffer upload.
        soft_walls: Option<[[f32; 4]; 4]>,
        /// The ground the effects, reckoned over a level floor, are raised over.
        pub relief: Relief,
        /// Leave nothing out for being out of view: the frame is about to be drawn
        /// again from another pose (`Game::debug_render`).
        pub show_everything: bool,
    }

    impl Effects {
        /// Register every pool now, so their pipelines are part of
        /// `prepare_step`/`warm_up` and the first blast, mark or shell never compiles
        /// mid-round.
        pub fn new(renderer: &mut Renderer) -> Self {
            let descs = super::looks::pool_descs();
            let pools: Vec<PoolId> = descs.iter().map(|desc| renderer.add_pool(desc)).collect();
            // Tables the first burning wreck and supply column would otherwise build
            // on their frames, in the middle of a round.
            super::wreck_fire::warm_tables();
            super::pickups::warm_tables();
            let puffs = descs
                .iter()
                .position(|desc| desc.label == super::looks::PUFF_POOL)
                .map(|index| pools[index])
                .expect("the puff pool");
            Self {
                systems: EffectSystems::default(),
                pools,
                puffs,
                soft_walls: None,
                relief: Relief::default(),
                show_everything: false,
            }
        }

        pub fn reset(&mut self, renderer: &mut Renderer) {
            self.systems.reset();
            self.sync(renderer);
        }

        /// Once per rendered frame after entity poses are updated; `alpha`
        /// interpolates physics poses.
        pub fn update(
            &mut self,
            renderer: &mut Renderer,
            state: &RenderState,
            alpha: f64,
            dt: f64,
            time: f64,
        ) {
            let mirror = renderer
                .water_settings()
                .filter(|water| water.reflection)
                .map(|water| water.height);
            self.systems.view = if self.show_everything {
                EffectView::default()
            } else {
                EffectView::new(&renderer.camera().view_projection(), mirror, self.relief)
            };
            // The eye where the scene is drawn, and as it stands over the level floor the
            // records are written on: under it by the ground's height where it looks, at
            // the viewer.
            let mut eye = renderer.camera().position;
            self.systems.eye = Some(eye);
            self.systems.update(state, alpha, dt, time);
            if let Some(viewer) = state.viewer() {
                eye.y -= self.relief.height(viewer.position.x, viewer.position.z) as f32;
            }
            let puffs = &mut self.systems.particles.explosions.puffs;
            // Smoke between the camera and the player's tank thins, but for the drops'
            // signal wisps, which mark them; the pool is still in written order.
            if let Some(viewer) = state.viewer().filter(|tank| tank.alive) {
                let target = Vec3::new(
                    viewer.position.x as f32,
                    viewer.position.y as f32 + 0.4,
                    viewer.position.z as f32,
                );
                let keep = self.systems.pickups.columns();
                super::explosions::clear_sight_line(puffs, eye, target, keep);
            }
            // Keep the collection visible around the tank that took the supply,
            // then sort all the smoke together for back-to-front blending.
            self.systems.pickups.draw_collections(state, puffs);
            puffs.sort_back_to_front(eye);
            self.systems.wrecks.flames.sort_back_to_front(eye);
            self.sync(renderer);
        }

        fn sync(&mut self, renderer: &mut Renderer) {
            let Self {
                systems,
                pools,
                puffs,
                soft_walls,
                relief,
                ..
            } = self;
            let relief = *relief;
            let mut next = pools.iter();
            systems.for_each_pool(|buffer| {
                if let Some(&id) = next.next() {
                    renderer.sync_pool(id, buffer, relief);
                }
            });
            // The tread-mark fade clock: pool 0 is the track marks.
            let mut params = [[0.0; 4]; 4];
            params[0][0] = systems.tracks.clock as f32;
            renderer.set_pool_params(pools[0], params);
            let mut walls = systems.particles.explosions.walls.soft_boxes();
            if !relief.is_flat() {
                for k in 0..3 {
                    let [x, z, ..] = walls[k];
                    walls[3][k] += relief.height(f64::from(x), f64::from(z)) as f32;
                }
            }
            if *soft_walls != Some(walls) {
                renderer.set_pool_params(*puffs, walls);
                *soft_walls = Some(walls);
            }
            for (slot, light) in FIRE_LIGHT_SLOTS.into_iter().zip(systems.lights) {
                renderer.set_point_light(
                    slot,
                    (light.intensity > LIGHT_CUTOFF).then_some(PointLight {
                        position: relief.raise(light.position),
                        color: light.color,
                        intensity: light.intensity,
                        distance: if light.point {
                            HIT_LIGHT_DISTANCE
                        } else {
                            BLAST_LIGHT_DISTANCE
                        },
                        decay: FLASH_DECAY,
                        wraps: !light.point,
                        blocker: light.blocker.map(|mut blocker| {
                            let middle =
                                |k: usize| f64::from(blocker.min[k] + blocker.max[k]) / 2.0;
                            blocker.top += relief.height(middle(0), middle(1)) as f32;
                            blocker
                        }),
                    }),
                );
            }
            let muzzle = systems.muzzle.light;
            renderer.set_point_light(
                MUZZLE_LIGHT,
                (muzzle.intensity > LIGHT_CUTOFF).then_some(PointLight {
                    position: relief.raise(muzzle.position),
                    color: MUZZLE_FLASH_COLOR,
                    intensity: muzzle.intensity,
                    distance: MUZZLE_LIGHT_DISTANCE,
                    decay: FLASH_DECAY,
                    wraps: true,
                    blocker: None,
                }),
            );
        }
    }
}

#[cfg(test)]
#[allow(clippy::field_reassign_with_default)]
mod tests {
    use super::*;
    use sloppy_core::sim::render_state::{RenderCover, RenderTank};
    use sloppy_core::sim::{CoverKind, MatchPhase, Point3, SimEvent, Weapon};

    #[test]
    fn every_pool_has_a_look_with_its_capacity() {
        let descs = looks::pool_descs();
        let mut systems = EffectSystems::default();
        let mut capacities = Vec::new();
        systems.for_each_pool(|pool| capacities.push(pool.capacity() as u32));
        assert_eq!(capacities.len(), descs.len());
        for (capacity, desc) in capacities.iter().zip(&descs) {
            assert_eq!(*capacity, desc.capacity, "{}", desc.label);
            assert!(desc.mesh.triangle_count() > 0, "{}", desc.label);
        }
        assert_eq!(
            descs[0].label, "track marks",
            "the track clock pool comes first"
        );
        // Every custom effect a look uses exists in the registry.
        let registry = EffectRegistry::default();
        for desc in &descs {
            if let sloppy_core::scene::Effect::Custom { name, .. } = &desc.material.effect {
                assert!(registry.id(name).is_some(), "{name}");
            }
        }
    }

    #[test]
    fn falling_leaves_count_among_the_exported_particles() {
        let mut systems = EffectSystems::default();
        let mut hit = SimEvent::at(SimEventType::Impact, 0.0, 0.0);
        hit.cover_kind = Some(sloppy_core::sim::CoverKind::Tree);
        systems.event(&hit);
        let chips = systems.particles.particles.len();
        let crown = leaves::Crown {
            x: 0.0,
            z: 0.0,
            foliage: sloppy_core::models::TreeFoliage {
                conifer: false,
                color: 0x6a8a3c,
                bottom: 2.5,
                top: 5.5,
                radius: 1.1,
            },
        };
        systems.shed_leaves(&hit, &crown);
        let stats = systems.stats();
        assert!(!systems.leaves.is_empty());
        assert_eq!(stats.particles as usize, chips + systems.leaves.len());
    }

    #[test]
    fn events_route_like_presentation() {
        let mut systems = EffectSystems::default();
        let mut hurt = SimEvent::at(SimEventType::Hurt, 0.0, 0.0);
        systems.event(&hurt);
        assert!(
            systems.particles.particles.is_empty(),
            "hurt without a tank id"
        );
        hurt.id = Some(1);
        hurt.size = Some(10.0);
        systems.event(&hurt);
        assert_eq!(systems.particles.particles.len(), 12);
        systems.event(&SimEvent::at(SimEventType::Respawn, 0.0, 0.0));
        systems.event(&SimEvent::at(SimEventType::Notice, 0.0, 0.0));
        systems.event(&SimEvent::at(SimEventType::DebrisImpact, 0.0, 0.0));
        assert_eq!(systems.particles.particles.len(), 12);
        let mut promotion = SimEvent::at(SimEventType::Promotion, 2.0, 3.0);
        promotion.id = Some(1);
        promotion.color = Some(0xffcf54);
        systems.event(&promotion);
        assert_eq!(systems.pickups.len(), 1);
        systems.update(&RenderState::default(), 1.0, 1.0 / 60.0, 0.0);
        assert!(systems.lights.iter().all(|light| light.intensity == 0.0));
        let mut blast = SimEvent::at(SimEventType::Explosion, 5.0, -4.0);
        blast.size = Some(4.0);
        systems.event(&blast);
        systems.update(&RenderState::default(), 1.0, 1.0 / 60.0, 0.0);
        let lit = systems
            .lights
            .iter()
            .find(|light| light.intensity > 10.0)
            .expect("the blast lights its surroundings");
        assert_eq!((lit.position.x, lit.position.z), (5.0, -4.0));
        let mut drum = SimEvent::at(SimEventType::Destroy, 0.0, 0.0);
        drum.cover_kind = Some(CoverKind::Drum);
        systems.event(&drum);
        assert_eq!(
            systems.particles.explosions.active(),
            1,
            "drums blast via their explosion"
        );
    }

    #[test]
    fn crate_hits_and_bursts_throw_lit_wood_and_dust_without_a_flash() {
        let mut systems = EffectSystems::default();
        for kind in [SimEventType::Impact, SimEventType::Destroy] {
            let mut event = SimEvent::at(kind, 0.0, 0.0);
            event.cover_kind = Some(CoverKind::Cargo);
            event.from = Some(Point3::new(0.0, 1.2, 1.0));
            systems.event(&event);
        }
        assert!(systems.particles.particles.is_empty());
        assert_eq!(systems.particles.explosions.active(), 2);
        systems.update(&RenderState::default(), 1.0, 1.0 / 60.0, 0.0);
        assert!(systems.lights.iter().all(|light| light.intensity == 0.0));
        let stats = systems.stats();
        assert_eq!(stats.particles, 0);
        assert_eq!(stats.wood_chips as usize, systems.wood.len());
        assert_eq!(
            systems.wood.wood_records.len()
                + systems.wood.board_records.len()
                + systems.wood.straw_records.len(),
            systems.wood.len()
        );
        systems.reset();
        let cleared = systems.stats();
        assert_eq!(cleared.wood_chips + cleared.instances, 0);
    }

    #[test]
    fn a_scrap_yard_bay_standing_again_clears_its_chips_and_throws_none() {
        let mut systems = EffectSystems::default();
        let mut bay = RenderCover {
            id: 7,
            kind: CoverKind::Timber,
            w: 4.0,
            d: 0.9,
            h: 2.8,
            destructible: true,
            ..RenderCover::default()
        };
        let mut state = RenderState {
            covers: vec![bay],
            ..RenderState::default()
        };
        let dt = 1.0 / 60.0;
        // Shot down: its splinters and chips lie round it.
        let mut hit = SimEvent::at(SimEventType::Impact, 0.5, 0.6);
        hit.cover_kind = Some(CoverKind::Timber);
        hit.size = Some(0.6);
        hit.from = Some(Point3::new(0.5, 1.0, 9.0));
        systems.event(&hit);
        let mut shatter = SimEvent::at(SimEventType::Shatter, -0.5, 0.0);
        shatter.cover_kind = Some(CoverKind::Timber);
        systems.event(&shatter);
        for _ in 0..120 {
            systems.update(&state, 1.0, dt, 0.0);
        }
        assert!(!systems.wood.is_empty() || !systems.particles.particles.is_empty());
        // It stands again, announced by an impact naming it with no shell's size.
        bay.alive = true;
        state.covers = vec![bay];
        let mut rebuilt = SimEvent::at(SimEventType::Impact, 0.0, 0.0);
        rebuilt.id = Some(7);
        rebuilt.cover_kind = Some(CoverKind::Timber);
        rebuilt.height = Some(2.8);
        systems.event(&rebuilt);
        systems.update(&state, 1.0, dt, 0.0);
        let near = |x: f64, z: f64| x.abs() < 5.0 && z.abs() < 3.5;
        assert!(
            systems
                .wood
                .wood()
                .chain(systems.wood.straw())
                .all(|piece| !near(piece.position.x, piece.position.z))
        );
        assert!(
            systems
                .particles
                .particles
                .iter()
                .all(|chip| !near(chip.x, chip.z))
        );
        assert_eq!(systems.particles.explosions.active(), 0);
    }

    #[test]
    fn a_busy_round_stays_bounded_and_reset_clears_every_pool() {
        let mut systems = EffectSystems::default();
        let mut state = RenderState::default();
        state.map_theme = "quarry".into();
        state.match_state.phase = MatchPhase::Playing;
        for id in 0..30 {
            state.tanks.push(RenderTank {
                id,
                alive: true,
                laser: 1.0,
                position: Point3 {
                    x: 0.0,
                    y: 0.65,
                    z: f64::from(id) * 3.0 - 45.0,
                },
                ..RenderTank::default()
            });
        }
        let dt = 1.0 / 60.0;
        let mut peak = EffectStats::default();
        // Every pool but the track marks peaks by frame 760 (particles by 30, wood
        // by 60); the marks keep rising to their 24 s lifetime, a bound the track
        // tests hold through buffer wraps.
        for frame in 0..60 * 20 {
            state.elapsed = frame as f64 * dt;
            for tank in &mut state.tanks {
                tank.previous.x = tank.position.x;
                tank.previous.z = tank.position.z;
                tank.heading += 0.02;
                tank.position.x += tank.heading.sin() * 12.0 * dt;
                tank.position.z += tank.heading.cos() * 12.0 * dt;
                tank.velocity = Point3 {
                    x: tank.heading.sin() * 12.0,
                    y: 0.0,
                    z: tank.heading.cos() * 12.0,
                };
            }
            state.shots = (0..40)
                .map(|i| sloppy_core::sim::render_state::RenderShot {
                    id: i,
                    x: f64::from(i),
                    z: 0.0,
                    vx: 30.0,
                    weapon: [Weapon::Rocket, Weapon::Standard, Weapon::Tow][i as usize % 3],
                    ..Default::default()
                })
                .collect();
            for kind in [
                SimEventType::Explosion,
                SimEventType::Death,
                SimEventType::Pickup,
                SimEventType::Promotion,
                SimEventType::Shot,
                SimEventType::Impact,
                SimEventType::Ricochet,
            ] {
                let mut event = SimEvent::at(kind, frame as f64 % 50.0, 0.0);
                event.size = Some(4.0);
                systems.event(&event);
            }
            let mut laser = SimEvent::at(SimEventType::Laser, 3.0, 3.0);
            laser.from = Some(Point3::ZERO);
            systems.event(&laser);
            if frame % 10 == 0 {
                for kind in [SimEventType::Impact, SimEventType::Destroy] {
                    let mut crate_event = SimEvent::at(kind, frame as f64 % 30.0, 8.0);
                    crate_event.cover_kind = Some(CoverKind::Cargo);
                    systems.event(&crate_event);
                }
            }
            systems.update(&state, 1.0, dt, state.elapsed);
            let stats = systems.stats();
            peak.instances = peak.instances.max(stats.instances);
            peak.particles = peak.particles.max(stats.particles);
            peak.track_marks = peak.track_marks.max(stats.track_marks);
            peak.wood_chips = peak.wood_chips.max(stats.wood_chips);
        }
        let stats = systems.stats();
        assert!(peak.particles as usize <= particles::MAX_PARTICLES);
        assert!(peak.particles > 1000, "the particle pool saturates");
        let wood_capacity =
            wood_chips::MAX_WOOD_CHIPS + wood_chips::MAX_BOARDS + wood_chips::MAX_STRAW;
        assert_eq!(
            peak.wood_chips as usize, wood_capacity,
            "the wood pools saturate"
        );
        assert!(stats.track_marks > 1000 && stats.track_dust > 0 && stats.quarry_dust > 0);
        assert_eq!(stats.projectiles, 40);
        assert!(stats.puffs > 0 && stats.blast_rings > 0 && stats.pickup_effects > 0);
        let capacity: u32 = looks::pool_descs().iter().map(|d| d.capacity).sum();
        assert!(peak.instances <= capacity);
        systems.reset();
        let cleared = systems.stats();
        assert_eq!(cleared.instances, 0);
        assert_eq!(
            cleared.blasts + cleared.laser_beams + cleared.pickup_effects,
            0
        );
    }
}
