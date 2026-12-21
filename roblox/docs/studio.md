# Driving Roblox Studio from an agent

Everything here runs from the repository root. `roblox/README.md` covers installing the
tools, the mesh export and the Studio slots; this page is how to work in Studio without
touching it: play tests, probes, captures, recovery and publishing.

## The MCP client

Studio ships an MCP server (`/Applications/RobloxStudio.app/Contents/MacOS/StudioMCP`).
Turn it on once in Studio (Assistant → … → Manage MCP Servers → Enable Studio as MCP
server). `roblox/tools/studio.ts` is a command-line client for it, so any agent with a
shell can use it; the same server can also be added to an agent as an MCP server.

| Command | Does |
| --- | --- |
| `bun roblox/tools/studio.ts tools` | Lists Studio's tools with their argument schemas |
| `bun roblox/tools/studio.ts call <tool> '<json>'` | Calls one tool (`studio_id` is filled in) |
| `bun roblox/tools/studio.ts luau <file\|-> [Edit\|Server\|Client]` | Runs Luau in the edit place, or in a play test's server or client |
| `bun roblox/tools/studio.ts sync [--full]` | Pushes the scripts and changed mesh bytes into the open place |
| `bun roblox/tools/studio.ts shot <out.png>` | Captures the viewport (no Studio chrome, no dialogs) |
| `bun roblox/tools/playtest.ts <MapId> [--cockpit]` | Syncs, (re)starts a play test and brings up a map, bounded |

Studio's own tools worth knowing: `start_stop_play` (`{"is_start":true}`; it rejects a
call without `is_start`), `get_console_output` (the output of the edit place and the play
test, server and client together), `screen_capture`, `user_mouse_input` and
`user_keyboard_input` (input into the play test, by GUI coordinates or an instance path),
`get_studio_state`, `list_roblox_studios`.

Rules that cost hours to learn:

- **Sync before you look.** A play test runs the place's scripts, not the checkout's.
  `sync` sends what changed since that Studio's last sync; after Studio restarts or the
  place is reopened, use `sync --full` (a reopened place lacks modules the cache thinks
  it has). `playtest.ts` always syncs fully unless given `--no-sync`.
- **Local Rojo slots** already contain their build's mesh groups. When Studio
  rejects loopback HTTP, use `sync --full --scripts-only` on a fresh local
  build of the same export, then `playtest.ts <MapId> --no-sync`. This leaves
  mesh bytes alone. Rebuild the slot after another mesh export.
- **Every wait has a deadline and fails fast.** Poll the console with a limit (about 90 s)
  and stop at once on a script error (`experienced an error`, `is not a valid member`,
  `Script '…', Line`) or `Place is not open`. A play test whose server never got ready
  once sat for 15 minutes behind an unbounded wait. `playtest.ts` does this; copy its
  `waitFor` for new waits. Wrap `timeout` around every shell call into Studio.
- **Write probe code to a file.** `luau -` with code piped through `echo` can fail with
  "Failed to parse command code" over shell quoting; a `.luau` file never does. Return a
  string from a probe: it comes back as the tool's text.
- **A probe cannot reach the match's modules.** Studio's Luau runs with module caches of
  its own, so `require` gives fresh copies, not the running match's state. The server
  publishes what checks need through `ServerStorage.SloppyDebug`, a BindableFunction
  (`src/server/DebugHook.luau`, Studio only): `SloppyDebug:Invoke("strike", x, z, hits,
  seconds, ox, oy, oz, weapon)` lands rounds on the destructible cover nearest (x, z)
  metres and returns its kind. Add a command there rather than reaching into modules. The
  workspace is shared, so probes can read instances directly (covers under
  `workspace.Arena.Cover` carry `CoverId` and `Kind` attributes).
