# Neighborhood stationary sill experiment

This is a disposable local Studio test. It keeps production reserved Solo, Balanced,
Normal and Classic, with the stock build's renderer checks, the independent
ordinary-art path and the two-second packing deadline. The server fixture
simulates reservation metadata and suppresses bot activity. It never uploads.
It does not test the time needed to download the published place or account
for low-end device memory budgets. Keep the two namespaced c1/c2 parts on
house 63 separate by PackedHouseSkin and original owner.

## Inputs and offline checks

From the game root, retain the exact stock place at
`artifacts/performance/superstress-rise-release/SloppyTanks.rbxl` SHA-256
`1fd0300e0e53e0925eee7b20cd70e66020af9878eae9311966aa16cb7980ab5f`.
Use its matching compact-stress publish project, the original
`Bodies_Neighborhood.glb` (pinned in geometry.py), the optional
`HouseHybrid_Neighborhood_*` exports and the sibling
`opaque-delta-build/LocalBenchSkinCook.luau`. The optional hybrid GLBs
provide a second cross-check for pivots, materials and source identity.
All submitted vertices and indices come from the original body file. No
Rust exporter modification is needed.

```sh
p=artifacts/performance/neighborhood-sills
bun "$p/build.ts"
BENCH_TIER=low BENCH_OPENING_TRACE=1 BENCH_VIDEO=1 bun "$p/run.ts" --check AB pair
BENCH_TIER=low BENCH_OPENING_TRACE=1 bun "$p/breadth/verified.ts" --check BA all
```

The builder checks all original and injected buffers, round-trips the
Zstd and triangle deltas, validates the place and compares existing
scripts against stock. The measured B is 13,043,889 bytes, SHA-256
`4a9771883c8e6388a7a8a01260ffd190dea9b7f0071eb0f14009ef64c83e0b00`.
The runner pins its manifest and both place hashes. Keep existing evidence
and source pins intact if rebuilding in another checkout.

## Optional local Studio trials

Use two fresh owned slot numbers starting at N. Set the order to AB or BA.
Set the last argument to pair for #85 and #78, all for 35 further sequential
visits, or a comma-separated list for extra owners. Use BENCH_VIDEO=1 only
when capturing footage. The same camera targets #85, #78, then #85 in both
arms. The recording starts on the hull poll, which may miss the earliest shot.

```sh
BENCH_TIER=low BENCH_OPENING_TRACE=1 BENCH_VIDEO=1 bun "$p/run.ts" "$N" AB pair
BENCH_TIER=low BENCH_OPENING_TRACE=1 bun "$p/breadth/verified.ts" "$N" BA all
```

The driver applies isolated edits in memory to the tracked house-packed-ab
runner. Keep the sibling solo-cap6-stage, solo-donor-sweep.server.luau,
solo-cap6-sweep.client.luau, and solo-stock-stage helper present. The original
two-house runner stores logs and per-arm ledgers under runs. Additional
checks live in a separate breadth/verified-runs directory.

Stock requires 2,021 artwork placements, 2,017 distinct URI successes. The
treatment requires 1,408 placements, 1,313 original URI references including
two repeated IDs, 1,311 distinct URI successes and 95 verified opaque templates.
Failure to assemble preferred art, stock fallback and mismatched inventories all
fail this experiment. Never continue to control on mixed or partial coverage.
A product implementation would have to tell the client the selected representation
after assembly, including the 2,021 fallback. No runtime fallback is certified here.

The server compares 1,984 original source/body aliases, physical fidelity and
URI IDs per arm. Original shots use stock damage and collapse. Per-frame status
observations distinguish backed, hidden and visible raw art for selected targets
and never initiate requests. The original pair measures 340 possible sheet and
floor movers across the map. Breadth also checks 936 upright movers, exposes
per-house interval frame times and verifies up to 708 original placements against
the corresponding client bind frames. After normal frame measurements, the
breadth script raycasts isolated remaining Stub blocks, invokes the same
HouseCollapse.breakSill and footprint callback as Weapons, rejects a second
retirement and waits for the client to retire the corresponding original or bone.
This is a targeted authority check and omits ballistics. Only reviewing footage
can establish actual pixel continuity. Opaque content identity and metadata
do not prove drawing. RSS is the entire local Studio editor, client and server.


The earlier breadth/run.ts diagnostic in 850/851 expected every upright wall to
transfer physically, which wrongly flags a directly hit panel destroyed by
breakNear before release. Keep those original traces and flags. The independent
V2 outcome ledger requires the server shatter event plus destroyed source or
the exact original collidable transferred piece plus client-side observation.
Every non-stub source must register exactly once on both arms. The diagnostic
still fails for missing, unexplained, or mismatched pieces.
