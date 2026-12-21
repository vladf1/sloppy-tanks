# Village house destruction and cold starts

**Proposed experiments.** How much sooner can a new player drive a tank
through a fully drawn Village if the client never downloads a unique mesh
for each piece of wreckage? Keep the houses destructible, including when a
player fires immediately or joins halfway through a collapse.

## Roblox revision 112

The development place now contains only the four standard Roblox maps.
Stress Grid and Scrap Yard remain available in the web build. The verified
place went from 10,891,344 to 4,919,266 bytes, a reduction of 5,972,078 bytes.
All four standard layouts and their retained mesh indexes and local data
matched revision 111. Roblox confirmed the tested package as revision 112,
SHA-256 `927c885938c848437afdc4aee642a3aca6bcf345257b3a2ee46898b69ef03b55`.

The release package passed the reserved Solo Neighborhood first-draw and
two early damage checks. The Low cold Studio smoke observed 12.750 seconds
to first control versus 10.500 seconds in its revision 110 control. This
single pair measures startup after the local place opens and excludes
delivery of the place file. Earlier stress-map measurements below describe
the builds that included those maps.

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

### All-house exact packing

Exported the original house bodies into 13 upload shards. A mesh batch shares
one material and texture. Each original chunk has its own rigid joint, including
chunks that move separately once their body breaks. The same meshes and joints
can show the house at its first hit, follow the original debris collider and
retain the permanent floor. Watchtowers and other cover use their existing paths.

| Level | Houses | Original placements | Packed meshes | Source triangles | Upload shards |
| --- | ---: | ---: | ---: | ---: | ---: |
| Village | 14 | 1,689 | 72 | 451,844 | 3 |
| Neighborhood | 37 | 2,021 | 142 | 1,005,661 | 7 |
| Stress Test | 8 | 886 | 40 | 248,127 | 2 |
| Superstress | 2 | 210 | 10 | 57,454 | 1 |
| Harbor | 0 | 0 | 0 | 0 | 0 |
| Quarry | 0 | 0 | 0 | 0 | 0 |
| **Total** | **61** | **4,806** | **264** | **1,763,086** | **13** |

The [export verifier](../tools/experiments/verify-house-packing.py) matched
the original position, normal, color and UV bytes, material or texture,
triangle order, and one rigid joint per original part. The upload files
totaled 172.14 MB. This is GLB source size, which is distinct from the player
download size. Village's control used 1,094 distinct prepared house mesh
references at the hull. The packed arms used 72, a 93.4% reduction in these
references. The original collider meshes can still load when debris moves.

Run the verifier from the repository root after the Roblox level export.

```sh
python3 roblox/tools/experiments/verify-house-packing.py
```

#### Initial Studio pairs

The control used revision 105 (`b7d2bdb6`). The first candidate moved stripped
warm copies earlier in the opening, retaining the original colliders on the
server. Every arm had a fresh asset cache. The clock stopped when the hull and
driving view appeared. Asset probes continued through the first hit, a second
house and simultaneous collapses. A timed-out launch or pending first-hit mesh
fails the visual gate even when the hull appears quickly.

| Level and order | Control | Packed | Packed minus control | Observed |
| --- | ---: | ---: | ---: | --- |
| Village A → B | 8.515 s | 6.576 s | −1.939 s | 72 pending at the hull. Five on the first hit at +190 ms, all five ready by +272 ms. |
| Village B → A | 8.265 s | 4.466 s | −3.799 s | Ready at the hull. Five requested again on the later hit at +3.434 s, ready by +3.583 s. |
| Neighborhood B only | — | 60.162 s | — | Opening timed out. 97 of 142 skins still pending at the hull. The edited probe stopped before the control after re-striking an already collapsed house. |
| Stress Test A → B | 2.649 s | 4.499 s | +1.850 s | All 40 skins ready. Server colliders were still building, and both arms missed the early damage check. |
| Superstress B → A | 2.035 s | 3.234 s | +1.199 s | Both hits and the collapse completed. |
| Harbor A → B | 4.155 s | 3.355 s | −0.800 s | Zero houses in both arms. |
| Quarry B → A | 4.440 s | 6.933 s | +2.493 s | Zero houses in both arms. |

The zero-house levels show how much timing can drift between individual runs.
Village's two packed runs both used 112.8 MiB of on-disk asset cache at the
hull poll, compared with 82.4 MiB in both controls. The cache includes assets
outside houses and the poll can overlap the first hit. It measures disk use.
The first Village pair still had 148 unique original collider mesh references
enter Loading during the collapse. The renderer can fetch transparent
colliders when their parts enter the world.

The single Superstress pair's mean sampled GPU time across the collapse
window went from 3.42 to 4.58 ms. The observed post-collapse graphics mesh
memory was 10.96 versus 29.04 MB. In Stress Test that reading was 11.01
versus 41.56 MB, with different body and asset availability across arms.
No phone timing or memory comparison has been completed. Packed moving
debris also keeps its original paint as it sinks and disappears. The normal
tint and fade apply to individual original parts, which the packed experiment
uses as invisible colliders.

#### Warmup with the complete rig

The next candidate retained the joints in the hidden warm copies. The
comparison used one place build and enabled packing only for B.

| Level and order | Control | Packed | Packed minus control | Observed |
| --- | ---: | ---: | ---: | --- |
| Village A → B | 7.225 s | 5.632 s | −1.593 s | Ready at the hull. The first shot retriggered five loads 19 ms after the hit, completed by 152 ms. Three meshes requested again on the later hit. |
| Neighborhood B → A | 5.798 s | 60.165 s | +54.367 s | The packed run timed out with all 142 skins reporting Loading at the hull. The control reached the hull sooner with no prepared house bodies and missed the early damage check. |

In the Village trace, all five sampled statuses were Success before the
camera switched from overview to the tank. They stayed Success after the
switch and changed to Loading after the first shot. Keeping the bones in the
warm copy failed to prevent a second renderer fetch. Across the three paired
Village runs the hull appeared 1.593–3.799 s sooner. Every packed arm failed
at least one damage readiness check, so these timings do not qualify as
fully drawn, playable cold-start gains.

Two additional Village pairs were run with video capture. The first replay
started recording during loading and saved less than a second of useful
footage (control 7.064 s, packed 4.965 s). The second started recording at the
hull (control 8.414 s, packed 4.823 s). In that recording the later hit at
house 8 caused the full building to disappear, then the walls, roof and trim
redrew in stages. The sampled video went from intact to absent to partly drawn
and back over roughly 0.3 s. The fetch warning therefore corresponded to
visible pop-in in an actual match. Keep the video runs separate from the
timing comparisons.

The experiment is preserved in the draft branch and activates only in a
disposable local Studio place with `TestPackedHouses` enabled. Roblox keeps
revision 105 pending a variant that clears damage readiness and device
performance in the same runs.

#### Repeat the local comparison

The [runner](../tools/house-packed-ab.ts) enables the experiment only in the
candidate's disposable Studio file. Use an unused pair of Studio slots
and the same gated place for both arms to compare the packing toggle alone.

```sh
BENCH_CAPTURE=0 bun roblox/tools/house-packed-ab.ts Village 204 control.rbxl candidate.rbxl AB
```

Assign `BENCH_TRACE=1` to log representative asset states and the camera
around handoff. With capture enabled, the runner records the drive view,
each strike, the collapse and the ruins. It records raw timing and failure
evidence under `artifacts/performance/house-packed-ab`.

### Neighborhood's stalled preload and the guarded reveal

Three fresh Neighborhood launches traced each explicit preload batch. Roblox
finished building the world in 0.967–1.151 s and replicated all 142 skins in
each run. The final typed pack preload included the 142 mesh IDs and one
shared texture.

| Studio slot | Warmup copies | Preload began | Typed callbacks | Control opened |
| --- | --- | ---: | ---: | ---: |
| 214 | Yes | 6.620 s | 143/143 | 10.892 s |
| 215 | Yes | 5.184 s | 143/143 | 7.381 s |
| 216 | No | 4.767 s | 142/143 | 60.169 s |

On slot 216, mesh `90191508024434` (Neighborhood house 84, batch c2) stayed
`Loading` from the first missing-callback sample at 7.018 s through the final
sample at 63.017 s. The reported provider queue was empty. It loaded in both
other runs. The whole-map preload kept the door closed until the opening's
60-second timeout. Removing that explicit preload removes the blocked
callback from the opening path. The visible terrain and vehicles still use
the normal readiness gate.

The packed damage path retains the already-drawn intact meshes briefly.
Each client releases that backing after the exposed skins report a settled
fetch. The server still applies damage and starts the original collider
motion at the hit. The client has no promise that an already successful
asset will draw immediately. The backing bridges the second renderer fetch
seen in the recorded failures.

| Guarded variant and level | Control hull | Guarded hull | Observations |
| --- | ---: | ---: | --- |
| Inset backing, Village (recording) | 9.364 s | 5.700 s | Continuous art at the later hit. A roof briefly showed an overlap pattern. |
| Inset backing, Neighborhood B → A | 27.770 s | 5.354 s | No 60-second timeout. Kept the slow control sample. |
| Inset backing, Neighborhood A → B | 9.315 s | 3.349 s | Later hit used the backing while three meshes fetched again. |
| Dimmed handoff, Village (recording) | 3.550 s | 2.733 s | Both monitored hits remained backed when required. Later backing held for 0.55 s. The control had an unbacked fetch at the later hit. |
| Dimmed handoff, Neighborhood house 84 (recording) | 9.772 s | 2.548 s | Four meshes fetched again behind the backing at the later hit, including the mesh implicated in the timeout. Backing retired after about 0.49 s. |
| Camera-aligned backing, Village (recording) | 4.301 s | 4.049 s | The cottage stayed visible through the later refetch, with the backing removed after 0.43 s. The control had an unbacked fetch at the later hit. |
| Camera-aligned backing, Neighborhood house 84 (recording) | 4.731 s | 2.065 s | Both strikes and the joint collapse completed. Some still-hidden skins were fetching at the hull. Both measured strikes completed with no unbacked fetch. |

The camera-aligned handoff shifts only the original artwork slightly toward
the viewer, preserving its projection while the replacement becomes ready. It
avoids the roof overlap found in the first guard and needs no change to a packed
mesh's opacity or pose. The guard stops running as soon as it retires its backing.
The original debris tint and retirement fade difference still applies to full
packing, which remains Studio-only while alternative staging is evaluated.

Here the timing clock measures first control. The hidden skins can still
start a fetch after that event. Playback verification looks at the first
damage state separately from the opening gate.

The original Neighborhood path also has a separate contention problem. Two
controls had the same 2,159 cache files and 150,396 KiB at the hull poll. The
hidden-destruction-only files accumulated over 7.01 s in the 9.315 s run and
24.32 s in the 27.770 s run. The arrival of shared textures showed a similar
difference. These are file timestamps from fresh Studio caches and can
establish arrival order. They do not measure HTTP request duration.

### Keep independently tinted and fading debris on its original mesh

The optional hybrid exporter packs floors, sills, immediately shattered
pieces, and untinted roof sheets or floors that break up on landing. Each
other moving piece keeps its original mesh, dust tint, and retirement fade.
The original colliders still handle hits and motion. All 61 houses retain
their original pieces.

