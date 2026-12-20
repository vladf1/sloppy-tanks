// Extend only the generated packed Edit script. Never mutate the kit or its place.
import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { installer } from "../opaque125-kit/install.ts";
const out = "artifacts/performance/opaque125-build";
const base = installer(true);
assert.equal(base, readFileSync(join(out, "packed.studio.luau"), "utf8"), "rebuild the base kit");
const split = base.split('installSoloArrival("Neighborhood")');
assert.equal(split.length, 2, "unexpected Solo installer");
const add = readFileSync(join(import.meta.dir, "overlap.studio.luau"), "utf8");
for (const trial of ["late", "early", "fault"]) {
  const patch = add
    .replaceAll("__EARLY__", String(trial !== "late"))
    .replaceAll("__FAULT__", String(trial === "fault"));
  const path = join(out, trial + ".studio.luau");
  writeFileSync(path, split[0] + patch + '\ninstallSoloArrival("Neighborhood")' + split[1]);
  console.log(path);
}
