import { test } from "bun:test";
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { deploymentTag } from "../scripts/deployment.mjs";
import { releaseVersion } from "../scripts/release-version.mjs";
import {
  addVersion,
  DIRECTORY_URL,
  KEPT_VERSIONS,
  healthUrl,
  machineAddress,
  option,
  SERVER_IMAGE,
  serverMachine,
} from "../scripts/servers.mjs";

const read = (path: string) => readFileSync(new URL(path, import.meta.url), "utf8");

test("a machine is reached over SSH at its address and checked through its nip.io name", () => {
  const server = serverMachine("dev", "45.63.56.58");
  assert.equal(server.site, "45-63-56-58.nip.io");
  const version = server.versionUrl("abcdef12");
  assert.equal(version, "wss://45-63-56-58.nip.io/dev/v/abcdef12");
  assert.equal(healthUrl(version).href, "https://45-63-56-58.nip.io/dev/v/abcdef12/health");
  assert.equal(healthUrl("ws://127.0.0.1:8787/").href, "http://127.0.0.1:8787/health");
  const old = serverMachine("dev", server.ip, true);
  assert.equal(old.versionUrl("abcdef12"), "wss://45-63-56-58.nip.io/v/abcdef12");
  assert.equal(server.ssh, "root@45.63.56.58");
  assert.throws(() => serverMachine("dev", "45-63-56-58.nip.io"), /Not an IPv4 address/);
});

test("a command line names a machine as --ip ADDRESS or --ip=ADDRESS, never as a bare --ip", () => {
  assert.equal(option(["rollback", "--ip", "1.2.3.4"], "--ip"), "1.2.3.4");
  assert.equal(option(["rollback", "--ip=1.2.3.4", "--dev"], "--ip"), "1.2.3.4");
  assert.equal(option(["rollback", "--dev"], "--ip"), undefined);
  // A flag left without its value would otherwise reach every listed machine.
  assert.throws(() => option(["rollback", "--ip"], "--ip"), /--ip needs a value/);
  assert.throws(() => option(["rollback", "--ip", "--dev"], "--ip"), /--ip needs a value/);
  assert.throws(() => option(["rollback", "--ip="], "--ip"), /--ip needs a value/);
  // Another flag that starts the same is not this one.
  assert.equal(option(["update", "--image-tag", "x"], "--image"), undefined);
});

test("the production build, the traffic bots, the pilots and the startup scripts use one server directory", () => {
  assert.equal(
    read("../.github/workflows/deploy.yml").match(/directory-url: (\S+)/)?.[1],
    DIRECTORY_URL,
  );
  for (const config of ["wrangler.jsonc", "pilots.wrangler.jsonc"]) {
    assert.equal(read(`../bots/${config}`).match(/"DIRECTORY_URL": "([^"]+)"/)?.[1], DIRECTORY_URL);
  }
  assert.equal(
    read("../crates/pilot/src/command_line.rs").match(/DEFAULT_DIRECTORY: &str = "([^"]+)"/)?.[1],
    DIRECTORY_URL,
  );
  for (const name of ["production", "dev", "app-store", "shared"]) {
    assert.equal(
      read(`../deploy/server/cloud-init/${name}.yaml`).match(/DIRECTORY_URL=(\S+)/)?.[1],
      DIRECTORY_URL,
    );
  }
});

test("the shared startup script enables production, dev and App Store together", () => {
  const script = read("../deploy/server/cloud-init/shared.yaml");
  const environments = [...script.matchAll(/^ +SERVER_ENVIRONMENT=(\S+)$/gm)];
  assert.deepEqual(
    environments.map((match) => match[1]),
    ["production", "dev", "app-store"],
  );
});

test("the machines pull the image CI and the dev publish push", () => {
  assert.equal(
    read("../deploy/server/sloppy-tanks-update").match(/^REGISTRY=(\S+)$/m)?.[1],
    SERVER_IMAGE,
  );
  assert.equal(
    read("../.github/workflows/check.yml").match(/SERVER_IMAGE: (\S+)/)?.[1],
    SERVER_IMAGE,
  );
});

