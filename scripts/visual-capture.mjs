// Captures the same seeded scenes from a static build of the page, for judging how a
// change looks: run it on a baseline and a candidate build and compare the files of one
// name.
//
//   bun scripts/visual-capture.mjs --dist <dir> --out <dir> [--maps village,harbor,...]
//     [--scenes play,close,far,cockpit,battle,video,menu] [--seed 7] [--webgl] [--port 5400]
//     [--seconds 8] [--size 1280x720] [--dpr 1.5] [--graphics high]
//
// The shell's clock is held (`sloppyShell.hold`) and stepped at 60 Hz, so a scene shows the
// same tick of the same match in every build. Pictures wait for the GPU and the shell's
// next presented frame. Videos are every second frame as JPEGs with `frames.txt`
// ("<seconds> <file>"), the format `roblox/tools/video/compose.swift` reads.
import { createReadStream, existsSync, mkdirSync, statSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import path from "node:path";
import { parseArgs } from "node:util";
import { launchChrome, openAddress, untilState } from "./browser-helpers.mjs";

const { values: options } = parseArgs({
  options: {
    dist: { type: "string" },
    out: { type: "string" },
    maps: { type: "string", default: "village,harbor,quarry,neighborhood" },
    scenes: { type: "string", default: "play,close,far,cockpit,battle" },
    seed: { type: "string", default: "7" },
    webgl: { type: "boolean", default: false },
    port: { type: "string", default: "5400" },
    seconds: { type: "string", default: "8" },
    size: { type: "string", default: "1280x720" },
    dpr: { type: "string", default: "1.5" },
    graphics: { type: "string", default: "high" },
  },
});
if (!options.dist || !options.out) {
  console.error("usage: visual-capture.mjs --dist <dir> --out <dir> [options, see the header]");
  process.exit(2);
}

const STEP_MS = 1000 / 60;
const READY_TIMEOUT_MS = 240_000;
/** Where each map's posed scenes stand the player's tank: x, z metres, heading degrees. */
const POSES = {
  village: { play: [-42, -30, 200], close: [-2, -6, 150], cockpit: [-42, -28, 180] },
  harbor: { play: [-20, -2, 90], close: [8, 3, 60], cockpit: [-36, 5, 90] },
  quarry: { play: [3, -12, 120], close: [6, 15, 60], cockpit: [-19, 2, 90] },
  neighborhood: { play: [-6, -26, 120], close: [-20, 34, 60], cockpit: [17, -4, 90] },
};
const CONTENT_TYPES = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".json": "application/json",
  ".wasm": "application/wasm",
  ".css": "text/css",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".webp": "image/webp",
  ".webmanifest": "application/manifest+json",
};

const dist = path.resolve(options.dist);
const server = createServer((request, response) => {
  const pathname = decodeURIComponent(new URL(request.url, "http://localhost").pathname);
  let file = path.join(dist, pathname);
  if (file.startsWith(dist) && existsSync(file) && statSync(file).isDirectory()) {
    file = path.join(file, "index.html");
  }
  if (!file.startsWith(dist) || !existsSync(file)) return void response.writeHead(404).end();
  response.writeHead(200, {
    "Content-Type": CONTENT_TYPES[path.extname(file)] ?? "application/octet-stream",
    "Cache-Control": "no-cache",
  });
  createReadStream(file).pipe(response);
});
await new Promise((resolve, reject) => {
  server.once("error", reject);
  server.listen(Number(options.port), "127.0.0.1", resolve);
});

const [width, height] = options.size.split("x").map(Number);
const scenes = options.scenes.split(",");
const errors = [];
mkdirSync(options.out, { recursive: true });
// The held clock sets the pace, so frames need not wait for a display.
const browser = await launchChrome({
  args: ["--disable-frame-rate-limit", "--disable-gpu-vsync"],
});

/** Opens a fresh page on `map`; `clock` steps its held time. */
async function openMap(map) {
  const context = await browser.newContext({
    viewport: { width, height },
    screen: { width, height },
    deviceScaleFactor: Number(options.dpr),
  });
  await context.addInitScript((graphics) => {
    localStorage.setItem("sloppy-shell-settings", JSON.stringify({ graphics }));
  }, options.graphics);
  const page = await context.newPage();
  page.on("pageerror", (error) => errors.push(`${map}: ${error.message}`));
  page.on("console", (message) => {
    if (message.type() === "error") errors.push(`${map}: ${message.text()}`);
  });
  const query = `automation&seed=${options.seed}&map=${map}${options.webgl ? "&webgl" : ""}`;
  await openAddress(page, `http://127.0.0.1:${options.port}/?${query}`);
  await untilState(
    page,
    (state) => {
      const stats = state.extras?.stats;
      return state.ready && stats?.view?.libraryPending === 0 && stats.texturesPending === 0;
    },
    { extras: ["stats"], timeout: READY_TIMEOUT_MS, what: `${map}'s arena` },
  );
  return { context, page };
}

/**
 * Holds the clock from here on: `window.__steps(n)` advances n frames of 1/60 s. The
 * timeline starts on a whole second past the page's own clock, which never runs back, so
 * GO's first frame takes the same capped step in every run. The frames after it fall a
 * quarter tick past the ticks: on them, rounding (which differs with the second the
 * timeline starts at) would decide whether a frame runs one tick, none or two, and the
 * same seed would play a slightly different match.
 */
