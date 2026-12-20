// From the repository root on macOS, with the candidate's mesh exports available:
// bun roblox/tools/house-packed-ab.ts Village 190 control.rbxl candidate.rbxl AB
// Alternate AB and BA in fresh pairs of slots. The same gated place can fill both roles.
// Set BENCH_CAPTURE=0 for gameplay timing without screenshots, BENCH_TRACE=1 for
// handoff diagnostics, BENCH_LATER_SECONDS to move the later strike (default 3.35)
// or BENCH_FIRST_HOUSE and BENCH_LATER_HOUSE to select the targets.
// BENCH_OPENING_TRACE=1 logs ordinary preload and renderer activity.
// BENCH_HYBRID=1 uses the optional hybrid exports (bun roblox/tools/export-levels.ts --house-hybrid).
// BENCH_TIER=low pins the in-game budget for a Studio rendering comparison.
// BENCH_PACED=1 separates hybrid collider prep from asset release in Village and Neighborhood.
// BENCH_EARLY_TEXTURES=1 also fetches the shared opening textures early.
// BENCH_FIELD_FIRST=1 warms nearby damage art after the ordinary field has drawn.
// BENCH_SCOUT_HULL=1 compares a stock place and a --local-scout-hull place as Scout.
// It keeps stock houses in both arms unless BENCH_HYBRID=1 also opts into packing.
// BENCH_STOCK_HOUSES=1 keeps the ordinary house path in both places.
// BENCH_STOCK_WAVE=1 compares stock Neighborhood with early lane staging.
// BENCH_TEAM_LAUNCH=1 exercises selecting Neighborhood from the initial Village ballot.
// BENCH_SOLO_ARRIVAL=1 simulates joining a reserved Neighborhood Solo server.
// BENCH_ALL_DAMAGE_READY=1 verifies all damage art on reserved Solo stock timing.
// BENCH_VIDEO=1 records the play window; BENCH_SETTLE_SECONDS=24 follows debris retirement.
// --check compiles every injection with Lune. Give it a Solo place file to check the actual patch points.
// Disk usage is a cache proxy. The first hull poll can overlap an early shot.
import {
  constants,
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  realpathSync,
} from "node:fs";
import { spawnSync } from "node:child_process";
import { join, resolve } from "node:path";
import { StudioClient, slotLock, slotOf, slotPlace, SLOTS_DIR } from "./studio.ts";

const root = resolve("artifacts/performance/house-packed-ab");
const maps: Record<string, number> = {
  Village: 14,
  Neighborhood: 37,
  StressTest: 8,
  Superstress: 2,
  Harbor: 0,
  Quarry: 0,
};
const video = process.env.BENCH_VIDEO === "1";
const capture = !video && process.env.BENCH_CAPTURE !== "0";
const trace = process.env.BENCH_TRACE === "1";
const openingTrace = process.env.BENCH_OPENING_TRACE === "1";
const hybrid = process.env.BENCH_HYBRID === "1";
const paced = process.env.BENCH_PACED === "1";
const earlyTextures = process.env.BENCH_EARLY_TEXTURES === "1";
const fieldFirst = process.env.BENCH_FIELD_FIRST === "1";
const scoutHull = process.env.BENCH_SCOUT_HULL === "1";
const stockWave = process.env.BENCH_STOCK_WAVE === "1";
const allDamageReady = process.env.BENCH_ALL_DAMAGE_READY === "1";
const teamLaunch = process.env.BENCH_TEAM_LAUNCH === "1";
const soloArrival = process.env.BENCH_SOLO_ARRIVAL === "1";
const packedHouses =
  !stockWave && !teamLaunch && !soloArrival && process.env.BENCH_STOCK_HOUSES !== "1" && (!scoutHull || hybrid);
if (soloArrival && (teamLaunch || scoutHull)) throw Error("Solo arrival uses the Balanced tank and no ballot");
if (allDamageReady && (!soloArrival || stockWave))
  throw Error("Full damage readiness compares reserved Solo with stock house release timing");
