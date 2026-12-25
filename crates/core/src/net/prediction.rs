//! Client-side prediction of the viewer's own hull.
//!
//! The host sends the viewer its hull ([`HullState`]: the position bit for bit, the rest in
//! units far finer than prediction's tolerances) in the seat message after every snapshot
//! batch. [`TankPredictor`] keeps a small Rapier world (the ground, the arena's
//! cover and the other tanks as the newest snapshot placed them) and drives one hull
//! through the simulation's own drive model at the fixed step, so replaying the inputs
//! the host has not applied yet reproduces what the host will compute. Everything else
//! the host simulates (shells, blasts, debris, pickups, other players' steering) is
//! absent; the client corrects for it when the next snapshot arrives.

use std::collections::{BTreeMap, BTreeSet};
use std::sync::Arc;

use rapier3d::prelude::*;
use serde_json::{Value, json};

use super::hull_prediction::STILL_BODY_SPEED;
use super::own_shots::{CoverCast, CoverHit, PartHit, Struck};
use super::scene_codec::{TIMER_SCALE, VEHICLE_KINDS, index_of};
use super::schema::{NUMBER_BOUND, ReadResult};
use super::wire::{BitReader, BitWriter, WireReader, units};
use crate::sim::simulation::structure_parts;
use crate::sim::structure::{PartSet, Structure, structural, structure_of};
use crate::sim::structure_physics::{
    WHOLE, cap_loose_speed, debris_colliders, part_collider, passes_through, rest_body,
    set_passing_through, unrest_body,
};
use crate::sim::data::vehicle;
use crate::sim::data::{STEP, group};
use crate::sim::projectiles::arena_edge;
use crate::sim::ramming::{RamHull, ThinShape};
use crate::sim::scenery_pieces::lies_under_tracks;
use crate::sim::tree_structure::TREE_STUMP;
use crate::sim::debris_cleanup::DEBRIS_CLEANUP_SECONDS;
use crate::sim::debris_physics::{DebrisMaterial, debris_material};
use crate::sim::math::{Point3, Quat4, Vec2};
use crate::sim::physics::{
    from_vector, interaction_groups, query_filter, to_rotation, to_vector, vector,
};
use crate::sim::render_state::{RenderCover, RenderFragment, RenderState, RenderTank};
use crate::sim::arena::cover_turn;
use crate::sim::simulation::{Simulation, arena_world, cover_parts, fit_arena_floor};
use crate::sim::tank_driving::{Hull, SPEED_BOOST_MULTIPLIER, drive_hull};
use crate::sim::tank_lifecycle::tank_body_parts;
use crate::sim::types::{CoverKind, VehicleKind};
use crate::sim::wrecks::wreck_piece_box;

/// The viewer's hull after one host tick, as the host's physics holds it.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct HullState {
    pub tick: u64,
    pub life: u32,
    pub kind: VehicleKind,
    pub position: Point3,
    pub velocity: Point3,
    /// Angular velocity about Y, the only axis a hull turns on. Its rotation is not sent:
    /// the drive sets it from `heading` before every step.
    pub spin: f64,
    pub heading: f64,
    /// Remaining speed-pickup seconds.
    pub speed: f64,
}

/// The hull's wire units besides its position: a tenth of a millimetre per second, a
/// ten-thousandth of a radian per second of spin, a tenth of a microradian of heading and
/// whole simulation steps of speed pickup, far inside the tolerances a prediction is
/// confirmed within (centimetres per second, milliradians). The position stays Rapier's
/// `f32` bit for bit: the ground contact a replay starts with moves a hull placed even a
/// hundredth of a millimetre off by a millimetre within 200 ms.
const HULL_VELOCITY_SCALE: f64 = 1e4;
const HULL_SPIN_SCALE: f64 = 1e4;
const HULL_HEADING_SCALE: f64 = 1e7;
const HULL_SPEED_SCALE: f64 = TIMER_SCALE;
/// Moving bodies' velocity in millimetres per second and spin in milliradians per
/// second: their poses replicate in centimetres/5 mm, and keeping mm/s preserves exact
/// moving-body prediction fidelity.
const BODY_MOTION_SCALE: f64 = 1e3;
/// Golomb-Rice parameters for the 9 masked `HullState` delta slots (`dvx`, `dvy`, `dvz`,
/// `dspin`, `dpx`, `dpy`, `dpz`, `dhead`, `speed`), shared by writer and reader.
const HULL_DELTA_RICE_K: [u32; 9] = [8, 6, 8, 6, 5, 6, 5, 0, 0];

const _: () = assert!(VEHICLE_KINDS.len() <= (1 << 2));
const _: () = assert!(MAX_MOVING_BODIES <= (1 << 5));

/// Gravity delta on a moving body's vertical velocity in one tick (`22.0 / 60.0 * 1000.0`).
const BODY_GRAVITY_UNITS: i64 = 367;

/// Second-order velocity, spin, position-ULP and heading motion carried across seat messages.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct HullMotion {
    pub dvx: i64,
    pub dvz: i64,
    pub dspin: i64,
    pub dpx: i64,
    pub dpz: i64,
    pub dhead: i64,
}

fn put_f32s_bits(bw: &mut BitWriter<'_>, point: Point3) {
    for value in [point.x, point.y, point.z] {
        bw.put_bytes(&(value as f32).to_le_bytes());
    }
}

fn read_f32_bits(br: &mut BitReader<'_>) -> ReadResult<f64> {
    let bytes = br.read_bytes_vec(4)?;
    let value = f32::from_le_bytes(bytes.try_into().expect("four bytes"));
    if value.is_finite() {
        Ok(value as f64)
    } else {
        Err("Invalid hull number".into())
    }
}

fn read_fixed_bits(br: &mut BitReader<'_>, k: u32, scale: f64) -> ReadResult<f64> {
    let value = br.read_rice_signed(k)? as f64 / scale;
    if value.abs() <= NUMBER_BOUND {
        Ok(value)
    } else {
        Err("Invalid hull number".into())
    }
}

fn expected_speed_units(previous: f64) -> i64 {
    let prev = units(previous, HULL_SPEED_SCALE);
    if prev > 0 { prev - 1 } else { 0 }
}

/// Where a coordinate at `position` is after one step at `velocity`, as the `f32` the
/// physics holds.
fn moved_on(position: f64, velocity: f64) -> f32 {
    (position + velocity * STEP) as f32
}

/// An `f32` as an integer in the order of the values, so close values differ by little
/// even across zero.
fn f32_order(value: f32) -> i64 {
    let bits = value.to_bits() as i32;
    i64::from(if bits < 0 { bits ^ i32::MAX } else { bits })
}

fn f32_from_order(order: i64) -> Option<f32> {
    let order = i32::try_from(order).ok()?;
    let bits = if order < 0 { order ^ i32::MAX } else { order };
    Some(f32::from_bits(bits as u32))
}

impl HullState {
    /// The live tank at `tank_index` after tick `tick`; `None` for a wreck.
    pub fn capture(simulation: &Simulation, tank_index: usize, tick: u64) -> Option<Self> {
        let tank = &simulation.tanks[tank_index];
        if !tank.alive {
            return None;
        }
        let body = &simulation.world.bodies[tank.body];
        Some(Self {
            tick,
            life: tank.life,
            kind: tank.kind,
            position: from_vector(body.translation()),
            velocity: from_vector(body.linvel()),
            spin: body.angvel().y as f64,
            heading: tank.heading,
            speed: tank.speed,
        })
    }

    /// The hull as a reader of its wire form holds it: every field rounded to its unit.
    /// The previous hull a writer codes the next one against must be this, as its reader's
    /// is.
    pub fn as_sent(&self) -> Self {
        let sent = |value: f64, scale: f64| units(value, scale) as f64 / scale;
        let point = |p: Point3, scale: f64| {
            Point3::new(sent(p.x, scale), sent(p.y, scale), sent(p.z, scale))
        };
        Self {
            position: Point3::new(
                self.position.x as f32 as f64,
                self.position.y as f32 as f64,
                self.position.z as f32 as f64,
            ),
            velocity: point(self.velocity, HULL_VELOCITY_SCALE),
            spin: sent(self.spin, HULL_SPIN_SCALE),
            heading: sent(self.heading, HULL_HEADING_SCALE),
            speed: sent(self.speed, HULL_SPEED_SCALE),
            ..*self
        }
    }

    /// Whether this hull may be written as a change from `previous`: the same tank life.
    pub fn continues(&self, previous: &HullState) -> bool {
        self.life == previous.life && self.kind == previous.kind
    }

    /// The wire form, without the tick (standalone byte-aligned wrapper for tests).
    pub fn write(&self, previous: Option<&HullState>, out: &mut Vec<u8>) {
        let mut motion = HullMotion::default();
        let mut bw = BitWriter::new(out);
        self.write_bits(previous, &mut motion, &mut bw);
        bw.finish();
    }

    /// Reads a standalone hull [`write`](Self::write) wrote.
    pub fn read(
        reader: &mut WireReader<'_>,
        previous: Option<&HullState>,
        tick: u64,
    ) -> ReadResult<Self> {
        let mut motion = HullMotion::default();
        let mut br = BitReader::new(reader.rest());
        let hull = Self::read_bits(&mut br, previous, &mut motion, tick)?;
        br.finish()?;
        reader.bytes(reader.rest().len())?;
        Ok(hull)
    }

