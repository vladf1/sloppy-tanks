//! The binary building blocks of the snapshot protocol: LEB128 varints, zigzag-signed
//! integers, field tables and records of quantized slots.
//!
//! A record is one entity (or the match, the map, an event) as a fixed list of slots, one
//! per field of its kind's table. Numbers keep the JSON protocol's quantization as whole
//! units: positions in millimetres, rotations in ten-thousandths, meters in hundredths
//! (see [`super::json`]), so a value reads back as the same double the JSON text did;
//! countdown timers travel in simulation steps. The host compares slots to find changed
//! fields; the client keeps the same records, so a fixed-point field the client already
//! holds travels as the difference from its value, which is usually one byte.
//!
//! Entity records also keep their [`Motion`]: what each fixed-point field changed by in the
//! previous frame. Every frame moves such a field on by that much before applying changes,
//! so a tank driving straight, a falling piece of debris or a timer counting down sends
//! nothing until its motion changes, and then only the difference from the continuation.
//!
//! A record's changes are a varint field mask (bit 0 flags deleted fields, bit `i + 1`
//! field `i`), a varint mask of deleted fields when flagged, then each present field's
//! value in table order.

use super::json::POSITION_SCALE;
use super::schema::ReadResult;
use crate::sim::math::{Quat4, js_round};

/// Smallest-three quaternion component range for covers (`[-255, 255]`, ~0.32°).
pub const QUAT_S3_SCALE: i64 = 255;
/// Smallest-three quaternion component range for debris fragments (`[-127, 127]`, ~0.64°).
pub const FRAG_QUAT_S3_SCALE: i64 = 127;

/// Packs a unit quaternion into smallest-three integer form with component range `[-scale, scale]`.
pub fn pack_quat_s3_scaled(q: Quat4, scale: i64) -> i64 {
    let factor = std::f64::consts::SQRT_2 * scale as f64;
    let len = (q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w).sqrt();
    let arr = if len > 0.0 {
        [q.x / len, q.y / len, q.z / len, q.w / len]
    } else {
        [0.0, 0.0, 0.0, 1.0]
    };
    let mut k = 0usize;
    for i in 1..4 {
        if arr[i].abs() > arr[k].abs() {
            k = i;
        }
    }
    let sign = if arr[k] < 0.0 { -1.0 } else { 1.0 };
    let mut c = [0i64; 3];
    let mut j = 0;
    for (i, &v) in arr.iter().enumerate() {
        if i != k {
            c[j] = (js_round(v * sign * factor) as i64).clamp(-scale, scale);
            j += 1;
        }
    }
    pack_quat_s3_parts(k as u8, c[0], c[1], c[2])
}

/// Packs a unit quaternion using [`QUAT_S3_SCALE`].
pub fn pack_quat_s3(q: Quat4) -> i64 {
    pack_quat_s3_scaled(q, QUAT_S3_SCALE)
}

/// Packs validated smallest-three parts `(k, a, b, c)` into one `i64` slot value.
pub fn pack_quat_s3_parts(k: u8, a: i64, b: i64, c: i64) -> i64 {
    debug_assert!(k < 4);
    debug_assert!(a.abs() <= QUAT_S3_SCALE && b.abs() <= QUAT_S3_SCALE && c.abs() <= QUAT_S3_SCALE);
    (i64::from(k) << 30) | ((a + 256) << 20) | ((b + 256) << 10) | (c + 256)
}

/// Unpacks smallest-three parts `(k, a, b, c)` bounded by `scale`, returning `None` if out of range.
pub fn unpack_quat_s3_parts_scaled(packed: i64, scale: i64) -> Option<(u8, i64, i64, i64)> {
    if packed < 0 || (packed >> 32) != 0 {
        return None;
    }
    let k = (packed >> 30) as u8;
    let a = ((packed >> 20) & 0x3ff) - 256;
    let b = ((packed >> 10) & 0x3ff) - 256;
    let c = (packed & 0x3ff) - 256;
    if k < 4 && a.abs() <= scale && b.abs() <= scale && c.abs() <= scale {
        Some((k, a, b, c))
    } else {
        None
    }
}

/// Unpacks smallest-three parts `(k, a, b, c)` using [`QUAT_S3_SCALE`].
pub fn unpack_quat_s3_parts(packed: i64) -> Option<(u8, i64, i64, i64)> {
    unpack_quat_s3_parts_scaled(packed, QUAT_S3_SCALE)
}

/// Reconstructs a unit quaternion from a packed smallest-three `i64` at `scale`.
pub fn unpack_quat_s3_scaled(packed: i64, scale: i64) -> ReadResult<Quat4> {
    let (k, a, b, c) =
        unpack_quat_s3_parts_scaled(packed, scale).ok_or_else(|| "Invalid rotation".to_string())?;
    let factor = std::f64::consts::SQRT_2 * scale as f64;
    let vals = [a as f64 / factor, b as f64 / factor, c as f64 / factor];
    let sum_sq = vals[0] * vals[0] + vals[1] * vals[1] + vals[2] * vals[2];
    let d = (1.0 - sum_sq).max(0.0).sqrt();
    let mut out = [0.0; 4];
    let mut j = 0;
    for (i, slot) in out.iter_mut().enumerate() {
        if i == usize::from(k) {
            *slot = d;
        } else {
            *slot = vals[j];
            j += 1;
        }
    }
    let len = (out[0] * out[0] + out[1] * out[1] + out[2] * out[2] + out[3] * out[3]).sqrt();
    if len < 0.5 {
        return Err("Invalid rotation".into());
    }
    Ok(Quat4 {
        x: out[0] / len,
        y: out[1] / len,
        z: out[2] / len,
        w: out[3] / len,
    })
}

/// Reconstructs a unit quaternion using [`QUAT_S3_SCALE`].
pub fn unpack_quat_s3(packed: i64) -> ReadResult<Quat4> {
    unpack_quat_s3_scaled(packed, QUAT_S3_SCALE)
}

/// Re-projects a quantized smallest-three quaternion from chart `k0` onto chart `k1`, so
/// chart transitions keep small residuals and preserve angular momentum.
pub fn project_quat_s3_scaled(
    k0: u8,
    a0: i64,
    b0: i64,
    c0: i64,
    k1: u8,
    scale: i64,
) -> (i64, i64, i64) {
    let factor = std::f64::consts::SQRT_2 * scale as f64;
    let vals = [a0 as f64 / factor, b0 as f64 / factor, c0 as f64 / factor];
    let sum_sq = vals[0] * vals[0] + vals[1] * vals[1] + vals[2] * vals[2];
    let d = (1.0 - sum_sq).max(0.0).sqrt();
    let mut arr = [0.0; 4];
    let mut j = 0;
    for (i, slot) in arr.iter_mut().enumerate() {
        if i == usize::from(k0) {
            *slot = d;
        } else {
            *slot = vals[j];
            j += 1;
        }
    }
    let sign = if arr[usize::from(k1)] < 0.0 { -1.0 } else { 1.0 };
    let mut out = [0i64; 3];
    let mut o = 0;
    for (i, &v) in arr.iter().enumerate() {
        if i != usize::from(k1) {
            out[o] = (js_round(v * sign * factor) as i64).clamp(-scale, scale);
            o += 1;
        }
    }
    (out[0], out[1], out[2])
}

/// Packs three quarter-unit `(vel_q4, rem_q4)` rotation axes into one `i64` motion word
/// (20 bits per axis: 15-bit signed `vel_q4`, 5-bit signed `rem_q4`; `0` = still).
pub fn pack_rot_sub(vel: [i64; 3], rem: [i8; 3]) -> i64 {
    let pack_axis = |v: i64, r: i8| -> u64 {
        let vc = v.clamp(-16_383, 16_383) as u64 & 0x7fff;
        let rc = (r as i64) as u64 & 0x1f;
        (vc << 5) | rc
    };
    let w0 = pack_axis(vel[0], rem[0]);
    let w1 = pack_axis(vel[1], rem[1]);
    let w2 = pack_axis(vel[2], rem[2]);
    ((w0 << 40) | (w1 << 20) | w2) as i64
}

