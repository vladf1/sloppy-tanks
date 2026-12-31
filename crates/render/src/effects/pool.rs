//! Instance pools: the CPU side of one bounded instanced draw (the former
//! `InstancedMesh` + `storageInstances` + `updateInstances`). An effect writes
//! instance records here; the renderer uploads only the dirty ranges into the
//! pool's own GPU buffer, which never moves, and draws `len()` instances (none
//! while empty).

use std::ops::Range;
use std::sync::Arc;

use glam::{Mat4, Vec3};
use sloppy_core::geometry::Mesh;
use sloppy_core::scene::Material;

use crate::draw_list::InstanceRecord;
use crate::presentation::posing::euler_xyz;
use crate::relief::Lay;

/// What a pool draws and how. Pools cast no shadows and also draw in the planar
/// water reflection (Three's default layer).
#[derive(Clone, Debug)]
pub struct PoolDesc {
    pub label: &'static str,
    pub mesh: Arc<Mesh>,
    pub material: Arc<Material>,
    /// Maximum instances; the GPU buffer is allocated at this size once.
    pub capacity: u32,
    pub render_order: i32,
    pub receive_shadow: bool,
    /// How its records take the ground's relief.
    pub lay: Lay,
}

impl PoolDesc {
    /// A [`pool`] with a mesh and material of its own.
    pub fn new(label: &'static str, mesh: Mesh, material: Material, capacity: usize) -> Self {
        pool(label, &Arc::new(mesh), &Arc::new(material), capacity)
    }
}

/// An unshadowed, reflected pool, like the game's effect InstancedMeshes. Pools
/// given the same `mesh` or `material` share it.
pub fn pool(
    label: &'static str,
    mesh: &Arc<Mesh>,
    material: &Arc<Material>,
    capacity: usize,
) -> PoolDesc {
    PoolDesc {
        label,
        mesh: mesh.clone(),
        material: material.clone(),
        capacity: capacity as u32,
        render_order: 0,
        receive_shadow: false,
        lay: Lay::default(),
    }
}

/// Instance records plus the slots changed since the last upload.
#[derive(Clone, Debug)]
pub struct PoolBuffer {
    records: Vec<InstanceRecord>,
    capacity: usize,
    /// The slots written since the last upload, one bit each: slot `s` is bit
    /// `s % 64` of word `s / 64`. Effects rewrite scattered slots (pieces still
    /// falling or fading among resting ones), and a bit costs the same wherever it is.
    dirty: Vec<u64>,
    /// The words of `dirty` that may hold set bits.
    dirty_words: Range<usize>,
    /// Scratch for [`Self::sort_back_to_front`], reserved on its first use.
    sort_keys: Vec<u64>,
    sorted: Vec<InstanceRecord>,
    /// Records handed to uploads since the pool was made, for measurements.
    uploaded: u64,
    /// Records whose items went, to drop at the next [`Self::compact`]. Reserved on
    /// its first use.
    gone: Vec<u32>,
}

impl PoolBuffer {
    /// The record storage is reserved once, so writing never reallocates.
    pub fn new(capacity: usize) -> Self {
        Self {
            records: Vec::with_capacity(capacity),
            capacity,
            dirty: vec![0; capacity.div_ceil(64)],
            dirty_words: 0..0,
            sort_keys: Vec::new(),
            sorted: Vec::new(),
            uploaded: 0,
            gone: Vec::new(),
        }
    }

    pub fn len(&self) -> usize {
        self.records.len()
    }

    pub fn is_empty(&self) -> bool {
        self.records.is_empty()
    }

    pub fn is_full(&self) -> bool {
        self.records.len() >= self.capacity
    }

    pub fn capacity(&self) -> usize {
        self.capacity
    }

    pub fn records(&self) -> &[InstanceRecord] {
        &self.records
    }

    /// Drop every instance. Nothing needs uploading until records are written.
    pub fn clear(&mut self) {
        self.records.clear();
        self.dirty[self.dirty_words.clone()].fill(0);
        self.dirty_words = 0..0;
        self.gone.clear();
    }

    /// Append a record; `false` (and nothing written) when the pool is full.
    pub fn push(&mut self, record: InstanceRecord) -> bool {
        if self.is_full() {
            return false;
        }
        let slot = self.records.len() as u32;
        self.records.push(record);
        self.mark(slot..slot + 1);
        true
    }

    /// Rewrite the live record at `slot`; only that slot will upload.
    pub fn set(&mut self, slot: usize, record: InstanceRecord) {
        self.records[slot] = record;
        self.mark(slot as u32..slot as u32 + 1);
    }

