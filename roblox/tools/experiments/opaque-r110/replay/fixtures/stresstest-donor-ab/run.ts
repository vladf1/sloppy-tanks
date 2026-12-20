// Forced Team StressTest. Preserve the Village sweep, matched launch,
// nonreplicated per-owner ledgers, render samples, first draw and cleanup.
// Superstress v2 provides the local mesh checks and pre-vote quiet gate.
import {plugin} from "bun";
import {readFileSync} from "node:fs";
import {resolve} from "node:path";
import assert from "node:assert/strict";
const root=import.meta.dir;
const read=(p:string)=>readFileSync(resolve(root,p),"utf8");
const village=(p:string)=>read("../village-donor-ab/"+p);
const scrap=(p:string)=>read("../superstress-donor-ab-v2/"+p);
function change(s:string,from:string,to:string){
 assert.equal(s.split(from).length,2,"ambiguous "+from);
 return s.replace(from,()=>to);
}
function section(s:string,from:string,to:string){
 const i=s.indexOf(from),j=s.indexOf(to,i+from.length);
 assert(i>=0&&j>i,from);
 return s.slice(i,j);
}
assert(process.argv.length<=4,"run.ts --check | <slot> [AB|BA]");
const inventory=village("inventory.luau")
 .replaceAll("Village","StressTest")
 .replace(',sill=load("Bodies"),load("Ruins"),load("Footings")','=load("Bodies"),load("Ruins")')
 .replace('{"01","02"}','{"01"}')
 .replace('sill.sourceHash==bodies.hash and bodies.hash=="88a85c1e630f77d4"','bodies.hash=="65d41969738eddf3"')
 .replace('sill.models[owner]','{}')
 .replace('owners==14 and all==1661 and moves==387','owners==8 and all==870 and moves==222');
const install=(section(scrap("install.luau"),"-- Installed"," local done=")+read("ledger.luau"))
 .replaceAll("Superstress","StressTest").replaceAll("BenchScrap","BenchStressTest")
 .replace('patch(m,"local HouseCollapse = {}","local HouseCollapse = { bench = {} }")','')
 .replace("Scrap damage gate failed","BenchStressTestGateFailed");
const audit=change(read("gate.luau"),"-- BODY",section(scrap("audit.luau"),
 "for _,src in spec.raw do","   local key=tostring(owner)"));
let observe=village("observe.luau").replaceAll("Village","StressTest");
observe=change(observe,'p.Name=="c"..info[2]','p:GetAttribute("BenchRaw")==tonumber(src)');
observe=change(observe,'p.Name=="c"..m[2]','p:GetAttribute("BenchRaw")==tonumber(src)');
observe=change(observe,"Enum.ContentSourceType.Uri and p.MeshContent.Uri","Enum.ContentSourceType.Opaque and not p.MeshContent.Uri");
observe=change(observe,"rows[id].moves[src]=p.MeshContent.Uri","rows[id].moves[src]=p.CollisionFidelity.Name");
// Append dt and bit flags in the existing render sample, no extra listeners.
// bit 0 camera, bit 1 backing, bit 2 observed every expected mover.
observe=change(observe,"samples=0,unsafe=0","samples=0,unsafe=0,dt={},flags={}");
observe=change(observe,"run.RenderStepped:Wait()","local delta=run.RenderStepped:Wait()");
observe=change(observe,"if focus then inspect(focus,renderedView) end",[
 "if focus then",
 " inspect(focus,renderedView)",
 " local row=rows[focus]",
 " if #row.dt<600 then",
 "  table.insert(row.dt,math.round(delta*100000)/100)",
 "  table.insert(row.flags,(if renderedView==focus then 1 else 0)+(if backings[focus] then 2 else 0)+(if next(remaining[focus]) then 0 else 4))",
 " else row.truncated=true end",
 "end",
].join("\n"));
const checks=village("validate.ts.txt");
let validate=read("check.txt")+checks.slice(checks.indexOf("    if(!expectPacked && /BenchVillageAssembly"));
validate=validate.replaceAll("Village","StressTest").replace("expectPacked?65:41","expectPacked?36:0")
 .replace(/originals\[id\]\.some.*?\) issues\.push\("original source mismatch/,
 'originals[id].some(r=>!["Hull","Box"].includes(r[3])||!r.slice(4).every(x=>x>0))) issues.push("original source mismatch')
 .replace("id!==7 &&", "id!==96 &&")
 .replace("(id>8 && !(", "(id!==96 && id!==89 && (sample.truncated||!sample.dt.length||sample.dt.length!==sample.flags.length||!sample.flags.includes(5))) ||\n         (id!==96 && id!==89 && !(")
 .replace("targets.length===14 && summary.moves!==387","targets.length===8 && summary.moves!==222")
 .replace("387 roof links","222 roof links");
assert(validate.includes('["Hull","Box"]'));
const sources={"audit.luau":audit,"install.luau":install,"observe.luau":observe,"validate.ts.txt":validate};
let src=village("run.ts").replaceAll("Village","StressTest");
function edit(k:string,v:string){src=change(src,k,v)}
edit("const dir=import.meta.dir;","const dir="+JSON.stringify(root)+";");
edit("const local=(name:string)=>get(path(name));","const local=(name:string)=>("+JSON.stringify(sources)+")[name];");
edit("village-donor-ab/run.ts --check | <slot> [AB|BA] [all|pair|9,10,...]","stresstest-donor-ab/run.ts --check | <slot> [AB|BA]");
edit("../opaque-village","../opaque-stresstest");
edit("f3c5be155db17aefaaad57830e94c11f2ba84a030169472b6f2ab6c29b07ce88","b6e6f3da319b652132137b6e49c909600481cce5549a2ab3ad15cf71e8beec03");
edit('["run",path("inventory.luau")],{encoding:"utf8"}','["run","-"],{input:'+JSON.stringify(inventory)+',encoding:"utf8"}');
edit(section(src,"assert.deepEqual(ids,","const original:"),
 'assert.deepEqual(ids,[89,90,91,92,93,94,95,96]);\nconst sweep=[90,91,92,93,94,95],targets=[96,89,...sweep];\n'+
 'const seen=new Map();for(const id of ids)for(const s of inv.A[id].raw){if(!seen.has(s))seen.set(s,[]);seen.get(s).push(id)}\n'+
 'assert.equal(seen.size,884);assert.deepEqual([...seen].filter(([,v])=>v.length>1),[[264,[90,92]],[691,[94,96]]]);\n');
edit("const row=inv[arm][id];",'const row=inv[arm][id];if(arm==="A"){assert.equal(Object.keys(row.rigs).length,0);row.rigs=[]}');
edit('arm==="A"?"1164":"787"','arm==="A"?"886":"404"');
edit("setup.first!==7||setup.later!==8||setup.meshes!==65||setup.joints!==967","setup.first!==96||setup.later!==89||setup.meshes!==36||setup.joints!==518");
edit("function patch(key:string,to:string){src=edit(src,key,to)}",[
 "function patch(key:string,to:string){src=edit(src,key,to)}",
 "patch('const firstOverride = level === map ? process.env.BENCH_FIRST_HOUSE : undefined;', 'const firstOverride = \"96\";');",
 "patch('const override = level === map ? process.env.BENCH_LATER_HOUSE : undefined;', 'const override = \"89\";');",
].join("\n"));
new Bun.Transpiler({loader:"ts"}).transformSync(src);
plugin({name:"stress-ab",setup(build){build.onLoad({filter:/.*/,namespace:"stress-ab"},()=>({contents:src,loader:"ts"}))}});
const mod="stress-ab:run";
await import(mod);
