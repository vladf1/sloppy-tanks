import assert from "node:assert/strict";
import { test } from "bun:test";
import { runtimeFiles } from "../scripts/hashed-assets";

test("the browser manifest covers every effect and loop the native app plays", async () => {
  const source = await Bun.file("crates/web/src/sounds.rs").text();
  const effects = [...source.matchAll(/Sound::\w+ => "([\w-]+)"/g)].map(
    (match) => `audio/${match[1]}.mp3`,
  );
  const [mixer] = (await Bun.file("crates/desktop/src/audio.rs").text()).split("#[cfg(test)]");
  const additional = [...mixer.matchAll(/"(audio\/[\w-]+\.mp3)"/g)].map((match) => match[1]);
  assert.ok(effects.length > 0 && additional.length > 0);
  assert.deepEqual(
    runtimeFiles().filter((path) => path.startsWith("audio/")),
    [...effects, ...additional].sort(),
  );
});
