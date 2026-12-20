// Scratch-only. Keep the original tracked isolated Studio launcher, transcript,
// gameplay and frame observer; add an identical pre-control gate and camera sweep.
import {plugin} from "bun";
import {readFileSync} from "node:fs";
import {resolve} from "node:path";
import {spawnSync} from "node:child_process";
import assert from "node:assert/strict";

const dir=import.meta.dir;
const path=(name:string)=>resolve(dir,name);
const get=(file:string,sha?:string)=>{
 const bytes=readFileSync(file);
 if(sha) assert.equal(new Bun.CryptoHasher("sha256").update(bytes).digest("hex"),sha,file);
 return bytes.toString();
};
const test=(file:string,sha:string)=>get("roblox/tests/"+file+".studio.luau",sha);
const local=(name:string)=>get(path(name));
function edit(s:string,token:string,to:string) {
 assert.equal(s.split(token).length,2,"missing/ambiguous "+token);
 return s.replace(token,()=>to);
}
const [slot,order="AB",extras="all",...rest]=process.argv.slice(2);
assert(!rest.length && (slot==="--check" || /^[1-9]\d*$/.test(slot)) && ["AB","BA"].includes(order),
 "bun artifacts/performance/neighborhood-sills/run.ts --check | <slot> [AB|BA] [all|pair|9,10,...]");
