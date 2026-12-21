//! Baselines and field deltas (`src/net/replication.ts`), in binary (Protocol 10).
//!
//! The host sends a `full` baseline on join, resume and resync, then one snapshot frame per
//! captured tick: only changed fields of each record, removed ids, and the events and
//! projectile path entries (`shot_paths`) since the previous frame. Every frame moves each
//! entity's fixed-point, angle and quaternion fields on by its [`Motion`] (quarter-unit
//! sub-pixel velocity for tanks, sixteenth-unit velocity with gravity for fragments,
//! wrapped angular velocity for headings/aim and smallest-three quarter-unit deltas for
//! rotations, and whole-step motion for timers including the match clock). Frame bodies
//! and seat messages are bit-packed with Golomb-Rice coding and dense presence bitmasks.
//!
//! Messages:
//!
//! - `full`: `[FULL_MESSAGE] roundId tick seq eventCursor roomEpoch(text)` then the scene
//!   ([`Scene::write`]), every shell's path ([`LivePaths::write_baseline`]), the moving
//!   records' motion and the match clock's motion.
//! - `snapshot`: `[SNAPSHOT_MESSAGE] flags [roundId] tick [firstSeq - tick] [count]`, then
//!   `count` frames with consecutive sequence numbers. `flags` packs `roundId` in the low
//!   nibble when `1..=15` (`0` means a varint follows), bit 4 flags a signed `firstSeq - tick`
//!   varint (otherwise `firstSeq == tick`), and bit 5 flags a `count` varint (otherwise `1`).
//!   Every frame except the last prefixes its `tickBack` and body length; the last frame is
//!   at `tick` and runs to the end of the message. Every client of the round gets the same
//!   bytes, so the server compresses each once.
//! - Frame body: 1-byte header (`sections` bits 0..4 | `CUSTOM_ELAPSED_FLAG` bit 5), then a
//!   single LSB-first bit stream carrying:
//!   - optional `elapsed - prev_elapsed` (Rice `k = 4`) when `CUSTOM_ELAPSED_FLAG` is set;
//!     otherwise `elapsed == tick * STEP`.
//!   - `MATCH_SECTION` (bit 0): slice delta over `MATCH_FIELDS`.
//!   - `UPDATES_SECTION` (bit 1): 5-bit kind mask; for each set kind, existing updated indices
//!     (1-bit non-empty, then either a 1-bit-per-record dense presence mask or a sparse
//!     varint count + Rice `k = 3` index gaps), their per-kind deltas, and optional newly
//!     added records (1-bit flag, varint count, ascending id gaps + full bit-packed records).
//!     - Tank delta: 4-bit `low` mask (`pos`, `heading`, `aim`, `has_ext`), optional 3-bit
//!       `ext` mask (`drive`, `vel`, `rare`), Rice residuals, and optional rare slice (`8..`).
//!     - Cover/fragment pose delta: 3-bit mask (`pos`, `rot`, `rare`), Rice position residuals,
//!       rotation (`k_ch` flag: chart-flipped 2-bit `k1` + 3 Rice `k = 2` re-projected deltas,
//!       or same-chart 3 Rice `k = 1` deltas), and optional rare slice (`4..`).
//!   - `REMOVED_SECTION` (bit 2): 5-bit kind mask; for each set kind, varint count + ascending
//!     id gaps.
//!   - `EVENTS_SECTION` (bit 3): varint count, `consecutive` and `all_frame_tick` flags,
//!     event ids/ticks, and compact bit-packed event records (4-bit kind, signed `x`/`z`,
//!     split optional-field mask, delta-coded `from`/`damageSource.origin` offsets).
//!   - Zero-padded to the next byte boundary, followed by `PATHS_SECTION` (bit 4) when set:
//!     byte-aligned varint count + [`PathEntry::write_binary`] entries to the end of the body.
//! - `seat`: `[SEAT_MESSAGE] flags`, optional byte-aligned zigzag `ack_seq` delta (so the
//!   traffic bots' header reader extracts `ackChange` without bit-unpacking), then a
//!   bit-packed tail carrying the remaining ack ticks, 9-bit masked Golomb-Rice [`HullState`]
//!   deltas with 2nd-order velocity/spin/ULP/heading motion, and masked delta-encoded
//!   [`MovingBody`] entries with continuing-body indices and gravity prediction.

use super::json::POSITION_SCALE;
use super::player_controls::Ack;
use super::prediction::{HullMotion, HullState, MAX_MOVING_BODIES, MovingBody};
use super::protocol::{FULL_MESSAGE, SEAT_MESSAGE, SNAPSHOT_MESSAGE};
use super::scene_codec::{
    COVERS, ENTITY_FIELDS, ENTITY_LIMITS, ENTITY_TYPES, EVENT_FIELDS, EVENT_TYPES, EntityStore,
    FRAGMENTS, IdIndex, MATCH_FIELDS, MINES, MirrorScene, Scene, Stored, TANK_AIM_STEPS,
    TANK_HEADING_STEPS, TANKS, cover, event, fragment, read_cover, read_event, read_fragment,
    read_match, read_mine, read_pickup, read_tank_reusing, tank, write_event,
};
use super::schema::{NUMBER_BOUND, ReadResult};
use super::shot_paths::{LivePaths, PathEntry, ShotPath};
use super::wire::{
    BitReader, BitWriter, ChangedFields, FRAG_QUAT_S3_SCALE, Field, FieldKind, Motion,
    QUAT_S3_SCALE, Slot, WireReader, WireRecord, add_angle_wrapped, is_still, move_on,
    pack_quat_s3_parts, pack_rot_sub, pack_sub, project_quat_s3_scaled, put_signed, put_text,
    put_varint, read_value_bits, step_q, thousandths, unpack_quat_s3_parts_scaled, unpack_rot_sub,
    unpack_sub, update_q, wrap_angle_delta, write_value_bits,
};
use crate::sim::data::STEP;
use crate::sim::render_state::{RenderCover, RenderFragment, RenderState, RenderTank};
use crate::sim::types::{Match, Mine, Pickup, SimEvent, SimEventType};

/// Most field changes (updated records plus removals) one frame may carry.
const MAX_CHANGES: usize = 4096;
/// Most events or projectile path entries one frame may carry.
const MAX_FRAME_ITEMS: usize = 2048;
pub const MATCH_SECTION: u64 = 1;
pub const UPDATES_SECTION: u64 = 2;
pub const REMOVED_SECTION: u64 = 4;
pub const EVENTS_SECTION: u64 = 8;
pub const PATHS_SECTION: u64 = 16;
/// Flag in the frame header byte: `elapsed` differs from `tick * STEP` and follows in bits.
const CUSTOM_ELAPSED_FLAG: u8 = 32;
/// Room epochs are UUIDs; anything longer is not a baseline this protocol sent.
const MAX_EPOCH_BYTES: usize = 128;
/// Gravity downward acceleration in 1/16 cm per tick² (`22.0 / 3600.0 * 100.0 * 16.0 ≈ 9.78`).
const FRAGMENT_GRAV_Q16: i64 = 10;

// Compile-time guards for fixed bit widths in the Protocol 10 wire layout.
const _: () = assert!(ENTITY_TYPES.len() == 5);
const _: () = assert!(EVENT_TYPES.len() <= (1 << 4));
const _: () = assert!(MAX_MOVING_BODIES <= (1 << 5));

/// Predicts a tank's wire velocity (`TANK_VELOCITY_SCALE = 4.0`, 0.25 m/s) from its
/// quarter-unit position velocity (`vel_q4` in 1.25 mm/tick = 0.075 m/s -> `* 3 / 10`).
#[inline]
fn tank_vel_pred(vel_q4: i64) -> i64 {
    let num = vel_q4.wrapping_mul(3);
    if num >= 0 {
        (num + 5) / 10
    } else {
        -((-num + 5) / 10)
    }
}

/// Advances a sub-unit position slot by one tick, returning `(predicted, vel_pred, next_motion)`.
#[inline]
fn advance_sub(old: i64, motion_word: i64, shift: u32, grav_q: i64) -> (i64, i64, i64) {
    let (vel_q, rem_q) = unpack_sub(motion_word);
    let vel_pred = if grav_q != 0 && vel_q != 0 {
        vel_q.wrapping_sub(grav_q)
    } else {
        vel_q
    };
    let (step, next_rem) = step_q(vel_pred, rem_q, shift);
    let predicted = old.wrapping_add(step);
    let next_motion = if vel_pred == 0 && next_rem == 0 {
        0
    } else {
        pack_sub(vel_pred, next_rem)
    };
    (predicted, vel_pred, next_motion)
}

/// Advances a wrapped angle's quarter-unit sub-pixel motion by one tick.
#[inline]
fn advance_angle_sub(old: i64, motion_word: i64, steps: u32) -> (i64, i64, i64) {
    let (vel_q, rem_q) = unpack_sub(motion_word);
    let (step, next_rem) = step_q(vel_q, rem_q, 2);
    let predicted = add_angle_wrapped(old, step, steps);
    let next_motion = if vel_q == 0 && next_rem == 0 {
        0
    } else {
        pack_sub(vel_q, next_rem)
    };
    (predicted, vel_q, next_motion)
}

/// Updates a wrapped angle's quarter-unit velocity after observing residual `err`.
#[inline]
fn update_angle_q(vel_q: i64, raw_delta: i64, err: i64) -> i64 {
    if raw_delta == 0 && err.abs() <= 1 {
        0
    } else if err.abs() == 1 {
        vel_q.wrapping_add(err)
    } else {
        raw_delta.wrapping_shl(2)
    }
}

#[inline]
fn pose_quat_scale(kind: usize) -> i64 {
    if kind == FRAGMENTS {
        FRAG_QUAT_S3_SCALE
    } else {
        QUAT_S3_SCALE
    }
}

/// A simulation event stamped with its stream position and tick.
#[derive(Clone, Debug, PartialEq)]
pub struct TimedEvent {
    pub event_id: u64,
    pub tick: f64,
    pub event: SimEvent,
}

/// The host's per-round stream: numbers frames and diffs each captured scene against the
/// previous one. Every client of the round shares its frames.
pub struct StateStream {
    pub seq: u64,
    room_epoch: String,
    round_id: u64,
    previous: Option<Scene>,
    /// Ids of the previous scene's records by kind, and of the scene being written.
    index: [IdIndex; 5],
    current: [IdIndex; 5],
    /// The previous scene's records' motion by kind, in scene order, and the next scene's.
    motion: [Vec<Motion>; 5],
    next_motion: [Vec<Motion>; 5],
    /// Match record's motion (so `match.time` counts down in steps with zero bytes).
    match_motion: Motion,
    scratch: SnapshotScratch,
}

#[derive(Clone, Copy, Debug)]
struct TankDelta {
    prev_idx: usize,
    prev_at: usize,
    next_at: usize,
    low: u64,
    ext: u64,
    epx: i64,
    epz: i64,
    eh: i64,
    ea: i64,
    edx: i64,
    edz: i64,
    evx: i64,
    evz: i64,
}

#[derive(Clone, Copy, Debug)]
struct PoseDelta {
    prev_idx: usize,
    prev_at: usize,
    next_at: usize,
    mask: u64,
    errs: [i64; 3],
    k_ch: bool,
    k1: u8,
    ea: i64,
    eb: i64,
    ec: i64,
}

#[derive(Default)]
struct SnapshotScratch {
    /// `(id, position_in_previous)` of existing records in ascending ID order, per kind.
    prev_order: [Vec<(u32, usize)>; 5],
    /// Computed deltas for existing tanks.
    tank_deltas: Vec<TankDelta>,
    /// Computed deltas for existing covers (`0`) and fragments (`1`).
    pose_deltas: [Vec<PoseDelta>; 2],
    /// `(prev_idx, prev_at, next_at)` for existing mines (`0`) and pickups (`1`).
    general_deltas: [Vec<(usize, usize, usize)>; 2],
    /// `(id, next_at)` of newly added records in ascending ID order, per kind.
    added: [Vec<(u32, usize)>; 5],
    /// Removed ids in ascending order, per kind.
    removed: [Vec<u32>; 5],
    record: WireRecord,
}

fn index_scene(index: &mut [IdIndex; 5], scene: &Scene) {
    for (kind, ids) in index.iter_mut().enumerate() {
        index_records(ids, &scene.entities[kind]);
    }
}

fn index_records(ids: &mut IdIndex, records: &[WireRecord]) {
    ids.clear();
    for (position, record) in records.iter().enumerate() {
        assert!(
            ids.insert(record.id, position).is_none(),
            "Duplicate entity id"
        );
    }
}

/// Writes a full record (all present fields) into `bw`.
fn write_full_record_bits(fields: &[Field], record: &WireRecord, bw: &mut BitWriter<'_>) {
    let mut mask = 0u64;
    for (i, slot) in record.slots.iter().enumerate() {
        if !slot.is_absent() {
            mask |= 1 << i;
        }
    }
    bw.put_varint(mask);
    for (i, (field, slot)) in fields.iter().zip(&record.slots).enumerate() {
        if mask & (1 << i) != 0 {
            write_value_bits(field, None, slot, bw);
        }
    }
}

/// Reads a full record written by [`write_full_record_bits`].
fn read_full_record_bits(
    fields: &[Field],
    record: &mut WireRecord,
    br: &mut BitReader<'_>,
) -> ReadResult<ChangedFields> {
    record.slots.clear();
    record.slots.resize(fields.len(), Slot::Absent);
    let mask = br.varint()?;
    if mask >> fields.len() != 0 {
        return Err("Invalid field mask".into());
    }
    for (i, field) in fields.iter().enumerate() {
        if mask & (1 << i) != 0 {
            read_value_bits(field, None, &mut record.slots[i], br)
                .map_err(|error| format!("{}: {error}", field.name))?;
        }
    }
    Ok(ChangedFields {
        set: mask,
        deleted: 0,
    })
}

/// Checks whether any field in `start..fields.len()` differs from its linear-motion prediction.
fn slice_has_changes(
    fields: &[Field],
    start: usize,
    previous: &WireRecord,
    next: &WireRecord,
    motion: &[i64],
) -> bool {
    for i in start..fields.len() {
        let old = &previous.slots[i];
        let new = &next.slots[i];
        let m = motion.get(i).copied().unwrap_or(0);
        let unchanged = match (fields[i].kind, old, new) {
            (FieldKind::Fixed(_), Slot::Number(o), Slot::Number(n)) => o.wrapping_add(m) == *n,
            _ => old == new,
        };
        if !unchanged {
            return true;
        }
    }
    false
}