    /// Bit-packed wire form of the hull: whole, or 9-bit masked Golomb-Rice deltas with
    /// 2nd-order velocity/spin motion and `f32` ULP position residuals.
    pub fn write_bits(
        &self,
        previous: Option<&HullState>,
        motion: &mut HullMotion,
        bw: &mut BitWriter<'_>,
    ) {
        let Some(previous) = previous else {
            *motion = HullMotion::default();
            bw.put_varint(u64::from(self.life));
            bw.put_bits(index_of(&VEHICLE_KINDS, self.kind) as u64, 2);
            put_f32s_bits(bw, self.position);
            bw.put_rice_signed(units(self.velocity.x, HULL_VELOCITY_SCALE), 3);
            bw.put_rice_signed(units(self.velocity.y, HULL_VELOCITY_SCALE), 2);
            bw.put_rice_signed(units(self.velocity.z, HULL_VELOCITY_SCALE), 3);
            bw.put_rice_signed(units(self.spin, HULL_SPIN_SCALE), 2);
            bw.put_rice_signed(units(self.heading, HULL_HEADING_SCALE), 5);
            bw.put_rice_signed(units(self.speed, HULL_SPEED_SCALE), 2);
            return;
        };
        let sent = self.as_sent();
        let dvx = units(sent.velocity.x, HULL_VELOCITY_SCALE)
            .saturating_sub(units(previous.velocity.x, HULL_VELOCITY_SCALE));
        let dvy = units(sent.velocity.y, HULL_VELOCITY_SCALE)
            .saturating_sub(units(previous.velocity.y, HULL_VELOCITY_SCALE));
        let dvz = units(sent.velocity.z, HULL_VELOCITY_SCALE)
            .saturating_sub(units(previous.velocity.z, HULL_VELOCITY_SCALE));
        let dspin = units(sent.spin, HULL_SPIN_SCALE)
            .saturating_sub(units(previous.spin, HULL_SPIN_SCALE));
        let dpx = f32_order(sent.position.x as f32)
            - f32_order(moved_on(previous.position.x, sent.velocity.x));
        let dpy = f32_order(sent.position.y as f32)
            - f32_order(moved_on(previous.position.y, sent.velocity.y));
        let dpz = f32_order(sent.position.z as f32)
            - f32_order(moved_on(previous.position.z, sent.velocity.z));
        let dhead = units(sent.heading, HULL_HEADING_SCALE)
            .saturating_sub(units(previous.heading + sent.spin * STEP, HULL_HEADING_SCALE));
        let deltas = [
            dvx.saturating_sub(motion.dvx),
            dvy,
            dvz.saturating_sub(motion.dvz),
            dspin.saturating_sub(motion.dspin),
            dpx.saturating_sub(motion.dpx),
            dpy,
            dpz.saturating_sub(motion.dpz),
            dhead.saturating_sub(motion.dhead),
            units(sent.speed, HULL_SPEED_SCALE)
                .saturating_sub(expected_speed_units(previous.speed)),
        ];
        *motion = HullMotion {
            dvx,
            dvz,
            dspin,
            dpx,
            dpz,
            dhead,
        };
        let mut mask = 0u64;
        for (i, &d) in deltas.iter().enumerate() {
            if d != 0 {
                mask |= 1 << i;
            }
        }
        bw.put_bits(mask, 9);
        for (i, &d) in deltas.iter().enumerate() {
            if d != 0 {
                if i == 7 {
                    bw.put_compact_signed(d);
                } else {
                    bw.put_rice_signed(d, HULL_DELTA_RICE_K[i]);
                }
            }
        }
    }

    /// Reads a bit-packed hull [`write_bits`](Self::write_bits) wrote.
    pub fn read_bits(
        br: &mut BitReader<'_>,
        previous: Option<&HullState>,
        motion: &mut HullMotion,
        tick: u64,
    ) -> ReadResult<Self> {
        let Some(previous) = previous else {
            *motion = HullMotion::default();
            let life = br.varint32()?;
            let kind = VEHICLE_KINDS
                .get(br.read_bits(2)? as usize)
                .ok_or("Invalid hull kind")?
                .1;
            return Ok(Self {
                tick,
                life,
                kind,
                position: Point3::new(
                    read_f32_bits(br)?,
                    read_f32_bits(br)?,
                    read_f32_bits(br)?,
                ),
                velocity: Point3::new(
                    read_fixed_bits(br, 3, HULL_VELOCITY_SCALE)?,
                    read_fixed_bits(br, 2, HULL_VELOCITY_SCALE)?,
                    read_fixed_bits(br, 3, HULL_VELOCITY_SCALE)?,
                ),
                spin: read_fixed_bits(br, 2, HULL_SPIN_SCALE)?,
                heading: read_fixed_bits(br, 5, HULL_HEADING_SCALE)?,
                speed: read_fixed_bits(br, 2, HULL_SPEED_SCALE)?,
            });
        };
        let mask = br.read_bits(9)?;
        let mut deltas = [0i64; 9];
        for i in 0..9 {
            if mask & (1 << i) != 0 {
                deltas[i] = if i == 7 {
                    br.read_compact_signed()?
                } else {
                    br.read_rice_signed(HULL_DELTA_RICE_K[i])?
                };
            }
        }
        let dvx = motion.dvx.checked_add(deltas[0]).ok_or("Invalid hull number")?;
        let dvy = deltas[1];
        let dvz = motion.dvz.checked_add(deltas[2]).ok_or("Invalid hull number")?;
        let dspin = motion.dspin.checked_add(deltas[3]).ok_or("Invalid hull number")?;
        let dpx = motion.dpx.checked_add(deltas[4]).ok_or("Invalid hull number")?;
        let dpy = deltas[5];
        let dpz = motion.dpz.checked_add(deltas[6]).ok_or("Invalid hull number")?;
        let dhead = motion.dhead.checked_add(deltas[7]).ok_or("Invalid hull number")?;
        let checked_fixed = |base: i64, delta: i64, scale: f64| -> ReadResult<f64> {
            let value = base.checked_add(delta).ok_or("Invalid hull number")? as f64 / scale;
            if value.abs() <= NUMBER_BOUND {
                Ok(value)
            } else {
                Err("Invalid hull number".into())
            }
        };
        let velocity = Point3::new(
            checked_fixed(units(previous.velocity.x, HULL_VELOCITY_SCALE), dvx, HULL_VELOCITY_SCALE)?,
            checked_fixed(units(previous.velocity.y, HULL_VELOCITY_SCALE), dvy, HULL_VELOCITY_SCALE)?,
            checked_fixed(units(previous.velocity.z, HULL_VELOCITY_SCALE), dvz, HULL_VELOCITY_SCALE)?,
        );
        let spin = checked_fixed(units(previous.spin, HULL_SPIN_SCALE), dspin, HULL_SPIN_SCALE)?;
        let coordinate = |before: f64, vel: f64, step_delta: i64| -> ReadResult<f64> {
            let order = f32_order(moved_on(before, vel))
                .checked_add(step_delta)
                .ok_or("Invalid hull number")?;
            match f32_from_order(order) {
                Some(value) if value.is_finite() => Ok(value as f64),
                _ => Err("Invalid hull number".into()),
            }
        };
        let position = Point3::new(
            coordinate(previous.position.x, velocity.x, dpx)?,
            coordinate(previous.position.y, velocity.y, dpy)?,
            coordinate(previous.position.z, velocity.z, dpz)?,
        );
        let heading = checked_fixed(
            units(previous.heading + spin * STEP, HULL_HEADING_SCALE),
            dhead,
            HULL_HEADING_SCALE,
        )?;
        let speed = checked_fixed(
            expected_speed_units(previous.speed),
            deltas[8],
            HULL_SPEED_SCALE,
        )?;
        *motion = HullMotion {
            dvx,
            dvz,
            dspin,
            dpx,
            dpz,
            dhead,
        };
        Ok(Self {
            tick,
            life: previous.life,
            kind: previous.kind,
            position,
            velocity,
            spin,
            heading,
            speed,
        })
    }

    /// A readable form for the development wire log.
    pub fn to_json(&self) -> Value {
        let point = |p: Point3| json!([p.x, p.y, p.z]);
        json!({
            "tick": self.tick,
            "life": self.life,
            "kind": self.kind.as_str(),
            "p": point(self.position),
            "v": point(self.velocity),
            "spin": self.spin,
            "heading": self.heading,
            "speed": self.speed,
        })
    }
}

/// Which replicated record a [`MovingBody`] is.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BodyKind {
    /// Movable cover: a drum, a crate, a tank trap.
    Cover,
    /// A piece of solid debris.
    Fragment,
}

/// Bodies this close to the viewer's hull, and awake, travel with its hull, metres.
pub const MOVING_BODY_REACH: f64 = 8.0;
/// Most moving bodies one snapshot carries.
pub const MAX_MOVING_BODIES: usize = 16;

/// A body moving near the viewer's hull, with its velocity as the host's physics holds
/// it, so prediction carries it on from its replicated pose instead of from rest. The
/// replicated scene sends poses, not velocities.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct MovingBody {
    pub kind: BodyKind,
    pub id: u32,
    pub velocity: Point3,
    pub spin: Point3,
}

/// One awake body [`MovingBody::capture_near`] may send, and where it is on the plane.
#[derive(Clone, Copy, Debug)]
struct MovingCandidate {
    body: MovingBody,
    place: Vec2,
}

/// The awake movable cover and solid debris of one tick, in the order
/// [`MovingBody::capture_near`] lists them, read once for every seat a batch goes to:
/// most bodies sleep, so each seat then measures only the few that move.
#[derive(Clone, Debug, Default)]
pub struct MovingBodies {
    candidates: Vec<MovingCandidate>,
    /// Distances to one seat's hull, while its bodies are sorted, and the nearest.
    gaps: Vec<(u64, usize)>,
    nearest: Vec<MovingBody>,
}

