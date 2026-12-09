// Builds the place from this checkout with Rojo and publishes it to the live experience
// through Open Cloud, with no Studio and no screen: the Rojo build is the whole place
// (scripts, meshes and ServerStorage.MeshBytes), as File → Publish sends it.
//
//   bun roblox/tools/publish-place.ts [--dry-run]
//
// The key is read from ROBLOX_PLACE_API_KEY_FILE or
// ~/roblox-sloppy-tanks-place-api-key.txt (an Open Cloud key with universe-places:write
// for this experience); it is never printed. --dry-run builds and checks the file
// without publishing.
import { existsSync, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const ROOT = join(import.meta.dir, "..");
const PLACE_FILE = join(ROOT, "build", "SloppyTanks.rbxl");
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

async function build() {
  const rojo = Bun.spawn(["rojo", "build", "-o", PLACE_FILE], {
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
