//! Baselines and field deltas (`src/net/replication.ts`), in binary.
//!
//! The host sends a `full` baseline on join, resume and resync, then one snapshot frame per
//! captured tick: only changed fields of each record, removed ids, and the events and
//! projectile path entries (`shot_paths`) since the previous frame. Every frame first moves
//! each entity record's fixed-point fields on by their [`Motion`] (their change in the
//! previous frame), and a field the client already holds travels as the difference from
//! that, so a client must apply every frame in order from a baseline; the client
//! [`StateMirror`] applies frames transactionally: a malformed or skipped frame never
//! partially alters the mirror; it asks for a new baseline instead.
//!
//! Messages (all integers LEB128 varints, `signed` zigzag varints):
//!
//! - `full`: `[FULL_MESSAGE] roundId tick seq eventCursor roomEpoch(text)` then the scene
//!   ([`Scene::write`]), every shell's path ([`LivePaths::write_baseline`]) and the moving
//!   records' motion: per kind the count, then each record's id difference, a mask of its
//!   moving fields and their `signed` changes.
//! - `snapshot`: `[SNAPSHOT_MESSAGE] roundId tick firstSeq count`, then `count` frames
//!   with consecutive sequence numbers, each its `tickBack` (the header tick minus the
//!   frame's), its body's length unless it is the last, and its body. `tick` is the last
//!   frame's, so a reader that needs only the newest tick (the traffic bots) stops after
//!   `count`. Every client of the round gets the same bytes, so a server compresses each
//!   once for the whole room; a client that took its baseline after some of the frames
//!   were captured skips those by their lengths.
//! - `seat`: `[SEAT_MESSAGE] flags`, then the seat's acknowledged input and its ticks, its
//!   [`HullState`] and the bodies moving near it, each part only when its flag is set and
//!   coded against the connection's previous seat message ([`write_seat`]). One follows
//!   the snapshot messages of each host interval on every connection that gets them.
//!
//! A frame body is the `signed` elapsed difference
//! in milliseconds, a section mask ([`MATCH_SECTION`] ...) and the sections:
//! match changes; per changed kind (a kind mask first) the record count and each record
//! as an id difference (ascending) and its changes after moving on (records not listed
//! only move on); per kind with removals the count and
//! ascending id differences; events as id differences, `signed` tick offsets back from
//! the frame in thousandths and whole event records; projectile path entries
//! ([`PathEntry::write_binary`]).

use super::json::POSITION_SCALE;
use super::player_controls::Ack;
use super::prediction::{HullState, MAX_MOVING_BODIES, MovingBody};
use super::protocol::{FULL_MESSAGE, SEAT_MESSAGE, SNAPSHOT_MESSAGE};
use super::scene_codec::{
    COVERS, ENTITY_FIELDS, ENTITY_LIMITS, ENTITY_TYPES, EVENT_FIELDS, EntityStore, FRAGMENTS, IdIndex,
    MATCH_FIELDS, MINES, MirrorScene, Scene, Stored, TANKS, read_cover, read_event, read_fragment,
    read_match, read_mine, read_pickup, read_tank_reusing, write_event, write_record,
};
use super::schema::{NUMBER_BOUND, ReadResult};
use super::shot_paths::{LivePaths, PathEntry, ShotPath};
use super::wire::{
    ChangedFields, FieldKind, Motion, Slot, WireReader, WireRecord, is_still, move_on, put_signed,
    put_text, put_varint, read_changes, read_moving_changes, thousandths, write_changes,
    write_moving_changes,
};
use crate::sim::render_state::{RenderCover, RenderFragment, RenderState, RenderTank};
use crate::sim::types::{Match, Mine, Pickup, SimEvent};

/// Most field changes (updated records plus removals) one frame may carry.
const MAX_CHANGES: usize = 4096;
/// Most events or projectile path entries one frame may carry.
const MAX_FRAME_ITEMS: usize = 2048;
pub const MATCH_SECTION: u64 = 1;
pub const UPDATES_SECTION: u64 = 2;
pub const REMOVED_SECTION: u64 = 4;
pub const EVENTS_SECTION: u64 = 8;
pub const PATHS_SECTION: u64 = 16;
/// Room epochs are UUIDs; anything longer is not a baseline this protocol sent.
const MAX_EPOCH_BYTES: usize = 128;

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
    scratch: SnapshotScratch,
}