/// Unpacks three `(vel_q4, rem_q4)` rotation axes from a motion word.
pub fn unpack_rot_sub(word: i64) -> ([i64; 3], [i8; 3]) {
    let unpack_axis = |bits: u64| -> (i64, i8) {
        let v = (((bits >> 5) & 0x7fff) as i64) << 49 >> 49;
        let r = (((bits & 0x1f) as i64) << 59 >> 59) as i8;
        (v, r)
    };
    let u = word as u64;
    let (v0, r0) = unpack_axis(u >> 40);
    let (v1, r1) = unpack_axis((u >> 20) & 0xfffff);
    let (v2, r2) = unpack_axis(u & 0xfffff);
    ([v0, v1, v2], [r0, r1, r2])
}

/// Quantizes an angle in radians into `0..steps` (wrapping modulo `TAU`).
pub fn pack_angle(radians: f64, steps: u32) -> i64 {
    assert!(radians.is_finite(), "Non-finite wire angle");
    let raw = js_round(radians / std::f64::consts::TAU * f64::from(steps)) as i64;
    raw.rem_euclid(i64::from(steps))
}

/// Converts a quantized angle in `0..steps` back to radians in `[-PI, PI]`.
pub fn unpack_angle(value: i64, steps: u32) -> f64 {
    let half = i64::from(steps) / 2;
    let wrapped = if value > half {
        value - i64::from(steps)
    } else {
        value
    };
    wrapped as f64 * (std::f64::consts::TAU / f64::from(steps))
}

/// Shortest signed delta from `from` to `to` modulo `steps`, in `[-steps/2, steps/2)`.
pub fn wrap_angle_delta(from: i64, to: i64, steps: u32) -> i64 {
    let s = i64::from(steps);
    let half = s / 2;
    (to - from + half).rem_euclid(s) - half
}

/// Adds `delta` to `angle` modulo `steps`, keeping it in `0..steps`.
pub fn add_angle_wrapped(angle: i64, delta: i64, steps: u32) -> i64 {
    (angle + delta).rem_euclid(i64::from(steps))
}

/// Packs a sub-unit velocity (`vel_q`) and remainder (`rem_q`) into one `i64` motion word.
pub fn pack_sub(vel_q: i64, rem_q: i8) -> i64 {
    (vel_q << 8) | i64::from(rem_q as u8)
}

/// Unpacks `(vel_q, rem_q)` from a motion word.
pub fn unpack_sub(word: i64) -> (i64, i8) {
    (word >> 8, (word & 0xff) as u8 as i8)
}

/// Advances a sub-unit accumulator by one tick, returning `(whole_step, next_rem)`.
pub fn step_q(vel_q: i64, rem_q: i8, shift: u32) -> (i64, i8) {
    let half = 1i64 << (shift - 1);
    let sum = i64::from(rem_q) + vel_q;
    let step = if sum >= 0 {
        (sum + half) >> shift
    } else {
        -((-sum + half) >> shift)
    };
    let next_rem = (sum - (step << shift)) as i8;
    (step, next_rem)
}

/// Updates a sub-unit velocity after observing an error `err` (nudge by 1/4 unit on ±1).
pub fn update_q(vel_q: i64, old: i64, new: i64, err: i64, shift: u32) -> i64 {
    if new == old && err.abs() <= 1 {
        0
    } else if err.abs() == 1 {
        vel_q.wrapping_add(err << (shift - 2))
    } else {
        new.wrapping_sub(old).wrapping_shl(shift)
    }
}

/// LSB-first bitstream writer appending into a byte buffer.
pub struct BitWriter<'a> {
    out: &'a mut Vec<u8>,
    acc: u64,
    bits: u32,
}

impl<'a> BitWriter<'a> {
    pub fn new(out: &'a mut Vec<u8>) -> Self {
        Self {
            out,
            acc: 0,
            bits: 0,
        }
    }

    #[inline]
    pub fn put_bit(&mut self, bit: bool) {
        self.put_bits(u64::from(bit), 1);
    }

    #[inline]
    pub fn put_bits(&mut self, value: u64, count: u32) {
        debug_assert!(count <= 56);
        if count == 0 {
            return;
        }
        let mask = if count == 64 {
            u64::MAX
        } else {
            (1u64 << count) - 1
        };
        self.acc |= (value & mask) << self.bits;
        self.bits += count;
        while self.bits >= 8 {
            self.out.push(self.acc as u8);
            self.acc >>= 8;
            self.bits -= 8;
        }
    }

    /// Writes `value` (up to 64 bits) by splitting when `count > 56`.
    pub fn put_bits_wide(&mut self, value: u64, count: u32) {
        if count <= 56 {
            self.put_bits(value, count);
        } else {
            self.put_bits(value, 32);
            self.put_bits(value >> 32, count - 32);
        }
    }

    /// Golomb-Rice unsigned integer with parameter `k`, escaping at `q >= 8` to exp-Golomb.
    #[inline]
    pub fn put_rice_unsigned(&mut self, value: u64, k: u32) {
        let q = value >> k;
        if q < 8 {
            // `q` ones followed by a 0 bit, then `k` low bits.
            let prefix = (1u64 << q) - 1;
            self.put_bits(prefix, q as u32 + 1);
            if k > 0 {
                self.put_bits(value, k);
            }
        } else {
            self.put_bits(0xff, 8);
            let u = value - (8u64 << k) + 1;
            let bl = 64 - u.leading_zeros();
            let zeros = bl - 1;
            if zeros > 0 {
                if zeros <= 56 {
                    self.put_bits(0, zeros);
                } else {
                    self.put_bits(0, 32);
                    self.put_bits(0, zeros - 32);
                }
            }
            self.put_bit(true);
            if zeros > 0 {
                self.put_bits_wide(u, zeros);
            }
        }
    }

    /// Zigzag + Golomb-Rice signed integer with parameter `k`.
    #[inline]
    pub fn put_rice_signed(&mut self, value: i64, k: u32) {
        let zz = ((value << 1) ^ (value >> 63)) as u64;
        self.put_rice_unsigned(zz, k);
    }

    pub fn put_varint(&mut self, mut value: u64) {
        while value >= 0x80 {
            self.put_bits((value & 0x7f) | 0x80, 8);
            value >>= 7;
        }
        self.put_bits(value, 8);
    }

    pub fn put_signed(&mut self, value: i64) {
        self.put_varint(((value << 1) ^ (value >> 63)) as u64);
    }

    /// Writes small signed deltas `[-8, 7]` in 5 bits, and larger values as `1` + zigzag varint.
    #[inline]
    pub fn put_compact_signed(&mut self, value: i64) {
        if (-8..=7).contains(&value) {
            self.put_bit(false);
            self.put_bits((value + 8) as u64, 4);
        } else {
            self.put_bit(true);
            self.put_signed(value);
        }
    }

    pub fn put_bytes(&mut self, bytes: &[u8]) {
        if self.bits == 0 {
            self.out.extend_from_slice(bytes);
        } else {
            for &b in bytes {
                self.put_bits(u64::from(b), 8);
            }
        }
    }

    pub fn put_text(&mut self, text: &str) {
        self.put_varint(text.len() as u64);
        self.put_bytes(text.as_bytes());
    }

    /// Pads any partial byte with zero bits and finishes writing.
    pub fn finish(self) {
        if self.bits > 0 {
            self.out.push(self.acc as u8);
        }
    }
}

/// LSB-first bitstream reader over a byte slice.
#[derive(Clone, Debug)]
pub struct BitReader<'a> {
    bytes: &'a [u8],
    byte_pos: usize,
    acc: u64,
    bits: u32,
}

impl<'a> BitReader<'a> {
    pub fn new(bytes: &'a [u8]) -> Self {
        Self {
            bytes,
            byte_pos: 0,
            acc: 0,
            bits: 0,
        }
    }

    #[inline]
    fn fill(&mut self, needed: u32) -> ReadResult<()> {
        while self.bits < needed {
            let Some(&byte) = self.bytes.get(self.byte_pos) else {
                return Err("Truncated message".into());
            };
            self.byte_pos += 1;
            self.acc |= u64::from(byte) << self.bits;
            self.bits += 8;
        }
        Ok(())
    }

