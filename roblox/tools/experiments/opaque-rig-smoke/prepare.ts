// Offline fixture preparation only. No place build, Studio session or asset request.
import assert from "node:assert/strict";
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { join, resolve } from "node:path";
const [kit, reportPath] = process.argv.slice(2);
assert(kit && reportPath, "prepare.ts <opaque125-kit directory> <all-map report.json>");
const src = (name: string) => join(import.meta.dir, name);
const text = (name: string) => readFileSync(name, "utf8");
const sha = (buf: Uint8Array) => new Bun.CryptoHasher("sha256").update(buf).digest("hex");
const report = JSON.parse(text(reportPath));
const out = resolve("artifacts/performance/opaque-rig-smoke-output");
mkdirSync(out, { recursive: true });
const modules: string[] = [];
const meta = [];
const pinned = [
  ["Village", 9, 10, 48, "dac2d813096e51fc85121c2c3e65b263f5d9357b8fd8b4c20799bbccf4e39545"],
  ["StressTest", 95, 28, 44, "c8c1b8416d4299107a87d6b286f05015afecc0448724a40bef510939ba33e611"],
  ["Superstress", 71, 1, 28, "9e9183818a47468bc0987026b594514c595253a972751389aa686cf7f40ac6ab"],
] as const;
function add(name: string, source: string) {
  assert(source.length < 180000 && !source.includes("]====]"));
  modules.push('add(pages,"ModuleScript",' + JSON.stringify(name) + ",[====[" + source + "]====])");
}
for (const [level, owner, chunk, joints, expected] of pinned) {
  const map = report[level];
  const row = map.report
    .slice()
    .sort((a, b) => b.sources.length - a.sources.length || b.vertices - a.vertices)[0];
  assert.deepEqual(
    [row.owner, row.chunk, row.bodies.length, row.rawSha256],
    [owner, chunk, joints, expected],
  );
  const name = row.group;
  const shard = map.shards.find((s) => s.group === name);
  const bytes = readFileSync("roblox/build/models/" + name + ".glb");
  assert.equal(sha(bytes), shard.hash);
  const jsonSize = bytes.readUInt32LE(12);
  const scene = JSON.parse(bytes.subarray(20, 20 + jsonSize).toString());
  const binary = bytes.subarray(28 + jsonSize);
  const node = scene.nodes.find((n) => n.name === "c" + chunk);
  const prim = scene.meshes[node.mesh].primitives[0];
  const attrs = prim.attributes;
  function view(pointer: number) {
    const a = scene.accessors[pointer],
      v = scene.bufferViews[a.bufferView];
    assert(!a.byteOffset && !v.byteStride);
    return binary.subarray(v.byteOffset, v.byteOffset + v.byteLength);
  }
  const slots = view(attrs.JOINTS_0),
    header = Buffer.alloc(14 * joints);
  const children = scene.skins[node.skin].joints.slice(1);
  assert.equal(children.length, joints);
  let i = 0;
  for (const [j, idx] of children.entries()) {
    const start = i;
    while (i < row.vertices && slots[4 * i] === j + 1) i++;
    assert(i > start);
    const [x, y, z] = scene.nodes[idx].translation ?? [0, 0, 0];
    header.writeUInt16LE(i - start, 14 * j);
    header.writeFloatLE(-x, 14 * j + 2);
    header.writeFloatLE(y, 14 * j + 6);
    header.writeFloatLE(-z, 14 * j + 10);
  }
  assert.equal(i, row.vertices);
  assert(attrs.TEXCOORD_0 === undefined && !row.uvs);
  const raw = Buffer.concat([
    header,
    view(attrs.POSITION),
    view(attrs.NORMAL),
    view(attrs.COLOR_0),
    view(prim.indices),
  ]);
  assert.equal(sha(raw), expected);
  assert.equal(raw.length, row.bytes);
  const z = Bun.zstdCompressSync(raw, { level: 3 });
  assert(Buffer.from(Bun.zstdDecompressSync(z)).equals(raw));
  const b64 = Buffer.from(z).toString("base64"),
    prefix = level + "_",
    limit = 172000;
  const pages = Math.ceil(b64.length / limit);
  for (let page = 0; page < pages; page++)
    add(prefix + (page + 1), 'return "' + b64.slice(page * limit, (page + 1) * limit) + '"');
  meta.push({
    level,
    owner,
    chunk,
    joints,
    group: name,
    prefix,
    pages,
    hash: row.hash,
    sourceHash: map.sourceHash,
    asset: shard.assetId,
    vertices: row.vertices,
    triangles: row.triangles,
    uvs: false,
    bodies: row.bodies,
    sources: row.sources,
    expected,
  });
  console.log(level, owner, chunk, joints, raw.length, expected);
}
add(
  "Metadata",
  'local rows=game:GetService("HttpService"):JSONDecode([==[' +
    JSON.stringify(meta) +
    "]==])\nlocal catalog={rows=rows,groups={},byUri={}}\nfor _,r in rows do catalog.groups[r.group]={parts={[r.chunk]=r}} end\nreturn catalog",
);
add("Cook", text(join(kit, "LocalBenchSkinCook.luau")));
let fixture = text(src("install.luau"));
for (const [key, replacement] of Object.entries({
  PAGES: modules.join("\n"),
  BAKE: text(join(kit, "bake.studio.luau")),
  SERVER: text(src("server.luau")),
  CLIENT: text(src("client.luau")),
})) {
  const needle = "__" + key + "__";
  assert.equal(fixture.split(needle).length, 2);
  fixture = fixture.replace(needle, () => replacement);
}
const destination = join(out, "install.studio.luau");
writeFileSync(destination, fixture);
const test = Bun.spawnSync(["lune", "run", src("check.luau"), destination], {
  stdout: "inherit",
  stderr: "inherit",
});
assert(test.success);
console.log(destination, fixture.length);
