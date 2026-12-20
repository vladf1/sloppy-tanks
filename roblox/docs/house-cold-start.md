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

## Why start with walls and roofs

This snapshot covers 14 Village houses in the `codex/roblox-player-experience`
worktree, including the experimental packed footings. It describes an export,
not a published place or a network capture.

| Geometry | Distinct mesh references | Triangles across placements |
| --- | ---: | ---: |
| Intact houses | 63 | 87,598 |
| Breakable houses before packing | 1,617 | 451,844 |
| Breakable houses with packed footings | 1,094 | — |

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

| Approach | Target custom meshes | Main question |
| --- | ---: | --- |
| Shared construction kit | 36 for destruction | Can the same panels, beams and broken edges fit every cottage without visible repetition? |
| Wall grids | 0–15 for destruction | Can holes follow impacts without creating hundreds of physical parts or a frame spike? |
| Shared debris and broken edges | 15–40 for destruction | Can a few convincing fragments preserve the character of a collapsing house? |
| Extend the packed footings technique | About 93 for destruction | Can we keep today's shapes and reduce requests enough to justify the GPU and memory cost? |
| Native Roblox buildings | Near zero for the whole house | Can blocks, wedges and built-in materials match the art at tank height with a reasonable part count? |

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