/// Writes linear moving changes for fields `start..fields.len()` into `bw` using `old_motion`,
/// without mutating motion (the caller updates motion separately).
fn write_slice_bits(
    fields: &[Field],
    start: usize,
    previous: &WireRecord,
    next: &WireRecord,
    old_motion: &[i64],
    bw: &mut BitWriter<'_>,
) -> bool {
    let count = fields.len() - start;
    debug_assert!(count < 63);
    let mut mask = 0u64;
    let mut deleted = 0u64;
    for offset in 0..count {
        let i = start + offset;
        let old = &previous.slots[i];
        let new = &next.slots[i];
        let m = old_motion.get(i).copied().unwrap_or(0);
        let unchanged = match (fields[i].kind, old, new) {
            (FieldKind::Fixed(_), Slot::Number(o), Slot::Number(n)) => o.wrapping_add(m) == *n,
            _ => old == new,
        };
        if unchanged {
            continue;
        }
        if new.is_absent() {
            if !old.is_absent() {
                deleted |= 1 << offset;
            }
        } else {
            mask |= 1 << (offset + 1);
        }
    }
    if deleted != 0 {
        mask |= 1;
    }
    if mask != 0 {
        bw.put_varint(mask);
        if deleted != 0 {
            bw.put_varint(deleted);
        }
        for offset in 0..count {
            if mask & (1 << (offset + 1)) != 0 {
                let i = start + offset;
                let m = old_motion.get(i).copied().unwrap_or(0);
                let exp = match (fields[i].kind, &previous.slots[i]) {
                    (FieldKind::Fixed(_), Slot::Number(o)) => Some(o.wrapping_add(m)),
                    _ => None,
                };
                write_value_bits(&fields[i], exp, &next.slots[i], bw);
            }
        }
    }
    mask != 0
}

/// Updates linear motion for `start..fields.len()` from `previous` to `next`.
fn update_slice_motion(
    fields: &[Field],
    start: usize,
    previous: &WireRecord,
    next: &WireRecord,
    motion: &mut Motion,
) {
    for i in start..fields.len() {
        let ch = match (fields[i].kind, &previous.slots[i], &next.slots[i]) {
            (FieldKind::Fixed(_), Slot::Number(o), Slot::Number(n)) => n.wrapping_sub(*o),
            _ => 0,
        };
        if ch != 0 {
            if motion.len() < fields.len() {
                motion.resize(fields.len(), 0);
            }
            motion[i] = ch;
        } else if i < motion.len() {
            motion[i] = 0;
        }
    }
}

/// Reads linear moving changes for fields `start..fields.len()` from `br` onto `record`.
fn read_slice_moving_bits(
    fields: &[Field],
    start: usize,
    record: &mut WireRecord,
    motion: &mut Motion,
    br: &mut BitReader<'_>,
    changed: &mut ChangedFields,
) -> ReadResult<()> {
    let count = fields.len() - start;
    let mask = br.varint()?;
    if mask >> (count + 1) != 0 {
        return Err("Invalid field mask".into());
    }
    let deleted = if mask & 1 != 0 { br.varint()? } else { 0 };
    let sent = mask >> 1;
    if deleted >> count != 0 || deleted & sent != 0 {
        return Err("Invalid field mask".into());
    }
    for offset in 0..count {
        let i = start + offset;
        let m = motion.get(i).copied().unwrap_or(0);
        let old_num = record.slots[i].number();
        let exp = match (fields[i].kind, old_num) {
            (FieldKind::Fixed(_), Some(o)) => Some(o.wrapping_add(m)),
            _ => None,
        };
        if sent & (1 << offset) != 0 {
            let mut next_slot = Slot::Absent;
            read_value_bits(&fields[i], exp, &mut next_slot, br)
                .map_err(|error| format!("{}: {error}", fields[i].name))?;
            if next_slot != record.slots[i] {
                changed.set |= 1 << i;
            }
            let ch = match (fields[i].kind, old_num, next_slot.number()) {
                (FieldKind::Fixed(_), Some(o), Some(n)) => n.wrapping_sub(o),
                _ => 0,
            };
            if ch != 0 {
                if motion.len() < fields.len() {
                    motion.resize(fields.len(), 0);
                }
                motion[i] = ch;
            } else if i < motion.len() {
                motion[i] = 0;
            }
            record.slots[i] = next_slot;
        } else if deleted & (1 << offset) != 0 {
            if !record.slots[i].is_absent() {
                changed.deleted |= 1 << i;
            }
            record.slots[i] = Slot::Absent;
            if i < motion.len() {
                motion[i] = 0;
            }
        } else if let Some(expected) = exp {
            let old = old_num.expect("exp implies Some");
            if expected != old {
                changed.set |= 1 << i;
                record.slots[i] = Slot::Number(expected);
            }
            let ch = expected.wrapping_sub(old);
            if ch != 0 {
                if motion.len() < fields.len() {
                    motion.resize(fields.len(), 0);
                }
                motion[i] = ch;
            } else if i < motion.len() {
                motion[i] = 0;
            }
        }
    }
    Ok(())
}

/// Moves unsent rare fields `start..fields.len()` on by their linear motion.
fn advance_slice_linear(
    fields: &[Field],
    start: usize,
    record: &mut WireRecord,
    motion: &[i64],
    changed: &mut ChangedFields,
) {
    for i in start..fields.len() {
        let m = motion.get(i).copied().unwrap_or(0);
        if m != 0
            && let (FieldKind::Fixed(_), Slot::Number(val)) = (fields[i].kind, &mut record.slots[i])
        {
            *val = val.wrapping_add(m);
            changed.set |= 1 << i;
        }
    }
}

/// Shared prediction state for a tank's four hot motion-tracked fields (`position.x/z`,
/// `heading`, `aim`), used identically by the writer, reader and unsent-advance paths.
struct TankHotPrediction {
    old_pos: [i64; 2],
    pred_pos: [i64; 2],
    vel_pos_q4: [i64; 2],
    unsent_pos_motion: [i64; 2],
    old_heading: i64,
    pred_heading: i64,
    vel_heading_q4: i64,
    unsent_heading_motion: i64,
    old_aim: i64,
    pred_aim: i64,
    vel_aim_q4: i64,
    unsent_aim_motion: i64,
}

fn predict_tank_hot(record: &WireRecord, motion: &[i64]) -> TankHotPrediction {
    let old_pos = [
        record.slots[tank::POSITION_X].number().unwrap_or(0),
        record.slots[tank::POSITION_Z].number().unwrap_or(0),
    ];
    let motion_x = motion.get(tank::POSITION_X).copied().unwrap_or(0);
    let motion_z = motion.get(tank::POSITION_Z).copied().unwrap_or(0);
    let (pred_x, vel_x_q4, unsent_x) = advance_sub(old_pos[0], motion_x, 2, 0);
    let (pred_z, vel_z_q4, unsent_z) = advance_sub(old_pos[1], motion_z, 2, 0);

    let old_heading = record.slots[tank::HEADING].number().unwrap_or(0);
    let heading_word = motion.get(tank::HEADING).copied().unwrap_or(0);
    let (pred_heading, vel_heading_q4, unsent_heading_motion) =
        advance_angle_sub(old_heading, heading_word, TANK_HEADING_STEPS);

    let old_aim = record.slots[tank::AIM].number().unwrap_or(0);
    let aim_word = motion.get(tank::AIM).copied().unwrap_or(0);
    let (pred_aim, vel_aim_q4, unsent_aim_motion) =
        advance_angle_sub(old_aim, aim_word, TANK_AIM_STEPS);

    TankHotPrediction {
        old_pos,
        pred_pos: [pred_x, pred_z],
        vel_pos_q4: [vel_x_q4, vel_z_q4],
        unsent_pos_motion: [unsent_x, unsent_z],
        old_heading,
        pred_heading,
        vel_heading_q4,
        unsent_heading_motion,
        old_aim,
        pred_aim,
        vel_aim_q4,
        unsent_aim_motion,
    }
}

#[inline]
fn next_sub_motion(
    old: i64,
    new: i64,
    error: i64,
    vel_pred: i64,
    unsent_motion: i64,
    shift: u32,
) -> i64 {
    if error != 0 {
        let vel = update_q(vel_pred, old, new, error, shift);
        if vel == 0 { 0 } else { pack_sub(vel, 0) }
    } else {
        unsent_motion
    }
}

#[inline]
fn next_angle_motion(
    old: i64,
    new: i64,
    error: i64,
    vel_q4: i64,
    unsent_motion: i64,
    steps: u32,
) -> i64 {
    if error != 0 {
        let raw_delta = wrap_angle_delta(old, new, steps);
        let vel = update_angle_q(vel_q4, raw_delta, error);
        if vel == 0 { 0 } else { pack_sub(vel, 0) }
    } else {
        unsent_motion
    }
}

fn store_hot_motion(
    motion: &mut Motion,
    field_count: usize,
    hot: &[i64],
    clear_tail: Option<std::ops::Range<usize>>,
) {
    if hot.iter().any(|&word| word != 0) && motion.len() < field_count {
        motion.resize(field_count, 0);
    }
    if !motion.is_empty() {
        motion[..hot.len()].copy_from_slice(hot);
        if let Some(range) = clear_tail {
            motion[range].fill(0);
        }
        if is_still(motion) {
            motion.clear();
        }
    }
}

/// Diffs an existing tank against `previous` and `old_motion`, filling `out_motion` with the
/// next frame's motion and returning `Some(TankDelta)` when bits must be sent.
fn diff_tank(
    prev_idx: usize,
    prev_at: usize,
    next_at: usize,
    previous: &WireRecord,
    next: &WireRecord,
    old_motion: &[i64],
    out_motion: &mut Motion,
) -> Option<TankDelta> {
    let fields = ENTITY_FIELDS[TANKS];
    let pred = predict_tank_hot(previous, old_motion);

    let new_pos_x = next.slots[tank::POSITION_X].number().unwrap_or(0);
    let new_pos_z = next.slots[tank::POSITION_Z].number().unwrap_or(0);
    let pos_err_x = new_pos_x.wrapping_sub(pred.pred_pos[0]);
    let pos_err_z = new_pos_z.wrapping_sub(pred.pred_pos[1]);
    let next_motion_x = next_sub_motion(
        pred.old_pos[0],
        new_pos_x,
        pos_err_x,
        pred.vel_pos_q4[0],
        pred.unsent_pos_motion[0],
        2,
    );
    let next_motion_z = next_sub_motion(
        pred.old_pos[1],
        new_pos_z,
        pos_err_z,
        pred.vel_pos_q4[1],
        pred.unsent_pos_motion[1],
        2,
    );
    let (new_vel_x_q4, _) = unpack_sub(next_motion_x);
    let (new_vel_z_q4, _) = unpack_sub(next_motion_z);

    let new_heading = next.slots[tank::HEADING].number().unwrap_or(0);
    let heading_err = wrap_angle_delta(pred.pred_heading, new_heading, TANK_HEADING_STEPS);
    let next_heading_motion = next_angle_motion(
        pred.old_heading,
        new_heading,
        heading_err,
        pred.vel_heading_q4,
        pred.unsent_heading_motion,
        TANK_HEADING_STEPS,
    );

    let new_aim = next.slots[tank::AIM].number().unwrap_or(0);
    let aim_err = wrap_angle_delta(pred.pred_aim, new_aim, TANK_AIM_STEPS);
    let next_aim_motion = next_angle_motion(
        pred.old_aim,
        new_aim,
        aim_err,
        pred.vel_aim_q4,
        pred.unsent_aim_motion,
        TANK_AIM_STEPS,
    );

    let old_vel_x = previous.slots[tank::VELOCITY_X].number().unwrap_or(0);
    let old_vel_z = previous.slots[tank::VELOCITY_Z].number().unwrap_or(0);
    let new_vel_x = next.slots[tank::VELOCITY_X].number().unwrap_or(0);
    let new_vel_z = next.slots[tank::VELOCITY_Z].number().unwrap_or(0);
    let pred_vel_x = if pos_err_x != 0 {
        tank_vel_pred(new_vel_x_q4)
    } else {
        old_vel_x
    };
    let pred_vel_z = if pos_err_z != 0 {
        tank_vel_pred(new_vel_z_q4)
    } else {
        old_vel_z
    };
    let vel_err_x = new_vel_x.wrapping_sub(pred_vel_x);
    let vel_err_z = new_vel_z.wrapping_sub(pred_vel_z);

    let drive_err_x = next.slots[tank::DRIVE_X]
        .number()
        .unwrap_or(0)
        .wrapping_sub(previous.slots[tank::DRIVE_X].number().unwrap_or(0));
    let drive_err_z = next.slots[tank::DRIVE_Z]
        .number()
        .unwrap_or(0)
        .wrapping_sub(previous.slots[tank::DRIVE_Z].number().unwrap_or(0));

    let rare_changed = slice_has_changes(fields, 8, previous, next, old_motion);

    out_motion.clear();
    update_slice_motion(fields, 8, previous, next, out_motion);
    store_hot_motion(
        out_motion,
        fields.len(),
        &[
            next_motion_x,
            next_motion_z,
            next_heading_motion,
            next_aim_motion,
        ],
        Some(4..8),
    );

    let pos_changed = pos_err_x != 0 || pos_err_z != 0;
    let heading_changed = heading_err != 0;
    let aim_changed = aim_err != 0;
    let drive_changed = drive_err_x != 0 || drive_err_z != 0;
    let vel_changed = vel_err_x != 0 || vel_err_z != 0;
    let ext =
        u64::from(drive_changed) | (u64::from(vel_changed) << 1) | (u64::from(rare_changed) << 2);
    let low = u64::from(pos_changed)
        | (u64::from(heading_changed) << 1)
        | (u64::from(aim_changed) << 2)
        | (u64::from(ext != 0) << 3);

    (low != 0).then_some(TankDelta {
        prev_idx,
        prev_at,
        next_at,
        low,
        ext,
        epx: pos_err_x,
        epz: pos_err_z,
        eh: heading_err,
        ea: aim_err,
        edx: drive_err_x,
        edz: drive_err_z,
        evx: vel_err_x,
        evz: vel_err_z,
    })
}

fn write_tank_delta(
    delta: &TankDelta,
    previous: &WireRecord,
    next: &WireRecord,
    old_motion: &[i64],
    bw: &mut BitWriter<'_>,
) {
    bw.put_bits(delta.low, 4);
    if delta.ext != 0 {
        bw.put_bits(delta.ext, 3);
    }
    if delta.low & 1 != 0 {
        bw.put_rice_signed(delta.epx, 0);
        bw.put_rice_signed(delta.epz, 0);
    }
    if delta.low & 2 != 0 {
        bw.put_rice_signed(delta.eh, 0);
    }
    if delta.low & 4 != 0 {
        bw.put_rice_signed(delta.ea, 1);
    }
    if delta.ext & 1 != 0 {
        bw.put_rice_signed(delta.edx, 1);
        bw.put_rice_signed(delta.edz, 1);
    }
    if delta.ext & 2 != 0 {
        bw.put_rice_signed(delta.evx, 0);
        bw.put_rice_signed(delta.evz, 0);
    }
    if delta.ext & 4 != 0 {
        let wrote = write_slice_bits(ENTITY_FIELDS[TANKS], 8, previous, next, old_motion, bw);
        debug_assert!(wrote);
    }
}

