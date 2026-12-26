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
