// Records the Roblox port's cottage at (-45, -39) on Pine Village taking rockets from a
// tank parked at (-42, -30) as web-record.mjs parks its own (DebugHook's `shoot`), from
// where the web game's camera sits over that tank (zoom 34, 43 degree vertical field of
// view), to pair with web-record.mjs. Start a Village play test
// first (playtest.ts Village); the cottage must still stand (bots shell houses, and a
// recording's rockets level it, so restart the play test between takes).
//
//   bun roblox/tools/video/studio-record.ts <outDir> [rockets=4] [seconds=12]
//     [--shooter x,z] [--target x,z] [--weapon Rocket] [--gap 1.18] [--calm]
//
// The flags film another scene: the shooter's place and its target (metres), the
// weapon it fires (DebugHook's weapon names) and the seconds between rounds; --calm holds
// the bots still for the take (DebugHook's `calm`). A timber wall on Pine Village, as
// web-record.mjs films it with `--place -2,-6,180 --weapon 1 --gap 1500 --calm`:
// `--shooter -2,-6 --target -2,-13 --weapon Standard --gap 1.5 --calm`.
//
// It records through Studio's MCP `video_capture`, which encodes the play test's own
// frames: 30 a second with Studio in front, 15 behind other windows (Studio slows its
// play test there), whatever covers the window. Studio's `screen_capture` gives about
// 1.5 frames a second, too few to judge motion (a house that vanished for half a second
// fell between two captures), and macOS's `screencapture -v` records the screen, so it
// records whatever window is in front of Studio. The screen GUIs are hidden for the
// take, as Battle Setup and the HUD draw into the video. Writes the video, its frames
// (frames.txt: "<epoch seconds> <file>", movframes.swift) and meta.json ({ struck: the
// epoch the first rocket lands }) into <outDir>.

import { spawnSync } from "node:child_process";
import { copyFileSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { StudioClient } from "../studio.ts";

const args = process.argv.slice(2);
const flags = new Map<string, string>();
const positional: string[] = [];
for (let i = 0; i < args.length; i++) {
  if (args[i] === "--calm") flags.set("calm", "on");
  else if (args[i].startsWith("--")) flags.set(args[i].slice(2), args[++i]);
  else positional.push(args[i]);
}
const [out, rocketsArg, secondsArg] = positional;
if (!out) {
  console.error(
    "usage: studio-record.ts <outDir> [rounds] [seconds] [--shooter x,z] [--target x,z] [--weapon kind] [--gap s]",
  );
  process.exit(2);
}
const point = (text: string) => {
  const [x, z] = text.split(",").map(Number);
  return { x, z };
};
const rockets = Number(rocketsArg ?? 4);
const seconds = Number(secondsArg ?? 12);
const LEAD_SECONDS = 1;
const ROCKET_GAP = Number(flags.get("gap") ?? 1.18);
const WEAPON = flags.get("weapon") ?? "Rocket";
// Where web-record.mjs parks its tank and the cottage it shoots (metres); a rocket
// reaches the cottage about FLIGHT_SECONDS after it leaves, as web-record's do.
const SHOOTER = point(flags.get("shooter") ?? "-42,-30");
const COTTAGE = point(flags.get("target") ?? "-45,-39");
const FLIGHT_SECONDS = 0.25;
mkdirSync(out, { recursive: true });
const deadline = setTimeout(() => {
  console.error("FAILED: no recording within 3 minutes");
  process.exit(3);
}, 180_000);

// Holds the camera after the game's own (Camera.luau's overhead offset, zoom × (0, 0.93,
// 0.72) m from a point 0.7 m over the tank), at Studio's highest quality, GUIs hidden.
const prepare = `
pcall(function()
	settings().Rendering.QualityLevel = Enum.QualityLevel.Level21
end)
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
local gui = game:GetService("Players").LocalPlayer:WaitForChild("PlayerGui")
local function hide(item)
	if item:IsA("LayerCollector") then
		item.Enabled = false
	end
end
for _, item in gui:GetChildren() do
	hide(item)
end
gui.ChildAdded:Connect(hide)
return "ready"
`;
// DebugHook's shoot: a tank parked where the web take's sits, its gun on the cottage,
// fires real rockets after a moment of the house standing; then the fall settles until
// the take's end. The tank is placed before the take, so it is in view throughout.
const place = `
game.ServerStorage.SloppyDebug:Invoke("calm", ${flags.has("calm")})
local id = game.ServerStorage.SloppyDebug:Invoke("shoot", ${SHOOTER.x}, ${SHOOTER.z}, ${COTTAGE.x}, ${COTTAGE.z}, 0, 0, "${WEAPON}")
return tostring(id)
`;
const strike = `
task.wait(${LEAD_SECONDS})
local at = DateTime.now().UnixTimestampMillis / 1000
local id = game.ServerStorage.SloppyDebug:Invoke("shoot", ${SHOOTER.x}, ${SHOOTER.z}, ${COTTAGE.x}, ${COTTAGE.z}, ${rockets}, ${ROCKET_GAP}, "${WEAPON}")
task.wait(${Math.max(0, seconds - LEAD_SECONDS)})
return string.format("%s %.3f", tostring(id), at)
`;

const textOf = (result: any): string =>
  (result?.content ?? []).map((part: any) => part.text ?? "").join(" ");
const client = new StudioClient();
await client.start();
const ready = textOf(await client.call("execute_luau", { code: prepare, datamodel_type: "Client" }));
if (!ready.includes("ready")) throw new Error(`could not prepare the client: ${ready}`);
const parked = textOf(await client.call("execute_luau", { code: place, datamodel_type: "Server" }));
if (!/\d/.test(parked)) throw new Error(`could not park the shooter: ${parked}`);
// The parked tank settles on its tracks before the take.
await new Promise((resolve) => setTimeout(resolve, 1500));
const started = textOf(await client.call("video_capture", { is_start: true, datamodel_type: "Client" }));
if (!started.includes("Success")) throw new Error(`could not start recording: ${started}`);
const firedText = textOf(await client.call("execute_luau", { code: strike, datamodel_type: "Server" }));
const stopped = JSON.parse(
  textOf(await client.call("video_capture", { is_start: false, datamodel_type: "Client" })),
);
const [, firedAt] = firedText.trim().split(/\s+/);
const struck = Number(firedAt) + FLIGHT_SECONDS;
if (!Number.isFinite(struck)) throw new Error(`the shooter did not fire: ${firedText}`);

const manifest = JSON.parse(readFileSync(stopped.artifacts.manifest, "utf8"));
const video = join(out, "studio.mp4");
copyFileSync(stopped.artifacts.video, video);
const begun = manifest.creation_timestamp_ms / 1000;
const split = spawnSync(
  "swift",
  // Preserve every frame. Studio's nominal 30 Hz timestamps can be just under
  // 1/30 s apart, so resampling at 30 dropped 94 frames in an eight-second take.
  [join(import.meta.dir, "movframes.swift"), video, String(begun), "0", out],
  { encoding: "utf8" },
);
const framesLine = split.stdout.split("\n").find((line) => line.startsWith("frames"));
writeFileSync(join(out, "meta.json"), JSON.stringify({ struck, manifest }));
console.log(
  `${manifest.video.encoded_frame_count} frames in ${manifest.video.duration_seconds} s ` +
    `(${framesLine ?? "not split"}), first rocket at ${struck.toFixed(3)}, from ${dirname(stopped.artifacts.video)}`,
);
clearTimeout(deadline);
client.close();
process.exit(0);
