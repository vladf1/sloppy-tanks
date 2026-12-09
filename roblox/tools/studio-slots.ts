// Studio slots: several Roblox Studios open at once, one per agent, so agents stop queueing
// on one Studio. Slot 1 is the published place (the Studio publishing happens from); slot
// N > 1 is a Studio of its own on a local copy of the place, built from this checkout
// (build/studio-slots/SloppyTanks-slot<N>.rbxl), so no slot ever writes to the cloud place.
//
//   bun roblox/tools/studio-slots.ts start [count]       open slots 2..count+1 that are not open
//   bun roblox/tools/studio-slots.ts claim [slot] [note] take a free slot; prints STUDIO_SLOT=<n>
//   bun roblox/tools/studio-slots.ts release <slot>      give it back
//   bun roblox/tools/studio-slots.ts status              Studios, their memory and CPU, holders
//   bun roblox/tools/studio-slots.ts stop <slot>         quit a slot's Studio (never slot 1)
//
// A claim is a lock directory (build/studio-slots/slot<N>.lock). Each studio.ts command run
// with STUDIO_SLOT touches it, and a claim unused for STALE_MINUTES may be taken over, so a
// holder that died does not keep its slot.

import { execFileSync, spawnSync } from "node:child_process";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { join } from "node:path";
import { SLOTS_DIR, StudioClient, slotLock, slotOf, slotPlace } from "./studio.ts";

const ROOT = join(import.meta.dir, "..");
const STUDIO_APP = "/Applications/RobloxStudio.app";
// Each Studio takes 5-6 GB (its physical footprint in play); four leave a 48 GB Mac room.
const MAX_STUDIOS = Number(process.env.STUDIO_MAX ?? 4);
const STALE_MINUTES = Number(process.env.STUDIO_SLOT_STALE_MINUTES ?? 30);
const OPEN_TIMEOUT_MS = 120_000;
// A Studio with unsaved changes answers TERM with a dialog and stays; a slot keeps nothing.
const QUIT_TIMEOUT_MS = 10_000;

type Process = { pid: number; rssMb: number; cpu: number; slot: number };

// The running Studios, by slot: a local slot file in their arguments, or else slot 1.
function studioProcesses(): Process[] {
  const listed = spawnSync("ps", ["-axo", "pid=,rss=,%cpu=,args="], { encoding: "utf8" });
  return listed.stdout
    .split("\n")
    .map((line) => line.trim().match(/^(\d+)\s+(\d+)\s+([\d.]+)\s+(.*)$/))
    .filter((match) => match && /\/MacOS\/RobloxStudio( |$)/.test(match[4]))
    .map((match) => {
      const [, pid, rss, cpu, args] = match!;
      const slot = args.match(/SloppyTanks-slot(\d+)\.rbxl/)?.[1];
      return {
        pid: Number(pid),
        rssMb: Number(rss) / 1024,
        cpu: Number(cpu),
        slot: Number(slot ?? 1),
      };
    });
}

async function listedSlots(): Promise<Map<number, string>> {
  const client = new StudioClient();
  try {
    await client.start();
    const slots = new Map<number, string>();
    for (const studio of await client.studios()) {
      const slot = slotOf(studio);
      if (slot !== undefined) slots.set(slot, studio.id);
    }
    return slots;
  } finally {
    client.close();
  }
}

type Holder = { note: string; claimedAt: string; idleMinutes: number };

function holder(slot: number): Holder | undefined {
  const lock = slotLock(slot);
  if (!existsSync(lock)) return undefined;
  let note = "";
  let claimedAt = "";
  try {
    ({ note, claimedAt } = JSON.parse(readFileSync(join(lock, "owner.json"), "utf8")));
  } catch {
    // Taken a moment ago, before its owner file was written.
  }
  const idleMinutes = (Date.now() - statSync(lock).mtimeMs) / 60_000;
  return { note, claimedAt, idleMinutes };
}

// Takes `slot`'s lock: mkdir is atomic, and a stale lock is renamed away first, which only
// one of two racing claimers can do.
function takeLock(slot: number, note: string): boolean {
  const lock = slotLock(slot);
  const held = holder(slot);
  if (held) {
    if (held.idleMinutes < STALE_MINUTES) return false;
    try {
      renameSync(lock, `${lock}.stale-${Date.now()}`);
    } catch {
      return false;
    }
    console.error(
      `slot ${slot}: took over a claim idle for ${held.idleMinutes.toFixed(0)} min (${held.note})`,
    );
  }
  try {
    mkdirSync(lock);
  } catch {
    return false;
  }
  const owner = { note, claimedAt: new Date().toISOString() };
  writeFileSync(join(lock, "owner.json"), JSON.stringify(owner));
  return true;
}

