# Replicating retained walls during the Neighborhood skin cook

This disposable Studio test adds one phase to the [early cook](../opaque125-early/README.md).
It uses the same 37 houses, original gameplay parts, six workers, two-second
assembly window and reserved Solo readiness checks. It includes no place,
mesh payloads, upload or automated Studio runner.

## Rebuild

Keep this directory beside `opaque125-kit` and `opaque125-early`. Complete the
[base rebuild and verification](../opaque125-kit/README.md#rebuild) and then
the [early build and verification](../opaque125-early/README.md). From the
repository root run

```sh
stage=roblox/tools/experiments/opaque125-stage
out=artifacts/performance/opaque125-stage-build
bun "$stage/prepare.ts"
lune run "$stage/verify.luau"
```

The builder checks the base package against its report, verifies the body
hash and reproduces the packed, early and stale-import installers byte for
byte before adding the stage. The trials use the already built
`artifacts/performance/opaque125-build/B.rbxl`. The measured local file was
17,611,686 bytes with SHA-256
`1d8b898d79e2331aee7c8fe6aa4711c871ed0e043fba41427e89adb6af023d2e`.
Record the hash printed by the verifier. Report a different build separately.

The offline test installs each variant in memory and compiles its patched
modules. It exercises the injected house preparation code with Lune instances,
the real exported indices, a simulated clock and stand-ins for mesh creation and
rig cloning. It checks packed and fallback adoption, cached and partial preparation,
the deadline, cancellation, duplicate rejection, model replacement and cleanup.
It measures neither real asset fetches nor drawing.

## Local trials

Use three fresh disposable local copies of the same `B.rbxl`. Run one
installer per copy in Edit, then Play. Never save or publish a modified copy.

```sh
STUDIO_SLOT="${control_slot:?}" bun roblox/tools/studio.ts luau "$out/control.studio.luau" Edit
STUDIO_SLOT="${staged_slot:?}" bun roblox/tools/studio.ts luau "$out/staged.studio.luau" Edit
STUDIO_SLOT="${fault_slot:?}" bun roblox/tools/studio.ts luau "$out/fault.studio.luau" Edit
```

- `control` starts all three shard queues before their imports and leaves
  the original body parts until the decision. Expect zero staged parts.
- `staged` keeps that schedule and uses each existing wait turn to attach
  up to one house's retained parts in the final hidden `Bodies` folder.
  The decision adopts these same instances and fills missing entries.
- `fault` adds the early kit's deliberate stale shard. Require a complete
  stock fallback using those same originals. Keep this trial out of timing
  comparisons.

Require all [early checks](../opaque125-early/README.md#local-trials) with
the early order. Both successful packed trials require
`BenchDamageInventory 936 125 1085 936 125` and count 1,061. Fault requires
`BenchDamageInventory 2021 0 0 2017 0` and count 2,021. An unexpected fallback,
missing inventory, recovery, timeout or script error fails the trial.

`BenchRawStage` must report 37 commits and equal `made` and `adopted` counts.
A full staging window adopts 936 parts representing 14,585,566 bytes of
source geometry. A cached decision can leave no work to stage. Keep zero
and partial samples separate from full staging. `overlap` counts intentional
name collisions between the raw and skin namespaces on house 63, three
for packed trials and zero for stock. Duplicate names within a namespace fail.

Each row records house ID, part count, original geometry bytes, elapsed
microseconds and start time in milliseconds from the wait's start.
`over` counts turns longer than 2 ms and `peakUs` includes the slowest.
The first turn may include loading destruction metadata. The time threshold
does not interrupt a house or authorize catch-up work. Keep all samples.
Use separate damage and camera tests to verify what a player sees.
