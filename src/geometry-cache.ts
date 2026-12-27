// The page's side of the geometry cache (`crates/render/src/presentation/geometry_cache.rs`):
// a returning visitor's shell reads the vehicle models and its theme's scenery from
// IndexedDB (`geometry-store.ts`) instead of building them. The boot script starts it
// before the shell downloads, so the files are read by the time the shell asks.
//
// - Only files this origin stored are read: the vehicles and the last theme's scenery
//   at once, another theme's when the shell asks (`request`). A first visit opens no
//   database until the shell writes.
// - The page keeps no file the shell has taken or no longer wants: a later round of the
//   theme (a room, the way back to Battle Setup) reads it again. Only a file known to
//   be missing is not looked for again, until it is stored.
// - Reads run in a worker that hands the bytes over (`geometry-worker.ts`): a blob the
//   page reads itself arrives only between the shell's long startup tasks. WebKit,
//   though, runs a worker's IndexedDB through the page's main thread, so a reader that
//   was slow on the last visit gives way to the page's own (`chooseReader`).
// - The shell writes once its arena is ready; the store keeps one version's files.
// - `?geometry-cache=off` keeps no cache (for A/B measurements).

import { readFile, writeFile } from "./geometry-store.ts";
import type { WorkerReply, WorkerRequest } from "./geometry-worker.ts";

/** A file the shell asked for: its bytes, its read under way, or null (none to read, or
 * its replacement is not stored yet). A file without a state can be read. */
type FileState = ArrayBuffer | Promise<void> | null;

type Reader = "worker" | "page";

/** What this origin remembers between visits (localStorage). */
interface Memory {
  /** Files were stored here. */
  stored?: boolean;
  /** The scenery file the shell asked for last. */
  theme?: string;
  /** How long each reader's last first read took, request to bytes on the page (ms). */
  reads?: Partial<Record<Reader, number>>;
}

export interface GeometryCache {
  /** Measurements for the checks, by file. */
  stats: Record<string, Record<string, number | string>>;
  /** The shell shows the scenery `name`: the next visit reads it at once. */
  prefer(name: string): void;
  /** Start reading `name` unless it is read or reading; its state. */
  request(name: string): FileState;
  /** The bytes of `name` if they are here, handed over once. */
  take(name: string): ArrayBuffer | null;
  /** Settles once `name` is read (or known absent), or after `ms`. */
  when(name: string, ms: number): Promise<void>;
  /** Keep `buffer` to store as the file `name` of `version`. */
  write(name: string, version: string, buffer: ArrayBuffer): void;
  /** Store what was written: the arena is ready. */
  flush(): void;
  /** Writes not yet stored (checks wait for none). */
  pending(): number;
}

declare global {
  var sloppyGeometry: GeometryCache | undefined;
}

const MEMORY = "sloppy-geometry";
/** A first read slower than this, request to bytes, tries the other reader next visit. */
const SLOW_READ_MS = 100;

function recall(): Memory {
  try {
    return JSON.parse(localStorage.getItem(MEMORY) ?? "{}") as Memory;
  } catch {
    return {};
  }
}

function remember(memory: Memory): void {
  try {
    localStorage.setItem(MEMORY, JSON.stringify(memory));
  } catch {
    // Without storage the next visit reads from the worker again.
  }
}

/** The faster reader of the last visits: the worker, unless it was slow and the page
 * was not (or is not known yet). */
function chooseReader(reads: Memory["reads"] = {}): Reader {
  const { worker, page } = reads;
  if (worker === undefined || worker <= SLOW_READ_MS) return "worker";
  return page === undefined || page < worker ? "page" : "worker";
}

