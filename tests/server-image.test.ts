import { test } from "bun:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { serverBuild } from "../scripts/content-version.mjs";
import { releaseVersion } from "../scripts/release-version.mjs";
import { SERVER_IMAGE } from "../scripts/servers.mjs";

const script = fileURLToPath(new URL("../scripts/build-server-image.mjs", import.meta.url));

/** Runs build-server-image.mjs against a fake registry that holds `published`, with fake
 * `docker` and `bun` (the binary's Cargo build) first on the PATH, and returns the docker
 * commands it ran, each split into its arguments. */
function buildImage(args: string[], published: Record<string, string>) {
  const bin = mkdtempSync(join(tmpdir(), "sloppy-server-image-"));
  try {
    const log = join(bin, "docker.log");
    writeFileSync(
      join(bin, "docker"),
      [
        "#!/bin/sh",
        `echo "$*" >>"${log}"`,
        'if [ "$1 $2 $3" = "buildx imagetools inspect" ]; then',
        '  case "$4" in',
        ...Object.entries(published).map(
          ([ref, release]) =>
            `    "${ref}") echo '{"config":{"Labels":{"me.fridman.sloppy-tanks.release":"${release}"}}}';;`,
        ),
        "    *) exit 1;;",
        "  esac",
        'elif [ "$1" = build ]; then',
        `  case "$*" in *" -") cat >"${join(bin, "Dockerfile")}";; esac`,
        "fi",
      ].join("\n"),
      { mode: 0o755 },
    );
    writeFileSync(join(bin, "bun"), "#!/bin/sh\n", { mode: 0o755 });
    const result = spawnSync(process.execPath, [script, ...args], {
      encoding: "utf8",
      // CI's step output must not receive this run's image.
      env: { ...process.env, PATH: `${bin}:${process.env.PATH}`, GITHUB_OUTPUT: "" },
    });
    assert.equal(result.status, 0, result.stderr);
    const commands = readFileSync(log, "utf8")
      .trim()
      .split("\n")
      .map((line) => line.split(" "));
    const restamped = commands.some((command) => command[0] === "build" && command.at(-1) === "-");
    return { commands, dockerfile: restamped ? readFileSync(join(bin, "Dockerfile"), "utf8") : "" };
  } finally {
    rmSync(bin, { recursive: true, force: true });
  }
}

const tags = (command: string[]) =>
  command.flatMap((arg, index) => (command[index - 1] === "--tag" ? [arg] : []));
const devPublish = ["--registry", SERVER_IMAGE, "--push", "--dev"];

test("a dev publish tags its build dev-<build>, never the bare build CI takes", async () => {
  const build = await serverBuild();
  const { commands } = buildImage(devPublish, {});
  const pushes = commands.filter((command) => command[0] === "build");
  assert.equal(pushes.length, 1);
  assert.deepEqual(tags(pushes[0]), [`${SERVER_IMAGE}:dev-${build}`]);
});

test("a dev publish of a server build CI pushed pushes nothing of its own", async () => {
  const build = await serverBuild();
  const { commands } = buildImage(devPublish, {
    [`${SERVER_IMAGE}:${build}`]: releaseVersion("381"),
  });
  assert.ok(!commands.some((command) => command[0] === "build"));
  assert.ok(!commands.some((command) => command.includes("create")));
});

test("CI builds its own image rather than adopting a dev publish of the build", async () => {
  const build = await serverBuild();
  const { commands } = buildImage(["--registry", SERVER_IMAGE, "--push", "--tag", "main"], {
    [`${SERVER_IMAGE}:dev-${build}`]: releaseVersion(),
  });
  const pushes = commands.filter((command) => command[0] === "build");
  assert.equal(pushes.length, 1);
  assert.deepEqual(tags(pushes[0]), [`${SERVER_IMAGE}:${build}`, `${SERVER_IMAGE}:main`]);
});

const mainPublish = [
  "--registry",
  SERVER_IMAGE,
  "--push",
  "--build-number",
  "382",
  "--tag",
  "main",
  "--tag",
  "sha-123456789abc",
];

test("main stamps the release on the same server layer for both production and TestFlight", async () => {
  const image = `${SERVER_IMAGE}:${await serverBuild()}`;
  for (const old of ["1.9.0.380", releaseVersion()]) {
    const { commands, dockerfile } = buildImage(mainPublish, { [image]: old });
    assert.ok(dockerfile.startsWith(`FROM ${image}\n`), old);
    assert.ok(dockerfile.includes(`me.fridman.sloppy-tanks.release=${releaseVersion("382")}`));
    assert.ok(dockerfile.includes(`SLOPPY_RELEASE=${releaseVersion("382")}`));
    assert.deepEqual(tags(commands.find(([cmd]) => cmd === "build")!), [
      image,
      `${SERVER_IMAGE}:main`,
      `${SERVER_IMAGE}:sha-123456789abc`,
    ]);
  }
});

test("later CI builds on the same release only retag the numbered image", async () => {
  const image = `${SERVER_IMAGE}:${await serverBuild()}`;
  const { commands } = buildImage(mainPublish, { [image]: releaseVersion("381") });
  assert.ok(!commands.some(([cmd]) => cmd === "build"));
  assert.ok(commands.some((command) => command.includes("create") && command.at(-1) === image));
});

test("a dev release bump reuses the CI binary but updates only the dev tag", async () => {
  const build = await serverBuild();
  const image = `${SERVER_IMAGE}:${build}`;
  const { commands, dockerfile } = buildImage(devPublish, { [image]: "1.9.0.380" });
  assert.ok(dockerfile.startsWith(`FROM ${image}\n`));
  assert.ok(dockerfile.includes(`SLOPPY_RELEASE=${releaseVersion()}`));
  assert.deepEqual(tags(commands.find(([cmd]) => cmd === "build")!), [
    `${SERVER_IMAGE}:dev-${build}`,
  ]);
});

test("dev reuses its own matching release while CI still has the old one", async () => {
  const build = await serverBuild();
  const { commands } = buildImage(devPublish, {
    [`${SERVER_IMAGE}:${build}`]: "1.9.0.380",
    [`${SERVER_IMAGE}:dev-${build}`]: releaseVersion(),
  });
  assert.equal(commands.length, 2);
  assert.ok(commands.every((command) => command.includes("inspect")));
});

test("a release bump on a pull request leaves the published build tag alone", async () => {
  const image = `${SERVER_IMAGE}:${await serverBuild()}`;
  const { commands } = buildImage(["--registry", SERVER_IMAGE, "--push", "--tag", "pr-12"], {
    [image]: "1.9.0.380",
  });
  assert.ok(!commands.some(([cmd]) => cmd === "build"));
  assert.deepEqual(tags(commands.find((command) => command.includes("create"))!), [
    `${SERVER_IMAGE}:pr-12`,
  ]);
});