#[derive(Default)]
struct SnapshotScratch {
    updates: Vec<u8>,
    removed: Vec<u8>,
    /// One kind's updated records, written before their count.
    changes: Vec<u8>,
    entries: Vec<u32>,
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

    /// [`snapshot`](Self::snapshot), appending the body to `out`.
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
        // A kind whose records keep the previous scene's ids in the same places (most
        // ticks, for all but debris) keeps its index and its motion where they were, and
        // removes nothing.
        let same_ids: [bool; 5] = std::array::from_fn(|kind| {
            previous.is_some_and(|previous| {
                let (before, records) = (&previous.entities[kind], &scene.entities[kind]);
                before.len() == records.len()
                    && before.iter().zip(records).all(|(old, new)| old.id == new.id)
            })
        });
        for (kind, ids) in self.current.iter_mut().enumerate() {
            if !same_ids[kind] {
                index_records(ids, &scene.entities[kind]);
            }
        }
        let SnapshotScratch {
            updates,
            removed,
            changes,
            entries,
            record,
        } = &mut self.scratch;
        let (held_motion, next_motion) = (&mut self.motion, &mut self.next_motion);
        let mut sections = 0;
        let elapsed = thousandths(scene.elapsed);
        put_signed(
            out,
            elapsed - previous.map_or(0, |scene| thousandths(scene.elapsed)),
        );
        // The section mask goes before the sections; with five sections it is always one
        // varint byte, its own value, so the sections are written after a placeholder.
        let mask_at = out.len();
        out.push(0);
        let body = out;
        if write_changes(
            MATCH_FIELDS,
            previous.map(|scene| &scene.match_record),
            &scene.match_record,
            body,
        ) {
            sections |= MATCH_SECTION;
        }
        updates.clear();
        removed.clear();
        let (mut updated_kinds, mut removed_kinds) = (0u64, 0u64);
        for (kind, records) in scene.entities.iter().enumerate() {
            let fields = ENTITY_FIELDS[kind];
            let same = same_ids[kind];
            let before = previous.map(|scene| &scene.entities[kind]);
            // Each id's place in the previous scene, and in this one.
            let held_index = &self.index[kind];
            let index = if same { held_index } else { &self.current[kind] };
            // Ascending ids: clients append new records in id order, as JavaScript visited
            // integer object keys. Scenes mostly list them so already.
            entries.clear();
            entries.extend(records.iter().map(|record| record.id));
            let listed_in_order = entries.is_sorted();
            if !listed_in_order {
                entries.sort_unstable();
            }
            let mut count = 0u64;
            let mut last = 0u32;
            changes.clear();
            let next_motion = &mut next_motion[kind];
            next_motion.clear();
            next_motion.resize_with(records.len(), Motion::new);
            for (position, &id) in entries.iter().enumerate() {
                let at = if listed_in_order { position } else { index[&id] };
                let next = &records[at];
                let held = if same { Some(at) } else { held_index.get(&id).copied() };
                // The record's motion moves to its place in this scene, reusing its buffer.
                let mut motion = held
                    .and_then(|held| held_motion[kind].get_mut(held))
                    .map(std::mem::take)
                    .unwrap_or_default();
                // Cover or a fragment written from the same inputs as the client's copy,
                // and standing still, sends nothing and stays still.
                let unchanged = match (kind, previous, held) {
                    (COVERS, Some(previous), _) => same && scene.same_cover(previous, at),
                    (FRAGMENTS, Some(previous), Some(held)) => {
                        scene.same_fragment(previous, at, held)
                    }
                    _ => false,
                };
                if unchanged && is_still(&motion) {
                    debug_assert_eq!(
                        before.zip(held).map(|(before, held)| &before[held]),
                        Some(next),
                        "a skipped record is the client's copy"
                    );
                    motion.clear();
                    next_motion[at] = motion;
                    continue;
                }
                let old = before.zip(held).map(|(before, held)| &before[held]);
                let start = changes.len();
                put_varint(changes, u64::from(id - last));
                if write_moving_changes(fields, old, next, Some(&mut motion), changes) {
                    last = id;
                    count += 1;
                } else {
                    changes.truncate(start);
                }
                next_motion[at] = motion;
            }
            if count > 0 {
                updated_kinds |= 1 << kind;
                put_varint(updates, count);
                updates.extend_from_slice(changes);
            }
            if let Some(before) = before.filter(|_| !same) {
                entries.clear();
                entries.extend(
                    before
                        .iter()
                        .map(|record| record.id)
                        .filter(|id| !index.contains_key(id)),
                );
                if !entries.is_empty() {
                    removed_kinds |= 1 << kind;
                    if !entries.is_sorted() {
                        entries.sort_unstable();
                    }
                    put_varint(removed, entries.len() as u64);
                    let mut last = 0;
                    for &id in entries.iter() {
                        put_varint(removed, u64::from(id - last));
                        last = id;
                    }
                }
            }
        }
        if updated_kinds != 0 {
            sections |= UPDATES_SECTION;
            put_varint(body, updated_kinds);
            body.extend_from_slice(updates);
        }
        if removed_kinds != 0 {
            sections |= REMOVED_SECTION;
            put_varint(body, removed_kinds);
            body.extend_from_slice(removed);
        }
        let frame_tick = thousandths(tick as f64);
        if !events.is_empty() {
            sections |= EVENTS_SECTION;
            put_varint(body, events.len() as u64);
            let mut last = 0;
            for event in events {
                put_varint(body, event.event_id - last);
                last = event.event_id;
                put_signed(body, frame_tick - thousandths(event.tick));
                write_event(record, &event.event);
                write_record(EVENT_FIELDS, record, body);
            }
        }
        if !paths.is_empty() {
            sections |= PATHS_SECTION;
            put_varint(body, paths.len() as u64);
            for entry in paths {
                entry.write_binary(body, tick);
            }
        }
        debug_assert!(sections < 0x80, "the section mask fits its byte");
        body[mask_at] = sections as u8;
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
    }
}

