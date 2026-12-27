// Paired render benchmark: two or more static builds of the page (`DEPLOY_BASE=/ bun x
// vite build --outDir <dir>`) play the same seeded match side by side in one browser, so
// they share the machine's load, clocks and GPU, and every frame of one is compared with
// the same frame of the others. This is the method AGENTS.md describes (separate page runs
// of one build drift 2x on a developer Mac):
//
// - each build is served cross-origin isolated (5 µs timers) on its own port, and opened
//   once with `?automation&seed=<n>&map=<id>` and Graphics pinned in the page's
//   `sloppy-shell-settings`;
// - the page's animation frames are held from GO (cancelled requests honoured: winit cancels
//   before asking again) and the shell's clock too (`sloppyShell.hold`); the round starts
//   through the hook's `start`, never a click (the turret follows the pointer);
// - every page steps through the same timestamps in 40-frame blocks whose page order
//   alternates, waiting for the GPU before each frame; frame n pairs across builds;
// - a frame's render CPU is the engine's `renderMs` (presentation and `Renderer::render`)
//   and the whole animation-frame callback (`cpuMs`, which adds egui's layout and drawing);
//   its GPU time is the span of WebGPU timestamps written around each of the page's passes
//   (`gpuMs`, unquantized in Chrome; `gpuSumMs` adds the passes up, which counts twice
//   where an Apple GPU overlaps them), with each pass's share, and the wall time from the
//   frame's first submit until its work is done (`gpuWallMs`; on WebGL2, which has no
//   timestamps here, from the frame's start until a fence passes);
// - the result is the mean paired difference ± two standard errors over blocks, per pass
//   and pooled over a second pass whose pages are created in reverse order (the first page
//   created tends to be faster), beside each build's means, sample counts and outliers;
// - the scenes are checked to match (a hash of the simulation's snapshot, draw counts and
//   triangles at the end of every block), with a warning when they do not.
//
// `--mode pixels` instead captures the same held frames from each build and counts the
// pixels that differ, writing the captures and difference images, to prove a change
// bit-exact. See `scripts/README.md` (Measurements) for the command lines.
import { createCanvas, loadImage } from "@napi-rs/canvas";
import { createReadStream, existsSync, mkdirSync, statSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { loadavg } from "node:os";
import path from "node:path";
import { parseArgs } from "node:util";
import { webkit } from "playwright";
import {
  collectErrors,
  headless,
  launchChrome,
  openAddress,
  untilState,
} from "./browser-helpers.mjs";
import { takeMachineToMeasure } from "./machine-lock.mjs";

const USAGE = `bun scripts/paired-render-benchmark.mjs --build base=<dir> --build cand=<dir> [options]

  --build label=dir     a static build (vite build with DEPLOY_BASE=/); the first is the baseline
  --off label=json      switch passes off in that build's page (Game.debug_set_off), e.g.
                        --off cand='{"ground":true}' (a build may be listed twice under two labels)
  --map id              village, harbor, quarry, neighborhood, stress-test, superstress (village)
  --seed n              the match seed (1)
  --size WxH            CSS viewport, or 720p, 1080p, 1440p, 4k (1280x720)
  --dpr r               device pixel ratio; the canvas is size × dpr (1)
  --device ipad         an iPad: 1180x820 at 2x with touch (pair with --browser webkit)
  --camera play|overview  the overhead play camera at its default zoom, or the overview (play)
  --zoom z              set the play camera's zoom after GO
  --graphics tier       high, medium, low or auto, the Graphics setting (high)
  --browser chrome|webkit  installed Chrome headless, or Playwright WebKit (chrome)
  --webgl               the page's WebGL2 build (?webgl)
  --query q             more page parameters, e.g. pipeline-workers=off
  --autoplay on|off     the player's tank fights on its own, so the camera moves (on)
  --warm n              untimed frames after GO before measuring, e.g. 1800 for burning wrecks (120)
  --soak s              simulate s seconds at once after GO (Game.debug_soak), before --warm
  --blocks n            measured blocks per pass (10)
  --block-frames n      frames per block (40)
  --hz n                the stepped frames' rate: 120 runs a simulation step every other
                        frame, as a ProMotion display does (60)
  --passes n            1, or 2 to repeat with the pages created in reverse order (2)
  --mode time|pixels    time frames, or capture held frames and diff them (time)
  --pixel-frames list   frames after the warm-up to capture in pixel mode (0,60)
  --mask x,y,w,h        a rectangle (CSS pixels) pixel mode leaves out, such as an egui
                        animation timed from the page's own start; repeatable
  --port p              first port; build i is served on p + i (5200)
  --out file.json       the report (artifacts/performance/paired-render/<time>-<map>-<size>.json)`;

const { values: options } = parseArgs({
  options: {
    build: { type: "string", multiple: true, default: [] },
    off: { type: "string", multiple: true, default: [] },
    map: { type: "string", default: "village" },
    seed: { type: "string", default: "1" },
    size: { type: "string", default: "1280x720" },
    dpr: { type: "string", default: "1" },
    device: { type: "string" },
    camera: { type: "string", default: "play" },
    zoom: { type: "string" },
    graphics: { type: "string", default: "high" },
    browser: { type: "string", default: "chrome" },
    webgl: { type: "boolean", default: false },
    query: { type: "string", default: "" },
    autoplay: { type: "string", default: "on" },
    warm: { type: "string", default: "120" },
    soak: { type: "string", default: "0" },
    blocks: { type: "string", default: "10" },
    "block-frames": { type: "string", default: "40" },
    hz: { type: "string", default: "60" },
    passes: { type: "string", default: "2" },
    mode: { type: "string", default: "time" },
    "pixel-frames": { type: "string", default: "0,60" },
    mask: { type: "string", multiple: true, default: [] },
    port: { type: "string", default: "5200" },
    out: { type: "string" },
    help: { type: "boolean", default: false },
  },
});
if (options.help || options.build.length < 2) {
  console.log(USAGE);
  process.exit(options.help ? 0 : 1);
}

/** Named canvas sizes, CSS pixels. */
const SIZES = { "720p": "1280x720", "1080p": "1920x1080", "1440p": "2560x1440", "4k": "3840x2160" };
/** Maps offered only with Developer tools (`map_options.rs`, `extra: true`). */
const EXTRA_MAPS = new Set(["stress-test", "superstress"]);
/** How long a page may take to prepare its arena; WebKit's cold shader cache is slow. */
const READY_TIMEOUT_MS = 240_000;
/** Frame metrics compared between builds, ms. */
const METRICS = [
  "cpuMs",
  "renderMs",
  "engineMs",
  "simMs",
  "overlayMs",
  "presentMs",
  "gpuMs",
  "gpuSumMs",
  "gpuWallMs",
];
/** Metrics the probe frames (the last of each block, which also serialize the stats and
 * the simulation's snapshot inside the animation frame) leave out. */
const PROBE_SKEWED = new Set(["cpuMs", "presentMs"]);
/** A frame this many times its build's median is listed as an outlier (kept in the means). */
const OUTLIER_FACTOR = 2;

function parseSize() {
  if (options.device === "ipad") return { width: 1180, height: 820, dpr: 2, touch: true };
  if (options.device) throw new Error(`no device ${options.device}`);
  const [width, height] = (SIZES[options.size] ?? options.size).split("x").map(Number);
  if (!(width > 0 && height > 0)) throw new Error(`--size ${options.size} is not WxH`);
  return { width, height, dpr: Number(options.dpr), touch: false };
}

const size = parseSize();
const builds = options.build.map((entry, index) => {
  const [label, dir] = entry.includes("=") ? entry.split(/=(.*)/s) : [path.basename(entry), entry];
  if (!existsSync(path.join(dir, "index.html"))) throw new Error(`${dir} has no index.html`);
  return { label, dir: path.resolve(dir), port: Number(options.port) + index, off: null };
});
for (const entry of options.off) {
  const [label, json] = entry.split(/=(.*)/s);
  const build = builds.find((candidate) => candidate.label === label);
  if (!build) throw new Error(`--off names no build ${label}`);
  build.off = JSON.parse(json);
}
if (new Set(builds.map((build) => build.label)).size !== builds.length) {
  throw new Error("each --build needs its own label");
}
const settings = {
  map: options.map,
  seed: Number(options.seed),
  canvas: `${Math.round(size.width * size.dpr)}x${Math.round(size.height * size.dpr)}`,
  viewport: `${size.width}x${size.height}`,
  dpr: size.dpr,
  touch: size.touch,
  camera: options.camera,
  zoom: options.zoom === undefined ? null : Number(options.zoom),
  graphics: options.graphics,
  browser: options.browser,
  webgl: options.webgl,
  query: options.query,
  autoplay: options.autoplay !== "off",
  warm: Number(options.warm),
  soak: Number(options.soak),
  blocks: Number(options.blocks),
  blockFrames: Number(options["block-frames"]),
  hz: Number(options.hz),
  passes: options.mode === "pixels" ? 1 : Number(options.passes),
  mode: options.mode,
  pixelFrames: options["pixel-frames"].split(",").map(Number),
  masks: options.mask.map((mask) => mask.split(",").map(Number)),
};
if (!["play", "overview"].includes(settings.camera)) throw new Error("--camera play|overview");
if (!(settings.hz > 0)) throw new Error("--hz is a frame rate");
if (!["time", "pixels"].includes(settings.mode)) throw new Error("--mode time|pixels");
const stamp = new Date().toISOString().replace(/[:.]/g, "-").slice(0, 19);
const outFile =
  options.out ??
  `artifacts/performance/paired-render/${stamp}-${settings.map}-${settings.canvas}-${settings.mode}.json`;
mkdirSync(path.dirname(outFile), { recursive: true });

// ------------------------------------------------------------------ serving

const CONTENT_TYPES = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".json": "application/json",
  ".wasm": "application/wasm",
  ".css": "text/css",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".webp": "image/webp",
  ".mp3": "audio/mpeg",
  ".ttf": "font/ttf",
  ".ttc": "font/collection",
  ".woff2": "font/woff2",
  ".webmanifest": "application/manifest+json",
  ".txt": "text/plain; charset=utf-8",
};

