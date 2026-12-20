// Extend an unchanged copy of the paired Village runner in memory.
// No new listeners, preloads, camera assignments or in-frame serialization.
import {readFileSync} from "node:fs";
import {plugin} from "bun";
import assert from "node:assert/strict";
import {resolve} from "node:path";
const dir=import.meta.dir;
const paired=resolve(dir,"../village-donor-ab");
function pin(file:string,sha:string){
 const data=readFileSync(resolve(paired,file));
 assert.equal(new Bun.CryptoHasher("sha256").update(data).digest("hex"),sha,file);
 return data.toString();
}
function edit(s:string,key:string,to:string){
 assert.equal(s.split(key).length,2,"stale Village adapter "+key);
 return s.replace(key,()=>to);
}
let wrapper=pin("run.ts","8bebfdbf27f43ab854886e767145132a188f08b45bc274acbe4667ab1fc52660");
pin("audit.luau","f47baecdc21d78f5c2bb64277973ef2961764471e17416af822edc8326db588e");
pin("install.luau","edac6efd9b92b262ba5e055f1d6553c748e5e78bb9cc02c15308695188dd9548");
pin("inventory.luau","573f71e2d93124b7977c3ceb3aa85c6d4a9f60fbc166a2da8779743e0c37a4dc");
let observe=pin("observe.luau","8d7fcbc21ef175c2eba5641edc8e95766b14f3843120216d10408af4b4994a76");
const validate=pin("validate.ts.txt","5c6c7777a3c482f4f8babd52bc603c765695f7dbd02541f694b941f70d7472ce");
observe=edit(observe,"for id,held in observer.held do",`local timing={}
 for id,held in observer.held do
  timing[id]={dt=table.create(180),boundaries={},fetch={}}`);
observe=edit(observe,"rows[id].moves[src]=p.MeshContent.Uri",`local uri=p.MeshContent.Uri
  rows[id].moves[src]=uri
  local fetch=timing[id].fetch
  if not fetch[uri] then fetch[uri]={rows[id].samples,0,0,0,0,0,0,0,0} end`);
// Same URI observer in both arms. At most 48 distinct movers per owner.
// Scope through the last observation of the current owner, not to eventual completion.
observe=edit(observe," end\n local function sweep()",`  for uri,t in timing[id].fetch do
   local state=status(uri)
   t[2]=row.samples
   if state=="Loading" then
    if t[3]==0 then t[3]=row.samples end
    t[4]=row.samples
    t[5]+=1
   elseif state=="Success" then t[6]+=1
   elseif state=="None" then t[7]+=1
   elseif state=="Failure" then t[8]+=1
   elseif state=="TimedOut" then t[9]+=1
   else error("unknown moving URI state "..state) end
  end
 end
 local function sweep()`);
observe=edit(observe,'   run.RenderStepped:Wait()','   local dt=run.RenderStepped:Wait()');
observe=edit(observe,'if focus then inspect(focus,renderedView) end',`if focus then
    local series=timing[focus]
    table.insert(series.dt,math.round(dt*100000)/100)
    if renderedView==focus and not series.firstCamera then series.firstCamera=#series.dt end
    inspect(focus,renderedView)
   end`);
observe=edit(observe,'row.at=frames[id]',`row.at=frames[id]
   script:SetAttribute("VillageTimes_"..id,http:JSONEncode(timing[id]))`);
wrapper=edit(wrapper,"const dir=import.meta.dir;",'const dir='+JSON.stringify(paired)+';');
wrapper=edit(wrapper,'JSON.stringify(path("runs"))','JSON.stringify('+JSON.stringify(resolve(dir,"runs"))+')');
wrapper=edit(wrapper,'Village strict readiness experiment,','Village sweep frame timing and motion URI state,');
wrapper=edit(wrapper,'local("observe.luau")',JSON.stringify(observe));
wrapper=edit(wrapper,'"-- CAMERA",camera);','"-- CAMERA",edit(camera,"frames[id][step]=ms()","frames[id][step]=ms()\\n  timing[id].boundaries[step]=#timing[id].dt+1"));');
const report=readFileSync(resolve(dir,"report.ts.txt"),"utf8");
wrapper=edit(wrapper,'local("validate.ts.txt")',JSON.stringify(validate+"\n"+report));
wrapper=edit(wrapper,"new Bun.Transpiler",`for(const proof of ["OpeningAssets.waitForSoloField","bench.verify(arena","BenchVillageVote","ready,math.round","timing[id].boundaries","local dt=run.RenderStepped:Wait()","BenchVillageAssembly","timing[focus]","inspect(focus,renderedView)","original collider ledger mismatch","BenchDonorGroup","SweepClosed","coverage.rigs","VillageTimes_","BenchVillageFrames"]) assert(src.includes(proof),proof);
new Bun.Transpiler`);
new Bun.Transpiler({loader:"ts"}).transformSync(wrapper);
plugin({name:"village-motion-frames",setup(b){
 b.onLoad({filter:/.*/,namespace:"village-motion-frames"},()=>({contents:wrapper,loader:"ts"}));
}});
const mod="village-motion-frames:run";
await import(mod);