if (!packedHouses && hybrid) throw Error("Stock houses cannot be compared with BENCH_HYBRID=1");
if (paced && !hybrid) throw Error("Paced releases require BENCH_HYBRID=1");
if (fieldFirst && !paced) throw Error("Field-first releases require BENCH_PACED=1");
const tier = process.env.BENCH_TIER ?? "auto";
if (!["auto", "low", "medium", "high"].includes(tier)) throw Error("Invalid BENCH_TIER");
const laterSeconds = Number(process.env.BENCH_LATER_SECONDS ?? 3.35);
if (!Number.isFinite(laterSeconds) || laterSeconds < 1.65 || laterSeconds > 30)
  throw Error("BENCH_LATER_SECONDS must be 1.65–30");
const settleSeconds = Number(process.env.BENCH_SETTLE_SECONDS ?? 4.75);
if (!Number.isFinite(settleSeconds) || settleSeconds < 4.75 || settleSeconds > 30)
  throw Error("BENCH_SETTLE_SECONDS must be 4.75–30");
const settleMs = Math.round(1000 * settleSeconds);
const laterMs = Math.round(1000 * laterSeconds);
const [map, slotInput, baseline, candidate, order = "AB"] = process.argv.slice(2);
const fieldFirstMaps = ["Village", "Neighborhood"];
if (fieldFirst && map !== "--check" && !fieldFirstMaps.includes(map))
  throw Error("Field-first releases compare Village and Neighborhood");
if ((stockWave || teamLaunch || soloArrival) && map !== "--check" && map !== "Neighborhood")
  throw Error("Stock staging and Team or Solo launches compare Neighborhood");
const firstSlot = Number(slotInput);
const text = (file: string) => readFileSync(file, "utf8");
const probe = text("roblox/tests/join_timing.studio.luau");
const editFixture = text("roblox/tests/house_cold_ab.studio.luau");
const soloFixture = soloArrival ? text("roblox/tests/house_solo_arrival.studio.luau") : "";
const openingTraceFixture = openingTrace ? text("roblox/tests/opening_asset_trace.studio.luau") : "";
const fieldFirstFixture = fieldFirst || stockWave || allDamageReady
  ? [
      `local FIELD_FIRST_CLIENT = [===[${text("roblox/tests/house_field_first.client.studio.luau")}]===]`,
      `local TEAM_OPENING_WAVE = ${teamLaunch}`,
      `local SOLO_OPENING_WAVE = ${soloArrival}`,
      teamLaunch ? text("roblox/tests/house_team_wave.studio.luau") : "",
      text(
        allDamageReady
          ? "roblox/tests/house_stock_readiness.studio.luau"
          : stockWave
            ? "roblox/tests/house_stock_wave.studio.luau"
            : "roblox/tests/house_field_first.studio.luau",
      ),
    ].join("\n")
  : "";
const packedClient = text("roblox/tests/house_packed_client.studio.luau");
const clientCode = scoutHull
  ? text("roblox/tests/opening_scout.studio.luau") +
    "\n" +
    replace(packedClient, "local function bench(tank)\n", "local function bench(tank)\n\tscoutFirstFrames(tank)\n")
  : packedClient;
