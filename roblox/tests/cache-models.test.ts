import { expect, test } from "bun:test";
import { createHash } from "node:crypto";
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { cacheModel, modelSource } from "../tools/cache-models.ts";

const name = "Bodies_Village";
const glb = Buffer.from("test model");
const manifest = {
  assetId: "1234",
  version: "7",
  module: "0123456789abcdef",
  hash: createHash("sha256").update(glb).digest("hex"),
  bytes: glb.length,
};
const index = `\thash = "${manifest.module}",
\tchunks = {
\t\t{ 4, 100, box = { 0, 0, 0, 1, 1, 1 } },
\t\t{ 0, 4, data = true },
\t\t{ 104, 100, template = 1, box = { 3, 0, 0, 1, 1, 1 } },
\t},`;
function fixture() {
  const root = mkdtempSync(join(tmpdir(), "cache-models-"));
  for (const dir of ["build/models", "assets", "src/meshes", "build/opening-models"]) {
    mkdirSync(join(root, dir), { recursive: true });
  }
  writeFileSync(join(root, "assets/models.json"), JSON.stringify({ groups: { [name]: manifest } }));
  writeFileSync(join(root, "src/meshes", name + ".luau"), index);
  writeFileSync(join(root, "build/models", name + ".glb"), glb);
  const path = join(root, "build/opening-models", name + ".rbxm");
  writeFileSync(path, "previous");
  return { root, path, close: () => rmSync(root, { recursive: true }) };
}

test("requires the manifest's own name, exact module and matching GLB", () => {
  const { root, close } = fixture();
  try {
    const source = modelSource(name, root);
    expect(source.count).toBe(2);
    expect(source.data).toEqual([2]);
    for (const bad of ["unknown", "../" + name, "constructor"])
      expect(() => modelSource(bad, root)).toThrow();
    writeFileSync(join(root, "build/models", name + ".glb"), "test Model");
    expect(() => modelSource(name, root)).toThrow(/GLB/);
    writeFileSync(join(root, "build/models", name + ".glb"), glb);
    writeFileSync(
      join(root, "src/meshes", name + ".luau"),
      index.replace(manifest.module, "0000000000000000"),
    );
    expect(() => modelSource(name, root)).toThrow(/module/);
    for (const change of [{ version: 7 }, { module: null }, { hash: "bad" }]) {
      writeFileSync(
        join(root, "assets/models.json"),
        JSON.stringify({ groups: { [name]: { ...manifest, ...change } } }),
      );
      expect(() => modelSource(name, root)).toThrow(/manifest/);
    }
  } finally {
    close();
  }
});

function model() {
  const b = Buffer.alloc(80000);
  b.write("<roblox!\x89\xff\r\n\x1a\n", 0, "latin1");
  b.writeUInt32LE(2, 16);
  b.writeUInt32LE(3, 20);
  b.write("</roblox>", b.length - 9);
  return b;
}

test.each([
  "LoadAsset",
  "count",
  "signature",
  "class",
  "instances",
  "short",
  "cleanup",
  "changed",
  "none",
])("cache transfer is atomic and clears its Studio folder (failure: %s)", async (problem) => {
  const { root, path, close } = fixture();
  try {
    const good = model();
    const b = Buffer.from(good);
    if (problem === "signature") b[0] = 0;
    if (problem === "class") b.writeUInt32LE(3, 16);
    if (problem === "instances") b.writeUInt32LE(2, 20);
    const calls: string[] = [];
    let offset = 0;
    const run = async (code: string) => {
      calls.push(code);
      if (code.includes(":LoadAsset(")) {
        if (problem === "LoadAsset") throw Error("nonmesh");
        return JSON.stringify([problem === "count" ? 1 : 2, b.length]);
      }
      if (code.includes('return "removed"')) {
        if (problem === "cleanup") throw Error("cleanup failed");
        if (problem === "changed") {
          writeFileSync(
            join(root, "assets/models.json"),
            JSON.stringify({ groups: { [name]: { ...manifest, version: "8" } } }),
          );
        }
        return "removed";
      }
      if (problem === "short") return "bad";
      const data = b.toString("base64").slice(offset, offset + 98304);
      offset += data.length;
      return data;
    };
    const attempt = cacheModel(modelSource(name, root), run, root);
    if (problem === "none") {
      await attempt;
      expect(readFileSync(path)).toEqual(good);
    } else {
      await expect(attempt).rejects.toThrow();
      expect(readFileSync(path, "utf8")).toBe("previous");
    }
    const folder = calls[0].match(/SloppyModelCache_[a-f0-9]+/)?.[0];
    expect(folder).toBeTruthy();
    expect(calls.at(-1)).toContain(folder!);
    expect(calls.at(-1)).toContain('return "removed"');
    expect(calls[0]).toContain('SetAttribute("Version", "7")');
    expect(calls[0]).toContain(`SetAttribute("SourceHash", "${manifest.hash}")`);
  } finally {
    close();
  }
});
