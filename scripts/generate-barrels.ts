import { createCanvas } from "@napi-rs/canvas";
import { mkdir, writeFile } from "node:fs/promises";
import { fbm, lattice, mix, smooth } from "./texture-noise";

// Offline atlas for the explosive drum (`barrel_surfaces.rs`): the wall wrap on the
// left three quarters, the lid on the right. The wall runs from the top chime
// (row 0) to the bottom chime (row 255); its two rolling hoops sit at rows 38 and
// 218, where the lathed drum's ribs sample it. Signal red enamel over steel: the red
// warns players that the drum explodes, so it stays as bright as fresh paint and the
// wear keeps to the hoops and chimes (bare steel), the dents (whose light and shade are
// painted in) and the lower third, which rust eats where the drum stands in the wet.
// Three flame placards, which nothing wears, are legible from any side. Encoded lossy (`DRUM_QUALITY`): the enamel is noise, which lossless packed at 86 KB.
const width = 512;
const height = 256;
const wall = 384;
const DRUM_QUALITY = 86;
const canvas = createCanvas(width, height);
const c = canvas.getContext("2d");
let seed = 47;
const random = () => (seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) / 4294967296;
const hoops = [38, 218];

// Enamel and placards. The enamel is a deep, worn red: any brighter, its red clipped in
// the sun and every drum was one flat orange-red.
const ENAMEL = [168, 48, 40];
c.fillStyle = `rgb(${ENAMEL})`;
c.fillRect(0, 0, width, height);
for (const x of [64, 192, 320]) {
  c.save();
  c.translate(x, 128);
  c.rotate(Math.PI / 4);
  c.fillStyle = "#241c17";
  c.fillRect(-32, -32, 64, 64);
  c.fillStyle = "#e8c878";
  c.fillRect(-27, -27, 54, 54);
  c.strokeStyle = "#241c17";
  c.lineWidth = 2;
  c.strokeRect(-22, -22, 44, 44);
  c.restore();
  c.fillStyle = "#2d1f17";
  c.beginPath();
  c.moveTo(x, 100);
  c.bezierCurveTo(x + 5, 116, x + 21, 121, x + 14, 139);
  c.bezierCurveTo(x + 8, 151, x - 16, 146, x - 16, 133);
  c.bezierCurveTo(x - 18, 125, x - 8, 113, x - 8, 113);
  c.lineTo(x - 6, 127);
  c.bezierCurveTo(x + 3, 118, x - 5, 110, x, 100);
  c.fill();
  c.fillStyle = "#e8c878";
  c.beginPath();
  c.moveTo(x, 127);
  c.quadraticCurveTo(x + 11, 142, x, 143);
  c.quadraticCurveTo(x - 8, 138, x, 127);
  c.fill();
  // A stencilled bar under the placard.
  c.fillStyle = "#2a1d16";
  for (let k = -2; k <= 2; k++) c.fillRect(x - 3 + k * 9, 170, 6, 7);
}

// Pressed rings and bungs on the lid.
const lid = { x: 448, y: 128 };
for (const [radius, colour, line] of [
  [61, "#4c3a30", 4],
  [57, "#b85e4c", 2],
  [44, "#74261c", 3],
  [43, "#b25444", 1],
  [26, "#74261c", 2],
] as const) {
  c.strokeStyle = colour;
  c.lineWidth = line;
  c.beginPath();
  c.arc(lid.x, lid.y, radius, 0, Math.PI * 2);
  c.stroke();
}
for (const [bx, by, r] of [
  [lid.x + 32, lid.y, 10],
  [lid.x - 27, lid.y - 17, 7],
]) {
  c.fillStyle = "#3b2c24";
  c.beginPath();
  c.arc(bx, by, r + 3, 0, Math.PI * 2);
  c.fill();
}

