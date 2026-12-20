# Starting the six-worker queue during import

This local Studio addendum uses the [Neighborhood kit](../opaque125-kit/README.md)
unchanged. Complete its **Rebuild** section first. Keep this directory beside
`opaque125-kit`. From the repository root run

```sh
early=roblox/tools/experiments/opaque125-early
out=artifacts/performance/opaque125-build
bun "$early/prepare.ts"
lune run "$early/verify.luau"
```

The builder extends the kit's packed installer. It writes three Edit scripts
into `$out`, leaving `B.rbxl` unchanged. The offline check loads each script
against a separate copy in memory, checks all 125 plans and 1,085 joints,
and tests queue order, rejection, disposal, pending counts and clock boundaries
with simulated imports and scheduling. It does not cook or render a mesh.

## Local trials

Use a fresh disposable local copy of `$out/B.rbxl` in a separate isolated
Studio slot for **each** trial. Run the corresponding command once in Edit,
then Play. Never save or publish the modified place.

```sh
STUDIO_SLOT="${late_slot:?}" bun roblox/tools/studio.ts luau "$out/late.studio.luau" Edit
STUDIO_SLOT="${early_slot:?}" bun roblox/tools/studio.ts luau "$out/early.studio.luau" Edit
STUDIO_SLOT="${fault_slot:?}" bun roblox/tools/studio.ts luau "$out/fault.studio.luau" Edit
```

- `late` queues after each verified import. `early` submits the same jobs
  before calling `LoadAsset`. Both defer up to six workers across shards.
  Check `BenchOverlapPlan` for `post` or `pre`. Both require the base kit's
  packed checks, `BenchAssemblyCommit packed 125` and count 1061.
- `fault` uses the early order and renames c1 of shard 03 in the imported
  model. Require `BenchOverlapFault`, a rejected shard, `BenchAssemblyDecision
fallback`, `BenchAssemblyCommit fallback nil` and the kit's full stock
  inventory `BenchDamageInventory 2021 0 0 2017 0`. Only this trial expects
  a fallback. Exclude it from timing comparisons.
- All three require matching `BenchOverlapExpect 1 <count>`,
  `OpeningDamageReady <count>`, `BenchOverlapAck 1 <count>` and
  `BenchSoloReady 1`. The server sends a pending count until the arena
  commits. The client checks both replicated attributes before validating
  every part. The existing two-second assembly budget is unchanged.

`BenchLaunchClock` measures server time in ms from the first validated plan
through 125 queue completions or abandonment. Compare only complete windows.
`plans`, `imports` and `cooks` give each shard's plan, import return and first
worker start relative to that common origin. `loads` contains MeshData
[start, return] pairs that returned during the window. Negative starts are
already in flight at attachment. `top` records the six largest interior
Heartbeat gaps as [gap, previous time, completed before, completed after].
`over25` and `over50` count only interior gaps. `firstWaitMs` and `tailMs`
are partial intervals. `firstRawMs` can include time before attachment.

Keep failures and reverse the run order when repeating. This addendum
reproduces the server launch comparison and readiness gate. It omits the
automated slot runner, additional frame samplers, screenshots and scripted
hits. A server interval alone cannot establish client responsiveness.
