//! The game's rules and tuning from crates/core, crates/render and crates/web, printed as the Roblox
//! port's `src/shared/GameData.luau`: the match, driving, vehicles, weapons, combat,
//! mines, pickups, ranks, difficulties, teams, every map's name and rules, the spawn
//! lanes, the bots' profiles and the cameras. `Config`, `Layout` and `BotRules` read
//! their numbers from it, so a balance change in the Rust game reaches the port by
//! running the exporter, and `export-levels.ts --check` fails while it has not.
//!
//! Values keep the original's units (metres, seconds, radians, hit points, colours as
//! hex); the port converts distances with `Config.M`. Only what the Rust code exposes is
//! here: a rule kept private to its algorithm stays ported by hand beside its use.

use std::fmt::Write;

use sloppy_core::sim::ammunition::{AMMO_RESPAWN_SECONDS, AMMO_SCROLL_INTERVAL_MS};
use sloppy_core::sim::arena::spawn_positions;
use sloppy_core::sim::bot_personalities::{BotPersonality, bot_ammo, bot_profile_for};
use sloppy_core::sim::combat_rules::{BlastFalloff, COMBAT, MINE, StructureBlast};
use sloppy_core::sim::crate_layout::{
    CRATE_BASE, CRATE_BATTEN, CRATE_BATTEN_WIDTH, CRATE_BOARD_PITCH, CRATE_LID, CRATE_PLANK,
    CRATE_SKID_WIDTH,
};
use sloppy_core::sim::crate_structure::{
    CRATE_BASE_PART, CRATE_LID_PART, CRATE_WALLS, WIDE_CRATE, crate_structure,
};
use sloppy_core::sim::data::{
    ARENA, HULL_TURN_SPEED, INTERCEPTION_BLAST_RADIUS, INTERCEPTION_RADIUS, LASER_DEFENSE,
    MINE_RADIUS, MOVE_ACCELERATION, PLAYER_FIRE_RATE_MULTIPLIER, REVERSE_SPEED, ROUND_TIME,
    SCORE_LIMIT, SHIELD_CAPACITY, TEAM_COLORS, TEAM_NAMES, pickup, vehicle, weapon,
};
use sloppy_core::sim::difficulty::{Difficulty, difficulty_tuning};
use sloppy_core::sim::extra_levels::extra_level;
use sloppy_core::sim::hitboxes::SHELL_HIT_RADIUS;
use sloppy_core::sim::level_rules::{single_player_rules, standard_rules};
use sloppy_core::sim::map_options::{MAP_OPTIONS, MapId};
use sloppy_core::sim::simulation_rules::{SIMULATION_RULES, SOLO, SPAWN_SCORING};
use sloppy_core::sim::structure_physics::{
    BLAST_CORE, BLAST_HEIGHT, FUSE_DISTANCE, HE_BLAST_RADIUS, STRUCTURE_BLAST_REACH,
};
use sloppy_core::sim::superstress_level::REBUILD_SECONDS;
use sloppy_core::sim::tank_dimensions::tank_hull;
use sloppy_core::sim::tank_driving::SPEED_BOOST_MULTIPLIER;
use sloppy_core::sim::timber_layout::BEAM_COUNT;
use sloppy_core::sim::veterancy::{KILL_XP, RANKS, REPAIR_DELAY};
use sloppy_core::sim::{PickupKind, Team, VehicleKind, Weapon};
use sloppy_render::presentation::input::{
    STICK_ANCHOR_SHIFT, STICK_DEAD_ZONE, STICK_RADIUS, ZOOM_STEP,
};
use sloppy_render::presentation::view_settings::{
    AIM_PLANE_HEIGHT, CAMERA, CAMERA_FEEL, FIRST_PERSON, RETICLE_HEIGHT, TANK_FEEL,
    first_person_eye,
};

use sloppy_web::feedback::{DAMAGE_RING_SECONDS, HIT_FLASH_SECONDS};

use crate::number;

/// A Luau table written field by field at one indentation.
struct Table<'a> {
    out: &'a mut String,
    depth: usize,
}

impl<'a> Table<'a> {
    fn open(out: &'a mut String, depth: usize, key: &str) -> Self {
        writeln!(out, "{}{key} = {{", "\t".repeat(depth)).unwrap();
        Table {
            out,
            depth: depth + 1,
        }
    }

    fn line(&mut self, text: &str) {
        writeln!(self.out, "{}{text}", "\t".repeat(self.depth)).unwrap();
    }