for(const key in process.env) if(key.startsWith("BENCH_")) assert(["BENCH_TIER","BENCH_CAPTURE","BENCH_VIDEO","BENCH_LATER_SECONDS","BENCH_OPENING_TRACE"].includes(key),key);
Object.assign(process.env,{BENCH_SOLO_ARRIVAL:"1",BENCH_CAPTURE:process.env.BENCH_CAPTURE??"0",BENCH_LATER_SECONDS:process.env.BENCH_LATER_SECONDS??"1.65"});
const m=JSON.parse(get(path("manifest.json"),"37f7d85054405bd94b4af8de786d948eab27d7cceb8368e544c4608e85b1517c"));
const a=resolve(m.source),b=path("B.rbxl");
for(const [name,sha] of [[a,m.stock],[b,m.candidate]]) assert.equal(new Bun.CryptoHasher("sha256").update(readFileSync(name)).digest("hex"),sha);
const inv={A:{},B:{}},original={},expected={};
const ids=Object.keys(m.owners).map(Number).sort((a,b)=>a-b);
const restIds=ids.filter(n=>n!==85 && n!==78);
const sweep=extras==="all"?restIds:extras==="pair"?[]:extras.split(",").map(Number);
assert(sweep.every(id=>restIds.includes(id)) && new Set(sweep).size===sweep.length);
const targets=[85,78,...sweep];
let moves=0;
for(const id of ids){
 const o=m.owners[id];
 const rigs=o.rigs.map(r=>{
  const record=m.report.find(t=>t.chunk===r.chunk&&t.owner===id);
  assert.deepEqual(r.bodies,record.bodies);
  assert.deepEqual(r.sources,record.sources);
  return {...r,digest:record.rawSha256};
 });
 original[id]=o.original;
 inv.A[id]={raw:o.stock,rigs:[],motion:o.motion};
 inv.B[id]={raw:o.raw,rigs,motion:o.motion};
 expected[id]=[rigs.length,rigs.flatMap(r=>r.bodies).length];
 moves+=Object.keys(o.motion).length;
}
assert.equal(moves,340);
assert.equal(ids.length,37);
const stage=get(path("../solo-cap6-stage/stage.luau"),"3d7d83b319920f498b2f78656eb5648a8e0164a43229e1a36ea937e220b624f2");
const install=get(path("../solo-cap6-stage/install.luau"),"e95ee66d62107f0019cdd256dca5894cb59b3493f3fd3d4b5425b3ba1991dd0e").split(" -- Raw c1..c3")[0]+"end\n";
const stageInstaller=edit(install,"__STAGE_SOURCE__",edit(stage,"__STAGED__","true")).replace("TestHybridHouses","TestPackedHouses").replace('not packsBody("HouseHybrid",info)','not info.stub');
function installer(arm:"A"|"B") {
 let audit=edit(local("audit.luau"),"__PLAN__",JSON.stringify(inv[arm]));
 audit=edit(audit,"__COUNT__",arm==="A"?"2021":"1408");
 audit=edit(audit,"__HYBRID__",String(arm==="B"));
 const both=edit(edit(local("inject.luau"),"__AUDIT__",audit),"__COOK__",local("cook.luau"));
 return both+"\n"+(arm==="B"?stageInstaller:"");
}
const base=test("house_cold_ab","06a0fb577782bdc071b5bcd183f4652c9753c2797fb7163e9a48bc94c7710c8b");
test("join_timing","90546d457aa7319b03d85804e2804352dc5efae1cc2e88653c8ac032456039db");
const server=test("house_packed_server","c5e200c3e20346a1213d384cd7ae19585eecbcea9b0429d23793e2463a0048d8");
const serverSweep=get(path("../solo-donor-sweep.server.luau"),"79dc6acc59a0b5776bd4fbbe82e4a84b42448db17b07abbe077be80ebf016ae3");
const clientSweep=get(path("../solo-cap6-sweep.client.luau"),"5574c188dd9d1dc498a7771eebcaa13ec4dc30207a37b34e044eb1d0d7b7436b");
const camera=clientSweep.match(/ local phase,focus,[\s\S]+?(?= local function linked\()/)![0];
const observe=edit(local("observe.luau"),"-- CAMERA",camera);
let client=test("house_packed_client","0c2bb958ab556f19e068ae5d78d83bc9ebc0150d4e8c32120f8e74c5e1bf040f");
client=edit(client,'local fixed = false','local fixed, focus = false, nil');
client=edit(client,'if elapsed > 1.12 and not fixed then',`local wanted=if elapsed>laterSeconds+3.13 then first elseif elapsed>1.34 then later else first
 if wanted and focus~=wanted then
  if fixed then run:UnbindFromRenderStep("PackedBenchView") end
  focus=wanted
  log("View",{id=wanted,stage=stage})`);
client=edit(client,'maps[level].cover[later]','maps[level].cover[focus]');
client=edit(client,'local targets, originalParts = {}, {}','local observer=require(player.PlayerScripts.SloppyTanks.BenchVillage)\n local targets, originalParts = {}, {}');
client=edit(client,'local s = status(p.MeshContent.Uri)',`if not p.MeshContent.Uri then
   local h=assert(observer.held[id][p])
   assert(h.rig and h.donor and h.donor==p:GetAttribute("BenchDonorTemplate") and p.MeshContent.SourceType==Enum.ContentSourceType.Opaque)
   continue
  end
  local s = status(p.MeshContent.Uri)`);
client=edit(client,'coverage("hull")',observe+'\n coverage("hull")');
client=edit(client,"for id in struck do","for id in struck do\n inspect(id,focus)");
client=edit(client,'print("BenchComplete", level)','sweep()\n print("BenchComplete", level)');
let src=get("roblox/tools/house-packed-ab.ts","b7bfcbd14359c0385a0bcf667408a40f1d4a6dc26961ee192f398b30d405cd44");
function patch(key:string,to:string){src=edit(src,key,to)}
patch('"./studio.ts"',JSON.stringify(resolve("roblox/tools/studio.ts")));
patch('"artifacts/performance/house-packed-ab"',JSON.stringify(path("runs")));
patch('text("roblox/tests/house_packed_client.studio.luau")',JSON.stringify(client));
patch('text("roblox/tests/house_packed_server.studio.luau")',JSON.stringify(edit(server,'stage(laterSeconds + settleSeconds, "done")',serverSweep)));
patch(' s:SetAttribute("LaterSeconds",',' s:SetAttribute("Sweep",\''+JSON.stringify(sweep)+'\')\n s:SetAttribute("LaterSeconds",');
patch('${editFixture}', '${candidate?'+JSON.stringify(installer("B"))+':'+JSON.stringify(installer("A"))+'}\n${editFixture}');
patch(src.match(/const packedHouses =[\s\S]*?(?=if \(soloArrival &&)/)![0],"const packedHouses=true;\n");
patch(src.match(/  const path = "roblox\/src\/meshes";[\s\S]*?(?=  const ids = Object.keys\(expected\))/)![0],"  const expected="+JSON.stringify(expected)+";\n");
patch("level === map ? process.env.BENCH_FIRST_HOUSE : undefined",'"85"');
patch("level === map ? process.env.BENCH_LATER_HOUSE : undefined",'"78"');
patch('if (expectPacked && maps[map] && traffic.seenLinks === 0) issues.push("no packed motion links");',
 'if (traffic.seenLinks>0) issues.push("unexpected motion links on stationary treatment");');
patch('const setup = prepare(map);','const setup=prepare(map); if(setup.first!==85||setup.later!==78||setup.meshes!==95||setup.joints!==708)throw Error("invalid Neighborhood targets");');
patch('const [map, slotInput, baseline, candidate, order = "AB"] = process.argv.slice(2);',
 'const [map,slotInput,baseline,candidate,order]='+JSON.stringify([slot==="--check"?"--check":"Neighborhood",slot,a,b,order])+';\nconst targets='+JSON.stringify(targets)+',expectedOriginal='+JSON.stringify(original)+',villagePlan='+JSON.stringify(inv)+';');
patch("      places,","      places,targets,sourceHashes:"+JSON.stringify({A:m.stock,B:m.candidate,cook:m.cook})+',label:"Neighborhood strict readiness experiment, local Play, eligibility samples only",');
patch('if (!soloArrival || !existsSync(slotInput) || baseline)','if(!baseline || !candidate)');
patch('const fixture = prepare("Neighborhood");','const fixture = prepare("Neighborhood");');
patch('local bytes = fs.readFile(${JSON.stringify(resolve(slotInput))})','');
patch('local place = roblox.deserializePlace(bytes)','local place = roblox.deserializePlace(fs.readFile(if candidate then ${JSON.stringify(candidate)} else ${JSON.stringify(baseline)}))');
patch('for _, code in { server.Deployment, client.OpeningAssets,','for _, code in { server.HouseCollapse, server.HouseFootings, server.Arena,server.Deployment, client.BenchVillage, client.OpeningAssets,');
patch('console.log("Checked both Solo arms against", slotInput);','console.log("Checked both exact places, Neighborhood targets",targets);');
patch("100000 + laterMs + settleMs","110000 + laterMs + settleMs + targets.length*3500");
patch("experienced an error|","BenchSillAssembly\\s+false|BenchSillCookFailed|BenchVillageGateFailed|experienced an error|");
patch('if (log.includes("BenchComplete")) break;',`if(log.includes("BenchComplete")) break;
      if(hullAt && Date.now()>=progressAt) {
        progressAt=Date.now()+10000;
        await Bun.write(join(directory,"studio.log"),log);
        console.log(arm,"sweep",log.match(/SweepClosed[^\\n]*/g)?.at(-1));
      }`);
patch("skinStatus.TimedOut || skinStatus.Opaque","skinStatus.TimedOut || (arm==='A' && skinStatus.Opaque)");
patch("if (!expectPacked && coverage.packed > 0)",local("validate.ts.txt")+"\n    if (!expectPacked && coverage.packed > 0)");
patch("/ArenaRequestStatus|","/BenchVillage|BenchSill|BenchRawStage|BenchOverlap|BenchDonor|BenchCook|SweepPreDamaged|ArenaRequestStatus|");
patch("const delta = rows.find",`const left=readFileSync(join(output,"A","originals.json"),"utf8"), right=readFileSync(join(output,"B","originals.json"),"utf8");
if(left!==right) { console.error("Original collider ledger mismatch"); for(const row of rows) row.issues.push("original collider ledger mismatch"); }
const stockSills=readFileSync(join(output,"A","sills.json"),"utf8"), cookedSills=readFileSync(join(output,"B","sills.json"),"utf8");
if(stockSills!==cookedSills) { console.error("Sill ruin/shatter mismatch"); for(const row of rows) row.issues.push("sill ruin/shatter mismatch"); }
const delta = rows.find`);
assert(base.includes("cold join instrumentation installed"));
new Bun.Transpiler({loader:"ts"}).transformSync(src);
plugin({name:"sill-paired",setup(build){build.onLoad({filter:/.*/,namespace:"sill-paired"},()=>({contents:src,loader:"ts"}))}});
const mod="sill-paired:run";
await import(mod);