/// Reads a baseline's motion section onto the records `state` holds. Only fixed-point
/// fields with a value move.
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
            let mask = reader.varint()?;
            if mask == 0 || mask >> fields.len() != 0 {
                return Err("Invalid motion".into());
            }
            let mut motion = vec![0; fields.len()];
            for (index, change) in motion.iter_mut().enumerate() {
                if mask & (1 << index) != 0 {
                    *change = reader.signed()?;
                }
            }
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
            let movable = |index: usize| {
                matches!(fields[index].kind, FieldKind::Fixed(_))
                    && matches!(wire.slots.get(index), Some(Slot::Number(_)))
            };
            if !held.is_empty()
                || (0..fields.len()).any(|index| motion[index] != 0 && !movable(index))
            {
                return Err("Invalid motion".into());
            }
            *held = motion;
        }
    }
    Ok(())
}

/// Writes a snapshot message's header: its frames' round, the last frame's tick, the first
/// frame's sequence number and the frame count. [`write_snapshot_frame`] writes each
/// frame after it. The message is the room's: every client of the round gets the same
/// bytes, so a server compresses it once (see [`SEAT_MESSAGE`] for each seat's own part).
pub fn write_snapshot_header(
    out: &mut Vec<u8>,
    round_id: u64,
    tick: u64,
    first_seq: u64,
    count: usize,
) {
    out.push(SNAPSHOT_MESSAGE);
    put_varint(out, round_id);
    put_varint(out, tick);
    put_varint(out, first_seq);
    put_varint(out, count as u64);
}