    fn number(&mut self, key: &str, value: f64) {
        self.line(&format!("{key} = {},", number(value)));
    }

    fn text(&mut self, key: &str, value: &str) {
        self.line(&format!("{key} = {value:?},"));
    }

    fn color(&mut self, key: &str, value: u32) {
        self.line(&format!("{key} = 0x{value:06x},"));
    }

    fn boolean(&mut self, key: &str, value: bool) {
        self.line(&format!("{key} = {value},"));
    }

    fn table(&mut self, key: &str) -> Table<'_> {
        Table::open(self.out, self.depth, key)
    }
}

impl Drop for Table<'_> {
    fn drop(&mut self) {
        writeln!(self.out, "{}}},", "\t".repeat(self.depth - 1)).unwrap();
    }
}

/// The port's ids: the Rust enums' names, as LevelData writes cover and pickup kinds.
const VEHICLES: [VehicleKind; 4] = VehicleKind::ALL;
const WEAPONS: [Weapon; 6] = [
    Weapon::Standard,
    Weapon::Spread,
    Weapon::Rocket,
    Weapon::Ricochet,
    Weapon::Piercing,
    Weapon::Tow,
];
const PICKUPS: [PickupKind; 9] = [
    PickupKind::Rapid,
    PickupKind::Spread,
    PickupKind::Rocket,
    PickupKind::Ricochet,
    PickupKind::Piercing,
    PickupKind::Shield,
    PickupKind::Speed,
    PickupKind::Repair,
    PickupKind::Laser,
];

/// The port's map ids (LevelData's keys) for the Rust ones.
fn map_key(id: MapId) -> &'static str {
    match id {
        MapId::Village => "Village",
        MapId::Harbor => "Harbor",
        MapId::Quarry => "Quarry",
        MapId::Neighborhood => "Neighborhood",
        MapId::StressTest => "StressTest",
        MapId::Superstress => "Superstress",
    }
}

fn match_rules(root: &mut Table) {
    let mut table = root.table("match");
    table.number("roundTime", ROUND_TIME);
    table.number(
        "inputLeaseSeconds",
        sloppy_core::net::player_controls::INPUT_LEASE_MS / 1000.0,
    );
    table.number("scoreLimit", SCORE_LIMIT as f64);
    table.number("respawnSeconds", SIMULATION_RULES.respawn_seconds);
    table.number("spawnProtection", SIMULATION_RULES.spawn_protection_seconds);
}

fn solo_rules(root: &mut Table) {
    let mut table = root.table("solo");
    table.number("time", sloppy_core::sim::data::SOLO_TIME);
    table.number("activeEnemies", SOLO.active_enemies as f64);
    table.number("enemyHealthMultiplier", SOLO.enemy_health_multiplier);
    table.number("enemyDamageMultiplier", SOLO.enemy_damage_multiplier);
    table.number("reinforcementSeconds", SOLO.reinforcement_seconds);
    table.number("spawnX", SOLO.spawn_x);
    table.number("spawnHalfSpanZ", SOLO.spawn_half_span_z);
    let mut scoring = table.table("spawnScoring");
    scoring.number("maximumEnemyDistance", SPAWN_SCORING.maximum_enemy_distance);
    scoring.number("visibleEnemyPenalty", SPAWN_SCORING.visible_enemy_penalty);
    scoring.number("allyClearance", SPAWN_SCORING.ally_clearance);
    scoring.number("allyProximityPenalty", SPAWN_SCORING.ally_proximity_penalty);
}

fn driving(root: &mut Table) {
    let mut table = root.table("driving");
    table.number("acceleration", MOVE_ACCELERATION);
    table.number("hullTurnSpeed", HULL_TURN_SPEED);
    table.number("reverseSpeed", REVERSE_SPEED);
    table.number("speedBoost", SPEED_BOOST_MULTIPLIER);
}

