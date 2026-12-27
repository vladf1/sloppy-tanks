import { test } from "bun:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { dictionaryPattern } from "../deploy/site/dictionaries.mjs";
import redirect from "../deploy/site/redirect.mjs";
import worker, { preferredEncoding } from "../deploy/site/worker.mjs";

test("encoding negotiation honors supported encodings, quality and exclusions", () => {
  assert.equal(preferredEncoding("gzip, deflate, br, zstd"), "br");
  assert.equal(preferredEncoding("br;q=0, gzip;q=0.5, zstd;q=1"), "gzip");
  assert.equal(preferredEncoding("br;q=0, *;q=0.8"), "gzip");
  assert.equal(preferredEncoding("br;q=0.2, gzip;q=0.8"), "gzip");
  assert.equal(preferredEncoding("br;q=0.5, gzip;q=0.5"), "br");
  assert.equal(preferredEncoding("br;q=invalid, gzip;q=1"), "gzip");
  assert.equal(preferredEncoding("br ;q=0, gzip"), "gzip");
  assert.equal(preferredEncoding("br;q=2, gzip;q=-1"), null);
  assert.equal(preferredEncoding("identity"), null);
  assert.equal(preferredEncoding("br;q=0, gzip;q=0, zstd;q=0"), null);
  assert.equal(preferredEncoding(null), null);
});

test("Wasm variants preserve bytes, metadata and conditional responses", async () => {
  for (const status of [200, 304]) {
    let upstream: Request | undefined;
    const bytes = new Uint8Array([1, 2, 3]);
    const response = await worker.fetch(
      new Request("https://example.test/assets/engine.wasm", {
        headers: { "Accept-Encoding": "br", "If-None-Match": '"variant"' },
      }),
      {
        ASSETS: {
          fetch: async (request: Request) => {
            upstream = request;
            return new Response(status === 200 ? bytes : null, {
              status,
              headers: {
                "Content-Type": "application/octet-stream",
                ETag: '"variant"',
                "X-Robots-Tag": "noindex",
              },
            });
          },
        },
      },
    );
    assert.equal(upstream?.url, "https://example.test/assets/engine.wasm.br");
    assert.equal(upstream?.headers.get("Accept-Encoding"), "identity");
    assert.equal(upstream?.headers.get("If-None-Match"), '"variant"');
    assert.equal(response.status, status);
    assert.equal(response.headers.get("Content-Encoding"), "br");
    assert.equal(response.headers.get("Content-Type"), "application/wasm");
    assert.equal(response.headers.get("ETag"), '"variant"');
    assert.equal(response.headers.get("X-Robots-Tag"), "noindex");
    assert.equal(response.headers.get("Vary"), "Accept-Encoding");
    assert.match(response.headers.get("Cache-Control")!, /no-transform/);
    if (status === 200) assert.deepEqual(new Uint8Array(await response.arrayBuffer()), bytes);
  }
});

test("the font collection is precompressed too, served as fonts", async () => {
  let path = "";
  const response = await worker.fetch(
    new Request("https://example.test/assets/fonts/interface.ttc", {
      headers: { "Accept-Encoding": "br, gzip" },
    }),
    {
      ASSETS: {
        fetch: async (asset: Request) => {
          path = new URL(asset.url).pathname;
          return new Response("encoded", {
            headers: { "Content-Type": "application/octet-stream" },
          });
        },
      },
    },
  );
  assert.equal(path, "/assets/fonts/interface.ttc.br");
  assert.equal(response.headers.get("Content-Encoding"), "br");
  assert.equal(response.headers.get("Content-Type"), "font/collection");
});

test("the shader tables are precompressed too, served as JSON", async () => {
  let path = "";
  const response = await worker.fetch(
    new Request("https://example.test/assets/webgpu.json", {
      headers: { "Accept-Encoding": "br, gzip" },
    }),
    {
      ASSETS: {
        fetch: async (asset: Request) => {
          path = new URL(asset.url).pathname;
          return new Response("encoded", {
            headers: { "Content-Type": "application/octet-stream" },
          });
        },
      },
    },
  );
  assert.equal(path, "/assets/webgpu.json.br");
  assert.equal(response.headers.get("Content-Encoding"), "br");
  assert.equal(response.headers.get("Content-Type"), "application/json");
});

