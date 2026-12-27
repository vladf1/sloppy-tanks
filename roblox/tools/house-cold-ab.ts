// bun roblox/tools/house-cold-ab.ts <first-free-slot> [place.rbxl] [pairs]
// Manually run from the repository root. No timings from this probe run in CI.
import { spawnSync } from "node:child_process";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { SLOTS_DIR, StudioClient, slotLock, slotOf, slotPlace } from "./studio.ts";

const firstSlot = Number(process.argv[2]);
const sourcePlace = resolve(process.argv[3] ?? "roblox/build/SloppyTanks.rbxl");
const pairs = Number(process.argv[4] ?? 5);
if (
  process.platform !== "darwin" ||
  !Number.isSafeInteger(firstSlot) ||
  firstSlot < 2 ||
  !Number.isSafeInteger(pairs) ||
  pairs < 1 ||
  !existsSync(sourcePlace)
) {
  throw new Error("Pass an unused local macOS Studio slot and a built local place.");
}

const output = mkdtempSync("/private/tmp/sloppy-house-ab.");
const slotTool = "roblox/tools/studio-slots.ts";
const fixture = await Bun.file("roblox/tests/house_cold_ab.studio.luau").text();
const joinProbe = await Bun.file("roblox/tests/join_timing.studio.luau").text();
mkdirSync(SLOTS_DIR, { recursive: true });

function run(command: string, args: string[], env = process.env) {
  const result = spawnSync(command, args, { env, encoding: "utf8", timeout: 35_000 });
  if (result.error || result.status !== 0) {
    throw result.error ?? new Error(`${command} ${args[0]} failed: ${result.stderr}`);
  }
  return result.stdout;
}

function readPid(lock: string) {
  return existsSync(lock) ? readFileSync(lock, "utf8").split("\n")[0] : "";
}

