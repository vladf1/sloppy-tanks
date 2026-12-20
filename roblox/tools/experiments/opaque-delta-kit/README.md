# Lossless Neighborhood skin frames

The source package consists of this file, `prepare.ts`, `build.ts` and
`verify.luau`. It extends the 125-skin experiment and never writes to that
experiment's place or source. Run from the repository root using the default Bun.
No stage harness or prior measurement logs are needed to build these frames.

## Prepare and inspect

First prepare and verify the reference 125-skin kit with the hybrid exports
and the compact-stress dry-run as documented there. Keep its generated
`artifacts/performance/opaque125-build` directory intact. This experiment
pins the exact control and stock place hashes and rejects a changed base.

```sh
kit=roblox/tools/experiments/opaque-delta-kit
bun "$kit/prepare.ts"
bun "$kit/build.ts"
```

The first command validates the original files and emits an isolated local
project in `artifacts/performance/opaque-delta-build`. The second runs Rojo,
the ordinary compact-stress place check and a Lune readback, then writes
`report.json`. Keep the output local and out of version control. Do not
publish a benchmark place.

The original Base64 B.rbxl is the control. The binary B.rbxl changes the
server-only payload carriers and LocalBenchSkinCook. The part and rig metadata
module remains byte-identical. Its page counts describe the control encoding.
The candidate instead looks up one Folder by the original prefix, reads its
Zstd attribute, and decompresses an ordinary Zstd frame without loading
Base64 script literals. The Rojo project's BinaryString field uses Base64 only
at build time, just like the compact stress pages.

All attributes, joint runs, float bits, vertex order and face order remain
unchanged. For each zero-based triangle `a,b,c` the encoded signed 16-bit
values are `a-previousA,b-a,c-a` with previousA initially zero. The cook
decodes in the existing face loop, carrying the previous one-based first
index across 256-face batch boundaries. No extra decoding pass or table is
needed at runtime. Readback executes the index decoding lines from the built
cook, writes all original unsigned indices back into a scratch buffer, and
checks every complete raw payload against its original SHA-256. It also
compares untouched scripts, metadata and both copies of the same patched
Solo launch scripts.

## Reference sizes

| Data                   |      Bytes |
| ---------------------- | ---------: |
| Stock dry-run          | 10,890,774 |
| Base64 packed control  | 17,611,686 |
| Binary delta candidate | 14,769,673 |
| Place reduction        |  2,842,013 |
| Uncompressed streams   | 22,182,318 |
| Original Zstd frames   |  5,007,155 |
| Delta Zstd frames      |  3,825,884 |

The added place size fell by 42.3%. These are local file measurements.
Separate Studio and live tests are needed for startup, network and frame cost.

## Matched local trial

Build and verify the [staging addendum](../opaque125-stage/README.md). Use
the same `staged.studio.luau` Edit installer on fresh local Studio copies
of the Base64 control and binary candidate. Both arms retain the six-worker
limit, two-second assembly gate, early body replication, and full readiness
check. Each trial needs a separate disposable slot.

```sh
stage_out=artifacts/performance/opaque125-stage-build
STUDIO_SLOT="${control_slot:?}" bun roblox/tools/studio.ts luau "$stage_out/staged.studio.luau" Edit
STUDIO_SLOT="${binary_slot:?}" bun roblox/tools/studio.ts luau "$stage_out/staged.studio.luau" Edit
```

A is the original Base64 packed place. B is the binary delta place. Preserve
failed runs, late fallbacks, timing outliers and frame evidence. These trials
measure local Studio startup after each place file opens.