/** Serve `dir` on `port`, cross-origin isolated so `performance.now` keeps 5 µs. */
function serve(dir, port) {
  const server = createServer((request, response) => {
    const pathname = decodeURIComponent(new URL(request.url, "http://localhost").pathname);
    let file = path.join(dir, pathname);
    if (!file.startsWith(dir)) {
      response.writeHead(403).end();
      return;
    }
    if (existsSync(file) && statSync(file).isDirectory()) file = path.join(file, "index.html");
    if (!existsSync(file)) {
      response.writeHead(404).end();
      return;
    }
    response.writeHead(200, {
      "Content-Type": CONTENT_TYPES[path.extname(file)] ?? "application/octet-stream",
      "Cross-Origin-Opener-Policy": "same-origin",
      "Cross-Origin-Embedder-Policy": "require-corp",
      "Cross-Origin-Resource-Policy": "same-origin",
      "Cache-Control": "no-cache",
    });
    createReadStream(file).pipe(response);
  });
  return new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(port, "127.0.0.1", () => resolve(server));
  });
}

// ------------------------------------------------------------------ the page's side

/**
 * Installed in every page before its scripts: the pinned settings, and `window.__bench`,
 * which holds the page's animation frames and times the frames it steps.
 */
function pageInstruments({ settingsJson, freezeClock, hz }) {
  localStorage.setItem("sloppy-shell-settings", settingsJson);
  const bench = (window.__bench = { held: false, commands: [] });
  const realNow = performance.now.bind(performance);
  const now = () => realNow();
  // For pixels, the page's own clock reads the held time inside a stepped frame, so egui's
  // fades (the kill feed's), which run on it, match between pages; timings would not.
  let frozen = null;
  if (freezeClock) performance.now = () => frozen ?? realNow();
  const realFrame = window.requestAnimationFrame.bind(window);
  const realCancel = window.cancelAnimationFrame.bind(window);

  // Animation frames: while held, a request waits for `fire`; a cancelled one never runs.
  let nextId = 1;
  const live = new Map();
  window.requestAnimationFrame = (callback) => {
    const id = nextId++;
    const entry = { callback, realId: 0 };
    live.set(id, entry);
    if (!bench.held) {
      entry.realId = realFrame((time) => {
        entry.realId = 0;
        if (!bench.held && live.delete(id)) callback(time);
      });
    }
    return id;
  };
  window.cancelAnimationFrame = (id) => {
    const entry = live.get(id);
    if (!entry) return;
    live.delete(id);
    if (entry.realId) realCancel(entry.realId);
  };
  bench.hold = () => {
    bench.held = true;
  };
  bench.realFrames = (count) =>
    new Promise((resolve) => {
      const tick = () => (--count <= 0 ? resolve() : realFrame(tick));
      realFrame(tick);
    });
  // A message, not a timer: nested timers wait 4 ms, longer than the GPU work polled for.
  const channel = new MessageChannel();
  const waiting = [];
  channel.port1.onmessage = () => waiting.shift()?.();
  const yieldTask = () =>
    new Promise((resolve) => {
      waiting.push(resolve);
      channel.port2.postMessage(null);
    });
  bench.untilRequested = async (timeout = 10000) => {
    const start = now();
    while (live.size === 0) {
      if (now() - start > timeout) return false;
      await yieldTask();
    }
    return true;
  };
  bench.fire = (time) => {
    const due = [...live.values()];
    live.clear();
    if (freezeClock) frozen = time;
    try {
      for (const entry of due) {
        if (entry.realId) realCancel(entry.realId);
        entry.callback(time);
      }
    } finally {
      frozen = null;
    }
    return due.length;
  };

  // WebGPU: every device the page makes, with timestamps written around each pass the
  // page begins while a frame is stepped.
  const QUERY_CAPACITY = 4096;
  /** resolveQuerySet writes at multiples of 256 bytes: 32 timestamps. */
  const RESOLVE_ALIGN = 32;
  const gpu = (bench.gpu = { devices: [], recording: false, frame: null, adapter: null });
  const timings = new WeakMap();
  const encoderDevices = new WeakMap();
  const viewNames = new WeakMap();
  if (globalThis.GPUAdapter) {
    const requestDevice = GPUAdapter.prototype.requestDevice;
    GPUAdapter.prototype.requestDevice = async function (descriptor = {}) {
      const timestamps = this.features.has("timestamp-query");
      const features = new Set([...(descriptor.requiredFeatures ?? [])]);
      if (timestamps) features.add("timestamp-query");
      const device = await requestDevice.call(this, {
        ...descriptor,
        requiredFeatures: [...features],
      });
      const info = this.info ?? {};
      gpu.adapter = {
        vendor: info.vendor,
        architecture: info.architecture,
        description: info.description,
        timestamps,
      };
      gpu.devices.push(device);
      if (timestamps) {
        const timing = {
          device,
          querySet: device.createQuerySet({ type: "timestamp", count: QUERY_CAPACITY }),
          resolve: device.createBuffer({
            size: QUERY_CAPACITY * 8,
            usage: GPUBufferUsage.QUERY_RESOLVE | GPUBufferUsage.COPY_SRC,
          }),
          read: device.createBuffer({
            size: QUERY_CAPACITY * 8,
            usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ,
          }),
          used: 0,
          resolved: 0,
          passes: [],
        };
        timings.set(device, timing);
        timings.set(device.queue, timing);
      }
      return device;
    };
    const createEncoder = GPUDevice.prototype.createCommandEncoder;
    GPUDevice.prototype.createCommandEncoder = function (descriptor) {
      const encoder = createEncoder.call(this, descriptor);
      encoderDevices.set(encoder, this);
      return encoder;
    };
    const createView = GPUTexture.prototype.createView;
    GPUTexture.prototype.createView = function (descriptor) {
      const view = createView.call(this, descriptor);
      const samples = this.sampleCount > 1 ? ` x${this.sampleCount}` : "";
      viewNames.set(
        view,
        `${this.width}x${this.height} ${descriptor?.format ?? this.format}${samples}`,
      );
      return view;
    };
    const passName = (kind, descriptor) => {
      if (descriptor?.label) return `${kind} ${descriptor.label}`;
      if (kind === "compute") return "compute";
      const color = descriptor?.colorAttachments?.[0]?.view;
      if (color) return `pass ${viewNames.get(color) ?? "?"}`;
      const depth = descriptor?.depthStencilAttachment?.view;
      return `depth ${viewNames.get(depth) ?? "?"}`;
    };
    const timed = (original, kind) =>
      function (descriptor) {
        const timing = timings.get(encoderDevices.get(this));
        if (
          !gpu.recording ||
          !timing ||
          descriptor?.timestampWrites ||
          timing.used + 2 > QUERY_CAPACITY
        ) {
          return original.call(this, descriptor);
        }
        const index = timing.used;
        timing.used += 2;
        timing.passes.push({ index, name: passName(kind, descriptor) });
        return original.call(this, {
          ...descriptor,
          timestampWrites: {
            querySet: timing.querySet,
            beginningOfPassWriteIndex: index,
            endOfPassWriteIndex: index + 1,
          },
        });
      };
    const encoderPrototype = GPUCommandEncoder.prototype;
    encoderPrototype.beginRenderPass = timed(encoderPrototype.beginRenderPass, "render");
    encoderPrototype.beginComputePass = timed(encoderPrototype.beginComputePass, "compute");
    const submit = GPUQueue.prototype.submit;
    GPUQueue.prototype.submit = function (buffers) {
      if (gpu.recording) gpu.frame.firstSubmit ??= now();
      const timing = timings.get(this);
      if (!timing || timing.used === timing.resolved) return submit.call(this, buffers);
      // Resolve this submit's timestamps behind its own work, at an aligned offset.
      const encoder = createEncoder.call(timing.device);
      const count = timing.used - timing.resolved;
      encoder.resolveQuerySet(
        timing.querySet,
        timing.resolved,
        count,
        timing.resolve,
        timing.resolved * 8,
      );
      timing.used = Math.ceil(timing.used / RESOLVE_ALIGN) * RESOLVE_ALIGN;
      timing.resolved = timing.used;
      return submit.call(this, [...buffers, encoder.finish()]);
    };
  }

  // WebGL2: the page's contexts, to wait on with a fence.
  const contexts = (bench.contexts = []);
  const getContext = HTMLCanvasElement.prototype.getContext;
  HTMLCanvasElement.prototype.getContext = function (type, ...rest) {
    const context = getContext.call(this, type, ...rest);
    if (type === "webgl2" && context && !contexts.includes(context)) contexts.push(context);
    return context;
  };
  const glIdle = async (gl) => {
    const sync = gl.fenceSync(gl.SYNC_GPU_COMMANDS_COMPLETE, 0);
    if (!sync) return;
    gl.flush();
    while (gl.clientWaitSync(sync, 0, 0) === gl.TIMEOUT_EXPIRED) await yieldTask();
    gl.deleteSync(sync);
  };

  /** Everything submitted so far has run. */
  bench.idle = () =>
    Promise.all([
      ...gpu.devices.map((device) => device.queue.onSubmittedWorkDone()),
      ...contexts.map(glIdle),
    ]);

  /**
   * The frame's timestamps, once its work has run: the span from the first pass's start to
   * the last one's end, the sum of the passes' own durations, and each pass's share of the
   * span. Apple GPUs overlap a pass with the one before it (its start is stamped while the
   * earlier one still runs), so a pass's share is only the time it adds beyond the passes
   * before it, and the shares sum to the span less any idle gaps.
   */
  const readTimestamps = async () => {
    const passes = [];
    let sum = 0;
    let first = Infinity;
    let last = -Infinity;
    for (const device of gpu.devices) {
      const timing = timings.get(device);
      if (!timing) continue;
      const bytes = timing.resolved * 8;
      if (bytes > 0) {
        const encoder = createEncoderFor(device);
        encoder.copyBufferToBuffer(timing.resolve, 0, timing.read, 0, bytes);
        device.queue.submit([encoder.finish()]);
        await timing.read.mapAsync(GPUMapMode.READ, 0, bytes);
        const stamps = new BigUint64Array(timing.read.getMappedRange(0, bytes).slice(0));
        timing.read.unmap();
        for (const { index, name } of timing.passes) {
          if (index + 1 >= timing.resolved) continue;
          const begin = stamps[index];
          const end = stamps[index + 1];
          if (begin === 0n || end < begin) continue;
          const start = Number(begin) / 1e6;
          const finish = Number(end) / 1e6;
          passes.push([name, Math.max(0, finish - Math.max(start, last))]);
          sum += finish - start;
          first = Math.min(first, start);
          last = Math.max(last, finish);
        }
      }
      timing.used = 0;
      timing.resolved = 0;
      timing.passes = [];
    }
    return passes.length ? { gpuMs: last - first, gpuSumMs: sum, passes } : null;
  };
  const createEncoderFor = (device) => GPUDevice.prototype.createCommandEncoder.call(device);

  const fnv = (text) => {
    let hash = 0x811c9dc5;
    for (let index = 0; index < text.length; index++) {
      hash ^= text.charCodeAt(index);
      hash = Math.imul(hash, 0x01000193);
    }
    return (hash >>> 0).toString(16).padStart(8, "0");
  };
  /** What must match between builds at a probe frame. */
  const sceneOf = (extras) => {
    const stats = extras?.stats ?? {};
    const tanks = extras?.snapshot?.tanks ?? [];
    return {
      snapshot: extras?.snapshot ? fnv(JSON.stringify(extras.snapshot)) : null,
      tanks: tanks.length,
      alive: tanks.filter((tank) => tank.alive).length,
      drawCalls: stats.drawCalls,
      shadowDrawCalls: stats.shadowDrawCalls,
      reflectionDrawCalls: stats.reflectionDrawCalls,
      occlusionDrawCalls: stats.occlusionDrawCalls,
      triangles: stats.triangles,
      instanceRecords: stats.instanceRecords,
      fragments: stats.fragments,
      latePipelines: stats.latePipelines,
      quality: stats.quality
        ? `${stats.quality.tier} ${stats.quality.scale} ${stats.quality.scene?.join("x")}`
        : null,
    };
  };

  /**
   * Step one held frame at `time`: wait for the GPU, run the page's animation frame
   * callbacks, and wait for the GPU again to read the frame's GPU time. `probe` also asks
   * the shell for the stats and the simulation's snapshot.
   */
  bench.step = async (time, probe) => {
    await bench.idle();
    if (!(await bench.untilRequested())) throw new Error("the shell asked for no frame");
    const shell = window.sloppyShell;
    shell.hold(time);
    const before = shell.state()?.frame ?? 0;
    const answer = probe ? shell.frame(["stats", "snapshot"]) : null;
    gpu.frame = { firstSubmit: null };
    gpu.recording = true;
    const start = now();
    const callbacks = bench.fire(time);
    const cpuMs = now() - start;
    gpu.recording = false;
    await bench.idle();
    const done = now();
    const timestamps = await readTimestamps();
    const state = shell.state() ?? {};
    const parts = state.parts ?? {};
    const row = {
      time,
      callbacks,
      presented: (state.frame ?? 0) - before,
      phase: state.phase,
      error: state.error ?? null,
      cpuMs,
      renderMs: parts.render ?? null,
      engineMs: parts.engine ?? null,
      simMs: parts.sim ?? null,
      overlayMs: parts.overlay ?? null,
      presentMs: parts.present ?? null,
      gpuMs: timestamps?.gpuMs ?? null,
      gpuSumMs: timestamps?.gpuSumMs ?? null,
      // WebGL2 streams its commands as the frame runs: there it is the whole frame's.
      gpuWallMs:
        gpu.frame.firstSubmit !== null
          ? done - gpu.frame.firstSubmit
          : contexts.length > 0
            ? done - start
            : null,
      passes: timestamps?.passes ?? null,
    };
    if (answer) {
      const timeout = new Promise((resolve) => setTimeout(resolve, 10000, null));
      row.scene = sceneOf((await Promise.race([answer, timeout]))?.extras);
    }
    return row;
  };

  /** When frame `frame` of the `--hz` timeline starting at `origin` falls (ms). Every frame
   * but the first is a quarter tick past the simulation's ticks: on them, rounding (which
   * differs with the second `origin` is) would decide whether a frame runs one tick, none
   * or two, and two runs would time slightly different matches. */
  const frameTime = (frame, origin) => origin + frame * (1000 / hz) + (frame > 0 ? 1000 / 240 : 0);

  /** Time `count` frames from frame `first`. */
  bench.run = async ({ first, count, origin, probeLast }) => {
    const rows = [];
    for (let index = 0; index < count; index++) {
      const frame = first + index;
      const time = frameTime(frame, origin);
      const row = await bench.step(time, probeLast && index === count - 1);
      row.frame = frame;
      rows.push(row);
    }
    return rows;
  };

  /** Step `count` untimed frames from frame `first`, on `run`'s timeline: the same frames,
   * drawn too, since smoke, tracks and wrecks build up as they are, with nothing recorded.
   * Each waits for the GPU as a timed one does: WebKit otherwise shows another tick. */
  bench.warm = async ({ first, count, origin }) => {
    const shell = window.sloppyShell;
    for (let frame = first; frame < first + count; frame++) {
      await bench.idle();
      if (!(await bench.untilRequested())) throw new Error("the shell asked for no frame");
      const time = frameTime(frame, origin);
      shell.hold(time);
      bench.fire(time);
    }
    await bench.idle();
  };

  /** Send a hook command now; it runs in the next stepped frame (`settle` awaits it). */
  bench.command = (name, ...args) => {
    bench.commands.push(window.sloppyShell.debug(name, ...args));
  };
  bench.settle = async () => {
    const commands = bench.commands.splice(0);
    return Promise.all(commands);
  };
}

