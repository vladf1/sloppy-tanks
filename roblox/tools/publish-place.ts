// Builds the place from this checkout with Rojo and publishes it to the live experience
// through Open Cloud, with no Studio and no screen: the Rojo build is the whole place
// (scripts, meshes and ServerStorage.MeshBytes), as File → Publish sends it.
//
// ServerStorage.MeshBytes holds only the bytes the place reads, as `studio.ts sync`
// leaves them: an uploaded group keeps only its placements. With every group's bytes the
// place was about 73 MB, which every new server loads before its first player plays;
// with these, about 12.
//
//   bun roblox/tools/publish-place.ts [--dry-run]
//
// The key is read from ROBLOX_PLACE_API_KEY_FILE or
// ~/roblox-sloppy-tanks-place-api-key.txt (an Open Cloud key with universe-places:write
// for this experience); it is never printed. --dry-run builds and checks the file
// without publishing.
import {
  copyFileSync,
  existsSync,
  mkdirSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { collectMeshFiles } from "./studio.ts";

const ROOT = join(import.meta.dir, "..");
const BUILD = join(ROOT, "build");
const PLACE_FILE = join(BUILD, "SloppyTanks.rbxl");
// The mesh bytes to publish, and a copy of default.project.json that takes them from
// there (its paths made relative to build/, where it is written).
const PUBLISH_MESHES = join(BUILD, "publish-meshes");
const PUBLISH_PROJECT = join(BUILD, "publish.project.json");
const KEY_FILE =
  process.env.ROBLOX_PLACE_API_KEY_FILE ??
  join(homedir(), "roblox-sloppy-tanks-place-api-key.txt");
// The experience (universe) and its one place that File → Publish has published to.
const UNIVERSE_ID = "10782200379";
const PLACE_ID = "138977177082568";
// Open Cloud refuses place files over 100 MB.
const MOST_BYTES = 100 * 1024 * 1024;
const BUILD_LIMIT_MS = 300_000;
const UPLOAD_LIMIT_MS = 600_000;

// Stages the bytes the place reads under the names MeshData looks them up by (an
// uploaded group's `<group>.data.rbxm` as `<group>.rbxm`), and the project that maps
// them to ServerStorage.MeshBytes.
function stage() {
  rmSync(PUBLISH_MESHES, { recursive: true, force: true });
  mkdirSync(PUBLISH_MESHES, { recursive: true });
  const files = collectMeshFiles();
  if (files.length === 0) throw new Error("no mesh bytes: run bun roblox/tools/export-levels.ts");
  for (const file of files) copyFileSync(file.path, join(PUBLISH_MESHES, `${file.name}.rbxm`));
  const project = JSON.parse(readFileSync(join(ROOT, "default.project.json"), "utf8"));
  const rebase = (node: any) => {
    for (const [key, value] of Object.entries(node)) {
      if (key === "$path" && typeof value === "string") node[key] = join("..", value);
      else if (value && typeof value === "object") rebase(value);
    }
  };
  rebase(project.tree);
  project.tree.ServerStorage.MeshBytes.$path = "publish-meshes";
  writeFileSync(PUBLISH_PROJECT, JSON.stringify(project, null, 2));
}

async function build() {
  stage();
  const rojo = Bun.spawn(["rojo", "build", PUBLISH_PROJECT, "-o", PLACE_FILE], {
    cwd: ROOT,
    stdout: "inherit",
    stderr: "inherit",
  });
  const timer = setTimeout(() => rojo.kill(), BUILD_LIMIT_MS);
  const code = await rojo.exited;
  clearTimeout(timer);
  if (code !== 0) throw new Error(`rojo build exited with ${code}`);
}

async function publish(key: string): Promise<number> {
  const url =
    `https://apis.roblox.com/universes/v1/${UNIVERSE_ID}/places/${PLACE_ID}/versions` +
    "?versionType=Published";
  const response = await fetch(url, {
    method: "POST",
    headers: { "x-api-key": key, "Content-Type": "application/octet-stream" },
    body: Bun.file(PLACE_FILE),
    signal: AbortSignal.timeout(UPLOAD_LIMIT_MS),
  });
  const text = await response.text();
  if (!response.ok) throw new Error(`publish: ${response.status} ${text}`);
  return JSON.parse(text).versionNumber;
}

const dryRun = process.argv.includes("--dry-run");
if (!dryRun && !existsSync(KEY_FILE)) {
  throw new Error(`no API key at ${KEY_FILE} (set ROBLOX_PLACE_API_KEY_FILE)`);
}
await build();
const bytes = statSync(PLACE_FILE).size;
if (bytes > MOST_BYTES) {
  throw new Error(`${PLACE_FILE} is ${bytes} bytes, over Open Cloud's ${MOST_BYTES}`);
}
if (dryRun) {
  console.log(`built ${PLACE_FILE} (${(bytes / 1e6).toFixed(1)} MB); not published`);
} else {
  const version = await publish(readFileSync(KEY_FILE, "utf8").trim());
  console.log(`published version ${version} (${(bytes / 1e6).toFixed(1)} MB)`);
}