/// Reads an existing tank's compact bit-packed delta onto `record` and `motion`.
fn read_tank_delta(
    record: &mut WireRecord,
    motion: &mut Motion,
    br: &mut BitReader<'_>,
) -> ReadResult<ChangedFields> {
    let fields = ENTITY_FIELDS[TANKS];
    let mut changed = ChangedFields::default();
    let low = br.read_bits(4)?;
    if low == 0 {
        return Err("Invalid field mask".into());
    }
    let ext = if low & 8 != 0 {
        let ext_bits = br.read_bits(3)?;
        if ext_bits == 0 {
            return Err("Invalid field mask".into());
        }
        ext_bits
    } else {
        0
    };

    let pred = predict_tank_hot(record, motion);

    let (pos_err_x, pos_err_z) = if low & 1 != 0 {
        (br.read_rice_signed(0)?, br.read_rice_signed(0)?)
    } else {
        (0, 0)
    };
    let new_pos_x = pred.pred_pos[0].wrapping_add(pos_err_x);
    let new_pos_z = pred.pred_pos[1].wrapping_add(pos_err_z);
    if new_pos_x != pred.old_pos[0] {
        record.slots[tank::POSITION_X] = Slot::Number(new_pos_x);
        changed.set |= 1 << tank::POSITION_X;
    }
    if new_pos_z != pred.old_pos[1] {
        record.slots[tank::POSITION_Z] = Slot::Number(new_pos_z);
        changed.set |= 1 << tank::POSITION_Z;
    }
    let next_motion_x = next_sub_motion(
        pred.old_pos[0],
        new_pos_x,
        pos_err_x,
        pred.vel_pos_q4[0],
        pred.unsent_pos_motion[0],
        2,
    );
    let next_motion_z = next_sub_motion(
        pred.old_pos[1],
        new_pos_z,
        pos_err_z,
        pred.vel_pos_q4[1],
        pred.unsent_pos_motion[1],
        2,
    );
    let (new_vel_x_q4, _) = unpack_sub(next_motion_x);
    let (new_vel_z_q4, _) = unpack_sub(next_motion_z);

    let heading_err = if low & 2 != 0 {
        br.read_rice_signed(0)?
    } else {
        0
    };
    let new_heading = add_angle_wrapped(pred.pred_heading, heading_err, TANK_HEADING_STEPS);
    if new_heading != pred.old_heading {
        record.slots[tank::HEADING] = Slot::Number(new_heading);
        changed.set |= 1 << tank::HEADING;
    }
    let next_heading_motion = next_angle_motion(
        pred.old_heading,
        new_heading,
        heading_err,
        pred.vel_heading_q4,
        pred.unsent_heading_motion,
        TANK_HEADING_STEPS,
    );

    let aim_err = if low & 4 != 0 {
        br.read_rice_signed(1)?
    } else {
        0
    };
    let new_aim = add_angle_wrapped(pred.pred_aim, aim_err, TANK_AIM_STEPS);
    if new_aim != pred.old_aim {
        record.slots[tank::AIM] = Slot::Number(new_aim);
        changed.set |= 1 << tank::AIM;
    }
    let next_aim_motion = next_angle_motion(
        pred.old_aim,
        new_aim,
        aim_err,
        pred.vel_aim_q4,
        pred.unsent_aim_motion,
        TANK_AIM_STEPS,
    );

    if ext & 1 != 0 {
        let old_drive_x = record.slots[tank::DRIVE_X].number().unwrap_or(0);
        let old_drive_z = record.slots[tank::DRIVE_Z].number().unwrap_or(0);
        let new_drive_x = old_drive_x.wrapping_add(br.read_rice_signed(1)?);
        let new_drive_z = old_drive_z.wrapping_add(br.read_rice_signed(1)?);
        if new_drive_x != old_drive_x {
            record.slots[tank::DRIVE_X] = Slot::Number(new_drive_x);
            changed.set |= 1 << tank::DRIVE_X;
        }
        if new_drive_z != old_drive_z {
            record.slots[tank::DRIVE_Z] = Slot::Number(new_drive_z);
            changed.set |= 1 << tank::DRIVE_Z;
        }
    }

    let old_vel_x = record.slots[tank::VELOCITY_X].number().unwrap_or(0);
    let old_vel_z = record.slots[tank::VELOCITY_Z].number().unwrap_or(0);
    let pred_vel_x = if pos_err_x != 0 {
        tank_vel_pred(new_vel_x_q4)
    } else {
        old_vel_x
    };
    let pred_vel_z = if pos_err_z != 0 {
        tank_vel_pred(new_vel_z_q4)
    } else {
        old_vel_z
    };
    let (vel_err_x, vel_err_z) = if ext & 2 != 0 {
        (br.read_rice_signed(0)?, br.read_rice_signed(0)?)
    } else {
        (0, 0)
    };
    let new_vel_x = pred_vel_x.wrapping_add(vel_err_x);
    let new_vel_z = pred_vel_z.wrapping_add(vel_err_z);
    if new_vel_x != old_vel_x {
        record.slots[tank::VELOCITY_X] = Slot::Number(new_vel_x);
        changed.set |= 1 << tank::VELOCITY_X;
    }
    if new_vel_z != old_vel_z {
        record.slots[tank::VELOCITY_Z] = Slot::Number(new_vel_z);
        changed.set |= 1 << tank::VELOCITY_Z;
    }

    if ext & 4 != 0 {
        read_slice_moving_bits(fields, 8, record, motion, br, &mut changed)?;
    } else {
        advance_slice_linear(fields, 8, record, motion, &mut changed);
    }

    store_hot_motion(
        motion,
        fields.len(),
        &[
            next_motion_x,
            next_motion_z,
            next_heading_motion,
            next_aim_motion,
        ],
        Some(4..8),
    );
    Ok(changed)
}

/// Moves an unsent tank on by its motion, updating sub-unit remainders in place.
fn advance_tank_unsent(record: &mut WireRecord, motion: &mut Motion) -> ChangedFields {
    let fields = ENTITY_FIELDS[TANKS];
    let mut changed = ChangedFields::default();
    let pred = predict_tank_hot(record, motion);
    for (slot, old, next, next_m) in [
        (
            tank::POSITION_X,
            pred.old_pos[0],
            pred.pred_pos[0],
            pred.unsent_pos_motion[0],
        ),
        (
            tank::POSITION_Z,
            pred.old_pos[1],
            pred.pred_pos[1],
            pred.unsent_pos_motion[1],
        ),
        (
            tank::HEADING,
            pred.old_heading,
            pred.pred_heading,
            pred.unsent_heading_motion,
        ),
        (
            tank::AIM,
            pred.old_aim,
            pred.pred_aim,
            pred.unsent_aim_motion,
        ),
    ] {
        if next != old {
            record.slots[slot] = Slot::Number(next);
            changed.set |= 1 << slot;
        }
        if slot < motion.len() {
            motion[slot] = next_m;
        }
    }
    advance_slice_linear(fields, 8, record, motion, &mut changed);
    if is_still(motion) {
        motion.clear();
    }
    changed
}

/// Shared prediction state for a cover or fragment's 3D position and `QuatS3` rotation,
/// used identically by the writer, reader and unsent-advance paths.
struct PosePrediction {
    old_pos: [i64; 3],
    pred_pos: [i64; 3],
    vel_pos_q16: [i64; 3],
    unsent_pos_motion: [i64; 3],
    old_rot: i64,
    chart: u8,
    old_quat: [i64; 3],
    pred_quat: [i64; 3],
    rot_vel: [i64; 3],
    unsent_rot_rem: [i8; 3],
    unsent_rot_motion: i64,
}

fn predict_pose_with_rot(
    kind: usize,
    record: &WireRecord,
    motion: &[i64],
    old_rot: i64,
    (chart, a0, b0, c0): (u8, i64, i64, i64),
) -> PosePrediction {
    let gravity_y = if kind == FRAGMENTS {
        FRAGMENT_GRAV_Q16
    } else {
        0
    };
    let mut old_pos = [0i64; 3];
    let mut pred_pos = [0i64; 3];
    let mut vel_pos_q16 = [0i64; 3];
    let mut unsent_pos_motion = [0i64; 3];
    for axis in 0..3 {
        old_pos[axis] = record.slots[axis].number().unwrap_or(0);
        let word = motion.get(axis).copied().unwrap_or(0);
        let gravity = if axis == 1 { gravity_y } else { 0 };
        let (predicted, vel_pred, next_m) = advance_sub(old_pos[axis], word, 4, gravity);
        pred_pos[axis] = predicted;
        vel_pos_q16[axis] = vel_pred;
        unsent_pos_motion[axis] = next_m;
    }

    let scale = pose_quat_scale(kind);
    let old_quat = [a0, b0, c0];
    let (rot_vel, rot_rem) = unpack_rot_sub(motion.get(3).copied().unwrap_or(0));
    let mut pred_quat = [0i64; 3];
    let mut unsent_rot_rem = [0i8; 3];
    for axis in 0..3 {
        let (step, next_rem) = step_q(rot_vel[axis], rot_rem[axis], 2);
        pred_quat[axis] = (old_quat[axis] + step).clamp(-scale, scale);
        unsent_rot_rem[axis] = next_rem;
    }
    let unsent_rot_motion = if rot_vel == [0; 3] && unsent_rot_rem == [0; 3] {
        0
    } else {
        pack_rot_sub(rot_vel, unsent_rot_rem)
    };

    PosePrediction {
        old_pos,
        pred_pos,
        vel_pos_q16,
        unsent_pos_motion,
        old_rot,
        chart,
        old_quat,
        pred_quat,
        rot_vel,
        unsent_rot_rem,
        unsent_rot_motion,
    }
}

fn predict_pose(kind: usize, record: &WireRecord, motion: &[i64]) -> ReadResult<PosePrediction> {
    let scale = pose_quat_scale(kind);
    let old_rot = record.slots[3].number().unwrap_or(0);
    let parts = unpack_quat_s3_parts_scaled(old_rot, scale).ok_or("Invalid rotation")?;
    Ok(predict_pose_with_rot(kind, record, motion, old_rot, parts))
}

fn next_rot_motion_same_chart(pred: &PosePrediction, new_quat: [i64; 3], rot_err: [i64; 3]) -> i64 {
    let mut next_vel = [0i64; 3];
    let mut next_rem = [0i8; 3];
    for axis in 0..3 {
        if rot_err[axis] != 0 {
            next_vel[axis] = update_q(
                pred.rot_vel[axis],
                pred.old_quat[axis],
                new_quat[axis],
                rot_err[axis],
                2,
            );
            next_rem[axis] = 0;
        } else {
            next_vel[axis] = pred.rot_vel[axis];
            next_rem[axis] = pred.unsent_rot_rem[axis];
        }
    }
    if next_vel == [0; 3] && next_rem == [0; 3] {
        0
    } else {
        pack_rot_sub(next_vel, next_rem)
    }
}

fn next_rot_motion_chart_flip(rot_err: [i64; 3]) -> i64 {
    if rot_err == [0; 3] {
        0
    } else {
        pack_rot_sub([rot_err[0] << 2, rot_err[1] << 2, rot_err[2] << 2], [0; 3])
    }
}

/// Diffs an existing fragment or cover against `previous` and `old_motion`.
#[allow(clippy::too_many_arguments)]
fn diff_pose(
    kind: usize,
    prev_idx: usize,
    prev_at: usize,
    next_at: usize,
    previous: &WireRecord,
    next: &WireRecord,
    old_motion: &[i64],
    out_motion: &mut Motion,
) -> Option<PoseDelta> {
    let fields = ENTITY_FIELDS[kind];
    let scale = pose_quat_scale(kind);
    let old_rot = previous.slots[3].number().unwrap_or(0);
    let old_parts = unpack_quat_s3_parts_scaled(old_rot, scale);
    debug_assert!(old_parts.is_some());
    let pred = predict_pose_with_rot(
        kind,
        previous,
        old_motion,
        old_rot,
        old_parts.unwrap_or((3, 0, 0, 0)),
    );

    let mut pos_errs = [0i64; 3];
    let mut next_pos_motion = [0i64; 3];
    for axis in 0..3 {
        let new_coord = next.slots[axis].number().unwrap_or(0);
        let err = new_coord.wrapping_sub(pred.pred_pos[axis]);
        pos_errs[axis] = err;
        next_pos_motion[axis] = next_sub_motion(
            pred.old_pos[axis],
            new_coord,
            err,
            pred.vel_pos_q16[axis],
            pred.unsent_pos_motion[axis],
            4,
        );
    }
    let pos_changed = pos_errs != [0; 3];

    let rot_slot = if kind == FRAGMENTS {
        fragment::ROTATION
    } else {
        cover::ROTATION
    };
    let (next_chart, a1, b1, c1) =
        unpack_quat_s3_parts_scaled(next.slots[rot_slot].number().unwrap_or(0), scale)
            .unwrap_or((3, 0, 0, 0));
    let new_quat = [a1, b1, c1];
    let chart_changed = next_chart != pred.chart;
    let (rot_err, rot_changed, next_rot_motion) = if !chart_changed {
        let err = [
            new_quat[0] - pred.pred_quat[0],
            new_quat[1] - pred.pred_quat[1],
            new_quat[2] - pred.pred_quat[2],
        ];
        let next_rm = next_rot_motion_same_chart(&pred, new_quat, err);
        (err, err != [0; 3], next_rm)
    } else {
        let (proj_a, proj_b, proj_c) = project_quat_s3_scaled(
            pred.chart,
            pred.old_quat[0],
            pred.old_quat[1],
            pred.old_quat[2],
            next_chart,
            scale,
        );
        let err = [
            new_quat[0] - proj_a,
            new_quat[1] - proj_b,
            new_quat[2] - proj_c,
        ];
        (err, true, next_rot_motion_chart_flip(err))
    };

    let rare_changed = slice_has_changes(fields, 4, previous, next, old_motion);

    out_motion.clear();
    update_slice_motion(fields, 4, previous, next, out_motion);
    store_hot_motion(
        out_motion,
        fields.len(),
        &[
            next_pos_motion[0],
            next_pos_motion[1],
            next_pos_motion[2],
            next_rot_motion,
        ],
        None,
    );

    let mask =
        u64::from(pos_changed) | (u64::from(rot_changed) << 1) | (u64::from(rare_changed) << 2);
    (mask != 0).then_some(PoseDelta {
        prev_idx,
        prev_at,
        next_at,
        mask,
        errs: pos_errs,
        k_ch: chart_changed,
        k1: next_chart,
        ea: rot_err[0],
        eb: rot_err[1],
        ec: rot_err[2],
    })
}

