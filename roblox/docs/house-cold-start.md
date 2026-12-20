# Village house destruction and cold starts

**Proposed experiments.** How much sooner can a new player drive a tank
through a fully drawn Village if the client never downloads a unique mesh
for each piece of wreckage? Keep the houses destructible, including when a
player fires immediately or joins halfway through a collapse.

## First test whether destruction delays play

The port prepares breakable pieces behind the intact buildings so a house
can open up on the first hit. Transparent pieces can still trigger downloads.
Some of that work may finish after the player can drive. Measure how much
actually delays play before redesigning the houses.

Compare two private test builds from the same revision.

- **A — control.** Use the normal opening and destruction preparation.
  Record whether packed footings are active or the fallback runs.
- **B — diagnostic only.** Draw the same intact houses and skip all house
  destruction preparation, including preloads, hidden pieces and readiness
  waits for those pieces. Keep trees, towers and unrelated assets intact.
  Prevent early impacts from triggering on-demand preparation. Use the same
  quiet opening in both runs. Do not ship this variant.

Check the asset trace to confirm B actually removed the intended work.
Compare time to the first fully drawn, controllable frame. The difference
estimates how much opening time is available to recover under these conditions.
If only traffic drops, examine what the player is still waiting for before
committing to a rebuild. If the result is noisy, repeat with more pairs.

## Revision 105 diagnostic results

Each row is one matched pair of isolated macOS Studio launches using the same
revision 105 place file (`b7d2bdb6`). Bots held still in both arms and Play
used the normal hangar path. The diagnostic arm prevented house damage and
skipped the Village house batches and their shared model preparation. Both
arms kept the intact arena, tanks, trees and other cover. Both began with a
fresh cache directory. This experiment ran locally in Studio.

| Pair | Order |  Normal | Without house preparation | Time saved |
| ---- | ----- | ------: | ------------------------: | ---------: |
| 1    | B → A | 7.542 s |                   3.820 s |    3.722 s |
| 2    | A → B | 6.648 s |                   3.875 s |    2.773 s |
| 3    | B → A | 6.660 s |                   3.717 s |    2.943 s |
| 4    | A → B | 6.999 s |                   3.666 s |    3.333 s |
| 5    | B → A | 7.189 s |                   3.620 s |    3.569 s |

The **median paired saving was 3.333 seconds**, with a range of 2.773–3.722.
The median per arm was 6.999 versus 3.717 seconds. Median server readiness
was 950 versus 965 ms, so the saving came after server readiness. At frame
120, the control held 1,164 prepared house mesh parts with 1,094 distinct IDs.
The diagnostic arm had zero. The on-disk Roblox asset cache grew to 81.1 MiB
in the control and 51.4 MiB with preparation disabled. Cache size is a proxy
for unique assets kept on disk. These runs did not capture wire bytes or
exact request counts.

Both arms reported eight local tank meshes and no pending tank or terrain
fetches in the first 20 frames. The captures showed comparable intact
scenery. The diagnostic intentionally has no damage physics or first-hit
visual path, so its frame times cannot certify a playable replacement.
An initial pilot measured 7.198 versus 3.715 seconds. It is outside the table
because the diagnostic runner failed to log the second zero-body sample
its assertion required. The ten recorded comparison runs passed that check.

[Individual timings and frame samples](house-cold-start-results.csv).
Blank mesh memory readings mark Studio samples that reported zero despite
visible meshes. For a fresh series, build the intended local place and run
`bun roblox/tools/house-cold-ab.ts <first-unused-slot> [place.rbxl] [pairs]`
from the repository root on macOS with Studio MCP available. The runner
opens two slots per pair, saves the raw logs and cache sizes in a temporary
folder, and stops the slots it opened. Use the actual candidate place file
to compare revisions. Diagnostic scripts are injected into local Edit-mode
copies and excluded from the publish tree.

## Why start with walls and roofs

This snapshot covers 14 Village houses in the `codex/roblox-player-experience`
worktree, including the experimental packed footings. It describes an export,
not a published place or a network capture.

| Geometry                              | Distinct mesh references | Triangles across placements |
| ------------------------------------- | -----------------------: | --------------------------: |
| Intact houses                         |                       63 |                      87,598 |
| Breakable houses before packing       |                    1,617 |                     451,844 |
| Breakable houses with packed footings |                    1,094 |                           — |

Packing replaced 564 stationary mesh references with 41. The remaining
1,094 include 559 upright wall references, 344 roof sheet references,
118 other roof and gable references, 20 floor references, 12 base references
and the 41 packed meshes. Walls and roofs account for 1,021 of the 1,094.

To reproduce, select the house indices from `Footings_Village.models` in
`roblox/src/meshes/`. Count distinct intact chunks in `Cover_Village`.
For destruction, collect `bodies[].chunks` and `ruin` from `Ruins_Village`,
resolving `Bodies_Village` template references before counting. For the
packed case, replace each batch's sources with its packed chunk. For triangle
counts, sum the corresponding GLB index counts divided by three, counting
each placement. Export hashes were `2ec60958a931ecce` for Cover,
`88a85c1e630f77d4` for Bodies and `96641355d66a5829` for Footings.

