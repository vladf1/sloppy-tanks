// A command-line client for Roblox Studio's built-in MCP server (StudioMCP), so scripts
// and agents can drive the open Studio without an MCP-aware host.
//
//   bun roblox/tools/studio.ts tools                      list the server's tools
//   bun roblox/tools/studio.ts call <tool> '<json args>'  call one tool
//   bun roblox/tools/studio.ts luau <file|-> [Edit|Server|Client]
//   bun roblox/tools/studio.ts sync [--full]              push changed roblox/src scripts into the open place
//   bun roblox/tools/studio.ts shot <out.png>             capture the viewport

import { spawn } from "node:child_process";
import { mkdirSync, readFileSync, readdirSync, statSync, writeFileSync } from "node:fs";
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
  const roots = Object.values(SERVICE_ROOTS).map((target) => JSON.stringify(target)).join(", ");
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

async function main() {
  const [command, ...rest] = process.argv.slice(2);
  const client = new StudioClient();
  try {
    await client.start();
    let result: any;
    switch (command) {
      case "tools":
        result = await client.request("tools/list", {});
        for (const tool of result.tools) console.log(`${tool.name}: ${JSON.stringify(tool.inputSchema)}\n`);
        return;
      case "call":
        result = await client.call(rest[0], rest[1] ? JSON.parse(rest[1]) : {});
        break;
      case "luau": {
        const code = rest[0] === "-" || !rest[0] ? readFileSync(0, "utf8") : readFileSync(rest[0], "utf8");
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
        result = await client.call("execute_luau", { code: pruneChunk(scripts), datamodel_type: "Edit" });
        const next: Record<string, string> = {};
        for (const script of scripts) next[script.path.join(".")] = hashOf(script);
        mkdirSync(join(ROOT, "build"), { recursive: true });
        writeFileSync(SYNC_STATE, JSON.stringify(next));
        console.log(`${changed.length} of ${scripts.length} scripts changed`);
        break;
      }
      case "shot": {
        result = await client.call("screen_capture", rest[1] ? JSON.parse(rest[1]) : {});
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
        console.error("usage: studio.ts tools | call <tool> [json] | luau <file|-> [Edit|Server|Client] | sync | shot <out.png>");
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
