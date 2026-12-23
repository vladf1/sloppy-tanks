import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { createCanvas } from "@napi-rs/canvas";
import { Random } from "./asset-data";
import { fbm, lattice, mix, smooth } from "./texture-noise";

// Offline only: writes Harbor Havoc's container paint wear, tiles the engine
// multiplies by each container's color (`harbor_models.rs`).
//
// `container.webp` is the cover containers' (and the warehouses' cladding): its top
// half is `CONTAINER_TILE_RIBS` wall corrugations by the full container height (roof at
// the top), its bottom half `CONTAINER_TILE_ROOF_RIBS` roof corrugations by the full
// roof width, both laid on the modelled ribs so dirt lies in their valleys. Color is the
// paint's multiplier; alpha is how sound the paint is, 1 where it holds down to
// `RUSTIEST_ALPHA` at the heart of the rust. It is a slope rather than a mask: the apron
// effect (`container_surface`) cuts it at a height of its own per box, so one tile gives
// clean boxes and rotten ones, with crisp edges, dark cores and stained rims.
//
// `container-ribbed.webp` is the stowed boxes', three metres of flat wall with the
// pressed ribs and rails baked in.
//
//   bun scripts/generate-harbor-textures.ts

const SIZE = 512;
const output = fileURLToPath(new URL("../public/textures/harbor/", import.meta.url));

function encodeLossy(
  name: string,
  pixels: Uint8ClampedArray,
  width: number,
  height: number,
  quality: number,
) {
  const canvas = createCanvas(width, height);
  const context = canvas.getContext("2d");
  const image = context.createImageData(width, height);
  image.data.set(pixels);
  context.putImageData(image, 0, 0);
  const target = join(output, name);
  const bytes = canvas.toBuffer("image/webp", quality);
  writeFileSync(target, bytes);
  console.log(target, bytes.length);
}

const RUST: [number, number, number] = [0.42, 0.2, 0.09];
const RUST_DARK: [number, number, number] = [0.2, 0.1, 0.05];

// Corrugations across one tile of the ribbed variant, and the profile's four
// segments as fractions of a rib (outer flat, falling flank, inner flat, rising
// flank), as `harbor_models.rs` models them on the cover containers.
const RIBS = 6;
const RIB_BREAKS = [0.4, 0.5, 0.9];
// Brightness of each segment under the yard's high light: the falling flank in
// shade, the rising one catching the sun.
const RIB_SHADE = [1.0, 0.7, 0.9, 1.16];

// The pressed profile's shade at `u` (0..1 across the tile), blurred over a
// pixel or two at each break.
function ribShade(u: number) {
  const phase = (u * RIBS) % 1;
  const soft = 1.5 / (SIZE / RIBS);
  let shade = RIB_SHADE[0];
  for (let k = 0; k < RIB_BREAKS.length; k++) {
    shade = mix(shade, RIB_SHADE[k + 1], smooth(RIB_BREAKS[k] - soft, RIB_BREAKS[k] + soft, phase));
  }
  return mix(shade, RIB_SHADE[0], smooth(1 - soft, 1, phase));
}