Asset counts alone cannot predict HTTP requests, transferred bytes, GPU cost
or seconds saved. The triangle totals describe geometry available across the
map. They do not measure how much the client draws in a frame.

## Designs to compare if the first test shows a meaningful delay

The counts below are design targets for the whole Village. None are measured
prototype results.

| Approach                             |          Target custom meshes | Main question                                                                                        |
| ------------------------------------ | ----------------------------: | ---------------------------------------------------------------------------------------------------- |
| Shared construction kit              |            36 for destruction | Can the same panels, beams and broken edges fit every cottage without visible repetition?            |
| Wall grids                           |          0–15 for destruction | Can holes follow impacts without creating hundreds of physical parts or a frame spike?               |
| Shared debris and broken edges       |         15–40 for destruction | Can a few convincing fragments preserve the character of a collapsing house?                         |
| Extend the packed footings technique |      About 93 for destruction | Can we keep today's shapes and reduce requests enough to justify the GPU and memory cost?            |
| Native Roblox buildings              | Near zero for the whole house | Can blocks, wedges and built-in materials match the art at tank height with a reasonable part count? |

### First prototype — keep the intact cottages and share the wreckage

Start with one cottage. Keep the existing Rust-derived support graph,
damage decisions, collision boxes and debris limits. Export a small blueprint
for the visuals of each section, giving its shared shape, size, position,
orientation and tint. Try four wall panels, six broken edges, four roof
sections, four door and window pieces, three beams, five torn timbers,
four foundation pieces and six debris shapes. Reuse the kit in Neighborhood
if the silhouettes fit.

Load the kit and its materials before combat. On impact, switch the affected
geometry in one frame. Keep intact areas visually aligned. Reuse broken
edges around the opening and let unsupported sections fall. Pool cosmetic
chips, glass and dust locally. Keep the server in charge of anything that
blocks a tank or shell. A late joiner needs the surviving structure even if
they missed every impact effect.

The hybrid target is **63 intact plus 25–40 destruction meshes**, or 88–103
total compared with 1,680 originally. That would remove roughly 94–95% of
the house mesh references. Verify the first impact needs no further downloads.

### Wall grids — try a thin layer of cells before full 3D voxels

Represent each wall as a two-dimensional grid with thickness. Remove cells
for the broken section and merge adjacent surviving cells into rectangles.
Rebuild only the affected wall. A solid wall can be one block. A hole may
need only a few more. Keep cells as data and cap the number of physical
pieces. Test repeated nearby hits and simultaneous collapses. Treat shooting
or driving through new openings as a separate gameplay experiment, since
visual holes must agree with collision and bot navigation.

### Packed geometry — preserve the current shapes

Group pieces by house and material and assign each section a bone. Hide a
detached section and draw its moving debris from a shared kit. A rough
packing calculation using the exporter's triangle and vertex limits suggests
40 additional groups alongside 41 packed footings and 12 bases. Validate
import limits, moving pieces, bounds, shadows and GPU time after damage.
Packing alone may leave most geometry bytes in the download.

### Native buildings — test the cost of eliminating custom meshes

Build one cottage from a compact plan with dimensions, roof pitch, paint,
openings and porch placement. Compare local assembly time, instance count,
memory and close-up appearance against the intact export. Avoid sending a
large tree of decorative parts from the server on every join.