    #[inline]
    pub fn read_bit(&mut self) -> ReadResult<bool> {
        Ok(self.read_bits(1)? != 0)
    }

    #[inline]
    pub fn read_bits(&mut self, count: u32) -> ReadResult<u64> {
        debug_assert!(count <= 56);
        if count == 0 {
            return Ok(0);
        }
        self.fill(count)?;
        let mask = (1u64 << count) - 1;
        let value = self.acc & mask;
        self.acc >>= count;
        self.bits -= count;
        Ok(value)
    }

    pub fn read_bits_wide(&mut self, count: u32) -> ReadResult<u64> {
        if count <= 56 {
            self.read_bits(count)
        } else {
            let low = self.read_bits(32)?;
            let high = self.read_bits(count - 32)?;
            Ok(low | (high << 32))
        }
    }

    #[inline]
    pub fn read_rice_unsigned(&mut self, k: u32) -> ReadResult<u64> {
        let mut q = 0u64;
        while q < 8 {
            if self.read_bit()? {
                q += 1;
            } else {
                let low = if k > 0 { self.read_bits(k)? } else { 0 };
                return Ok((q << k) | low);
            }
        }
        // Escape: exp-Golomb.
        let mut zeros = 0u32;
        while !self.read_bit()? {
            zeros += 1;
            if zeros >= 64 {
                return Err("Invalid number".into());
            }
        }
        let low = if zeros > 0 {
            self.read_bits_wide(zeros)?
        } else {
            0
        };
        let u = (1u64 << zeros) | low;
        let rem = u - 1;
        rem.checked_add(8u64 << k)
            .ok_or_else(|| "Invalid number".to_string())
    }

    #[inline]
    pub fn read_rice_signed(&mut self, k: u32) -> ReadResult<i64> {
        let zz = self.read_rice_unsigned(k)?;
        Ok((zz >> 1) as i64 ^ -((zz & 1) as i64))
    }

    pub fn varint(&mut self) -> ReadResult<u64> {
        let mut value = 0u64;
        for shift in (0..64).step_by(7) {
            let byte = self.read_bits(8)? as u8;
            let bits = u64::from(byte & 0x7f);
            if shift == 63 && bits > 1 {
                break;
            }
            value |= bits << shift;
            if byte & 0x80 == 0 {
                return Ok(value);
            }
        }
        Err("Invalid number".into())
    }

    pub fn varint32(&mut self) -> ReadResult<u32> {
        u32::try_from(self.varint()?).map_err(|_| "Invalid number".to_string())
    }

    pub fn signed(&mut self) -> ReadResult<i64> {
        let value = self.varint()?;
        Ok((value >> 1) as i64 ^ -((value & 1) as i64))
    }

    /// Reads a signed integer written by [`BitWriter::put_compact_signed`].
    #[inline]
    pub fn read_compact_signed(&mut self) -> ReadResult<i64> {
        if self.read_bit()? {
            self.signed()
        } else {
            Ok(self.read_bits(4)? as i64 - 8)
        }
    }

    pub fn read_bytes_vec(&mut self, length: usize) -> ReadResult<Vec<u8>> {
        if self.bits == 0 {
            let end = self
                .byte_pos
                .checked_add(length)
                .filter(|end| *end <= self.bytes.len())
                .ok_or_else(|| "Truncated message".to_string())?;
            let out = self.bytes[self.byte_pos..end].to_vec();
            self.byte_pos = end;
            Ok(out)
        } else {
            // Check remaining bytes before allocating to reject bogus lengths.
            let avail_bytes = (self.bytes.len() - self.byte_pos) + (self.bits as usize / 8);
            if length > avail_bytes {
                return Err("Truncated message".into());
            }
            let mut out = Vec::with_capacity(length);
            for _ in 0..length {
                out.push(self.read_bits(8)? as u8);
            }
            Ok(out)
        }
    }

    pub fn read_text(&mut self, max: usize) -> ReadResult<String> {
        let length = self.varint()?;
        if length > max as u64 {
            return Err("Invalid text".into());
        }
        let bytes = self.read_bytes_vec(length as usize)?;
        String::from_utf8(bytes).map_err(|_| "Invalid text".to_string())
    }

    /// Verifies that any remaining padding bits in the current byte are zero, advances
    /// to the next byte boundary, and returns the unread tail slice.
    pub fn align_rest(&mut self) -> ReadResult<&'a [u8]> {
        let extra_bytes = (self.bits / 8) as usize;
        let pad_bits = self.bits % 8;
        if pad_bits > 0 && (self.acc & ((1u64 << pad_bits) - 1)) != 0 {
            return Err("Trailing data".into());
        }
        self.byte_pos -= extra_bytes;
        self.acc = 0;
        self.bits = 0;
        let rest = &self.bytes[self.byte_pos..];
        self.byte_pos = self.bytes.len();
        Ok(rest)
    }

    /// Checks that no unread bytes and no non-zero padding bits remain.
    pub fn finish(&self) -> ReadResult<()> {
        if self.byte_pos != self.bytes.len() || self.bits >= 8 || self.acc != 0 {
            return Err("Trailing data".into());
        }
        Ok(())
    }
}

/// Appends `value` as an unsigned LEB128 varint.
pub fn put_varint(out: &mut Vec<u8>, mut value: u64) {
    while value >= 0x80 {
        out.push((value as u8) | 0x80);
        value >>= 7;
    }
    out.push(value as u8);
}

/// Appends `value` zigzag-encoded, so small magnitudes of either sign stay short.
pub fn put_signed(out: &mut Vec<u8>, value: i64) {
    put_varint(out, ((value << 1) ^ (value >> 63)) as u64);
}

/// A decoded `value` as an index into a table of `len` entries, or `None` when it is out
/// of range. It is compared before it narrows to `usize`: on wasm32 a cast would wrap
/// 2^32 to 0 and accept it.
pub fn index_below(value: impl TryInto<usize>, len: usize) -> Option<usize> {
    value.try_into().ok().filter(|index| *index < len)
}

pub fn put_text(out: &mut Vec<u8>, text: &str) {
    put_varint(out, text.len() as u64);
    out.extend_from_slice(text.as_bytes());
}

/// `value` in whole units of `1 / scale`, rounded like the JSON protocol's `wire_round`.
///
/// # Panics
/// On a non-finite value: the simulation state is corrupt.
pub fn units(value: f64, scale: f64) -> i64 {
    assert!(value.is_finite(), "Non-finite wire number");
    js_round(value * scale) as i64
}

/// `value` in whole thousandths, as positions, elapsed times and ticks travel.
pub fn thousandths(value: f64) -> i64 {
    units(value, POSITION_SCALE)
}

/// Reads a message front to back; every read fails cleanly on truncated or invalid data.
#[derive(Clone, Debug)]
pub struct WireReader<'a> {
    bytes: &'a [u8],
    at: usize,
}

impl<'a> WireReader<'a> {
    pub fn new(bytes: &'a [u8]) -> Self {
        Self { bytes, at: 0 }
    }

    pub fn is_empty(&self) -> bool {
        self.at >= self.bytes.len()
    }

    pub fn byte(&mut self) -> ReadResult<u8> {
        let byte = *self
            .bytes
            .get(self.at)
            .ok_or_else(|| "Truncated message".to_string())?;
        self.at += 1;
        Ok(byte)
    }

    pub fn varint(&mut self) -> ReadResult<u64> {
        let mut value = 0u64;
        for shift in (0..64).step_by(7) {
            let byte = self.byte()?;
            let bits = u64::from(byte & 0x7f);
            if shift == 63 && bits > 1 {
                break;
            }
            value |= bits << shift;
            if byte & 0x80 == 0 {
                return Ok(value);
            }
        }
        Err("Invalid number".into())
    }

    pub fn signed(&mut self) -> ReadResult<i64> {
        let value = self.varint()?;
        Ok((value >> 1) as i64 ^ -((value & 1) as i64))
    }

    /// A varint that must fit 32 bits.
    pub fn varint32(&mut self) -> ReadResult<u32> {
        u32::try_from(self.varint()?).map_err(|_| "Invalid number".to_string())
    }