const serverCode = text("roblox/tests/house_packed_server.studio.luau");
function replace(s: string, needle: string, replacement: string) {
  if (s.split(needle).length !== 2) throw Error("stale probe insertion: " + needle);
  return s.replace(needle, () => replacement);
}
function reservedSoloProbe(source: string, level: string) {
  const menu = source.match(/\tif\n\t\tnot menu\b[\s\S]*?\n\tend\n(?=\tif\n\t\tmatch)/)?.[0];
  if (!menu) throw Error("missing ballot timing block");
  let client = replace(
    source,
    menu,
    `	local scripts = player.PlayerScripts:FindFirstChild("SloppyTanks")
	if scripts and scripts:FindFirstChild("Hud") and match and not soloProbe then
		soloProbe = true
		${tier === "auto" ? "" : `require(storage.Shared.PerfTier).setSetting("${tier}")`}
		${trace ? "task.spawn(trace, scripts, match)" : ""}
	end
	local transfer = gui:FindFirstChild("BattleLoading")
`,
  );
  client = replace(client, "\nrepeat\n\tlocal match", "\nlocal soloProbe = false\nrepeat\n\tlocal match");
  client = replace(
    client,
    'and not tank:GetAttribute("Wreck")',
    `and not tank:GetAttribute("Wreck")
				and match:GetAttribute("Solo") == true
				and match:GetAttribute("Paused") == false
				and (not transfer or not transfer.Enabled)
				and not require(scripts.Hud).menuOpen()`,
  );
  return replace(
    client,
    'assert(workspace.Arena:GetAttribute("Dressed") and world, "premature spawn")',
    `assert(workspace.Arena:GetAttribute("Dressed") and world, "premature spawn")
				assert(match:GetAttribute("MapId") == "${level}", "wrong Solo map")
				assert(typeof(workspace.Arena:GetAttribute("SoloRound")) == "number"
					and workspace.Arena:GetAttribute("TeamLaunch") == nil, "expected reserved Solo launch")`,
  );
}
// Derive per-house expectations separately from the server's count. A missing
// upload or a late partial rig must be visible even when the server fell back.
function prepare(level: string) {
  const path = "roblox/src/meshes";
  const prefix = hybrid ? "HouseHybrid_" : "HouseSkins_";
  const expected: Record<string, [number, number]> = {};
  for (const f of readdirSync(path).filter(
    (f) => f.startsWith(prefix + level + "_") && f.endsWith(".luau"),
  )) {
    let id = "";
    for (const line of text(join(path, f)).split("\n")) {
      const house = line.match(/^\s*\[(\d+)\] = \{/);
      if (house) {
        id = house[1];
        if (expected[id]) throw Error("duplicate cover " + id);
        expected[id] = [0, 0];
      }
      const sources = line.match(/sources = \{([^}]+)\}/);
      if (sources) {
        expected[id][0]++;
        expected[id][1] += sources[1].match(/\d+/g)!.length;
      }
    }
  }
  const ids = Object.keys(expected)
    .map(Number)
    .sort((a, b) => a - b);
  if (ids.length !== maps[level] || Object.values(expected).some(([n, j]) => !n || !j))
    throw Error(
      "Invalid packed exports for " + level + ". Run bun roblox/tools/export-levels.ts" +
        (hybrid ? " --house-hybrid" : "") +
        " first.",
    );
  const meshes = Object.values(expected).reduce((n, x) => n + x[0], 0);
  const joints = Object.values(expected).reduce((n, x) => n + x[1], 0);
  const firstOverride = level === map ? process.env.BENCH_FIRST_HOUSE : undefined;
  const first = firstOverride ? Number(firstOverride) : (ids[0] ?? 0);
  if (firstOverride && !ids.includes(first)) throw Error("Invalid first house " + first);
  const override = level === map ? process.env.BENCH_LATER_HOUSE : undefined;
  const later = override ? Number(override) : level === "Village" ? 8 : (ids.at(-1) ?? 0);
  if ((override || later !== 0) && (!ids.includes(later) || later === first))
    throw Error("Invalid later house " + later + " on " + level);
  // Use the same Play path and first-draw measurements as the ordinary cold join.
  let client = replace(
    probe,
    'ballot.suggested == "Village"',
    teamLaunch ? 'ballot.suggested == "Village"' : 'ballot.suggested == workspace:GetAttribute("Level")',
  );
  client = replace(client, "timing probe expects Village", "wrong opening ballot");
  client = replace(client, "ground_Village_", "ground_" + level + "_");
  client = replace(client, "firstDraw(tank)\n\t\t\t\treturn", "bench(tank)\n\t\t\t\treturn");
  client = replace(
    client,
    "\nrepeat\n\tlocal match",
    "\n" + clientCode + "\nrepeat\n\tlocal match",
  );
  const vote =
    'task.spawn(require(scripts.HudVote).send, ballot, ballot.suggested, "Classic", true)';
  if (trace) client = replace(client, vote, vote + "\n\t\ttask.spawn(trace, scripts, match)");
  if (tier !== "auto")
    client = replace(
      client,
      vote,
      `require(storage.Shared.PerfTier).setSetting("${tier}")\n\t\t${vote}`,
    );
  if (scoutHull)
    client = replace(
      client,
      vote,
      'task.spawn(require(scripts.HudVote).send, ballot, ballot.suggested, "Classic", true, "Scout")',
    );
  if (teamLaunch) {
    client = replace(client, "ballot, ballot.suggested,", 'ballot, "Neighborhood",');
    client = replace(
      client,
      "local function bench(tank)\n",
      'local function bench(tank)\n\tassert(typeof(workspace.Arena:GetAttribute("TeamLaunch")) == "number", "expected a Team launch to Neighborhood")\n',
    );
  }
  if (soloArrival && openingTrace)
    client = replace(
      client,
      "local start = os.clock()",
      'local start = os.clock()\nprint("BenchClientClock", math.round(start * 1000))',
    );
  if (soloArrival) client = reservedSoloProbe(client, level);
  const edit = (candidate: boolean) => {
    const packed = candidate && packedHouses;
    return `local NO_HOUSES = false
assert(game.PlaceId==0 and game:GetService("RunService"):IsEdit())
assert(not game.ReplicatedStorage:FindFirstChild("PackedBenchPulse"))
workspace:SetAttribute("Level", ${teamLaunch || soloArrival ? "nil" : JSON.stringify(level)})
workspace:SetAttribute("TestPackedHouses", ${packed})
workspace:SetAttribute("TestHybridHouses", ${packed && hybrid})
workspace:SetAttribute("TestPacedHouseAssets", ${packed && paced})
workspace:SetAttribute("TestEarlyTextures", ${packed && earlyTextures})
local pulse=Instance.new("RemoteEvent")
pulse.Name="PackedBenchPulse"
pulse.Parent=game.ReplicatedStorage
local function add(kind,parent,source)
 local s=Instance.new(kind)
 s.Name="PackedBench"
 s:SetAttribute("LaterSeconds",${laterSeconds})
 s:SetAttribute("SettleSeconds",${settleSeconds})
 s:SetAttribute("BenchMap", "${level}")
 s:SetAttribute("LocalScoutHull",${scoutHull && candidate})
 s:SetAttribute("First",${first})
 s:SetAttribute("Later",${later})
 s:SetAttribute("Expected",[==[${JSON.stringify(expected)}]==])
 s.Source=source
 s.Parent=parent
end
add("Script",game.ServerScriptService,[==[${serverCode}]==])
add("LocalScript",game.ReplicatedFirst,[==[${client}]==])
${openingTraceFixture}
${soloFixture}
${soloArrival ? `installSoloArrival("${level}")` : ""}
${candidate && (stockWave || allDamageReady ? level === "Neighborhood" : packed && fieldFirstMaps.includes(level)) ? fieldFirstFixture : ""}
${editFixture}`;
  };
  return { edit, client, expected, meshes, joints, first, later };
}
function run(command: string, args: string[], env = process.env) {
  const r = spawnSync(command, args, { encoding: "utf8", timeout: 35000, env });
  if (r.error || r.status !== 0) throw r.error ?? Error(command + " " + args[0] + " " + r.stderr);
  return r.stdout;
}
if (map === "--check") {
  if (slotInput) {
    if (!soloArrival || !existsSync(slotInput) || baseline)
      throw Error("Set BENCH_SOLO_ARRIVAL=1 for --check <place.rbxl>");
    const fixture = prepare("Neighborhood");
    const input = `
local fs, luau, roblox = require("@lune/fs"), require("@lune/luau"), require("@lune/roblox")
local bytes = fs.readFile(${JSON.stringify(resolve(slotInput))})
local run = { IsEdit = function() return true end }
for _, candidate in { false, true } do
 local place = roblox.deserializePlace(bytes)
 local game = { PlaceId = 0, GetService = function(_, name)
  if name == "RunService" then return run end
  return place:GetService(name)
 end }
 for _, name in { "ReplicatedFirst", "ReplicatedStorage", "StarterPlayer", "ServerScriptService" } do
  game[name] = place:GetService(name)
 end
 local env = { game = game, workspace = place:GetService("Workspace"), Instance = roblox.Instance }
 local source = if candidate then [====[${fixture.edit(true)}]====] else [====[${fixture.edit(false)}]====]
 assert(luau.load(source, { environment = env })() == "cold join instrumentation installed")
 local server = game.ServerScriptService.SloppyTanks
 local client = game.StarterPlayer.StarterPlayerScripts.SloppyTanks
 for _, code in { server.Deployment, client.OpeningAssets, game.ReplicatedFirst.PackedBench, game.ServerScriptService.PackedBench } do
  assert(luau.load(code.Source, { debugName = code.Name }))
 end
 place:Destroy()
end`;
    const result = spawnSync("lune", ["run", "-"], { input, encoding: "utf8", timeout: 30000 });
    if (result.error || result.status !== 0) throw result.error ?? Error(result.stderr);
    console.log("Checked both Solo arms against", slotInput);
    process.exit(0);
  }
  for (const level of Object.keys(maps)) {
    const fixture = prepare(level);
    const sources = [fixture.edit(false), fixture.edit(true), serverCode, fixture.client];
    const input =
      'local luau = require("@lune/luau")\n' +
      sources.map((source) => `assert(luau.load([====[${source}]====]))`).join("\n");
    const result = spawnSync("lune", ["run", "-"], { input, encoding: "utf8", timeout: 10000 });
    if (result.error || result.status !== 0)
      throw result.error ?? Error(level + " " + result.stderr);
    console.log(level, fixture.first, fixture.later, fixture.meshes, fixture.joints, "compiled");
  }
  process.exit(0);
}
if (
  process.platform !== "darwin" ||
  !Object.hasOwn(maps, map) ||
  !["AB", "BA"].includes(order) ||
  !Number.isSafeInteger(firstSlot) ||
  firstSlot < 2 ||
  !baseline ||
  !candidate ||
  ![baseline, candidate].every((p) => p.endsWith(".rbxl") && existsSync(p)) ||
  resolve(SLOTS_DIR) !== resolve("roblox/build/studio-slots")
)
  throw Error(
    "house-packed-ab.ts <map> <first fresh slot >=2> <control.rbxl> <packed.rbxl> [AB|BA]",
  );
