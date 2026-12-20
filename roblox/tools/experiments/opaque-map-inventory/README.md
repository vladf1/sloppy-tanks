# Offline hybrid house inventory

This script reads the existing output of `bun roblox/tools/export-levels.ts --house-hybrid`.
It uses Python 3.9+ and the project's `roblox/tools/experiments/verify-house-packing.py`.
Run from the repository root with assertions enabled. The verifier writes JSON to
stdout and leaves export files unchanged.

```sh
audit=roblox/tools/experiments/opaque-map-inventory
mkdir -p artifacts/performance
python3 -B "$audit/verify.py" > artifacts/performance/opaque-map-inventory.json
python3 -B "$audit/verify.py" Village StressTest Superstress Harbor Quarry
# Optional independent cross-check against the separately archived Neighborhood pins.
python3 -B "$audit/verify.py" Neighborhood --pins /path/to/opaque125-kit/inventory.json > /dev/null
```

| Map          | Houses | Stock parts | Retained parts | Skins | Joints | Largest skin in joints | Raw stream bytes | Faces with repeated indices |
| ------------ | -----: | ----------: | -------------: | ----: | -----: | ---------------------: | ---------------: | --------------------------: |
| Village      |     14 |       1,689 |            722 |    65 |    967 |                     48 |       10,994,186 |                          72 |
| Neighborhood |     37 |       2,021 |            936 |   125 |  1,085 |                     17 |       22,182,318 |                         739 |
| StressTest   |      8 |         886 |            368 |    36 |    518 |                     44 |        6,058,488 |                          86 |
| Superstress  |      2 |         210 |             96 |    10 |    114 |                     28 |        1,417,350 |                          50 |
| Harbor       |      0 |           0 |              0 |     0 |      0 |                      0 |                0 |                           0 |
| Quarry       |      0 |           0 |              0 |     0 |      0 |                      0 |                0 |                           0 |

The audit compares placed house IDs against LevelData, derives the expected
partition from Ruins and checks the declared shard set against local exports and
the upload manifest. For each skin it checks the source material and the original
unaliased Bodies GLB streams, including vertex attributes, winding, index offsets,
one-hot weights and joint runs. It verifies the root, inverse bind matrices, pivots,
opaque alpha and expected bounds. Each SHA-256 hashes the uncompressed stream of
little-endian 14-byte rigid joint runs, positions, normals, RGBA8, optional UVs and
u16 indices. Joint lengths are derived from source geometry independently of the
Bun packer. The optional pins check covers all 125 Neighborhood streams.

Each report row identifies its owner, full shard name and chunk. Chunk numbers
restart per shard and can overlap raw part names. Check PackedHouseSkin first.
Per-skin Roblox URIs require a separate import check and cannot be inferred
from the local GLB or the model asset ID.

`sourceIds` counts distinct original chunk IDs. `distinctWithTemplates` assumes
all available template aliases resolve. Village's 1,685 stock source IDs include
68 aliases, leaving 1,617 representatives. Its 722 retained IDs have 45 aliases
and 677 representatives. MeshData can keep the original upload if an alias is
requested before its template. Stress raw parts use local MeshData content, so
these ID counts do not estimate HTTP traffic. The body byte fields are original
per-placement export bytes. Stream bytes measure uncompressed cook input.

This audit cannot establish Studio fit, delivery, rendering or timings. The
other maps reach 28–48 joints per skin against 17 in Neighborhood. Preserve
the repeated-corner handling and test actual posed rendering before accepting a
new map. The stress maps use extra levels in Team. Reserved Solo's current
damage gate applies only to Neighborhood.
