# Sloppy Tanks for Roblox

A Roblox fork of Sloppy Tanks, written in Luau and kept apart from the Rust game: nothing
here is built, linted or tested by the repository's `bun run check`, and nothing outside
`roblox/` depends on it. The Rust game is its single source of truth: every level's
layout, the Neighborhood's scenery, the water, the balance, the map rules, the bots'
profiles, the cameras, feedback timing and every mesh and texture are generated from
`crates/core`, `crates/render` and `crates/web` by `tools/export-levels` (`src/shared/LevelData.luau`,
`NeighborhoodData.luau`, `ReliefData.luau`, `GameData.luau`, `src/meshes/`), and the rest of
the rules are ported by hand, each module naming its source.

## What it plays

Team Battle: six a side, players first and bots filling the seats, first to 100 kills or the
higher score after five minutes, next-kill overtime on a timed tie. The four maps are
Pine Village (destructible trees, fences, cottages and the watchtower), Harbor Havoc (container
rows with breakable cargo plugs), Dusty Dig (rock islands, dragon's teeth, hedgehogs and
crate-plugged cuts) and the Neighborhood (suburban streets, houses and yard walls on a hillside), each with
exploding drums. Set the server's Workspace attribute `Level` to Village, Harbor,
Quarry or Neighborhood to keep every round on that map for testing. Skipper, Bruiser
and Big Rig; Standard,
Spread, Rocket, Ricochet and Piercing rounds; mines; rapid fire, speed, shield and repair
crates, and the rare laser defense at the centre; Veteran, Elite and Heroic ranks.

When joining a Team Battle already in play, the bot keeps driving while your
device prepares the current scenery, tanks and textures. This wait ends after
eight seconds or when the round changes. Spawn protection starts with your tank.

The opening formation matches the Rust game. Respawns favor lanes out of enemy
sight. Bots follow four-neighbor grid routes, steer around traffic and check
sight each step. With no opponent in view, tracked bots can spend a shot and
its normal reload clearing a weak barrier on their route. The server checks
the arena's colliders as cells are visited, then discards affected cells as
cover falls or returns.

A hit can strip the boards off one side of a wooden cargo crate. Shoot
through the opening to break the opposite side, or knock out the frame
to bring down the lid. Walls and lids can split when they land.

In Team Battle, Support bots drive Hunters. Their two team paints travel in the
place's Hunters mesh group. Solo Assault keeps the three original tank classes.
Pick a standard map, difficulty and camera and survive ten minutes on one life against
six bots. Reinforcements reuse defeated enemies' seats. The solo menu pauses
the round and lets you end the run. Opening the Roblox menu or switching away
during live Solo also pauses play. Choose **Resume** to continue. On the results screen, **Play Again**
restarts with the same choices. **Main Menu** returns to the 3D hangar with
your tank, map, camera and difficulty selected. From there, **Team Battle**
takes you back to public matchmaking.

### Team Battle rounds

The first player enters the hangar while the server prepares the arena.
Drag to rotate the 3D tank and use the arrows to select your first vehicle.
**Team Battle** starts with the ready map and top-down view. Tap **Map** or
**Camera** to change either, then **To Battle!**. An early tap is remembered.
When you open a different map alone, launch waits for its meshes, textures and
scenery. A second player can still join without waiting on your connection.
**Solo Assault** has its own tank, map and camera choices. Its difficulty
selector replaces the team rules above the launch button. Each difficulty shows
your best survival time on that map. Open **Map** to compare times and KO records
at the selected difficulty. These are independent bests. Survive the full
ten minutes to mark a map cleared. Each difficulty tracks its own clear count. Tap **Start Solo** to begin.
During a run, watch the goal card for the next milestone, from qualifying
for points to unlocking the Aurora trail or beating your survival time.
After a clear, it challenges you to beat your KO record on that map and difficulty.
The phone report shows time survived, KOs and damage. A star marks each new best
among these three stats.
Switching modes or rotating the device keeps both sets of choices. Garage,
Daily Goals, Leaderboards and Settings are available directly from the hangar.

