// Regenerates roblox/src/shared/LevelData.luau, NeighborhoodData.luau,
// GameData.luau, ReliefData.luau and Meshes/ (the mesh indexes), and roblox/build/meshes/ (the mesh and
// texture bytes, one binary model per group, for ServerStorage.MeshBytes) from
// crates/core's and crates/render's layouts, rules and models: builds the standalone
// exporter crate (into the repository's target directory) and writes its output. Run from
// anywhere: `bun roblox/tools/export-levels.ts`.
//
// `--check` writes nothing: it exits 1 if a checked-in module differs from what the Rust
// game generates now, naming each. `--check --assets` also exports the meshes and
// textures (ignored build outputs) and fails if any uploaded model or image is older
// than them (`upload-models.ts` and `upload-images.ts` then upload the new ones).

import { existsSync, readdirSync, readFileSync, unlinkSync } from "node:fs";
import { join, relative } from "node:path";

const roblox = join(import.meta.dir, "..");
const crate = join(import.meta.dir, "export-levels");
const target = join(roblox, "..", "target");
const exporter = join(target, "release", "sloppy-roblox-export");
const check = process.argv.includes("--check");
const checkAssets = check && process.argv.includes("--assets");
const houseHybrid = process.argv.includes("--house-hybrid");

// While the crates it reads have uncommitted edits, the exporter builds incrementally,
// which takes a fraction of the compiler work after each edit and writes the same bytes.
// A clean checkout builds plainly, so Kache can restore the crates another worktree
// compiled, which it cannot do for incremental builds.
// So does one where Git cannot say, as in a source archive.
function cratesEdited(): boolean {
  try {
    const status = Bun.spawnSync(["git", "status", "--porcelain", "--", "crates"], {
      cwd: join(roblox, ".."),
    });
    return status.success && status.stdout.length > 0;
  } catch {
    return false; // Git is not installed.
  }
}

const build = Bun.spawnSync(["cargo", "build", "--release", "--quiet"], {
  cwd: crate,
  env: {
    ...process.env,
    CARGO_TARGET_DIR: target,
    ...(cratesEdited() ? { CARGO_PROFILE_RELEASE_INCREMENTAL: "true" } : {}),
  },
  stdout: "inherit",
  stderr: "inherit",
});
if (build.exitCode !== 0) {
  process.exit(build.exitCode ?? 1);
}

// Every level's cover into LevelData, and the Neighborhood's scenery (streets, driveways,
// lots, house fronts and roofs) into NeighborhoodData, and the rules and tuning
// (balance, maps, bots, cameras) into GameData, and the Neighborhood's ground
// heights into ReliefData. These are checked in.
const stale: string[] = [];
for (const [args, file] of [
  [[], "LevelData.luau"],
  [["--neighborhood"], "NeighborhoodData.luau"],
  [["--game-data"], "GameData.luau"],
  [["--relief"], "ReliefData.luau"],
] as const) {
  const run = Bun.spawnSync([exporter, ...args], { stderr: "inherit" });
  if (run.exitCode !== 0) {
    process.exit(run.exitCode ?? 1);
  }
  const output = join(roblox, "src", "shared", file);
  if (check) {
    const current = existsSync(output) ? readFileSync(output) : undefined;
    if (!current || !Buffer.from(run.stdout).equals(current)) {
      stale.push(relative(join(roblox, ".."), output));
      if (current) showDifferences(current.toString(), run.stdout.toString());
    }
    continue;
  }
  await Bun.write(output, run.stdout);
  console.log(`Wrote ${output}`);
}

if (check && !checkAssets) {
  report();
}

// Prints the first lines that differ between a checked-in module and the generated one,
// so a CI log shows what changed.
function showDifferences(checkedIn: string, generated: string) {
  const before = checkedIn.split("\n");
  const after = generated.split("\n");
  let shown = 0;
  for (let line = 0; line < Math.max(before.length, after.length) && shown < 10; line++) {
    if (before[line] === after[line]) continue;
    console.error(`line ${line + 1}:\n  - ${before[line] ?? ""}\n  + ${after[line] ?? ""}`);
    shown++;
  }
}

// Names what the Rust game has moved on from, and exits: 1 if anything is stale.
function report(): never {
  if (stale.length === 0) {
    console.log("The Roblox port's generated data matches the Rust game.");
    process.exit(0);
  }
  console.error("Stale against the Rust game:");
  for (const entry of stale) console.error(`  ${entry}`);
  console.error(
    "Run `bun roblox/tools/export-levels.ts` and commit the modules; upload changed assets " +
      "with `bun roblox/tools/upload-models.ts` and `bun roblox/tools/upload-images.ts`.",
  );
  process.exit(1);
}

// The original's meshes (tanks, cover, scenery, pickups, textures): small index modules
// under Meshes/, and their bytes as binary models under build/meshes/, which
// `studio.ts sync` loads into the place's ServerStorage. Git ignores both: they are
// rebuilt from the Rust models.
const meshes = join(roblox, "src", "meshes");
const bytes = join(roblox, "build", "meshes");
const run = Bun.spawnSync(
  [
    exporter,
    "--meshes",
    meshes,
    bytes,
    join(roblox, "assets", "images.json"),
    ...(houseHybrid ? ["--house-hybrid"] : []),
  ],
  { stdout: "inherit", stderr: "inherit" },
);
if (run.exitCode !== 0) {
  process.exit(run.exitCode ?? 1);
}
console.log(`Wrote ${meshes} and ${bytes}`);

// Clear obsolete outputs when regenerating an existing checkout as well as a fresh one.
const retiredMapFile = /_(?:StressTest|Superstress)(?:_\d+)?(?:[._]|$)/;
for (const directory of [
  meshes,
  bytes,
  join(roblox, "build", "models"),
  join(roblox, "build", "images"),
]) {
  if (!existsSync(directory)) continue;
  for (const entry of readdirSync(directory, { withFileTypes: true })) {
    if (entry.isFile() && retiredMapFile.test(entry.name)) {
      unlinkSync(join(directory, entry.name));
    }
  }
}


// The uploads each record the hash of what they were made from; compare them with this
// export.
if (checkAssets) {
  for (const tool of ["upload-models.ts", "upload-images.ts"]) {
    const dry = Bun.spawnSync(["bun", join(import.meta.dir, tool), "--check"], {
      stdout: "pipe",
      stderr: "inherit",
    });
    const output = dry.stdout.toString().trim();
    console.log(output);
    if (dry.exitCode !== 0) stale.push(`uploads behind the export (${tool}): ${output}`);
  }
  report();
}