async function sample(slot: number, arm: "A" | "B") {
  const place = join(SLOTS_DIR, slotPlace(slot));
  const placeLock = place + ".lock";
  if ([place, placeLock, slotLock(slot)].some(existsSync)) {
    throw new Error(`slot ${slot} has been used. Choose a range of unused local slots.`);
  }
  const directory = mkdtempSync(join(output, `${slot}-${arm}.`));
  const cache = join(directory, "cache");
  mkdirSync(cache);
  copyFileSync(sourcePlace, place);
  const env = { ...process.env, STUDIO_ID: "", STUDIO_NAME: "", STUDIO_SLOT: String(slot) };
  const client = new StudioClient();
  let studioPid = "";
  let selectedId: string | undefined;
  let claimed = false;
  let playing = false;
  let consoleLog = "";
  let attempts = 0;
  type Content = { type: string; text?: string; data?: string };
  const content = async (tool: string, args: Record<string, unknown>): Promise<Content[]> => {
    if (!selectedId) throw new Error("No local Studio selected.");
    const reply = await client.call(tool, { ...args, studio_id: selectedId });
    if (reply.isError) throw new Error(JSON.stringify(reply.content));
    return reply.content;
  };
  const consoleText = async () =>
    (await content("get_console_output", {})).map((entry) => entry.text ?? "").join("\n");
  const edit = (code: string) => content("execute_luau", { datamodel_type: "Edit", code });
  try {
    run("open", [
      "-g",
      "-n",
      "--env",
      `TMPDIR=${cache}/`,
      "-a",
      "/Applications/RobloxStudio.app",
      "--args",
      "-task",
      "EditFile",
      "-localPlaceFile",
      place,
    ]);
    await client.start();
    const launchDeadline = Date.now() + 30_000;
    while (Date.now() < launchDeadline) {
      studioPid = readPid(placeLock);
      const studio = (await client.studios()).find((entry) => slotOf(entry) === slot);
      if (/^\d+$/.test(studioPid) && studio && !studio.persistedToCloud) {
        selectedId = studio.id;
        break;
      }
      await Bun.sleep(400);
    }
    if (!selectedId) {
      throw new Error("Expected an isolated local Studio file.");
    }
    run("bun", [slotTool, "claim", String(slot), `house cold A/B ${slot}`], env);
    claimed = true;
    // The place file already contains the chosen revision. Keep its packaged scripts.
    await edit(`local NO_HOUSES = ${arm === "B"}\n${fixture}`);
    await edit(`
assert(game.PlaceId == 0 and game:GetService("RunService"):IsEdit())
assert(not game.ReplicatedFirst:FindFirstChild("HouseColdProbe"))
local probe = Instance.new("LocalScript")
probe.Name = "HouseColdProbe"
probe.Source = [==[
${joinProbe.replace(
  "firstDraw(tank)\n\t\t\t\treturn",
  `firstDraw(tank)
				task.wait(2.1)
				local pieces, ids = 0, {}
				local function count(bodies)
					for _, part in bodies:GetChildren() do
						if part:IsA("MeshPart") then
							pieces += 1
							local uri = part.MeshContent.Uri
							if uri then ids[uri] = true end
						end
					end
				end
				for _, house in workspace.Arena.Cover:GetChildren() do
					local bodies = house:FindFirstChild("Bodies")
					if bodies then count(bodies) end
				end
				for _, bodies in storage.HouseBodies:GetChildren() do count(bodies) end
				local unique = 0
				for _ in ids do unique += 1 end
				print("HouseCold", pieces, unique)
				return`,
)}
]==]
probe.Parent = game.ReplicatedFirst
return probe.Name`);
    const cacheSize = () => run("du", ["-sk", join(cache, "Roblox", "rbx-storage")]).trim();
    const before = cacheSize();
    await Bun.write(join(directory, "before.txt"), before);
    // Studio creates metadata in this directory. No arena files should be cached yet.
    if (Number(before.split(/\s+/, 1)[0]) > 1024)
      throw new Error("Asset cache was already populated.");
    await content("start_stop_play", { is_start: true });
    playing = true;
    for (const deadline = Date.now() + 95_000; Date.now() < deadline; attempts++) {
      await Bun.sleep(attempts < 30 ? 200 : 650);
      consoleLog = await consoleText();
      if (
        /experienced an error|Script '[^']+', Line|Startup failed|JoinTiming TIMEOUT/.test(
          consoleLog,
        )
      ) {
        throw new Error("Studio reported a launch error.");
      }
      const pieces = consoleLog.match(/HouseCold\s+(\d+)\s+(\d+)/);
      if (pieces && consoleLog.includes("FirstDraw fewest")) {
        if ((Number(pieces[1]) === 0) !== (arm === "B")) {
          throw new Error(`Unexpected prepared body count in ${arm}: ${pieces[1]}`);
        }
        const digest = consoleLog
          .split("\n")
          .filter((line) => /JoinTiming|HouseCold|OpeningAssets:|DrawPending|FirstDraw/.test(line));
        console.log(`${slot} ${arm}\n${digest.join("\n")}`);
        const screenshot = (
          await content("screen_capture", {
            capture_id: `HouseAB_${slot}`,
            datamodel_type: "Client",
          })
        ).find((entry) => entry.type === "image");
        if (screenshot?.data)
          await Bun.write(join(directory, "field.jpg"), Buffer.from(screenshot.data, "base64"));
        await Bun.write(join(directory, "after.txt"), cacheSize());
        return;
      }
    }
    throw new Error("Cold join exceeded the sample deadline.");
  } finally {
    try {
      await Bun.write(join(directory, "studio.log"), consoleLog);
      if (playing) await content("start_stop_play", { is_start: false });
    } finally {
      client.close();
      if (/^\d+$/.test(studioPid) && readPid(placeLock) === studioPid) {
        if (claimed) run("bun", [slotTool, "release", String(slot)], env);
        run("bun", [slotTool, "stop", String(slot)], env);
      }
    }
  }
}

console.log(`Studio logs, captures and cache sizes will be saved in ${output}`);
let failed = false;
for (let pair = 0; pair < pairs; pair++) {
  const order = pair % 2 === 0 ? (["A", "B"] as const) : (["B", "A"] as const);
  for (const [index, arm] of order.entries()) {
    const slot = firstSlot + pair * 2 + index;
    try {
      await sample(slot, arm);
    } catch (error) {
      failed = true;
      console.error(`Slot ${slot} (${arm})`, error);
      if (existsSync(slotLock(slot))) throw error;
    }
  }
}
process.exit(failed ? 1 : 0);
