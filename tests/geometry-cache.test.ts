import { beforeEach, mock, test } from "bun:test";
import assert from "node:assert/strict";
import type { WorkerReply, WorkerRequest } from "../src/geometry-worker.ts";

// The page's IndexedDB reader, standing in for the store the worker and page share.
const stored = new Map<string, ArrayBuffer>();
const pageReads: string[] = [];
const pageWrites: string[] = [];
mock.module("../src/geometry-store.ts", () => ({
  readFile: async (name: string) => {
    pageReads.push(name);
    return stored.get(name)?.slice(0) ?? null;
  },
  writeFile: async (name: string, _version: string, buffer: ArrayBuffer) => {
    pageWrites.push(name);
    stored.set(name, buffer);
  },
}));
const { startGeometryCache } = await import("../src/geometry-cache.ts");

type Answer =
  | { op: "read"; name: string; buffer: ArrayBuffer | null }
  | { op: "write"; name: string; error?: string };

/** A worker the test answers by hand. */
class StubWorker {
  static last: StubWorker | undefined;
  onmessage: ((event: MessageEvent<WorkerReply>) => void) | null = null;
  onerror: ((event: Event) => void) | null = null;
  onmessageerror: ((event: MessageEvent) => void) | null = null;
  requests: WorkerRequest[] = [];
  terminated = false;
  constructor() {
    StubWorker.last = this;
  }
  postMessage(request: WorkerRequest) {
    this.requests.push(request);
  }
  terminate() {
    this.terminated = true;
  }
  /** Answer the last request like `answer`, or an earlier one by its id. */
  reply(answer: Answer, id = this.last(answer)) {
    this.onmessage?.({ data: { ...answer, id } } as MessageEvent<WorkerReply>);
  }
  last({ op, name }: Pick<Answer, "op" | "name">) {
    return this.requests.filter((it) => it.op === op && it.name === name).at(-1)!.id;
  }
}

let memory: Record<string, string> = {};
const settle = () => new Promise((resolve) => setTimeout(resolve, 0));

beforeEach(() => {
  stored.clear();
  pageReads.length = 0;
  pageWrites.length = 0;
  StubWorker.last = undefined;
  memory = {};
  Object.assign(globalThis, {
    location: { search: "" },
    indexedDB: {},
    Worker: StubWorker,
    localStorage: {
      getItem: (key: string) => memory[key] ?? null,
      setItem: (key: string, value: string) => (memory[key] = value),
    },
  });
});

const remembered = () => JSON.parse(memory["sloppy-geometry"] ?? "{}");

test.each(["construct", "send"])(
  "a worker that cannot %s leaves startup reads to the page",
  async (failure) => {
    memory["sloppy-geometry"] = JSON.stringify({ stored: true, theme: "scenery-village" });
    stored.set("vehicles", new ArrayBuffer(8));
    stored.set("scenery-village", new ArrayBuffer(16));
    class FailingWorker extends StubWorker {
      constructor() {
        super();
        if (failure === "construct") throw new Error("no worker");
      }
      override postMessage(request: WorkerRequest) {
        // Vehicles are already waiting when the next send fails.
        if (request.name === "scenery-village") throw new Error("cannot send");
        super.postMessage(request);
      }
    }
    Object.assign(globalThis, { Worker: FailingWorker });
    startGeometryCache();
    const cache = globalThis.sloppyGeometry!;
    await Promise.all([cache.request("vehicles"), cache.request("scenery-village")]);
    assert.equal(cache.take("vehicles")?.byteLength, 8);
    assert.equal(cache.take("scenery-village")?.byteLength, 16);
    await cache.request("scenery-desert");
    assert.deepEqual(pageReads.sort(), ["scenery-desert", "scenery-village", "vehicles"]);
    if (failure === "send") assert.ok(StubWorker.last?.terminated);
  },
);

