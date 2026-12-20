// Preserve the existing pin, carrier and camera. Add client pose sampling and
// post-window server collider proof to the two original runs or a full sweep.
import {readFileSync} from "node:fs";
import {resolve} from "node:path";
import {plugin} from "bun";
import assert from "node:assert/strict";
const dir=import.meta.dir;
const file=(name:string)=>readFileSync(resolve(dir,name),"utf8");
function edit(s:string,key:string,to:string){
 assert.equal(s.split(key).length,2,"stale breadth adapter "+key);
 return s.replace(key,()=>to);
}
let run=file("../run.ts");
function patch(key:string,to:string){run=edit(run,key,to)}
patch("const dir=import.meta.dir;",'const dir='+JSON.stringify(resolve(dir,".."))+';');
patch('JSON.stringify(path("runs"))','JSON.stringify(path("breadth/runs"))');
patch('inv.A[id]={raw:o.stock,rigs:[],motion:o.motion};\n inv.B[id]={raw:o.raw,rigs,motion:o.motion};',`
 const stubs=Object.fromEntries(rigs.flatMap(r=>r.sources.map((src,i)=>[src,r.bodies[i]])));
 const motion=Object.fromEntries(o.original.filter(r=>!(r[1] in stubs)).map(([body,src,name])=>[src,[body,name]]));
 inv.A[id]={raw:o.stock,rigs:[],motion,stubs};
 inv.B[id]={raw:o.raw,rigs,motion,stubs};`);
patch('return both+"\\n"+(arm==="B"?stageInstaller:"");','return both+"\\n"+(arm==="B"?stageInstaller:"")+"\\n"+'+JSON.stringify(edit(file("extra.luau"),"__AUTHORITY__",file("authority.luau"))));
patch('const serverSweep=get','const beforeRetirement=get');
patch("const clientSweep=",`const serverSweep=edit(beforeRetirement,'mark("end",0)',${JSON.stringify(file("after.luau"))});
const clientSweep=`);
let observe=file("../observe.luau");
observe=edit(observe," local function sweep()",file("poses.luau")+"\n local function sweep()");
observe=edit(observe,"moves={},samples","moves={},dt={},samples");
observe=edit(observe,"   run.RenderStepped:Wait()\n   updateBackings()",`   local dt=run.RenderStepped:Wait()
   if focus then table.insert(rows[focus].dt,math.round(dt*100000)/100) end
   updateBackings()`);
observe=edit(observe,'   row.at=frames[id]',`   finalState(id)
   row.at=frames[id]`);
observe=edit(observe,'  log("VillageSweep"', '  memory("preRetire")\n  retirement()\n  memory("postRetire")\n  log("VillageSweep"');
patch('local("observe.luau")',JSON.stringify(observe));
const checks=file("../validate.ts.txt").replace('summary.moves!==340','summary.moves!==1276').replace('all 340 movers','all 1276 movers');
patch('local("validate.ts.txt")',JSON.stringify(checks+"\n"+file("results.txt")));
patch('const delta = rows.find`);','const delta = rows.find`);\npatch("const delta = rows.find",'+JSON.stringify(file("diff.txt")+"\nconst delta = rows.find")+');');
const sample=file("../../solo-stock-stage/run.ts").match(/  const rssKiB:[\s\S]*?\n  \}/)![0];
const linked=`
patch("  const cacheKiB: Record<string, number> = {};", "  const cacheKiB: Record<string, number> = {};\\n"+${JSON.stringify(sample)});
patch("    claimed = true;","    claimed = true;\\n    sampleMemory('editor');");
for(const [start,key] of [["before","beforePlay"],["hullPoll","hullPoll"],["after","postRetire"]]){
 const needle='measureCache("'+start+'");';
 patch(needle,needle+' sampleMemory("'+key+'");');
}
patch('JSON.stringify({ arm, map, slot, cache,','JSON.stringify({ rssKiB,scope:"Local combined Studio editor/client/server RSS, no cloud place transfer",arm, map, slot, cache,');
patch('if (!hullAt && Date.now() >= progressAt)', 'if(!rssKiB.settled && log.includes("BenchTraffic"))sampleMemory("settled"); if(!rssKiB.preRetire&&/BenchMemory [^\\\\n]*preRetire/.test(log)) sampleMemory("preRetire"); if (!hullAt && Date.now() >= progressAt)');
patch("BenchSillAssembly\\\\s+false|BenchSillCookFailed|","BenchSillAssembly\\\\s+false|BenchSillCookFailed|BenchFallback|");
patch("throw Error(log.slice(-1100));","{ const marker=log.match(/BenchSillAssembly\\\\s+false[^\\\\n]*|BenchSillCookFailed[^\\\\n]*|BenchFallback[^\\\\n]*/)?.[0]; if(marker)await Bun.write(join(directory,'fallback.json'),JSON.stringify({marker,arm,slot,preferred:false})); throw Error((marker??'')+log.slice(-1100)); }");
`;
patch('assert(base.includes',linked+'assert(base.includes');
new Bun.Transpiler({loader:"ts"}).transformSync(run);
plugin({name:"sill-breadth",setup(build){build.onLoad({filter:/.*/,namespace:"sill-breadth"},()=>({contents:run,loader:"ts"}))}});
const mod="sill-breadth:check";
await import(mod);
