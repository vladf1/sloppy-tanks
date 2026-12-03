//! Bot decisions: target, retreat/pickup/patrol goal and route. Runs only on decision ticks.

use std::cmp::Ordering;

use rapier3d::parry::bounding_volume::BoundingVolume;
use rapier3d::parry::shape::{Ball, Shape};
use rapier3d::prelude::Pose;

use super::ammunition::can_collect_ammo;
use super::bot_personalities::{BotPersonality, bot_ammo, bot_profile};
use super::data::{group, weapon};
use super::difficulty::enemy_difficulty;
use super::humvee_tactics::update_humvee_goal;
use super::math::{Vec2, best_by, distance};
use super::physics::{query_filter, vector};
use super::simulation::Simulation;
use super::types::{BotMode, DamageSource, PickupKind, Team, VehicleKind, Weapon};

// Decision cadence is intentionally slower than steering, which runs every simulation tick.
const DECISION_MIN_SECONDS: f64 = 0.22;
const DECISION_MAX_SECONDS: f64 = 0.42;
const TARGET_STICKINESS: f64 = 0.75;
/// Seconds a bot keeps favoring, or looking for, the enemy whose shell hit it.
const HIT_ALARM_SECONDS: f64 = 4.0;
/// Scales the attacker's distance in target scores so a shooter wins over the current
/// target up to twice as far away, despite the current target's stickiness.
const ATTACKER_PRIORITY: f64 = TARGET_STICKINESS / 2.0;
const REPAIR_SEEK_HEALTH_FRACTION: f64 = 0.4;
const REPAIR_COLLECT_HEALTH_FRACTION: f64 = 0.8;
const EFFECT_REFRESH_SECONDS: f64 = 2.0;
const PREFERRED_AMMO_DISTANCE_BONUS: f64 = 3.0;
/// Humvee threat scores count other visible enemies within this distance of a candidate.
const HUMVEE_CROWD_RADIUS: f64 = 14.0;
const HUMVEE_CROWD_PENALTY: f64 = 12.0;

// Shared across sequential bot decisions; between equal scores the broad phase's order decides.
#[derive(Default)]
pub(crate) struct TargetScratch {
    enemies: Vec<usize>,
    threats: Vec<usize>,
    scores: Vec<f64>,
    ranked: Vec<usize>,
    pickups: Vec<usize>,
    /// The enemy the last decision chose on seeing it: a sight line from the bot to it
    /// held (`Simulation::visible`), so the same tick's sight check need not cast it again.
    sighted: Option<usize>,
}

impl TargetScratch {
    /// The enemy the decision just made chose on seeing it, if it did; taken once.
    pub(crate) fn take_sighted(&mut self) -> Option<usize> {
        self.sighted.take()
    }
}

/// A shell from an enemy makes a bot reconsider on its next tick, favoring the shooter even
/// beyond its sight range, and look for it when no enemy is in sight. Mines, drums and
/// other blasts name no shooter a player could have seen.
pub fn notice_hit(
    simulation: &mut Simulation,
    tank_index: usize,
    owner: u32,
    source: Option<DamageSource>,
) {
    if !source.is_some_and(|source| source.cause.fired()) {
        return;
    }
    let Some(attacker) = simulation.tank_index(owner) else {
        return;
    };
    let shooter = &simulation.tanks[attacker];
    if shooter.team == simulation.tanks[tank_index].team || !shooter.alive {
        return;
    }
    let from = simulation.tank_planar(attacker);
    let brain = &mut simulation.tanks[tank_index].brain;
    brain.attacker = owner;
    brain.attacked_from = from;
    brain.alarm = HIT_ALARM_SECONDS;
    if brain.target != owner {
        brain.decision = 0.0;
    }
}

