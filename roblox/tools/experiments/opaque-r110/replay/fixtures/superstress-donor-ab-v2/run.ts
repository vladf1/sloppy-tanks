// Disposable experiment only. Reuse the tracked Team launcher, ordinary first draw,
// isolated slots, 71/72 strikes, raw frame capture and cleanup with no disk patches.
import {plugin} from "bun";
import {readFileSync} from "node:fs";
import {resolve} from "node:path";
import assert from "node:assert/strict";
const [slot,order="AB",...rest]=process.argv.slice(2);
assert(!rest.length && (slot==="--check"||/^[1-9]\d*$/.test(slot))&&["AB","BA"].includes(order),
 "run.ts --check | <first fresh slot> [AB|BA]");
for(const key in process.env) if(key.startsWith("BENCH_")) assert(["BENCH_VIDEO","BENCH_TIER","BENCH_CAPTURE"].includes(key),key);
Object.assign(process.env,{BENCH_HYBRID:"1",BENCH_SETTLE_SECONDS:"17",BENCH_CAPTURE:process.env.BENCH_CAPTURE??"0"});
const base=import.meta.dir;
const read=(p:string)=>readFileSync(p,"utf8");
const local=(p:string)=>read(resolve(base,p));
const pin=(file:string,hash:string)=>{
 const bytes=readFileSync(file);
 assert.equal(new Bun.CryptoHasher("sha256").update(bytes).digest("hex"),hash,file);
 return bytes;
};
const pkg=resolve(base,"../opaque-superstress");
const m=JSON.parse(pin(pkg+"/manifest.json","850fe616a8b378753ec5b5d769b1f2ffc0a55a4dd6130c1ac9f6ee6d62191e5e").toString());
const a=resolve(m.source), b=pkg+"/B.rbxl";
pin(a,m.stock);
pin(b,m.candidate);
const bake=pin(pkg+"/bake.studio.luau",m.installer).toString();
assert(m.level==="Superstress" && m.report.length===10 && m.joints===114);
const ids=[71,72];
const expect=ids.map(owner=>m.report.filter(row=>row.owner===owner).map(({chunk,sources,bodies})=>({chunk,sources,bodies})));
const links=expect.map(row=>row.flatMap(batch=>batch.sources.map((src,i)=>[src,batch.bodies[i]])));
function replace(s:string,key:string,to:string) {
 assert.equal(s.split(key).length,2,"missing or ambiguous: "+key);
 return s.replace(key,()=>to);
}
function install(packed:boolean) {
 const plan={};
 for(const [i,id] of ids.entries()){
  const raw=m.perHouse[id].retained.map(r=>r.source);
  const full=[...raw,...links[i].map(x=>x[0])];
  assert(raw.length===48 && expect[i].length===5 && links[i].length===57 && new Set(full).size===105);
  plan[id]={raw:packed?raw:full,rigs:packed?expect[i]:[]};
 }
 const audit=replace(replace(local("audit.luau"),"__HYBRID__",String(packed)),"__PLAN__",JSON.stringify(plan));
 return replace(local("install.luau"),"__AUDIT__",audit)+(packed?"\n"+bake:"");
}
let server=read("roblox/tests/house_packed_server.studio.luau");
server=replace(server,"local fired = false","local fired,ack = false,false");
server=replace(server,"function(player)\n\tif fired then",'function(player,step)\n if fired then\n  if step=="rebuilt" then ack=true end');
server=replace(server,'print("BenchCollapsed", first, later)','print("BenchCollapsed", first, later)\n'+local("server.luau"));
let client=read("roblox/tests/house_packed_client.studio.luau");
client=replace(client,"local t0 = os.clock()", "local t0 = os.clock()\n"+local("observe.luau"));
client=replace(client,'if name == "done" then',[
 'if name=="rebuilt" then',
 ' proof(first,"collapse") proof(later,"collapse")',
 ' audit.verify(arena,"rebuild",function()return arena~=workspace:FindFirstChild("Arena")end)',
 ' painted[later]={}',
 ' pulse:FireServer("rebuilt") return',
 'end',
 'if name == "done" then'
].join("\n"));
client=replace(client,"for id in struck do",[
 'if stage=="restrike" then',
 ' watchScrap(later,backedParts)',
 'elseif elapsed<laterSeconds+5 then',
 ' for id in struck do watchScrap(id,backedParts) end',
 'end',
 'for id in struck do'
].join("\n"));
client=replace(client,'memory("settled")','proof(later,"restrike")\n memory("settled")');
let src=read("roblox/tools/house-packed-ab.ts");
const patch=(key:string,to:string)=>{src=replace(src,key,to)};
patch('"./studio.ts"',JSON.stringify(resolve("roblox/tools/studio.ts")));
patch('"artifacts/performance/house-packed-ab"',JSON.stringify(resolve(base,"runs")));
patch('text("roblox/tests/house_packed_client.studio.luau")',JSON.stringify(client));
patch('text("roblox/tests/house_packed_server.studio.luau")',JSON.stringify(server));
patch('${editFixture}', '${candidate?'+JSON.stringify(install(true))+':'+JSON.stringify(install(false))+'}\n${editFixture}');
patch('const [map, slotInput, baseline, candidate, order = "AB"] = process.argv.slice(2);',
 'const [map,slotInput,baseline,candidate,order]='+JSON.stringify([slot==="--check"?"--check":"Superstress",slot,a,b,order])+';\nconst expectedLinks='+JSON.stringify(links)+';');