    pub fn bytes(&mut self, length: usize) -> ReadResult<&'a [u8]> {
        let end = self
            .at
            .checked_add(length)
            .filter(|end| *end <= self.bytes.len())
            .ok_or_else(|| "Truncated message".to_string())?;
        let bytes = &self.bytes[self.at..end];
        self.at = end;
        Ok(bytes)
    }

    /// The unread remainder of the byte slice.
    pub fn rest(&self) -> &'a [u8] {
        &self.bytes[self.at..]
    }

    /// A length-prefixed UTF-8 string of at most `max` bytes.
    pub fn text(&mut self, max: usize) -> ReadResult<&'a str> {
        let length = self.varint()?;
        if length > max as u64 {
            return Err("Invalid text".into());
        }
        std::str::from_utf8(self.bytes(length as usize)?).map_err(|_| "Invalid text".into())
    }
}

/// How one field's value is stored and sent.
#[derive(Clone, Copy, Debug)]
pub enum FieldKind {
    /// A non-negative integer: ids, counters, colours, teams.
    Count,
    /// A signed number in whole units of `1 / scale`. Sent as the difference from the
    /// client's value when it holds one.
    Fixed(f64),
    /// A wrapped angle in `0..steps` covering `[-PI, PI]`. Deltas wrap modulo `steps`.
    Angle(u32),
    /// A unit quaternion packed in smallest-three integer form with component range `[-scale, scale]`.
    QuatS3(i64),
    Flag,
    /// An index into these wire names.
    Choice(&'static [&'static str]),
    /// UTF-8 text of at most this many bytes.
    Text(usize),
    /// A nested structure in its own encoding, at most this many bytes, compared and sent
    /// whole. The function reads it for the JSON view.
    Blob(usize, BlobView),
}

pub type BlobView = fn(&[u8]) -> ReadResult<serde_json::Value>;

/// One field of a record table. Dotted names nest in the JSON view (`position.x`).
#[derive(Clone, Copy, Debug)]
pub struct Field {
    pub name: &'static str,
    pub kind: FieldKind,
    /// An absent value means `null` (an indestructible cover's hp, a match without a
    /// winner) rather than a missing field.
    pub nullable: bool,
}

impl Field {
    pub const fn new(name: &'static str, kind: FieldKind) -> Self {
        Self {
            name,
            kind,
            nullable: false,
        }
    }

    pub const fn nullable(name: &'static str, kind: FieldKind) -> Self {
        Self {
            name,
            kind,
            nullable: true,
        }
    }
}

