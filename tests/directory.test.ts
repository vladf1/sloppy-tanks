import { mock, test } from "bun:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import {
  ENVIRONMENTS,
  listServers,
  nipUrl,
  parseAnnouncement,
  parseEnvironment,
  readBody,
  serverUrl,
  announcementPath,
  machineOf,
  MAX_LISTED_SERVERS,
  type ListedServer,
} from "../directory/listing";
import { DEPLOYMENT_CACHE_SECONDS, parseDeployment, readDeployment } from "../directory/deployment";
import type { RoomListing } from "../directory/room-listing";

const read = (path: string) => readFileSync(new URL(path, import.meta.url), "utf8");

const room = (code: string, changes: Partial<RoomListing> = {}): RoomListing => ({
  room: code,
  contentVersion: "11aac2382af5a93fd5d30531",
  mapMode: "village",
  difficulty: "normal",
  humansOnly: false,
  roundMinutes: 10,
  players: 1,
  reserved: 1,
  phase: "lobby",
  roundId: 1,
  time: 0,
  scores: [0, 0],
  ...changes,
});
const health = {
  protocol: 4,
  contentVersion: "11aac2382af5a93fd5d30531",
  serverBuild: "5a8e451fb56078b8714b650a",
};
const server = (url: string, rooms: RoomListing[]): ListedServer => ({
  ...health,
  rooms,
  seen: 1,
  url,
});

test("the directory has one list per game server environment", () => {
  // The startup scripts name each machine's environment.
  const scripts = ["production", "dev", "app-store"].map(
    (name) =>
      read(`../deploy/server/cloud-init/${name}.yaml`).match(/SERVER_ENVIRONMENT=(\S+)/)?.[1],
  );
  assert.deepEqual([...ENVIRONMENTS].sort(), scripts.sort());
  assert.equal(parseEnvironment("production"), "production");
  assert.equal(parseEnvironment("dev"), "dev");
  assert.equal(parseEnvironment("app-store"), "app-store");
  for (const value of [null, "", "Production", "staging"]) {
    assert.equal(parseEnvironment(value), undefined);
  }
});

test("a server is listed at the nip.io name of the IPv4 address it announced from", () => {
  assert.equal(nipUrl("45.63.62.42"), "wss://45-63-62-42.nip.io");
  assert.equal(nipUrl("0.0.0.255"), "wss://0-0-0-255.nip.io");
  for (const ip of [
    null,
    "",
    "2001:db8::1",
    "::ffff:45.63.62.42",
    "45.63.62",
    "45.63.62.42.1",
    "45.63.62.256",
    "45.63.062.42",
    "45.63.62.-1",
    "45.63.62.4a",
    " 45.63.62.42",
  ]) {
    assert.equal(nipUrl(ip), undefined, String(ip));
  }
});

test("an announcement keeps its declared /health fields and rooms checked as the page checks them", () => {
  const body = {
    version: "1.2.3.4",
    ...health,
    dirty: false,
    startedAt: "2026-10-27T09:41:05.123Z",
    joins: 1234,
    cpuPercent: 3.4,
    cpus: 1,
    rssMB: 41.2,
    hostMemoryMB: 961,
    rooms: [room("ABCDEFGH")],
  };
  const announced = parseAnnouncement(JSON.stringify({ ...body, url: "wss://elsewhere.example" }));
  assert.deepEqual(JSON.parse(JSON.stringify(announced)), body);
  const malformed = [
    {},
    { ...health },
    { ...health, rooms: {} },
    { ...health, rooms: [1] },
    { ...health, rooms: [{ room: "A" }] },
    { ...health, rooms: [room("ABCDEFGH", { players: 9 })] },
    { ...health, rooms: [room("ABCDEFGH", { mapMode: "<script>" as RoomListing["mapMode"] })] },
    { ...health, protocol: "4", rooms: [] },
    { ...health, contentVersion: "", rooms: [] },
    { ...health, version: 1, rooms: [] },
    { ...health, dirty: "no", rooms: [] },
    { ...health, startedAt: "yesterday", rooms: [] },
    { ...health, joins: -1, rooms: [] },
    { ...health, joins: 1.5, rooms: [] },
    { ...health, joins: "12", rooms: [] },
    { ...health, cpuPercent: -1, rooms: [] },
    { ...health, cpuPercent: "3", rooms: [] },
    { ...health, cpus: 1.5, rooms: [] },
    { ...health, rssMB: null, rooms: [] },
  ];
  // Servers deployed before the load figures announce without them.
  assert.deepEqual(
    JSON.parse(JSON.stringify(parseAnnouncement(JSON.stringify({ ...health, rooms: [] })))),
    { ...health, rooms: [] },
  );
  for (const text of [
    "",
    "not json",
    "null",
    "[]",
    '"rooms"',
    ...malformed.map((b) => JSON.stringify(b)),
  ]) {
    assert.equal(parseAnnouncement(text), undefined, text);
  }
});

