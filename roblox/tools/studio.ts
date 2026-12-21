// A command-line client for Roblox Studio's built-in MCP server (StudioMCP), so scripts
// and agents can drive the open Studio without an MCP-aware host.
//
//   bun roblox/tools/studio.ts tools                      list the server's tools
//   bun roblox/tools/studio.ts call <tool> '<json args>'  call one tool
//   bun roblox/tools/studio.ts luau <file|-> [Edit|Server|Client]
//   bun roblox/tools/studio.ts sync [--full]              push changed roblox/src scripts and build/meshes
//                                                        groups into the open place
//   bun roblox/tools/studio.ts sync --full --scripts-only  refresh scripts in a local build
//   bun roblox/tools/studio.ts shot <out.png>             capture the client viewport
//
// STUDIO_SLOT=<n>, STUDIO_NAME=<part of the place's name> or STUDIO_ID=<id> picks the
// Studio when several are open (studio-slots.ts); none drives slot 1, the published place.

import { spawn } from "node:child_process";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  readdirSync,
  statSync,
  utimesSync,
  writeFileSync,
} from "node:fs";
import { join, relative } from "node:path";

const STUDIO_MCP = "/Applications/RobloxStudio.app/Contents/MacOS/StudioMCP";
const ROOT = join(import.meta.dir, "..");
const CALL_TIMEOUT_MS = 180_000;

type Pending = { resolve: (value: any) => void; reject: (error: Error) => void };

export class StudioClient {
  private child = spawn(STUDIO_MCP, [], { stdio: ["pipe", "pipe", "inherit"] });
  private buffer = "";
  private nextId = 1;
  private pending = new Map<number, Pending>();

  constructor() {
    this.child.stdout.setEncoding("utf8");
    this.child.stdout.on("data", (chunk: string) => {
      this.buffer += chunk;
      let newline: number;
      while ((newline = this.buffer.indexOf("\n")) >= 0) {
        const line = this.buffer.slice(0, newline).trim();
        this.buffer = this.buffer.slice(newline + 1);
        if (line) this.receive(line);
      }
    });
  }

  private receive(line: string) {
    let message: any;
    try {
      message = JSON.parse(line);
    } catch {
      return;
    }
    const waiting = message.id !== undefined && this.pending.get(message.id);
    if (!waiting) return;
    this.pending.delete(message.id);
    if (message.error) waiting.reject(new Error(JSON.stringify(message.error)));
    else waiting.resolve(message.result);
  }

  request(method: string, params: unknown): Promise<any> {
    const id = this.nextId++;
    this.child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n");
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      setTimeout(() => {
        if (this.pending.delete(id)) reject(new Error(`${method} timed out`));
      }, CALL_TIMEOUT_MS);
    });
  }

  async start() {
    await this.request("initialize", {
      protocolVersion: "2025-06-18",
      capabilities: {},
      clientInfo: { name: "sloppy-tanks-roblox", version: "1.0.0" },
    });
    this.child.stdin.write(
      JSON.stringify({ jsonrpc: "2.0", method: "notifications/initialized" }) + "\n",
    );
  }

  async studios(): Promise<Studio[]> {
    const result = await this.request("tools/call", { name: "list_roblox_studios", arguments: {} });
    try {
      const parsed = JSON.parse(textOf(result));
      return Array.isArray(parsed) ? parsed : (parsed.studios ?? []);
    } catch {
      return [];
    }
  }

  // The Studio this command drives (see `pickStudio`), looked up once.
  private selected?: Promise<Studio>;
  studio(): Promise<Studio> {
    this.selected ??= this.studios().then(pickStudio);
    return this.selected;
  }

  async call(name: string, args: Record<string, unknown>) {
    if (name !== "list_roblox_studios" && args.studio_id === undefined) {
      args = { studio_id: (await this.studio()).id, ...args };
    }
    return this.request("tools/call", { name, arguments: args });
  }

  close() {
    this.child.kill();
  }
}

// One open Studio, as list_roblox_studios describes it: `file` is set for a place opened
// from a local file, `persistedToCloud` for the published place.
type Studio = { id: string; name?: string | null; file?: string; persistedToCloud?: boolean };

