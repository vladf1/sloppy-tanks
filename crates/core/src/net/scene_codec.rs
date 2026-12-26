//! The replicated scene (`src/net/scene-codec.ts`): what the host captures from the
//! simulation, what clients validate, and how a client projects it into the same
//! [`RenderState`] local play draws.
//!
//! Each entity, the match and the map is a [`WireRecord`] of its kind's field table, with
//! the precision the TypeScript `rounded` gave that field: positions and sizes in
//! millimetres, rotations and angles in ten-thousandths, meters in hundredths. Entity
//! timers that count down every step travel in steps ([`TIMER_SCALE`]), so their motion
//! carries them ([`super::wire::Motion`]). Tables list the fields that change most often
//! first, so a frame's field mask usually fits one byte. The host compares records slot by
//! slot to send only changed fields; clients keep the same records and read them into
//! typed values with the TypeScript readers' limits.

use std::collections::HashMap;
use std::hash::{BuildHasherDefault, Hasher};

use serde_json::{Value, json};

use super::json::{self, POSITION_SCALE, VALUE_SCALE};
use super::protocol::MAP_MODES;
use super::schema::{NUMBER_BOUND, ReadResult, text_length};
use super::wire::{
    FRAG_QUAT_S3_SCALE, Field, FieldKind, Motion, QUAT_S3_SCALE, Slot, WireReader, WireRecord,
    index_below, names, pack_angle, pack_quat_s3_scaled, put_signed, put_varint, read_changes,
    thousandths, unpack_angle, unpack_quat_s3_scaled, wire_fields, write_changes,
};
use crate::sim::data::STEP;
use crate::sim::debris_cleanup::replicated_life;
use crate::sim::debris_physics::DebrisMaterial;
use crate::sim::house_layout::{GarageSide, HousePlan};
use crate::sim::structure_physics::{Damping, passes_through};
use crate::sim::extra_levels::extra_level;
use crate::sim::map_options::MapId;
use crate::sim::maps::GroundKind;
use crate::sim::math::{Point3, Quat4, Vec2, json_number};
use crate::sim::render_state::{
    RenderCover, RenderCoverMotion, RenderFragment, RenderState, RenderTank, fill_each,
};
use crate::sim::simulation::Simulation;
use crate::sim::simulation_rules::FRAGMENT_CAPACITY;
use crate::sim::structure::PartSet;
use crate::sim::timber_layout::TimberJoin;

use crate::sim::types::{
    AmmoInventory, Cover, CoverKind, CoverMotion, DamageCause, DamageSource, DeathStyle, Fragment,
    FragmentShape, Match, MatchPhase, Mine, Pickup, PickupKind, SimEvent, SimEventType, Tank, Team,
    VehicleKind, Weapon, WreckPart,
};

/// Entity kinds in wire order; the index of a kind in every per-kind array. Shells travel
/// as trajectories instead (`shot_paths`), not as per-frame records.
pub const ENTITY_TYPES: [&str; 5] = ["tanks", "covers", "fragments", "mines", "pickups"];
pub const TANKS: usize = 0;
pub const COVERS: usize = 1;
pub const FRAGMENTS: usize = 2;
pub const MINES: usize = 3;
pub const PICKUPS: usize = 4;
/// Most records of each kind a scene may hold. Standard rooms field 12 tanks; the extra
/// levels field 30.
pub const ENTITY_LIMITS: [usize; 5] = [32, 1024, FRAGMENT_CAPACITY, 256, 64];

// Wire names of the simulation's enums, shared by writers and readers.
pub const VEHICLE_KINDS: [(&str, VehicleKind); 4] = [
    ("scout", VehicleKind::Scout),
    ("balanced", VehicleKind::Balanced),
    ("heavy", VehicleKind::Heavy),
    ("humvee", VehicleKind::Humvee),
];
pub const WEAPONS: [(&str, Weapon); 6] = [
    ("standard", Weapon::Standard),
    ("spread", Weapon::Spread),
    ("rocket", Weapon::Rocket),
    ("ricochet", Weapon::Ricochet),
    ("piercing", Weapon::Piercing),
    ("tow", Weapon::Tow),
];
pub const COVER_KINDS: [(&str, CoverKind); 12] = [
    ("rock", CoverKind::Rock),
    ("teeth", CoverKind::Teeth),
    ("hedgehog", CoverKind::Hedgehog),
    ("container", CoverKind::Container),
    ("cargo", CoverKind::Cargo),
    ("house", CoverKind::House),
    ("tree", CoverKind::Tree),
    ("timber", CoverKind::Timber),
    ("concrete", CoverKind::Concrete),
    ("drum", CoverKind::Drum),
    ("tower", CoverKind::Tower),
    ("boundary", CoverKind::Boundary),
];
pub const MATERIALS: [(&str, DebrisMaterial); 3] = [
    ("wood", DebrisMaterial::Wood),
    ("metal", DebrisMaterial::Metal),
    ("concrete", DebrisMaterial::Concrete),
];

pub const DAMPINGS: [(&str, Damping); 5] = [
    ("falling", Damping::Falling),
    ("sliding", Damping::Sliding),
    ("settled", Damping::Settled),
    ("creeping", Damping::Creeping),
    ("rested", Damping::Rested),
];

pub const FRAGMENT_SHAPES: [(&str, FragmentShape); 8] = [
    ("armor", FragmentShape::Armor),
    ("wheel", FragmentShape::Wheel),
    ("track", FragmentShape::Track),
    ("shard", FragmentShape::Shard),
    ("wood", FragmentShape::Wood),
    ("panel", FragmentShape::Panel),
    ("drum-shell", FragmentShape::DrumShell),
    ("drum-lid", FragmentShape::DrumLid),
];
pub const WRECK_PARTS: [(&str, WreckPart); 5] = [
    ("intact", WreckPart::Intact),
    ("hull", WreckPart::Hull),
    ("turret", WreckPart::Turret),
    ("turret-barrel", WreckPart::TurretBarrel),
    ("barrel", WreckPart::Barrel),
];
pub const PICKUP_KINDS: [(&str, PickupKind); 9] = [
    ("spread", PickupKind::Spread),
    ("rocket", PickupKind::Rocket),
    ("ricochet", PickupKind::Ricochet),
    ("piercing", PickupKind::Piercing),
    ("rapid", PickupKind::Rapid),
    ("shield", PickupKind::Shield),
    ("speed", PickupKind::Speed),
    ("repair", PickupKind::Repair),
    ("laser", PickupKind::Laser),
];
pub const MATCH_PHASES: [(&str, MatchPhase); 4] = [
    ("ready", MatchPhase::Ready),
    ("playing", MatchPhase::Playing),
    ("paused", MatchPhase::Paused),
    ("results", MatchPhase::Results),
];
pub const GROUNDS: [(&str, GroundKind); 2] = [
    ("dry-grass", GroundKind::DryGrass),
    ("packed-dirt", GroundKind::PackedDirt),
];
pub const EVENT_TYPES: [(&str, SimEventType); 16] = [
    ("debris-impact", SimEventType::DebrisImpact),
    ("notice", SimEventType::Notice),
    ("shot", SimEventType::Shot),
    ("impact", SimEventType::Impact),
    ("explosion", SimEventType::Explosion),
    ("destroy", SimEventType::Destroy),
    ("death", SimEventType::Death),
    ("pickup", SimEventType::Pickup),
    ("respawn", SimEventType::Respawn),
    ("hurt", SimEventType::Hurt),
    ("ricochet", SimEventType::Ricochet),
    ("laser", SimEventType::Laser),
    ("promotion", SimEventType::Promotion),
    ("shatter", SimEventType::Shatter),
    ("rustle", SimEventType::Rustle),
    ("landing", SimEventType::Landing),
];
pub const DAMAGE_CAUSES: [(&str, DamageCause); 10] = [
    ("standard", DamageCause::Standard),
    ("spread", DamageCause::Spread),
    ("rocket", DamageCause::Rocket),
    ("ricochet", DamageCause::Ricochet),
    ("piercing", DamageCause::Piercing),
    ("tow", DamageCause::Tow),
    ("mine", DamageCause::Mine),
    ("drum", DamageCause::Drum),
    ("interception", DamageCause::Interception),
    ("explosion", DamageCause::Explosion),
];
const DEATH_STYLES: [(&str, DeathStyle); 1] = [("burnout", DeathStyle::Burnout)];