impl MovingBodies {
    /// Reads the awake bodies of `simulation` as it stands.
    pub fn collect(&mut self, simulation: &Simulation) {
        self.candidates.clear();
        let candidates = &mut self.candidates;
        // A cottage's loose parts hang off the ground centre of the cottage they fell
        // from: they are as far as their centre of mass.
        let mut awake = |kind: BodyKind, id: u32, handle: RigidBodyHandle, loose_parts: bool| {
            let Some(body) = simulation.world.bodies.get(handle) else {
                return;
            };
            if body.is_sleeping() {
                return;
            }
            let velocity = from_vector(body.linvel());
            let spin = from_vector(body.angvel());
            let speed_sq =
                velocity.x * velocity.x + velocity.y * velocity.y + velocity.z * velocity.z;
            let spin_sq = spin.x * spin.x + spin.y * spin.y + spin.z * spin.z;
            let limit_sq = STILL_BODY_SPEED * STILL_BODY_SPEED;
            if speed_sq < limit_sq && spin_sq < limit_sq {
                return;
            }
            let place = from_vector(if loose_parts {
                body.center_of_mass()
            } else {
                body.translation()
            })
            .planar();
            candidates.push(MovingCandidate {
                body: MovingBody {
                    kind,
                    id,
                    velocity,
                    spin,
                },
                place,
            });
        };
        for &index in &simulation.movable_covers {
            let cover = &simulation.covers[index];
            if cover.alive {
                awake(BodyKind::Cover, cover.id, cover.body, false);
            }
        }
        for fragment in &simulation.fragments {
            let loose_parts = fragment.structure.is_some();
            if fragment.wreck.is_some() || fragment.dimensions.is_some() || loose_parts {
                awake(BodyKind::Fragment, fragment.id, fragment.body, loose_parts);
            }
        }
    }

    /// The collected bodies within [`MOVING_BODY_REACH`] of the live tank at `tank_index`,
    /// nearest first, at most [`MAX_MOVING_BODIES`] ([`MovingBody::capture_near`]).
    pub fn near(&mut self, simulation: &Simulation, tank_index: usize, out: &mut Vec<MovingBody>) {
        out.clear();
        let tank = &simulation.tanks[tank_index];
        if !tank.alive {
            return;
        }
        let at = simulation.body_translation(tank.body).planar();
        let gaps = &mut self.gaps;
        gaps.clear();
        for candidate in &self.candidates {
            let gap = crate::sim::math::distance(candidate.place, at);
            if gap > MOVING_BODY_REACH {
                continue;
            }
            gaps.push((gap.to_bits(), out.len()));
            out.push(candidate.body);
        }
        if out.len() > MAX_MOVING_BODIES {
            // Distances are never negative, and such doubles order as their bits do; the
            // listed order breaks ties, as a stable sort by distance does.
            gaps.sort_unstable();
            gaps.truncate(MAX_MOVING_BODIES);
            let nearest = &mut self.nearest;
            nearest.clear();
            nearest.extend(gaps.iter().map(|&(_, index)| out[index]));
            std::mem::swap(out, nearest);
        }
    }
}

impl MovingBody {
    /// The awake movable cover and solid debris within [`MOVING_BODY_REACH`] of the live
    /// tank at `tank_index`, nearest first, at most [`MAX_MOVING_BODIES`].
    pub fn capture_near(simulation: &Simulation, tank_index: usize, out: &mut Vec<MovingBody>) {
        let mut bodies = MovingBodies::default();
        bodies.collect(simulation);
        bodies.near(simulation, tank_index, out);
    }

    /// This body as a reader of its wire form holds it.
    pub fn as_sent(&self) -> Self {
        let sent = |value: f64| units(value, BODY_MOTION_SCALE) as f64 / BODY_MOTION_SCALE;
        let point = |p: Point3| Point3::new(sent(p.x), sent(p.y), sent(p.z));
        Self {
            kind: self.kind,
            id: self.id,
            velocity: point(self.velocity),
            spin: point(self.spin),
        }
    }

    /// Bit-packed wire form, coded as masked deltas against the matching entry of `previous`
    /// with gravity prediction on falling bodies.
    pub fn write_bits(&self, previous: &[MovingBody], bw: &mut BitWriter<'_>) {
        let found = previous
            .iter()
            .position(|body| body.kind == self.kind && body.id == self.id);
        if !previous.is_empty() {
            bw.put_bit(found.is_some());
        }
        let held = if let Some(idx) = found {
            let bits = if previous.len() <= 1 {
                0
            } else {
                (previous.len() - 1).ilog2() + 1
            };
            bw.put_bits(idx as u64, bits);
            Some(&previous[idx])
        } else {
            bw.put_bit(matches!(self.kind, BodyKind::Fragment));
            bw.put_rice_unsigned(u64::from(self.id), 5);
            None
        };
        let pred = |body: Option<&MovingBody>| -> [i64; 6] {
            let Some(b) = body else {
                return [0; 6];
            };
            let vy = units(b.velocity.y, BODY_MOTION_SCALE);
            let pred_vy = if vy != 0 { vy - BODY_GRAVITY_UNITS } else { 0 };
            [
                units(b.velocity.x, BODY_MOTION_SCALE),
                pred_vy,
                units(b.velocity.z, BODY_MOTION_SCALE),
                units(b.spin.x, BODY_MOTION_SCALE),
                units(b.spin.y, BODY_MOTION_SCALE),
                units(b.spin.z, BODY_MOTION_SCALE),
            ]
        };
        let base = pred(held);
        let cur = [
            units(self.velocity.x, BODY_MOTION_SCALE),
            units(self.velocity.y, BODY_MOTION_SCALE),
            units(self.velocity.z, BODY_MOTION_SCALE),
            units(self.spin.x, BODY_MOTION_SCALE),
            units(self.spin.y, BODY_MOTION_SCALE),
            units(self.spin.z, BODY_MOTION_SCALE),
        ];
        let mut deltas = [0i64; 6];
        let mut mask = 0u64;
        for i in 0..6 {
            deltas[i] = cur[i].saturating_sub(base[i]);
            if deltas[i] != 0 {
                mask |= 1 << i;
            }
        }
        bw.put_bits(mask, 6);
        for (i, &d) in deltas.iter().enumerate() {
            if mask & (1 << i) != 0 {
                bw.put_compact_signed(d);
            }
        }
    }

    /// Reads a bit-packed moving body, applying masked deltas onto `previous`.
    pub fn read_bits(br: &mut BitReader<'_>, previous: &[MovingBody]) -> ReadResult<Self> {
        let is_prev = !previous.is_empty() && br.read_bit()?;
        let (kind, id, held) = if is_prev {
            let bits = if previous.len() <= 1 {
                0
            } else {
                (previous.len() - 1).ilog2() + 1
            };
            let idx = br.read_bits(bits)? as usize;
            let body = previous.get(idx).ok_or("Invalid moving body")?;
            (body.kind, body.id, Some(body))
        } else {
            let kind = if br.read_bit()? {
                BodyKind::Fragment
            } else {
                BodyKind::Cover
            };
            let id = u32::try_from(br.read_rice_unsigned(5)?).map_err(|_| "Invalid moving body")?;
            (kind, id, None)
        };
        let base = if let Some(b) = held {
            let vy = units(b.velocity.y, BODY_MOTION_SCALE);
            let pred_vy = if vy != 0 { vy - BODY_GRAVITY_UNITS } else { 0 };
            [
                units(b.velocity.x, BODY_MOTION_SCALE),
                pred_vy,
                units(b.velocity.z, BODY_MOTION_SCALE),
                units(b.spin.x, BODY_MOTION_SCALE),
                units(b.spin.y, BODY_MOTION_SCALE),
                units(b.spin.z, BODY_MOTION_SCALE),
            ]
        } else {
            [0; 6]
        };
        let mask = br.read_bits(6)?;
        let mut vals = [0.0f64; 6];
        for i in 0..6 {
            let delta = if mask & (1 << i) != 0 {
                br.read_compact_signed()?
            } else {
                0
            };
            let val = base[i]
                .checked_add(delta)
                .ok_or("Invalid moving body")? as f64
                / BODY_MOTION_SCALE;
            if val.abs() > NUMBER_BOUND {
                return Err("Invalid moving body".into());
            }
            vals[i] = val;
        }
        Ok(Self {
            kind,
            id,
            velocity: Point3::new(vals[0], vals[1], vals[2]),
            spin: Point3::new(vals[3], vals[4], vals[5]),
        })
    }

    /// A readable form for the development wire log.
    pub fn to_json(&self) -> Value {
        let point = |p: Point3| json!([p.x, p.y, p.z]);
        json!({
            "kind": match self.kind {
                BodyKind::Cover => "cover",
                BodyKind::Fragment => "fragment",
            },
            "id": self.id,
            "v": point(self.velocity),
            "spin": point(self.spin),
        })
    }
}

/// The predicted hull after a step.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PredictedPose {
    pub position: Point3,
    pub velocity: Point3,
    pub heading: f64,
    /// Remaining speed-pickup seconds.
    pub speed: f64,
}

struct PredictedHull {
    body: RigidBodyHandle,
    life: u32,
    hull: Hull,
    speed: f64,
}

/// How a replicated cover stands in the predicted world; a change rebuilds its body.
#[derive(Clone, Copy, Debug, PartialEq)]
enum CoverForm {
    Standing,
    /// A structure's standing parts: those not in the set.
    Parts(PartSet),
}

struct CoverBody {
    body: RigidBodyHandle,
    form: CoverForm,
    movable: bool,
    /// What a shell striking it shows.
    struck: Struck,
    /// A structure's layout, and its parts that took damage.
    layout: Option<Arc<Structure>>,
    cracked: PartSet,
    /// Where it stands and the radius a hull meets it at, if a hull runs it down
    /// (`sim::ramming`).
    thin: Option<(Vec2, f64)>,
    /// The scene sync that last found its record.
    seen: u64,
}

/// What a body of the predicted world stands for, kept in its user data, so a contact or
/// a query finds the record behind a body without searching for it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Owner {
    Tank(u32),
    Cover(u32),
    Debris(u32),
}

const TANK_BODY: u128 = 1 << 64;
const COVER_BODY: u128 = 2 << 64;
const DEBRIS_BODY: u128 = 3 << 64;

impl Owner {
    fn user_data(self) -> u128 {
        match self {
            Owner::Tank(id) => TANK_BODY | u128::from(id),
            Owner::Cover(id) => COVER_BODY | u128::from(id),
            Owner::Debris(id) => DEBRIS_BODY | u128::from(id),
        }
    }

    /// The owner a body's user data names; none for the viewer's hull and the ground.
    fn of(user_data: u128) -> Option<Owner> {
        let id = user_data as u32;
        match user_data & !u128::from(u32::MAX) {
            TANK_BODY => Some(Owner::Tank(id)),
            COVER_BODY => Some(Owner::Cover(id)),
            DEBRIS_BODY => Some(Owner::Debris(id)),
            _ => None,
        }
    }
}

