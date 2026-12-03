//! The simulation's own scene queries answer exactly as the Rapier queries they replace.

use rapier3d::prelude::Ray;
use sloppy_core::sim::data::group;
use sloppy_core::sim::extra_levels::extra_level;
use sloppy_core::sim::level_rules::single_player_rules;
use sloppy_core::sim::map_options::MapId;
use sloppy_core::sim::physics::{query_filter, ray_hits_any, vector};
use sloppy_core::sim::{Simulation, SimulationSetup, VehicleCommand};

/// A seeded match on `map` played `ticks` steps, so cover has been shot and debris thrown.
fn played(map: MapId, ticks: usize) -> Simulation {
    let setup = SimulationSetup {
        map_mode: Some(map),
        ..SimulationSetup::default()
    }
    .merged(
        extra_level(map)
            .map(single_player_rules)
            .unwrap_or_default(),
    );
    let mut simulation = Simulation::new(4242.0, setup);
    simulation.start();
    for _ in 0..ticks {
        simulation.step(VehicleCommand::idle(), true);
    }
    simulation
}

/// A test-local stream (not the match's `Random`): uniform in `[0, 1)`.
struct Stream(u64);

impl Stream {
    fn next(&mut self) -> f64 {
        self.0 = self
            .0
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        (self.0 >> 11) as f64 / (1u64 << 53) as f64
    }

    fn range(&mut self, low: f64, high: f64) -> f64 {
        low + (high - low) * self.next()
    }
}

#[test]
fn any_hit_rays_agree_with_the_nearest_hit_cast() {
    let mut stream = Stream(7);
    for map in [
        MapId::Village,
        MapId::Quarry,
        MapId::StressTest,
        MapId::Superstress,
    ] {
        let simulation = played(map, 240);
        let half = 60.0 * simulation.map_scale();
        let (mut hits, mut casts) = (0, 0);
        for ray_index in 0..6000 {
            let origin = (
                stream.range(-half, half),
                // Sight lines and shell planes, then any height.
                match ray_index % 3 {
                    0 => 1.0,
                    1 => stream.range(0.5, 1.6),
                    _ => stream.range(-0.5, 8.0),
                },
                stream.range(-half, half),
            );
            let angle = stream.range(0.0, std::f64::consts::TAU);
            let rise = if ray_index % 5 == 4 {
                stream.range(-0.5, 0.5)
            } else {
                0.0
            };
            let length = (1.0 + rise * rise).sqrt();
            let ray = Ray::new(
                vector(origin.0, origin.1, origin.2),
                vector(angle.sin() / length, rise / length, angle.cos() / length),
            );
            let reach = stream.range(0.0, 2.0 * half) as f32;
            let solid = ray_index % 7 != 6;
            let groups = if ray_index % 4 == 3 {
                group::DEBRIS_QUERY
            } else {
                group::COVER_QUERY
            };
            let nearest = simulation
                .world
                .cast_ray(&ray, reach, solid, query_filter(groups))
                .is_some();
            let any = ray_hits_any(&simulation.world, &ray, reach, solid, query_filter(groups));
            assert_eq!(
                any, nearest,
                "{map:?} ray {ray_index}: {ray:?} over {reach}"
            );
            hits += usize::from(nearest);
            casts += 1;
        }
        assert!(
            hits > casts / 10 && hits < casts,
            "{map:?}: {hits} of {casts} rays hit"
        );
    }
}
