// Studio-only Neighborhood test. Uses the disposable slot lifecycle from house-packed-ab.ts.
// The ordinary Team benchmark forces stock houses and rejects Opaque content.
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
import { StudioClient, slotLock, slotOf, slotPlace, SLOTS_DIR } from "../../studio.ts";

const root = resolve("artifacts/performance/opaque-kit-runs");
const build = resolve("artifacts/performance/opaque-kit-build");
const local = (file: string) => join(import.meta.dir, file);
const digest = (file: string) =>
  new Bun.CryptoHasher("sha256").update(readFileSync(file)).digest("hex");
const maps: Record<string, number> = { Neighborhood: 37 };
const openingPolicy = process.env.BENCH_TEAM_BRANCH ?? "default";
if (!["default", "natural"].includes(openingPolicy))
  throw Error("BENCH_TEAM_BRANCH must be default or natural");
const video = process.env.BENCH_VIDEO !== "0";
const capture = !video && process.env.BENCH_CAPTURE !== "0";
const trace = process.env.BENCH_TRACE === "1";
const openingTrace = process.env.BENCH_OPENING_TRACE === "1";
const hybrid = true,
  paced = true,
  fieldFirst = true,
  teamLaunch = true;
const earlyTextures = false;
const packedHouses = hybrid;
const tier = process.env.BENCH_TIER ?? "low";
if (!["auto", "low", "medium", "high"].includes(tier)) throw Error("Invalid BENCH_TIER");
const laterSeconds = Number(process.env.BENCH_LATER_SECONDS ?? 3.35);
if (!Number.isFinite(laterSeconds) || laterSeconds < 1.65 || laterSeconds > 30)
  throw Error("BENCH_LATER_SECONDS must be 1.65–30");
const settleSeconds = Number(process.env.BENCH_SETTLE_SECONDS ?? 4.75);
if (!Number.isFinite(settleSeconds) || settleSeconds < 4.75 || settleSeconds > 30)
  throw Error("BENCH_SETTLE_SECONDS must be 4.75–30");
const settleMs = Math.round(1000 * settleSeconds);
const laterMs = Math.round(1000 * laterSeconds);
const [slotInput, order = "AB"] = process.argv.slice(2);
const map = slotInput === "--check" ? "--check" : "Neighborhood";
const baseline = join(build, "A.rbxl"),
  candidate = join(build, "B.rbxl");
const firstSlot = Number(slotInput);
const text = (file: string) => readFileSync(file, "utf8");
const probe = text("roblox/tests/join_timing.studio.luau");
const editFixture = text("roblox/tests/house_cold_ab.studio.luau");
const openingTraceFixture = openingTrace
  ? text("roblox/tests/opening_asset_trace.studio.luau")
  : "";
const naturalWave = text("roblox/tests/house_team_wave.studio.luau");
// Keep the actual ballot and resolveVote. Don't simulate an early vote by forcing the skip.
const teamWave =
  openingPolicy === "natural"
    ? naturalWave
    : replace(
        naturalWave,
        "skippedDefault = not soloMap and Match.willUseAlternateOpening()",
        "skippedDefault = false",
      );