fn write_pose_delta(
    kind: usize,
    delta: &PoseDelta,
    previous: &WireRecord,
    next: &WireRecord,
    old_motion: &[i64],
    bw: &mut BitWriter<'_>,
) {
    bw.put_bits(delta.mask, 3);
    if delta.mask & 1 != 0 {
        bw.put_rice_signed(delta.errs[0], 0);
        bw.put_rice_signed(delta.errs[1], 0);
        bw.put_rice_signed(delta.errs[2], 0);
    }
    if delta.mask & 2 != 0 {
        bw.put_bit(delta.k_ch);
        if delta.k_ch {
            bw.put_bits(u64::from(delta.k1), 2);
            bw.put_rice_signed(delta.ea, 2);
            bw.put_rice_signed(delta.eb, 2);
            bw.put_rice_signed(delta.ec, 2);
        } else {
            bw.put_rice_signed(delta.ea, 1);
            bw.put_rice_signed(delta.eb, 1);
            bw.put_rice_signed(delta.ec, 1);
        }
    }
    if delta.mask & 4 != 0 {
        let wrote = write_slice_bits(ENTITY_FIELDS[kind], 4, previous, next, old_motion, bw);
        debug_assert!(wrote);
    }
}

/// Reads an existing fragment or cover's compact bit-packed delta onto `record` and `motion`.
fn read_pose_delta(
    kind: usize,
    record: &mut WireRecord,
    motion: &mut Motion,
    br: &mut BitReader<'_>,
) -> ReadResult<ChangedFields> {
    let fields = ENTITY_FIELDS[kind];
    let scale = pose_quat_scale(kind);
    let mut changed = ChangedFields::default();
    let mask = br.read_bits(3)?;
    if mask == 0 {
        return Err("Invalid field mask".into());
    }
    let pos_changed = mask & 1 != 0;
    let rot_changed = mask & 2 != 0;
    let rare_changed = mask & 4 != 0;

    let pred = predict_pose(kind, record, motion)?;

    let mut next_pos_motion = [0i64; 3];
    for axis in 0..3 {
        let err = if pos_changed {
            br.read_rice_signed(0)?
        } else {
            0
        };
        let new_coord = pred.pred_pos[axis].wrapping_add(err);
        if new_coord != pred.old_pos[axis] {
            record.slots[axis] = Slot::Number(new_coord);
            changed.set |= 1 << axis;
        }
        next_pos_motion[axis] = next_sub_motion(
            pred.old_pos[axis],
            new_coord,
            err,
            pred.vel_pos_q16[axis],
            pred.unsent_pos_motion[axis],
            4,
        );
    }

    let (new_rot, next_rot_motion) = if rot_changed {
        if br.read_bit()? {
            let next_chart = br.read_bits(2)? as u8;
            let (proj_a, proj_b, proj_c) = project_quat_s3_scaled(
                pred.chart,
                pred.old_quat[0],
                pred.old_quat[1],
                pred.old_quat[2],
                next_chart,
                scale,
            );
            let rot_err = [
                br.read_rice_signed(2)?,
                br.read_rice_signed(2)?,
                br.read_rice_signed(2)?,
            ];
            let a1 = proj_a.checked_add(rot_err[0]).ok_or("Invalid rotation")?;
            let b1 = proj_b.checked_add(rot_err[1]).ok_or("Invalid rotation")?;
            let c1 = proj_c.checked_add(rot_err[2]).ok_or("Invalid rotation")?;
            if a1.abs() > scale || b1.abs() > scale || c1.abs() > scale {
                return Err("Invalid rotation".into());
            }
            (
                pack_quat_s3_parts(next_chart, a1, b1, c1),
                next_rot_motion_chart_flip(rot_err),
            )
        } else {
            let mut new_quat = [0i64; 3];
            let mut rot_err = [0i64; 3];
            for axis in 0..3 {
                let err = br.read_rice_signed(1)?;
                let value = pred.pred_quat[axis]
                    .checked_add(err)
                    .ok_or("Invalid rotation")?;
                if value.abs() > scale {
                    return Err("Invalid rotation".into());
                }
                new_quat[axis] = value;
                rot_err[axis] = err;
            }
            (
                pack_quat_s3_parts(pred.chart, new_quat[0], new_quat[1], new_quat[2]),
                next_rot_motion_same_chart(&pred, new_quat, rot_err),
            )
        }
    } else {
        (
            pack_quat_s3_parts(
                pred.chart,
                pred.pred_quat[0],
                pred.pred_quat[1],
                pred.pred_quat[2],
            ),
            pred.unsent_rot_motion,
        )
    };
    if new_rot != pred.old_rot {
        record.slots[3] = Slot::Number(new_rot);
        changed.set |= 1 << 3;
    }

    if rare_changed {
        read_slice_moving_bits(fields, 4, record, motion, br, &mut changed)?;
    } else {
        advance_slice_linear(fields, 4, record, motion, &mut changed);
    }

    store_hot_motion(
        motion,
        fields.len(),
        &[
            next_pos_motion[0],
            next_pos_motion[1],
            next_pos_motion[2],
            next_rot_motion,
        ],
        None,
    );
    Ok(changed)
}

/// Moves an unsent fragment or cover on by its motion, updating sub-unit/gravity state.
fn advance_pose_unsent(kind: usize, record: &mut WireRecord, motion: &mut Motion) -> ChangedFields {
    let fields = ENTITY_FIELDS[kind];
    let mut changed = ChangedFields::default();
    if let Ok(pred) = predict_pose(kind, record, motion) {
        for axis in 0..3 {
            if pred.pred_pos[axis] != pred.old_pos[axis] {
                record.slots[axis] = Slot::Number(pred.pred_pos[axis]);
                changed.set |= 1 << axis;
            }
            if axis < motion.len() {
                motion[axis] = pred.unsent_pos_motion[axis];
            }
        }
        let next_rot = pack_quat_s3_parts(
            pred.chart,
            pred.pred_quat[0],
            pred.pred_quat[1],
            pred.pred_quat[2],
        );
        if next_rot != pred.old_rot {
            record.slots[3] = Slot::Number(next_rot);
            changed.set |= 1 << 3;
        }
        if 3 < motion.len() {
            motion[3] = pred.unsent_rot_motion;
        }
    }
    advance_slice_linear(fields, 4, record, motion, &mut changed);
    if is_still(motion) {
        motion.clear();
    }
    changed
}

/// Writes the index list for existing updated records of a kind: either a dense presence
/// bitmask (`1 bit` per existing record) or a sparse Rice-coded delta list, whichever is shorter.
fn write_existing_indices<T>(
    prev_len: usize,
    items: &[T],
    index_of: impl Fn(&T) -> usize,
    bw: &mut BitWriter<'_>,
) {
    let has_existing = !items.is_empty();
    bw.put_bit(has_existing);
    if !has_existing {
        return;
    }
    if prev_len <= items.len() * 8 {
        bw.put_bit(true);
        let mut cursor = 0usize;
        for i in 0..prev_len {
            let hit = items.get(cursor).is_some_and(|item| index_of(item) == i);
            bw.put_bit(hit);
            if hit {
                cursor += 1;
            }
        }
    } else {
        bw.put_bit(false);
        bw.put_varint(items.len() as u64);
        let mut prev = 0usize;
        for (pos, item) in items.iter().enumerate() {
            let idx = index_of(item);
            let step = if pos == 0 { idx } else { idx - prev - 1 };
            bw.put_rice_unsigned(step as u64, 3);
            prev = idx;
        }
    }
}

/// Reads existing indices written by [`write_existing_indices`] into `out`.
fn read_existing_indices(
    prev_len: usize,
    br: &mut BitReader<'_>,
    out: &mut Vec<usize>,
) -> ReadResult<()> {
    out.clear();
    if !br.read_bit()? {
        return Ok(());
    }
    if br.read_bit()? {
        for i in 0..prev_len {
            if br.read_bit()? {
                out.push(i);
            }
        }
    } else {
        let count = br.varint()?;
        if count == 0 || count > prev_len as u64 {
            return Err("Invalid changes".into());
        }
        let mut idx = 0usize;
        for pos in 0..count as usize {
            let step = usize::try_from(br.read_rice_unsigned(3)?)
                .map_err(|_| "Invalid changes".to_string())?;
            idx = if pos == 0 {
                step
            } else {
                idx.checked_add(step)
                    .and_then(|v| v.checked_add(1))
                    .ok_or_else(|| "Invalid changes".to_string())?
            };
            if idx >= prev_len {
                return Err("Invalid changes".into());
            }
            out.push(idx);
        }
    }
    Ok(())
}

/// Writes one event record in compact bit-packed form.
fn write_event_bits(record: &WireRecord, bw: &mut BitWriter<'_>) {
    use event::*;
    let kind = record.slots[TYPE].number().unwrap_or(0) as u64;
    let x = record.slots[X].number().unwrap_or(0);
    let z = record.slots[Z].number().unwrap_or(0);
    bw.put_bits(kind, 4);
    bw.put_signed(x);
    bw.put_signed(z);
    let mut lo = 0u64;
    let mut hi = 0u64;
    for (i, slot) in record
        .slots
        .iter()
        .enumerate()
        .take(EVENT_FIELDS.len())
        .skip(3)
    {
        if !slot.is_absent() {
            let bit = i - 3;
            if bit < 6 {
                lo |= 1 << bit;
            } else {
                hi |= 1 << (bit - 6);
            }
        }
    }
    let has_hi = hi != 0;
    bw.put_bit(has_hi);
    bw.put_bits(lo, 6);
    if has_hi {
        bw.put_bits(hi, (EVENT_FIELDS.len() - 9) as u32);
    }
    for i in 3..EVENT_FIELDS.len() {
        if record.slots[i].is_absent() {
            continue;
        }
        match i {
            ID | OWNER | OWNER_LIFE => {
                bw.put_rice_unsigned(record.slots[i].number().unwrap_or(0) as u64, 5);
            }
            TEAM => {
                bw.put_bit(record.slots[i].number().unwrap_or(0) != 0);
            }
            COLOR => {
                let c = record.slots[i].number().unwrap_or(0) as u64;
                if c <= 0xff_ffff {
                    bw.put_bit(false);
                    bw.put_bits(c, 24);
                } else {
                    bw.put_bit(true);
                    bw.put_varint(c);
                }
            }
            FROM_X | DAMAGE_ORIGIN_X => {
                let v = record.slots[i].number().unwrap_or(0);
                bw.put_compact_signed(v.wrapping_sub(x));
            }
            FROM_Z | DAMAGE_ORIGIN_Z => {
                let v = record.slots[i].number().unwrap_or(0);
                bw.put_compact_signed(v.wrapping_sub(z));
            }
            _ => write_value_bits(&EVENT_FIELDS[i], None, &record.slots[i], bw),
        }
    }
}

/// Reads one bit-packed event record into `record`.
fn read_event_bits(record: &mut WireRecord, br: &mut BitReader<'_>) -> ReadResult<()> {
    use event::*;
    record.slots.clear();
    record.slots.resize(EVENT_FIELDS.len(), Slot::Absent);
    let kind = br.read_bits(4)?;
    if kind >= EVENT_TYPES.len() as u64 {
        return Err("type: Invalid choice".into());
    }
    let x = br.signed()?;
    let z = br.signed()?;
    record.slots[TYPE] = Slot::Number(kind as i64);
    record.slots[X] = Slot::Number(x);
    record.slots[Z] = Slot::Number(z);
    let has_hi = br.read_bit()?;
    let lo = br.read_bits(6)?;
    let hi = if has_hi {
        br.read_bits((EVENT_FIELDS.len() - 9) as u32)?
    } else {
        0
    };
    let mask = lo | (hi << 6);
    for i in 3..EVENT_FIELDS.len() {
        if mask & (1 << (i - 3)) == 0 {
            continue;
        }
        match i {
            ID | OWNER | OWNER_LIFE => {
                let v = i64::try_from(br.read_rice_unsigned(5)?)
                    .map_err(|_| format!("{}: Invalid number", EVENT_FIELDS[i].name))?;
                record.slots[i] = Slot::Number(v);
            }
            TEAM => {
                record.slots[i] = Slot::Number(i64::from(br.read_bit()?));
            }
            COLOR => {
                let c = if br.read_bit()? {
                    i64::try_from(br.varint()?).map_err(|_| "color: Invalid number".to_string())?
                } else {
                    br.read_bits(24)? as i64
                };
                record.slots[i] = Slot::Number(c);
            }
            FROM_X | DAMAGE_ORIGIN_X => {
                let v = x
                    .checked_add(br.read_compact_signed()?)
                    .ok_or_else(|| format!("{}: Invalid number", EVENT_FIELDS[i].name))?;
                record.slots[i] = Slot::Number(v);
            }
            FROM_Z | DAMAGE_ORIGIN_Z => {
                let v = z
                    .checked_add(br.read_compact_signed()?)
                    .ok_or_else(|| format!("{}: Invalid number", EVENT_FIELDS[i].name))?;
                record.slots[i] = Slot::Number(v);
            }
            _ => read_value_bits(&EVENT_FIELDS[i], None, &mut record.slots[i], br)
                .map_err(|error| format!("{}: {error}", EVENT_FIELDS[i].name))?,
        }
    }
    Ok(())
}

impl StateStream {
    pub fn new(room_epoch: &str, round_id: u64) -> Self {
        Self {
            seq: 0,
            room_epoch: room_epoch.to_string(),
            round_id,
            previous: None,
            index: Default::default(),
            current: Default::default(),
            motion: Default::default(),
            next_motion: Default::default(),
            match_motion: Motion::new(),
            scratch: SnapshotScratch::default(),
        }
    }

    /// The scene the last frame left clients with, if any frame or baseline was written.
    pub fn previous(&self) -> Option<&Scene> {
        self.previous.as_ref()
    }

