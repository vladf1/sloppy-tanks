# Sloppy Tanks for Roblox

A Roblox fork of Sloppy Tanks, written in Luau and kept apart from the Rust game: nothing
here is built, linted or tested by the repository's `bun run check`, and nothing outside
`roblox/` depends on it. The balance, every level's layout, the pickups and the camera
and feel rules are ported from `crates/core` (each module names its source); the layouts
are generated from the Rust code itself (`src/shared/LevelData.luau`).

## What it plays

Team Battle: six a side, players first and bots filling the seats, first to 100 kills or the
higher score after five minutes, next-kill overtime on a timed tie. The maps rotate each round:
Pine Village (destructible trees, fences, cottages and the watchtower), Harbor Havoc (container
rows with breakable cargo plugs), Dusty Dig (rock islands, dragon's teeth, hedgehogs and
crate-plugged cuts) and the Neighborhood (suburban streets, houses and yard walls), each with
exploding drums. The extra levels, the Stress Grid and the Scrap Yard (fifteen a side,
near-invulnerable players, boosted pickups; the Scrap Yard's cover rebuilds in place), join the
rotation when the server's Workspace has the attribute `ExtraLevels = true`; `Level = "<map
id>"` (Village, Harbor, Quarry, Neighborhood, StressTest, Superstress) holds every round on one
level, for testing it. Skipper, Bruiser and Big Rig; Standard,
Spread, Rocket, Ricochet and Piercing rounds; mines; rapid fire, speed, shield and repair
crates, and the rare laser defense at the centre; Veteran, Elite and Heroic ranks.

| Control              | Action                                    |
| -------------------- | ----------------------------------------- |
| WASD / arrows        | Steer toward a screen direction           |
| Mouse                | Aim the turret                            |
| Hold left click      | Fire                                      |
| Right click / F      | Drop a mine                               |
| 1–5, Q / E, wheel    | Select or cycle ammunition                |
| Shift + wheel        | Zoom                                      |
| T                    | Pick another tank (applies next life)     |
| Gamepad              | Left stick drive, right stick aim, R2 fire, L2 mine, L1/R1 ammo |
| Touch                | Left third: drive stick; touch the field to aim and fire |

## Layout

| Path                         | Becomes in the place                               | Owns                                                     |
| ---------------------------- | -------------------------------------------------- | -------------------------------------------------------- |
| `src/shared/`                | `ReplicatedStorage.Shared`                         | `Config` (balance), `Layout` (maps), `Driving`, `TankModel`, `Net` |
| `src/server/`                | `ServerScriptService.SloppyTanks`                  | `Main` loop, `Match`, `Tanks`, `Weapons`, `Pickups`, `Bots`, `Arena` |
| `src/client/`                | `StarterPlayer.StarterPlayerScripts.SloppyTanks`   | `Main`, `Controls`, `Camera`, `Hud`, `Effects`, `Sounds` |
| `src/shared/Meshes/`         | `ReplicatedStorage.Shared.Meshes`                  | Generated mesh indexes: each group's chunks and models   |
| `build/meshes/`              | `ServerStorage.MeshBytes`                          | Generated mesh and texture bytes, one binary model a group |
| `tests/run.luau`             | —                                                  | Headless tests of the shared modules, run with Lune      |
| `tools/studio.ts`            | —                                                  | A command-line client for Studio's built-in MCP server   |
| `default.project.json`       | —                                                  | The Rojo project                                         |

The server owns the rules: rounds, damage, pickups, mines, bots and the score. Each
player's client owns its own tank's physics (Roblox network ownership) and drives it with
the same `Driving.step` the bots use, so steering feels immediate; the server sees the
replicated hull and fires from it. Rounds are swept with rays on the server and drawn by
every client from one event per launch, bounce and stop.

The map, tanks and crates are built by code when the server starts. Their meshes and
textures are exported from the Rust models by `tools/export-levels.ts`: the indexes as
Luau modules, and the bytes as binary models (`build/meshes/<group>.rbxm`, a folder of
1 MB binary-string attributes) that live in `ServerStorage.MeshBytes`. The server reads
them into EditableMeshes and EditableImages (`MeshData`) and the MeshParts it builds
replicate, so clients never download the bytes themselves and a player's join carries
only scripts. The main maps', tanks' and pickups' meshes and every texture are uploaded
assets instead (see Uploaded assets below), which the server clones or names and players
fetch from Roblox's CDN. Distances in `Config` and `Layout` are written in the original's metres and
converted once with `Config.M` (3 studs per metre).

## Working on it

Install the tools (macOS): `brew install --cask robloxstudio` and `brew install rojo selene stylua lune`.

- Generate the meshes first (`bun roblox/tools/export-levels.ts`): the project maps
  `build/meshes/` and `src/shared/Meshes/`, and both are ignored build outputs.
- Build a place file: `rojo build -o build/SloppyTanks.rbxl` (from `roblox/`; `build/` is ignored), then open it in Studio.
- Push the scripts and the mesh bytes into the open place through Studio's MCP server:
  `bun roblox/tools/studio.ts sync` (`--full` after reopening the place). It sends only
  what changed since the last sync (`build/sync-state.json`): scripts as source, and each
  changed mesh group over HTTP. For that, it serves `build/meshes/` on port 80 for the
  length of the sync, refusing every address but this machine's, and Studio loads each
  file with `SerializationService:DeserializeInstancesAsync`. It needs `127.0.0.1` on
  Studio's Assistant HTTP allowlist (Assistant settings → MCP permissions), which
  matches port 80 alone. `luau <file> [Edit|Server|Client]` runs code in Studio,
  `call <tool> '<json>'` calls any Studio MCP tool and `shot <out.png>` captures the viewport.
- Live sync with Rojo also works (`rojo serve`, then Connect in Studio's Rojo plugin;
  `rojo plugin install` installs it), but it sends the mesh bytes as base64 inside its
  messages: about 96 MB on every connect.
- Lint: `selene src` and `stylua --check src tests` (from `roblox/`).
- Levels and meshes: `bun roblox/tools/export-levels.ts` regenerates `src/shared/LevelData.luau`,
  the mesh indexes and `build/meshes/` from `crates/core` (a standalone exporter crate in
  `tools/export-levels/`) after a layout or a model changes; then sync again.
- Uploaded assets: `bun roblox/tools/upload-models.ts` uploads the main maps', tanks' and
  pickups' meshes (`build/models/*.glb`) as Model assets (`assets/models.json`,
  `src/shared/ModelAssets.luau`), and `bun roblox/tools/upload-images.ts` the textures
  (`build/images/*.png`) as image assets (`assets/images.json`,
  `src/shared/ImageAssets.luau`); both upload only what changed and read the Open Cloud
  key from `~/roblox-sloppy-tanks-assets-api-key.txt`. Players then fetch those from
  Roblox's CDN and keep them cached, and the place drops their bytes: the sync for an
  uploaded model group, the next export for an uploaded image. Open Cloud uploads an
  image as a Decal and cannot replace a Decal's content, so a changed image gets new
  ids; the tool finds the Image asset the upload made (the id texture properties need)
  through the Assets API. Cut-out textures (the tree leaves) have their shown colours
  spread into their transparent texels at export, so Roblox's compression and mipmaps
  rim no leaf in black or grey.
