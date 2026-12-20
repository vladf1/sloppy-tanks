// Offline source restoration and preflight only. Never calls Studio or publishes.
import assert from "node:assert/strict";
import { constants, copyFileSync, existsSync, mkdirSync, readFileSync, statSync } from "node:fs";
import { dirname, join } from "node:path";

const [mode, extra] = process.argv.slice(2);
assert(!extra && ["--snapshot", "--install", "--stock", "--check"].includes(mode),
  "bootstrap.ts --snapshot | --install | --stock | --check");
type Artifact = { path: string; sha256: string; size: number };
type Pins = {
  baseline: Artifact;
  candidate: Artifact;
  outputs: Record<string, string>;
  tracked: Record<string, string>;
  fixtures: Record<string, string>;
};
const kit = import.meta.dir;
const pins: Pins = JSON.parse(readFileSync(join(kit,"sources.json"),"utf8"));
const base = "artifacts/performance";
const experiment = join(base, "neighborhood-sills");
function verify(path: string, expected: string) {
  const hash = new Bun.CryptoHasher("sha256").update(readFileSync(path)).digest("hex");
  assert.equal(hash,expected,path+" differs from the measured input");
}
function verifyBinary({path,sha256,size}: Artifact) {
  assert.equal(statSync(path).size,size,path);
  verify(path,sha256);
}
function copy(source: string, target: string, expected: string) {
  if (!existsSync(target)) {
    mkdirSync(dirname(target), { recursive:true });
    copyFileSync(source,target,constants.COPYFILE_EXCL);
  }
  verify(target,expected);
}
for(const [path,hash] of Object.entries(pins.tracked)) verify(path,hash);
const files=Object.entries(pins.fixtures).map(([name,hash])=>{
  const source=join(kit,"fixtures",name);
  const target=join(base,name);
  verify(source,hash);
  if(name.endsWith(".ts")) new Bun.Transpiler({loader:"ts"}).transformSync(readFileSync(source,"utf8"));
  if(mode!=="--snapshot" && (mode!=="--install" || existsSync(target))) verify(target,hash);
  return {source,target,hash};
});
console.log("Verified",files.length,"fixture sources and",Object.keys(pins.tracked).length,"project sources");
if(mode==="--snapshot") process.exit(0);
if(mode==="--install") {
  for(const {source,target,hash} of files) copy(source,target,hash);
  console.log("Fixture sources restored under",base);
  process.exit(0);
}
if(mode==="--stock") {
  const file="roblox/build/SloppyTanks.rbxl";
  verifyBinary({...pins.baseline,path:file});
  assert(existsSync("roblox/build/publish.project.json"), "Generate the matching compact-stress dry run first");
  copy(file,pins.baseline.path,pins.baseline.sha256);
  console.log("Verified stock",pins.baseline);
  process.exit(0);
}
verifyBinary(pins.baseline);
verifyBinary(pins.candidate);
for(const [name,hash] of Object.entries(pins.outputs)) verify(join(experiment,name),hash);
const env={...process.env};
for(const key of Object.keys(env)) if(key.startsWith("BENCH_")) delete env[key];
for(const [driver,order,targets] of [
  ["run.ts","AB","pair"],
  ["breadth/run.ts","AB","all"],
  ["breadth/verified.ts","BA","all"],
]) {
  console.log("Offline preflight", driver);
  const check=Bun.spawnSync([process.execPath, join(experiment,driver),"--check",order,targets],{
    env:{...env,BENCH_OPENING_TRACE:"1",BENCH_TIER:"low",BENCH_VIDEO:targets==="pair"?"1":"0"},
    stdout:"inherit",stderr:"inherit"
  });
  assert(check.success, "preflight failed for "+driver);
}