// ------------------------------------------------------------------ driving the pages

const errors = [];

async function launchBrowser() {
  if (settings.browser === "webkit") return webkit.launch({ headless });
  if (settings.browser !== "chrome") throw new Error("--browser chrome|webkit");
  // Unquantized WebGPU timestamps (Chrome rounds them to 100 µs otherwise).
  return launchChrome({ args: ["--enable-webgpu-developer-features"] });
}

/** Open `build` in a context of its own and wait until its arena is ready. */
async function openBuild(browser, build) {
  const context = await browser.newContext({
    viewport: { width: size.width, height: size.height },
    screen: { width: size.width, height: size.height },
    deviceScaleFactor: size.dpr,
    hasTouch: size.touch,
  });
  const prefs = { graphics: settings.graphics, volume: 0, map: settings.map };
  await context.addInitScript(pageInstruments, {
    settingsJson: JSON.stringify(prefs),
    freezeClock: settings.mode === "pixels",
    hz: settings.hz,
  });
  const page = await context.newPage();
  collectErrors(page, errors, { consoleErrors: true, prefix: `${build.label}: ` });
  const query = [
    "automation",
    `seed=${settings.seed}`,
    `map=${settings.map}`,
    ...(EXTRA_MAPS.has(settings.map) ? ["debug"] : []),
    ...(settings.webgl ? ["webgl"] : []),
    ...(settings.query ? [settings.query] : []),
  ];
  const started = Date.now();
  await openAddress(page, `http://127.0.0.1:${build.port}/?${query.join("&")}`);
  await untilState(
    page,
    (state) => {
      const stats = state.extras?.stats;
      return state.ready && stats?.view?.libraryPending === 0 && stats.texturesPending === 0;
    },
    { extras: ["stats"], timeout: READY_TIMEOUT_MS, what: `${build.label}: the arena` },
  );
  const facts = await page.evaluate(() => ({
    isolated: globalThis.crossOriginIsolated,
    adapter: window.__bench.gpu.adapter,
    webgl: window.__bench.contexts.length > 0,
    userAgent: navigator.userAgent,
    now: performance.now(),
  }));
  if (!facts.isolated) console.warn(`${build.label}: the page is not cross-origin isolated`);
  console.log(
    `${build.label}: ready in ${((Date.now() - started) / 1000).toFixed(1)} s on ` +
      (facts.webgl ? "WebGL2" : `WebGPU${facts.adapter?.timestamps ? " with timestamps" : ""}`),
  );
  return { build, context, page, facts };
}