// Several Studios can run at once (studio-slots.ts), each an agent's own. Slot 1 is the
// published place; slot N > 1 is a local copy, SloppyTanks-slot<N>.rbxl. A command picks
// its Studio by STUDIO_SLOT, STUDIO_NAME (part of the place's name) or STUDIO_ID, and
// otherwise drives slot 1, so a command that names none never lands in someone's slot.
export const SLOTS_DIR = process.env.STUDIO_SLOTS_DIR ?? join(ROOT, "build", "studio-slots");
export const slotPlace = (slot: number) => `SloppyTanks-slot${slot}.rbxl`;
export const slotLock = (slot: number) => join(SLOTS_DIR, `slot${slot}.lock`);

export function slotOf(studio: Studio): number | undefined {
  if (studio.persistedToCloud) return 1;
  // Studio may be listed before it reports the name of the opening file.
  const match = (studio.file ?? studio.name ?? "").match(/^SloppyTanks-slot(\d+)\.rbxl$/);
  return match ? Number(match[1]) : undefined;
}

function pickStudio(studios: Studio[]): Studio {
  const { STUDIO_ID, STUDIO_NAME, STUDIO_SLOT } = process.env;
  let found: Studio[];
  let wanted: string;
  if (STUDIO_ID) {
    found = studios.filter((studio) => studio.id === STUDIO_ID);
    wanted = `STUDIO_ID=${STUDIO_ID}`;
  } else if (STUDIO_NAME) {
    const part = STUDIO_NAME.toLowerCase();
    found = studios.filter((studio) => studio.name?.toLowerCase().includes(part));
    wanted = `STUDIO_NAME=${STUDIO_NAME}`;
  } else {
    const slot = Number(STUDIO_SLOT ?? 1);
    found = studios.filter((studio) => slotOf(studio) === slot);
    // With one Studio open, that one is slot 1 whatever it holds (a built place file).
    if (STUDIO_SLOT === undefined && found.length === 0 && studios.length === 1) found = studios;
    wanted = STUDIO_SLOT === undefined ? "slot 1 (no STUDIO_SLOT)" : `STUDIO_SLOT=${slot}`;
  }
  if (found.length === 1) return found[0];
  const open = studios.map((studio) => `  ${studio.id}  ${studio.name}`).join("\n") || "  none";
  throw new Error(
    `${found.length === 0 ? "no" : "more than one"} Studio for ${wanted}; open:\n${open}`,
  );
}

// Marks the claimed slot's lock as in use, so studio-slots.ts does not count it stale.
function touchSlotLock() {
  const slot = process.env.STUDIO_SLOT;
  if (!slot) return;
  const now = new Date();
  try {
    utimesSync(slotLock(Number(slot)), now, now);
  } catch {
    // No claim to mark: the slot was released, or the Studio was picked another way.
  }
}

function textOf(result: any): string {
  return (result?.content ?? [])
    .filter((part: any) => part.type === "text")
    .map((part: any) => part.text)
    .join("\n");
}

// The place's scripts, as Rojo would map them: a folder per service, `.server.luau` a
// Script, `.client.luau` a LocalScript, any other `.luau` a ModuleScript, `init.*` the
// folder's own script.
const SERVICE_ROOTS: Record<string, string> = {
  "src/server": "ServerScriptService.SloppyTanks",
  "src/client": "StarterPlayer.StarterPlayerScripts.SloppyTanks",
  "src/shared": "ReplicatedStorage.Shared",
  "src/meshes": "ServerStorage.MeshIndexes",
  "src/first": "ReplicatedFirst.SloppyTanks",
};

type ScriptFile = { path: string[]; className: string; source: string };

function collectScripts(): ScriptFile[] {
  const scripts: ScriptFile[] = [];
  for (const [dir, target] of Object.entries(SERVICE_ROOTS)) {
    const base = join(ROOT, dir);
    if (!existsSync(base)) continue;
    const walk = (folder: string) => {
      // A folder's init script first: it becomes the folder's own instance, which its
      // siblings then sit under.
      const entries = readdirSync(folder).sort((a, b) =>
        a.startsWith("init.") ? -1 : b.startsWith("init.") ? 1 : a < b ? -1 : a > b ? 1 : 0,
      );
      for (const entry of entries) {
        const full = join(folder, entry);
        if (statSync(full).isDirectory()) {
          walk(full);
          continue;
        }
        const match = entry.match(/^(.*?)(\.server|\.client)?\.luau$/);
        if (!match) continue;
        const [, name, kind] = match;
        const parts = relative(base, folder).split("/").filter(Boolean);
        const path = [...target.split("."), ...parts];
        if (name !== "init") path.push(name);
        const className =
          kind === ".server" ? "Script" : kind === ".client" ? "LocalScript" : "ModuleScript";
        scripts.push({ path, className, source: readFileSync(full, "utf8") });
      }
    };
    walk(base);
  }
  return scripts;
}

