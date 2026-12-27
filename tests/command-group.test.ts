import { afterEach, beforeEach, expect, test } from "bun:test";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { commandGroup } from "../scripts/command-group.mjs";

let directory = "";
beforeEach(() => {
  directory = mkdtempSync(path.join(tmpdir(), "command-group-"));
});
afterEach(() => rmSync(directory, { recursive: true, force: true }));

function isRunning(pid: number) {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

test("a command resolves when it succeeds and rejects when it fails or is missing", async () => {
  const { run } = commandGroup({ stdio: "ignore" });
  await run(process.execPath, ["-e", "process.exit(0)"]);
  await expect(run(process.execPath, ["-e", "process.exit(3)"])).rejects.toThrow("exited with 3");
  await expect(run("no-such-command", [])).rejects.toMatchObject({ code: "ENOENT" });
});

// As Cargo starts a compiler: the shell's child outlives the shell. `end` is how the shell
// goes on; its child's pid is awaited.
async function startCompiler(run: (command: string, args: string[]) => Promise<void>, end: string) {
  const pidFile = path.join(directory, "pid");
  const script = `sleep 60 & echo $! > "$0.new"; mv "$0.new" "$0"; ${end}`;
  const ended = run("sh", ["-c", script, pidFile]).catch((error: Error) => error.message);
  while (!existsSync(pidFile)) await Bun.sleep(5);
  return { compiler: Number(readFileSync(pidFile, "utf8")), ended };
}

const unixTest = test.skipIf(process.platform === "win32");

unixTest("stopping ends what a command started too, and starts nothing more", async () => {
  const { run, stop } = commandGroup({ stdio: "ignore" });
  const { compiler, ended } = await startCompiler(run, "wait");
  expect(isRunning(compiler)).toBe(true);
  await stop();
  expect(isRunning(compiler)).toBe(false);
  expect(await ended).toContain("SIGTERM");
  await expect(run("sh", ["-c", "true"])).rejects.toThrow("not started");
});

unixTest("stopping ends what a failed command left behind", async () => {
  const { run, stop } = commandGroup({ stdio: "ignore" });
  const { compiler, ended } = await startCompiler(run, "exit 1");
  expect(await ended).toContain("exited with 1");
  expect(isRunning(compiler)).toBe(true);
  await stop();
  expect(isRunning(compiler)).toBe(false);
});
