import { afterEach, beforeEach, test } from "bun:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { type BrotliOptions, brotliCompressSync, brotliDecompressSync } from "node:zlib";
import {
  decodeDelta,
  encodeDelta,
  OLD_VERSIONS,
  writeDeltas,
  writeWhole,
} from "../deploy/site/deltas.mjs";

const PATTERN = "/assets/sloppy-tanks_bg-*.wasm";
const sha256 = (bytes: Uint8Array) => createHash("sha256").update(bytes).digest("hex");

/** Bytes Brotli cannot shrink, the same for a seed. */
const noise = (seed: number, length = 4096) => {
  const blocks = Array.from({ length: length / 32 }, (_, index) =>
    createHash("sha256").update(`${seed} ${index}`).digest(),
  );
  return Buffer.concat(blocks);
};
/** Release `n` of the engine: a body every release shares and a part of its own. */
const engine = (n: number) => Buffer.concat([noise(0), noise(n, 256)]);
const engineName = (n: number) => `sloppy-tanks_bg-release${n}.wasm`;

let folder: string;
beforeEach(() => {
  folder = mkdtempSync(join(tmpdir(), "sloppy-deltas-"));
});
afterEach(() => rmSync(folder, { recursive: true, force: true }));

/** A build directory after precompress.mjs, holding `files` in its assets. */
async function build(name: string, files: Record<string, Buffer>) {
  const directory = join(folder, name);
  mkdirSync(join(directory, "assets"), { recursive: true });
  for (const [file, bytes] of Object.entries(files)) {
    await Bun.write(join(directory, "assets", file), bytes);
    await Bun.write(join(directory, "assets", `${file}.br`), brotliCompressSync(bytes));
  }
  return directory;
}

/** Deploy `directory` over the site that `live` serves (none: nothing answers there). */
async function deploy(directory: string, live?: string, write?: typeof cutOff) {
  const lines: string[] = [];
  const server = Bun.serve({
    port: 0,
    fetch(request) {
      const file = live && Bun.file(join(live, new URL(request.url).pathname));
      if (file && existsSync(file.name!)) {
        return new Response(file, { headers: { "Content-Type": "application/octet-stream" } });
      }
      return new Response("<!doctype html>", { headers: { "Content-Type": "text/html" } });
    },
  });
  const site = String(server.url);
  if (!live) await server.stop(true);
  await writeDeltas(pathToFileURL(directory + "/"), site, {
    log: (line: string) => lines.push(line),
    retryDelay: 0,
    ...(write && { write }),
  });
  await server.stop(true);
  return lines;
}

/** A write that is stopped part of the way through. */
const cutOff = async (path: URL, bytes: Uint8Array): Promise<void> => {
  await Bun.write(path, bytes.subarray(0, 10));
  throw new Error("stopped");
};

const history = (directory: string) =>
  JSON.parse(readFileSync(join(directory, "dictionaries.json"), "utf8"));
const deltas = (directory: string) =>
  readdirSync(join(directory, "assets"))
    .filter((name) => name.endsWith(".dcb"))
    .sort();

test("a delta is the RFC 9842 dcb format and decodes only with its dictionary", async () => {
  const [old, current] = [engine(1), engine(2)];
  const delta = await encodeDelta(current, old);
  assert.equal(delta.subarray(0, 4).toString("hex"), "ff444342");
  assert.equal(delta.subarray(4, 36).toString("hex"), sha256(old));
  // The rest is one Brotli stream with the old file as its raw dictionary, an option
  // that Bun and Node have and their types do not.
  const options = { dictionary: old } as BrotliOptions;
  assert.deepEqual(brotliDecompressSync(delta.subarray(36), options), current);
  assert.ok(delta.length < 600, `${delta.length} bytes for 256 new ones`);

  assert.deepEqual(await decodeDelta(delta, old), current);
  await assert.rejects(decodeDelta(delta, engine(3)), /not dcb for this dictionary/);
  await assert.rejects(decodeDelta(delta.subarray(1), old), /not dcb/);
  await assert.rejects(decodeDelta(delta.subarray(0, delta.length - 40), old));
});

