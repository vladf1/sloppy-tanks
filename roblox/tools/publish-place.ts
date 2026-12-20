// bun roblox/tools/publish-place.ts [--dry-run] [--opening-models] [--compact-stress] [--local-scout-hull]
// Build and validate the actual upload even on a dry run. Only the live run
// reads the experience's Assets read/write key.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join, resolve } from "node:path";
import { collectMeshFiles } from "./studio.ts";
import { modelSource } from "./cache-models.ts";
import openingGroups from "./opening-models.json";

const ROOT = join(import.meta.dir, "..");
const PROJECT = join(ROOT, "build", "publish.project.json");
const PLACE_FILE = join(ROOT, "build", "SloppyTanks.rbxl");
const KEY_FILE =
  process.env.ROBLOX_PLACE_API_KEY_FILE ?? join(homedir(), "roblox-sloppy-tanks-place-api-key.txt");
const PLACE_ID = "138977177082568";
const ASSET = "assets/" + PLACE_ID;
const MOST_BYTES = 100 * 1024 * 1024;
const UPLOAD_TIMEOUT_MS = 180_000;
const PROCESSING_TIMEOUT_MS = 180_000;
const SCOUT_HULL = { hash: "84c41f3ee9cf165c", chunk: 2, offset: 111429, bytes: 26914 };
const NEIGHBORHOOD_HOUSE = {
  hash: "724b8f580074de7e",
  chunk: 68,
  offset: 3393030,
  bytes: 92256,
};

function run(cmd: string[]) {
  const result = Bun.spawnSync(cmd, {
    cwd: ROOT,
    stdout: "inherit",
    stderr: "inherit",
    timeout: 300_000,
  });
  if (!result.success) throw new Error(cmd[0] + " failed");
}

// Include only the approved assets, even if a local cache holds other maps.
export function openingModels(root = ROOT) {
  const models: Record<string, { $path: string }> = {};
  for (const name of openingGroups) {
    const path = join(root, "build/opening-models", name + ".rbxm");
    if (!existsSync(path)) throw new Error("Missing opening model " + path);
    modelSource(name, root);
    models[name] = { $path: path };
  }
  return { $className: "Folder", ...models };
}

// Only the two stress maps ship enough local geometry to justify decoding it.
// Keep the export and Studio sync raw. Rojo decodes BinaryString's Base64 at
// build time, leaving just the Zstd frame in each page's server-only attribute.
const STRESS_GROUP = /^(Bodies|Cover|Scenery)_(StressTest|Superstress)$/;

function readPages(path: string) {
  const { success, stdout } = Bun.spawnSync(["lune", "run", "tools/read-pages.luau", path], {
    cwd: ROOT,
    stderr: "inherit",
    timeout: 30_000,
  });
  if (!success) throw new Error("Cannot read mesh pages " + path);
  return stdout;
}

function packedChunk(stdout: Buffer, source: typeof SCOUT_HULL, label: string) {
  const end = stdout.indexOf(10);
  if (end < 0) throw new Error("Missing " + label + " mesh page index");
  const { hash, pages } = JSON.parse(stdout.toString("utf8", 0, end));
  if (hash !== source.hash) return undefined;
  const start = end + 1 + source.offset;
  const finish = start + source.bytes;
  const missing = () => new Error("Missing " + label + " data");
  if (!Array.isArray(pages)) throw missing();
  let pageStart = end + 1;
  for (const [index, page] of pages.entries()) {
    if (page?.[0] !== "P" + String(index + 1).padStart(3, "0")) throw missing();
    const size = page[1];
    if (!Number.isSafeInteger(size) || size <= 0) throw missing();
    pageStart += size;
  }
  if (pageStart !== stdout.length || finish > pageStart) throw missing();
  return {
    $className: "Folder",
    $attributes: {
      Hash: hash,
      Chunk: source.chunk,
      Bytes: { BinaryString: stdout.subarray(start, finish).toString("base64") },
    },
  };
}

// Pin the sources that were compared with their uploaded meshes. Other exports
// use the ordinary mesh path.
export function packedScoutHull(stdout: Buffer) {
  return packedChunk(stdout, SCOUT_HULL, "Scout hull");
}

export function packedNeighborhoodHouse(stdout: Buffer) {
  return packedChunk(stdout, NEIGHBORHOOD_HOUSE, "Neighborhood house 82");
}

