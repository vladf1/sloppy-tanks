// A uses the existing strict stock launch, B uses the staged early cook. Studio only.
import { readFileSync } from "node:fs";
import { plugin } from "bun";
const name="solo-batched-cap6";
const read=(file:string)=>readFileSync(import.meta.dir+"/../"+file,"utf8");
function once(src:string,key:string,replacement:string) {
  if(src.split(key).length!==2) throw Error("Missing or ambiguous probe marker "+key);
  return src.replace(key,()=>replacement);
}
let pace=read("solo-batched-pace.luau");
pace=once(pace,"local connection","local connection\n local sampleWindow,endWindow=benchClock(window)");
pace=once(pace,"connection:Disconnect()","connection:Disconnect()\n  endWindow()");
pace=once(pace,"local ms=dt*1000","local ms=dt*1000\n  sampleWindow(ms)");
pace=read("solo-cap6-window.luau")+"\n"+pace;
let script=read(name+".ts");
script=once(script,'const pace=readFileSync("artifacts/performance/solo-batched-pace.luau","utf8");',"const pace="+JSON.stringify(pace)+";");
script=once(script,'const label="cap6-normal-2s";','const label="cap6-window-2s";');
script=once(script,'resolve("artifacts/performance/'+name+'",label)','resolve("artifacts/performance/solo-stock-stage/runs/'+name+'",label)');
script=once(script,' assert(client.OpeningAssets.Source:find("BenchPace",1,true))',
` assert(client.OpeningAssets.Source:find("BenchClock",1,true))
 if candidate then assert(server.HouseFootings.Source:find("BenchClock",1,true)) end`);
script=script.replaceAll("BenchPace|BenchCookPeak","BenchPace|BenchClock|BenchCookPeak");
script=once(script,'    const groups=[...',`    const clockClient=record("ClockClientDamage");
    const clockServer=expectPacked?record("ClockServerCooks"):null;
    function validateWindow(raw,clock){
      if(clock.samples!==raw.n || Math.abs(raw.worstMs-clock.rawPeakMs)>1e-3 ||
        Math.abs(raw.n*raw.meanMs-clock.rawSumMs)>1e-3) issues.push("raw pacing mismatch");
    }
    validateWindow(paceClient,clockClient);
    if(expectPacked) validateWindow(paceServer,clockServer);
    const groups=[...`);
script=once(script,'paceServer, paceClient, cookPeak:','paceServer, paceClient, clockServer, clockClient, cookPeak:');
const here=(file:string)=>read("solo-stock-stage/"+file);
const early=(file:string)=>read("solo-cap6-early/"+file);
const stage=(file:string)=>read("solo-cap6-stage/"+file);
if(!["0","1"].includes(process.env.BENCH_ACTUAL_STOCK??"0") || process.env.BENCH_EARLY_FAULT==="1")
  throw Error("Use BENCH_ACTUAL_STOCK=0 or 1. Fault probes belong in solo-cap6-stage.");
const actual=process.env.BENCH_ACTUAL_STOCK==="1";
const sourcePath="artifacts/performance/opaque125-batched/B.rbxl";
const historical="artifacts/performance/candidateReservedDamageLateRelease/roblox/build/SloppyTanks.rbxl";
const scope="Local Studio only. Excludes cloud place transfer. RSS includes client, server and editor.";
function pin(path:string,sha256:string){
  const bytes=readFileSync(path);
  if(new Bun.CryptoHasher("sha256").update(bytes).digest("hex")!==sha256) throw Error("wrong place "+path);
  return {path,sha256,bytes:bytes.length};
}
const donor=pin(sourcePath,"1d8b898d79e2331aee7c8fe6aa4711c871ed0e043fba41427e89adb6af023d2e");
const stock=actual?pin(historical,"e46294f7355a05a3f38b02b1abe29534a68a259a8be684b76c356d4ebf502455"):donor;
const packages={scope,A:stock,B:donor,sourceByteDelta:donor.bytes-stock.bytes};
console.log(packages);
if(process.argv[2]==="--check" && !process.argv[3]) process.argv.push(sourcePath);
const label=actual?"stock-r109-vs-stage":"stock-same-package-vs-stage";
script=once(script,'const label="cap6-window-2s";','const label='+JSON.stringify(label)+';\nconst packages='+JSON.stringify(packages)+';');
script=once(script,'const baseline=canonical,candidate=canonical;','const baseline=resolve(packages.A.path),candidate=canonical;');
script=once(script,'if (map !== "--check" && realpathSync(baseline) !== realpathSync(candidate)) throw Error("Use the same r109 place in both arms");',
  'if(realpathSync(candidate)!==realpathSync(resolve(packages.B.path))) throw Error("candidate path mismatch");');
script=once(script,'if (realpathSync(baseline)!==realpathSync(canonical)) throw Error("Pass opaque125-batched/B.rbxl as BOTH places");',
  'if(realpathSync(baseline)!==realpathSync(resolve(packages.A.path))) throw Error("control path mismatch");');
script=once(script,'      label, places,','      label, places, packages,');
script=once(script,'    copyFileSync(places[arm], place, constants.COPYFILE_EXCL);',`
    if(new Bun.CryptoHasher("sha256").update(readFileSync(places[arm])).digest("hex")!==packages[arm].sha256)
       throw Error("place changed since preflight");
    copyFileSync(places[arm], place, constants.COPYFILE_EXCL);`);
// Apply B's exact stage assembly; keep the stock server decision and exact 2021 count untouched.
const install=once(early("install.luau"),"__SOURCE__",early("source.luau"))+"\n"+
  read("solo-cap6-launch/observe.luau")+"\n"+once(stage("install.luau"),"__STAGE_SOURCE__",stage("stage.luau"));
