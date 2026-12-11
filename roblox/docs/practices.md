# Practices for the Roblox port

How the port is built and how changes to it are judged. Read [studio.md](studio.md) for
the mechanics of driving Studio.

## The original is the specification

The port should look and play nearly the same as the web game. Take its numbers, meshes,
colours, lighting and rules from the Rust source (`crates/core`, `crates/render`), not
from screenshots alone:

- The Rust code is the single source of truth: the port never types in a value it can
  generate. `roblox/tools/export-levels` (`bun roblox/tools/export-levels.ts`) writes
  the layouts (`LevelData.luau`), the Neighborhood's scenery (`NeighborhoodData.luau`),
  the water (`WaterData.luau`), the rules and tuning (`GameData.luau`: balance, maps,
  spawn lanes, bot profiles, cameras) and the meshes and textures (`Meshes/*`,
  `build/`). Never edit those by hand. `Config`, `Layout` and `BotRules` read
  `GameData` and add only the conversion to studs and the port's own values.
- A value the Rust code exposes (`pub`) belongs in the exporter (`game_data.rs`), not
  in Luau. Only a value private to its algorithm there, or a rule the port plays its own
  way, is written in Luau, and it keeps its source's name or cites it in a comment
  (`-- structure_physics.rs SLUMP_SPEED`) or says it is the port's own. Distances in
  `Config` and `Layout` stay in the original's metres and convert once through
  `Config.M` (3 studs a metre).
- `bun roblox/tools/export-levels.ts --check` fails when a checked-in module is older
  than the Rust game; the Roblox data workflow (`.github/workflows/roblox.yml`) runs it
  on every pull request that touches `crates/core`, `crates/render` or the exporter.
  `--check --assets` also re-exports the meshes and textures and fails while an
  uploaded model or image is older than them (upload them with `upload-models.ts` and
  `upload-images.ts`).
- Where Roblox cannot do what the original does, comment the gap and the stand-in, and
  what the obvious alternatives looked like when tried. The comments in
  `src/server/HouseCollapse.luau` are the model: each tuned number says what it fixed
  ("at 3.2 they slid clear and lay flat on the ground like floors").
- The game rules stay on the server (`src/server/`); clients draw, play sounds and own
  only their own tank's physics. Shared rule code lives in `src/shared/` so bots and
  players use the same functions.

