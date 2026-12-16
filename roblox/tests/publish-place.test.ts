import { expect, test } from "bun:test";
import { publish } from "../tools/publish-place.ts";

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
