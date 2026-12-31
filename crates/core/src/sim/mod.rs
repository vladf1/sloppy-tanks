//! Authoritative gameplay on Rapier: the fixed-step simulation, bots, navigation, combat,
//! maps and levels. Modules follow the former TypeScript files one-to-one.
//!
//! Contracts (see AGENTS.md): a fixed `STEP` of 1/60 s with an intentional update order in
//! `Simulation::step`; the seeded `Random` stream and its draw order are gameplay state;
//! game math is f64 like the former JS numbers and narrows to f32 only at the Rapier
//! boundary; humans and bots drive through the same `VehicleCommand`.

// What the cached model builders read: kinds, layouts and shapes (`sloppy_geometry_only`).
pub mod arena;
pub mod grown_layout;
pub mod harbor_layout;
pub mod house_fracture;
pub mod house_layout;
pub mod kinds;
pub mod map_options;
pub mod maps;
pub mod math;
pub mod model_data;
pub mod quarry_barrier_shapes;
pub mod quarry_layout;
pub mod quarry_rock_shape;
pub mod senda_entries;
pub mod senda_layout;
pub mod senda_terrain;
pub mod senda_yards;
pub mod timber_layout;
pub mod tree_layout;
pub mod tree_proportions;

beyond_geometry! {
    pub mod ai;
    pub mod ammunition;
    pub mod barrel_physics;
    pub mod bot_movement;
    pub mod bot_personalities;
    pub mod bot_strategy;
    pub mod combat_record;
    pub mod combat_rules;
    pub mod crate_layout;
    pub mod crate_structure;
    pub mod damage;
    pub mod data;
    pub mod debris_cleanup;
    pub mod debris_physics;
    pub mod difficulty;
    pub mod entry_structure;
    pub mod extra_levels;
    pub mod fragments;
    pub mod game_options;
    pub mod hitboxes;
    pub mod house_structure;
    pub mod tree_structure;
    pub mod humvee_tactics;
    pub mod laser_defense;
    pub mod level_rules;
    pub mod match_state;
    pub mod mines;
    pub mod movable_cover;
    pub mod navigation;
    pub mod physics;
    pub mod pickups;
    pub mod projectiles;
    pub mod ramming;
    pub mod render_state;
    pub mod round_recap;
    pub mod scenery_pieces;
    pub mod shooter_rewind;
    pub mod simulation;
    pub mod simulation_rules;
    pub mod stress_test_level;
    pub mod structure;
    pub mod structure_physics;
    pub mod superstress_level;
    pub mod tank_destruction;
    pub mod tank_dimensions;
    pub mod tank_driving;
    pub mod tank_lifecycle;
    pub mod timber_structure;
    pub mod tower_layout;
    pub mod tower_structure;
    pub mod types;
    pub mod veterancy;
    pub mod weapons;
    pub mod wrecks;

    pub use render_state::RenderState;
    pub use simulation::{GameMode, Simulation, SimulationSetup, Snapshot};
    pub use types::*;
}
