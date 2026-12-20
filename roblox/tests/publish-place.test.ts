import { expect, test } from "bun:test";
import { createHash } from "node:crypto";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  compactPages,
  openingModels,
  packedNeighborhoodHouse,
  packedScoutHull,
  publish,
} from "../tools/publish-place.ts";

test("compact stress pages carry independent Zstd frames with their original binary sizes", () => {
  const full = Buffer.alloc(1 << 20, Buffer.from([0, 255, 10, 23]));
  const tail = Buffer.from([0, 10, 128, 0]);
  const header = {
    hash: "sample",
    pages: [
      ["P001", full.length],
      ["P002", tail.length],
    ],
  };
  const source = Buffer.concat([Buffer.from(JSON.stringify(header) + "\n"), full, tail]);
  const group = compactPages(source);
  expect(group.$attributes.Hash).toBe(header.hash);
  for (const [name, raw] of [
    ["P001", full],
    ["P002", tail],
  ] as const) {
    const page = group[name].$attributes;
    expect(page.Size).toBe(raw.length);
    const frame = Buffer.from(page.Zstd.BinaryString, "base64");
    // EncodingService needs a known content size. Both the single-segment
    // frame for a full page and that for a tiny tail must declare it.
    expect(frame.readUInt32LE()).toBe(0xfd2fb528);
    expect(frame[4] & 0xe0).toBe(raw === full ? 0xa0 : 0x20);
    expect(raw === full ? frame.readUInt32LE(5) : frame[5]).toBe(raw.length);
    expect(Buffer.from(Bun.zstdDecompressSync(frame)).equals(raw)).toBe(true);
  }
  expect(() => compactPages(source.subarray(0, -1))).toThrow(/Wrong mesh page sizes/);
});

test("the bundled Scout hull keeps only the pinned chunk's exact bytes", () => {
  const prefix = Buffer.alloc(111429);
  const hull = Buffer.alloc(26914, Buffer.from([0, 128, 255, 7]));
  const page = Buffer.concat([prefix, hull, Buffer.from("unrelated")]);
  const source = (hash: string, bytes: Buffer = page) =>
    Buffer.concat([
      Buffer.from(JSON.stringify({ hash, pages: [["P001", page.length]] }) + "\n"),
      bytes,
    ]);
  const packed = packedScoutHull(source("84c41f3ee9cf165c"));
  expect(packed?.$attributes.Chunk).toBe(2);
  expect(packed?.$attributes.Bytes.BinaryString).toBe(hull.toString("base64"));
  expect(packedScoutHull(source("other export"))).toBeUndefined();
  expect(() => packedScoutHull(source("84c41f3ee9cf165c", prefix))).toThrow("Missing Scout hull");
});

test("the bundled Neighborhood house exterior is read from the fourth mesh page", () => {
  const pageSize = 1 << 20;
  const exterior = Buffer.alloc(92256, Buffer.from([0, 89, 121, 255]));
  const bytes = Buffer.alloc(4 * pageSize, 7);
  exterior.copy(bytes, 3393030);
  const pages = ["P001", "P002", "P003", "P004"].map((name) => [name, pageSize]);
  const hash = "724b8f580074de7e";
  const source = (index = { hash, pages }, raw = bytes) =>
    Buffer.concat([Buffer.from(JSON.stringify(index) + "\n"), raw]);
  const packed = packedNeighborhoodHouse(source());
  expect(packed?.$attributes.Chunk).toBe(68);
  expect(packed?.$attributes.Bytes.BinaryString).toBe(exterior.toString("base64"));
  expect(packedNeighborhoodHouse(source({ hash: "other export", pages }))).toBeUndefined();
  expect(() => packedNeighborhoodHouse(source({ hash, pages: [...pages].reverse() }))).toThrow(
    "Missing Neighborhood house 82",
  );
  expect(() => packedNeighborhoodHouse(source({ hash, pages }, bytes.subarray(0, -1)))).toThrow(
    "Missing Neighborhood house 82",
  );
});

test("opening builds require all six current groups and leave other cached maps out", () => {
  const root = mkdtempSync(join(tmpdir(), "publish-place-"));
  const names = [
    "Bodies_Village",
    "Cover_Village",
    "Pickups",
    "Scenery_Village",
    "Tanks",
    "Timber",
  ];
  const cache = join(root, "build/opening-models");
  try {
    for (const dir of ["assets", "src/meshes", "build/models", "build/opening-models"]) {
      mkdirSync(join(root, dir), { recursive: true });
    }
    const groups = Object.fromEntries(
      names.map((name, i) => {
        const module = "0123456789abcdef";
        const hash = createHash("sha256").update(name).digest("hex");
        writeFileSync(join(cache, name + ".rbxm"), name);
        writeFileSync(join(root, "build/models", name + ".glb"), name);
        writeFileSync(
          join(root, "src/meshes", name + ".luau"),
          `\thash = "${module}",\n\tchunks = {\n\t\t{ 0, 2, box = { 0, 0, 0, 1, 1, 1 } },\n\t},`,
        );
        return [name, { module, hash, bytes: name.length, version: "1", assetId: String(i + 1) }];
      }),
    );
    writeFileSync(join(root, "assets/models.json"), JSON.stringify({ groups }));
    writeFileSync(join(cache, "Cover_Harbor.rbxm"), "another map");
    const { $className, ...files } = openingModels(root);
    expect($className).toBe("Folder");
    expect(Object.keys(files).sort()).toEqual(names);
    for (const name of names) expect(files[name].$path).toBe(join(cache, name + ".rbxm"));
    writeFileSync(join(root, "build/models/Timber.glb"), "older");
    expect(() => openingModels(root)).toThrow(/Stale GLB/);
    rmSync(join(cache, "Timber.rbxm"));
    expect(() => openingModels(root)).toThrow(/Missing opening model/);
  } finally {
    rmSync(root, { recursive: true });
  }
});

const target = "assets/138977177082568";
const published = { path: target, isPublished: true, revisionId: "42" };
const file = new Blob(["place"]);
test("publish uploads once and verifies the operation for this place", async () => {
  const calls: string[] = [];
  const deadlines: AbortSignal[] = [];
  const send = async (url: string, init: RequestInit) => {
    if (init.signal) deadlines.push(init.signal);
    calls.push(init.method + " " + url);
    if (calls.length === 1) {
      const body = init.body as FormData;
      expect(JSON.parse(String(body.get("request")))).toEqual({
        assetId: 138977177082568,
        assetType: "Place",
        published: true,
      });
      expect(await (body.get("fileContent") as Blob).text()).toBe("place");
      return Response.json({ path: "operations/123" });
    }
    return Response.json({ done: true, response: published });
  };
  expect(await publish(file, "test", send)).toBe("42");
  expect(deadlines).toHaveLength(2);
  expect(deadlines[1]).not.toBe(deadlines[0]);
  expect(calls).toEqual([
    "PATCH https://apis.roblox.com/assets/v1/" + target,
    "GET https://apis.roblox.com/assets/v1/operations/123",
  ]);
});
test("reject failed, unpublished or misdirected updates", async () => {
  for (const status of [
    { error: { code: 1 } },
    { done: true, response: { ...published, isPublished: false } },
    { done: true, response: { ...published, path: "assets/123" } },
  ]) {
    const send = async (_url: string, init: RequestInit) =>
      Response.json(init.method === "PATCH" ? { path: "operations/123" } : status);
    await expect(publish(file, "test", send)).rejects.toThrow();
  }
});