const packed=install.replace("__EARLY__","true").replace("__STAGED__","true").replace("__FAULT__","false");
script=once(script,'${pacingProbe}','${pacingProbe}\n${candidate?'+JSON.stringify(packed)+':'+JSON.stringify(here("stock.luau"))+'}');
script=once(script,'const motion=JSON.parse(',`packedClient=replace(packedClient,"local result = { stage = stage, queue = provider.RequestQueueSize }",
  "local result = { stage = stage, queue = provider.RequestQueueSize, localTotalMb = math.round(stats:GetTotalMemoryUsageMb()*100)/100 }");
packedClient=replace(packedClient,'"PhysicsParts", "Animation"','"PhysicsParts", "Animation", "LuaHeap", "Script"');
const motion=JSON.parse(`);
// Verify the actual historical package independently. Compare every shared source before injection.
script=once(script,' local place = roblox.deserializePlace(bytes)',` local place = roblox.deserializePlace(if candidate then bytes else fs.readFile(${JSON.stringify(stock.path)}))
 if not candidate and ${actual} then
  local reference=roblox.deserializePlace(bytes)
  local byName={}
  local count=0
  for _,obj in reference:GetDescendants() do
   if obj:IsA("LuaSourceContainer") and not obj:GetFullName():find("LocalBench") then
    local key=obj:GetFullName()
    assert(not byName[key],key)
    byName[key]=obj.Source
   end
  end
  for _,obj in place:GetDescendants() do
   if obj:IsA("LuaSourceContainer") then
    local key=obj:GetFullName()
    assert(byName[key]==obj.Source,key)
    byName[key]=nil
    count+=1
   end
  end
  assert(count==271 and not next(byName))
  reference:Destroy()
  print("Verified exact historical stock package, 271 matched scripts")
 end`);
script=once(script,' local folder=storage.LocalBenchPages',` local folder=storage:FindFirstChild("LocalBenchPages")
 if candidate or ${!actual} then`);
script=once(script,' local env = { game = game, workspace = place:GetService("Workspace"), Instance = roblox.Instance }',` else
  assert(not folder and not storage.MeshIndexes:FindFirstChild("LocalBenchSkinCook"))
 end
 local env = { game = game, workspace = place:GetService("Workspace"), Instance = roblox.Instance }`);
const verify=early("check.luau").replaceAll("__FAULT__","false")+"\n"+read("solo-cap6-launch/check.luau")+"\n"+stage("check.luau");
script=once(script,' place:Destroy()',' if candidate then\n${'+JSON.stringify(verify)+'}\n end\n${'+JSON.stringify(here("check.luau"))+'}\n place:Destroy()');
script=once(script,'console.log("Checked both Solo arms against",','console.log(result.stdout); console.log("Checked stock/staged cases, B",');
// Preserve the paired camera, hits, timer validation and coverage checks on both arms.
const check=here("validate.ts.txt");
const timings=early("validate.ts.txt").split('    if(expectPacked) {')[1].replace('(arm==="B"?"pre":"post")','"pre"')
  .replace('(arm==="A" && (+end>+start || +pending!==group.parts))','false');
const stageCheck=once(stage("validate.ts.txt"),'    const staging=record("RawStage");','');
script=once(script,'    if(arm==="B") {',check+'    if(expectPacked) {'+timings+'    if(expectPacked) {\n'+stageCheck+'\n');
script=once(script,'    const expectPacked = arm === "B" && packedHouses;','');
script=once(script,'paceServer, paceClient, clockServer,','packages, rssKiB, memory, serverFinal, markers, launch, staging, timing, paceServer, paceClient, clockServer,');
script=script.replaceAll("BenchPace|BenchClock","BenchRawStage|BenchLaunchClock|BenchOverlap|BenchPace|BenchClock");
script=once(script,'  const cacheKiB: Record<string, number> = {};',`  const cacheKiB: Record<string, number> = {};
  const rssKiB: Record<string,number> = {};
  function sampleMemory(stage:string) {
    if(!owned()) throw Error("lost owned Studio PID");
    const n=Number(run("ps",["-p",owner,"-o","rss="]).trim());
    if(!Number.isFinite(n)||n<=0) throw Error("invalid local Studio memory sample");
    rssKiB[stage]=n;
  }`);
script=once(script,'    claimed = true;','    claimed = true;\n    sampleMemory("editor");');
script=once(script,'    measureCache("before");','    measureCache("before");\n    sampleMemory("beforePlay");');
script=once(script,'        measureCache("hullPoll");','        measureCache("hullPoll");\n        sampleMemory("hullPoll");');
script=once(script,'    measureCache("after");','    measureCache("after");\n    sampleMemory("settled");');
script=once(script,'console.log(arm, "cacheKiB", cacheKiB, "issues", issues);','console.log(arm,"local RSS KiB",rssKiB,"markers",markers,"cacheKiB",cacheKiB,"issues",issues);');
script=once(script,'JSON.stringify({ label, arm, map, slot, cache,','JSON.stringify({ packages, rssKiB, label, arm, map, slot, cache,');
script=once(script,'JSON.stringify({ rows, delta },','JSON.stringify({ packages, rows, delta },');
new Bun.Transpiler({loader:"ts"}).transformSync(script);
plugin({
  name:"cap6-stock-stage",
  setup(build){
    build.onLoad({filter:/.*/,namespace:"cap6-stock-stage"},()=>({
      contents:script.replace("../../roblox/tools/studio.ts",import.meta.dir+"/../../../roblox/tools/studio.ts"), loader:"ts",
    }));
  },
});
const moduleId="cap6-stock-stage:"+name;
await import(moduleId);
