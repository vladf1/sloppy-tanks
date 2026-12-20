# Guarded local Studio replays

These six measured adapters use the tracked `roblox/tools/house-packed-ab.ts`
launcher and the source files in `fixtures/`. No places, logs, caches, captures
or asset payloads are archived here. Run from the repository root on macOS.

## Offline setup

First complete the [package rebuild](../README.md#rebuild) for revision 110.
Keep its generated indexes and all three local B packages available. The
installer verifies SHA-256 digests for 27 fixture files and seven tracked
dependencies. It copies missing files to the original relative locations under
`artifacts/performance` and refuses to replace differing files. Keep the
fixture bytes unchanged, including whitespace in the Luau and TypeScript
templates. The adapters check exact insertion points.

```sh
replay=roblox/tools/experiments/opaque-r110/replay
bun "$replay/bootstrap.ts" --install
bun "$replay/bootstrap.ts" --check-r110
```

The first five adapters use the original r110 place as A. The final pose replay
also needs the exact fixed r111 stock place, built in a separate clean worktree
at `6e94770b25c4b2678c6f669de0c0df946faf436c`. Set `R111_ROOT` to that
worktree. Skip the subshell if the pinned dry run is already present there.

```sh
(
  cd "${R111_ROOT:?}" &&
  bun roblox/tools/export-levels.ts --house-hybrid &&
  bun roblox/tools/publish-place.ts --dry-run --compact-stress
)
bun "$replay/bootstrap.ts" --fixed "$R111_ROOT/roblox/build/SloppyTanks.rbxl"
lune run artifacts/performance/superstress-rise-release/verify.luau
bun "$replay/bootstrap.ts" --check
```

The fixed stock file must have SHA-256
`1fd0300e0e53e0925eee7b20cd70e66020af9878eae9311966aa16cb7980ab5f`.
The separate place verifier checks that only the three expected server scripts
changed between the stock places and that their compact pages decompress
identically. The full bootstrap check runs all six adapters with `--check`,
loading each arm in memory and compiling the injected scripts. It never starts
Studio. Use the r110 worktree for the checks and runs even when replaying the fix.

## Measured settings

The commands below launch Studio. Run one at a time with no other BENCH_
variables set. Give each pair its own two fresh consecutive slots at or above 2. Set each named variable to the first slot for that pair. The launcher owns
disposable local copies and fresh caches. Never save or publish a replay.

```sh
p=artifacts/performance
BENCH_TIER=low BENCH_OPENING_TRACE=1 bun "$p/village-donor-ab/run.ts" "${VILLAGE_SLOT:?}" AB all
BENCH_TIER=low BENCH_OPENING_TRACE=1 bun "$p/village-donor-times/run.ts" "${TIMES_SLOT:?}" BA all
BENCH_TIER=auto BENCH_VIDEO=1 bun "$p/stresstest-donor-ab/run.ts" "${STRESS_SLOT:?}" AB
BENCH_TIER=auto BENCH_VIDEO=1 bun "$p/superstress-donor-ab-v2/run.ts" "${SUPER_SLOT:?}" BA
BENCH_TIER=auto BENCH_VIDEO=1 bun "$p/superstress-rise/run.ts" "${RISE_SLOT:?}" AB
BENCH_TIER=auto BENCH_VIDEO=1 bun "$p/superstress-fixed/run.ts" "${FIXED_SLOT:?}" \
  "$p/superstress-rise-release/SloppyTanks.rbxl" \
  1fd0300e0e53e0925eee7b20cd70e66020af9878eae9311966aa16cb7980ab5f AB
```

Both arms require the full damage inventory before control. Guarded control
times cannot stand in for ordinary published launch times. Retain the raw
results and inspect both arms' issue lists under each restored driver's
`runs/` directory. Completion alone does not imply a clean comparison.

| Adapter         | Recorded pair | What the run checks                                                                                                                       |
| --------------- | ------------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| Village         | 824–825       | Quick Play, 14 houses, 1,661 body records and 387 moving sources                                                                          |
| Village timings | 830–831       | Reverse order, plus frame intervals and moving URI observations during the 12 later visits                                                |
| StressTest      | 834–835       | Forced Team, all eight houses and 222 movers. B logged a renderer warning before the extra guard and took 324 ms longer                   |
| Superstress v2  | 828–829       | Forced Team, collapse, rebuild, restrike of house 72 and 32 assembly and motion records                                                   |
| Old rise        | 832–833       | Expected failure on r110. Rebuilt attached raw pieces were 13.8 studs too high in both arms                                               |
| Fixed rise      | 836–837       | r111 stock A. B gets the three r111 modules in its disposable Edit copy before the same probes. Both arms passed the recorded pose checks |

The pose probes observe the server and two client render ticks before the
restrike, then the first revealed frames. The fixed replay extracts Arena,
HouseCollapse and Levels.Superstress from the exact stock binary. The donor
package on disk remains the r110-based Superstress B. Compare the two stock
results as separate pairs. The original rise failure and renderer warning
remain diagnostic evidence. Frame and instance observations alone do not
verify the final rendered pixels.