fn vehicles(root: &mut Table) {
    let mut table = root.table("vehicles");
    for kind in VEHICLES {
        let stats = vehicle(kind);
        let hull = tank_hull(kind);
        let mut entry = table.table(&format!("{kind:?}"));
        entry.text("name", stats.name);
        entry.number("health", stats.health);
        entry.number("speed", stats.speed);
        entry.number("mass", stats.mass);
        entry.number("muzzleReach", hull.muzzle.z);
        entry.number(
            "muzzleHeight",
            SIMULATION_RULES.tank_body_height - sloppy_core::sim::weapons::MUZZLE_FRAME_OFFSET
                + hull.muzzle.y,
        );
        entry.number("scale", stats.scale);
        entry.text("weapon", &format!("{:?}", stats.weapon));
        // The hull's bounds as the model measures them (tank_dimensions.rs), which the
        // simulation's hull colliders take their footprint from.
        let mut bounds = entry.table("hull");
        bounds.number("width", hull.size.x);
        bounds.number("height", hull.size.y);
        bounds.number("length", hull.size.z);
        bounds.number("centerX", hull.center.x);
        bounds.number("centerZ", hull.center.z);
    }
}

fn weapons(root: &mut Table) {
    let mut table = root.table("weapons");
    for kind in WEAPONS {
        let stats = weapon(kind);
        let mut entry = table.table(&format!("{kind:?}"));
        entry.text("label", stats.label);
        entry.text("unit", stats.unit);
        entry.number("interval", stats.interval);
        entry.number("damage", stats.damage);
        entry.number("speed", stats.speed);
        entry.number(
            "modelScale",
            sloppy_render::effects::projectiles::model_scale(kind),
        );
        entry.number("bounces", stats.bounces as f64);
        entry.color("color", stats.color);
        entry.number("perCrate", stats.per_crate);
        entry.number("carryLimit", stats.carry_limit);
    }
}

fn combat(root: &mut Table) {
    let mut table = root.table("combat");
    table.number("playerFireRateMultiplier", PLAYER_FIRE_RATE_MULTIPLIER);
    table.number("rapidReloadMultiplier", COMBAT.rapid_reload_multiplier);
    table.number("spreadAngle", COMBAT.spread_angle);
    table.number("projectileLifetime", COMBAT.projectile_lifetime);
    table.number("rocketBlastRadius", COMBAT.rocket_blast_radius);
    table.number(
        "rocketTopSpeedMultiplier",
        COMBAT.rocket_top_speed_multiplier,
    );
    table.number(
        "rocketAccelerationSeconds",
        COMBAT.rocket_acceleration_seconds,
    );
    table.number("towTurnRate", COMBAT.tow_turn_rate);
    table.number(
        "pathTolerance",
        sloppy_core::net::shot_paths::PATH_TOLERANCE,
    );
    table.number(
        "minimumBlastDamageFraction",
        COMBAT.minimum_blast_damage_fraction,
    );
    table.number("blastImpulse", COMBAT.blast_impulse);
    table.number("minimumBlastDistance", COMBAT.minimum_blast_distance);
    table.number("coverBlastAllowance", COMBAT.cover_blast_allowance);
    table.number("contactsPerShot", COMBAT.contacts_per_shot as f64);
    table.number("contactTimeEpsilon", COMBAT.contact_time_epsilon);
    table.number("muzzleClearance", COMBAT.muzzle_clearance);
    table.number("bounceClearance", COMBAT.bounce_clearance);
    table.number("interceptionRadius", INTERCEPTION_RADIUS);
    table.number("interceptionBlastRadius", INTERCEPTION_BLAST_RADIUS);
    table.number("drumBlastRadius", COMBAT.drum_blast_radius);
    table.number("drumDamage", COMBAT.drum_damage);
    table.number("shieldCapacity", SHIELD_CAPACITY);
}

/// How shells and blasts meet the structures built of parts (structure_physics.rs): the
/// timber walls and cargo crates the port breaks member by member.
fn structure(root: &mut Table) {
    let mut table = root.table("structure");
    table.number("fuseDistance", FUSE_DISTANCE);
    table.number("heBlastRadius", HE_BLAST_RADIUS);
    table.number("blastReach", STRUCTURE_BLAST_REACH);
    table.number("blastHeight", BLAST_HEIGHT);
    table.number("blastCore", BLAST_CORE);
    table.number("timberBeams", BEAM_COUNT as f64);
    {
        // Material strengths and debris rules are common to all crate sizes.
        let layout = crate_structure(3.0, 3.0, 2.6);
        let mut cargo = table.table("cargo");
        cargo.number("base", CRATE_BASE);
        cargo.number("plank", CRATE_PLANK);
        cargo.number("lid", CRATE_LID);
        cargo.number("batten", CRATE_BATTEN);
        cargo.number("edge", CRATE_BATTEN_WIDTH);
        cargo.number("pitch", CRATE_BOARD_PITCH);
        cargo.number("skid", CRATE_SKID_WIDTH);
        cargo.number("wide", WIDE_CRATE);
        cargo.number("baseStrength", layout.parts[CRATE_BASE_PART].strength);
        cargo.number("frameStrength", layout.parts[CRATE_WALLS[0]].strength);
        cargo.number("boardStrength", layout.parts[CRATE_LID_PART].strength);
        cargo.number("landingSpeed", layout.debris.landing_speed);
        cargo.number("life", layout.debris.life);
        cargo.number("spread", layout.debris.life_spread);
        cargo.number("deadline", layout.debris.deadline);
    }
    // The ball a shell sweeps, whose low reach meets the parts lying under its path.
    table.number("shellHitRadius", SHELL_HIT_RADIUS);
    for (key, blast) in [
        ("drumBlast", COMBAT.drum_structure_blast),
        ("deathBlast", COMBAT.death_structure_blast),
    ] {
        structure_blast(&mut table, key, blast);
    }
}

