// Rebuild the three r110 local experiments without modifying a published place.
// Run from the repository root. All drivers pin their exact manifest bytes.
import assert from "node:assert/strict";
import { join, resolve, dirname } from "node:path";
import {
  readFileSync as get,
  writeFileSync as put,
  statSync,
  existsSync,
  mkdirSync,
  copyFileSync,
  constants,
} from "node:fs";
const [level, option, extra] = process.argv.slice(2);
assert(
  (level === "Village" || level === "Superstress" || level === "StressTest") &&
    (option === undefined || option === "--check") &&
    extra === undefined,
  "build.ts Village|Superstress|StressTest [--check]",
);
const folder = level.toLowerCase();
const kit = (file: string) => join(import.meta.dir, file);
const src = (file: string) => resolve("artifacts/performance/opaque-" + folder, file);
const read = (file: string) => get(file, "utf8");
const hash = (data: Uint8Array) => new Bun.CryptoHasher("sha256").update(data).digest("hex");
const sha = (file: string) => hash(get(file));
const pins = JSON.parse(read(kit(folder + "/pins.json")));
assert.equal(pins.level, level);
const source = "artifacts/performance/solo-damage-recovery-release/SloppyTanks.rbxl";
const stock = "05f093b0d451e43f1de2b4ef028d3cfd622c6c44402e203a35ce58180cac9a1e";
assert.equal(pins.stock, stock);
const audit = "artifacts/performance/opaque-map-inventory.json";
assert.equal(sha(audit), "5589cfbac166e0bd2eb2aca1475f3dc79e5f18d1cf241cd4abb556bf74a49389");
const inventory = JSON.parse(read(audit))[level];
const { shards, report, sourceHash } = inventory;
assert.equal(sourceHash, pins.sourceHash);
assert.equal(shards.length, pins.shards.length);
assert.equal(report.length, pins.skins);
const installer = kit(folder + "/bake.studio.luau");
assert.equal(sha(installer), pins.installer);
// The measured cookers differ in the count and level in the header comment.
const cook = read(kit("LocalBenchSkinCook.luau")).replace("65 Village", pins.skins + " " + level);
assert.equal(hash(Buffer.from(cook)), pins.cook);
function verifyPackage() {
  for (const [file, pin] of [
    ["bake.studio.luau", pins.installer],
    ["LocalBenchSkinCook.luau", pins.cook],
    ["Metadata.luau", pins.metadata],
    ["B.rbxl", pins.candidate],
    ["manifest.json", pins.manifestSha256],
  ])
    assert.equal(sha(src(file)), pin, file);
  const m = JSON.parse(read(src("manifest.json")));
  assert.equal(m.source, source);
  assert.equal(m.stock, stock);
  assert.equal(m.candidate, pins.candidate);
  assert.equal(m.report.length, pins.skins);
  assert.equal(m.packedBytes, pins.packedBytes);
  for (const [i, row] of m.report.entries()) {
    assert.equal(row.rawSha256, report[i].rawSha256);
    assert.equal(row.owner, report[i].owner);
    assert.equal(row.group, report[i].group);
    assert.equal(row.chunk, report[i].chunk);
  }
  console.log(
    "Verified package",
    level,
    m.candidate,
    m.size,
    "growth",
    m.growth,
    "raw",
    m.rawBytes,
    "packed",
    m.packedBytes,
  );
}
if (option === "--check") {
  assert.equal(sha(source), stock);
  verifyPackage();
  process.exit(0);
}
const dry = "roblox/build/SloppyTanks.rbxl";
assert.equal(sha(dry), stock, "Expected the exact r110 compact-stress dry run");
if (!existsSync(source)) {
  mkdirSync(dirname(source), { recursive: true });
  copyFileSync(dry, source, constants.COPYFILE_EXCL);
}
assert.equal(sha(source), stock);
assert(
  !existsSync(src("")),
  "Use a fresh output directory or --check to verify an existing package",
);
mkdirSync(src(""));
copyFileSync(installer, src("bake.studio.luau"));
put(src("LocalBenchSkinCook.luau"), cook);
const project = JSON.parse(read("roblox/build/publish.project.json"));
const storage = project.tree.ServerStorage;
assert.deepEqual(Object.keys(storage).sort(), ["MeshBytes", "MeshIndexes"]);
const pages: any = { $className: "Folder", Metadata: { $path: src("Metadata.luau") } };
const meta = ["local groups={}"];
let rawBytes = 0,
  packedBytes = 0,
  peak = 0;