// The stowed boxes' tile (`harbor_models::ship_container`), whose walls are flat boxes:
// the corrugation and the top and bottom rails baked in with the weathering.
function stowedWear(name: string) {
  const random = new Random(707);
  const coarse = lattice(11, true);
  const fine = lattice(12, true);
  const rustNoise = lattice(13, true);
  const grimeNoise = lattice(14, true);
  const pixels = new Float32Array(SIZE * SIZE * 3);
  const index = (x: number, y: number) =>
    ((((y % SIZE) + SIZE) % SIZE) * SIZE + (((x % SIZE) + SIZE) % SIZE)) * 3;
  const blend = (i: number, color: [number, number, number], weight: number) => {
    for (let c = 0; c < 3; c++)
      pixels[i + c] = mix(pixels[i + c], color[c], Math.min(1, Math.max(0, weight)));
  };
  for (let y = 0; y < SIZE; y++) {
    const v = y / SIZE; // 0 at the roof, 1 at the floor
    for (let x = 0; x < SIZE; x++) {
      const u = x / SIZE;
      const mottle = fbm(coarse, u * 4, v * 4, 4, 5);
      const speck = fine(u * 128, v * 128, 128);
      // Sun-faded towards the roof, paint mottled by years of weather.
      let shade = 0.82 * mix(0.86, 1.08, mottle) * mix(0.95, 1.04, speck) * mix(1.07, 0.97, v);
      // The top rail catches the light over a dark seam; the bottom rail sits in
      // the shade of the floor.
      shade *= v < 0.035 ? 1.1 : v < 0.05 ? 0.62 : v > 0.955 ? 0.74 : v > 0.94 ? 0.6 : ribShade(u);
      // Grime rising from the floor rail, ragged at its edge, and dirt washed down
      // in vertical bands from the roof.
      const grimeEdge = 0.74 + 0.12 * fbm(grimeNoise, u * 8, 0.5, 8, 3);
      const grime = smooth(grimeEdge - 0.08, grimeEdge + 0.16, v);
      const wash =
        smooth(0.45, 0.8, fbm(grimeNoise, u * 16, v * 2 + 3, 16, 3)) * smooth(0.0, 0.5, v) * 0.35;
      const dirt = Math.min(1, grime * 0.8 + wash);
      let r = shade * mix(1, 0.62, dirt);
      let g = shade * mix(1, 0.57, dirt);
      let b = shade * mix(1, 0.5, dirt);
      // Rust blooms along the roof and floor rails.
      const edge = Math.max(smooth(0.07, 0.0, v), smooth(0.9, 1.0, v));
      const bloom = edge * smooth(0.4, 0.66, fbm(rustNoise, u * 12, v * 12, 12, 4));
      // Rust creeping up from the floor rail where water stands.
      const creep =
        smooth(0.8, 0.98, v) * smooth(0.5, 0.75, fbm(rustNoise, u * 20, v * 6 + 9, 20, 3));
      const rust = Math.min(1, bloom * 0.9 + creep * 0.7);
      r = mix(r, RUST[0], rust);
      g = mix(g, RUST[1], rust);
      b = mix(b, RUST[2], rust);
      const i = (y * SIZE + x) * 3;
      pixels[i] = r;
      pixels[i + 1] = g;
      pixels[i + 2] = b;
    }
  }
  // Touched-up patches: rectangles repainted a shade off the original.
  for (let p = 0; p < 7; p++) {
    const w = random.range(30, 120);
    const h = random.range(25, 110);
    const x0 = random.next() * SIZE;
    const y0 = random.range(0.1, 0.8) * SIZE;
    const tone = random.range(0.86, 1.12);
    for (let y = Math.floor(y0); y < Math.min(SIZE, y0 + h); y++) {
      for (let x = Math.floor(x0); x < x0 + w; x++) {
        const i = index(x, y);
        for (let c = 0; c < 3; c++) pixels[i + c] *= tone;
      }
    }
  }
  // Dents from forklift tines and twistlocks: a soft hollow, lit along its upper
  // rim and shaded along its lower one.
  for (let d = 0; d < 9; d++) {
    const cx = random.next() * SIZE;
    const cy = random.range(0.25, 0.92) * SIZE;
    const rx = random.range(14, 46);
    const ry = random.range(8, 26);
    const depth = random.range(0.07, 0.16);
    for (let dy = -Math.ceil(ry); dy <= Math.ceil(ry); dy++) {
      for (let dx = -Math.ceil(rx); dx <= Math.ceil(rx); dx++) {
        const r = Math.hypot(dx / rx, dy / ry);
        if (r > 1) continue;
        const falloff = smooth(1, 0.35, r);
        const tone = 1 + (dy < 0 ? 0.6 : -1) * depth * falloff * (Math.abs(dy) / ry);
        const i = index(Math.round(cx + dx), Math.round(cy + dy));
        for (let c = 0; c < 3; c++) pixels[i + c] *= tone;
      }
    }
  }
  // Chips through the paint that have rusted, each running down the wall.
  for (let s = 0; s < 44; s++) {
    // The first sixteen run down from the roof rail; the rest from chips in the wall.
    const fromRail = s < 16;
    const cx = random.next() * SIZE;
    const cy = (fromRail ? random.range(0.0, 0.05) : random.range(0.05, 0.8)) * SIZE;
    const radius = fromRail ? 0 : random.range(2, 7);
    const strength = random.range(0.5, 0.95);
    for (let dy = -Math.ceil(radius); dy <= Math.ceil(radius); dy++) {
      for (let dx = -Math.ceil(radius); dx <= Math.ceil(radius); dx++) {
        const d = Math.hypot(dx, dy) / radius;
        if (d > 1) continue;
        const ragged = rustNoise((cx + dx) * 0.3, (cy + dy) * 0.3, 0) * 0.5;
        const weight = smooth(1, 0.4, d + ragged * 0.4) * strength;
        blend(index(Math.round(cx + dx), Math.round(cy + dy)), d < 0.4 ? RUST_DARK : RUST, weight);
      }
    }
    const length = random.range(0.08, 0.55) * SIZE;
    const width = random.range(1.5, 5);
    for (let y = Math.floor(cy); y < Math.min(SIZE, cy + length); y++) {
      const along = (y - cy) / length;
      const fade = (1 - along) ** 1.2 * strength * 0.62 * (0.6 + 0.4 * fine(cx * 0.1, y * 0.05, 0));
      const wobble = Math.sin(y * 0.09 + s) * 1.2;
      for (let dx = -Math.ceil(width * 2); dx <= Math.ceil(width * 2); dx++) {
        const weight = fade * Math.exp(-((dx / width) ** 2));
        blend(index(Math.round(cx + wobble) + dx, y), RUST, weight);
      }
    }
  }
  // Scuffs: short pale scratches through the paint, mostly low on the wall where
  // forklifts and twistlocks rub.
  for (let s = 0; s < 55; s++) {
    const x0 = random.next() * SIZE;
    const y0 = (0.3 + 0.7 * Math.sqrt(random.next())) * SIZE;
    const angle = random.range(-0.4, 0.4) + (random.next() < 0.7 ? 0 : Math.PI / 2);
    const length = random.range(5, 34);
    const strength = random.range(0.12, 0.35);
    for (let t = 0; t < length; t++) {
      const x = Math.round(x0 + Math.cos(angle) * t);
      const y = Math.round(y0 + Math.sin(angle) * t);
      if (y < 0 || y >= SIZE) continue;
      blend(index(x, y), [1.05, 1.03, 1.0], strength);
      blend(index(x, y + 1), [0.35, 0.3, 0.27], strength * 0.4);
    }
  }
  const bytes = new Uint8ClampedArray(SIZE * SIZE * 4);
  for (let p = 0; p < SIZE * SIZE; p++) {
    for (let c = 0; c < 3; c++) {
      // Linear multiplier encoded as sRGB.
      const linear = Math.min(1, Math.max(0, pixels[p * 3 + c]));
      bytes[p * 4 + c] = Math.round(255 * linear ** (1 / 2.2));
    }
    bytes[p * 4 + 3] = 255;
  }
  encodeLossy(name, bytes, SIZE, SIZE, 86);
}