/// A big blast's pressure on a structure's parts: `core` set when it spreads (whole out
/// to `core` m, then as the inverse square), none when it falls off evenly to its reach.
fn structure_blast(root: &mut Table, key: &str, blast: StructureBlast) {
    let mut table = root.table(key);
    table.number("pressure", blast.pressure);
    if let BlastFalloff::Spreading { core } = blast.falloff {
        table.number("core", core);
    }
    table.number("reach", blast.reach);
    table.number("shatter", blast.shatter);
    table.number("throw", blast.throw);
}

fn mines(root: &mut Table) {
    let mut table = root.table("mine");
    table.number("radius", MINE_RADIUS);
    table.number("damage", MINE.damage);
    table.number("armSeconds", MINE.arm_seconds);
    table.number("lifetimeSeconds", MINE.lifetime_seconds);
    table.number("cooldownSeconds", MINE.cooldown_seconds);
    table.number("triggerRadius", MINE.trigger_radius);
    table.number("blastRadius", MINE.blast_radius);
}

fn pickups(root: &mut Table) {
    {
        let mut table = root.table("pickups");
        for kind in PICKUPS {
            let stats = pickup(kind);
            let mut entry = table.table(&format!("{kind:?}"));
            entry.text("name", stats.name);
            entry.color("color", stats.color);
            entry.number("duration", stats.duration);
        }
    }
    root.number("ammoScrollIntervalMs", AMMO_SCROLL_INTERVAL_MS);
    root.number("pickupRespawnSeconds", AMMO_RESPAWN_SECONDS);
    // A tank collects a pickup whose centre lies within this of its own (simulation.rs).
    root.number("pickupRadius", SIMULATION_RULES.pickup_radius);
    let mut laser = root.table("laserDefense");
    laser.number("chance", LASER_DEFENSE.chance);
    laser.number("duration", LASER_DEFENSE.duration);
    laser.number("range", LASER_DEFENSE.range);
    laser.number("threatRadius", LASER_DEFENSE.threat_radius);
    laser.number("recharge", LASER_DEFENSE.recharge);
    laser.number("initialDelay", LASER_DEFENSE.initial_delay);
    laser.number("respawn", LASER_DEFENSE.respawn);
}

fn veterancy(root: &mut Table) {
    {
        let mut table = root.table("ranks");
        for rank in RANKS {
            table.line(&format!(
                "{{ name = {:?}, xp = {}, damage = {}, fireRate = {}, health = {}, repair = {} }},",
                rank.name,
                number(rank.xp),
                number(rank.damage),
                number(rank.fire_rate),
                number(rank.health),
                number(rank.repair),
            ));
        }
    }
    root.number("killXp", KILL_XP);
    root.number("repairDelay", REPAIR_DELAY);
}

fn difficulties(root: &mut Table) {
    let mut table = root.table("difficulty");
    for difficulty in Difficulty::ALL {
        let tuning = difficulty_tuning(difficulty);
        table.line(&format!(
            "{:?} = {{ reaction = {}, aimError = {}, reload = {}, damage = {} }},",
            difficulty,
            number(tuning.reaction),
            number(tuning.aim_error),
            number(tuning.reload),
            number(tuning.damage),
        ));
    }
}

fn teams(root: &mut Table) {
    let mut table = root.table("teams");
    for (name, color) in TEAM_NAMES.iter().zip(TEAM_COLORS) {
        table.line(&format!("{{ name = {name:?}, color = 0x{color:06x} }},"));
    }
}