test("the machines run the versions the promote script lists, as many as it keeps", () => {
  const updater = read("../deploy/server/sloppy-tanks-update");
  assert.equal(Number(updater.match(/^MAX_VERSIONS=(\d+)$/m)?.[1]), KEPT_VERSIONS);
  // Every environment follows its deployment file, which only the promote script writes.
  assert.ok(updater.includes("follow=$REGISTRY:deployment-$environment"));
  assert.equal(deploymentTag("production"), "deployment-production");
  assert.ok(read("../.github/workflows/deploy.yml").includes("promote-server.mjs production "));
  assert.ok(read("../.github/workflows/desktop.yml").includes("promote-server.mjs app-store "));
  assert.ok(read("../scripts/server.mjs").includes('"scripts/promote-server.mjs", "dev"'));
});

test("a promotion puts the new version first, replaces an older image of it and keeps five", () => {
  const digest = (n: number) => `sha256:${String(n).repeat(64).slice(0, 64)}`;
  const version = (contentVersion: string, n: number) => ({ contentVersion, digest: digest(n) });
  const kept = ["aaaaaaaa", "bbbbbbbb", "cccccccc", "dddddddd", "eeeeeeee"].map(version);
  assert.deepEqual(addVersion(kept, version("ffffffff", 9)), [
    version("ffffffff", 9),
    ...kept.slice(0, 4),
  ]);
  // A server-only change of a kept version moves it to the front with its new image.
  assert.deepEqual(addVersion(kept, version("cccccccc", 7)), [
    version("cccccccc", 7),
    ...kept.filter(({ contentVersion }) => contentVersion !== "cccccccc"),
  ]);
  assert.deepEqual(addVersion([], version("aaaaaaaa", 1)), [version("aaaaaaaa", 1)]);
});

test("a machine is listed once whatever versions it runs", () => {
  assert.equal(machineAddress("wss://45-63-56-58.nip.io", "production"), "45.63.56.58");
  assert.equal(
    machineAddress("wss://45-63-56-58.nip.io/v/2d68366184e7ee8bd34ef6d9", "production"),
    "45.63.56.58",
  );
  for (const role of ["production", "dev", "app-store"]) {
    const url = serverMachine(role, "45.63.56.58").versionUrl("abcdef12");
    assert.equal(machineAddress(url, role), "45.63.56.58");
    assert.throws(() => machineAddress(url, role === "dev" ? "production" : "dev"));
  }
  for (const url of [
    "wss://45-63-56-58.nip.io/dev",
    "wss://45-63-56-58.nip.io/dev/v/abcdef12/health",
    "ws://45-63-56-58.nip.io",
    "wss://example.com",
    "wss://45-63-56-58.nip.io/x",
  ]) {
    assert.throws(() => machineAddress(url, "dev"), /Not a game server address/, url);
  }
});