/// What the viewer's hull touched in a predicted step, for the correction statistics.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct HullContacts {
    pub tank: bool,
    pub movable_cover: bool,
    pub debris: bool,
    /// Standing cover or a stump.
    pub cover: bool,
}

impl HullContacts {
    pub fn add(&mut self, other: HullContacts) {
        self.tank |= other.tank;
        self.movable_cover |= other.movable_cover;
        self.debris |= other.debris;
        self.cover |= other.cover;
    }
}

/// A replicated record whose body the predicted world moves: another tank, movable cover
/// or a piece of solid debris.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Moved {
    Tank(u32),
    Cover(u32),
    Fragment(u32),
}

/// A moved body's pose in the predicted world.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct BodyPose {
    pub position: Point3,
    pub rotation: Quat4,
    /// A tank's hull heading.
    pub heading: f64,
    pub velocity: Point3,
    /// Asleep or all but still.
    pub resting: bool,
    /// A structure's fallen piece passing through what stands, as the host lets it.
    pub passes_through: bool,
}

/// Debris this far from the viewer's hull (metres) joins the predicted world: farther
/// than the hull can drive in a prediction window.
const DEBRIS_REACH: f64 = 12.0;

/// How far, in metres, a held piece of debris or movable cover may lie from its
/// replicated position and still count as where the scene has it: `sync_bodies` and
/// `sync_covers` place it there exactly, up to the `f32` of the physics world.
const BODY_POSE_TOLERANCE: f64 = 0.01;

/// How far, in radians, a held piece of debris or movable cover may turn from its
/// replicated rotation and still count as the scene has it, for the same reason.
const BODY_TURN_TOLERANCE: f64 = 0.01;

/// A tank stays in the predicted world until it is this much (metres) beyond the reach
/// it joined within, so one driving along its edge does not leave and join again at
/// every snapshot.
const TANK_REACH_HYSTERESIS: f64 = 4.0;

/// Which other tanks a scene sync puts in the predicted world: those the viewer's hull
/// could come within `near` of before the world is matched to a scene again. Stepping
/// every live tank in the arena cost a client most of its prediction (a pilot's frame on
/// the Stress Grid), while only those that can meet the hull, or come close enough to
/// be drawn in the present, change what the prediction shows.
#[derive(Clone, Copy, Debug)]
pub struct TankReach<'a> {
    /// Where the viewer's hull is at the sync.
    pub around: Point3,
    /// The distance between centres within which another tank counts (metres).
    pub near: f64,
    /// The fastest the hull can move until the next sync (m/s).
    pub speed: f64,
    /// How long the predicted world runs before the next sync (s).
    pub seconds: f64,
    /// Tanks that stay whatever their distance: those drawn from the predicted world.
    pub held: &'a [u32],
}

/// The fastest a tank of `kind` moving at `velocity` can go over a prediction: its drive
/// speed (with a speed pickup if it has one) or faster if something threw it (m/s).
pub fn top_speed(kind: VehicleKind, boosted: bool, velocity: Point3) -> f64 {
    let drive = vehicle(kind).speed * if boosted { SPEED_BOOST_MULTIPLIER } else { 1.0 };
    drive.max(velocity.x.hypot(velocity.z))
}

/// The farthest (m) a structure's fallen part reaches from the ground centre of the
/// structure it fell from, which its body is placed by: a watchtower's roof corner over
/// a footing, farther than a cottage's eaves.
const STRUCTURE_DEBRIS_OFFSET: f64 = 9.5;
/// A body slower than this (m/s and rad/s) counts as resting.
const RESTING_SPEED: f64 = 0.05;

/// A piece of solid debris in the predicted world.
struct DebrisBody {
    body: RigidBodyHandle,
    seen: u64,
    /// Held at rest for good, as the host holds a structure's piece.
    rested: bool,
    /// A structure's fallen parts, whose speed the host caps while they are loose.
    structure: bool,
    /// Passing through what stands, as the host lets the piece.
    through: bool,
}

struct OtherTank {
    body: RigidBodyHandle,
    life: u32,
    hull: Hull,
    speed: f64,
    /// The move input of the newest snapshot; prediction holds it.
    drive: Vec2,
    /// The scene sync that last found it alive.
    seen: u64,
}

/// The viewer's hull in a world of the arena's cover and the other tanks.
pub struct TankPredictor {
    world: PhysicsWorld,
    hull: Option<PredictedHull>,
    // Ordered by id: they are walked to remove bodies and drive the other tanks, and the
    // order bodies leave and join the world decides its handles and its solver's order,
    // so a hashed order made each run of the same frames predict a little differently.
    covers: BTreeMap<u32, CoverBody>,
    /// The covers with a [`CoverBody::thin`] shape, which every step checks the hull
    /// against: a few dozen among hundreds of covers.
    thin_covers: BTreeSet<u32>,
    tanks: BTreeMap<u32, OtherTank>,
    debris: BTreeMap<u32, DebrisBody>,
    /// Counts scene syncs, to find replicated records that disappeared.
    sync: u64,
    /// Storage reused for their ids.
    gone: Vec<u32>,
    /// Storage reused for the colliders of a structure's parts that broke.
    broken: Vec<ColliderHandle>,
    /// Where the scene's shells leave its arena.
    arena_edge: f64,
    /// The scene's map scale its ground slab is fitted to.
    floor_scale: f64,
}

impl Default for TankPredictor {
    fn default() -> Self {
        Self {
            world: arena_world(1.0),
            hull: None,
            covers: BTreeMap::new(),
            thin_covers: BTreeSet::new(),
            tanks: BTreeMap::new(),
            debris: BTreeMap::new(),
            sync: 0,
            gone: Vec::new(),
            broken: Vec::new(),
            arena_edge: arena_edge(1.0),
            floor_scale: 1.0,
        }
    }
}

impl TankPredictor {
    /// Matches the obstacles to a received scene: standing cover and stumps, movable
    /// cover at its replicated pose, and every live tank other than the viewer's.
    pub fn sync_scene(&mut self, state: &RenderState) {
        self.sync_scene_ahead(state, 0.0, None);
    }

    /// Like [`Self::sync_scene`] for a world `seconds` ahead of the scene: the other tanks
    /// are carried that far along their velocities. With a `reach`, only the tanks within
    /// it join (or stay in) the world.
    pub fn sync_scene_ahead(
        &mut self,
        state: &RenderState,
        seconds: f64,
        reach: Option<&TankReach<'_>>,
    ) {
        self.sync_covers(state);
        self.sync_tanks(state, seconds, reach);
    }

    /// Matches the cover to a received scene: standing cover and stumps, and movable cover
    /// at its replicated pose.
    pub fn sync_covers(&mut self, state: &RenderState) {
        self.arena_edge = arena_edge(state.map_scale);
        if self.floor_scale != state.map_scale {
            self.floor_scale = state.map_scale;
            fit_arena_floor(&mut self.world, state.map_scale);
        }
        self.sync += 1;
        let sync = self.sync;
        for cover in &state.covers {
            let Some(form) = cover_form(cover) else {
                continue;
            };
            let current = self.covers.get(&cover.id).map(|existing| existing.form);
            if current != Some(form) && !self.break_parts(cover.id, form) {
                let mut layout = None;
                if let Some(old) = self.remove_cover(cover.id) {
                    layout = old.layout;
                }
                // A structure's layout is built once; a break only changes its parts.
                let layout = layout.or_else(|| {
                    let (x, z, w, d) = (cover.x, cover.z, cover.w, cover.d);
                    let (join, plan) = (cover.timber_join, cover.house_plan);
                    structure_of(cover.kind, x, z, w, d, cover.h, join, plan, cover.color)
                });
                let body = self.insert_cover(cover, form, layout.as_deref());
                self.world.bodies[body].user_data = Owner::Cover(cover.id).user_data();
                let movable = cover.kind.movable();
                let thin = thin_cover(cover);
                if thin.is_some() {
                    self.thin_covers.insert(cover.id);
                }
                self.covers.insert(
                    cover.id,
                    CoverBody {
                        body,
                        form,
                        movable,
                        struck: Struck {
                            kind: cover.kind,
                            color: cover.color,
                            height: cover.h,
                        },
                        layout,
                        cracked: PartSet::EMPTY,
                        thin,
                        seen: sync,
                    },
                );
            }
            let existing = self.covers.get_mut(&cover.id).expect("inserted above");
            existing.seen = sync;
            existing.cracked = cover.cracked;
            if existing.movable {
                // Movable cover rests where the host last had it; contact wakes it.
                let body = &mut self.world.bodies[self.covers[&cover.id].body];
                body.set_translation(to_vector(cover.position), false);
                body.set_rotation(to_rotation(cover.rotation), false);
                body.set_linvel(Vector::ZERO, false);
                body.set_angvel(Vector::ZERO, false);
                body.sleep();
            }
        }
        self.gone.extend(
            self.covers
                .iter()
                .filter(|(_, cover)| cover.seen != sync)
                .map(|(id, _)| *id),
        );
        let mut gone = std::mem::take(&mut self.gone);
        for id in gone.drain(..) {
            self.remove_cover(id);
        }
        self.gone = gone;
    }

    /// Takes a cover out of the predicted world.
    fn remove_cover(&mut self, id: u32) -> Option<CoverBody> {
        let old = self.covers.remove(&id)?;
        self.world.remove_body(old.body);
        self.thin_covers.remove(&id);
        Some(old)
    }

