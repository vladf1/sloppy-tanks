// A command-line client for Roblox Studio's built-in MCP server (StudioMCP), so scripts
// and agents can drive the open Studio without an MCP-aware host.
//
//   bun roblox/tools/studio.ts tools                      list the server's tools
//   bun roblox/tools/studio.ts call <tool> '<json args>'  call one tool
//   bun roblox/tools/studio.ts luau <file|-> [Edit|Server|Client]
//   bun roblox/tools/studio.ts sync [--full]              push changed roblox/src scripts and build/meshes
//                                                        groups into the open place
//   bun roblox/tools/studio.ts shot <out.png>             capture the viewport

import { spawn } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, readdirSync, statSync, writeFileSync } from "node:fs";
import { join, relative } from "node:path";

const STUDIO_MCP = "/Applications/RobloxStudio.app/Contents/MacOS/StudioMCP";
const ROOT = join(import.meta.dir, "..");
const CALL_TIMEOUT_MS = 180_000;

type Pending = { resolve: (value: any) => void; reject: (error: Error) => void };

class StudioClient {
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

  async studioId(): Promise<string | undefined> {
    const result = await this.request("tools/call", { name: "list_roblox_studios", arguments: {} });
    const text = textOf(result);
    const match = text.match(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/i);
    if (match) return match[0];
    try {
      const parsed = JSON.parse(text);
      const list = Array.isArray(parsed) ? parsed : (parsed.studios ?? parsed.instances ?? []);
      return list[0]?.studio_id ?? list[0]?.id;
    } catch {
      return undefined;
    }
  }

  async call(name: string, args: Record<string, unknown>) {
    if (name !== "list_roblox_studios" && args.studio_id === undefined) {
      const id = process.env.STUDIO_ID ?? (await this.studioId());
      if (id) args = { studio_id: id, ...args };
    }
    return this.request("tools/call", { name, arguments: args });
  }

  close() {
    this.child.kill();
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
  "src/first": "ReplicatedFirst.SloppyTanks",
};

type ScriptFile = { path: string[]; className: string; source: string };

function collectScripts(): ScriptFile[] {
  const scripts: ScriptFile[] = [];
  for (const [dir, target] of Object.entries(SERVICE_ROOTS)) {
    const base = join(ROOT, dir);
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

// What the open place was last synced with, so unchanged scripts are not sent again.
const SYNC_STATE = join(ROOT, "build", "sync-state.json");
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
// A map's cover keeps its bytes while the map has houses (Meshes/Ruins_<map>): a house
// comes apart by splitting its mesh's own triangles (HouseCollapse, MeshData.splitChunk).
function uploadedGroups(): Set<string> {
  try {
    const manifest = JSON.parse(readFileSync(join(ROOT, "assets", "models.json"), "utf8"));
    const ruins = (group: string) =>
      group.startsWith("Cover_") &&
      existsSync(join(ROOT, "src", "shared", "Meshes", `Ruins_${group.slice("Cover_".length)}.luau`));
    return new Set(Object.keys(manifest.groups ?? {}).filter((group) => !ruins(group)));
  } catch {
    return new Set();
  }
}

function collectMeshFiles(): MeshFile[] {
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

// Sends the changed mesh files into the open place; returns false if one failed.
async function syncMeshFiles(
  client: StudioClient,
  files: MeshFile[],
  state: Record<string, string>,
): Promise<boolean> {
  const changed = files.filter((file) => state[`bytes:${file.name}`] !== file.hash);
  if (changed.length > 0) {
    const byName = new Map(changed.map((file) => [`/${file.name}.rbxm`, file.path]));
    // The Studio MCP's HTTP allowlist (Assistant Settings → MCP Permissions) matches
    // `127.0.0.1` with no port, so the files go out on port 80. macOS lets a user bind
    // a port below 1024 only on every interface, so requests from anywhere but this
    // machine are refused.
    const server = Bun.serve({
      hostname: "0.0.0.0",
      port: MESH_PORT,
      fetch(request, server) {
        const from = server.requestIP(request)?.address ?? "";
        if (from !== "127.0.0.1" && from !== "::1" && from !== "::ffff:127.0.0.1") {
          return new Response("forbidden", { status: 403 });
        }
        const path = byName.get(new URL(request.url).pathname);
        return path
          ? new Response(Bun.file(path), {
              headers: { "Content-Type": "application/octet-stream" },
            })
          : new Response("not found", { status: 404 });
      },
    });
    try {
      const started = performance.now();
      const port = MESH_PORT === 80 ? "" : `:${MESH_PORT}`;
      const urls = changed.map((file) => `http://127.0.0.1${port}/${file.name}.rbxm`);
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
    } finally {
      server.stop(true);
    }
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
        let state: Record<string, string> = {};
        if (rest[0] !== "--full") {
          try {
            state = JSON.parse(readFileSync(SYNC_STATE, "utf8"));
          } catch {}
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
        mkdirSync(join(ROOT, "build"), { recursive: true });
        writeFileSync(SYNC_STATE, JSON.stringify(next));
        console.log(`${changed.length} of ${scripts.length} scripts changed`);
        const files = collectMeshFiles();
        const synced = await syncMeshFiles(client, files, state);
        for (const file of files) {
          // A group that failed keeps its old hash, so the next sync sends it again.
          const before = state[`bytes:${file.name}`];
          next[`bytes:${file.name}`] = synced ? file.hash : before;
        }
        writeFileSync(SYNC_STATE, JSON.stringify(next));
        if (!synced) process.exitCode = 1;
        break;
      }
      case "shot": {
        // screen_capture needs an id of its own for each capture.
        const options = rest[1] ? JSON.parse(rest[1]) : {};
        result = await client.call("screen_capture", {
          capture_id: `ScreenCapture_${Date.now()}`,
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
          "usage: studio.ts tools | call <tool> [json] | luau <file|-> [Edit|Server|Client] | sync | shot <out.png>",
        );
        process.exitCode = 2;
        return;
    }
    const text = textOf(result);
    console.log(text || JSON.stringify(result, null, 2));
    if (result?.isError) process.exitCode = 1;
  } finally {
    client.close();
  }
}

await main();
// Pending request timers would otherwise hold the process open for minutes.
process.exit(process.exitCode ?? 0);