/** Hold every page, start the round at the same held time in each and warm it up. */
async function startRound(pages) {
  // One timeline for all: later than every page's own clock, since the shell's never
  // runs back, and far enough that GO's first frame takes the same capped step everywhere.
  const latest = Math.max(...pages.map(({ facts }) => facts.now));
  const origin = Math.ceil((latest + 60_000) / 1000) * 1000;
  for (const { page } of pages) await page.evaluate(() => window.__bench.hold());
  for (const { build, page } of pages) {
    await page.evaluate(
      async ({ origin, off, camera, zoom, soak, autoplay }) => {
        const bench = window.__bench;
        // Frame 0 takes the switches and GO, frame 1 (the round's first) autoplay and the
        // camera, frame 2 a soak. The page's own `?autoplay` would start the round as soon
        // as the arena is ready, unheld.
        if (off) bench.command("off", off);
        bench.command("start");
        await bench.run({ first: 0, count: 1, origin });
        await bench.settle();
        if (autoplay) bench.command("autoplay", true);
        if (camera === "overview") bench.command("overview", true);
        if (zoom !== null) bench.command("zoom", zoom);
        await bench.run({ first: 1, count: 1, origin });
        await bench.settle();
        if (soak > 0) bench.command("soak", soak);
        await bench.run({ first: 2, count: 1, origin });
        await bench.settle();
      },
      {
        origin,
        off: build.off,
        camera: settings.camera,
        zoom: settings.zoom,
        soak: settings.soak,
        autoplay: settings.autoplay,
      },
    );
  }
  // The warm-up, every page at once: nothing is timed yet, and the held clock gives each
  // page the same frames however long they take.
  const warmUp = { first: 3, count: settings.warm, origin };
  await Promise.all(
    pages.map(({ page }) => page.evaluate((args) => window.__bench.warm(args), warmUp)),
  );
  return { origin, first: 3 + settings.warm };
}

