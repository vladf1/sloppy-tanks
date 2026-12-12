import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { test } from "bun:test";

const publicFile = (path: string) => new URL(`../public/${path}`, import.meta.url);

/** A PNG's width and height, from its IHDR chunk. */
async function pngSize(path: string): Promise<string> {
  const png = await readFile(publicFile(path));
  return `${png.readUInt32BE(16)}x${png.readUInt32BE(20)}`;
}

test("the manifest opens the game standalone under any base, with icons of its sizes", async () => {
  const manifest = JSON.parse(await readFile(publicFile("manifest.webmanifest"), "utf8")) as {
    start_url: string;
    scope: string;
    display: string;
    icons: { src: string; sizes: string }[];
  };
  // Local builds serve /sloppy-tanks/ and the deployed sites /, so URLs stay relative.
  assert.equal(manifest.start_url, "./");
  assert.equal(manifest.scope, "./");
  assert.equal(manifest.display, "standalone");
  assert.ok(manifest.icons.length > 0);
  for (const icon of manifest.icons) {
    assert.ok(!icon.src.startsWith("/"), `${icon.src} is relative`);
    assert.equal(await pngSize(icon.src), icon.sizes);
  }
});

test("the page links the manifest and Apple's Home Screen icon", async () => {
  const html = await readFile(new URL("../index.html", import.meta.url), "utf8");
  assert.match(html, /<link rel="manifest" href="\/manifest\.webmanifest" \/>/);
  const touchIcon = html.match(/<link rel="apple-touch-icon" href="\/([^"]+)" \/>/)?.[1];
  assert.ok(touchIcon);
  assert.equal(await pngSize(touchIcon), "180x180");
});

test("the tab icon embeds the current Bruiser with no external image request", async () => {
  const { gameIcon } = await import("../scripts/game-icon.mjs");
  const svg = await readFile(publicFile("favicon.svg"), "utf8");
  const pixels = svg.match(/href="data:image\/png;base64,([^"]+)"/)?.[1];
  assert.ok(pixels);
  const { loadImage } = await import("@napi-rs/canvas");
  const icon = await loadImage(Buffer.from(pixels, "base64"));
  const master = await gameIcon(64);
  assert.equal(icon.width, 64);
  assert.equal(icon.height, 64);
  const context = master.getContext("2d");
  const expected = context.getImageData(0, 0, 64, 64).data;
  context.drawImage(icon, 0, 0);
  const actual = context.getImageData(0, 0, 64, 64).data;
  // Different systems can round the same resampling operation a shade apart.
  const difference = actual.reduce((sum, value, i) => sum + Math.abs(value - expected[i]), 0);
  assert.ok(difference / actual.length < 2);
});
