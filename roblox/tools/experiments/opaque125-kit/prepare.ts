// Offline only. Use the already validated dry-run project. Never touch its files.
import assert from "node:assert/strict";
import { readFileSync, writeFileSync, mkdirSync, copyFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { installer } from "./install.ts";
const output = resolve("artifacts/performance/opaque125-build");
const sha = (bytes: Uint8Array) => new Bun.CryptoHasher("sha256").update(bytes).digest("hex");
const read = (f: string) => readFileSync(f, "utf8");
const src = (file: string) => join(import.meta.dir, file);
const project = JSON.parse(read("roblox/build/publish.project.json"));
const storage = project.tree.ServerStorage;
assert.deepEqual(
  Object.keys(storage).sort(),
  ["MeshBytes", "MeshIndexes"],
  "Use only --dry-run --compact-stress",
);
assert.equal(storage.MeshIndexes.$path, resolve("roblox/src/meshes"));
assert(storage.MeshBytes.Bodies_Superstress.$attributes, "Need --compact-stress");
const assets = JSON.parse(read("roblox/assets/models.json")).groups;
const sourceHash = "ec1d48784f5fdbc3";
const inv = JSON.parse(read(src("inventory.json")));
assert.equal(inv.sourceHash, sourceHash);
const boxesBySource = [
  ...read("roblox/src/meshes/Bodies_Neighborhood.luau").matchAll(/box = \{ ([^}]+) \}/g),
].map((m) => m[1].split(",").map(Number));
const pages = join(output, "LocalBenchPages");
mkdirSync(pages, { recursive: true });
// Explicit names keep stale pages out if a different Zstd splits a skin differently.
const files: Record<string, { $path: string }> = {};
function moduleFile(name: string, content: string) {
  const file = join(pages, name + ".luau");
  assert(!files[name]);
  writeFileSync(file, content);
  files[name] = { $path: file };
}
const PAGE = 176000;
const luaMeta = ["local byUri = {}", "local groups = {}"];
const report = [];
for (const [name, hash, assetId, count, jointCount, glbHash] of [
  [
    "HouseHybrid_Neighborhood_01",
    "a9dfa20c004ea850",
    "128888346657698",
    52,
    441,
    "e3efec1905bbe61805948146a3d901f46c5a244ff071f44555a2760d24771cec",
  ],
  [
    "HouseHybrid_Neighborhood_02",
    "7f1df8bf4a630bf5",
    "118327552193453",
    52,
    467,
    "1c8eee2f27db62ed094e702f6c4db38f7274a84959604d0d6ea7bf78df4c4cb8",
  ],
  [
    "HouseHybrid_Neighborhood_03",
    "0a513c39e21f1e23",
    "75934649840238",
    21,
    177,
    "686943a831035f126ac816f228c5a00d8c9885fdf551e70d09a444ff919d9e14",
  ],
] as const) {
  const shard = name.slice(-2);
  const chunks = inv.report.filter((r) => r.group === name);
  assert.equal(chunks.length, count);
  luaMeta.push(
    "groups." +
      name +
      " = { count = " +
      count +
      ", joints = " +
      jointCount +
      ', hash = "' +
      hash +
      '", parts = {} }',
  );
  const bytes = readFileSync("roblox/build/models/" + name + ".glb");
  const index = read("roblox/src/meshes/" + name + ".luau");
  assert.equal(sha(bytes), glbHash);
  assert.equal(assets[name].hash, glbHash);
  assert.equal(hash, assets[name].module);
  assert.equal(assetId, assets[name].assetId);
  assert.equal(assets[name].version, "1");
  assert(
    index.includes('hash = "' + hash + '"') && index.includes('sourceHash = "' + sourceHash + '"'),
  );
  const jsonSize = bytes.readUInt32LE(12);
  const scene = JSON.parse(bytes.subarray(20, 20 + jsonSize).toString());
  const binary = bytes.subarray(28 + jsonSize);
  function view(id: number, width: number) {
    const accessor = scene.accessors[id];
    const view = scene.bufferViews[accessor.bufferView];
    assert(!view.byteStride && (accessor.byteOffset ?? 0) === 0);
    assert.equal(view.byteLength, width * accessor.count);
    return binary.subarray(view.byteOffset, view.byteOffset + view.byteLength);
  }

  const boxes = [...index.matchAll(/box = \{ ([^}]+) \}/g)].map((m) => m[1].split(",").map(Number));
  for (const row of chunks) {
    const { owner, chunk: id, uri } = row;
    assert.equal(row.hash, hash);
    const group = index.split("[" + owner + "] = {")[1].split("\n\t\t},")[0];
    const match = [
      ...group.matchAll(/chunk = (\d+), bodies = \{ ([^}]+) \}, sources = \{ ([^}]+) \}/g),
    ].find((m) => +m[1] === id)!;
    const rig = {
      chunk: id,
      bodies: match[2].split(",").map(Number),
      sources: match[3].split(",").map(Number),
    };
    assert.deepEqual(rig.bodies, row.bodies);
    assert.deepEqual(rig.sources, row.sources);
    assert.deepEqual(row.box, boxes[id - 1]);
    const node = scene.nodes.find((x: { name: string }) => x.name === "c" + id);
    assert.equal(scene.meshes[node.mesh].primitives.length, 1);
    assert.deepEqual(Object.keys(node).sort(), ["mesh", "name", "skin"]);
    const mesh = scene.meshes[node.mesh].primitives[0];
    const attrs = mesh.attributes;
    const vertices = scene.accessors[attrs.POSITION].count;
    const indices = scene.accessors[mesh.indices].count;
    const joints = scene.skins[node.skin].joints.slice(1);
    const skin = scene.skins[node.skin],
      root = scene.nodes[skin.joints[0]];
    assert.deepEqual(root, { children: joints, name: "r" + id });
    assert.equal(joints.length, rig.bodies.length);
    assert.equal(joints.length, rig.sources.length);
    const ibms = view(skin.inverseBindMatrices, 64);
    for (const [i, joint] of skin.joints.entries()) {
      const [x, y, z] = scene.nodes[joint].translation ?? [0, 0, 0];
      const wanted = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, -x, -y, -z, 1];
      wanted.forEach((v, k) =>
        assert.equal(Math.abs(ibms.readFloatLE(64 * i + 4 * k) - Math.fround(v)), 0),
      );
    }
    const slots = view(attrs.JOINTS_0, 4);
    const weights = view(attrs.WEIGHTS_0, 16);
    const metadata = Buffer.alloc(14 * joints.length);
    let vertex = 0;
    for (const [order, joint] of joints.entries()) {
      const jointNode = scene.nodes[joint];
      assert.equal(jointNode.name, `b${id}_${order + 1}`);
      const start = vertex;
      while (vertex < vertices && slots[vertex * 4] === order + 1) {
        assert.equal(weights.readFloatLE(vertex * 16), 1);
        for (let slot = 1; slot < 4; slot++)
          assert.equal(weights.readFloatLE(vertex * 16 + slot * 4), 0);
        vertex++;
      }
      assert(vertex > start);
      metadata.writeUInt16LE(vertex - start, 14 * order);
      const [x, y, z] = jointNode.translation ?? [0, 0, 0];
      const anchor = rig.bodies[order] === 0 ? [0, 0, 0] : boxesBySource[rig.sources[order] - 1];
      assert(
        Math.hypot(-x - anchor[0], y - anchor[1], -z - anchor[2]) < 0.001,
        "joint pivot disagrees with original body",
      );
      metadata.writeFloatLE(-x, 14 * order + 2);
      metadata.writeFloatLE(y, 14 * order + 6);
      metadata.writeFloatLE(-z, 14 * order + 10);
    }
    assert.equal(vertex, vertices);
    const uvs = attrs.TEXCOORD_0 !== undefined;
    const pos = view(attrs.POSITION, 12),
      color = view(attrs.COLOR_0, 4),
      tri = view(mesh.indices, 2);
    assert(
      scene.accessors[attrs.COLOR_0].normalized === true &&
        scene.accessors[attrs.COLOR_0].componentType === 5121,
    );

    assert.equal(indices % 3, 0);
    const min = [Infinity, Infinity, Infinity],
      max = min.map((v) => -v);
    for (let i = 0; i < vertices; ++i) {
      assert.equal(color[i * 4 + 3], 255);
      for (let axis = 0; axis < 3; ++axis) {
        const val = pos.readFloatLE(i * 12 + axis * 4) * (axis === 1 ? 1 : -1);
        min[axis] = Math.min(min[axis], val);
        max[axis] = Math.max(max[axis], val);
      }
    }
    const actual = [...min.map((v, i) => (max[i] + v) / 2), ...min.map((v, i) => max[i] - v)];
    const box = boxes[id - 1];
    const maxBoxError = Math.max(...actual.map((v, i) => Math.abs(box[i] - v)));
    assert(maxBoxError < 0.00001);
    let repeatedFaces = 0;
    for (let i = 0; i < indices; i += 3) {
      const ids = [0, 1, 2].map((k) => tri.readUInt16LE(2 * (i + k)));
      assert(ids.every((v) => v < vertices));
      if (new Set(ids).size < 3) repeatedFaces++;
    }
    const raw = Buffer.concat([
      metadata,
      view(attrs.POSITION, 12),
      view(attrs.NORMAL, 12),
      view(attrs.COLOR_0, 4),
      ...(uvs ? [view(attrs.TEXCOORD_0, 8)] : []),
      view(mesh.indices, 2),
    ]);
    const zstd = Buffer.from(Bun.zstdCompressSync(raw, { level: 18 }));
    const data = zstd.toString("base64");
    const prefix = "G" + shard + "C" + id + "_";
    const pageCount = Math.ceil(data.length / PAGE);
    for (let i = 0; i < pageCount; i++) {
      const payload = data.slice(i * PAGE, (i + 1) * PAGE);
      moduleFile(prefix + (i + 1), 'return "' + payload + '"\n');
    }
    luaMeta.push(
      "groups." +
        name +
        ".parts[" +
        id +
        '] = { uri="' +
        uri +
        '", owner=' +
        owner +
        ", chunk=" +
        id +
        ', group="' +
        name +
        '", prefix="' +
        prefix +
        '", pages=' +
        pageCount +
        ", vertices=" +
        vertices +
        ", triangles=" +
        indices / 3 +
        ", joints=" +
        joints.length +
        ", uvs=" +
        uvs +
        " }",
    );
    luaMeta.push('byUri["' + uri + '"] = groups.' + name + ".parts[" + id + "]");
    assert(Buffer.from(Bun.zstdDecompressSync(zstd)).equals(raw));
    assert.equal(raw.length, row.bytes);
    assert.equal(sha(raw), row.rawSha256, "Changed GLB data for c" + id);
    report.push({
      ...row,
      prefix,
      pageCount,
      owner,
      uri,
      hash,
      box,
      vertices,
      triangles: indices / 3,
      repeatedFaces,
      uvs,
      maxBoxError,
      rawSha256: sha(raw),
      bytes: raw.length,
      zstd: zstd.length,
    });
  }
}
assert.equal(new Set(report.map((r) => r.uri)).size, 125);
assert.equal(
  report.reduce((n, r) => n + r.bytes, 0),
  22182318,
);
assert.equal(
  report.reduce((n, r) => n + r.bodies.length, 0),
  1085,
);
assert.equal(
  report.reduce((n, r) => n + r.vertices, 0),
  675867,
);
assert.equal(
  report.reduce((n, r) => n + r.triangles, 0),
  356698,
);
luaMeta.push("return { groups=groups, byUri=byUri }");
moduleFile("Metadata", luaMeta.join("\n") + "\n");
assert(read(join(pages, "Metadata.luau")).length < 180000);
storage.LocalBenchPages = { $className: "Folder", ...files };
storage.MeshIndexes.LocalBenchSkinCook = { $path: src("LocalBenchSkinCook.luau") };
const projectFile = join(output, "trial.project.json");
const baseline = join(output, "A.rbxl"),
  candidate = join(output, "B.rbxl");
copyFileSync("roblox/build/SloppyTanks.rbxl", baseline);
for (const name of ["LocalBenchSkinCook.luau", "bake.studio.luau"])
  copyFileSync(src(name), join(output, name));
for (const packed of [false, true])
  writeFileSync(
    join(output, packed ? "packed.studio.luau" : "stock.studio.luau"),
    installer(packed),
  );
writeFileSync(projectFile, JSON.stringify(project));
for (const cmd of [
  ["rojo", "build", projectFile, "-o", candidate],
  ["lune", "run", "roblox/tools/check-place.luau", candidate, "--compact-stress"],
]) {
  const proc = Bun.spawnSync(cmd, { stdout: "inherit", stderr: "inherit" });
  assert(proc.success, cmd[0] + " failed");
}
const digest = (file: string) => sha(readFileSync(file));
writeFileSync(
  join(output, "report.json"),
  JSON.stringify(
    {
      sourceHash,
      report,
      A: digest(baseline),
      B: digest(candidate),
      cook: digest(src("LocalBenchSkinCook.luau")),
      bake: digest(src("bake.studio.luau")),
    },
    null,
    2,
  ),
);
console.log("Verified 125 original skin payloads. Local places:", baseline, candidate);
