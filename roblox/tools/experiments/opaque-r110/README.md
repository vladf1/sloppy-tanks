# Village, Superstress and StressTest local packages for revision 110

This kit rebuilds the three optional test packages. Each adds a decoder, a metadata
module and one server-only binary frame per skin to an exact compact-stress
dry run. Only the disposable Edit injector enables the experiment. Never save or
publish an instrumented place.

## Rebuild

Use a fresh worktree with revision 110 game and exporter sources
(`c2517c54b5066459e44ffeaff62ba141cefe47ed`) and this directory under
`roblox/tools/experiments/opaque-r110`. The tested workstation used Bun 1.5.0,
Rojo 7.7.1, Lune 0.11.2 and Python 3.9.6. Follow the port setup for Rust.
Run from the repository root.

```sh
kit=roblox/tools/experiments/opaque-r110
bun roblox/tools/export-levels.ts --house-hybrid
bun roblox/tools/publish-place.ts --dry-run --compact-stress
mkdir -p artifacts/performance
python3 -B roblox/tools/experiments/opaque-map-inventory/verify.py > artifacts/performance/opaque-map-inventory.json
bun "$kit/build.ts" Village
bun "$kit/build.ts" Superstress
bun "$kit/build.ts" StressTest
```

Run the audit with its default map list. Its full JSON SHA-256 is pinned.
The tracked audit also needs `roblox/tools/experiments/verify-house-packing.py`.
The first builder copies the verified dry run to
`artifacts/performance/solo-damage-recovery-release/SloppyTanks.rbxl` if absent.
This is the control file path expected by the archived drivers. The control
must be exactly 10,891,030 bytes and match SHA-256
`05f093b0d451e43f1de2b4ef028d3cfd622c6c44402e203a35ce58180cac9a1e`.

Outputs go to `artifacts/performance/opaque-village/`,
`artifacts/performance/opaque-superstress/` and
`artifacts/performance/opaque-stresstest/`. A build refuses to overwrite an
existing directory. For an existing build these read-only checks verify the
control, candidate, installer, metadata, decoder, detailed manifest and audit
pins without running Rojo or Lune.

```sh
bun "$kit/build.ts" Village --check
bun "$kit/build.ts" Superstress --check
bun "$kit/build.ts" StressTest --check
```

## What is pinned

Each map folder contains the measured Edit injector and a small pins file.
The three decoder sources differed only in one header comment. The builder
substitutes that comment and verifies the resulting SHA before use. Keep the
injectors and decoder byte-exact. A changed compression or serialization result
requires a separate build identity and its own validation.

| Map         | Homes | Live raw + rigs | Test raw + rigs | Test joints | Raw stream bytes | Zstd bytes | Added place bytes |
| ----------- | ----: | --------------: | --------------: | ----------: | ---------------: | ---------: | ----------------: |
| Village     |    14 |      1,123 + 41 |        722 + 65 |         967 |       10,994,186 |  1,724,093 |         1,738,074 |
| Superstress |     2 |         210 + 0 |         96 + 10 |         114 |        1,417,350 |    222,991 |           255,558 |
| StressTest  |     8 |         886 + 0 |        368 + 36 |         518 |        6,058,488 |    958,113 |           992,637 |

The builder reconstructs each stream from the exported GLB, checks its digest
against the independent audit, then delta-encodes only the triangle indices.
The Lune verifier applies the actual decoder to the packaged bytes, including
the carry between 256-face batches. It verifies source ownership, authored
indexes, a reordered synthetic import and canonical place equality after the
added modules and frames are removed. The original MeshData and collider paths
stay intact.

## StressTest experiment

This experimental donor package ran only in disposable Studio sessions. It was
never shipped. In one cold, forced-Team A/B pair (slots 834 and 835), both
arms required a complete damage inventory before the ready vote. Both
visited all eight houses and observed the same 222 moving sources. The
candidate used 404 opaque carriers, including 36 skinned donors. Of the
886 original placements, two fixed foundations share source IDs across houses.
Count source 264 separately on houses 90 and 92, and 691 on houses 94 and 96.

First control was **324 ms slower** with the donors, 8.567 s to 8.891 s.
The candidate logged `OpeningAssets: renderer still fetching at handoff`
during the ordinary opening, before the extra damage guard. Both first-draw
samples later recorded zero pending loads. The driver still flagged the
candidate. This pair does not establish a clean visual handoff or a speedup.

## Studio handoff

The paired drivers use `B.rbxl`, `bake.studio.luau` and `manifest.json` from
each output. They set TestPackedHouses and TestHybridHouses before injecting
the binder in arm B only. No external donor URI list is needed. The server
validates the imported groups, assigns their actual URIs to the original
group/chunk keys and retains each cooked MeshPart as its template.

The [replay kit](replay/README.md) includes the exact guarded Village,
StressTest and Superstress adapters, the timed Village sweep and the old and
fixed Superstress rebuild pose checks. Its bootstrap restores the fixture
sources to their original relative paths. Package verification alone cannot
establish visual readiness, timing, physical behavior or gameplay parity.