| Level | Packed meshes | Packed placements | Original placements retained separately | Upload size |
| --- | ---: | ---: | ---: | ---: |
| Village | 65 | 967 | 722 | 17.69 MB |
| Neighborhood | 125 | 1,085 | 936 | 36.04 MB |
| Stress Test | 36 | 518 | 368 | 9.73 MB |
| Superstress | 10 | 114 | 96 | 2.27 MB |
| **Total** | **236** | **2,684** | **2,122** | **65.73 MB** |

The original exports and full packs are unchanged. The verifier checks
the hybrid partition against the original bodies and proves byte-identical
vertex attributes and exact triangle order within each packed piece.
These sizes describe GLB uploads.

```sh
bun roblox/tools/export-levels.ts --house-hybrid
python3 roblox/tools/experiments/verify-house-packing.py --hybrid
BENCH_HYBRID=1 bun roblox/tools/house-packed-ab.ts --check
```

#### Unpaced hybrid

These uncaptured pairs used the same Studio build. A used the current classic
art. B enabled the hybrid pack and camera-aligned backing. Each arm started
with an empty asset cache. Harbor and Quarry have no houses or hybrid changes.

| Level and order | Control | Hybrid | Difference | Observed |
| --- | ---: | ---: | ---: | --- |
| Neighborhood A → B, house 66 | 3.480 s | 7.099 s | +3.619 s | Both strikes and joint collapse passed. 2,017 → 1,061 prepared mesh references. |
| Village B → A | 7.021 s | 4.571 s | −2.450 s | Both hits passed. The longest backing was about 0.92 s. |
| Neighborhood B → A, house 84 | 5.904 s | 10.566 s | +4.662 s | Both damage swaps were backed. The field handoff still reported a renderer fetch. |
| Stress Test A → B | 2.533 s | 4.485 s | +1.952 s | Colliders were still being cooked on the server. Both arms started before the first damage could be shown. |
| Superstress B → A | 2.050 s | 3.050 s | +1.000 s | Both strikes and joint collapse passed. |

In the first Neighborhood pair, the collapse p95 was 18.48 ms over 182
frames in the control and 18.47 ms over 177 frames in the hybrid. The
sampled mean GPU time was 3.67 vs. 5.50 ms, draw calls 173 vs. 145, and
mesh memory at the end 40.31 vs. 43.05 MB. The maximum frame was 20.70 vs.
74.56 ms. These single-pair differences need replication and show why
the smaller number of mesh references does not establish device performance.

#### Classic asset pacing

Applying Village's spawn-first schedule to Neighborhood reduced one control
from 13.300 to 10.831 s and kept both scripted strikes ready. A subsequent
lane-balanced, slower release reached play in 9.847 s vs. a 3.949 s control.
The reverse order at different targets reached play in 3.683 s vs. a 5.649 s
control, with only six houses' damage art prepared. When the later shot
collapsed house 66, 41 visible meshes were pending. Video showed its roof
absent for over a second. The classic staging variant failed the damage
gate and remains a local experiment.

#### Pace assets after preparing all collision bodies

The pacing experiment builds all original collision bodies up front and
holds some render folders off-world. A strike can release its own folder
immediately. A replay destroys all unreleased folders from the old arena.
Only the first four houses enter immediately. The experiment remains local.

| Neighborhood schedule | Comparison | Control | Paced | Observation |
| --- | --- | ---: | ---: | --- |
| Fixed 160 ms gaps | Unpaced hybrid | 4.666 s | 3.618 s | All 37 houses eventually replicated. The late backing lasted 0.33 s. |
| Fixed 160 ms gaps, reverse order | Unpaced hybrid | 7.631 s | 2.698 s | First and later backings lasted 0.52 and 0.34 s. |
| Fixed 160 ms gaps | Stock | 4.198 s | 3.202 s | House 66 stayed visible, but its roof moved about 0.20 s later than stock and its eaves overlapped during the swap. |
| Lane-priority, faster during play | Stock | 4.297 s | 9.881 s | Both damage checks passed. The cold field was much slower. |
| Lane-priority, reverse order | Stock | 7.514 s | 3.464 s | Both damage checks passed. |
| Lane-priority, Low tier | Stock | 8.100 s | 4.449 s | Both measured backings released at about 0.135 s. Retirement p95 was 17.86 vs. 17.91 ms over 662 and 661 frames. Both retained visible wall fade. |
| Wait for the opening field before the distant tail | Stock | 4.332 s | 4.198 s | House 66 roof motion matched stock within a recorded frame. No empty frame or overlapping eaves observed at the later hit. |
| Wait for the opening field, reverse order | Stock | 3.635 s | 3.632 s | All 37 houses validated by 2.87 s after control. Stock reported an uncovered asset fetch during the test. |

The waiting variant gives the opening lanes the first twelve releases and
holds the remaining homes until the opening vote advances. It removed the
observed roof delay in the recorded comparison. Two fast stock pairs were
effectively tied. The Low tier video and frame samples are from Studio on
macOS and serve as an in-engine comparison.

#### Request opening textures before the debris wave

The client requests the shared tank, tree, pickup and map textures early in
Studio. The ordinary mesh carriers and renderer checks still decide when the
loading screen closes. Timing starts from the same Play path in each arm.

| Map and experiment | Stock | Candidate | Observation |
| --- | ---: | ---: | --- |
| Neighborhood, early textures alone (B → A) | 9.099 s | 4.397 s | First and later hits passed. Both caches reached 152,860 KiB. |
| Village, early textures alone (A → B) | 8.413 s | 4.668 s | Three unbacked meshes fetched on the later hit. |
| Village, early textures plus unpaced hybrid (B → A) | 3.631 s | 4.083 s | Both candidate hits passed. The control had unbacked fetches. |
| Village, early textures plus unpaced hybrid (A → B) | 3.685 s | 4.683 s | Both candidate hits passed. The longest backing held for 0.43 s. |
| Neighborhood, early textures plus paced hybrid (A → B) | 5.694 s | 2.983 s | Both hits passed. 2,017 → 342 destruction mesh references at the hull poll. |

In the tracked combination, Village uses two houses per opening lane and
Neighborhood uses three. If a hit promotes an unreleased house, its original
artwork is parented and marked before the hidden rig is promoted. The local
handoff also waits for the server's list of surviving individual meshes.

| Tracked combination | Stock | Candidate | Stock → candidate mesh references at the hull poll |
| --- | ---: | ---: | ---: |
| Village, B → A | 2.865 s | 10.684 s | 802 → 447 |
| Neighborhood, A → B | 3.881 s | 11.535 s | 2,017 → 371 |
| Village, A → B | 3.097 s | 2.953 s | 711 → 397 |
| Neighborhood, Low tier, B → A | 5.082 s | 2.299 s | 2,017 → 232 |

Every arm completed both measured strikes with no uncovered fetch in the
sampled first-draw checks. The Low tier candidate video was too short for a
complete visual comparison. Neighborhood's slow candidate already had its
early texture callbacks at about 1.7 seconds. Its cache contained about
32 MiB less at first control than its faster stock comparison. Promoting
the textures and removing opening mesh references can help individual joins,
but this schedule did not give a repeatable improvement. It remains Studio-only.

#### Separate renderer waits from stalled mesh batches

A stock Neighborhood join reached first control in 6.899 s. The last typed
batch finished 2.984 s after the client asset module started. The renderer
then spent about 3.67 s waiting on the armor and tree atlases. This is a
second renderer request, after the initial download succeeded.

In another arm of that pair, the early texture batch finished in 1.100 s,
but five ordinary typed batches stayed pending. At 60.198 s first control
the content provider reported about 580 queued requests. Its pending batches
started completing at 62.599 s. The first strikes then exposed 25 uncovered
meshes at the monitor's samples and failed the visual gate. This was a
different stall from the earlier packed asset's one missing callback with an
empty queue. A 60-second recovery limit can expose incomplete art in either
case.

Two isolated follow-ups kept the hybrid schedules the same in both arms:

| Experiment | Level | Control | Candidate | Observation |
| --- | --- | ---: | ---: | --- |
| Draw the spawn view behind the opaque loader | Neighborhood | 2.048 s | 2.180 s | The timings were close in this pair. |
| Draw the spawn view behind the opaque loader | Village | 2.682 s | 2.414 s | The candidate failed the damage asset check. |
| Build exact small opening textures from the place's pixels | Neighborhood | 2.515 s | 2.918 s | The candidate passed both hits. |
| Build exact small opening textures and the four ground tiles from the place's pixels | Village | 2.899 s | 2.082 s | The candidate failed the damage asset check and its video was too short. |

The embedded asset experiment added 3,750,656 bytes of exact source pixels
to the server-only place package. It replaces the relevant external texture
downloads with server-generated content. Image creation took up to 0.623 s
for an individual image in the Neighborhood test. The two trials do not
justify carrying those pixels in the place.

#### Finish drawing the field before releasing the first house wave

The field-first trial prepares every collision body before publishing any
damage meshes. When the client sees ordinary field assets settle, the server
releases four nearby houses together. The client checks all four before
starting play. Later houses keep the paced release and a strike can still
promote its house.

| Map and order | Existing paced hybrid | Field first | Four-house wait | Observation |
| --- | ---: | ---: | ---: | --- |
| Neighborhood B → A | 2.454 s | 3.032 s | 0.750 s | Candidate passed both strikes. The control exposed an uncovered fetch. |
| Village A → B | 4.267 s | 3.880 s | 0.766 s | Both arms passed both strikes. |

The added checks currently trade about three quarters of a second for a
separate fetch wave. These trials do not show whether the schedule prevents
the long content-provider stall.

#### Follow draws that are already fetching

Many ordinary arena carriers were already loading before the typed preload
would submit them. In disposable comparisons, the candidate watched those
downloads and submitted a normal preload if they failed or stopped reporting
an active fetch. The original renderer handoff still ran. The Neighborhood
candidate watched some or all of the contents of 175 of 336 carriers. Village
did so for 181 of 237 carriers. These counts do not measure HTTP requests.

| Map | Existing paced hybrid | Observe active fetches | With the four-house check, control → candidate |
| --- | ---: | ---: | ---: |
| Neighborhood | 2.715 s | 1.937 s | 1.965 → 3.353 s |
| Village | 3.950 s | 2.331 s | 1.881 → 3.215 s |

Both faster standalone runs exposed a fetch on visible damage debris. The
combined candidates passed both strikes, with four-house waits of 0.916 and
0.900 s. Both combined controls were faster and exposed uncovered fetches.
These comparisons leave the experiment off the published place.

#### Draw nearby loose pieces before the battlefield opens

The field-first candidate draws temporary copies of the original loose
pieces from the opening lanes after the ordinary field finishes. It removes
the copies before play and repeats the ordinary renderer check. This covers
the refetch that could hide a flying wall piece even while the intact house
backing was still visible.

| Map and order | Stock | Candidate | Observation |
| --- | ---: | ---: | --- |
| Neighborhood, Auto, B → A | 8.038 s | 3.656 s | Both first draws and both damage checks passed. |
| Neighborhood, Low, A → B | 6.183 s | 3.851 s | Both first draws and both damage checks passed. |
| Neighborhood, Auto, B → A, later house 84 | 4.949 s | 3.282 s | Both arms passed through the tracked runner. |
| Neighborhood, Low, A → B, tracked runner | 2.233 s | 3.134 s | Both logged first draws and hits passed. The control video was too short. |
| Village, Auto, A → B | 4.239 s | 4.350 s | The candidate passed. The stock later hit exposed fetching meshes. |

