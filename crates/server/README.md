# Multiplayer server

`sloppy-server` is one native Rust process that hosts every room in memory. It
serves `/health`, `/rooms`, `/servers`, `/stats`, `/dashboard` (also at `/`) and the `/room/CODE` WebSocket
on Tokio and hyper, with its own RFC 6455 framing and permessage-deflate
(`src/websocket/`). Each room is a Tokio task (`room_task.rs`) running a
`RoomSession` (`session.rs`: socket limits, join timeout, the room timer) around
`sloppy_core::net::MatchHost`, the same simulation, rules and replication the
browser engine runs. The host seats a join under the name it typed, when a player may
type it, or one drawn from fixed word lists (`sloppy_core::net::player_names`), or a
bot's for a pilot, whatever the join asked for. A server whose `SERVER_ENVIRONMENT` is
`app-store` seats only drawn names, so the App Store apps show no text a player wrote. Production, dev and the App Store each have a separate server environment. Machines
run one process per retained content version behind Caddy at their nip.io addresses.
The directory lists each version separately. See [Deployment](#deployment).

```sh
bun run server:dev        # build for this machine and listen on 127.0.0.1:8787
bun run dev               # in another terminal; open ?multiplayer on the printed URL
```

A page on localhost lists this server's rooms (it answers as its own directory) and
plays on `ws://127.0.0.1:8787`, unless the build names a directory; `?directory=` (the
app's `--directory`) names another. `bun run server:check:players` runs real player sockets on Village, Harbor and Quarry by default. Build `wasm:engine`
first for its wire decoder. Set `SLOPPY_SERVER_URL` to test a deployed version and
`SLOPPY_PLAYER_MAPS` to pick other maps. See the
[scripts guide](../../scripts/README.md#multiplayer-experiments). For sustained traffic from other regions, the traffic bots (a
separate Cloudflare Worker) join open rooms on production's server; see `bots/README.md`.

Tests: `cargo test -p sloppy-server` covers settings, limits, the WebSocket codec
and deflate, sessions, the monitor and dashboard, and end-to-end rooms through
an independent client (`server`, `match_room`), and announcing to a fake server
directory (`directory`): modules of the one test binary `tests/integration/`. Reconnect, host
transfer, expiry and replication live in `crates/core/tests/integration/net_*.rs`.
`tests/traffic-bots.test.ts` in `bun run test` drives the built binary with the
TypeScript traffic bots.

## Build and settings

`bun run server:build` builds `target/server/sloppy-server` with the `server`
Cargo profile (optimized, unwinding, so one room's panic ends only that room).
`bun scripts/build-server.mjs --vps` cross-compiles the static
`x86_64-unknown-linux-musl` binary the server machines run, the same way on macOS
and Linux with no cross toolchain: the host's `clang` (Xcode's on a Mac) compiles
ring's C and assembly without libc headers, rustup's `llvm-tools` archives it (the
script adds the component when missing), and Rust's bundled `rust-lld` links the
server. The server targets x86-64-v3 (AVX2, BMI2) and disables FMA to preserve seeded
physics parity; read the comment in `.cargo/config.toml` before changing either.

`bun run server:build-docker-image` builds the same binary into a `linux/amd64`
Docker image, `sloppy-tanks-server:<server build>` and `:latest` (`Dockerfile`).
It cross-compiles with `--vps` as above in the normal Cargo target directory, so
compiled dependencies are reused locally and from CI's Cargo cache, and the image
only copies in the static binary, listening on `0.0.0.0:8787`. Try it with
`docker run --rm -p 8787:8787 sloppy-tanks-server`. The server machines run these
images (see [Deployment](#deployment)).

Both builds stamp the content version the browser engine also carries
(`scripts/content-version.mjs`): a hash of `crates/core` sources, their resolved
crate tree and `rust-toolchain.toml`. Mismatched clients are rejected with a
reload message, so after editing `crates/core`, rebuild the Wasm (`bun run
wasm`) and the server together. The build also stamps a `serverBuild`
fingerprint of the core and server sources, their dependencies and build
settings, which `/health` reports so deploys and the redeploy check notice
server-only changes that leave clients compatible. The page accepts a directory override on localhost and on the dev site.

Settings come from the environment:

| Variable             | Default              | Meaning                                                                                      |
| -------------------- | -------------------- | -------------------------------------------------------------------------------------------- |
| `HOST` / `PORT`      | `127.0.0.1` / `8787` | Listener; only Caddy is public on a VPS. `PORT=0` picks a free port.                         |
| `MAX_ROOMS`          | `10`                 | Live rooms; new room codes beyond it get 503                                                 |
| `DIRECTORY_URL`      | none                 | Where to announce this server's rooms; unset or empty: none                                  |
| `SERVER_ENVIRONMENT` | none                 | The environment that lists this server, needed with `DIRECTORY_URL`; it titles the dashboard |

A malformed value stops startup instead of silently turning a limit off. A loopback
listener rate-limits by the last `X-Forwarded-For` hop, which Caddy sets.

## Rooms and limits

Rooms admit eight people, at most six per team. Explicitly leaving the last seat
disposes the match immediately; dropped connections retain a 30-second room/seat
grace. Idle lobbies/results expire after five minutes. After four hours a room
hosts no new battle: one under way may finish (up to its 99-minute length plus
overtime), then the room closes. A hidden client stops receiving snapshots until
it resumes with a full baseline. A visible client with its in-battle menu open
keeps receiving snapshots so it can watch. The web client stores seat tokens in
session storage and shares room links by code alone.

A room on an extra level (the Stress Grid or the Scrap Yard) fills that level's
roster with bots (30 tanks, where players are nearly invulnerable, power-ups
last ten times longer and ammo crates hold ten times as much). Its host picks it
like any map. Plain `/rooms` lists only standard maps and `/rooms?debug` includes extra levels.
Battle Setup reads `/servers` and shows extra rooms when Developer tools are active
or when the player looks up an extra room by code or invite link. The Scrap Yard
can send substantially more snapshot data. Use the
[snapshot benchmark](../../scripts/README.md#measurements) to measure a build.

Room traffic uses permessage-deflate at zlib-rs level 2 (its fast strategy) with
context takeover, which browsers negotiate natively; a client that does not offer it
gets plain frames. Binary state messages (snapshot batches and
baselines) are deflated from 64 bytes, since consecutive batches repeat each other and
even small ones shrink with context takeover; text messages only from 1 KiB, below which
the block overhead outweighs the saving (`src/websocket/deflate.rs`). Every client gets
the same snapshot batches (protocol 9), so a room deflates each batch once for all
connections that negotiated the full window with context takeover, as browsers do
(`src/shared_frames.rs`): their inflaters follow the room's compressor, which restarts
whenever a recipient fell out of step (it joined, missed a batch while hidden, or got a
compressed baseline or long text from its own codec in between). Other connections
compress batches with their own codec. Each seat's acknowledgement and hull follow in a
small seat message that is never compressed, so it leaves the shared stream alone.
Monitor byte counts are measured before compression; the `wire` figures count socket
bytes after it.

`GET /rooms` returns public room metadata only, never names or seat tokens.
Rooms publish on lobby changes and every 20 seconds while active;
disconnected-empty rooms are removed immediately and stale entries expire after
45 seconds. The list holds at most 256 entries, evicting the least recently
refreshed. The client refreshes the directory every five seconds while Battle Setup's
Multiplayer tab is visible. Polling stops when it enters a room or leaves the tab. Ordinary
single player never loads or polls it.

`GET /servers` answers in the server directory's format with this one server, so a lone
local server is its own directory: `{"servers":[{"url":…,…}]}`, where the entry holds
`url`, the address the request came in on (`wss://` when Caddy received it over HTTPS,
otherwise `ws://`, with the request's host), `/health`'s fields, `startedAt` (when the
process started, ISO 8601 UTC), `joins` (players seated since then, each reconnect
again: `/stats`'s `totals.joins`), the latest `/stats` sample's `cpuPercent` (100 is one
core) and `rssMB` with the host's `cpus` and `hostMemoryMB` (absent for the first ten
seconds), and `rooms`, every room including extra levels. It shares `/rooms`'s CORS headers and rate limit.

With `DIRECTORY_URL` set to the directory's base address
(`https://directory.sloppytanks.com`) and `SERVER_ENVIRONMENT` to the environment
that lists the server (`production`, `dev` or `app-store`), the server PUTs the same listing, without
`url`, to `/servers?environment=` there as JSON. A room entering or leaving the list
(its first player joining, its last leaving, or the room ending) sends it at once.
Otherwise it compares the rooms every 2 seconds and sends the listing when they changed
since the directory last accepted it, or 15 seconds after that, so the directory knows the
server is still up; the load figures alone never trigger a send. Each request has 5
seconds. A failing directory is retried at
every check and logged only when announcing starts failing or works again. The
directory takes the server's address from the request's source IP, so the server
connects to it over IPv4 only. Rustls uses its ring provider and Mozilla's root
certificates (`webpki-roots`), which are compiled into the binary so the image
needs no CA store.

The server checks 8-character room codes, protocol/content versions, message sizes
(4096 bytes) and rates (65 messages/second/socket) before accepting authority. It
accepts any page origin: a room holds no cookies or credentials that another site's
page could borrow, and `/stats` lists room codes publicly anyway. Per process it allows 60
room connections/minute/IP, 120 room entries/minute overall, 120 listing
requests/minute/IP, 16 open sockets per room and 32 per IP, and `MAX_ROOMS` live
rooms; joining an existing room is never refused by the room cap. Each limiter
tracks at most 10,000 IPs and refuses new ones while all are inside their
minute. A socket whose unsent output passes about 2 MB is closed with 4002.

## Deployment

Production, the App Store apps and dev can run on separate Ubuntu x64 Vultr VPSes
or share a machine. Each environment keeps its own five versions, containers, rooms,
deployment file, update timer, holds and rollbacks. All share the host's CPU, memory,
Caddy and Podman image store. A host outage affects every environment on it.
The updater serializes changes to Caddy and the image store with one host-wide
lock. A slow dev image pull can delay a production update indefinitely. A failed
health check can also hold the lock for 60 seconds per version, plus another
60 seconds if the updater has to verify a restored image. Running rooms continue
while the next update waits.

The 300 MB cap applies to each container. There is no combined memory cap or
CPU reservation for an environment. Fifteen listed servers plus retiring versions
can exhaust a 1 GB host or delay production ticks under load.

A machine runs the server as a container under Podman, behind Caddy in a
container of its own, both supervised by systemd through Quadlet units. CI builds
production's server images, which production pulls by hand or automatically; a developer
publishes the dev servers' images from a checkout, which the dev servers pull by
themselves; and an SSH deploy from a checkout covers any time CI or the registry cannot.

Every machine serves the nip.io name of its address (`45-63-56-58.nip.io` resolves to
45.63.56.58), for which Caddy obtains a Let's Encrypt certificate, so a machine needs no
DNS record of ours. There is no list of machines: the server directory lists the ones
that run, under their environment, and the scripts (`scripts/servers.mjs`) take them from
it, reaching each over SSH as root at its address. `--ip ADDRESS` names a machine the
directory does not list, such as one whose server is down or that is still booting.

### Images and tags

The `server` job in `.github/workflows/check.yml` builds the binary once, runs the
page-shell tests against it, then builds the image and pushes it to
`ghcr.io/vladf1/sloppy-tanks-server` (a public package) as:

| Tag                     | Moved by                                         | Meaning                                 |
| ----------------------- | ------------------------------------------------ | --------------------------------------- |
| `<serverBuild>`         | CI on first build, then main on release changes  | Current release of this server build    |
| `pr-<number>`           | each pull request push                           | That pull request's latest server       |
| `main`, `sha-…`         | each push to `main`                              | Main's latest server, and per commit    |
| `deployment-production` | the deploy workflow, after the site deploys      | The versions production runs            |
| `deployment-app-store`  | the Apps workflow, after both TestFlight uploads | The versions the App Store machines run |
| `deployment-dev`        | `server:publish --dev` (`deploy:dev`)            | The versions the dev machines run       |

The `deployment-<environment>` tags name no image but a deployment file
(`scripts/deployment.mjs`), a small JSON document stored in the registry as an OCI
artifact: the last five content versions published to the environment, newest first, each
with the digest of its server image, its release and its server build.
`scripts/promote-server.mjs` is the only thing that writes them: it puts the new image
first, in place of an older image of the same content version (a server-only change), and
drops the oldest beyond five. Like an image, each file pushed is fixed and the tag moves to
the newest, so the package's untagged versions are the deployments before. Every machine
serving the environment runs a server for each version listed, so a page or app keeps a server
of its own content version while newer ones are deployed. Read the production file with
`bun -e 'import {registry} from "./scripts/deployment.mjs"; console.log(await registry("ghcr.io/vladf1/sloppy-tanks-server").read("deployment-production"))'`.

The old image tags `production`, `app-store` and `dev` are frozen. Use the
`deployment-<environment>` artifacts to see what an environment runs.

Main's builds pass the deploy workflow's run number, which
completes the release version (`1.1.0.628`, `scripts/release-version.mjs`) the image
records as a label and as `SLOPPY_RELEASE` for `/health` and the dashboard. When main
first ships a server build a pull request already built, it restamps that image's
release, commit and time over the same binary layer. A change to the three-part
version in `package.json` does the same. This replaces the image in the same content
slot. Later runs with the same server build and package version only retag it.
Pull requests leave the deployment files alone. The machines fetch deployments
from the registry. Fork pull requests build the image without pushing.

`server:publish --dev`, which `deploy:dev` runs, adds to `deployment-dev` the package's image of the
checkout's server build and package version when there is one (CI's `<serverBuild>`,
or an earlier dev publish). Otherwise it publishes `dev-<serverBuild>`, reusing
the binary layer when only the release changed. A dev build never takes the bare
`<serverBuild>` tag because CI reuses its binary. Otherwise a developer's build,
possibly from uncommitted files and their own toolchain, could reach `production`.

### On a machine

`deploy/server/` holds a machine's setup, which reaches it only when the machine is
created ([Machines](#machines)):

- `bootstrap.sh` is the whole setup, run once by the startup script at first boot. It
  fetches the other files below from the repository's `main`, writes the machine's
  nip.io name into the Caddyfile, installs Podman from Ubuntu's archive, the units and
  the updater, turns off SSH password login, allows only SSH, 80 and 443 through `ufw`
  and starts the versions each environment follows.
- `sloppy-tanks.container` is the template of a version's server unit, installed in
  `/etc/sloppy-tanks/`. The updater writes one Quadlet unit from it per environment and
  content version, `/etc/containers/systemd/sloppy-tanks-<environment>-<content version>.container`,
  from which systemd generates the corresponding service. Each runs its
  pinned image ID, so a crash or reboot restarts exactly what was running and never
  needs the registry. Loopback ports start at 8787 for production, 8797 for dev
  and 8807 for app-store. Each container has a read-only root, no capabilities,
  no new privileges and a 300 MB memory cap without swap. An idle server holds
  5-20 MB. Each environment keeps five versions plus any retiring ones.
  The updater copies the machine's `server.env` with one `SERVER_ENVIRONMENT`
  and extends `DIRECTORY_URL` by `/<environment>/v/<content version>` so the
  directory lists the matching route. Output goes to the unit's journal. Podman has no daemon: besides the containers, only a
  small `conmon` process per container stays running.
- `caddy.container` runs Caddy's official image, pinned by version and digest. Both
  kinds of container use host networking, so the servers keep their loopback listeners
  behind Caddy, Caddy sees players' real addresses, and Podman publishes no ports around
  `ufw`. Caddy's config, `/etc/sloppy-tanks/caddy/Caddyfile`, is written by the updater
  around the machine's nip.io name (`/etc/sloppy-tanks/site`): each running version
  under `/<environment>/v/<content version>/` with the prefix stripped. All other paths
  return 404. The machine has no default version or root health endpoint.
  Caddy reloads the config when a version starts or stops and
  keeps the WebSockets of the old config open for up to four hours (`stream_close_delay`),
  so the reload ends no match. Its certificates stay in `/var/lib/caddy/` across
  restarts. To upgrade Caddy, change the image in `caddy.container` and create the
  machines again.
- `sloppy-tanks-update` (installed in `/usr/local/bin`) is the only thing that starts,
  switches or stops a server. It pins an image in the version's unit, restarts it and
  waits up to 60 seconds for `/health` on its port to report the image's content version
  and server build (its labels); otherwise it restores the previous image, or removes a
  new version's unit. It keeps each version's current, previous and listed images
  (tagged `sloppy-tanks-pinned-<environment>:<content version>…`) and prunes the rest.
- `sloppy-tanks-update@<environment>.timer` is auto-update. Each timer follows its
  environment's deployment file every 10
  seconds. A check reads the file's digest with two small requests (an anonymous token and
  the manifest's headers) and reads the file and pulls the versions it lists only when it
  has moved; one that cannot reach the registry changes nothing, and the
  journal hears only when checks start failing or work again. `bootstrap.sh` turns it
  on; `server:auto-update off` turns it off until `on` or the machine is created again.

### Deploying

```sh
bun run server:update                # follow production's deployment file now, waiting for nobody
bun run server:update --image pr-12  # run another tag (or full image name) as its version, and hold
bun run server:update --dev --image pr-12   # try a pull request's server on the dev server
bun run server:publish --dev         # build here, add it to dev's deployment file, wait for the dev servers
bun run server:rollback --content HEX # restore this content version's previous image
bun run server:auto-update on|off    # follow the environment's deployment file by itself (default), or not
bun run server:auto-update resume    # lift a hold (below) so auto-update follows again
bun run server:deploy                # SSH fallback: build here, copy the image, switch
```

Remote commands act on the listed machines in production by default. Use `--dev`
or `--app-store` to select another environment, and `--ip ADDRESS` to target a
single machine. Use the full content hash from `server:status` for rollback. All operations,
including disabling a timer, apply only to the selected environment. Registry publishing
is available through `server:publish --dev`.

With auto-update on, as every machine is by default, production's timer checks
`deployment-production` every 10 seconds. A newly listed version starts at once beside the others
(no one plays on it yet). A version pushed out of the list, and a listed version whose
image changed (a server-only change), wait until the server's `players` count in `/stats` reaches zero, or at most four hours, a room's lifetime; then the server
stops, or restarts on the new image. Anything other than following the deployment file leaves
a hold: an SSH deploy, a rollback or running another tag pins that image, and auto-update
skips its checks until `server:auto-update resume` or `server:update`. An image that fails
its health check is not tried again until the file lists another image of its version.
`server:status` shows each version's port, pinned and previous image, any pending
update, stop or failed image, the hold, and auto-update's latest checks.

Dev's machines check `deployment-dev` every 10 seconds and start, switch and stop versions as soon
as it moves, without looking at who is playing. A hold on dev (`server:deploy --dev`, `server:rollback --dev --content HEX`
or `server:update --dev --image`) lasts until the next publish changes that file.

`server:publish --dev` runs `server:deploy-check`, adds to `deployment-dev` the package's image of
the checkout's server build if it has one, or else builds the image here with Docker,
pushes it as `dev-<serverBuild>` and adds that, then waits until every dev server the
directory lists reports the checkout's build through Caddy at its versioned path: the next check,
then the start. It pushes before it looks: with no dev server listed (none exists, or one is
still booting) it has nothing to wait for, and a booting machine starts the build by
itself. It needs no SSH, but Docker logged in to ghcr.io with a token that can
write packages, once:

```sh
gh auth refresh -h github.com -s write:packages
gh auth token | docker login ghcr.io --username "$(gh api user -q .login)" --password-stdin
```

GHCR takes only classic tokens, which `gh`'s is; a classic personal access token with
`write:packages` works too.

`server:deploy` builds the image here with Docker (`server:build-docker-image`),
streams it to the machine with `docker save | ssh podman load` and runs it as its content
version's server,
so it needs neither GitHub nor the registry. It first runs `server:deploy-check`
(rustfmt, clippy and tests for only `sloppy-core` and `sloppy-server`), and for
production it refuses a checkout that is not a clean `origin/main`; `--force`
overrides that. It finishes once the server reports the checkout's build through
Caddy.

`bun run deploy:dev` publishes the dev server first (`scripts/server.mjs publish
--dev`), which waits until the dev servers' `/health` reports the checkout's build, then
uploads the dev site; it leaves production containers alone. It refuses to upload a
build without the multiplayer entry.

A restart or deploy ends the live rooms of the version it replaces. Stopping a container sends `SIGTERM`
and allows 10 seconds before killing it; the graceful handler sends `room-reset`
and close code 1012, so players see the room-ended message. After a crash, clients reconnect by themselves and find a fresh
lobby. Stop load tests before deploying.

### Machines

To add a machine, deploy an Ubuntu x64 instance in Vultr with your SSH key and, as its
startup script (cloud-init user data), save a file from `deploy/server/cloud-init/`
in Vultr's Startup Scripts. Use `shared.yaml` for production, dev and the App Store together, or
`production.yaml`, `dev.yaml` or `app-store.yaml` for a dedicated host. Each
`SERVER_ENVIRONMENT` line selects one environment. At first boot the user data writes
`/etc/sloppy-tanks/server.env` (`SERVER_ENVIRONMENT`, `DIRECTORY_URL`) and runs
`deploy/server/bootstrap.sh` from the repository's `main`, which sets the machine up and
starts every version listed by the selected deployment files. The servers appear in the
directory under their environment within a few minutes, once Caddy has its certificate,
each at `wss://<address>.nip.io/<environment>/v/<content version>`, with no SSH from here; from then on
`deploy:dev` and the other `server:*` commands reach the machine, once however many
versions it runs. On first boot, a dev or App Store machine whose environment has
no deployment file starts the newest version in `deployment-production`. Its
updater applies its own environment's file once it becomes available.

For migration, deploy the directory Worker with `bun run directory:deploy` first.
It also accepts earlier machines' `/v/<content version>` announcements. Once the
new provisioning files are on main, create the shared instance alongside the old ones.
Verify each environment's listings, versioned health checks and room connections before retiring
the old machines when empty. Measure available memory and production tick times
with simultaneous rooms before running dev load tests on the shared host.
During migration, rollback on an older machine requires `--content` to match
its current root version. Updated machines can roll back any running version
with a previous image.

Machines are never set up again in place: a changed `deploy/server/` file reaches a
machine once it is on `main` and the machine is created again, by destroying it and
deploying a new one with the same startup script, or by Vultr's Reinstall, which keeps
the address. To retire a machine, destroy it: it leaves the directory 45 seconds after
its servers stop. The scripts trust a new machine's host key on first contact and refuse
a changed one, so after a Reinstall, or a new machine at an old address, remove the old
key with `ssh-keygen -R <ip>`.

### App Store machines

App Store builds use their own environment (`SLOPPY_SERVER_ENVIRONMENT=app-store`)
so their matching servers can stay available as Apple releases and players install
updates. Create a machine from `deploy/server/cloud-init/app-store.yaml` to follow
`deployment-app-store`.

Each run of the Apps workflow that uploads to TestFlight adds its commit's server image,
`sha-<commit>`, to `deployment-app-store` once both uploads succeed (the run fails before building
when main's build has not pushed it yet). The machines start it beside the versions they
already run, so TestFlight's testers and App Review play the build online at once, and the
released apps keep their servers. Apple may approve and release the iOS and the Mac
versions separately. The deployment retains the five most recently promoted
distinct content versions.
An app needs a matching server to play online. Single player keeps working when
the directory has none. App Store rooms seat players under drawn names.

`server:update`, `rollback`, `deploy`, `auto-update`, `status`, `logs` and `stats` take
`--app-store` as they take `--dev` (`--ip` names one machine); `server:deploy
--app-store` refuses a checkout's build without `--force`.

## Monitoring

```sh
bun run server:logs    # follow the journal: room lifecycle lines and minute summaries
bun run server:stats   # /stats JSON over SSH
bun run server:status  # systemctl status for the game server and Caddy, and its image state
# add --dev for the dev server
# exit 1 for a content, protocol, server build or package release mismatch
# --dev selects dev, SLOPPY_SERVER_URL=ws://127.0.0.1:8787 checks a local one
bun run server:check-if-redeployment-required
```

The redeploy check asks the directory for this checkout's content version. If only
other versions are available, it prints them and exits 1. If the environment has
no servers or cannot be reached, it exits 2. It checks the first match through Caddy,
including the environment and version in the path. `SLOPPY_SERVER_URL` overrides
discovery with an exact server base URL, including any path. Use
`https://<machine>/<environment>/v/<content version>/health` to inspect a retained version. A warning about the live page compares it with the checked endpoint only.

The log has one line per event: a room is created, a player joins, disconnects
or leaves, the server closes a socket (with its close code and reason), or a
room ends (with the reason and room age). On Linux, a line about a room socket
ending also gives its TCP round trip and how many of the data segments sent to
that player were retransmitted (`| rtt 85 ms, 6 of 800 segments resent`). While
any room is active, a summary is logged each minute: rooms, players, sockets,
traffic, player round trips, retransmits and input lapses, CPU, memory, runtime
lag, and one line per room (map, phase, players, time, score, tick cost and
debt, traffic, round trips, retransmits and input lapses). An idle server logs
one final summary and then stays quiet.

The network figures show how often players' connections stall. TCP delivers in
order, so one lost segment holds up every snapshot behind it until the resend
arrives (head-of-line blocking). The figures are the kernel's `TCP_INFO` (lowest
round trip, data segments sent and retransmitted) for the TCP connection to the
player, read on Linux only; other systems report zeros. Behind a proxy on the same
host, such as Caddy on the server machines, the server's own socket only reaches the proxy, so
when it trusts its proxy and a room socket's upgrade carries `X-Client-Port` (the
player's source port, beside `X-Forwarded-For`), the monitor finds the proxy's
socket to that address and port in the kernel's list of the host's TCP sockets
(netlink `sock_diag`, what `ss` reads) once a second. A connection without that
header reads its own socket about once a second while it writes and once more as
it closes. A proxy on another machine leaves the figures empty. The
lowest round trip is the path's latency: the kernel's smoothed estimate also
counts the browser's delayed acknowledgements, tens of milliseconds while the
traffic flows mostly towards the player. An
input lapse is a player's held movement or fire running out because their next
input arrived more than 250 ms late, a stalled upload or a frozen page, so the
tank stopped while they still held the controls. The room page's Stats for
nerds shows the client's side: late batches, snapshot batches that arrived over
150 ms after the previous one.

`GET /stats` returns the same figures as JSON for the last 10 seconds, summed
from the monitor's one-second readings, plus totals since start. It is public,
like the dashboard, and lists full room codes; `/rooms` lists them too, except
for rooms whose players are all reconnecting. Until the first sample, 10 s after
start, only a direct loopback request without `X-Forwarded-For` (the update
timer's) samples on demand; others get 503. Traffic figures count
message bytes before compression (JSON text and binary state); `wire` figures are socket bytes
after compression, including WebSocket frame and handshake bytes.
`tickAvgMs`/`tickMaxMs` are the time spent in each room timer callback, which
fires as each simulation tick falls due while a round runs (60 a second; about
every 17 ms between rounds); a `debtMs` that keeps rising means the room is
falling behind real time.
`rttP50Ms`/`rttMaxMs` are the median and highest of the room sockets' lowest TCP
round trips,
`retransmitPercent` the share of the window's data segments that were
retransmissions (in room rows: since each seated player connected), and
`inputLapses` the input lapses in the window (in room rows: this match so far);
`totals` keeps the segment and lapse counts since start. Memory comes from a
counting global allocator.

### Dashboard

`/dashboard` (on every server at its own address, linked from the directory's overview, or
`http://127.0.0.1:8787/dashboard` locally) is a public, read-only page, titled with
the server's environment (`Sloppy Tanks - dev`, or `unknown` without
`SERVER_ENVIRONMENT`), that updates every second: CPU, the share of time the runtime's worker threads were
busy, runtime lag percentiles, memory, traffic on the wire and before
compression, players and rooms, messages per second by type in each direction,
the slowest room tick against its 17 ms budget, player round trips and
retransmits, one row per room (with its players' round trips, retransmits and
input lapses), recent room events and host load, with charts of the last five
minutes. Message types are
read from the start of each message without parsing it, and names outside the
protocol count as `other`. `src/dashboard.html` is plain HTML and script
compiled into the binary; its charts load uPlot from jsDelivr, pinned by version
and subresource integrity. Without the library the page still shows everything
except the charts.

The page reads `/dashboard/stream`, a Server-Sent Events stream that starts with
the recent history and events and then sends each reading. A process admits 10
viewers and 30 stream opens per minute per IP; the page retries on its own
through restarts. A room code is enough to join a room, so the dashboard shows
only its first three characters; full codes stay in `/stats` and the journal.
Runtime lag is how late a 10 ms probe timer ran beyond its schedule. The probe rests
while no room is open, when lag reads zero.
