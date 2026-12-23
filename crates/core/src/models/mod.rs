//! Model builders: CPU node trees for the renderer to draw and the simulation to
//! measure. Ports of the TypeScript model files, one module per file.
//!
//! Models never own gameplay rules: kinds, layouts, shapes shared with collision
//! (rocks, dragon's teeth, hedgehogs), timber members, tree proportions and the
//! seeded [`Random`](crate::sim::math::Random) stream come from [`crate::sim`].
//! Cached geometry and materials are `Arc`s shared across rounds; callers own only
//! transforms.
//!
//! # Entry points for presentation
//!
//! - Vehicles: [`tank_model`] (tanks and the Humvee) and [`wreck_model`], shared
//!   `Arc<Node>`s whose animated joints are named in [`part`]. Measurements for the
//!   simulation: [`tank_dimensions`].
//! - Map scenery: [`build_scenery`]`(theme)` once per theme, then
//!   [`Scenery::update`] every frame (animated parts: [`WATERWHEEL`], the harbor
//!   beacons, [`CHIMNEY_SMOKE_NODE`] fed by [`VillageScenery::set_covers`]). Extra
//!   levels use [`create_arena_floor`] and [`create_spawn_pads`].
//! - Cover: [`cover_model`] from a [`CoverShape`] (convertible from
//!   [`RenderCover`](crate::sim::render_state::RenderCover)); rebuild when a
//!   structure's broken parts change. Trees: [`tree_model`], whose boughs drop by [`tree_branch_stage`] /
//!   [`branch_drop_stage`] (node names in [`tree_part`]). Detached timber members:
//!   [`timber_part_model`].
//! - Props: [`pickup_cube`], [`flags_model`] (cloth node [`FLAG_CLOTH_NODE`]),
//!   debris meshes [`barrel_scrap_geometry`], burnt wrecks
//!   darkened with [`aged_wreck_material`].
//! - Custom shading: every `Effect::Custom` name with its parameters and inputs is
//!   documented in [`effects_props`] and [`effects_scenery`]; the renderer's WGSL
//!   implements them.
//! - Textures: file paths are in each `TextureRef`; [`node_textures`] lists what a
//!   tree needs, and presentation supplies its generated keys. Those are baked in
//!   row bands by [`bake_quarry_ground`] (the quarry soil) or drawn by the browser
//!   from [`effects_scenery::canvas_texture`] (signs and labels).

mod batching;
mod model_primitives;
pub mod shared_values;

// Vehicles.
mod humvee_model;
mod tank_details;
beyond_geometry! {
    mod tank_dimensions;
}
mod tank_kit;
mod tank_model;
mod tank_surfaces;
beyond_geometry! {
    mod wreck_model;
}

// Cover, trees and props.
beyond_geometry! {
    mod barrel_debris;
    mod barrel_surfaces;
    mod cover_model;
    mod entry_model;
    mod house_parts_model;
    mod house_pack;
    pub mod imported_house;
    mod crate_model;
    pub mod effects_props;
    mod flags;
    mod wheelie_bin;
}
mod harbor_models;
beyond_geometry! {
    mod pickup_visuals;
}
mod quarry_barriers;
beyond_geometry! {
    mod timber_model;
    mod tower_model;
}
mod tree_models;

// Surfaces shared by cover and scenery.
mod building_kit;
mod concrete_surfaces;
mod ground_surfaces;
mod harbor_surfaces;
mod house_collapse;
mod house_model;
mod house_surfaces;
mod quarry_surfaces;
mod water_surface;
mod worn_steel;

// Map scenery (village, harbor, quarry, extra-level floors).
pub mod effects_scenery;
mod harbor_backdrop;
mod harbor_scenery;
mod harbor_vessels;
mod harbor_water;
beyond_geometry! {
    mod loading_assets;
}
mod quarry_benches;
mod quarry_ground_detail;
mod quarry_machinery;
mod quarry_ramp;
mod quarry_relief;
mod quarry_scenery;
mod quarry_scree;
mod quarry_site_details;
mod quarry_soil;
mod quarry_terrain;
mod quarry_yard_stones;
mod scenery;
mod senda_drape;
mod senda_hills;
mod senda_scenery;
mod spawn_pads;
mod village_atmosphere;
mod village_ground;
mod village_landmarks;
mod village_landscape;
mod village_roads;
mod village_scenery;
mod village_tracks;
mod village_vegetation;

// Shared building blocks.
pub use batching::{batch, is_paintable, painted, vertex_material};
pub use model_primitives::{DEFAULT_BOX_RADIUS, TEAM_COLORS, cylinder_part, paint, put, shadowed};

// Vehicles.
pub use humvee_model::HUMVEE_BODY_LENGTH_SCALE;
beyond_geometry! {
    pub use tank_dimensions::{TankDimensions, tank_dimensions};
}
pub use tank_model::{
    built_tank_model_count, built_tank_models, offer_tank_models, release_tank_models, tank_model,
    tank_model_variant,
};
pub use tank_surfaces::{TRACK_BELT_PERIOD, VEHICLE_PAINT_EFFECT, armor_wear_texture};
beyond_geometry! {
    pub use wreck_model::{VentShape, WreckPart, WreckVent, wreck_model, wreck_vents};
}

