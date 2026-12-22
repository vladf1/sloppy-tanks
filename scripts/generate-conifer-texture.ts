import { createCanvas } from "@napi-rs/canvas";
import { writeFile } from "node:fs/promises";
import { Random } from "./asset-data";
import { encodePixelsWebp } from "./encode-webp";

// One reusable, transparent needle spray. Alpha testing keeps foliage in the opaque pass.
// Side twigs in overlapping layers, each a plume of needles: a dark shaded heart under a
// lighter fringe with the season's pale growth at its tips, so a spray reads as a bough of
// needles from a few metres and as one soft plume from across the field, where separate
// hair-thin needles broke into bright scratches.
const size = 512;
const canvas = createCanvas(size, size);
const c = canvas.getContext("2d");
const rng = new Random(73819);
const heart = [74, 98, 58];
const needle = [130, 156, 98];
const growth = [198, 212, 146];
function mixed(from: number[], to: number[], t: number, light: number) {
  const channel = (k: number) =>
    Math.max(0, Math.min(255, Math.round((from[k] + (to[k] - from[k]) * t) * light)));
  return `rgb(${channel(0)}, ${channel(1)}, ${channel(2)})`;
}
function stroke(x: number, y: number, tx: number, ty: number, color: string, width: number) {
  c.strokeStyle = color;
  c.lineWidth = width;
  c.beginPath();
  c.moveTo(x, y);
  c.lineTo(tx, ty);
  c.stroke();
}
/** A twig from (x, y) to (tx, ty) in needles up to `length` long, `light` over its layer. */
function plume(x: number, y: number, tx: number, ty: number, length: number, light: number) {
  const reach = Math.hypot(tx - x, ty - y);
  const heading = Math.atan2(ty - y, tx - x);
  // The shaded needles first, wide and short; then the lit fringe over them.
  for (const [layer, spread, width] of [
    [0, 0.8, 3.6],
    [1, 0.62, 2.8],
  ]) {
    const count = Math.round(reach / 4.2);
    for (let i = 0; i <= count; i++) {
      const u = i / count;
      const [px, py] = [x + (tx - x) * u, y + (ty - y) * u];
      for (const side of [-1, 1]) {
        const angle = heading + side * (spread + rng.range(-0.26, 0.26)) * (1 - u * 0.35);
        const long = length * rng.range(0.55, 1.2) * (1 - u * 0.36) * (layer ? 1 : 0.8);
        const tip = Math.max(0, u - 0.45) * 1.5 * rng.range(0.6, 1.1);
        // Needles on the twig's upper side stand in the light.
        const lit = light * (side * Math.cos(heading) < 0 ? 1.1 : 0.86);
        const color = layer
          ? mixed(needle, growth, Math.min(1, tip), lit)
          : mixed(heart, needle, u * 0.4, lit);
        stroke(px, py, px + Math.cos(angle) * long, py + Math.sin(angle) * long, color, width);
      }
    }
  }
}
c.lineCap = "round";
stroke(256, 505, 257, 60, "#6d5f45", 6);
// From the top of the spray down to its butt, so the lower, nearer twigs lap the upper.
const rows = 9;
plume(256, 150, 257, 34, 30, 1);
for (let row = 0; row < rows; row++) {
  const t = 1 - row / (rows - 1);
  for (const side of [-1, 1]) {
    const x = 256 + rng.range(-4, 4);
    const y = 452 - t * 330 + rng.range(-8, 8);
    const reach = (Math.sin((t * 0.78 + 0.14) * Math.PI) * 142 + 26) * rng.range(0.78, 1.1);
    const rise = rng.range(30, 84);
    plume(x, y, x + side * reach, y - rise, rng.range(25, 33), 0.88 + t * 0.18);
  }
}
plume(256, 470, 257, 200, 24, 0.95);
// Transparent texels keep a needle green (see generate-leaf-texture.ts): over black they
// darkened every mipmap, and with it the whole tree from afar.
const { data } = c.getImageData(0, 0, size, size);
for (let i = 0; i < data.length; i += 4) {
  if (data[i + 3] === 0) data.set(needle, i);
}
await writeFile(
  new URL("../assets/texture-sources/trees/conifer-spray.webp", import.meta.url),
  encodePixelsWebp(data, size, size),
);