    /// Every record for rewriting in place; all of them will upload.
    pub fn records_mut(&mut self) -> &mut [InstanceRecord] {
        self.mark(0..self.records.len() as u32);
        &mut self.records
    }

    /// Order the records farthest from `eye` first, so a blended pool drawn in
    /// record order composites back to front. Each record's distance is taken once
    /// and sorted as a key with its slot, then the records are gathered in that
    /// order: comparing whole 80-byte records, two distances per comparison, cost
    /// the busy puff pool tens of microseconds a frame. Equally distant records keep
    /// their slot order. Allocation free after the first sort.
    pub fn sort_back_to_front(&mut self, eye: Vec3) {
        let count = self.records.len();
        if count < 2 {
            return;
        }
        if self.sorted.capacity() < self.capacity {
            self.sort_keys.reserve_exact(self.capacity);
            self.sorted.reserve_exact(self.capacity);
        }
        self.sort_keys.clear();
        self.sort_keys
            .extend(self.records.iter().enumerate().map(|(slot, record)| {
                // A squared distance is never negative, and non-negative floats order
                // like their bits: inverted, the farthest sorts first.
                let distance = record.translation().distance_squared(eye);
                (u64::from(!distance.to_bits()) << 32) | slot as u64
            }));
        self.sort_keys.sort_unstable();
        self.sorted.clear();
        let records = &self.records;
        self.sorted.extend(
            self.sort_keys
                .iter()
                .map(|key| records[(key & u64::from(u32::MAX)) as usize]),
        );
        std::mem::swap(&mut self.records, &mut self.sorted);
        self.mark(0..count as u32);
    }

    /// Remove `slot` by moving the last record into it, keeping one dense draw.
    pub fn swap_remove(&mut self, slot: usize) {
        self.records.swap_remove(slot);
        if slot < self.records.len() {
            self.mark(slot as u32..slot as u32 + 1);
        }
    }

    /// Write item `index`'s record, where the records follow an effect's items in
    /// their order: over its own, or appended after the last for a new item.
    pub fn write(&mut self, index: usize, record: InstanceRecord) {
        if index < self.records.len() {
            self.set(index, record);
        } else {
            debug_assert_eq!(index, self.records.len(), "new items follow the last");
            self.push(record);
        }
    }

    /// Drop record `index` at the next [`Self::compact`]: its item went. Indices count
    /// the records as they were before, in rising order; an item without a record yet
    /// (past the last) has nothing to drop.
    pub fn forget(&mut self, index: usize) {
        if index >= self.records.len() {
            return;
        }
        if self.gone.capacity() == 0 {
            self.gone.reserve_exact(self.capacity);
        }
        debug_assert!(self.gone.last().is_none_or(|&last| (last as usize) < index));
        self.gone.push(index as u32);
    }

    /// Drop the forgotten records, the rest closing up in their order, so each item's
    /// record still follows the items and draws where it did: these pools are opaque,
    /// and pieces lying flat on one ground tie in depth, which the drawing order
    /// decides. The records after the first gap moved and upload again; none is posed
    /// and written again.
    pub fn compact(&mut self) {
        let Some(&first) = self.gone.first() else {
            return;
        };
        let count = self.records.len();
        let mut to = first as usize;
        for (index, &gone) in self.gone.iter().enumerate() {
            let next = self
                .gone
                .get(index + 1)
                .map_or(count, |&next| next as usize);
            let kept = gone as usize + 1..next;
            let length = kept.len();
            self.records.copy_within(kept, to);
            to += length;
        }
        self.records.truncate(to);
        self.gone.clear();
        self.mark(first..to as u32);
    }

    /// Drop the first record, its item evicted for a new one, the rest moving up.
    pub fn remove_first(&mut self) {
        debug_assert!(self.gone.is_empty(), "compact before evicting");
        if !self.records.is_empty() {
            self.records.remove(0);
            self.mark(0..self.records.len() as u32);
        }
    }

    /// The slot ranges written since `take_dirty`, each as long as it runs.
    #[cfg(test)]
    pub(crate) fn dirty(&self) -> Vec<Range<u32>> {
        let mut ranges = Vec::new();
        written_runs(&self.dirty, self.dirty_words.clone(), 0, |range| {
            ranges.push(range)
        });
        ranges
    }

    /// Hand each pending upload range (its first slot and records) to `upload`
    /// and forget them. Ranges past the live count are clipped: those slots are
    /// not drawn.
    pub fn take_dirty(&mut self, upload: impl FnMut(u32, &[InstanceRecord])) {
        self.take_dirty_joining(0, upload);
    }

