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
| `tests/run.luau`             | —                                                  | Headless tests of the shared modules, run with Lune      |
| `tools/studio.ts`            | —                                                  | A command-line client for Studio's built-in MCP server   |
| `default.project.json`       | —                                                  | The Rojo project                                         |

The server owns the rules: rounds, damage, pickups, mines, bots and the score. Each
player's client owns its own tank's physics (Roblox network ownership) and drives it with
the same `Driving.step` the bots use, so steering feels immediate; the server sees the
replicated hull and fires from it. Rounds are swept with rays on the server and drawn by
every client from one event per launch, bounce and stop.

The map, tanks and crates are built by code when the server starts, so the place holds
only scripts. Distances in `Config` and `Layout` are written in the original's metres and
converted once with `Config.M` (3 studs per metre).

## Working on it

Install the tools (macOS): `brew install --cask robloxstudio` and `brew install rojo selene stylua lune`.

- Build a place file: `rojo build -o build/SloppyTanks.rbxlx` (from `roblox/`; `build/` is ignored), then open it in Studio.
- Live sync with Rojo: `rojo serve`, then Connect in Studio's Rojo plugin (`rojo plugin install` installs it).
- Without Rojo, push the scripts into the open place through Studio's MCP server:
  `bun roblox/tools/studio.ts sync`. `luau <file> [Edit|Server|Client]` runs code in Studio,
  `call <tool> '<json>'` calls any Studio MCP tool and `shot <out.png>` captures the viewport.
- Lint: `selene src` and `stylua --check src tests` (from `roblox/`).
- Levels: `bun roblox/tools/export-levels.ts` regenerates `src/shared/LevelData.luau` from
  `crates/core` (a standalone exporter crate in `tools/export-levels/`) after a layout changes.
- Test: `lune run tests/run.luau` checks the balance tables, the track steering and every
  map's layout (spawn and pickup clearance, mirror symmetry, reachability for the widest
  hull, a builder for every cover kind) without Studio.

Studio's MCP server must be on (Assistant → … → Manage MCP Servers → Enable Studio as MCP
server). Claude Code reaches it through the user-scope `Roblox_Studio` server
(`/Applications/RobloxStudio.app/Contents/MacOS/StudioMCP`).

## Publishing

Open the built place in Studio and publish it (File → Publish to Roblox); the scripts run
as they are on live servers, with no plugin. The project turns off streaming (the arena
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
Solo Assault, movable cover (drums, dragon's teeth and hedgehogs are anchored here, where the original's shots and blasts push them), the battle report's callouts and first-person
view.
