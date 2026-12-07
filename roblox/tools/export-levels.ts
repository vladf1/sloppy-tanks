// Regenerates roblox/src/shared/LevelData.luau, NeighborhoodData.luau and Meshes/ from
// crates/core's layouts: builds the standalone exporter crate (into the repository's
// target directory) and writes its output. Run from anywhere: `bun roblox/tools/export-levels.ts`.

import { join } from "node:path";

const roblox = join(import.meta.dir, "..");
const crate = join(import.meta.dir, "export-levels");
const target = join(roblox, "..", "target");

const build = Bun.spawnSync(["cargo", "build", "--release", "--quiet"], {
  cwd: crate,
  env: { ...process.env, CARGO_TARGET_DIR: target },
  stdout: "inherit",
  stderr: "inherit",
});
if (build.exitCode !== 0) {
  process.exit(build.exitCode ?? 1);
}

// Every level's cover into LevelData, and the Neighborhood's scenery (streets, driveways,
// lots, house fronts and roofs) into NeighborhoodData.
for (const [args, file] of [
  [[], "LevelData.luau"],
  [["--neighborhood"], "NeighborhoodData.luau"],
] as const) {
  const run = Bun.spawnSync([join(target, "release", "sloppy-roblox-export"), ...args], {
    stderr: "inherit",
  });
  if (run.exitCode !== 0) {
    process.exit(run.exitCode ?? 1);
  }
  const output = join(roblox, "src", "shared", file);
  await Bun.write(output, run.stdout);
  console.log(`Wrote ${output}`);
}

// The original's meshes (tanks, cover, scenery) as module folders under Meshes/, which
// Git ignores: they are rebuilt from the Rust models.
const meshes = join(roblox, "src", "shared", "Meshes");
const run = Bun.spawnSync([join(target, "release", "sloppy-roblox-export"), "--meshes", meshes], {
  stdout: "inherit",
  stderr: "inherit",
});
if (run.exitCode !== 0) {
  process.exit(run.exitCode ?? 1);
}
console.log(`Wrote ${meshes}`);
