// Offline only. Use the already validated dry-run project. Never touch its files.
import assert from "node:assert/strict";
import { readFileSync, writeFileSync, mkdirSync, copyFileSync } from "node:fs";
import { join, resolve } from "node:path";
const output = resolve("artifacts/performance/opaque-kit-build");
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
const bake = read(src("bake.studio.luau"));
const rawHashes: Record<number, string> = {
  28: "4ecf37e80d016b8547accc7427ef1aa4c5c4a375d6c2024f236a724b072b5f56",
  29: "958018b69ea71d72891dcf26c1dc70ff77e7f35943fb3108fc860d9358a86801",
  30: "4a261161ef7e54bf3008e568111498bc683e2d571986d08ad72336f9a19b42f7",
  31: "3373b819f8b8c970d813094333824fa7aca94f0ce95d882320b55c7ea220221f",
  22: "0a2538f07437bbff7077f7b58405e2025a639e2916825f861b9a17cffc0f03dd",
  23: "fbe3ebd62b5131a611d91a8d3f94335ed01db798f437470c5c05dee87b600bb7",
  24: "a4998180a1f09f314490829bc661d9de79cc828db8ecc34b7b7d93e9442e80aa",
};
// Zstd output may differ across Bun versions. Always check the raw bytes.
const report = [];
const modules: Record<string, string> = {};
for (const [owner, name, hash, assetId, chunks] of [
  [71, "HouseHybrid_Neighborhood_01", "a9dfa20c004ea850", "128888346657698", [28, 29, 30, 31]],
  [84, "HouseHybrid_Neighborhood_02", "7f1df8bf4a630bf5", "118327552193453", [22, 23, 24]],
] as const) {
  const bytes = readFileSync("roblox/build/models/" + name + ".glb");
  const index = read("roblox/src/meshes/" + name + ".luau");
  assert.equal(sha(bytes), assets[name].hash);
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
  const group = index.split("[" + owner + "] = {")[1].split("\n\t\t},")[0];
  const mappings = [
    ...group.matchAll(/chunk = (\d+), bodies = \{ ([^}]+) \}, sources = \{ ([^}]+) \}/g),
  ].map((m) => ({
    chunk: Number(m[1]),
    bodies: m[2].split(",").map(Number),
    sources: m[3].split(",").map(Number),
  }));
  assert.deepEqual(
    mappings.map((x) => x.chunk),
    chunks,
  );
  const lines = [
    "-- Exact GLB attribute columns for the Studio house " + owner + " trial.",
    "return {",
  ];
  for (const rig of mappings) {
    const id = rig.chunk;
    const node = scene.nodes.find((entry: { name: string }) => entry.name === "c" + id);
    // The matching URI is a property of the Studio upload, absent from the GLB.
    const uris = [
      ...bake.matchAll(/\["(rbxassetid:\/\/\d+)"\] = \{group = "(\w+)", chunk = (\d+)\}/g),
    ].filter((m) => m[2] === name && +m[3] === id);
    assert.equal(uris.length, 1);
    const uri = uris[0][1];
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
    assert.equal(uvs, id !== 22 && id !== 28);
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
    lines.push(
      `  [${id}] = { vertices = ${vertices}, triangles = ${indices / 3}, joints = ${joints.length}, uvs = ${uvs},`,
    );
    lines.push('    bytes = "' + data + '" },');
    assert(Buffer.from(Bun.zstdDecompressSync(zstd)).equals(raw));
    assert.equal(sha(raw), rawHashes[id], "Changed GLB data for c" + id);
    report.push({
      ...rig,
      owner,
      uri,
      hash,
      box,
      vertices,
      triangles: indices / 3,
      repeatedFaces,
      uvs,
      rawSha256: sha(raw),
      bytes: raw.length,
      zstd: zstd.length,
    });
    if (id === 22) {
      modules.LocalBench84Main = lines.join("\n") + "\n}\n";
      lines.splice(0, lines.length, "return {");
    }
  }
  modules[owner === 84 ? "LocalBench84Trim" : "LocalBenchSkinData"] = lines.join("\n") + "\n}\n";
}
assert.equal(new Set(report.map((r) => r.uri)).size, 7);
assert.equal(
  report.reduce((n, r) => n + r.bytes, 0),
  1141728,
);
assert.equal(
  report.reduce((n, r) => n + r.bodies.length, 0),
  58,
);
mkdirSync(output, { recursive: true });
for (const [key, source] of Object.entries(modules)) {
  assert(source.length < 200000);
  const path = join(output, key + ".luau");
  writeFileSync(path, source);
  storage.MeshIndexes[key] = { $path: path };
}
storage.MeshIndexes.LocalBenchSkinCook = { $path: src("LocalBenchSkinCook.luau") };
const projectFile = join(output, "trial.project.json");
const baseline = join(output, "A.rbxl"),
  candidate = join(output, "B.rbxl");
copyFileSync("roblox/build/SloppyTanks.rbxl", baseline);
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
console.log("Verified seven original skin payloads. Local places:", baseline, candidate);
