import { spawnSync } from "node:child_process";
import { isIP } from "node:net";
import { sameRelease } from "./release-version.mjs";

/**
 * The multiplayer game servers: the machines of production and of the dev site, set up by
 * a provider startup script (deploy/server/cloud-init/) or deploy/server/ over SSH
 * (crates/server/README.md). The server directory lists the ones that run, each at the
 * nip.io name of its address (`1-2-3-4.nip.io` resolves to 1.2.3.4), which is all the
 * scripts need: they reach a machine over SSH as root at that address and check its server
 * through that name.
 */
/** The server's container image in the GitHub Container Registry. CI pushes it and adds
 * it to production's deployment file, `bun scripts/server.mjs publish --dev` pushes a
 * checkout's build and adds it to dev's (scripts/promote-server.mjs, scripts/deployment.mjs),
 * and the machines pull it (deploy/server/sloppy-tanks-update names it too). */
export const SERVER_IMAGE = "ghcr.io/vladf1/sloppy-tanks-server";

export const RELEASE_LABEL = "me.fridman.sloppy-tanks.release";

/** Prefer a matching CI image, then a matching dev image on dev. An older release of
 * the same server build can still supply the binary layer for a new release. */
export function publishedServerImage(name, build, release, dev) {
  const refs = [`${name}:${build}`];
  if (dev) refs.push(`${name}:dev-${build}`);
  let fallback;
  for (const ref of refs) {
    const result = spawnSync(
      "docker",
      ["buildx", "imagetools", "inspect", ref, "--format", "{{json .Image}}"],
      { encoding: "utf8" },
    );
    if (result.status !== 0) continue;
    const config = JSON.parse(result.stdout);
    // A manifest list maps each platform to its config; the image has only linux/amd64.
    const labels = (config.config ?? config["linux/amd64"]?.config)?.Labels;
    const image = { ref, release: labels?.[RELEASE_LABEL] };
    if (sameRelease(image.release, release)) return image;
    fallback ??= image;
  }
  return fallback;
}

/** How many content versions an environment keeps running: an App Store version keeps its
 * server while newer ones reach TestFlight and App Review, and the iOS and Mac apps may be
 * released apart. The updater runs no more than this. */
export const KEPT_VERSIONS = 5;

/** The deployment's versions with `added` first, in place of another image of its content
 * version, and the oldest beyond KEPT_VERSIONS dropped. */
export function addVersion(versions, added) {
  return [
    added,
    ...versions.filter(({ contentVersion }) => contentVersion !== added.contentVersion),
  ].slice(0, KEPT_VERSIONS);
}

/** The server directory (directory/worker.ts): each machine pushes its rooms there, and the
 * pages of its site read every server's rooms from there, each under its environment, the
 * role (production or dev). */
export const DIRECTORY_URL = "https://directory.sloppytanks.com";

/**
 * accept-new trusts a fresh machine's host key on first contact, so a new one needs no
 * manual login, but still refuses a known address whose key has changed. Every ssh and
 * scp a command runs shares one connection per machine, kept for a minute, so a key that
 * asks before each use (1Password's SSH agent) asks once per command, not per connection.
 */
export const SSH_OPTIONS = [
  "-o",
  "BatchMode=yes",
  "-o",
  "ConnectTimeout=15",
  "-o",
  "StrictHostKeyChecking=accept-new",
  "-o",
  "ControlMaster=auto",
  "-o",
  "ControlPath=~/.ssh/sloppy-tanks-%C",
  "-o",
  "ControlPersist=60",
];

/** The environment a command line names: the dev site's with `--dev`, the App Store apps'
 * with `--app-store`, else production's. */
export function environment(args) {
  if (args.includes("--dev")) return "dev";
  return args.includes("--app-store") ? "app-store" : "production";
}

/** The value a command line gives `name`, as `--name VALUE` or `--name=VALUE`, or
 * nothing when it leaves the flag out. A flag without a value (the last argument, or one
 * followed by another flag) throws rather than reading as left out: `--ip` with nothing
 * after it would otherwise reach every machine the directory lists. */
export function option(args, name) {
  const inline = args.find((arg) => arg.startsWith(`${name}=`));
  if (inline !== undefined) {
    const value = inline.slice(name.length + 1);
    if (value === "") throw new Error(`${name} needs a value`);
    return value;
  }
  const index = args.indexOf(name);
  if (index === -1) return undefined;
  const value = args[index + 1];
  if (value === undefined || value.startsWith("--")) throw new Error(`${name} needs a value`);
  return value;
}

/** Ask for all versions when finding machines (the unfiltered client list is
 * capped), or just the ones the checkout could join when checking a build. */
export async function listedServers(role, contentVersion) {
  const list = new URL("/servers", DIRECTORY_URL);
  list.searchParams.set("environment", role);
  if (contentVersion) list.searchParams.set("contentVersion", contentVersion);
  else list.searchParams.set("all", "1");
  const response = await fetch(list, { signal: AbortSignal.timeout(10_000) });
  if (!response.ok) throw new Error(`${list} answered ${response.status}`);
  const { servers } = await response.json();
  return servers;
}

/** One SSH destination per machine even when it runs several versions.
 * --ip can still reach a machine that has not announced yet. */
export async function gameServers(role, ip, publishing = false) {
  // Publishing uses no SSH. Learn the route from the listing even for --ip,
  // since older dev hosts still serve /v/<version> until they are replaced.
  if (ip && !publishing) return [serverMachine(role, ip)];
  const machines = new Map();
  for (const { url } of await listedServers(role)) {
    const address = machineAddress(url, role);
    machines.set(address, serverMachine(role, address, !url.includes(`/${role}/v/`)));
  }
  if (ip) return [machines.get(ip) ?? serverMachine(role, ip)];
  if (!machines.size && !publishing) {
    throw new Error(`The directory lists no running ${role} server; name a machine with --ip`);
  }
  return [...machines.values()];
}

/** Accept the older single-environment machines during rollout too. */
export function machineAddress(url, role) {
  const match = url.match(
    /^wss:\/\/(\d+-\d+-\d+-\d+)\.nip\.io(?:(?:\/(production|dev|app-store))?\/v\/[0-9a-f]{8,64})?$/,
  );
  if (!match || (match[2] && match[2] !== role))
    throw new Error(`Not a game server address: ${url}`);
  const ip = match[1].replaceAll("-", ".");
  if (isIP(ip) !== 4) throw new Error(`Not an IPv4 address: ${ip}`);
  return ip;
}

/** Preserve the whole path, including any environment and version. */
export function healthUrl(url) {
  return new URL(`${url.replace(/^ws/, "http").replace(/\/$/, "")}/health`);
}

export function serverMachine(role, ip, legacy = false) {
  if (isIP(ip) !== 4) throw new Error(`Not an IPv4 address: ${ip}`);
  const site = `${ip.replaceAll(".", "-")}.nip.io`;
  return {
    role,
    ip,
    site,
    ssh: `root@${ip}`,
    versionUrl: (content) => `wss://${site}${legacy ? "" : "/" + role}/v/${content}`,
  };
}
