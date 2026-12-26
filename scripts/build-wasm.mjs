// Build the Wasm the pages load: release builds and their wasm-bindgen glue in the
// ignored `src/generated/`. Vite does not compile Rust: rerun this after Rust or WGSL
// edits.
//
// By default it builds the game page: the desktop app's egui shell (`crates/desktop`,
// its `sloppy-tanks` binary) for wasm32, into `src/generated/shell/`, which `index.html`
// imports; the glue finds its binary beside itself, and Vite bundles that as an asset.
// The page loads a second build where the browser gives no WebGPU adapter (`?webgl`
// forces it): the shell's `webgl` feature, into `src/generated/shell-webgl/`, in its own
// target directory (`target/webgl`) since both binaries share a name. Building it doubles
// the compile work of an edit, so by default it is built only while its glue is
// missing (Vite resolves the page's import of it); `--webgl` builds it alone, for trying
// `?webgl` after an edit.
// `--engine` builds the `sloppy-web` engine alone instead, into `src/generated/engine/`:
// the game preview (`tools/game-preview.html`), the `tests/*.browser.html` fixtures and
// the Node multiplayer checks' `WireView` (`scripts/wire-view.mjs`) use it. `--all`
// builds both, as `bun run build` does for the type check, all of them at once: Cargo locks
// a target directory while it builds in it, so the engine has its own (`target/engine`)
// beside the two shells'. Most of each build is one thread (a single code unit per crate,
// then fat LTO), so together they take little longer than the slowest alone. `--labs` builds the engine
// with the development labs (`RenderLab`, `EffectsLab`, the `labs` feature of
// `sloppy-web`) into `src/generated/engine-labs/`, so a lab build never replaces the
// engine the fixtures load.
//
// `--fast` builds any of these with the `wasm-fast` Cargo profile instead of release:
// minutes faster after an edit, but larger and slower, so it is for checking how a change
// looks, never for timing, measuring or deploying (Cargo.toml says more).
//
// Every build names its graphics backend (`webgpu` or `webgl`): none is a crate default.
// The shell lists the servers of `SLOPPY_SERVER_ENVIRONMENT` (production unless set;
// `build:dev` sets `dev`) from `SLOPPY_DIRECTORY_URL`, both read when it compiles.
//
// Cargo runs from the repository root so `.cargo/config.toml` (SIMD) applies.
// Setup: rustup's wasm32-unknown-unknown target and `wasm-bindgen-cli` 0.2.130,
// matching the `wasm-bindgen` crate pin.
//
// Like the server build, the Wasm is stamped with the content version clients and the
// server must share (`SLOPPY_CONTENT_VERSION`): multiplayer joins send it. The shell's
// content version also goes to `src/generated/shell/content-version` for the page's
// `/health` (`scripts/page-health.ts`). The page's geometry cache keys its files by
// `SLOPPY_GEOMETRY_VERSION` (`geometryVersion`), which changes only with the models.
// Nothing here names the release or the commit, unlike the desktop app's build: the page
// names them for Battle Setup's build line (`page-health.ts`), so a release that changes
// none of the shell's code builds the same bytes, which Vite names by their hash, and
// returning players keep the binary they have.
import { spawn } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { writeFile } from "node:fs/promises";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { contentVersion, geometryVersion, shaderTablesKey } from "./content-version.mjs";

const root = fileURLToPath(new URL("..", import.meta.url));
const version = await contentVersion();

const SHELL = {
  package: "sloppy-desktop",
  binary: "sloppy-tanks",
  features: ["--features", "webgpu"],
  dir: "src/generated/shell",
  outName: "sloppy-tanks",
};
const SHELL_WEBGL = {
  package: "sloppy-desktop",
  binary: "sloppy-tanks",
  features: ["--features", "webgl"],
  targetDir: "target/webgl",
  dir: "src/generated/shell-webgl",
  outName: "sloppy-tanks-webgl",
};
const ENGINE = {
  package: "sloppy-web",
  binary: "sloppy_web",
  features: ["--features", "webgpu,js-api"],
  targetDir: "target/engine",
  dir: "src/generated/engine",
  outName: "engine",
};
const LABS = {
  package: "sloppy-web",
  binary: "sloppy_web",
  features: ["--features", "webgpu,labs"],
  targetDir: "target/engine",
  dir: "src/generated/engine-labs",
  outName: "engine",
};

const fast = process.argv.includes("--fast");
const profile = fast ? "wasm-fast" : "release";
// `lto = false` still runs a crate-local ThinLTO pass over the profile's 256 code units;
// "off" skips it: a sloppy-core edit rebuilt in 14.5 s and 54 CPU-s instead of 18 s and
// 80, for a smaller binary. It is set here, not in Cargo.toml, whose profiles key the
// server build and the page's geometry cache: an edit there would restart production's
// servers and drop every player's cached models. Incremental compilation, which release
// and so `wasm-fast` leave off, took a one-line sloppy-core edit from 11.7 s to 4.0 s
// (`.kache.toml` keeps Kache from stripping it).
const profileSettings = fast
  ? { CARGO_PROFILE_WASM_FAST_LTO: "off", CARGO_PROFILE_WASM_FAST_INCREMENTAL: "true" }
  : {};