The clock and bots wait until you start or another player arrives. A second
player opens a shared 12-second vote. Tap any card to change your vote. Each player
gets one vote for the map and another for the camera. Pick **Your Tank** here
or between rounds to choose your next vehicle independently of those votes.
Your choice replaces a vehicle queued during the last round.
Bots do not vote. Tied leaders get a random tiebreak. An empty vote keeps the ready arena on entry and advances the
rotation between rounds. The default camera is Classic.

Everyone plays the same view until the round ends. **Classic** looks down on
the field. **Cockpit** puts the camera in the turret and turns movement with
your view. Roblox’s **Reduce Motion** setting suppresses impact shake, tread bob
and speed zoom. An enemy health bar has a downward pointer, an ally’s bar a flat edge.
Join a running game and you take a bot's seat in a Bruiser. Pick a
different tank on the respawn card, with T or through **Next Tank** in the battle
menu. Tap a tank, then **Queue** to use it on your next life. The live clock
keeps ticking through these menus. Open **Players** in the battle menu to
see who is on each team, their KOs and wrecks, and how many seats bots hold.
Your row appears in gold. Press Tab to cycle the battle menu tabs.
Choose **Back to Battle** to return to the
field. To switch modes mid-round, open **Solo Assault** in the battle menu.
Your Team Battle continues while you choose a tank and map. **Start Solo**
leaves that match. The setup stays open if voting ends while you choose.
Only Solo Assault has a pause button and **Resume**.

In your first Team Battle, follow the prompts to drive, fire and get your first
knockout. If you get stuck, the prompt changes to a more specific tip. Until
you reach 100 career points, the first crate of each kind per visit explains
its effect. Team Battle bots give new drivers extra time to react. This help
fades as you approach 100 points and never changes Solo Assault difficulty.

Your first knockout earns 5 career points once per account. Drive or fire and
finish a Team Battle to unlock Solar Flare, even if you get no knockouts.
Choose **Equip** on the podium to try your new trail. The streak counter
resets when you respawn.

A quiet tick confirms a hit. Listen for the higher ring of a ricochet,
the sharp crack of a piercing shot and the low thud of a Spread volley. Your kill feed highlights revenge, ricochets,
shots from 40 metres or more, and rapid knockouts. Reach
three knockouts in one life for Dominating and five for Unstoppable. After the
battle, the podium shows the top three, your stats and up to two side awards for
human players. Six seconds later, vote on three other maps and both cameras.
A lone player can start early. Phones support portrait and landscape.

### Ace Hunt

In a regular Team Battle, a tank with three KOs in one life gets a gold
**ACE** tag beside its health bar. Both teams can see it when the bar is
visible. Knock out an enemy Ace before they get five KOs, or make it to
five yourself and lose the mark. Finish the round to collect **5 extra
career points** for your first successful hunt or escape. Bots can become
Aces too. The bonus never changes team scores or tank stats.

### Career points and the garage

Drive or fire and stay through the end of a Team Battle to earn 25 points.
A win adds 15 and each side award adds 5. After one active minute, Solo pays
5 points per minute survived, rounded down to whole points and capped at 25.
Surviving the full ten minutes adds 15. Choosing **End Battle** pauses the
run and asks you to confirm. Ending early forfeits round points, daily progress
and personal bests. Points are permanent and separate from per-life ranks.

**Daily Goals** adds up to 15 points per UTC day. Finish a qualifying round for
5 points. Two rotating challenges pay another 5 each. Each goal uses your best
single round on a regular map, in either mode. A round counts on the day it
ends. Bonuses arrive automatically with the result. Open **Daily Goals**
(**Goals** on smaller screens) in the hangar or **Daily** on the ballot
to see progress and time to reset. During battle, watch for a short update
halfway to a challenge and again when you reach the target. Solo waits until
you survive a minute to announce completed goals. Complete all
three goals to preview tomorrow’s challenges.