async function directoryWorker() {
  mock.module("cloudflare:workers", () => ({ DurableObject: class {} }));
  const { default: worker } = await import(new URL("../directory/worker.ts", import.meta.url).href);
  return worker;
}

test("unknown paths return 404 before the directory requires an environment", async () => {
  const worker = await directoryWorker();
  const status = async (path: string, method = "GET") =>
    (await worker.fetch(new Request("https://example.org" + path, { method }), {}, {})).status;
  assert.equal(await status("/favicon.ico"), 404);
  assert.equal(await status("/servers"), 400);
  assert.equal(await status("/deployment?environment=unknown"), 400);
  assert.equal(await status("/deployment?environment="), 400);
  assert.equal(await status("/deployment", "POST"), 400);
  assert.equal(await status("/dev/v/abcdef12/servers", "PUT"), 400);
  assert.equal(await status("/dev/v/abcdef12/servers?environment=production", "PUT"), 404);
});

test("a machine announces each version it runs under that version's path, and no other", () => {
  const announced = parseAnnouncement(JSON.stringify({ ...health, rooms: [] }));
  assert.ok(announced);
  const base = "wss://45-63-62-42.nip.io";
  assert.equal(announcementPath("/servers", "dev"), "");
  assert.equal(serverUrl(base, "", announced), base);
  const version = health.contentVersion;
  for (const prefix of ["", "/dev"]) {
    const path = `${prefix}/v/${version}`;
    assert.equal(announcementPath(`${path}/servers`, "dev"), path);
    assert.equal(serverUrl(base, path, announced), base + path);
    assert.equal(machineOf(base + path), base);
  }
  assert.equal(serverUrl(base, "/dev/v/0000000000000000000000ff", announced), undefined);
  for (const path of [
    `/production/v/${version}/servers`,
    `/app-store/v/${version}/servers`,
    `/unknown/v/${version}/servers`,
    "/v/ABCDEF12/servers",
    "/v/../servers",
    "/v/12/servers",
    "/v/abcdef12",
    "/x",
  ]) {
    assert.equal(announcementPath(path, "dev"), undefined, path);
  }
  assert.equal(machineOf(`${base}/v/${health.contentVersion}`), base);
  assert.equal(machineOf(base), base);
});

test("a client that names its content version gets only that version's servers", () => {
  const listed = (version: string, n: number) => ({
    ...server(`wss://45-63-62-${n}.nip.io/v/${version}`, []),
    contentVersion: version,
  });
  const servers = Array.from({ length: 20 }, (_, n) => listed(n % 2 ? "aaaaaaaa" : "bbbbbbbb", n));
  const mine = listServers(servers, { contentVersion: "aaaaaaaa" });
  assert.equal(mine.length, 10);
  assert.ok(mine.every((entry) => entry.contentVersion === "aaaaaaaa"));
  // A client rejects a longer list whole.
  assert.equal(listServers(servers).length, MAX_LISTED_SERVERS);
  // The overview sees every server.
  assert.equal(listServers(servers, { all: true }).length, 20);
});

test("a flood of announcements neither overfills a version's list nor crowds out a machine", () => {
  const contentVersion = "aaaaaaaa";
  const paths = ["", `/v/${contentVersion}`, `/production/v/${contentVersion}`];
  // Six machines announcing on every path they may, emptier than the real server.
  const flood = Array.from({ length: 6 }, (_, n) =>
    paths.map((path) => ({ ...server(`wss://9-9-9-${n}.nip.io${path}`, []), contentVersion })),
  ).flat();
  const real = { ...server("wss://45-63-62-1.nip.io", [room("AAAAAAAA")]), contentVersion };
  const listed = listServers([...flood, real], { contentVersion });
  assert.equal(listed.length, MAX_LISTED_SERVERS);
  assert.equal(listed.at(-1)?.url, real.url, "still fewest rooms first");
});

/** A body of `chunks` chunks of `chunkBytes` bytes each that counts how many the reader
 * pulled and whether it cancelled; with a high-water mark of zero, a chunk is made only
 * when read. */