- **Prefer remotes to clicks.** `user_mouse_input` at GUI coordinates misses whenever
  Studio is not drawing (display asleep, window hidden) and when the layout moved: a map
  card click picked Harbor three times running. Use `playtest.ts` to cast the opening
  vote and verify a live seat on the selected map and camera. For a manual Client
  probe, decode `ReplicatedStorage.Match:GetAttribute("Ballot")` with HttpService.
  After your seat appears in `voters`, send the matching `id` with the choice
  on `Net.remote("Command")`, e.g. `{ kind = "vote", id = ballot.id, map = "Village", view = "Classic", ready = true }`.
  For button tests pass the button's `instance_path` to `user_mouse_input`.
  To check results without playing a full match, invoke
  `game.ServerStorage.SloppyDebug:Invoke("finish")` on the server during Team Battle.
  It credits a knockout if possible, then advances to the time limit. A tie still goes to overtime.
- **Check first battle prompts** during a fresh Team Battle. Run
  `bun tools/studio.ts luau tests/first_battle.studio.luau Client` before scoring.
  Drive through a supply crate, then try `game.ServerStorage.SloppyDebug:Invoke("knockout")`
  twice on the server. The first knockout adds five career points. The second
  advances the streak without paying that bonus again. Use `finish` to see the trail reveal.
  Compare the [pickup](screenshots/first-pickup.jpg), [first knockout](screenshots/first-knockout.jpg)
  and [podium](screenshots/first-trail.jpg) to the Studio captures.
- **Check memory readings and particle rates** in an isolated place. Add
  `tests/memory_stats.studio.luau` and `tests/particle_rates.studio.luau` as temporary
  LocalScripts under StarterPlayerScripts before Play. The memory probe checks
  that total memory stays readable and disabled tag readings show a dash without
  warnings. Run the particle probe with Workspace's SignalBehavior set to
  Immediate and Deferred to check that tier changes scale each rate once.
- **Check wreck pushes** in a fresh Village Team Battle. From `roblox/`, run
  `bun tools/studio.ts luau tests/wreck_push.studio.luau Server`. The probe checks
  that client-owned Scouts can push a whole wreck, a separated hull, and a
  detached turret, and that the server takes ownership back and removes the wrecks.
- **Check Dusty Dig** once scenery loads. Run
  `bun tools/studio.ts luau tests/quarry_ground.studio.luau Server` on each arena.
  Only Quarry soil should have detail tiles. In the [matched comparison](screenshots/dusty-dig.jpg),
  the upper view has detail disabled and the lower one has it enabled.
- **Check the ballot** on a fresh single-client Studio run before voting. From
  `roblox/`, run `bun tools/studio.ts luau tests/round_layout.studio.luau Client`.
  It checks both hangar modes, the transition to a shared vote and Next Tank
  on desktop and phones. Run `bun tools/studio.ts luau tests/hangar.studio.luau Client`
  to check all three previews through a full rotation. Run
  `bun tools/studio.ts luau tests/transfer.studio.luau Client` to check both
  match transfer screens, progress and recovery without teleporting.
- **Check phone controls and mastery** on the opening hangar. Run
  `bun tools/studio.ts luau tests/touch_hud.studio.luau Client` and
  `bun tools/studio.ts luau tests/mastery.studio.luau Client` from `roblox/`.
  To play through a reward in Team Battle, use the server hook to hold the bots
  with `calm`, invoke `knockout` five times, then `finish`. Check Sky Ace appears
  in the rewards and can be equipped from the Paint tab in the Garage.
- **Check career and battle menus** on that same opening screen. Use
  `bun tools/studio.ts luau tests/battle_menu.studio.luau Client` to check the
  Team menu, Next Tank and their phone layouts. Run `daily_goals.studio.luau`,
  `solo_bests.studio.luau`, `solo_results.studio.luau` and `rotation.studio.luau`
  the same way for daily rewards, per-map records, phone results and keeping
  the current panel through rotation.
  For a career check,
  start a team game, drive, then use `finish`. A first active match unlocks
  Solar Flare. Equip it, start another round, and drive to see both trails.
  A fresh Studio session resets the profile. The headless tests exercise saves
  and reconnects against a simulated store.
- **Bots play on.** In a play test the bots shell everything, houses included: a cottage
  you mean to test may be rubble by the time you strike it. Check what `strike` returns
  (`House`, not `Tree`), restart the play test for a fresh map, and test the first
  houses soon after it starts.

## Checking an immediate launch