Open **Garage** from the hangar, the ballot or the tank picker. Drag to rotate the tank
beside your avatar. The arrows preview other tanks without changing your next
spawn. Tap any cosmetic to try it, including locked ones. Equip paint, a trail
and a flag independently. Points are never spent. Voting continues while you
browse. Select **Next** to try the next unlock, or equip a new reward directly
on the results screen.

| Slot  | Free                 | Unlocks at career points                                           |
| ----- | -------------------- | ------------------------------------------------------------------ |
| Paint | Team Issue, Pit Crew | Arctic Camo 50, Neon Tiger 175, Molten Core 400                     |
| Trail | Stock                | Solar Flare 25, Mint Rush 100, Supernova 250, Prism 500              |
| Flag  | No Flag, Checkered   | High Tide 75, Nightfall 200, Gold Rush 350                          |

Earn your first **Service Star** with Prism at 500 lifetime points, then one
more every 250 points. Unlock **Honor Guard** paint at 750 points, the
**Gold Dust** trail at 1,000 and the **Four Stars** flag at 1,250.
The Garage shows the distance to your next star and
the Points leaderboard displays your star count. Reach the round podium
to show your stars beside your portrait. Existing points count too.

Each tab has a **Mastery** card beside the next points reward. Tap it to
preview the item or check your best. Finish a qualifying round on a regular
map to set a record. Existing records count, and a new mastery can be equipped
from the results when there is no point unlock that round. If you miss the results, look for **NEW** on
the Garage button. Opening it previews your first unseen reward from this session.
Previewing clears that item’s mark. Choose **Equip** to put it on your tank.

| Mastery reward | Personal best required |
| --- | --- |
| Sky Ace paint | 5 KOs in one Team Battle life |
| Aurora trail | Survive 3 minutes in one Solo Assault run on any difficulty |
| Ember flag | 12 KOs in one Team Battle round |

Paint covers the track guards so the team turret stays recognizable. In Cockpit,
your flag stays out of your sightline while other players can still see it.

### Leaderboards and personal bests

Open **Leaderboards** beside **Garage** in the hangar, on the ballot or in **Next Tank**.
The global top ten ranks players by lifetime points, most KOs in one Team Battle,
or longest KO streak in one Team Battle life. Your own scores stay visible
outside the top ten. The first eligible result sets your baseline. Beat it and
the podium calls out your new KO, streak or damage record in gold.

Personal bests use the same participation rules as career points on standard
maps. Solo Assault compares completed runs on the same map and difficulty.
The leaderboard screen also shows your best solo KO count and survival time
across all runs. Existing points count when you next join. Match records start
with your first eligible round after the update.

Published servers save points, daily goals, personal bests, first knockout and equipped cosmetics per account in
`SloppyTanksCareer_v1`. The server validates unlocks and merges each visit's
earnings with `UpdateAsync`. Recent visit IDs prevent duplicate credits on a
retry during a transfer. Confirmed totals feed the ordered stores
`SloppyTanksPoints_v1`, `SloppyTanksKOs_v1` and `SloppyTanksStreak_v1`. Each
server caches requested boards for a minute and retries missed writes on the
next visit. Studio shows local players and uses temporary profiles even with API access
enabled. A separate production experience will have its own data store.

### Controls