test("the packed house models are precompressed too, served as binary", async () => {
  let path = "";
  const response = await worker.fetch(
    new Request("https://example.test/assets/models/houses-0123abcd.bin", {
      headers: { "Accept-Encoding": "br, gzip" },
    }),
    {
      ASSETS: {
        fetch: async (asset: Request) => {
          path = new URL(asset.url).pathname;
          return new Response("encoded", {
            headers: { "Content-Type": "application/octet-stream" },
          });
        },
      },
    },
  );
  assert.equal(path, "/assets/models/houses-0123abcd.bin.br");
  assert.equal(response.headers.get("Content-Encoding"), "br");
  assert.equal(response.headers.get("Content-Type"), "application/octet-stream");
});

test("range requests and missing compressed variants fall back to the plain file", async () => {
  for (const range of [false, true]) {
    const paths: string[] = [];
    const response = await worker.fetch(
      new Request("https://example.test/assets/engine.wasm", {
        headers: { "Accept-Encoding": "br", ...(range ? { Range: "bytes=0-3" } : {}) },
      }),
      {
        ASSETS: {
          fetch: async (request: Request) => {
            const { pathname } = new URL(request.url);
            paths.push(pathname);
            return pathname.endsWith(".wasm")
              ? new Response("engine", { headers: { "Content-Type": "application/wasm" } })
              : new Response(null, { status: 404 });
          },
        },
      },
    );
    assert.deepEqual(
      paths,
      range ? ["/assets/engine.wasm"] : ["/assets/engine.wasm.br", "/assets/engine.wasm"],
    );
    assert.equal(await response.text(), "engine");
    assert.equal(response.headers.get("Content-Encoding"), null);
    assert.equal(response.headers.get("Use-As-Dictionary"), null);
  }
});

test("a missing asset is an error no browser keeps, and a mistyped address the game page", async () => {
  const fetchMissing = (path: string, method = "GET") =>
    worker.fetch(new Request("https://example.test" + path, { method }), {
      ASSETS: {
        fetch: async (request: Request) =>
          new URL(request.url).pathname === "/"
            ? new Response("the game page", { headers: { "Content-Type": "text/html" } })
            : new Response(null, {
                status: 404,
                headers: { "Cache-Control": "public, max-age=31536000, immutable" },
              }),
      },
    });

  for (const path of ["/assets/engine-gone.wasm", "/assets/shaders-gone.json", "/assets/a.webp"]) {
    for (const method of ["GET", "HEAD"]) {
      const response = await fetchMissing(path, method);
      assert.equal(response.status, 404, `${method} ${path}`);
      assert.equal(response.headers.get("Cache-Control"), "no-store");
      assert.doesNotMatch(response.headers.get("Content-Type") ?? "", /html/);
    }
  }

  const mistyped = await fetchMissing("/some/typo?room=ABCD2345");
  assert.equal(mistyped.status, 200);
  assert.equal(await mistyped.text(), "the game page");
});

test("both sites leave missing files to the Worker", () => {
  for (const site of ["dev", "production"]) {
    const config = readFileSync(
      new URL(`../deploy/site/${site}.wrangler.jsonc`, import.meta.url),
      "utf8",
    );
    assert.match(config, /"not_found_handling": "none"/, site);
  }
});

const ENGINE = "/assets/sloppy-tanks_bg-NEW-_123.wasm";
const DICTIONARY = createHash("sha256").update("the last release").digest();
const OFFERED = `:${DICTIONARY.toString("base64")}:`;
const DELTA = `${ENGINE}.${DICTIONARY.toString("hex")}.dcb`;
const CHROME = "gzip, deflate, br, zstd, dcb, dcz";

/** The Worker's answer from a site that stores `stored` and nothing else; `asked` lists
 * the files it looked for. */
async function deliver(
  headers: Record<string, string>,
  { stored = [`${ENGINE}.br`, `${ENGINE}.gz`, DELTA, ENGINE], path = ENGINE, method = "GET" } = {},
) {
  const asked: string[] = [];
  const response = await worker.fetch(
    new Request("https://example.test" + path, { method, headers }),
    {
      ASSETS: {
        fetch: async (request: Request) => {
          const file = new URL(request.url).pathname;
          asked.push(file);
          assert.equal(request.method, method);
          if (!stored.includes(file)) {
            return new Response(null, { status: 404 });
          }
          const etag = `"${file}"`;
          const status = request.headers.get("If-None-Match") === etag ? 304 : 200;
          return new Response(status === 304 || method === "HEAD" ? null : file, {
            status,
            headers: { "Content-Type": "application/octet-stream", ETag: etag },
          });
        },
      },
    },
  );
  return { response, asked, body: await response.text() };
}

