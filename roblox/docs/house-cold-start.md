# Measuring house destruction during a cold join

## Opening and damage readiness

The server prepares breakable house meshes before their first hit. A client fetches
the mesh of every part in the Workspace, even an invisible one, so untouched houses'
bodies wait in `ReplicatedStorage.HouseBodies`, where they replicate without being
fetched. Once the opening field is up, `HouseWarmup.luau` fetches them, the nearest
house first and about sixty files at a time. At 10 Mbit/s that takes 22 s for
the Neighborhood, where one house at a time took 38 s. `PreloadAsync` alone is not enough: the renderer fetches its own
version of a mesh the first time it draws it, which kept a preloaded house whole for 0.7
to 1.0 s after a hit. So each piece is drawn once, as a local copy under the ground, and
the copies stay hidden until the house is hit, which then takes 0.1 s. They hold about
90 MB, so lighter graphics tiers let them go and read the meshes back from disk in 0.4 s
(`PerfTier` `keepHousePieces`). The first hit moves a house's bodies into the arena. Mesh data
in `ServerStorage` stays on the server. Count the visible field, the hidden damage
inventory and the assets that the renderer fetches again when damage first reveals a
mesh.

The first reserved Neighborhood Solo launch checks both the visible field and
the full registered damage inventory before handing over control, so that server
keeps the bodies in the Workspace (`HouseCollapse.keepBodiesInWorld`). Once the
field is ready, a stalled damage fetch can offer **Rejoin** while the readiness
gate continues to wait.

A single file can stay `Loading` for a minute while everything around it has
arrived. When only a few are left and nothing has come for two seconds, the
client asks for them again every two seconds, and after eight starts without
them; they draw when they arrive. A larger backlog is treated as a slow
connection and keeps the full opening limit. The log names each file asked for
again.

When damage exposes a house's bodies, each client keeps the intact art up until it can
draw them (`HouseSkinHandoff.luau`). The client alone knows
when its files have come, so the server puts no time on this. A server timer once took the
art down after two seconds and left holes where a request had hung. `HungFiles.luau` asks
again every 1.5 seconds for a file that hangs, and after six asks counts it as lost, so the
house opens without it. More than eight late files at once are a slow connection, which it
waits out, but failed files are asked for again however many there are. A house
that has come down gives way once nine tenths of its rubble can draw. The hit and debris motion proceed on the server. Packed house skins are available for experiments in disposable
Studio places.

To measure a slow connection, start Studio with `https_proxy` set to a local proxy that
limits the rate, and `no_proxy=localhost,127.0.0.1` for its own tools. Check Studio's log
for `NetFail` afterwards: a proxy that delivers bytes out of order fails downloads and looks
like a game fault.

## Isolate house preparation

Use [an isolated macOS Studio cache](studio.md#measuring-a-cold-studio-join-on-macos)
and run from the repository root.

```sh
bun roblox/tools/publish-place.ts --dry-run
bun roblox/tools/house-cold-ab.ts <first-unused-slot> [place.rbxl] [pairs]
```

Both arms use the same local place and start through the normal Village
hangar path. The control keeps the ordinary destruction paths. The diagnostic
arm holds the intact art in place and disables house preparation and damage.
The fixture keeps the other scenery, tanks and cover available. Each arm uses
its own temporary copy of the place and an empty asset cache. The runner prints
the directory containing the logs and captures and closes the slots it opened.
Run the diagnostic only in local Studio.

Confirm in the trace that the diagnostic removed the intended house assets.
Read the first fully drawn, controllable frame alongside server readiness and
asset status. The diagnostic measures the cost of preparation and leaves the
damage and gameplay checks to a separate playable comparison.

## Compare playable packages

The paired launcher accepts the actual local place files. Set
`BENCH_STOCK_HOUSES=1` for ordinary house preparation in both arms.

```sh
BENCH_STOCK_HOUSES=1 bun roblox/tools/house-packed-ab.ts Village <first-unused-slot> <control.rbxl> <candidate.rbxl> AB
```

For the reserved Neighborhood Solo arrival, use `BENCH_SOLO_ARRIVAL=1` and
`Neighborhood` in place of the stock Village settings. This exercises the
destination's readiness handshake with local test transfer metadata.
`BENCH_OPENING_TRACE=1` logs the opening stages and asset status. The
launcher's first-control time excludes matchmaking, teleport and delivery
of the place file.

- Alternate `AB` and `BA` with fresh slots and caches. Start with five cold
  pairs per device. Match the map, graphics, camera, launch input and server
  state. Keep Studio, Roblox Player, cold and disk-warm results separate.
- Record menu readiness, Play, server readiness, first control and first
  full draw. Keep every run, including timeouts and slow samples. Report
  paired differences, medians and ranges alongside the raw observations.
- Inspect immediate and distant strikes, repeated hits, full and simultaneous
  collapses, late joins and round resets. Review [full-speed footage](practices.md#judge-motion-from-video)
  for missing textures, disappearing buildings, seams and delayed rubble.
- Verify sill collision, shell blocking, tank routes, roof support and debris
  retirement. Track frame time, memory and replication during damage on both
  desktop and a lower-end phone before releasing a variant.
- Count distinct mesh references separately from placements, resolving mesh
  aliases in the generated indexes. Label cache size and content-provider
  queue counts as proxies. Use network traces for HTTP request or transfer
  size claims.

Save each tested package's revision and hash, settings, sample order, raw logs
and captures under the ignored `artifacts/performance/` directory.