/// The wire names of a name table, for [`FieldKind::Choice`].
pub const fn names<T, const N: usize>(table: &[(&'static str, T); N]) -> [&'static str; N] {
    let mut names = [""; N];
    let mut index = 0;
    while index < N {
        names[index] = table[index].0;
        index += 1;
    }
    names
}

/// Declares a field table and a module of its field indices.
macro_rules! wire_fields {
    ($(#[$doc:meta])* $table:ident, $module:ident { $($index:ident = $field:expr),+ $(,)? }) => {
        $(#[$doc])*
        pub const $table: &[$crate::net::wire::Field] = &[$($field),+];
        #[doc = concat!("Indices into [`", stringify!($table), "`].")]
        pub mod $module {
            $crate::net::wire::wire_fields!(@indices 0usize; $($index),+);
        }
    };
    (@indices $at:expr; $first:ident $(, $rest:ident)*) => {
        pub const $first: usize = $at;
        $crate::net::wire::wire_fields!(@indices $at + 1; $($rest),*);
    };
    (@indices $at:expr;) => {};
}
pub(crate) use wire_fields;

/// One field's value.
#[derive(Debug, Default, PartialEq, Eq)]
pub enum Slot {
    #[default]
    Absent,
    /// Counts, fixed-point units, flags (0 or 1) and choice indices.
    Number(i64),
    Text(String),
    Blob(Vec<u8>),
}

impl Clone for Slot {
    fn clone(&self) -> Self {
        match self {
            Slot::Absent => Slot::Absent,
            Slot::Number(value) => Slot::Number(*value),
            Slot::Text(text) => Slot::Text(text.clone()),
            Slot::Blob(bytes) => Slot::Blob(bytes.clone()),
        }
    }

    /// Keeps a text or blob slot's buffer when the source holds the same kind, so a
    /// client copying its records frame after frame does not allocate them again.
    fn clone_from(&mut self, source: &Self) {
        match (self, source) {
            (Slot::Text(text), Slot::Text(from)) => text.clone_from(from),
            (Slot::Blob(bytes), Slot::Blob(from)) => bytes.clone_from(from),
            (slot, source) => *slot = source.clone(),
        }
    }
}

impl Slot {
    pub fn is_absent(&self) -> bool {
        matches!(self, Slot::Absent)
    }

    pub fn number(&self) -> Option<i64> {
        match self {
            Slot::Number(value) => Some(*value),
            _ => None,
        }
    }
}

/// One record: an entity id (zero for the match, the map and events) and a slot per field.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct WireRecord {
    pub id: u32,
    pub slots: Vec<Slot>,
}

impl Clone for WireRecord {
    fn clone(&self) -> Self {
        Self {
            id: self.id,
            slots: self.slots.clone(),
        }
    }

    /// Reuses the slots and their text and blob buffers.
    fn clone_from(&mut self, source: &Self) {
        self.id = source.id;
        self.slots.clone_from(&source.slots);
    }
}

impl WireRecord {
    /// Starts overwriting this record for a table of `fields` fields. Numbers become
    /// absent; text and blob slots keep their buffers for the writer to overwrite, so a
    /// writer must set or [`clear`](Self::clear) every text and blob field.
    pub fn reset(&mut self, id: u32, fields: usize) {
        self.id = id;
        self.slots.truncate(fields);
        for slot in &mut self.slots {
            if !matches!(slot, Slot::Text(_) | Slot::Blob(_)) {
                *slot = Slot::Absent;
            }
        }
        self.slots.resize(fields, Slot::Absent);
    }

    pub fn set_number(&mut self, field: usize, value: i64) {
        self.slots[field] = Slot::Number(value);
    }

    pub fn set_count(&mut self, field: usize, value: u64) {
        self.set_number(field, value as i64);
    }

    pub fn set_fixed(&mut self, field: usize, value: f64, scale: f64) {
        self.set_number(field, units(value, scale));
    }

    pub fn set_flag(&mut self, field: usize, value: bool) {
        self.set_number(field, i64::from(value));
    }

    pub fn set_text(&mut self, field: usize, text: &str) {
        match &mut self.slots[field] {
            Slot::Text(existing) => {
                if existing != text {
                    existing.clear();
                    existing.push_str(text);
                }
            }
            slot => *slot = Slot::Text(text.to_string()),
        }
    }

    /// Fills a blob in place: `write` appends to an emptied buffer.
    pub fn set_blob(&mut self, field: usize, write: impl FnOnce(&mut Vec<u8>)) {
        let slot = &mut self.slots[field];
        if !matches!(slot, Slot::Blob(_)) {
            *slot = Slot::Blob(Vec::new());
        }
        if let Slot::Blob(bytes) = slot {
            bytes.clear();
            write(bytes);
        }
    }

    pub fn clear(&mut self, field: usize) {
        self.slots[field] = Slot::Absent;
    }
}

/// What each slot of a record changed by in the previous frame: a fixed-point field's
/// difference in units, zero for every other field, and no entries for a record that
/// stands still.
pub type Motion = Vec<i64>;

/// Whether `motion` moves nothing.
pub fn is_still(motion: &[i64]) -> bool {
    motion.iter().all(|change| *change == 0)
}

/// The value the client expects field `index` to hold before reading a frame's changes:
/// a fixed-point number or wrapped angle moved on by its motion.
fn expected(fields: &[Field], index: usize, held: Option<&Slot>, motion: &[i64]) -> Option<i64> {
    let m = motion.get(index).copied().unwrap_or(0);
    match (fields[index].kind, held) {
        (FieldKind::Fixed(_), Some(Slot::Number(value))) => Some(value.wrapping_add(m)),
        (FieldKind::Angle(steps), Some(Slot::Number(value))) => {
            Some(add_angle_wrapped(*value, m, steps))
        }
        (FieldKind::QuatS3(scale), Some(Slot::Number(value))) => {
            if m == 0 {
                Some(*value)
            } else if let Some((k, a, b, c)) = unpack_quat_s3_parts_scaled(*value, scale) {
                let (vel, rem) = unpack_rot_sub(m);
                let (sa, _) = step_q(vel[0], rem[0], 2);
                let (sb, _) = step_q(vel[1], rem[1], 2);
                let (sc, _) = step_q(vel[2], rem[2], 2);
                let na = (a + sa).clamp(-scale, scale);
                let nb = (b + sb).clamp(-scale, scale);
                let nc = (c + sc).clamp(-scale, scale);
                Some(pack_quat_s3_parts(k, na, nb, nc))
            } else {
                Some(*value)
            }
        }
        _ => None,
    }
}

/// A field's motion from `held` to `next`.
fn change(field: &Field, held: Option<&Slot>, next: &Slot) -> i64 {
    match (field.kind, held, next) {
        (FieldKind::Fixed(_), Some(Slot::Number(old)), Slot::Number(new)) => new.wrapping_sub(*old),
        (FieldKind::Angle(steps), Some(Slot::Number(old)), Slot::Number(new)) => {
            wrap_angle_delta(*old, *new, steps)
        }
        (FieldKind::QuatS3(scale), Some(Slot::Number(old)), Slot::Number(new)) => {
            match (
                unpack_quat_s3_parts_scaled(*old, scale),
                unpack_quat_s3_parts_scaled(*new, scale),
            ) {
                (Some((k0, a0, b0, c0)), Some((k1, a1, b1, c1))) if k0 == k1 => {
                    pack_rot_sub([(a1 - a0) << 2, (b1 - b0) << 2, (c1 - c0) << 2], [0; 3])
                }
                _ => 0,
            }
        }
        _ => 0,
    }
}

/// Sets `motion` to the changes from `held` to `next`, empty when nothing moved.
fn set_motion(fields: &[Field], held: Option<&WireRecord>, next: &[Slot], motion: &mut Motion) {
    motion.clear();
    for (index, (field, slot)) in fields.iter().zip(next).enumerate() {
        let change = change(field, held.map(|record| &record.slots[index]), slot);
        if change != 0 {
            motion.resize(fields.len(), 0);
            motion[index] = change;
        }
    }
}

fn write_value(field: &Field, expected: Option<i64>, slot: &Slot, out: &mut Vec<u8>) {
    match (field.kind, slot) {
        (FieldKind::Fixed(_), Slot::Number(value)) => {
            put_signed(out, value.wrapping_sub(expected.unwrap_or(0)));
        }
        (FieldKind::Angle(steps), Slot::Number(value)) => match expected {
            Some(exp) => put_signed(out, wrap_angle_delta(exp, *value, steps)),
            None => put_varint(out, *value as u64),
        },
        (FieldKind::QuatS3(_), Slot::Number(value)) => put_varint(out, *value as u64),
        (_, Slot::Number(value)) => put_varint(out, *value as u64),
        (_, Slot::Text(text)) => put_text(out, text),
        (_, Slot::Blob(bytes)) => {
            put_varint(out, bytes.len() as u64);
            out.extend_from_slice(bytes);
        }
        (_, Slot::Absent) => unreachable!("absent fields are not written"),
    }
}

/// Writes one field's value into a [`BitWriter`] (used for rare/general fields and newly
/// added records in bit-packed snapshots).
pub fn write_value_bits(field: &Field, expected: Option<i64>, slot: &Slot, bw: &mut BitWriter<'_>) {
    match (field.kind, slot) {
        (FieldKind::Fixed(_), Slot::Number(value)) => {
            bw.put_compact_signed(value.wrapping_sub(expected.unwrap_or(0)));
        }
        (FieldKind::Angle(steps), Slot::Number(value)) => match expected {
            Some(exp) => bw.put_compact_signed(wrap_angle_delta(exp, *value, steps)),
            None => bw.put_bits(*value as u64, 32 - (steps - 1).leading_zeros()),
        },
        (FieldKind::QuatS3(scale), Slot::Number(value)) => {
            let (k, a, b, c) = unpack_quat_s3_parts_scaled(*value, scale).expect("valid quat");
            let (bits, offset) = if scale <= 127 { (8, 128) } else { (9, 256) };
            bw.put_bits(u64::from(k), 2);
            bw.put_bits((a + offset) as u64, bits);
            bw.put_bits((b + offset) as u64, bits);
            bw.put_bits((c + offset) as u64, bits);
        }
        (FieldKind::Flag, Slot::Number(value)) => bw.put_bit(*value != 0),
        (FieldKind::Choice(names), Slot::Number(value)) => {
            let bits = (names.len().max(2) - 1).ilog2() + 1;
            bw.put_bits(*value as u64, bits);
        }
        (_, Slot::Number(value)) => bw.put_varint(*value as u64),
        (_, Slot::Text(text)) => bw.put_text(text),
        (_, Slot::Blob(bytes)) => {
            bw.put_varint(bytes.len() as u64);
            bw.put_bytes(bytes);
        }
        (_, Slot::Absent) => unreachable!("absent fields are not written"),
    }
}

/// Reads one field's value from a [`BitReader`] into `slot`.
pub fn read_value_bits(
    field: &Field,
    expected: Option<i64>,
    slot: &mut Slot,
    br: &mut BitReader<'_>,
) -> ReadResult<()> {
    match field.kind {
        FieldKind::Fixed(_) => {
            *slot = Slot::Number(expected.unwrap_or(0).wrapping_add(br.read_compact_signed()?));
        }
        FieldKind::Angle(steps) => {
            let value = match expected {
                Some(exp) => add_angle_wrapped(exp, br.read_compact_signed()?, steps),
                None => {
                    let bits = 32 - (steps - 1).leading_zeros();
                    let raw = br.read_bits(bits)? as i64;
                    if raw >= i64::from(steps) {
                        return Err("Invalid number".into());
                    }
                    raw
                }
            };
            *slot = Slot::Number(value);
        }
        FieldKind::QuatS3(scale) => {
            let (bits, offset) = if scale <= 127 { (8, 128) } else { (9, 256) };
            let k = br.read_bits(2)? as u8;
            let a = br.read_bits(bits)? as i64 - offset;
            let b = br.read_bits(bits)? as i64 - offset;
            let c = br.read_bits(bits)? as i64 - offset;
            if a.abs() > scale || b.abs() > scale || c.abs() > scale {
                return Err("Invalid rotation".into());
            }
            *slot = Slot::Number(pack_quat_s3_parts(k, a, b, c));
        }
        FieldKind::Flag => {
            *slot = Slot::Number(i64::from(br.read_bit()?));
        }
        FieldKind::Choice(names) => {
            let bits = (names.len().max(2) - 1).ilog2() + 1;
            let index = br.read_bits(bits)?;
            if index >= names.len() as u64 {
                return Err("Invalid choice".into());
            }
            *slot = Slot::Number(index as i64);
        }
        FieldKind::Count => {
            let value = i64::try_from(br.varint()?).map_err(|_| "Invalid number".to_string())?;
            *slot = Slot::Number(value);
        }
        FieldKind::Text(max) => {
            let text = br.read_text(max)?;
            *slot = Slot::Text(text);
        }
        FieldKind::Blob(max, _) => {
            let length = br.varint()?;
            if length > max as u64 {
                return Err("Invalid list".into());
            }
            let bytes = br.read_bytes_vec(length as usize)?;
            *slot = Slot::Blob(bytes);
        }
    }
    Ok(())
}

/// Writes `next`'s changes against `previous`, the record the client holds (all present
/// fields when it holds none). Returns false, writing nothing, when nothing changed.
pub fn write_changes(
    fields: &[Field],
    previous: Option<&WireRecord>,
    next: &WireRecord,
    out: &mut Vec<u8>,
) -> bool {
    write_moving_changes(fields, previous, next, None, out)
}

/// [`write_changes`] for a record with `motion`: the client first moves `previous` on by
/// it, so only fields that then differ are sent, as the difference from the moved value.
/// `motion` becomes `next`'s, which the following frame moves it on by.
pub fn write_moving_changes(
    fields: &[Field],
    previous: Option<&WireRecord>,
    next: &WireRecord,
    motion: Option<&mut Motion>,
    out: &mut Vec<u8>,
) -> bool {
    debug_assert!(fields.len() < 64 && next.slots.len() == fields.len());
    let held_motion: &[i64] = motion.as_deref().map_or(&[], |motion| motion.as_slice());
    let mut mask = 0u64;
    let mut deleted = 0u64;
    for (index, slot) in next.slots.iter().enumerate() {
        let old = previous.map(|record| &record.slots[index]);
        let unchanged = match (expected(fields, index, old, held_motion), slot) {
            (Some(expected), Slot::Number(value)) => expected == *value,
            _ => old == Some(slot),
        };
        if unchanged {
            continue;
        }
        if slot.is_absent() {
            if old.is_some_and(|old| !old.is_absent()) {
                deleted |= 1 << index;
            }
        } else {
            mask |= 1 << (index + 1);
        }
    }
    if deleted != 0 {
        mask |= 1;
    }
    if mask != 0 {
        put_varint(out, mask);
        if deleted != 0 {
            put_varint(out, deleted);
        }
        for (index, (field, slot)) in fields.iter().zip(&next.slots).enumerate() {
            if mask & (1 << (index + 1)) != 0 {
                let old = previous.map(|record| &record.slots[index]);
                write_value(field, expected(fields, index, old, held_motion), slot, out);
            }
        }
    }
    if let Some(motion) = motion {
        set_motion(fields, previous, &next.slots, motion);
    }
    mask != 0
}

/// Which fields a frame changed in a record: bit `i` for field `i`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct ChangedFields {
    pub set: u64,
    pub deleted: u64,
}

/// A field's next value as read, borrowing text and blobs from the message until it is
/// stored over the record's slot.
#[derive(Clone, Copy, PartialEq)]
enum Incoming<'a> {
    Absent,
    Number(i64),
    Text(&'a str),
    Blob(&'a [u8]),
}

impl Incoming<'_> {
    fn is_absent(&self) -> bool {
        matches!(self, Incoming::Absent)
    }

    fn matches(&self, slot: &Slot) -> bool {
        match (self, slot) {
            (Incoming::Absent, Slot::Absent) => true,
            (Incoming::Number(value), Slot::Number(held)) => value == held,
            (Incoming::Text(text), Slot::Text(held)) => text == held,
            (Incoming::Blob(bytes), Slot::Blob(held)) => bytes == held,
            _ => false,
        }
    }

    /// Writes the value over `slot`, keeping its text or blob buffer.
    fn store(self, slot: &mut Slot) {
        match (self, &mut *slot) {
            (Incoming::Absent, _) => *slot = Slot::Absent,
            (Incoming::Number(value), _) => *slot = Slot::Number(value),
            (Incoming::Text(text), Slot::Text(held)) => {
                held.clear();
                held.push_str(text);
            }
            (Incoming::Text(text), _) => *slot = Slot::Text(text.to_string()),
            (Incoming::Blob(bytes), Slot::Blob(held)) => {
                held.clear();
                held.extend_from_slice(bytes);
            }
            (Incoming::Blob(bytes), _) => *slot = Slot::Blob(bytes.to_vec()),
        }
    }
}

fn read_value<'a>(
    field: &Field,
    expected: Option<i64>,
    reader: &mut WireReader<'a>,
) -> ReadResult<Incoming<'a>> {
    Ok(match field.kind {
        FieldKind::Fixed(_) => {
            Incoming::Number(expected.unwrap_or(0).wrapping_add(reader.signed()?))
        }
        FieldKind::Angle(steps) => {
            let value = match expected {
                Some(exp) => add_angle_wrapped(exp, reader.signed()?, steps),
                None => {
                    let raw = reader.varint()?;
                    if raw >= u64::from(steps) {
                        return Err("Invalid number".into());
                    }
                    raw as i64
                }
            };
            Incoming::Number(value)
        }
        FieldKind::QuatS3(scale) => {
            let raw = reader.varint()?;
            let packed = i64::try_from(raw).map_err(|_| "Invalid rotation".to_string())?;
            if unpack_quat_s3_parts_scaled(packed, scale).is_none() {
                return Err("Invalid rotation".into());
            }
            Incoming::Number(packed)
        }
        FieldKind::Count => Incoming::Number(
            i64::try_from(reader.varint()?).map_err(|_| "Invalid number".to_string())?,
        ),
        FieldKind::Flag => match reader.varint()? {
            value @ (0 | 1) => Incoming::Number(value as i64),
            _ => return Err("Invalid boolean".into()),
        },
        FieldKind::Choice(names) => match index_below(reader.varint()?, names.len()) {
            Some(index) => Incoming::Number(index as i64),
            None => return Err("Invalid choice".into()),
        },
        FieldKind::Text(max) => Incoming::Text(reader.text(max)?),
        FieldKind::Blob(max, _) => {
            let length = reader.varint()?;
            if length > max as u64 {
                return Err("Invalid list".into());
            }
            Incoming::Blob(reader.bytes(length as usize)?)
        }
    })
}