    /// A `full` baseline message: the stream's previous scene (the first baseline starts
    /// the stream with `capture`), at `tick` and the current `seq`, with the id of the last
    /// event it already reflects, the path of every shell in flight and the scene's motion.
    /// Only that scene works as a baseline: the next frame's differences apply to it.
    pub fn full<'a>(
        &mut self,
        tick: u64,
        event_cursor: u64,
        paths: impl IntoIterator<Item = &'a ShotPath>,
        capture: impl FnOnce() -> Scene,
    ) -> Vec<u8> {
        if self.previous.is_none() {
            let scene = capture();
            index_scene(&mut self.index, &scene);
            for (motion, records) in self.motion.iter_mut().zip(&scene.entities) {
                motion.clear();
                motion.resize_with(records.len(), Motion::new);
            }
            self.match_motion.clear();
            self.previous = Some(scene);
        }
        let scene = self.previous.as_ref().expect("set above");
        let mut out = Vec::with_capacity(16 * 1024);
        out.push(FULL_MESSAGE);
        put_varint(&mut out, self.round_id);
        put_varint(&mut out, tick);
        put_varint(&mut out, self.seq);
        put_varint(&mut out, event_cursor);
        put_text(&mut out, &self.room_epoch);
        scene.write(&mut out);
        LivePaths::write_baseline(paths, tick, &mut out);
        write_motion(scene, &self.motion, &mut out);
        write_single_motion(&self.match_motion, &mut out);
        out
    }

    /// The next frame's body (without its tick, which the batch header carries). `scene`
    /// becomes the stream's previous scene and is replaced by the older one, whose
    /// buffers the caller may reuse for its next capture.
    pub fn snapshot(
        &mut self,
        scene: &mut Scene,
        tick: u64,
        events: &[TimedEvent],
        paths: &[PathEntry],
    ) -> Vec<u8> {
        let mut out = Vec::with_capacity(256);
        self.snapshot_into(scene, tick, events, paths, &mut out);
        out
    }

    /// [`snapshot`](Self::snapshot), appending the bit-packed body to `out`.
    pub fn snapshot_into(
        &mut self,
        scene: &mut Scene,
        tick: u64,
        events: &[TimedEvent],
        paths: &[PathEntry],
        out: &mut Vec<u8>,
    ) {
        self.seq += 1;
        let previous = self.previous.as_ref();
        let same_ids: [bool; 5] = std::array::from_fn(|kind| {
            previous.is_some_and(|previous| {
                let (before, records) = (&previous.entities[kind], &scene.entities[kind]);
                before.len() == records.len()
                    && before
                        .iter()
                        .zip(records)
                        .all(|(old, new)| old.id == new.id)
            })
        });
        for (kind, ids) in self.current.iter_mut().enumerate() {
            if !same_ids[kind] {
                index_records(ids, &scene.entities[kind]);
            }
        }
        let SnapshotScratch {
            prev_order,
            tank_deltas,
            pose_deltas,
            general_deltas,
            added,
            removed,
            record,
        } = &mut self.scratch;
        let (held_motion, next_motion) = (&mut self.motion, &mut self.next_motion);

        tank_deltas.clear();
        pose_deltas[0].clear();
        pose_deltas[1].clear();
        general_deltas[0].clear();
        general_deltas[1].clear();

        let mut updated_kinds = 0u64;
        let mut removed_kinds = 0u64;

        // Pass 1: compute deltas and next_motion for all 5 entity kinds.
        for (kind, records) in scene.entities.iter().enumerate() {
            let fields = ENTITY_FIELDS[kind];
            let same = same_ids[kind];
            let before = previous.map(|scene| &scene.entities[kind]);
            let held_index = &self.index[kind];
            let cur_index = if same {
                held_index
            } else {
                &self.current[kind]
            };

            let order = &mut prev_order[kind];
            order.clear();
            if let Some(before) = before {
                order.extend(before.iter().enumerate().map(|(at, rec)| (rec.id, at)));
                if !order.is_sorted_by_key(|&(id, _)| id) {
                    order.sort_unstable_by_key(|&(id, _)| id);
                }
            }

            let next_m = &mut next_motion[kind];
            next_m.clear();
            next_m.resize_with(records.len(), Motion::new);

            let add = &mut added[kind];
            add.clear();
            let rem = &mut removed[kind];
            rem.clear();

            // Walk existing records in ascending ID order (`order`).
            for (prev_idx, &(id, prev_at)) in order.iter().enumerate() {
                let next_at = if same {
                    Some(prev_at)
                } else {
                    cur_index.get(&id).copied()
                };
                let Some(next_at) = next_at else {
                    rem.push(id);
                    continue;
                };
                let old_rec = &before.expect("order built from before")[prev_at];
                let next_rec = &records[next_at];
                let old_m: &[i64] = held_motion[kind].get(prev_at).map_or(&[], |m| m.as_slice());

                // Fast path: unchanged still cover or fragment sends nothing and stays still.
                let unchanged = match (kind, previous) {
                    (COVERS, Some(prev)) => same && scene.same_cover(prev, next_at),
                    (FRAGMENTS, Some(prev)) => scene.same_fragment(prev, next_at, prev_at),
                    _ => false,
                };
                if unchanged && is_still(old_m) {
                    debug_assert_eq!(old_rec, next_rec, "a skipped record is the client's copy");
                    next_m[next_at].clear();
                    continue;
                }

                match kind {
                    TANKS => {
                        if let Some(delta) = diff_tank(
                            prev_idx,
                            prev_at,
                            next_at,
                            old_rec,
                            next_rec,
                            old_m,
                            &mut next_m[next_at],
                        ) {
                            tank_deltas.push(delta);
                        }
                    }
                    COVERS | FRAGMENTS => {
                        let slot = usize::from(kind == FRAGMENTS);
                        if let Some(delta) = diff_pose(
                            kind,
                            prev_idx,
                            prev_at,
                            next_at,
                            old_rec,
                            next_rec,
                            old_m,
                            &mut next_m[next_at],
                        ) {
                            pose_deltas[slot].push(delta);
                        }
                    }
                    _ => {
                        let slot = usize::from(kind != MINES);
                        let changed = slice_has_changes(fields, 0, old_rec, next_rec, old_m);
                        next_m[next_at].clear();
                        update_slice_motion(fields, 0, old_rec, next_rec, &mut next_m[next_at]);
                        if is_still(&next_m[next_at]) {
                            next_m[next_at].clear();
                        }
                        if changed {
                            general_deltas[slot].push((prev_idx, prev_at, next_at));
                        }
                    }
                }
            }

            // Newly added records (ids not in `previous`).
            if !same {
                for (next_at, rec) in records.iter().enumerate() {
                    if before.is_none() || !held_index.contains_key(&rec.id) {
                        add.push((rec.id, next_at));
                    }
                }
                if !add.is_sorted_by_key(|&(id, _)| id) {
                    add.sort_unstable_by_key(|&(id, _)| id);
                }
            }

            let existing_nonempty = match kind {
                TANKS => !tank_deltas.is_empty(),
                COVERS => !pose_deltas[0].is_empty(),
                FRAGMENTS => !pose_deltas[1].is_empty(),
                MINES => !general_deltas[0].is_empty(),
                _ => !general_deltas[1].is_empty(),
            };
            if existing_nonempty || !add.is_empty() {
                updated_kinds |= 1 << kind;
            }
            if !rem.is_empty() {
                removed_kinds |= 1 << kind;
            }
        }

        // Pass 2: write the whole frame into ONE BitWriter with a 1-byte header.
        let flags_at = out.len();
        out.push(0);
        let mut sections = 0u8;
        let expected_elapsed = thousandths(tick as f64 * STEP);
        let elapsed = thousandths(scene.elapsed);
        let custom_elapsed = elapsed != expected_elapsed;

        let match_changed = match previous {
            Some(prev) => slice_has_changes(
                MATCH_FIELDS,
                0,
                &prev.match_record,
                &scene.match_record,
                &self.match_motion,
            ),
            None => true,
        };

        {
            let mut bw = BitWriter::new(out);
            if custom_elapsed {
                let prev_elapsed = previous.map_or(0, |scene| thousandths(scene.elapsed));
                bw.put_rice_signed(elapsed - prev_elapsed, 4);
            }
            if match_changed {
                sections |= MATCH_SECTION as u8;
                match previous {
                    Some(prev) => {
                        let wrote = write_slice_bits(
                            MATCH_FIELDS,
                            0,
                            &prev.match_record,
                            &scene.match_record,
                            &self.match_motion,
                            &mut bw,
                        );
                        debug_assert!(wrote);
                    }
                    None => {
                        let mut empty = WireRecord::default();
                        empty.reset(0, MATCH_FIELDS.len());
                        let wrote = write_slice_bits(
                            MATCH_FIELDS,
                            0,
                            &empty,
                            &scene.match_record,
                            &[],
                            &mut bw,
                        );
                        debug_assert!(wrote);
                    }
                }
            }
            match previous {
                Some(prev) => {
                    update_slice_motion(
                        MATCH_FIELDS,
                        0,
                        &prev.match_record,
                        &scene.match_record,
                        &mut self.match_motion,
                    );
                    if is_still(&self.match_motion) {
                        self.match_motion.clear();
                    }
                }
                None => self.match_motion.clear(),
            }

            if updated_kinds != 0 {
                sections |= UPDATES_SECTION as u8;
                bw.put_bits(updated_kinds, 5);
                for kind in 0..ENTITY_TYPES.len() {
                    if updated_kinds & (1 << kind) == 0 {
                        continue;
                    }
                    let before = previous.map(|s| &s.entities[kind]);
                    let records = &scene.entities[kind];
                    let prev_len = prev_order[kind].len();
                    match kind {
                        TANKS => {
                            write_existing_indices(prev_len, tank_deltas, |d| d.prev_idx, &mut bw);
                            if let Some(before) = before {
                                for delta in tank_deltas.iter() {
                                    let old_m = held_motion[kind]
                                        .get(delta.prev_at)
                                        .map_or(&[][..], |m| m.as_slice());
                                    write_tank_delta(
                                        delta,
                                        &before[delta.prev_at],
                                        &records[delta.next_at],
                                        old_m,
                                        &mut bw,
                                    );
                                }
                            }
                        }
                        COVERS | FRAGMENTS => {
                            let slot = usize::from(kind == FRAGMENTS);
                            let deltas = &pose_deltas[slot];
                            write_existing_indices(prev_len, deltas, |d| d.prev_idx, &mut bw);
                            if let Some(before) = before {
                                for delta in deltas.iter() {
                                    let old_m = held_motion[kind]
                                        .get(delta.prev_at)
                                        .map_or(&[][..], |m| m.as_slice());
                                    write_pose_delta(
                                        kind,
                                        delta,
                                        &before[delta.prev_at],
                                        &records[delta.next_at],
                                        old_m,
                                        &mut bw,
                                    );
                                }
                            }
                        }
                        _ => {
                            let slot = usize::from(kind != MINES);
                            let deltas = &general_deltas[slot];
                            write_existing_indices(prev_len, deltas, |&(i, _, _)| i, &mut bw);
                            if let Some(before) = before {
                                for &(_, prev_at, next_at) in deltas.iter() {
                                    let old_m = held_motion[kind]
                                        .get(prev_at)
                                        .map_or(&[][..], |m| m.as_slice());
                                    let wrote = write_slice_bits(
                                        ENTITY_FIELDS[kind],
                                        0,
                                        &before[prev_at],
                                        &records[next_at],
                                        old_m,
                                        &mut bw,
                                    );
                                    debug_assert!(wrote);
                                }
                            }
                        }
                    }
                    let add = &added[kind];
                    bw.put_bit(!add.is_empty());
                    if !add.is_empty() {
                        bw.put_varint(add.len() as u64);
                        let mut last_id = 0u32;
                        for &(id, next_at) in add.iter() {
                            bw.put_varint(u64::from(id - last_id));
                            last_id = id;
                            write_full_record_bits(ENTITY_FIELDS[kind], &records[next_at], &mut bw);
                        }
                    }
                }
            }

            if removed_kinds != 0 {
                sections |= REMOVED_SECTION as u8;
                bw.put_bits(removed_kinds, 5);
                for (kind, rem) in removed.iter().enumerate() {
                    if removed_kinds & (1 << kind) == 0 {
                        continue;
                    }
                    bw.put_varint(rem.len() as u64);
                    let mut last = 0u32;
                    for &id in rem.iter() {
                        bw.put_varint(u64::from(id - last));
                        last = id;
                    }
                }
            }

            if !events.is_empty() {
                sections |= EVENTS_SECTION as u8;
                let frame_tick = thousandths(tick as f64);
                let consecutive = events
                    .windows(2)
                    .all(|pair| pair[1].event_id == pair[0].event_id + 1);
                let all_frame_tick = events.iter().all(|ev| thousandths(ev.tick) == frame_tick);
                bw.put_varint(events.len() as u64);
                bw.put_bit(consecutive);
                bw.put_bit(all_frame_tick);
                if consecutive {
                    bw.put_varint(events[0].event_id);
                }
                let mut last_id = 0u64;
                for event in events {
                    if !consecutive {
                        bw.put_varint(event.event_id - last_id);
                        last_id = event.event_id;
                    }
                    if !all_frame_tick {
                        bw.put_rice_signed(frame_tick - thousandths(event.tick), 4);
                    }
                    write_event(record, &event.event);
                    write_event_bits(record, &mut bw);
                }
            }

            bw.finish();
        }

        if !paths.is_empty() {
            sections |= PATHS_SECTION as u8;
            put_varint(out, paths.len() as u64);
            for entry in paths {
                entry.write_binary(out, tick);
            }
        }

        out[flags_at] = sections
            | if custom_elapsed {
                CUSTOM_ELAPSED_FLAG
            } else {
                0
            };

        let current = std::mem::take(scene);
        for (kind, same) in same_ids.into_iter().enumerate() {
            if !same {
                std::mem::swap(&mut self.index[kind], &mut self.current[kind]);
            }
        }
        std::mem::swap(&mut self.motion, &mut self.next_motion);
        if let Some(old) = self.previous.replace(current) {
            *scene = old;
        }
    }
}

/// Writes one record's motion (a mask of non-zero slots + their signed values).
fn write_single_motion(motion: &Motion, out: &mut Vec<u8>) {
    let mask = motion
        .iter()
        .enumerate()
        .filter(|(_, change)| **change != 0)
        .fold(0u64, |mask, (index, _)| mask | 1 << index);
    put_varint(out, mask);
    for change in motion.iter().filter(|change| **change != 0) {
        put_signed(out, *change);
    }
}

/// Reads one record's motion into a vector sized to `fields.len()`, validating movable slots.
fn read_single_motion(
    reader: &mut WireReader<'_>,
    fields: &[Field],
    wire: &WireRecord,
) -> ReadResult<Motion> {
    let mask = reader.varint()?;
    if mask >> fields.len() != 0 {
        return Err("Invalid motion".into());
    }
    if mask == 0 {
        return Ok(Motion::new());
    }
    let mut motion = vec![0; fields.len()];
    for (index, change) in motion.iter_mut().enumerate() {
        if mask & (1 << index) != 0 {
            let value = reader.signed()?;
            if value == 0 {
                return Err("Invalid motion".into());
            }
            let movable = matches!(
                fields[index].kind,
                FieldKind::Fixed(_) | FieldKind::Angle(_) | FieldKind::QuatS3(_)
            ) && matches!(wire.slots.get(index), Some(Slot::Number(_)));
            if !movable {
                return Err("Invalid motion".into());
            }
            *change = value;
        }
    }
    Ok(motion)
}

/// Writes the motion section of a baseline: per kind, the moving records in scene order.
fn write_motion(scene: &Scene, motion: &[Vec<Motion>; 5], out: &mut Vec<u8>) {
    for (kind, records) in scene.entities.iter().enumerate() {
        let moving: Vec<(&WireRecord, &Motion)> = records
            .iter()
            .zip(&motion[kind])
            .filter(|(_, motion)| !is_still(motion))
            .collect();
        put_varint(out, moving.len() as u64);
        let mut previous = 0;
        for (record, motion) in moving {
            put_signed(out, i64::from(record.id) - previous);
            previous = i64::from(record.id);
            write_single_motion(motion, out);
        }
    }
}

