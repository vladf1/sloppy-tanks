// One queue for the whole machine, so timing runs and heavy work (builds, captures, tests)
// started by several agents or worktrees take turns instead of disturbing each other:
//
//   bun scripts/machine-lock.mjs shared -- bun run wasm        # beside other shared work
//   bun scripts/machine-lock.mjs exclusive -- <a timing run>   # alone
//   bun scripts/machine-lock.mjs status                        # who holds it, who waits
//
// `paired-render-benchmark.mjs` takes it exclusively by itself. First come, first served:
// shared work runs together until a timing run queues, which starts once the work ahead of
// it ends and holds back what comes after. A place is one row of a SQLite file, taken
// in a transaction; the rows of processes that ended are dropped at every look, so a
// crashed holder blocks nobody. A wait prints who is ahead, and fails with exit code 75
// after `--wait <minutes>` (45) without running the command.
import { Database } from "bun:sqlite";
import { spawn, spawnSync } from "node:child_process";
import { mkdirSync } from "node:fs";
import { homedir } from "node:os";
import path from "node:path";

const DEFAULT_FILE = path.join(homedir(), ".cache", "sloppy-tanks", "machine-lock.sqlite");
const DEFAULT_WAIT_MINUTES = 45;
const POLL_MS = 1000;
/** Set for a command the lock runs, so a lock it takes itself does not wait for its own. */
const HELD = "SLOPPY_MACHINE_LOCK";
/** sysexits.h's EX_TEMPFAIL: nothing ran, try again later. */
const EXIT_BUSY = 75;
/** How long a cancelled command's processes have to end by themselves. */
const STOP_GRACE_MS = 10_000;
const STOP_POLL_MS = 100;
/** `ps` prints start times in the caller's language and time zone; callers must agree. */
const PS_ENV = { ...process.env, LC_ALL: "C", TZ: "UTC" };

function openQueue(file) {
  mkdirSync(path.dirname(file), { recursive: true });
  const db = new Database(file, { create: true });
  db.run("PRAGMA busy_timeout = 10000");
  db.run(`CREATE TABLE IF NOT EXISTS places (
    id INTEGER PRIMARY KEY AUTOINCREMENT, pid INTEGER, started TEXT, exclusive INTEGER,
    label TEXT, queued INTEGER, held INTEGER)`);
  return db;
}

/** When each of `pids` started, by pid, for those still running: a pid alone may be reused. */
function startTimes(pids) {
  if (pids.length === 0) return new Map();
  const listed = spawnSync("ps", ["-o", "pid=,lstart=", "-p", pids.join(",")], {
    encoding: "utf8",
    env: PS_ENV,
  });
  if (listed.error) throw listed.error;
  return new Map(
    listed.stdout
      .split("\n")
      .map((line) => line.trim().match(/^(\d+)\s+(.+)$/))
      .filter(Boolean)
      .map(([, pid, started]) => [Number(pid), started]),
  );
}

/** Every live place, first come first; drops those whose process ended. */
function livePlaces(db) {
  const places = db.query("SELECT * FROM places ORDER BY id").all();
  const running = startTimes([...new Set(places.map((place) => place.pid))]);
  return places.filter((place) => {
    if (running.get(place.pid) === place.started) return true;
    db.query("DELETE FROM places WHERE id = ?").run(place.id);
    return false;
  });
}

const describe = (place) =>
  `${place.held ? "held" : "waiting"} ${Math.round((Date.now() - (place.held || place.queued)) / 1000)} s, ` +
  `${place.exclusive ? "exclusive" : "shared"}, pid ${place.pid}: ${place.label}`;

/** Wait for a turn; resolves to a function that gives it back. */
export async function takeMachine({
  exclusive,
  label,
  waitMinutes = DEFAULT_WAIT_MINUTES,
  file = DEFAULT_FILE,
  pollMs = POLL_MS,
  log = (line) => console.error(`machine-lock: ${line}`),
}) {
  const db = openQueue(file);
  const started = startTimes([process.pid]).get(process.pid);
  const queued = Date.now();
  const { id } = db
    .query(
      "INSERT INTO places (pid, started, exclusive, label, queued, held) VALUES (?, ?, ?, ?, ?, 0) RETURNING id",
    )
    .get(process.pid, started, exclusive ? 1 : 0, label, queued);
  const release = () => {
    db.query("DELETE FROM places WHERE id = ?").run(id);
    db.close();
  };
  const tryHold = db.transaction(() => {
    const ahead = livePlaces(db).filter((place) => place.id < id);
    const blocking = ahead.filter((place) => exclusive || place.exclusive);
    if (blocking.length === 0) {
      db.query("UPDATE places SET held = ? WHERE id = ?").run(Date.now(), id);
    }
    return blocking;
  });
  let told = "";
  for (;;) {
    const blocking = tryHold.immediate();
    if (blocking.length === 0) break;
    const ahead = blocking.map((place) => `${place.id}${place.held ? "h" : ""}`).join();
    if (ahead !== told) {
      log(
        `${blocking.length} ahead:\n${blocking.map((place) => `  ${describe(place)}`).join("\n")}`,
      );
      told = ahead;
    }
    if (Date.now() - queued > waitMinutes * 60_000) {
      release();
      throw new Error(`still busy after ${waitMinutes} min; nothing ran`);
    }
    await new Promise((resolve) => setTimeout(resolve, pollMs));
  }
  if (told) log(`waited ${Math.round((Date.now() - queued) / 1000)} s`);
  return release;
}