For paired house-preparation and damage checks, see [Measuring house destruction during a cold join](house-cold-start.md).

Use `tests/join_timing.studio.luau` as a temporary LocalScript in
ReplicatedFirst in an isolated Studio slot. Its Play request goes through
the hangar's own launch path. Record menu, server readiness and the first
dressed player hull separately. A direct ready vote through the remote
bypasses the client wait. Remove the probe before other tests.

`OpeningAssets` warms the visible models, their textures and bot liveries
while the player browses. The opening map waits for its local trees and
ground cover as well. A timed ballot takes over from a pending Play
request. Ongoing multiplayer matches never wait for a joining client.
Check the console for preload failures and timeouts alongside the timing
line. A Studio restart still shares the machine's disk cache.

### Measuring a cold Studio join on macOS

Use a separate Studio process with a new temporary directory for each cold
sample. Leave the ordinary Roblox cache alone. Pick an unused local slot
with `studio-slots.ts status`, check the Studio limit, and open the actual
dry-run place. For example, when slot 3 is free, run the following from
the repository root.

```sh
export STUDIO_SLOT=3
bun roblox/tools/publish-place.ts --dry-run
mkdir -p roblox/build/studio-slots
place="$PWD/roblox/build/studio-slots/SloppyTanks-slot$STUDIO_SLOT.rbxl"
cache=$(mktemp -d /private/tmp/sloppy-cold.XXXXXX)
cp roblox/build/SloppyTanks.rbxl "$place"
open -g -n --env "TMPDIR=$cache/" -a /Applications/RobloxStudio.app --args -task EditFile -localPlaceFile "$place"
```

Once the new slot is listed, claim it and run `studio.ts sync --full --scripts-only`.
Check `du -sk "$cache/Roblox/rbx-storage"` before and after the first play.
There should initially be only Studio metadata. If this folder is missing
or already full, discard the setup and record why. Run the immediate-launch
probe above. Stop the play test and repeat in the same process for a return
visit. A quick repeat can still be downloading assets from the first round.
Keep every timing, timeout and failure. Release and stop just that test slot.

`JoinTiming` starts in ReplicatedFirst. It excludes opening Roblox and
connecting to the server. `menu` measures the active Play button and `hull`
measures the dressed tank with the loading screen gone. `DrawPending`
names any tank meshes or tank and Village ground textures still loading in
the first 20 frames. One texture can explain several pending tank parts.
`FirstDraw status` reports failures, timeouts and unconfirmed fetches separately.
A warm mesh can have status `None`. Zero pending requests alone cannot
confirm a successful download.
Compare an immediate capture with a settled one to distinguish a missing
model from texture sharpening. Studio runs the server and client together
and cannot establish real phone or published-server timings.

## Measuring the cost of lobby art

Use an isolated Studio file. In Edit mode move the Hangar, Solo and Team
modules and their numbered pages from `StarterPlayerScripts.SloppyTanks.VoteShots`
to `ServerStorage` for the comparison runs. Leave the six ballot photos
alone. Restore all twelve modules for the normal runs. Record both
`Loading: game replicated` and `Loading: joined` in the client console.

Keep raw samples in local artifacts or a commit description. Before moving
art to uploaded assets, repeat the comparison on a limited connection in a
published test place. Separate cold and cached joins. Check when the hangar
pictures appear as well as when its controls work. Local Studio timings
and its join size breakdown cannot establish the download cost on a phone.

## Seeing the game

- **Studio draws nothing while the display sleeps.** `screen_capture` and `shot` then hang
  or return no image, and clicks land nowhere. Logic still runs, so part counts and
  console checks work; captures do not. Do not keep the Mac awake on your own (no
  `caffeinate`, no changes to sleep or lock settings): tell the user what you need and
  ask them to wake the screen, or work on what needs no pictures meanwhile.
- **Hold the camera** to compare like with like: bind a function at
  `Enum.RenderPriority.Last.Value + 10` in a `Client` probe that sets
  `workspace.CurrentCamera.CFrame` every frame (and `FieldOfView`, vertical). The game's
  overhead camera is `Camera.luau`'s: the eye at zoom × (0, 0.93, 0.72) m from a point
  0.7 m over the tank, 43° vertical field of view, zoom 34 by default.