The candidate warmed 305 raw mesh and texture pairs in Neighborhood and
361 in Village. Neighborhood collapse p95 was 17.99 → 17.73 ms in Auto
and 17.47 → 18.04 ms in Low. The nearby wave took 1.33–1.64 s in the
original three trials. The quicker stock join in the tracked Low pair
exposes the cost of waiting for the entire separate wave. Smooth first
frames, download stalls and frame pacing still need verification outside Studio.

The field-first experiment and ordinary asset trace can be repeated with
the disposable local runner:

```sh
BENCH_FIELD_FIRST=1 BENCH_OPENING_TRACE=1 BENCH_HYBRID=1 BENCH_PACED=1 \
  BENCH_EARLY_TEXTURES=1 BENCH_VIDEO=1 BENCH_LATER_HOUSE=66 \
  bun roblox/tools/house-packed-ab.ts Neighborhood <unused-slot> <place.rbxl> <place.rbxl> BA
```

#### Isolate a Scout hull preload stall

One slow Village run was held by two Scout preview batches waiting on the
same textured hull mesh, `rbxassetid://84927875735095`. The asset remained
in `Loading` for 5.229 s after its batch began. Both teams share that
noncolliding hull art. A local comparison built the same 26,914-byte mesh
chunk from the place and kept its uploaded placement, shared armor texture
and physical tank hull. It exercised a playable Scout and checked both
team templates.

| Map and order | Uploaded Scout hull | Local Scout hull | Observation |
| --- | ---: | ---: | --- |
| Village B → A | 4.043 s | 2.849 s | Both first draws passed. Stock exposed a late house fetch. |
| Village A → B | 4.349 s | 2.998 s | Both first draws passed. The same late house fetch appeared in both arms. |
| Neighborhood A → B | 5.066 s | 4.787 s | Both arms passed the first draw and both strikes. |

This experiment changes the delivery of one visual mesh. It remains local
while warm-cache costs are checked. The first recorded Scout views had
matching visible hull paint and tread detail.

#### Stress Test collision cooking

Stress Test still spends about six seconds after first control cooking original
house collision bodies. A fresh Studio process loaded a serialized test roof
from Stress Test with the same native size, mass (34.864807) and five measured
slope ray hits. Its opaque runtime mesh did not draw after reload, while the URI
control did. Saved collision data alone cannot serve as the visual mesh on
the first hit.

Re-cooking an uploaded URI with Hull fidelity did retain both art and
collision data after serialization and cold reload. The first roof's
486 ray hit masks matched the raw path and the worst hit depth difference at
game scale was 0.000431 studs. Its two screenshots were identical.

A follow-up compared twelve Village pieces at rest and tipped. Hit masks
matched across 11,664 rays. Two flat pieces had depth differences of 7.70 and
5.70 studs and one tiny piece needed Box fidelity and differed in mass. The
ordinary shapes are candidates for pre-cooking. Flat, sliver and tiny parts
need the raw path until their behavior can be matched.

A separate hybrid trial uses the exact decoded centers and sizes for 280
Stress Test chunks and 78 Superstress chunks that only shatter. The packed
skins still draw those pieces. Their bounds are used for the hit and debris
effect, and they never become falling physical bodies. Stress Test's first
measured damage delay after the strike dropped from 4.256 to 1.955 s. First
control was 4.583 vs. 4.772 s, and both arms still failed the damage readiness
checks. Superstress reached control at 3.299 vs. 2.552 s and both hits passed
in both arms.

#### Share decompressed pages during body preparation

The two stress maps store mesh bytes as compressed pages. Spawning several
body reads together outside the bulk loader previously decompressed the same
page for each read. The server now keeps the last page for the current group
through that burst and discards it on the deferred cleanup. The mesh bytes,
collision fidelity, render geometry and network asset references stay the same.

| Stock map and order | First control before → after | Body page decodes before → after | Cumulative decoded bytes before → after |
| --- | ---: | ---: | ---: |
| Stress Test B → A | 3.168 → 2.183 s | 889 → 423 | 883.1 → 421.0 MB |
| Stress Test A → B | 3.323 → 2.400 s | 889 → 424 | 883.1 → 421.4 MB |
| Superstress A → B | 2.517 → 2.084 s | 211 → 92 | 172.8 → 81.2 MB |
| Superstress B → A | 2.417 → 2.066 s | 211 → 97 | 172.8 → 83.0 MB |

Both arms completed the two strikes and collapse in all four pairs. The
reverse-order Stress Test candidate recording was too short for visual review.
In the first pair on each map, Stress Test collapse p95 was 18.39 vs. 18.34 ms
over 554 frames per arm. Superstress was 19.34 vs. 18.93 ms over 555 and
554 frames. The decoded bytes are cumulative server work through the recorded
run. They do not measure download size or peak memory.

Village's smoke pair completed in 2.934 vs. 3.231 s with no compressed-page
reads or damage check failures. Roblox confirmed the page reuse fix in
private development place revision 106. The packing experiments remain gated
to Studio.

#### Bundle the Scout's small textured hull

One Village trace stalled two typed preload calls on the same shared Scout
hull (`rbxassetid://84927875735095`) for 5.23 s. Both Scout teams use this
massless, noncolliding piece. The optional `publish-place --local-scout-hull`
build bundles only its 26,914 source bytes, pinned to the tested Tanks export.
The server bakes it once alongside the ordinary model load, preserves the
indexed bounds and armor atlas, and falls back to the uploaded piece if the
bake fails. The packaged place grows by about 23 KB. The publisher checks the
bundled bytes against the original export.

| Studio comparison | First control before → after | First draw and impact |
| --- | ---: | --- |
| Village cold, prototype B → A | 4.043 → 2.849 s | Scout complete |
| Village cold, prototype A → B | 4.349 → 2.998 s | Scout complete |
| Neighborhood cold, prototype A → B | 5.066 → 4.787 s | Scout complete |
| Village cold, packaged B → A | 3.585 → 2.363 s | Scout complete, late house fetches in both arms |
| Village cold, packaged A → B | 2.568 → 4.133 s | Scout complete, stock house footing refetch in the candidate |
| Neighborhood warm, packaged A → B | 4.298 → 3.833 s | Both arms pass |
| Village warm, packaged A → B | 3.170 → 2.918 s | Both arms pass, Scout complete in all 20 first-frame polls |
| Village warm, packaged B → A | 3.116 → 2.483 s | Both arms pass, Scout complete in all 20 first-frame polls |
| Village cold, packaged plus guarded houses, B → A | 3.483 → 2.281 s | Scout complete, candidate has three visible collapse fetches |
| Village cold, packaged plus guarded houses, A → B | 3.465 → 3.488 s | Both arms pass |
| Village cold, packaged plus guarded houses, B → A | 2.848 → 3.171 s | Both arms pass |
| Neighborhood cold, packaged plus guarded houses, A → B | 3.847 → 3.299 s | Both arms pass |

The prototype's first Scout frames matched visually. Its warm Village pair was
2.466 → 2.167 s, with a late house fetch in the candidate. Its warm
Neighborhood pair was 3.566 → 4.034 s and both arms passed. An additional
packaged warm Village run reached the first hull poll in 2.647 s. The probe
could not identify the Scout's textured hull at that poll and stopped before
capturing a rendered frame, leaving that run unpaired. The packaged
comparisons use the optional place build, which has not been published.
Use `BENCH_SCOUT_HULL=1 BENCH_VIDEO=1 bun roblox/tools/house-packed-ab.ts`
with the stock and optional place paths to repeat a fresh-cache pair. Add the
hybrid and field-first flags to include the guarded houses.

#### Keep Village footings covered through the first renderer refetch

Two cold runs on stock houses reproduced the same three footing meshes
re-entering Loading up to 19 ms after the second house strike. The renderer
reported them ready about 117 ms later. This was a Village house 8 stock rig
under `Bodies`, independent of packed art and Scout hull packaging.

The existing handoff works for the stock rig's two or three linked footing
meshes. Reuse it when the first hit reveals the rig. Each client keeps the
intact art while the footing mesh and texture settle for 100 ms, with the
existing two-second server expiry. The hit, debris and collision updates
happen immediately. No new assets or waits enter the opening path.

| Village cold | First control before → after | Stock vs. candidate visual samples | Collapse p95 before → after |
| --- | ---: | --- | ---: |
| A → B | 3.217 → 3.150 s | Both pass, both candidate hits covered | 18.62 → 17.89 ms |
| B → A | 4.148 → 2.948 s | Stock has three uncovered footing fetches, candidate passes | 19.07 → 18.04 ms |
| Packaged A → B | 4.299 → 2.738 s | Stock has three uncovered footing fetches, candidate passes | 18.78 → 18.89 ms |
| Packaged B → A | 3.196 → 2.917 s | Both pass, both candidate hits covered | 18.30 → 17.94 ms |

The candidate's intact art stayed through about 135 ms on the eight recorded
hits. The change only runs after a hit, so the join differences in these
pairs do not measure its impact. Roblox confirmed private development place
revision 107 from the exact tested 10,646,407-byte package, SHA-256
`03cb55ec69d69604e2478e26f8d97512bef7b620b0da6d6e77afc1381e90c316`.
Use `BENCH_STOCK_HOUSES=1` with the two place files to repeat the comparison.

#### Prepare stress house bodies through the existing mesh worker pool

A Studio trial used the existing 48-worker preparation pool for the compact
stress-map house bodies. The current live path can build a house on impact
while other houses repeatedly decompress the same pages. Grouping the
requests saved server decode work after launch and let both test hits reveal
body instances earlier.

| Map and order | Cold first control before → after | First hit's visible instances before → after | Body page decodes before → after |
| --- | ---: | ---: | ---: |
| Stress Test A → B | 2.133 → 2.233 s | 5,739 → 4 ms | 424 → 7 |
| Stress Test B → A | 2.468 → 2.501 s | 5,203 → 3 ms | 423 → 7 |
| Stress Test B → A, distant house first | 2.032 → 2.316 s | 6,021 → 1,354 ms | 424 → 44 |
| Superstress B → A | 1.681 → 2.017 s | 702 → 2 ms | 88 → 3 |
| Superstress A → B | 1.884 → 1.733 s | 451 → 1 ms | 88 → 3 |

These timings measure when visible instances replicate. The locally cooked
meshes have no URI for the fetch status probe. Most recordings were too short
to verify the first damage frame visually. The Stress Test candidate also
shifted a queue peak above 770 requests into the opening hit. Hitting the
distant house first improves substantially and still leaves a visible delay.
The path remains Studio-only.

A second trial started body preparation alongside scenery and limited it
to 32 workers. Stress Test with the distant first strike went from 5,554 to
1,036 ms to expose the damage, with first control at 2.566 → 2.533 s. Its
server ready marker moved from 1.416 to 1.899 s. Superstress went from
70 to 2 ms to expose the first strike, with first control at
2.350 → 2.383 s and its server marker at 1.183 → 1.489 s. Early cooking
moves work into server startup. Both candidate first-draw checks passed.

