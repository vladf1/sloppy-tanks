// Runs commands side by side so that all of them, and everything they started, can be
// stopped together. Killing Cargo alone leaves its compilers and linkers running, so on
// macOS and Linux each command leads a process group of its own, which is stopped whole.
// A terminal's Ctrl-C reaches only the script's own group: a script that uses this passes
// the signals on by calling `stop`.
import { spawn, spawnSync } from "node:child_process";

const windows = process.platform === "win32";
/** How long stopped commands may take to end before they are killed. */
const STOP_PATIENCE_MS = 5000;
const POLL_MS = 20;

/** Send `signal` (0 only asks) to the group `pid` leads; whether any of it is left. macOS
 * answers EPERM, not ESRCH, while the last of a group are exiting. */
function signalGroup(pid, signal) {
  try {
    process.kill(-pid, signal);
    return true;
  } catch (error) {
    return error.code !== "ESRCH";
  }
}

/** Commands spawned with `options`: `run` one, or `stop` all of them. */
export function commandGroup(options) {
  const running = new Set();
  let stopped = false;

  /** Run `command`; rejects unless it succeeds, or if the commands were stopped. */
  function run(command, args) {
    return new Promise((resolve, reject) => {
      if (stopped) throw new Error(`${command} not started: the commands were stopped`);
      const child = spawn(command, args, { ...options, detached: !windows });
      if (child.pid !== undefined) running.add(child.pid);
      child.on("error", reject);
      child.on("exit", (status, signal) => {
        // A command that failed may leave some of what it started for `stop` to end.
        if (status !== 0) return reject(new Error(`${command} exited with ${status ?? signal}`));
        running.delete(child.pid);
        resolve();
      });
    });
  }

  /** Stop every running command with all it started, and wait until they are gone. */
  async function stop() {
    stopped = true;
    if (windows) {
      for (const pid of running) spawnSync("taskkill", ["/pid", String(pid), "/t", "/f"]);
      return;
    }
    for (const pid of running) signalGroup(pid, "SIGTERM");
    const deadline = Date.now() + STOP_PATIENCE_MS;
    while ([...running].some((pid) => signalGroup(pid, 0))) {
      if (Date.now() > deadline) {
        for (const pid of running) signalGroup(pid, "SIGKILL");
        return;
      }
      await new Promise((resolve) => setTimeout(resolve, POLL_MS));
    }
  }

  return { run, stop };
}
