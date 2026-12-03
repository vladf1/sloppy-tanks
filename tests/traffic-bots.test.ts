import { afterAll, beforeAll, test } from "bun:test";
import assert from "node:assert/strict";
import { spawn, type ChildProcess } from "node:child_process";
import { existsSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { BotPlayer, openSeats, randomRoomCode, type ServerInfo } from "../bots/bot-player";
import { readStateHeader } from "../bots/state-header";

// The traffic bots drive the real multiplayer server: `bun run server:build` (part of
// `bun run check`) builds this binary. CI sets SLOPPY_SERVER_VPS so that is the static
// musl binary its server image ships.
const SERVER_PATH =
  process.env.SLOPPY_SERVER_VPS === "1"
    ? "../target/x86_64-unknown-linux-musl/server/sloppy-server"
    : "../target/server/sloppy-server";
const SERVER = fileURLToPath(new URL(SERVER_PATH, import.meta.url));
const STEP_MS = 50;
/** Inputs each bot must send while driving: about a second at the active rate. */
const MIN_INPUTS = 20;
const DRIVE_TIMEOUT_MS = 20_000;
const START_TIMEOUT_MS = 10_000;
const ROOM_CODE = /^[A-Z2-9]{8}$/;

let server: ChildProcess | undefined;
let base = "";

beforeAll(async () => {
  assert.ok(existsSync(SERVER), `${SERVER} is missing: run bun run server:build first`);
  const child = spawn(SERVER, [], {
    env: { ...process.env, HOST: "127.0.0.1", PORT: "0" },
    stdio: ["ignore", "pipe", "inherit"],
  });
  server = child;
  base = await new Promise<string>((resolve, reject) => {
    let output = "";
    child.once("exit", (code) => reject(new Error(`The server exited with ${code}`)));
    child.stdout!.on("data", (chunk: Buffer) => {
      output += chunk.toString();
      const address = /listening on (\S+)/.exec(output)?.[1];
      if (address) {
        resolve(`127.0.0.1:${address.split(":").at(-1)}`);
      }
    });
  });
});

afterAll(() => {
  server?.kill("SIGTERM");
});

/** A small seeded stream, so each bot's maneuvers repeat between runs. */
function seeded(seed: number): () => number {
  let state = seed >>> 0;
  return () => {
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    return state / 2 ** 32;
  };
}

async function until(
  condition: () => boolean,
  what: string,
  timeoutMs = START_TIMEOUT_MS,
): Promise<void> {
  const deadline = performance.now() + timeoutMs;
  while (!condition()) {
    assert.ok(performance.now() < deadline, `Timed out waiting for ${what}`);
    await new Promise((resolve) => setTimeout(resolve, STEP_MS));
  }
}

test(
  "traffic bots create a room on the Rust server, drive with accepted input and stay connected",
  async () => {
    const health = (await (await fetch(`http://${base}/health`)).json()) as Record<string, unknown>;
    const info: ServerInfo = {
      version: Number(health.protocol),
      contentVersion: String(health.contentVersion),
    };
    const room = randomRoomCode();
    const bots = ["a", "b", "c"].map((id, index) => {
      const bot = new BotPlayer("bot-" + id, seeded(index + 7));
      return {
        bot,
        closed: undefined as number | undefined,
        /** The newest input sequence the server applied, and the most it ever did. */
        ack: 0,
        acked: 0,
        socket: undefined as WebSocket | undefined,
      };
    });
    for (const [index, seat] of bots.entries()) {
      const socket = new WebSocket(`ws://${base}/room/${room}`);
      socket.binaryType = "arraybuffer";
      seat.socket = socket;
      socket.addEventListener("message", ({ data }: MessageEvent<string | ArrayBuffer>) => {
        if (typeof data === "string") {
          seat.bot.receive(data, performance.now());
          return;
        }
        const header = readStateHeader(new Uint8Array(data));
        if (header.type === "full") {
          seat.ack = 0;
        } else if (header.type === "seat") {
          seat.ack += header.ackChange;
          seat.acked = Math.max(seat.acked, seat.ack);
        }
        seat.bot.receive(data, performance.now());
      });
      socket.addEventListener("close", ({ code }) => {
        seat.closed = code;
        seat.bot.disconnected();
      });
      await new Promise((resolve, reject) => {
        socket.addEventListener("open", resolve, { once: true });
        socket.addEventListener("error", reject, { once: true });
      });
      seat.bot.join((text) => socket.send(text), info, performance.now(), index === 0);
      await until(() => seat.bot.phase !== "joining", `bot-${index} to join`);
    }
    assert.equal(bots[0].bot.phase, "playing", "The creating bot starts the first round");

    const timer = setInterval(
      () => bots.forEach(({ bot }) => bot.update(performance.now())),
      STEP_MS,
    );
    // Drive until every bot has sent active-rate input the server acknowledged, or
    // one is dropped; the assertions below say which.
    await until(
      () =>
        bots.some(({ bot, closed }) => closed !== undefined || bot.lastError !== undefined) ||
        bots.every(({ bot, acked }) => bot.stats.inputs > MIN_INPUTS && acked > 0),
      "every bot to drive with acknowledged input",
      DRIVE_TIMEOUT_MS,
    );
    clearInterval(timer);

    for (const { bot, closed, acked } of bots) {
      assert.equal(closed, undefined, "No bot was dropped for stale ticks or invalid messages");
      assert.equal(bot.lastError, undefined);
      assert.equal(bot.phase, "playing");
      assert.ok(
        bot.stats.inputs > MIN_INPUTS,
        `Driving bots send active-rate input (${bot.stats.inputs})`,
      );
      assert.ok(acked > 0, "The server applied the bot's input");
    }
    for (const { bot, socket } of bots) {
      bot.leave();
      socket!.close(1000);
    }
  },
  4 * START_TIMEOUT_MS + DRIVE_TIMEOUT_MS,
);

test("open seat planning fills occupied compatible rooms first and counts pending bots", () => {
  const rooms = [
    { room: "AAAAAAAA", contentVersion: "v1", reserved: 2 },
    { room: "BBBBBBBB", contentVersion: "v1", reserved: 6 },
    { room: "CCCCCCCC", contentVersion: "old", reserved: 1 },
    { room: "DDDDDDDD", contentVersion: "v1", reserved: 8 },
    { room: "EEEEEEEE", contentVersion: "v1", reserved: 3 },
  ];
  assert.deepEqual(openSeats(rooms, "v1", new Map([["BBBBBBBB", 2]]), new Set(["EEEEEEEE"])), [
    { room: "AAAAAAAA", free: 6 },
  ]);
  assert.deepEqual(
    openSeats(rooms, "v1", new Map(), new Set()).map((room) => room.room),
    ["BBBBBBBB", "EEEEEEEE", "AAAAAAAA"],
  );
  assert.match(randomRoomCode(), ROOM_CODE);
});