/**
 * The measured blocks: every page runs each block's frames, in an order that rotates. Each
 * pass starts the rotation on another page: a costly moment, such as a kill, falls in the same
 * blocks every pass, and one order would always measure a build at the same place in line.
 */
async function measure(pages, { origin, first }, pass) {
  const shift = pass * Math.max(1, Math.floor(pages.length / settings.passes));
  const rows = pages.map(() => []);
  for (let block = 0; block < settings.blocks; block++) {
    const start = first + block * settings.blockFrames;
    for (let turn = 0; turn < pages.length; turn++) {
      const index = (turn + block + shift) % pages.length;
      const blockRows = await pages[index].page.evaluate((args) => window.__bench.run(args), {
        first: start,
        count: settings.blockFrames,
        origin,
        probeLast: true,
      });
      for (const row of blockRows) row.block = block;
      rows[index].push(...blockRows);
    }
    process.stdout.write(`\r  block ${block + 1}/${settings.blocks}`);
  }
  process.stdout.write("\n");
  return rows;
}

// ------------------------------------------------------------------ statistics

const mean = (values) => values.reduce((sum, value) => sum + value, 0) / values.length;
const quantile = (sorted, q) => sorted[Math.min(sorted.length - 1, Math.floor(sorted.length * q))];
function spread(values) {
  if (values.length < 2) return { mean: values[0] ?? null, sd: null, se: null };
  const average = mean(values);
  const variance =
    values.reduce((sum, value) => sum + (value - average) ** 2, 0) / (values.length - 1);
  return { mean: average, sd: Math.sqrt(variance), se: Math.sqrt(variance / values.length) };
}
const usable = (row, metric) =>
  typeof row[metric] === "number" && !(row.scene && PROBE_SKEWED.has(metric));

