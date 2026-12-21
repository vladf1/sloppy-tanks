import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "bun:test";

const html = readFileSync(new URL("../index.html", import.meta.url), "utf8");
const fileLoader = html.match(/const fetchFile = [\s\S]*?\n {6}};/)![0];
const modelLoader = html.match(/const modelTimeoutMs = [\s\S]*?\n {6}};/)![0];
const nextTurn = () => new Promise<void>((resolve) => setImmediate(resolve));

function page() {
  const path = "houses.bin";
  const files: Record<string, Promise<void> | Uint8Array | null> = {};
  const timers = new Map<number, () => void>();
  let nextTimer = 0;
  let signal: AbortSignal | undefined;
  let response: ReadableStreamDefaultController<Uint8Array> | undefined;
  const warnings: string[] = [];
  const fetch = async (_url: string, options: RequestInit) => {
    signal = options.signal!;
    return new Response(
      new ReadableStream({
        start(controller) {
          response = controller;
          signal!.addEventListener("abort", () => controller.error(signal!.reason), { once: true });
        },
      }),
    );
  };
  const start = new Function(
    "globalThis",
    "assets",
    "files",
    "fetch",
    "setTimeout",
    "clearTimeout",
    "console",
    "message",
    `${fileLoader}\n${modelLoader}\nreturn globalThis.sloppyRequestFile;`,
  );
  const request = start(
    {},
    { [path]: "/test-houses.bin" },
    files,
    fetch,
    (callback: () => void) => {
      const id = ++nextTimer;
      timers.set(id, callback);
      return id;
    },
    (id: number) => timers.delete(id),
    { warn: (warning: string) => warnings.push(warning) },
    String,
  ) as (name: string) => void;
  request(path);
  return {
    get file() {
      return files[path];
    },
    get aborted() {
      return signal!.aborted;
    },
    timers,
    warnings,
    chunk: (...bytes: number[]) => response!.enqueue(Uint8Array.from(bytes)),
    finish: () => response!.close(),
  };
}

test("a model download keeps resetting its deadline while bytes arrive", async () => {
  const p = page();
  const complete = p.file;
  for (const byte of [15, 27, 39]) {
    await nextTurn();
    const [deadline] = p.timers.keys();
    p.chunk(byte);
    await nextTurn();
    assert.equal(p.timers.size, 1);
    assert.equal(p.timers.has(deadline), false, "incoming bytes retired the previous deadline");
  }
  p.finish();
  await complete;
  assert.equal(p.aborted, false);
  assert.deepEqual(p.file, Uint8Array.of(15, 27, 39));
  assert.equal(p.timers.size, 0);
  assert.deepEqual(p.warnings, []);
});

test("a stalled model settles so the arena can select its fallback", async () => {
  const p = page();
  const complete = p.file;
  p.chunk(15);
  await nextTurn();
  const [deadline] = p.timers.values();
  deadline();
  await complete;
  assert.equal(p.aborted, true);
  assert.equal(p.file, null);
  assert.match(p.warnings[0], /houses\.bin did not download/);
  assert.equal(p.timers.size, 0);
});
