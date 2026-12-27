# Sloppy Tanks

A browser tank game with destructible cover, team battles and solo survival. The game is Rust compiled to WebAssembly: the simulation runs on Rapier, a custom renderer draws handwritten WGSL through WebGPU (`wgpu`), or WebGL2 where the browser has no WebGPU, and the desktop app's egui shell, built for the page, draws the menus and HUD and plays the sound. Multiplayer rooms run the same Rust simulation in a native Rust server.

## Run

Use [Bun](https://bun.sh/docs/installation) 1.5.0 and Rust through [rustup](https://rustup.rs). On macOS:

```sh
brew install rustup                 # once per machine
curl -fsSL https://bun.com/install | bash -s "bun-v1.5.0"
export PATH="/opt/homebrew/opt/rustup/bin:$HOME/.cargo/bin:$HOME/.bun/bin:$PATH"
rustup toolchain install        # in the checkout: the toolchain rust-toolchain.toml pins
cargo install wasm-bindgen-cli --version 0.2.130 --locked
bun install --frozen-lockfile   # once per checkout or worktree, and after dependency changes
bun run wasm                   # build the page's Wasm; rerun after Rust or WGSL edits
bun run dev
```

`rust-toolchain.toml` pins the Rust release, rustfmt, clippy and the
`wasm32-unknown-unknown` and `x86_64-unknown-linux-musl` targets. The wasm-bindgen CLI must match the `wasm-bindgen` crate pin
(0.2.130). Homebrew's `rust` formula provides a `cargo` that ignores
`rust-toolchain.toml`, so rustup's must come first on `PATH`:

```sh
export PATH="/opt/homebrew/opt/rustup/bin:$HOME/.cargo/bin:$PATH"
```

Bun handles dependency installation, TypeScript checking, tests and script
execution; Vite, running on Bun, bundles the game and serves it in development. `.bun-version` and `package.json` pin its
version; CI reads `.bun-version`. Installs use isolated linking and committed
`bun.lock` files. Root
dependencies cannot run install scripts. Cloudflare's Wrangler is isolated in
[`tools/deploy/`](tools/deploy/README.md) and installs only when a Cloudflare command
needs it; that package trusts only its `esbuild` and `workerd` setup scripts.
Wrangler is the only tool in the current build and deployment workflow that
requires Node.js. CI uses 26.13.1 and the
launcher accepts Node.js 22 or newer.
Run `bun add` to change dependencies and commit the affected lockfiles.

`bun run typecheck` uses `bun check --no-script` so the native checker cannot invoke
this project's separate `check` quality gate. oxlint lints the TypeScript and the
`.mjs` scripts, which `bun check` reads but does not type-check; Prettier formats.
The browser build has no standalone TypeScript compiler dependency.

Optionally, cache compiler outputs across checkouts with [Kache](https://github.com/kunobi-ninja/kache),
which pays off when every change gets its own worktree. Set it as Cargo's wrapper in your
user-level `~/.cargo/config.toml` (not the repository's, so CI stays plain):

```sh
cargo install kache --locked
printf '[build]\nrustc-wrapper = "%s"\n' "$HOME/.cargo/bin/kache" >> ~/.cargo/config.toml
```

A new worktree then restores whatever another checkout already compiled instead of
compiling it again. The repository's `.kache.toml` keeps the crates you edit on rustc's
incremental compilation, which Kache otherwise strips so it can share them: those rebuild
in place, uncached, while dependencies and release builds stay cached.
Bypass it for one command with `KACHE_DISABLED=1`; `kache explain` says why a crate
missed the cache.

Open the URL Vite prints, normally `http://127.0.0.1:5173/sloppy-tanks/`. The page
(`index.html`) is the desktop app's egui shell (`crates/desktop`) built for wasm32: Vite
serves its release Wasm from `src/generated/shell/`; it does not compile Rust, so run
`bun run wasm` again after changing a crate. The page's query reads as the app's command
line: `?debug` is `--debug`. `?map=<id>` picks Battle Setup's map (an extra level only
with `?debug`), `?multiplayer` opens its Multiplayer tab and `?room=<CODE>`, an invite
link, opens the tab with that room selected. The address then follows the tab and the
room, so a reload comes back there, and JOIN ROOM takes back a seat the room still holds.
A page on localhost lists the local game server (`bun run server:dev`) unless the
build names a directory; there and on the dev site, `?directory=<url>` names another, and
rooms take the network tools `?latency=`, `?jitter=`, `?stall=` (milliseconds), `?dodge=0`
and `?shooter=0`. Until the shell shows its first frame, the page's own loading view
shows the download and, when the game cannot start, why, with a retry; the shell reports
to it and to measurements through `crates/desktop/src/page.rs` (the root's `data-shell`
and `sloppy:*` performance marks).

For a device with no inspector at hand (an iPhone), `?trace` turns on a trace in that
browser until `?trace=off`: each second, and at every GPU device, loss, error, large
allocation, socket and page event, the page notes what it does, keeps its last GPU calls,
and uploads the notes to the server directory, where `GET
https://directory.sloppytanks.com/traces` lists the latest. The notes live in
`localStorage`, so a page the system killed uploads them on its next load.

The page draws with WebGPU where the browser offers it (HTTPS or localhost, and a supporting browser and GPU) and with WebGL2 otherwise; `?webgl` forces WebGL2. It downloads only the build it plays.

A returning visit reads the vehicle models and its map's scenery from the browser's IndexedDB instead of generating them again (a release that changes no model keeps them); `?geometry-cache=off` neither reads nor stores them, for comparing the two.

To try a build on a phone or tablet, `bun run tunnel` builds the game and prints a temporary `https://….trycloudflare.com/sloppy-tanks/` link (needs `brew install cloudflared`; see [docs/cloudflare-tunnel.md](docs/cloudflare-tunnel.md)). Anyone with the link can open it while the command runs; restart it after changing the source.

## Play

The game also comes as an app: for Macs, iPhones and iPads from the
[App Store](https://apps.apple.com/app/sloppy-tanks/id6829385069), and for Windows from
the [latest release](https://github.com/vladf1/sloppy-tanks/releases/latest).

Choose Skipper, Bruiser or Big Rig, then select a map and difficulty:

- **Team Battle:** six versus six, with respawns. First to 100 kills or the highest score after five minutes wins; a timed tie enters next-kill overtime.
- **Solo Assault:** survive ten minutes on one life against up to six enemies at once, with unlimited replacements. The clock shows how long until you beat your previous survival time on this map and difficulty. After a full clear, the target is one more kill than your best.
- **Maps:** Pine Village, Harbor Havoc, Dusty Dig and the Neighborhood (Senda's stucco
  streets on a hillside, its houses drawn from Blender models in `assets/blender/`). The
  Neighborhood's hills are drawn under a level battle: tanks follow the ground, guns tip
  up or down by themselves and shells fly straight to where they land, lobbed when a
  crest stands between. A slope neither blocks a shot nor slows a tank.
- **Difficulty:** Easy, Normal or Hard; fixed for the round and saved locally.

Your tank, single-player mode, map and difficulty are remembered in this browser.
The overhead/first-person view and overhead zoom are remembered too, and shared
between single player and multiplayer. Playing an extra level or an online team
battle keeps your preferred single-player mode for the next standard map.

Opening the game with `?debug` adds two stress levels, marked **EXTRA**, to
the map dropdowns: **Stress Grid** (30 tanks among 83 destructibles) and
**Scrap Yard** (30 tanks in a compact yard whose cover rebuilds). In single player
they are an endless 15 v 15 team battle with your chosen tank; online they follow
the room's rules. Players are nearly invulnerable on both, and pickups are ten
times stronger. These rooms are hidden from the list in normal play. Looking up one
by code or invite link still shows it.

| Control            | Action                                                   |
| ------------------ | -------------------------------------------------------- |
| WASD / arrows      | Steer toward a screen direction; opposite input reverses |
| Mouse              | Aim the turret                                           |
| Hold left click    | Fire                                                     |
| Right click        | Drop a mine                                              |
| 1–5 / ammo buttons | Select Standard, Spread, Rocket, Ricochet or Piercing    |
| Q / E / scroll     | Cycle stocked ammunition                                 |
| Shift + scroll     | Zoom                                                     |
| V / ◎ button       | Toggle the first-person view from the turret             |
| Escape / Pause     | Pause                                                    |
| ⚙ button           | Settings: sound, graphics, debug tools, privacy          |

In Settings, **Master volume** controls all audio. Turn **Music** down to zero to keep only the engine and battle effects. Choose **Save** to keep both levels. In the browser, sound starts after a click, tap or key press. The garage theme plays in setup and between rounds. Each map has its own battle score, including the two debug maps. Pine Village has a woodwind and horn theme, Harbor Havoc a breakbeat, Dusty Dig a desert guitar chase and Neighborhood a funk groove. The score quiets when you pause and the engine rises with the tank's speed. Listen for the snap of a falling tree, the thud of its crown landing, falling roofs and the watchtower hitting the ground.

Settings' **Graphics: Auto / High / Medium / Low** is saved like the other choices. Auto keeps the frame rate smooth: desktops start with the full picture, while tablets and phones start on Medium at one rendered pixel per CSS pixel, tablets without multisampling. As the frames allow, Auto lowers or raises the 3D scene's resolution in small steps and the quality tier with it. High is the full picture; Medium drops ambient occlusion and fine ground and cloud detail; Low also drops bloom and halves the shadow map. A fixed tier draws at full resolution and never adapts, and High also keeps multisampling on a tablet after a reload. Stats for nerds (`?debug`, then N) shows the tier, the render scale and the GPU's frame time.

In first person the camera sits on your turret: the mouse turns it (click the arena to capture the pointer; Esc frees the cursor and a second Esc pauses), WASD steers relative to where you look, the compass above the ammo strip shows which way the hull points, and pickups turn see-through. On touchscreens the drive stick's sideways push turns the view (forward and back drive toward it), and dragging the finger that fires fine-tunes the aim. While destroyed, you watch from above and the pointer stays captured for the respawn; press Esc to pick another tank.

Losing focus clears held input, while hiding the page pauses single player and suspends your controls in multiplayer. Standard ammunition is unlimited; collect crates for special ammunition. Power-ups provide rapid fire, speed, shields, repairs and automatic laser defense. Enemy hull damage and kills earn Veteran, Elite and Heroic ranks; death resets rank progress. Timber and cargo break apart, drums explode, and destroyed cover opens routes. Allied tanks block shells without losing hull health or shields; rockets detonate on contact, with their existing self-damage rule. Bots hold fire when an ally blocks a firing lane, including spread pellets.

On iPads, car screens and other touchscreens, touch controls appear automatically (in the [iPad app](#iphone-and-ipad) too): drag the stick in the bottom-left corner to drive (shorter drags move slower), and touch the arena to aim and fire: the turret turns toward your finger and fires until it lifts, and the finger can stay down and slide. Tap ✹ in the bottom-right corner to drop one mine, tap an ammo slot in the weapon strip between them to select it, and use − / + to zoom. The mine button shows its cooldown. In a page, Settings' **Touch controls: Auto / On / Off** is saved: Auto shows them where the browser reports a touchscreen and from the first touch on a touch laptop, and Off keeps keyboard and mouse on the full-size layout. The phone edition always
uses touch controls. The desktop app plays with a keyboard and mouse.

Automatic fire waits until spawn protection expires. Firing manually ends it immediately.
In the overhead view, tap **FIRE** for one tracked shot or hold it for continuous fire.
To aim manually, drag from anywhere on the FIRE ring and lift to shoot.
Slide back to where your thumb landed until **CANCEL** appears to let go without firing.

Phones (a touchscreen whose shorter side is under 600 px, the [iPhone app](#iphone-and-ipad), or any device with `?phone`) get a limited edition: Battle Setup offers only the tank, the map, the two tabs, the battle format (Team Battle or Solo Assault) and single player's difficulty, one key that steps from Easy (where a phone starts) through Normal and Hard and is saved apart from a larger screen's, and the arena shows nothing but the drive and fire sticks, the ammo key and the mine button round the fire stick, a small scoreboard, − / + zoom, the first-person ◎ and pause keys along the top, and the mid-screen notices. Touch the arena to aim and fire. In first person, steer with either thumb. Slide **FIRE** sideways to turn while shooting, then return to where you first touched it to steer with the drive stick again. Lift to stop firing. The compass shows the hull’s direction. Phones start with a farther camera until you zoom, the farthest when held upright, where the screen is narrow (the zoom is remembered), and draw no overhead aiming reticle. Multiplayer on a phone is one button with no room list: it joins the busiest compatible room with a free seat (preferring a battle under way), showing that room's map, or creates a room on the chosen map with Easy bots filling the teams. In a room the menu keeps only the room, what is happening, the results and the actions: room rules, team and tank changes need a larger screen. There is no ammo strip on a phone: the ammo key shows the loaded round and how many remain (dim while only Standard shells are aboard), and a tap loads the next round you carry, as E does. The smaller mine button beside it drops a mine and shows its cooldown. Open Settings from the pause menu. For help with the current camera, tap **?** in single player or **Controls** in a room. In an iPhone's browser Battle Setup suggests adding the game to the Home Screen, which gives it the whole screen.

Team-only HUNTER Humvees make hit-and-run TOW attacks. They prefer isolated targets, plan an escape before firing, and withdraw behind cover (or open distance when no cover is available). After reloading and a short pause, they approach from a different position. They remain lightly armored and do not escort the player. They stop for 0.9 seconds to aim and stay exposed for 0.65 seconds after launch; a TOW deals 75 base damage. Most Humvee kills erupt in a fireball and tumble as a whole vehicle; roughly one in five instead leaves a quietly smoking wreck with a small hop.

Choose **END BATTLE** from the pause menu to finish early and see your current stats without declaring a winner. In Solo Assault, choose **RESUME** to keep playing or **END RUN** to confirm. On a phone the report shows kills alongside time alive in Solo Assault or damage dealt in Team Battle. On larger screens the battle report includes eliminations, busiest rolling minute, longest life, best killing spree, damage dealt, highest rank, average kills per minute, direct projectile hit rate, five-second multikills, low-hull kills, revenge, previous-life ordnance kills, mine kills, demolition, pickups, hull damage taken, and shield damage absorbed. Earned callouts celebrate feats such as ONE-TANK ARMY and DEAD BUT DANGEROUS. Survival time excludes pauses; direct hit rate excludes splash-only hits and counts spread pellets individually. Personal bests are saved in this browser separately for each mode, map, and difficulty. PLAY AGAIN immediately starts another round with your current settings; BATTLE SETUP returns to the menu.

## Development

```sh
bun run check          # the CI gate: formatting, Wasm and Vite builds, lint, types, clippy, server, all tests
bun run wasm           # the page: the egui shell's release Wasm and glue into src/generated/shell/, its shader tables into src/generated/shaders/
bun run wasm:fast      # the same built for compile time, to check how a change looks (never to time or deploy)
bun run wasm:engine    # the sloppy-web engine into src/generated/engine/ (fixtures, game preview, WireView)
bun run wasm:all       # both
bun run test           # script, directory, traffic-bot and pilot tests (needs bun run server:build and pilot:build)
bun run test:rust      # simulation, net, renderer and server tests (cargo test --workspace, without the desktop app)
bun run validate       # ten seeded full matches and reset checks
bun run build          # production output in dist/ (builds the Wasm first)
bun run lint:fix       # safe oxlint fixes
bun run format         # Prettier for tests, scripts, tools and docs; cargo fmt for Rust
```

[AGENTS.md](AGENTS.md) is the development guide: code conventions and the simulation, determinism and rendering rules. [scripts/README.md](scripts/README.md) lists the browser fixtures and performance measurements. The engine was ported from the TypeScript game at `35afd91` (in Git history) and differs from it on purpose in Rapier 0.36's contact response, zlib-rs level 2 WebSocket compression, square cargo fittings on the three moored harbor ships and ownerless damage sent as `owner: 0`.

| Crate / directory | Target        | Owns                                                                                     |
| ----------------- | ------------- | ---------------------------------------------------------------------------------------- |
| `crates/core`     | native + Wasm | Simulation, rules, bots, maps (`sim/`), meshes and models, multiplayer protocol (`net/`) |
| `crates/render`   | Wasm          | The WebGPU/WebGL2 renderer, WGSL shaders, presentation, effects and cameras              |
| `crates/web`      | Wasm          | The wasm-bindgen API: `Game` (single player) and `NetGame` (a room page)                 |
| `crates/server`   | native        | The multiplayer server: HTTP, WebSocket rooms, limits, monitor and dashboard             |
| `crates/desktop`  | native + Wasm | The app and the page: a window on wgpu (Metal, Direct3D 12, WebGPU), egui menus, HUD     |
| `crates/pilot`    | native + Wasm | Pilots: headless players that join rooms over the network and play with the bot brain    |

| Area                           | Starting points                                                                                                               |
| ------------------------------ | ----------------------------------------------------------------------------------------------------------------------------- |
| Startup and game loop          | `crates/desktop/src/{main,app}.rs`, `crates/web/src/game.rs`                                                                  |
| Simulation and match lifecycle | `crates/core/src/sim/simulation.rs`, `crates/core/src/sim/match_state.rs`                                                     |
| Driving, weapons and damage    | `crates/core/src/sim/{tank_driving,weapons,projectiles,damage}.rs`                                                            |
| Bots and navigation            | `crates/core/src/sim/{ai,bot_strategy,bot_movement,navigation}.rs`                                                            |
| Maps and scenery               | `crates/core/src/sim/maps.rs`, `crates/core/src/models/scenery.rs`, `crates/render/src/presentation/{model_catalog,theme}.rs` |
| Models and materials           | `crates/core/src/models/{tank_model,cover_model}.rs`, `crates/render/src/{model,material,shader}.rs`                          |
| Balance and progression        | `crates/core/src/sim/{data,combat_rules,difficulty,veterancy}.rs`                                                             |
| Multiplayer                    | `crates/core/src/net/`, `crates/web/src/net_game.rs`, `crates/desktop/src/room.rs`, `crates/server/`                          |
| Controls, UI and sound         | `crates/desktop/src/{input,audio}.rs`, `crates/desktop/src/ui/`                                                               |

`?autoplay` assigns bot controls to the player slot for the first single-player round.

Multiplayer is available on the [production site](https://sloppytanks.com/?multiplayer)
and the [dev site](https://dev.sloppytanks.com/?multiplayer), each with its own
server environment. Battle Setup's tank and map choices sit above its two tabs,
**Single player** and **Multiplayer**, and stay put when you switch: the tank you
pick is the one you drive online, and the map is the one a new room plays.
The Multiplayer tab lists open rooms (it polls only while shown) below a **New room**
row that holds the new room's match length and Humans only choice. You play under a
name you type (up to 21 ASCII letters, digits, spaces and `-_.'`) or one drawn from
two fixed word lists (`Swift Falcon`), kept between visits; the dice beside it draws
another. The App Store apps only draw names, and their servers seat any other name
under a drawn one, so they show no text a player wrote. Other players' names float
over their tanks in a room, pilots' too; fill bots wear none. Bots show **BOT** beside their names in the
kill feed, the scoreboards and the room's player list: fill bots, pilots, and a bot
standing in for a player who left or paused, which plays under a bot's name and score
until the player returns. **Auto**
picks the team with fewer human seats (including reconnect reservations); choosing
Blue or Red repaints the tank previews. The button where single player has **GO!**
reads **Create room** for the new room, which starts playing immediately, or
**Join room** once you choose an open room. Friends can join later through the list
or by typing the room's code; joining again keeps a seat that is still reserved.
Listings show human player counts, map, bot mode, round time and score.

The online HUD shows power-up time remaining, highlights critically low hull,
and explains who destroyed you and which weapon caused it during respawn.

Online the battle keeps playing behind the in-game menu and Settings: while either
is open a bot drives your tank (in humans-only rooms it idles), and closing them
takes it back. The in-game menu shows the room's rules as text. Between rounds it leads with the
last round's result; everyone stays in the room, so **Play again** keeps the group
and its teams together, while **Battle Setup** leaves the room (closing it if you
were the last player). The host can unfold **Change rules**, and anyone can change
team or tank for the next battle. If the connection drops, a dialog
replaces the menu while the game reconnects on its own. If it gives up, the
dialog says why (lost connection, room closed, seat expired, seat opened in
another tab, or a game update) and offers what still works: try again, play
here, reload, or return to Battle Setup.

New rooms default to **Humans only (no bots)**. Empty seats stay empty, and
paused or disconnected players remain idle and vulnerable. Uncheck it when
creating, or pick a bot difficulty between rounds, to fill the six-versus-six
teams with bots. Bots also drive absent humans in that mode. Up to eight people can join, with six
human seats per team. Reconnect within 30 seconds to reclaim the same seat.

The last explicit departure removes the room and frees its simulation. An
accidental disconnect hides an empty room from the list while retaining the
30-second reconnect grace. The host can end a round or choose settings for the
next round. Accounts and saved matches are not required; a server restart ends
the current match.

**Stats for nerds** is available during multiplayer battles on a page opened with
`?debug`: click the bottom-right link or press **N**. Network rows show RTT, received update count/rate, update
age, server tick and input sequence sent/acknowledged. A received update is one
full-state message or snapshot batch; an input acknowledgement confirms the
server processed an input sequence. Feel rows show how far behind your own tank
other tanks are drawn (view delay), how long a click takes to show its muzzle
flash, how many of the shots drawn at once the server fired too and how close
their shells were to the server's, how far the
server's impact was from a tank you hit as your screen drew it (the server judges
your shells where you saw the targets, up to 200 ms back), how far the shells that hit
you were drawn from your tank just before they struck (enemy shells close in on your
tank's present), and your tank's prediction corrections by cause. Render includes GPU geometries and textures.

**Pilots** stand in for other people when you try multiplayer: headless players that
join a room through the game's own network client and fight with the bot brain. A pilot
can hunt a player you name or escort them. Run them from this machine
(`bun run pilot -- --room CODE --hunt NAME`, see [crates/pilot](crates/pilot/README.md)),
or from Cloudflare regions through the bots control page (**Mode: Pilots**) or
`bun run bots -- start wnam 2 --room CODE --hunt NAME` (see [bots](bots/README.md)), to
feel the room from there. Each reports its RTT, view delay, fire-to-flash time and hits.

The [plan](docs/multiplayer-plan.md) records remaining playtest gates and the
[server guide](crates/server/README.md) describes local development and deployment.

## Desktop builds

`crates/desktop` is the same game as a native app for macOS and Windows, no browser:
the Rust `Game` and `NetGame` the page drives, drawn with wgpu on Metal or Direct3D 12,
with menus and HUD in egui and the textures and sounds from
`public/` built into the executable.
The window opens at 1280×800 points and has a minimum of 1100×720. Its menus and HUD
follow the web edition's desktop layout; fullscreen and Quit are native controls.

```sh
bun run desktop          # the app for this machine
bun run desktop:mac      # Sloppy Tanks.app for Apple silicon, macOS 12 or newer, to try here
bun run desktop:windows  # sloppy-tanks.exe, on Windows with the MSVC build tools
```

Both land in the ignored `artifacts/desktop/`. Players get the Mac app from the App Store
alone ([App Store and TestFlight](#app-store-and-testflight)), so a local Mac build carries
only an ad-hoc signature and runs on the Mac that built it. Build through the script rather than `cargo build`: it stamps the
content version multiplayer joins send, which must match the servers' (the same one the
page carries), as well as the release and commit Battle Setup shows. It adds the Apple silicon
and Windows targets with rustup when they are missing and uses the `desktop` Cargo profile, which
optimizes everything for speed with fat LTO and one codegen unit. Pull-request artifacts skip
LTO and use parallel code generation to compile faster (do not measure performance on them); App Store builds, main's Windows release and local builds
keep the full release optimization. CI keeps separate caches for these compiler settings:
[seed-windows-cache.yml](.github/workflows/seed-windows-cache.yml) seeds the pull requests'
Windows cache on main, which builds the iOS simulator app as they do and so shares its cache. Release
builds use the fat-LTO cache from main. `cargo run -p sloppy-desktop` works for quick local
tries, but servers refuse its unstamped content version. The
[Apps workflow](.github/workflows/desktop.yml) builds the Windows executable and the iOS
app for the simulators on pull requests that
touch the crates or assets and on main, and keeps them as run artifacts, along with Cargo's
compilation timing reports. macOS clippy and shell tests run alongside the app builds in
the `desktop-check` profile, without optimizing the GPU and window dependencies, while
retaining workspace line tables for panic backtraces. Linux CI leaves
the crate out (`--exclude sloppy-desktop`), since its window and audio crates need
system libraries there. Main's Windows build also replaces the repository's
[latest release](https://github.com/vladf1/sloppy-tanks/releases/latest), under a file
name that stays the same, so
[this link](https://github.com/vladf1/sloppy-tanks/releases/latest/download/Sloppy-Tanks-Windows.exe)
always fetches the newest.

### iPhone and iPad

The same crate builds as one iOS app for iPhone and iPad (iOS and iPadOS 16 or newer,
full screen, held sideways or upright). On an iPad it has the web edition's tablet touch controls: the
drive stick in the bottom-left corner, a finger on the arena to aim and fire, and the mine
button with − / + zoom in the bottom-right corner. On an iPhone it plays the web's phone
edition (see [Play](#play)). An iPhone Duo uses that layout on its outer screen
and switches to the tablet layout on its inner screen. A hardware keyboard plays as on a Mac (arrows or WASD, Space,
1–5, Q/E, V). There is no Quit or fullscreen, and single player pauses when the app leaves
the screen. It needs a Mac with Xcode:

```sh
bun run ios                                 # artifacts/ios/: Sloppy Tanks.app and an .ipa for devices
bun run ios -- --install                    # also install and open it on the iPhone or iPad on a cable
bun run ios:simulator -- --install          # artifacts/ios-simulator/, opened in a booted simulator
bun run ios:simulator -- --install --ipad   # the same, in an iPad simulator
```

`--install` takes a booted simulator of either kind, booting an iPhone simulator when
none is, or the one device on a cable (or the only one paired; with several,
`SLOPPY_IOS_DEVICE` must name one); `--iphone` or `--ipad` takes only that kind. A
device build is signed with an Apple Development identity and the provisioning profile
Xcode keeps for the bundle identifier (the team's wildcard profile covers it), and
installs only on the devices that profile lists; `SLOPPY_IOS_PROFILE` and
`SLOPPY_IOS_IDENTITY` choose others, and `SLOPPY_IOS_DEVICE` the device or simulator to
install on. Simulator builds need no signing. Like the Mac app it carries the content
version, so it joins the same multiplayer servers.

The Windows executable
is unsigned, so SmartScreen asks once: **More info**, then **Run anyway**. Start it with
`--debug` (for example `"Sloppy Tanks.app/Contents/MacOS/sloppy-tanks" --debug`) for
the extra levels a `?debug` page offers. Settings and personal bests live in
`~/Library/Application Support/Sloppy Tanks/` on macOS and `%APPDATA%\Sloppy Tanks\` on
Windows.

### App Store and TestFlight

The [Apps workflow](.github/workflows/desktop.yml), run by hand on main (Run
workflow in GitHub's Actions tab, or `gh workflow run desktop.yml --ref main`), also
builds the iOS app and the Mac app for the App Store and uploads them to App Store Connect
(the app
`me.fridman.sloppy-tanks`, one record for both), from where iPhones, iPads and Macs
install them through the TestFlight app. Each upload waits until Apple has processed the
build and fails if Apple finds it invalid. Testers on the App Store Connect team get every
build through the internal group "Team"; anyone else joins an external group or its public
link, which needs Apple's beta review for each new version. The same builds run locally:

```sh
bun run ios -- --app-store             # artifacts/ios-app-store/: the .ipa signed for the App Store
bun run desktop:mac -- --app-store     # artifacts/mac-app-store/: the sandboxed app in a signed .pkg
bun run ios -- --app-store --upload    # also upload it and wait until TestFlight has it
```

Both are signed with an Apple Distribution identity and an App Store provisioning profile
(found as for device builds, or named by `SLOPPY_IOS_PROFILE` and `SLOPPY_MAC_PROFILE`),
and stop without them. The Mac app runs in the App Sandbox with network access only (its
settings move to the sandbox's container) and goes in a package signed by a 3rd Party Mac
Developer Installer identity. The version is package.json's and the build number
`SLOPPY_APP_STORE_BUILD`, which CI sets to the workflow's run number: App Store Connect
takes one to three integers that rise with every upload, not the release's four parts.
Once a version is released on the App Store it takes no more builds, so bump
package.json's version for the next. `--upload` uses an App Store Connect API key
(`SLOPPY_APP_STORE_KEY`, the .p8 file, `SLOPPY_APP_STORE_KEY_ID`,
`SLOPPY_APP_STORE_ISSUER`; its Developer role can upload and read builds but not create
certificates or profiles), the repository's `NOTARY_API_KEY` secrets in CI. CI
signs with the repository's `APP_STORE_CERTIFICATES` (a base64 .p12 with both
identities), `APP_STORE_CERTIFICATES_PASSWORD`, `IOS_APP_STORE_PROFILE` and
`MAC_APP_STORE_PROFILE` (the base64 profiles) and uploads nothing without them; the
certificates and profiles expire after a year and are replaced there. Every iOS and Mac
bundle carries a privacy manifest (`PrivacyInfo.xcprivacy`) with Apple's reason for each
required-reason API its executable uses, and the build stops at one the script has no
reason for (`REQUIRED_REASON_APIS`).

`--app-store` also enables the shell’s `app-store` feature, which hides the Developer
settings section. `--store-edition` gives a build signed to run here (the simulator app
or a local Mac app) that feature and the App Store's servers, so the store's screenshots
show what its players see: `bun scripts/build-desktop.mjs --ios-simulator --store-edition`.

The App Store's builds play online in the `app-store` environment, whose machines run a
server for each of the five most recently promoted distinct content versions from
the Apps workflow's TestFlight runs, so testers and App Review play a build before its release and the iOS and Mac
versions can be released apart, each whenever Apple approves it
([App Store machines](crates/server/README.md#app-store-machines)). Online play
requires a server for the app's content version. Single player works independently.

The store listing points at two pages the site serves beside
the game, `/privacy` and `/support` (`public/privacy.html`, `public/support.html`), which
every app and the page also open from Settings' About row; keep the privacy policy true
to what the game sends. The web page's Battle Setup links to the apps' App Store page in
its bottom-left corner (`links::APP_STORE`).

## Assets

Runtime textures, tank previews and sounds are checked in under `public/`. Development and production builds use these files directly. Regenerate them only when changing artwork or sound:

| Command                           | Output / requirements                                                                                                            |
| --------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| `bun run generate:textures`       | Procedural pickup, house, barrel and armor artwork, followed by texture optimization; requires `cwebp`                           |
| `bun run optimize:textures`       | Optimized runtime textures from preserved sources; requires `cwebp`                                                              |
| `bun run generate:ammo`           | The four special-ammunition pictograms; requires `cwebp`                                                                         |
| `bun run generate:pickup-atlas`   | The shared pickup atlas, painted procedurally by its generator script alone; also run by `generate:textures` and `generate:ammo` |
| `bun run generate:previews`       | Tank selection WebPs rendered from the actual models; requires Google Chrome                                                     |
| `bun run generate:audio <folder>` | Encode edited WAV masters from the given folder to matching MP3s in `public/audio/` with FFmpeg and libmp3lame                   |
| `bun run generate:favicon`        | `public/favicon.svg`, from the square game icon                                                                                  |
| `bun run generate:app-icons`      | The favicon, Home Screen icons in `public/icons/` and Mac app icon from `assets/game-icon.png`                                   |

On macOS, install the offline encoders with `brew install webp ffmpeg`.

Source images and encoding guidance live in [assets/texture-sources](assets/texture-sources/README.md), including [harbor](assets/texture-sources/harbor/README.md), [quarry](assets/texture-sources/quarry/README.md) and [tree](assets/texture-sources/trees/README.md) notes. The optimizer uses 768px grass and sandstone, 512px dirt and concrete, and 512px armor wear and conifer foliage. Source artwork is outside the deployed directory.

For conifer artwork, run `bun scripts/generate-conifer-texture.ts` followed by `bun run optimize:textures`. Other tree patterns use `bun scripts/generate-tree-textures.ts`. Rebuild the tree atlas after either with `bun scripts/generate-tree-atlas.ts`. The cottage and watchtower surfaces ([notes](assets/texture-sources/houses/README.md)) use `bun scripts/generate-house-textures.ts`, then `bun run optimize:textures`.

The Neighborhood's houses are modelled in headless Blender (`assets/blender/<design>.py`). `bun run house:<design>` exports one design to `assets/models/houses/<design>.glb` with its wall plan in `crates/core/data/houses/`, then runs `bun run house:pack`, which packs every design's export into the one file the game downloads, `public/models/houses.bin` (`scripts/pack-houses.ts`). The core's tests fail while that file differs from the exports.

See [tank references](assets/tank-references.md) for model provenance and [water texture notes](public/textures/water/README.md) for its source and license.

## Deployment

The deploy workflow (`.github/workflows/deploy.yml`) publishes on pushes to `main`, after
the quality gate passes: the pull-request check workflow's parallel jobs, which together
run everything in `bun run check` and build the site.
It builds `dist/` with `DEPLOY_BASE=/` and publishes it to the Cloudflare Worker
`sloppy-tanks` at <https://sloppytanks.com/>, hosted like the dev site (below) without
its `noindex`: `deploy/site/production.wrangler.jsonc`, deployed with the repository's
`CLOUDFLARE_API_TOKEN` secret. A second Worker, `sloppy-tanks-redirect`
(`deploy/site/redirect.wrangler.jsonc`), sends <https://www.sloppytanks.com/> and the
former GitHub Pages address <https://sloppy-tanks.fridman.me/> there with their path and
query. Both hostnames are Worker custom domains, so Cloudflare keeps their DNS records. Local `bun run build` and
the Vite dev server keep the default `/sloppy-tanks/` base.

The page holds no server address, only the server directory's (production's, unless the
shell's build names another in `SLOPPY_DIRECTORY_URL`). The directory is a Cloudflare
Worker at <https://directory.sloppytanks.com> (`directory/`, published with `bun run directory:deploy`) that every game server
pushes its rooms to. The client asks for servers matching its build's environment
and content version, then joins the server hosting the selected room. New rooms go to
the compatible server with the fewest rooms. A machine's startup script
(`deploy/server/cloud-init/`) sets `DIRECTORY_URL` and `SERVER_ENVIRONMENT`. Builds select
production, `dev` for the dev site, or `app-store` for the App Store apps. Its overview page
lists each environment's servers and rooms, and the versions its deployment file names.
Read [all deployment files as JSON](https://directory.sloppytanks.com/deployment)
or select one with `?environment=production`, `?environment=dev` or `?environment=app-store`.

After publishing the production site, the workflow promotes the commit's server image
in `deployment-production` in the container registry. The machines' auto-update timers
apply that file, serving its five most recently promoted distinct content versions side
by side. Clients and servers must agree on the protocol and the content version, which
hashes `crates/core` sources, their resolved dependencies and the pinned Rust toolchain.
`bun run server:check-if-redeployment-required` compares this checkout with the first
server listed for its content version, or the full server URL named by
`SLOPPY_SERVER_URL`. Both builds report their
build at `/health`: release version (`version`), protocol, content version, commit,
local-change state and build time, and the server also its server build. The release
version is `MAJOR.MINOR.PATCH.BUILD`, such as `1.1.0.628`: `version` in package.json,
bumped by hand, and the deploy workflow's run number, which GitHub increments on every
deploy from main (local and pull request builds have only the first three parts).
Battle Setup and Settings show it with the commit. The page's `/health` is a static
`health/index.html` that the Worker serves after a redirect to `/health/`
(<https://sloppytanks.com/health>). The server's release, commit and time are
those of the first main build for that server build and package version. A version
bump refreshes the image metadata even when the binary is unchanged. Later CI runs
can give the page a newer fourth component without restarting the server.
When a page needs a new content version, it can join once a matching
server starts and announces itself. Server-only changes replace the image for the
existing content version, so clients stay compatible. See the
[server guide](crates/server/README.md#deploying) for automatic updates, manual updates
and the SSH fallback.

`DEPLOY_BASE` controls the Vite asset URLs. The page is one WebAssembly file (the shell,
with the engine and menus), emitted as a hashed asset, beside the textures it fetches and
the fonts and tank previews `index.html` downloads with it. Once the binary has
downloaded, the page fetches the short MP3 effects, starting with combat sounds.
The first click, tap or key press starts decoding them. Music loads on demand.
The shell's shader stages come as a hashed JSON file per graphics backend, which `bun run wasm`
generates (`crates/render/src/shader/tables.rs`). Those files keep
their plain paths under `public/` for the tools and fixtures, and the build also emits
each under a content-hashed name in `assets/`, with a manifest in the game page that
the page and renderer resolve them through (`scripts/hashed-assets.ts`), so returning
visitors download none of them again until it changes. Hosts should serve the Wasm as
`application/wasm` with gzip or Brotli compression.

### Local dev deployment

`bun run deploy:dev` runs the normal checks, builds the current local checkout
(including uncommitted changes), and publishes it to the separate `sloppy-tanks-dev`
Cloudflare Worker. Run `bun run wrangler login` first (or provide an API token that
can deploy Workers and their custom domains), and log Docker in to ghcr.io once with a
token that can write packages (`crates/server/README.md` shows how with `gh`). The
Worker's account, name and domain come from `deploy/site/dev.wrangler.jsonc`,
independent of the local Git branch. No Git commit or push is required.
`bun run build:dev` builds without publishing.
The dev build connects the **Multiplayer** tab to the dev servers, which list themselves in
the directory under the dev environment. They can share a machine with production. Each dev server has
its own address (`wss://1-2-3-4.nip.io/dev/v/<content version>`) and dashboard
(linked from the directory). `deploy:dev` first adds the same checkout's server
image to the versions dev's deployment file lists, which those servers check every 10 seconds
and start by themselves. It waits for the matching dev servers without updating production.

The dev game is at <https://dev.sloppytanks.com/> and the directory of
browser test pages is at <https://dev.sloppytanks.com/test-pages.html>.
The provider URL is <https://sloppy-tanks-dev.vova145.workers.dev/>. Its `/health`
reports the same build details as production's, including whether local changes were present.
The build goes to `dist-dev/` with the `/` base; production builds and deployments
stay separate. The hostname is the Worker's custom domain: Wrangler keeps its DNS
record in the sloppytanks.com Cloudflare zone, and all other records stay as they are.

The Worker serves `dist-dev/` as static assets with the build's `_headers` (immutable
`/assets/`, where every file has a content-hashed name, so a returning visit requests
only the page itself; `noindex` everywhere). The Wasm binaries, the shell's fonts, its shader tables, the house model
pack and the game page run its script, `deploy/site/worker.mjs`. Cloudflare
compresses static assets as it serves them, which gives a multi-megabyte binary a later
first byte and a larger file than Brotli at quality 11. So `deploy:dev` first writes
Brotli-11 and gzip copies beside each `.wasm`, shader table, the font collection, the house model pack and the
game page (`deploy/site/precompress.mjs`, about ten seconds), and the script sends the
one the client accepts, marked `no-transform`.
Range requests, and clients that accept neither, get the original file.
The game page goes this way for its ETag: Cloudflare sends its own compressed copy of an
HTML file without one, so each visit downloaded the whole page, while the precompressed
copy keeps the asset service's ETag and a returning visit gets a 304
(`curl -sI -H 'Accept-Encoding: br' <site>/` shows `etag`).

### What a returning player downloads after a release

A release that changes code renames the page's binary, so a returning player would
download all 2.3 MB of it again. A browser with Compression Dictionary Transport (RFC
9842: Chrome and Edge 130 and newer) offers the binary it already has, and the Worker
answers with only the difference, about 0.03 MB for a small change and 0.3 MB for a large
one. The shader tables go the same way. After precompressing, both deploys run
`deploy/site/deltas.mjs`: it reads the site's list of versions (`/dictionaries.json`),
downloads the Brotli copies of the last five versions of each file, and writes the
difference from each beside the new file, checked by decoding it. The old copies and the
list go out again with the build, for the next deploy to read. When the site cannot be
read, the release goes out without deltas and players get the Brotli copies.

Cloudflare removes the headers this needs until the `sloppytanks.com` zone passes them
through, and until then every player gets the Brotli copies. The setting is in beta, and
switching it off again brings the full downloads back at once. To
turn it on, open **Speed > Settings > Content Optimization** and switch on **Shared
Dictionaries**, or set `shared_dictionary_mode` to `passthrough` through the API. It covers
both `sloppytanks.com` and `dev.sloppytanks.com`. Players' browsers keep a dictionary only
from a download made while it is on, so the first release after that is still a full
download. To check it, once two releases with different code have gone out:

```sh
site=https://sloppytanks.com
versions=$(curl -s $site/dictionaries.json | jq -c '."/assets/sloppy-tanks_bg-*.wasm"')
new=$(jq -r '.[0].path' <<<"$versions")
old=$(jq -r '.[1].sha256' <<<"$versions" | xxd -r -p | base64)
curl -s -o /dev/null -D - -H 'Accept-Encoding: br, dcb' -H "Available-Dictionary: :$old:" "$site$new"
```

It works when the answer has `content-encoding: dcb`, a `use-as-dictionary` header and a
small `content-length`. `content-encoding: br` without `use-as-dictionary` means that
Cloudflare still removes the headers.