function countingBody(chunks: number, chunkBytes: number, headers: HeadersInit = {}) {
  const counts = { pulled: 0, cancelled: false };
  const body = new ReadableStream<Uint8Array>(
    {
      pull(controller) {
        if (counts.pulled === chunks) {
          controller.close();
          return;
        }
        controller.enqueue(new Uint8Array(chunkBytes).fill(++counts.pulled));
      },
      cancel() {
        counts.cancelled = true;
      },
    },
    { highWaterMark: 0 },
  );
  return { request: { headers: new Headers(headers), body }, counts };
}

test("a body under the limit is read whole", async () => {
  const { request, counts } = countingBody(3, 4);
  const body = await readBody(request, 12);
  assert.deepEqual([...(body ?? [])], [1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3]);
  assert.equal(counts.cancelled, false);
  assert.equal((await readBody({ headers: new Headers(), body: null }, 12))?.byteLength, 0);
});

test("a body over the limit stops being read one chunk past it", async () => {
  // Endless, as a sender that declares no length could make it.
  const { request, counts } = countingBody(Infinity, 4);
  assert.equal(await readBody(request, 10), undefined);
  // 8 bytes fit, the third chunk passes 10, and nothing more is pulled.
  assert.equal(counts.pulled, 3);
  assert.equal(counts.cancelled, true);
});

test("a declared Content-Length over the limit is refused unread", async () => {
  const { request, counts } = countingBody(1, 4, { "Content-Length": "11" });
  assert.equal(await readBody(request, 10), undefined);
  assert.equal(counts.pulled, 0);
});

test("servers are listed fewest rooms first, ties by url", () => {
  const servers = listServers([
    server("wss://9-9-9-9.nip.io", [room("AAAAAAAA"), room("BBBBBBBB")]),
    server("wss://5-5-5-5.nip.io", [room("CCCCCCCC")]),
    server("wss://3-3-3-3.nip.io", [room("DDDDDDDD")]),
    server("wss://7-7-7-7.nip.io", []),
  ]);
  assert.deepEqual(
    servers.map((listed) => listed.url),
    [
      "wss://7-7-7-7.nip.io",
      "wss://3-3-3-3.nip.io",
      "wss://5-5-5-5.nip.io",
      "wss://9-9-9-9.nip.io",
    ],
  );
});

test("the overview page has a section for every environment", () => {
  const page = read("../directory/public/index.html");
  assert.ok(page.includes('href="/deployment"'));
  const sections = [...page.matchAll(/data-environment="([^"]+)"/g)].map((match) => match[1]);
  assert.deepEqual(sections.sort(), [...ENVIRONMENTS].sort());
});

/** A registry holding `files` (environment → file text) as deployment files, answering as
 * GHCR does: a token, then manifests, then blobs redirected to storage. */
function fakeRegistry(files: Record<string, string>, tamper = false) {
  const blobs = new Map<string, string>();
  const digestOf = (text: string) =>
    `sha256:${new Bun.CryptoHasher("sha256").update(text).digest("hex")}`;
  const requests: { url: string; authorization: string | null }[] = [];
  const fetcher = async (input: string | URL | Request, init?: RequestInit) => {
    const url = String(input);
    const authorization = new Headers(init?.headers).get("Authorization");
    requests.push({ url, authorization });
    if (url.startsWith("https://ghcr.io/token?")) return Response.json({ token: "anonymous" });
    if (authorization !== "Bearer anonymous" && !url.startsWith("https://storage.example/")) {
      return new Response(null, { status: 401 });
    }
    const manifest = /\/manifests\/deployment-([\w-]+)$/.exec(url);
    if (manifest) {
      const text = files[manifest[1]!];
      if (text === undefined) return new Response(null, { status: 404 });
      const digest = digestOf(text);
      blobs.set(digest, tamper ? `${text} ` : text);
      return Response.json({
        config: { mediaType: "application/vnd.sloppy-tanks.deployment.config.v1+json" },
        layers: [{ mediaType: "application/vnd.sloppy-tanks.deployment.v1+json", digest }],
        annotations: { "org.opencontainers.image.created": "2026-11-20T05:16:55.351Z" },
      });
    }
    const blob = /\/blobs\/(sha256:[0-9a-f]+)$/.exec(url);
    if (blob) {
      return new Response(null, {
        status: 307,
        headers: { Location: `https://storage.example/${blob[1]}` },
      });
    }
    const stored = blobs.get(url.slice("https://storage.example/".length));
    return stored === undefined ? new Response(null, { status: 404 }) : new Response(stored);
  };
  return { fetcher: fetcher as typeof fetch, requests };
}