An offline audit counted raw body pairs whose encodings differ only in their
position origin. The current exporter already shares 68 of the 69 Village
matches after applying its bounds and collision rules. Neighborhood has no
matches among 2,017 chunks. Stress Test has at most 41 matches among 924
chunks, and Superstress has seven among 250. These are candidate template
matches. They do not measure HTTP requests.

#### Draw the existing atlases behind the loading screen

In 16 stock Neighborhood traces with a complete batch and renderer record,
the nine slowest waited 1.117–4.467 s on renderer work after the typed
preload batches ended. All nine had the armor and alpha tree atlases
re-enter Loading. Two native-sized image labels behind the opaque loader
requested those same atlases early. The labels never reported that both were
loaded while the loader was visible. The cold candidate took 0.549 and
1.184 s longer than stock in reversed Neighborhood pairs, and 2.606 s longer
in Village. All first-draw checks passed. The experiment ended after these trials.

#### Start with four stock Neighborhood damage rigs

One trial staged the four nearest lane houses on the server, then released
them behind the loader. It kept the stock art and collision bodies. The
client drew their raw parts before play and the other houses began arriving
after the vote. One fast control reached first control in 2.234 s with 710
opening damage mesh references. The staged candidate had 212 references, all
ready, and reached first control in 3.032 s. Reversed order gave
3.583 → 2.871 s. The four-house gate took 650–667 ms.

The first debug strike landed about 0.2 s after joining, on house 63 outside
the first four. The candidate exposed loading debris in both runs. The
earliest opening band needs more coverage even with fewer references.

Expanding the first wave to twelve houses covers house 63. It starts the
wave once at most three field preload batches remain and the queue falls
below 65. The original renderer and damage readiness checks still run.
Use `BENCH_STOCK_WAVE=1` to compare both variants in the same built place.

| Neighborhood cold | First control before → after | Opening damage mesh references | Collapse p95 before → after |
| --- | ---: | ---: | ---: |
| A → B | 3.749 → 3.470 s | 2,017 → 690 | 18.20 → 17.95 ms |
| B → A | 8.499 → 3.133 s | 2,017 → 659 | 18.02 → 17.93 ms |
| B → A, later house 84 | 3.782 → 3.534 s | 2,017 → 687 | 18.07 → 18.19 ms |
| Low A → B, later house 84 | 4.150 → 3.016 s | 2,017 → 710 | 17.94 → 17.45 ms |

All four pairs passed the first-draw checks and both damage tests. The slower
stock run had 1,718 requests queued when its typed preloads finished and
spent another 5.13 s on two atlas retries. The staged candidates finished
their wave checks in 0.78–1.45 s. The reference counts describe mesh URIs,
and the queue counts come from ContentProvider. HTTP request counts remain
unmeasured. This remains a single-client Studio experiment.

The normal Team launch first opens on Village. Choosing Neighborhood builds
a replacement during `TeamLaunch`. In two real-route trials the client
submitted 199 Village preload entries during that transition. The forced
Neighborhood setup used above starts with the destination already selected.
In a real-route staging probe, an early debug strike on house 71 exposed 51
loading pieces. The default wave chooses lanes 1 and 3, while house 71 is
close to the fifth Red lane. That exposure needs addressing before release.

Skipping the detached Village build before it reaches clients exercised the
same existing `TeamLaunch` path. Both candidates skipped Village. One pair
went from 4.182 to 2.183 s and exposed damage fetches on the early strike.
The reverse order went from 4.781 to 5.933 s and passed both strikes. The
candidate stays in Studio while testing the skip alongside damage readiness.

#### Combine the real Team switch with a guarded first wave

`BENCH_TEAM_LAUNCH=1 BENCH_STOCK_WAVE=1` selects Neighborhood from the
normal initial Village ballot. The candidate skips the detached Village
arena when the sole alternate vote arrives before the startup cutoff.
Its first twelve houses cover all team spawn lanes, including house 71.

| Team cold comparison | First control before → after | Warmup CPU slice peak | Result |
| --- | ---: | ---: | --- |
| Auto B → A, house 71 first | 4.064 → 3.751 s | 7.417 ms | Both pass |
| Low A → B | 3.967 → 3.465 s | 7.561 ms | Both pass |
| Sliced Low B → A, house 71 first | 4.030 → 3.333 s | 2.511 ms | Both pass |
| Sliced Auto A → B, house 71 first | 2.864 → 4.332 s | 2.517 ms | Stock exposed loading debris. The candidate's later collapse lacked an impact sample. |
| Tracked sliced Low A → B, house 71 first | 3.881 → 2.981 s | 2.514 ms | Both pass |
| Sliced Low B → A, house 66 at 2.5 s | 4.380 → 2.914 s | 2.513 ms | Both pass, including the candidate's lethal second strike |
| Sliced Auto A → B, house 84 later | 4.548 → 3.131 s | 2.510 ms | Both pass |

The client now also samples debris and ruins when a lethal debug strike
replaces a house before the standing bodies replicate. First-draw and
damage timing remain separate. These are single-client Studio results.
Timed voting and concurrent arrivals still need coverage.

#### Check packed skins through the final Team collapse

The exact hybrid wave reduced the opening damage mesh references from
2,017 to 344 in two cold Neighborhood pairs. First control went from
4.414 to 3.519 s in Auto and 4.115 to 4.066 s in Low. First draws and the
initial strikes passed. After the final collapse, both candidates showed the
same four already drawn house 71 skins loading in `Arena.Cover.Ruins`.
Reparenting the surviving skins is a possible trigger. The probe did not
sample frequently enough to determine when those fetches resumed.

One candidate also reached the release checkpoint after an immediate lethal
hit removed house 66, so an intact-house count could no longer account for its
three skins. The visible-fetch failures keep this package in Studio.

A follow-up compared two otherwise identical hybrid builds with a
per-frame URI probe. The original four skins began a second fetch in the
same frame they moved to `Ruins` at final collapse, then returned to Success
116 ms later. Moving the candidate skins to their final parent during the
guarded first reveal prevented that collapse-time event. The same four
still re-entered Loading for 117 ms during the latter part of the opening
wave, when their parent was already stable. Both cases can escape a probe
that only looks 200 ms after collapse.

#### Exercise the reserved Solo arrival

`BENCH_SOLO_ARRIVAL=1 BENCH_STOCK_WAVE=1` supplies the normal, validated
Neighborhood transfer plan to two disposable places. The HUD and server
still exchange the real arrival, preparing and round-matched ready messages.
First control requires a live owned hull, a dressed arena, no loading or
pause screen and the correct Solo round. The clock starts in the destination
client. Matchmaking and teleport time are outside this measurement.

| Reserved Solo cold comparison | First control before → after | Collapse frame p95 before → after | Damage |
| --- | ---: | ---: | --- |
| Low A → B, house 71 first, 66 at 2.5 s | 6.417 → 2.749 s | 17.61 → 17.92 ms | Both pass, with a lethal second strike on B |
| Low B → A, house 63 first, 84 later | 3.900 → 2.550 s | 17.57 → 17.48 ms | Both pass, with a lethal opening strike |
| Auto A → B, house 63 first, 84 later | 6.699 → 4.100 s | 17.76 → 17.86 ms | Both pass, with two lethal strikes apiece |

All six first draws passed. At the first hull poll the candidates had
654–709 replicated damage mesh references, down from 2,017. The largest
warmup CPU slice was 2.512 ms. HTTP and download measurements require
separate evidence.
The scripted test disables autonomous bot attacks. It keeps the candidate
in Studio pending coverage of live bots and damage outside the opening wave.

Forcing two early strikes outside the twelve-house wave exposed 49 loading
pieces on house 85 and one on house 78. House 85 cleared the last pending
piece 234 ms after the strike. First control in that pair went from
3.084 to 3.933 s. A full 37-house wave prevented the missing assets but
changed 3.066 to 3.482 s in one cold pair. The full wave warmed 2,017 copies
in 27.9 ms of CPU time, with a largest batch of 2.51 ms. Both variants are
Studio experiments.

#### Observe stock arena downloads already in progress

The candidate used typed preloads for unrequested field assets and watched
active renderer fetches. It submitted 105 of 336 carriers in one run, and
112 of 336 in the reverse run. The cold joins were 2.519 → 3.432 s and
4.149 → 3.555 s. Both pairs passed the first draws and damage checks. The
change reduces preload submissions and the join timings are mixed.

#### Share in-flight Garage preview requests

The three pairs of team previews share four identical mesh and texture
pairs per vehicle. Full-preview matching found zero identical batches.
Matching individual carriers removed 12 of 48 typed preload entries.
The scratch setup saved 0.933 s in Neighborhood and 1.797 s in Village.

| Exact packaged comparison | First control before → after |
| --- | ---: |
| Neighborhood cold, Low A → B | 3.665 → 4.049 s |
| Neighborhood cold, Auto B → A | 3.666 → 4.949 s |
| Village cold, Auto A → B | 3.532 → 2.815 s |
| Neighborhood warm, Auto B → A | 3.981 → 3.990 s |
| Neighborhood cold, Low B → A | 3.567 → 4.500 s |

All runs passed the field's first-draw and damage checks. In the slower
Auto Neighborhood candidate, an ordinary arena batch finished at 4.786 s,
after its last Garage batch at 2.753 s. The viewport inserted the preview
250 ms earlier in that Neighborhood pair and 901 ms later in Village.

The experiment stays on the `codex/roblox-garage-preload-experiment` branch
at `2bad0b16`. Review found readiness gaps after an exhausted shared fetch
and after launch cancellation. The 351-test suite covered filtered retries
and follower waits. Per-launch preview ownership and shared failure handling
need additional coverage.

#### Include three small server-side model templates

A validated optional package included the existing Tanks, Pickups and Timber
templates in ServerStorage. The 78 mesh templates added 220,444 bytes to the
place. Clients still use the same mesh references. The first control times
were 3.781 → 3.665 s in Neighborhood and 3.186 → 2.834 s and
2.880 → 2.917 s in Village. The Neighborhood control reproduced a stock
damage fetch. All three candidates passed.

The first Village Garage viewport measurement went from 1.181 to 1.098 s.
Both arms rendered eight tank mesh parts across its first twelve samples.
The result supports a small change in preview timing. The package stays in
Studio while comparing the overall join path.

#### Bundle the opening armor atlas

The same 256 × 256 atlas was a recurring source of first-frame renderer
waits. The exporter retains its exact pixels in the place. The server
prepares the atlas alongside the opening jobs and caches the result.
A matching CDN upload is available if local image creation fails.

| Studio comparison | First control before → after |
| --- | ---: |
| Neighborhood cold, Auto A → B | 4.116 → 3.905 s |
| Village cold, Auto B → A | 3.251 → 2.864 s |
| Neighborhood cold, Low B → A | 7.099 → 3.687 s |
| Neighborhood warm, Auto B → A | 4.149 → 3.805 s |
| Neighborhood cold, packaged B → A | 5.019 → 3.529 s |
| Village cold, packaged A → B | 3.601 → 3.550 s |

