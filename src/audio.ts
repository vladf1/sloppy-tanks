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
  void complete.then((downloaded) => {
    if (!downloaded) return;
    // Any clips already requested on demand have been removed.
    for (const path of pending.keys()) {
      pending.set(
        path,
        download(path, false).catch(() => null),
      );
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
