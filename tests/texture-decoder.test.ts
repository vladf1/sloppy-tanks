import assert from "node:assert/strict";
import { resolveObjectURL } from "node:buffer";
import { readFileSync } from "node:fs";
import { test } from "bun:test";

// Exercise the exact JS wasm-bindgen ships, with one isolated pool per case.
const rust = readFileSync(new URL("../crates/render/src/gpu/textures.rs", import.meta.url), "utf8");
const source = rust
  .match(/inline_js = r#"([\s\S]*?)"#\)\]/)![1]
  .replaceAll("export function", "function");
const nextTurn = () => new Promise<void>((resolve) => setImmediate(resolve));

function page(block?: "constructor" | "postMessage") {
  const files: string[] = [];
  const calls: unknown[][] = [];
  const warnings: unknown[][] = [];
  const workers: Decoder[] = [];
  const file = new Blob(["atlas"]);
  let attempts = 0;
  class Decoder {
    onmessage?: (event: { data: object }) => void;
    onerror?: (event: Event) => void;
    onmessageerror?: (event: Event) => void;
    requests: { id: number }[] = [];
    stopped = false;
    constructor(readonly url: string) {
      attempts++;
      if (block === "constructor") throw new Error("Workers blocked");
      workers.push(this);
    }
    postMessage(request: { id: number }) {
      if (block === "postMessage") throw new Error("Cannot send");
      this.requests.push(request);
    }
    terminate() {
      this.stopped = true;
    }
    answer() {
      for (const { id } of this.requests.splice(0)) {
        this.onmessage?.({ data: { id, bitmap: "worker" } });
      }
    }
  }
  const fetch = async (url: string) => {
    files.push(url);
    return {
      ok: !url.endsWith("missing"),
      status: 404,
      statusText: "missing",
      blob: async () => file,
    };
  };
  const bitmap = async (...args: unknown[]) => {
    calls.push(args);
    return "main";
  };
  const load = new Function(
    "document",
    "Worker",
    "fetch",
    "createImageBitmap",
    "console",
    source + "\nreturn {prefetchTexture, discardTexture, textureBitmap};",
  );
  const { prefetchTexture, discardTexture, textureBitmap } = load(
    { baseURI: "https://game.invalid/" },
    Decoder,
    fetch,
    bitmap,
    { warn: (...args: unknown[]) => warnings.push(args) },
  ) as {
    prefetchTexture(path: string, uses: number): void;
    discardTexture(path: string): void;
    textureBitmap(path: string, flip: boolean, crop?: number[]): Promise<string>;
  };
  return {
    prefetchTexture,
    discardTexture,
    textureBitmap,
    workers,
    warnings,
    calls,
    files,
    file,
    attempts: () => attempts,
  };
}

test("abandoning an arena releases its unused files but keeps a shared atlas for the next", async () => {
  const p = page("constructor");
  p.prefetchTexture("houses", 1);
  p.prefetchTexture("atlas", 2);
  p.prefetchTexture("atlas", 1);
  p.discardTexture("houses");
  p.discardTexture("atlas");
  p.discardTexture("atlas");
  await p.textureBitmap("atlas", false, [0, 0, 256, 256]);
  assert.equal(p.files.length, 2, "the remaining crop shares the first download");

  p.prefetchTexture("houses", 1);
  p.prefetchTexture("atlas", 1);
  assert.deepEqual(p.files.slice(2), ["https://game.invalid/houses", "https://game.invalid/atlas"]);
});

test("a room can reserve in-flight textures before the departing renderer releases them", async () => {
  const p = page("constructor");
  p.prefetchTexture("atlas", 2);
  p.prefetchTexture("tree", 1);
  p.prefetchTexture("atlas", 1);
  p.discardTexture("tree");
  p.discardTexture("atlas");
  p.discardTexture("atlas");

  await p.textureBitmap("atlas", false, [256, 0, 256, 256]);
  assert.deepEqual(p.files, ["https://game.invalid/atlas", "https://game.invalid/tree"]);
  p.prefetchTexture("atlas", 1);
  assert.equal(p.files.length, 3, "the room released the last reservation when it decoded");
});

// An abandoned promise must fail immediately without waiting for a test timeout.
async function settled<T>(promise: Promise<T>) {
  return Promise.race([
    promise,
    nextTurn().then(() => assert.fail("decoder left a pending texture")),
  ]);
}

test("a healthy decoder uses the same crop and reports a bad file without retrying", async () => {
  const p = page();
  p.prefetchTexture("atlas", 1);
  const first = p.textureBitmap("atlas", true, [256, 0, 256, 256]);
  await nextTurn();
  const worker = p.workers[0];
  const script = await resolveObjectURL(worker.url)!.text();
  const start = new Function(
    "fetch",
    "createImageBitmap",
    "postMessage",
    "let onmessage;\n" + script + "\nreturn onmessage;",
  );
  const decode = start(
    async () => ({ ok: false, status: 404, statusText: "missing" }),
    (...args: unknown[]) => {
      p.calls.push(args);
      return "worker";
    },
    (data: object) => worker.onmessage?.({ data }),
  );
  await decode({ data: worker.requests.shift() });
  assert.equal(await settled(first), "worker");
  assert.deepEqual(p.calls, [
    [
      p.file,
      256,
      0,
      256,
      256,
      {
        premultiplyAlpha: "none",
        colorSpaceConversion: "none",
        imageOrientation: "flipY",
      },
    ],
  ]);
  const missing = assert.rejects(settled(p.textureBitmap("missing", false)), /404/);
  await decode({ data: worker.requests.shift() });
  await missing;
  assert.equal(worker.stopped, false);
  assert.equal(p.calls.length, 1);
});

for (const blocked of ["constructor", "postMessage"] as const) {
  test(`a blocked texture worker ${blocked} keeps the prefetched atlas and crop`, async () => {
    const p = page(blocked);
    p.prefetchTexture("atlas", 2);
    const crop = [512, 0, 256, 256];
    const results = await settled(
      Promise.all([p.textureBitmap("atlas", true, crop), p.textureBitmap("atlas", false)]),
    );
    assert.deepEqual(results, ["main", "main"]);
    const options = { premultiplyAlpha: "none", colorSpaceConversion: "none" };
    assert.deepEqual(p.calls, [
      [p.file, ...crop, { ...options, imageOrientation: "flipY" }],
      [p.file, options],
    ]);
    assert.deepEqual(p.files, ["https://game.invalid/atlas"]);
    assert.equal(p.attempts(), 1);
    assert.equal(p.warnings.length, 1);
    await assert.rejects(settled(p.textureBitmap("missing", false)), /404/);
  });
}

for (const failure of ["onerror", "onmessageerror"] as const) {
  test(`a decoder ${failure} retries just that worker's in-flight textures`, async () => {
    const p = page();
    const all = Array.from({ length: 5 }, (_, i) => p.textureBitmap("tile" + i, false));
    await nextTurn();
    const [broken, ...healthy] = p.workers;
    assert.equal(broken.requests.length, 2);
    const event = Object.assign(new Event(failure), { message: "decode crashed" });
    broken[failure]?.(event);
    broken[failure]?.(event);
    assert.deepEqual(p.warnings, [["Texture decoder worker retired:", "decode crashed"]]);
    for (const worker of healthy) worker.answer();
    assert.deepEqual(await settled(Promise.all(all)), [
      "main",
      "worker",
      "worker",
      "worker",
      "main",
    ]);
    assert.equal(broken.stopped, true);
    assert.equal(p.calls.length, 2);
    const another = p.textureBitmap("last", false);
    await nextTurn();
    for (const worker of healthy) worker.answer();
    assert.equal(await settled(another), "worker");
    assert.equal(p.attempts(), 4);
  });
}
