import { spawnSync } from "node:child_process";
import { appendFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { contentVersion, serverBuild } from "./content-version.mjs";
import { isNumberedRelease, releaseVersion, sameRelease } from "./release-version.mjs";
import { publishedServerImage, RELEASE_LABEL } from "./servers.mjs";

/** Build the multiplayer server's linux/amd64 Docker image from `Dockerfile`. The binary
 * comes from `scripts/build-server.mjs --vps`, built in the normal Cargo target directory
 * so its compiled dependencies are reused, and the image only copies it in. The image
 * labels carry the same content version and server build the binary stamps.
 *
 * Every image is tagged with its server build. Locally it is
 * `sloppy-tanks-server:<build>` and `:latest`. CI passes
 * `--registry ghcr.io/vladf1/sloppy-tanks-server --push` and moving tags such as
 * `--tag pr-12`; when the registry already holds that build (a change outside the
 * server), it can reuse the binary.
 *
 * `bun scripts/server.mjs publish --dev` passes `--dev` for the dev servers: a
 * developer's build is tagged `dev-<build>` instead, since CI would take an image tagged
 * with the bare build for its own and could promote it to production. A dev publish
 * reuses CI's image of the same server build when there is one, else its own earlier one,
 * and then adds it to dev's deployment file (scripts/promote-server.mjs).
 *
 * Main's builds also pass `--build-number`, the deploy workflow's run number, which
 * completes the release version (`1.1.0.628`, scripts/release-version.mjs) the image
 * records as a label and as `SLOPPY_RELEASE` for `/health`. Main stamps the first
 * numbered image for each server build and package release. Later builds in the
 * same release only retag it so a new CI run alone never restarts a server. */
const repo = fileURLToPath(new URL("..", import.meta.url));
const LOCAL_IMAGE = "sloppy-tanks-server";

function option(name) {
  const values = [];
  process.argv.forEach((arg, index) => {
    if (arg === name) values.push(process.argv[index + 1]);
  });
  return values;
}

function run(command, args, options = {}) {
  const result = spawnSync(command, args, { cwd: repo, stdio: "inherit", ...options });
  if (result.error) console.error(`${command}: ${result.error.message}`);
  return result;
}

function git(...args) {
  return spawnSync("git", args, { cwd: repo, encoding: "utf8" }).stdout.trim();
}

const name = option("--registry")[0] ?? LOCAL_IMAGE;
const release = releaseVersion(option("--build-number")[0]);
const push = process.argv.includes("--push");
const dev = process.argv.includes("--dev");
const version = await contentVersion();
const build = await serverBuild();
const commit = git("rev-parse", "HEAD") + (git("status", "--porcelain") ? "-dirty" : "");
const image = `${name}:${dev ? "dev-" : ""}${build}`;
const extraTags = [...option("--tag"), ...(push ? [] : ["latest"])].map((tag) => `${name}:${tag}`);

const builtAt = new Date().toISOString();

const published = push ? publishedServerImage(name, build, release, dev) : undefined;
// Pull requests can add a PR tag but must leave an existing CI release alone.
const numbered = isNumberedRelease(release);
const stamp =
  published &&
  (numbered || dev) &&
  (!sameRelease(published.release, release) || (numbered && !isNumberedRelease(published.release)));
if (stamp) {
  console.log(`Stamping ${image} with release ${release}`);
  // Only metadata changes: the new image shares the published binary layer.
  const dockerfile = [
    `FROM ${published.ref}`,
    `LABEL org.opencontainers.image.revision=${commit} ${RELEASE_LABEL}=${release}`,
    `ENV SLOPPY_COMMIT=${commit} SLOPPY_BUILT_AT=${builtAt} SLOPPY_RELEASE=${release}`,
  ].join("\n");
  const result = run(
    "docker",
    [
      "build",
      "--platform",
      "linux/amd64",
      "--pull",
      ...[image, ...extraTags].flatMap((tag) => ["--tag", tag]),
      "--push",
      "-",
    ],
    { input: `${dockerfile}\n`, stdio: ["pipe", "inherit", "inherit"] },
  );
  if (result.status !== 0) process.exit(result.status ?? 1);
} else if (published) {
  console.log(`${published.ref} is already published; adding tags only`);
  if (extraTags.length > 0) {
    const tagArgs = extraTags.flatMap((tag) => ["--tag", tag]);
    const result = run("docker", ["buildx", "imagetools", "create", ...tagArgs, published.ref]);
    if (result.status !== 0) process.exit(result.status ?? 1);
  }
} else {
  const binary = run("bun", ["scripts/build-server.mjs", "--vps"]);
  if (binary.status !== 0) process.exit(binary.status ?? 1);
  const result = run("docker", [
    "build",
    "--platform",
    "linux/amd64",
    "--build-arg",
    `SLOPPY_CONTENT_VERSION=${version}`,
    "--build-arg",
    `SLOPPY_SERVER_BUILD=${build}`,
    "--build-arg",
    `GIT_COMMIT=${commit}`,
    "--build-arg",
    `BUILT_AT=${builtAt}`,
    "--build-arg",
    `RELEASE=${release}`,
    ...[image, ...extraTags].flatMap((tag) => ["--tag", tag]),
    ...(push ? ["--push"] : []),
    ".",
  ]);
  if (result.status !== 0) process.exit(result.status ?? 1);
}
// CI reads the image name to promote it after the deploy gate.
if (process.env.GITHUB_OUTPUT) appendFileSync(process.env.GITHUB_OUTPUT, `image=${image}\n`);
if (!published || stamp) {
  console.log(`Built ${image} (release ${release}, content ${version}, commit ${commit})`);
}