/// Reads one record's changes onto `record`, which starts as the client's copy (or empty
/// for a new record). Errors name the field.
pub fn read_changes(
    fields: &[Field],
    record: &mut WireRecord,
    reader: &mut WireReader<'_>,
) -> ReadResult<ChangedFields> {
    read_moving_changes(fields, record, None, reader)
}

/// [`read_changes`] for a record with `motion` ([`write_moving_changes`]): fixed-point
/// fields move on by it first, and `motion` becomes this frame's. The changed fields are
/// those whose value differs afterwards, sent or moved on.
pub fn read_moving_changes(
    fields: &[Field],
    record: &mut WireRecord,
    motion: Option<&mut Motion>,
    reader: &mut WireReader<'_>,
) -> ReadResult<ChangedFields> {
    record.slots.resize(fields.len(), Slot::Absent);
    let mask = reader.varint()?;
    if mask >> (fields.len() + 1) != 0 {
        return Err("Invalid field mask".into());
    }
    let deleted = if mask & 1 != 0 { reader.varint()? } else { 0 };
    let sent = mask >> 1;
    if deleted >> fields.len() != 0 || deleted & sent != 0 {
        return Err("Invalid field mask".into());
    }
    let held_motion: &[i64] = motion.as_deref().map_or(&[], |motion| motion.as_slice());
    let mut changed = ChangedFields::default();
    // This frame's motion, written over the held one's buffer once it is read.
    let mut next_motion = [0i64; 64];
    let mut moving = false;
    for (index, field) in fields.iter().enumerate() {
        let old = &record.slots[index];
        let expected = expected(fields, index, Some(old), held_motion);
        let next = if sent & (1 << index) != 0 {
            read_value(field, expected, reader)
                .map_err(|error| format!("{}: {error}", field.name))?
        } else if deleted & (1 << index) != 0 {
            Incoming::Absent
        } else if let Some(expected) = expected {
            Incoming::Number(expected)
        } else {
            continue;
        };
        if !next.matches(old) {
            if next.is_absent() {
                changed.deleted |= 1 << index;
            } else {
                changed.set |= 1 << index;
            }
        }
        if let (Slot::Number(old), Incoming::Number(new)) = (old, next) {
            let change = match field.kind {
                FieldKind::Fixed(_) => new.wrapping_sub(*old),
                FieldKind::Angle(steps) => wrap_angle_delta(*old, new, steps),
                FieldKind::QuatS3(scale) => {
                    match (
                        unpack_quat_s3_parts_scaled(*old, scale),
                        unpack_quat_s3_parts_scaled(new, scale),
                    ) {
                        (Some((k0, a0, b0, c0)), Some((k1, a1, b1, c1))) if k0 == k1 => {
                            pack_rot_sub([(a1 - a0) << 2, (b1 - b0) << 2, (c1 - c0) << 2], [0; 3])
                        }
                        _ => 0,
                    }
                }
                _ => 0,
            };
            if change != 0 {
                next_motion[index] = change;
                moving = true;
            }
        }
        next.store(&mut record.slots[index]);
    }
    if let Some(motion) = motion {
        motion.clear();
        if moving {
            motion.extend_from_slice(&next_motion[..fields.len()]);
        }
    }
    Ok(changed)
}