/// Reads a baseline's motion section onto the records `state` holds.
fn read_motion(reader: &mut WireReader<'_>, state: &mut MirrorScene) -> ReadResult<()> {
    for kind in 0..ENTITY_TYPES.len() {
        let fields = ENTITY_FIELDS[kind];
        let count = reader.varint()?;
        if count > ENTITY_LIMITS[kind] as u64 {
            return Err("Invalid list".into());
        }
        let mut id = 0i64;
        for _ in 0..count {
            id += reader.signed()?;
            let id = u32::try_from(id).map_err(|_| "Invalid entity id".to_string())?;
            let (wire, held) = match kind {
                TANKS => state
                    .tanks
                    .get_mut(id)
                    .map(|stored| (&stored.wire, &mut stored.motion)),
                COVERS => state
                    .covers
                    .get_mut(id)
                    .map(|stored| (&stored.wire, &mut stored.motion)),
                FRAGMENTS => state
                    .fragments
                    .get_mut(id)
                    .map(|stored| (&stored.wire, &mut stored.motion)),
                MINES => state
                    .mines
                    .get_mut(id)
                    .map(|stored| (&stored.wire, &mut stored.motion)),
                _ => state
                    .pickups
                    .get_mut(id)
                    .map(|stored| (&stored.wire, &mut stored.motion)),
            }
            .ok_or_else(|| "Unknown motion".to_string())?;
            if !held.is_empty() {
                return Err("Invalid motion".into());
            }
            let motion = read_single_motion(reader, fields, wire)?;
            if motion.is_empty() {
                return Err("Invalid motion".into());
            }
            *held = motion;
        }
    }
    state.match_motion = read_single_motion(reader, MATCH_FIELDS, &state.match_wire)?;
    Ok(())
}

/// Snapshot header flags: low nibble holds `round_id` when in `1..=15` (`0` = varint follows).
const SNAP_SEQ_DIFF: u8 = 0x10;
const SNAP_MULTI_FRAME: u8 = 0x20;

/// Writes a snapshot message's header: compact flags byte, optional `round_id`, `tick`,
/// optional signed `first_seq - tick`, and optional `count` when not 1.
pub fn write_snapshot_header(
    out: &mut Vec<u8>,
    round_id: u64,
    tick: u64,
    first_seq: u64,
    count: usize,
) {
    out.push(SNAPSHOT_MESSAGE);
    let inline_round = (1..=15).contains(&round_id);
    let seq_diff = first_seq != tick;
    let multi = count != 1;
    let flags = if inline_round { round_id as u8 } else { 0 }
        | if seq_diff { SNAP_SEQ_DIFF } else { 0 }
        | if multi { SNAP_MULTI_FRAME } else { 0 };
    out.push(flags);
    if !inline_round {
        put_varint(out, round_id);
    }
    put_varint(out, tick);
    if seq_diff {
        put_signed(out, (first_seq as i64).wrapping_sub(tick as i64));
    }
    if multi {
        put_varint(out, count as u64);
    }
}

/// Writes one frame of a snapshot message whose last frame is at `tick`. Earlier frames
/// prefix their tick back from `tick` and body length; the last frame is at `tick` and
/// runs to the end of the message.
pub fn write_snapshot_frame(
    out: &mut Vec<u8>,
    tick: u64,
    frame_tick: u64,
    body: &[u8],
    last: bool,
) {
    if !last {
        put_varint(out, tick - frame_tick);
        put_varint(out, body.len() as u64);
    } else {
        debug_assert_eq!(tick, frame_tick, "last frame is at the batch tick");
    }
    out.extend_from_slice(body);
}

/// The seat message's flags: which parts follow.
const SEAT_ACK: u8 = 1;
const SEAT_HULL: u8 = 2;
/// With the hull: it is written as a change from the previous seat message's.
const SEAT_HULL_CHANGE: u8 = 4;
/// With the hull: moving bodies follow it.
const SEAT_BODIES: u8 = 8;

/// What a connection's last seat message left its reader with, which the next one is
/// written against. The host and the client both start from the default again at every
/// baseline it sends or receives, and seat messages arrive in order between them.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct SeatReference {
    /// The acknowledged input sequence and its two ticks.
    ack: [u64; 3],
    /// The hull as sent ([`HullState::as_sent`]), while the seat's tank lives.
    hull: Option<HullState>,
    /// Second-order velocity and spin motion for the hull.
    hull_motion: HullMotion,
    /// Previous seat's moving bodies (as sent), for velocity/spin delta coding.
    bodies: Vec<MovingBody>,
}

/// Writes a seat message after the snapshot message(s) of one host interval. Keeps the
/// leading `[SEAT_MESSAGE, flags]` and optional byte-aligned zigzag `ack_seq` delta so
/// the traffic bots' header reader extracts `ackChange` directly, then bit-packs the rest
/// with Golomb-Rice coding.
pub fn write_seat(
    out: &mut Vec<u8>,
    ack: &Ack,
    hull: Option<(&HullState, &[MovingBody])>,
    reference: &mut SeatReference,
) {
    out.push(SEAT_MESSAGE);
    let flags_at = out.len();
    out.push(0);
    let mut flags = 0u8;
    let acknowledged = [
        ack.input_seq.max(0) as u64,
        ack.applied_tick,
        ack.arrival_tick,
    ];
    let ack_changed = acknowledged != reference.ack;
    let mut ack_deltas = [0i64; 3];
    if ack_changed {
        flags |= SEAT_ACK;
        for i in 0..3 {
            ack_deltas[i] = (acknowledged[i] as i64).wrapping_sub(reference.ack[i] as i64);
        }
        // Keep `ack_seq` delta byte-aligned right after `flags` for the traffic bots' header reader.
        put_signed(out, ack_deltas[0]);
        reference.ack = acknowledged;
    }
    let previous = reference.hull.take();
    let has_tail = ack_changed || hull.is_some();
    if has_tail {
        let mut bw = BitWriter::new(out);
        if ack_changed {
            bw.put_rice_signed(ack_deltas[1] - 3, 1);
            bw.put_rice_signed(ack_deltas[2] - 3, 1);
        }
        if let Some((hull, bodies)) = hull {
            flags |= SEAT_HULL;
            let previous = previous.filter(|previous| hull.continues(previous));
            if previous.is_some() {
                flags |= SEAT_HULL_CHANGE;
            }
            hull.write_bits(previous.as_ref(), &mut reference.hull_motion, &mut bw);
            if !bodies.is_empty() {
                flags |= SEAT_BODIES;
                bw.put_bits((bodies.len() - 1) as u64, 5);
                for body in bodies {
                    body.write_bits(&reference.bodies, &mut bw);
                }
                reference.bodies.clear();
                reference
                    .bodies
                    .extend(bodies.iter().map(MovingBody::as_sent));
            } else {
                reference.bodies.clear();
            }
            reference.hull = Some(hull.as_sent());
        } else {
            reference.hull_motion = HullMotion::default();
            reference.bodies.clear();
        }
        bw.finish();
    } else {
        reference.hull_motion = HullMotion::default();
        reference.bodies.clear();
    }
    out[flags_at] = flags;
}

/// A seat message, to read against its connection's [`SeatReference`].
#[derive(Clone, Debug)]
pub struct SeatMessage<'a> {
    reader: WireReader<'a>,
}

/// A seat message, read: what the host applied and holds for the seat after `tick`.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct SeatState {
    /// The latest input sequence the host applied for this seat.
    pub ack: u64,
    /// The tick that input first drove, and the first it could have driven on arrival.
    pub ack_tick: u64,
    pub ack_arrival: u64,
    /// The seat's tank after the last frame, while it lives.
    pub hull: Option<HullState>,
    /// With the hull: the bodies moving near it ([`MovingBody::capture_near`]).
    pub bodies: Vec<MovingBody>,
}

impl SeatMessage<'_> {
    /// Reads the message against `reference`, which moves on only if it reads whole.
    pub fn read(&self, reference: &mut SeatReference, tick: u64) -> ReadResult<SeatState> {
        let mut reader = self.reader.clone();
        let flags = reader.byte()?;
        let hull_part = flags & (SEAT_HULL_CHANGE | SEAT_BODIES);
        if flags >> 4 != 0 || (hull_part != 0 && flags & SEAT_HULL == 0) {
            return Err("Invalid seat flags".into());
        }
        let mut ack = reference.ack;
        if flags & SEAT_ACK != 0 {
            ack[0] = ack[0]
                .checked_add_signed(reader.signed()?)
                .ok_or("Invalid ack")?;
        }
        let mut hull_motion = reference.hull_motion;
        let has_tail = (flags & (SEAT_ACK | SEAT_HULL)) != 0;
        let (hull, bodies) = if has_tail {
            let mut br = BitReader::new(reader.rest());
            if flags & SEAT_ACK != 0 {
                let d1 = br
                    .read_rice_signed(1)?
                    .checked_add(3)
                    .ok_or("Invalid ack")?;
                let d2 = br
                    .read_rice_signed(1)?
                    .checked_add(3)
                    .ok_or("Invalid ack")?;
                ack[1] = ack[1].checked_add_signed(d1).ok_or("Invalid ack")?;
                ack[2] = ack[2].checked_add_signed(d2).ok_or("Invalid ack")?;
            }
            let result = if flags & SEAT_HULL != 0 {
                let previous = if flags & SEAT_HULL_CHANGE != 0 {
                    Some(reference.hull.as_ref().ok_or("No previous hull")?)
                } else {
                    None
                };
                let hull = HullState::read_bits(&mut br, previous, &mut hull_motion, tick)?;
                let mut bodies = Vec::new();
                if flags & SEAT_BODIES != 0 {
                    let count = br.read_bits(5)? as usize + 1;
                    if count > MAX_MOVING_BODIES {
                        return Err("Invalid moving bodies".into());
                    }
                    bodies = (0..count)
                        .map(|_| MovingBody::read_bits(&mut br, &reference.bodies))
                        .collect::<ReadResult<Vec<_>>>()?;
                }
                (Some(hull), bodies)
            } else {
                hull_motion = HullMotion::default();
                (None, Vec::new())
            };
            br.finish()?;
            result
        } else {
            if !reader.is_empty() {
                return Err("Trailing data".into());
            }
            hull_motion = HullMotion::default();
            (None, Vec::new())
        };
        reference.ack = ack;
        reference.hull = hull;
        reference.hull_motion = hull_motion;
        reference.bodies = bodies.clone();
        Ok(SeatState {
            ack: ack[0],
            ack_tick: ack[1],
            ack_arrival: ack[2],
            hull,
            bodies,
        })
    }
}

/// A `full` baseline's header, with its scene still to read.
#[derive(Clone, Debug)]
pub struct Baseline<'a> {
    pub round_id: u64,
    pub tick: u64,
    pub seq: u64,
    pub event_cursor: u64,
    pub room_epoch: &'a str,
    scene: WireReader<'a>,
}

/// A snapshot message's header, with its frames still to read.
#[derive(Clone, Debug)]
pub struct SnapshotBatch<'a> {
    pub round_id: u64,
    /// The last frame's tick.
    pub tick: u64,
    pub first_seq: u64,
    pub count: u64,
    read: u64,
    frames: WireReader<'a>,
}

impl SnapshotBatch<'_> {
    /// Frames not yet read or skipped.
    pub fn remaining(&self) -> u64 {
        self.count - self.read
    }

    /// Skips the frames up to sequence number `seq`, which a client already holds.
    pub fn skip_through(&mut self, seq: u64) -> ReadResult<()> {
        while self.read < self.count && self.first_seq + self.read <= seq {
            if self.read + 1 == self.count {
                self.frames = WireReader::new(&[]);
            } else {
                self.frames.varint()?;
                let length = self.frames.varint()?;
                let length = usize::try_from(length).map_err(|_| "Invalid frame length")?;
                self.frames.bytes(length)?;
            }
            self.read += 1;
        }
        Ok(())
    }
}

/// A binary server message.
#[derive(Clone, Debug)]
pub enum BinaryMessage<'a> {
    Full(Baseline<'a>),
    Snapshot(SnapshotBatch<'a>),
    Seat(SeatMessage<'a>),
}

/// Reads a binary message's header.
pub fn read_binary_message(bytes: &[u8]) -> ReadResult<BinaryMessage<'_>> {
    let mut reader = WireReader::new(bytes);
    match reader.byte()? {
        FULL_MESSAGE => Ok(BinaryMessage::Full(Baseline {
            round_id: reader.varint()?,
            tick: reader.varint()?,
            seq: reader.varint()?,
            event_cursor: reader.varint()?,
            room_epoch: reader.text(MAX_EPOCH_BYTES)?,
            scene: reader,
        })),
        SNAPSHOT_MESSAGE => {
            let flags = reader.byte()?;
            if flags & 0xc0 != 0 {
                return Err("Invalid snapshot header".into());
            }
            let round_id = if flags & 0x0f != 0 {
                u64::from(flags & 0x0f)
            } else {
                reader.varint()?
            };
            let tick = reader.varint()?;
            let first_seq = if flags & SNAP_SEQ_DIFF != 0 {
                tick.checked_add_signed(reader.signed()?)
                    .ok_or("Invalid sequence")?
            } else {
                tick
            };
            let count = if flags & SNAP_MULTI_FRAME != 0 {
                reader.varint()?
            } else {
                1
            };
            Ok(BinaryMessage::Snapshot(SnapshotBatch {
                round_id,
                tick,
                first_seq,
                count,
                read: 0,
                frames: reader,
            }))
        }
        SEAT_MESSAGE => Ok(BinaryMessage::Seat(SeatMessage { reader })),
        _ => Err("Unknown message".into()),
    }
}

/// What a snapshot frame brought besides the scene change.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct FrameExtras {
    pub events: Vec<TimedEvent>,
    pub paths: Vec<PathEntry>,
}

/// A client's mirror of the host's stream.
#[derive(Clone, Debug)]
pub struct StateMirror {
    pub state: Option<MirrorScene>,
    /// Shells in flight at `tick`.
    pub shots: LivePaths,
    pub room_epoch: String,
    pub round_id: u64,
    pub seq: u64,
    pub tick: u64,
    pub event_cursor: u64,
    pub needs_full: bool,
    /// The frame every snapshot decodes into, keeping its buffers between frames.
    scratch: DecodedFrame,
}

impl Default for StateMirror {
    fn default() -> Self {
        Self {
            state: None,
            shots: LivePaths::default(),
            room_epoch: String::new(),
            round_id: 0,
            seq: 0,
            tick: 0,
            event_cursor: 0,
            needs_full: true,
            scratch: DecodedFrame::default(),
        }
    }
}

/// Entries a kind keeps from the records its store replaced or removed, for the next
/// frames' updates to copy into: a record's wire slots, motion and value buffers.
const MAX_SPARE_RECORDS: usize = 256;

/// Validated changes for one kind, applied only once the whole frame is valid.
#[derive(Clone, Debug)]
struct KindChanges<T> {
    updates: Vec<Stored<T>>,
    /// Number of existing-entity updates at the front of `updates`, sorted by ascending id.
    existing_updates: usize,
    removals: Vec<u32>,
    /// Entries the store gave back, refilled by later updates instead of allocating.
    spare: Vec<Stored<T>>,
}