test("a shared host scopes SSH operations to the selected environment", () => {
  const folder = mkdtempSync(join(tmpdir(), "sloppy-ssh-"));
  try {
    writeFileSync(
      join(folder, "ssh"),
      `#!/bin/bash
case \${@: -1} in
  grep*) echo "$HOST_MODE" ;;
  test*)
    # Exercise the legacy guard with local state and a recording updater.
    cat() {
      case "$1" in
        /var/lib/sloppy-tanks/root) echo abcdef12 ;;
        /var/lib/sloppy-tanks/versions/abcdef12/previous) echo sha256:previous ;;
        *) return 1 ;;
      esac
    }
    sloppy-tanks-update() { echo "updater $*"; }
    eval "\${@: -1}" ;;
  *) echo "\${@: -1}" ;;
esac
`,
      { mode: 0o755 },
    );
    let mode = "scoped";
    const cli = (...args: string[]) =>
      spawnSync(process.execPath, ["scripts/server.mjs", ...args, "--ip", "192.0.2.1"], {
        encoding: "utf8",
        env: { ...process.env, HOST_MODE: mode, PATH: `${folder}:${process.env.PATH}` },
      });
    const timer = cli("auto-update", "off", "--dev");
    assert.equal(timer.status, 0, timer.stderr);
    assert.match(timer.stdout, /disable --now sloppy-tanks-update@dev\.timer/);
    assert.match(timer.stdout, /sloppy-tanks-update dev status/);
    assert.equal(cli("rollback", "--dev").status, 1);
    assert.equal(
      cli("rollback", "--dev", "--content", "abcdef12").stdout.trim(),
      "sloppy-tanks-update dev rollback abcdef12",
    );
    assert.equal(cli("update", "--app-store").stdout.trim(), "sloppy-tanks-update app-store pull");
    assert.equal(cli("stats").stdout.trim(), "sloppy-tanks-update production stats");
    mode = "legacy";
    const wrong = cli("rollback", "--content", "deadbeef");
    assert.equal(wrong.status, 1);
    assert.match(wrong.stderr, /current root version/);
    assert.equal(wrong.stdout, "");
    const rollback = cli("rollback", "--content", "abcdef12");
    assert.equal(rollback.status, 0, rollback.stderr);
    assert.equal(rollback.stdout.trim(), "updater local sha256:previous");
  } finally {
    rmSync(folder, { recursive: true, force: true });
  }
});

test("redeploy check distinguishes unavailable hosts from a content mismatch", () => {
  // Keep the CLI's process.exit, mock build stamps and directory requests in a child.
  const check = (versions: string[]) =>
    spawnSync(
      process.execPath,
      [
        "-e",
        `
    import { mock } from "bun:test";
    mock.module("./scripts/content-version.mjs", () => ({
      protocolVersion: () => 10, contentVersion: () => "aaaaaaaa", serverBuild: () => "bbbbbbbb",
    }));
    globalThis.fetch = async (url) => {
      const query = new URL(url).searchParams;
      const versions = query.get("all") === "1" ? ${JSON.stringify(versions)} : [];
      return Response.json({servers:versions.map(contentVersion => ({contentVersion}))});
    };
    await import("./scripts/check-server-redeployment.mjs");
  `,
      ],
      { encoding: "utf8", env: { ...process.env, SLOPPY_SERVER_URL: "" } },
    );
  const absent = check([]);
  assert.equal(absent.status, 2, absent.stderr);
  assert.match(absent.stderr, /no running production servers/);
  assert.doesNotMatch(absent.stdout, /Redeploy needed/);
  const mismatch = check(["cccccccc", "dddddddd", "cccccccc"]);
  assert.equal(mismatch.status, 1, mismatch.stderr);
  assert.match(mismatch.stdout, /checkout .*content aaaaaaaa/);
  assert.match(mismatch.stdout, /live .*cccccccc, dddddddd\n/);
  assert.match(mismatch.stdout, /Redeploy needed/);
});

test("redeploy check flags a stale release but ignores CI build numbers", () => {
  const check = (version: string) =>
    spawnSync(
      process.execPath,
      [
        "-e",
        `
          import { mock } from "bun:test";
          const server = {protocol: 10, contentVersion: "aaaaaaaa", serverBuild: "bbbbbbbb"};
          mock.module("./scripts/content-version.mjs", () => ({
            protocolVersion: () => server.protocol, contentVersion: () => server.contentVersion,
            serverBuild: () => server.serverBuild,
          }));
          globalThis.fetch = async () => Response.json({...server, version: ${JSON.stringify(version)}});
          await import("./scripts/check-server-redeployment.mjs");
        `,
      ],
      { encoding: "utf8", env: { ...process.env, SLOPPY_SERVER_URL: "ws://127.0.0.1:8787" } },
    );
  const old = check("1.9.0.380");
  assert.equal(old.status, 1, old.stderr);
  assert.match(old.stdout, /Release update needed/);
  const current = check(releaseVersion("381"));
  assert.equal(current.status, 0, current.stderr);
  assert.match(current.stdout, /Up to date/);
});
