# Performance proposals

Status: worked through in December 2026. Every item was implemented or prototyped, measured against `main` (`b1546e6`) with the paired benchmarks in [`scripts/README.md`](../scripts/README.md#measurements), and either shipped or declined; the outcome table below says which. The proposals below are kept as the audit wrote them, so read each against its outcome: several of the audit's cost claims did not hold when measured. Declined ideas worth remembering are also listed in [`declined-improvements.md`](declined-improvements.md).

## Outcome

Measured on an 18-core M5 Max, one workload at a time; GPU figures are Chrome WebGPU timestamps unless noted. Seeded matches, replicated state and wire bytes stayed identical to `main` throughout; the only intended behaviour change is client prediction (#11).

| #   | Shipped                                                                                                                                           | Declined (why)                                                                                                                                                                              |
| --- | ------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1   | All of it, as PR 201: GPU −0.3 to −11% beyond the first version; 1–5 pixels move by 1/255                                                         | —                                                                                                                                                                                           |
| 2   | Instanced scenery culled by range: Village triangles 472k → 299k at zoom 34, picture identical                                                    | Flora out of occlusion depth (about 3,700 triangles left, changes ambient occlusion)                                                                                                        |
| 3   | —                                                                                                                                                 | Zero-alpha discard, blast-ring exit (no measurable gain); `!LIT` derivatives (already dead code); `lattice_noise` (changes every puff); cos/sin hoist (new varying)                         |
| 4   | —                                                                                                                                                 | Decal reflection skip (no gain); litter flags (picture change); far occlusion skip and single-sample depth read (the whole pass is about 0.1 ms)                                            |
| 5   | —                                                                                                                                                 | All: pixel-exact, but no GPU gain beyond the A/A noise floor; the harbor shore's lit path is not dead (sun specular) and a distance-field bake bounds at −0.2 ms                            |
| 6   | Unchanged UI reuses its tessellation; galley pool; floor grid memo: pause −17%, calm play −15% frame CPU, HUD allocations −58% at 1920            | Identity transforms (egui already drops them); plate, compass and glow memos (not exact or allocation-free already). Active play's egui time rose 0.006–0.012 ms for the record             |
| 7   | Resting debris keeps its records: native effects update −3.4 to −4.6%                                                                             | Slot filling (moves pixels: flat pieces tie in depth); `Walls::sync` fingerprint (covers move on 95% of frames); touch, HUD gating (under 1 µs)                                             |
| 8   | Duplicate pose skip and early stop: steering casts −5 to −11.5%                                                                                   | Tighter time of impact (not provably exact, no gain); shared broad phase (about 0.1% of a tick)                                                                                             |
| 9   | Leaf rustling turns a shell into a tree's frame once: −88% turns                                                                                  | `fragment_by_body`, single debris cast, sub-step caching, settling, dense rewind (under 1% each, or not bit-exact)                                                                          |
| 10  | Region-culled navigation rebuild (Neighborhood 17–24 → 4–5 ms per 70 s); breachable-cover list                                                    | Dropping `Contact::Nothing` colliders (changes seeded matches); deferred garden props, cleared force events (change collisions); debris AABB cull, Humvee reorder, `world_box` (negligible) |
| 11  | Far tanks left out of prediction: pilot CPU −30% (Village), −37% (Stress Grid)                                                                    | Remote CCD off (the host sweeps every tank); immutable cover check (no gain)                                                                                                                |
| 12  | —                                                                                                                                                 | All: `detect_collisions` is 3.8% of pilot CPU and the quiet tick 0.05%                                                                                                                      |
| 13  | Unchanged cover records kept (host capture −28 to −48%, diff −23 to −49%); moving bodies once per batch; lazy decompressor (47 KB per connection) | Lifecycle skip, shared baseline, timeline covers, blob capacity (microseconds); socket coalescing (already drains); protocol v9 (deferred)                                                  |
| 14  | —                                                                                                                                                 | All: instantiation already overlaps the download, a constructed Response loses V8's code cache, the vehicle cache is read long before the renderer, sounds take 4 ms while the page waits   |
| 15  | Tank sheet uploaded without the Wasm heap (Harbor −5.8 MiB); `batch()` merges in place (10–35% fewer allocations, same meshes)                    | Peak heap from `batch()` (unchanged: the audit's claim was wrong); audio, `merge_geometries`, IndexedDB sentinel, soil bands (no cost to remove)                                            |

Whole-build results against `main`: simulation −0.4 to −6% per tick on every map; GPU −1.4 to −19.7% in 11 of 14 runs with no significant regression; Harbor's warm Wasm heap −5.8 MiB.

Categories are kept separate — GPU frame time, main-thread render/shell CPU, simulation/physics tick CPU, multiplayer client/pilot/server scaling, and browser cold-load/Wasm heap — because a win in one does not prove another.

## Summary and suggested order

| #   | Area                                                                     | Primary target                                    | Effort / risk                     | Verification / measurement                                        |
| --- | ------------------------------------------------------------------------ | ------------------------------------------------- | --------------------------------- | ----------------------------------------------------------------- |
| 1   | `standard.wgsl` shadow blocker search, bounds early-out, shadowed BRDF   | GPU frame time (4K, iPad/WebKit, WebGPU & WebGL2) | Small, bit-exact                  | Paired WebGPU timestamps (3840×2160, 1280×720) + WebKit iPad      |
| 2   | Frustum-cull static instanced scenery (`part.instances`) + flora depth   | GPU triangles & vertex work (Village ~25–30%)     | Medium, WebGPU & WebGL2           | Paired WebGPU timestamps + `RenderStats` triangles                |
| 3   | Discard zero-alpha smoke/blast pixels & skip `!LIT` normal derivatives   | GPU overdraw & 4× MSAA `RGBA16F` bandwidth        | Small–medium, WebGPU & WebGL2     | Paired WebGPU timestamps on burning wrecks/blasts + WebKit iPad   |
| 4   | Trim water reflection & WebGPU occlusion-depth passes                    | Reflection & depth-pass draws/triangles + tablets | Medium, WebGPU & WebGL2           | Paired WebGPU timestamps + `RenderStats` per-pass counts          |
| 5   | `water.wgsl`, `harbor_shore.wgsl`, `common.wgsl`, `output.wgsl` ALU cuts | Harbor/Village water & 4K post-process GPU time   | Small–medium, check Harbor pixels | Paired WebGPU timestamps (Harbor, Village, 4K) + WebKit iPad      |
| 6   | Skip steady-frame egui tessellation/upload + identity layer transforms   | Main-thread frame CPU & shell allocs/frame        | Medium                            | `frame_cost` + paired animation-frame callback timing             |
| 7   | In-place dirty updates for resting debris pools + `Walls::sync` caching  | Main-thread CPU & `writeBuffer` bytes/frame       | Small–medium                      | Paired render CPU + `allocation_benchmark`                        |
| 8   | Bot steering (`clearance` / `steer_around`) dedup, TOI shrink, 1 BVH     | 60 Hz simulation & server tick CPU                | Small, bit-exact                  | `simulation_benchmark`, `sim_allocations`, `validate`             |
| 9   | Continuous projectile sweep, `fragment_by_body`, `rustle_leaves` bounds  | 60 Hz simulation & Stress Grid / Scrap Yard CPU   | Medium, bit-exact                 | `simulation_benchmark`, `sim_allocations`, `validate`             |
| 10  | `throw_structure_debris` AABB cull, BVH bloat, regional nav, Humvee rays | Simulation / server tick CPU & BVH size           | Medium, bit-exact                 | `simulation_benchmark`, `sim_allocations`, `capture_benchmark`    |
| 11  | Spatially cull remote tanks & disable remote CCD in `TankPredictor`      | Multiplayer client CPU & pilot Worker CPU/allocs  | Small–medium, no protocol change  | Pilot benchmark + `allocation_benchmark` + `net_prediction` tests |
| 12  | Broad-phase-only refresh in pilot `WorldModel::sync`                     | Pilot Worker CPU & Rapier/Parry allocations       | Small, pilot-only                 | Pilot benchmark + pilot allocation trace                          |
| 13  | Dirty-cover host capture/diff, shared client covers, server fan-out      | Server multi-room scaling & client 1k-cover CPU   | Medium (v8) / v9 for wire changes | `capture_benchmark`, `snapshot_bandwidth`, `allocation_benchmark` |
| 14  | Overlap `WebAssembly.compileStreaming` with fonts/shaders + GPU/cache    | Browser cold-load time                            | Small–medium                      | `sloppy:*` marks on throttled & fast profiles                     |
| 15  | Zero-Wasm `tanks.webp` upload, streaming `batch()`, IDB version sentinel | Permanent Wasm peak heap & cache write overhead   | Medium                            | `geometry-cache-check.mjs` warm heap + `model_build_benchmark`    |

---

## 1. GPU and shaders

### 1. Gate `search_casters` after PCF, early-out shadow bounds, and skip direct GGX in shadow

- **Where:** `crates/render/src/shaders/standard.wgsl` (`search_casters`, `sun_shadow`, `add_direct_light`, `shade_standard`).
- **Cost:**
  - `sun_shadow` invokes `search_casters(coord, size)` _before_ checking shadow-map bounds and _before_ the 4-tap PCF. `search_casters` runs 4 wide-stride `textureSampleCompareLevel` taps (5 texels apart) and, whenever any catches a shadow edge, 4 `textureGather` taps plus 16 dot products. Yet its sole output (`shadow_fill`) is multiplied by `smoothstep(0.5, 0.8, receiver_normal.y)` (zero on all vertical walls/flanks where `receiver_normal.y <= 0.5`) and read only at `mix(1.0, shadow_fill, 1.0 - sunlit)` (unused whenever `sunlit == 1.0`, ~70–85% of a daylight frame).
  - Pixels outside `[0, 1]^2` or `coord.z > 1.0` still execute the 4 PCF taps before multiplying by `inside == 0.0`.
  - `add_direct_light` and clear-coat `brdf_ggx` run `brdf_ggx_multiscatter` (two `dfg_lut` fetches, `exp2`, two `sqrt`s) even when `!toward_sun || sunlit <= 0.0` (irradiance is zero).
- **Proposed change:**
  1. In `sun_shadow`, test `edge <= 0.0 || coord.z > 1.0` first and return `1.0`.
  2. Run the 4-tap PCF next and compute `let result = mix(1.0, sum, inside);`.
  3. Call `search_casters(coord, size)` only when `!LITE && atmosphere_on() && result < 1.0 && receiver_normal.y > 0.5`.
  4. In `shade_standard`, guard `add_direct_light` and clear-coat `brdf_ggx` with `if toward_sun && sunlit > 0.0`.
- **Invariants & measurement:** All shadow and DFG taps use explicit LOD (`textureSampleCompareLevel`, `textureGather`, `textureSampleLevel`), so branching is WGSL-uniformity-legal and valid GLSL ES 3.00. Mathematically bit-for-bit identical. Measure with paired WebGPU timestamps at 3840×2160 and 1280×720 across Village, Harbor, Quarry, Stress Grid, plus Playwright WebKit at iPad size and pixel-diff check.

### 2. Frustum-cull static instanced scenery (`part.instances`) & exclude small flora from occlusion depth

- **Where:** `crates/render/src/model.rs` (`prepare_scenery`, `cut_scenery`), `crates/render/src/gpu/mod.rs` (`build_draws`), `crates/core/src/models/village_vegetation.rs`.
- **Cost:** `cut_scenery` skips `part.instances.is_some()`. Village's ~12k grass tufts, ~3.2k flowers, cottage crops, and any repeated scenery prop (`>= 24` copies) become one map-wide `StaticRange`. At zoom 34 (seeing <10% of the valley), 100% of those instances shade vertices in `MAIN_VIEW`, 100% draw into `REFLECTION_VIEW`, and flowers/crops (plain `Material::standard`) also re-draw into WebGPU's occlusion depth pass (~140k+ wasted triangles/frame on Village).
- **Proposed change:** Z-order sort each static `part.instances` by translation (reusing `z_order`) and build a `CullTree` whose leaves hold `(first_instance, instance_count, center, half)`. Keep records in `static_records` (zero extra GPU memory or `writeBuffer`), and walk `CullTree::runs` in `build_draws` to emit visible `push_range` runs. Mark small instanced ground vegetation non-occluding so it skips `encode_occlusion_depth`.
- **Invariants & measurement:** Works identically on WebGPU and WebGL2. Check `RenderStats` main/reflection/occlusion triangle counts, pixel diff, and paired WebGPU timestamps.

### 3. Discard zero-alpha smoke/blast fragments & skip `!LIT` normal derivatives

- **Where:** `crates/render/src/shaders/standard.wgsl` (`fs_main`), `crates/render/src/shaders/effects/puff.wgsl`, `crates/render/src/shaders/effects/blast_ring.wgsl`, `crates/render/src/shaders/effects/puff_vertex.wgsl`.
- **Cost:**
  - Overlapping smoke puffs (10–30+ layers deep over burning wrecks and blasts) have 21.5% empty quad corners (`radius >= 1.0`) plus 30–50% eroded zero-density pixels. Blended materials do not `discard`, so empty fragments still run `haze_weights` (4× `exp()`) and perform 4× MSAA `RGBA16F` read-modify-write blends.
  - `blast_ring.wgsl` runs `cos`/`sin` and 4 software `ring_noise` evaluations (16 hashes) _before_ checking `radius >= 0.98`.
  - `standard.wgsl` computes `dpdx`/`dpdy` on `world` and `geometry_view` plus `geometry_roughness` even in `!LIT` variants (no unlit effect reads `s.normal`).
- **Proposed change:** Wrap normal-derivative and `bump_dx`/`bump_dy` computation in `if LIT` (folded out by `specialize.rs`) and `fwidth(surface.opacity)` in `if ALPHA_TO_COVERAGE`. Add `if material_has(MATERIAL_BLENDED) && alpha <= 0.0 { discard; }` after `effect_surface` (depth write is off, so early-Z testing is preserved). Early-exit `blast_ring.wgsl` when `radius >= 0.98`. Optionally replace software `puff_noise` with the already-bound `lattice_noise` (`common.wgsl`) and hoist per-instance `cos(turn)`/`sin(turn)` to `puff_vertex.wgsl`.
- **Invariants & measurement:** Validate all shader variants with native `shader`/`registry` naga + GLSL tests, then time burning-wreck/explosion scenes at 3840×2160 and in Playwright WebKit at iPad size.

### 4. Trim water reflection & WebGPU occlusion-depth passes

- **Where:** `crates/render/src/gpu/pools.rs` (`push_pool_draws`), `crates/render/src/effects/pool.rs` (`PoolDesc`), `crates/render/src/gpu/mod.rs` (`OCCLUSION_FADE`), `crates/render/src/gpu/webgpu/mod.rs` (`OCCLUSION_DEPTH_PASS`, `encode_occlusion_depth`), `crates/render/src/shaders/occlusion.wgsl`.
- **Cost:**
  - `push_pool_draws` submits every non-empty pool (up to 81,920 track marks, scorches, 1,200 particles, 1,184 wood pieces, 480 leaves) into `REFLECTION_VIEW`, and opaque debris pools also draw a second time into WebGPU's occlusion depth pass (~50k+ tiny triangles).
  - `encode_occlusion_depth` replays all of `MAIN_VIEW.opaque`, including far backdrop geometry wholly past `OCCLUSION_FADE.1` (200 m, where `occlusion.wgsl` returns `1.0`).
  - `OCCLUSION_DEPTH_PASS` is hardcoded `true` on WebGPU even when `sample_count == 1` (tablets with MSAA off), where `main_target.depth` is already single-sampled and directly readable without an MSAA resolve.
- **Proposed change:** Add `reflected: bool` and `occludes: bool` to `PoolDesc` (skip flat ground decals and small litter in reflection; skip small debris pools in occlusion depth, keeping tall puffs/flames/projectiles/lasers reflected). Skip occlusion-depth submission for draws whose bounding sphere is wholly beyond 200 m. On WebGPU with `sample_count == 1`, evaluate reading `main_target.depth` directly instead of running a second opaque depth pass.
- **Invariants & measurement:** Check reflection visuals on Harbor and Village, occlusion visuals near tanks/walls, and paired WebGPU timestamps on high and tablet-like non-MSAA setups.

### 5. Cut redundant ALU & texture fetches in `water.wgsl`, `harbor_shore.wgsl`, `common.wgsl`, and `output.wgsl`

- **Where:** `crates/render/src/shaders/water.wgsl`, `crates/render/src/shaders/effects/harbor_shore.wgsl`, `crates/core/src/models/harbor_surfaces.rs`, `crates/render/src/shaders/common.wgsl` (`sky_dome`, `sky_gradient`), `crates/render/src/shaders/output.wgsl` (`contrast_curve`, `fs_output`).
- **Cost:**
  - `harbor_shore.wgsl` computes its own lighting into `(*s).emissive` and zeroes `(*s).color`, yet uses `Material::standard` (`LIT = true`), paying full PBR + shadows + DFG LUT on every far-shore pixel, plus unbranched noise across all `f.uv.y` sub-kinds and 3× `sky_gradient` calls.
  - `water.wgsl` issues 4 extra `textureSampleLevel(reflection, ...)` smear taps even when `far == 0` (<35 m, where `smear == 0`), executes 4 `water_shadow` taps outside `[0, 1]^2`, samples 4 Harbor-only normal textures and `pow(facet, 1400.0)` on Village Creek, and evaluates up to ~26 static SDFs (`harbor_shore` + `hull_shade`) plus 8 `length()` buoy checks per Harbor water pixel.
  - `output.wgsl` (every native 4K pixel) runs `pow(vec3f(open), OCCLUSION_HUE)` when `ao == 1.0` (~80% of pixels) and `contrast_curve`'s `pow` when all channels are `> MID_GREY`. `sky_gradient` recomputes `pow(1.0 - up, SKY_HORIZON_EXPONENT)` after `sky_dome` and uses `pow()` for `sun^8`, `sun^48`, and `sun^1.5`.
- **Proposed change:** Branch `harbor_shore.wgsl` by `f.uv.y` and switch `ApronMode::Shore` to `Material::basic` (dropping unused `DOCK_GRAIN` texture) after visual verification. In `water.wgsl`, guard the 4 smear taps on `far > 0.0`, bounds-check `water_shadow`, keep Harbor-only samples out of Creek (using `textureSampleGrad`), use squared distance for buoys, and consider baking Harbor's static `(shore, churn, hull_shade, toe)` SDFs via `effects::bakes`. In `output.wgsl`, guard occlusion `pow` with `if ao < 1.0` and skip `contrast_curve`'s `low` `pow` when `min(c.r, min(c.g, c.b)) > MID_GREY`. In `common.wgsl`, reuse `toward_horizon` and replace `pow(sun, 8.0 / 48.0 / 1.5)` with squaring / `sqrt`.
- **Invariants & measurement:** Check Harbor/Village screenshots pixel-by-pixel and time at 3840×2160 and in Playwright WebKit at iPad size.

---

## 2. Main-thread render and shell (`egui`) CPU

### 6. Skip steady-frame `egui` layout/tessellation/upload & stop forcing identity layer transforms

- **Where:** `crates/desktop/src/app.rs`, `crates/desktop/src/room.rs`, `crates/desktop/src/overlay.rs`, `crates/desktop/src/ui/hud.rs` (`place_layer`), `crates/desktop/src/ui/paint.rs` (`own_transformed_meshes`), `crates/desktop/src/ui/backdrop.rs` (`floor`), `crates/web/src/page.rs` (`HUD_UPDATE_EVERY_FRAMES`).
- **Cost:**
  - `overlay.run` → `context.tessellate` → `painter.update_buffers` runs on every display frame (60–120 Hz), even though `HUD_UPDATE_EVERY_FRAMES = 4` leaves HUD state unchanged on 3 of 4 frames during calm gameplay (and on static Pause/Results menus) whenever no input or UI animation is running.
  - `hud::place_layer` calls `set_transform_layer` unconditionally even at identity (`fit == 1.0 && zoom == 1.0`), and `own_transformed_meshes` walks every key in `memory.to_global` without skipping `TSTransform::IDENTITY`. At `zoom != 1.0` (e.g. 1920×1080), it copies every kept `memo_mesh` into a pooled mesh every frame, driving the 227 → 518 allocs/frame jump in `frame_cost`.
  - A few remaining per-frame HUD/menu shapes (`Shadow::as_shape` on the selected ammo slot, `paint::plate` closed-line border, `compass_dial` 4 convex polygons, `backdrop::floor` grid lines) still allocate and tessellate fresh every pass.
- **Proposed change:**
  - Cache the last `Painted` (and already-uploaded GPU buffers on WebGPU) in `Overlay`; when no UI-relevant `WindowEvent`, viewport/DPR change, HUD/stats/touch change, active `UiState` timer/animation/compass yaw, automation step, or `context.has_requested_repaint()` occurred, skip layout/tessellation/`update_buffers` and call only `painter.render`.
  - Clear/avoid identity transforms in `place_layer`, filter `TSTransform::IDENTITY` in `own_transformed_meshes`, and key or pre-apply big-screen `zoom` so kept meshes are not copied every frame. Memoize `plate` chrome, ammo glow, and `backdrop::floor`.
- **Invariants & measurement:** Must keep `ui::frame_cost` tessellation hashes and `ui::snapshots` GPU snapshots identical, and never suppress automation or hover/cursor repaints. Measure with `frame_cost` (at 1280×800 and 1920×1080) and paired animation-frame callback timing.

### 7. In-place dirty updates for resting debris pools & change-detected `Walls::sync`

- **Where:** `crates/render/src/effects/particles.rs` (`ParticleEffects::update`), `crates/render/src/effects/leaves.rs` (`LeafFall::update`), `crates/render/src/effects/wood_chips.rs`, `crates/render/src/effects/walls.rs` (`Walls::sync`), `crates/web/src/page.rs` (`touch_fires`), `crates/web/src/net_game.rs` (`frame_result`).
- **Cost:**
  - `ParticleEffects` (up to 1,200 pieces = 96 KB) and `LeafFall` (up to 480 = 38.4 KB) clear and rebuild all `InstanceRecord`s every frame even though resting debris is motionless for ~85–95% of its life (up to ~134 KB/frame of `writeBuffer` / `texSubImage2D` plus matrix math). `WoodChips` falls back to a full rewrite whenever any single piece expires because `retain_mut` shifts indices.
  - `Walls::sync` runs 6 scans of `state.covers` and calls `HouseDesign::for_cover` for every standing house every frame even when no cover changed.
  - Small shell-boundary extras: `page::touch_fires` allocates a `Vec` every frame on touch devices; `NetGame::frame_result` bypasses `HUD_UPDATE_EVERY_FRAMES` on _any_ event (including distant impacts/debris); single-player `keep_hud` refills `Scoreboard::Kept` every 4 playing frames even though the battle HUD does not read it.
- **Proposed change:** Keep 1:1 `swap_remove` slot correspondence between debris slices and their `PoolBuffer`, skipping `set()` for settled pieces so `take_dirty` uploads only active/swapped slots. Fingerprint cover alive-states in `Walls::sync` and cache house `(color, trim)` per cover id. Reuse a scratch buffer in `touch_fires`, gate `NetGame`'s early `hud_due` on HUD-visible events, and refill single-player `Scoreboard::Kept` only when needed (keeping `hud_json()` unchanged for `page-json.json`).
- **Invariants & measurement:** Check `PoolBuffer` tests, `effects-lab-check.mjs`, `page_frame_benchmark`, and paired render CPU.

---

## 3. Simulation, physics, and bot AI (`crates/core/src/sim/`)

### 8. Bot steering (`bot_movement.rs`): deduplicate aligned poses, shrink TOI, share one fallback broad-phase query

- **Where:** `crates/core/src/sim/bot_movement.rs` (`clearance`, `steer_around`).
- **Cost:** Runs at 60 Hz per moving bot (up to 30 bots on Stress Grid / Scrap Yard).
  1. When driving straight along a segment, `poses[0] == poses[1]`, yet `clearance` executes the full `cast_local_ray` + `sort` + narrow-phase `cast_shapes` loop twice on the identical pose.
  2. Inside the obstacle loop, `options.max_time_of_impact` is never tightened to `earliest`, and the loop never breaks early once `earliest < needed`.
  3. When obstructed, `steer_around` calls `clearance` up to 9 times/tick, running a separate broad-phase `intersect_aabb_conservative` + `compute_aabb` per candidate angle from the same tank position.
- **Proposed change:** Skip the second pose when `poses[0] == poses[1]`; update `options.max_time_of_impact = earliest` and early-break once `earliest < needed as f32` (passing the exact minimum `open` needed to beat `best_score` in the fallback loop); keep the tight query for the first check, then on fallback run one omni-directional broad-phase AABB query around the tank and reuse `scratch.obstacles` across all candidate directions.
- **Invariants & measurement:** Zero RNG change; **bit-for-bit identical** TOI and seeded match fingerprints (`sim_allocations`, `validate`). Measure with `simulation_benchmark` and `capture_benchmark`.

### 9. Continuous projectile sweep (`projectiles.rs`): `fragment_by_body`, single debris shape cast, sub-step caching, and bounded `rustle_leaves`

- **Where:** `crates/core/src/sim/projectiles.rs` (`step_projectiles`, `find_next_contact`, `rustle_leaves`), `crates/core/src/sim/structure.rs` (`to_world`, `to_local`), `crates/core/src/sim/structure_physics.rs` (`fragment_with_collider`, `clear_together`, `crush_with`, `settle_structure_debris`, `unwedge`), `crates/core/src/sim/shooter_rewind.rs`.
- **Cost:**
  - Every contact sub-step rebuilds and sorts `structure_bodies` (up to 240 fragments), runs _both_ a `Ball` and a `Capsule` `cast_shape` against `DEBRIS_QUERY` per shell (even though the capsule's top _is_ the ball), and re-queries every shell even when a resolved contact (`Expiry`/`Tank`/`Mine`/`Laser`) modified neither covers nor fragments.
  - `rustle_leaves` scans all shells × all covers × all foliage boxes with no planar AABB check, calling `self.yaw.sin_cos()` inside the inner loop.
  - `settle_structure_debris` calls `on_remains` up to 3× per un-rested fragment/tick, computes `compute_aabb()` in `unwedge` before cheap height/speed checks, clones `Arc<Structure>` on already-`rested` fragments, and linearly scans fragments in `clear_together`/`crush_with`/`fragment_with_collider`.
  - Multiplayer `ShooterRewind` uses 3 SipHash `HashMap`s and an `O(S^2)` `shells.retain` every tick.
- **Proposed change:** Maintain `fragment_by_body: HandleMap<RigidBodyHandle, usize>` on `Simulation`; exclude structure bodies from the `Ball` pass (skipping it when all fragments are structure debris); cache per-shell world/debris contacts across sub-steps when covers/fragments didn't change; cache `foliage_covers` world bounds and `(sin, cos)` on `Structure`; compute `on_remains` once per un-rested fragment and fast-path `rested` fragments; store `rewind_ticks` on `Shot` and dense `PastHull` slots by tank index.
- **Invariants & measurement:** Preserves earliest-first continuous contact order, equal-time tie-breaking, and RNG stream. Verify exact fingerprints in `sim_allocations` / `validate` and time with `simulation_benchmark` / `capture_benchmark`.

### 10. Pre-cull `throw_structure_debris`, trim Rapier BVH bloat, cull regional `Navigation::rebuild`, and reorder Humvee checks

- **Where:** `crates/core/src/sim/structure_physics.rs` (`throw_structure_debris`, `standing_colliders`, `insert_debris`, `rest_body`), `crates/core/src/sim/tree_structure.rs`, `crates/core/src/sim/simulation.rs` (`register_cover`), `crates/core/src/sim/navigation.rs` (`rebuild`), `crates/core/src/sim/humvee_tactics.rs` (`escape_point`, `update_humvee_goal`), `crates/core/src/sim/ai.rs` (`bot_command` breach scan).
- **Cost:**
  - Every blast/HE burst runs exact Parry GJK `distance_to_point` across _all_ colliders of _all_ landed structure fragments in the arena (up to 240 on Scrap Yard) with no AABB pre-check.
  - Rapier's single shared BVH carries dead `Contact::Nothing` conifer bough convex hulls (`collision_groups = 0`), eager cottage `GARDEN_PROPS` hulls for intact cottages, and permanent `ActiveEvents::CONTACT_FORCE_EVENTS` on already-`rested` debris.
  - Partial `Navigation::rebuild(&covers, Some(region))` scans _all_ covers on the map and expands every structure and rotated-house footprint before clipping in `occupy()`, and `Structure::world_box` computes `sin_cos()` twice per part.
  - `humvee_tactics::escape_point` casts up to 24 Rapier 3D rays before rejecting blocked paths with 2D `nav.clear_line` (and `update_humvee_goal` calls `escape_point` up to 7× before `nav.find_into`). `bot_command` scans all 100–160 covers at 60 Hz for breach targets instead of only breachable ones.
- **Proposed change:** AABB-cull `throw_structure_debris` (preserving original `fragments` order); omit `Contact::Nothing` colliders from Rapier (querying `layout.shapes` directly in `structure_blast_with`), defer `GARDEN_PROPS` until a cottage first breaks, and clear `CONTACT_FORCE_EVENTS` in `rest_body`; skip non-overlapping covers in `Navigation::rebuild` when `region.is_some()`; check `clear_line` before `visible` in `escape_point` and `find_into` before `escape_point` in `update_humvee_goal`; cache `breachable_covers: Vec<usize>`.
- **Invariants & measurement:** All changes preserve determinism and combat rules. Verify `sim_allocations` fingerprints and `validate`, and time with `simulation_benchmark` and `capture_benchmark`.

---

## 4. Multiplayer client prediction, pilots, and server scaling

### 11. Spatially cull remote tanks & disable remote CCD in `TankPredictor`

- **Where:** `crates/core/src/net/prediction.rs` (`sync_tanks`, `insert_tank`, `place_other_tank`, `sync_covers`, `step`), `crates/core/src/net/hull_prediction.rs`.
- **Cost:** While debris is already spatially culled to `DEBRIS_REACH = 12 m`, `TankPredictor::sync_tanks` inserts **every live tank across the entire arena** (11 standard, 29 on 30-tank extra levels) as full dynamic **CCD** rigid bodies with dual colliders, wakes them all every 60 Hz snapshot, and steps all of them through Rapier on every 60 Hz prediction tick and every multi-tick snapshot replay. `sync_covers` also mutates stationary movable cover bodies unconditionally on every snapshot. This is the single largest physics CPU and allocation driver in both multiplayer clients and pilots.
- **Proposed change:** Spatially cull remote tanks in `sync_tanks` to tanks within prediction reach of the viewer's hull (e.g. ~20–25 m, plus any tank currently in `HullPrediction::held`), disable CCD on remote tanks in `TankPredictor`, and check body poses immutably in `sync_covers` before mutating.
- **Invariants & measurement:** Pure client/pilot change; zero wire/protocol change. Own-shot hit detection reads `display.tanks`, not `TankPredictor`. Verify all `net_prediction` integration tests and measure with `allocation_benchmark` and the pilot benchmark.

### 12. Replace `PhysicsWorld::detect_collisions` in pilot `WorldModel::sync` with broad-phase-only refresh

- **Where:** `crates/pilot/src/world_model.rs` (`WorldModel::new`, `sync`, `place_movable`, `sync_tank`, `unstepped`), `crates/pilot/src/abi.rs`, `bots/pilot-engine.ts`.
- **Cost:** `WorldModel` is never stepped and never reads contact pairs — `bot_command` only runs broad-phase queries (`cast_ray`, `intersect_shape`, `intersect_aabb_conservative`). Yet `WorldModel::sync` unconditionally wakes every movable cover and tank and calls `simulation.world.detect_collisions(&(), &())`, which allocates throwaway `ImpulseJointSet`/`MultibodyJointSet` structures (~15 KB/tick) and runs full narrow-phase GJK/SAT collision detection every frame. `WorldModel::new` also builds and discards the entire arena twice via `unstepped`. In the Workers ABI, quiet ticks still serialize and `JSON.parse` `{"actions":[],"ended":null}` 240 times/sec across 8 pilots.
- **Proposed change:** Skip `set_*` for unchanged cover/tank poses; update collider positions and `broad_phase` AABBs directly instead of calling `detect_collisions`; add an unstepped arena build option so `WorldModel::new` constructs covers once; return `0` from `pilot_tick` on quiet frames so JS skips `TextDecoder`/`JSON.parse`.
- **Invariants & measurement:** Pilot-only; zero server/protocol change. Measure pilot CPU (ms/pilot-second) and allocation counts before/after.

### 13. Dirty-cover host capture/diff, shared client covers, and streamlined server fan-out

- **Where:** `crates/core/src/net/match_host.rs` (`lifecycle_changed`, `step`, `start`, `broadcast_snapshot`, `capture_frame`), `crates/core/src/net/scene_codec.rs` (`Scene::capture_from`), `crates/core/src/net/replication.rs` (`StateStream::snapshot_into`), `crates/core/src/net/prediction.rs` (`MovingBody::capture_near`), `crates/core/src/net/render_timeline.rs` (`read`), `crates/core/src/net/network_timeline.rs`, `crates/server/src/websocket/deflate.rs`, `crates/server/src/socket.rs`.
- **Cost:**
  - **Host (`BATCH_TICKS = 1`, 60 Hz):** `lifecycle_changed` walks all ~1,300 entities even on single-step ticks that `broadcast_snapshot` immediately captures anyway. `Scene::capture_from` and `StateStream::snapshot_into` re-capture, re-hash, sort, and 26-slot-diff all up-to-1,024 covers (~95%+ immutable) every tick. `broadcast_snapshot` runs `MovingBody::capture_near` per client (which linearly re-scans `covers`/`fragments` inside `sort_by_cached_key` when >16 bodies are near), and `start` re-serializes `stream.full` once per player.
  - **Client:** `RenderTimeline::read` clones and quaternion-interpolates (with `sqrt`) all up-to-1,024 covers every rendered frame, `predict_from` refills a second full copy every 60 Hz snapshot, `NetworkTimeline` scans `self.paths` `O(S * P * 8)` per frame, and reused non-structure fragment records reallocate `Blob` `Vec`s.
  - **Server transport:** `Deflate::new` eagerly allocates a 32 KiB+ `Decompress` per socket despite tiny uncompressed client messages; `socket::run` writes one queued message at a time instead of coalescing ready frames.
- **Proposed change (protocol-compatible):**
  - Skip `lifecycle_changed` on single-step ticks; track dirty/awake covers on `Simulation` so host capture/diff skips untouched static covers; avoid sorting already-monotonic IDs.
  - Share immutable covers via `Arc<Vec<RenderCover>>` (copy-on-write on cover-change ticks) so `RenderTimeline::read` and `TankPredictor::sync_covers` skip unchanged covers in O(1); store `DisplayedPath` legs directly on `Shell`; preserve `Blob` capacity on spare `WireRecord`s.
  - Pre-collect awake `movable_covers` and solid `fragments` once per tick before `broadcast_snapshot`'s client loop (sorting by stored `dist_sq`); share one serialized baseline (`Arc<[u8]>`/`Bytes`) in `MatchHost::start`; lazily initialize `Deflate::decompress`; drain queued frames with `try_recv()` before `writer.write` in `socket::run`.
- **Optional (Protocol v9):** Binary-encode 20–40 Hz client `input`/`ping` frames (~7× smaller uplink, zero JSON parse on server), delta-encode `HullState` in snapshot headers, and split per-client prediction headers from the shared room frame so multi-player rooms can compress the room frame once instead of _N_ times.
- **Invariants & measurement:** Protocol-compatible items must keep `snapshot_bandwidth` state hashes and wire bytes identical. Measure with `capture_benchmark`, `snapshot_bandwidth`, and `allocation_benchmark`.

---

## 5. Browser cold start and Wasm peak linear memory

### 14. Overlap `WebAssembly.compileStreaming` with fonts/shaders & overlap GPU init with vehicle cache

- **Where:** `index.html`, `crates/web/src/page.rs` (`create_view`).
- **Cost:**
  - `index.html` awaits `Promise.all([glue, binary, Promise.all(fonts), shaders])` _before_ calling `init({ module_or_path: response })`, blocking `WebAssembly.instantiateStreaming` until fonts finish downloading and `shaders/*.json` finishes downloading and JSON-parsing.
  - `download()` calls `response.clone().body.getReader()` to count bytes, teeing and buffering a second copy of the Wasm stream.
  - `setTimeout` runs all 13 `soundFile()` syntheses synchronously on the main thread (~10 ms) right during startup.
  - `page::create_view` awaits `Renderer::new(...).await` and `geometry_cache::await_vehicles().await` sequentially instead of concurrently.
- **Proposed change:** Start `WebAssembly.compileStreaming(response)` as soon as `binary` headers arrive (counting bytes via a pass-through `TransformStream` instead of `response.clone()`), then pass the compiled `WebAssembly.Module` to `init` once glue/fonts/shaders settle. Overlap `Renderer::new` and `await_vehicles` with `futures::join!` (keeping `offer_vehicles()` before any tank builds). If deferring `soundFile()` past `sloppy:first-frame` (e.g. `requestIdleCallback`), guarantee `Audio::new()` on GO synthesizes any unfinished sounds synchronously so the first shot is never silent (see `declined-improvements.md`).
- **Invariants & measurement:** Keep WebGPU → WebGL fallback, `sloppy:*` marks, and `webgl-check.mjs` passing. Measure `sloppy:*` marks on fast and throttled profiles in Chrome and Safari.

### 15. Cut permanent Wasm peak heap during asset decode, scenery `batch()`, and IndexedDB cache writes

- **Where:** `crates/desktop/src/assets.rs`, `crates/desktop/src/audio/web.rs`, `crates/desktop/src/bakes.rs`, `crates/core/src/models/batching.rs`, `crates/core/src/geometry/mesh.rs`, `crates/core/src/scene_codec.rs`, `src/geometry-store.ts`.
- **Cost:**
  - Because Wasm linear memory never shrinks, `assets::decode` + `color_image` copying `previews/tanks.webp` (1920×800 RGBA) into an `egui::ColorImage` permanently pins **6.14 MB** of Wasm heap, and `audio/web.rs` copies all 13 WAVs JS → Wasm → JS on GO.
  - `batching::batch` materializes a full intermediate `baked: Vec<Mesh>` (calling `to_non_indexed()`, inflating vertex count 1.5–3×) _before_ copying everything again into `merge_geometries`, doubling peak Wasm memory during scenery builds and bloating geometry-cache files and vertex buffers.
  - `geometry-store.ts` `writeFile` calls `files.getAll()` on **every** cache write, loading every stored multi-MB `Blob` (up to ~60 MB) out of IndexedDB just to check `record.version !== version`.
  - For Quarry soil, `bakes::Workers` spawns up to 4 workers (each instantiating the full Wasm module) and copies all 4 bands into a 16 MB JS `Uint8Array` on the main thread.
- **Proposed change:**
  - Upload `previews/tanks.webp`'s `ImageBitmap` directly to a native WebGPU/WebGL texture registered with egui (0 bytes in Wasm heap), and pass `sloppyFiles["audio/..."]` directly in JS without copying through Wasm.
  - Rewrite `batching::batch` as a two-pass pre-sized streaming merge (and evaluate keeping merged meshes indexed where compatible with `MeshData::append`); avoid per-part attribute `Vec` alloc/sort in `merge_geometries` when `attributes.is_empty()`; compare material fields before cloning in `vertex_material`.
  - Replace `files.getAll()` in `src/geometry-store.ts` with a tiny version sentinel record (only calling `files.clear()` when the sentinel version mismatches).
  - For Quarry soil, upload each worker's band directly with row offsets via `write_texture` (or cache the baked soil in IndexedDB under `SLOPPY_GEOMETRY_VERSION`).
- **Invariants & measurement:** Preserve `model_pins`, `fresh_processes_share_alike`, `sloppy_geometry_only` isolation (`bun run rust:geometry`), and `geometry-cache-check.mjs` warm-visit `WebAssembly.Memory` medians.