const TILE = 1024;
const HALF = TILE / 2;
// The file's size in pixels. WebP keeps alpha lossless, so the rust is written in a few
// steps, and none at all where too faint to show: unstepped it was nine tenths of the file.
const TILE_WRITTEN = 768;
const RUST_STEPS = 16;
const RUST_FLOOR = 0.12;
// Corrugations along the tile, as `harbor_models.rs` lays its texture coordinates.
const CONTAINER_TILE_RIBS = 12;
const CONTAINER_TILE_ROOF_RIBS = 16;
// The lowest alpha written: a canvas premultiplies its pixels, so the color under the
// rust keeps enough of its bits.
const RUSTIEST_ALPHA = 0.35;

// Where a corrugation stands at `u` ribs along: 1 on its crest, 0 in its valley.
function ribCrest(u: number) {
  const t = ((u % 1) + 1) % 1;
  if (t < 0.4) return 1;
  if (t < 0.5) return (0.5 - t) / 0.1;
  if (t < 0.9) return 0;
  return (t - 0.9) / 0.1;
}

// How near `u` ribs along is to one of the profile's four folds, 1 on it.
function ribFold(u: number, width: number) {
  const t = ((u % 1) + 1) % 1;
  let nearest = 1;
  for (const fold of [0, 0.4, 0.5, 0.9, 1]) nearest = Math.min(nearest, Math.abs(t - fold));
  return smooth(width, 0, nearest);
}