patch("      places,","      places,hashes:"+JSON.stringify({A:m.stock,B:m.candidate,bake:m.installer})+',label:"Forced Team Superstress, guarded first control. Instance visibility is not pixel evidence.",');
patch('const setup = prepare(map);','const setup=prepare(map); if(setup.first!==71||setup.later!==72||setup.meshes!==10||setup.joints!==114)throw Error("bad targets");');
patch('if (!soloArrival || !existsSync(slotInput) || baseline)','if(!baseline || !candidate)');
patch('const fixture = prepare("Neighborhood");','const fixture = prepare("Superstress");');
patch('local bytes = fs.readFile(${JSON.stringify(resolve(slotInput))})','');
patch('local place = roblox.deserializePlace(bytes)','local place = roblox.deserializePlace(fs.readFile(if candidate then ${JSON.stringify(candidate)} else ${JSON.stringify(baseline)}))');
patch('for _, code in { server.Deployment, client.OpeningAssets,','for _, code in { server.HouseCollapse, server.HouseFootings, server.Levels.Superstress, client.HudVote, client.BenchScrap, client.OpeningAssets,');
patch('console.log("Checked both Solo arms against", slotInput);','console.log("Both exact Superstress arms compiled, 71 -> 72, collapse, rebuild, restrike.");');
patch("experienced an error|","BenchDonorError|Scrap damage gate failed|experienced an error|");
patch("skinStatus.TimedOut || skinStatus.Opaque","skinStatus.TimedOut || (skinStatus.Opaque??0)!==(arm==='B'?10:0)");
patch("if (!expectPacked && coverage.packed > 0)",local("validate.ts.txt")+"\n    if (!expectPacked && coverage.packed > 0)");
patch('/ArenaRequestStatus|','/BenchScrap|BenchCook|BenchDonor|OpeningDamageReady|BenchStrike|ArenaRequestStatus|');
patch("      coverage,\n      traffic,","      coverage,physical,assemblies,guardMs,\n      traffic,");
patch("const delta = rows.find",'if(JSON.stringify(rows[0].physical)!==JSON.stringify(rows[1].physical)||JSON.stringify(rows[0].assemblies)!==JSON.stringify(rows[1].assemblies))for(const r of rows) r.issues.push("moving source, size, fidelity, mass or assembly changed");\nconst delta = rows.find');
new Bun.Transpiler({loader:"ts"}).transformSync(src);
plugin({name:"scrap-ab",setup(build){build.onLoad({filter:/.*/,namespace:"scrap-ab"},()=>({contents:src,loader:"ts"}))}});
const mod="scrap-ab:run";
await import(mod);
