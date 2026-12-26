// A standard shot and its first contacts need to be playable before the
// rest of the mix. Keep these independent so the first shot can finish first.
const combat = [
  "audio/shot.mp3",
  "audio/impact.mp3",
  "audio/hit.mp3",
  "audio/shot-heavy.mp3",
  "audio/shot-crack.mp3",
  "audio/impact-dull.mp3",
  "audio/explosion.mp3",
];

// Leave the connection to the game binary, then fetch short clips while the
// engine starts. A gesture can request a clip before the progress reader finishes.
export function prepareSounds(assets: Record<string, string>, complete: Promise<boolean>) {
  const pending = new Map<string, Promise<ArrayBuffer | null> | undefined>();
  const score = /^audio\/(?:garage|battle(?:-[^/]+)?)\.mp3$/;
  async function download(path: string, retry: boolean) {
    if (!assets[path]) throw new Error(path);
    const response = await fetch(assets[path], {
      priority: score.test(path) ? "low" : "auto",
      cache: retry ? "reload" : "default",
    });
    if (!response.ok) throw new Error(`HTTP ${response.status} for ${path}`);
    return response.arrayBuffer();
  }
  for (const path of Object.keys(assets)) {
    if (path.startsWith("audio/") && !score.test(path)) pending.set(path, undefined);
  }
  function preload(path: string) {
    if (!pending.has(path)) return;
    const bytes = download(path, false).catch(() => null);
    pending.set(path, bytes);
    return bytes;
  }
  void complete.then(async (downloaded) => {
    if (!downloaded) return;
    await Promise.all(combat.map(preload));
    // A gesture during the first batch starts decoding immediately. Those
    // requests bypass the wait and remove their entries before this pass.
    for (const [path, bytes] of pending) {
      if (!bytes) preload(path);
    }
  });
  return async (context: AudioContext, path: string, retry: boolean) => {
    const preload = pending.get(path);
    pending.delete(path); // decodeAudioData consumes the buffer.
    const bytes = (await preload) ?? (await download(path, retry || !!preload));
    return context.decodeAudioData(bytes);
  };
}

export function resumeAudio(context: AudioContext) {
  if (context.state !== "running" && context.state !== "closed") {
    void context.resume().catch((error) => console.warn("Audio resume failed", error));
  }
}