function luauString(text: string): string {
  let level = 0;
  while (text.includes(`]${"=".repeat(level)}]`)) level++;
  const eq = "=".repeat(level);
  return `[${eq}[\n${text}]${eq}]`;
}

const RESOLVE = [
  "local function resolve(path, className, leaf)",
  "  local node = game:GetService(path[1])",
  "  for i = 2, #path do",
  "    local name = path[i]",
  "    local child = node:FindFirstChild(name)",
  "    local want = (i == #path and leaf) and className or 'Folder'",
  // Only a leaf of the wrong class is replaced: existing containers on the way
  // (services' own children such as StarterPlayerScripts) stay, and so do a module's
  // children when it is rewritten.
  "    if child and i == #path and child.ClassName ~= want then",
  "      local replacement = Instance.new(want) replacement.Name = name",
  "      for _, kid in child:GetChildren() do kid.Parent = replacement end",
  "      child:Destroy() replacement.Parent = node child = replacement",
  "    end",
  "    if not child then child = Instance.new(want) child.Name = name child.Parent = node end",
  "    node = child",
  "  end",
  "  return node",
  "end",
];

// Luau chunks that write `scripts` into the open place, at most about BATCH_CHARS of
// source each (one huge chunk overwhelms the MCP bridge).
const BATCH_CHARS = 4_000_000;
function syncChunks(scripts: ScriptFile[]): string[] {
  const chunks: string[] = [];
  let lines: string[] = [];
  let size = 0;
  const flush = () => {
    if (lines.length === 0) return;
    chunks.push([...RESOLVE, ...lines, `return "wrote ${lines.length / 2} scripts"`].join("\n"));
    lines = [];
    size = 0;
  };
  for (const script of scripts) {
    if (size + script.source.length > BATCH_CHARS) flush();
    lines.push(
      `do local s = resolve({ ${script.path.map((name) => JSON.stringify(name)).join(", ")} }, ${JSON.stringify(script.className)}, true)`,
      `s.Source = ${luauString(script.source)} end`,
    );
    size += script.source.length;
  }
  flush();
  return chunks;
}

// A Luau chunk that removes scripts under the managed roots that are no longer on disk,
// and the folders they leave empty.
function pruneChunk(scripts: ScriptFile[]): string {
  const keep = scripts.map((script) => JSON.stringify(script.path.join("."))).join(",\n");
  const roots = Object.values(SERVICE_ROOTS)
    .map((target) => JSON.stringify(target))
    .join(", ");
  return [
    `local keep = {} for _, path in { ${keep} } do keep[path] = true end`,
    "local removed = 0",
    "local function pathOf(instance)",
    "  local names = {}",
    "  while instance and instance ~= game do table.insert(names, 1, instance.Name) instance = instance.Parent end",
    "  return table.concat(names, '.')",
    "end",
    `for _, target in { ${roots} } do`,
    "  local node = game",
    "  for name in string.gmatch(target, '[^.]+') do node = node and node:FindFirstChild(name) end",
    "  if node then",
    "    for _, child in node:GetDescendants() do",
    "      if child:IsA('LuaSourceContainer') and not keep[pathOf(child)] then child:Destroy() removed += 1 end",
    "    end",
    "    for _, child in node:GetDescendants() do",
    "      if child:IsA('Folder') and #child:GetDescendants() == 0 then child:Destroy() end",
    "    end",
    "  end",
    "end",
    "return 'removed ' .. removed .. ' stale scripts'",
  ].join("\n");
}

// What each open Studio's place was last synced with, so unchanged scripts are not sent
// again. Keyed by the Studio's id, which lasts as long as its process: a reopened Studio
// gets a new one, so its first sync sends everything.
const syncState = (studio: Studio) => join(ROOT, "build", "sync-state", `${studio.id}.json`);
function hashOf(script: ScriptFile): string {
  return `${script.className}:${Bun.hash(script.source).toString(16)}`;
}

// The meshes' bytes: binary models the exporter writes (build/meshes/<group>.rbxm, each
// one Folder), kept in the place as ServerStorage.MeshBytes.<group>, which never
// replicates. Studio fetches each changed file as raw bytes from a server this command
// runs on localhost and turns it into instances itself, so no file passes through Luau
// source.
const MESH_BYTES = join(ROOT, "build", "meshes");
const MESH_STORE = "MeshBytes";
const MESH_PORT = Number(process.env.MESH_PORT ?? 80);