/// The wire name of `value` in a name table.
pub fn name<T: PartialEq + Copy>(table: &[(&'static str, T)], value: T) -> &'static str {
    table[index_of(table, value)].0
}

/// The index of `value` in a name table, as the wire sends it.
pub(crate) fn index_of<T: PartialEq + Copy>(table: &[(&'static str, T)], value: T) -> usize {
    table
        .iter()
        .position(|(_, option)| *option == value)
        .expect("every enum value has a wire name")
}

// ---------------------------------------------------------------------------------------
// Field tables.
// ---------------------------------------------------------------------------------------

const POSITION: FieldKind = FieldKind::Fixed(POSITION_SCALE);
/// Remote tank positions travel in 5 mm units (half the prediction confirmation radius).
pub const TANK_POSITION_SCALE: f64 = 200.0;
const TANK_POSITION: FieldKind = FieldKind::Fixed(TANK_POSITION_SCALE);
/// Remote tank velocities travel in 0.25 m/s units, predicted from position motion.
pub const TANK_VELOCITY_SCALE: f64 = 4.0;
const TANK_VELOCITY: FieldKind = FieldKind::Fixed(TANK_VELOCITY_SCALE);
/// Remote tank held drive input travels in 0.1 steps (1st-order delta).
pub const TANK_DRIVE_SCALE: f64 = 10.0;
const TANK_DRIVE: FieldKind = FieldKind::Fixed(TANK_DRIVE_SCALE);
/// Wrapped angle resolution for tank headings (0.35°) and turret aim (0.70°).
pub const TANK_HEADING_STEPS: u32 = 1024;
pub const TANK_AIM_STEPS: u32 = 512;
const TANK_HEADING: FieldKind = FieldKind::Angle(TANK_HEADING_STEPS);
const TANK_AIM: FieldKind = FieldKind::Angle(TANK_AIM_STEPS);
/// Moving cover positions travel in 5 mm units; debris fragment positions in 1 cm units.
pub const COVER_POSITION_SCALE: f64 = 200.0;
const COVER_POSITION: FieldKind = FieldKind::Fixed(COVER_POSITION_SCALE);
pub const FRAGMENT_POSITION_SCALE: f64 = 100.0;
const FRAGMENT_POSITION: FieldKind = FieldKind::Fixed(FRAGMENT_POSITION_SCALE);
const COVER_QUAT: FieldKind = FieldKind::QuatS3(QUAT_S3_SCALE);
const FRAG_QUAT: FieldKind = FieldKind::QuatS3(FRAG_QUAT_S3_SCALE);
const VALUE: FieldKind = FieldKind::Fixed(VALUE_SCALE);
/// Entity timers the simulation counts down by one [`STEP`] a step, in whole steps: a
/// running timer changes by exactly one unit a frame, which its motion carries without
/// sending anything until it stops or restarts.
pub const TIMER_SCALE: f64 = 1.0 / STEP;
const TIMER: FieldKind = FieldKind::Fixed(TIMER_SCALE);
const COUNT: FieldKind = FieldKind::Count;
const FLAG: FieldKind = FieldKind::Flag;
/// Tank and player names are at most 64 UTF-16 units; four UTF-8 bytes each at most.
const NAME_BYTES: usize = 256;
/// Event labels (kill-feed notices) are at most 160 UTF-16 units.
const LABEL_BYTES: usize = 640;
/// A structure's part set: its words as varints.
const PART_SET_BYTES: usize = 4 * 10;
const SCORES_BYTES: usize = 20;

const VEHICLE_NAMES: [&str; 4] = names(&VEHICLE_KINDS);
const WEAPON_NAMES: [&str; 6] = names(&WEAPONS);
const COVER_NAMES: [&str; 12] = names(&COVER_KINDS);
const MATERIAL_NAMES: [&str; 3] = names(&MATERIALS);
const DAMPING_NAMES: [&str; 5] = names(&DAMPINGS);

const SHAPE_NAMES: [&str; 8] = names(&FRAGMENT_SHAPES);
const WRECK_NAMES: [&str; 5] = names(&WRECK_PARTS);
const PICKUP_NAMES: [&str; 9] = names(&PICKUP_KINDS);
const PHASE_NAMES: [&str; 4] = names(&MATCH_PHASES);
const GROUND_NAMES: [&str; 2] = names(&GROUNDS);
const MAP_NAMES: [&str; 6] = names(&MAP_MODES);
const EVENT_NAMES: [&str; 16] = names(&EVENT_TYPES);
const CAUSE_NAMES: [&str; 10] = names(&DAMAGE_CAUSES);
const DEATH_STYLE_NAMES: [&str; 1] = names(&DEATH_STYLES);

wire_fields!(
    /// `tankReader`'s fields.
    TANK_FIELDS, tank {
        POSITION_X = Field::new("position.x", TANK_POSITION),
        POSITION_Z = Field::new("position.z", TANK_POSITION),
        HEADING = Field::new("heading", TANK_HEADING),
        AIM = Field::new("aim", TANK_AIM),
        VELOCITY_X = Field::new("velocity.x", TANK_VELOCITY),
        VELOCITY_Z = Field::new("velocity.z", TANK_VELOCITY),
        DRIVE_X = Field::new("drive.x", TANK_DRIVE),
        DRIVE_Z = Field::new("drive.z", TANK_DRIVE),
        COOLDOWN = Field::new("cooldown", TIMER),
        RECOIL = Field::new("recoil", VALUE),
        POSITION_Y = Field::new("position.y", TANK_POSITION),
        VELOCITY_Y = Field::new("velocity.y", TANK_VELOCITY),
        LAST_COMBAT = Field::new("lastCombat", VALUE),
        SPEED = Field::new("speed", TIMER),
        MINE_COOLDOWN = Field::new("mineCooldown", TIMER),
        HP = Field::new("hp", VALUE),
        SHIELD = Field::new("shield", TIMER),
        SHIELD_POINTS = Field::new("shieldPoints", VALUE),
        PROTECTION = Field::new("protection", TIMER),
        LASER = Field::new("laser", TIMER),
        RESPAWN = Field::new("respawn", TIMER),
        RAPID = Field::new("rapid", TIMER),
        XP = Field::new("xp", VALUE),
        MAX_HP = Field::new("maxHp", VALUE),
        ALIVE = Field::new("alive", FLAG),
        LIFE = Field::new("life", COUNT),
        KILLS = Field::new("kills", COUNT),
        DEATHS = Field::new("deaths", COUNT),
        SELECTED_AMMO = Field::new("selectedAmmo", FieldKind::Choice(&WEAPON_NAMES)),
        AMMO_SPREAD = Field::new("ammo.spread", COUNT),
        AMMO_ROCKET = Field::new("ammo.rocket", COUNT),
        AMMO_RICOCHET = Field::new("ammo.ricochet", COUNT),
        AMMO_PIERCING = Field::new("ammo.piercing", COUNT),
        HUMAN = Field::new("human", FLAG),
        NAME = Field::new("name", FieldKind::Text(NAME_BYTES)),
        KIND = Field::new("kind", FieldKind::Choice(&VEHICLE_NAMES)),
        TEAM = Field::new("team", COUNT),
        BOT = Field::new("bot", FLAG),
    }
);

wire_fields!(
    /// `coverReader`'s fields; `hp` and `maxHp` are absent (null) for indestructible cover.
    COVER_FIELDS, cover {
        POSITION_X = Field::new("position.x", COVER_POSITION),
        POSITION_Y = Field::new("position.y", COVER_POSITION),
        POSITION_Z = Field::new("position.z", COVER_POSITION),
        ROTATION = Field::new("rotation", COVER_QUAT),
        HP = Field::nullable("hp", VALUE),
        ALIVE = Field::new("alive", FLAG),
        BROKEN = Field::new("broken", FieldKind::Blob(PART_SET_BYTES, part_set_json)),
        CRACKED = Field::new("cracked", FieldKind::Blob(PART_SET_BYTES, part_set_json)),
        X = Field::new("x", POSITION),
        Z = Field::new("z", POSITION),
        W = Field::new("w", POSITION),
        D = Field::new("d", POSITION),
        H = Field::new("h", POSITION),
        MAX_HP = Field::nullable("maxHp", VALUE),
        KIND = Field::new("kind", FieldKind::Choice(&COVER_NAMES)),
        DESTRUCTIBLE = Field::new("destructible", FLAG),
        COLOR = Field::new("color", COUNT),
        TIMBER_JOIN = Field::new("timberJoin", FieldKind::Blob(1, timber_join_json)),
        MOTION_ORIGIN_X = Field::new("motion.originX", POSITION),
        MOTION_ORIGIN_Z = Field::new("motion.originZ", POSITION),
        MOTION_W = Field::new("motion.w", POSITION),
        MOTION_D = Field::new("motion.d", POSITION),
        HOUSE_PLAN = Field::new("housePlan", FieldKind::Blob(HOUSE_PLAN_BYTES, house_plan_json)),
    }
);

wire_fields!(
    /// `fragmentReader`'s fields.
    FRAGMENT_FIELDS, fragment {
        POSITION_X = Field::new("position.x", FRAGMENT_POSITION),
        POSITION_Y = Field::new("position.y", FRAGMENT_POSITION),
        POSITION_Z = Field::new("position.z", FRAGMENT_POSITION),
        ROTATION = Field::new("rotation", FRAG_QUAT),
        LIFE = Field::new("life", TIMER),
        DAMPING = Field::new("damping", FieldKind::Choice(&DAMPING_NAMES)),
        PASSES_THROUGH = Field::new("passesThrough", FLAG),
        CREATED_AT = Field::new("createdAt", VALUE),
        EXPIRES_AT = Field::new("expiresAt", VALUE),
        SIZE = Field::new("size", POSITION),
        COLOR = Field::new("color", COUNT),
        SHAPE = Field::new("shape", FieldKind::Choice(&SHAPE_NAMES)),
        DIMENSIONS_X = Field::new("dimensions.x", POSITION),
        DIMENSIONS_Y = Field::new("dimensions.y", POSITION),
        DIMENSIONS_Z = Field::new("dimensions.z", POSITION),
        MATERIAL = Field::new("material", FieldKind::Choice(&MATERIAL_NAMES)),
        SOURCE_KIND = Field::new("sourceKind", FieldKind::Choice(&COVER_NAMES)),
        STRUCTURE_PARTS = Field::new(
            "structureParts",
            FieldKind::Blob(PART_SET_BYTES, part_set_json)
        ),
        WRECK = Field::new("wreck", FieldKind::Choice(&VEHICLE_NAMES)),
        PART = Field::new("part", FieldKind::Choice(&WRECK_NAMES)),
        TEAM = Field::new("team", COUNT),
        STRUCTURE_ID = Field::new("structureId", COUNT),
    }
);

wire_fields!(
    /// `mineReader`'s fields.
    MINE_FIELDS, mine {
        ARM = Field::new("arm", TIMER),
        LIFE = Field::new("life", TIMER),
        X = Field::new("x", POSITION),
        Z = Field::new("z", POSITION),
        OWNER = Field::new("owner", COUNT),
        OWNER_LIFE = Field::new("ownerLife", COUNT),
        DAMAGE = Field::new("damage", POSITION),
        TEAM = Field::new("team", COUNT),
    }
);

wire_fields!(
    /// `pickupReader`'s fields.
    PICKUP_FIELDS, pickup {
        COOLDOWN = Field::new("cooldown", TIMER),
        AVAILABLE = Field::new("available", FLAG),
        X = Field::new("x", POSITION),
        Z = Field::new("z", POSITION),
        KIND = Field::new("kind", FieldKind::Choice(&PICKUP_NAMES)),
        COOLDOWN_DURATION = Field::new("cooldownDuration", VALUE),
    }
);

wire_fields!(
    /// `matchReader`'s fields; `winner` is absent (null) until a team wins.
    MATCH_FIELDS, match_record {
        TIME = Field::new("time", TIMER),
        PHASE = Field::new("phase", FieldKind::Choice(&PHASE_NAMES)),
        SCORES = Field::new("scores", FieldKind::Blob(SCORES_BYTES, scores_json)),
        OVERTIME = Field::new("overtime", FLAG),
        ENDED_EARLY = Field::new("endedEarly", FLAG),
        WINNER = Field::nullable("winner", COUNT),
        ROUND = Field::new("round", COUNT),
    }
);

wire_fields!(
    /// The scene's `map` object.
    MAP_FIELDS, map {
        THEME = Field::new("theme", FieldKind::Choice(&MAP_NAMES)),
        FLOOR = Field::new("floor", FieldKind::Choice(&GROUND_NAMES)),
        OUTER_FLOOR = Field::new("outerFloor", FieldKind::Choice(&GROUND_NAMES)),
        OUTER_FLOOR_EXTENT = Field::new("outerFloorExtent", POSITION),
        SCALE = Field::new("scale", POSITION),
    }
);

wire_fields!(
    /// `eventReader`'s fields.
    EVENT_FIELDS, event {
        TYPE = Field::new("type", FieldKind::Choice(&EVENT_NAMES)),
        X = Field::new("x", POSITION),
        Z = Field::new("z", POSITION),
        ID = Field::new("id", COUNT),
        OWNER = Field::new("owner", COUNT),
        OWNER_LIFE = Field::new("ownerLife", COUNT),
        WEAPON = Field::new("weapon", FieldKind::Choice(&WEAPON_NAMES)),
        TEAM = Field::new("team", COUNT),
        SIZE = Field::new("size", POSITION),
        LABEL = Field::new("label", FieldKind::Text(LABEL_BYTES)),
        COLOR = Field::new("color", COUNT),
        FROM_X = Field::new("from.x", POSITION),
        FROM_Y = Field::new("from.y", POSITION),
        FROM_Z = Field::new("from.z", POSITION),
        DEATH_STYLE = Field::new("deathStyle", FieldKind::Choice(&DEATH_STYLE_NAMES)),
        MATERIAL = Field::new("material", FieldKind::Choice(&MATERIAL_NAMES)),
        FORCE = Field::new("force", POSITION),
        COVER_KIND = Field::new("coverKind", FieldKind::Choice(&COVER_NAMES)),
        HEIGHT = Field::new("height", POSITION),
        DAMAGE_CAUSE = Field::new("damageSource.cause", FieldKind::Choice(&CAUSE_NAMES)),
        DAMAGE_ORIGIN_X = Field::new("damageSource.origin.x", POSITION),
        DAMAGE_ORIGIN_Z = Field::new("damageSource.origin.z", POSITION),
    }
);

/// Each entity kind's field table, by kind index.
pub const ENTITY_FIELDS: [&[Field]; 5] = [
    TANK_FIELDS,
    COVER_FIELDS,
    FRAGMENT_FIELDS,
    MINE_FIELDS,
    PICKUP_FIELDS,
];

// ---------------------------------------------------------------------------------------
// Nested structures, sent whole as blobs.
// ---------------------------------------------------------------------------------------

/// A name table's value at the index read from `reader`.
pub(crate) fn read_index<T: Copy>(
    reader: &mut WireReader<'_>,
    table: &[(&str, T)],
) -> ReadResult<T> {
    index_below(reader.varint()?, table.len())
        .map(|index| table[index].1)
        .ok_or_else(|| "Invalid choice".into())
}

fn finished<T>(reader: &WireReader<'_>, value: T) -> ReadResult<T> {
    if reader.is_empty() {
        Ok(value)
    } else {
        Err("Invalid list".into())
    }
}

fn write_part_set(out: &mut Vec<u8>, set: &PartSet) {
    for word in set.0 {
        put_varint(out, word);
    }
}

fn read_part_set(bytes: &[u8]) -> ReadResult<PartSet> {
    let mut reader = WireReader::new(bytes);
    let mut set = PartSet::EMPTY;
    for word in &mut set.0 {
        *word = reader.varint()?;
    }
    finished(&reader, set)
}

fn part_set_json(bytes: &[u8]) -> ReadResult<Value> {
    let set = read_part_set(bytes)?;
    Ok(Value::Array(set.iter().map(|index| json!(index)).collect()))
}

const OPEN_MIN: u8 = 1;
const OPEN_MAX: u8 = 2;
const POST: u8 = 4;

fn read_timber_join(bytes: &[u8]) -> ReadResult<TimberJoin> {
    match bytes {
        [bits] if bits & !(OPEN_MIN | OPEN_MAX | POST) == 0 => Ok(TimberJoin {
            open_min: bits & OPEN_MIN != 0,
            open_max: bits & OPEN_MAX != 0,
            post: bits & POST != 0,
        }),
        _ => Err("Expected object".into()),
    }
}

/// A house plan travels as its type, its front's quarter turns, its garage side and the
/// degrees it turns past them.
const HOUSE_PLAN_BYTES: usize = 4;

fn read_house_plan(bytes: &[u8]) -> ReadResult<HousePlan> {
    let garage = match bytes.get(2) {
        Some(0) => GarageSide::Left,
        Some(1) => GarageSide::Right,
        _ => return Err("Expected a garage side".into()),
    };
    Ok(HousePlan {
        style: bytes[0],
        street: bytes[1] as i8,
        angle: bytes[3] as i8,
        garage,
    })
}

fn house_plan_json(bytes: &[u8]) -> ReadResult<Value> {
    serde_json::to_value(read_house_plan(bytes)?).map_err(|e| e.to_string())
}

/// Only set ends travel, as the JSON protocol sent them; a missing end reads as closed.
fn timber_join_json(bytes: &[u8]) -> ReadResult<Value> {
    let join = read_timber_join(bytes)?;
    let mut object = serde_json::Map::new();
    for (key, set) in [
        ("openMin", join.open_min),
        ("openMax", join.open_max),
        ("post", join.post),
    ] {
        if set {
            object.insert(key.into(), Value::Bool(true));
        }
    }
    Ok(Value::Object(object))
}


fn read_scores(bytes: &[u8]) -> ReadResult<[u32; 2]> {
    let mut reader = WireReader::new(bytes);
    let scores = [reader.varint32()?, reader.varint32()?];
    finished(&reader, scores)
}

fn scores_json(bytes: &[u8]) -> ReadResult<Value> {
    Ok(json!(read_scores(bytes)?))
}

// ---------------------------------------------------------------------------------------
// Host side: wire records written from the simulation.
// ---------------------------------------------------------------------------------------

fn set_point(record: &mut WireRecord, first: usize, point: Point3) {
    set_point_scaled(record, first, point, POSITION_SCALE);
}

fn set_point_scaled(record: &mut WireRecord, first: usize, point: Point3, scale: f64) {
    record.set_fixed(first, point.x, scale);
    record.set_fixed(first + 1, point.y, scale);
    record.set_fixed(first + 2, point.z, scale);
}

fn set_rotation(record: &mut WireRecord, field: usize, rotation: Quat4, scale: i64) {
    record.set_number(field, pack_quat_s3_scaled(rotation, scale));
}

fn set_optional(record: &mut WireRecord, field: usize, value: Option<f64>, scale: f64) {
    if let Some(value) = value {
        record.set_fixed(field, value, scale);
    }
}

fn set_choice<T: PartialEq + Copy>(
    record: &mut WireRecord,
    field: usize,
    table: &[(&'static str, T)],
    value: Option<T>,
) {
    if let Some(value) = value {
        record.set_number(field, index_of(table, value) as i64);
    }
}

fn write_tank(record: &mut WireRecord, simulation: &Simulation, tank: &Tank) {
    use tank::*;
    record.reset(tank.id, TANK_FIELDS.len());
    let position = simulation.tank_position(tank);
    record.set_fixed(POSITION_X, position.x, TANK_POSITION_SCALE);
    record.set_fixed(POSITION_Y, position.y, TANK_POSITION_SCALE);
    record.set_fixed(POSITION_Z, position.z, TANK_POSITION_SCALE);
    let velocity = simulation.tank_velocity(tank);
    record.set_fixed(VELOCITY_X, velocity.x, TANK_VELOCITY_SCALE);
    record.set_fixed(VELOCITY_Y, velocity.y, TANK_VELOCITY_SCALE);
    record.set_fixed(VELOCITY_Z, velocity.z, TANK_VELOCITY_SCALE);
    record.set_number(HEADING, pack_angle(tank.heading, TANK_HEADING_STEPS));
    record.set_number(AIM, pack_angle(tank.aim, TANK_AIM_STEPS));
    // The held move input, for client prediction to drive this tank with.
    let (move_x, move_z) = if tank.alive {
        (tank.command.move_x, tank.command.move_z)
    } else {
        (0.0, 0.0)
    };
    record.set_fixed(DRIVE_X, move_x, TANK_DRIVE_SCALE);
    record.set_fixed(DRIVE_Z, move_z, TANK_DRIVE_SCALE);
    // This scene is shared by every seat. Only fill bots have no driver to
    // display a HUD for. Pilots and players with a stand-in keep a human seat.
    // Stable defaults avoid sending deltas while keeping the same wire schema.
    let driver_only = |value| if tank.human { value } else { 0.0 };
    for (field, value) in [
        (RECOIL, tank.recoil),
        (LAST_COMBAT, driver_only(tank.last_combat)),
        (HP, tank.hp),
        (SHIELD_POINTS, tank.shield_points),
        (XP, tank.xp),
        (MAX_HP, simulation.max_health(tank)),
    ] {
        record.set_fixed(field, value, VALUE_SCALE);
    }
    for (field, value) in [
        (COOLDOWN, driver_only(tank.cooldown)),
        (SPEED, tank.speed),
        (MINE_COOLDOWN, driver_only(tank.mine_cooldown)),
        (SHIELD, tank.shield),
        (PROTECTION, tank.protection),
        (LASER, tank.laser),
        (RESPAWN, driver_only(tank.respawn)),
        (RAPID, driver_only(tank.rapid)),
    ] {
        record.set_fixed(field, value, TIMER_SCALE);
    }
    record.set_flag(ALIVE, tank.alive);
    record.set_count(LIFE, u64::from(tank.life));
    record.set_count(KILLS, u64::from(tank.kills));
    record.set_count(DEATHS, u64::from(tank.deaths));
    // The Humvee's fixed TOW launcher remains part of its public loadout.
    let selected = if tank.human || tank.selected_ammo == Weapon::Tow {
        tank.selected_ammo
    } else {
        Weapon::Standard
    };
    let ammo = if tank.human {
        tank.ammo
    } else {
        AmmoInventory::default()
    };
    set_choice(record, SELECTED_AMMO, &WEAPONS, Some(selected));
    // Ammunition counts are whole rounds.
    record.set_count(AMMO_SPREAD, ammo.spread as u64);
    record.set_count(AMMO_ROCKET, ammo.rocket as u64);
    record.set_count(AMMO_RICOCHET, ammo.ricochet as u64);
    record.set_count(AMMO_PIERCING, ammo.piercing as u64);
    record.set_flag(HUMAN, tank.human);
    record.set_text(NAME, &tank.name);
    set_choice(record, KIND, &VEHICLE_KINDS, Some(tank.kind));
    record.set_count(TEAM, tank.team.index() as u64);
    record.set_flag(BOT, tank.bot);
}

/// Everything a cover's wire record is written from, read from the simulation. The record
/// is a function of these alone ([`write_cover`] sees nothing else), so a scene skips
/// rewriting and re-diffing a cover whose inputs are those it last wrote: most cover
/// stands still all round.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct CoverInputs {
    id: u32,
    position: Point3,
    rotation: Quat4,
    hp: f64,
    max_hp: f64,
    alive: bool,
    gone: Option<PartSet>,
    cracked: Option<PartSet>,
    x: f64,
    z: f64,
    w: f64,
    h: f64,
    d: f64,
    kind: CoverKind,
    destructible: bool,
    color: u32,
    timber_join: Option<TimberJoin>,
    house_plan: Option<HousePlan>,
    motion: Option<CoverMotion>,
}

impl CoverInputs {
    fn read(simulation: &Simulation, cover: &Cover) -> Self {
        let (position, rotation) = if simulation.world.bodies.contains(cover.body) {
            (
                simulation.body_translation(cover.body),
                simulation.body_rotation(cover.body),
            )
        } else {
            (Point3::new(cover.x, 0.0, cover.z), Quat4::IDENTITY)
        };
        Self {
            id: cover.id,
            position,
            rotation,
            hp: cover.hp,
            max_hp: cover.max_hp,
            alive: cover.alive,
            gone: cover.structure.as_ref().map(|state| state.gone),
            cracked: cover.structure.as_ref().map(|state| state.cracked()),
            x: cover.x,
            z: cover.z,
            w: cover.w,
            h: cover.h,
            d: cover.d,
            kind: cover.kind,
            destructible: cover.destructible,
            color: cover.color,
            timber_join: cover.timber_join,
            house_plan: cover.house_plan,
            motion: cover.motion,
        }
    }
}

fn write_cover(record: &mut WireRecord, cover: &CoverInputs) {
    use cover::*;
    record.reset(cover.id, COVER_FIELDS.len());
    set_point_scaled(record, POSITION_X, cover.position, COVER_POSITION_SCALE);
    set_rotation(record, ROTATION, cover.rotation, QUAT_S3_SCALE);
    // Indestructible cover has infinite health, which travels as null.
    set_optional(
        record,
        HP,
        Some(cover.hp).filter(|hp| hp.is_finite()),
        VALUE_SCALE,
    );
    set_optional(
        record,
        MAX_HP,
        Some(cover.max_hp).filter(|hp| hp.is_finite()),
        VALUE_SCALE,
    );
    record.set_flag(ALIVE, cover.alive);
    match cover.gone {
        Some(gone) if !gone.is_empty() => {
            record.set_blob(BROKEN, |out| write_part_set(out, &gone));
        }
        _ => record.clear(BROKEN),
    }
    match cover.cracked {
        Some(cracked) if !cracked.is_empty() => {
            record.set_blob(CRACKED, |out| write_part_set(out, &cracked));
        }
        _ => record.clear(CRACKED),
    }
    for (field, value) in [
        (X, cover.x),
        (Z, cover.z),
        (W, cover.w),
        (H, cover.h),
        (D, cover.d),
    ] {
        record.set_fixed(field, value, POSITION_SCALE);
    }
    set_choice(record, KIND, &COVER_KINDS, Some(cover.kind));
    record.set_flag(DESTRUCTIBLE, cover.destructible);
    record.set_count(COLOR, u64::from(cover.color));
    match cover.timber_join {
        Some(join) => record.set_blob(TIMBER_JOIN, |out| {
            out.push(
                (u8::from(join.open_min) * OPEN_MIN)
                    | (u8::from(join.open_max) * OPEN_MAX)
                    | (u8::from(join.post) * POST),
            );
        }),
        None => record.clear(TIMBER_JOIN),
    }
    match cover.house_plan {
        Some(plan) => record.set_blob(HOUSE_PLAN, |out| {
            out.extend([
                plan.style,
                plan.street as u8,
                u8::from(plan.garage == GarageSide::Right),
                plan.angle as u8,
            ]);
        }),
        None => record.clear(HOUSE_PLAN),
    }
    if let Some(motion) = cover.motion {
        record.set_fixed(MOTION_ORIGIN_X, motion.origin_x, POSITION_SCALE);
        record.set_fixed(MOTION_ORIGIN_Z, motion.origin_z, POSITION_SCALE);
        record.set_fixed(MOTION_W, motion.w, POSITION_SCALE);
        record.set_fixed(MOTION_D, motion.d, POSITION_SCALE);
    }
}

/// Everything a fragment's wire record is written from, read from the simulation. Like
/// [`CoverInputs`], the record is a function of these alone ([`write_fragment`] sees
/// nothing else), so a scene skips rewriting and re-diffing a fragment that reads as it
/// last wrote: most debris lies settled, its replicated life held at the cap.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct FragmentInputs {
    id: u32,
    position: Point3,
    rotation: Quat4,
    /// The life it travels with ([`replicated_life`]), not the simulation's.
    life: f64,
    size: f64,
    color: u32,
    shape: Option<FragmentShape>,
    dimensions: Option<Point3>,
    material: Option<DebrisMaterial>,
    source_kind: Option<CoverKind>,
    /// A structure's fallen parts: the parts, the structure's cover id and the damping.
    structure: Option<(PartSet, u32, Damping)>,
    passes_through: bool,
    created_at: Option<f64>,
    expires_at: Option<f64>,
    wreck: Option<VehicleKind>,
    part: Option<WreckPart>,
    team: Option<Team>,
}

impl FragmentInputs {
    fn read(simulation: &Simulation, fragment: &Fragment) -> Self {
        Self {
            id: fragment.id,
            position: simulation.body_translation(fragment.body),
            rotation: simulation.body_rotation(fragment.body),
            life: replicated_life(fragment.life, fragment.wreck.is_some()),
            size: fragment.size,
            color: fragment.color,
            shape: fragment.shape,
            dimensions: fragment.dimensions,
            material: fragment.material,
            source_kind: fragment.source_kind,
            structure: fragment.structure.map(|debris| {
                (
                    debris.parts,
                    simulation.covers[debris.cover].id,
                    debris.damping,
                )
            }),
            passes_through: fragment.structure.is_some()
                && passes_through(&simulation.world, fragment.body),
            created_at: fragment.created_at,
            expires_at: fragment.expires_at,
            wreck: fragment.wreck,
            part: fragment.part,
            team: fragment.team,
        }
    }
}

fn write_fragment(record: &mut WireRecord, fragment: &FragmentInputs) {
    use fragment::*;
    record.reset(fragment.id, FRAGMENT_FIELDS.len());
    set_point_scaled(record, POSITION_X, fragment.position, FRAGMENT_POSITION_SCALE);
    set_rotation(record, ROTATION, fragment.rotation, FRAG_QUAT_S3_SCALE);
    record.set_fixed(LIFE, fragment.life, TIMER_SCALE);
    record.set_fixed(SIZE, fragment.size, POSITION_SCALE);
    record.set_count(COLOR, u64::from(fragment.color));
    set_choice(record, SHAPE, &FRAGMENT_SHAPES, fragment.shape);
    if let Some(dimensions) = fragment.dimensions {
        set_point(record, DIMENSIONS_X, dimensions);
    }
    set_choice(record, MATERIAL, &MATERIALS, fragment.material);
    set_choice(record, SOURCE_KIND, &COVER_KINDS, fragment.source_kind);
    match &fragment.structure {
        Some((parts, cover_id, _)) => {
            record.set_blob(STRUCTURE_PARTS, |out| write_part_set(out, parts));
            record.set_count(STRUCTURE_ID, u64::from(*cover_id));
        }
        None => record.clear(STRUCTURE_PARTS),
    }
    set_choice(
        record,
        DAMPING,
        &DAMPINGS,
        fragment.structure.map(|(_, _, damping)| damping),
    );
    // Sent only while it passes through: absent is the usual case.
    if fragment.passes_through {
        record.set_flag(PASSES_THROUGH, true);
    }
    set_optional(record, CREATED_AT, fragment.created_at, VALUE_SCALE);
    set_optional(record, EXPIRES_AT, fragment.expires_at, VALUE_SCALE);
    set_choice(record, WRECK, &VEHICLE_KINDS, fragment.wreck);
    set_choice(record, PART, &WRECK_PARTS, fragment.part);
    if let Some(team) = fragment.team {
        record.set_count(TEAM, team.index() as u64);
    }
}

fn write_mine(record: &mut WireRecord, mine: &Mine) {
    use mine::*;
    record.reset(mine.id, MINE_FIELDS.len());
    record.set_fixed(ARM, mine.arm, TIMER_SCALE);
    record.set_fixed(LIFE, mine.life, TIMER_SCALE);
    record.set_fixed(X, mine.x, POSITION_SCALE);
    record.set_fixed(Z, mine.z, POSITION_SCALE);
    record.set_count(OWNER, u64::from(mine.owner));
    if let Some(life) = mine.owner_life {
        record.set_count(OWNER_LIFE, u64::from(life));
    }
    set_optional(record, DAMAGE, mine.damage, POSITION_SCALE);
    record.set_count(TEAM, mine.team.index() as u64);
}

fn write_pickup(record: &mut WireRecord, pickup: &Pickup) {
    use pickup::*;
    record.reset(pickup.id, PICKUP_FIELDS.len());
    record.set_fixed(COOLDOWN, pickup.cooldown, TIMER_SCALE);
    record.set_flag(AVAILABLE, pickup.available);
    record.set_fixed(X, pickup.x, POSITION_SCALE);
    record.set_fixed(Z, pickup.z, POSITION_SCALE);
    set_choice(record, KIND, &PICKUP_KINDS, Some(pickup.kind));
    record.set_fixed(COOLDOWN_DURATION, pickup.cooldown_duration, VALUE_SCALE);
}

fn write_match(record: &mut WireRecord, state: &Match) {
    use match_record::*;
    record.reset(0, MATCH_FIELDS.len());
    record.set_fixed(TIME, state.time, TIMER_SCALE);
    set_choice(record, PHASE, &MATCH_PHASES, Some(state.phase));
    record.set_blob(SCORES, |out| {
        put_varint(out, u64::from(state.scores[0]));
        put_varint(out, u64::from(state.scores[1]));
    });
    record.set_flag(OVERTIME, state.overtime);
    if let Some(early) = state.ended_early {
        record.set_flag(ENDED_EARLY, early);
    }
    if let Some(team) = state.winner {
        record.set_count(WINNER, team.index() as u64);
    }
    record.set_count(ROUND, u64::from(state.round));
}

fn write_map(record: &mut WireRecord, simulation: &Simulation) {
    use map::*;
    record.reset(0, MAP_FIELDS.len());
    let theme = MAP_MODES
        .iter()
        .position(|(name, _)| *name == simulation.map_theme())
        .expect("every map theme is a map mode");
    record.set_number(THEME, theme as i64);
    set_choice(record, FLOOR, &GROUNDS, simulation.map_floor());
    set_choice(record, OUTER_FLOOR, &GROUNDS, simulation.map_outer_floor());
    set_optional(
        record,
        OUTER_FLOOR_EXTENT,
        simulation.map_outer_floor_extent(),
        POSITION_SCALE,
    );
    set_optional(
        record,
        SCALE,
        Some(simulation.map_scale()).filter(|scale| *scale != 1.0),
        POSITION_SCALE,
    );
}

/// A simulation event as the wire sends it, rounded by field.
pub fn write_event(record: &mut WireRecord, event: &SimEvent) {
    use event::*;
    record.reset(0, EVENT_FIELDS.len());
    set_choice(record, TYPE, &EVENT_TYPES, Some(event.kind));
    record.set_fixed(X, event.x, POSITION_SCALE);
    record.set_fixed(Z, event.z, POSITION_SCALE);
    for (field, value) in [
        (ID, event.id),
        (OWNER, event.owner),
        (OWNER_LIFE, event.owner_life),
        (COLOR, event.color),
    ] {
        if let Some(value) = value {
            record.set_count(field, u64::from(value));
        }
    }
    set_choice(record, WEAPON, &WEAPONS, event.weapon);
    if let Some(team) = event.team {
        record.set_count(TEAM, team.index() as u64);
    }
    set_optional(record, SIZE, event.size, POSITION_SCALE);
    match &event.label {
        Some(label) => record.set_text(LABEL, label),
        None => record.clear(LABEL),
    }
    if let Some(from) = event.from {
        set_point(record, FROM_X, from);
    }
    set_choice(record, DEATH_STYLE, &DEATH_STYLES, event.death_style);
    set_choice(record, MATERIAL, &MATERIALS, event.material);
    set_optional(record, FORCE, event.force, POSITION_SCALE);
    set_choice(record, COVER_KIND, &COVER_KINDS, event.cover_kind);
    set_optional(record, HEIGHT, event.height, POSITION_SCALE);
    if let Some(source) = event.damage_source {
        set_choice(record, DAMAGE_CAUSE, &DAMAGE_CAUSES, Some(source.cause));
        record.set_fixed(DAMAGE_ORIGIN_X, source.origin.x, POSITION_SCALE);
        record.set_fixed(DAMAGE_ORIGIN_Z, source.origin.z, POSITION_SCALE);
    }
}

/// A captured scene: every entity's wire record by kind in simulation order, the match
/// and the map. Captures reuse the records' buffers.
#[derive(Clone, Debug, Default)]
pub struct Scene {
    pub entities: [Vec<WireRecord>; 5],
    pub elapsed: f64,
    pub match_record: WireRecord,
    pub map: WireRecord,
    /// What each of the first cover records was last written from, by position: a
    /// capture leaves a record whose cover reads the same alone, and the stream's diff
    /// skips one that matches the previous scene's. Valid only while
    /// [`capture_from`](Self::capture_from) alone writes the cover records: a scene filled
    /// otherwise starts without it (`Scene::default()`, [`MirrorScene::to_scene`]).
    cover_inputs: Vec<CoverInputs>,
    /// The same for the fragment records. Fragments come and go, so a record's place can
    /// hold another fragment's inputs; the id they carry tells them apart.
    fragment_inputs: Vec<FragmentInputs>,
}

/// Writes one kind's records from `sources` in order, rewriting only those whose inputs
/// differ from what `inputs` says their place was last written from.
fn capture_records<S, I: Copy + PartialEq + std::fmt::Debug>(
    records: &mut Vec<WireRecord>,
    inputs: &mut Vec<I>,
    sources: &[S],
    read: impl Fn(&S) -> I,
    write: fn(&mut WireRecord, &I),
) {
    inputs.truncate(sources.len());
    records.resize_with(sources.len(), WireRecord::default);
    for (index, (record, source)) in records.iter_mut().zip(sources).enumerate() {
        let next = read(source);
        match inputs.get_mut(index) {
            Some(held) if *held == next => {
                #[cfg(debug_assertions)]
                {
                    let mut written = WireRecord::default();
                    write(&mut written, &next);
                    debug_assert_eq!(*record, written, "a kept record is current");
                }
            }
            Some(held) => {
                write(record, &next);
                *held = next;
            }
            None => {
                write(record, &next);
                inputs.push(next);
            }
        }
    }
}

/// Scenes are equal when their records are: `Scene::cover_inputs` and
/// `Scene::fragment_inputs` only remember how they were written.
impl PartialEq for Scene {
    fn eq(&self, other: &Self) -> bool {
        self.entities == other.entities
            && self.elapsed == other.elapsed
            && self.match_record == other.match_record
            && self.map == other.map
    }
}

impl Scene {
    /// Reads the simulation's entities (`captureScene`).
    pub fn capture(simulation: &Simulation) -> Scene {
        let mut scene = Scene::default();
        scene.capture_from(simulation);
        scene
    }

    /// Overwrites this scene with the simulation's current state, reusing allocations.
    pub fn capture_from(&mut self, simulation: &Simulation) {
        let [tanks, covers, fragments, mines, pickups] = &mut self.entities;
        fill_each(tanks, &simulation.tanks, |record, tank| {
            write_tank(record, simulation, tank)
        });
        capture_records(
            covers,
            &mut self.cover_inputs,
            &simulation.covers,
            |cover| CoverInputs::read(simulation, cover),
            write_cover,
        );
        capture_records(
            fragments,
            &mut self.fragment_inputs,
            &simulation.fragments,
            |fragment| FragmentInputs::read(simulation, fragment),
            write_fragment,
        );
        fill_each(mines, &simulation.mines, write_mine);
        fill_each(pickups, &simulation.pickups, write_pickup);
        self.elapsed = json::position(simulation.elapsed);
        write_match(&mut self.match_record, &simulation.match_state);
        write_map(&mut self.map, simulation);
    }

    /// Whether the cover record at `at` was written from the same inputs as `previous`'s
    /// at `at`, so the two are equal.
    pub(crate) fn same_cover(&self, previous: &Scene, at: usize) -> bool {
        matches!(
            (self.cover_inputs.get(at), previous.cover_inputs.get(at)),
            (Some(next), Some(held)) if next == held
        )
    }

    /// Whether the fragment record at `at` was written from the same inputs as
    /// `previous`'s at `held`, so the two are equal. The inputs carry the id, so a place
    /// that came to hold another fragment never matches.
    pub(crate) fn same_fragment(&self, previous: &Scene, at: usize, held: usize) -> bool {
        matches!(
            (self.fragment_inputs.get(at), previous.fragment_inputs.get(held)),
            (Some(next), Some(before)) if next == before
        )
    }

    /// The scene as a baseline sends it: elapsed time, the match and the map, then each
    /// kind's record count and records (the id as a difference from the previous one's).
    pub fn write(&self, out: &mut Vec<u8>) {
        put_signed(out, thousandths(self.elapsed));
        write_record(MATCH_FIELDS, &self.match_record, out);
        write_record(MAP_FIELDS, &self.map, out);
        for (kind, records) in self.entities.iter().enumerate() {
            put_varint(out, records.len() as u64);
            let mut previous = 0;
            for record in records {
                put_signed(out, i64::from(record.id) - previous);
                previous = i64::from(record.id);
                write_record(ENTITY_FIELDS[kind], record, out);
            }
        }
    }

    /// The scene in the JSON protocol's shape, for tests and tools.
    pub fn to_json(&self) -> Value {
        let mut entities = serde_json::Map::new();
        for (kind, records) in self.entities.iter().enumerate() {
            let list = records
                .iter()
                .map(|record| super::wire_view::record_json(ENTITY_FIELDS[kind], record, true))
                .collect::<ReadResult<Vec<_>>>()
                .expect("captured records are valid");
            entities.insert(ENTITY_TYPES[kind].into(), Value::Array(list));
        }
        json!({
            "entities": entities,
            "elapsed": json_number(self.elapsed),
            "match": super::wire_view::record_json(MATCH_FIELDS, &self.match_record, false)
                .expect("valid match"),
            "map": super::wire_view::record_json(MAP_FIELDS, &self.map, false)
                .expect("valid map"),
        })
    }
}

/// A whole record, every present field; an empty record still writes its empty mask.
pub fn write_record(fields: &[Field], record: &WireRecord, out: &mut Vec<u8>) {
    if !write_changes(fields, None, record, out) {
        put_varint(out, 0);
    }
}

// ---------------------------------------------------------------------------------------
// Client side: readers and projection.
// ---------------------------------------------------------------------------------------

/// Typed reads of one record's fields, with errors that name the field.
struct Fields<'a> {
    table: &'static [Field],
    record: &'a WireRecord,
}

impl<'a> Fields<'a> {
    fn new(table: &'static [Field], record: &'a WireRecord) -> Self {
        Self { table, record }
    }

    fn error<T>(&self, field: usize, message: &str) -> ReadResult<T> {
        Err(format!("{}: {message}", self.table[field].name))
    }

    /// `value`, or `message` for `field` when it is missing.
    fn required<T>(&self, field: usize, value: Option<T>, message: &str) -> ReadResult<T> {
        value.map_or_else(|| self.error(field, message), Ok)
    }

    fn number(&self, field: usize) -> Option<i64> {
        self.record.slots.get(field).and_then(Slot::number)
    }

    fn opt_fixed(&self, field: usize) -> ReadResult<Option<f64>> {
        let FieldKind::Fixed(scale) = self.table[field].kind else {
            unreachable!("not a fixed-point field");
        };
        match self.number(field) {
            None => Ok(None),
            Some(units) => {
                let value = units as f64 / scale;
                if value.abs() <= NUMBER_BOUND {
                    Ok(Some(value))
                } else {
                    self.error(field, "Invalid number")
                }
            }
        }
    }

    fn fixed(&self, field: usize) -> ReadResult<f64> {
        self.required(field, self.opt_fixed(field)?, "Invalid number")
    }

    fn angle(&self, field: usize) -> ReadResult<f64> {
        let FieldKind::Angle(steps) = self.table[field].kind else {
            unreachable!("not an angle field");
        };
        match self.number(field) {
            Some(value) if value >= 0 && value < i64::from(steps) => {
                Ok(unpack_angle(value, steps))
            }
            _ => self.error(field, "Invalid number"),
        }
    }

    fn rotation(&self, field: usize) -> ReadResult<Quat4> {
        let FieldKind::QuatS3(scale) = self.table[field].kind else {
            unreachable!("rotation reads a QuatS3 field");
        };
        match self.number(field) {
            Some(packed) => unpack_quat_s3_scaled(packed, scale),
            None => Err("Invalid rotation".into()),
        }
    }

    fn opt_count32(&self, field: usize) -> ReadResult<Option<u32>> {
        self.number(field)
            .map(|value| self.required(field, u32::try_from(value).ok(), "Invalid number"))
            .transpose()
    }

    fn count32(&self, field: usize) -> ReadResult<u32> {
        self.required(field, self.opt_count32(field)?, "Invalid number")
    }

    fn count(&self, field: usize) -> ReadResult<f64> {
        let value = self.number(field).map(|value| value as f64);
        self.required(field, value, "Invalid number")
    }

    fn opt_flag(&self, field: usize) -> Option<bool> {
        self.number(field).map(|value| value != 0)
    }

    fn flag(&self, field: usize) -> ReadResult<bool> {
        self.required(field, self.opt_flag(field), "Invalid boolean")
    }

    fn opt_choice<T: Copy>(&self, field: usize, table: &[(&str, T)]) -> ReadResult<Option<T>> {
        self.number(field)
            .map(|index| {
                let value = index_below(index, table.len()).map(|index| table[index].1);
                self.required(field, value, "Invalid choice")
            })
            .transpose()
    }

    fn choice<T: Copy>(&self, field: usize, table: &[(&str, T)]) -> ReadResult<T> {
        self.required(field, self.opt_choice(field, table)?, "Invalid choice")
    }

    /// `team`: 0 or 1.
    fn opt_team(&self, field: usize) -> ReadResult<Option<Team>> {
        match self.number(field) {
            None => Ok(None),
            Some(0) => Ok(Some(Team::Blue)),
            Some(1) => Ok(Some(Team::Red)),
            Some(_) => self.error(field, "Invalid choice"),
        }
    }

    fn team(&self, field: usize) -> ReadResult<Team> {
        self.required(field, self.opt_team(field)?, "Invalid choice")
    }

    /// Text of at most `max` UTF-16 units.
    fn opt_text(&self, field: usize, max: usize) -> ReadResult<Option<String>> {
        match self.record.slots.get(field) {
            Some(Slot::Text(text)) if text_length(text) <= max => Ok(Some(text.clone())),
            Some(Slot::Absent) | None => Ok(None),
            Some(_) => self.error(field, "Invalid text"),
        }
    }

    /// Required text of at most `max` UTF-16 units, copied into `buffer`.
    fn text_into(&self, field: usize, max: usize, mut buffer: String) -> ReadResult<String> {
        match self.record.slots.get(field) {
            Some(Slot::Text(text)) if text_length(text) <= max => {
                buffer.clear();
                buffer.push_str(text);
                Ok(buffer)
            }
            _ => self.error(field, "Invalid text"),
        }
    }

    fn blob(&self, field: usize) -> Option<&'a [u8]> {
        match self.record.slots.get(field) {
            Some(Slot::Blob(bytes)) => Some(bytes),
            _ => None,
        }
    }

    fn opt_point(&self, first: usize) -> ReadResult<Option<Point3>> {
        let [x, y, z] = [
            self.opt_fixed(first)?,
            self.opt_fixed(first + 1)?,
            self.opt_fixed(first + 2)?,
        ];
        match (x, y, z) {
            (Some(x), Some(y), Some(z)) => Ok(Some(Point3::new(x, y, z))),
            (None, None, None) => Ok(None),
            _ => self.error(first, "Expected object"),
        }
    }

    fn point(&self, first: usize) -> ReadResult<Point3> {
        self.required(first, self.opt_point(first)?, "Expected object")
    }
}

/// `tankReader`, projected with `previous` at its position.
pub fn read_tank(record: &WireRecord) -> ReadResult<RenderTank> {
    read_tank_reusing(record, None)
}

/// [`read_tank`], keeping the name buffer of `spare`, a value the mirror no longer needs.
pub(crate) fn read_tank_reusing(
    record: &WireRecord,
    spare: Option<RenderTank>,
) -> ReadResult<RenderTank> {
    use tank::*;
    let fields = Fields::new(TANK_FIELDS, record);
    // The tank table splits position across non-adjacent fields.
    let position = Point3::new(
        fields.fixed(POSITION_X)?,
        fields.fixed(POSITION_Y)?,
        fields.fixed(POSITION_Z)?,
    );
    Ok(RenderTank {
        id: record.id,
        life: fields.count32(LIFE)?,
        name: fields.text_into(NAME, 64, spare.map(|tank| tank.name).unwrap_or_default())?,
        kind: fields.choice(KIND, &VEHICLE_KINDS)?,
        team: fields.team(TEAM)?,
        human: fields.flag(HUMAN)?,
        bot: fields.flag(BOT)?,
        alive: fields.flag(ALIVE)?,
        position,
        velocity: Point3::new(
            fields.fixed(VELOCITY_X)?,
            fields.fixed(VELOCITY_Y)?,
            fields.fixed(VELOCITY_Z)?,
        ),
        drive: Vec2::new(fields.fixed(DRIVE_X)?, fields.fixed(DRIVE_Z)?),
        heading: fields.angle(HEADING)?,
        aim: fields.angle(AIM)?,
        hp: fields.fixed(HP)?,
        max_hp: fields.fixed(MAX_HP)?,
        xp: fields.fixed(XP)?,
        shield: fields.fixed(SHIELD)?,
        shield_points: fields.fixed(SHIELD_POINTS)?,
        protection: fields.fixed(PROTECTION)?,
        laser: fields.fixed(LASER)?,
        recoil: fields.fixed(RECOIL)?,
        cooldown: fields.fixed(COOLDOWN)?,
        mine_cooldown: fields.fixed(MINE_COOLDOWN)?,
        respawn: fields.fixed(RESPAWN)?,
        rapid: fields.fixed(RAPID)?,
        speed: fields.fixed(SPEED)?,
        selected_ammo: fields.choice(SELECTED_AMMO, &WEAPONS)?,
        ammo: AmmoInventory {
            spread: fields.count(AMMO_SPREAD)?,
            rocket: fields.count(AMMO_ROCKET)?,
            ricochet: fields.count(AMMO_RICOCHET)?,
            piercing: fields.count(AMMO_PIERCING)?,
        },
        kills: fields.count32(KILLS)?,
        deaths: fields.count32(DEATHS)?,
        last_combat: fields.fixed(LAST_COMBAT)?,
        previous: Vec2::new(position.x, position.z),
    })
}

/// `coverReader`, projected: an indestructible cover's `null` hp is infinite.
pub fn read_cover(record: &WireRecord) -> ReadResult<RenderCover> {
    use cover::*;
    let fields = Fields::new(COVER_FIELDS, record);
    let motion = match (
        fields.opt_fixed(MOTION_ORIGIN_X)?,
        fields.opt_fixed(MOTION_ORIGIN_Z)?,
        fields.opt_fixed(MOTION_W)?,
        fields.opt_fixed(MOTION_D)?,
    ) {
        (Some(origin_x), Some(origin_z), Some(w), Some(d)) => Some(RenderCoverMotion {
            origin_x,
            origin_z,
            w,
            d,
        }),
        (None, None, None, None) => None,
        _ => return Err("motion: Expected object".into()),
    };
    Ok(RenderCover {
        id: record.id,
        kind: fields.choice(KIND, &COVER_KINDS)?,
        x: fields.fixed(X)?,
        z: fields.fixed(Z)?,
        w: fields.fixed(W)?,
        h: fields.fixed(H)?,
        d: fields.fixed(D)?,
        hp: fields.opt_fixed(HP)?.unwrap_or(f64::INFINITY),
        max_hp: fields.opt_fixed(MAX_HP)?.unwrap_or(f64::INFINITY),
        alive: fields.flag(ALIVE)?,
        destructible: fields.flag(DESTRUCTIBLE)?,
        color: fields.count32(COLOR)?,
        position: fields.point(POSITION_X)?,
        rotation: fields.rotation(ROTATION)?,
        broken: fields
            .blob(BROKEN)
            .map(read_part_set)
            .transpose()
            .map_err(|e| format!("broken: {e}"))?
            .unwrap_or_default(),
        cracked: fields
            .blob(CRACKED)
            .map(read_part_set)
            .transpose()
            .map_err(|e| format!("cracked: {e}"))?
            .unwrap_or_default(),
        timber_join: fields
            .blob(TIMBER_JOIN)
            .map(read_timber_join)
            .transpose()
            .map_err(|e| format!("timberJoin: {e}"))?,
        house_plan: fields
            .blob(HOUSE_PLAN)
            .map(read_house_plan)
            .transpose()
            .map_err(|e| format!("housePlan: {e}"))?,
        motion,
    })
}

/// `fragmentReader`, projected with a normalized rotation.
pub fn read_fragment(record: &WireRecord) -> ReadResult<RenderFragment> {
    use fragment::*;
    let fields = Fields::new(FRAGMENT_FIELDS, record);
    Ok(RenderFragment {
        id: record.id,
        life: fields.fixed(LIFE)?,
        size: fields.fixed(SIZE)?,
        color: fields.count32(COLOR)?,
        position: fields.point(POSITION_X)?,
        rotation: fields.rotation(ROTATION)?,
        shape: fields.opt_choice(SHAPE, &FRAGMENT_SHAPES)?,
        dimensions: fields.opt_point(DIMENSIONS_X)?,
        material: fields.opt_choice(MATERIAL, &MATERIALS)?,
        source_kind: fields.opt_choice(SOURCE_KIND, &COVER_KINDS)?,
        structure_id: fields.opt_count32(STRUCTURE_ID)?,
        structure_parts: fields
            .blob(STRUCTURE_PARTS)
            .map(read_part_set)
            .transpose()
            .map_err(|e| format!("structureParts: {e}"))?,
        rested: fields.opt_choice(DAMPING, &DAMPINGS)? == Some(Damping::Rested),
        damping: fields.opt_choice(DAMPING, &DAMPINGS)?,
        passes_through: fields.opt_flag(PASSES_THROUGH).unwrap_or(false),
        created_at: fields.opt_fixed(CREATED_AT)?,
        expires_at: fields.opt_fixed(EXPIRES_AT)?,
        wreck: fields.opt_choice(WRECK, &VEHICLE_KINDS)?,
        part: fields.opt_choice(PART, &WRECK_PARTS)?,
        team: fields.opt_team(TEAM)?,
    })
}

/// `mineReader`.
pub fn read_mine(record: &WireRecord) -> ReadResult<Mine> {
    use mine::*;
    let fields = Fields::new(MINE_FIELDS, record);
    Ok(Mine {
        id: record.id,
        x: fields.fixed(X)?,
        z: fields.fixed(Z)?,
        owner: fields.count32(OWNER)?,
        owner_life: fields.opt_count32(OWNER_LIFE)?,
        // The host alone scales a mine's damage, so its layer's kind stays there.
        owner_fill_bot: false,
        damage: fields.opt_fixed(DAMAGE)?,
        team: fields.team(TEAM)?,
        arm: fields.fixed(ARM)?,
        life: fields.fixed(LIFE)?,
    })
}

/// `pickupReader`; a missing refill duration reads as zero.
pub fn read_pickup(record: &WireRecord) -> ReadResult<Pickup> {
    use pickup::*;
    let fields = Fields::new(PICKUP_FIELDS, record);
    Ok(Pickup {
        id: record.id,
        x: fields.fixed(X)?,
        z: fields.fixed(Z)?,
        kind: fields.choice(KIND, &PICKUP_KINDS)?,
        available: fields.flag(AVAILABLE)?,
        cooldown: fields.fixed(COOLDOWN)?,
        cooldown_duration: fields.opt_fixed(COOLDOWN_DURATION)?.unwrap_or(0.0),
    })
}

/// `matchReader`.
pub fn read_match(record: &WireRecord) -> ReadResult<Match> {
    use match_record::*;
    let fields = Fields::new(MATCH_FIELDS, record);
    Ok(Match {
        phase: fields.choice(PHASE, &MATCH_PHASES)?,
        time: fields.fixed(TIME)?,
        scores: match fields.blob(SCORES) {
            Some(bytes) => read_scores(bytes).map_err(|_| "Invalid scores".to_string())?,
            None => return Err("scores: Invalid list".into()),
        },
        overtime: fields.flag(OVERTIME)?,
        ended_early: fields.opt_flag(ENDED_EARLY),
        winner: fields.opt_team(WINNER)?,
        round: fields.count32(ROUND)?,
    })
}

/// The scene's `map` object: a themed map's theme is its id, and an extra level's yard is
/// named by its id.
#[derive(Clone, Debug, PartialEq)]
pub struct SceneMap {
    pub theme: MapId,
    pub floor: Option<GroundKind>,
    pub outer_floor: Option<GroundKind>,
    pub outer_floor_extent: Option<f64>,
    pub scale: Option<f64>,
}

/// The map scales a scene may carry: a compact yard's (the Scrap Yard's 0.65) up to a
/// level standing larger than its design (the Neighborhood's `SENDA_SCALE`).
const MAP_SCALES: std::ops::RangeInclusive<f64> = 0.1..=2.0;

pub fn read_map(record: &WireRecord) -> ReadResult<SceneMap> {
    use map::*;
    let fields = Fields::new(MAP_FIELDS, record);
    let scale = fields.opt_fixed(SCALE)?;
    if scale.is_some_and(|scale| !MAP_SCALES.contains(&scale)) {
        return Err("scale: Invalid number".into());
    }
    Ok(SceneMap {
        theme: fields.choice(THEME, &MAP_MODES)?,
        floor: fields.opt_choice(FLOOR, &GROUNDS)?,
        outer_floor: fields.opt_choice(OUTER_FLOOR, &GROUNDS)?,
        outer_floor_extent: fields.opt_fixed(OUTER_FLOOR_EXTENT)?,
        scale,
    })
}

/// `eventReader`.
pub fn read_event(record: &WireRecord) -> ReadResult<SimEvent> {
    use event::*;
    let fields = Fields::new(EVENT_FIELDS, record);
    let damage_source = match (
        fields.opt_choice(DAMAGE_CAUSE, &DAMAGE_CAUSES)?,
        fields.opt_fixed(DAMAGE_ORIGIN_X)?,
        fields.opt_fixed(DAMAGE_ORIGIN_Z)?,
    ) {
        (Some(cause), Some(x), Some(z)) => Some(DamageSource {
            cause,
            origin: Vec2::new(x, z),
        }),
        (None, None, None) => None,
        _ => return Err("damageSource: Expected object".into()),
    };
    Ok(SimEvent {
        ricochet_contact: false,
        kind: fields.choice(TYPE, &EVENT_TYPES)?,
        x: fields.fixed(X)?,
        z: fields.fixed(Z)?,
        id: fields.opt_count32(ID)?,
        owner: fields.opt_count32(OWNER)?,
        owner_life: fields.opt_count32(OWNER_LIFE)?,
        weapon: fields.opt_choice(WEAPON, &WEAPONS)?,
        team: fields.opt_team(TEAM)?,
        size: fields.opt_fixed(SIZE)?,
        label: fields.opt_text(LABEL, 160)?,
        color: fields.opt_count32(COLOR)?,
        from: fields.opt_point(FROM_X)?,
        death_style: fields.opt_choice(DEATH_STYLE, &DEATH_STYLES)?,
        material: fields.opt_choice(MATERIAL, &MATERIALS)?,
        force: fields.opt_fixed(FORCE)?,
        cover_kind: fields.opt_choice(COVER_KIND, &COVER_KINDS)?,
        height: fields.opt_fixed(HEIGHT)?,
        damage_source,
    })
}

/// One replicated entity: its wire record (for applying field changes, and holding its
/// id) and the validated, projected value.
#[derive(Clone, Debug)]
pub struct Stored<T> {
    pub wire: WireRecord,
    pub value: T,
    /// What the record's fixed-point fields changed by in the last frame.
    pub motion: Motion,
}

/// Entity ids to their places in a scene's records.
pub(crate) type IdIndex = HashMap<u32, usize, BuildHasherDefault<IdHasher>>;

/// rustc's FxHash for entity ids: a multiply where SipHash was a fifth of the host's
/// diff. The ids are the host's own, so resistance to chosen keys buys nothing, and an
/// index is only looked up, never iterated, so the hash cannot change what is written.
#[derive(Default)]
pub(crate) struct IdHasher(u64);

impl Hasher for IdHasher {
    fn write(&mut self, bytes: &[u8]) {
        for &byte in bytes {
            self.write_u64(u64::from(byte));
        }
    }

    fn write_u32(&mut self, id: u32) {
        self.write_u64(u64::from(id));
    }

    fn write_u64(&mut self, word: u64) {
        self.0 = (self.0.rotate_left(5) ^ word).wrapping_mul(0x517c_c1b7_2722_0a95);
    }

    fn finish(&self) -> u64 {
        self.0
    }
}

/// Records of one kind in scene order, indexed by id.
#[derive(Clone, Debug)]
pub struct EntityStore<T> {
    pub records: Vec<Stored<T>>,
    index: IdIndex,
}

impl<T> Default for EntityStore<T> {
    fn default() -> Self {
        Self {
            records: Vec::new(),
            index: IdIndex::default(),
        }
    }
}

impl<T> EntityStore<T> {
    pub fn len(&self) -> usize {
        self.records.len()
    }

    pub fn is_empty(&self) -> bool {
        self.records.is_empty()
    }

    pub fn get(&self, id: u32) -> Option<&Stored<T>> {
        self.index.get(&id).map(|&index| &self.records[index])
    }

    pub fn contains(&self, id: u32) -> bool {
        self.index.contains_key(&id)
    }

    pub(crate) fn get_mut(&mut self, id: u32) -> Option<&mut Stored<T>> {
        self.index.get(&id).map(|&index| &mut self.records[index])
    }

    /// The wire records in scene order.
    pub fn wires(&self) -> impl Iterator<Item = &WireRecord> {
        self.records.iter().map(|stored| &stored.wire)
    }

    fn push(&mut self, stored: Stored<T>) -> ReadResult<()> {
        if self
            .index
            .insert(stored.wire.id, self.records.len())
            .is_some()
        {
            return Err("Duplicate entity id".into());
        }
        self.records.push(stored);
        Ok(())
    }

    /// Replaces a record in place, returning the one it replaced, or appends a new one.
    pub(crate) fn upsert(&mut self, stored: Stored<T>) -> Option<Stored<T>> {
        match self.index.get(&stored.wire.id) {
            Some(&index) => Some(std::mem::replace(&mut self.records[index], stored)),
            None => {
                self.index.insert(stored.wire.id, self.records.len());
                self.records.push(stored);
                None
            }
        }
    }

    /// Removes records, keeping the order of the rest, and hands each to `removed`.
    pub(crate) fn remove_all(&mut self, ids: &[u32], removed: impl FnMut(Stored<T>)) {
        if ids.is_empty() {
            return;
        }
        self.records
            .extract_if(.., |stored| ids.contains(&stored.wire.id))
            .for_each(removed);
        self.index.clear();
        for (index, stored) in self.records.iter().enumerate() {
            self.index.insert(stored.wire.id, index);
        }
    }
}

/// A client's copy of the replicated scene: stored wire records and projected values.
#[derive(Clone, Debug)]
pub struct MirrorScene {
    pub tanks: EntityStore<RenderTank>,
    pub covers: EntityStore<RenderCover>,
    pub fragments: EntityStore<RenderFragment>,
    pub mines: EntityStore<Mine>,
    pub pickups: EntityStore<Pickup>,
    pub elapsed: f64,
    pub match_wire: WireRecord,
    pub match_motion: Motion,
    pub match_state: Match,
    pub map_wire: WireRecord,
    pub map: SceneMap,
}

fn read_store<T>(
    records: impl IntoIterator<Item = WireRecord>,
    read: fn(&WireRecord) -> ReadResult<T>,
) -> ReadResult<EntityStore<T>> {
    let mut store = EntityStore::default();
    for wire in records {
        let value = read(&wire)?;
        store.push(Stored {
            wire,
            value,
            motion: Motion::new(),
        })?;
    }
    Ok(store)
}

impl MirrorScene {
    /// Reads a baseline's scene (see [`Scene::write`]) with `projectScene`'s checks:
    /// every record valid, no duplicate ids, rotations usable and at least one tank to
    /// view.
    pub fn read(reader: &mut WireReader<'_>) -> ReadResult<MirrorScene> {
        let mut scene = Scene {
            elapsed: reader.signed()? as f64 / POSITION_SCALE,
            ..Scene::default()
        };
        read_changes(MATCH_FIELDS, &mut scene.match_record, reader)
            .map_err(|error| format!("match: {error}"))?;
        read_changes(MAP_FIELDS, &mut scene.map, reader)
            .map_err(|error| format!("map: {error}"))?;
        for (kind, records) in scene.entities.iter_mut().enumerate() {
            let count = reader.varint()?;
            if count > ENTITY_LIMITS[kind] as u64 {
                return Err(format!("entities: {}: Invalid list", ENTITY_TYPES[kind]));
            }
            let mut id = 0i64;
            for _ in 0..count {
                id += reader.signed()?;
                let mut record = WireRecord {
                    id: u32::try_from(id).map_err(|_| "Invalid entity id".to_string())?,
                    slots: Vec::new(),
                };
                read_changes(ENTITY_FIELDS[kind], &mut record, reader)
                    .map_err(|error| format!("{}: {error}", ENTITY_TYPES[kind]))?;
                records.push(record);
            }
        }
        Self::from_scene(scene)
    }

    /// Validates and projects a scene's records.
    pub fn from_scene(scene: Scene) -> ReadResult<MirrorScene> {
        if scene.elapsed.abs() > NUMBER_BOUND {
            return Err("elapsed: Invalid number".into());
        }
        let [tanks, covers, fragments, mines, pickups] = scene.entities;
        let label = |kind: usize| move |error: String| format!("{}: {error}", ENTITY_TYPES[kind]);
        let mirror = MirrorScene {
            tanks: read_store(tanks, read_tank).map_err(label(TANKS))?,
            covers: read_store(covers, read_cover).map_err(label(COVERS))?,
            fragments: read_store(fragments, read_fragment).map_err(label(FRAGMENTS))?,
            mines: read_store(mines, read_mine).map_err(label(MINES))?,
            pickups: read_store(pickups, read_pickup).map_err(label(PICKUPS))?,
            elapsed: scene.elapsed,
            match_state: read_match(&scene.match_record).map_err(|e| format!("match: {e}"))?,
            match_wire: scene.match_record,
            match_motion: Motion::new(),
            map: read_map(&scene.map).map_err(|e| format!("map: {e}"))?,
            map_wire: scene.map,
        };
        if mirror.tanks.is_empty() {
            return Err("Missing viewer".into());
        }
        Ok(mirror)
    }

    /// The mirrored records as a [`Scene`], for comparing a mirror with a capture.
    pub fn to_scene(&self) -> Scene {
        Scene {
            entities: [
                self.tanks.wires().cloned().collect(),
                self.covers.wires().cloned().collect(),
                self.fragments.wires().cloned().collect(),
                self.mines.wires().cloned().collect(),
                self.pickups.wires().cloned().collect(),
            ],
            elapsed: self.elapsed,
            match_record: self.match_wire.clone(),
            map: self.map_wire.clone(),
            cover_inputs: Vec::new(),
            fragment_inputs: Vec::new(),
        }
    }

    /// The scene in the JSON protocol's shape, for tests and tools.
    pub fn to_value(&self) -> Value {
        self.to_scene().to_json()
    }

    /// `projectScene`: the render state for the tank `viewer`.
    pub fn render(&self, viewer: u32) -> ReadResult<RenderState> {
        let mut state = RenderState::default();
        self.fill_render_state(&mut state, viewer)?;
        Ok(state)
    }

    /// Fills `state` for `viewer`, reusing its allocations.
    pub fn fill_render_state(&self, state: &mut RenderState, viewer: u32) -> ReadResult<()> {
        if !self.tanks.contains(viewer) {
            return Err("Missing viewer".into());
        }
        state.viewer_id = viewer;
        fill(&mut state.tanks, &self.tanks);
        fill(&mut state.covers, &self.covers);
        fill(&mut state.fragments, &self.fragments);
        fill(&mut state.mines, &self.mines);
        fill(&mut state.pickups, &self.pickups);
        state.elapsed = self.elapsed;
        state.match_state.clone_from(&self.match_state);
        let theme = self.map.theme.as_str();
        if state.map_theme != theme {
            state.map_theme.clear();
            state.map_theme.push_str(theme);
        }
        state.map_floor = self.map.floor;
        state.map_outer_floor = self.map.outer_floor;
        state.map_outer_floor_extent = self.map.outer_floor_extent;
        state.map_scale = self.map.scale.unwrap_or(1.0);
        // Clients learn a level only from the replicated theme.
        state.custom_map = Some(self.map.theme).filter(|id| extra_level(*id).is_some());
        Ok(())
    }
}

fn fill<T: Clone>(items: &mut Vec<T>, store: &EntityStore<T>) {
    items.truncate(store.len());
    let existing = items.len();
    for (item, stored) in items.iter_mut().zip(&store.records) {
        item.clone_from(&stored.value);
    }
    items.extend(
        store.records[existing..]
            .iter()
            .map(|stored| stored.value.clone()),
    );
}
