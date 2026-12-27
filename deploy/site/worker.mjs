// The site's Worker, for the dev site and production. Static assets serve everything
// except the engine binaries, the shell's font collection, its shader tables, the house
// models and the game page, which `run_worker_first` routes here: Cloudflare compresses
// the first three and the page on every request (the tables 32-45% larger than
// Brotli-11) and the models not at all, so precompress.mjs stores Brotli and gzip copies
// at deploy time and this script sends the one the client accepts.
//
// The game page comes this way for its ETag. A browser asks for the page again at every
// visit, and Cloudflare sends its own compressed copy of an HTML file without one, so
// every visit downloaded the whole page. A precompressed copy leaves here marked
// `no-transform`, which keeps the ETag the asset service gives it (the hash of that
// copy, so it changes exactly when the page does); the browser's next visit names it in
// `If-None-Match`, the asset service answers 304, and nothing downloads.
//
// An engine binary or shader table is also a compression dictionary for the next
// release's (dictionaries.mjs). A browser that kept one says so in `Available-Dictionary`,
// and gets only the difference when the deploy wrote it (deltas.mjs). Cloudflare removes
// that header unless the zone lets it through (README), and then every answer is the
// Brotli or gzip copy.
//
// Requests for files the build does not have come here too (`not_found_handling`). A
// page can ask for an asset before a release has reached every Cloudflare location, or
// after a later one removed it, and must get an error that no browser keeps.

import { deltaPath, dictionaryPattern } from "./dictionaries.mjs";

/** The precompressed files under `/assets/`, by extension, with the type each is served
 * as; a browser keeps them for good. */
const contentTypes = {
  ".wasm": "application/wasm",
  ".ttc": "font/collection",
  ".json": "application/json",
  // The Neighborhood's house models, packed (scripts/pack-houses.ts).
  ".bin": "application/octet-stream",
};
const KEPT_FOR_GOOD = "public, max-age=31536000, immutable, no-transform";

/** The game page: its address, its file in the build, and how it is served. */
const PAGE_PATH = "/";
const PAGE_FILE = "/index.html";
const PAGE_TYPE = "text/html; charset=utf-8";
const ASKED_FOR_EACH_VISIT = "public, max-age=0, must-revalidate, no-transform";

export default {
  async fetch(request, env) {
    const path = new URL(request.url).pathname;
    const page = path === PAGE_PATH;
    const contentType = page ? PAGE_TYPE : contentTypes[path.slice(path.lastIndexOf("."))];
    if ((!page && !path.startsWith("/assets/")) || contentType === undefined) {
      return fetchStored(request, env.ASSETS, path);
    }

    const file = page ? PAGE_FILE : path;
    const response = await fetchCompressedAsset(request, env.ASSETS, file);
    if (response === null) {
      return fetchStored(request, env.ASSETS, path);
    }

    response.headers.set("Content-Type", contentType);
    response.headers.set("Cache-Control", page ? ASKED_FOR_EACH_VISIT : KEPT_FOR_GOOD);
    response.headers.set("X-Sloppy-Delivery", "precompressed");
    return response;
  },
};

/** The file as the build has it. Without one, an asset is an error and any other address
 * is the game page. */
async function fetchStored(request, assets, path) {
  const response = await assets.fetch(request);
  if (response.status !== 404) {
    return response;
  }
  if (path.startsWith("/assets/")) {
    return new Response(request.method === "HEAD" ? null : "Not found\n", {
      status: 404,
      headers: { "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store" },
    });
  }
  return assets.fetch(new Request(new URL(PAGE_PATH, request.url), request));
}

/** The quality `acceptEncoding` gives each coding it names, 0 for one it gives wrongly. */
function encodingQualities(acceptEncoding) {
  const qualityByEncoding = new Map();

  for (const entry of (acceptEncoding ?? "").toLowerCase().split(",")) {
    const [coding, ...parameters] = entry.split(";");
    let quality = 1;

    for (const parameter of parameters) {
      const setting = parameter.trim();
      if (setting.startsWith("q=")) {
        quality = Number(setting.slice(2));
        break;
      }
    }

    if (!Number.isFinite(quality) || quality < 0 || quality > 1) {
      quality = 0;
    }
    qualityByEncoding.set(coding.trim(), quality);
  }
  return qualityByEncoding;
}

export function preferredEncoding(acceptEncoding) {
  const qualityByEncoding = encodingQualities(acceptEncoding);
  const wildcardQuality = qualityByEncoding.get("*") ?? 0;
  const brotliQuality = qualityByEncoding.get("br") ?? wildcardQuality;
  const gzipQuality = qualityByEncoding.get("gzip") ?? wildcardQuality;

  if (brotliQuality > 0 && brotliQuality >= gzipQuality) {
    return "br";
  }
  if (gzipQuality > 0) {
    return "gzip";
  }
  return null;
}

/** The SHA-256, in hex, of the dictionary a request offers for a `dcb` answer, or null.
 * The header holds it as a structured field: base64 between colons. */
export function offeredDictionary(availableDictionary, acceptEncoding) {
  const base64 = /^:([A-Za-z0-9+/]{43}=):$/.exec(availableDictionary?.trim() ?? "")?.[1];
  if (!base64 || !(encodingQualities(acceptEncoding).get("dcb") > 0)) {
    return null;
  }
  return Array.from(atob(base64), (byte) => byte.charCodeAt(0).toString(16).padStart(2, "0")).join(
    "",
  );
}

async function fetchCompressedAsset(request, assets, path) {
  if (request.method !== "GET" && request.method !== "HEAD") {
    return null;
  }
  if (request.headers.has("Range")) {
    return null;
  }

  // Cloudflare may rewrite Accept-Encoding before the request reaches this Worker.
  const acceptEncoding = request.cf?.clientAcceptEncoding ?? request.headers.get("Accept-Encoding");
  const encoding = preferredEncoding(acceptEncoding);
  if (encoding === null) {
    return null;
  }

  const pattern = dictionaryPattern(path);
  const dictionary =
    pattern && offeredDictionary(request.headers.get("Available-Dictionary"), acceptEncoding);
  const response =
    (dictionary && (await fetchEncoded(request, assets, deltaPath(path, dictionary), "dcb"))) ||
    (await fetchEncoded(request, assets, path + (encoding === "br" ? ".br" : ".gz"), encoding));
  if (response && pattern) {
    response.headers.set("Use-As-Dictionary", `match="${pattern}"`);
    response.headers.set("Vary", "Accept-Encoding, Available-Dictionary");
  }
  return response;
}

/** The stored file at `path`, which holds an asset in `encoding`, or null without one. */
async function fetchEncoded(request, assets, path, encoding) {
  const storedUrl = new URL(request.url);
  storedUrl.pathname = path;
  const storedRequest = new Request(storedUrl, request);
  storedRequest.headers.set("Accept-Encoding", "identity");
  const response = await assets.fetch(storedRequest);

  if (response.status !== 200 && response.status !== 304) {
    return null;
  }

  const headers = new Headers(response.headers);
  headers.set("Content-Encoding", encoding);
  headers.set("Vary", "Accept-Encoding");

  // The file is already compressed; send its bytes without encoding them again.
  return new Response(response.body, { status: response.status, headers, encodeBody: "manual" });
}
