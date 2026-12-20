// v2. Keep the 850/851 diagnosis intact. Add independent server fate checks
// rather than treating an absent wall source as an expected destruction.
import {resolve} from "node:path";
import {readFileSync} from "node:fs";
import assert from "node:assert/strict";
import {plugin} from "bun";
const dir=import.meta.dir;
const read=(n:string)=>readFileSync(resolve(dir,n),"utf8");
function edit(s:string,key:string,to:string){
 assert.equal(s.split(key).length,2,"stale outcome probe "+key);
 return s.replace(key,()=>to);
}
let runner=read("run.ts").replace('const dir=import.meta.dir;','const dir='+JSON.stringify(dir)+';').replace("breadth/runs","breadth/verified-runs");
const diff=`
const movesA=readFileSync(join(output,"A","actions.json"),"utf8"), movesB=readFileSync(join(output,"B","actions.json"),"utf8");
if(movesA!==movesB) for(const row of rows)row.issues.push("non-stub shatter or drop disagreement");
`;
const observe=edit(read("../observe.luau"),"   row.missing=remaining[id]",`
   row.missing=remaining[id]
   row.removed={}
   for p,item in observer.held[id] do
    if item.rig then continue end
    local key=p.Name:sub(2)
    if remaining[id][key] and not p.Parent then row.removed[key]=true end
   end`);
let check=edit(read("../validate.ts.txt"),"    const results={};","    const results={},outcome={}; let collapsedSources=0,collapsedMoved=0;");
const strict=check.match(/         Object.keys\(sample.missing[\s\S]*?\|\| expected.some\(src=>[\s\S]*?\|\|\n/)![0];
check=edit(check,strict,"");
check=edit(check,"      if(!sample.samples",read("validate-outcomes.txt")+"\n      if(!sample.samples");
check=edit(check,'    if(targets.length===37 && summary.moves!==340) issues.push("not all 340 movers were observed");',`
    if((targets.length===37&&collapsedSources!==1276)||summary.moves!==collapsedMoved)
      issues.push("wrong total transferred pieces");
    console.log(arm,"non-stub outcomes",{sources:collapsedSources,moved:collapsedMoved,shattered:collapsedSources-collapsedMoved});
    await Bun.write(join(directory,"actions.json"),JSON.stringify(outcome));`);
const extra=read("extra.luau")+"\n"+read("outcomes.luau");
for(const [name,content] of Object.entries({"extra.luau":extra,"../observe.luau":observe,"diff.txt":diff+read("diff.txt"),"../validate.ts.txt":check}))
 runner=edit(runner,'file("'+name+'")',JSON.stringify(content));
new Bun.Transpiler({loader:"ts"}).transformSync(runner);
plugin({name:"sill-authority",setup(build){build.onLoad({filter:/.*/,namespace:"sill-authority"},()=>({contents:runner,loader:"ts"}))}});
const mod="sill-authority:run";
await import(mod);