impl<T> Default for KindChanges<T> {
    fn default() -> Self {
        Self {
            updates: Vec::new(),
            existing_updates: 0,
            removals: Vec::new(),
            spare: Vec::new(),
        }
    }
}

fn keep_spare<T>(spare: &mut Vec<Stored<T>>, stored: Stored<T>) {
    if spare.len() < MAX_SPARE_RECORDS {
        spare.push(stored);
    }
}

impl<T> KindChanges<T> {
    fn clear(&mut self) {
        let Self {
            updates,
            existing_updates,
            removals,
            spare,
        } = self;
        for stored in updates.drain(..) {
            keep_spare(spare, stored);
        }
        *existing_updates = 0;
        removals.clear();
    }

    fn entry(&mut self) -> (WireRecord, Motion, Option<T>) {
        match self.spare.pop() {
            Some(Stored {
                wire,
                value,
                motion,
            }) => (wire, motion, Some(value)),
            None => (WireRecord::default(), Motion::new(), None),
        }
    }

    fn resulting_len(&self, store: &EntityStore<T>) -> usize {
        let added = self
            .updates
            .iter()
            .filter(|stored| !store.contains(stored.wire.id))
            .count();
        store.len() + added - self.removals.len()
    }

    fn apply(&mut self, store: &mut EntityStore<T>) {
        let Self {
            updates,
            existing_updates,
            removals,
            spare,
        } = self;
        for stored in updates.drain(..) {
            if let Some(old) = store.upsert(stored) {
                keep_spare(spare, old);
            }
        }
        *existing_updates = 0;
        store.remove_all(removals, |old| keep_spare(spare, old));
        removals.clear();
    }
}

#[derive(Clone, Debug, Default)]
struct FrameChanges {
    tanks: KindChanges<RenderTank>,
    covers: KindChanges<RenderCover>,
    fragments: KindChanges<RenderFragment>,
    mines: KindChanges<Mine>,
    pickups: KindChanges<Pickup>,
}

impl FrameChanges {
    fn clear(&mut self) {
        self.tanks.clear();
        self.covers.clear();
        self.fragments.clear();
        self.mines.clear();
        self.pickups.clear();
    }
}

type ReadValue<T> = fn(&WireRecord, Option<T>) -> ReadResult<T>;

fn read_tank_value(record: &WireRecord, spare: Option<RenderTank>) -> ReadResult<RenderTank> {
    read_tank_reusing(record, spare)
}

fn read_cover_value(record: &WireRecord, _: Option<RenderCover>) -> ReadResult<RenderCover> {
    read_cover(record)
}

fn read_fragment_value(
    record: &WireRecord,
    _: Option<RenderFragment>,
) -> ReadResult<RenderFragment> {
    read_fragment(record)
}

fn read_mine_value(record: &WireRecord, _: Option<Mine>) -> ReadResult<Mine> {
    read_mine(record)
}

fn read_pickup_value(record: &WireRecord, _: Option<Pickup>) -> ReadResult<Pickup> {
    read_pickup(record)
}

/// Reads existing + added updates for one entity kind out of `br` into `changes`.
#[allow(clippy::too_many_arguments)]
fn read_kind_updates<T>(
    store: &EntityStore<T>,
    changes: &mut KindChanges<T>,
    kind: usize,
    br: &mut BitReader<'_>,
    read: ReadValue<T>,
    claim: &mut impl FnMut(u64) -> ReadResult<()>,
    indices_buf: &mut Vec<usize>,
    order_buf: &mut Vec<(u32, usize)>,
    mut view: Option<&mut Vec<ChangedRecord>>,
) -> ReadResult<()> {
    let label = |error: String| format!("{}: {error}", ENTITY_TYPES[kind]);
    let prev_len = store.records.len();
    read_existing_indices(prev_len, br, indices_buf)?;
    claim(indices_buf.len() as u64)?;

    // Check if store.records is already sorted by ascending id (99.9% of ticks).
    let sorted = store.records.is_sorted_by_key(|stored| stored.wire.id);
    if !sorted && !indices_buf.is_empty() {
        order_buf.clear();
        order_buf.extend(
            store
                .records
                .iter()
                .enumerate()
                .map(|(at, stored)| (stored.wire.id, at)),
        );
        order_buf.sort_unstable_by_key(|&(id, _)| id);
    }

    for &prev_idx in indices_buf.iter() {
        let store_at = if sorted {
            prev_idx
        } else {
            order_buf[prev_idx].1
        };
        let stored = &store.records[store_at];
        let id = stored.wire.id;
        let (mut wire, mut motion, spare) = changes.entry();
        wire.clone_from(&stored.wire);
        motion.clone_from(&stored.motion);
        let changed = match kind {
            TANKS => read_tank_delta(&mut wire, &mut motion, br),
            COVERS | FRAGMENTS => read_pose_delta(kind, &mut wire, &mut motion, br),
            _ => {
                let mut ch = ChangedFields::default();
                read_slice_moving_bits(ENTITY_FIELDS[kind], 0, &mut wire, &mut motion, br, &mut ch)
                    .map(|()| {
                        if is_still(&motion) {
                            motion.clear();
                        }
                        ch
                    })
            }
        }
        .map_err(&label)?;
        let value = read(&wire, spare).map_err(&label)?;
        if let Some(view) = view.as_deref_mut()
            && changed != ChangedFields::default()
        {
            view.push(ChangedRecord {
                kind,
                id,
                changed,
                added: false,
                record: wire.clone(),
            });
        }
        changes.updates.push(Stored {
            wire,
            value,
            motion,
        });
    }
    changes.existing_updates = changes.updates.len();

    // Newly added records.
    if br.read_bit()? {
        let added_count = br.varint()?;
        if added_count == 0 {
            return Err("Invalid changes".into());
        }
        claim(added_count)?;
        let mut id = 0u32;
        for index in 0..added_count {
            let step = br.varint32()?;
            if index > 0 && step == 0 {
                return Err("Duplicate change".into());
            }
            id = id
                .checked_add(step)
                .ok_or_else(|| "Invalid entity id".to_string())?;
            if store.contains(id) {
                return Err("Duplicate change".into());
            }
            let (mut wire, mut motion, spare) = changes.entry();
            wire.id = id;
            motion.clear();
            let changed =
                read_full_record_bits(ENTITY_FIELDS[kind], &mut wire, br).map_err(&label)?;
            let value = read(&wire, spare).map_err(&label)?;
            if let Some(view) = view.as_deref_mut() {
                view.push(ChangedRecord {
                    kind,
                    id,
                    changed,
                    added: true,
                    record: wire.clone(),
                });
            }
            changes.updates.push(Stored {
                wire,
                value,
                motion,
            });
        }
    }
    Ok(())
}

/// Moves on every moving record of `store` the frame neither changed nor removed.
fn move_held<T>(
    store: &EntityStore<T>,
    changes: &mut KindChanges<T>,
    removed: &[u32],
    kind: usize,
    read: ReadValue<T>,
    mut view: Option<&mut Vec<ChangedRecord>>,
) -> ReadResult<()> {
    let existing = changes.existing_updates;
    for stored in store
        .records
        .iter()
        .filter(|stored| !stored.motion.is_empty())
    {
        let id = stored.wire.id;
        // Existing updates were appended in ascending id order (before any added records, whose
        // ids are not in `store`); removals are likewise ascending.
        let already_updated = changes.updates[..existing]
            .binary_search_by_key(&id, |u| u.wire.id)
            .is_ok();
        if already_updated || removed.binary_search(&id).is_ok() {
            continue;
        }
        let (mut wire, mut motion, spare) = changes.entry();
        wire.clone_from(&stored.wire);
        motion.clone_from(&stored.motion);
        let changed = match kind {
            TANKS => advance_tank_unsent(&mut wire, &mut motion),
            COVERS | FRAGMENTS => advance_pose_unsent(kind, &mut wire, &mut motion),
            _ => move_on(ENTITY_FIELDS[kind], &mut wire, &motion),
        };
        if let Some(view) = view.as_deref_mut()
            && changed != ChangedFields::default()
        {
            view.push(ChangedRecord {
                kind,
                id,
                changed,
                added: false,
                record: wire.clone(),
            });
        }
        let value = read(&wire, spare)?;
        changes.updates.push(Stored {
            wire,
            value,
            motion,
        });
    }
    Ok(())
}

/// Queues the removal of record `id`, which the mirror must hold and the frame must not
/// also change.
fn remove<T>(store: &EntityStore<T>, changes: &mut KindChanges<T>, id: u32) -> ReadResult<()> {
    if changes.updates.iter().any(|stored| stored.wire.id == id) {
        return Err("Duplicate change".into());
    }
    if !store.contains(id) {
        return Err("Unknown removal".into());
    }
    changes.removals.push(id);
    Ok(())
}

/// One record a frame changed, for the JSON view.
#[derive(Clone, Debug)]
pub struct ChangedRecord {
    pub kind: usize,
    pub id: u32,
    pub changed: ChangedFields,
    /// The client did not hold it before: the frame sent it whole.
    pub added: bool,
    pub record: WireRecord,
}

/// A decoded, validated frame, applied by [`StateMirror::commit`].
#[derive(Clone, Debug, Default)]
pub struct DecodedFrame {
    pub seq: u64,
    pub tick: u64,
    pub elapsed: f64,
    changes: FrameChanges,
    /// The match record and motion after this frame, meaningful with `match_change`.
    match_wire: WireRecord,
    match_motion: Motion,
    match_change: Option<(Match, ChangedFields)>,
    pub removed: [Vec<u32>; 5],
    pub events: Vec<TimedEvent>,
    pub paths: Vec<PathEntry>,
    /// The shells in flight after this frame.
    shots: LivePaths,
    event_cursor: u64,
    /// Filled only when decoding for the JSON view.
    pub changed: Vec<ChangedRecord>,
    /// Scratch buffers reused across frames.
    event_record: WireRecord,
    indices_buf: Vec<usize>,
    order_buf: Vec<(u32, usize)>,
}

impl DecodedFrame {
    /// The match record after this frame and the fields it changed, if any.
    pub fn match_change(&self) -> Option<(&WireRecord, ChangedFields)> {
        self.match_change
            .as_ref()
            .map(|(_, changed)| (&self.match_wire, *changed))
    }

    fn clear(&mut self) {
        self.changes.clear();
        self.match_change = None;
        for removed in &mut self.removed {
            removed.clear();
        }
        self.events.clear();
        self.paths.clear();
        self.changed.clear();
    }
}

impl StateMirror {
    /// Adopts a `full` baseline for the given room instance and round. Errors leave the
    /// mirror unchanged.
    pub fn apply_full(
        &mut self,
        baseline: &Baseline<'_>,
        room_epoch: &str,
        round_id: u64,
    ) -> ReadResult<()> {
        if baseline.room_epoch != room_epoch || baseline.round_id != round_id {
            return Err("Wrong baseline identity".into());
        }
        let mut scene = baseline.scene.clone();
        let mut state = MirrorScene::read(&mut scene)?;
        let shots = LivePaths::read_binary(&mut scene, baseline.tick)
            .map_err(|error| format!("paths: {error}"))?;
        read_motion(&mut scene, &mut state).map_err(|error| format!("motion: {error}"))?;
        if !scene.is_empty() {
            return Err("Trailing data".into());
        }
        self.state = Some(state);
        self.shots = shots;
        self.room_epoch = room_epoch.to_string();
        self.round_id = round_id;
        self.seq = baseline.seq;
        self.tick = baseline.tick;
        self.event_cursor = baseline.event_cursor;
        self.needs_full = false;
        Ok(())
    }

    /// Applies the batch's next frame, returning its new events and path entries, or `None`
    /// (and `needs_full`) when the frame is invalid, out of order, or no baseline is held.
    /// A failed frame leaves the rest of the batch unreadable.
    pub fn apply_snapshot(&mut self, batch: &mut SnapshotBatch<'_>) -> Option<FrameExtras> {
        if self.state.is_none() || self.needs_full {
            return None;
        }
        let mut frame = std::mem::take(&mut self.scratch);
        let extras = match self.decode_into(batch, false, &mut frame) {
            Ok(()) => Some(self.commit_frame(&mut frame)),
            Err(_) => {
                self.needs_full = true;
                None
            }
        };
        self.scratch = frame;
        extras
    }

    /// Hands back the extras [`apply_snapshot`](Self::apply_snapshot) returned once they
    /// are read, so later frames decode their events and path entries into the same buffers.
    pub fn recycle(&mut self, extras: FrameExtras) {
        let FrameExtras {
            mut events,
            mut paths,
        } = extras;
        if events.capacity() > self.scratch.events.capacity() {
            events.clear();
            self.scratch.events = events;
        }
        if paths.capacity() > self.scratch.paths.capacity() {
            paths.clear();
            self.scratch.paths = paths;
        }
    }

    /// Reads and validates the batch's next frame without changing the mirror.
    pub fn decode(&self, batch: &mut SnapshotBatch<'_>, view: bool) -> ReadResult<DecodedFrame> {
        let mut frame = DecodedFrame::default();
        self.decode_into(batch, view, &mut frame)?;
        Ok(frame)
    }