const fieldFirstFixture = [
  `local FIELD_FIRST_CLIENT = [===[${text("roblox/tests/house_field_first.client.studio.luau")}]===]`,
  `local TEAM_OPENING_WAVE = ${teamLaunch}`,
  teamWave,
  text(local("team.studio.luau")),
  text("roblox/tests/house_field_first.studio.luau"),
].join("\n");
let packedClient = text("roblox/tests/house_packed_client.studio.luau");
packedClient = replace(
  packedClient,
  "local function hit(id)",
  `local function parkedParts(id, parts)
		local kept = table.clone(parts or {})
		local ruins = arena.Cover:FindFirstChild("Ruins")
		if ruins then
			local seen = {}
			for _, part in kept do
				seen[part] = true
			end
			for _, part in ruins:GetChildren() do
				if part:GetAttribute("BenchPackedOwner") == id and not seen[part] then
					table.insert(kept, part)
				end
			end
		end
		return kept
	end
	local function hit(id)`,
);
packedClient = replace(
  packedClient,
  "local parts = bodies and bodies:GetChildren()",
  "local parts = parkedParts(id, bodies and bodies:GetChildren())",
);
packedClient = replace(
  packedClient,
  "local parts = all[tonumber(id)] or {}",
  "local parts = parkedParts(tonumber(id), all[tonumber(id)])",
);
packedClient = replace(
  packedClient,
  "for id in struck do",
  `for id in struck do
				local parts = parkedParts(id, originalParts[id])
				if id == 84 and not post84 and ms() - struck[id] >= 450 then
					post84 = true
					checkParts("post", parts)
					memory("post84")
				end
				for _, part in parts do
					if part.Parent and part.Transparency < 1 and part:GetAttribute("PackedHouseSkin") then
						local uri = part.MeshContent.Uri
						local state = (part.Parent.Name or "") .. "|" .. status(uri)
						if watchState[part] ~= state then
							if (id == 71 or id == 84) and (not watchState[part] or not string.find(watchState[part], part.Parent.Name .. "|", 1, true)) then
								snapshot(part.Parent.Name, part)
							end
							watchState[part] = state
							log("SkinPulse", { id = id, stage = stage, at = ms(), source = uri, chunk = part.Name, sourceType = part.MeshContent.SourceType.Name, state = state })
						end
					end
				end`,
);
packedClient = replace(
  packedClient,
  "local states = {}",
  "local watchState = {}\n	local states = {}",
);
// Use the original second-house camera in both arms. #84 goes straight to Ruins.
packedClient = replace(
  packedClient,
  "local function hit(id)",
  text(local("audit.client.luau")) + "\n\tlocal function hit(id)",
);
packedClient = replace(
  packedClient,
  'coverage("hull")',
  'coverage("hull")\n\tcheckParts("hull", originalParts[first])\n\tif not paced then inspect84() end',
);
packedClient = replace(
  packedClient,
  "local function released()",
  "local function released()\n\t\tinspect84()",
);
packedClient = replace(
  packedClient,
  'log("Impact", {',
  'if id == later and not backed and (not seen or seen.backed) then checkParts("clear", parts) end\n\t\t\t\tlog("Impact", {',
);
packedClient = replace(
  packedClient,
  'print("BenchComplete", level)',
  'for _, row in observations do print("BenchRigSample " .. http:JSONEncode(row)) end\n\tprint("BenchComplete", level)',
);
packedClient = replace(
  packedClient,
  "local complete, meshes, joints = 0, 0, 0",
  "local sourceCounts = {}\n\t\tlocal complete, meshes, joints = 0, 0, 0",
);
packedClient = replace(
  packedClient,
  "count += 1\n\t\t\t\t\tlocal root",
  "count += 1\n\t\t\t\t\tadd(sourceCounts, part.MeshContent.SourceType.Name)\n\t\t\t\t\tlocal root",
);
packedClient = replace(
  packedClient,
  'log("Released", { completeHouses',
  'log("Released", { sourceCounts = sourceCounts, completeHouses',
);
const clientCode = packedClient;
const serverCode = text("roblox/tests/house_packed_server.studio.luau");
function replace(s: string, needle: string, replacement: string) {
  if (s.split(needle).length !== 2) throw Error("stale probe insertion: " + needle);
  return s.replace(needle, () => replacement);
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
      "Invalid packed exports for " +
        level +
        ". Run bun roblox/tools/export-levels.ts" +
        (hybrid ? " --house-hybrid" : "") +
        " first.",
    );
  const meshes = Object.values(expected).reduce((n, x) => n + x[0], 0);
  const joints = Object.values(expected).reduce((n, x) => n + x[1], 0);
  const first = 71,
    later = 84;
  if (
    expected[later]?.[0] !== 3 ||
    expected[later]?.[1] !== 28 ||
    expected[first]?.[0] !== 4 ||
    expected[first]?.[1] !== 30
  )
    throw Error("Unexpected house set");
  // Use the same Play path and first-draw measurements as the ordinary cold join.
  let client = replace(
    probe,
    'ballot.suggested == "Village"',
    teamLaunch
      ? 'ballot.suggested == "Village"'
      : 'ballot.suggested == workspace:GetAttribute("Level")',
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
  if (teamLaunch) {
    client = replace(client, "ballot, ballot.suggested,", 'ballot, "Neighborhood",');
    client = replace(
      client,
      "local function bench(tank)\n",
      'local function bench(tank)\n\tassert(typeof(workspace.Arena:GetAttribute("TeamLaunch")) == "number", "expected a Team launch to Neighborhood")\n',
    );
  }
  const edit = (candidate: boolean) => {
    const packed = packedHouses;
    return `local NO_HOUSES = false
assert(game.PlaceId==0 and game:GetService("RunService"):IsEdit())
assert(not game.ReplicatedStorage:FindFirstChild("PackedBenchPulse"))
workspace:SetAttribute("Level", ${teamLaunch ? "nil" : JSON.stringify(level)})
workspace:SetAttribute("TestPackedHouses", ${packed})
workspace:SetAttribute("BenchStableSkins", false)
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
 s:SetAttribute("LocalScoutHull",false)
 s:SetAttribute("First",${first})
 s:SetAttribute("Later",${later})
 s:SetAttribute("Expected",[==[${JSON.stringify(expected)}]==])
 s.Source=source
 s.Parent=parent
end
add("Script",game.ServerScriptService,[==[${serverCode}]==])
add("LocalScript",game.ReplicatedFirst,[==[${client}]==])
${openingTraceFixture}
${fieldFirstFixture}
${packed && candidate ? text(local("bake.studio.luau")) : ""}
${editFixture}`;
  };
  return { edit, client, expected, meshes, joints, first, later };
}
function run(command: string, args: string[], env = process.env) {
  const r = spawnSync(command, args, { encoding: "utf8", timeout: 35000, env });
  if (r.error || r.status !== 0) throw r.error ?? Error(command + " " + args[0] + " " + r.stderr);
  return r.stdout;
}
// Verify the actual chunk and each named joint independently of the server probe.
const saved = JSON.parse(text(join(build, "report.json")));
for (const [file, key] of [
  [baseline, "A"],
  [candidate, "B"],
  [local("LocalBenchSkinCook.luau"), "cook"],
  [local("bake.studio.luau"), "bake"],
]) {
  if (digest(file) !== saved[key])
    throw Error("Changed input: " + file + ". Regenerate the experiment.");
}
const allRig = saved.report.map((r) => ({
  ...r,
  size: r.box.slice(3),
  stages: r.owner === 71 ? ["hull", "Bodies", "Ruins"] : ["release", "Ruins", "clear", "post"],
}));
if (allRig.length !== 7 || new Set(allRig.map((r) => r.uri)).size !== 7)
  throw Error("Wrong rig reference");