    /// Takes the parts that broke out of a structure standing as its parts, as the host
    /// takes their colliders out, when `form` only adds broken parts to the ones it had.
    /// Returns false, changing nothing, when the structure needs building again: it stood
    /// whole (one collider) or a rebuild restored parts.
    fn break_parts(&mut self, id: u32, form: CoverForm) -> bool {
        let Some(existing) = self.covers.get_mut(&id) else {
            return false;
        };
        let (CoverForm::Parts(held), CoverForm::Parts(broken)) = (existing.form, form) else {
            return false;
        };
        let Some(layout) = existing.layout.as_deref() else {
            return false;
        };
        if (layout.whole && held.is_empty()) || held.union(&broken) != broken {
            return false;
        }
        self.broken.clear();
        self.broken.extend(
            self.world.bodies[existing.body]
                .colliders()
                .iter()
                .copied()
                .filter(|&collider| {
                    let part = self.world.colliders[collider].user_data as usize;
                    broken.contains(part) && !held.contains(part)
                }),
        );
        for collider in self.broken.drain(..) {
            self.world.remove_collider(collider);
        }
        existing.form = form;
        true
    }

    /// Matches what moves to a received scene: the bodies the host reported moving near the
    /// hull carry on at their velocities (the rest of the movable cover rests), and the
    /// solid debris within [`DEBRIS_REACH`] of `around` joins the world at its replicated
    /// pose. Call after [`sync_scene`](Self::sync_scene) with the same scene.
    pub fn sync_bodies(&mut self, state: &RenderState, bodies: &[MovingBody], around: Point3) {
        let sync = self.sync;
        let moving = |kind: BodyKind, id: u32| {
            bodies
                .iter()
                .find(|body| body.kind == kind && body.id == id)
        };
        for moved in bodies.iter().filter(|body| body.kind == BodyKind::Cover) {
            if let Some(cover) = self.covers.get(&moved.id).filter(|cover| cover.movable) {
                let body = &mut self.world.bodies[cover.body];
                body.set_linvel(to_vector(moved.velocity), true);
                body.set_angvel(to_vector(moved.spin), true);
            }
        }
        for fragment in &state.fragments {
            if !debris_within(fragment, around) {
                continue;
            }
            if !self.debris.contains_key(&fragment.id) {
                let colliders = match (fragment.structure_id, fragment.structure_parts) {
                    // A structure's fallen parts: the replicated set gives their shapes,
                    // from the structure's layout.
                    (Some(structure), Some(parts)) => {
                        let Some(layout) = self
                            .covers
                            .get(&structure)
                            .and_then(|cover| cover.layout.as_deref())
                        else {
                            continue;
                        };
                        (structure_debris_body(), debris_colliders(layout, &parts))
                    }
                    _ => {
                        let Some((body, collider)) = debris_parts(fragment) else {
                            continue;
                        };
                        (body, vec![collider])
                    }
                };
                let body = self.world.insert_body(colliders.0);
                self.world.bodies[body].user_data = Owner::Debris(fragment.id).user_data();
                // As the host steps it: its own pieces with two more solver iterations.
                if fragment.structure_parts.is_none() {
                    self.world.bodies[body].set_additional_solver_iterations(2);
                }
                for collider in colliders.1 {
                    self.world.insert_collider(collider, Some(body));
                }
                self.debris.insert(
                    fragment.id,
                    DebrisBody {
                        body,
                        seen: sync,
                        rested: false,
                        structure: fragment.structure_parts.is_some(),
                        through: false,
                    },
                );
            }
            let debris = self.debris.get_mut(&fragment.id).expect("inserted above");
            debris.seen = sync;
            // A piece comes to rest, or a blast throws it out of its rest again.
            if fragment.rested != debris.rested {
                debris.rested = fragment.rested;
                if fragment.rested {
                    rest_body(&mut self.world, debris.body);
                } else {
                    unrest_body(&mut self.world, debris.body);
                }
            }
            // A piece the host lets pass through what stands (a timber knocked out, a piece
            // dropping off the remains it was wedged on) does here too, and meets it again
            // when the host's does: jammed against the standing parts here, it would hold
            // the hull where the host's piece fell through.
            if debris.structure && fragment.passes_through != debris.through {
                debris.through = fragment.passes_through;
                set_passing_through(&mut self.world, debris.body, fragment.passes_through);
            }
            let body = &mut self.world.bodies[debris.body];
            if fragment.structure_parts.is_some() && !fragment.rested {
                // Damped as the host damps it this tick.
                let age = state.elapsed - fragment.created_at.unwrap_or(state.elapsed);
                let (linear, angular) = fragment.damping.unwrap_or_default().values(age);
                body.set_linear_damping(linear);
                body.set_angular_damping(angular);
            }
            body.set_translation(to_vector(fragment.position), false);
            body.set_rotation(to_rotation(fragment.rotation), false);
            match moving(BodyKind::Fragment, fragment.id) {
                Some(moved) => {
                    body.set_linvel(to_vector(moved.velocity), true);
                    body.set_angvel(to_vector(moved.spin), true);
                }
                None => {
                    body.set_linvel(Vector::ZERO, false);
                    body.set_angvel(Vector::ZERO, false);
                    body.sleep();
                }
            }
        }
        self.gone.extend(
            self.debris
                .iter()
                .filter(|(_, debris)| debris.seen != sync)
                .map(|(id, _)| *id),
        );
        for id in self.gone.drain(..) {
            if let Some(old) = self.debris.remove(&id) {
                self.world.remove_body(old.body);
            }
        }
    }

    /// Whether the solid debris replicated within `reach` of `around` (metres, to its
    /// replicated position) stands in the predicted world as `state` has it: no piece a
    /// [`sync_bodies`](Self::sync_bodies) there would place is missing, and each rests and
    /// passes through what stands as there. Pieces the world already holds lie where it
    /// put them, moved only by what the predicted hull touched.
    pub fn debris_in_sync(&self, state: &RenderState, around: Point3, reach: f64) -> bool {
        state.fragments.iter().all(|fragment| {
            let near = crate::sim::math::distance(fragment.position.planar(), around.planar())
                < reach;
            if !near || !debris_within(fragment, around) {
                return true;
            }
            let Some(debris) = self.debris.get(&fragment.id) else {
                // A piece that would join, unless it cannot: a structure's parts without
                // the structure's layout, or a fragment without a body.
                return !match (fragment.structure_id, fragment.structure_parts) {
                    (Some(structure), Some(_)) => self
                        .covers
                        .get(&structure)
                        .is_some_and(|cover| cover.layout.is_some()),
                    _ => {
                        (fragment.wreck.is_some() && fragment.part.is_some())
                            || fragment.dimensions.is_some()
                    }
                };
            };
            debris.rested == fragment.rested
                && (!debris.structure || debris.through == fragment.passes_through)
                && self.stands_at(debris.body, fragment.position, fragment.rotation)
        }) && self.debris.iter().all(|(&id, debris)| {
            // And no piece the world holds near the hull has left the scene's solid debris
            // there (cleaned up, sinking or gone): only a replay's
            // [`sync_bodies`](Self::sync_bodies) takes it out, and until then the hull
            // would meet a body the host no longer has.
            let at = from_vector(self.world.bodies[debris.body].translation());
            crate::sim::math::distance(at.planar(), around.planar()) >= reach
                || state
                    .fragments
                    .iter()
                    .any(|fragment| fragment.id == id && debris_within(fragment, around))
        })
    }

    /// Whether the movable cover replicated within `reach` of `around` (metres, to its
    /// replicated position) stands in the predicted world as `state` has it. A confirmed
    /// snapshot places it at the scene's pose, but the ticks already predicted past the
    /// host's ran with it where the world had it: a drum the host moved, rebuilt or added
    /// while it slept, which no snapshot reports moving, must replay them.
    pub fn movable_cover_in_sync(&self, state: &RenderState, around: Point3, reach: f64) -> bool {
        state.covers.iter().all(|cover| {
            if !cover.kind.movable()
                || crate::sim::math::distance(cover.position.planar(), around.planar()) >= reach
            {
                return true;
            }
            let Some(form) = cover_form(cover) else {
                return true;
            };
            self.covers.get(&cover.id).is_some_and(|existing| {
                existing.form == form
                    && self.stands_at(existing.body, cover.position, cover.rotation)
            })
        })
    }

    /// Whether a held body lies and turns as the scene has it: the host may have moved or
    /// turned a resting piece of debris or movable cover while it lay beyond
    /// [`MOVING_BODY_REACH`] of the hull, or slept, where no snapshot reports it moving.
    fn stands_at(&self, body: RigidBodyHandle, position: Point3, rotation: Quat4) -> bool {
        let body = &self.world.bodies[body];
        let at = from_vector(body.translation());
        let (dx, dy, dz) = (at.x - position.x, at.y - position.y, at.z - position.z);
        let turn = crate::sim::physics::from_rotation(*body.rotation());
        let (a, b) = (turn, rotation);
        // Both signs of a quaternion are one rotation.
        let alignment = (a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w).abs();
        dx * dx + dy * dy + dz * dz <= BODY_POSE_TOLERANCE * BODY_POSE_TOLERANCE
            && alignment >= (BODY_TURN_TOLERANCE / 2.0).cos()
    }

    /// Places every live tank other than the viewer's (within `reach`, if given) as a
    /// received scene has it, carried `seconds` along its velocity.
    fn sync_tanks(&mut self, state: &RenderState, seconds: f64, reach: Option<&TankReach<'_>>) {
        let sync = self.sync;
        for tank in &state.tanks {
            if tank.id == state.viewer_id || !tank.alive {
                continue;
            }
            if let Some(reach) = reach
                && !self.within_reach(tank, seconds, reach)
            {
                continue;
            }
            self.place_other_tank(tank, sync, seconds);
        }
        self.gone.extend(
            self.tanks
                .iter()
                .filter(|(_, tank)| tank.seen != sync)
                .map(|(id, _)| *id),
        );
        for id in self.gone.drain(..) {
            if let Some(old) = self.tanks.remove(&id) {
                self.world.remove_body(old.body);
            }
        }
    }

