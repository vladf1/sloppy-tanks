import { mkdir, readdir, stat } from "node:fs/promises";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { join } from "node:path";

// Offline only. Pass a folder of edited WAV masters named after their runtime cues.
// A folder containing only the changed cues leaves the rest of the bank untouched.
const directory = process.argv[2];
if (!directory) throw new Error("Usage: bun run generate:audio <master-directory>");
const output = new URL("../public/audio/", import.meta.url);
await mkdir(output, { recursive: true });
for (const file of await readdir(directory)) {
  if (!file.endsWith(".wav")) continue;
  const name = file.slice(0, -4);
  const target = new URL(`${name}.mp3`, output);
  const result = spawnSync("ffmpeg", [
    "-hide_banner",
    "-loglevel",
    "error",
    "-y",
    "-i",
    join(directory, file),
    "-c:a",
    "libmp3lame",
    "-q:a",
    name === "battle" || name.startsWith("battle-") || name === "garage" ? "4" : "2",
    "-map_metadata",
    "-1",
    "-id3v2_version",
    "0",
    "-write_id3v1",
    "0",
    fileURLToPath(target),
  ]);
  if (result.error || result.status !== 0)
    throw new Error(
      `Offline audio encoding requires FFmpeg with libmp3lame: ${result.error?.message ?? result.stderr.toString()}`,
    );
  console.log(`${name}.mp3: ${(await stat(target)).size} bytes`);
}