// Per-pixel wear: mottled enamel, bare steel on the hoops and chimes, rust
// streaks running down from the top, grime toward the foot.
const image = c.getImageData(0, 0, width, height);
const data = image.data;
const mottle = lattice(11);
const chips = lattice(12);
const streak = lattice(13);
const STEEL = [118, 114, 108];
const RUST = [112, 58, 30];
const GRIME = [64, 46, 34];
const RUST_FRESH = [150, 78, 36];
const PRIMER = [122, 66, 50];
const FADED = [184, 80, 68];
// Enamel gone dull and brown with weather, in broad patches.
const OXIDE = [116, 50, 34];
const OXIDE_SHARE = 0.5;
const flake = lattice(14);
const bite = lattice(15);
// Dents knocked into the wall between the hoops and the lid: centre, radii (pixels) and
// depth. The sun is high, so a dent's upper lip is in shade and its lower one catches it.
const PLACARDS = [64, 192, 320];
// Whether a wall pixel lies on a placard or the stencilled bar under it.
const onPlacard = (x: number, y: number) =>
  PLACARDS.some((at) => Math.abs(x - at) + Math.abs(y - 128) < 49) ||
  (y > 166 && y < 181 && PLACARDS.some((at) => Math.abs(x - at) < 25));
const DENTS = [
  { x: 24, y: 96, rx: 22, ry: 34, depth: 0.34 },
  { x: 126, y: 176, rx: 26, ry: 20, depth: 0.3 },
  { x: 156, y: 78, rx: 13, ry: 16, depth: 0.26 },
  { x: 256, y: 186, rx: 28, ry: 18, depth: 0.34 },
  { x: 262, y: 88, rx: 17, ry: 26, depth: 0.28 },
  { x: 366, y: 150, rx: 16, ry: 38, depth: 0.32 },
  { x: 430, y: 160, rx: 22, ry: 15, depth: 0.22 },
];
for (let y = 0; y < height; y++) {
  for (let x = 0; x < width; x++) {
    const i = (y * width + x) * 4;
    let rgb = [data[i], data[i + 1], data[i + 2]];
    const onWall = x < wall;
    // The wall wraps horizontally every `wall` pixels.
    const u = onWall ? x / wall : (x - wall) / 128;
    const tone = fbm(mottle, u * 12, y / 18, onWall ? 12 : 0, 4);
    rgb = rgb.map((v) => v * (0.8 + tone * 0.4));
    let bare = 0;
    let rust = 0;
    let grime = 0;
    let primer = 0;
    let faded = 0;
    let shade = 1;
    let dented = 0;
    for (const d of DENTS) {
      const ex = (x - d.x) / d.rx;
      const ey = (y - d.y) / d.ry;
      const r = ex * ex + ey * ey;
      if (r > 2.2) continue;
      // A crease across the middle, soft at the rim.
      shade += d.depth * ey * Math.exp(-r * 1.4) * 1.9;
      // The enamel cracks round the dent's rim.
      dented = Math.max(dented, smooth(0.35, 0.8, r) * (1 - smooth(1.1, 1.7, r)));
    }
    const chip = fbm(chips, u * 40, y / 6, onWall ? 40 : 0, 3);
    if (onWall) {
      const rim = Math.min(y, height - 1 - y);
      const hoop = Math.min(...hoops.map((h) => Math.abs(y - h)));
      // Raised steel takes the knocks: hoops and chimes wear through to metal.
      bare = Math.max(1 - smooth(2, 7, rim), 1 - smooth(2.5, 6, hoop)) * smooth(0.35, 0.55, chip);
      bare = Math.max(bare, smooth(0.66, 0.72, chip) * (1 - smooth(10, 24, hoop)) * 0.9);
      // Rust bleeds down from the chime and the upper hoop in thin runs.
      const run = streak(u * 70, 0, 70);
      const drip =
        smooth(0.6, 0.85, run) * (1 - smooth(0, 120, y)) * (0.6 + 0.4 * streak(u * 70, y / 30, 70));
      rust = Math.max(
        drip * 0.3,
        smooth(0.55, 0.8, chip) * (1 - smooth(1, 9, Math.min(rim, hoop))) * 0.6,
      );
      grime = smooth(150, 255, y) * (0.5 + tone * 0.45);
      // Flakes: ragged patches down to primer, rusted through at their hearts, round the
      // dents' rims and over the lower third alone.
      const patch =
        fbm(flake, u * 22, y / 13, 22, 4) -
        0.12 +
        Math.max(dented * 0.1, smooth(150, 200, y) * 0.12, smooth(195, 250, y) * 0.17);
      primer = smooth(0.625, 0.64, patch);
      rust = Math.max(rust, smooth(0.65, 0.7, patch) * 0.95);
      // The ring of rust round the foot: a ragged edge climbing past the lower hoop.
      const climb = 236 - 26 * fbm(bite, u * 14, 0, 14, 3) - 10 * streak(u * 60, 3, 60);
      const foot = smooth(climb - 3, climb + 9, y);
      primer = Math.max(primer, smooth(climb - 9, climb - 5, y));
      rust = Math.max(rust, foot * (0.78 + 0.2 * chip));
      // Sun-bleached enamel in broad patches.
      faded = smooth(0.45, 0.75, fbm(mottle, u * 5 + 3, y / 60, 5, 3)) * 0.34;
    } else {
      const r = Math.hypot(x - lid.x, y - lid.y);
      bare = (1 - smooth(1.5, 5, Math.abs(r - 61))) * smooth(0.4, 0.6, chip);
      const patch = fbm(flake, u * 9, y / 13, 0, 4);
      // Water stands in the lid: it rusts in tide marks and flakes most of all.
      primer = smooth(0.57, 0.585, patch - 0.1 * (1 - smooth(38, 54, r))) * (1 - smooth(58, 62, r));
      rust = Math.max(
        smooth(0.5, 0.75, chip) * smooth(46, 58, r) * 0.85,
        smooth(0.6, 0.66, patch - 0.1 * (1 - smooth(38, 54, r))) * 0.9,
      );
      faded = 0.3 * smooth(0.4, 0.7, tone) * (1 - smooth(40, 60, r));
      grime = smooth(30, 60, r) * 0.2 * tone;
    }
    // Only the red paint browns, not the placards, bars or bungs.
    const enamelled = smooth(1.8, 2.6, rgb[0] / rgb[1]);
    const oxide =
      OXIDE_SHARE *
      enamelled *
      smooth(0.42, 0.66, fbm(flake, u * (onWall ? 10 : 4) + 5, y / 34, onWall ? 10 : 0, 4));
    if (onWall && onPlacard(x, y)) bare = rust = grime = primer = faded = 0;
    const speck = bite(x * 0.7, y * 0.7);
    rgb = rgb.map((v, k) => mix(v, FADED[k] * (v / ENAMEL[k]), faded));
    rgb = rgb.map((v, k) => mix(v, OXIDE[k], oxide));
    rgb = rgb.map((v, k) => mix(v, PRIMER[k], primer * 0.9));
    rgb = rgb.map((v, k) => mix(v, STEEL[k] * (0.85 + chip * 0.4), bare));
    rgb = rgb.map((v, k) => mix(v, mix(RUST[k], RUST_FRESH[k], speck * 0.8), rust));
    rgb = rgb.map((v, k) => mix(v, GRIME[k], grime * 0.55) * shade);
    data[i] = rgb[0];
    data[i + 1] = rgb[1];
    data[i + 2] = rgb[2];
  }
}
c.putImageData(image, 0, 0);

// Scratches through the enamel: short bright strokes with a dark lip.
for (let n = 0; n < 80; n++) {
  const x = random() * wall;
  const y = 8 + random() * (height - 16);
  const angle = (random() - 0.5) * 1.2 + (random() < 0.5 ? 0 : Math.PI / 2);
  const length = 4 + random() * 18;
  if (onPlacard(x, y) || onPlacard(x + Math.cos(angle) * length, y + Math.sin(angle) * length))
    continue;
  const dx = Math.cos(angle) * length;
  const dy = Math.sin(angle) * length;
  c.strokeStyle = "#3a2a2280";
  c.lineWidth = 1.6;
  c.beginPath();
  c.moveTo(x, y + 0.8);
  c.lineTo(x + dx, y + dy + 0.8);
  c.stroke();
  c.strokeStyle = "#b9b2a6c0";
  c.lineWidth = 0.8;
  c.beginPath();
  c.moveTo(x, y);
  c.lineTo(x + dx, y + dy);
  c.stroke();
}

const target = new URL("../public/textures/barrels/", import.meta.url);
await mkdir(target, { recursive: true });
await writeFile(new URL("painted-drum.webp", target), canvas.toBuffer("image/webp", DRUM_QUALITY));