    /// Whether the viewer's hull could come within `reach.near` of `tank`, carried
    /// `seconds` along its velocity, before the next sync: both closing at their top
    /// speeds for `reach.seconds`. A held tank always counts, and one already in the world
    /// counts [`TANK_REACH_HYSTERESIS`] farther.
    fn within_reach(&self, tank: &RenderTank, seconds: f64, reach: &TankReach<'_>) -> bool {
        if reach.held.contains(&tank.id) {
            return true;
        }
        let at = Vec2::new(
            tank.position.x + tank.velocity.x * seconds,
            tank.position.z + tank.velocity.z * seconds,
        );
        let closing = reach.speed + top_speed(tank.kind, tank.speed > 0.0, tank.velocity);
        let mut limit = reach.near + closing * reach.seconds;
        if self.tanks.contains_key(&tank.id) {
            limit += TANK_REACH_HYSTERESIS;
        }
        crate::sim::math::distance(at, reach.around.planar()) <= limit
    }

    fn insert_cover(
        &mut self,
        cover: &RenderCover,
        form: CoverForm,
        layout: Option<&Structure>,
    ) -> RigidBodyHandle {
        // Movable cover keeps its authored shape; its replicated footprint follows the nav.
        let (x, z, w, d) = match cover.motion {
            Some(motion) => (motion.origin_x, motion.origin_z, motion.w, motion.d),
            None => (cover.x, cover.z, cover.w, cover.d),
        };
        let parts = match (form, layout) {
            (CoverForm::Parts(broken), Some(layout)) => structure_parts(layout, x, z, &broken),
            _ => cover_parts(cover.kind, x, z, w, d, cover.h, cover_turn(cover.kind, cover.house_plan)),
        };
        let body = self.world.insert_body(parts.body);
        match form {
            CoverForm::Parts(_) => {
                for collider in parts.colliders {
                    self.world.insert_collider(collider, Some(body));
                }
            }
            CoverForm::Standing => {
                for collider in parts.colliders {
                    self.world.insert_collider(collider, Some(body));
                }
                if let Some(footprint) = parts.tank_footprint {
                    self.world.insert_collider(footprint, Some(body));
                }
            }
        }
        body
    }

    /// A tank body at `position` with its colliders, as the host builds one.
    fn insert_tank(&mut self, kind: VehicleKind, position: Point3) -> RigidBodyHandle {
        let (body, colliders) = tank_body_parts(kind, position.planar());
        let body = self.world.insert_body(body);
        for collider in colliders {
            self.world.insert_collider(collider, Some(body));
        }
        body
    }

    fn place_other_tank(&mut self, tank: &RenderTank, sync: u64, seconds: f64) {
        let rebuild = self
            .tanks
            .get(&tank.id)
            .is_none_or(|existing| existing.life != tank.life);
        if rebuild {
            if let Some(old) = self.tanks.remove(&tank.id) {
                self.world.remove_body(old.body);
            }
            let body = self.insert_tank(tank.kind, tank.position);
            self.world.bodies[body].user_data = Owner::Tank(tank.id).user_data();
            self.tanks.insert(
                tank.id,
                OtherTank {
                    body,
                    life: tank.life,
                    hull: Hull {
                        kind: tank.kind,
                        heading: tank.heading,
                        boosted: false,
                        // Only a stuck bot HMMWV reverses; the client cannot tell when.
                        reverse_gear: tank.kind != VehicleKind::Humvee || tank.human,
                    },
                    speed: 0.0,
                    drive: Vec2::ZERO,
                    seen: sync,
                },
            );
        }
        let other = self.tanks.get_mut(&tank.id).expect("inserted above");
        other.seen = sync;
        other.hull.heading = tank.heading;
        other.speed = tank.speed;
        other.drive = tank.drive;
        let mut position = tank.position;
        position.x += tank.velocity.x * seconds;
        position.z += tank.velocity.z * seconds;
        let body = &mut self.world.bodies[other.body];
        body.set_translation(to_vector(position), true);
        body.set_rotation(to_rotation(Quat4::yaw(tank.heading)), true);
        body.set_linvel(to_vector(tank.velocity), true);
        body.set_angvel(Vector::ZERO, true);
    }

    /// Restarts the viewer's hull from the host's state. A new life or chassis gets a new
    /// body, as a respawn does on the host.
    pub fn reset(&mut self, state: &HullState) {
        let rebuild = self
            .hull
            .as_ref()
            .is_none_or(|hull| hull.life != state.life || hull.hull.kind != state.kind);
        if rebuild {
            if let Some(old) = self.hull.take() {
                self.world.remove_body(old.body);
            }
            let body = self.insert_tank(state.kind, state.position);
            self.hull = Some(PredictedHull {
                body,
                life: state.life,
                hull: Hull {
                    kind: state.kind,
                    heading: state.heading,
                    boosted: false,
                    reverse_gear: true,
                },
                speed: state.speed,
            });
        }
        let hull = self.hull.as_mut().expect("created above");
        hull.hull.heading = state.heading;
        hull.speed = state.speed;
        let body = &mut self.world.bodies[hull.body];
        body.set_translation(to_vector(state.position), true);
        body.set_rotation(to_rotation(Quat4::yaw(state.heading)), true);
        body.set_linvel(to_vector(state.velocity), true);
        body.set_angvel(vector(0.0, state.spin, 0.0), true);
    }

    /// Forgets the hull, as when the viewer's tank dies.
    pub fn clear_hull(&mut self) {
        if let Some(old) = self.hull.take() {
            self.world.remove_body(old.body);
        }
    }

    /// One fixed tick with the host's per-tank order: timers, then the drive impulse, then
    /// the world step. Other tanks keep driving with their replicated input.
    pub fn step(&mut self, move_x: f64, move_z: f64) {
        let Some(hull) = self.hull.as_mut() else {
            return;
        };
        drive(
            &mut hull.hull,
            &mut hull.speed,
            &mut self.world.bodies[hull.body],
            Vec2::new(move_x, move_z),
        );
        for other in self.tanks.values_mut() {
            drive(
                &mut other.hull,
                &mut other.speed,
                &mut self.world.bodies[other.body],
                other.drive,
            );
        }
        self.run_down_thin_cover();
        // As the host does ahead of its step.
        for debris in self.debris.values().filter(|debris| debris.structure && !debris.rested) {
            cap_loose_speed(&mut self.world.bodies[debris.body]);
        }
        self.world.step();
    }

    /// The viewer's hull runs down the thin cover it is about to drive into, as the host's
    /// pass does ahead of its step (`sim::ramming`): that cover leaves the predicted world
    /// and the hull loses the same share of its speed. The host reaches the same cover a
    /// few ticks behind the client; until its scene shows it down, each sync stands it up
    /// again and each replay runs it down again at the same tick.
    fn run_down_thin_cover(&mut self) {
        let Some(hull) = self.hull.as_ref() else {
            return;
        };
        let hull_body = hull.body;
        let body = &self.world.bodies[hull_body];
        let Some(ram) = RamHull::moving(
            hull.hull.kind,
            from_vector(body.translation()).planar(),
            hull.hull.heading,
            from_vector(body.linvel()).planar(),
        ) else {
            return;
        };
        let covers = &self.covers;
        self.gone.extend(self.thin_covers.iter().filter_map(|id| {
            let cover = &covers[id];
            let (at, radius) = cover.thin?;
            // A tree whose stump the host already tore out stands in nothing's way.
            let stands = match cover.form {
                CoverForm::Standing => true,
                CoverForm::Parts(broken) => !broken.contains(TREE_STUMP),
            };
            (stands && ram.meets(at, radius).is_some()).then_some(*id)
        }));
        let struck = self.gone.len() as i32;
        let mut gone = std::mem::take(&mut self.gone);
        for id in gone.drain(..) {
            self.remove_cover(id);
        }
        self.gone = gone;
        if struck > 0 {
            let kept = ram.speed_kept(struck) as f32;
            let body = &mut self.world.bodies[hull_body];
            let velocity = body.linvel();
            body.set_linvel(Vector::new(velocity.x * kept, velocity.y, velocity.z * kept), true);
        }
    }

    /// What the viewer's hull touches after the last step: other tanks, cover and debris it
    /// is in contact with. The ground does not count.
    pub fn hull_contacts(&self) -> HullContacts {
        let mut contacts = HullContacts::default();
        self.touching(|moved| match moved {
            Some(Moved::Tank(_)) => contacts.tank = true,
            Some(Moved::Cover(_)) => contacts.movable_cover = true,
            Some(Moved::Fragment(_)) => contacts.debris = true,
            None => contacts.cover = true,
        });
        contacts
    }

    /// Calls `touched` for every body the viewer's hull is in contact with after the last
    /// step: a moved record, or `None` for standing cover and stumps.
    pub fn touching(&self, mut touched: impl FnMut(Option<Moved>)) {
        let Some(hull) = self.hull.as_ref() else {
            return;
        };
        for &collider in self.world.bodies[hull.body].colliders() {
            for pair in self.world.contact_pairs_with(collider) {
                if !pair.has_any_active_contact() {
                    continue;
                }
                let other = if pair.collider1 == collider {
                    pair.collider2
                } else {
                    pair.collider1
                };
                let Some(body) = self.world.colliders[other].parent() else {
                    continue;
                };
                match Owner::of(self.world.bodies[body].user_data) {
                    Some(Owner::Tank(id)) => touched(Some(Moved::Tank(id))),
                    Some(Owner::Cover(id)) => {
                        let movable = self.covers.get(&id).is_some_and(|cover| cover.movable);
                        touched(movable.then_some(Moved::Cover(id)));
                    }
                    Some(Owner::Debris(id)) => touched(Some(Moved::Fragment(id))),
                    None => {}
                }
            }
        }
    }

    /// Other tanks within `reach` of the viewer's hull.
    pub fn tanks_near(&self, reach: f64, mut near: impl FnMut(Moved)) {
        let Some(hull) = self.pose() else {
            return;
        };
        for (&id, tank) in &self.tanks {
            let at = from_vector(self.world.bodies[tank.body].translation());
            if crate::sim::math::distance(at.planar(), hull.position.planar()) <= reach {
                near(Moved::Tank(id));
            }
        }
    }