test("a failed worker settles its requests and the page reads and writes instead", async () => {
  memory["sloppy-geometry"] = JSON.stringify({ stored: true, theme: "scenery-village" });
  stored.set("vehicles", new ArrayBuffer(8));
  stored.set("scenery-village", new ArrayBuffer(16));
  startGeometryCache();
  const cache = globalThis.sloppyGeometry!;
  const worker = StubWorker.last!;
  assert.deepEqual(
    worker.requests.map(({ name }) => name),
    ["vehicles", "scenery-village"],
  );
  cache.write("scenery-desert", "v1", new ArrayBuffer(4));
  cache.flush();
  await settle();
  assert.equal(worker.requests.length, 3);

  worker.onerror?.(new Event("error"));
  await cache.when("vehicles", 1000);
  await cache.when("scenery-village", 1000);
  assert.ok(worker.terminated);
  assert.deepEqual(pageReads, ["vehicles", "scenery-village"]);
  assert.equal(cache.take("vehicles")?.byteLength, 8);
  assert.equal(cache.take("scenery-village")?.byteLength, 16);
  assert.equal(cache.stats["vehicles"]?.["reader"], "page");

  // The write the worker held failed; the next goes through the page.
  await settle();
  assert.equal(cache.pending(), 0);
  cache.write("scenery-forest", "v1", new ArrayBuffer(4));
  cache.flush();
  await settle();
  assert.equal(cache.pending(), 0);
  assert.deepEqual(pageWrites, ["scenery-forest"]);
  assert.equal(worker.requests.length, 3);
});

test("a scenery read that lands after the shell changed theme is not kept", async () => {
  memory["sloppy-geometry"] = JSON.stringify({ stored: true, theme: "scenery-village" });
  startGeometryCache();
  const cache = globalThis.sloppyGeometry!;
  const worker = StubWorker.last!;
  assert.equal(cache.request("scenery-desert") instanceof Promise, true);
  worker.reply({ op: "read", name: "scenery-village", buffer: new ArrayBuffer(16) });
  worker.reply({ op: "read", name: "scenery-desert", buffer: new ArrayBuffer(32) });
  await cache.when("scenery-village", 1000);
  await cache.when("scenery-desert", 1000);
  assert.equal(cache.take("scenery-village"), null);
  assert.equal(cache.take("scenery-desert")?.byteLength, 32);
});

test("asking again for a theme already handed over makes it the remembered one", () => {
  memory["sloppy-geometry"] = JSON.stringify({ stored: false });
  startGeometryCache();
  const cache = globalThis.sloppyGeometry!;
  assert.equal(cache.request("scenery-village"), null);
  assert.equal(cache.request("scenery-desert"), null);
  assert.equal(remembered().theme, "scenery-desert");
  assert.equal(cache.request("scenery-village"), null);
  assert.equal(remembered().theme, "scenery-village");
});

/** A returning visit whose theme is the village, its reads answered by hand. */
function returningVisit(theme = "scenery-village") {
  memory["sloppy-geometry"] = JSON.stringify({ stored: true, theme });
  startGeometryCache();
  const cache = globalThis.sloppyGeometry!;
  const worker = StubWorker.last!;
  const reads = (name: string) =>
    worker.requests.filter((request) => request.op === "read" && request.name === name).length;
  const answer = async (name: string, bytes: number | null) => {
    worker.reply({ op: "read", name, buffer: bytes === null ? null : new ArrayBuffer(bytes) });
    await settle();
  };
  return { cache, worker, reads, answer };
}

test("a file handed over is read again when the shell next asks", async () => {
  const { cache, reads, answer } = returningVisit();
  // One read under way serves every ask.
  assert.equal(cache.request("scenery-village"), cache.request("scenery-village"));
  await answer("scenery-village", 16);
  assert.equal(cache.take("scenery-village")?.byteLength, 16);
  assert.equal(cache.take("scenery-village"), null);
  assert.equal(reads("scenery-village"), 1);

  // A room, then Battle Setup after it.
  for (const round of [2, 3]) {
    assert.ok(cache.request("scenery-village") instanceof Promise);
    assert.ok(cache.request("scenery-village") instanceof Promise);
    await answer("scenery-village", 16);
    assert.equal(cache.take("scenery-village")?.byteLength, 16);
    assert.equal(reads("scenery-village"), round);
  }
});

test("a scenery dropped for another theme's is read again when it is wanted", async () => {
  const { cache, reads, answer } = returningVisit();
  await answer("scenery-village", 16);
  // Dropped unread, and then the other way: its read lands too late.
  cache.request("scenery-desert");
  assert.equal(cache.take("scenery-village"), null);
  assert.ok(cache.request("scenery-village") instanceof Promise);
  await answer("scenery-desert", 32);
  await answer("scenery-village", 16);
  assert.equal(cache.take("scenery-village")?.byteLength, 16);
  assert.ok(cache.request("scenery-desert") instanceof Promise);
  assert.equal(reads("scenery-village"), 2);
  assert.equal(reads("scenery-desert"), 2);
});

