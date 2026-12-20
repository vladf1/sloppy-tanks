// From the project root. Never rewrites generated data, a tracked file or an existing place.
import {statSync,readFileSync,writeFileSync} from "node:fs";
import {resolve} from "node:path";
import assert from "node:assert/strict";
const path=(n:string)=>resolve(import.meta.dir,n);
const read=(n:string)=>readFileSync(path(n),"utf8");
const hash=(x:Uint8Array)=>new Bun.CryptoHasher("sha256").update(x).digest("hex");
const sha=(file:string)=>hash(readFileSync(file));
const run=(...cmd:string[])=>assert(Bun.spawnSync(cmd,{stdout:"inherit",stderr:"inherit"}).success,cmd.join(" "));
const source="artifacts/performance/superstress-rise-release/SloppyTanks.rbxl";
const stock="1fd0300e0e53e0925eee7b20cd70e66020af9878eae9311966aa16cb7980ab5f";
assert.equal(sha(source),stock);
run("python3",path("geometry.py"));
const geometry=JSON.parse(read("geometry.json"));
const base=path("../opaque-delta-build/LocalBenchSkinCook.luau");
assert.equal(sha(base),"053728ad55de0a121b2e8f0bc4faf79ad9a98ee32068ac8c0cb4ec171e4a5f23");
const cook=read(base).replace("125 rigidly","95 sill-only rigidly").replace("center, uri, stats","center, digest, stats")
 .replace("entry.uri == uri","entry.digest == digest").replace('"_" .. joint,','"_" .. entry.bodies[joint],');
assert(cook.includes("entry.bodies[joint]")&&!cook.includes("uri"));
writeFileSync(path("LocalBenchSkinCook.luau"),cook);
const project=JSON.parse(readFileSync("roblox/build/publish.project.json","utf8"));
const storage=project.tree.ServerStorage;
assert.deepEqual(Object.keys(storage).sort(),["MeshBytes","MeshIndexes"]);
const pages:any={$className:"Folder",Metadata:{$path:path("Metadata.luau")}};
const meta=["local chunks,models={},{}"];
let peak=0,packedBytes=0;
for(const row of geometry.report){
 const bytes=readFileSync(path("raw/"+row.prefix));
 assert.equal(hash(bytes),row.rawSha256);
 const {owner,chunk,bodies,sources,vertices,triangles,uvs,prefix,box,material}=row;
 const joints=bodies.length;
 assert(!pages[prefix]&&new Set(bodies).size===joints&&joints===sources.length);
 const start=joints*14+vertices*(uvs?36:28);
 assert(vertices<=32768&&bytes.length===start+triangles*6);
 let prev=0;
 for(let i=start;i<bytes.length;i+=6){
  const a=bytes.readUInt16LE(i),b=bytes.readUInt16LE(i+2),c=bytes.readUInt16LE(i+4);
  assert(Math.max(a,b,c)<vertices);
  bytes.writeInt16LE(a-prev,i); bytes.writeInt16LE(b-a,i+2); bytes.writeInt16LE(c-a,i+4); prev=a;
 }
 const compressed=Buffer.from(Bun.zstdCompressSync(bytes,{level:18}));
 assert.deepEqual(Buffer.from(Bun.zstdDecompressSync(compressed)),bytes);
 pages[prefix]={$className:"Folder",$attributes:{Zstd:{BinaryString:compressed.toString("base64")}}};
 const pivots=row.pivots.map((xyz:number[])=>"{"+xyz.join(",")+"}").join(",");
 meta.push(`chunks[${chunk}]={owner=${owner},chunk=${chunk},group="Sills",prefix="${prefix}",digest="${row.rawSha256}",vertices=${vertices},triangles=${triangles},uvs=${uvs},material=${material?JSON.stringify(material):"nil"},box={${box}},bodies={${bodies}},sources={${sources}},joints=${joints},pivots={${pivots}}}`,
 `models[${owner}]=models[${owner}] or {} table.insert(models[${owner}],chunks[${chunk}])`);
 row.deltaSHA=hash(compressed);row.deltaZstd=compressed.length;
 packedBytes+=compressed.length;peak=Math.max(peak,compressed.length);
}
meta.push(`return {sourceHash="${geometry.sourceHash}",models=models,chunks=chunks,groups={Sills={parts=chunks}}}`);
writeFileSync(path("Metadata.luau"),meta.join("\n")+"\n");
storage.LocalBenchPages=pages;
storage.MeshIndexes.LocalBenchSkinCook={$path:path("LocalBenchSkinCook.luau")};
writeFileSync(path("sills.project.json"),JSON.stringify(project));
const b=path("B.rbxl");
run("rojo","build",path("sills.project.json"),"-o",b);
const plan={...geometry,source,stock,candidate:sha(b),metadata:sha(path("Metadata.luau")),cook:sha(path("LocalBenchSkinCook.luau")),peak,packedBytes,size:statSync(b).size,growth:statSync(b).size-statSync(source).size};
writeFileSync(path("plan.json"),JSON.stringify(plan));
run("lune","run","roblox/tools/check-place.luau",b,"--compact-stress");
run("lune","run",path("verify.luau"));
writeFileSync(path("manifest.json"),JSON.stringify(plan));
console.log("verified candidate",plan.candidate,"size",plan.size,"growth",plan.growth, "Zstd",plan.packedBytes,"peak",peak);
