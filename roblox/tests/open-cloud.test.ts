import { afterEach, expect, mock, spyOn, test } from "bun:test";
import { atOnce, finish, request } from "../tools/open-cloud.ts";

afterEach(() => mock.restore());

// Answers each request with the next of `responses`, and records the waits between them.
function answering(...responses: Response[]) {
  const waits: number[] = [];
  spyOn(Bun, "sleep").mockImplementation(async (ms) => void waits.push(Number(ms)));
  spyOn(globalThis, "fetch").mockImplementation((async () => responses.shift()!) as any);
  return waits;
}
const limited = (headers = {}) => new Response("slow down", { status: 429, headers });

test("a rate-limited request waits as long as Roblox says, else longer each time", async () => {
  const waits = answering(
    limited({ "retry-after": "7" }),
    limited(),
    limited(),
    Response.json({ ok: true }),
  );
  expect(await request("https://example.test", {}, "key")).toEqual({ ok: true });
  expect(waits).toEqual([7_000, 2_000, 4_000]);
});

test("other errors, and a limit that outlasts our patience, fail at once", async () => {
  const waits = answering(
    new Response("no", { status: 403 }),
    limited({ "retry-after": "3600" }),
  );
  await expect(request("https://example.test", {}, "key")).rejects.toThrow("403 no");
  await expect(request("https://example.test", {}, "key")).rejects.toThrow("429");
  expect(waits).toEqual([]);
});

test("an upload's operation is polled less often the longer it takes", async () => {
  const pending = () => Response.json({ path: "operations/1" });
  const waits = answering(
    ...Array.from({ length: 5 }, pending),
    Response.json({ done: true, response: { assetId: "5" } }),
  );
  expect(await finish({ path: "operations/1" }, "key")).toEqual({ assetId: "5" });
  expect(waits).toEqual([2_000, 3_000, 4_500, 6_750, 10_000, 10_000]);
});

test("runs every item, no more than the limit together", async () => {
  let running = 0;
  let most = 0;
  const done: number[] = [];
  await atOnce([1, 2, 3, 4, 5, 6, 7], 3, async (item) => {
    most = Math.max(most, ++running);
    await Promise.resolve();
    running--;
    done.push(item);
  });
  expect(most).toBe(3);
  expect(done.sort()).toEqual([1, 2, 3, 4, 5, 6, 7]);
});

test("a failure starts nothing new, and what was under way still finishes", async () => {
  const started: number[] = [];
  const finished: number[] = [];
  const slow = Promise.withResolvers<void>();
  const run = atOnce([1, 2, 3, 4], 2, async (item) => {
    started.push(item);
    if (item === 1) throw new Error("down");
    await slow.promise;
    finished.push(item);
  });
  slow.resolve();
  await expect(run).rejects.toThrow("down");
  expect(started).toEqual([1, 2]);
  expect(finished).toEqual([2]);
});