/// Moves a record the frame did not send on by its `motion`, which stays as it is; returns
/// the fields that changed.
pub fn move_on(fields: &[Field], record: &mut WireRecord, motion: &[i64]) -> ChangedFields {
    let mut changed = ChangedFields::default();
    for (index, slot) in record.slots.iter_mut().enumerate() {
        let change = motion.get(index).copied().unwrap_or(0);
        if change == 0 {
            continue;
        }
        match (fields[index].kind, &mut *slot) {
            (FieldKind::Fixed(_), Slot::Number(value)) => {
                *value = value.wrapping_add(change);
                changed.set |= 1 << index;
            }
            (FieldKind::Angle(steps), Slot::Number(value)) => {
                let next = add_angle_wrapped(*value, change, steps);
                if next != *value {
                    *value = next;
                    changed.set |= 1 << index;
                }
            }
            (FieldKind::QuatS3(scale), Slot::Number(value)) => {
                if let Some((k, a, b, c)) = unpack_quat_s3_parts_scaled(*value, scale) {
                    let (vel, rem) = unpack_rot_sub(change);
                    let (sa, _) = step_q(vel[0], rem[0], 2);
                    let (sb, _) = step_q(vel[1], rem[1], 2);
                    let (sc, _) = step_q(vel[2], rem[2], 2);
                    let next = pack_quat_s3_parts(
                        k,
                        (a + sa).clamp(-scale, scale),
                        (b + sb).clamp(-scale, scale),
                        (c + sc).clamp(-scale, scale),
                    );
                    if next != *value {
                        *value = next;
                        changed.set |= 1 << index;
                    }
                }
            }
            _ => {}
        }
    }
    changed
}

#[cfg(test)]
mod tests {
    use super::*;

    wire_fields!(SAMPLE_FIELDS, sample {
        X = Field::new("position.x", FieldKind::Fixed(1000.0)),
        LIFE = Field::new("life", FieldKind::Count),
        NAME = Field::new("name", FieldKind::Text(64)),
        ALIVE = Field::new("alive", FieldKind::Flag),
        KIND = Field::new("kind", FieldKind::Choice(&["a", "b"])),
        HP = Field::nullable("hp", FieldKind::Fixed(100.0)),
    });

    fn record(x: f64, hp: Option<f64>) -> WireRecord {
        let mut record = WireRecord::default();
        record.reset(7, SAMPLE_FIELDS.len());
        record.set_fixed(sample::X, x, 1000.0);
        record.set_count(sample::LIFE, 2);
        record.set_text(sample::NAME, "Bob");
        record.set_flag(sample::ALIVE, true);
        record.set_number(sample::KIND, 1);
        if let Some(hp) = hp {
            record.set_fixed(sample::HP, hp, 100.0);
        }
        record
    }

    #[test]
    fn varints_round_trip_at_the_edges() {
        let mut out = Vec::new();
        let values = [
            0,
            1,
            127,
            128,
            16_383,
            16_384,
            u64::from(u32::MAX),
            u64::MAX,
        ];
        for value in values {
            put_varint(&mut out, value);
        }
        let signed = [0, -1, 1, -64, 64, i64::MIN, i64::MAX];
        for value in signed {
            put_signed(&mut out, value);
        }
        let mut reader = WireReader::new(&out);
        for value in values {
            assert_eq!(reader.varint(), Ok(value));
        }
        for value in signed {
            assert_eq!(reader.signed(), Ok(value));
        }
        assert!(reader.is_empty());
        assert!(reader.byte().is_err());
        assert!(WireReader::new(&[0xff; 11]).varint().is_err());
        assert!(WireReader::new(&[0x80]).varint().is_err());
    }

    #[test]
    fn changes_send_differences_and_deletions_and_read_back_exactly() {
        let before = record(12.5, Some(40.0));
        let after = record(12.75, None);
        let mut out = Vec::new();
        assert!(write_changes(
            SAMPLE_FIELDS,
            Some(&before),
            &after,
            &mut out
        ));
        // Mask, deletion mask, then x as the +250 mm difference (two bytes).
        assert_eq!(out.len(), 1 + 1 + 2);
        let mut copy = before.clone();
        let changed = read_changes(SAMPLE_FIELDS, &mut copy, &mut WireReader::new(&out)).unwrap();
        assert_eq!(copy, after);
        assert_eq!(changed.set, 1 << sample::X);
        assert_eq!(changed.deleted, 1 << sample::HP);
        out.clear();
        assert!(!write_changes(
            SAMPLE_FIELDS,
            Some(&after),
            &after,
            &mut out
        ));
        assert!(out.is_empty());
        // A record the client lacks travels whole, with absolute values.
        assert!(write_changes(SAMPLE_FIELDS, None, &before, &mut out));
        let mut fresh = WireRecord {
            id: 7,
            ..WireRecord::default()
        };
        read_changes(SAMPLE_FIELDS, &mut fresh, &mut WireReader::new(&out)).unwrap();
        assert_eq!(fresh, before);
    }

    #[test]
    fn indices_past_32_bits_are_out_of_range_rather_than_wrapping() {
        // A cast to a 32-bit `usize` (wasm32) would read 2^32 as 0 and accept it.
        assert_eq!(index_below(1u64, 2), Some(1));
        assert_eq!(index_below(2u64, 2), None);
        assert_eq!(index_below(1u64 << 32, 2), None);
        assert_eq!(index_below((1u64 << 32) + 1, 2), None);
        assert_eq!(index_below(u64::MAX, 2), None);
        assert_eq!(index_below(1i64 << 32, 2), None);
        assert_eq!(index_below(-1i64, 2), None);
        // So does a choice field read from the wire.
        let mut out = Vec::new();
        put_varint(&mut out, 1 << (sample::KIND + 1));
        put_varint(&mut out, 1 << 32);
        let mut copy = record(1.0, None);
        let error = read_changes(SAMPLE_FIELDS, &mut copy, &mut WireReader::new(&out));
        assert_eq!(error.unwrap_err(), "kind: Invalid choice");
    }

    #[test]
    fn moving_fields_carry_on_until_their_change_changes() {
        // x advances 250 mm a frame then stops; hp drops once, then is deleted.
        let frames = [
            (record(12.25, Some(40.0)), true),
            (record(12.5, Some(40.0)), false),
            (record(12.75, Some(39.0)), true),
            (record(12.75, Some(39.0)), true),
            (record(12.75, Some(39.0)), false),
            (record(12.75, None), true),
        ];
        let mut held = record(12.0, Some(40.0));
        let (mut motion, mut copy, mut copy_motion) = (Motion::new(), held.clone(), Motion::new());
        for (index, (next, sends)) in frames.into_iter().enumerate() {
            let mut out = Vec::new();
            let sent = write_moving_changes(
                SAMPLE_FIELDS,
                Some(&held),
                &next,
                Some(&mut motion),
                &mut out,
            );
            assert_eq!(sent, sends, "frame {index}");
            let before = copy.clone();
            let changed = if sent {
                let mut reader = WireReader::new(&out);
                let changed = read_moving_changes(
                    SAMPLE_FIELDS,
                    &mut copy,
                    Some(&mut copy_motion),
                    &mut reader,
                )
                .unwrap();
                assert!(reader.is_empty());
                changed
            } else {
                move_on(SAMPLE_FIELDS, &mut copy, &copy_motion)
            };
            assert_eq!(copy, next, "frame {index}");
            assert_eq!(copy_motion, motion, "frame {index}");
            // Changed fields are the ones whose value differs, sent or carried on.
            let differs = (0..SAMPLE_FIELDS.len())
                .filter(|&field| {
                    copy.slots[field] != before.slots[field] && !copy.slots[field].is_absent()
                })
                .fold(0, |mask, field| mask | 1 << field);
            assert_eq!(changed.set, differs, "frame {index}");
            held = next;
        }
        assert!(motion.is_empty(), "a record at rest keeps no motion");
    }

