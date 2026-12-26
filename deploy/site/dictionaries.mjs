// The files a release renames when their contents change, which a returning player
// already has the last version of. The browser keeps each as a compression dictionary
// (RFC 9842) and offers it for the next release's file, and the Worker (worker.mjs)
// answers with only the difference where the deploy wrote one (deltas.mjs).

/** The files' addresses, as the match patterns their responses carry: each covers every
 * release's hashed name of one file, and no other file. */
export const DICTIONARY_PATTERNS = [
  "/assets/sloppy-tanks_bg-*.wasm",
  "/assets/sloppy-tanks-webgl_bg-*.wasm",
  "/assets/webgpu-*.json",
  "/assets/webgl-*.json",
];

/** The pattern of the file at `path`, or undefined for a file that is no dictionary. */
export function dictionaryPattern(path) {
  return DICTIONARY_PATTERNS.find((pattern) => {
    const [start, end] = pattern.split("*");
    const hash = path.slice(start.length, -end.length);
    return path === start + hash + end && /^[\w-]+$/.test(hash);
  });
}

/** Where the site keeps the difference between the file at `path` and the older version
 * of it with this SHA-256 (in hex). */
export const deltaPath = (path, dictionaryHash) => `${path}.${dictionaryHash}.dcb`;