type MeshFile = { name: string; path: string; hash: string };

// Groups uploaded as Roblox models (roblox/assets/models.json, upload-models.ts): the
// place loads those from Roblox, so their bytes stay out of it (and a sync removes them).
// The groups whose uploaded model holds the meshes their module indexes now: the
// manifest's `module` is the module's `hash` the upload was made from. A group exported
// again since builds from its bytes until it is uploaded again (MeshData checks the same).
function uploadedGroups(): Set<string> {
  try {
    const manifest = JSON.parse(readFileSync(join(ROOT, "assets", "models.json"), "utf8"));
    const groups = Object.entries(manifest.groups ?? {}) as [string, { module?: string }][];
    return new Set(
      groups
        .filter(([name, entry]) => entry.module !== undefined && entry.module === moduleHash(name))
        .map(([name]) => name),
    );
  } catch {
    return new Set();
  }
}

// The `hash` of mesh group `name`'s generated module (src/meshes/<name>.luau).
function moduleHash(name: string): string | undefined {
  try {
    const source = readFileSync(join(ROOT, "src", "meshes", `${name}.luau`), "utf8");
    return /^\thash = "([0-9a-f]+)",$/m.exec(source)?.[1];
  } catch {
    return undefined;
  }
}

export function collectMeshFiles(): MeshFile[] {
  let entries: string[] = [];
  try {
    entries = readdirSync(MESH_BYTES);
  } catch {
    return [];
  }
  const uploaded = uploadedGroups();
  // An uploaded group keeps only its data chunks (`<group>.data.rbxm`, its placements),
  // when it has any; another group keeps all its bytes.
  return entries
    .filter((entry) => entry.endsWith(".rbxm") && !entry.endsWith(".data.rbxm"))
    .map((entry) => entry.slice(0, -".rbxm".length))
    .sort()
    .flatMap((name) => {
      const file = uploaded.has(name) ? `${name}.data.rbxm` : `${name}.rbxm`;
      if (!entries.includes(file)) return [];
      const path = join(MESH_BYTES, file);
      return [{ name, path, hash: Bun.hash(readFileSync(path)).toString(16) }];
    });
}

// A Luau chunk that loads each of `urls` (one binary model per group) into
// ServerStorage.MeshBytes, replacing the group of the same name, and reports how long
// each step took. One chunk for every group: each Studio MCP call costs about 0.18 s.
function loadMeshChunk(urls: string[]): string {
  return [
    "local HttpService = game:GetService('HttpService')",
    "local SerializationService = game:GetService('SerializationService')",
    "local ServerStorage = game:GetService('ServerStorage')",
    `local store = ServerStorage:FindFirstChild(${JSON.stringify(MESH_STORE)})`,
    "if not store then",
    `  store = Instance.new('Folder') store.Name = ${JSON.stringify(MESH_STORE)} store.Parent = ServerStorage`,
    "end",
    "local lines = {}",
    `for _, url in { ${urls.map((url) => JSON.stringify(url)).join(", ")} } do`,
    "  local started = os.clock()",
    "  local body = HttpService:GetAsync(url, true)",
    "  local fetched = os.clock()",
    "  local folder = SerializationService:DeserializeInstancesAsync(buffer.fromstring(body))[1]",
    "  local old = store:FindFirstChild(folder.Name)",
    "  if old then old:Destroy() end",
    "  folder.Parent = store",
    "  table.insert(lines, string.format('%s: %d bytes fetched in %.2f s, loaded in %.2f s (%d pages)',",
    "    folder.Name, #body, fetched - started, os.clock() - fetched, #folder:GetChildren()))",
    "end",
    "return table.concat(lines, '\\n')",
  ].join("\n");
}

// A Luau chunk that removes groups from ServerStorage.MeshBytes that are no longer on
// disk.
function pruneMeshChunk(files: MeshFile[]): string {
  const keep = files.map((file) => JSON.stringify(file.name)).join(", ");
  return [
    `local keep = {} for _, name in { ${keep} } do keep[name] = true end`,
    `local store = game:GetService('ServerStorage'):FindFirstChild(${JSON.stringify(MESH_STORE)})`,
    "local removed = 0",
    "for _, child in (if store then store:GetChildren() else {}) do",
    "  if not keep[child.Name] then child:Destroy() removed += 1 end",
    "end",
    "return 'removed ' .. removed .. ' stale mesh groups'",
  ].join("\n");
}

