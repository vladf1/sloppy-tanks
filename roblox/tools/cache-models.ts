// STUDIO_SLOT=<local slot> bun roblox/tools/cache-models.ts [group ...]
// Refresh server-only MeshPart templates from uploaded assets in a local Studio
// in Edit. Run the mesh export first. With no arguments refresh all opening groups.
import { createHash, randomUUID } from "node:crypto";
import { mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { StudioClient, slotOf } from "./studio.ts";
import openingGroups from "./opening-models.json";

const ROOT = join(import.meta.dir, "..");
// Keep each response below StudioMCP's text limit and on a Base64 boundary.
const BLOCK = 3 * 32768;

export function modelSource(name: string, root = ROOT) {
  const { groups } = JSON.parse(readFileSync(join(root, "assets/models.json"), "utf8"));
  if (!/^[A-Za-z0-9_]+$/.test(name) || !Object.hasOwn(groups, name)) {
    throw Error(`Unknown model group ${name}`);
  }
  const { assetId, version, hash, module, bytes } = groups[name];
  if (
    typeof assetId !== "string" ||
    !/^[1-9]\d*$/.test(assetId) ||
    !Number.isSafeInteger(Number(assetId)) ||
    typeof version !== "string" ||
    !/^[1-9]\d*$/.test(version) ||
    typeof hash !== "string" ||
    !/^[0-9a-f]{64}$/.test(hash) ||
    typeof module !== "string" ||
    !/^[0-9a-f]{16}$/.test(module)
  )
    throw Error(`Invalid manifest entry for ${name}`);

  const index = readFileSync(join(root, "src/meshes", name + ".luau"), "utf8");
  const rows = /^\tchunks = \{\n([\s\S]*?)\n\t\},$/m.exec(index)?.[1].split("\n");
  if (!rows || /^\thash = "([0-9a-f]+)",$/m.exec(index)?.[1] !== module) {
    throw Error(`Missing or stale module for ${name}`);
  }
  const data: number[] = [];
  for (const [i, row] of rows.entries()) {
    if (!/^\t\t\{ \d+, \d+, .+ \},$/.test(row)) throw Error(`Invalid ${name} chunk ${i + 1}`);
    if (row.includes(", data = true")) data.push(i + 1);
    else if (!row.includes(", box = {")) throw Error(`Missing ${name} chunk bounds`);
  }
  const count = rows.length - data.length;
  if (!count) throw Error(`No meshes in ${name}`);
  const glb = readFileSync(join(root, "build/models", name + ".glb"));
  if (glb.length !== bytes || createHash("sha256").update(glb).digest("hex") !== hash) {
    throw Error(`Stale GLB for ${name}`);
  }
  return { name, assetId, version, hash, module, data, count };
}

type Source = ReturnType<typeof modelSource>;
type Run = (code: string) => Promise<string>;

async function download(model: Source, run: Run): Promise<Buffer> {
  const { name, assetId, version, hash, module, data, count } = model;
  const token = randomUUID().replaceAll("-", "");
  const folder = "SloppyModelCache_" + token;
  const find = `local saved = game.ServerStorage:FindFirstChild("${folder}")
if saved then assert(saved:IsA("Folder") and saved:GetAttribute("Token") == "${token}") end`;
  try {
    // The imported model stays unparented. Publish only the encoded bytes
    // to the temporary folder after inspecting every descendant.
    const info = await run(`
assert(game:GetService("RunService"):IsEdit(), "Studio must be in Edit")
local model = game:GetService("InsertService"):LoadAsset(${assetId})
local cache = Instance.new("Folder")
cache.Name = "${name}"
cache:SetAttribute("Hash", "${module}")
cache:SetAttribute("AssetId", ${assetId})
cache:SetAttribute("Version", "${version}")
cache:SetAttribute("SourceHash", "${hash}")
local expected = {}
for i = 1, ${count + data.length} do expected["c" .. i] = true end
for _, i in {${data.join(",")}} do expected["c" .. i] = nil end
local n = 0
for _, part in model:GetDescendants() do
    if part:IsA("MeshPart") then
        assert(expected[part.Name] and #part:GetChildren() == 0, "Unexpected mesh " .. part.Name)
        assert(part.MeshContent.Uri and part.MeshContent.Uri:match("^rbxassetid://[1-9]%d*$"), part.Name)
        expected[part.Name] = nil
        n += 1
        part.Parent = cache
    else
        assert(part:IsA("Model") or part:IsA("Folder"), "Unexpected " .. part.ClassName)
    end
end
model:Destroy()
assert(n == ${count} and next(expected) == nil, "Incomplete ${name} upload")
local bytes = game:GetService("SerializationService"):SerializeInstancesAsync({cache})
cache:Destroy()
local encoded = game:GetService("EncodingService"):Base64Encode(bytes)
local saved = Instance.new("Folder")
saved.Name = "${folder}"
saved:SetAttribute("Token", "${token}")
for i = 0, buffer.len(encoded) - 1, ${BLOCK} do
    local block = Instance.new("StringValue")
    block.Name = tostring(i)
    block.Value = buffer.readstring(encoded, i, math.min(${BLOCK}, buffer.len(encoded) - i))
    block.Parent = saved
end
assert(not game.ServerStorage:FindFirstChild(saved.Name))
saved.Parent = game.ServerStorage
-- Expire this exact instance even if the reader disconnects.
task.delay(600, function() saved:Destroy() end)
return game.HttpService:JSONEncode({n, buffer.len(bytes)})`);
    const [parts, size] = JSON.parse(info);
    if (parts !== count || !Number.isSafeInteger(size) || size < 41 || size > 64 * 1024 * 1024) {
      throw Error(`Invalid ${name} part count or size`);
    }
    const length = Math.ceil(size / 3) * 4;
    const blocks: string[] = [];
    for (let i = 0; i < length; i += BLOCK) {
      const text = await run(`${find}\nreturn saved["${i}"].Value`);
      if (text.length !== Math.min(BLOCK, length - i) || !/^[A-Za-z0-9+/]+={0,2}$/.test(text)) {
        throw Error(`Invalid ${name} transfer at ${i}`);
      }
      blocks.push(text);
    }
    const bytes = Buffer.from(blocks.join(""), "base64");
    if (
      bytes.length !== size ||
      bytes.toString("latin1", 0, 16) !== "<roblox!\x89\xff\r\n\x1a\n\0\0" ||
      bytes.readUInt32LE(16) !== 2 ||
      bytes.readUInt32LE(20) !== count + 1 ||
      bytes.toString("latin1", size - 9) !== "</roblox>"
    ) {
      throw Error(`Invalid ${name} RBXM signature or count`);
    }
    return bytes;
  } finally {
    const done = await run(`${find}\nif saved then saved:Destroy() end\nreturn "removed"`);
    if (done !== "removed") throw Error(`Studio cleanup failed for ${folder}`);
  }
}

export async function cacheModel(model: Source, run: Run, root = ROOT) {
  const bytes = await download(model, run);
  // A refresh may span many MCP calls. Do not install a stale result or
  // expose a partial file to a concurrent place build.
  if (JSON.stringify(modelSource(model.name, root)) !== JSON.stringify(model))
    throw Error(`${model.name} changed during refresh`);
  const dir = join(root, "build/opening-models");
  mkdirSync(dir, { recursive: true });
  const path = join(dir, model.name + ".rbxm");
  const temp = path + "." + randomUUID() + ".tmp";
  try {
    writeFileSync(temp, bytes, { flag: "wx" });
    renameSync(temp, path);
  } finally {
    rmSync(temp, { force: true });
  }
}

async function main(names: string[]) {
  const models = [...new Set(names.length ? names : openingGroups)].map((name) =>
    modelSource(name),
  );
  const slot = Number(process.env.STUDIO_SLOT);
  if (!Number.isSafeInteger(slot) || slot <= 1)
    throw Error("Set STUDIO_SLOT to a local Studio slot in Edit");
  const client = new StudioClient();
  try {
    await client.start();
    // The MCP proxy can answer before the Studio slot has registered.
    for (let i = 0; i < 36; i++) {
      if ((await client.studios()).some((studio) => slotOf(studio) === slot)) break;
      await Bun.sleep(500);
    }
    const studio = await client.studio();
    if (studio.persistedToCloud || slotOf(studio) !== slot)
      throw Error("Expected local Studio slot " + slot);
    const run: Run = async (code) => {
      const result = await client.call("execute_luau", {
        datamodel_type: "Edit",
        code: "assert(game.PlaceId == 0)\n" + code,
      });
      const text = result.content?.map((part: { text: string }) => part.text).join("\n") ?? "";
      if (result.isError) throw Error(text.slice(0, 400));
      return text;
    };
    for (const model of models) {
      await cacheModel(model, run);
      console.log(`Cached ${model.name} version ${model.version} (${model.count} MeshParts)`);
    }
  } finally {
    client.close();
  }
}

if (import.meta.main) {
  try {
    await main(process.argv.slice(2));
    process.exit(0);
  } catch (error) {
    console.error(error);
    process.exit(1);
  }
}