test("a browser with the last release's engine gets the difference", async () => {
  const headers = { "Accept-Encoding": CHROME, "Available-Dictionary": OFFERED };
  for (const method of ["GET", "HEAD"]) {
    const { response, asked, body } = await deliver(headers, { method });
    assert.deepEqual(asked, [DELTA]);
    assert.equal(body, method === "GET" ? DELTA : "");
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("Content-Encoding"), "dcb");
    assert.equal(response.headers.get("Content-Type"), "application/wasm");
    assert.equal(response.headers.get("ETag"), `"${DELTA}"`);
    assert.equal(response.headers.get("Vary"), "Accept-Encoding, Available-Dictionary");
    assert.equal(
      response.headers.get("Cache-Control"),
      "public, max-age=31536000, immutable, no-transform",
    );
    // What the difference makes is the dictionary for the release after.
    assert.equal(
      response.headers.get("Use-As-Dictionary"),
      'match="/assets/sloppy-tanks_bg-*.wasm"',
    );
  }
  const again = await deliver({ ...headers, "If-None-Match": `"${DELTA}"` });
  assert.equal(again.response.status, 304);
  assert.equal(again.response.headers.get("Content-Encoding"), "dcb");
});

test("without a usable dictionary the engine is the Brotli copy, as before", async () => {
  const unknown = `:${createHash("sha256").update("an old release").digest("base64")}:`;
  const cases: [string, Record<string, string>, string[]][] = [
    ["a first visit", { "Accept-Encoding": CHROME }, []],
    // Cloudflare strips the offer when its Shared Dictionaries setting is off.
    ["no dictionary headers", { "Accept-Encoding": "gzip, br" }, []],
    ["no dcb", { "Accept-Encoding": "gzip, br, dcz", "Available-Dictionary": OFFERED }, []],
    ["dcb refused", { "Accept-Encoding": "br, dcb;q=0", "Available-Dictionary": OFFERED }, []],
    ["any encoding", { "Accept-Encoding": "br, *", "Available-Dictionary": OFFERED }, []],
    ["not a hash", { "Accept-Encoding": CHROME, "Available-Dictionary": ":../../x:" }, []],
    ["no colons", { "Accept-Encoding": CHROME, "Available-Dictionary": OFFERED.slice(1, -1) }, []],
    [
      "a release older than any kept",
      { "Accept-Encoding": CHROME, "Available-Dictionary": unknown },
      [`${ENGINE}.${Buffer.from(unknown.slice(1, -1), "base64").toString("hex")}.dcb`],
    ],
  ];
  for (const [name, headers, missed] of cases) {
    const { response, asked, body } = await deliver(headers);
    assert.deepEqual(asked, [...missed, `${ENGINE}.br`], name);
    assert.equal(body, `${ENGINE}.br`, name);
    assert.equal(response.headers.get("Content-Encoding"), "br", name);
    assert.equal(response.headers.get("Content-Type"), "application/wasm", name);
    assert.equal(response.headers.get("Vary"), "Accept-Encoding, Available-Dictionary", name);
  }
  const revalidated = await deliver({
    "Accept-Encoding": CHROME,
    "Available-Dictionary": unknown,
    "If-None-Match": `"${ENGINE}.br"`,
  });
  assert.equal(revalidated.response.status, 304);
  assert.equal(revalidated.response.headers.get("Content-Encoding"), "br");

  const gzip = await deliver({ "Accept-Encoding": "gzip" });
  assert.equal(gzip.body, `${ENGINE}.gz`);
  const range = await deliver({
    "Accept-Encoding": CHROME,
    "Available-Dictionary": OFFERED,
    Range: "bytes=0-3",
  });
  assert.deepEqual(range.asked, [ENGINE]);
  assert.equal(range.response.headers.get("Content-Encoding"), null);
});

test("each dictionary's pattern covers its own file's releases and no other file", async () => {
  const engine = "/assets/sloppy-tanks_bg-*.wasm";
  assert.equal(dictionaryPattern("/assets/sloppy-tanks_bg-DhGrIw4g.wasm"), engine);
  assert.equal(dictionaryPattern("/assets/sloppy-tanks_bg-a_b-c-d_.wasm"), engine);
  assert.equal(
    dictionaryPattern("/assets/sloppy-tanks-webgl_bg-DHo866yD.wasm"),
    "/assets/sloppy-tanks-webgl_bg-*.wasm",
  );
  assert.equal(dictionaryPattern("/assets/webgpu-C-4hM8Jw.json"), "/assets/webgpu-*.json");
  assert.equal(dictionaryPattern("/assets/webgl-rkqhCi9L.json"), "/assets/webgl-*.json");
  for (const other of [
    "/",
    "/assets/fonts/interface-0123abcd.ttc",
    "/assets/models/houses-0123abcd.bin",
    "/assets/sloppy_web_bg-DhGrIw4g.wasm",
    "/assets/sloppy-tanks_bg-.wasm",
    "/assets/sloppy-tanks_bg-DhGrIw4g.wasm.br",
    "/assets/sloppy-tanks_bg-x/../../secret.wasm",
  ]) {
    assert.equal(dictionaryPattern(other), undefined, other);
  }
  // Another precompressed file ignores an offer and carries no dictionary header.
  const font = "/assets/fonts/interface-0123abcd.ttc";
  const { response, asked } = await deliver(
    { "Accept-Encoding": CHROME, "Available-Dictionary": OFFERED },
    { path: font, stored: [`${font}.br`] },
  );
  assert.deepEqual(asked, [`${font}.br`]);
  assert.equal(response.headers.get("Use-As-Dictionary"), null);
  assert.equal(response.headers.get("Vary"), "Accept-Encoding");
});