/** Every running process, by pid, with its parent and when it started. */
function runningProcesses() {
  const listed = spawnSync("ps", ["-axo", "pid=,ppid=,stat=,lstart="], {
    encoding: "utf8",
    env: PS_ENV,
  });
  if (listed.error) throw listed.error;
  return new Map(
    listed.stdout
      .split("\n")
      .map((line) => line.trim().match(/^(\d+)\s+(\d+)\s+([^Z\s]\S*)\s+(.+)$/))
      .filter(Boolean)
      .map(([, pid, parent, , started]) => [Number(pid), { parent: Number(parent), started }]),
  );
}

function signalProcess(pid, signal) {
  try {
    process.kill(pid, signal);
  } catch (error) {
    if (error.code !== "ESRCH") throw error;
  }
}

/**
 * Pass `signal` to process `root` and everything it started, and wait until all of them
 * have ended, killing what outlasts the grace. A build script dies of the signal at once
 * while its compilers run on, so the processes are listed before any is signalled.
 */
async function stopTree(root, signal) {
  const stopping = new Map();
  const killAt = Date.now() + STOP_GRACE_MS;
  for (let first = true; ; first = false) {
    const running = runningProcesses();
    for (const [pid, started] of stopping) {
      if (running.get(pid)?.started !== started) stopping.delete(pid);
    }
    const found = first && running.has(root) ? [root] : [];
    for (const [pid, { parent }] of running) {
      if (stopping.has(parent) && !stopping.has(pid)) found.push(pid);
    }
    // The list grows as it is read: each process adds its children.
    for (const pid of found) {
      stopping.set(pid, running.get(pid).started);
      for (const [child, { parent }] of running) {
        if (parent === pid && !stopping.has(child) && !found.includes(child)) found.push(child);
      }
    }
    if (stopping.size === 0) return;
    for (const pid of found) signalProcess(pid, signal);
    if (Date.now() > killAt) for (const pid of stopping.keys()) signalProcess(pid, "SIGKILL");
    await new Promise((resolve) => setTimeout(resolve, STOP_POLL_MS));
  }
}

/** `takeMachine` for a script that measures: nothing to do under a lock its caller holds. */
export async function takeMachineToMeasure(label) {
  if (process.env[HELD] === "exclusive" || process.platform === "win32") return () => {};
  if (process.env[HELD]) throw new Error("a timing run cannot start under a shared machine lock");
  return takeMachine({ exclusive: true, label });
}

async function main() {
  const split = process.argv.indexOf("--");
  const options = process.argv.slice(2, split < 0 ? undefined : split);
  const command = split < 0 ? [] : process.argv.slice(split + 1);
  const file = process.env.SLOPPY_MACHINE_LOCK_FILE ?? DEFAULT_FILE;
  const [mode] = options;
  if (mode === "status") {
    const db = openQueue(file);
    const places = db.transaction(() => livePlaces(db)).immediate();
    console.log(places.length ? places.map(describe).join("\n") : "free");
    return 0;
  }
  const waitAt = options.indexOf("--wait");
  const waitMinutes = waitAt < 0 ? DEFAULT_WAIT_MINUTES : Number(options[waitAt + 1]);
  if (!["shared", "exclusive"].includes(mode) || command.length === 0 || !(waitMinutes >= 0)) {
    console.error(
      "usage: bun scripts/machine-lock.mjs shared|exclusive [--wait minutes] -- command...\n" +
        "       bun scripts/machine-lock.mjs status",
    );
    return 64;
  }
  let release;
  try {
    release = await takeMachine({
      exclusive: mode === "exclusive",
      label: command.join(" ").slice(0, 160),
      waitMinutes,
      file,
    });
  } catch (error) {
    console.error(`machine-lock: ${error.message}`);
    return EXIT_BUSY;
  }
  // A cancelled command gives the lock back once everything it started has ended too. The
  // handlers come first: a signal between the command's start and theirs would end this
  // process alone and leave the command running.
  let child;
  let stopped;
  for (const signal of ["SIGINT", "SIGTERM"]) {
    process.on(signal, () => (stopped ??= stopTree(child.pid, signal)));
  }
  child = spawn(command[0], command.slice(1), {
    stdio: "inherit",
    env: { ...process.env, [HELD]: mode },
  });
  const status = await new Promise((resolve) => {
    child.on("error", (error) => {
      console.error(`machine-lock: ${error.message}`);
      resolve(127);
    });
    child.on("exit", (code, signal) => resolve(signal ? 1 : code));
  });
  await stopped;
  release();
  return status;
}

if (import.meta.main) process.exit(await main());
