// Only prepare an isolated Rojo project. No export, Studio, publish or place build.
import assert from "node:assert/strict";
import { readFileSync, mkdirSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
const base = resolve("artifacts/performance/opaque125-build");
const out = resolve("artifacts/performance/opaque-delta-build");
const src = (file: string) => join(base, file);
const read = (file: string) => readFileSync(src(file), "utf8");
const sha = (data: Uint8Array) => new Bun.CryptoHasher("sha256").update(data).digest("hex");
const hash = (file: string) => sha(readFileSync(file));
const original = JSON.parse(read("report.json"));
assert.equal(original.A, "fbf94ecf018cabaa48f5f6e349307627ff1d6f3e55f89259474f3320c02269f2");
assert.equal(original.B, "1d8b898d79e2331aee7c8fe6aa4711c871ed0e043fba41427e89adb6af023d2e");
assert.equal(original.cook, "e724a9a2a4b97879cc0334ca2de7dd07899357a3fcc5c036be87c4fdc14f79cf");
assert.equal(original.sourceHash, "ec1d48784f5fdbc3");
assert.equal(hash(src("A.rbxl")), original.A);
assert.equal(hash(src("B.rbxl")), original.B);
assert.equal(hash(src("LocalBenchSkinCook.luau")), original.cook);
assert.equal(hash(src("bake.studio.luau")), original.bake);
assert.equal(original.report.length, 125);
mkdirSync(out, { recursive: true });
const project = JSON.parse(read("trial.project.json"));
const storage = project.tree.ServerStorage;
assert.deepEqual(Object.keys(storage).sort(), ["LocalBenchPages", "MeshBytes", "MeshIndexes"]);
assert(storage.MeshBytes.Bodies_StressTest.$attributes);
assert.equal(storage.MeshIndexes.$path, resolve("roblox/src/meshes"));
const pages: Record<string, any> = {
  $className: "Folder",
  Metadata: { $path: src("LocalBenchPages/Metadata.luau") },
};
const catalog = read("LocalBenchPages/Metadata.luau");
const report = [];
let rawBytes = 0,
  packedBytes = 0,
  sourceBytes = 0,
  peak = 0;
for (const row of original.report) {
  assert(/^G0[123]C[1-9]\d*_$/.test(row.prefix) && !pages[row.prefix]);
  assert(catalog.includes('prefix="' + row.prefix + '", pages=' + row.pageCount + ","));
  const encoded = Array.from({ length: row.pageCount }, (_, i) => {
    const module = read("LocalBenchPages/" + row.prefix + (i + 1) + ".luau");
    assert(module.startsWith('return "'));
    return JSON.parse(module.slice(7));
  }).join("");
  const bytes = Buffer.from(encoded, "base64");
  assert.equal(bytes.length, row.zstd);
  const raw = Buffer.from(Bun.zstdDecompressSync(bytes));
  assert.equal(raw.length, row.bytes);
  assert.equal(sha(raw), row.rawSha256);
  // Keep all vertex/skin bytes and face order. The largest skin fits signed 16-bit offsets.
  const start = 14 * row.sources.length + (row.uvs ? 36 : 28) * row.vertices;
  assert.equal(start + row.triangles * 6, raw.length);
  assert(row.vertices <= 32768);
  const delta = Buffer.from(raw);
  let previous = 0;
  for (let at = start; at < raw.length; at += 6) {
    const a = raw.readUInt16LE(at),
      b = raw.readUInt16LE(at + 2),
      c = raw.readUInt16LE(at + 4);
    assert(Math.max(a, b, c) < row.vertices);
    delta.writeInt16LE(a - previous, at);
    delta.writeInt16LE(b - a, at + 2);
    delta.writeInt16LE(c - a, at + 4);
    previous = a;
  }
  const z = Buffer.from(Bun.zstdCompressSync(delta, { level: 18 }));
  assert(Buffer.from(Bun.zstdDecompressSync(z)).equals(delta));
  // Rojo decodes the project JSON once. The server sees just the binary Zstd frame.
  pages[row.prefix] = {
    $className: "Folder",
    $attributes: { Zstd: { BinaryString: z.toString("base64") } },
  };
  report.push({ ...row, deltaSHA: sha(z), deltaZstd: z.length });
  rawBytes += raw.length;
  packedBytes += z.length;
  sourceBytes += bytes.length;
  peak = Math.max(peak, z.length);
  // Keep single-thread compression jobs brief while other measurements run.
  await Bun.sleep(raw.length > 250000 ? 120 : 25);
}
assert.equal(rawBytes, 22182318);
assert.equal(sourceBytes, 5007155);
function replaceOnce(s: string, key: string, replacement: string) {
  assert.equal(s.split(key).length, 2, "Unexpected cook source: " + key);
  return s.replace(key, () => replacement);
}
// Derive from the pinned cook so the only changing operations are frame retrieval and index reads.
let code = read("LocalBenchSkinCook.luau");
const from = code.indexOf("\tlocal encoded = table.create(entry.pages)");
const to = code.indexOf("\tlocal mesh = assert(", from);
assert(from > 0 && to > from);
code =
  code.slice(0, from) +
  [
    '\tlocal frame = assert(pages[entry.prefix]:GetAttribute("Zstd"))',
    "\tlocal bytes = EncodingService:DecompressBuffer(buffer.fromstring(frame), Enum.CompressionAlgorithm.Zstd)",
    "",
  ].join("\n") +
  code.slice(to);
const begin = "\t\tfor start = 1, entry.triangles, BATCH_FACES do";
code = replaceOnce(
  code,
  begin,
  "\t\t-- The first corner is one based. Carry it across batch boundaries.\n\t\tlocal previous = 1\n" +
    begin,
);
const old = code.slice(
  code.indexOf("\t\t\t\tlocal a, b, c ="),
  code.indexOf("\t\t\t\tlocal first = positionIds[a]"),
);
assert.equal(old.match(/buffer\.readu16/g)?.length, 3);
code = replaceOnce(
  code,
  old,
  [
    "\t\t\t\tlocal a = previous + buffer.readi16(bytes, at)",
    "\t\t\t\tlocal b = a + buffer.readi16(bytes, at + 2)",
    "\t\t\t\tlocal c = a + buffer.readi16(bytes, at + 4)",
    "\t\t\t\tprevious = a",
    "",
  ].join("\n"),
);
assert(!code.includes("Base64Decode"));
const cook = join(out, "LocalBenchSkinCook.luau");
writeFileSync(cook, code);
storage.LocalBenchPages = pages;
storage.MeshIndexes.LocalBenchSkinCook = { $path: cook };
const projectFile = join(out, "trial.project.json");
writeFileSync(projectFile, JSON.stringify(project));
const input = {
  stock: original.A,
  control: original.B,
  sourceHash: original.sourceHash,
  cook: hash(cook),
  metadata: hash(src("LocalBenchPages/Metadata.luau")),
  project: hash(projectFile),
  installer: hash(src("packed.studio.luau")),
  rawBytes,
  sourceBytes,
  packedBytes,
  peak,
  report,
};
writeFileSync(join(out, "plan.json"), JSON.stringify(input, null, 2));
console.log(
  out,
  "skins",
  report.length,
  "bytes",
  rawBytes,
  "Base64 source frame bytes",
  sourceBytes,
  "binary delta",
  packedBytes,
  "peak",
  peak,
);
