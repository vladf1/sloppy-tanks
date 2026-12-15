import { contentVersion, protocolVersion, serverBuild } from "./content-version.mjs";
import { releaseVersion, sameRelease } from "./release-version.mjs";
import { healthUrl, listedServers, machineAddress } from "./servers.mjs";

/** Does this checkout need a server redeploy? Compares what its builds would stamp
 * with what the live server reports: the protocol and content version decide whether
 * clients built from here can join, and the server build catches server-only changes
 * (crates/server/, bundled dependencies, build settings) that leave clients compatible.
 * Exit 0: nothing to deploy; 1: redeploy needed; 2: the server did not answer.
 * It also reports whether the live page that uses this server can join it; a page that
 * cannot is a warning, since the page deploy may simply not have caught up yet.
 * It checks the first server listed for this content in production, or with `--dev` for the
 * dev site; SLOPPY_SERVER_URL checks another server,
 * such as a local one, and SLOPPY_PAGE_URL the page beside it. */
const HEALTH_TIMEOUT_MS = 10_000;
const PRODUCTION_PAGE_URL = "https://sloppytanks.com/";
const DEV_PAGE_URL = "https://dev.sloppytanks.com/";
const dev = process.argv.includes("--dev");
const role = dev ? "dev" : "production";
const pageUrl =
  process.env.SLOPPY_PAGE_URL ??
  (process.env.SLOPPY_SERVER_URL ? undefined : dev ? DEV_PAGE_URL : PRODUCTION_PAGE_URL);

async function readHealth(url) {
  const response = await fetch(url, {
    cache: "no-store",
    signal: AbortSignal.timeout(HEALTH_TIMEOUT_MS),
  });
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return response.json();
}

const local = {
  version: releaseVersion(),
  protocol: await protocolVersion(),
  contentVersion: await contentVersion(),
  serverBuild: await serverBuild(),
};
const describe = (side) =>
  (side.version ? `v${side.version}, ` : "") +
  `protocol ${side.protocol}, content ${side.contentVersion}, server build ${side.serverBuild}` +
  (side.commit ? `, commit ${side.commit}${side.dirty ? " (local changes)" : ""}` : "") +
  (side.builtAt ? `, built ${side.builtAt}` : "");
console.log(`checkout ${describe(local)}`);
let live;
let endpoint = process.env.SLOPPY_SERVER_URL;
try {
  if (!endpoint) {
    const [match] = await listedServers(role, local.contentVersion);
    endpoint = match?.url;
    if (!endpoint) {
      // A server may have announced between reads. Use it if it just arrived.
      const servers = await listedServers(role);
      if (!servers.length) {
        console.error(`The directory lists no running ${role} servers. Check host availability.`);
        process.exit(2);
      }
      endpoint = servers.find((server) => server.contentVersion === local.contentVersion)?.url;
      if (!endpoint) {
        const versions = new Set(servers.map((server) => server.contentVersion));
        console.log(`live     ${role} content versions: ${[...versions].join(", ")}`);
        console.log(`Redeploy needed: no ${role} server lists content ${local.contentVersion}.`);
        process.exit(1);
      }
    }
    machineAddress(endpoint, role);
  }
  live = await readHealth(healthUrl(endpoint));
} catch (error) {
  console.error(`Could not check ${endpoint ?? role}: ${error.message}`);
  process.exit(2);
}
console.log(`live     ${describe(live)}`);
if (pageUrl) {
  const pageHealth = new URL("health/", pageUrl);
  try {
    const page = await readHealth(pageHealth);
    console.log(
      `page     v${page.version}, protocol ${page.protocol}, content ${page.contentVersion}, commit ${page.commit}${page.dirty ? " (local changes)" : ""}, built ${page.builtAt}`,
    );
    if (page.protocol !== live.protocol || page.contentVersion !== live.contentVersion) {
      console.log(`Warning: ${pageUrl} cannot join this server's rooms until both match.`);
    }
  } catch (error) {
    console.log(`page     unknown: could not read ${pageHealth}: ${error.message}`);
  }
}
const compatible = live.protocol === local.protocol && live.contentVersion === local.contentVersion;
if (!compatible) {
  console.log(
    "Redeploy needed: once this is on main and CI has promoted its image, run\n" +
      "`bun run server:update` (auto-update does it by itself; `server:deploy` from main\n" +
      "is the SSH fallback). Until then, clients built from here are asked to reload.",
  );
  process.exitCode = 1;
} else if (live.serverBuild !== local.serverBuild) {
  console.log(
    "Redeploy needed for server-only changes: once this is on main and CI has promoted\n" +
      "its image, run `bun run server:update` (or let auto-update). Clients built from\n" +
      "here can already join.",
  );
  process.exitCode = 1;
} else if (live.version && !sameRelease(local.version, live.version)) {
  console.log(
    `Release update needed: the server reports ${live.version}, this checkout is ${local.version}. ` +
      "The binary is compatible. The next publish refreshes the image metadata.",
  );
  process.exitCode = 1;
} else {
  console.log("Up to date: no server redeploy needed.");
}
