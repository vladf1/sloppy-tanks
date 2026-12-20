// Read-only extension to v2. Only the rebuilt-ready acknowledgement is
// delayed, by two client PreRender ticks. Never change Model pivots or parts.
import {plugin} from "bun";
import {readFileSync} from "node:fs";
import {resolve} from "node:path";
import assert from "node:assert/strict";
const here=import.meta.dir;
const v2=resolve(here,"../superstress-donor-ab-v2");
const read=(p:string)=>readFileSync(resolve(here,p),"utf8");
let driver=read(resolve(v2,"run.ts"));
function edit(old:string,updated:string){
 assert.equal(driver.split(old).length,2,old);
 driver=driver.replace(old,()=>updated);
}
edit("const base=import.meta.dir;", "const base="+JSON.stringify(here)+";");
edit("const local=(p:string)=>read(resolve(base,p));","const local=(p:string)=>read(resolve("+JSON.stringify(v2)+",p));");
const helper=read("pose.luau");
const serverStart=helper+[
 'local restRecords=require(game.ServerScriptService.SloppyTanks.HouseCollapse).bench',
 'for _,id in {71,72} do reportPose(nil,id,arena.covers[id].model,restRecords[id],anchor) end',
].join("\n");
const clientStart=helper+[
 'for _,id in {71,72} do reportPose(nil,id,audit.models[id],nil,t0) end',
 read("frames.luau"),
].join("\n");
const waitForTicks=[
 'for tick=1,2 do',
 ' run.PreRender:Wait()',
 ' for _,owner in {71,72} do reportPose("Pre"..tick,owner,audit.models[owner],nil,t0) end',
 'end',
].join("\n");
const inject=[
 "server=replace(server,'local anchor = os.clock()','local anchor = os.clock()\\n'+"+JSON.stringify(serverStart)+");",
 "server=replace(server,'stage(0,\"rebuilt\")','for _,id in {71,72} do reportPose(\"Server\",id,arena.covers[id].model,records[id],anchor) end\\n stage(0,\"rebuilt\")');",
 "client=replace(client,'audit.verify(arena,\"hull\")','audit.verify(arena,\"hull\")\\n'+"+JSON.stringify(clientStart)+");",
 "client=replace(client,'pulse:FireServer(\"rebuilt\")',"+JSON.stringify(waitForTicks)+"+'\\n pulse:FireServer(\"rebuilt\")');",
 "client=replace(client,'watchScrap(later,backedParts)','riseFrame(watchScrap(later,backedParts),backings[later]==true)');"
].join("\n");
edit('let src=read("roblox/tools/house-packed-ab.ts");',inject+'\nlet src=read("roblox/tools/house-packed-ab.ts");');
edit('local("validate.ts.txt")+','local("validate.ts.txt")+'+JSON.stringify(read("validate.ts.txt"))+'+');
edit("coverage,physical,assemblies,guardMs,", "coverage,physical,assemblies,guardMs,poses,phases,");
edit("/BenchScrap|BenchCook|","/BenchRiseFrame|BenchScrap|BenchCook|");
edit("Forced Team Superstress, guarded first control.","Forced Team Superstress, v2 rest-pose proof, +2 client render ticks before restrike.");
edit("Both exact Superstress arms compiled","Both exact Superstress transform probes compiled");
new Bun.Transpiler({loader:"ts"}).transformSync(driver);
plugin({name:"rise-pair",setup(build){build.onLoad({filter:/.*/,namespace:"rise-pair"},()=>({contents:driver,loader:"ts"}))}});
const mod="rise-pair:run";
await import(mod);