    /// Where the predicted world has a moved body now.
    pub fn body_pose(&self, moved: Moved) -> Option<BodyPose> {
        let (handle, heading) = match moved {
            Moved::Tank(id) => self
                .tanks
                .get(&id)
                .map(|tank| (tank.body, tank.hull.heading))?,
            Moved::Cover(id) => (
                self.covers.get(&id).filter(|cover| cover.movable)?.body,
                0.0,
            ),
            Moved::Fragment(id) => (self.debris.get(&id)?.body, 0.0),
        };
        let body = &self.world.bodies[handle];
        let (linvel, angvel) = (body.linvel(), body.angvel());
        Some(BodyPose {
            position: from_vector(body.translation()),
            rotation: crate::sim::physics::from_rotation(*body.rotation()),
            heading,
            velocity: from_vector(linvel),
            resting: body.is_sleeping()
                || (f64::from(linvel.length()) < RESTING_SPEED
                    && f64::from(angvel.length()) < RESTING_SPEED),
            passes_through: passes_through(&self.world, handle),
        })
    }

    pub fn pose(&self) -> Option<PredictedPose> {
        let hull = self.hull.as_ref()?;
        let body = &self.world.bodies[hull.body];
        Some(PredictedPose {
            position: from_vector(body.translation()),
            velocity: from_vector(body.linvel()),
            heading: hull.hull.heading,
            speed: hull.speed,
        })
    }
}

/// The cover as the host's shell query sees it.
impl CoverCast for TankPredictor {
    fn cast_cover(&self, origin: Point3, direction: Vec2, distance: f64) -> Option<CoverHit> {
        self.cast_cover_past(origin, direction, distance, &[])
    }

    fn arena_edge(&self) -> f64 {
        self.arena_edge
    }

    fn cast_cover_past(
        &self,
        origin: Point3,
        direction: Vec2,
        distance: f64,
        past: &[u64],
    ) -> Option<CoverHit> {
        let ray = Ray::new(to_vector(origin), vector(direction.x, 0.0, direction.z));
        // An intact crate or timber wall stands as one collider; a part of it the shell
        // broke through is named with its collider. Past one, the structure is queried by
        // the shapes of the parts still standing, as the host splits it and re-queries.
        let breached = past.iter().filter_map(|&key| whole_part(key));
        let through = |collider: ColliderHandle, _: &Collider| {
            let key = collider_key(collider);
            !past.contains(&key) && !breached.clone().any(|(whole, _)| whole == key)
        };
        let mut filter = query_filter(group::COVER_QUERY);
        if !past.is_empty() {
            filter.predicate = Some(&through);
        }
        let mut nearest = self
            .world
            .cast_ray_and_get_normal(&ray, distance as f32, true, filter)
            .map(|(collider, hit)| (collider, hit, None));
        // Each breached structure once, in the order of its collider's key.
        let mut last = None;
        while let Some(whole) = breached
            .clone()
            .map(|(whole, _)| whole)
            .filter(|&whole| last.is_none_or(|last| whole > last))
            .min()
        {
            last = Some(whole);
            let Some(collider) = collider_of_key(whole).filter(|&collider| {
                self.world.colliders.get(collider).is_some()
            }) else {
                continue;
            };
            let Some(cover) = self.cover_of(Some(collider)) else {
                continue;
            };
            let Some(layout) = cover.layout.as_deref() else {
                continue;
            };
            let gone = |index: usize| breached.clone().any(|part| part == (whole, index));
            let body = *self.world.bodies[cover.body].position();
            for index in (0..layout.parts.len()).filter(|&index| !gone(index)) {
                // The layout keeps each part's shape once built (`ShapeCache`).
                let part = part_collider(layout, index, -layout.debris.seam);
                let pose = body * part.position;
                let reach = nearest.as_ref().map_or(distance as f32, |(_, hit, _)| hit.time_of_impact);
                if let Some(hit) = part.shape.cast_ray_and_get_normal(&pose, &ray, reach, true) {
                    nearest = Some((collider, hit, Some(index)));
                }
            }
        }
        let (collider, hit, breached_part) = nearest?;
        let cover = self.cover_of(Some(collider));
        let part = cover.and_then(|cover| {
            let user = self.world.colliders[collider].user_data;
            let index = match (breached_part, user) {
                (Some(index), _) => index,
                // An intact structure's one collider: the part where the ray meets it.
                (None, WHOLE) => {
                    let at = ray.point_at(hit.time_of_impact);
                    let middle = self.world.bodies[cover.body].translation();
                    let local = glam::DVec3::new(
                        f64::from(at.x - middle.x),
                        f64::from(at.y),
                        f64::from(at.z - middle.z),
                    );
                    let layout = cover.layout.as_ref()?;
                    layout.part_at(layout.to_local(local), &PartSet::EMPTY)?
                }
                (None, index) => index as usize,
            };
            // A hit on a tree's trunk strains its butt, as the host has it
            // (`Simulation::structure_part`).
            let layout = cover.layout.as_ref()?;
            let index = layout.parts.get(index)?.struck_as.map_or(index, usize::from);
            let cottage = cover.struck.kind == CoverKind::House;
            // A watchtower's footing takes a shell as other concrete does.
            let strength = Some(layout.parts.get(index)?.strength)
                .filter(|strength| strength.is_finite())?;
            let key = if user == WHOLE {
                whole_part_key(collider, index)
            } else {
                collider_key(collider)
            };
            Some(PartHit {
                cottage,
                key,
                strength,
                cracked: cover.cracked.contains(index),
            })
        });
        Some(CoverHit {
            distance: f64::from(hit.time_of_impact),
            normal: Vec2::new(f64::from(hit.normal.x), f64::from(hit.normal.z)),
            struck: cover.map(|cover| cover.struck),
            part,
        })
    }
}

impl TankPredictor {
    /// The replicated cover a collider of the predicted world belongs to.
    fn cover_of(&self, collider: Option<ColliderHandle>) -> Option<&CoverBody> {
        let body = self.world.colliders.get(collider?)?.parent()?;
        match Owner::of(self.world.bodies[body].user_data)? {
            Owner::Cover(id) => self.covers.get(&id),
            _ => None,
        }
    }
}


/// The collider a key names ([`collider_key`]).
fn collider_of_key(key: u64) -> Option<ColliderHandle> {
    Some(ColliderHandle::from_raw_parts(
        u32::try_from(key & u64::from(u32::MAX)).ok()?,
        u32::try_from(key >> 32).ok()?,
    ))
}

/// Marks a key naming a part of an intact structure's one collider.
const WHOLE_PART_BIT: u64 = 1 << 63;
/// The bits of such a key that name the part.
const WHOLE_PART_BITS: u32 = 12;

/// The key of part `index` of the intact structure standing as `collider`.
fn whole_part_key(collider: ColliderHandle, index: usize) -> u64 {
    WHOLE_PART_BIT | (collider_key(collider) << WHOLE_PART_BITS) & !WHOLE_PART_BIT | index as u64
}

/// The whole collider's key and the part a key names, if it names one.
fn whole_part(key: u64) -> Option<(u64, usize)> {
    (key & WHOLE_PART_BIT != 0).then_some((
        (key & !WHOLE_PART_BIT) >> WHOLE_PART_BITS,
        (key & ((1 << WHOLE_PART_BITS) - 1)) as usize,
    ))
}

/// A collider's handle as one number.
fn collider_key(collider: ColliderHandle) -> u64 {
    let (index, generation) = collider.into_raw_parts();
    (u64::from(generation) << 32) | u64::from(index)
}

/// The host's body for a structure's fallen parts (`drop_fall`): its origin is the
/// structure's ground centre the parts fell from.
fn structure_debris_body() -> RigidBodyBuilder {
    RigidBodyBuilder::dynamic().can_sleep(true)
}

/// Whether a replicated fragment is solid debris the predicted world holds around
/// `around`. Replicated life stops at the cleanup's length: below it the piece is sinking
/// and no longer blocks tanks.
fn debris_within(fragment: &RenderFragment, around: Point3) -> bool {
    solid_debris(fragment)
        && fragment.life >= DEBRIS_CLEANUP_SECONDS
        && crate::sim::math::distance(fragment.position.planar(), around.planar())
            <= DEBRIS_REACH + debris_offset(fragment)
}

/// How far a fragment's solid parts may lie from its replicated position: a structure's
/// fallen parts hang off the ground centre of the structure they fell from.
pub fn debris_offset(fragment: &RenderFragment) -> f64 {
    if fragment.structure_parts.is_some() {
        STRUCTURE_DEBRIS_OFFSET
    } else {
        0.0
    }
}

/// How a cover record stands in the predicted world, or `None` when nothing is left of it.
/// Where a replicated cover stands and the radius a hull meets it at, if a hull runs it
/// down.
fn thin_cover(cover: &RenderCover) -> Option<(Vec2, f64)> {
    let radius = ThinShape {
        kind: cover.kind,
        structure: structural(cover.kind, cover.color),
        destructible: cover.destructible,
        movable: cover.motion.is_some(),
        x: cover.x,
        z: cover.z,
        w: cover.w,
        d: cover.d,
        h: cover.h,
    }
    .radius()?;
    Some((Vec2::new(cover.x, cover.z), radius))
}

fn cover_form(cover: &RenderCover) -> Option<CoverForm> {
    if structural(cover.kind, cover.color) {
        Some(CoverForm::Parts(cover.broken))
    } else if cover.alive {
        Some(CoverForm::Standing)
    } else {
        None
    }
}