test("a file known to be missing is not looked for until it is stored", async () => {
  const { cache, worker, reads, answer } = returningVisit();
  await answer("scenery-village", null);
  assert.equal(cache.request("scenery-village"), null);
  // Another theme and back does not forget it.
  cache.request("scenery-desert");
  await answer("scenery-desert", null);
  assert.equal(cache.request("scenery-village"), null);
  assert.equal(reads("scenery-village"), 1);

  cache.write("scenery-village", "v1", new ArrayBuffer(16));
  cache.flush();
  await settle();
  assert.equal(cache.request("scenery-village"), null, "not while it is being stored");
  worker.reply({ op: "write", name: "scenery-village", error: "QuotaExceededError" });
  await settle();
  assert.equal(cache.request("scenery-village"), null, "nor once that failed");

  cache.write("scenery-village", "v1", new ArrayBuffer(16));
  cache.flush();
  await settle();
  worker.reply({ op: "write", name: "scenery-village" });
  await settle();
  assert.equal(cache.pending(), 0);
  assert.ok(cache.request("scenery-village") instanceof Promise);
  await answer("scenery-village", 16);
  assert.equal(cache.take("scenery-village")?.byteLength, 16);
});

test("a first visit opens no store until it writes, then reads back what it wrote", async () => {
  startGeometryCache();
  const cache = globalThis.sloppyGeometry!;
  assert.equal(cache.request("scenery-village"), null);
  assert.equal(StubWorker.last, undefined);
  cache.write("scenery-village", "v1", new ArrayBuffer(16));
  cache.flush();
  await settle();
  const worker = StubWorker.last!;
  worker.reply({ op: "write", name: "scenery-village" });
  await settle();
  assert.ok(cache.request("scenery-village") instanceof Promise);
  worker.reply({ op: "read", name: "scenery-village", buffer: new ArrayBuffer(16) });
  await settle();
  assert.equal(cache.take("scenery-village")?.byteLength, 16);
});

test("a read that ends after its file was replaced answers no newer read", async () => {
  const { cache, worker, answer } = returningVisit();
  const late = worker.last({ op: "read", name: "scenery-village" });
  // The shell waited too long for the read and built the scenery instead.
  cache.write("scenery-village", "v2", new ArrayBuffer(24));
  cache.flush();
  await settle();
  worker.reply({ op: "write", name: "scenery-village" });
  await settle();
  assert.ok(cache.request("scenery-village") instanceof Promise);
  worker.reply({ op: "read", name: "scenery-village", buffer: new ArrayBuffer(16) }, late);
  await settle();
  assert.equal(cache.take("scenery-village"), null, "the old bytes are not handed over");
  await answer("scenery-village", 24);
  assert.equal(cache.take("scenery-village")?.byteLength, 24);
});

test("a read that never ends holds up no store, of its file or another", async () => {
  const { cache, worker } = returningVisit();
  for (const name of ["village", "desert", "village", "desert"].map((it) => `scenery-${it}`)) {
    cache.write(name, "v2", new ArrayBuffer(24));
    cache.flush();
    await settle();
    worker.reply({ op: "write", name });
    await settle();
    assert.equal(cache.pending(), 0, "its buffer is let go");
  }
  assert.equal(worker.requests.filter(({ op }) => op === "write").length, 4);
});

test("a read its file's replacement overtook is forgotten", async () => {
  const { cache, worker } = returningVisit();
  const late = worker.last({ op: "read", name: "scenery-village" });
  cache.write("scenery-village", "v2", new ArrayBuffer(24));
  cache.flush();
  await settle();
  worker.reply({ op: "read", name: "scenery-village", buffer: new ArrayBuffer(16) }, late);
  await settle();
  assert.equal(cache.stats["scenery-village"]?.arrivedMs, undefined, "nothing waits for it");
});

test("showing a scenery the shell still has reads nothing but is remembered", async () => {
  const { cache, reads, answer } = returningVisit();
  await answer("scenery-village", 16);
  cache.take("scenery-village");
  cache.request("scenery-desert");
  await answer("scenery-desert", 32);
  cache.take("scenery-desert");
  cache.prefer("scenery-village");
  assert.equal(remembered().theme, "scenery-village");
  assert.equal(reads("scenery-village"), 1);
});

test("only the first read of a visit times the reader", async () => {
  const { cache, answer } = returningVisit();
  await answer("vehicles", 8);
  const { reads } = remembered();
  assert.ok(reads.worker >= 0);
  await answer("scenery-village", 16);
  cache.take("scenery-village");
  cache.request("scenery-village");
  await settle();
  await answer("scenery-village", 16);
  assert.deepEqual(remembered().reads, reads);
});
