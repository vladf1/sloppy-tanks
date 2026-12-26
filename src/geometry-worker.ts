// Reads and writes the geometry cache's files (`geometry-store.ts`) off the page's main
// thread, for `geometry-cache.ts`: the bytes it reads move to the page (transferred,
// not copied), and those the page stores move here.

import { readFile, writeFile } from "./geometry-store.ts";

/** `id` ties a reply to its request: a late one must not answer a newer request for the
 * same file. */
export type WorkerRequest =
  | { op: "read"; id: number; name: string }
  | { op: "write"; id: number; name: string; version: string; buffer: ArrayBuffer };

export type WorkerReply =
  | { op: "read"; id: number; name: string; buffer: ArrayBuffer | null }
  | { op: "write"; id: number; name: string; error?: string };

onmessage = async ({ data }: MessageEvent<WorkerRequest>) => {
  if (data.op === "read") {
    const buffer = await readFile(data.name).catch(() => null);
    const reply: WorkerReply = { op: "read", id: data.id, name: data.name, buffer };
    postMessage(reply, { transfer: buffer ? [buffer] : [] });
  } else {
    const reply: WorkerReply = { op: "write", id: data.id, name: data.name };
    await writeFile(data.name, data.version, data.buffer).catch((error) => {
      reply.error = String(error);
    });
    postMessage(reply);
  }
};