async function holdClock(page) {
  await page.evaluate((stepMs) => {
    const shell = window.sloppyShell;
    const origin = Math.ceil((shell.state().now + 60_000) / 1000) * 1000;
    let frame = 0;
    window.__steps = async (count) => {
      for (let index = 0; index < count; index++) {
        shell.hold(origin + (frame && frame + 0.25) * stepMs);
        frame++;
        await shell.frame([]);
      }
    };
    shell.hold(origin);
  }, STEP_MS);
}

const step = (page, count) => page.evaluate((frames) => window.__steps(frames), count);

/** Runs a hook command in the next stepped frame. */
const command = (page, name, ...args) =>
  page.evaluate(
    async ([method, values]) => {
      const answer = window.sloppyShell.debug(method, ...values);
      await window.__steps(1);
      return answer;
    },
    [name, args],
  );

async function shoot(page, name) {
  await page.screenshot({ path: path.join(options.out, `${name}.png`) });
  console.log(name);
}

async function posedScenes(map) {
  const wanted = scenes.filter((scene) => ["play", "close", "far", "cockpit"].includes(scene));
  if (wanted.length === 0) return;
  const { context, page } = await openMap(map);
  await page.mouse.move(width * 0.68, height * 0.36);
  await holdClock(page);
  await command(page, "start");
  await command(page, "calm", true);
  await step(page, 150);
  const pose = POSES[map];
  if (wanted.includes("play")) {
    await command(page, "place", ...pose.play);
    await step(page, 60);
    await shoot(page, `${map}-play`);
  }
  if (wanted.includes("close")) {
    await command(page, "place", ...pose.close);
    await command(page, "zoom", 18);
    await step(page, 90);
    await shoot(page, `${map}-close`);
    await command(page, "zoom", 34);
  }
  if (wanted.includes("far")) {
    await command(page, "overview", true);
    await step(page, 60);
    await shoot(page, `${map}-far`);
    await command(page, "overview", false);
  }
  if (wanted.includes("cockpit")) {
    await command(page, "place", ...pose.cockpit);
    await page.keyboard.press("v");
    await step(page, 60);
    await shoot(page, `${map}-cockpit`);
  }
  await context.close();
}

/** When a battle's stills are taken and its video starts, in ticks after GO. */
const BATTLE_STILLS = [12, 20, 28].map((seconds) => seconds * 60);
const VIDEO_START = BATTLE_STILLS[0];
/** Ticks between a video's frames: 30 a second. */
const VIDEO_STEP = 2;

/** Autoplay's battle: stills 12, 20 and 28 s in, and `--seconds` of video from 12 s. */
async function battle(map) {
  const { context, page } = await openMap(map);
  await holdClock(page);
  await command(page, "start");
  await command(page, "autoplay", true);
  const stills = scenes.includes("battle") ? [...BATTLE_STILLS] : [];
  let tick = 0;
  /** Plays on to tick `target`, taking each still at its own tick, filming or not. */
  const playTo = async (target) => {
    while (stills.length > 0 && stills[0] <= target) {
      const still = stills.shift();
      await step(page, still - tick);
      tick = still;
      await shoot(page, `${map}-battle-${BATTLE_STILLS.indexOf(still) + 1}`);
    }
    await step(page, target - tick);
    tick = target;
  };
  if (scenes.includes("video")) {
    await playTo(VIDEO_START);
    const dir = path.join(options.out, `${map}-video`);
    mkdirSync(dir, { recursive: true });
    const lines = [];
    for (let frame = 0; frame < Number(options.seconds) * 30; frame++) {
      await playTo(tick + VIDEO_STEP);
      const file = `f${String(frame).padStart(5, "0")}.jpg`;
      await page.screenshot({ path: path.join(dir, file), type: "jpeg", quality: 88 });
      lines.push(`${(frame / 30).toFixed(4)} ${file}`);
    }
    writeFileSync(path.join(dir, "frames.txt"), `${lines.join("\n")}\n`);
    console.log(`${map}-video`);
  }
  if (stills.length > 0) await playTo(stills.at(-1));
  await context.close();
}

async function menu() {
  const { context, page } = await openMap("village");
  await shoot(page, "menu");
  await context.close();
}

const jobs = scenes.includes("menu") ? [menu] : [];
for (const map of options.maps.split(",")) {
  jobs.push(() => posedScenes(map));
  if (scenes.includes("battle") || scenes.includes("video")) jobs.push(() => battle(map));
}
/** Pages open at once: each holds its own clock, so they cannot disturb each other's scene. */
const PARALLEL_PAGES = 5;
try {
  const workers = Array.from({ length: PARALLEL_PAGES }, async () => {
    for (let job = jobs.shift(); job; job = jobs.shift()) await job();
  });
  await Promise.all(workers);
} finally {
  await browser.close();
  server.close();
}
if (errors.length > 0) {
  console.error([...new Set(errors)].slice(0, 20).join("\n"));
  process.exit(1);
}
