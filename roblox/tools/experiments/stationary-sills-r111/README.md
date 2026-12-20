# Stationary Neighborhood sills on revision 111

This source snapshot reproduces a disposable local Studio experiment. It does
not enable packing in the game. Keep it out of production builds. Never save
or publish an instrumented place.

## Rebuild and check

Use revision 111 game, exporter and harness sources
(`6e94770b25c4b2678c6f669de0c0df946faf436c`) plus this folder under
`roblox/tools/experiments/stationary-sills-r111`. Run from the repository
root in a clean worktree. Use the project Roblox setup, Bun 1.5.0,
Rojo 7.7.1, Lune 0.11.2 and Python 3.9.6. Use the same tool versions and
platform to reproduce the binary identities. A compression or serialization
change can alter the output hash even with identical geometry.

```sh
kit=roblox/tools/experiments/stationary-sills-r111
p=artifacts/performance/neighborhood-sills
bun "$kit/bootstrap.ts" --snapshot
bun "$kit/bootstrap.ts" --install
bun roblox/tools/export-levels.ts --house-hybrid
bun roblox/tools/publish-place.ts --dry-run --compact-stress
bun "$kit/bootstrap.ts" --stock
bun "$p/build.ts"
bun "$kit/bootstrap.ts" --check
```

The snapshot check hashes the archived inputs and their tracked dependencies
and parses the fixture TypeScript. Install restores the measured relative
paths under `artifacts/performance`, accepting an existing file only if
identical. Stock verifies and copies the exact dry run. Use a fresh worktree
because the original builder writes its generated files into the restored
directory. The final check verifies both places and all three generated file
pins, then runs the narrow, original breadth and V2 offline preflights. It
does not launch Studio. No archived binaries, exported meshes, captured
logs, personal paths or media are required.

| Local package | Bytes | SHA-256 |
| --- | ---: | --- |
| Stock revision 111 | 10,891,344 | `1fd0300e0e53e0925eee7b20cd70e66020af9878eae9311966aa16cb7980ab5f` |
| Experiment | 13,043,889 | `4a9771883c8e6388a7a8a01260ffd190dea9b7f0071eb0f14009ef64c83e0b00` |

The builder uses the original GLB and the optional three hybrid exports.
It checks the 708 source placements and bind pivots, regenerates the raw
pages, compresses them and verifies each source hash through the decoder.
The published baseline and test-only package share all original scripts.
Packing and parallel staging start only in the injected candidate.
The 95 opaque skins replace 706 distinct source IDs across 37 homes. The
1,313 retained original parts include 37 floors, 340 roof/floor pieces
and 936 wall pieces. The combined treatment adds 2,152,545 bytes.

## Benchmarks

The [measured workflow](fixtures/neighborhood-sills/README.md) describes
the two drivers, reserved Solo fixture, occupancy checks and constraints.
The main runner reads the tracked `roblox/tools/house-packed-ab.ts` and
injects the archived test code into its in-memory source. The sibling
`opaque-delta-build` and `solo-cap6-stage` sources supply the original decoder
and early raw-body stage. The two standalone sweep files supply camera and
server sequences. The breadth adapter extracts only the RSS sampler text
from `solo-stock-stage/run.ts`. It never executes that historical runner or
needs any of its external package dependencies.

Use two fresh, exclusively owned consecutive Studio slots per command on
macOS. Choose a new starting number every time. Keep original logs and
failed checks. For captures use BENCH_VIDEO=1. Reverse the arm order to
check sensitivity to timing drift.

```sh
BENCH_TIER=low BENCH_OPENING_TRACE=1 BENCH_VIDEO=1 bun "$p/run.ts" "$NARROW_SLOT" AB pair
BENCH_TIER=low BENCH_OPENING_TRACE=1 bun "$p/breadth/run.ts" "$ORIGINAL_SLOT" AB pair
BENCH_TIER=low BENCH_OPENING_TRACE=1 bun "$p/breadth/verified.ts" "$V2_SLOT" BA all
```

The original breadth assertion in slots 850 and 851 flagged both arms
because ten directly struck wall pieces shattered before physics transfer.
It is retained to reproduce the diagnostic. V2 requires each non-stub
placement to have a recorded shatter and removal or a real transfer of the
original collidable part seen by the client. It compares outcomes across
arms, checks sill bone poses and exercises post-level collision removal.

The candidate remains experimental. Across three Low narrow pairs, first
control improved in one and was slightly slower in two. Collapse frame
p95 rose in all three. A guard pass does not prove pixel continuity or
mobile performance. The test rejects a fallback to stock and does not
implement a production-ready gate for that fallback.
