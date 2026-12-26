import { afterEach, beforeEach, expect, test } from "bun:test";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { takeMachine } from "../scripts/machine-lock.mjs";

let directory = "";
let file = "";
beforeEach(() => {
  directory = mkdtempSync(path.join(tmpdir(), "machine-lock-"));
  file = path.join(directory, "lock.sqlite");
});
afterEach(() => rmSync(directory, { recursive: true, force: true }));

const take = (exclusive: boolean, label: string, waitMinutes = 1) =>
  takeMachine({ exclusive, label, waitMinutes, file, pollMs: 5, log: () => {} });

test("shared work runs together, and a queued timing run goes before later shared work", async () => {
  const order: string[] = [];
  const first = await take(false, "build one");
  const second = await take(false, "build two");
  const timing = take(true, "timing").then((release) => {
    order.push("timing");
    return release;
  });
  const later = take(false, "build three").then((release) => {
    order.push("build three");
    return release;
  });
  first();
  await Bun.sleep(30);
  expect(order).toEqual([]);
  second();
  const releaseTiming = await timing;
  await Bun.sleep(30);
  expect(order).toEqual(["timing"]);
  releaseTiming();
  (await later)();
  expect(order).toEqual(["timing", "build three"]);
});

test("a wait that runs out fails and leaves the queue", async () => {
  const release = await take(true, "timing");
  await expect(take(false, "build", 0)).rejects.toThrow("nothing ran");
  await Bun.sleep(30);
  release();
  (await take(true, "next"))();
});

test("a holder keeps its place for callers in another time zone", async () => {
  const holder = `
    const { takeMachine } = await import(${JSON.stringify(path.resolve("scripts/machine-lock.mjs"))});
    await takeMachine({ exclusive: true, label: "timing", file: ${JSON.stringify(file)} });
    console.log("held");
    setInterval(() => {}, 1000);`;
  const child = spawn(process.execPath, ["-e", holder], {
    stdio: ["ignore", "pipe", "inherit"],
    env: { ...process.env, TZ: "America/Los_Angeles" },
  });
  await once(child.stdout, "data");
  const second = spawn(
    process.execPath,
    ["scripts/machine-lock.mjs", "exclusive", "--wait", "0", "--", "true"],
    {
      stdio: "ignore",
      env: { ...process.env, TZ: "Asia/Tokyo", SLOPPY_MACHINE_LOCK_FILE: file },
    },
  );
  const [code] = await once(second, "exit");
  expect(code).toBe(75);
  child.kill("SIGKILL");
  await once(child, "exit");
  (await take(true, "next", 0))();
});

test("a killed holder blocks nobody", async () => {
  const script = `
    const { takeMachine } = await import(${JSON.stringify(path.resolve("scripts/machine-lock.mjs"))});
    await takeMachine({ exclusive: true, label: "crashes", file: ${JSON.stringify(file)} });
    console.log("held");
    setInterval(() => {}, 1000);`;
  const child = spawn(process.execPath, ["-e", script], { stdio: ["ignore", "pipe", "inherit"] });
  await once(child.stdout, "data");
  await expect(take(true, "too early", 0)).rejects.toThrow("nothing ran");
  child.kill("SIGKILL");
  await once(child, "exit");
  (await take(true, "after the crash"))();
});

test("a cancelled command's own processes end before its place is given back", async () => {
  // The shell dies of the signal at once and would leave its sleep running.
  const wrapper = spawn(
    process.execPath,
    ["scripts/machine-lock.mjs", "shared", "--", "sh", "-c", "sleep 60 & echo $!; wait"],
    {
      stdio: ["ignore", "pipe", "inherit"],
      env: { ...process.env, SLOPPY_MACHINE_LOCK_FILE: file },
    },
  );
  const [output] = await once(wrapper.stdout, "data");
  const sleeper = Number(String(output));
  expect(process.kill(sleeper, 0)).toBe(true);
  wrapper.kill("SIGTERM");
  await once(wrapper, "exit");
  expect(() => process.kill(sleeper, 0)).toThrow();
  (await take(true, "timing", 0))();
});
