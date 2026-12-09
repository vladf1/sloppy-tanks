// Records the Roblox port's cottage at (-45, -39) on Pine Village taking rockets, from
// where the web game's camera sits over a tank at (-42, -30) (zoom 34, 43 degree
// vertical field of view), to pair with web-record.mjs. Start a Village play test
// first (playtest.ts Village); the cottage must still stand (bots shell houses).
//
//   bun roblox/tools/video/studio-record.ts <outDir> [rockets=3] [seconds=12] [--screen]
//
// By default it captures through Studio's MCP `screen_capture`, which gives about 1.5
// frames a second: enough to check a pose, far too few to judge motion (a whole house
// that vanished for half a second fell between two captures). `--screen` records
// Studio's window with macOS's `screencapture -v` at the display's rate instead, then
// splits the movie into frames (movframes.swift); it needs the display awake and Screen
// Recording permission for the app running this (System Settings, Privacy & Security,
// Screen & System Audio Recording). Either way Studio draws nothing while the display
// sleeps. Writes frames, frames.txt ("<epoch seconds> <file>") and meta.json
// ({ struck }: the epoch of the first hit) into <outDir>.

import { spawn, spawnSync } from "node:child_process";
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { StudioClient } from "../studio.ts";

const args = process.argv.slice(2);
const screen = args.includes("--screen");
const [out, rocketsArg, secondsArg] = args.filter((arg) => !arg.startsWith("--"));
if (!out) {
  console.error("usage: studio-record.ts <outDir> [rockets] [seconds] [--screen]");
  process.exit(2);
}
const rockets = Number(rocketsArg ?? 3);
const seconds = Number(secondsArg ?? 12);
const LEAD_SECONDS = 1.5;
const CAPTURE_TIMEOUT_MS = 5000;
const here = import.meta.dir;
mkdirSync(out, { recursive: true });
const deadline = setTimeout(() => {
  console.error("FAILED: no recording within 3 minutes");
  process.exit(3);
}, 180_000);

// Holds the camera after the game's own (Camera.luau's overhead offset, zoom × (0, 0.93,
// 0.72) m from a point 0.7 m over the tank).
const camera = `
local RunService = game:GetService("RunService")
local camera = workspace.CurrentCamera
local M = 3
local focus = Vector3.new(-42 * M, 0.7 * M, -30 * M)
local eye = focus + Vector3.new(0, 34 * 0.93, 34 * 0.72) * M
RunService:UnbindFromRenderStep("recordcam")
RunService:BindToRenderStep("recordcam", Enum.RenderPriority.Last.Value + 10, function()
	camera.FieldOfViewMode = Enum.FieldOfViewMode.Vertical
	camera.FieldOfView = 43
	camera.CFrame = CFrame.lookAt(eye, focus)
end)
return "camera held"
`;
// DebugHook's strike: rockets at the cottage's front wall (+z faces the camera).
const strike = `
local kind = game.ServerStorage.SloppyDebug:Invoke("strike", -45, -39, ${rockets}, 1.18, 0, 1.0, 3.2, "Rocket")
return tostring(kind)
`;

const textOf = (result: any): string =>
  (result?.content ?? []).map((part: any) => part.text ?? "").join(" ");
const client = new StudioClient();
await client.start();
console.log(textOf(await client.call("execute_luau", { code: camera, datamodel_type: "Client" })));
await new Promise((resolve) => setTimeout(resolve, 1000));

async function fire(): Promise<number> {
  const at = Date.now() / 1000;
  const kind = textOf(await client.call("execute_luau", { code: strike, datamodel_type: "Server" }));
  if (!kind.includes("House")) console.warn(`struck ${kind}, not the cottage: is it still standing?`);
  return at;
}

let struck: number;
if (screen) {
  const listing = spawnSync("swift", [join(here, "windows.swift"), "roblox studio"], {
    encoding: "utf8",
  });
  const windows = listing.stdout
    .split("\n")
    .filter(Boolean)
    .map((line) => JSON.parse(line))
    .filter((window) => window.onscreen && window.layer === 0)
    .sort((a, b) => b.w * b.h - a.w * a.h);
  if (!windows.length) throw new Error("no Studio window on screen");
  const window = windows[0];
  const movie = join(out, "studio.mov");
  const started = Date.now() / 1000;
  const recorder = spawn(
    "screencapture",
    ["-v", "-x", "-k", `-V${seconds}`, `-R${window.x},${window.y},${window.w},${window.h}`, movie],
    { stdio: "inherit" },
  );
  await new Promise((resolve) => setTimeout(resolve, LEAD_SECONDS * 1000));
  struck = await fire();
  const code = await new Promise((resolve) => recorder.on("exit", resolve));
  if (code !== 0) throw new Error(`screencapture exited ${code}: Screen Recording permission?`);
  const split = spawnSync("swift", [join(here, "movframes.swift"), movie, String(started), "60", out], {
    encoding: "utf8",
  });
  console.log(split.stdout.trim(), split.stderr.trim());
} else {
  const frames: string[] = [];
  let n = 0;
  const capture = async () => {
    const at = Date.now() / 1000;
    // A capture never returns while the display sleeps.
    const result: any = await Promise.race([
      client.call("screen_capture", { capture_id: `Record_${Date.now()}_${n}` }),
      new Promise((resolve) => setTimeout(resolve, CAPTURE_TIMEOUT_MS)),
    ]);
    if (!result) {
      console.error("FAILED: a capture took too long: is the display asleep?");
      process.exit(1);
    }
    const image = (result?.content ?? []).find((part: any) => part.type === "image");
    if (!image) return;
    const name = `f${String(n++).padStart(5, "0")}.png`;
    writeFileSync(join(out, name), Buffer.from(image.data, "base64"));
    // The request's midpoint is the best guess at when the frame was taken.
    frames.push(`${(at + Date.now() / 1000) / 2} ${name}`);
  };
  const t0 = Date.now() / 1000;
  while (Date.now() / 1000 - t0 < LEAD_SECONDS) await capture();
  struck = await fire();
  while (Date.now() / 1000 - t0 < seconds) await capture();
  if (!frames.length) throw new Error("no captures: is the display asleep?");
  writeFileSync(join(out, "frames.txt"), frames.join("\n") + "\n");
  console.log(`frames ${frames.length} (${(frames.length / seconds).toFixed(1)} a second)`);
}
writeFileSync(join(out, "meta.json"), JSON.stringify({ struck }));
console.log(`first hit at ${struck.toFixed(3)}`);
clearTimeout(deadline);
client.close();
process.exit(0);
