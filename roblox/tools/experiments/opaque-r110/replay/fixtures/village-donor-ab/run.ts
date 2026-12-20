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
 "bun artifacts/performance/village-donor-ab/run.ts --check | <slot> [AB|BA] [all|pair|9,10,...]");
for(const key in process.env) if(key.startsWith("BENCH_")) assert(["BENCH_TIER","BENCH_CAPTURE","BENCH_VIDEO","BENCH_LATER_SECONDS","BENCH_OPENING_TRACE"].includes(key),key);
Object.assign(process.env,{BENCH_HYBRID:"1",BENCH_CAPTURE:process.env.BENCH_CAPTURE??"0",BENCH_LATER_SECONDS:process.env.BENCH_LATER_SECONDS??"1.65"});
const pkg=path("../opaque-village");
const m=JSON.parse(get(pkg+"/manifest.json","f3c5be155db17aefaaad57830e94c11f2ba84a030169472b6f2ab6c29b07ce88"));
const a=resolve(m.source),b=pkg+"/B.rbxl";
for(const [name,sha] of [[a,m.stock],[b,m.candidate]]) assert.equal(new Bun.CryptoHasher("sha256").update(readFileSync(name)).digest("hex"),sha);
const bake=get(pkg+"/bake.studio.luau",m.installer);
const result=spawnSync("lune",["run",path("inventory.luau")],{encoding:"utf8"});
assert.equal(result.status,0,result.stderr);
const inv=JSON.parse(result.stdout);
const ids=Object.keys(inv.B).map(Number).sort((a,b)=>a-b);
assert.deepEqual(ids,[7,8,9,10,11,12,42,49,50,51,52,53,54,84]);
const sweep=extras==="all"?ids.slice(2):extras==="pair"?[]:extras.split(",").map(Number);
assert(sweep.every(id=>ids.slice(2).includes(id)) && new Set(sweep).size===sweep.length);
const targets=[7,8,...sweep];
const original:Record<string,unknown>={};
for(const id of ids){
 const p=m.perHouse[id];
 original[id]=inv.A[id].original;
 assert.deepEqual(original[id],inv.B[id].original);
 for(const arm of ["A","B"]){
  const row=inv[arm][id];
  delete row.original;
  assert.equal(row.raw.length,arm==="B"?p.raw:p.liveRaw);
  assert.equal(row.rigs.length,arm==="B"?p.skins:p.liveSkins);
  assert.equal(row.rigs.reduce((n:number,b:any)=>n+b.sources.length,0),arm==="B"?p.joints:p.liveJoints);
  if(arm==="B") for(const r of row.rigs) {
   const match=m.report.find((t:any)=>t.owner===id&&t.chunk===r.chunk);
   assert.deepEqual(r.sources,match.sources);
   assert.deepEqual(r.bodies,match.bodies);
  }
 }
}
function installer(arm:"A"|"B") {
 let audit=edit(local("audit.luau"),"__PLAN__",JSON.stringify(inv[arm]));
 audit=edit(audit,"__COUNT__",arm==="A"?"1164":"787");
 audit=edit(audit,"__HYBRID__",String(arm==="B"));
 return edit(local("install.luau"),"__AUDIT__",audit)+(arm==="B"?bake:"");
}
const base=test("house_cold_ab","06a0fb577782bdc071b5bcd183f4652c9753c2797fb7163e9a48bc94c7710c8b");
test("join_timing","90546d457aa7319b03d85804e2804352dc5efae1cc2e88653c8ac032456039db");
const server=test("house_packed_server","c5e200c3e20346a1213d384cd7ae19585eecbcea9b0429d23793e2463a0048d8");
const serverSweep=get(path("../solo-donor-sweep.server.luau"),"79dc6acc59a0b5776bd4fbbe82e4a84b42448db17b07abbe077be80ebf016ae3");
const clientSweep=get(path("../solo-cap6-sweep.client.luau"),"5574c188dd9d1dc498a7771eebcaa13ec4dc30207a37b34e044eb1d0d7b7436b");
const camera=clientSweep.match(/ local phase,focus,[\s\S]+?(?= local function linked\()/)![0];
const observe=edit(local("observe.luau"),"-- CAMERA",camera);
let client=test("house_packed_client","0c2bb958ab556f19e068ae5d78d83bc9ebc0150d4e8c32120f8e74c5e1bf040f");
client=edit(client,'coverage("hull")',observe+'\n coverage("hull")');
client=edit(client,"for id in struck do","for id in struck do\n inspect(id,if fixed then later else nil)");
client=edit(client,'print("BenchComplete", level)','sweep()\n print("BenchComplete", level)');
let src=get("roblox/tools/house-packed-ab.ts","b7bfcbd14359c0385a0bcf667408a40f1d4a6dc26961ee192f398b30d405cd44");
function patch(key:string,to:string){src=edit(src,key,to)}
patch('"./studio.ts"',JSON.stringify(resolve("roblox/tools/studio.ts")));
patch('"artifacts/performance/house-packed-ab"',JSON.stringify(path("runs")));
patch('text("roblox/tests/house_packed_client.studio.luau")',JSON.stringify(client));
patch('text("roblox/tests/house_packed_server.studio.luau")',JSON.stringify(edit(server,'stage(laterSeconds + settleSeconds, "done")',serverSweep)));
patch(' s:SetAttribute("LaterSeconds",',' s:SetAttribute("Sweep",\''+JSON.stringify(sweep)+'\')\n s:SetAttribute("LaterSeconds",');
patch('${editFixture}', '${candidate?'+JSON.stringify(installer("B"))+':'+JSON.stringify(installer("A"))+'}\n${editFixture}');
patch('const setup = prepare(map);','const setup=prepare(map); if(setup.first!==7||setup.later!==8||setup.meshes!==65||setup.joints!==967)throw Error("invalid Village targets");');
patch('const [map, slotInput, baseline, candidate, order = "AB"] = process.argv.slice(2);',
 'const [map,slotInput,baseline,candidate,order]='+JSON.stringify([slot==="--check"?"--check":"Village",slot,a,b,order])+';\nconst targets='+JSON.stringify(targets)+',expectedOriginal='+JSON.stringify(original)+',villagePlan='+JSON.stringify(inv)+';');
patch("      places,","      places,targets,sourceHashes:"+JSON.stringify({A:m.stock,B:m.candidate,bake:m.installer})+',label:"Village strict readiness experiment, local Play, eligibility samples only",');
patch('if (!soloArrival || !existsSync(slotInput) || baseline)','if(!baseline || !candidate)');
patch('const fixture = prepare("Neighborhood");','const fixture = prepare("Village");');
patch('local bytes = fs.readFile(${JSON.stringify(resolve(slotInput))})','');
patch('local place = roblox.deserializePlace(bytes)','local place = roblox.deserializePlace(fs.readFile(if candidate then ${JSON.stringify(candidate)} else ${JSON.stringify(baseline)}))');
patch('for _, code in { server.Deployment, client.OpeningAssets,','for _, code in { server.HouseCollapse, server.HouseFootings, client.HudVote, client.BenchVillage, client.OpeningAssets,');
patch('console.log("Checked both Solo arms against", slotInput);','console.log("Checked both exact places, Village targets",targets);');
patch("100000 + laterMs + settleMs","110000 + laterMs + settleMs + targets.length*3500");
patch("experienced an error|","BenchVillageAssembly\\s+false|BenchDonorError|BenchVillageGateFailed|experienced an error|");
patch('if (log.includes("BenchComplete")) break;',`if(log.includes("BenchComplete")) break;
      if(hullAt && Date.now()>=progressAt) {
        progressAt=Date.now()+10000;
        await Bun.write(join(directory,"studio.log"),log);
        console.log(arm,"sweep",log.match(/SweepClosed[^\\n]*/g)?.at(-1));
      }`);
patch("skinStatus.TimedOut || skinStatus.Opaque","skinStatus.TimedOut || (arm==='A' && skinStatus.Opaque)");
patch("if (!expectPacked && coverage.packed > 0)",local("validate.ts.txt")+"\n    if (!expectPacked && coverage.packed > 0)");
patch("/ArenaRequestStatus|","/BenchVillage|BenchOverlap|BenchDonor|BenchCook|SweepPreDamaged|ArenaRequestStatus|");
patch("const delta = rows.find",`const left=readFileSync(join(output,"A","originals.json"),"utf8"), right=readFileSync(join(output,"B","originals.json"),"utf8");
if(left!==right) { console.error("Original collider ledger mismatch"); for(const row of rows) row.issues.push("original collider ledger mismatch"); }
const delta = rows.find`);
assert(base.includes("cold join instrumentation installed"));
new Bun.Transpiler({loader:"ts"}).transformSync(src);
plugin({name:"village-paired",setup(build){build.onLoad({filter:/.*/,namespace:"village-paired"},()=>({contents:src,loader:"ts"}))}});
const mod="village-paired:run";
await import(mod);