test("deployment JSON is indented and the combined view shares each environment's cache", async () => {
  const worker = await directoryWorker();
  const version = { contentVersion: "1234abcd", digest: `sha256:${"a".repeat(64)}` };
  const writtenAt = "2026-11-20T05:16:55.351Z";
  const { fetcher, requests } = fakeRegistry({
    production: JSON.stringify({ versions: [version] }),
    "app-store": JSON.stringify({ versions: [] }),
  });
  const cache = new Map<string, Response>();
  const originalFetch = globalThis.fetch;
  const originalCaches = Object.getOwnPropertyDescriptor(globalThis, "caches");
  const get = async (query = "") => {
    const request = new Request("https://example.org/deployment" + query);
    const pending: Promise<unknown>[] = [];
    const response: Response = await worker.fetch(
      request,
      {},
      {
        waitUntil: (promise: Promise<unknown>) => pending.push(promise),
      },
    );
    await Promise.all(pending);
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("Access-Control-Allow-Origin"), "*");
    assert.equal(response.headers.get("Cache-Control"), "no-store");
    assert.match(response.headers.get("Content-Type") ?? "", /^application\/json/);
    const body = await response.text();
    assert.equal(body.trimEnd(), JSON.stringify(JSON.parse(body), null, 2));
    return JSON.parse(body);
  };
  try {
    globalThis.fetch = fetcher;
    Object.defineProperty(globalThis, "caches", {
      configurable: true,
      value: {
        default: {
          match: (key: Request) => cache.get(key.url)?.clone(),
          put: async (key: Request, response: Response) => {
            cache.set(key.url, response);
          },
        },
      },
    });
    const production = { versions: [version], writtenAt };
    assert.deepEqual(await get("?environment=production"), { deployment: production });
    const cached = cache.get("https://example.org/deployment?environment=production")!;
    assert.equal(
      cached.headers.get("Cache-Control"),
      `public, max-age=${DEPLOYMENT_CACHE_SECONDS}`,
    );
    // Cloudflare can rewrite the browser TTL on a cache hit.
    cached.headers.set("Cache-Control", "public, max-age=14400");
    assert.deepEqual(await get("?environment=production"), { deployment: production });
    const all = await get();
    assert.deepEqual(all.deployments, {
      production,
      dev: null,
      "app-store": { versions: [], writtenAt },
    });
    assert.deepEqual(await get("?environment=all"), all);
    assert.deepEqual(await get("?environment=dev"), { deployment: null });
    assert.equal(requests.filter(({ url }) => url.includes("/manifests/")).length, 3);
  } finally {
    globalThis.fetch = originalFetch;
    if (originalCaches) Object.defineProperty(globalThis, "caches", originalCaches);
    else Reflect.deleteProperty(globalThis, "caches");
  }
});

test("the overview reads an environment's deployment file from the registry", async () => {
  const version = {
    contentVersion: "6e7cbeb3a1b2c3d4",
    digest: `sha256:${"1".repeat(64)}`,
    release: "1.6.0.355",
    serverBuild: "97a29958",
  };
  const older = { contentVersion: "9827898a", digest: `sha256:${"2".repeat(64)}` };
  const { fetcher, requests } = fakeRegistry({
    production: JSON.stringify({ versions: [version, older] }),
  });
  assert.deepEqual(JSON.parse(JSON.stringify(await readDeployment("production", fetcher))), {
    versions: [version, older],
    writtenAt: "2026-11-20T05:16:55.351Z",
  });
  // Storage takes no token.
  assert.equal(requests.at(-1)?.authorization, null);
  // An environment nothing was published to has none.
  assert.equal(await readDeployment("dev", fetcher), undefined);

  await assert.rejects(
    readDeployment("production", fakeRegistry({ production: '{"versions":[]}' }, true).fetcher),
    /is not what it says/,
  );
  for (const malformed of [
    "{}",
    '{"versions":[{"contentVersion":"6e7c","digest":"sha256:11"}]}',
    '{"versions":[{"contentVersion":"6e7cbeb3"}]}',
  ]) {
    await assert.rejects(
      readDeployment("production", fakeRegistry({ production: malformed }).fetcher),
      malformed,
    );
  }
  assert.deepEqual(
    parseDeployment(JSON.stringify({ versions: [{ ...older, release: 4, extra: "x" }] })),
    [{ ...older, release: undefined, serverBuild: undefined }],
  );
});