export function startGeometryCache(): void {
  if (new URLSearchParams(location.search).get("geometry-cache") === "off") return;
  if (typeof indexedDB !== "object" || typeof Worker !== "function") return;
  const memory = recall();
  let reader = chooseReader(memory.reads);
  const files = new Map<string, FileState>();
  /** Each file's worker read, by request id, for a write that replaces the file to drop. */
  const reads = new Map<string, number>();
  const stats: GeometryCache["stats"] = {};
  const stat = (name: string) => (stats[name] ??= {});

  let worker: Worker | undefined;
  let lastId = 0;
  const waiting = new Map<number, { resolve: (reply: WorkerReply) => void; reject: () => void }>();
  // A worker that fails (its script did not load, a reply could not be read) answers
  // nothing more: every waiting request fails, and the page reads and writes from now on.
  const workerFailed = () => {
    worker?.terminate();
    reader = "page";
    for (const { reject } of waiting.values()) reject();
    waiting.clear();
  };
  const ask = (request: WorkerRequest, transfer: Transferable[] = []) => {
    const reply = new Promise<WorkerReply>((resolve, reject) =>
      waiting.set(request.id, {
        resolve,
        reject: () => reject(new Error("the cache worker failed")),
      }),
    );
    try {
      if (!worker) {
        worker = new Worker(new URL("./geometry-worker.ts", import.meta.url), { type: "module" });
        worker.onmessage = ({ data }: MessageEvent<WorkerReply>) => {
          // Dropped once answered: the reply holds the file's bytes until the shell takes them.
          const pending = waiting.get(data.id);
          waiting.delete(data.id);
          pending?.resolve(data);
        };
        worker.onerror = workerFailed;
        worker.onmessageerror = workerFailed;
      }
      worker.postMessage(request, transfer);
    } catch {
      workerFailed();
    }
    return reply;
  };

  let firstRead = true;
  const isScenery = (name: string) => name.startsWith("scenery-");
  const prefer = (name: string) => {
    if (!isScenery(name) || memory.theme === name) return;
    memory.theme = name;
    remember(memory);
    // The last theme's file, read for nothing: its bytes go.
    for (const [other, state] of files) {
      if (isScenery(other) && other !== name && state instanceof ArrayBuffer) {
        files.delete(other);
      }
    }
  };
  const request = (name: string): FileState => {
    prefer(name);
    const state = files.get(name);
    if (state !== undefined) return state;
    if (!memory.stored) {
      files.set(name, null);
      return null;
    }
    const started = performance.now();
    const timed = firstRead;
    firstRead = false;
    let via = reader;
    // The timed read stays, however late: its time picks the next visit's reader.
    if (via === "worker" && !timed) reads.set(name, lastId + 1);
    const bytes =
      via === "worker"
        ? ask({ op: "read", id: ++lastId, name }).then(
            (reply) => (reply.op === "read" ? reply.buffer : null),
            () => {
              via = "page";
              return readFile(name);
            },
          )
        : readFile(name);
    const read: Promise<void> = bytes
      .then((buffer) => {
        // A scenery the shell no longer wants (it asked for another theme meanwhile) goes,
        // and so does a file the shell wrote anew meanwhile.
        if (files.get(name) === read) {
          if (buffer && isScenery(name) && memory.theme !== name) files.delete(name);
          else files.set(name, buffer);
        }
        const ms = performance.now() - started;
        Object.assign(stat(name), { reader: via, arrivedMs: ms, bytes: buffer?.byteLength ?? 0 });
        if (timed && buffer) {
          memory.reads = { ...memory.reads, [via]: ms };
          remember(memory);
        }
      })
      .catch(() => {
        if (files.get(name) === read) files.set(name, null);
      });
    files.set(name, read);
    return read;
  };

  let stores = Promise.resolve();
  let unstored = 0;
  const written: [string, string, ArrayBuffer][] = [];
  const store = (name: string, version: string, buffer: ArrayBuffer) => {
    stores = stores
      .then(async () => {
        // An earlier read of the file may still be under way, or never end: its reply
        // counts for nothing now (`request`), so nothing here waits for it.
        const started = performance.now();
        if (reader === "worker") {
          const reply = await ask({ op: "write", id: ++lastId, name, version, buffer }, [buffer]);
          if (reply.op === "write" && reply.error) throw new Error(reply.error);
        } else {
          await writeFile(name, version, buffer);
        }
        stat(name).storeMs = performance.now() - started;
        files.delete(name);
        if (!memory.stored) {
          memory.stored = true;
          remember(memory);
        }
      })
      .catch((error) => console.info(`The geometry cache did not keep ${name}: ${error}`))
      .finally(() => unstored--);
  };

  globalThis.sloppyGeometry = {
    stats,
    prefer,
    request,
    take(name) {
      const state = files.get(name);
      if (!(state instanceof ArrayBuffer)) return null;
      files.delete(name);
      return state;
    },
    when(name, ms) {
      const state = files.get(name);
      if (!(state instanceof Promise)) return Promise.resolve();
      return Promise.race([state, new Promise<void>((resolve) => setTimeout(resolve, ms))]);
    },
    write(name, version, buffer) {
      // What the store holds is missing or of no use until this replaces it.
      files.set(name, null);
      // A read that never ends would otherwise be waited for as long as the page lives.
      const read = reads.get(name);
      if (read !== undefined) waiting.delete(read);
      reads.delete(name);
      written.push([name, version, buffer]);
      unstored++;
    },
    flush() {
      for (const file of written.splice(0)) store(...file);
    },
    pending: () => unstored,
  };
  // The files a returning visit needs first.
  if (memory.stored) {
    request("vehicles");
    if (memory.theme) request(memory.theme);
  }
}