const stamps = {
  SLOPPY_CONTENT_VERSION: version,
  SLOPPY_GEOMETRY_VERSION: await geometryVersion(profile),
};

/** Run `command` from the repository root; rejects unless it succeeds. */
function run(command, args) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, {
      cwd: root,
      stdio: "inherit",
      env: { ...process.env, ...profileSettings, ...stamps },
    });
    child.on("error", (error) =>
      reject(
        new Error(
          `${command}: ${error.message}. Install Rust with the wasm32-unknown-unknown target and wasm-bindgen-cli 0.2.130.`,
        ),
      ),
    );
    child.on("exit", (status) =>
      status === 0 ? resolve() : reject(new Error(`${command} exited with ${status}`)),
    );
  });
}

/** Build `package` with `features` in `targetDir`, then write the glue of its `binary`
 * as `outName` in `dir`. */
async function build({ package: name, binary, features, targetDir = "target", dir, outName }) {
  await run("cargo", [
    "build",
    "--locked",
    "--profile",
    profile,
    "--target",
    "wasm32-unknown-unknown",
    "--target-dir",
    targetDir,
    "-p",
    name,
    ...features,
  ]);
  await run("wasm-bindgen", [
    `${targetDir}/wasm32-unknown-unknown/${profile}/${binary}.wasm`,
    "--target",
    "web",
    "--out-dir",
    dir,
    "--out-name",
    outName,
  ]);
}

const webglGlue = existsSync(
  fileURLToPath(new URL(`../${SHELL_WEBGL.dir}/${SHELL_WEBGL.outName}.js`, import.meta.url)),
);
const builds = process.argv.includes("--labs")
  ? [LABS]
  : process.argv.includes("--engine")
    ? [ENGINE]
    : process.argv.includes("--webgl")
      ? [SHELL_WEBGL]
      : process.argv.includes("--all")
        ? [SHELL, SHELL_WEBGL, ENGINE]
        : webglGlue
          ? [SHELL]
          : [SHELL, SHELL_WEBGL];
// Shader tables ------------------------------------------------------------------------
// The page's shell draws shader variants the build generated rather than assembling them
// (crates/render/src/shader/tables.rs): beside its build, the native `shader-tables`
// generator writes every variant either backend can ask for into `src/generated/shaders/`,
// which index.html fetches beside the binary. It writes only the tables of the backends
// this run builds, so another backend's binary keeps the tables it was built with. It is
// built and run again only once the tables' inputs change (`shaderTablesKey`): rebuilding
// it after every sloppy-core edit, which it depends on, took 6.5 s of an 18 s fast build.
const SHADER_TABLES = "src/generated/shaders";

async function shaderTables(backends) {
  const at = (path) => resolve(root, path);
  const key = await shaderTablesKey();
  // Each backend's stamp names the inputs its tables were generated from.
  const stamp = (backend) => at(`${SHADER_TABLES}/${backend}.key`);
  const stale = backends.filter(
    (backend) =>
      !existsSync(at(`${SHADER_TABLES}/${backend}.json`)) ||
      !existsSync(stamp(backend)) ||
      readFileSync(stamp(backend), "utf8") !== key,
  );
  if (stale.length === 0) return;
  await run("cargo", ["build", "--locked", "-p", "sloppy-render", "--features", "shader-tables"]);
  const target = process.env.CARGO_TARGET_DIR ?? "target";
  const generator = `${target}/debug/shader-tables${process.platform === "win32" ? ".exe" : ""}`;
  await run(at(generator), [SHADER_TABLES, ...stale]);
  for (const backend of stale) await writeFile(stamp(backend), key);
}
// ---------------------------------------------------------------------------------------

try {
  const backends = [
    ...(builds.includes(SHELL) ? ["webgpu"] : []),
    ...(builds.includes(SHELL_WEBGL) ? ["webgl"] : []),
  ];
  // The binaries read the tables only at run time, so nothing here waits for another.
  // A failure stops the script once every build has ended, not with Cargo still running.
  const results = await Promise.allSettled([
    ...(backends.length > 0 ? [shaderTables(backends)] : []),
    ...builds.map(build),
  ]);
  const failed = results.filter((result) => result.status === "rejected");
  if (failed.length > 0) {
    throw new Error(failed.map((result) => result.reason.message).join("\n"));
  }
} catch (error) {
  console.error(error.message);
  process.exit(1);
}
if (builds.includes(SHELL)) {
  await writeFile(
    fileURLToPath(new URL(`../${SHELL.dir}/content-version`, import.meta.url)),
    version,
  );
}