| Control              | Action                                    |
| -------------------- | ----------------------------------------- |
| WASD / arrows        | Steer toward a screen direction           |
| Mouse                | Aim the turret                            |
| Left click / Space   | Fire                                      |
| Right click / F      | Drop a mine                               |
| 1–5, Q / E, wheel    | Select or cycle ammunition                |
| Shift + wheel        | Zoom                                      |
| P                    | Open the battle menu |
| T                    | Pick another tank (applies next life)     |
| Gamepad              | Left stick drive, right stick aim, R2 fire, L2 mine, L1/R1 ammo, Y battle menu |
| Touch                | Push DRIVE to move. Tap FIRE to shoot or hold to keep firing. In Classic, drag FIRE to aim and release to shoot. Slide back to your starting point to cancel. Tap the field to aim and fire directly. In Cockpit, push either stick sideways to turn. Drag FIRE to turn while shooting. |

Adjust master volume in the Roblox menu. In **Settings**, drag **Music** and choose **Save** to keep the level on your account. Zero silences the score and results music while keeping the engine and combat effects audible. Each map has its own score. Trees snap and land in two stages, and roofs and the watchtower crash when they hit. In the game settings, leave **Effects Quality** on
**Auto** to adapt effects like smoke, debris and shadows to your frame rate.

## Layout

| Path                         | Becomes in the place                               | Owns                                                     |
| ---------------------------- | -------------------------------------------------- | -------------------------------------------------------- |
| `src/shared/`                | `ReplicatedStorage.Shared`                         | `Config` (balance), `Layout` (maps), `GameData` (generated rules), `Driving`, `TankModel`, `Net` |
| `src/server/`                | `ServerScriptService.SloppyTanks`                  | `Main` loop, `Match`, `Tanks`, `Weapons`, `Pickups`, `Bots`, `Arena` |
| `src/client/`                | `StarterPlayer.StarterPlayerScripts.SloppyTanks`   | `Main`, `Controls`, `Camera`, `Hud`, `Effects`, `Sounds` |
| `src/meshes/`                | `ServerStorage.MeshIndexes`                  | Generated mesh indexes: each group's chunks and models   |
| `build/meshes/`              | `ServerStorage.MeshBytes`                          | Generated mesh and texture bytes, one binary model a group |
| `tests/run.luau`             | —                                                  | Headless tests of the shared modules, run with Lune      |
| `tools/studio.ts`            | —                                                  | A command-line client for Studio's built-in MCP server   |
| `tools/studio-slots.ts`      | —                                                  | Opens and hands out several Studios, one per agent       |
| `tools/playtest.ts`          | —                                                  | Starts a play test on a map with no clicks, bounded      |
| `tools/video/`               | —                                                  | Records the web game and Studio and puts them side by side |
| `AGENTS.md`, `docs/`         | —                                                  | How to work on the port: Studio, practices               |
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

Agents: start at [AGENTS.md](AGENTS.md), which links [docs/studio.md](docs/studio.md)
(driving Studio through its MCP server: play tests, probes, captures, recovery,
publishing) and [docs/practices.md](docs/practices.md) (porting from the Rust source,
comparing with the web game, judging motion from video, critic rounds).

Install the tools (macOS): `brew install --cask robloxstudio` and `brew install rojo selene stylua lune`.

- Generate the meshes first (`bun roblox/tools/export-levels.ts`): the project maps
  `build/meshes/` and `src/shared/Meshes/`, and both are ignored build outputs.
- Build a place file: `rojo build -o build/SloppyTanks.rbxl` (from `roblox/`; `build/` is ignored), then open it in Studio.
- Push the scripts and the mesh bytes into the open place through Studio's MCP server:
  `bun roblox/tools/studio.ts sync` (`--full` resends everything). It sends only what
  changed since that Studio's last sync (`build/sync-state/<studio id>.json`; a reopened
  Studio has a new id, so its first sync is full): scripts as source, and each changed
  mesh group over HTTP. For that, a file server on port 80 that every sync shares (the
  first sync starts it, and it quits after 10 idle minutes) serves the registered files by
  content hash, refusing every address but this machine's, and Studio loads each file
  with `SerializationService:DeserializeInstancesAsync`. It needs `127.0.0.1` on Studio's
  Assistant HTTP allowlist (Assistant settings → MCP permissions), which matches port 80
  alone. `luau <file> [Edit|Server|Client]` runs code in Studio, `call <tool> '<json>'`
  calls any Studio MCP tool and `shot <out.png>` captures the viewport.