/// Every map's name and the rules a room plays it with: the standard rules, merged with
/// the extra level's own (`create_multiplayer_simulation` applies the same setup).
fn maps(root: &mut Table) {
    let standard = standard_rules();
    {
        let mut table = root.table("maps");
        for option in MAP_OPTIONS {
            let rules = match extra_level(option.id) {
                Some(level) => single_player_rules(level),
                None => standard.clone(),
            };
            let tanks = rules.round_count.expect("the standard rules set a roster");
            let mut entry = table.table(map_key(option.id));
            entry.text("name", option.name);
            entry.boolean("extra", option.extra);
            entry.number("teamSize", (tanks / 2) as f64);
            entry.number(
                "humanHealthMultiplier",
                rules
                    .human_health_multiplier
                    .expect("standard rules set it"),
            );
            entry.number(
                "powerUpMultiplier",
                rules
                    .power_up_duration_multiplier
                    .expect("standard rules set it"),
            );
            entry.number(
                "ammoCrateMultiplier",
                rules.ammo_crate_multiplier.expect("standard rules set it"),
            );
            entry.number(
                "debrisBudget",
                rules.max_fragments.expect("standard rules set it") as f64,
            );
            if option.id == MapId::Superstress {
                entry.number("rebuildSeconds", REBUILD_SECONDS);
            }
        }
    }
    // The order Battle Setup lists them in: the standard rotation, then the extra levels.
    let order: Vec<String> = MAP_OPTIONS
        .iter()
        .map(|option| format!("{:?}", map_key(option.id)))
        .collect();
    root.line(&format!("mapOrder = {{ {} }},", order.join(", ")));
}

/// The five spawn lanes of each team on the standard arena (arena.rs `spawn_positions`);
/// a map multiplies them by its scale.
fn spawns(root: &mut Table) {
    let mut table = root.table("spawns");
    for team in [Team::Blue, Team::Red] {
        let lanes: Vec<String> = spawn_positions(team, 1.0)
            .iter()
            .map(|at| format!("{{ x = {}, z = {} }}", number(at.x), number(at.z)))
            .collect();
        table.line(&format!("{{ {} }},", lanes.join(", ")));
    }
}

fn bots(root: &mut Table) {
    root.number(
        "humveeTrackStrength",
        f64::from(sloppy_render::effects::tracks::HUMVEE_TRACK_STRENGTH),
    );
    {
        use sloppy_core::sim::humvee_tactics::{HUMVEE_AIM_SECONDS, HUMVEE_DEPARTURE_SECONDS};
        let mut hunter = root.table("hunter");
        hunter.number("aimSeconds", HUMVEE_AIM_SECONDS);
        hunter.number("departureSeconds", HUMVEE_DEPARTURE_SECONDS);
    }
    let mut table = root.table("bots");
    for personality in BotPersonality::ALL {
        let profile = bot_profile_for(personality);
        let mut entry = table.table(&format!("{personality:?}"));
        entry.text("chassis", &format!("{:?}", profile.chassis));
        entry.number("range", profile.range);
        entry.number("sight", profile.sight);
        entry.number("speed", profile.speed);
        entry.number("turn", profile.turn);
        entry.number("reload", profile.reload);
        entry.number("aimError", profile.aim_error);
        entry.boolean("stationary", profile.stationary);
        entry.text("ammo", &format!("{:?}", bot_ammo(personality)));
    }
}

fn feedback(root: &mut Table) {
    let mut table = root.table("feedback");
    table.number("damageRingSeconds", DAMAGE_RING_SECONDS);
    table.number("hitFlashSeconds", HIT_FLASH_SECONDS);
}