for (const shard of shards) {
  const group = shard.group;
  const digest = sha("roblox/src/meshes/" + group + ".luau");
  const expected = pins.shards.find((s: any) => s.group === group);
  assert.deepEqual({ ...shard, indexSha256: digest }, expected);
  // Preserve the exact formats consumed by the archived Studio drivers.
  if (level !== "Village") shard.indexSha256 = digest;
  const glb = get("roblox/build/models/" + group + ".glb");
  assert.equal(hash(glb), shard.hash);
  const size = glb.readUInt32LE(12);
  const scene = JSON.parse(glb.subarray(20, 20 + size).toString());
  const bin = glb.subarray(28 + size);
  const rows = report.filter((row: any) => row.group === group);
  assert.equal(rows.length, shard.skins);
  meta.push(
    "groups." +
      group +
      "={asset=" +
      shard.assetId +
      ',hash="' +
      shard.module +
      '",count=' +
      shard.skins +
      ",joints=" +
      shard.joints +
      ",parts={}}",
  );
  function view(at: number) {
    const a = scene.accessors[at],
      v = scene.bufferViews[a.bufferView];
    assert(!a.byteOffset && !v.byteStride);
    return bin.subarray(v.byteOffset, v.byteOffset + v.byteLength);
  }
  // Rebuild each 14-byte rigid run header from the exported skin, then
  // verify the independent audit digest over all streams before compression.
  for (const row of rows) {
    const { chunk, owner, vertices, triangles, uvs } = row;
    const joints = row.sources.length;
    assert.equal(row.bodies.length, joints);
    const node = scene.nodes.find((n: any) => n.name === "c" + chunk);
    const prim = scene.meshes[node.mesh].primitives[0];
    const attrs = prim.attributes;
    const slots = view(attrs.JOINTS_0);
    const bones = scene.skins[node.skin].joints.slice(1);
    const header = Buffer.alloc(14 * joints);
    assert.equal(bones.length, joints);
    let next = 0;
    for (const [index, bone] of bones.entries()) {
      const at = next;
      while (next < vertices && slots[next * 4] === index + 1) next++;
      assert(next > at);
      assert.equal(scene.nodes[bone].name, "b" + chunk + "_" + (index + 1));
      const [x, y, z] = scene.nodes[bone].translation ?? [0, 0, 0];
      header.writeUInt16LE(next - at, 14 * index);
      header.writeFloatLE(-x, 14 * index + 2);
      header.writeFloatLE(y, 14 * index + 6);
      header.writeFloatLE(-z, 14 * index + 10);
    }
    assert.equal(next, vertices);
    assert.equal(uvs, attrs.TEXCOORD_0 !== undefined);
    const raw = Buffer.concat([
      header,
      view(attrs.POSITION),
      view(attrs.NORMAL),
      view(attrs.COLOR_0),
      ...(uvs ? [view(attrs.TEXCOORD_0)] : []),
      view(prim.indices),
    ]);
    assert.equal(hash(raw), row.rawSha256);
    assert.equal(raw.length, row.bytes);
    rawBytes += raw.length;
    const end = 14 * joints + vertices * (uvs ? 36 : 28);
    assert(vertices <= 32768 && end + triangles * 6 === raw.length);
    // The first index is relative to the previous face's first index,
    // the other two are relative to the current first. Preserve repeated corners.
    let prev = 0;
    for (let i = end; i < raw.length; i += 6) {
      const a = raw.readUInt16LE(i),
        b = raw.readUInt16LE(i + 2),
        c = raw.readUInt16LE(i + 4);
      assert(Math.max(a, b, c) < vertices);
      raw.writeInt16LE(a - prev, i);
      raw.writeInt16LE(b - a, i + 2);
      raw.writeInt16LE(c - a, i + 4);
      prev = a;
    }
    const frame = Buffer.from(Bun.zstdCompressSync(raw, { level: 18 }));
    assert.deepEqual(Buffer.from(Bun.zstdDecompressSync(frame)), raw);
    const prefix = level[0] + group.slice(-2) + "C" + chunk;
    assert(!pages[prefix]);
    pages[prefix] = {
      $className: "Folder",
      $attributes: { Zstd: { BinaryString: frame.toString("base64") } },
    };
    meta.push(
      "groups." +
        group +
        ".parts[" +
        chunk +
        "]={group='" +
        group +
        "',prefix='" +
        prefix +
        "',chunk=" +
        chunk +
        ",owner=" +
        owner +
        ",joints=" +
        joints +
        ",vertices=" +
        vertices +
        ",triangles=" +
        triangles +
        ",uvs=" +
        uvs +
        "}",
    );
    Object.assign(row, { prefix, deltaSHA: hash(frame), deltaZstd: frame.length });
    packedBytes += frame.length;
    peak = Math.max(peak, frame.length);
  }
}
assert.equal(rawBytes, pins.rawBytes);
meta.push("return {groups=groups,sourceHash='" + sourceHash + "'}");
put(src("Metadata.luau"), meta.join("\n") + "\n");
storage.LocalBenchPages = pages;
storage.MeshIndexes.LocalBenchSkinCook = { $path: src("LocalBenchSkinCook.luau") };
const projectFile = src(folder + ".project.json");
put(projectFile, JSON.stringify(project));
const plan = {
  ...inventory,
  stock,
  source,
  packedBytes,
  rawBytes,
  peak,
  installer: sha(src("bake.studio.luau")),
  cook: sha(src("LocalBenchSkinCook.luau")),
  metadata: sha(src("Metadata.luau")),
};
assert.equal(plan.metadata, pins.metadata);
assert.equal(packedBytes, pins.packedBytes);
put(src("plan.json"), JSON.stringify(plan));
const b = src("B.rbxl");
for (const cmd of [
  ["rojo", "build", projectFile, "-o", b],
  ["lune", "run", "roblox/tools/check-place.luau", b, "--compact-stress"],
  ["lune", "run", kit("verify.luau"), level],
]) {
  const run = Bun.spawnSync(cmd, { stdout: "inherit", stderr: "inherit" });
  assert(run.success, cmd.join(" "));
}
const summary = {
  ...plan,
  perHouse: JSON.parse(read(src("counts.json"))),
  candidate: sha(b),
  size: statSync(b).size,
  growth: statSync(b).size - statSync(source).size,
};
assert.equal(
  summary.candidate,
  pins.candidate,
  "Local candidate differs from the measured package",
);
const manifest = JSON.stringify(summary);
assert.equal(hash(Buffer.from(manifest)), pins.manifestSha256, "Runner manifest mismatch");
put(src("manifest.json"), manifest);
copyFileSync(kit(folder + "/pins.json"), src("pins.json"));
verifyPackage();
