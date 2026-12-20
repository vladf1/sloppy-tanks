// Local build only. Reuse a successful prepare.ts result and publish a report only on full verification.
import assert from "node:assert/strict";
import { readFileSync, statSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
const base = resolve("artifacts/performance/opaque125-build");
const out = resolve("artifacts/performance/opaque-delta-build");
const input = join(out, "plan.json");
const project = join(out, "trial.project.json");
const plan = JSON.parse(readFileSync(input, "utf8"));
function digest(path: string) {
  return new Bun.CryptoHasher("sha256").update(readFileSync(path)).digest("hex");
}
for (const [path, pin] of [
  [project, plan.project],
  [join(base, "A.rbxl"), plan.stock],
  [join(base, "B.rbxl"), plan.control],
  [join(base, "packed.studio.luau"), plan.installer],
  [join(base, "LocalBenchPages/Metadata.luau"), plan.metadata],
  [join(out, "LocalBenchSkinCook.luau"), plan.cook],
])
  assert.equal(digest(path), pin, path);
const candidate = join(out, "B.rbxl");
for (const cmd of [
  ["rojo", "build", project, "-o", candidate],
  ["lune", "run", "roblox/tools/check-place.luau", candidate, "--compact-stress"],
  ["lune", "run", join(import.meta.dir, "verify.luau")],
]) {
  const r = Bun.spawnSync(cmd, { stdout: "inherit", stderr: "inherit" });
  assert(r.success, cmd[0] + " failed");
}
const stock = statSync(join(base, "A.rbxl")).size,
  control = statSync(join(base, "B.rbxl")).size,
  binary = statSync(candidate).size;
const sizes = {
  stock,
  control,
  binary,
  originalGrowth: control - stock,
  deltaGrowth: binary - stock,
  saved: control - binary,
};
writeFileSync(
  join(out, "report.json"),
  JSON.stringify({ ...plan, delta: digest(candidate), sizes }, null, 2),
);
console.log(sizes);