function audit(log: string, arm: string) {
  const faults: string[] = [];
  const cuts = [...log.matchAll(/BenchOpeningCutoff\s+(true|false)\b/g)];
  const skips = [...log.matchAll(/BenchSkippedDefault\s+(\w+)\s+(\w+)/g)];
  const skipped = cuts[0]?.[1] === "true";
  const valid =
    cuts.length === 1 &&
    (skipped
      ? skips.length === 1 &&
        skips[0][1] === "Village" &&
        skips[0][2] === "Neighborhood" &&
        openingPolicy === "natural"
      : skips.length === 0);
  const branch = !valid ? "invalid" : skipped ? "skip" : "default";
  if (!valid) faults.push("unverified Team opening branch");
  const rows = [...log.matchAll(/BenchRigSample\s+(\{[^\n]+\})/g)].map((m) => JSON.parse(m[1]));
  const converted = [...log.matchAll(/BenchLocalSkin\s+(rbxassetid:\/\/\d+)\s+ready\s+\d+/g)].map(
    (m) => m[1],
  );
  const donors = [
    ...log.matchAll(/BenchDonorTemplate\s+(\w+)\s+(\w+)\s+(rbxassetid:\/\/\d+)\s+(\w+)/g),
  ].map((m) => ({ group: m[1], chunk: m[2], uri: m[3], same: m[4] === "true" }));
  if (donors.length !== (arm === "B" ? 7 : 0))
    faults.push("unexpected donor template count " + donors.length);
  const applied = [
    ...log.matchAll(/BenchSkinApplied\s+(\w+)\s+(\w+)\s+(rbxassetid:\/\/\d+)\s+(\w+)\s+(\w+)/g),
  ].map((m) => ({
    group: m[1],
    chunk: m[2],
    uri: m[3],
    source: m[4],
    skinned: m[5] === "true",
  }));
  if (applied.length !== (arm === "B" ? 7 : 0))
    faults.push("expected " + (arm === "B" ? 7 : 0) + " applications, got " + applied.length);
  const budgets = [...log.matchAll(/BenchCookBudget\s+(\w+)\s+(\w+)\s+(\d+)\s+(\d+)\s+(\d+)/g)].map(
    (m) => ({
      group: m[1],
      chunk: m[2],
      active: +m[3],
      queuedMs: +m[4],
      cookMs: +m[5],
    }),
  );
  const memory = [...log.matchAll(/BenchMemory\s+(\{[^\n]+\})/g)].map((m) => JSON.parse(m[1]));
  if (rows.length !== 24) faults.push("expected exactly 24 observed skins, got " + rows.length);
  if (
    arm === "A"
      ? converted.length || budgets.length
      : converted.length !== 7 ||
        budgets.length !== 7 ||
        budgets.some((x) => x.active < 1 || x.active > 2)
  )
    faults.push("wrong cook count or concurrency");
  for (const { chunk, bodies, sources, size, stages, owner, uri } of allRig) {
    const group = owner === 71 ? "HouseHybrid_Neighborhood_01" : "HouseHybrid_Neighborhood_02";
    if (
      arm === "B" &&
      applied.filter(
        (x) =>
          x.group === group &&
          x.chunk === "c" + chunk &&
          x.uri === uri &&
          x.source === "Opaque" &&
          x.skinned,
      ).length !== 1
    )
      faults.push("missing valid server application " + group + " c" + chunk);
    if (
      arm === "B" &&
      donors.filter((x) => x.group === group && x.chunk === "c" + chunk && x.uri === uri && x.same)
        .length !== 1
    )
      faults.push("missing unique cooked template " + group + " c" + chunk);
    if (arm === "B" && (!converted.includes(uri) || !budgets.some((x) => x.chunk === "c" + chunk)))
      faults.push("missing direct cook " + uri);
    for (const stage of stages) {
      const key = stage + " #" + owner + " c" + chunk;
      const found = rows.filter((r) => r.checkpoint === stage && r.chunk === "c" + chunk);
      if (found.length !== 1) {
        faults.push(key + " count " + found.length);
        continue;
      }
      const r = found[0];
      if (r.donor !== (arm === "B" ? uri : undefined)) faults.push(key + " wrong donor origin");
      const hidden = stage === "hull" || stage === "release";
      if (
        r.owner !== owner ||
        r.container !== (hidden || stage === "Bodies" ? "Bodies" : "Ruins") ||
        r.hidden !== hidden ||
        r.visible === hidden
      )
        faults.push(key + " owner, parent or visibility");
      if (
        arm === "B" ? r.sourceType !== "Opaque" || r.uri : r.sourceType !== "Uri" || r.uri !== uri
      )
        faults.push(key + " source " + r.sourceType);
      if (
        r.root !== "r" + chunk ||
        r.invalid.length ||
        Object.keys(r.joints).length !== bodies.length ||
        bodies.some((body, i) => {
          const joint = r.joints["b" + chunk + "_" + (i + 1)];
          return joint?.[0] !== body || joint?.[1] !== sources[i];
        })
      )
        faults.push(key + " wrong bone tree or source binding");
      if (
        size.some(
          (d, i) =>
            !(
              r.meshSize[i] > 0 &&
              Math.abs(r.meshSize[i] - d) < 1e-5 &&
              Math.abs(r.size[i] - 3 * d) < 3e-5
            ),
        )
      )
        faults.push(key + " MeshSize or scaled Size differs");
      if (owner === 84 && !hidden && !r.inView) faults.push(key + " outside view");
      if (
        (chunk === 24 || chunk === 30) &&
        (r.texSource === "None" ||
          ((stage === "clear" || stage === "post") && r.texUri && r.texStatus !== "Success"))
      )
        faults.push(key + " solar texture");
    }
  }
  return { openingPolicy, branch, rows, faults, applied, donors, budgets, memory };
}
function compareFit(rows: any[]) {
  const faults: string[] = [];
  const a = rows.find((r) => r.arm === "A").observations,
    b = rows.find((r) => r.arm === "B").observations;
  const maxError = { meshSize: 0, size: 0, pos: 0 };
  for (const x of a) {
    const y = b.find((r) => r.chunk === x.chunk && r.checkpoint === x.checkpoint);
    if (!y) {
      faults.push("missing match for " + x.chunk);
      continue;
    }
    for (const field of ["meshSize", "size", "pos"]) {
      const error = Math.max(...x[field].map((v, i) => Math.abs(v - y[field][i])));
      maxError[field] = Math.max(maxError[field], error);
      if (!(error < (field === "meshSize" ? 1e-5 : 3e-5)))
        faults.push(x.checkpoint + " " + x.chunk + " " + field + " error " + error);
    }
    for (const field of ["texSource", "texUri", "material", "shadow"])
      if (x[field] !== y[field])
        faults.push(x.checkpoint + " " + x.chunk + " " + field + " differs");
  }
  return { faults, maxError };
}
if (map === "--check") {
  for (const level of Object.keys(maps)) {
    const fixture = prepare(level);
    const sources = [
      fixture.edit(false),
      fixture.edit(true),
      serverCode,
      fixture.client,
      text(local("LocalBenchSkinCook.luau")),
      ...["LocalBenchSkinData", "LocalBench84Main", "LocalBench84Trim"].map((f) =>
        text(join(build, f + ".luau")),
      ),
    ];
    let input =
      'local luau = require("@lune/luau")\n' +
      sources.map((source) => `assert(luau.load([====[${source}]====]))`).join("\n");
    // Execute the source patching against local tables only. No Studio or game code runs.
    input +=
      "\n" +
      text(local("check.luau")) +
      "\n" +
      fieldFirstFixture +
      "\n" +
      text(local("bake.studio.luau")) +
      "\nfor k,v in server do assert(luau.load(v.Source), k) end\nassert(luau.load(client.OpeningAssets.Source))\n";
    const result = spawnSync("lune", ["run", "-"], { input, encoding: "utf8", timeout: 10000 });
    if (result.error || result.status !== 0)
      throw result.error ?? Error(level + " " + result.stdout + result.stderr);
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
  throw Error("run.ts <first fresh slot >=2> [AB|BA]");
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
      teamLaunch,
      openingPolicy,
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
          const started = await lines("video_capture", {
            is_start: true,
            datamodel_type: "Client",
          });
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
    const checked = audit(log, arm);
    await Bun.write(join(directory, "skins.json"), JSON.stringify(checked, null, 2));
    issues.push(...checked.faults);
    console.log(
      arm,
      "Team opening",
      checked.branch,
      "skin snapshots",
      checked.rows.length,
      checked.faults,
    );
    const coverage = record("Coverage"),
      traffic = record("Traffic");
    const skinStatus = coverage.skinStatus ?? {};
    // Hidden damage assets can finish after play opens if hits keep their art backed.
    const displayed = coverage.guarded ? (coverage.visibleSkinStatus ?? {}) : skinStatus;
    if (
      displayed.Loading ||
      skinStatus.Failure ||
      skinStatus.TimedOut ||
      (skinStatus.Opaque ?? 0) !== (arm === "B" ? 4 : 0)
    )
      issues.push("visible packed skin pending, failed or missing URI at hull");
    const expectPacked = packedHouses;
    if (!expectPacked && coverage.packed > 0) issues.push("unexpected packed houses");
    if (coverage.houses !== maps[map]) issues.push("wrong house count");
    if (expectPacked && maps[map]) {
      const measured = coverage.releasePending ? record("Released") : coverage;
      if (
        coverage.releasePending &&
        ((measured.sourceCounts?.Opaque ?? 0) !== (arm === "B" ? 7 : 0) ||
          measured.sourceCounts?.Uri !== setup.meshes - (arm === "B" ? 7 : 0))
      )
        issues.push("unexpected released URI/opaque counts");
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
    if (fieldFirst && !log.includes("PriorityWaveReady"))
      issues.push("nearby damage art was unready");
    if (/FirstDraw status\s+(Failure|TimedOut)|FirstDraw fewest=0/.test(log))
      issues.push("tank or terrain unavailable");
    if (
      traffic.visibleLoading ||
      traffic.visibleNone ||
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
          /ArenaRequestStatus|PriorityWave|OpeningPhase|EarlyTextures|JoinTiming|BenchCoverage|BenchReleased|BenchTraffic|BenchSkinPulse|BenchLocalSkin|BenchLocalSkinBake|BenchCookBudget|BenchSkinApplied|BenchDonorTemplate|BenchFrames|BenchMemory|BenchTrace|BenchImpact|BenchLethalImpact|BenchOpeningCutoff|BenchSkippedDefault|FirstDraw fewest|OpeningAssets:|ScoutFrame/.test(
            l,
          ),
        )
        .join("\n"),
    );
    console.log(arm, "cacheKiB", cacheKiB, "issues", issues);
    return {
      arm,
      slot,
      branch: checked.branch,
      observations: checked.rows,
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
const fit = compareFit(rows);
console.log("Geometry and materials", fit);
const matchedOpening = rows[0].branch !== "invalid" && rows[0].branch === rows[1].branch;
console.log(
  matchedOpening ? "Matched opening" : "UNMATCHED, do not compare",
  rows.map((r) => r.branch),
  "raw candidate minus control hull (ms)",
  delta,
  output,
);
await Bun.write(
  join(output, "pair.json"),
  JSON.stringify({ openingPolicy, matchedOpening, fit, rows, delta }, null, 2),
);
process.exit(!matchedOpening || fit.faults.length || rows.some((row) => row.issues.length) ? 1 : 0);