All six pairs passed the first-draw and damage checks. Each candidate had
three armor-textured pieces throughout the first 20 samples. The recorded
opening Village frames showed the same armor colors, silhouette and terrain.
Local image creation took 27–34 ms in the first two pairs. A two-atlas trial
also included the alpha trees, with cold Neighborhood results of
4.167 → 3.663 s and 3.683 → 3.704 s. Collapse p95 for the single-atlas place
was 17.97 → 17.78 ms in Neighborhood and 18.00 → 18.28 ms in Village. The
validated package is 10,732,391 bytes, SHA-256
`0b2d1f7c7b67540678a8355a33a6f9a58f973b10a72eaca5f84b9cbc6c4f4c69`.
The exporter rebuilt the same image index and exact pixels. Roblox confirmed
the tested package in private development place revision 108.

#### Add the alpha tree atlas after revision 108

The next candidate retained exact armor and bundled the alpha tree pixels.
The 10,773,293-byte place added 40,902 bytes to revision 108. Under ordinary
Neighborhood testing, cold first control went from 3.115 to 2.881 s in Auto
and from 3.116 to 3.182 s in Low. The reserved Solo pair went from 3.484 to
3.066 s. All six arms passed the scripted damage checks. Paired Team first
frames showed the same tree silhouettes and shadows. In the Solo control
the tree texture was the last identified renderer fetch. The two other
normally pending images in those traces were the opaque tree atlas and the
pickup atlas.

#### Bundle the remaining two opening atlases

The next package retains the original four shared atlases, including the
opaque trees and pickups. The embedded image bytes match the exporter hash
of each original image. Its first two cold pairs kept the stock house
schedule and passed the first-draw and damage checks.

| Comparison | First control before → after | Collapse frame p95 before → after |
| --- | ---: | ---: |
| Reserved Neighborhood Solo, Auto A → B | 3.532 → 2.749 s | 18.52 → 18.45 ms |
| Village Team, Auto B → A | 3.132 → 2.448 s | 18.83 → 18.34 ms |
| Reserved Neighborhood Solo, warm Auto B → A | 3.701 → 2.883 s | 19.19 → 18.89 ms |

The reversed Low reserved Solo pair went from 3.450 to 2.432 s, with a
clean tank draw. Only 35 houses had replicated their damage art in the
candidate's first hull poll, and 1,283 mesh references were still loading.
The forced immediate hit on house 85 exposed 49 pending pieces for up to
751 ms. Faster field readiness had uncovered the existing gap in stock
damage readiness. This result holds the package in Studio.

The three added atlases were absent from the candidate's pending opening
renderer requests. The validated prototype place is 10,853,225 bytes,
120,834 bytes larger than revision 108. It has SHA-256
`fc6e5fa116d15d14929f19d1bc85b776e8fb14c94c787b7c04b7816962105ce6`.
The release exporter regenerated the exact atlas index values and all
359,168 image bytes.

#### Keep the stock release schedule and require all damage art

`BENCH_SOLO_ARRIVAL=1 BENCH_ALL_DAMAGE_READY=1` marks each house only
after its stock `Bodies` folder exists. The candidate waits for that complete
inventory and all asset IDs before first control. It creates temporary draw
copies only for assets that are still pending and slices that work. The
probe rejects incomplete waits, missing houses and any pending mesh at the
hull poll.

| Reserved Neighborhood Solo comparison | First control before → after | Damage |
| --- | ---: | --- |
| Revision 108 vs. four atlases and full check, Low B → A | 3.218 → 3.133 s | Both early strikes pass |
| Four atlases vs. same atlases and full check, Auto A → B | 2.684 → 3.399 s | Both early strikes pass |
| Revision 108 vs. four atlases and overlapping full check, Low A → B | 3.200 → 3.651 s | Both early strikes pass |
| Four atlases and overlapping check, add early server body preparation, Low B → A | 3.233 → 3.766 s | Both early strikes pass |
| Four atlases and overlapping check, overlap only the server download, Low B → A | 4.267 → 3.584 s | Both early strikes pass |

Every candidate had all 2,017 damage mesh references ready at first control.
In the first two candidates the check created 912 and zero warmup copies.
The second still took 119 ms for readiness checks. Earlier preparation of
the whole body group held the safe damage result but took longer in the
first matched pair. These checks are Studio-only.

#### Bundle the Neighborhood solar-panel texture

In one checked run, the solar-panel texture alone held the last two
arena batches until 2.973 s. It supplies 30 intact meshes and 44 damage
meshes. A candidate embedded its exact original 128 × 128 RGB pixels,
adding 8,639 bytes to the four-atlas prototype place.

With both arms using early server body preparation and full damage
readiness, first control went from 4.350 to 3.852 s. Collapse frame p95
went from 18.48 to 18.34 ms. Both first draws and scripted damage checks
passed. The panel on house 63 reported opaque content in the candidate
and the matching uploaded texture in the control. The full readiness
check recorded 2,017 distinct external damage assets in the candidate,
down from 2,018, and all 2,017 damage mesh references present in both.

In a separate Low pair the five-atlas package with the tracked full check
took 6.834 s against revision 108's 2.514 s. The candidate hit the test's
four-second damage readiness limit after creating 1,731 warmup copies.
Both scripted strikes passed, and the candidate had all damage meshes by
the hull poll. The incomplete readiness check still rejected the run.

The five atlases with earlier server download and an overlapping full
check passed both strikes in a separate Low pair. It took 4.517 s to
first control, compared with 3.499 s for revision 108. The opening still
warmed 1,692 temporary copies. The texture and server download results
remain unpublished.

With the same five atlases and full guard in both arms, leaving active
requests to finish reduced warmup copies from 1,528 to 25. Total CPU
work on those copies went from 22.021 to 0.479 ms, and first control went
from 5.067 to 3.900 s in the first cold Low pair. Both immediate strikes
passed. The candidate still waited for all 2,017 external damage assets.

A reversed matched Auto pair went from 4.564 to 4.782 s. The candidate
created zero warmup copies, down from 931. Against revision 108 in a
separate cold Low pair, the lighter guard and five atlases went from
4.850 to 3.284 s, again without temporary copies. Both pairs passed their
first-draw and immediate damage checks. Earlier server download alone
with revision 108 changed 3.667 to 3.833 s in Low and 3.818 to 3.750 s
in Auto. All four arms in those last two pairs used the current stock
client path and passed.

#### Verify a locally baked packed skin