const setup = prepare(map);
mkdirSync(root, { recursive: true });
const output = mkdtempSync(join(root, map + "-"));
const places = { A: realpathSync(baseline), B: realpathSync(candidate) };
console.log("Bench output", output);
await Bun.write(
  join(output, "plan.json"),
  JSON.stringify(
    {
      places,
      order,
      firstSlot,
      laterSeconds,
      settleSeconds,
      trace,
      openingTrace,
      hybrid,
      paced,
      earlyTextures,
      fieldFirst,
      scoutHull,
      stockWave,
      allDamageReady,
      teamLaunch,
      soloArrival,
      tier,
      capture,
      video,
      map,
      expected: setup.expected,
      meshes: setup.meshes,
      joints: setup.joints,
      first: setup.first,
      later: setup.later,
    },
    null,
    2,
  ),
);
mkdirSync(SLOTS_DIR, { recursive: true });
const placeFile = (slot: number) => join(SLOTS_DIR, slotPlace(slot));
function fresh(slot: number) {
  if ([placeFile(slot), placeFile(slot) + ".lock", slotLock(slot)].some(existsSync))
    throw Error("Used Studio slot " + slot);
}
fresh(firstSlot);
fresh(firstSlot + 1);
const slotTool = "roblox/tools/studio-slots.ts";
function processes() {
  return run("ps", ["-axo", "pid=,args="])
    .split("\n")
    .filter((x) => /\/MacOS\/RobloxStudio( |$)/.test(x));
}
async function sample(arm: "A" | "B", slot: number) {
  fresh(slot);
  const directory = join(output, arm);
  mkdirSync(directory);
  const cache = mkdtempSync("/private/tmp/px-packed-" + slot + ".");
  const env = { ...process.env, STUDIO_ID: "", STUDIO_NAME: "", STUDIO_SLOT: String(slot) };
  const place = placeFile(slot);
  const note = "packed bench " + directory;
  const pidLock = place + ".lock";
  const pid = () => (existsSync(pidLock) ? text(pidLock).split("\n")[0].trim() : "");
  let owner = "",
    selected = "",
    claimed = false,
    playing = false,
    recording = false,
    log = "";
  const cachePath = join(cache, "Roblox", "rbx-storage");
  function diskKiB(directory: string, stage: string): number | undefined {
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        const size = Number(run("du", ["-sk", directory]).trim().split(/\s/)[0]);
        if (Number.isFinite(size)) return size;
      } catch (error) {
        // The live cache can remove a temporary file while du walks it.
        if (attempt === 1) console.warn(arm, "cache sample unavailable", stage, String(error));
      }
    }
  }
  const cacheKiB: Record<string, number> = {};
  const httpKiB: Record<string, number> = {};
  const measureCache = (stage: string) => {
    const size = diskKiB(cachePath, stage);
    if (size !== undefined) cacheKiB[stage] = size;
    const http = join(cache, "Roblox", "http");
    if (existsSync(http)) {
      const size = diskKiB(http, stage);
      if (size !== undefined) httpKiB[stage] = size;
    }
  };
  const captures: Record<string, number[]> = {};
  const issues: string[] = [];
  let start = 0;
  console.log("Bench launch", arm, slot, cache);
  const client = new StudioClient();
  function owned() {
    return owner !== "" && pid() === owner;
  }
  function lockMatches() {
    const file = join(slotLock(slot), "owner.json");
    return existsSync(file) && JSON.parse(text(file)).note === note;
  }
  async function call(name: string, args: Record<string, unknown>) {
    if (!selected || !owned() || !claimed || !lockMatches()) throw Error("Unowned Studio");
    const reply = await client.call(name, { ...args, studio_id: selected });
    if (reply.isError) throw Error(JSON.stringify(reply.content));
    return reply.content as Array<{ type: string; text?: string; data?: string }>;
  }
  async function lines(name: string, args: Record<string, unknown>) {
    return (await call(name, args)).map((c) => c.text ?? "").join("\n");
  }
  async function finishVideo() {
    if (!recording) return;
    recording = false;
    try {
      const stop = JSON.parse(
        await lines("video_capture", { is_start: false, datamodel_type: "Client" }),
      );
      copyFileSync(stop.artifacts.video, join(directory, "studio.mp4"));
      copyFileSync(stop.artifacts.manifest, join(directory, "manifest.json"));
      const manifest = JSON.parse(text(join(directory, "manifest.json")));
      if (manifest.video.duration_seconds < laterSeconds + 2.8) issues.push("short video");
    } catch (error) {
      issues.push("video " + String(error));
    }
  }
  async function shot(label: string) {
    const stamp = Date.now() - start;
    try {
      const content = await call("screen_capture", {
        capture_id: "PackedBench_" + slot + "_" + label,
        datamodel_type: "Client",
      });
      const image = content.find((c) => c.type === "image");
      if (!image?.data) throw Error("capture has no data");
      const buf = Buffer.from(image.data, "base64");
      await Bun.write(join(directory, label + (buf[0] === 137 ? ".png" : ".jpg")), buf);
    } catch (e) {
      issues.push("capture " + label + " " + String(e));
    }
    captures[label] = [stamp, Date.now() - start];
  }
  try {
    await client.start();
    const existing = await client.studios();
    const running = processes();
    if (
      existing.some((s) => slotOf(s) === slot) ||
      running.some((s) => s.includes(slotPlace(slot))) ||
      running.length >= Number(process.env.STUDIO_MAX ?? 4)
    )
      throw Error("Studio slot conflict or Studio limit reached");
    copyFileSync(places[arm], place, constants.COPYFILE_EXCL);
    run("open", [
      "-g",
      "-n",
      "--env",
      "TMPDIR=" + cache + "/",
      "-a",
      "/Applications/RobloxStudio.app",
      "--args",
      "-task",
      "EditFile",
      "-localPlaceFile",
      place,
    ]);
    // Never infer a default Studio. Require a newly observed local slot, the
    // exclusive copy's lock PID and exactly that path in the process arguments.
    const until = Date.now() + 40000;
    while (Date.now() < until) {
      const studios = (await client.studios()).filter((s) => slotOf(s) === slot);
      const name = pid();
      if (
        /^\d+$/.test(name) &&
        studios.length === 1 &&
        !studios[0].persistedToCloud &&
        !existing.some((s) => s.id === studios[0].id)
      ) {
        const exact = processes().filter((s) => s.includes(slotPlace(slot)));
        if (
          exact.length !== 1 ||
          !exact[0].includes(place) ||
          exact[0].trim().split(/\s/)[0] !== name
        )
          throw Error("Studio pid mismatch");
        selected = studios[0].id;
        owner = name;
        break;
      }
      await Bun.sleep(400);
    }
    if (!selected || existsSync(slotLock(slot))) throw Error("No isolated Studio available");
    run("bun", [slotTool, "claim", String(slot), note], env);
    claimed = true;
    const result = await lines("execute_luau", {
      datamodel_type: "Edit",
      code: setup.edit(arm === "B"),
    });
    if (!result.includes("cold join instrumentation installed"))
      throw Error("Instrumentation failed " + result);
    measureCache("before");
    if (cacheKiB.before === undefined || cacheKiB.before > 1024)
      throw Error("could not verify a fresh cache: " + cacheKiB.before);
    start = Date.now();
    console.log(arm, "starting local Play");
    await call("start_stop_play", { is_start: true });
    playing = true;
    let hullAt = 0;
    let progressAt = start + 8000;
    while (Date.now() - start < 100000 + laterMs + settleMs) {
      await Bun.sleep(110);
      const s = await lines("get_console_output", {});
      if (s)
        log = s.startsWith(log)
          ? s
          : log +
            "\n" +
            s
              .split("\n")
              .filter((line) => !log.includes(line))
              .join("\n");
      if (
        /experienced an error|Script '[^']+', Line|Startup failed|JoinTiming TIMEOUT|is not a valid member/.test(
          log,
        )
      )
        throw Error(log.slice(-1100));
      if (!hullAt && Date.now() >= progressAt) {
        await Bun.write(join(directory, "studio.log"), log);
        console.log(
          arm,
          "waiting for hull",
          Date.now() - start,
          log.trim().split("\n").filter(Boolean).slice(-3),
        );
        progressAt = Date.now() + 8000;
      }
      if (!hullAt && log.includes("JoinTiming menu")) {
        hullAt = Date.now();
        console.log(arm, log.match(/JoinTiming menu=[^\n]+/)?.[0]);
        measureCache("hullPoll");
        if (video) {
          const started = await lines("video_capture", { is_start: true, datamodel_type: "Client" });
          if (!started.includes("Success")) issues.push("could not start recording");
          else recording = true;
        }
        if (capture) await shot("drive");
      }
      if (capture && hullAt) {
        const t = Date.now() - hullAt;
        if (!captures.strike && t >= 440) await shot("strike");
        else if (!captures.later && t >= laterMs + 250) await shot("later");
        else if (!captures.collapse && t >= laterMs + 2180) await shot("collapse");
        else if (!captures.ruins && t >= laterMs + 3650) await shot("ruins");
      }
      if (log.includes("BenchComplete")) break;
    }
    await finishVideo();
    measureCache("after");
    if (!log.includes("BenchComplete") || !log.includes("FirstDraw fewest"))
      throw Error("Incomplete client probe");
    const frames = await lines("execute_luau", {
      datamodel_type: "Client",
      code: `
assert(game.PlaceId==0 and game:GetService("RunService"):IsStudio())
local a={}
for k,v in game.ReplicatedFirst.PackedBench:GetAttributes() do
 if k:match("^Frames_") then a[k]=game.HttpService:JSONDecode(v) end
end
return game.HttpService:JSONEncode(a)`,
    });
    await Bun.write(join(directory, "frames.txt"), frames);
    const record = (key: string) => {
      const match = log.match(new RegExp("Bench" + key + "\\s+(\\{[^\\n]*\\})"));
      if (!match) throw Error("missing " + key);
      return JSON.parse(match[1]);
    };
    const coverage = record("Coverage"),
      traffic = record("Traffic");
    const skinStatus = coverage.skinStatus ?? {};
    // Hidden damage assets can finish after play opens if hits keep their art backed.
    const displayed = coverage.guarded ? (coverage.visibleSkinStatus ?? {}) : skinStatus;
    if (displayed.Loading || skinStatus.Failure || skinStatus.TimedOut || skinStatus.Opaque)
      issues.push("visible packed skin pending, failed or missing URI at hull");
    const expectPacked = arm === "B" && packedHouses;
    if (!expectPacked && coverage.packed > 0) issues.push("unexpected packed houses");
    if (coverage.houses !== maps[map]) issues.push("wrong house count");
    if (expectPacked && maps[map]) {
      const measured = coverage.releasePending ? record("Released") : coverage;
      if (
        coverage.expected !== setup.meshes ||
        measured.completeHouses !== maps[map] ||
        measured.packed !== setup.meshes ||
        measured.joints !== setup.joints
      )
        issues.push("incomplete packed coverage");
    }
    if (maps[map] && (!traffic.firstSeen || !traffic.laterSeen || !log.includes("BenchCollapsed")))
      issues.push("incomplete damage timeline");
    if (traffic.unbound > 0) issues.push("unbound motion links");
    if (expectPacked && maps[map] && traffic.seenLinks === 0) issues.push("no packed motion links");
    if (scoutHull && !/ScoutFrameResult\s+0\s+true\s+true/.test(log))
      issues.push("Scout hull unavailable on a first frame or Garage source");
    if ((fieldFirst || stockWave) && arm === "B" && !log.includes("PriorityWaveReady"))
      issues.push("nearby damage art was unready");
    if (allDamageReady && arm === "B" && (
      !/PriorityWaveReady\s+\d+\s+\d+[\s\S]*JoinTiming menu=/.test(log)
      || log.includes("PriorityWaveIncomplete")
      || coverage.prepared !== maps[map]
      || coverage.meshIds === 0
      || coverage.status.Success !== coverage.meshIds
      || traffic.visibleNone > 0
    )) issues.push("full house art was unready at first control");
    if (soloArrival && !/BenchSoloPreparing\s+(\d+)\s+Neighborhood[\s\S]*BenchSoloReady\s+\1\b/.test(log))
      issues.push("reserved Solo readiness handshake was incomplete");
    if (/FirstDraw status\s+(Failure|TimedOut)|FirstDraw fewest=0/.test(log))
      issues.push("tank or terrain unavailable");
    if (
      traffic.visibleLoading ||
      traffic.visibleFailed ||
      traffic.visibleCollider ||
      /DrawPending|timed out waiting|still fetching at handoff/.test(log)
    )
      issues.push("visible fetch, timeout or visible collider");
    if (capture && Object.keys(captures).length < 5) issues.push("missing captures");
    if (!frames.includes("Frames_collapse")) issues.push("missing raw frame times");
    if (log.includes("BenchMissingWindow")) issues.push("no frames within a stage");
    console.log(
      arm,
      log
        .split("\n")
        .filter((l) =>
          /ArenaRequestStatus|PriorityWave|OpeningPhase|EarlyTextures|JoinTiming|BenchCoverage|BenchReleased|BenchTraffic|BenchFrames|BenchMemory|BenchTrace|BenchImpact|BenchLethalImpact|BenchOpeningCutoff|BenchSkippedDefault|BenchSoloPreparing|BenchSoloReady|BenchClientClock|BenchOpeningClock|FirstDraw fewest|OpeningAssets:|ScoutFrame/.test(
            l,
          ),
        )
        .join("\n"),
    );
    console.log(arm, "cacheKiB", cacheKiB, "issues", issues);
    return {
      arm,
      slot,
      coverage,
      traffic,
      issues,
      hull: Number(log.match(/hull=(\d+)/)?.[1]),
      cacheKiB,
    };
  } catch (error) {
    issues.push(String(error));
    throw error;
  } finally {
    try {
      await finishVideo();
      await Bun.write(join(directory, "studio.log"), log);
      await Bun.write(
        join(directory, "run.json"),
        JSON.stringify({ arm, map, slot, cache, cacheKiB, httpKiB, captures, issues }, null, 2),
      );
      if (playing && owned() && lockMatches()) await call("start_stop_play", { is_start: false });
    } finally {
      client.close();
      if (claimed && owned() && lockMatches()) {
        const same = processes().filter((s) => s.includes(slotPlace(slot)));
        if (
          same.length !== 1 ||
          !same[0].includes(place) ||
          same[0].trim().split(/\s/)[0] !== owner
        )
          throw Error("Refusing to close changed Studio");
        run("bun", [slotTool, "release", String(slot)], env);
        console.log(arm, "stopping disposable slot", slot);
        run("bun", [slotTool, "stop", String(slot)], env);
      }
    }
  }
}
const rows = [];
for (const [index, arm] of [...order].entries())
  rows.push(await sample(arm as "A" | "B", firstSlot + index));
const delta = rows.find((r) => r.arm === "B")!.hull - rows.find((r) => r.arm === "A")!.hull;
console.log("candidate minus control hull (ms)", delta, output);
await Bun.write(join(output, "pair.json"), JSON.stringify({ rows, delta }, null, 2));
process.exit(rows.some((row) => row.issues.length) ? 1 : 0);