- **Quality:** Studio lowers its automatic quality (no shadows) when its window is small
  or covered. Set `settings().Rendering.QualityLevel = Enum.QualityLevel.Level21` from a
  `Client` probe before capturing. A Studio behind other windows runs its play test at
  15 fps; captures still work.
- **Screen GUIs draw into every capture.** The opening vote covers the field.
  Disable the `PlayerGui`'s `LayerCollector`s from a Client probe (and any added
  later) before capturing the world. To refresh the voting photos, save clean
  16×9 captures named `Village.png`, `Harbor.png`, `Quarry.png`, `Neighborhood.png`,
  `Classic.png` and `Cockpit.png` in one folder. Run
  `bun roblox/tools/pack-vote-shots.ts <folder>` and commit the six modules in
  `src/client/VoteShots/`. The images ship with the place. Larger
  illustrations span multiple modules to fit Studio's script size limit. To refresh
  the hangar separately, use `bun roblox/tools/pack-vote-shots.ts <folder> Hangar Team Solo`
  with the backdrop and two mode illustrations as PNGs of those names. The
  mode cards and full-screen transfer views share the same two cached images.
- **`screen_capture` gives about 1.5 frames a second** however it is called (requests in
  parallel do not help). That is enough for a pose and useless for motion: see
  [practices](practices.md#judge-motion-from-video).
- **For motion, use `video_capture`**: `{"is_start":true,"datamodel_type":"Client"}`
  during a play test, act, then `is_start:false`, which returns the paths of an H.264
  file of the play test's own frames, its `manifest.json` (`creation_timestamp_ms`, the
  frame count) and per-frame times, under `~/Library/Roblox/tmp-capture-storage/mcp/`.
  It records 30 frames a second with Studio in front and 15 behind other windows,
  whatever covers it. `roblox/tools/video/studio-record.ts` wraps it. macOS's own
  `screencapture -v` is no substitute: it records a region of the screen, so it records
  the window in front of Studio, and it needs Screen Recording permission, which takes
  effect only once the app the shell runs under is relaunched.

## When Studio misbehaves

Studio hangs, stops answering MCP, or shows a dialog that blocks work (often "Auto
Recovery File Found", which clicks cannot reach on a locked screen). Restart it rather
than waiting:

1. Quit it: `pkill -TERM -x RobloxStudio`, then `pkill -9 -x RobloxStudio` if it is still
   running after 30 s.
2. Move the place's recovery files,
   `~/Library/Application Support/Roblox/RobloxStudio/AutoSaves/<placeId>_AutoRecovery_*.rbxl`,
   into `AutoSaves/Archived/` with a timestamp suffix. This is what the dialog's Ignore
   does. Never delete them.
3. Reopen the published place in edit mode:
   `open -a /Applications/RobloxStudio.app --args -task EditPlace -placeId <placeId> -universeId <universeId>`
   (the `roblox-studio:` URL scheme is not registered). It stays signed in.
4. Wait (bounded) until `list_roblox_studios` lists it, then `sync --full`.

The published place is 138977177082568 in experience 10782200379.

## Publishing

Two routes, both described in the README's Publishing section:

- `bun roblox/tools/publish-place.ts` builds with Rojo and publishes through Open Cloud. It
  needs a key with Assets read and write access for the experience in `~/roblox-sloppy-tanks-place-api-key.txt`,
  which only the owner can create. Works with the screen locked.
- Studio's File → Publish to Roblox, driven through the desktop's accessibility tools
  (computer use, `app_menu` path `["File", "Publish to Roblox"]`). Needs the user to grant
  access to Studio and the Mac unlocked: a locked Mac blocks Studio's menus.

Sync first when publishing from Studio. The API builds directly from the checkout. Keep the experience
private and the place's `HttpService.HttpEnabled` off; Studio's MCP HTTP allowlist holds
`127.0.0.1` alone (for `sync`'s file server). Never print, copy or commit an API key:
tools read them from files in the home directory.