    /// [`Self::take_dirty`], uploading ranges at most `gap` records apart as one,
    /// unchanged records between them included, to save upload calls.
    pub fn take_dirty_joining(&mut self, gap: u32, mut upload: impl FnMut(u32, &[InstanceRecord])) {
        let Self {
            records,
            dirty,
            dirty_words,
            uploaded,
            ..
        } = self;
        let live = records.len() as u32;
        written_runs(dirty, dirty_words.clone(), gap, |range| {
            let end = range.end.min(live);
            if range.start < end {
                upload(range.start, &records[range.start as usize..end as usize]);
                *uploaded += u64::from(end - range.start);
            }
        });
        dirty[dirty_words.clone()].fill(0);
        *dirty_words = 0..0;
    }

    /// Records handed to `take_dirty`'s uploads since the pool was made (each upload
    /// writes them whole: 80 bytes a record), for measurements.
    pub fn uploaded(&self) -> u64 {
        self.uploaded
    }

    fn mark(&mut self, range: Range<u32>) {
        if range.is_empty() {
            return;
        }
        let (start, end) = (range.start as usize, range.end as usize);
        let (first, last) = (start / 64, (end - 1) / 64);
        for (word, bits) in (first..=last).zip(&mut self.dirty[first..=last]) {
            let low = if word == first { start % 64 } else { 0 };
            let high = if word == last { (end - 1) % 64 + 1 } else { 64 };
            *bits |= (u64::MAX >> (64 - (high - low))) << low;
        }
        self.dirty_words = if self.dirty_words.is_empty() {
            first..last + 1
        } else {
            self.dirty_words.start.min(first)..self.dirty_words.end.max(last + 1)
        };
    }
}

/// Each run of set bits in `words` (those in `span`) as a slot range, in order, runs
/// at most `gap` slots apart joined into one.
fn written_runs(words: &[u64], span: Range<usize>, gap: u32, mut run: impl FnMut(Range<u32>)) {
    let mut pending: Option<Range<u32>> = None;
    for index in span {
        let mut bits = words[index];
        while bits != 0 {
            let low = bits.trailing_zeros();
            let length = (!(bits >> low)).trailing_zeros();
            let start = index as u32 * 64 + low;
            let range = start..start + length;
            let done = low + length;
            bits = if done >= 64 {
                0
            } else {
                bits & (u64::MAX << done)
            };
            pending = match pending {
                Some(joined) if range.start - joined.end <= gap => Some(joined.start..range.end),
                Some(joined) => {
                    run(joined);
                    Some(range)
                }
                None => Some(range),
            };
        }
    }
    if let Some(joined) = pending {
        run(joined);
    }
}

/// Three's `Object3D` pose with an XYZ Euler rotation, as `updateMatrix` builds it.
pub fn pose(position: Vec3, euler: Vec3, scale: Vec3) -> Mat4 {
    Mat4::from_scale_rotation_translation(scale, euler_xyz(euler.x, euler.y, euler.z), position)
}

