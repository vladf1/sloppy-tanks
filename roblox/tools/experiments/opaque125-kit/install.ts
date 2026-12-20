// Build Edit-mode fixtures from pins and independently recomputed house counts.
import { readFileSync } from "node:fs";
import { join } from "node:path";
const src = (file: string) => join(import.meta.dir, file);
const read = (file: string) => readFileSync(src(file), "utf8");
function run(file: string) {
  const r = Bun.spawnSync(["lune", "run", src(file)], { stderr: "inherit" });
  if (!r.success) throw Error(file + " failed");
  return r.stdout.toString();
}
const stats = JSON.parse(run("inventory.luau"));
const manifest = JSON.parse(read("inventory.json"));
const index = JSON.parse(run("index.luau"));
const targets = Object.fromEntries(
  manifest.report.map(({ owner, group, chunk, sources, bodies, uri, hash }) => {
    const key = owner + "/c" + chunk;
    const expected = index.parts[key];
    if (
      !expected ||
      expected.group !== group ||
      hash !== expected.hash ||
      hash !== stats.shards[group] ||
      !/^rbxassetid:\/\/[1-9]\d+$/.test(uri) ||
      JSON.stringify([sources, bodies]) !== JSON.stringify([expected.sources, expected.bodies])
    )
      throw Error("wrong donor source " + key);
    return [key, { chunk, sources, bodies, uri, texture: expected.texture }];
  }),
);
const focus = Object.keys(targets)
  .filter((key) => /^(78|85)\//.test(key))
  .sort();
if (
  manifest.sourceHash !== stats.source ||
  Object.keys(targets).length !== 125 ||
  focus.join() !== "78/c1,78/c2,85/c25,85/c26,85/c27" ||
  manifest.report.length !== stats.skins ||
  stats.hybridIds !== 1061 ||
  new Set(manifest.report.map((r) => r.uri)).size !== stats.skins
)
  throw Error("wrong donor inventory");
const proofIds = stats.hybridIds - stats.skins;
if (proofIds !== 936 || stats.raw !== 936 || stats.joints !== 1085)
  throw Error("unexpected hybrid data");
const soloFull = read("gate.studio.luau")
  .replaceAll("__HYBRID_PARTS__", String(stats.hybrid))
  .replaceAll("__PER_HOUSE__", JSON.stringify(stats.perHouse))
  .replaceAll("__SKINS__", String(stats.skins))
  .replaceAll("__TARGETS__", JSON.stringify(targets))
  .replaceAll("__HYBRID_IDS__", String(proofIds))
  .replaceAll("__STOCK_IDS__", String(stats.stockIds));

export function installer(packed: boolean) {
  return [
    "local NO_HOUSES = false",
    'assert(game.PlaceId == 0 and game:GetService("RunService"):IsEdit())',
    'assert(game:GetService("ServerStorage"):FindFirstChild("LocalBenchPages"))',
    'assert(workspace:GetAttribute("TestPackedHouses") == nil, "use an unmodified local copy")',
    'workspace:SetAttribute("Level", nil)',
    'workspace:SetAttribute("TestPackedHouses", ' + packed + ")",
    'workspace:SetAttribute("TestHybridHouses", ' + packed + ")",
    'workspace:SetAttribute("TestPacedHouseAssets", false)',
    'workspace:SetAttribute("TestEarlyTextures", false)',
    readFileSync("roblox/tests/house_solo_arrival.studio.luau", "utf8"),
    soloFull,
    packed ? read("bake.studio.luau") : "",
    'installSoloArrival("Neighborhood")',
    readFileSync("roblox/tests/house_cold_ab.studio.luau", "utf8"),
  ].join("\n");
}