// The roof's folds drawn as creases: each crest's edge worn bright, each flank's foot a
// dark line of dirt. The same on both flanks, since boxes lie either way round: which one
// the sun lights is the mesh's to say.
function roofCrease(u: number) {
  const t = ((u % 1) + 1) % 1;
  const line = (fold: number, width: number) => smooth(width, width * 0.35, Math.abs(t - fold));
  const worn = Math.max(line(0.385, 0.03), line(0.015, 0.03), line(1.015, 0.03));
  const dirty = Math.max(line(0.515, 0.045), line(0.885, 0.045));
  return (1 + 0.16 * worn) * (1 - 0.42 * dirty);
}

function coverWear(name: string) {
  const random = new Random(4711);
  const coarse = lattice(21, true);
  const fine = lattice(22, true);
  const ragged = lattice(23, true);
  const streaky = lattice(24, true);
  const color = new Float32Array(TILE * TILE * 3);
  const rust = new Float32Array(TILE * TILE);
  const at = (x: number, y: number) => y * TILE + (((x % TILE) + TILE) % TILE);
  // Each half is painted in its own rows, so nothing bleeds from a wall to a roof.
  const within = (y: number, top: number) => y >= top && y < top + HALF;
  const chip = (cx: number, cy: number, rx: number, ry: number, top: number, value: number) => {
    const reach = 1.6;
    for (let dy = -Math.ceil(ry * reach); dy <= ry * reach; dy++) {
      for (let dx = -Math.ceil(rx * reach); dx <= rx * reach; dx++) {
        const x = Math.round(cx + dx);
        const y = Math.round(cy + dy);
        if (!within(y, top)) continue;
        // An angular flake: its outline broken by noise a few pixels wide.
        const broken =
          (ragged(x * 0.16, y * 0.16) - 0.5) * 0.9 + (ragged(x * 0.45, y * 0.45) - 0.5) * 0.4;
        const d = Math.hypot(dx / rx, dy / ry) + broken;
        const i = at(x, y);
        rust[i] = Math.max(rust[i], value * smooth(1.25, 0.15, d));
      }
    }
  };
  // A thin run of rusty water from (cx, cy) down `length` rows, tapering and fading.
  const run = (
    cx: number,
    cy: number,
    length: number,
    width: number,
    top: number,
    value: number,
  ) => {
    const phase = cx * 0.37;
    for (let step = 0; step < length; step++) {
      const y = Math.round(cy + step);
      if (!within(y, top)) break;
      const along = step / length;
      const w = width * (1 - along * 0.6);
      const x0 = cx + (ragged(phase, y * 0.02) - 0.5) * 3;
      const strength = value * (1 - along) ** 0.8 * mix(0.65, 1.1, streaky(phase, y * 0.06));
      for (let dx = -Math.ceil(w * 2); dx <= w * 2; dx++) {
        const i = at(Math.round(x0 + dx), y);
        rust[i] = Math.max(rust[i], strength * Math.exp(-((dx / w) ** 2)));
      }
    }
  };
  // A repainted or welded-on patch: its own tone, a crisp edge, and rust at its weld.
  const patch = (
    x0: number,
    y0: number,
    w: number,
    h: number,
    top: number,
    tone: number,
    weld: number,
  ) => {
    for (let y = Math.floor(y0); y < y0 + h; y++) {
      if (!within(y, top)) continue;
      for (let x = Math.floor(x0); x < x0 + w; x++) {
        const i = at(x, y);
        for (let c = 0; c < 3; c++) color[i * 3 + c] *= tone;
        const edge = Math.min(x - x0, x0 + w - x, y - y0, y0 + h - y);
        if (edge < 2.5) {
          rust[i] = Math.max(rust[i], weld * mix(0.4, 1, ragged(x * 0.09, y * 0.09)));
          for (let c = 0; c < 3; c++) color[i * 3 + c] *= 0.82;
        }
      }
    }
  };
  const scratch = (
    x0: number,
    y0: number,
    angle: number,
    length: number,
    top: number,
    strength: number,
  ) => {
    for (let t = 0; t < length; t++) {
      const x = Math.round(x0 + Math.cos(angle) * t);
      const y = Math.round(y0 + Math.sin(angle) * t);
      if (!within(y, top)) continue;
      const i = at(x, y) * 3;
      for (let c = 0; c < 3; c++) color[i + c] = mix(color[i + c], 1, strength);
      if (!within(y + 1, top)) continue;
      const under = at(x, y + 1) * 3;
      for (let c = 0; c < 3; c++) color[under + c] *= 1 - strength * 0.35;
    }
  };

  // The wall: row 0 the roof rail, row HALF - 1 the floor.
  for (let y = 0; y < HALF; y++) {
    const v = y / HALF;
    for (let x = 0; x < TILE; x++) {
      const u = x / TILE;
      const rib = u * CONTAINER_TILE_RIBS;
      const crest = ribCrest(rib);
      const mottle = fbm(coarse, u * 6, v * 4, 6, 4);
      // Rain carries the dirt down in thin lines, each a rib or less wide.
      const wash = smooth(0.42, 0.78, fbm(streaky, u * 72, v * 1.4, 72, 3)) * smooth(0, 0.35, v);
      const splash = smooth(0.8 - 0.14 * fbm(coarse, u * 24, 7.5, 24, 3), 1.02, v);
      const shade =
        0.86 *
        mix(0.93, 1.05, mottle) *
        mix(0.97, 1.03, fine(x * 0.5, y * 0.5)) *
        mix(0.86, 1, crest) *
        (1 + 0.1 * ribFold(rib, 0.03) * crest) *
        mix(1.05, 0.96, v);
      const dirt = Math.min(1, splash * 0.75 + wash * mix(0.6, 0.32, crest));
      const i = at(x, y);
      color[i * 3] = shade * mix(1, 0.5, dirt);
      color[i * 3 + 1] = shade * mix(1, 0.485, dirt);
      color[i * 3 + 2] = shade * mix(1, 0.46, dirt);
      // Rust along the floor rail, thinner along the roof rail, its top edge ragged.
      const edge = fbm(ragged, u * 40, v * 18, 40, 4);
      const stretch = smooth(0.3, 0.62, fbm(coarse, u * 9, 21.5, 9, 3));
      const foot =
        smooth(0.92 - 0.1 * edge * stretch, 1.0, v) *
        mix(0.45, 1.15, edge) *
        mix(0.55, 1.1, stretch);
      const head = smooth(0.045 + 0.02 * edge, 0, v) * mix(0.35, 1.05, edge);
      // Folds of the ribs, where the paint lies thinnest, in broken lengths low down.
      const fold =
        ribFold(rib, 0.035) *
        smooth(0.52, 0.72, fbm(ragged, u * 24, v * 5 + 3, 24, 3)) *
        mix(0.25, 0.75, v);
      rust[i] = Math.max(foot, head, fold);
    }
  }
  for (let p = 0; p < 4; p++) {
    const ribs = Math.round(random.range(1, 3));
    const x0 = (Math.floor(random.next() * CONTAINER_TILE_RIBS) / CONTAINER_TILE_RIBS) * TILE;
    patch(
      x0,
      random.range(0.12, 0.62) * HALF,
      (ribs / CONTAINER_TILE_RIBS) * TILE - 6,
      random.range(50, 130),
      0,
      random.range(0.84, 1.1),
      random.range(0.2, 0.5),
    );
  }
  // Chips along the ribs' crests, most of them low, each weeping a thin run.
  for (let s = 0; s < 46; s++) {
    const rib = Math.floor(random.next() * CONTAINER_TILE_RIBS) + (random.next() < 0.5 ? 0.0 : 0.4);
    const cx = (rib / CONTAINER_TILE_RIBS) * TILE + random.range(-5, 5);
    const cy = (0.08 + 0.86 * Math.sqrt(random.next())) * HALF;
    const size = random.range(2, 6);
    chip(
      cx,
      cy,
      size * random.range(0.6, 1.1),
      size * random.range(1, 2.4),
      0,
      random.range(0.6, 1),
    );
    if (random.next() < 0.7)
      run(cx, cy, random.range(40, 190), random.range(1, 2.2), 0, random.range(0.35, 0.62));
  }
  // Water off the roof rail, in thin runs of every length.
  for (let s = 0; s < 34; s++) {
    run(
      random.next() * TILE,
      0,
      random.range(0.1, 0.7) * HALF,
      random.range(1, 2.6),
      0,
      random.range(0.4, 0.78),
    );
  }
  // Rubs from twistlocks and forklift tines, down to primer.
  for (let s = 0; s < 70; s++) {
    scratch(
      random.next() * TILE,
      (0.25 + 0.75 * Math.sqrt(random.next())) * HALF,
      random.range(-0.25, 0.25) + (random.next() < 0.75 ? 0 : Math.PI / 2),
      random.range(8, 60),
      0,
      random.range(0.15, 0.5),
    );
  }

  // The roof: its long rails along the half's top and bottom rows.
  for (let y = 0; y < HALF; y++) {
    const v = y / HALF;
    const rail = Math.min(v, 1 - v);
    for (let x = 0; x < TILE; x++) {
      const u = x / TILE;
      const rib = u * CONTAINER_TILE_ROOF_RIBS;
      const crest = ribCrest(rib);
      const mottle = fbm(coarse, u * 12, v * 5 + 11, 12, 4);
      // Dirt lies along the valleys, thickest where they end at the rails. The broad
      // stains of standing rain are the shader's (`container_surface`), each box its own.
      const silt = fbm(streaky, u * 48, v * 3 + 9, 48, 3);
      const dirt =
        (1 - crest) * mix(0.1, 0.4, smooth(0.35, 0.7, silt)) +
        smooth(0.16, 0, rail) * mix(0.1, 0.35, silt);
      const shade =
        0.86 *
        mix(0.95, 1.04, mottle) *
        mix(0.96, 1.04, fine(x * 0.5, y * 0.5 + 300)) *
        mix(0.8, 1, crest) *
        roofCrease(rib);
      const i = at(x, y + HALF);
      color[i * 3] = shade * mix(1, 0.47, dirt);
      color[i * 3 + 1] = shade * mix(1, 0.48, dirt);
      color[i * 3 + 2] = shade * mix(1, 0.49, dirt);
      // Rust eats in from the rails, much further along each valley, and lines the
      // folds in broken lengths near them.
      const edge = fbm(ragged, u * 64, v * 22 + 40, 64, 4);
      const stretch = smooth(0.38, 0.66, fbm(coarse, u * 14, 31.5, 14, 3));
      const reach = (0.02 + 0.1 * edge * (1 - crest * 0.75)) * mix(0.45, 1.5, stretch);
      const eaten = smooth(reach, 0, rail) * mix(0.35, 1.05, edge) * mix(0.5, 1.1, stretch);
      const fold =
        ribFold(rib, 0.05) *
        smooth(0.55, 0.78, fbm(ragged, u * 40, v * 6 + 20, 40, 3)) *
        mix(0.45, 0.12, smooth(0, 0.3, rail));
      rust[i] = Math.max(eaten, fold);
    }
  }
  // Where spreaders land by the rails and lashing gear drags, the paint wears through
  // along a fold and weeps down the valley beside it: a soft run toward the rail, its
  // head a few small flakes. Some valleys carry a run all the way from the rail.
  for (let s = 0; s < 26; s++) {
    const rib = Math.floor(random.next() * CONTAINER_TILE_ROOF_RIBS);
    const cx = ((rib + random.range(0.55, 0.85)) / CONTAINER_TILE_ROOF_RIBS) * TILE;
    const far = random.next() < 0.5;
    const length = random.range(0.06, 0.34) * HALF * random.range(0.5, 1);
    const strength = random.range(0.55, 0.95);
    // Runs fade away from their source, which here is the rail.
    for (let step = 0; step < length; step++) {
      const y = far ? TILE - 1 - step : HALF + step;
      const along = step / length;
      const w = random.range(3.2, 4.2) * (1 - along * 0.6);
      const x0 = cx + (ragged(cx * 0.37, y * 0.03) - 0.5) * 7;
      const fades = strength * (1 - along) ** 1.2 * mix(0.55, 1.15, streaky(cx * 0.37, y * 0.05));
      for (let dx = -Math.ceil(w * 2); dx <= w * 2; dx++) {
        const i = at(Math.round(x0 + dx), y);
        rust[i] = Math.max(rust[i], fades * Math.exp(-((dx / w) ** 2)));
      }
    }
  }
  for (let s = 0; s < 14; s++) {
    const rib =
      Math.floor(random.next() * CONTAINER_TILE_ROOF_RIBS) + (random.next() < 0.5 ? 0.4 : 0.9);
    const size = random.range(2, 4.5);
    chip(
      (rib / CONTAINER_TILE_ROOF_RIBS) * TILE,
      HALF + random.range(0.06, 0.94) * HALF,
      size * 0.7,
      size * random.range(1.2, 3),
      HALF,
      random.range(0.5, 0.85),
    );
  }
  // Dents: a hollow lit on its far rim and shaded on its near one.
  const dents: [number, number, number, number, number][] = [];
  for (let d = 0; d < 16; d++) {
    const top = d < 9 ? HALF : 0;
    const ry = random.range(14, 34);
    dents.push([
      random.next() * TILE,
      top + random.range(0.15, 0.85) * HALF,
      random.range(18, 52),
      ry,
      top,
    ]);
  }
  for (const [cx, cy, rx, ry, top] of dents) {
    const depth = random.range(0.14, 0.26);
    for (let dy = -Math.ceil(ry); dy <= ry; dy++) {
      for (let dx = -Math.ceil(rx); dx <= rx; dx++) {
        const r = Math.hypot(dx / rx, dy / ry);
        const y = Math.round(cy + dy);
        if (r > 1 || !within(y, top)) continue;
        const tone = 1 + (dy / ry) * depth * 4 * r * (1 - r) - depth * 0.35 * (1 - r);
        const i = at(Math.round(cx + dx), y) * 3;
        for (let c = 0; c < 3; c++) color[i + c] *= tone;
      }
    }
  }
  for (let s = 0; s < 46; s++) {
    scratch(
      random.next() * TILE,
      HALF + random.next() * HALF,
      random.range(-0.5, 0.5) + (random.next() < 0.5 ? 0 : Math.PI / 2),
      random.range(12, 90),
      HALF,
      random.range(0.12, 0.42),
    );
  }

  // Written smaller than it is painted, each pixel the mean of those it covers.
  const bytes = new Uint8ClampedArray(TILE_WRITTEN * TILE_WRITTEN * 4);
  const scale = TILE / TILE_WRITTEN;
  const sum = [0, 0, 0, 0];
  for (let y = 0; y < TILE_WRITTEN; y++) {
    for (let x = 0; x < TILE_WRITTEN; x++) {
      sum.fill(0);
      let covered = 0;
      for (let ty = Math.floor(y * scale); ty < (y + 1) * scale; ty++) {
        const high = Math.min(ty + 1, (y + 1) * scale) - Math.max(ty, y * scale);
        for (let tx = Math.floor(x * scale); tx < (x + 1) * scale; tx++) {
          const share = high * (Math.min(tx + 1, (x + 1) * scale) - Math.max(tx, x * scale));
          const from = ty * TILE + tx;
          for (let c = 0; c < 3; c++) sum[c] += color[from * 3 + c] * share;
          sum[3] += rust[from] * share;
          covered += share;
        }
      }
      const to = (y * TILE_WRITTEN + x) * 4;
      for (let c = 0; c < 3; c++) {
        const linear = Math.min(1, Math.max(0, sum[c] / covered));
        bytes[to + c] = Math.round(255 * linear ** (1 / 2.2));
      }
      const eaten = Math.min(1, Math.max(0, sum[3] / covered));
      const step = eaten < RUST_FLOOR ? 0 : Math.round(eaten * RUST_STEPS) / RUST_STEPS;
      bytes[to + 3] = Math.round(255 * mix(1, RUSTIEST_ALPHA, step));
    }
  }
  encodeLossy(name, bytes, TILE_WRITTEN, TILE_WRITTEN, 80);
}

coverWear("container.webp");
stowedWear("container-ribbed.webp");
