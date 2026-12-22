import { mkdir, writeFile } from "node:fs/promises";
import { createCanvas } from "@napi-rs/canvas";
import { Random } from "./asset-data";
import { fbm, lattice, mix, smooth } from "./texture-noise";

// Senda's two ground surfaces (`senda_scenery.rs`), written straight to
// public/textures/ground/. Both tile in both directions, carry no large patches (the
// scenery's vertex colours bring those, so a tile never shows from overhead) and vary in
// brightness almost alone, so a strong tint over them stays one colour instead of
// breaking into the speckle a photographic tile's own hues gave.
//
// - turf: close-mown grass and low planting, short blades over darker thatch with a few
//   straws. Its mean is TURF_MEAN, the packed-dirt tile's, so a tint made for that tile
//   is the same colour on average over this one.
// - paving: concrete's and asphalt's shared grain: aggregate, pores, cloudy wear, drip
//   stains and a few hairline cracks, near white, for a paint to tint.
//
// Usage: bun scripts/generate-senda-textures.ts
const size = 512;
const folder = new URL("../public/textures/ground/", import.meta.url);
/** The packed-dirt tile's mean, linear. */
const TURF_MEAN = [0.5666, 0.2896, 0.076];
/** The paving tile's mean brightness, linear. */
const PAVING_MEAN = 0.78;

const toSrgb = (c: number) =>
  255 * (c <= 0.0031308 ? c * 12.92 : 1.055 * Math.min(1, c) ** (1 / 2.4) - 0.055);

/** A wrapping brightness field strokes are laid into. */
class Field {
  readonly values = new Float32Array(size * size);
  constructor(at: (u: number, v: number) => number) {
    for (let y = 0; y < size; y++)
      for (let x = 0; x < size; x++) this.values[y * size + x] = at(x / size, y / size);
  }
  /** Moves the texels within `width` / 2 of a segment toward `value`, tapering to its end. */
  stroke(x0: number, y0: number, x1: number, y1: number, width: number, value: number, cover = 1) {
    const reach = width / 2 + 1;
    const [dx, dy] = [x1 - x0, y1 - y0];
    const length2 = dx * dx + dy * dy || 1;
    for (let y = Math.floor(Math.min(y0, y1) - reach); y <= Math.max(y0, y1) + reach; y++)
      for (let x = Math.floor(Math.min(x0, x1) - reach); x <= Math.max(x0, x1) + reach; x++) {
        const t = Math.min(1, Math.max(0, ((x - x0) * dx + (y - y0) * dy) / length2));
        const d = Math.hypot(x - x0 - dx * t, y - y0 - dy * t);
        const share = smooth((width * (1 - 0.6 * t)) / 2 + 0.6, 0, d) * cover;
        if (share <= 0) continue;
        const at = (((y % size) + size) % size) * size + (((x % size) + size) % size);
        this.values[at] = mix(this.values[at], value, share);
      }
  }
  /** Divides out what varies over more than about `radius` texels, so no patch repeats. */
  flatten(radius: number, strength: number) {
    let blurred = this.values.slice();
    const pass = (from: Float32Array, stepX: number, stepY: number) => {
      const to = new Float32Array(from.length);
      for (let y = 0; y < size; y++)
        for (let x = 0; x < size; x++) {
          let sum = 0;
          for (let k = -radius; k <= radius; k += 2)
            sum += from[((y + k * stepY + size) % size) * size + ((x + k * stepX + size) % size)];
          to[y * size + x] = sum / (radius + 1);
        }
      return to;
    };
    blurred = pass(pass(blurred, 1, 0), 0, 1);
    const mean = blurred.reduce((a, b) => a + b, 0) / blurred.length;
    for (let i = 0; i < this.values.length; i++)
      this.values[i] *= mix(1, mean / blurred[i], strength);
  }
}

