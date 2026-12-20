# Local high-joint donor smoke test

Measure the highest-joint skin in each other hybrid house map. Break ties
by vertex count. All three cases use the first shard for their respective
levels and share the same existing cook module and donor binder.

| Map         | Cover | Chunk | Moving or fixed joints | Vertices | Triangles | Raw bytes |
| ----------- | ----: | ----: | ---------------------: | -------: | --------: | --------: |
| Village     |     9 |    10 |                     48 |   16,072 |     8,913 |   504,166 |
| StressTest  |    95 |    28 |                     44 |   16,198 |     8,893 |   507,518 |
| Superstress |    71 |     1 |                     28 |   13,246 |     7,471 |   416,106 |

## Prepare offline

Use existing `--house-hybrid` exports and the stock compact-stress dry-run
place with all three shards present. Set the following directories to the
respective source kits. The verifier and installer generator run from the
repository root. They perform no network requests or place builds.

```sh
audit=roblox/tools/experiments/opaque-map-inventory
kit=roblox/tools/experiments/opaque125-kit
smoke=roblox/tools/experiments/opaque-rig-smoke
out=artifacts/performance/opaque-rig-smoke-output
mkdir -p "$out"
python3 -B "$audit/verify.py" Village StressTest Superstress > "$out/selected.json"
bun "$smoke/prepare.ts" "$kit" "$out/selected.json"
```

The generator independently reconstructs the three raw payloads and checks
their pinned SHA-256 values. It also tests Zstd round trips and runs the Edit
patch against an in-memory script tree in Lune. The existing kit is read only.

## Run later in Studio

Use a fresh disposable local copy of the stock dry-run place, equivalent to
the kit's A.rbxl. The augmented B.rbxl already has LocalBenchPages and is
intentionally rejected. The installer disables game scripts, so only run it
in this temporary Edit session. Never save or publish the result.

```sh
STUDIO_SLOT="${slot:?}" bun roblox/tools/studio.ts luau "$out/install.studio.luau" Edit
```

Start Play once and retain a stable landscape viewport. The server imports each
original group, derives the actual URI from the selected chunk, validates the
rig, and builds exactly one donor per case. The selected rigs use the original
HouseFootings binding and a privately injected copy with the kit's donor binding.
Only a clone from the candidate's actual packed cache is displayed alongside
each original. The server checks object identity before cloning, keeps the
unparented donor in that cache, destroys the imported model and inspects
both meshes through CreateEditableMeshAsync.

Require three RigDonor rows, three RigNative results and three RigSmokeClient
rows. For RigNative the fields after map and status are bone count including
the root, mismatched joints, extra joints, maximum positional and angular bind
errors, URI and opaque vertex counts, then URI and opaque triangle counts.
Keep DIFFERENT and UNAVAILABLE in the raw report. Compare vertex differences
against the source prediction below and investigate anything else separately.

Capture RigFrame 1. Advance the server to each integer step 2 through 12,
one at a time. For example, after the first capture use

```sh
printf '%s\n' 'workspace.RigSmoke:SetAttribute("Step",2)' | STUDIO_SLOT="${slot:?}" bun roblox/tools/studio.ts luau - Server
```

Wait for the matching RigFrame row (24 render steps) before each capture.
Steps 1–4 cover Village, 5–8 StressTest and 9–12 Superstress. Within each set
compare original and opaque at rest, then original and opaque in the same
nonuniform pose. Check that the foreground is present and that pieces move
in the posed view. Verify the same silhouette, color, orientation and motion
in both arms. Preserve failed frames, timeout warnings and native differences.
The logs alone cannot confirm visibility. This test isolates three skins and
does not measure map startup, gameplay collision or assembly timing.

For pixel comparisons, save each image as `Level-view.png` or
`Level-view.jpg`. Use `Village`, `StressTest` or `Superstress` for the
level. The four view names in capture order are `original-rest`,
`cooked-rest`, `original-pose` and `cooked-pose`.

```sh
swift "$smoke/compare.swift" "$capture_directory"
```

## Why the native vertex counts differ

For each source triangle, the cook makes one copy for every repeated corner
index. Each copy keeps the original position, bone, weight and corner attributes.
Grouping the original Bodies indices by the corresponding HouseHybrid joint
gives three triangles with one repeated index and one with two repeats per
affected joint. That adds five vertices per joint without adding faces.

| Skin           | Predicted joint slots | Bodies source chunks | Predicted vertex counts by slot    |
| -------------- | --------------------- | -------------------- | ---------------------------------- |
| Village c10    | 15, 17, 22, 24        | 302, 306, 316, 320   | 345→350, 264→269, 345→350, 264→269 |
| StressTest c28 | 14, 16, 21, 23        | 753, 757, 767, 771   | 369→374, 264→269, 369→374, 264→269 |
| Superstress c1 | None                  | None                 | Unchanged                          |

The native readback in slot 762 matches the predicted totals exactly. Village
and StressTest each recorded four differing joints, 20 extra vertices and no
change in face count. Superstress recorded no differences. The log captured
aggregate joint counts only, so the individual slots above are source
predictions. The raw RigNative result remains DIFFERENT for the first two.
