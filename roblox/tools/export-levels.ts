// Regenerates roblox/src/shared/LevelData.luau, NeighborhoodData.luau, WaterData.luau and Meshes/ (the
// mesh indexes), and roblox/build/meshes/ (the mesh and texture bytes, one binary model
// per group, for ServerStorage.MeshBytes) from crates/core's layouts and models: builds the standalone exporter crate (into the repository's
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
// lots, house fronts and roofs) into NeighborhoodData, and the creek's and the harbor's
// water regions, which the place fills with terrain water, into WaterData.
for (const [args, file] of [
  [[], "LevelData.luau"],
  [["--neighborhood"], "NeighborhoodData.luau"],
  [["--water"], "WaterData.luau"],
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

// The original's meshes (tanks, cover, scenery, pickups, textures): small index modules
// under Meshes/, and their bytes as binary models under build/meshes/, which
// `studio.ts sync` loads into the place's ServerStorage. Git ignores both: they are
// rebuilt from the Rust models.
const meshes = join(roblox, "src", "shared", "Meshes");
const bytes = join(roblox, "build", "meshes");
const run = Bun.spawnSync(
  [
    join(target, "release", "sloppy-roblox-export"),
    "--meshes",
    meshes,
    bytes,
    join(roblox, "assets", "images.json"),
  ],
  { stdout: "inherit", stderr: "inherit" },
);
if (run.exitCode !== 0) {
  process.exit(run.exitCode ?? 1);
}
console.log(`Wrote ${meshes} and ${bytes}`);