test("Cloudflare's original client encoding wins over its normalized header", async () => {
  const request = new Request("https://example.test/assets/engine.wasm", {
    headers: { "Accept-Encoding": "br, gzip" },
  });
  Object.defineProperty(request, "cf", { value: { clientAcceptEncoding: "gzip" } });
  let path = "";
  const response = await worker.fetch(request, {
    ASSETS: {
      fetch: async (asset: Request) => {
        path = new URL(asset.url).pathname;
        return new Response("encoded", { headers: { "Content-Type": "application/octet-stream" } });
      },
    },
  });
  assert.equal(path, "/assets/engine.wasm.gz");
  assert.equal(response.headers.get("Content-Encoding"), "gzip");
});

test("the game page is precompressed, asked for at each visit and answered 304 by its ETag", async () => {
  for (const address of ["/", "/?webgl"]) {
    for (const status of [200, 304]) {
      let upstream: Request | undefined;
      const response = await worker.fetch(
        new Request("https://example.test" + address, {
          headers: { "Accept-Encoding": "gzip, br", "If-None-Match": '"page"' },
        }),
        {
          ASSETS: {
            fetch: async (request: Request) => {
              upstream = request;
              return new Response(status === 200 ? "encoded" : null, {
                status,
                headers: { "Content-Type": "application/octet-stream", ETag: '"page"' },
              });
            },
          },
        },
      );
      assert.equal(new URL(upstream!.url).pathname, "/index.html.br");
      assert.equal(upstream?.headers.get("If-None-Match"), '"page"');
      assert.equal(response.status, status);
      assert.equal(response.headers.get("ETag"), '"page"');
      assert.equal(response.headers.get("Content-Encoding"), "br");
      assert.equal(response.headers.get("Content-Type"), "text/html; charset=utf-8");
      assert.equal(response.headers.get("Vary"), "Accept-Encoding");
      assert.equal(
        response.headers.get("Cache-Control"),
        "public, max-age=0, must-revalidate, no-transform",
      );
    }
  }
});

test("a client that takes no compressed page gets the static one", async () => {
  const paths: string[] = [];
  const page = new Response("page", { headers: { "Content-Type": "text/html" } });
  const response = await worker.fetch(
    new Request("https://example.test/", { headers: { "Accept-Encoding": "identity" } }),
    {
      ASSETS: {
        fetch: async (request: Request) => {
          paths.push(new URL(request.url).pathname);
          return page;
        },
      },
    },
  );
  assert.deepEqual(paths, ["/"]);
  assert.equal(response, page);
});

test("other HTML and canonical redirects pass through to the static asset service unchanged", async () => {
  const paths = ["/index.html", "/test-pages", "/health/", "/tests/maps.browser.html"];
  for (const path of paths) {
    for (const method of ["GET", "HEAD"]) {
      for (const status of [200, 304]) {
        const request = new Request("https://example.test" + path, {
          method,
          headers: { "Accept-Encoding": "br", "If-None-Match": '"page"' },
        });
        const assetResponse = new Response(status === 304 || method === "HEAD" ? null : "page", {
          status,
          headers: { "Content-Type": "text/html", ETag: '"page"' },
        });
        let upstream: Request | undefined;
        const response = await worker.fetch(request, {
          ASSETS: {
            fetch: async (asset: Request) => {
              upstream = asset;
              return assetResponse;
            },
          },
        });
        assert.equal(upstream, request);
        assert.equal(response, assetResponse);
      }
    }
  }
});

test("the site's other hostnames redirect to its origin with the path and query", () => {
  const response = redirect.fetch(new Request("https://www.example.test/health/?room=abc"), {
    SITE_ORIGIN: "https://example.test",
  });
  assert.equal(response.status, 301);
  assert.equal(response.headers.get("Location"), "https://example.test/health/?room=abc");
});