export function compactPages(stdout: Buffer) {
  const end = stdout.indexOf(10);
  if (end < 0) throw new Error("Missing mesh page index");
  const { hash, pages } = JSON.parse(stdout.toString("utf8", 0, end));
  const group: Record<
    string,
    { $className: "Folder"; $attributes: { Size: number; Zstd: { BinaryString: string } } }
  > = {};
  let start = end + 1;
  for (const [name, size] of pages) {
    if (!/^P\d{3}$/.test(name) || group[name] || !Number.isSafeInteger(size) || size <= 0) {
      throw new Error("Invalid mesh page " + name);
    }
    const raw = stdout.subarray(start, start + size);
    const packed = Bun.zstdCompressSync(raw, { level: 18 });
    group[name] = {
      $className: "Folder",
      $attributes: { Size: size, Zstd: { BinaryString: Buffer.from(packed).toString("base64") } },
    };
    start += size;
  }
  if (start !== stdout.length) throw new Error("Wrong mesh page sizes");
  return { $className: "Folder", $attributes: { Hash: hash }, ...group };
}

function build(withOpeningModels: boolean, compact: boolean, localScoutHull: boolean) {
  mkdirSync(join(ROOT, "build"), { recursive: true });
  const project = JSON.parse(
    readFileSync(join(ROOT, "default.project.json"), "utf8"),
    (key, value) => (key === "$path" ? resolve(ROOT, value) : value),
  );
  // Match Studio's group selection and runtime names, including *.data.rbxm.
  project.tree.ServerStorage.MeshBytes = {
    $className: "Folder",
    ...Object.fromEntries(
      collectMeshFiles().map(({ name, path }) => [
        name,
        compact && STRESS_GROUP.test(name) ? compactPages(readPages(path)) : { $path: path },
      ]),
    ),
  };
  const tankBytes = join(ROOT, "build/meshes/Tanks.rbxm");
  if (localScoutHull && existsSync(tankBytes)) {
    const scoutHull = packedScoutHull(readPages(tankBytes));
    if (scoutHull) project.tree.ServerStorage.OpeningScoutHull = scoutHull;
  }
  const neighborhoodBytes = join(ROOT, "build/meshes/Cover_Neighborhood.rbxm");
  if (existsSync(neighborhoodBytes)) {
    const house = packedNeighborhoodHouse(readPages(neighborhoodBytes));
    if (house) project.tree.ServerStorage.OpeningHouse82 = house;
  }
  if (withOpeningModels) project.tree.ServerStorage.OpeningModels = openingModels();
  writeFileSync(PROJECT, JSON.stringify(project));
  run(["rojo", "build", PROJECT, "-o", PLACE_FILE]);
  const file = Bun.file(PLACE_FILE);
  if (!file.size || file.size > MOST_BYTES) throw new Error("Invalid place size " + file.size);
  const check = ["lune", "run", "tools/check-place.luau", PLACE_FILE];
  if (withOpeningModels) check.push("--opening-models");
  if (compact) check.push("--compact-stress");
  run(check);
  return file;
}

export async function publish(
  file: Blob,
  key: string,
  request: (url: string, init: RequestInit) => Promise<Response> = fetch,
) {
  if (!key) throw new Error("Missing Roblox API key");
  async function call(path: string, signal: AbortSignal, body?: FormData) {
    const response = await request("https://apis.roblox.com/assets/v1/" + path, {
      method: body ? "PATCH" : "GET",
      headers: { "x-api-key": key },
      body,
      signal,
      redirect: "error",
    });
    if (!response.ok) throw new Error("Roblox " + path + " returned HTTP " + response.status);
    return await response.json();
  }
  const body = new FormData();
  body.set(
    "request",
    JSON.stringify({ assetId: Number(PLACE_ID), assetType: "Place", published: true }),
  );
  body.set(
    "fileContent",
    new Blob([file], { type: "application/octet-stream" }),
    "SloppyTanks.rbxl",
  );
  const job = await call(ASSET, AbortSignal.timeout(UPLOAD_TIMEOUT_MS), body);
  if (typeof job.path !== "string" || !/^operations\/[A-Za-z0-9._-]+$/.test(job.path))
    throw new Error("Missing operation");
  // A slow upload must leave a full window for Roblox to process it.
  // Share this deadline across polls so a pending operation stays bounded.
  const processing = AbortSignal.timeout(PROCESSING_TIMEOUT_MS);
  for (;;) {
    const status = await call(job.path, processing);
    if (status.error) throw new Error("Publish failed for " + job.path);
    if (status.done) {
      const result = status.response;
      if (result?.path !== ASSET || result.isPublished !== true || !result.revisionId)
        throw new Error("Roblox did not confirm publication of " + ASSET);
      return result.revisionId;
    }
    await Bun.sleep(500);
  }
}

if (import.meta.main) {
  const file = build(
    process.argv.includes("--opening-models"),
    process.argv.includes("--compact-stress"),
    process.argv.includes("--local-scout-hull"),
  );
  console.log("Built and validated " + file.size + " bytes");
  if (!process.argv.includes("--dry-run")) {
    const revision = await publish(file, readFileSync(KEY_FILE, "utf8").trim());
    console.log("Published place " + PLACE_ID + " revision " + revision);
  }
}
