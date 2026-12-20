# Neighborhood opaque house skins, local Studio only

This experiment replaces the visual skins for all 37 Neighborhood houses with
server-cooked meshes in the reserved Solo arrival test. The original uploaded
models still supply validated rigs and surface settings. House destruction and
collision use the existing hybrid path. This kit reproduces encoding, binding,
assembly and client inventory checks. It omits the timing runner, camera,
recording, scripted shots and frame sampling.

## Rebuild

From the repository root with the usual Roblox tools on PATH, use the default
Bun. Set `kit` to this directory. Keep the dry-run flag. Use a disposable
checkout since the normal exporter rewrites generated files.

```sh
kit=roblox/tools/experiments/opaque125-kit
out=artifacts/performance/opaque125-build
bun roblox/tools/export-levels.ts --house-hybrid
python3 roblox/tools/experiments/verify-house-packing.py --hybrid Neighborhood
bun roblox/tools/publish-place.ts --dry-run --compact-stress
bun "$kit/prepare.ts"
lune run "$kit/verify.luau"
```

The Python check independently compares packed geometry with original bodies.
The Bun script reads the dry-run project, asserts all three shard and upload
identities, and produces the local package in `$out`. The Lune check compares
the original and augmented places, decodes every embedded page, verifies raw
SHA-256 hashes and compiles the patched scripts for both arms. Stop on any
failure. Keep only this source directory in version control.

## Disposable Solo trial

Use **separate fresh local copies of B.rbxl for both arms**. A.rbxl records the
dry-run input for verification. B adds the same dormant server-only modules
to both trials. Open one disposable copy in an isolated Studio slot in Edit,
then run the matching installer exactly once before Play. Select the actual
isolated slot number explicitly. Never save or publish a modified place.

```sh
# First local copy in the selected stock slot
STUDIO_SLOT="${stock_slot:?}" bun roblox/tools/studio.ts luau "$out/stock.studio.luau" Edit
# Separate local copy in the selected candidate slot
STUDIO_SLOT="${packed_slot:?}" bun roblox/tools/studio.ts luau "$out/packed.studio.luau" Edit
```

Both installers use the repository's reserved arrival fixture and calm bots.
The candidate keeps the normal two-second assembly deadline. Check the logs
before interpreting any timing.

- Stock must report `BenchDamageInventory 2021 0 0 2017 0`.
- Packed must report `BenchAssemblyDecision packed` with budget 2,
  `BenchCookPeak cap6` with peak at most 6 and 125 finished, three
  `BenchDonorGroup` lines with 52/441, 52/467 and 21/177 donors/joints,
  then `BenchDamageInventory 936 125 1085 936 125`.
- Require `OpeningDamageReady` (2021 or 1061) and `BenchSoloReady`.
  Reject fallback, cancellation, missing groups, inventory failures, runtime
  errors and timeouts. Preserve unsuccessful runs when reporting results.
  Inspect actual damage and motion separately. Opaque metadata alone cannot
  prove visible pixels or measure client frame time.

## Pins and manifest

`inventory.json` records the original uploaded MeshContent URIs and independent
raw payload hashes, keyed by group, owner and chunk. These are fixed inputs.
The exported indexes, source hash, uploaded asset manifest, GLBs, joints,
weights, bind translations, bounds and SHA-256 projections must still agree.
House 63 uses some identical names for raw and packed parts, so the client
requires `PackedHouseSkin` before looking up a skin by owner and chunk.

`report.json` preserves the trial format. `sourceHash` identifies
Bodies_Neighborhood. `A`, `B`, `cook` and `bake` are SHA-256 digests of
the two places and the cook and injector sources. Each `report` row retains
the group, module hash, owner, chunk, URI, bodies, sources, box, pivot error,
byte count and raw SHA-256. It adds the page prefix and count, vertex and
triangle counts, repeated-face count, UV flag, maximum box error and Zstd
byte count. Compressed bytes may vary with Bun or Zstd versions.

The 125 little-endian payloads total 22,182,318 bytes. Each begins with one
14-byte record per rigid joint (u16 run length and three f32 pivot components
in the imported basis). Next come the original GLB position, normal, RGBA8,
optional UV and u16 index streams in that order. Each Zstd payload is Base64
encoded into modules of at most 176,000 data characters. The cook uses the
180-degree Y bind basis and batches up to 4,096 attributes or 256 faces.
Six workers share one queue across shards. The actual cooked MeshPart becomes
the cached template so clones retain the decoded content during replication.