Code style: `--!strict`, `stylua` and `selene` clean (run both from `roblox/`), the root
AGENTS.md's naming and commenting rules. `lune run tests/run.luau` covers what runs
without Studio (balance tables, steering, every map's layout); add a test there for
anything testable headlessly.

## Compare against the web game, in the same scene

A change to how something looks is judged beside the web game showing the same thing:

- The live site's automation hook drives the web game headlessly:
  `https://sloppytanks.com/?automation&seed=7`, then `sloppyShell.widgets()` (labelled
  widgets with CSS-pixel rects, to click map cards and GO), `sloppyShell.debug("start")`,
  `debug("calm", true)` (bots hold still, but shells stop hurting cover until it is
  `false` again), `debug("place", x, z, headingDegrees)`, `debug("giveAmmo", n)`,
  `debug("zoom", z)`, `debug("collapse")` (fells every tower) and `sloppyShell.state()`.
  `crates/desktop/src/automation.rs` lists them all. Launch Chrome through
  `scripts/browser-helpers.mjs`' `launchChrome`, as the repository's checks do.
- Put both cameras in the same place: the port's overhead camera follows Camera.luau's
  offset, so a held Roblox camera at the web tank's position frames the same view
  (`roblox/tools/video/studio-record.ts` does this for Pine Village's first cottage).
- Use the same event. `roblox/tools/video/web-record.mjs` parks the web tank before the
  cottage at (-45, -39) and fires rockets; `studio-record.ts` lands the same rockets on
  the same cottage through `SloppyDebug`'s `strike`.

## Judge motion from video

Stills and contact sheets hide what players notice first: pops, flashes and things that
vanish for a few frames. Thirteen rounds of critique from stills (a frame every half
second or so) scored the port's house collapse at 6.5/10 and never saw that the whole
house disappeared for half a second at the first hit; the user saw it at once in real
time. So:

- Record both games at full frame rate and look at them side by side:
  `web-record.mjs` (about 60 fps), `studio-record.ts` (Studio's `video_capture`: 30 fps
  with Studio in front, 15 behind other windows), then
  `swiftc -O roblox/tools/video/compose.swift -o /tmp/compose` and
  `/tmp/compose out.mp4 <webDir> <webFirstHit> <robloxDir> <robloxFirstHit> 1 11`, which
  lines the clips up on the first hit. `frames.swift` pulls single frames out of the
  result to look at.
- Step through the first half second after every hit, frame by frame. That is where
  swaps, reloads and pops show. For timing, crop the subject from both halves every
  0.2 s and lay the pairs side by side: a glance at the video said the port's house fell
  a rocket early; the pairs showed both falling together after the third.
- Give both takes the same blows. `web-record.mjs` fires six rockets, the last ones into
  the rubble, which scatters it across the yard; `SloppyDebug`'s strike only aims at
  standing cover. Tell a critic which differences come from the takes, not the port.
- Numbers tuned from stills are suspect in motion: critics on stills pushed the collapse
  dust to 1.8 times the original's opacity and half again its life, and the video showed
  a cloud burying the fall. Re-check older tuning against video before building on it.
- Send the user the video (not stills) when they should judge it.

## Critic rounds

For a look that needs many iterations, run a loop of change, capture and critique:

- The critic is a fresh subagent shown the reference (the web game's frames or video),
  version A (before) and version B (after), and told what B changed. Ask for a score out
  of 10 for each against the reference, which is better and why, and B's remaining
  problems, most important first, at most five, each concrete (what, where, what the
  reference does instead), in under 350 words. Tell it what to ignore (bots, the HUD,
  run-to-run randomness, framing).
- Scores are noisy (about ±1): keep a change only when it wins clearly or fixes a named
  problem, and re-run a close call.
- Stop and change approach when critics start contradicting each other (one round wants
  the roof slabs beside the house, the next says they lie flat like floors) or when
  rounds gain half a point each. That is the sign the remaining gap is structural, not a
  matter of tuning.
- The user's own reaction outranks any critic score.

## Lessons about Roblox itself

- **Server-made parts reach clients late.** MeshParts the server builds at the moment
  they are needed arrive at clients a few hundred milliseconds later; anything removed
  in the same step leaves a hole meanwhile. Build ahead and reveal in one step:
  `HouseCollapse.prepare` stands every cottage's bodies hidden as the map is dressed.
- **Keep what waits out of the Workspace.** Every client fetches the mesh of every
  MeshPart in the Workspace, `Transparency = 1` or not; one in ReplicatedStorage
  replicates without its mesh being fetched. The hidden house bodies in the houses made
  each join download and wait on 33 MB of meshes (66 MB in the Neighborhood); parked in
  `ReplicatedStorage.HouseBodies` and preloaded once the loading view is gone, the view
  shows half as long. They are still about 2.5 MB of each join's replication.
- **Preload what the first view shows, by name.** Waiting for ContentProvider's queue
  to drain waited on whatever else joined it, plus a grace and a settle period;
  `PreloadAsync` on the arena, the tanks, the scenery templates and the HUD returns when
  those are in. Preload a mesh through an instance that uses it: an id string is fetched
  as an image and fails ("Asset type does not match").
- **Yield by time while the world builds.** The server's frames run 120-190 ms in Studio
  while it loads the uploaded models, so each `task.wait()` in a startup loop costs one
  of them: yield when a slice has run a few milliseconds, not every so many items.
- **Time loads from one clock.** Studio's play test runs server and client in one
  process; `DateTime.now().UnixTimestampMillis` printed on both sides lines up their
  steps, where `os.clock()` on each does not.
- **Studio hides a live server's downloads.** Its `InsertService:LoadAsset` answers from
  the local cache in under a second, while a fresh live server waits seconds on each
  model, and the call reports nothing until the model lands. The loading bar weights each
  group's download by its chunks (`MeshData.buildProgress`), and every client logs the
  server's `BuildReport` (each group's download and dressing time) to read a live run.
- **Probe logic without pictures.** Counting what a hit removes (parts shown, hidden and
  gone) checked the house damage curve while the display slept; then confirm on screen.
- **Uploaded assets beat place bytes** for anything big: players fetch them from Roblox's
  CDN and keep them cached (README, Uploaded assets).
- **Studio's MCP and Assistant settings** are the user's: do not widen the HTTP allowlist,
  turn on `HttpEnabled`, grant API key scopes or change Robux or Assistant settings.

## Keeping work safe

- Commit and push to the port's branch after each meaningful fix (the draft pull
  request is vladf1/sloppy-tanks#207), and republish the place after significant ones:
  the user plays the published game from other devices.
- Keep one-off captures and probes outside the repository (a scratch directory); keep
  tools that the next agent will want under `roblox/tools/`.
