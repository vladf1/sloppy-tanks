import { test } from "bun:test";
import { readFileSync } from "node:fs";
import assert from "node:assert/strict";
import { BotPlayer } from "../bots/bot-player";
import { readStateHeader } from "../bots/state-header";

// Hand-built headers (`crates/core/src/net/replication.rs`): type byte, then compact flags
// or LEB128 varints. 300 = 0xac 0x02 and 1000 = 0xe8 0x07 take two bytes each; the bytes
// after the header stand in for the room epoch, scene or frames.
const FULL = Uint8Array.of(1, 0xac, 0x02, 0xe8, 0x07, 5, 9, 2, 0x61, 0x62);
// Snapshot flags 0x30: roundId varint (low nibble 0), seq offset (0x10), frame count (0x20).
const SNAPSHOT = Uint8Array.of(2, 0x30, 0xac, 0x02, 0xe8, 0x07, 0x90, 0x03, 3, 0xff);
// Compact single-frame snapshot: inline round 1, firstSeq == tick, count == 1.
const COMPACT_SNAPSHOT = Uint8Array.of(2, 0x01, 0xe8, 0x07, 0x00);
// A seat message: flags (ack, hull), then zigzag changes; 0x81 0x02 is -129.
const SEAT = Uint8Array.of(3, 3, 0x81, 0x02, 4, 2, 0xff);

test("reads a full baseline's round and tick", () => {
  assert.deepEqual(readStateHeader(FULL), { type: "full", roundId: 300, tick: 1000 });
});

test("reads a snapshot's round, newest tick and frame count", () => {
  assert.deepEqual(readStateHeader(SNAPSHOT), {
    type: "snapshot",
    roundId: 300,
    tick: 1000,
    frames: 3,
  });
  assert.deepEqual(readStateHeader(COMPACT_SNAPSHOT), {
    type: "snapshot",
    roundId: 1,
    tick: 1000,
    frames: 1,
  });
});

test("reads a seat message's acknowledged input change", () => {
  assert.deepEqual(readStateHeader(SEAT), { type: "seat", ackChange: -129 });
  assert.deepEqual(readStateHeader(Uint8Array.of(3, 2, 0xff)), { type: "seat", ackChange: 0 });
  assert.throws(() => readStateHeader(Uint8Array.of(3)), /Truncated/);
});

test("rejects unknown types and truncated headers", () => {
  assert.throws(() => readStateHeader(Uint8Array.of(7, 1, 1)), /Unknown state message/);
  assert.throws(() => readStateHeader(Uint8Array.of(2, 0x01, 0xac)), /Truncated/);
  assert.throws(() => readStateHeader(Uint8Array.of(2, 0x80, 1)), /Invalid snapshot header/);
  assert.throws(() => readStateHeader(new Uint8Array()), /Unknown state message/);
});

test("a bot observes binary ticks of its own round and counts their bytes", () => {
  const bot = new BotPlayer("bot-test", () => 0.5);
  const sent: Record<string, unknown>[] = [];
  const send = (text: string) => sent.push(JSON.parse(text) as Record<string, unknown>);
  bot.join(send, { version: 2, contentVersion: "test" }, 0);
  const lobby = JSON.stringify({ type: "lobby", roundId: 300, phase: "lobby", hostId: "h" });
  bot.receive(lobby, 0);
  bot.receive(SNAPSHOT.slice().buffer, 0);
  bot.receive(SEAT, 0);
  // Another round's baseline at a later tick is ignored.
  const otherRound = Uint8Array.of(1, 7, 0xf4, 0x03);
  bot.receive(otherRound, 0);
  bot.update(2000);
  assert.deepEqual(
    { type: sent.at(-1)?.type, observedTick: sent.at(-1)?.observedTick },
    { type: "ping", observedTick: 1000 },
  );
  assert.equal(bot.stats.messagesIn, 4);
  assert.equal(bot.stats.bytesIn, lobby.length + SNAPSHOT.length + SEAT.length + otherRound.length);
});

test("reads the headers of the Rust host's pinned binary messages", () => {
  // `crates/core/tests/integration/net_golden.rs` writes each binary message's header fields and
  // header bytes from a scripted room, so the bots' reader and the encoder cannot drift.
  const fixture = JSON.parse(
    readFileSync(
      new URL("../crates/core/tests/fixtures/net-golden-binary.json", import.meta.url),
      "utf8",
    ),
  ) as {
    messages: (
      | { type: "full" | "snapshot"; roundId: number; tick: number; header: string }
      | { type: "seat"; ackChange: number; header: string }
    )[];
  };
  for (const type of ["full", "snapshot", "seat"]) {
    assert.ok(fixture.messages.some((message) => message.type === type));
  }
  assert.ok(fixture.messages.some((message) => message.type === "seat" && message.ackChange));
  for (const message of fixture.messages) {
    const header = readStateHeader(Buffer.from(message.header, "hex"));
    if (message.type === "seat") {
      assert.deepEqual(header, { type: "seat", ackChange: message.ackChange });
    } else {
      assert.deepEqual(header, {
        type: message.type,
        roundId: message.roundId,
        tick: message.tick,
        ...(header.type === "snapshot" ? { frames: header.frames } : {}),
      });
    }
  }
});