/** A build's frames for `metric`: n, mean, median, p95, max and the outliers kept in them. */
function describe(rows, metric) {
  const kept = rows.filter((row) => usable(row, metric));
  if (kept.length === 0) return null;
  const sorted = kept.map((row) => row[metric]).sort((a, b) => a - b);
  const median = quantile(sorted, 0.5);
  const outliers = kept
    .filter((row) => row[metric] > OUTLIER_FACTOR * median)
    .sort((a, b) => b[metric] - a[metric])
    .map((row) => ({ frame: row.frame, ms: row[metric] }));
  return {
    n: kept.length,
    mean: mean(sorted),
    median,
    p95: quantile(sorted, 0.95),
    max: sorted.at(-1),
    outliers: outliers.length,
    worst: outliers.slice(0, 5),
  };
}

/** Frame n of `rows` minus frame n of `base` for `metric`, averaged per block. */
function paired(base, rows, metric) {
  // Pooled passes repeat frame numbers; their blocks are named apart.
  const key = (row) => `${row.block}/${row.frame}`;
  const byFrame = new Map(base.map((row) => [key(row), row]));
  const blocks = new Map();
  for (const row of rows) {
    const other = byFrame.get(key(row));
    if (!other || !usable(row, metric) || !usable(other, metric)) continue;
    const list = blocks.get(row.block) ?? [];
    list.push(row[metric] - other[metric]);
    blocks.set(row.block, list);
  }
  return [...blocks.values()];
}

/**
 * The mean paired difference ± two standard errors over blocks (each block's mean), and
 * beside it the same over each block's median difference, which a few slow frames in
 * one build move less (the means keep them, as the outlier counts disclose).
 */
function summarizeDifference(blocks, baseMean) {
  if (blocks.length === 0) return null;
  const { mean: diff, se } = spread(blocks.map(mean));
  const medians = spread(
    blocks.map((values) =>
      quantile(
        [...values].sort((a, b) => a - b),
        0.5,
      ),
    ),
  );
  return {
    diff,
    twoSe: se === null ? null : 2 * se,
    percent: baseMean ? (100 * diff) / baseMean : null,
    blocks: blocks.length,
    clear: se !== null && Math.abs(diff) > 2 * se,
    medianDiff: medians.mean,
    medianTwoSe: medians.se === null ? null : 2 * medians.se,
  };
}

/** Each pass's GPU time per named pass, mean ms per frame, the same name counted apart. */
function passTable(rows) {
  const totals = new Map();
  let frames = 0;
  for (const row of rows) {
    if (!row.passes) continue;
    frames += 1;
    const seen = new Map();
    for (const [name, ms] of row.passes) {
      const count = (seen.get(name) ?? 0) + 1;
      seen.set(name, count);
      const key = count > 1 ? `${name} #${count}` : name;
      totals.set(key, (totals.get(key) ?? 0) + ms);
    }
  }
  return Object.fromEntries([...totals].map(([key, ms]) => [key, ms / frames]));
}

/** Probe frames whose scene differs from the baseline's. */
function sceneMismatches(base, rows) {
  const byFrame = new Map(base.filter((row) => row.scene).map((row) => [row.frame, row.scene]));
  const mismatches = [];
  for (const row of rows) {
    const expected = byFrame.get(row.frame);
    if (!row.scene || !expected) continue;
    for (const [field, value] of Object.entries(expected)) {
      if (row.scene[field] !== value) {
        mismatches.push({ frame: row.frame, field, base: value, build: row.scene[field] });
      }
    }
  }
  return mismatches;
}

/** Frames that did not step cleanly: no frame presented, or a renderer error. */
function badFrames(rows) {
  return rows
    .filter((row) => row.presented !== 1 || row.error || row.callbacks !== 1)
    .map(({ frame, presented, callbacks, error }) => ({ frame, presented, callbacks, error }));
}