See Roblox's [basic parts guide](https://create.roblox.com/docs/parts)
and [performance guidance on instancing and replication](https://create.roblox.com/docs/performance-optimization/improve).

## Prototype results

### Shared wall and roof meshes

The Studio-only trial substituted existing meshes by material, normalized
dimensions and sampled silhouette. It reused 30 templates across 915
chunk references. Village went from 1,094 to 224 distinct damage mesh IDs,
and time to play went from 7.231 to 3.788 seconds in one paired comparison.
Fourteen house parts were still fetching on the first frame of the kit run.

Reject the substitutions. The first strike exposed an incomplete roof
plane and mismatched façade. The selected templates included undersides
that rely on separate shingle meshes. An independent geometry review also
found that 800 of 915 substitutions differed by over 10 cm along at least
one diagonal support direction, even with the original chunk dimensions.
Falling panels use their mesh hulls for contact, so that discrepancy can
alter where they come to rest. Tightening reuse to near-identical
whole-body geometry and paint identified only ten additional mesh references.

### Wall grids and native blocks

An offline projection test sampled 19 thin upright bodies from cottage 7.
It rasterized their existing triangles at 2.5 cm, then compared rectangular
cells on the wall plane against that reference. The error percentages are
relative to the reference's occupied area.

| Cell size               | Rectangles after merging | Missing area | Extra filled area |
| ----------------------- | -----------------------: | -----------: | ----------------: |
| 5 cm                    |                      714 |        2.84% |             1.72% |
| 10 cm                   |                      398 |        3.79% |             4.88% |
| 20 cm                   |                      185 |        6.05% |             7.99% |
| One native box per body |                       19 |           0% |            46.64% |

Fine cells preserve more of the profile at a high part count. A box per
body fills window and framing openings. This is only a two-dimensional
shape test for the simplest native and grid substitutes. It excludes
roof pitch, detailed native construction, material, collision and frame
time. The direct substitutes fall short of the current cottage profile.

### Batching without changing the art

Two server pacing variants and one client warmup variation reused the
original geometry. Adjustments are in seconds.

| Variation                                  | Start / gap / corner | Control → variant in paired cold joins |
| ------------------------------------------ | -------------------- | -------------------------------------- |
| Earlier batches                            | 0.55 / 0.18 / 2.4    | 6.981 → 6.881 s, 6.365 → 7.018 s       |
| Later batches                              | 1.50 / 0.28 / 4.5    | 7.297 → 7.347 s, 7.548 → 6.299 s       |
| Submit warmed skins during texture loading | unchanged            | 7.231 → 8.018 s                        |

The control used 0.82 / 0.34 / 4.5. All eight pacing runs had the complete
damage mesh set ready at spawn and no loading or failure status on the
seven monitored strikes per run. The early and late variants split their
pairs. The single overlap trial ran slower. Keep the current pacing until
a change repeats its saving.

[Individual prototype measurements](house-cold-prototypes.csv).
The first three rows include scripted strikes and frame captures. Their
impact status watcher failed to log the per-strike samples, so those cells
are blank. The subsequent pacing runs restored the watcher.

### Exact geometry with moving bones

Repacked the 86 original moving chunks in house 7 into two GLB skins.
The offline round trip compared the exact position, normal, color and UV
bytes and the rebased triangle indices. Both skins retained all 28,200
triangles. Reproduce the offline proof from the repository root with
`python3 roblox/tools/experiments/pack-village-cottage.py /tmp/cottage-7.glb`
after exporting the model assets. Across all 14 houses, the existing per-mesh export limits allow
the remaining 347,023 moving triangles from 1,109 placements to fit in
40 additional meshes. The largest group in this estimate has 18,990
triangles and 55 moving joints.

A local Studio probe rotated and translated joints from the existing
published Village skins. At 38 joints it took 0.015–0.034 ms of Luau
update work per frame. At 80 joints, the Village debris body cap, it took
0.022–0.065 ms. Both runs used already-loaded meshes and reported no
pending fetches. The timing isolates the pose update from rendering and
real physics work.

A follow-up dropped one original wooden collider through
`FallenPieces.drop` on the server. A matching packed section on the client
tracked its interpolated pose for 240 frames. The collider remained
invisible and used its original collision shape. It moved 11.35 studs
vertically and the sampled bone position stayed within 0.00001 studs of
the requested pose. The packed mesh reported no pending fetch. This test
used an existing packed sill, so it establishes the physics-to-visual
connection for one body. It does not measure the startup time, culling
behavior or GPU cost of a map packed this way.

The local [server](../tests/house_rig_physics.server.studio.luau) and
[client](../tests/house_rig_physics.client.studio.luau) probes can repeat
that drop. A full cottage still needs an imported moving rig and an
early-hit test on the actual map. Check culling when fragments travel away
from the house, hull contacts, first-hit video and paired GPU time on a
lower-end device before adopting this design.

## Measurement and acceptance checklist

- Alternate A/B and B/A. Start with five cold pairs per device and record
  every sample, including slow runs and failures. Match map, camera, graphics,
  network conditions, launch input and server state. Use an isolated empty
  asset cache per cold sample. Restarting Studio alone can leave disk caches
  warm. Keep warm rejoins, Studio runs and Roblox Player runs separate.
- From the same launch event record menu readiness, Play, server readiness,
  first controllable frame and first fully drawn frame. Capture requests and
  bytes before play and through the first hit separately. Label any proxies.
  Report paired differences, median and range alongside raw timings.
- For playable prototypes, record an immediate shot at a nearby house and a
  distant house, repeated wall hits, a full collapse, simultaneous collapses,
  a late join and a round reset. Review [full-speed footage](practices.md#judge-motion-from-video)
  for missing textures, disappearing buildings, seams and delayed rubble.
- Verify surviving sills, shell blocking, tank routes, roof support and debris
  cleanup against the control. Check that repeated rounds keep memory and
  instance counts bounded.
- On a lower-end phone compare CPU and GPU frame times, p95 and worst frame
  during first impact and mass collapse, peak memory, physics and replication
  traffic. Repeat on desktop. Reject any version that trades faster startup
  for visible pop-in, gameplay differences or a repeatable performance loss.

For each run save the revision, variant, device, cache state, sample order,
raw timings, network evidence, video and a brief decision on what to test next.
