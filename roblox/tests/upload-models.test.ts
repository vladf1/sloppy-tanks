import { afterEach, expect, test } from "bun:test";
import { createHash } from "node:crypto";
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const roots: string[] = [];
afterEach(() => {
  for (const root of roots.splice(0)) rmSync(root, { recursive: true, force: true });
});

const GROUPS = ["Cover_A", "Cover_B", "Cover_C", "Cover_Same"];
const sha = (text: string) => createHash("sha256").update(text).digest("hex");

// A copy of the tool on a small tree: three changed groups and one unchanged. Its fetch
// records each upload and fails every upload after the first `FAIL_AFTER`.
function setup() {
  const root = mkdtempSync(join(tmpdir(), "upload-models-"));
  roots.push(root);
  for (const dir of ["tools", "assets", "build/models", "src/meshes", "src/shared"])
    mkdirSync(join(root, dir), { recursive: true });
  for (const tool of ["upload-models.ts", "open-cloud.ts"])
    copyFileSync(join(import.meta.dir, "../tools", tool), join(root, "tools", tool));
  const groups: Record<string, object> = {};
  GROUPS.forEach((name, i) => {
    writeFileSync(join(root, "build/models", name + ".glb"), name);
    writeFileSync(join(root, "src/meshes", name + ".luau"), `return {\n\thash = "abc${i}",\n}\n`);
    groups[name] = {
      assetId: String(100 + i),
      hash: name === "Cover_Same" ? sha(name) : "old",
      bytes: 1,
      version: "1",
      module: "old",
    };
  });
  writeFileSync(join(root, "assets/models.json"), JSON.stringify({ creatorUserId: "1", groups }));
  writeFileSync(join(root, "key"), "test-key");
  writeFileSync(join(root, "calls"), "");
  writeFileSync(
    join(root, "fetch.ts"),
    `import { appendFileSync, readFileSync } from "node:fs";
const log = ${JSON.stringify(join(root, "calls"))};
let sent = 0;
globalThis.fetch = (async (url: string, init: RequestInit) => {
  if (sent++ >= Number(process.env.FAIL_AFTER ?? 99)) return new Response("down", { status: 503 });
  appendFileSync(log, init.method + " " + url + "\\n");
  const id = 900 + readFileSync(log, "utf8").split("\\n").length;
  return Response.json({ done: true, response: { assetId: String(id), revisionId: "1" } });
}) as typeof fetch;
`,
  );
  const run = (args: string[] = [], failAfter = 99) =>
    Bun.spawnSync(
      ["bun", "--preload", join(root, "fetch.ts"), join(root, "tools/upload-models.ts"), ...args],
      {
        env: {
          ...process.env,
          ROBLOX_API_KEY_FILE: join(root, "key"),
          FAIL_AFTER: String(failAfter),
        },
        timeout: 20_000,
      },
    );
  const ids = () => {
    const { groups } = JSON.parse(readFileSync(join(root, "assets/models.json"), "utf8"));
    return Object.fromEntries(GROUPS.map((name) => [name, groups[name]?.assetId]));
  };
  const calls = () => readFileSync(join(root, "calls"), "utf8").trim().split("\n").filter(Boolean);
  const module = () => readFileSync(join(root, "src/shared/ModelAssets.luau"), "utf8");
  return { run, ids, calls, module };
}

test("new ids: an interrupted upload resumes without touching a published asset", () => {
  const { run, ids, calls, module } = setup();
  expect(run(["--new-ids"]).success).toBe(true);
  expect(calls()).toEqual([]);
  expect(ids()).toEqual({
    Cover_A: undefined,
    Cover_B: undefined,
    Cover_C: undefined,
    Cover_Same: "103",
  });
  expect(module()).not.toMatch(/Cover_[ABC]/);
  const dry = run(["--dry-run"]).stdout.toString();
  expect(dry).toContain("3 of 4 groups changed: Cover_A, Cover_B, Cover_C\n");
  expect(dry).toContain("3 take a new asset; 0 replace the meshes of a published id: none");

  expect(run([], 1).success).toBe(false);
  const first = ids().Cover_A;
  expect(Number(first)).toBeGreaterThan(900);
  expect(ids().Cover_B).toBeUndefined();
  // Forgetting again between the runs keeps what already went up.
  expect(run(["--new-ids"]).success).toBe(true);
  expect(run().success).toBe(true);
  expect(ids().Cover_A).toBe(first);
  expect(ids().Cover_Same).toBe("103");
  expect(calls()).toHaveLength(3);
  expect(calls().every((call) => call.startsWith("POST "))).toBe(true);
  expect(module()).not.toMatch(/id = 10[0-2]\b/);
});

test("without it a changed group replaces its asset, and the dry run says so", () => {
  const { run, ids, calls } = setup();
  expect(run(["--dry-run"]).stdout.toString()).toContain(
    "0 take a new asset; 3 replace the meshes of a published id: Cover_A, Cover_B, Cover_C",
  );
  expect(calls()).toEqual([]);
  expect(run().success).toBe(true);
  expect(calls().every((call) => call.startsWith("PATCH "))).toBe(true);
  expect(ids().Cover_Same).toBe("103");
});
