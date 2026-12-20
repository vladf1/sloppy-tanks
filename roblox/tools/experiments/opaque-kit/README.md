# Neighborhood Team test for seven locally cooked skins

Local Studio experiment only. Run from the repository root with the kit at
`roblox/tools/experiments/opaque-kit`. Use the repository’s Roblox toolchain
(Bun, Rust, Rojo and Lune). The live comparison also uses Studio on macOS,
its MCP server, and read access to the game’s existing Roblox assets.

## Prepare and verify offline

```sh
kit=roblox/tools/experiments/opaque-kit
bun roblox/tools/export-levels.ts --house-hybrid
bun roblox/tools/publish-place.ts --dry-run --compact-stress
bun "$kit/prepare.ts"
bun "$kit/run.ts" --check
```

Run all four commands together on the same checkout. The exporter regenerates
the map and mesh data. The dry run validates a local control place. The kit
copies that place into A and adds four server-only modules to a copy of the
same project for B. Generated data, both places and the hash report go under
`artifacts/performance/opaque-kit-build/`.

The preparer verifies the two existing hybrid exports against the model manifest,
pins their asset IDs, module hashes and common Bodies hash, and checks each of
the seven decompressed geometry payloads against its original SHA-256. They
total 1,141,728 raw bytes. Compressed bytes can vary with Bun and Zstd.
An updated upload, changed mesh or changed subasset URI needs a fresh review.
The offline check verifies which modules actually landed in each place and
compiles the injections and patched server/client source without starting Studio.

## Run matched cold pairs

Choose two free consecutive local slots per pair, all above 1. For example,
if 700 through 703 are free, run these serially on an idle machine.

```sh
kit=roblox/tools/experiments/opaque-kit
bun "$kit/run.ts" 700 AB
bun "$kit/run.ts" 702 BA
```

The runner uses the project’s Studio slot client and the standard house
fixtures. Its Team variant explicitly enables hybrid skins in Neighborhood.
Both arms build Village and take the same Neighborhood vote with Low graphics,
paced asset release and the same early damage wave. The optional
`BENCH_TEAM_BRANCH=natural` retains the opening race and rejects mismatched
pairs. Videos are enabled by default. `BENCH_VIDEO=0 BENCH_CAPTURE=0` runs
without image capture. Each arm uses a fresh temporary cache and local copy.

A uses seven uploaded mesh URIs. B cooks #71 c28–31 and #84 c22–24 directly
from the exported GLB attributes. The group models supply the original
collision geometry to both arms. The test permits two concurrent cooks across
groups with 2 ms cooperative slices and 4,096 entries per attribute batch.
Native calls may take longer. A group uses each cooked mesh as its actual
cached template and attaches the original skeleton. The group destroys
unused meshes on failure. The runner checks template identity on the server
and source, transforms and visibility flags on the client.

## Read the evidence

Each pair writes under `artifacts/performance/opaque-kit-runs/`. Keep failed
pairs and outliers. Inspect `pair.json` for branch, geometry fit, issues and
the raw B minus A first-control time in milliseconds. Per arm, `skins.json`
records cook and donor identity counts, memory samples, and 24 client snapshots
covering 58 joints. #71 is checked at control, first visible damage and ruins.
#84 is checked at release, first ruins, removal of the intact backing and
450 ms after the strike. The camera turns to #84 before that hit.

Review `studio.mp4` alongside `studio.log` and `frames.txt` for visible gaps,
reloaded skins, sustained frame costs and impact timing. These results
characterize a single Studio client. Real-device memory, late joins and live
latency require additional measurements.

The cook preserves the uploaded mesh's 180° rotation around the Y axis in
its bind frames. In a fixed-camera c22 pose, the earlier cook differed
from the uploaded mesh by more than 12 intensity levels in 9.04% of the
inspected pixels. With the bind rotation applied, zero inspected pixels
exceeded that threshold. The repeated uploaded control also had zero.
This comparison covers c22 at one articulated pose. The Team benchmark
checks all seven during the normal damage sequence.

The retained-template variant passed a cold Low Team pair in reverse order.
First control was 5.714 seconds with the uploaded skins and 4.537 seconds
with the local templates. The local templates passed the scripted damage
checks. Four visible uploaded skins entered Loading again during collapse.