test("each release has a delta from each of the last versions players may have", async () => {
  let live: string | undefined;
  const releases = OLD_VERSIONS + 2;
  for (let n = 1; n <= releases; n++) {
    const next = await build(`release${n}`, { [engineName(n)]: engine(n) });
    await deploy(next, live);
    const older = Array.from({ length: Math.min(n - 1, OLD_VERSIONS) }, (_, back) => n - 1 - back);
    assert.deepEqual(
      deltas(next),
      older.map((old) => `${engineName(n)}.${sha256(engine(old))}.dcb`).sort(),
    );
    for (const old of older) {
      const file = join(next, "assets", `${engineName(n)}.${sha256(engine(old))}.dcb`);
      assert.deepEqual(await decodeDelta(readFileSync(file), engine(old)), engine(n));
    }
    assert.deepEqual(
      history(next)[PATTERN].map((version: { path: string }) => version.path),
      [n, ...older].map((version) => `/assets/${engineName(version)}`),
    );
    live = next;
  }
});

test("a release that leaves a file alone keeps every older version's delta", async () => {
  const first = await build("first", { [engineName(1)]: engine(1) });
  await deploy(first);
  const second = await build("second", { [engineName(2)]: engine(2) });
  await deploy(second, first);
  const same = await build("same", { [engineName(2)]: engine(2) });
  await deploy(same, second);
  assert.deepEqual(deltas(same), deltas(second));
  assert.deepEqual(history(same), history(second));
});

test("a first deploy or an unreachable site releases without deltas", async () => {
  const empty = await build("empty", {});
  for (const live of [empty, undefined]) {
    const next = await build("next", { [engineName(1)]: engine(1) });
    const lines = await deploy(next, live);
    assert.match(lines[0]!, live ? /lists no older versions/ : /could not be read/);
    assert.deepEqual(deltas(next), []);
    assert.deepEqual(history(next)[PATTERN], [
      { path: `/assets/${engineName(1)}`, sha256: sha256(engine(1)) },
    ]);
  }
});

test("an old version that is missing, altered or misnamed is left out", async () => {
  const live = await build("live", { [engineName(1)]: engine(1), [engineName(2)]: engine(2) });
  const listed = (path: string, bytes: Buffer) => ({ path, sha256: sha256(bytes) });
  await Bun.write(
    join(live, "dictionaries.json"),
    JSON.stringify({
      [PATTERN]: [
        listed(`/assets/${engineName(1)}`, engine(1)),
        listed(`/assets/${engineName(2)}`, engine(9)),
        listed(`/assets/${engineName(3)}`, engine(3)),
        listed("/assets/../../outside.wasm", engine(4)),
        { path: `/assets/${engineName(5)}`, sha256: "../../outside" },
        null,
      ],
    }),
  );
  const next = await build("next", { [engineName(6)]: engine(6) });
  await deploy(next, live);
  assert.deepEqual(deltas(next), [`${engineName(6)}.${sha256(engine(1))}.dcb`]);
  assert.deepEqual(
    history(next)[PATTERN].map((version: { path: string }) => version.path),
    [`/assets/${engineName(6)}`, `/assets/${engineName(1)}`],
  );
  assert.deepEqual(readdirSync(folder).sort(), ["live", "next"]);
});

test("a delta that saves little is not published, but its version is kept", async () => {
  const live = await build("live", { [engineName(1)]: noise(1) });
  await deploy(live);
  const next = await build("next", { [engineName(2)]: noise(2) });
  await deploy(next, live);
  assert.deepEqual(deltas(next), []);
  assert.equal(history(next)[PATTERN].length, 2);
});

test("a delta cut off while it is written never gets the name the Worker sends", async () => {
  const file = pathToFileURL(join(folder, "engine.wasm.dcb"));
  await assert.rejects(writeWhole(file, noise(1), cutOff), /stopped/);
  assert.equal(existsSync(file), false);
  await writeWhole(file, noise(1));
  assert.deepEqual(readFileSync(file), noise(1));
  assert.deepEqual(readdirSync(folder), ["engine.wasm.dcb"]);
});

test("an old version's copy cut off while it is written is not published either", async () => {
  const first = await build("first", { [engineName(1)]: engine(1) });
  await deploy(first);
  const second = await build("second", { [engineName(2)]: engine(2) });
  const copy = `${engineName(1)}.br`;
  const lines = await deploy(second, first, async (path, bytes) => {
    if (path.pathname.includes(copy)) await cutOff(path, bytes);
    else await Bun.write(path, bytes);
  });
  assert.match(lines.join("\n"), /stopped/);
  assert.equal(existsSync(join(second, "assets", copy)), false);
  // The next release must not look for it here.
  assert.equal(history(second)[PATTERN].length, 1);
});