// The Studio MCP's HTTP allowlist (Assistant Settings → MCP Permissions) matches
// `127.0.0.1` with no port, so the files go out on port 80, which only one process can
// hold. Every sync, from any worktree and for any Studio, therefore shares one file
// server: the first sync that finds none starts it (`serve-meshes`, detached), each sync
// registers its files with it by content hash, and it quits once idle. A file is served
// under its hash and only while its bytes still have that hash, so syncs of different
// exports never hand a Studio the wrong group.
const MESH_SERVER = "sloppy-mesh-server 1";
const MESH_SERVER_IDLE_MS = 10 * 60_000;
const MESH_SERVER_WAIT_MS = 90_000;
const meshOrigin = `http://127.0.0.1${MESH_PORT === 80 ? "" : `:${MESH_PORT}`}`;

function serveMeshes() {
  const registered = new Map<string, string>(); // hash → path
  let lastRequest = Date.now();
  // macOS lets a user bind a port below 1024 only on every interface, so requests from
  // anywhere but this machine are refused.
  const server = Bun.serve({
    hostname: "0.0.0.0",
    port: MESH_PORT,
    async fetch(request, server) {
      lastRequest = Date.now();
      const from = server.requestIP(request)?.address ?? "";
      if (from !== "127.0.0.1" && from !== "::1" && from !== "::ffff:127.0.0.1") {
        return new Response("forbidden", { status: 403 });
      }
      const { pathname } = new URL(request.url);
      if (pathname === "/health") return new Response(MESH_SERVER);
      if (pathname === "/register" && request.method === "POST") {
        const files = (await request.json()) as { path: string; hash: string }[];
        for (const { path, hash } of files) {
          if (!path.endsWith(".rbxm")) return new Response("not a model", { status: 400 });
          registered.set(hash, path);
        }
        return new Response("ok");
      }
      const hash = pathname.match(/^\/([0-9a-f]+)\.rbxm$/)?.[1];
      const path = hash && registered.get(hash);
      if (!path) return new Response("not found", { status: 404 });
      const bytes = await Bun.file(path).bytes();
      if (Bun.hash(bytes).toString(16) !== hash) {
        return new Response("changed since registered", { status: 409 });
      }
      return new Response(bytes, { headers: { "Content-Type": "application/octet-stream" } });
    },
  });
  console.log(`serving meshes on ${server.url}`);
  setInterval(() => {
    if (Date.now() - lastRequest > MESH_SERVER_IDLE_MS) process.exit(0);
  }, 10_000);
}

async function meshServerUp(): Promise<boolean> {
  try {
    const response = await fetch(`${meshOrigin}/health`, { signal: AbortSignal.timeout(2_000) });
    return (await response.text()) === MESH_SERVER;
  } catch {
    return false;
  }
}

// Starts the shared server if none answers, and waits (bounded) until one does. The port
// can be held briefly by another sync's server starting, or by an older studio.ts that
// served it for the length of its own sync.
async function ensureMeshServer() {
  const deadline = Date.now() + MESH_SERVER_WAIT_MS;
  let startedAt = 0;
  while (!(await meshServerUp())) {
    if (Date.now() > deadline) throw new Error(`no mesh server on ${meshOrigin}`);
    if (Date.now() - startedAt > 5_000) {
      startedAt = Date.now();
      spawn(process.execPath, [import.meta.path, "serve-meshes"], {
        detached: true,
        stdio: "ignore",
      }).unref();
    }
    await Bun.sleep(250);
  }
}

// Sends the changed mesh files into the open place; returns false if one failed.
async function syncMeshFiles(
  client: StudioClient,
  files: MeshFile[],
  state: Record<string, string>,
): Promise<boolean> {
  const changed = files.filter((file) => state[`bytes:${file.name}`] !== file.hash);
  if (changed.length > 0) {
    await ensureMeshServer();
    const registered = await fetch(`${meshOrigin}/register`, {
      method: "POST",
      body: JSON.stringify(changed.map(({ path, hash }) => ({ path, hash }))),
    });
    if (!registered.ok) throw new Error(`mesh server: ${await registered.text()}`);
    const started = performance.now();
    const urls = changed.map((file) => `${meshOrigin}/${file.hash}.rbxm`);
    const loaded = await client.call("execute_luau", {
      code: loadMeshChunk(urls),
      datamodel_type: "Edit",
    });
    if (loaded?.isError) {
      console.error(textOf(loaded));
      return false;
    }
    console.log(textOf(loaded));
    console.log(`loaded in ${((performance.now() - started) / 1000).toFixed(2)} s`);
  }
  const pruned = await client.call("execute_luau", {
    code: pruneMeshChunk(files),
    datamodel_type: "Edit",
  });
  console.log(textOf(pruned));
  console.log(`${changed.length} of ${files.length} mesh groups changed`);
  return true;
}

