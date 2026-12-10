/**
 * The fixed header of a binary room-state message (`crates/core/src/net/replication.rs`):
 * a type byte, then LEB128 varints `roundId tick`, and for a snapshot `firstSeq count`.
 * The frames after it are deltas against the client's own copy of the state, so the bots,
 * which never mirror the scene, read only this far. A seat message after a snapshot
 * starts with a flags byte and, when the acknowledgement changed, its changes as zigzag
 * varints: the input sequence's first, counted from zero again after every baseline.
 */

/** `FULL_MESSAGE`, `SNAPSHOT_MESSAGE` and `SEAT_MESSAGE` in `crates/core/src/net/protocol.rs`. */
const FULL_MESSAGE = 1;
const SNAPSHOT_MESSAGE = 2;
const SEAT_MESSAGE = 3;
/** The seat message's flag for an acknowledgement that changed. */
const SEAT_ACK = 1;
/** Header varints stay safe integers; ten bytes would overflow 64 bits anyway. */
const MAX_VARINT_BYTES = 8;

export type StateHeader =
  | {
      type: "full";
      roundId: number;
      /** The baseline's tick. */
      tick: number;
    }
  | {
      type: "snapshot";
      roundId: number;
      /** The newest frame's tick. */
      tick: number;
      /** How many frames the snapshot carries. */
      frames: number;
    }
  | {
      type: "seat";
      /** How far the newest input sequence the server applied moved since the seat's
       * previous message, or since the baseline. */
      ackChange: number;
    };

/** The header of a binary state message; throws on a truncated or unknown one. */
export function readStateHeader(bytes: Uint8Array): StateHeader {
  let offset = 1;
  const varint = (): number => {
    let value = 0;
    let scale = 1;
    for (let count = 0; count < MAX_VARINT_BYTES; count++) {
      if (offset >= bytes.length) {
        throw new Error("Truncated state header");
      }
      const byte = bytes[offset++];
      value += (byte & 0x7f) * scale;
      if (byte < 0x80) {
        return value;
      }
      scale *= 0x80;
    }
    throw new Error("State header varint too long");
  };
  const kind = bytes[0];
  if (kind === SEAT_MESSAGE) {
    if (offset >= bytes.length) {
      throw new Error("Truncated state header");
    }
    if ((bytes[offset++] & SEAT_ACK) === 0) {
      return { type: "seat", ackChange: 0 };
    }
    const zigzag = varint();
    return { type: "seat", ackChange: zigzag % 2 === 0 ? zigzag / 2 : -(zigzag + 1) / 2 };
  }
  if (kind === FULL_MESSAGE) {
    const roundId = varint();
    const tick = varint();
    return { type: "full", roundId, tick };
  }
  if (kind !== SNAPSHOT_MESSAGE) {
    throw new Error(`Unknown state message ${kind}`);
  }
  if (offset >= bytes.length) {
    throw new Error("Truncated state header");
  }
  const flags = bytes[offset++];
  if ((flags & 0xc0) !== 0) {
    throw new Error("Invalid snapshot header");
  }
  const roundId = (flags & 0x0f) !== 0 ? flags & 0x0f : varint();
  const tick = varint();
  if ((flags & 0x10) !== 0) {
    varint(); // firstSeq - tick
  }
  const frames = (flags & 0x20) !== 0 ? varint() : 1;
  return { type: "snapshot", roundId, tick, frames };
}