- Test: `lune run tests/run.luau` checks the balance tables, the track steering and every
  map's layout (spawn and pickup clearance, mirror symmetry, reachability for the widest
  hull, a builder for every cover kind) without Studio.

Studio's MCP server must be on (Assistant → … → Manage MCP Servers → Enable Studio as MCP
server). Claude Code reaches it through the user-scope `Roblox_Studio` server
(`/Applications/RobloxStudio.app/Contents/MacOS/StudioMCP`).

## Publishing

Open the built place in Studio and publish it (File → Publish to Roblox); the scripts run
as they are on live servers, with no plugin. The place carries the mesh bytes in
`ServerStorage.MeshBytes` (about 71 MB), which stays on the server: a group whose bytes
are missing or from another export (its `Hash` attribute) keeps its plain stand-in parts
and warns once. The project turns off streaming (the arena
is small and built at runtime, and every client draws every tank) and character loading
(players drive tanks, so there is no avatar). In the experience's settings set
**Max Players** to twice the standard team size, 12, so every seat is a player's or a
bot's; servers with more players still play, without bots. The server rate-limits and
range-checks every remote, fires on its own reload clock, and sends a client-owned hull
that moves faster than its tracks and a blast allow, or leaves the arena, back to its
last good place.

## Not ported yet

Sounds (the original samples in `public/audio/` need uploading as Roblox audio assets; until
then only explosions play, with the client's built-in sound), the Hunter Humvees,
Solo Assault, movable cover (drums, dragon's teeth and hedgehogs are anchored here, where the
original's shots and blasts push them), and the battle report's feats and highlights strip
(rank, multikill and clutch kills are not tracked).