async function main() {
  const [command, ...rest] = process.argv.slice(2);
  if (command === "serve-meshes") return serveMeshes();
  touchSlotLock();
  const client = new StudioClient();
  try {
    await client.start();
    let result: any;
    switch (command) {
      case "tools":
        result = await client.request("tools/list", {});
        for (const tool of result.tools)
          console.log(`${tool.name}: ${JSON.stringify(tool.inputSchema)}\n`);
        return;
      case "call":
        result = await client.call(rest[0], rest[1] ? JSON.parse(rest[1]) : {});
        break;
      case "luau": {
        const code =
          rest[0] === "-" || !rest[0] ? readFileSync(0, "utf8") : readFileSync(rest[0], "utf8");
        result = await client.call("execute_luau", { code, datamodel_type: rest[1] ?? "Edit" });
        break;
      }
      case "sync": {
        // `sync --full` resends everything (after reopening the place or Studio).
        const scripts = collectScripts();
        const stateFile = syncState(await client.studio());
        let state: Record<string, string> = {};
        if (!rest.includes("--full")) {
          try {
            state = JSON.parse(readFileSync(stateFile, "utf8"));
          } catch {
            // Never synced: send everything.
          }
        }
        const changed = scripts.filter((script) => state[script.path.join(".")] !== hashOf(script));
        for (const code of syncChunks(changed)) {
          const written = await client.call("execute_luau", { code, datamodel_type: "Edit" });
          if (written?.isError) {
            console.error(textOf(written));
            process.exitCode = 1;
            return;
          }
          console.log(textOf(written));
        }
        result = await client.call("execute_luau", {
          code: pruneChunk(scripts),
          datamodel_type: "Edit",
        });
        const next: Record<string, string> = {};
        for (const script of scripts) next[script.path.join(".")] = hashOf(script);
        mkdirSync(join(ROOT, "build", "sync-state"), { recursive: true });
        writeFileSync(stateFile, JSON.stringify(next));
        console.log(`${changed.length} of ${scripts.length} scripts changed`);
        // A local Rojo slot already contains the exported groups. Studio can
        // reject even loopback HTTP. Never mark unsent mesh bytes as synced.
        if (rest.includes("--scripts-only")) break;
        const files = collectMeshFiles();
        const synced = await syncMeshFiles(client, files, state);
        for (const file of files) {
          // A group that failed keeps its old hash, so the next sync sends it again.
          const before = state[`bytes:${file.name}`];
          next[`bytes:${file.name}`] = synced ? file.hash : before;
        }
        writeFileSync(stateFile, JSON.stringify(next));
        if (!synced) process.exitCode = 1;
        break;
      }
      case "shot": {
        // screen_capture needs an id of its own for each capture.
        const options = rest[1] ? JSON.parse(rest[1]) : {};
        result = await client.call("screen_capture", {
          capture_id: `ScreenCapture_${Date.now()}`,
          datamodel_type: "Client",
          ...options,
        });
        const image = (result?.content ?? []).find((part: any) => part.type === "image");
        if (image && rest[0]) {
          writeFileSync(rest[0], Buffer.from(image.data, "base64"));
          console.log(`saved ${rest[0]}`);
        }
        const text = textOf(result);
        if (text) console.log(text);
        return;
      }
      default:
        console.error(
          "usage: studio.ts tools | call <tool> [json] | luau <file|-> [Edit|Server|Client] | sync [--full] | shot <out.png>",
        );
        process.exitCode = 2;
        return;
    }
    const text = textOf(result);
    console.log(text || JSON.stringify(result, null, 2));
    if (result?.isError) process.exitCode = 1;
  } catch (error) {
    console.error((error as Error).message);
    process.exitCode = 1;
  } finally {
    client.close();
  }
}

if (import.meta.main) {
  await main();
  // Pending request timers would otherwise hold the process open for minutes; the mesh
  // server alone stays.
  if (process.argv[2] !== "serve-meshes") process.exit(process.exitCode ?? 0);
}