function analyze(passes) {
  const [baseline] = builds;
  const report = { builds: {}, differences: {}, passes: [] };
  const pooled = builds.map(() => []);
  passes.forEach((pass, passIndex) => {
    const passReport = { order: pass.order, builds: {}, differences: {} };
    pass.rows.forEach((rows, index) => {
      // Blocks of later passes count apart in the pooled analysis.
      pooled[index].push(...rows.map((row) => ({ ...row, block: `${passIndex}:${row.block}` })));
      passReport.builds[builds[index].label] = Object.fromEntries(
        METRICS.map((metric) => [metric, describe(rows, metric)]).filter(([, value]) => value),
      );
    });
    for (let index = 1; index < builds.length; index++) {
      passReport.differences[builds[index].label] = Object.fromEntries(
        METRICS.map((metric) => {
          const baseMean = passReport.builds[baseline.label][metric]?.mean;
          return [
            metric,
            summarizeDifference(paired(pass.rows[0], pass.rows[index], metric), baseMean),
          ];
        }).filter(([, value]) => value),
      );
    }
    report.passes.push(passReport);
  });
  pooled.forEach((rows, index) => {
    const build = builds[index];
    report.builds[build.label] = {
      dir: build.dir,
      off: build.off,
      metrics: Object.fromEntries(
        METRICS.map((metric) => [metric, describe(rows, metric)]).filter(([, value]) => value),
      ),
      gpuPasses: passTable(rows),
      badFrames: badFrames(rows),
    };
  });
  for (let index = 1; index < builds.length; index++) {
    const label = builds[index].label;
    const differences = Object.fromEntries(
      METRICS.map((metric) => {
        const baseMean = report.builds[baseline.label].metrics[metric]?.mean;
        return [metric, summarizeDifference(paired(pooled[0], pooled[index], metric), baseMean)];
      }).filter(([, value]) => value),
    );
    // Per GPU pass, paired the same way (frames where both builds drew that pass).
    const passDiffs = {};
    const keys = new Set([
      ...Object.keys(report.builds[baseline.label].gpuPasses),
      ...Object.keys(report.builds[label].gpuPasses),
    ]);
    // A pass a frame did not draw (the fixed-scenery shadow's rebuild) took 0 ms there.
    const passRows = (rows) =>
      rows.map((row) => {
        const named = { frame: row.frame, block: row.block };
        if (row.passes) for (const key of keys) named[key] = 0;
        const seen = new Map();
        for (const [name, ms] of row.passes ?? []) {
          const count = (seen.get(name) ?? 0) + 1;
          seen.set(name, count);
          named[count > 1 ? `${name} #${count}` : name] = ms;
        }
        return named;
      });
    const baseRows = passRows(pooled[0]);
    const candRows = passRows(pooled[index]);
    for (const key of keys) {
      passDiffs[key] = summarizeDifference(
        paired(baseRows, candRows, key),
        report.builds[baseline.label].gpuPasses[key],
      );
    }
    report.differences[label] = {
      metrics: differences,
      gpuPasses: passDiffs,
      sceneMismatches: passes.flatMap((pass, passIndex) =>
        sceneMismatches(pass.rows[0], pass.rows[index]).map((entry) => ({
          pass: passIndex,
          ...entry,
        })),
      ),
    };
  }
  return report;
}

// ------------------------------------------------------------------ pixels

/** Capture `frames` (after the warm-up) from every page and compare each with the first. */
async function capturePixels(pages, { origin, first }) {
  const dir = outFile.replace(/\.json$/, "");
  mkdirSync(dir, { recursive: true });
  const results = [];
  let next = first;
  for (const offset of [...settings.pixelFrames].sort((a, b) => a - b)) {
    const target = first + offset;
    const captures = [];
    for (const { build, page } of pages) {
      if (target > next) {
        await page.evaluate((args) => window.__bench.run(args), {
          first: next,
          count: target - next,
          origin,
        });
      }
      const [row] = await page.evaluate((args) => window.__bench.run(args), {
        first: target,
        count: 1,
        origin,
        probeLast: true,
      });
      // Let the compositor show the held frame, then capture the page at device pixels.
      await page.evaluate(() => window.__bench.realFrames(3));
      const png = await page.screenshot({ type: "png" });
      const file = path.join(dir, `${build.label}-f${target}.png`);
      writeFileSync(file, png);
      captures.push({ build, png, file, scene: row.scene });
    }
    next = target + 1;
    const [base, ...others] = captures;
    const baseImage = await pixelsOf(base.png);
    for (const other of others) {
      const image = await pixelsOf(other.png);
      const diffFile = path.join(
        dir,
        `diff-${other.build.label}-vs-${base.build.label}-f${target}.png`,
      );
      const comparison = comparePixels(baseImage, image, diffFile);
      results.push({
        frame: target,
        base: base.file,
        build: other.build.label,
        file: other.file,
        diff: comparison.differing ? diffFile : null,
        sceneMatches: JSON.stringify(base.scene) === JSON.stringify(other.scene),
        ...comparison,
      });
    }
  }
  return results;
}

async function pixelsOf(png) {
  const image = await loadImage(png);
  const canvas = createCanvas(image.width, image.height);
  const context = canvas.getContext("2d");
  context.drawImage(image, 0, 0);
  return context.getImageData(0, 0, image.width, image.height);
}

/** Count pixels whose RGBA differs and the largest channel difference; draw the
 * differences in red over a dimmed copy of the baseline when there are any. */
function comparePixels(base, other, diffFile) {
  const masked = (index) => {
    const x = (index % base.width) / size.dpr;
    const y = Math.floor(index / base.width) / size.dpr;
    return settings.masks.some(
      ([left, top, width, height]) => x >= left && x < left + width && y >= top && y < top + height,
    );
  };
  if (base.width !== other.width || base.height !== other.height) {
    return { differing: -1, maxDelta: -1, note: "the captures differ in size" };
  }
  const canvas = createCanvas(base.width, base.height);
  const context = canvas.getContext("2d");
  const out = context.createImageData(base.width, base.height);
  let differing = 0;
  let maxDelta = 0;
  // The differing pixels' bounding box, device pixels: [left, top, right, bottom].
  const box = [Infinity, Infinity, -1, -1];
  for (let offset = 0; offset < base.data.length; offset += 4) {
    if (settings.masks.length && masked(offset / 4)) {
      out.data.set([0, 0, 96, 255], offset);
      continue;
    }
    let delta = 0;
    for (let channel = 0; channel < 4; channel++) {
      delta = Math.max(delta, Math.abs(base.data[offset + channel] - other.data[offset + channel]));
    }
    const grey = (base.data[offset] + base.data[offset + 1] + base.data[offset + 2]) / 12;
    if (delta > 0) {
      differing += 1;
      maxDelta = Math.max(maxDelta, delta);
      const x = (offset / 4) % base.width;
      const y = Math.floor(offset / 4 / base.width);
      box[0] = Math.min(box[0], x);
      box[1] = Math.min(box[1], y);
      box[2] = Math.max(box[2], x);
      box[3] = Math.max(box[3], y);
      out.data.set([Math.min(255, 64 + delta * 8), 0, 0, 255], offset);
    } else {
      out.data.set([grey, grey, grey, 255], offset);
    }
  }
  if (differing > 0) {
    context.putImageData(out, 0, 0);
    writeFileSync(diffFile, canvas.toBuffer("image/png"));
  }
  return {
    differing,
    maxDelta,
    pixels: base.width * base.height,
    box: differing > 0 ? box : null,
  };
}

// ------------------------------------------------------------------ the report

const fixed = (value, digits = 3) => (typeof value === "number" ? value.toFixed(digits) : "-");

