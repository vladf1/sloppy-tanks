import { encodePixelsWebp } from "./encode-webp";
import { mkdir, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { Random } from "./asset-data";
import { fbm, lattice, smooth } from "./texture-noise";

// Offline only: the tank livery's wear tile, a seamless data tile read by the
// vehicle paint shader (`tank_surfaces.rs`, `shaders/effects/vehicle_paint.wgsl`),
// which paints the clean team color itself and only asks the tile where wear goes.
//
// Alpha is the chip field: high over sound paint, with ragged pits where the paint
// gives way first. The shader chips to bare steel wherever the field falls under how
// exposed a spot is: next to a convex plate edge most, the low hull a little, the
// open face of a plate almost never. So the same tile leaves upper panels clean and
// wears edges and corners in broken runs of chips. A pit is deepest at its centre, so
// a more exposed spot shows the same chip larger. Stored losslessly.
//
// The grey RGB is the grime field around 0.5: broad splashes that break the line of
// the dust the tracks throw up, and soft streaks running down v (up on upright
// plates) where rain carried dirt below bolts and seams. The shader uses it only in
// the dusty band and along recesses, never as a speckle over clean paint.
// One tile covers 1 / (PAINT_UV_PER_METRE * PAINT_REPEAT) metres of armor (Rust).
const SIZE = 512;
const sources = new URL("../assets/texture-sources/tanks/", import.meta.url);

/** The chip field over sound paint and the floor of a chip's pit. */
const SOUND_LOW = 0.45;
const SOUND_HIGH = 1;
const CHIPS = 900;

const grime = new Float32Array(SIZE * SIZE);
const chips = new Float32Array(SIZE * SIZE);
const random = new Random(9127);
const splash = lattice(35, true);
const scuff = lattice(36, true);
const cluster = lattice(37, true);
const ragged = lattice(40, true);

for (let y = 0; y < SIZE; y++)
  for (let x = 0; x < SIZE; x++) {
    const u = x / SIZE,
      v = y / SIZE;
    const i = y * SIZE + x;
    // Splashes: two scales of fractal noise, the coarse one stretched along u so the
    // dust line climbs and falls in long waves.
    grime[i] =
      0.5 +
      0.75 * (fbm(splash, u * 6, v * 9, 6, 4) - 0.5) +
      0.35 * (fbm(splash, u * 24 + 5, v * 24, 24, 3) - 0.5);
    // Broad scuffing along exposed edges: a fractal field, ragged at its fine end so a
    // worn run has broken ends rather than a soft fade.
    const scuffing = smooth(0.32, 0.7, fbm(scuff, u * 7, v * 7, 7, 5));
    const tear = fbm(ragged, u * 48, v * 48, 48, 3);
    chips[i] = SOUND_LOW + (SOUND_HIGH - SOUND_LOW) * scuffing * (0.82 + 0.36 * tear);
  }

const wrap = (n: number) => ((n % SIZE) + SIZE) % SIZE;
const at = (x: number, y: number) => wrap(Math.round(y)) * SIZE + wrap(Math.round(x));

// Rain streaks below seams: soft, darker runs down v.
for (let s = 0; s < 70; s++) {
  const x0 = random.next() * SIZE,
    y0 = random.next() * SIZE;
  const length = 30 + random.next() ** 1.5 * 140;
  const width = 1 + random.next() * 2.5;
  const strength = 0.08 + random.next() * 0.14;
  for (let t = 0; t < length; t++) {
    const along = Math.min(1, t / 6) * (1 - t / length) ** 0.7;
    for (let dx = -Math.ceil(width); dx <= Math.ceil(width); dx++) {
      const across = Math.max(0, 1 - Math.abs(dx) / width);
      grime[at(x0 + dx, y0 - t)] -= strength * along * across;
    }
  }
}

// Chips: irregular pits, clustered like the knocks along a corner, mostly small with
// a few big flakes. Each is deepest at its centre.
for (let placed = 0, tries = 0; placed < CHIPS && tries < 100000; tries++) {
  const x0 = random.next() * SIZE,
    y0 = random.next() * SIZE;
  const mask = fbm(cluster, (x0 / SIZE) * 6, (y0 / SIZE) * 6, 6, 3);
  if (random.next() > 0.2 + 0.8 * smooth(0.42, 0.62, mask)) continue;
  placed++;
  const radius = random.next() < 0.12 ? 4 + random.next() * 3 : 1.5 + random.next() * 3;
  const floor = random.next() * 0.12;
  const lobes = [random.next() * 6.28, random.next() * 6.28, random.next() * 6.28];
  const reach = Math.ceil(radius * 1.6 + 2);
  for (let dy = -reach; dy <= reach; dy++)
    for (let dx = -reach; dx <= reach; dx++) {
      const angle = Math.atan2(dy, dx);
      const edge =
        radius *
        (1 +
          0.25 * Math.sin(angle * 2 + lobes[0]) +
          0.14 * Math.sin(angle * 5 + lobes[1]) +
          0.07 * Math.sin(angle * 9 + lobes[2]));
      const d = Math.hypot(dx, dy) / edge;
      if (d < 1.4) {
        const i = at(x0 + dx, y0 + dy);
        chips[i] = Math.min(chips[i], floor + (0.75 - floor) * d ** 1.3);
      }
    }
}

const pixels = new Uint8ClampedArray(SIZE * SIZE * 4);
for (let p = 0; p < SIZE * SIZE; p++) {
  // Data, not color: the material samples the tile linearly.
  const value = Math.round(255 * Math.min(1, Math.max(0, grime[p])));
  pixels[p * 4] = value;
  pixels[p * 4 + 1] = value;
  pixels[p * 4 + 2] = value;
  pixels[p * 4 + 3] = Math.round(255 * Math.min(1, Math.max(0, chips[p])));
}
await mkdir(sources, { recursive: true });
const target = new URL("armor-camo.webp", sources);
await writeFile(target, encodePixelsWebp(pixels, SIZE, SIZE));
console.log(fileURLToPath(target));

// The burnt-out wreck's plates (`wreck_model.rs`, `wreck_aging.wgsl`): a second tile on
// the paint's UVs, drawn as it is rather than over a base color, so a wreck pays one
// texture read for all of this.
//
// RGB is the steel the fire left: heat-greyed, varying softly over a metre and a half and
// finely under a hand's width with nothing between, which reads as camouflage from the
// play camera, and rust blooming softly along the welded seams and their bolts.
//
// Alpha is the streak field, `STREAK_LOW` to `STREAK_HIGH`: thin streaks along v, the way
// soot runs, ranked so that a threshold is a share of the plate. The shader draws the
// soot out along them from the openings and leaves the paint between them. It never
// reaches 1, which tells this tile apart from the materials without one, and stays high
// enough that a premultiplying encoder keeps the dark steel.
// It is small because the alpha packs losslessly and is most of the download; each pixel
// averages samples of the noise so the seams and bolts, a pixel wide, stay smooth.
const SCORCH_SIZE = 256;
const SCORCH_SAMPLES = 2;
/** Metres one tile covers (`PAINT_UV_PER_METRE` in Rust), and panels across it. */
const SCORCH_METRES = 4;
const PANEL_ROWS = 6;
const PANEL_COLUMNS = 4;
/** Metres between a seam's bolts, and from the seam to them. */
const BOLT_SPACING = SCORCH_METRES / 24;
const BOLT_INSET = 0.05;
const STREAK_LOW = 0.7;
const STREAK_HIGH = 0.94;
/** Coarse steps keep the lossless alpha small; filtering smooths them again. */
const STREAK_STEPS = 4;
/** Linear albedo of the burnt surfaces. */
const STEEL = [0.12, 0.121, 0.122];
const STEEL_WARM = [0.108, 0.099, 0.09];
const RUST = [0.175, 0.076, 0.032];
const scorch = new Float32Array(SCORCH_SIZE * SCORCH_SIZE * 3);
const streakField = new Float32Array(SCORCH_SIZE * SCORCH_SIZE);
const broadNoise = lattice(41, true);
const warmNoise = lattice(42, true);
const rustNoise = lattice(43, true);
const streakNoise = lattice(45, true);
const grainNoise = lattice(46, true);
const scorchRandom = new Random(4127);
const panelStarts = Array.from({ length: PANEL_ROWS }, () => scorchRandom.next());
/** Metres from a point (tile UVs) to the nearest panel seam, and to its nearest bolt. */
function seamDistances(u: number, v: number) {
  const row = v * PANEL_ROWS;
  const across = Math.min(row % 1, 1 - (row % 1)) * (SCORCH_METRES / PANEL_ROWS);
  const column = (u * PANEL_COLUMNS + panelStarts[Math.floor(row) % PANEL_ROWS]) % 1;
  const along = Math.min(column, 1 - column) * (SCORCH_METRES / PANEL_COLUMNS);
  const seam = Math.min(across, along);
  const step = ((along < across ? v : u) * SCORCH_METRES) / BOLT_SPACING;
  const bolt = Math.hypot((step % 1) * BOLT_SPACING - BOLT_SPACING / 2, seam - BOLT_INSET);
  return { seam, bolt };
}
/** Noise `across` cells wide and `along` cells long over the tile, seamless both ways. */
function streaks(u: number, v: number, across: number, along: number) {
  const here = streakNoise(u * across, v * along, across);
  const wrapped = streakNoise(u * across, (v - 1) * along, across);
  return here + (wrapped - here) * smooth(0.7, 1, v);
}
/** The steel's linear color at a point of the tile (UVs), and its streak field. */
function scorchAt(u: number, v: number) {
  const broad = broadNoise(u * 3, v * 3, 3);
  const warm = warmNoise(u * 3 + 0.5, v * 3 + 0.5, 3);
  const grain = fbm(grainNoise, u * 64, v * 64, 64, 2) / 0.75;
  const { seam, bolt } = seamDistances(u, v);
  // Rust creeps out of the seams and bolts, further in some stretches than in others.
  const damp = 0.1 + 0.9 * smooth(0.45, 0.8, rustNoise(u * 5, v * 5, 5));
  const bloom = Math.max(
    Math.exp(-seam / (0.018 + 0.05 * damp)) * damp,
    0.7 * Math.exp(-((bolt / 0.03) ** 2)),
  );
  const rust = Math.min(1, bloom * (0.6 + 0.8 * grain));
  // The seam itself: a groove of shadow about a pixel wide.
  const groove = smooth(0.016, 0.006, seam);
  const head = smooth(0.016, 0.01, bolt);
  const shade = (0.8 + 0.4 * broad) * (0.78 + 0.44 * grain) * (1 - 0.65 * groove);
  const color = STEEL.map((steel, c) => {
    const tone = steel + (STEEL_WARM[c] - steel) * warm;
    return (tone + (RUST[c] - tone) * rust * 0.85) * shade * (1 - 0.3 * head);
  });
  const streak =
    0.4 * streaks(u, v, 48, 12) +
    0.3 * streaks(u, v, 96, 32) +
    0.35 * broad +
    0.3 * grain +
    0.1 * smooth(0.05, 0.0, seam);
  return { color, streak };
}
for (let y = 0; y < SCORCH_SIZE; y++)
  for (let x = 0; x < SCORCH_SIZE; x++) {
    const i = y * SCORCH_SIZE + x;
    for (let sample = 0; sample < SCORCH_SAMPLES ** 2; sample++) {
      const { color, streak } = scorchAt(
        (x + (sample % SCORCH_SAMPLES) / SCORCH_SAMPLES) / SCORCH_SIZE,
        (y + Math.floor(sample / SCORCH_SAMPLES) / SCORCH_SAMPLES) / SCORCH_SIZE,
      );
      const share = 1 / SCORCH_SAMPLES ** 2;
      color.forEach((channel, c) => (scorch[i * 3 + c] += channel * share));
      streakField[i] += streak * share;
    }
  }
// The streak field as a rank: a threshold is then a share of the plate.
const order = Uint32Array.from(streakField.keys()).sort((a, b) => streakField[a] - streakField[b]);
const rank = new Float32Array(streakField.length);
order.forEach((p, i) => (rank[p] = i / (order.length - 1)));
const srgb = (linear: number) =>
  linear <= 0.0031308 ? linear * 12.92 : 1.055 * linear ** (1 / 2.4) - 0.055;
const scorchPixels = new Uint8ClampedArray(SCORCH_SIZE * SCORCH_SIZE * 4);
for (let p = 0; p < SCORCH_SIZE * SCORCH_SIZE; p++) {
  for (let c = 0; c < 3; c++) {
    scorchPixels[p * 4 + c] = Math.round(255 * srgb(Math.min(1, Math.max(0, scorch[p * 3 + c]))));
  }
  const streak = Math.round(rank[p] * STREAK_STEPS) / STREAK_STEPS;
  scorchPixels[p * 4 + 3] = Math.round(255 * (STREAK_LOW + (STREAK_HIGH - STREAK_LOW) * streak));
}
const scorchTarget = new URL("armor-scorch.webp", sources);
await writeFile(scorchTarget, encodePixelsWebp(scorchPixels, SCORCH_SIZE, SCORCH_SIZE));
console.log(fileURLToPath(scorchTarget));
