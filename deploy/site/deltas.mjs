// Prepare what a returning player downloads after a release: for each file in
// dictionaries.mjs, the difference from each of its last few versions, in RFC 9842's
// `dcb` format, beside the copies precompress.mjs wrote.
//
//   bun deploy/site/deltas.mjs <build directory> <the site's address>
//
// The old versions come from the site the build replaces. Every deploy leaves its own
// list of them there (HISTORY_FILE) with their Brotli copies, so this needs no store of
// its own and follows what was really published. Deltas only save bytes: without a site
// to read (a first deploy, no network) the build goes out as it is, and an old version
// that cannot be fetched is left out.
import { createHash } from "node:crypto";
import { readdir, readFile, rename, stat, writeFile } from "node:fs/promises";
import { setTimeout as wait } from "node:timers/promises";
import { promisify } from "node:util";
import { brotliCompress, brotliDecompress, constants } from "node:zlib";
import { deltaPath, DICTIONARY_PATTERNS, dictionaryPattern } from "./dictionaries.mjs";

/** The versions of each file before the current one that get a delta. A release that
 * leaves a file alone does not use one up. */
export const OLD_VERSIONS = 5;
/** The site's list of versions, by pattern and newest first: `{ path, sha256 }`. */
export const HISTORY_FILE = "dictionaries.json";
/** A delta must be smaller than this share of the Brotli copy to be worth a file. */
const WORTHWHILE_SHARE = 0.75;
const FETCH_ATTEMPTS = 3;
const FETCH_TIMEOUT_MS = 20_000;
const RETRY_DELAY_MS = 1000;
/** `0xff` "DCB", before the dictionary's SHA-256 and the Brotli stream (RFC 9842, 4). */
const DCB_MAGIC = Buffer.from([0xff, 0x44, 0x43, 0x42]);
const HASH_BYTES = 32;
/** The largest window a browser decodes, 16 MB. */
const WINDOW_BITS = 24;

const compress = promisify(brotliCompress);
const decompress = promisify(brotliDecompress);
const sha256 = (bytes) => createHash("sha256").update(bytes).digest();

/** `bytes` as a `dcb` response body for a client that has `dictionary`. */
export async function encodeDelta(bytes, dictionary) {
  const stream = await compress(bytes, {
    dictionary,
    params: {
      [constants.BROTLI_PARAM_QUALITY]: constants.BROTLI_MAX_QUALITY,
      [constants.BROTLI_PARAM_LGWIN]: WINDOW_BITS,
      [constants.BROTLI_PARAM_SIZE_HINT]: bytes.length,
    },
  });
  return Buffer.concat([DCB_MAGIC, sha256(dictionary), stream]);
}

/** What a browser makes of a `dcb` body; throws where a browser would refuse it. */
export async function decodeDelta(delta, dictionary) {
  const header = Buffer.concat([DCB_MAGIC, sha256(dictionary)]);
  if (!delta.subarray(0, DCB_MAGIC.length + HASH_BYTES).equals(header)) {
    throw new Error("The delta is not dcb for this dictionary");
  }
  return decompress(delta.subarray(header.length), { dictionary });
}

/** Write a file under its own name only once it is whole. The deploy stops this script
 * when it runs too long and publishes the build as it stands, and a player sent half a
 * delta, or half of an old version's Brotli copy, could not start the game however often
 * they tried.
 * @param {URL} file
 * @param {Uint8Array} bytes
 * @param {(file: URL, bytes: Uint8Array) => Promise<void>} [write] */
export async function writeWhole(file, bytes, write = writeFile) {
  const partial = new URL(`${file.href}.partial`);
  await write(partial, bytes);
  await rename(partial, file);
}

/** The bytes at `url`, asked for again after a failure; null for a missing file. */
async function download(url, retryDelay) {
  for (let attempt = 1; ; attempt++) {
    try {
      const response = await fetch(url, {
        cache: "no-store",
        signal: AbortSignal.timeout(FETCH_TIMEOUT_MS),
      });
      if (response.status === 404) return null;
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      // A missing file can return the SPA's index.html with status 200.
      if (response.headers.get("Content-Type")?.includes("text/html")) return null;
      return Buffer.from(await response.arrayBuffer());
    } catch (error) {
      if (attempt === FETCH_ATTEMPTS) throw error;
      await wait(retryDelay * attempt);
    }
  }
}