- Several Studios at once (one per agent, so nobody queues on a single Studio):
  `bun roblox/tools/studio-slots.ts start 2` opens slots 2 and 3, each a Studio of its own
  on a fresh Rojo build of this checkout (`build/studio-slots/SloppyTanks-slot<N>.rbxl`,
  a local file, so nothing reaches the published place), and waits until Studio's MCP
  lists them. Slot 1 is the Studio on the published place, the one to publish from.
  An agent then claims a slot, prefixes every `studio.ts` command with it, and releases it:

  ```sh
  bun roblox/tools/studio-slots.ts claim "house collapse"  # prints STUDIO_SLOT=2, or exits 1
  STUDIO_SLOT=2 bun roblox/tools/studio.ts sync --full
  STUDIO_SLOT=2 bun roblox/tools/studio.ts call start_stop_play '{"is_start":true}'
  STUDIO_SLOT=2 bun roblox/tools/studio.ts shot out.png
  bun roblox/tools/studio-slots.ts release 2
  ```

  `claim` hands out slots 2 and up; `claim <n> [note]` takes a given one, and slot 1 only
  that way. A claim is a lock directory that each `studio.ts` command with `STUDIO_SLOT`
  touches; one idle for 30 minutes may be taken over. `status` shows each Studio's memory, CPU and holder, and
  `stop <n>` quits a slot's Studio. `studio.ts` also takes `STUDIO_NAME` (part of the
  place's name) or `STUDIO_ID`, and with none of them drives slot 1. A slot starts from
  this checkout's scripts and mesh bytes; uploaded models load from Roblox as in the
  published place. Each Studio takes 5–6 GB of memory (2.5–3 GB resident, the rest
  compressed), so `start` stops at four Studios in all (`STUDIO_MAX`). A Studio behind other
  windows draws its play tests at 15 fps; captures still work.
- Live sync with Rojo also works (`rojo serve`, then Connect in Studio's Rojo plugin;
  `rojo plugin install` installs it), but it sends the mesh bytes as base64 inside its
  messages: about 96 MB on every connect.
- Lint: `selene src` and `stylua --check src tests` (from `roblox/`).
- Levels, rules and meshes: `bun roblox/tools/export-levels.ts` regenerates
  `src/shared/LevelData.luau`, `NeighborhoodData.luau`, `GameData.luau`,
  the mesh indexes, house support graphs (`src/meshes/Frame_*.luau`) and
  `build/meshes/` from `crates/core` and `crates/render` (a
  standalone exporter crate in `tools/export-levels/`) after a layout, a rule or a model
  changes; then sync again. `--check` writes nothing and exits 1, naming each module,
  when a checked-in one is older than the Rust game (the Roblox data workflow runs it on
  pull requests); `--check --assets` also exports the meshes and textures and fails while
  an uploaded model or image is older than them.
- The exporter simplifies vehicle, scenery, cover and house debris meshes after
  splitting by material and size. It targets half the triangles with meshoptimizer's
  5 mm absolute error setting in each chunk's local frame. It locks borders and
  two-sided faces (including pennants and foliage), and rejects changes to
  bounds. Falling pieces can collide, so their convex hull
  vertices are locked and checked again after simplification. The server model
  and upload GLB use the same triangles. Studio builds changed groups from the
  place's mesh bytes until their uploads match again.