    /// [`decode`](Self::decode) into `frame`, overwriting what it held and reusing its buffers.
    fn decode_into(
        &self,
        batch: &mut SnapshotBatch<'_>,
        view: bool,
        frame: &mut DecodedFrame,
    ) -> ReadResult<()> {
        let state = self
            .state
            .as_ref()
            .ok_or_else(|| "No baseline".to_string())?;
        if batch.read >= batch.count {
            return Err("No more frames".into());
        }
        let seq = batch.first_seq + batch.read;
        batch.read += 1;
        if seq != self.seq + 1 {
            return Err("Snapshot gap".into());
        }
        let last = batch.read == batch.count;
        let (tick, body_bytes) = if last {
            let rest = batch.frames.rest();
            batch.frames.bytes(rest.len())?;
            (batch.tick, rest)
        } else {
            let tick = batch
                .tick
                .checked_sub(batch.frames.varint()?)
                .ok_or_else(|| "Invalid tick".to_string())?;
            let length = usize::try_from(batch.frames.varint()?)
                .map_err(|_| "Invalid frame length".to_string())?;
            (tick, batch.frames.bytes(length)?)
        };
        if tick < self.tick {
            return Err("Tick went backwards".into());
        }
        let (&flags_byte, tail) = body_bytes
            .split_first()
            .ok_or_else(|| "Truncated message".to_string())?;
        if flags_byte >> 6 != 0 {
            return Err("Invalid sections".into());
        }
        let sections = u64::from(flags_byte & 0x1f);
        let custom_elapsed = flags_byte & CUSTOM_ELAPSED_FLAG != 0;

        let mut br = BitReader::new(tail);
        let elapsed_units = if custom_elapsed {
            thousandths(state.elapsed)
                .checked_add(br.read_rice_signed(4)?)
                .ok_or_else(|| "Invalid number".to_string())?
        } else {
            thousandths(tick as f64 * STEP)
        };
        let elapsed = elapsed_units as f64 / POSITION_SCALE;
        if elapsed.abs() > NUMBER_BOUND {
            return Err("elapsed: Invalid number".into());
        }

        frame.clear();
        frame.seq = seq;
        frame.tick = tick;
        frame.elapsed = elapsed;
        frame.event_cursor = self.event_cursor;

        if sections & MATCH_SECTION != 0 {
            let wire = &mut frame.match_wire;
            wire.clone_from(&state.match_wire);
            frame.match_motion.clone_from(&state.match_motion);
            let mut changed = ChangedFields::default();
            read_slice_moving_bits(
                MATCH_FIELDS,
                0,
                wire,
                &mut frame.match_motion,
                &mut br,
                &mut changed,
            )
            .map_err(|error| format!("match: {error}"))?;
            if is_still(&frame.match_motion) {
                frame.match_motion.clear();
            }
            let value = read_match(wire).map_err(|error| format!("match: {error}"))?;
            frame.match_change = Some((value, changed));
        } else if !state.match_motion.is_empty() {
            let wire = &mut frame.match_wire;
            wire.clone_from(&state.match_wire);
            frame.match_motion.clone_from(&state.match_motion);
            let changed = move_on(MATCH_FIELDS, wire, &frame.match_motion);
            let value = read_match(wire).map_err(|error| format!("match: {error}"))?;
            frame.match_change = Some((value, changed));
        }

        let mut count = 0u64;
        let mut claim = |items: u64| -> ReadResult<()> {
            count = count
                .checked_add(items)
                .filter(|count| *count <= MAX_CHANGES as u64)
                .ok_or_else(|| "Invalid changes".to_string())?;
            Ok(())
        };

        if sections & UPDATES_SECTION != 0 {
            let updated = br.read_bits(5)?;
            if updated == 0 {
                return Err("Invalid sections".into());
            }
            for kind in (0..ENTITY_TYPES.len()).filter(|kind| updated & (1 << kind) != 0) {
                let changes = &mut frame.changes;
                let view_out = view.then_some(&mut frame.changed);
                match kind {
                    TANKS => read_kind_updates(
                        &state.tanks,
                        &mut changes.tanks,
                        kind,
                        &mut br,
                        read_tank_value,
                        &mut claim,
                        &mut frame.indices_buf,
                        &mut frame.order_buf,
                        view_out,
                    ),
                    COVERS => read_kind_updates(
                        &state.covers,
                        &mut changes.covers,
                        kind,
                        &mut br,
                        read_cover_value,
                        &mut claim,
                        &mut frame.indices_buf,
                        &mut frame.order_buf,
                        view_out,
                    ),
                    FRAGMENTS => read_kind_updates(
                        &state.fragments,
                        &mut changes.fragments,
                        kind,
                        &mut br,
                        read_fragment_value,
                        &mut claim,
                        &mut frame.indices_buf,
                        &mut frame.order_buf,
                        view_out,
                    ),
                    MINES => read_kind_updates(
                        &state.mines,
                        &mut changes.mines,
                        kind,
                        &mut br,
                        read_mine_value,
                        &mut claim,
                        &mut frame.indices_buf,
                        &mut frame.order_buf,
                        view_out,
                    ),
                    _ => read_kind_updates(
                        &state.pickups,
                        &mut changes.pickups,
                        kind,
                        &mut br,
                        read_pickup_value,
                        &mut claim,
                        &mut frame.indices_buf,
                        &mut frame.order_buf,
                        view_out,
                    ),
                }?;
            }
        }

        if sections & REMOVED_SECTION != 0 {
            let removed = br.read_bits(5)?;
            if removed == 0 {
                return Err("Invalid sections".into());
            }
            for kind in (0..ENTITY_TYPES.len()).filter(|kind| removed & (1 << kind) != 0) {
                let records = br.varint()?;
                claim(records)?;
                let mut id = 0u32;
                for index in 0..records {
                    let step = br.varint32()?;
                    if index > 0 && step == 0 {
                        return Err("Duplicate change".into());
                    }
                    id = id
                        .checked_add(step)
                        .ok_or_else(|| "Unknown removal".to_string())?;
                    let changes = &mut frame.changes;
                    match kind {
                        TANKS => remove(&state.tanks, &mut changes.tanks, id),
                        COVERS => remove(&state.covers, &mut changes.covers, id),
                        FRAGMENTS => remove(&state.fragments, &mut changes.fragments, id),
                        MINES => remove(&state.mines, &mut changes.mines, id),
                        _ => remove(&state.pickups, &mut changes.pickups, id),
                    }?;
                    frame.removed[kind].push(id);
                }
            }
        }

        for (kind, name) in ENTITY_TYPES.iter().enumerate() {
            let removed = &frame.removed[kind];
            let changes = &mut frame.changes;
            let view_out = view.then_some(&mut frame.changed);
            match kind {
                TANKS => move_held(
                    &state.tanks,
                    &mut changes.tanks,
                    removed,
                    kind,
                    read_tank_value,
                    view_out,
                ),
                COVERS => move_held(
                    &state.covers,
                    &mut changes.covers,
                    removed,
                    kind,
                    read_cover_value,
                    view_out,
                ),
                FRAGMENTS => move_held(
                    &state.fragments,
                    &mut changes.fragments,
                    removed,
                    kind,
                    read_fragment_value,
                    view_out,
                ),
                MINES => move_held(
                    &state.mines,
                    &mut changes.mines,
                    removed,
                    kind,
                    read_mine_value,
                    view_out,
                ),
                _ => move_held(
                    &state.pickups,
                    &mut changes.pickups,
                    removed,
                    kind,
                    read_pickup_value,
                    view_out,
                ),
            }
            .map_err(|error| format!("{name}: {error}"))?;
        }

        let changes = &frame.changes;
        let lengths = [
            changes.tanks.resulting_len(&state.tanks),
            changes.covers.resulting_len(&state.covers),
            changes.fragments.resulting_len(&state.fragments),
            changes.mines.resulting_len(&state.mines),
            changes.pickups.resulting_len(&state.pickups),
        ];
        for (kind, length) in lengths.into_iter().enumerate() {
            if length > ENTITY_LIMITS[kind] {
                return Err(format!("entities: {}: Invalid list", ENTITY_TYPES[kind]));
            }
        }
        if lengths[TANKS] == 0 {
            return Err("Missing viewer".into());
        }

        let frame_tick = thousandths(tick as f64);
        if sections & EVENTS_SECTION != 0 {
            let ev_count = br.varint()?;
            if ev_count == 0 || ev_count > MAX_FRAME_ITEMS as u64 {
                return Err("Invalid list".into());
            }
            let consecutive = br.read_bit()?;
            let all_frame_tick = br.read_bit()?;
            let mut event_id = if consecutive { br.varint()? } else { 0 };
            let record = &mut frame.event_record;
            for i in 0..ev_count {
                if consecutive {
                    if i > 0 {
                        event_id = event_id
                            .checked_add(1)
                            .ok_or_else(|| "Invalid number".to_string())?;
                    }
                } else {
                    event_id = event_id
                        .checked_add(br.varint()?)
                        .ok_or_else(|| "Invalid number".to_string())?;
                }
                let back = if all_frame_tick {
                    0
                } else {
                    br.read_rice_signed(4)?
                };
                read_event_bits(record, &mut br).map_err(|error| format!("event: {error}"))?;
                let mut event = read_event(record).map_err(|error| format!("event: {error}"))?;
                let event_tick = frame_tick
                    .checked_sub(back)
                    .ok_or_else(|| "Invalid number".to_string())?;
                if event_id <= frame.event_cursor {
                    continue;
                }
                if event_id != frame.event_cursor + 1 || back < 0 || event_tick < 0 {
                    return Err("Event gap".into());
                }
                frame.event_cursor = event_id;
                let tick = event_tick as f64 / POSITION_SCALE;
                // resolve_contact emits the bounce and its flash together. Mark
                // the flash before prediction can consume just the bounce.
                if event.kind == SimEventType::Impact
                    && let Some(previous) = frame.events.last()
                {
                    let bounce = &previous.event;
                    event.ricochet_contact = bounce.kind == SimEventType::Ricochet
                        && previous.tick == tick
                        && bounce.id.is_some()
                        && bounce.x == event.x
                        && bounce.z == event.z
                        && bounce.size == event.size;
                }
                frame.events.push(TimedEvent {
                    event_id,
                    tick,
                    event,
                });
            }
        }

        // Byte-aligned paths section sits right after the bit-packed stream.
        frame.shots.paths.clone_from(&self.shots.paths);
        if sections & PATHS_SECTION != 0 {
            let rest = br.align_rest()?;
            let mut path_reader = WireReader::new(rest);
            let paths = path_reader.varint()?;
            if paths == 0 || paths > MAX_FRAME_ITEMS as u64 {
                return Err("Invalid list".into());
            }
            frame
                .shots
                .apply_binary_into(&mut path_reader, paths, tick, &mut frame.paths)
                .map_err(|error| format!("paths: {error}"))?;
            if !path_reader.is_empty() {
                return Err("Trailing data".into());
            }
        } else {
            br.finish()?;
        }
        Ok(())
    }

    /// Applies a frame [`decode`](Self::decode) validated against this mirror.
    pub fn commit(&mut self, mut frame: DecodedFrame) -> FrameExtras {
        self.commit_frame(&mut frame)
    }

    fn commit_frame(&mut self, frame: &mut DecodedFrame) -> FrameExtras {
        let state = self.state.as_mut().expect("decoded against a baseline");
        let changes = &mut frame.changes;
        changes.tanks.apply(&mut state.tanks);
        changes.covers.apply(&mut state.covers);
        changes.fragments.apply(&mut state.fragments);
        changes.mines.apply(&mut state.mines);
        changes.pickups.apply(&mut state.pickups);
        state.elapsed = frame.elapsed;
        if let Some((value, _)) = frame.match_change.take() {
            std::mem::swap(&mut state.match_wire, &mut frame.match_wire);
            std::mem::swap(&mut state.match_motion, &mut frame.match_motion);
            state.match_state = value;
        }
        std::mem::swap(&mut self.shots, &mut frame.shots);
        self.tick = frame.tick;
        self.seq = frame.seq;
        self.event_cursor = frame.event_cursor;
        FrameExtras {
            events: std::mem::take(&mut frame.events),
            paths: std::mem::take(&mut frame.paths),
        }
    }

    /// The render state for `viewer`, its shells where their paths put them at `tick`.
    pub fn render(&self, viewer: u32) -> ReadResult<RenderState> {
        let mut state = RenderState::default();
        self.fill_render(&mut state, viewer)?;
        Ok(state)
    }

    /// Overwrites all of `state` with [`render`](Self::render)'s result, reusing its
    /// allocations.
    pub fn fill_render(&self, state: &mut RenderState, viewer: u32) -> ReadResult<()> {
        self.fill_render_state(state, viewer)?;
        self.shots.fill(&mut state.shots, self.tick as f64);
        Ok(())
    }

    /// Fills `state` for `viewer`, reusing its allocations.
    pub fn fill_render_state(&self, state: &mut RenderState, viewer: u32) -> ReadResult<()> {
        self.state
            .as_ref()
            .ok_or_else(|| "No baseline".to_string())?
            .fill_render_state(state, viewer)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sim::{Simulation, SimulationSetup};

    #[test]
    fn snapshot_marks_only_the_contact_that_matches_an_identified_bounce() {
        let sim = Simulation::new(4242.0, SimulationSetup::default());
        let mut stream = StateStream::new("room", 1);
        let mut scene = Scene::capture(&sim);
        let full = stream.full(0, 0, [], || scene.clone());
        let BinaryMessage::Full(baseline) = read_binary_message(&full).unwrap() else {
            panic!("expected a full baseline");
        };
        let mut mirror = StateMirror::default();
        mirror.apply_full(&baseline, "room", 1).unwrap();

        let mut bounce = SimEvent::at(SimEventType::Ricochet, 4.0, 8.0);
        bounce.id = Some(7);
        bounce.size = Some(0.6);
        let mut contact = SimEvent::at(SimEventType::Impact, bounce.x, bounce.z);
        contact.size = bounce.size;
        let mut elsewhere = contact.clone();
        elsewhere.x += 0.1;
        let mut other_size = contact.clone();
        other_size.size = Some(0.8);
        let mut idless = bounce.clone();
        idless.id = None;

        let pairs = [
            (bounce.clone(), contact.clone(), 1.0, true),
            (bounce.clone(), elsewhere, 1.0, false),
            (bounce.clone(), other_size, 1.0, false),
            (bounce, contact.clone(), 0.5, false),
            (idless, contact, 1.0, false),
        ];
        let mut expected = Vec::new();
        let mut events = Vec::new();
        for (bounce, contact, bounce_tick, marked) in pairs {
            for (event, tick) in [(bounce, bounce_tick), (contact, 1.0)] {
                events.push(TimedEvent {
                    event_id: events.len() as u64 + 1,
                    tick,
                    event,
                });
            }
            expected.extend([false, marked]);
        }
        let body = stream.snapshot(&mut scene, 1, &events, &[]);
        let mut bytes = Vec::new();
        write_snapshot_header(&mut bytes, 1, 1, 1, 1);
        write_snapshot_frame(&mut bytes, 1, 1, &body, true);
        let BinaryMessage::Snapshot(mut batch) = read_binary_message(&bytes).unwrap() else {
            panic!("expected a snapshot");
        };
        let decoded = mirror.apply_snapshot(&mut batch).unwrap();
        let marks: Vec<_> = decoded
            .events
            .iter()
            .map(|timed| timed.event.ricochet_contact)
            .collect();
        assert_eq!(marks, expected);
    }

    #[test]
    fn snapshot_without_baseline_encodes_match_section_as_slice() {
        let mut sim = Simulation::new(4242.0, SimulationSetup::default());
        sim.start();
        let expected = Scene::capture(&sim);

        let mut stream = StateStream::new("room", 1);
        let mut scene = expected.clone();
        let body = stream.snapshot(&mut scene, 1, &[], &[]);

        let (&flags_byte, tail) = body.split_first().unwrap();
        let sections = u64::from(flags_byte & 0x1f);
        assert_ne!(sections & MATCH_SECTION, 0);

        let mut br = BitReader::new(tail);
        if flags_byte & CUSTOM_ELAPSED_FLAG != 0 {
            let _ = br.read_rice_signed(4).unwrap();
        }
        let mut decoded = WireRecord::default();
        decoded.reset(0, MATCH_FIELDS.len());
        let mut motion = Motion::new();
        let mut changed = ChangedFields::default();
        read_slice_moving_bits(
            MATCH_FIELDS,
            0,
            &mut decoded,
            &mut motion,
            &mut br,
            &mut changed,
        )
        .unwrap();
        assert_eq!(decoded, expected.match_record);
    }
}