/// List in `enemies`, in the tanks' order, the living tanks not of `team` whose hulls meet
/// `sight` at `eye`: exactly those Rapier's `intersect_shape` over the tank query reports.
/// That query walks the broad phase's tree to the leaves whose boxes meet the sight's box
/// (a parent's box holds its children's, so a leaf's own box decides), keeps the colliders
/// its filter accepts and tests each hull against the sight; this tests each enemy's
/// collider the same way, through the box of its own leaf, without walking the tree past
/// cover and debris.
fn enemies_in_sight(
    simulation: &Simulation,
    eye: Pose,
    sight: &Ball,
    team: Team,
    enemies: &mut Vec<usize>,
) {
    let pipeline = simulation
        .world
        .query_pipeline_with_filter(query_filter(group::TANK_QUERY));
    let reach = sight.compute_aabb(&eye);
    for (index, tank) in simulation.tanks.iter().enumerate() {
        if !tank.alive || tank.team == team {
            continue;
        }
        let Some(collider) = pipeline.colliders.get(tank.collider) else {
            continue;
        };
        let in_reach = pipeline
            .bvh
            .leaf_node(tank.collider.into_raw_parts().0)
            .is_some_and(|leaf| leaf.aabb().intersects(&reach));
        if in_reach
            && pipeline.filter.test(pipeline.bodies, tank.collider, collider)
            && pipeline
                .dispatcher
                .intersection_test(&eye.inv_mul(collider.position()), sight, collider.shape())
                .is_ok_and(|hit| hit.intersecting)
        {
            enemies.push(index);
        }
    }
    if cfg!(debug_assertions) {
        let mut reported = Vec::new();
        enemies_in_sight_by_broad_phase(simulation, eye, sight, team, &mut reported);
        reported.sort_unstable();
        assert_eq!(*enemies, reported, "the broad phase sees the same enemies");
    }
}

/// [`enemies_in_sight`] in the order the broad phase reports them.
fn enemies_in_sight_by_broad_phase(
    simulation: &Simulation,
    eye: Pose,
    sight: &Ball,
    team: Team,
    enemies: &mut Vec<usize>,
) {
    for (handle, _) in simulation
        .world
        .intersect_shape(eye, sight, query_filter(group::TANK_QUERY))
    {
        if let Some(enemy) = simulation.tanks.iter().position(|candidate| {
            candidate.alive && candidate.team != team && candidate.collider == handle
        }) {
            enemies.push(enemy);
        }
    }
}