    #[test]
    fn copies_and_reads_over_held_buffers_give_the_same_records() {
        // A client copies its records into buffers that held other records, and reads
        // text over text: the result is the record itself, whatever the buffers held.
        let mut renamed = record(3.0, None);
        renamed.set_text(sample::NAME, "Alexandra");
        let mut buffer = renamed.clone();
        buffer.clone_from(&record(1.0, Some(5.0)));
        assert_eq!(buffer, record(1.0, Some(5.0)));
        let mut odd = WireRecord::default();
        odd.reset(9, SAMPLE_FIELDS.len());
        odd.set_text(sample::X, "not a number");
        buffer.clone_from(&odd);
        assert_eq!(buffer, odd);
        buffer.clone_from(&renamed);
        assert_eq!(buffer, renamed);

        let mut out = Vec::new();
        assert!(write_changes(
            SAMPLE_FIELDS,
            Some(&renamed),
            &record(3.0, Some(2.0)),
            &mut out
        ));
        let changed = read_moving_changes(
            SAMPLE_FIELDS,
            &mut buffer,
            Some(&mut Motion::new()),
            &mut WireReader::new(&out),
        )
        .unwrap();
        assert_eq!(buffer, record(3.0, Some(2.0)));
        assert_eq!(changed.set, 1 << sample::NAME | 1 << sample::HP);
        // A record that stops moving leaves its motion empty.
        let mut moved = vec![0; SAMPLE_FIELDS.len()];
        moved[sample::X] = 5;
        let (mut held, mut motion) = (buffer.clone(), moved.clone());
        out.clear();
        assert!(write_moving_changes(
            SAMPLE_FIELDS,
            Some(&buffer),
            &buffer,
            Some(&mut moved),
            &mut out
        ));
        read_moving_changes(
            SAMPLE_FIELDS,
            &mut held,
            Some(&mut motion),
            &mut WireReader::new(&out),
        )
        .unwrap();
        assert_eq!(held, buffer);
        assert!(motion.is_empty() && moved.is_empty());
    }

    #[test]
    fn invalid_masks_choices_and_flags_are_rejected() {
        let mut target = WireRecord::default();
        let mut read =
            |bytes: &[u8]| read_changes(SAMPLE_FIELDS, &mut target, &mut WireReader::new(bytes));
        assert!(read(&[0x80, 0x01]).is_err(), "mask beyond the table");
        assert!(
            read(&[1 << (sample::KIND + 1), 2]).is_err(),
            "choice out of range"
        );
        assert!(
            read(&[1 << (sample::ALIVE + 1), 2]).is_err(),
            "flag out of range"
        );
        assert!(
            read(&[1 << (sample::NAME + 1), 5, b'a']).is_err(),
            "truncated text"
        );
    }

    #[test]
    fn bitstream_and_rice_round_trip_edges() {
        let mut buf = Vec::new();
        let unsigned = [
            0u64,
            1,
            2,
            7,
            8,
            15,
            16,
            63,
            64,
            1000,
            1_000_000,
            u64::from(u32::MAX),
            u64::MAX - 1,
            u64::MAX,
        ];
        let signed = [
            0i64,
            1,
            -1,
            2,
            -2,
            7,
            -8,
            63,
            -64,
            10_000,
            -10_000,
            i64::MIN,
            i64::MAX,
        ];
        {
            let mut bw = BitWriter::new(&mut buf);
            bw.put_bit(true);
            bw.put_bits(0b10101, 5);
            for k in [0u32, 1, 2, 3] {
                for &v in &unsigned {
                    bw.put_rice_unsigned(v, k);
                }
                for &v in &signed {
                    bw.put_rice_signed(v, k);
                }
            }
            bw.put_text("hello");
            bw.put_varint(123_456);
            bw.finish();
        }
        let mut br = BitReader::new(&buf);
        assert!(br.read_bit().unwrap());
        assert_eq!(br.read_bits(5).unwrap(), 0b10101);
        for k in [0u32, 1, 2, 3] {
            for &v in &unsigned {
                assert_eq!(br.read_rice_unsigned(k).unwrap(), v, "u={v} k={k}");
            }
            for &v in &signed {
                assert_eq!(br.read_rice_signed(k).unwrap(), v, "s={v} k={k}");
            }
        }
        assert_eq!(br.read_text(32).unwrap(), "hello");
        assert_eq!(br.varint().unwrap(), 123_456);
        br.finish().unwrap();
    }

    #[test]
    fn quat_s3_and_angles_round_trip_accurately() {
        for q in [
            Quat4::IDENTITY,
            Quat4 {
                x: 0.5,
                y: -0.5,
                z: 0.5,
                w: -0.5,
            },
            Quat4 {
                x: 0.1,
                y: 0.2,
                z: -0.3,
                w: 0.9273618,
            },
        ] {
            let packed = pack_quat_s3(q);
            let out = unpack_quat_s3(packed).unwrap();
            let dot = (q.x * out.x + q.y * out.y + q.z * out.z + q.w * out.w).abs();
            assert!(dot > 0.99999, "dot={dot}");
        }
        assert_eq!(wrap_angle_delta(1020, 4, 1024), 8);
        assert_eq!(wrap_angle_delta(4, 1020, 1024), -8);
        assert_eq!(add_angle_wrapped(1020, 8, 1024), 4);
    }

    #[test]
    fn compact_signed_align_rest_and_rot_sub_round_trip() {
        let mut buf = Vec::new();
        let vals = [i64::MIN, -100_000, -9, -8, -1, 0, 1, 7, 8, 100_000, i64::MAX];
        {
            let mut bw = BitWriter::new(&mut buf);
            bw.put_bits(0b101, 3);
            for &v in &vals {
                bw.put_compact_signed(v);
            }
            bw.finish();
        }
        buf.extend_from_slice(&[0xaa, 0xbb]);
        let mut br = BitReader::new(&buf);
        assert_eq!(br.read_bits(3).unwrap(), 0b101);
        for &v in &vals {
            assert_eq!(br.read_compact_signed().unwrap(), v);
        }
        assert_eq!(br.align_rest().unwrap(), &[0xaa, 0xbb]);

        // Non-zero padding bits in a partial byte before the tail are rejected.
        let bad = [0b1000_0101u8, 0xaa];
        let mut br = BitReader::new(&bad);
        assert_eq!(br.read_bits(3).unwrap(), 0b101);
        assert!(br.align_rest().is_err());

        // Quarter-unit rotation motion packs and unpacks signed axes with 0 == still.
        assert_eq!(pack_rot_sub([0; 3], [0; 3]), 0);
        let word = pack_rot_sub([-1200, 0, 950], [-2, 0, 2]);
        assert_eq!(unpack_rot_sub(word), ([-1200, 0, 950], [-2, 0, 2]));

        // Chart re-projection preserves the represented orientation across largest components.
        let q = Quat4 {
            x: 0.706,
            y: 0.708,
            z: 0.02,
            w: -0.01,
        };
        let packed = pack_quat_s3_scaled(q, FRAG_QUAT_S3_SCALE);
        let (k0, a0, b0, c0) = unpack_quat_s3_parts_scaled(packed, FRAG_QUAT_S3_SCALE).unwrap();
        let k1 = (k0 + 1) % 4;
        let (pa, pb, pc) = project_quat_s3_scaled(k0, a0, b0, c0, k1, FRAG_QUAT_S3_SCALE);
        let reproj =
            unpack_quat_s3_scaled(pack_quat_s3_parts(k1, pa, pb, pc), FRAG_QUAT_S3_SCALE).unwrap();
        let orig = unpack_quat_s3_scaled(packed, FRAG_QUAT_S3_SCALE).unwrap();
        let dot =
            (orig.x * reproj.x + orig.y * reproj.y + orig.z * reproj.z + orig.w * reproj.w).abs();
        assert!(dot > 0.999, "re-projected chart dot={dot}");
    }
}
