// Compose Edit scripts only. Keep the source place and both upstream kits unchanged.
import assert from "node:assert/strict";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { installer } from "../opaque125-kit/install.ts";

const build = "artifacts/performance/opaque125-build";
const out = "artifacts/performance/opaque125-stage-build";
const read = (file: string) => readFileSync(file, "utf8");
const manifest = JSON.parse(read(join(build, "report.json")));
const bytes = readFileSync(join(build, "B.rbxl"));
assert.equal(new Bun.CryptoHasher("sha256").update(bytes).digest("hex"), manifest.B);
assert.equal(manifest.sourceHash, "ec1d48784f5fdbc3");
assert.equal(manifest.report.length, 125);

const marker = 'installSoloArrival("Neighborhood")';
function insert(base: string, patch: string) {
  const segments = base.split(marker);
  assert.equal(segments.length, 2, "unexpected Solo installer");
  return segments[0] + patch + "\n" + marker + segments[1];
}
const base = installer(true);
assert.equal(base, read(join(build, "packed.studio.luau")), "rebuild opaque125-kit");
const early = read(join(import.meta.dir, "../opaque125-early/overlap.studio.luau"));
function checkedParent(fault: boolean) {
  const overlap = early.replaceAll("__EARLY__", "true").replaceAll("__FAULT__", String(fault));
  const parent = insert(base, overlap);
  const file = fault ? "fault.studio.luau" : "early.studio.luau";
  assert.equal(parent, read(join(build, file)), "rebuild opaque125-early");
  return parent;
}
const normal = checkedParent(false);
const failure = checkedParent(true);
const stage = read(join(import.meta.dir, "stage.studio.luau"));
assert.equal(stage.split("__STAGED__").length, 2);
mkdirSync(out, { recursive: true });
for (const trial of ["control", "staged", "fault"]) {
  const path = join(out, trial + ".studio.luau");
  const script = insert(
    trial === "fault" ? failure : normal,
    stage.replace("__STAGED__", String(trial !== "control")),
  );
  writeFileSync(path, script);
  console.log(path);
}