async function save(name: string, field: Field, mean: number[], quality: number) {
  const { values } = field;
  const average = values.reduce((a, b) => a + b, 0) / values.length;
  const canvas = createCanvas(size, size);
  const context = canvas.getContext("2d");
  const image = context.createImageData(size, size);
  for (let i = 0; i < values.length; i++) {
    for (let c = 0; c < 3; c++) image.data[i * 4 + c] = toSrgb((values[i] / average) * mean[c]);
    image.data[i * 4 + 3] = 255;
  }
  context.putImageData(image, 0, 0);
  const bytes = canvas.toBuffer("image/webp", quality);
  await mkdir(folder, { recursive: true });
  await writeFile(new URL(`${name}.webp`, folder), bytes);
  console.log(`${name}.webp`, bytes.length);
}

function turf(): Field {
  const random = new Random(4117);
  const noise = lattice(23, true);
  const field = new Field((u, v) => 0.34 + 0.2 * fbm(noise, u * 64, v * 64, 64, 2));
  const between = (a: number, b: number) => a + (b - a) * random.next();
  // Tufts: a handful of blades fanning from one spot, each a little lighter toward the top
  // layers, so thatch shows dark between them.
  const tufts = 15000;
  for (let n = 0; n < tufts; n++) {
    const [x, y] = [random.next() * size, random.next() * size];
    const layer = n / tufts;
    const heading = random.next() * Math.PI * 2;
    const tone = mix(0.55, 1, layer) * between(0.62, 1.2);
    const blades = 2 + Math.floor(random.next() * 3);
    for (let k = 0; k < blades; k++) {
      const angle = heading + between(-0.9, 0.9);
      const length = between(4, 9);
      field.stroke(
        x,
        y,
        x + Math.cos(angle) * length,
        y + Math.sin(angle) * length,
        between(1.5, 2.6),
        tone * between(0.85, 1.15),
        0.9,
      );
    }
  }
  // Straws and clippings.
  for (let n = 0; n < 260; n++) {
    const [x, y, angle] = [random.next() * size, random.next() * size, random.next() * Math.PI];
    const length = between(3, 7);
    field.stroke(x, y, x + Math.cos(angle) * length, y + Math.sin(angle) * length, 1.3, 1.6, 0.6);
  }
  // Down to a tuft's own size: whatever is broader repeats as a grid from overhead.
  field.flatten(12, 1);
  return field;
}

function paving(): Field {
  const random = new Random(9241);
  const [clouds, grain, grit] = [lattice(5, true), lattice(6, true), lattice(7, true)];
  const field = new Field((u, v) => {
    const cloud = fbm(clouds, u * 7, v * 7, 7, 4) - 0.47;
    const fine = fbm(grain, u * 128, v * 128, 128, 2) - 0.38;
    const speck = grit(u * 170, v * 170, 170) - 0.5;
    const pit = smooth(0.86, 0.97, grit(u * 128 + 9.5, v * 128 + 3.5, 128));
    return 1 + cloud * 0.4 + fine * 0.42 + speck * 0.2 - pit * 0.3;
  });
  const between = (a: number, b: number) => a + (b - a) * random.next();
  // Hairline cracks, wandering and forking once.
  const crack = (x: number, y: number, angle: number, steps: number, fork: boolean) => {
    for (let k = 0; k < steps; k++) {
      angle += between(-0.55, 0.55);
      const length = between(5, 11);
      const [nx, ny] = [x + Math.cos(angle) * length, y + Math.sin(angle) * length];
      field.stroke(x, y, nx, ny, 1.7, 0.5, 0.85);
      if (fork && k === Math.floor(steps / 2)) crack(nx, ny, angle + 0.9, steps >> 1, false);
      [x, y] = [nx, ny];
    }
  };
  for (let n = 0; n < 5; n++)
    crack(random.next() * size, random.next() * size, random.next() * 6.3, 11, n % 2 === 0);
  field.flatten(90, 0.55);
  return field;
}

await save("turf", turf(), TURF_MEAN, 72);
await save("paving", paving(), [PAVING_MEAN, PAVING_MEAN, PAVING_MEAN], 80);
