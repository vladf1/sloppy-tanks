// CLI: bun artifacts/performance/superstress-fixed/run.ts --check <stock.rbxl> <sha256>
//      bun artifacts/performance/superstress-fixed/run.ts <fresh-slot> <stock.rbxl> <sha256> [AB|BA]
// Reuse the exact v2 poses, matched render ticks, ledger and assertions. A
// gets instrumentation only. B receives the three corresponding A modules
// in the disposable Edit copy before those exact same probes are installed.
import { plugin } from "bun";
import { readFileSync, realpathSync } from "node:fs";
import { resolve } from "node:path";
import { spawnSync } from "node:child_process";
import assert from "node:assert/strict";

const dir=import.meta.dir;
const read=(p:string)=>readFileSync(resolve(dir,p),"utf8");
const [slot,file,digest,order="AB",...extra]=process.argv.slice(2);
assert(!extra.length&&(slot==="--check"||/^[1-9]\d*$/.test(slot))&&file?.endsWith(".rbxl")
 &&/^[a-fA-F0-9]{64}$/.test(digest??"")&&["AB","BA"].includes(order),
 "run.ts (--check | first-slot) <fixed stock.rbxl> <sha256> [AB|BA]");
const hash=(data:Uint8Array|string)=>new Bun.CryptoHasher("sha256").update(data).digest("hex");
const stock=realpathSync(file), sha=digest.toLowerCase();
assert.equal(hash(readFileSync(stock)),sha,"A: mismatched candidate SHA");
const result=spawnSync("lune",["run",resolve(dir,"extract.luau"),stock],{encoding:"utf8",timeout:15000});
assert.equal(result.status,0,result.stderr);
const sources:Record<string,string>=JSON.parse(result.stdout);
const keys=["Arena","HouseCollapse","Levels.Superstress"];
assert.deepEqual(Object.keys(sources).sort(),keys);
const moduleHashes=Object.fromEntries(keys.map(key=>[key,hash(sources[key])]));
const patchB=[
 'do',
 ' assert(game.PlaceId==0 and game:GetService("RunService"):IsEdit() and workspace:GetAttribute("TestHybridHouses")==true)',
 ' local srv=game.ServerScriptService.SloppyTanks',
 ' local function apply(m,source)',
 '  assert(m:IsA("ModuleScript") and not m.Source:find("riseOffset",1,true),"unexpected B module")',
 '  m.Source=source',
 '  assert(m.Source==source,"incomplete replacement "..m.Name)',
 ' end',
 ...keys.map(k=>' apply(srv.'+k+','+JSON.stringify(sources[k])+')'),
 'end\n'
].join("\n");
assert(!patchB.includes("]====]"),"embedded delimiter");
console.log("Fixed stock A",stock,sha,"\nCopied into B in Edit only",moduleHashes);
process.argv.splice(3,2);
let v2=read("../superstress-donor-ab-v2/run.ts");
function replace(s:string,a:string,b:string){
 assert.equal(s.split(a).length,2,"missing/ambiguous "+a);
 return s.replace(a,()=>b);
}
v2=replace(v2,'const a=resolve(m.source),','const a='+JSON.stringify(stock)+'; m.stock='+JSON.stringify(sha)+'; const ');
v2=replace(v2,'return replace(local("install.luau"),','return (packed?'+JSON.stringify(patchB)+':"")+replace(local("install.luau"),');
v2=replace(v2,'bake:m.installer}', 'bake:m.installer,fromA:'+JSON.stringify(moduleHashes)+'}');
v2=replace(v2,'{ server.HouseCollapse, server.HouseFootings,','{ server.Arena, server.HouseCollapse, server.HouseFootings,');
const copy='copyFileSync(places[arm], place, constants.COPYFILE_EXCL);';
const copyCheck=copy+'\n    if(new Bun.CryptoHasher("sha256").update(readFileSync(place)).digest("hex")!==({A:"'+sha+'",B:"d457e3da44f451d2f48e90fb7285d0657aea4ffb199ec8a4423393e57c1d623f"})[arm])throw Error("Changed package");';
v2=replace(v2,'new Bun.Transpiler(', 'patch('+JSON.stringify(copy)+','+JSON.stringify(copyCheck)+');\nnew Bun.Transpiler(');
let rise=read("../superstress-rise/run.ts");
rise=replace(rise,'const here=import.meta.dir;', 'const here='+JSON.stringify(dir)+';');
rise=replace(rise,'read(resolve(v2,"run.ts"))',JSON.stringify(v2));
rise=replace(rise,'readFileSync(resolve(here,p),','readFileSync(resolve(here,"../superstress-rise",p),');
new Bun.Transpiler({loader:"ts"}).transformSync(rise);
plugin({name:"fixed-pose",setup(build){
 build.onLoad({filter:/.*/,namespace:"fixed-pose"},()=>({contents:rise,loader:"ts"}));
}});
const id="fixed-pose:run";
await import(id);