/// Writes one frame of a snapshot message whose last frame is at `tick`: its tick back
/// from it, its body's length unless it is the message's last frame, and the body
/// ([`StateStream::snapshot`]). The lengths let a client that took a baseline after some
/// of the message's frames were captured skip those.
pub fn write_snapshot_frame(out: &mut Vec<u8>, tick: u64, frame_tick: u64, body: &[u8], last: bool) {
    put_varint(out, tick - frame_tick);
    if !last {
        put_varint(out, body.len() as u64);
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
}

/// Writes a seat message after the snapshot message(s) of one host interval: the latest
/// input the host applied for this seat and its ticks, the seat's tank after the last
/// frame and the bodies moving near it ([`MovingBody::capture_near`]). It is the seat's
/// own, so it is never compressed (that would break the room's shared compression); it is
/// small instead: a flags byte, the acknowledgement only when it changed (as differences),
/// and the hull as a change from the previous one ([`HullState::write`]) while the same
/// tank life goes on.
pub fn write_seat(
    out: &mut Vec<u8>,
    ack: &Ack,
    hull: Option<(&HullState, &[MovingBody])>,
    reference: &mut SeatReference,
) {
    out.push(SEAT_MESSAGE);
    let flags_at = out.len();
    out.push(0);
    let mut flags = 0;
    let acknowledged = [
        ack.input_seq.max(0) as u64,
        ack.applied_tick,
        ack.arrival_tick,
    ];
    if acknowledged != reference.ack {
        flags |= SEAT_ACK;
        for (value, previous) in acknowledged.iter().zip(reference.ack) {
            put_signed(out, (*value as i64).wrapping_sub(previous as i64));
        }
        reference.ack = acknowledged;
    }
    let previous = reference.hull.take();
    if let Some((hull, bodies)) = hull {
        flags |= SEAT_HULL;
        let previous = previous.filter(|previous| hull.continues(previous));
        if previous.is_some() {
            flags |= SEAT_HULL_CHANGE;
        }
        hull.write(previous.as_ref(), out);
        if !bodies.is_empty() {
            flags |= SEAT_BODIES;
            put_varint(out, bodies.len() as u64);
            for body in bodies {
                body.write(out);
            }
        }
        reference.hull = Some(hull.as_sent());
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
    /// Reads the message against `reference`, which moves on only if it reads whole. The
    /// hull is the tank after `tick`, the last frame the message follows.
    pub fn read(&self, reference: &mut SeatReference, tick: u64) -> ReadResult<SeatState> {
        let mut reader = self.reader.clone();
        let flags = reader.byte()?;
        let hull_part = flags & (SEAT_HULL_CHANGE | SEAT_BODIES);
        if flags >> 4 != 0 || (hull_part != 0 && flags & SEAT_HULL == 0) {
            return Err("Invalid seat flags".into());
        }
        let mut ack = reference.ack;
        if flags & SEAT_ACK != 0 {
            for value in &mut ack {
                *value = value
                    .checked_add_signed(reader.signed()?)
                    .ok_or("Invalid ack")?;
            }
        }
        let (hull, bodies) = if flags & SEAT_HULL != 0 {
            let previous = if flags & SEAT_HULL_CHANGE != 0 {
                Some(reference.hull.as_ref().ok_or("No previous hull")?)
            } else {
                None
            };
            let hull = HullState::read(&mut reader, previous, tick)?;
            let mut bodies = Vec::new();
            if flags & SEAT_BODIES != 0 {
                let count = reader.varint()?;
                if count == 0 || count > MAX_MOVING_BODIES as u64 {
                    return Err("Invalid moving bodies".into());
                }
                bodies = (0..count)
                    .map(|_| MovingBody::read(&mut reader))
                    .collect::<ReadResult<Vec<_>>>()?;
            }
            (Some(hull), bodies)
        } else {
            (None, Vec::new())
        };
        if !reader.is_empty() {
            return Err("Trailing data".into());
        }
        reference.ack = ack;
        reference.hull = hull;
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

    /// Skips the frames up to sequence number `seq`, which a client already holds (it took
    /// a baseline after they were captured).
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
        SNAPSHOT_MESSAGE => Ok(BinaryMessage::Snapshot(SnapshotBatch {
            round_id: reader.varint()?,
            tick: reader.varint()?,
            first_seq: reader.varint()?,
            count: reader.varint()?,
            read: 0,
            frames: reader,
        })),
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
    removals: Vec<u32>,
    /// Entries the store gave back, refilled by later updates instead of allocating.
    spare: Vec<Stored<T>>,
}

impl<T> Default for KindChanges<T> {
    fn default() -> Self {
        Self {
            updates: Vec::new(),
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
    /// Starts a frame, keeping what a failed one left as spares.
    fn clear(&mut self) {
        let Self {
            updates,
            removals,
            spare,
        } = self;
        for stored in updates.drain(..) {
            keep_spare(spare, stored);
        }
        removals.clear();
    }

    /// The buffers for one more update: a spare entry's (its contents stale) and its
    /// value, or new ones.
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
            removals,
            spare,
        } = self;
        for stored in updates.drain(..) {
            if let Some(old) = store.upsert(stored) {
                keep_spare(spare, old);
            }
        }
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

/// Projects a record's value, given a value of its kind the mirror no longer needs.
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

/// Reads record `id`'s changes into `changes`, returning the fields it changed, whether
/// it is new to the mirror, and its resulting wire record.
fn update<'a, T>(
    store: &EntityStore<T>,
    changes: &'a mut KindChanges<T>,
    kind: usize,
    id: u32,
    reader: &mut WireReader<'_>,
    read: ReadValue<T>,
) -> ReadResult<(ChangedFields, bool, &'a WireRecord)> {
    let held = store.get(id);
    let (mut wire, mut motion, spare) = changes.entry();
    match held {
        Some(stored) => {
            wire.clone_from(&stored.wire);
            motion.clone_from(&stored.motion);
        }
        None => {
            wire.id = id;
            wire.slots.clear();
            motion.clear();
        }
    }
    let changed = read_moving_changes(ENTITY_FIELDS[kind], &mut wire, Some(&mut motion), reader)?;
    let value = read(&wire, spare)?;
    changes.updates.push(Stored {
        wire,
        value,
        motion,
    });
    let pushed = &changes.updates.last().expect("just pushed").wire;
    Ok((changed, held.is_none(), pushed))
}

/// Moves on every moving record of `store` the frame neither changed (the updates so far,
/// in ascending id order) nor removed, listing each in `view` when given.
fn move_held<T>(
    store: &EntityStore<T>,
    changes: &mut KindChanges<T>,
    removed: &[u32],
    kind: usize,
    read: ReadValue<T>,
    mut view: Option<&mut Vec<ChangedRecord>>,
) -> ReadResult<()> {
    let sent = changes.updates.len();
    for stored in store
        .records
        .iter()
        .filter(|stored| !stored.motion.is_empty())
    {
        let id = stored.wire.id;
        if changes.updates[..sent]
            .binary_search_by_key(&id, |update| update.wire.id)
            .is_ok()
            || removed.contains(&id)
        {
            continue;
        }
        let (mut wire, mut motion, spare) = changes.entry();
        wire.clone_from(&stored.wire);
        motion.clone_from(&stored.motion);
        let changed = move_on(ENTITY_FIELDS[kind], &mut wire, &motion);
        if let Some(view) = view.as_deref_mut() {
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

/// A decoded, validated frame, applied by [`StateMirror::commit`]. The mirror keeps one to
/// decode every frame into, so its buffers (and the records' it copies) are reused.
#[derive(Clone, Debug, Default)]
pub struct DecodedFrame {
    pub seq: u64,
    pub tick: u64,
    pub elapsed: f64,
    changes: FrameChanges,
    /// The match record after this frame, meaningful with `match_change`.
    match_wire: WireRecord,
    match_change: Option<(Match, ChangedFields)>,
    pub removed: [Vec<u32>; 5],
    pub events: Vec<TimedEvent>,
    pub paths: Vec<PathEntry>,
    /// The shells in flight after this frame.
    shots: LivePaths,
    event_cursor: u64,
    /// Filled only when decoding for the JSON view.
    pub changed: Vec<ChangedRecord>,
    /// Storage for reading each event's record.
    event_record: WireRecord,
}

impl DecodedFrame {
    /// The match record after this frame and the fields it changed, if any.
    pub fn match_change(&self) -> Option<(&WireRecord, ChangedFields)> {
        self.match_change
            .as_ref()
            .map(|(_, changed)| (&self.match_wire, *changed))
    }

    /// Empties the frame for the next decode, keeping its buffers.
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
    /// are read, so later frames decode their events and path entries into the same
    /// buffers.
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

    /// Reads and validates the batch's next frame without changing the mirror. With
    /// `view`, the frame also lists every record it changed.
    pub fn decode(&self, batch: &mut SnapshotBatch<'_>, view: bool) -> ReadResult<DecodedFrame> {
        let mut frame = DecodedFrame::default();
        self.decode_into(batch, view, &mut frame)?;
        Ok(frame)
    }

    /// [`decode`](Self::decode) into `frame`, overwriting what it held and reusing its
    /// buffers.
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
        let tick = batch
            .tick
            .checked_sub(batch.frames.varint()?)
            .ok_or_else(|| "Invalid tick".to_string())?;
        // Every frame but the message's last gives its length.
        let mut body;
        let reader = if batch.read == batch.count {
            &mut batch.frames
        } else {
            let length = usize::try_from(batch.frames.varint()?)
                .map_err(|_| "Invalid frame length".to_string())?;
            body = WireReader::new(batch.frames.bytes(length)?);
            &mut body
        };
        if tick < self.tick {
            return Err("Tick went backwards".into());
        }
        let elapsed_units = thousandths(state.elapsed)
            .checked_add(reader.signed()?)
            .ok_or_else(|| "Invalid number".to_string())?;
        let elapsed = elapsed_units as f64 / POSITION_SCALE;
        if elapsed.abs() > NUMBER_BOUND {
            return Err("elapsed: Invalid number".into());
        }
        let sections = reader.varint()?;
        if sections >> 5 != 0 {
            return Err("Invalid sections".into());
        }
        frame.clear();
        frame.seq = seq;
        frame.tick = tick;
        frame.elapsed = elapsed;
        frame.event_cursor = self.event_cursor;
        if sections & MATCH_SECTION != 0 {
            let wire = &mut frame.match_wire;
            wire.clone_from(&state.match_wire);
            let changed = read_changes(MATCH_FIELDS, wire, reader)
                .map_err(|error| format!("match: {error}"))?;
            let value = read_match(wire).map_err(|error| format!("match: {error}"))?;
            frame.match_change = Some((value, changed));
        }
        // Summed in u64 and checked: a count near 2^64, or past 2^32 on wasm32, must not
        // wrap back under the limit.
        let mut count = 0u64;
        let mut claim = |items: u64| -> ReadResult<()> {
            count = count
                .checked_add(items)
                .filter(|count| *count <= MAX_CHANGES as u64)
                .ok_or_else(|| "Invalid changes".to_string())?;
            Ok(())
        };
        let kinds = |reader: &mut WireReader<'_>, present: bool| -> ReadResult<u64> {
            if !present {
                return Ok(0);
            }
            match reader.varint()? {
                0 => Err("Invalid sections".into()),
                kinds if kinds >> ENTITY_TYPES.len() == 0 => Ok(kinds),
                _ => Err("Invalid entity type".into()),
            }
        };
        let updated = kinds(reader, sections & UPDATES_SECTION != 0)?;
        for kind in (0..ENTITY_TYPES.len()).filter(|kind| updated & (1 << kind) != 0) {
            let records = reader.varint()?;
            claim(records)?;
            let mut id = 0u32;
            for index in 0..records {
                let step = reader.varint32()?;
                if index > 0 && step == 0 {
                    return Err("Duplicate change".into());
                }
                id = id
                    .checked_add(step)
                    .ok_or_else(|| "Invalid entity id".to_string())?;
                let changes = &mut frame.changes;
                let label = |error: String| format!("{}: {error}", ENTITY_TYPES[kind]);
                let (changed, added, record) = match kind {
                    TANKS => update(
                        &state.tanks,
                        &mut changes.tanks,
                        kind,
                        id,
                        reader,
                        read_tank_value,
                    ),
                    COVERS => update(
                        &state.covers,
                        &mut changes.covers,
                        kind,
                        id,
                        reader,
                        read_cover_value,
                    ),
                    FRAGMENTS => update(
                        &state.fragments,
                        &mut changes.fragments,
                        kind,
                        id,
                        reader,
                        read_fragment_value,
                    ),
                    MINES => update(
                        &state.mines,
                        &mut changes.mines,
                        kind,
                        id,
                        reader,
                        read_mine_value,
                    ),
                    _ => update(
                        &state.pickups,
                        &mut changes.pickups,
                        kind,
                        id,
                        reader,
                        read_pickup_value,
                    ),
                }
                .map_err(label)?;
                // A record sent only to stop its motion keeps its values.
                if view && (added || changed != ChangedFields::default()) {
                    frame.changed.push(ChangedRecord {
                        kind,
                        id,
                        changed,
                        added,
                        record: record.clone(),
                    });
                }
            }
        }
        let removed = kinds(reader, sections & REMOVED_SECTION != 0)?;
        for kind in (0..ENTITY_TYPES.len()).filter(|kind| removed & (1 << kind) != 0) {
            let records = reader.varint()?;
            claim(records)?;
            let mut id = 0u32;
            for index in 0..records {
                let step = reader.varint32()?;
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
        for (kind, name) in ENTITY_TYPES.iter().enumerate() {
            let removed = &frame.removed[kind];
            let changes = &mut frame.changes;
            let view = view.then_some(&mut frame.changed);
            match kind {
                TANKS => move_held(
                    &state.tanks,
                    &mut changes.tanks,
                    removed,
                    kind,
                    read_tank_value,
                    view,
                ),
                COVERS => move_held(
                    &state.covers,
                    &mut changes.covers,
                    removed,
                    kind,
                    read_cover_value,
                    view,
                ),
                FRAGMENTS => move_held(
                    &state.fragments,
                    &mut changes.fragments,
                    removed,
                    kind,
                    read_fragment_value,
                    view,
                ),
                MINES => move_held(
                    &state.mines,
                    &mut changes.mines,
                    removed,
                    kind,
                    read_mine_value,
                    view,
                ),
                _ => move_held(
                    &state.pickups,
                    &mut changes.pickups,
                    removed,
                    kind,
                    read_pickup_value,
                    view,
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
        let items = |reader: &mut WireReader<'_>, present: bool| -> ReadResult<u64> {
            if !present {
                return Ok(0);
            }
            match reader.varint()? {
                count if count <= MAX_FRAME_ITEMS as u64 => Ok(count),
                _ => Err("Invalid list".into()),
            }
        };
        let record = &mut frame.event_record;
        let mut event_id = 0u64;
        for _ in 0..items(reader, sections & EVENTS_SECTION != 0)? {
            event_id = event_id
                .checked_add(reader.varint()?)
                .ok_or_else(|| "Invalid number".to_string())?;
            let back = reader.signed()?;
            record.slots.clear();
            read_changes(EVENT_FIELDS, record, reader)
                .map_err(|error| format!("event: {error}"))?;
            let event = read_event(record).map_err(|error| format!("event: {error}"))?;
            let event_tick = frame_tick
                .checked_sub(back)
                .ok_or_else(|| "Invalid number".to_string())?;
            if event_id <= frame.event_cursor {
                // Already reflected by the baseline this mirror started from.
                continue;
            }
            if event_id != frame.event_cursor + 1 || back < 0 || event_tick < 0 {
                return Err("Event gap".into());
            }
            frame.event_cursor = event_id;
            frame.events.push(TimedEvent {
                event_id,
                tick: event_tick as f64 / POSITION_SCALE,
                event,
            });
        }
        // Path entries apply to a copy of the shells, kept only if the whole frame reads.
        frame.shots.paths.clone_from(&self.shots.paths);
        let paths = items(reader, sections & PATHS_SECTION != 0)?;
        frame
            .shots
            .apply_binary_into(reader, paths, tick, &mut frame.paths)
            .map_err(|error| format!("paths: {error}"))?;
        if !reader.is_empty() {
            return Err("Trailing data".into());
        }
        Ok(())
    }

    /// Applies a frame [`decode`](Self::decode) validated against this mirror.
    pub fn commit(&mut self, mut frame: DecodedFrame) -> FrameExtras {
        self.commit_frame(&mut frame)
    }

    /// [`commit`](Self::commit), leaving `frame` the mirror's replaced buffers to decode
    /// the next frame into.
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