/** The versions the live site lists for `pattern`, dropping anything it could not have
 * written: the paths become file names here. */
function listedVersions(history, pattern) {
  const versions = Array.isArray(history?.[pattern]) ? history[pattern] : [];
  return versions.filter(
    (version) =>
      dictionaryPattern(String(version?.path)) === pattern &&
      /^[0-9a-f]{64}$/.test(String(version.sha256)),
  );
}

/** Write the deltas and the version list into `build`, a file URL ending in a slash.
 * @param {URL} build
 * @param {string} site
 * @param {{
 *   log?: (line: string) => unknown,
 *   retryDelay?: number,
 *   write?: (file: URL, bytes: Uint8Array) => Promise<void>,
 * }} [options] */
export async function writeDeltas(
  build,
  site,
  { log = console.log, retryDelay = RETRY_DELAY_MS, write = writeFile } = {},
) {
  const inBuild = (path) => new URL(`.${path}`, build);
  let live = {};
  try {
    const listed = await download(new URL(`/${HISTORY_FILE}`, site), retryDelay);
    if (listed) live = JSON.parse(listed.toString());
    else log(`${site} lists no older versions, so this release has no deltas`);
  } catch (error) {
    log(`No deltas: the older versions at ${site} could not be read (${error.message})`);
  }

  const names = await readdir(new URL("assets/", build));
  const history = {};
  await Promise.all(
    DICTIONARY_PATTERNS.map(async (pattern) => {
      const path = names
        .map((name) => `/assets/${name}`)
        .find((candidate) => dictionaryPattern(candidate) === pattern);
      if (!path) {
        log(`No file in the build matches ${pattern}`);
        return;
      }
      const current = await readFile(inBuild(path));
      const currentHash = sha256(current).toString("hex");
      const brotliBytes = (await stat(inBuild(`${path}.br`))).size;
      const older = listedVersions(live, pattern)
        .filter((version) => version.sha256 !== currentHash && version.path !== path)
        .slice(0, OLD_VERSIONS);

      const kept = await Promise.all(
        older.map(async (version) => {
          try {
            const copy = await download(new URL(`${version.path}.br`, site), retryDelay);
            if (!copy) throw new Error("the site no longer has it");
            const dictionary = await decompress(copy);
            if (sha256(dictionary).toString("hex") !== version.sha256) {
              throw new Error("its bytes are not the ones listed");
            }
            const delta = await encodeDelta(current, dictionary);
            if (!(await decodeDelta(delta, dictionary)).equals(current)) {
              throw new Error("its delta does not decode to this release's file");
            }
            const worthwhile = delta.length < brotliBytes * WORTHWHILE_SHARE;
            if (worthwhile) {
              await writeWhole(inBuild(deltaPath(path, version.sha256)), delta, write);
            }
            // The next deploy reads it from this one, and so may a page still open on it.
            await writeWhole(inBuild(`${version.path}.br`), copy, write);
            log(
              `${path} from ${version.path}: ${delta.length} bytes, ${brotliBytes} as Brotli` +
                (worthwhile ? "" : " (not worth a delta)"),
            );
            return version;
          } catch (error) {
            log(`${path} has no delta from ${version.path}: ${error.message}`);
            return null;
          }
        }),
      );
      history[pattern] = [{ path, sha256: currentHash }, ...kept.filter(Boolean)];
    }),
  );
  const list = Buffer.from(JSON.stringify(history, null, 2) + "\n");
  await writeWhole(new URL(HISTORY_FILE, build), list, write);
}

if (import.meta.main) {
  const [build, site] = process.argv.slice(2);
  if (!build || !site) {
    throw new Error("Usage: bun deploy/site/deltas.mjs <build directory> <site address>");
  }
  try {
    await writeDeltas(new URL(`../../${build}/`, import.meta.url), site);
  } catch (error) {
    // A release goes out without deltas rather than not at all.
    console.warn(`No deltas: ${error.stack}`);
  }
}