/// Choose a target, retreat/pickup/patrol goal and route; called only on decision ticks.
pub fn update_bot_goal(
    simulation: &mut Simulation,
    tank_index: usize,
    role: usize,
    easy: bool,
    aggressive: bool,
    preferred: Weapon,
) {
    let tank = &simulation.tanks[tank_index];
    let position3 = simulation.body_translation(tank.body);
    let position = position3.planar();
    let profile = bot_profile(tank);
    let previous_mode = tank.brain.mode;
    let (team, kind, previous_target) = (tank.team, tank.kind, tank.brain.target);
    // A recent shooter stays a candidate wherever it is, while the alarm lasts.
    let attacker = (tank.brain.alarm > 0.0)
        .then(|| simulation.tank_index(tank.brain.attacker))
        .flatten()
        .filter(|&a| simulation.tanks[a].alive && simulation.tanks[a].team != team);
    let attacker_id = attacker.map(|a| simulation.tanks[a].id);
    simulation.tanks[tank_index].brain.decision = simulation
        .rng
        .range(DECISION_MIN_SECONDS, DECISION_MAX_SECONDS);
    let sight = Ball::new(profile.sight as f32);
    let eye = Pose::from_translation(vector(position3.x, position3.y, position3.z));
    let mut scratch = std::mem::take(&mut simulation.bot_targets);
    let TargetScratch {
        enemies,
        threats,
        scores,
        ranked,
        ..
    } = &mut scratch;
    let seen = |simulation: &Simulation, enemy: usize| {
        aggressive || simulation.visible(position, simulation.tank_planar(enemy))
    };
    let closeness = |simulation: &Simulation, enemy: usize| {
        let id = simulation.tanks[enemy].id;
        -distance(position, simulation.tank_planar(enemy))
            * if id == previous_target {
                TARGET_STICKINESS
            } else {
                1.0
            }
            * if Some(id) == attacker_id {
                ATTACKER_PRIORITY
            } else {
                1.0
            }
    };
    // The enemies in sight range are listed in the tanks' order, which decides only between
    // equal scores. Their order was the broad phase's, so where scores tie the choice is
    // made again from the broad phase's list; sight lines take nothing from the match.
    let mut broad_phase_order = false;
    let target = loop {
        enemies.clear();
        if broad_phase_order {
            enemies_in_sight_by_broad_phase(simulation, eye, &sight, team, enemies);
        } else {
            enemies_in_sight(simulation, eye, &sight, team, enemies);
        }
        if let Some(attacker) = attacker
            && !enemies.contains(&attacker)
        {
            enemies.push(attacker);
        }
        let (target, tied) = if kind == VehicleKind::Humvee {
            // A HMMWV avoids crowds, so each score counts the other visible threats nearby.
            threats.clear();
            threats.extend(
                enemies
                    .iter()
                    .copied()
                    .filter(|&enemy| seen(simulation, enemy)),
            );
            scores.clear();
            scores.extend(threats.iter().map(|&candidate| {
                let crowd = threats
                    .iter()
                    .filter(|&&other| {
                        other != candidate
                            && distance(
                                simulation.tank_planar(other),
                                simulation.tank_planar(candidate),
                            ) < HUMVEE_CROWD_RADIUS
                    })
                    .count();
                closeness(simulation, candidate) - crowd as f64 * HUMVEE_CROWD_PENALTY
            }));
            let best = best_by(0..threats.len(), |&index| scores[index]);
            // best_by keeps the first of equal highest scores.
            let tied = best.is_some_and(|best| {
                scores.iter().filter(|&&score| score == scores[best]).count() > 1
            });
            (best.map(|index| threats[index]), tied)
        } else {
            // Other scores ignore the rest of the threats, so sight lines are tested from the
            // best score down (ties in listed order, as best_by keeps them). The first visible
            // enemy is best_by's choice, without a ray to every enemy in sight range.
            scores.clear();
            scores.extend(enemies.iter().map(|&enemy| closeness(simulation, enemy)));
            ranked.clear();
            ranked.extend(0..enemies.len());
            ranked.sort_unstable_by(|&a, &b| {
                scores[b]
                    .partial_cmp(&scores[a])
                    .unwrap_or(Ordering::Equal)
                    .then(a.cmp(&b))
            });
            // Distinct scores rank the same whatever order the enemies are listed in.
            let tied = scores.iter().any(|score| score.is_nan())
                || ranked
                    .windows(2)
                    .any(|pair| scores[pair[0]] == scores[pair[1]]);
            let target = ranked
                .iter()
                .copied()
                .find(|&index| seen(simulation, enemies[index]))
                .map(|index| enemies[index]);
            (target, tied)
        };
        if !tied || broad_phase_order {
            break target;
        }
        broad_phase_order = true;
    };
    // An aggressive bot's choice took no sight line.
    scratch.sighted = target.filter(|_| !aggressive);
    simulation.bot_targets = scratch;
    let tuning = enemy_difficulty(simulation, &simulation.tanks[tank_index]);
    let react_to = |simulation: &mut Simulation, target_id: u32| {
        if target_id != previous_target {
            let reaction = if easy {
                simulation.rng.range(1.0, 1.6)
            } else if aggressive {
                simulation.rng.range(0.3, 0.5)
            } else {
                simulation.rng.range(0.4, 0.8)
            };
            simulation.tanks[tank_index].brain.reaction = reaction * tuning.reaction;
        }
    };
    // With nobody in sight, a hit bot turns toward its shooter and closes in to find it. A
    // HMMWV is too fragile to charge: it gets the same threat, but its tactics withdraw from
    // `last_seen` or pick a firing point at a safe range instead of driving to the shooter.
    if let Some(target) = target {
        let target_id = simulation.tanks[target].id;
        react_to(simulation, target_id);
        let last_seen = simulation.tank_planar(target);
        let brain = &mut simulation.tanks[tank_index].brain;
        brain.target = target_id;
        brain.memory = if aggressive { 3.0 } else { 1.5 };
        brain.last_seen = last_seen;
        if kind != VehicleKind::Humvee {
            brain.goal = last_seen;
        }
        brain.mode = BotMode::Fight;
    } else if let Some(attacker_id) = attacker_id {
        react_to(simulation, attacker_id);
        let brain = &mut simulation.tanks[tank_index].brain;
        brain.target = attacker_id;
        brain.memory = brain.alarm;
        brain.last_seen = brain.attacked_from;
        if kind != VehicleKind::Humvee {
            brain.goal = brain.attacked_from;
        }
        brain.mode = BotMode::Fight;
    } else if simulation.tanks[tank_index].brain.memory <= 0.0 {
        let brain = &mut simulation.tanks[tank_index].brain;
        brain.target = 0;
        brain.mode = BotMode::Advance;
    }
    let aim_error = simulation.rng.range(-profile.aim_error, profile.aim_error)
        + if easy {
            simulation.rng.range(-0.2, 0.2)
        } else {
            0.0
        };
    simulation.tanks[tank_index].brain.aim_error = aim_error * tuning.aim_error;
    if kind == VehicleKind::Humvee && update_humvee_goal(simulation, tank_index) {
        return;
    }
    let tank = &simulation.tanks[tank_index];
    let max_health = simulation.max_health(tank);
    let multiplier = simulation.ammo_crate_multiplier;
    let mut useful = std::mem::take(&mut simulation.bot_targets.pickups);
    useful.clear();
    useful.extend((0..simulation.pickups.len()).filter(|&p| {
        let pickup = &simulation.pickups[p];
        pickup.available
            && (pickup.kind != PickupKind::Repair
                || tank.hp < max_health * REPAIR_COLLECT_HEALTH_FRACTION)
            && (pickup.kind != PickupKind::Rapid || tank.rapid < EFFECT_REFRESH_SECONDS)
            && pickup
                .kind
                .special_ammo()
                .is_none_or(|ammo| can_collect_ammo(tank, ammo, multiplier))
            && (pickup.kind != PickupKind::Speed || tank.speed < EFFECT_REFRESH_SECONDS)
            && (pickup.kind != PickupKind::Laser || tank.laser < EFFECT_REFRESH_SECONDS)
            && (pickup.kind != PickupKind::Shield
                || tank.shield < EFFECT_REFRESH_SECONDS
                || tank.shield_points < weapon(Weapon::Standard).damage)
    }));
    let pickup_at = |p: usize| Vec2::new(simulation.pickups[p].x, simulation.pickups[p].z);
    let favourite = bot_ammo(tank.brain.personality);
    let nearest = useful
        .iter()
        .copied()
        .find(|&p| simulation.pickups[p].id == tank.brain.pickup_target)
        .or_else(|| {
            best_by(useful.iter().copied(), |&p| {
                -distance(position, pickup_at(p))
                    + if simulation.pickups[p].kind.weapon() == Some(favourite) {
                        PREFERRED_AMMO_DISTANCE_BONUS
                    } else {
                        0.0
                    }
            })
        });
    let hurt = tank.hp < max_health * REPAIR_SEEK_HEALTH_FRACTION;
    let repair = best_by(useful.iter().copied(), |&p| {
        if simulation.pickups[p].kind == PickupKind::Repair {
            -distance(position, pickup_at(p))
        } else {
            f64::NEG_INFINITY
        }
    });
    simulation.bot_targets.pickups = useful;
    let nav_version = tank.brain.nav_version;
    let brain_goal = tank.brain.goal;
    let personality = tank.brain.personality;
    simulation.tanks[tank_index].brain.pickup_target = 0;
    let engaged = target.is_some() || attacker.is_some();
    let pickup_reach = if profile.stationary && engaged {
        5.0
    } else if aggressive {
        7.0
    } else {
        12.0
    };
    if let (true, Some(repair)) = (hurt, repair) {
        let (id, goal) = (simulation.pickups[repair].id, pickup_at(repair));
        let brain = &mut simulation.tanks[tank_index].brain;
        brain.pickup_target = id;
        brain.goal = goal;
        brain.mode = BotMode::Retreat;
    } else if let Some(nearest) = nearest
        && distance(position, pickup_at(nearest)) < pickup_reach
        && (!engaged || preferred == Weapon::Standard)
    {
        let (id, goal) = (simulation.pickups[nearest].id, pickup_at(nearest));
        let brain = &mut simulation.tanks[tank_index].brain;
        brain.pickup_target = id;
        brain.goal = goal;
        brain.mode = BotMode::Pickup;
    } else if simulation.tanks[tank_index].brain.target == 0
        && simulation.tanks[tank_index].brain.memory <= 0.0
    {
        // Keep the chosen patrol destination until arrival instead of flipping
        // between a flank waypoint and a new random destination every decision.
        if previous_mode != BotMode::Advance
            || nav_version == 0
            || distance(position, brain_goal) < 2.0
        {
            let scale = simulation.map_scale();
            let blue = team == Team::Blue;
            let flank = Vec2::new(
                (if blue { 20.0 } else { -20.0 }) * scale,
                [-38.0, 0.0, 38.0][role % 3] * (if blue { 1.0 } else { -1.0 }) * scale,
            );
            let goal = if distance(position, flank) < 4.0 {
                let x = (if blue { 46.0 } else { -46.0 }) * scale;
                Vec2::new(x, simulation.rng.range(-44.0, 44.0) * scale)
            } else {
                flank
            };
            simulation.tanks[tank_index].brain.goal = goal;
        }
    }
    if !easy
        && target.is_none()
        && simulation.tanks[tank_index].brain.mode == BotMode::Advance
        && personality == BotPersonality::Support
        && kind != VehicleKind::Humvee
    {
        let allies = (0..simulation.tanks.len()).filter(|&i| {
            let candidate = &simulation.tanks[i];
            candidate.alive
                && candidate.team == team
                && i != tank_index
                && candidate.brain.personality != BotPersonality::Support
        });
        let closest = best_by(allies, |&i| -distance(position, simulation.tank_planar(i)));
        if let Some(closest) = closest {
            let ally = simulation.tank_planar(closest);
            let brain = &mut simulation.tanks[tank_index].brain;
            brain.goal = Vec2::new(ally.x + if team == Team::Blue { -4.0 } else { 4.0 }, ally.z);
            brain.mode = BotMode::Escort;
        }
    }
    if easy && target.is_none() && simulation.tanks[tank_index].brain.mode == BotMode::Advance {
        let human = simulation.human();
        if human.alive {
            let goal = simulation.body_translation(human.body).planar();
            simulation.tanks[tank_index].brain.goal = goal;
        }
    }
    // A patrol/escort point can land inside cover. Finish at its
    // navigable neighbor rather than stopping short of an impossible destination.
    let goal = simulation.tanks[tank_index].brain.goal;
    if simulation.nav.is_blocked(goal) {
        let nearest = simulation
            .nav
            .point(simulation.nav.nearest(simulation.nav.index(goal)));
        simulation.tanks[tank_index].brain.goal = nearest;
    }
    let brain = &simulation.tanks[tank_index].brain;
    let route_goal = if brain.recovery > 0.0 {
        brain.recovery_goal
    } else {
        brain.goal
    };
    if brain.nav_version != simulation.nav.version
        || (brain.path.is_empty() && distance(position, route_goal) > 0.7)
        || (brain.recovery <= 0.0
            && brain
                .path
                .last()
                .is_some_and(|&last| distance(last, route_goal) > 4.0))
    {
        let brain = &mut simulation.tanks[tank_index].brain;
        simulation
            .nav
            .find_into(position, route_goal, &mut brain.path);
        let nav_version = simulation.nav.version;
        brain.nav_version = nav_version;
        simulation.bot_reroutes += 1;
    }
}