/// A record with a linear tint (rgb multiplies the material color, a is opacity).
pub fn record(world: Mat4, tint: [f32; 4], data: [f32; 4]) -> InstanceRecord {
    InstanceRecord::new(&world, tint, data)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(x: f32) -> InstanceRecord {
        record(
            Mat4::from_translation(Vec3::new(x, 0.0, 0.0)),
            [1.0; 4],
            [0.0; 4],
        )
    }

    #[test]
    fn pools_are_bounded_and_track_merged_upload_ranges() {
        let mut pool = PoolBuffer::new(4);
        for i in 0..6 {
            pool.push(at(i as f32));
        }
        assert_eq!(pool.len(), 4, "a full pool refuses records");
        assert_eq!(pool.dirty().first(), Some(&(0..4)));
        let mut uploads = Vec::new();
        pool.take_dirty(|first, records| uploads.push((first, records.len())));
        assert_eq!(uploads, [(0, 4)]);
        assert!(pool.dirty().is_empty());
        pool.swap_remove(1);
        assert_eq!(
            pool.records()[1].translation().x,
            3.0,
            "the last record fills the hole"
        );
        pool.swap_remove(2);
        assert_eq!(pool.len(), 2);
        let mut uploads = Vec::new();
        pool.take_dirty(|first, records| uploads.push((first, records.len())));
        assert_eq!(
            uploads,
            [(1, 1)],
            "slots past the live count are not uploaded"
        );
        let capacity = pool.records.capacity();
        pool.clear();
        assert!(pool.is_empty() && pool.dirty().is_empty());
        assert_eq!(pool.records.capacity(), capacity, "clearing keeps storage");
    }

    #[test]
    fn scattered_writes_upload_their_runs_joined_across_small_gaps() {
        let mut pool = PoolBuffer::new(200);
        for i in 0..150 {
            pool.push(at(i as f32));
        }
        pool.take_dirty(|_, _| {});
        for slot in [40, 0, 4, 9, 20, 27, 33, 63, 64, 65, 140, 199] {
            pool.mark(slot..slot + 1);
        }
        pool.mark(26..28);
        pool.mark(100..130);
        // A run across a word's end is one range; slots past the live count are not
        // uploaded.
        assert_eq!(
            pool.dirty(),
            [
                0..1,
                4..5,
                9..10,
                20..21,
                26..28,
                33..34,
                40..41,
                63..66,
                100..130,
                140..141,
                199..200
            ]
        );
        let mut uploads = Vec::new();
        pool.take_dirty_joining(5, |first, records| uploads.push((first, records.len())));
        assert_eq!(
            uploads,
            [(0, 10), (20, 14), (40, 1), (63, 3), (100, 30), (140, 1)]
        );
        assert!(pool.dirty().is_empty());
        assert_eq!(pool.uploaded(), 150 + 59);
        // A whole rewrite is one range.
        pool.records_mut();
        uploads.clear();
        pool.take_dirty(|first, records| uploads.push((first, records.len())));
        assert_eq!(uploads, [(0, 150)]);
    }

    #[test]
    fn compacting_keeps_the_records_in_their_items_order() {
        let mut pool = PoolBuffer::new(8);
        for (index, x) in [0.0, 1.0, 2.0, 3.0, 4.0, 5.0].into_iter().enumerate() {
            pool.write(index, at(x));
        }
        pool.take_dirty(|_, _| {});
        let xs = |pool: &PoolBuffer| -> Vec<f32> {
            pool.records().iter().map(|r| r.translation().x).collect()
        };
        // Two go: the rest close up in order, and those after the first gap upload.
        pool.forget(1);
        pool.forget(3);
        pool.forget(9);
        pool.compact();
        assert_eq!(xs(&pool), [0.0, 2.0, 4.0, 5.0]);
        let mut uploads = Vec::new();
        pool.take_dirty(|first, records| uploads.push((first, records.len())));
        assert_eq!(uploads, [(1, 3)]);
        // The last going moves nothing; a new item's record follows the last.
        pool.forget(3);
        pool.compact();
        pool.write(3, at(6.0));
        pool.write(1, at(2.5));
        assert_eq!(xs(&pool), [0.0, 2.5, 4.0, 6.0]);
        uploads.clear();
        pool.take_dirty(|first, records| uploads.push((first, records.len())));
        assert_eq!(uploads, [(1, 1), (3, 1)]);
        // Evicting the oldest moves every record up.
        pool.remove_first();
        assert_eq!(xs(&pool), [2.5, 4.0, 6.0]);
        assert_eq!(pool.dirty().first(), Some(&(0..3)));
        assert_eq!(pool.dirty().len(), 1);
        pool.forget(0);
        pool.clear();
        assert!(pool.gone.is_empty());
    }

    #[test]
    fn back_to_front_sorting_orders_by_distance_and_keeps_storage() {
        let mut pool = PoolBuffer::new(8);
        for x in [3.0, -9.0, 0.5, 6.0, -3.0, 9.0] {
            pool.push(at(x));
        }
        pool.take_dirty(|_, _| {});
        pool.sort_back_to_front(Vec3::new(1.0, 0.0, 0.0));
        let xs: Vec<f32> = pool.records().iter().map(|r| r.translation().x).collect();
        // Distances 2, 10, 0.5, 5, 4, 8: farthest first.
        assert_eq!(xs, [-9.0, 9.0, 6.0, -3.0, 3.0, 0.5]);
        assert_eq!(
            pool.dirty().to_vec(),
            vec![0..6],
            "every record uploads again"
        );
        // Equally distant records keep their slot order.
        pool.clear();
        for x in [2.0, 0.0, -2.0] {
            pool.push(at(x));
        }
        pool.sort_back_to_front(Vec3::ZERO);
        let xs: Vec<f32> = pool.records().iter().map(|r| r.translation().x).collect();
        assert_eq!(xs, [2.0, -2.0, 0.0]);
        assert!(pool.records.capacity() >= 8, "the pool never reallocates");
        for x in 0..5 {
            pool.push(at(x as f32));
        }
        assert_eq!(pool.len(), 8);
    }

    #[test]
    fn euler_order_matches_three() {
        let posed = pose(Vec3::ZERO, Vec3::new(0.3, 0.5, 0.7), Vec3::ONE);
        let m =
            Mat4::from_rotation_x(0.3) * Mat4::from_rotation_y(0.5) * Mat4::from_rotation_z(0.7);
        assert!(posed.abs_diff_eq(m, 1e-6));
    }
}