// Cover, trees and props.
beyond_geometry! {
    pub use barrel_debris::{BarrelScrap, barrel_scrap_geometry};
    pub use cover_model::{CoverShape, SendaStand, cover_model, senda_stand, structure_debris, tree_debris};
    pub use senda_drape::{stand_cover, stand_height};
    pub use house_parts_model::{HouseBuild, HouseDebris, house_debris, structural_house};
    pub use crate_model::crate_piece_model;
    pub use effects_props::{aged_wreck_material, wreck_brightness};
    pub use flags::{FLAG_CLOTH_NODE, flags_model};
}
beyond_geometry! {
    pub use pickup_visuals::{
        LOAD_SCALE, PALLET_HEIGHT, PALLET_SIZE, PICKUP_ATLAS_PATH, PICKUP_FACE_EFFECT, SMOKE_MARKER,
        SUPPLY_SCALE, atlas_cell_uv, pickup_board, pickup_cube, pickup_material, pickup_paint,
        pickup_pallet, pickup_parcel, pickup_signal, pickup_tile_offset,
    };
    pub use timber_model::timber_part_model;
    pub use tower_model::tower_debris;
}
pub use tree_models::{
    TREE_FAMILIES, TreeDetail, TreeFoliage, TreeLook, TreeShape, branch_drop_stage, grown_pieces,
    standing_tree_model, tree_branch_stage, tree_foliage, tree_model, tree_part, tree_pieces,
};

// Surfaces.
pub use concrete_surfaces::{CONCRETE_TEXTURE, concrete_material};
pub use ground_surfaces::GroundKind;
pub use house_surfaces::{HouseSurface, house_texture, siding_box};
pub use water_surface::water_normals;

// Map scenery.
pub use harbor_scenery::HarborScenery;
beyond_geometry! {
    pub use loading_assets::{node_textures, round_texture_files, scenery_texture_files};
}
pub use quarry_relief::{bake_quarry_ground, write_quarry_ground};
pub use quarry_soil::{QUARRY_SOIL_SIZE, bake_quarry_soil};
pub use quarry_terrain::sand_accum;
pub use scenery::{MapTheme, Scenery, build_scenery, create_arena_floor};
pub use spawn_pads::{SPAWN_PAD_RADIUS, SPAWN_PAD_TOP, create_spawn_pads};
pub use village_atmosphere::{CHIMNEY_SMOKE_NODE, SmokeCover};
pub use village_ground::{
    GROUND_PLAN_SIZE, PLAN_SQUARES, VILLAGE_GROUND_BAKE, bake_village_ground,
};
pub use village_landmarks::WATERWHEEL;
pub use village_roads::{in_village_square, is_village_dirt};
pub use village_scenery::VillageScenery;

/// Names of the vehicle parts the TypeScript kept in `userData`. Every vehicle
/// model (tanks and Humvee) has all of them.
pub mod part {
    /// The chassis group (TS `userData.hull`): tilts with suspension; its mesh
    /// bounds are the vehicle's hull hit box.
    pub const HULL: &str = "hull";
    /// The turret group (TS `userData.turret`): yaws with aim; first-person eye
    /// positions are in its frame.
    pub const TURRET: &str = "turret";
    /// The gun group inside the turret (TS `userData.barrel`): slides back on recoil.
    pub const BARREL: &str = "barrel";
    /// The group inside the hull (TS `userData.trackGroup`) that scrolls with
    /// driving: the top treads of tanks, the wheels of the Humvee.
    pub const TRACK_GROUP: &str = "track-group";
    /// The launch point inside the barrel (TS `userData.muzzle`): the bore disc
    /// mesh of tanks, an empty marker for the Humvee.
    pub const MUZZLE: &str = "muzzle";
    /// Alternative liveries inside a tracked tank's turret (unit numbers and extra
    /// stowage); presentation shows one per tank so team-mates are not clones. The
    /// first is the one shown by default.
    pub const LIVERIES: [&str; 4] = ["livery-0", "livery-1", "livery-2", "livery-crew"];
    /// The livery of a tank a human player drives (an index into [`LIVERIES`]):
    /// the commander's number and a white command band, so the player's tank is
    /// never a clone of a bot team-mate. Bots wear the liveries before it.
    pub const CREW_LIVERY: usize = 3;
    /// The soft occlusion band on the deck round a turret's foot (a turret part, so
    /// it turns with it); wrecks leave it out.
    pub const TURRET_OCCLUSION: &str = "turret-occlusion";
    /// The team's sign on a tracked hull's skirts; wrecks, shared by both teams, leave
    /// it out.
    pub const SKIRT_SIGN: &str = "skirt-sign";
}

/// The side a vehicle, flag or spawn pad belongs to; indexes [`TEAM_COLORS`].
pub use crate::sim::kinds::Team;

pub use crate::sim::kinds::VehicleKind;

#[cfg(test)]
mod tests;
#[cfg(test)]
mod tests_props;
#[cfg(test)]
mod tests_scenery;
