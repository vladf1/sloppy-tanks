// Restarts a Studio play test on a chosen map with no clicks, every wait bounded:
//
//   bun roblox/tools/playtest.ts <MapId> [--cockpit] [--no-sync]
//
// Stops any play test, sends the scripts (`studio.ts sync --full`), starts playing, waits
// for the client's world, picks the map through the `Command` remote the vote's map
// cards send (so it works with the display asleep or Studio behind other windows, where
// clicks on GUI coordinates miss), and checks the live camera and player seat. It fails fast, with
// exit code 1, on a script error, on "Place is not open", when Studio stops answering or
// when a deadline passes. Map ids: Layout.order and Layout.extraOrder (Village, Harbor,
// Quarry, Neighborhood, StressTest, Superstress). STUDIO_SLOT and the other studio.ts
// selectors pick the Studio.

import { spawnSync } from "node:child_process";
import { join } from "node:path";
import { StudioClient } from "./studio.ts";

const WORLD_SECONDS = 90;
const MAP_SECONDS = 90;
const POLL_MS = 2500;
const SCRIPT_ERROR =
  /Startup failed during|experienced an error|is not a valid member|Script '.*', Line|attempt to (index|call|perform)/;

const [mapId, ...flags] = process.argv.slice(2);
const view = flags.includes("--cockpit") ? "Cockpit" : "Classic";
if (!mapId) {
  console.error("usage: playtest.ts <MapId> [--cockpit] [--no-sync]");
  process.exit(2);
}

const textOf = (result: any): string =>
  (result?.content ?? []).map((part: any) => part.text ?? "").join("\n");

if (!flags.includes("--no-sync")) {
  const studio = join(import.meta.dir, "studio.ts");
  spawnSync("bun", [studio, "call", "start_stop_play", '{"is_start":false}'], {
    stdio: "ignore",
    timeout: 25000,
  });
  const sync = spawnSync("bun", [studio, "sync", "--full"], { encoding: "utf8", timeout: 300_000 });
  if (sync.status !== 0) {
    console.error("sync failed:", sync.stderr || sync.stdout);
    process.exit(1);
  }
}

const client = new StudioClient();
await client.start();

async function fail(message: string): Promise<never> {
  console.error(`FAILED: ${message}`);
  client.close();
  process.exit(1);
}

// Polls the console until `pattern` shows, failing on errors and at the deadline.
async function waitFor(pattern: string, seconds: number, probe?: string) {
  const end = Date.now() + seconds * 1000;
  while (Date.now() < end) {
    let out: string;
    try {
      out = textOf(await client.call("get_console_output", {}));
    } catch (error) {
      return fail(`Studio did not answer (${(error as Error).message})`);
    }
    if (out.includes("Place is not open")) return fail("no place open in Studio");
    const error = out.split("\n").find((line) => SCRIPT_ERROR.test(line));
    if (error) return fail(`script error: ${error}`);
    if (probe) {
      const result = await client.call("execute_luau", { code: probe, datamodel_type: "Client" });
      if (result?.isError) return fail(textOf(result));
      if (textOf(result).includes(pattern)) return;
    } else if (out.includes(pattern)) return;
    await new Promise((resolve) => setTimeout(resolve, POLL_MS));
  }
  return fail(`no "${pattern}" after ${seconds} s`);
}

await client.call("start_stop_play", { is_start: false });
await client.call("start_stop_play", { is_start: true });
await waitFor("Loading: joined in", WORLD_SECONDS);
const pick = `
local storage = game:GetService("ReplicatedStorage")
local Net = require(storage.Shared.Net)
local match = storage.Match
local deadline = os.clock() + 15
repeat
  local raw = match:GetAttribute("Ballot")
  if raw then
    local ballot = game:GetService("HttpService"):JSONDecode(raw)
    if #ballot.voters == 1 then
      local map = ${JSON.stringify(mapId)}
      if not table.find(ballot.maps, map) then return "not offered" end
      Net.remote("Command"):FireServer({ kind = "vote", id = ballot.id, map = map, view = ${JSON.stringify(view)}, ready = true })
      return "picked"
    end
  end
  task.wait(0.1)
until os.clock() >= deadline
return "no opening ballot"
`;
const picked = await client.call("execute_luau", { code: pick, datamodel_type: "Client" });
if (picked?.isError || !textOf(picked).includes("picked"))
  await fail(`could not pick ${mapId}: ${textOf(picked)}`);
await waitFor(
  "seated",
  MAP_SECONDS,
  `
local match = game.ReplicatedStorage.Match
if match:GetAttribute("Phase") == "playing"
    and match:GetAttribute("MapId") == ${JSON.stringify(mapId)}
    and match:GetAttribute("Camera") == ${JSON.stringify(view)} then
  for _, tank in workspace.Tanks:GetChildren() do
    if tank:GetAttribute("OwnerUserId") == game.Players.LocalPlayer.UserId
        and tank.PrimaryPart and not tank:GetAttribute("Wreck") then return "seated" end
  end
end
return "waiting"
`,
);
console.log(`${mapId} is playing in ${view}`);
client.close();
process.exit(0);