/// The body and collider the host gives a piece of solid debris (`add_wreck_piece`,
/// `Breakup::piece_with`), built from its replicated record; `None` for other fragments.
fn debris_parts(fragment: &RenderFragment) -> Option<(RigidBodyBuilder, ColliderBuilder)> {
    if let (Some(kind), Some(part)) = (fragment.wreck, fragment.part) {
        let (half, share) = wreck_piece_box(kind, part);
        let [x, y, z] = half.map(|extent| extent as f32);
        let mass = vehicle(kind).mass * 1.6 * share;
        return Some((
            RigidBodyBuilder::dynamic().ccd_enabled(true),
            ColliderBuilder::cuboid(x, y, z)
                .collision_groups(interaction_groups(group::WRECK))
                .mass(mass as f32)
                .friction(0.95)
                .restitution(0.05),
        ));
    }
    let size = fragment.dimensions?;
    let (w, h, d) = (size.x, size.y, size.z);
    let builder = ColliderBuilder::cuboid((w / 2.0) as f32, (h / 2.0) as f32, (d / 2.0) as f32);
    let material = fragment.material.unwrap_or(DebrisMaterial::Wood);
    let density = if material == DebrisMaterial::Metal {
        0.65
    } else {
        0.35
    };
    let surface = debris_material(material);
    let membership = group::PUSHABLE_DEBRIS;
    Some((
        RigidBodyBuilder::dynamic()
            .linear_damping(0.12)
            .angular_damping(0.25)
            .can_sleep(true),
        builder
            .collision_groups(interaction_groups(membership))
            .mass(0.18f64.max(w * h * d * density) as f32)
            .friction(surface.friction as f32)
            .restitution(surface.restitution as f32),
    ))
}

/// Whether a replicated fragment blocks tanks on the host: wreck parts and the authored
/// pieces of broken scenery and the fallen parts of structures, which the
/// predicted world leaves out. Small shards only touch the ground and cover.
pub fn solid_debris(fragment: &RenderFragment) -> bool {
    // A post a hull pushed over lies under tracks.
    if lies_under_tracks(fragment.shape, fragment.source_kind) {
        return false;
    }
    fragment.wreck.is_some()
        || fragment.dimensions.is_some()
        || fragment.structure_parts.is_some()
}

/// The host's per-tick drive: the speed pickup runs down before the drive impulse.
fn drive(hull: &mut Hull, speed: &mut f64, body: &mut RigidBody, input: Vec2) {
    *speed = 0f64.max(*speed - STEP);
    hull.boosted = *speed > 0.0;
    drive_hull(hull, body, input.x, input.z, STEP);
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::net::scene_codec::{MirrorScene, Scene};
    use crate::net::wire::WireReader;
    use crate::net::own_shots::CoverCast;
    use crate::sim::arena::CoverDef;
    use crate::sim::types::CoverKind;
    use crate::sim::{Simulation, VehicleCommand};

    fn mirrored(sim: &Simulation) -> RenderState {
        let mut bytes = Vec::new();
        Scene::capture(sim).write(&mut bytes);
        MirrorScene::read(&mut WireReader::new(&bytes))
            .unwrap()
            .render(sim.tanks[0].id)
            .unwrap()
    }

    fn turns(predictor: &TankPredictor, id: u32) -> bool {
        let body = &predictor.world.bodies[predictor.debris[&id].body];
        !body.locked_axes().contains(rapier3d::prelude::LockedAxes::ROTATION_LOCKED)
    }

    #[test]
    fn a_shell_through_a_board_of_an_intact_crate_meets_the_far_wall() {
        let mut sim = Simulation::with_seed(731.0);
        sim.start();
        sim.add_cover(&CoverDef::new(CoverKind::Cargo, 0.0, 40.0, 3.0, 3.0, 2.6, 80.0, 0xb47a49));
        let scene = mirrored(&sim);
        let mut predictor = TankPredictor::default();
        predictor.sync_scene(&scene);
        predictor.world.step();
        // A level shell along the crate's middle from the front (+z) toward the back.
        let origin = Point3::new(0.4, 1.1, 50.0);
        let direction = Vec2::new(0.0, -1.0);
        let first = predictor.cast_cover(origin, direction, 20.0).expect("the crate's front");
        let part = first.part.unwrap_or_else(|| panic!("a part of it: {} {:?}", first.distance, first.struck));
        assert!((first.distance - 8.5).abs() < 0.2, "the front at {}", first.distance);
        let next = predictor
            .cast_cover_past(origin, direction, 20.0, &[part.key])
            .expect("the shell through the board meets the crate's inside");
        assert!(
            next.distance > first.distance + 0.05 && next.distance < first.distance + 3.2,
            "past the board it meets {} m on, not beyond the crate",
            next.distance - first.distance
        );
        assert!(next.part.is_some_and(|hit| hit.key != part.key));
    }

    #[test]
    fn a_shell_past_a_breached_board_strikes_a_part_where_the_part_stands() {
        // Past a board of an intact crate, each shell meets a standing part where that
        // part stands, as the host's split crate would have it, not at the crate's middle.
        let mut sim = Simulation::with_seed(731.0);
        sim.start();
        let crate_index =
            sim.add_cover(&CoverDef::new(CoverKind::Cargo, 0.0, 40.0, 3.0, 3.0, 2.6, 80.0, 0xb47a49));
        let scene = mirrored(&sim);
        let mut predictor = TankPredictor::default();
        predictor.sync_scene(&scene);
        predictor.world.step();
        let direction = Vec2::new(0.0, -1.0);
        for x in [-1.2, -0.6, 0.0, 0.4, 0.9, 1.3] {
            let origin = Point3::new(x, 1.1, 50.0);
            let first = predictor.cast_cover(origin, direction, 20.0).expect("the crate");
            let Some(part) = first.part else {
                continue;
            };
            let Some(next) = predictor.cast_cover_past(origin, direction, 20.0, &[part.key]) else {
                continue;
            };
            let (_, index) = whole_part(next.part.expect("a part of the crate").key)
                .expect("a part of the intact crate");
            let (min, max) = crate::sim::structure_physics::part_box(&sim.covers[crate_index], index)
                .expect("a standing part");
            let at = Point3::new(origin.x, origin.y, origin.z - next.distance);
            let slack = 0.02;
            assert!(
                (min.x - slack..=max.x + slack).contains(&at.x)
                    && (min.y - slack..=max.y + slack).contains(&at.y)
                    && (min.z - slack..=max.z + slack).contains(&at.z),
                "x {x}: struck part {index} at {at:?}, which stands within {min:?}..{max:?}"
            );
        }
    }

    #[test]
    fn a_rested_piece_a_blast_throws_again_turns_in_the_predicted_world() {
        // A cottage's walls shot out at once; its pieces come to rest, then a blast
        // throws one out of its rest again.
        let mut sim = Simulation::with_seed(731.0);
        sim.start();
        let house = sim.add_cover(&CoverDef::house(0.0, 60.0, 7.0, 5.0, 4.9, 0xb87b4c));
        let layout = sim.covers[house].structure.as_ref().unwrap().layout.clone();
        let walls = PartSet::from_indices(
            (0..layout.parts.len()).filter(|&index| layout.parts[index].grounded),
        );
        sim.break_structure(house, walls, PartSet::EMPTY, None, None);
        for _ in 0..600 {
            sim.step(VehicleCommand::idle(), false);
        }
        let scene = mirrored(&sim);
        let piece = *scene
            .fragments
            .iter()
            .find(|fragment| fragment.structure_parts.is_some() && fragment.rested)
            .expect("a piece at rest");
        let mut predictor = TankPredictor::default();
        predictor.sync_scene(&scene);
        predictor.sync_bodies(&scene, &[], piece.position);
        assert!(!turns(&predictor, piece.id), "at rest it is held still");
        let mut thrown = scene.clone();
        for fragment in &mut thrown.fragments {
            if fragment.id == piece.id {
                fragment.rested = false;
            }
        }
        predictor.sync_scene(&thrown);
        predictor.sync_bodies(&thrown, &[], piece.position);
        assert!(turns(&predictor, piece.id), "thrown again, it turns as it flies");
        assert!(!predictor.debris[&piece.id].rested);
    }

    #[test]
    fn held_debris_the_scene_moved_or_dropped_is_out_of_sync() {
        // The prediction confirms without a replay only while the debris it holds near
        // the hull is the scene's: a piece cleaned up, sinking or moved while no snapshot
        // reported it would otherwise stay in the predicted world as a ghost body.
        let mut sim = Simulation::with_seed(731.0);
        sim.start();
        let house = sim.add_cover(&CoverDef::house(0.0, 60.0, 7.0, 5.0, 4.9, 0xb87b4c));
        let layout = sim.covers[house].structure.as_ref().unwrap().layout.clone();
        let walls = PartSet::from_indices(
            (0..layout.parts.len()).filter(|&index| layout.parts[index].grounded),
        );
        sim.break_structure(house, walls, PartSet::EMPTY, None, None);
        for _ in 0..600 {
            sim.step(VehicleCommand::idle(), false);
        }
        let scene = mirrored(&sim);
        let piece = *scene
            .fragments
            .iter()
            .find(|fragment| fragment.structure_parts.is_some() && fragment.rested)
            .expect("a piece at rest");
        let around = piece.position;
        let mut predictor = TankPredictor::default();
        predictor.sync_scene(&scene);
        predictor.sync_bodies(&scene, &[], around);
        assert!(predictor.debris.contains_key(&piece.id));
        assert!(predictor.debris_in_sync(&scene, around, MOVING_BODY_REACH));

        let changed = |change: &dyn Fn(&mut RenderState)| {
            let mut changed = scene.clone();
            change(&mut changed);
            predictor.debris_in_sync(&changed, around, MOVING_BODY_REACH)
        };
        assert!(
            !changed(&|state| state.fragments.retain(|fragment| fragment.id != piece.id)),
            "a piece cleaned up from the scene"
        );
        assert!(
            !changed(&|state| {
                for fragment in &mut state.fragments {
                    if fragment.id == piece.id {
                        fragment.life = 0.0;
                    }
                }
            }),
            "a piece sinking in the scene"
        );
        assert!(
            !changed(&|state| {
                for fragment in &mut state.fragments {
                    if fragment.id == piece.id {
                        fragment.position.x += 0.5;
                    }
                }
            }),
            "a piece the host moved and rested elsewhere"
        );
        assert!(
            !changed(&|state| {
                for fragment in &mut state.fragments {
                    if fragment.id == piece.id {
                        let turned = crate::sim::physics::to_rotation(fragment.rotation)
                            * rapier3d::math::Rotation::from_rotation_y(0.3);
                        fragment.rotation = crate::sim::physics::from_rotation(turned);
                    }
                }
            }),
            "a piece the host turned in place"
        );
    }
}