function printSummary(report) {
  const [baseline, ...others] = builds;
  for (const build of others) {
    const differences = report.differences[build.label];
    console.log(`\n${build.label} − ${baseline.label} (mean paired difference ± 2 SE over blocks)`);
    console.log(
      "metric        base ms   build ms   diff ms      ± 2SE    diff %   median diff ± 2SE  blocks  n",
    );
    for (const metric of METRICS) {
      const difference = differences.metrics[metric];
      const base = report.builds[baseline.label].metrics[metric];
      const other = report.builds[build.label].metrics[metric];
      if (!difference || !base || !other) continue;
      const flag = difference.clear ? "  *" : "";
      console.log(
        `${metric.padEnd(12)} ${fixed(base.mean).padStart(8)} ${fixed(other.mean).padStart(10)}` +
          ` ${fixed(difference.diff).padStart(9)} ${fixed(difference.twoSe).padStart(10)}` +
          ` ${fixed(difference.percent, 1).padStart(8)}%` +
          ` ${fixed(difference.medianDiff).padStart(8)} ${fixed(difference.medianTwoSe).padStart(9)}` +
          ` ${String(difference.blocks).padStart(7)}` +
          `  ${other.n}${flag}`,
      );
    }
    report.passes.forEach((pass, index) => {
      const cells = ["gpuMs", "cpuMs", "renderMs"].map((metric) => {
        const difference = pass.differences[build.label][metric];
        return difference
          ? `${metric} ${fixed(difference.diff)} ± ${fixed(difference.twoSe)}`
          : null;
      });
      console.log(
        `  pass ${index + 1} (${pass.order.join(", ")} created): ${cells.filter(Boolean).join("; ")}`,
      );
    });
    const passes = Object.entries(differences.gpuPasses)
      .filter(([, value]) => value)
      .sort(([, a], [, b]) => Math.abs(b.diff) - Math.abs(a.diff))
      .slice(0, 8);
    if (passes.length) {
      console.log("  GPU passes with the largest differences:");
      for (const [key, value] of passes) {
        const base = report.builds[baseline.label].gpuPasses[key];
        console.log(
          `    ${key.padEnd(40)} base ${fixed(base)}  diff ${fixed(value.diff)} ± ${fixed(value.twoSe)}${value.clear ? "  *" : ""}`,
        );
      }
    }
    if (differences.sceneMismatches.length) {
      const fields = [...new Set(differences.sceneMismatches.map((entry) => entry.field))];
      console.warn(
        `  WARNING: the scenes differ from ${baseline.label}'s at ${differences.sceneMismatches.length}` +
          ` probe(s) (${fields.join(", ")}); a timing difference may be a different scene`,
      );
    }
  }
  for (const build of builds) {
    const { badFrames: bad, metrics } = report.builds[build.label];
    if (bad.length)
      console.warn(`WARNING: ${build.label}: ${bad.length} frame(s) did not step cleanly`);
    const outliers = ["gpuMs", "cpuMs", "renderMs"]
      .map((metric) => metrics[metric] && `${metric} ${metrics[metric].outliers}`)
      .filter(Boolean);
    console.log(
      `${build.label}: outliers over ${OUTLIER_FACTOR}x the median: ${outliers.join(", ")}`,
    );
  }
  console.log("* the difference exceeds two standard errors");
}

// ------------------------------------------------------------------ main

// Timing shares the machine with nothing else that takes the lock; pixels do not mind.
const releaseMachine =
  settings.mode === "time"
    ? await takeMachineToMeasure(`paired-render-benchmark ${settings.map} ${settings.canvas}`)
    : () => {};
const servers = await Promise.all(builds.map((build) => serve(build.dir, build.port)));
const browser = await launchBrowser();
const environment = {
  browser: `${settings.browser} ${browser.version()}`,
  headless,
  loadavgStart: loadavg(),
  started: new Date().toISOString(),
};
console.log(
  `paired-render-benchmark: ${builds.map((build) => build.label).join(" vs ")} on ${settings.map}` +
    ` seed ${settings.seed}, ${settings.canvas} canvas, ${settings.camera} camera, Graphics ${settings.graphics},` +
    ` ${environment.browser}${settings.webgl ? " (WebGL2)" : ""}; load ${environment.loadavgStart.map((value) => value.toFixed(1)).join(" ")}`,
);
const passes = [];
let pixelResults = null;
try {
  for (let pass = 0; pass < settings.passes; pass++) {
    // The second pass creates the pages in reverse order.
    const order = pass % 2 ? [...builds].reverse() : builds;
    console.log(`pass ${pass + 1}: creating ${order.map((build) => build.label).join(", ")}`);
    const opened = [];
    for (const build of order) opened.push(await openBuild(browser, build));
    const pages = builds.map((build) => opened.find((entry) => entry.build === build));
    environment.facts ??= Object.fromEntries(pages.map(({ build, facts }) => [build.label, facts]));
    const timeline = await startRound(pages);
    if (settings.mode === "pixels") {
      pixelResults = await capturePixels(pages, timeline);
    } else {
      passes.push({
        order: order.map((build) => build.label),
        rows: await measure(pages, timeline, pass),
      });
    }
    for (const { context } of pages) await context.close();
  }
} finally {
  await browser.close();
  for (const server of servers) server.close();
  releaseMachine();
}
environment.loadavgEnd = loadavg();

const report = { settings, environment, errors };
if (pixelResults) {
  report.pixels = pixelResults;
  for (const result of pixelResults) {
    const where = result.box ? ` in [${result.box.join(", ")}]` : "";
    const verdict =
      result.differing === 0
        ? "identical"
        : `${result.differing} of ${result.pixels} pixels differ${where}, max channel delta ${result.maxDelta}`;
    console.log(
      `frame ${result.frame}: ${result.build}: ${verdict}${result.sceneMatches ? "" : " (WARNING: the scenes differ)"}` +
        (result.diff ? ` -> ${result.diff}` : ""),
    );
  }
} else {
  Object.assign(report, analyze(passes), { raw: passes });
  printSummary(report);
}
if (errors.length) console.warn(`page errors:\n  ${errors.join("\n  ")}`);
writeFileSync(outFile, JSON.stringify(report, null, 1));
console.log(`report: ${outFile}`);