- In Pine Village, `Footings_Village.glb` packs stationary wall sections by
  house and material. Each breakable section has its own joint. The original
  `Bodies_Village` parts still supply hit locations and sizes on the server.
  Falling panels and surviving sill colliders stay independent. The optional
  upload has no mesh bytes in the place. The server uses the individual
  meshes for a house if the upload is late or its source hash or joints
  fail validation. After changing a cottage, export and upload both groups
  together. For a cold-start check, hit a house promptly after Play and
  another several seconds later. Check that only struck sections disappear,
  the floor stays visible, and a surviving sill stops a shell until it breaks.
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
  rim no leaf in black or grey. A changed mesh group replaces its asset under every
  published place, so a branch first runs `upload-models.ts --new-ids` to give its
  changed groups new ids, which leaves the live place intact until the branch publishes.
- Test: `lune run tests/run.luau` checks the balance tables, the track steering and every
  map's layout (spawn and pickup clearance, mirror symmetry, reachability for the widest
  hull, a builder for every cover kind) without Studio.

Studio's MCP server must be on (Assistant → … → Manage MCP Servers → Enable Studio as MCP
server). Claude Code reaches it through the user-scope `Roblox_Studio` server
(`/Applications/RobloxStudio.app/Contents/MacOS/StudioMCP`).

## Publishing

Publish the synced place in Studio (File → Publish to Roblox), or publish it
with no Studio and no screen (a locked Mac blocks Studio's menus):
`bun roblox/tools/publish-place.ts` builds the place with Rojo and sends it through Open
Cloud, with a key in `~/roblox-sloppy-tanks-place-api-key.txt` that has Assets read and
write access to this experience. Use `--dry-run` to validate the actual place file
without uploading. The command uses Studio sync's group names, checks the packaged
data pages with Lune and verifies the published revision through Roblox's Assets API. The scripts run as they are on live
servers, with no plugin. The place carries the mesh bytes in
`ServerStorage.MeshBytes`, which stays on the server: a group whose bytes
are missing or from another export (its `Hash` attribute) keeps its plain stand-in parts
and warns once. The project turns off streaming (the arena
is small and built at runtime, and every client draws every tank) and character loading
(players drive tanks, so there is no avatar). In the experience's settings set
**Max Players** to twice the standard team size, 12, so every seat is a player's or a
bot's; servers with more players still play, without bots. The server rate-limits and
range-checks every remote, fires on its own reload clock, and sends a client-owned hull
that moves faster than its tracks and a blast allow, or leaves the arena, back to its
last good place.

For faster server startup, package the current Village, tank, pickup and timber
templates with the place. After exporting the meshes and uploading changed models,
use a claimed local Studio slot in Edit mode to refresh the six groups. For example,
with slot 2 claimed in this checkout, run

```sh
STUDIO_SLOT=2 bun roblox/tools/cache-models.ts
bun roblox/tools/publish-place.ts --opening-models --dry-run
```

Use the same `--opening-models` flag when publishing. The ignored files under
`roblox/build/opening-models` come from the uploaded Roblox models. The build checks
them against the manifest and generated meshes, including the size and name of every
part. Refresh a single changed group by passing its name to `cache-models.ts`.
The templates stay in `ServerStorage.OpeningModels` until first use. Clients still
download the same meshes and textures from Roblox. A build without the flag keeps
the ordinary server-side model downloads and needs no cache.

## Differences from the web game

Stress Grid and Scrap Yard are available in the web version. Roblox rotates
through the four standard maps.

Across all three difficulties, Roblox gives bots 15% longer reaction delays
and 15% wider aim error. Turrets fly higher and spin faster on destruction.
Some hulls jump and twist or roll before they settle.

Solo Assault locks your chosen Classic or Cockpit view for each private run.
A reserved server prepares your selected map on entry and resets it for replays.
Each new visit gets a fresh `ReservedServerId`. Replays reuse that instance.
Returning to Team Battle uses normal matchmaking. A local Studio
file with one tester switches modes in place so both paths work without publishing.
Roblox simulates the motion of drums, dragon's teeth and steel hedgehogs with its own
physics solver, so their final positions can differ. On devices that cannot allocate an editable image, a dot shows the
incoming damage direction.
