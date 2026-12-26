import { expect, spyOn, test } from "bun:test";
import { prepareSounds, resumeAudio } from "../src/audio.ts";

test("setup downloads short cues once, leaves scores on demand and replaces bad bytes", async () => {
  const assets = {
    "fonts/regular.ttc": "font",
    "audio/shot.mp3": "shot",
    "audio/engine.mp3": "engine",
    "audio/garage.mp3": "garage",
    "audio/battle.mp3": "battle",
    "audio/battle-quarry.mp3": "quarry",
  };
  const requests: [string, RequestInit | undefined][] = [];
  const browser: { fetch(url: string, options?: RequestInit): Promise<Response> } = globalThis;
  const mock = spyOn(browser, "fetch").mockImplementation(async (url, options) => {
    requests.push([url, options]);
    if (url === "shot" && options?.cache !== "reload") return new Response(null, { status: 503 });
    return new Response(url);
  });
  try {
    const decode = prepareSounds(assets);
    expect(requests.map(([url]) => url)).toEqual(["shot", "engine"]);
    const decoded: string[] = [];
    const context = {
      async decodeAudioData(bytes: ArrayBuffer) {
        const name = new TextDecoder().decode(bytes);
        decoded.push(name);
        if (name === "engine" && decoded.length === 1) throw new Error("bad MP3");
        return {} as AudioBuffer;
      },
    } as AudioContext;
    await expect(decode(context, "audio/engine.mp3", false)).rejects.toThrow("bad MP3");
    expect(requests).toHaveLength(2);
    await decode(context, "audio/shot.mp3", false);
    await decode(context, "audio/engine.mp3", true);
    await decode(context, "audio/battle-quarry.mp3", false);
    expect(decoded).toEqual(["engine", "shot", "engine", "quarry"]);
    expect(requests.map(([url, options]) => [url, options?.priority, options?.cache])).toEqual([
      ["shot", "auto", "default"],
      ["engine", "auto", "default"],
      ["shot", "auto", "reload"],
      ["engine", "auto", "reload"],
      ["quarry", "low", "default"],
    ]);
  } finally {
    mock.mockRestore();
  }
});

test("gestures also resume an interrupted Safari context", () => {
  const resumed: string[] = [];
  for (const state of ["suspended", "interrupted", "running", "closed"]) {
    resumeAudio({
      state,
      async resume() {
        resumed.push(state);
      },
    } as AudioContext);
  }
  expect(resumed).toEqual(["suspended", "interrupted"]);
});