The Neighborhood house 85 skin `HouseSkins_Neighborhood_05.c8` round-tripped
through EditableMesh and opaque content with all 2,255 vertices and all
positive weights on its four weighted bones. A side-by-side Studio view
showed both the original and baked skinned meshes moving the selected wall
section. The editable import took 285–302 ms in two probes, and baking and
creating the result took another 33–34 ms for this single skin. The source
model fetch took 215–1,250 ms. This verifies deformation of one skin.
Replication throughput, cold startup and collapse visibility still need
separate comparisons. [Roblox EditableMesh reference](https://create.roblox.com/docs/reference/engine/classes/EditableMesh).

The actual Team collapse comparison then baked the four house 71 skins
that previously re-entered Loading. The original skins requested their
URIs again when they moved from `Bodies` to `Ruins`, then returned to
Success 99 ms later. The candidate skins kept opaque content through
that same reparent, and the recorded collapse showed the original roof
and wall motion. Cooking four skins sequentially changed cold first
control from 3.633 to 4.918 s. This verifies the collapse in that run
while leaving the candidate unsuitable for release on startup timing.

Concurrent baking still changed 3.282 to 4.700 s in the reverse pair.
The stable-parent alternative was faster at 3.331 versus 3.683 s, but
the same four skins re-entered Loading with the house in frame. Local
content fixes the tested transition, while the URI import cost still
outweighs the join saving.

The next house 71 trial built the four skins directly from the exported
geometry and bind poses, avoiding editable imports from the CDN. Both
Team arms built the default arena before the Neighborhood vote. First
control changed from 4.899 to 4.432 seconds in one cold Low pair. The
four meshes and 30 bone bindings were present at first control, on the
first visible damage frame and after reparenting into `Ruins`. Three
control skins were Loading at reparenting and were successful at the
next sample 132 ms later. The local skins reported actual opaque content
in all three samples. Footage showed both roof and wall collapses. Collapse
frame p95 was 17.45 ms before and 17.71 ms after. This validates one
house on one Studio client. A prior timing pair used different arena
startup paths and cannot establish startup savings. Both versions remain
test-only.

Extending the direct cook to houses 71 and 84 exposed a binding failure.
All seven cooks succeeded, but some of their parts still used the uploaded
URI on the client. The follow-up held each group's cooked meshes through
binding and logged the applied source. Both cold Low Team pairs verified
all seven opaque meshes, 58 bone bindings and both early damage paths.

| Two-house direct cook | First control before → after | Collapse frame p95 before → after |
| --- | ---: | ---: |
| Cold Low A → B | 3.580 → 3.287 s | 17.51 → 17.48 ms |
| Cold Low B → A | 4.033 → 3.432 s | 17.94 → 17.61 ms |

Both arms built Village before switching to Neighborhood. The first
control sample reported a visible fetch during gameplay, while both
candidate runs passed. House 84 footage showed the tiled roof, solar
panel and individual wall motion after impact. These captures do not
align the random collapse poses. The full candidate package adds 353,199
bytes to the Team control. It stays test-only while single-client
captures are extended to fixed poses and late joins.

A fixed-camera pose exposed a bind-axis error on house 84's main skin.
The uploaded mesh had a 180° Y rotation in all 18 bind frames. The first
direct cook used identity rotations. Vertex and face counts, pivots and
weights matched, while the deformed roof and walls differed in 9.04%
of inspected pixels by more than 12 RGB levels. Applying the imported
rotation reduced that count to zero in a matched pose. The repeated
uploaded frame also had zero. A separate corrected run passed bind
readback but recorded only the backdrop in both opaque captures.
In a follow-up with separate display positions, both the copied mesh
and the cooked source rendered when the cooked source stayed alive.
When the test destroyed the cooked source before replication, the copy
showed zero foreground pixels at rest and in motion despite passing
bind readback. The same result reproduced with the comparison order
reversed. This made pixel visibility a required gate alongside mesh
and bone metadata.

With the correction, two cold Low Team pairs moved from 4.665 to 3.399
seconds and from 3.098 to 3.299 seconds. Both candidates passed their
seven-skin and damage checks. A cold Auto candidate went from 4.399 to
4.981 seconds and showed two still-fetching original debris pieces
from outside its ready set. The corrected prototype and data builder
remain in the experiment branch.

[Reproducible two-house experiment](https://github.com/vladf1/sloppy-tanks/tree/codex/roblox-direct-house-skin-experiment)

#### Gate the first reserved Neighborhood Solo arrival

The scoped prototype combines the five embedded atlases with the passive
damage readiness check. The server derives the expected 2,021 pieces
from the stock damage indices. The client verifies the matching Solo
round, observes existing downloads while the normal field loads, and
rechecks required visible and damage assets before acknowledging. An
unresolved wait offers public rejoin without enabling the Solo round.

| Overlapping readiness comparison | First control before → after | Result |
| --- | ---: | --- |
| Neighborhood Low A → B | 60.181 → 3.533 s | Control exhausted an ordinary content wait. Candidate passed. |
| Neighborhood Auto B → A | 5.583 → 3.851 s | Both pass |
| Neighborhood warm Auto A → B | 3.118 → 2.849 s | Both pass |

The 60.181-second control stalled on `rbxassetid://129601896411030`, the
intact exterior of house 82, after the provider queue reached zero.
The same control took 9.04 s to load the server's body model. The
candidate did not reproduce those stalls. This pair measures an outlier
and does not attribute the full difference to the prototype.

The scope test used the real Team map switch. It passed first-draw and
damage checks without entering the Solo guard. A fault probe deliberately
made the expected count one too high. It reached recovery, displayed
REJOIN, and kept the reserved match loading with no owner hull. Earlier
sequential guard pairs were mixed at 3.733 → 4.400 s in Low and
5.950 → 5.350 s in Auto. A follow-up aligned the guard with the existing
late renderer allowance and added a final current-field scan.

The final package passed first draws and early strikes in all four
paired runs. The deliberately missing-part test again showed recovery
without deploying. These are first-control times measured in isolated
macOS Studio sessions after entering the Solo destination.

| Final scoped package against revision 108 | First control before → after |
| --- | ---: |
| Cold Auto A → B | 5.849 → 4.383 s |
| Cold Low B → A | 3.699 → 4.150 s |
| Cold Low A → B | 6.334 → 3.800 s |
| Warm Auto A → B | 3.666 → 3.534 s |

The late recovery case is covered by the Luau tests. They also check
cancellation, failed-art retry and the final renderer scan. The exporter
reproduced the 408,320 embedded image bytes and all index values. The
validated place is 10,865,127 bytes, SHA-256
`e46294f7355a05a3f38b02b1abe29534a68a259a8be684b76c356d4ebf502455`.
Roblox confirmed that exact package as private development place
revision 109.

## Follow-up on the 60-second exterior stall

A test-only build bundled the exact intact exterior of Neighborhood
house 82. It removed that one mesh URI from the client opening inventory,
preserved the visible walls and roof in fixed-camera captures, and passed
both damage checks. Candidate and revision 109 reached first control at
6.433 vs 7.234 and 3.600 vs 6.465 seconds in two cold Low pairs. The
validated candidate was slower in both cold Auto pairs, 4.582 vs 3.917
and 7.384 vs 3.548 seconds, and in the warm Auto pair, 3.617 vs 3.401
seconds. A fault probe forced the cook to fail and verified fallback to
the uploaded mesh before control. These timings cover entire Studio joins.
They do not isolate the cost of the substituted mesh from all other
requests. The candidate remains test-only.

The revision 109 control paired with the forced-failure probe reached
ordinary field readiness at 3.198 seconds, with an empty provider queue,
then reached control at 21.200 seconds. That run had already finished the
ordinary preload batches. The probe's candidate used the original CDN
exterior and reached control at 4.783 seconds. The slow control therefore
shows a separate delay after field readiness, with its exact cause still
unidentified.

[Prototype and paired results](https://github.com/vladf1/sloppy-tanks/tree/codex/roblox-house82-opening-experiment)

## Overlapping the Neighborhood body model download

Both arms loaded the same revision 109 package. An Edit-mode fixture
started the server's `Bodies_Neighborhood` model download ahead of the
ordinary scenery work in B. It left dressing, replication and the full
damage readiness scan in their existing paths.

| Reserved Neighborhood Solo | First control before → after | Candidate delta |
| --- | ---: | ---: |
| Cold Low A → B | 3.567 → 4.716 s | +1.149 s |
| Cold Auto B → A | 5.734 → 5.983 s | +0.249 s |
| Cold Low B → A | 7.268 → 3.800 s | −3.468 s |

All pairs passed the first-draw and early damage checks. In the first
pair the last breakable piece reached the client 0.169 seconds earlier
in B, but the client took another 2.518 seconds to finish its damage
checks, against 1.202 seconds in A. The slow control in the last pair
waited for the server download and then for many client meshes. This
prototype remains test-only.

Bundling the exact uploaded body templates eliminated that server
download entirely. The build checked all 2,017 templates against the
current mesh index. Cold Low changed from 3.682 to 3.600 seconds and
cold Auto from 4.465 to 5.183 seconds with clean first draws and early
hits. The place grew from 10,865,127 to 22,089,138 bytes. The client
still requested the same external meshes. That package remains
test-only.

For a cold join trace, set `BENCH_SOLO_ARRIVAL=1 BENCH_OPENING_TRACE=1`
and run `bun roblox/tools/house-packed-ab.ts Neighborhood <slot> <A.rbxl> <B.rbxl>`.
Use `--check <place.rbxl>` with the same flags to verify the injection
against its packaged code without opening Studio. The trace records
replicated damage counts and samples pending IDs from the existing asset
scan. It measures the Roblox Studio destination join and excludes
matchmaking and teleport.

The same revision 109 package in both arms produced 4.050 and 4.399
seconds in one fresh-cache Auto pair, 3.950 and 4.250 seconds in a second,
and 4.866 and 6.032 seconds in a Low pair. All six runs passed both
damage checks. The 0.300–1.166 second spread gives a direct measure
of Studio variability even with identical place bytes.

Checking source-grid geometry for additional shared Neighborhood body
templates found 34 translated matches and two more with a 180° rotation
out of 2,017 meshes. This comparison preserved materials, corner
attributes, winding and repeated faces. The matches represent about 1.8%
of mesh references, and none remained bit-identical after recentering
the exported GLB positions. These figures are an inventory, with no
runtime change.

## Full hybrid Neighborhood readiness

The full hybrid test replaced the stock 2,017 distinct damage mesh
references with 936 original parts and 125 skinned meshes carrying
1,085 joint bindings. All 1,061 mesh IDs passed the readiness scan before
control. Both shots targeted houses that had exposed unready art in a
previous limited opening wave.

| Reserved Neighborhood Solo, cold Low | First control before → after | Result |
| --- | ---: | --- |
| All hybrid skins preloaded | 4.750 → 3.967 s | Both early hits passed. Two packed skins re-entered Loading during collapse. |
| Hybrid with stable packed mesh parents | 4.567 → 4.850 s | All 125 skins kept their parent. Three visible skins still re-entered Loading. |

These counts cover references in the damage readiness scan. The runs
did not record HTTP traffic. Both hybrid variants remain test-only.

The next test kept full-map readiness and cooked the five skins of the
two previously failing houses locally, with the corrected bind rotation.
Both arms used the same place file. The candidate reached control with
1,056 successful URI references and five verified opaque skins. All 56
target joint bindings were present. The first hits and both collapses
passed the scripted checks, and the captured houses showed their roof
and wall pieces through collapse.

| Full hybrid with the five local skins | First control before → after | Collapse frame p95 before → after |
| --- | ---: | ---: |
| Cold Low A → B | 6.333 → 5.583 s | 18.67 → 18.44 ms |
| Cold Auto B → A | 3.631 → 2.950 s | 18.55 → 18.41 ms |

This covers the two controlled hits and their collapse. The other
35 houses still use uploaded skins, and late-client delivery of the
local skins needs separate verification. The package remains test-only.

The next variant cached each cooked mesh as the template itself. It
retained the original skeleton and avoided the copy whose cooked
source could be destroyed before replication. Both arms verified the
16 moving collider IDs and sizes from the two houses. The candidate
used five local mesh templates, with no duplicate visual carriers in
the verified damage inventory. Both selected houses drew their
roof and wall pieces through collapse.

| Full hybrid using the actual cooked templates | First control before → after | Collapse frame p95 before → after |
| --- | ---: | ---: |
| Cold Low A → B | 5.350 → 4.018 s | 18.56 → 18.90 ms |
| Cold Auto B → A | 6.333 → 3.399 s | 18.37 → 18.44 ms |
| Cold Low B → A, 24 s settling | 7.699 → 3.283 s | 17.59 → 17.94 ms |

All three pairs passed the scripted first-draw and damage checks. The
camera schedule was the same within each pair. The longer capture
included one 69.56 ms collapse frame in A and one 67.26 ms frame in B.
During retirement, frame p95 was 17.94 and 17.87 ms respectively.
Settled graphics mesh memory was 39.56 and 39.21 MiB. These whole-join
times include the full hybrid path. This variant remains test-only.

In a separate sweep of the other 35 houses, 114 of 120 uploaded skins
reported Loading at least once while their art was shown without a
backing model. The retained samples recorded 47 affected skins while
their own house was the camera target. The per-skin detail limit
capped some additional events. These figures describe fetch status
and camera position. Pixel visibility needs the corresponding footage.

That sweep also had a 9.933-second cold join. The only remaining
damage request in the final six seconds belonged to the original
upright wall of house 94, `Bodies_Neighborhood.c1706`
(`rbxassetid://71377190551487`). Its exact source chunk is 32,703
bytes. This wait occurred before the sweep and involved an original
body mesh, outside the 125 packed skins.

Cooking that wall alone with Roblox's Hull collision mode changed 120
of 294 ray results. The next prototype kept the original Default
collision mode. Its 294-ray comparison matched all hit classifications
and had a maximum hit distance difference of 0.00075 studs. The wall
also released and moved after an adjacent support was hit. In a fresh
Low pair, control took 6.049 seconds with the stock wall and 7.033
seconds with the cooked wall. Both arms passed their first draw and
scripted damage checks. The prototype remains test-only.

## Cooking all 125 Neighborhood skins

The full local package retains 125 cooked templates, their 1,085
joint bindings and 936 original mesh references. The initial prototype
grew the place from 10,890,774 to 17,611,307 bytes. The batched package
weighs 17,611,686 bytes. Both arms used the same larger place in each
Studio pair. The measurements begin in the destination client.

The original two-worker cook missed the assembly budget. Batching
face creation and per-corner attributes preserved all 356,698 faces
and reduced those API calls from 1,143,839 to 4,737 in the offline
comparison. The two-worker Studio run still fell back at 2.001
seconds with 2,021 stock parts. In a separate eight-second diagnostic,
the packed assembly took 5.340 seconds and reached control at 7.433
seconds. The renderer still reported a fetch at handoff. Content
conversion and MeshPart creation accounted for most measured cook
time, with waits that can overlap across workers.

Six workers completed assembly within the normal two-second allowance
in three Studio launches. The first candidate reached control at
4.982 seconds. The paired results follow.

| Full local package with six workers | First control before → after | Packed assembly |
| --- | ---: | ---: |
| Cold Low A → B | 4.050 → 4.151 s | 1.710 s |
| Cold Auto B → A | 6.030 → 4.268 s | 1.863 s |
| Cold Low B → A | 12.516 → 5.766 s | 1.834 s |

All three pairs passed the first draw and the two scripted hits. Client
frame p95 during the damage wait was within 19 ms in all six arms.
The raw server heartbeat observer recorded gaps of 437.8 and 439.7 ms
around the first two paired startup cooks. The first reported interval
may span time before the observer subscribed. The final pair's largest
server gap inside the cook was 181.33 ms. Its stock arm waited on the
house 66 mesh `rbxassetid://100373024748568` for over four seconds after
the other damage requests cleared. The same upright wall mesh is still
in the packed inventory. Collapse frame p95 was 18.66 ms in the stock
arm and 18.39 ms in the packed arm.

A separate Low cold launch reached control at 3.982 seconds after
1.802 seconds of packed assembly. Four additional houses (73, 79, 94
and 98) passed the scripted reveal and collapse checks with 16 local
skins and 36 moving original colliders. Reviewed footage samples showed
the selected roofs and wall sections during the camera passes. The
four-house probe retained 125 templates and 1,085 joints throughout its
608 sampled frames.

The follow-up Low cold launch took 5.732 seconds, including 1.626
seconds of packed assembly. After the two opening houses, it swept
the other 35 houses for 94.7 seconds. The sweep verified 120 additional
local skins and 324 moving original colliders across 5,295 sampled
frames, with no missing inventory, damage or motion checks. It used
scripted state checks for coverage across the 35 houses.

The server's first raw heartbeat in that run was 348.66 ms. Only 21.31
ms had elapsed since the observer subscribed. A later heartbeat gap
inside the cook measured 268.61 ms. Client loading p95 was within 19 ms
and the longest observed in-window gap was 46.34 ms. Repeat starts and
the larger place's live server startup cost still need qualification.

[Source for the test-only Neighborhood kit](https://github.com/vladf1/sloppy-tanks/tree/codex/roblox-neighborhood-opaque-skins/roblox/tools/experiments/opaque125-kit)

### Starting the mesh cook during shard downloads

Both arms used six workers and the same exact skin payloads. The
candidate submitted jobs from validated local metadata while the three
shards downloaded. It still checked every uploaded mesh's name, rig
and bounds before installing any skin. The client's expected part count
followed the server's assembly decision.

In the first Low cold pair, the first worker started 806 ms earlier
with overlap. The last shard was ready about 110 ms earlier, and control
went from 5.483 to 4.598 seconds. The assembly window began after the
original body download, so it took 1.695 seconds with overlap and zero
seconds in the control where cooking had already finished. The candidate
observer recorded a 350.34 ms interior server gap. The observers began
when the first cook started in each arm, so their windows differ.

A second Low cold pair reversed the order and went from 6.650 to 4.616
seconds. Both pairs passed the first draw and damage checks. More of
the time difference was outside mesh assembly than inside it.

Two later pairs measured both arms from the first validated shard plan.
Early cooking changed first control from 5.200 to 5.233 seconds on Low
and from 5.449 to 5.250 seconds on Auto. The last skin was ready 128 ms
and 86 ms earlier, respectively. The Low control had two server gaps
of 378 and 260 ms before any jobs completed, around the same period of
asset imports as the candidate's 332 and 174 ms gaps. Both Low clients
had zero frame gaps over 50 ms during the damage wait.

A separate forced stale import caused the complete stock path to run.
The server announced 2,021 parts, the client verified all 2,021 and first
control arrived at 6.516 seconds. The two scripted hits passed. The
overlap prototype remains test-only.

### Replicating the existing body meshes while skins cook

Both arms used the same package, six early cook workers and strict
first-draw gate. The staged arm attached the existing hidden body
parts to the arena one house at a time during cooking. Each house adopted
the same folder and parts at commit. The test reused all 936 original
parts in each staged arm and checked for duplicate chunks and visible
or queryable bodies before control.

| Exact packed map with body staging | First control before → after |
| --- | ---: |
| Cold Low A → B | 8.067 → 6.894 s |
| Cold Low B → A | 4.767 → 3.330 s |
| Cold Auto A → B | 5.133 → 4.785 s |

All six runs passed the first draw and the two scripted hits. The largest
staging turn in each candidate was 0.738, 6.115 and 5.789 ms respectively.
A separate stale-import test reused all 936 staged parts and filled in
the remaining stock pieces. Both sides verified the 2,021-part fallback
before control at 4.012 seconds, and the scripted hits passed. The pairs
isolate staging within the exact packed prototype. The full shipped path
and live server startup still need direct comparison.

The follow-up Low sweep reached control at 3.249 seconds. It passed the
two immediate damage checks and the other 35 houses, including all 120
additional skins and 324 original moving colliders, over 5,290 sampled
frames. The first staging turn took 6.006 ms. Instrumentation attributed
5.535 ms to loading the house destruction metadata, 0.306 ms to assembling
the parts and 0.149 ms to publishing the folder. The 936 staged parts
were reused. The largest in-window client gap was 44.83 ms during loading.

A separate Auto launch reached control at 3.415 seconds and verified
16 skins and 36 moving original colliders in the four-house camera pass.
Reviewed footage samples showed the walls and roofs through collapse.

A passive Auto pair used the compact package in both arms and sampled
the same 25 original meshes. Early staging brought each selected part
to the client 1.134 seconds earlier at the paired median, with first
observed success 0.336 seconds earlier. In the staged arm the sampled
parts first reported Loading within 3 ms of observation. The pair went
from 5.516 to 4.634 seconds to control. The observer performed 75 status
reads in each arm and measured about 1.16 ms of cumulative work.

Allowing up to two houses per server turn reduced the full staging
interval from about 0.59 to 0.29 seconds. All four runs adopted the
same 936 originals. First control took 5.316 → 6.577 seconds on Auto
and 5.745 → 6.066 seconds on Low. The faster staging schedule stayed
test-only after both whole-join timings moved in the wrong direction.

Alternating between lower and higher cover IDs kept one house per
turn and the same final assembly order. In two Auto pairs, first
success for the seven sampled meshes on houses 94 and above moved
1.336 and 0.611 seconds earlier at the paired median. Across all 25
sampled meshes, first success was 0.283 and 0.306 seconds later. First
control changed from 6.145 to 6.047 and from 3.867 to 4.516 seconds.
Both orders verified the same 936 originals and the same damage gate.

### Comparison against the published revision

The stock arm used the exact 10,865,127-byte file deployed as private
development revision 109. The staged arm used the 17,611,686-byte test
place. Timings start at local Play after each file opens. The first Low
pair went from 7.583 to 3.549 seconds, with both checks passing. A short
local build overlapped the stock startup and could have influenced it.

The clean Low reverse pair went from 5.099 to 3.516 seconds. Both first
draws and immediate damage checks passed. Collapse frame p95 went from
18.70 to 18.11 ms. Settled graphics mesh memory went from 40.43 to
39.07 MiB. Settled Studio process RSS went from 4,239,344 to 4,432,448
KiB. That process includes the editor, client and server, so this pair
does not isolate client memory or measure a phone.

### Lossless skin payloads in binary attributes

The next test package stores Zstd frames in server-only binary attributes
and losslessly differences the triangle indices. It rebuilt all 125 raw
streams byte for byte through the decoder read back from the place. The
test file is 14,769,673 bytes, 2,842,013 bytes smaller than the staged
Base64 package. Timing comparisons use the same render and inventory
gates with both input formats.

| Staged skin input format | First control before → after | Collapse frame p95 before → after |
| --- | ---: | ---: |
| Cold Low B → A | 4.866 → 3.367 s | 18.71 → 18.48 ms |
| Cold Auto A → B | 3.263 → 4.334 s | 18.79 → 19.16 ms |

Both pairs passed first draw and both damage checks. In the Low pair,
the last worker finished at 2.501 seconds in both arms. The smaller
package therefore has a verified byte saving and mixed Studio join
times. The timings exclude delivery of the place file.

### Compact package against revision 109

| Exact r109 versus the compact staged file | First control before → after |
| --- | ---: |
| Cold Low B → A | 3.950 → 3.584 s |
| Cold Auto A → B | 4.282 → 5.301 s |
| Cold Auto B → A | 68.412 → 5.349 s |

All runs passed the first draw and both impacts. Offline verification
may have overlapped the stock arms of the first two pairs. At 20 seconds
from Play, the combined Studio process used 49.53 and 79.47 MiB more RSS
with the compact file in those pairs. Graphics mesh memory moved from
40.32 to 39.38 MiB on Low and from 39.51 to 39.59 MiB on Auto. The
combined process measurements include the editor and server.

The third pair reproduced a long stock tail. Ordinary field art was
ready at 3.009 seconds. The same four house damage meshes were still
Loading at 67.954 seconds and all four cleared by 68.055 seconds. The
compact file replaces the roof sheet in that set and still downloads
the three walls. This pair cannot establish that the remaining walls
will always load promptly.

| House and original chunk | Asset ID | Export bytes | Compact path |
| --- | ---: | ---: | --- |
| 97 c1883, roof sheet | 123499951725028 | 2,481 | Packed |
| 97 c1863, upright wall | 77924476958978 | 12,012 | Retained |
| 96 c1821, upright wall | 113694301366714 | 11,583 | Retained |
| 99 c1986, upright plaster | 81474795623531 | 30,138 | Retained |

The three retained wall chunks were each cooked from their exact export
with Default collision in a stock place. All three released from their
original assemblies. The client verified the opacity and movement of each
part. Each preserved hit classifications across 294 sampled rays.
Maximum hit distance differences were 0.00108
studs for c1821, 0.08585 for c1863 and 0.07597 for c1986. The last two
exceeded the 0.002-stud tolerance, so this replacement stays unshipped.
The initial local fixture stopped before collision checks because its
mode attribute had yet to reach ReplicatedFirst. The completed rerun
set the test mode in the script itself.

One Low warm pair opened fresh Studio processes with copied asset caches
from their respective cold runs. First control went from 3.183 to 3.317
seconds. Both checks passed. The compact arm used 94.69 MiB more combined
process RSS at 20 seconds. This measures disk-warm startup in Studio.

### Earlier recovery during the reserved Solo damage wait

The loading screen offers **Still Loading / Rejoin** after ten seconds
without progress on registered damage assets once ordinary field art is
ready. House replication and ordinary fields still use the regular wait.
This gives the player a choice while the full draw gate continues to wait.

Two disposable Studio trials held the last asset status after the platform
reported success. The prompt appeared at 10.02 seconds after the last
progress signal in both trials. In the first, releasing the status at 13
seconds produced one deployment acknowledgement after the 2,021-part
check. In the second, simulating Rejoin produced no acknowledgement after
release. The candidate package comparison checked three changed scripts
and all 17 compact pages, whose 13,926,217 uncompressed bytes matched
revision 109 exactly.

Both arms of the normal Low cold smoke passed the first draw, the full
2,021-part guard and two damage checks. First control was 10.152 seconds
in revision 109 and 7.783 seconds in the candidate. This pair checks the
normal path alongside the injected stalls. The earlier offer changes the
recovery timer. The asset readiness deadline stays the same.

Roblox confirmed **private development revision 110** for the tested
10,891,030-byte package, SHA-256
`05f093b0d451e43f1de2b4ef028d3cfd622c6c44402e203a35ce58180cac9a1e`.
The Studio loading-view smoke also passed on that package, including
the phone-size layout, touch targets and recovery text.

### Reusing the temporary face rows

Reusing each skin's batch rows cut the number of temporary row tables
from 1,143,839 to 88,404 in the full copying mock. All 1,363,718 calls
per arm matched. A separate native test verified the same face, normal,
color and UV IDs after reuse and conversion.

The Low cold pairs took 3.435 → 5.683 and 4.535 → 7.197 seconds.
First draw and damage passed in all four. The second reuse arm finished
cooking earlier and had time to stage 534 of 936 originals before the
decision. The first reuse arm staged all 936. The slower candidate arms
kept this change experimental.

### Packing only the stationary Neighborhood sills

The test package replaces 708 sill placements with 95 local skins across all
37 houses. It keeps the moving originals and the 37 fixed floors. Both arms
require the complete damage inventory before control in the reserved Solo
Studio launch. The stock inventory has 2,021 placements and 2,017 distinct
mesh URIs. The candidate has 1,313 original placements with 1,311 distinct
mesh URIs, plus 95 opaque skins and 708 joints. It adds 2,152,545 bytes over
revision 111. The separate server fixture cooks the skins in parallel with
staging the retained originals, so the timing measures that combined change.

| Cold Low pair | First control before → after | Collapse p95 before → after | Worst collapse frame before → after |
| --- | ---: | ---: | ---: |
| A → B | 11.266 → 7.499 s | 17.98 → 18.48 ms | 24.43 → 66.29 ms |
| B → A | 9.163 → 9.182 s | 17.58 → 18.51 ms | 65.21 → 65.68 ms |
| A → B, no video | 7.432 → 7.450 s | 19.15 → 19.65 ms | 63.67 → 64.86 ms |

All three pairs matched the 1,984 original source records and the two sampled
sill ruin and shatter ledgers. All 16 sampled moving pieces retained their
original URIs, and no visible loading states appeared in the two visits.
In the first pair, time from ordinary field readiness to damage readiness
fell from 6.866 to 3.463 seconds. In the reverse pair it went from 4.285
to 5.493 seconds. The readiness gate observed 706 fewer distinct external
mesh references in each pair. With video off, the sampled GPU time during
the collapse stage was 5.00 and 5.08 ms. Collapse frame p95 was higher in
all three pairs. The variant stays test-only while the full sweep and frame
checks continue.

The first expanded check observed first control at 10.032 and 6.699 seconds.
Both arms matched the two houses' 16 surviving sill collision boxes, and
the later sill-breaking probe retired all 16 in both arms. The new motion
assertion flagged both arms because 10 directly hit wall pieces shattered
instead of becoming moving bodies. The comparison preserved that failure.
Settled Studio process RSS was 4,259,392 and 4,225,792 KiB. Those totals
include the editor, server and client.

The corrected Low B → A replay identified each piece's outcome independently
in both arms. It matched 55 moving pieces, 10 direct shatters and 16 later
sill hits. All 19,687 sampled visible raw statuses in the packed arm were
Success. First control was 8.166 and 8.565 seconds. Collapse p95 was 19.26
and 18.61 ms. Settled whole-Studio RSS was 43.62 MiB higher in the candidate
in this pair.

The full Low A → B sweep passed all 37 houses. Both arms matched 1,138
moving original pieces and 280 surviving sill colliders, and the later
hit check removed all 280. In the packed arm, the 708 observed source bind
poses matched within 0.000260 studs with no measured orientation delta.
Guarded first control moved from 10.547 to 3.665 seconds in this pair.
During the first two collapses, p95 was 18.62 and 18.89 ms and the worst
frame was 20.68 and 20.26 ms. Settled whole-Studio RSS was 27.95 MiB
higher in the packed arm. The narrower comparisons include two ties
and a slower join. The five clean pairs have a median first-control
change of +18 ms. The stationary pack remains test-only.
The [source archive](https://github.com/vladf1/sloppy-tanks/tree/14244b55/roblox/tools/experiments/stationary-sills-r111)
contains the package builder, the original benchmark and the corrected
fidelity checks.

## Exact geometry across all maps

The [offline verifier](../tools/experiments/opaque-map-inventory/README.md)
checked all 61 houses, including maps outside the reserved Solo test.
It matches the packed streams to the unaliased source geometry and
independently reproduced all 125 Neighborhood payload hashes. Parts
are placements, including aliases. The three additional maps with
houses still need Studio rendering and timing checks.

| Map | Houses | Original damage parts | Retained parts | Exact skins |
| --- | ---: | ---: | ---: | ---: |
| Village | 14 | 1,689 | 722 | 65 |
| Neighborhood | 37 | 2,021 | 936 | 125 |
| Stress Test | 8 | 886 | 368 | 36 |
| Superstress | 2 | 210 | 96 | 10 |
| Harbor | 0 | 0 | 0 | 0 |
| Quarry | 0 | 0 | 0 | 0 |

An isolated Studio test also drew the largest rig in each additional
map at rest and in the same articulated pose. The following counts use
a maximum channel threshold of 12/255 over a 1,522,800-pixel crop.

| Studio rig | Joints | Pixels over threshold at rest | Pixels over threshold posed |
| --- | ---: | ---: | ---: |
| Village house 9, chunk 10 | 48 | 9 | 11 |
| Stress Test house 95, chunk 28 | 44 | 12 | 15 |
| Superstress house 71, chunk 1 | 28 | 24 | 11 |

Both versions visibly articulated in all three fixtures. Native readback
matched in Superstress. The Village and Stress Test cooks each used 20
extra vertices to keep repeated corners in 16 degenerate faces. Their
total face counts matched and the maximum bind position difference was
under 0.000001 m across all three cases. The fixture isolates art and
binding from gameplay.

### Full Village comparison

The [reproducible r110 archive](https://github.com/vladf1/sloppy-tanks/tree/f3705a13/roblox/tools/experiments/opaque-r110)
contains the exact Village, Stress Test and Superstress package builders
and the guarded Studio replay sources, including both Superstress pose checks.

The Low cold pair used exact revision 110 for the stock control and
a 12,629,104-byte package with 65 local skins for the candidate. Both
arms waited for the full Village damage inventory before accepting
Quick Play. The guarded control time went from 7.967 to 5.999 seconds.
The ordinary, earlier r110 handoff is outside this comparison.

All 14 houses passed the sweep. The 1,661 original body records matched
across arms, including the original URI, source alias and collision
mode. All 387 sampled moving source IDs matched. The opening inventory
changed from 1,164 parts and 1,094 distinct URI references to 787 parts,
677 distinct URI references and 65 local skins. During the full damage
sweep, the candidate used 364 additional distinct URI references on
hidden colliders, bringing its total to 1,041. These figures count mesh
references in the recorded inventory.

Across the first two houses, collapse frame p95 went from 18.97 to
18.25 ms and the worst frame from 61.48 to 19.57 ms. The observer
recorded 37 hidden mesh fetches in the candidate during those hits and
zero visible fetch failures or loading states in both arms. Settled
graphics mesh memory went from 38.06 to 40.43 MiB. The additional 12
houses passed art eligibility and motion checks. Their frame times
were outside the first recording window.

The Low reverse pair went from 7.021 to 3.800 seconds and again passed
all 14 houses and exact motion checks. The 12 additional house intervals
recorded 1,812 stock frames and 1,811 candidate frames. Their p95 went
from 18.82 to 18.55 ms. The worst frame went from 25.54 to 64.53 ms,
with one and two frames over 25 ms respectively. The candidate spike
fell between house 10's close view and collapse, before the observer
recorded its hidden collider fetches. The 364 deferred URI references
reported Loading while hidden during the sweep. The variant remains
test-only.

### Earlier footing draws in stock Village

A passive cold Auto trace on revision 111 measured 41 existing warm copies
of the Village footing meshes. One URI returned to Loading for 350 ms after
the copies entered the renderer. It returned to Success at the field handoff.
The trace spent 3.29 ms across 984 status reads.

The test overlay submitted the already fetched copies once while terrain
textures were still downloading. The final draw and readiness checks still
ran. Auto B → A reduced the last terrain download to handoff interval from
400 to 85 ms. First control went from 6.865 to 7.582 seconds. The candidate
was already 1.620 seconds behind at the first frame eligible for the change.
Both arms passed the two damage checks. Collapse p95 was 18.67 and 18.94 ms,
with worst frames of 20.46 and 52.01 ms. The status trace itself took 2.51 and
4.32 ms across the full samples.

Low A → B reached first control at 6.864 and 4.890 seconds. The candidate
was already 1.962 seconds ahead at the first eligible frame. At control,
40 original body or rig placements were still absent, and 85 of the distinct
present mesh references showed Loading. The first house recorded 36 unbacked
samples with at least one unsuccessful art status. The check samples art
availability. It cannot determine which pixels were visible. Three meshes
on the second house fetched again after the hit despite the earlier draw.
The intact visuals held through that fetch. The overlay remains test-only.

### Guarded Superstress comparison

The candidate adds 255,558 bytes to the r110 place. Before the ready vote
and before control, the stock arm verified 105 original parts per house.
The candidate verified 48 original parts and five local skins per house.
In the reverse Auto pair, guarded control moved from 3.100 to 3.234
seconds. Both houses collapsed and rebuilt, and house 72 was hit again.
All 32 tracked physical source and assembly records matched. The
first two trials had rejected zero isolated mass on welded children.
The corrected check also required a rigid connection and a positive
mass assembly root. Rebuilt visual positions need a separate check.

The subsequent transform probe confirmed a stock placement bug on both
rebuilt houses. All 105 attached damage parts per stock house settled
13.8 studs above their original height. The intact art stayed aligned.
With packed skins, the 48 attached raw parts per house were also 13.8
studs high. The five packed rigs, their 57 joints and the unparented
original movers stayed at the intended height. The client confirmed
those offsets before the restrike and during the first revealed frames
of the house that was hit again.
The raw bodies can finish building after the Superstress rise has
already sunk the model, so they were attached at the wrong world height.

The stock fix gives late damage pieces the model's current displacement
when they attach. In the replay of both houses, the rebuilt pieces matched
their authored heights within 0.000001 studs on the server and across two
successive client render ticks. The first revealed frames after hitting
house 72 again matched that tolerance too. The packed test arm passed its
separate pose, original collider and 32 moving assembly checks with the
same fix. Both arms reported zero visible fetches or missing damage art.
The stock collapse p95 was 18.43 ms before and after the fix in these two
separate Auto observations, with worst frames of 62.67 and 63.96 ms.
Before and after stock samples used the same scripted scene but ran in
different pairs. All 365 Luau tests passed.

Roblox confirmed **private development revision 111** for the stock fix.
The tested 10,891,344-byte place had SHA-256
`1fd0300e0e53e0925eee7b20cd70e66020af9878eae9311966aa16cb7980ab5f`.
The package comparison verified exactly three changed scripts and matched
all 17 compact pages to revision 110. The packed skins remain an experiment.

### Full Stress Test comparison

The Auto cold pair ran exact revision 110 against the local 36-skin
package, with the full damage inventory required in both arms before
the vote and again at first control. Guarded control went from 8.567
to 8.891 seconds. The ordinary renderer phase took 6.102 and 7.160
seconds. The candidate logged a renderer fetch warning before the
added guard started. The guard held until all 404 objects were present,
and the observer saw zero visible loading states, visible colliders
or unbound rigs during the measured hits.

All eight houses passed the damage sweep. All 222 sampled moving source
IDs matched, and all 36 skins were retained as expected. The opening
inventory changed from 886 original parts to 368 original parts and 36
local skins with 518 joints. Both arm inventories used opaque locally
cooked meshes. The candidate added 992,637 place bytes. Across the first
two collapses, p95 moved from 18.97 to 18.85 ms and the maximum from
46.44 to 51.06 ms. Each arm had one frame over 25 ms. The settled mesh
graphics tag rose from 10.92 to 32.82 MiB, with 62 and zero queued
content items at the respective samples. Neither the timing nor the
memory evidence supports releasing this variant.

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