fn cameras(root: &mut Table) {
    {
        let mut table = root.table("recoil");
        table.number("travel", TANK_FEEL.recoil_travel);
        table.number("climb", TANK_FEEL.recoil_climb);
        table.number("slam", TANK_FEEL.recoil_slam);
        table.number("hold", TANK_FEEL.recoil_hold);
        table.number("returnTime", TANK_FEEL.recoil_return);
        table.number("recovery", SIMULATION_RULES.recoil_recovery_per_second);
    }
    {
        let mut table = root.table("stick");
        table.number("radius", f64::from(STICK_RADIUS));
        table.number("anchorShift", f64::from(STICK_ANCHOR_SHIFT));
        table.number("deadZone", STICK_DEAD_ZONE);
    }
    {
        let mut table = root.table("camera");
        table.number("aimPlaneHeight", AIM_PLANE_HEIGHT);
        table.number("reticleHeight", RETICLE_HEIGHT);
        table.number("fieldOfView", CAMERA.field_of_view);
        table.number("zoom", CAMERA.default_zoom);
        table.number("minZoom", CAMERA.min_zoom);
        table.number("maxZoom", CAMERA.max_zoom);
        table.number("zoomStep", ZOOM_STEP);
    }
    {
        let feel = &CAMERA_FEEL;
        let mut table = root.table("cameraFeel");
        table.number("fullSpeed", feel.full_speed);
        table.number("swayRate", feel.sway_rate);
        table.number("traumaDecay", feel.trauma_decay);
        table.number("shakeYaw", feel.shake_angles[0]);
        table.number("shakePitch", feel.shake_angles[1]);
        table.number("shakeFrequency", feel.shake_frequency);
        table.number("kickFrequency", feel.kick_frequency);
        table.number("kickDamping", feel.kick_damping);
        table.number("maxKickOffset", feel.max_kick_offset);
        table.number("hurtTraumaPerDamage", feel.hurt_trauma_per_damage);
        table.number("maxHurtTrauma", feel.max_hurt_trauma);
        table.number("hurtKick", feel.hurt_kick);
        table.number("deathTrauma", feel.death_trauma);
        table.number("firstPersonShake", feel.first_person_shake);
        table.number("firstPersonTilt", feel.first_person_tilt);
        table.number("firstPersonSpeedFieldOfView", feel.first_person_speed_fov);
        table.number("firstPersonBobMetres", feel.first_person_bob_metres);
        table.number("firstPersonBob", feel.first_person_bob);
        table.number("firstPersonSwayRoll", feel.first_person_sway_roll);
    }
    let seat = &FIRST_PERSON;
    let mut table = root.table("firstPerson");
    table.number("fieldOfView", seat.field_of_view);
    table.number("eyeSide", seat.eye_side);
    table.number("eyeDrop", seat.eye_drop);
    table.number("eyeAhead", seat.eye_ahead);
    table.number("pitch", seat.pitch);
    table.number("mouseRadiansPerPixel", seat.mouse_radians_per_pixel);
    table.number(
        "stickTurnRadiansPerSecond",
        seat.touch_turn_radians_per_second,
    );
    table.number("reticleDistance", seat.reticle_distance);
    table.number("reticleScale", seat.reticle_scale);
    table.number("reticleRange", seat.reticle_range);
    table.number("pickupOpacity", seat.pickup_opacity);
    table.number("transitionSeconds", seat.transition_seconds);
    table.number("transitionTurnStart", seat.transition_turn_start);
    table.number("destroyedBack", seat.destroyed_back);
    table.number("destroyedRise", seat.destroyed_rise);
    table.number("destroyedPitch", seat.destroyed_pitch);
    table.number("destroyedStepSeconds", seat.destroyed_step_seconds);
    let mut eyes = table.table("eyes");
    for kind in VEHICLES {
        let eye = first_person_eye(kind);
        eyes.line(&format!(
            "{kind:?} = {{ height = {}, forward = {} }},",
            number(eye.height),
            number(eye.forward),
        ));
    }
}

pub fn module() -> String {
    let mut out = String::from(
        "--!strict\n\
         -- GENERATED by roblox/tools/export-levels from core, render and web: do not\n\
         -- edit by hand. Run `bun roblox/tools/export-levels.ts` after the Rust game's rules\n\
         -- change. The match, driving, vehicles, weapons, combat, mines, pickups, ranks,\n\
         -- difficulties, teams, maps, spawn lanes, bots, hit feedback and cameras in the original's units:\n\
         -- metres, seconds, radians, hit points, colours as hex. Config converts them.\n\n",
    );
    out.push_str("return {\n");
    {
        let mut root = Table {
            out: &mut out,
            depth: 1,
        };
        root.number("arenaHalf", ARENA);
        match_rules(&mut root);
        solo_rules(&mut root);
        driving(&mut root);
        vehicles(&mut root);
        weapons(&mut root);
        combat(&mut root);
        structure(&mut root);
        mines(&mut root);
        pickups(&mut root);
        veterancy(&mut root);
        difficulties(&mut root);
        teams(&mut root);
        maps(&mut root);
        spawns(&mut root);
        bots(&mut root);
        feedback(&mut root);
        cameras(&mut root);
        // The root's own closing brace is the module's.
        std::mem::forget(root);
    }
    out.push_str("}\n");
    out
}
