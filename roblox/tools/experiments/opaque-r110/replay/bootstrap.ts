// Restore the source-only Studio harnesses without launching Studio or replacing runs.
import assert from "node:assert/strict";
import { constants, copyFileSync, existsSync, mkdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
const [mode, file, extra] = process.argv.slice(2);
assert(
  !extra &&
    (mode === "--fixed"
      ? !!file
      : !file && ["--install", "--check", "--check-r110"].includes(mode)),
  "bootstrap.ts --install | --fixed <stock-r111.rbxl> | --check-r110 | --check",
);
const pack = import.meta.dir;
const base = "artifacts/performance";
const fixed = join(base, "superstress-rise-release/SloppyTanks.rbxl");
const stock111 = "1fd0300e0e53e0925eee7b20cd70e66020af9878eae9311966aa16cb7980ab5f";
const pin = (path: string, expected: string) => {
  const actual = new Bun.CryptoHasher("sha256").update(readFileSync(path)).digest("hex");
  assert.equal(actual, expected, "Unexpected file: " + path);
};
const manifest: Record<string, Record<string, string>> = JSON.parse(
  readFileSync(join(pack, "sources.json"), "utf8"),
);
for (const [path, sha] of Object.entries(manifest.tracked)) pin(path, sha);
const files: [string, string, string][] = [];
for (const [path, sha] of Object.entries(manifest.fixtures)) {
  const from = join(pack, "fixtures", path),
    to = join(base, path);
  pin(from, sha);
  if (mode !== "--install" || existsSync(to)) pin(to, sha);
  files.push([from, to, sha]);
}
function copy(from: string, to: string, sha: string) {
  if (!existsSync(to)) {
    mkdirSync(dirname(to), { recursive: true });
    copyFileSync(from, to, constants.COPYFILE_EXCL);
  }
  pin(to, sha);
}
if (mode === "--install") {
  for (const item of files) copy(...item);
  console.log("Verified", files.length, "replay files under", base);
  process.exit(0);
}
if (mode === "--fixed") {
  pin(file, stock111);
  copy(file, fixed, stock111);
  console.log("Verified stock r111", fixed, stock111);
  process.exit(0);
}
// No launch slots. The measured adapters enter the tracked '--check' branch
// before StudioClient is instantiated. Run each in a fresh Bun process.
function check(driver: string, args: string[], flags: Record<string, string>) {
  const env = { ...process.env };
  for (const name of Object.keys(env)) if (name.startsWith("BENCH_")) delete env[name];
  console.log("Checking", driver);
  const result = Bun.spawnSync(
    [process.execPath, join(base, driver, "run.ts"), "--check", ...args],
    {
      stdout: "inherit",
      stderr: "inherit",
      env: { ...env, ...flags },
    },
  );
  assert(result.success, driver + " did not compile");
}
const village = { BENCH_TIER: "low", BENCH_OPENING_TRACE: "1" };
const auto = { BENCH_TIER: "auto", BENCH_VIDEO: "1" };
check("village-donor-ab", ["AB", "all"], village);
check("village-donor-times", ["BA", "all"], village);
check("stresstest-donor-ab", ["AB"], auto);
check("superstress-donor-ab-v2", ["BA"], auto);
check("superstress-rise", ["AB"], auto);
if (mode === "--check") {
  pin(fixed, stock111);
  check("superstress-fixed", [fixed, stock111, "AB"], auto);
}