async function claim(args: string[]) {
  const wanted = /^\d+$/.test(args[0] ?? "") ? Number(args.shift()) : undefined;
  const note = args.join(" ") || `pid ${process.ppid}`;
  const open = await listedSlots();
  // Only local slots unless asked: slot 1 is the published place, for publishing and
  // for whoever asks for it by number.
  const order = wanted
    ? [wanted]
    : [...open.keys()].filter((slot) => slot > 1).sort((a, b) => a - b);
  for (const slot of order) {
    if (!open.has(slot)) {
      console.error(`slot ${slot} has no open Studio (studio-slots.ts start)`);
      continue;
    }
    if (takeLock(slot, note)) {
      console.log(`STUDIO_SLOT=${slot}`);
      console.error(
        `claimed slot ${slot}: prefix studio.ts commands with STUDIO_SLOT=${slot}, ` +
          `then studio-slots.ts release ${slot}`,
      );
      return;
    }
  }
  console.error("no free slot");
  printStatus(open);
  process.exitCode = 1;
}

function release(args: string[]) {
  const slot = Number(args[0]);
  if (!slot) throw new Error("usage: studio-slots.ts release <slot>");
  rmSync(slotLock(slot), { recursive: true, force: true });
  console.log(`released slot ${slot}`);
}

function printStatus(open: Map<number, string>) {
  const processes = studioProcesses();
  const slots = new Set([...open.keys(), ...processes.map((process) => process.slot)]);
  for (const slot of [...slots].sort((a, b) => a - b)) {
    const running = processes.find((process) => process.slot === slot);
    const held = holder(slot);
    console.log(
      [
        `slot ${slot}`,
        open.has(slot) ? `listed ${open.get(slot)}` : "not listed",
        running
          ? `pid ${running.pid}, ${(running.rssMb / 1024).toFixed(1)} GB, ${running.cpu.toFixed(0)}% CPU`
          : "no process",
        held
          ? `claimed by "${held.note}" at ${held.claimedAt}, idle ${held.idleMinutes.toFixed(0)} min`
          : "free",
      ].join(" | "),
    );
  }
}

async function start(args: string[]) {
  const count = Number(args[0] ?? 1);
  let open = await listedSlots();
  const running = studioProcesses();
  const opening: number[] = [];
  for (let slot = 2; slot < 2 + count; slot++) {
    if (open.has(slot) || running.some((process) => process.slot === slot)) continue;
    if (running.length + opening.length >= MAX_STUDIOS) {
      throw new Error(`${MAX_STUDIOS} Studios already (STUDIO_MAX); not opening slot ${slot}`);
    }
    // A fresh copy of this checkout's place every start: a slot holds nothing worth
    // keeping, and Studio then has no recovery to offer for it.
    mkdirSync(SLOTS_DIR, { recursive: true });
    const place = join(SLOTS_DIR, slotPlace(slot));
    execFileSync("rojo", ["build", "-o", place], { cwd: ROOT, stdio: "inherit" });
    execFileSync("open", [
      "-n",
      "-a",
      STUDIO_APP,
      "--args",
      "-task",
      "EditFile",
      "-localPlaceFile",
      place,
    ]);
    opening.push(slot);
  }
  const started = Date.now();
  while (opening.some((slot) => !open.has(slot))) {
    if (Date.now() - started > OPEN_TIMEOUT_MS) {
      const missing = opening.filter((slot) => !open.has(slot));
      throw new Error(`slots ${missing.join(", ")} not listed after ${OPEN_TIMEOUT_MS / 1000} s`);
    }
    await Bun.sleep(3_000);
    open = await listedSlots();
  }
  if (opening.length > 0) {
    console.log(
      `opened slots ${opening.join(", ")} in ${((Date.now() - started) / 1000).toFixed(0)} s`,
    );
  }
  printStatus(open);
}

async function stop(args: string[]) {
  const slot = Number(args[0]);
  if (!(slot > 1))
    throw new Error("usage: studio-slots.ts stop <slot> (slot 1 is never stopped here)");
  const held = holder(slot);
  if (held && held.idleMinutes < STALE_MINUTES && args[1] !== "--force") {
    throw new Error(`slot ${slot} is claimed by "${held.note}"; release it first or pass --force`);
  }
  const running = studioProcesses().filter((process) => process.slot === slot);
  for (const { pid } of running) process.kill(pid, "SIGTERM");
  const started = Date.now();
  while (studioProcesses().some((process) => process.slot === slot)) {
    if (Date.now() - started > QUIT_TIMEOUT_MS) {
      for (const { pid } of studioProcesses().filter((process) => process.slot === slot)) {
        process.kill(pid, "SIGKILL");
      }
      break;
    }
    await Bun.sleep(1_000);
  }
  rmSync(slotLock(slot), { recursive: true, force: true });
  console.log(`stopped slot ${slot}`);
}

const [command, ...rest] = process.argv.slice(2);
try {
  switch (command) {
    case "start":
      await start(rest);
      break;
    case "claim":
      await claim(rest);
      break;
    case "release":
      release(rest);
      break;
    case "status":
      printStatus(await listedSlots());
      break;
    case "stop":
      await stop(rest);
      break;
    default:
      console.error(
        "usage: studio-slots.ts start [count] | claim [slot] [note] | release <slot> | status | stop <slot>",
      );
      process.exitCode = 2;
  }
} catch (error) {
  console.error((error as Error).message);
  process.exitCode = 1;
}
process.exit(process.exitCode ?? 0);
