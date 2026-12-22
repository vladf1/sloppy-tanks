// The harbor ground's wear, baked once into a texture over the arena
// (`effects::bakes::HARBOR_APRON_WEAR`) after `harbor_apron.wgsl`'s constants and
// helpers: for each texel, the layers of the concrete or asphalt there that vary
// slowly across the yard, as a color multiplier (rgb, over `APRON_WEAR_RANGE`) and a
// roughness (a). The ground's shader (`apron_ground`) multiplies its crisp per-pixel
// detail by it. Where a layer added light, it adds its share of a typical slab's
// albedo instead, and the dock tile's grain, which the bake does not sample, stands
// at its mean.

// A typical linear albedo of the bare slabs, for the few layers that add light.
const WEAR_ALBEDO = 0.33;
// Roughness of the bare concrete (`harbor_surfaces::APRON_ROUGHNESS`).
const WEAR_CONCRETE_ROUGHNESS = 0.92;

// What sun and salt have taken the whole yard to, over its concrete's own colour.
const WEAR_BLEACH = vec3f(1.03, 1.055, 1.1);

// Cracks no thinner than the bake resolves, metres.
const WEAR_CRACK = 0.07;
// Cut-out repairs in the asphalt, one to some cells of this grid, metres; the drips of
// parked trucks; and the lines single tyres leave along a lane.
const WEAR_PATCH_CELL = 8.5;
const WEAR_DRIP_CELL = 2.7;
const WEAR_TYRE_CELL = 0.66;
// The yards were poured in blocks of three slabs by three, some years apart.
const WEAR_POUR = 18.0;
// Each yard drains to a channel let into the slab joint at this |z|, between these |x|, and
// its half width; and the two ways vehicles take through a yard, as |x|, with half their
// gauge. All in metres, the same in the four yards.
const WEAR_DRAIN_Z = 24.0;
const WEAR_DRAIN_SPAN = vec2f(8.4, 46.0);
const WEAR_DRAIN_HALF = 0.22;
const WEAR_ROUTES = vec2f(22.6, 40.2);
const WEAR_GAUGE = 1.15;

// A wandering crack through the noise's middle level, `scale` metres between bends: 1 on
// its line, broken where a second noise runs low.
fn wear_crack(p: vec2f, scale: f32, seed: f32) -> f32 {
    let q = p / scale + seed;
    let ridge = apron_noise(q + (apron_noise(q * 3.1) - 0.5) * 0.24) + (apron_noise(p * 2.7 + seed) - 0.5) * 0.07;
    let line = 1.0 - smoothstep(0.35, 1.3, abs(ridge - 0.5) * scale / WEAR_CRACK * 0.8);
    return line * smoothstep(0.34, 0.5, apron_noise(p * 0.33 + seed * 1.7));
}

// The crazing of a failed patch of asphalt: 1 along the edges of a net of cells
// `size` metres across.
fn wear_crazing(p: vec2f, size: f32) -> f32 {
    let q = p / size;
    let cell = floor(q);
    var nearest = 9.0;
    var second = 9.0;
    for (var y = -1; y <= 1; y++) {
        for (var x = -1; x <= 1; x++) {
            let at = cell + vec2f(f32(x), f32(y));
            let d = length(q - at - 0.15 - 0.7 * apron_hash(at + 7.0).xy);
            second = min(second, max(d, nearest));
            nearest = min(nearest, d);
        }
    }
    return 1.0 - smoothstep(0.04, 0.2, second - nearest);
}

// Where the yard's ground has been worked hardest: 1 in a few bays some 15 m across,
// 0 over the rest.
fn wear_worked(p: vec2f) -> f32 {
    return smoothstep(0.55, 0.63, apron_noise(p / 17.0 + 41.0));
}

// Tyre scrub where vehicles swing round a lane crossing's corner: 1 on the pairs of dark
// arcs the inner and outer wheels leave, each corner with its own radius, strength and
// strays. The arcs run from lane to lane, over the corner of the slabs between.
fn wear_turning(p: vec2f, offsets: vec4f) -> f32 {
    let side = sign(offsets.xy);
    let from_corner = abs(offsets.xy) - offsets.zw;
    let corner = apron_hash(round((p - offsets.xy) * 0.25) + side * 3.0 + vec2f(67.0, 29.0));
    let radius = 4.6 + 2.6 * corner.x;
    let rel = from_corner - vec2f(radius);
    let d = length(rel);
    // Off the turn's quarter circle the scrub straightens out into the lane and fades.
    let span = (1.0 - smoothstep(-1.5, 2.5, rel.x)) * (1.0 - smoothstep(-1.5, 2.5, rel.y));
    if span <= 0.0 || d > radius + 9.0 {
        return 0.0;
    }
    let around = atan2(rel.y, rel.x);
    let waver = (apron_noise(vec2f(around * 2.6, corner.y * 40.0)) - 0.5) * 0.9;
    var arcs = 0.0;
    for (var i = 0; i < 3; i++) {
        let swing = apron_hash(vec2f(f32(i) * 5.0 + 1.0, floor(corner.z * 97.0)));
        let at = radius + 0.5 + 1.75 * f32(i) + swing.x * 1.1 + waver * (0.5 + swing.y);
        let near = min(abs(d - at), abs(d - at - 1.95));
        let half = 0.1 + 0.12 * swing.z;
        arcs = max(arcs, (1.0 - smoothstep(half, half + 0.16, near)) * mix(0.4, 1.0, swing.w)
            * smoothstep(0.3, 0.6, apron_noise(vec2f(around * 5.0 + swing.x * 30.0, f32(i) * 3.7)) + 0.12));
    }
    return arcs * span * mix(0.55, 1.0, corner.w);
}

// Drips under trucks parked at the containers' sides, 1.6 to 4.4 m off them: spots of
// oil strung close together where the engines stand, run into one stain in places.
fn wear_parked(p: vec2f, fixture: f32) -> f32 {
    let berth = smoothstep(1.2, 1.9, fixture) * (1.0 - smoothstep(4.4, 6.0, fixture));
    let stand = smoothstep(0.52, 0.64, apron_noise(p / 3.4 + 113.0));
    if berth * stand <= 0.0 {
        return 0.0;
    }
    var spots = 0.0;
    for (var i = 0; i < 2; i++) {
        let size = 0.62 + 0.55 * f32(i);
        let q = p / size + f32(i) * 17.3;
        let hash = apron_hash(floor(q) + vec2f(151.0, 47.0));
        let r = 0.12 + 0.3 * hash.z * hash.z;
        // Smeared one way or the other by tyres, and ragged: round dots all alike read as a
        // pattern.
        let smear = vec2f(1.0, 1.0 + 1.6 * fract(hash.w * 7.7));
        let spot = fract(q) - 0.3 - 0.4 * hash.xy;
        let d = length(select(spot, spot.yx, hash.z > 0.5) * smear) + (apron_noise(p * 6.0) - 0.5) * 0.3;
        spots = max(spots, (1.0 - smoothstep(r * 0.6, r + 0.05, d)) * step(0.6, hash.w));
    }
    let soaked = smoothstep(0.66, 0.82, apron_noise(p / 1.3 + 71.0) * 0.7 + stand * 0.3);
    return berth * stand * max(spots * 0.85, soaked * 0.75);
}

// Metres from `p` to the nearest cargo crate (x) and drum (y) as `harbor_layout` stands
// them; both are the same in all four quadrants, and the pairs of crates that plug the
// gaps between containers stand as one box. They can be destroyed, so what this lays
// down also reads as the mark they leave.
fn wear_standing(p: vec2f) -> vec2f {
    let q = abs(p);
    let crates = min(
        apron_box_distance(q, vec4f(4.0, 20.0, 1.5, 1.5)),
        apron_box_distance(q, vec4f(30.0, 22.0, 3.15, 1.5)),
    );
    return vec2f(crates, length(q - vec2f(24.0, 22.0)) - 0.45);
}

fn wear_tint(k: vec3f, w: f32) -> vec3f {
    return mix(vec3f(1.0), k, w);
}

// The concrete's wear at `p`: grime washed into the joints and banked against cover,
// old stains weathered pale inside a dark tide line, ghosts of removed bay paint,
// rubber arcs where straddle carriers turn, tyre dirt cut across the lane corners,
// the prints of containers lifted away, rusty castings, fresh oil with a wet core,
// soaked slabs and salt bloom along the foot of the wall.
fn wear_concrete(p: vec2f, grime: f32, mottle: f32, offsets: vec4f, fixture: vec2f, outside: f32) -> vec4f {
    let lane_edge = min(abs(offsets.x) - offsets.z, abs(offsets.y) - offsets.w);
    let slab_uv = p / APRON_SLAB;
    let cell = floor(slab_uv);
    let to_edge = (0.5 - abs(fract(slab_uv) - 0.5)) * APRON_SLAB;
    let edge = min(to_edge.x, to_edge.y);
    let slab = apron_cell_hash(cell + vec2f(17.0, 5.0));
    // Poured on its own day, each slab is a shade of its own, and a few stand out: broken
    // up and poured again in new grey concrete, or left from the first apron, dark and
    // brown with it.
    let era = apron_cell_hash(cell + vec2f(139.0, 77.0));
    var m = WEAR_BLEACH * grime * mix(0.985, 1.015, slab.w);
    if era.x > 0.95 {
        m = m * mix(vec3f(0.945, 0.965, 0.995), vec3f(0.975, 0.995, 1.025), era.y);
    } else if era.x < 0.05 {
        m = m * mix(vec3f(0.9, 0.89, 0.88), vec3f(0.945, 0.935, 0.92), era.y);
    }
    // The pours' ages: most of the yard warm and worn, some blocks older, browner and darker,
    // some new, paler and greyer. Blocks this wide read as history; single slabs as a board.
    let pour = apron_hash(floor(p / WEAR_POUR) + vec2f(19.0, 43.0));
    if pour.x > 0.68 {
        m = m * mix(vec3f(1.03, 1.06, 1.1), vec3f(0.99, 1.02, 1.06), pour.y);
    } else if pour.x < 0.4 {
        m = m * mix(vec3f(0.81, 0.8, 0.785), vec3f(0.87, 0.86, 0.845), pour.y);
    }
    var roughness = WEAR_CONCRETE_ROUGHNESS;
    // Ghosts of bay lines ground off when the yard was re-marked.
    let ghost_cell = floor(p / APRON_GHOST_CELL);
    let ghost_hash = apron_hash(ghost_cell + vec2f(23.0, 51.0));
    let ghost_local = p - (ghost_cell + 0.5) * APRON_GHOST_CELL;
    let ghost_along_x = ghost_hash.x > 0.5;
    let ghost_run = select(ghost_local.y, ghost_local.x, ghost_along_x);
    let ghost_across = select(ghost_local.x, ghost_local.y, ghost_along_x) - (ghost_hash.y - 0.5) * 6.0;
    let ghost = (1.0 - smoothstep(0.06, 0.1, abs(ghost_across))) * step(abs(ghost_run), 1.5 + 3.0 * ghost_hash.z)
        * step(0.62, ghost_hash.w) * smoothstep(0.3, 0.6, apron_noise(p * 1.3 + 4.0) + 0.2);
    m = m * wear_tint(vec3f(1.08, 1.07, 1.03) + 0.012 / WEAR_ALBEDO, ghost * 0.55);
    // Grime washed into the sawn joints.
    let fringe = (1.0 - smoothstep(0.0, 0.38 + mottle * 0.4, edge)) * (0.45 + mottle);
    m = m * wear_tint(vec3f(0.66, 0.62, 0.56), fringe * 0.28);
    // The joints themselves, packed dark with dirt over most of their length: the slabs'
    // outline is what the eye reads from the gameplay camera.
    let packed = smoothstep(0.3, 0.55, apron_noise(p * 0.45 + 29.0));
    m = m * wear_tint(vec3f(0.34, 0.31, 0.27), (1.0 - smoothstep(0.035, 0.13, edge)) * mix(0.14, 0.54, packed));
    // Grit swept into the joints and left there in drifts, on one side more than the other.
    let drift = smoothstep(0.5, 0.72, apron_noise(p * 0.8 + 53.0));
    let grit = (1.0 - smoothstep(0.05, 0.2 + 0.4 * drift, edge + (apron_noise(p * 4.4 + 3.0) - 0.5) * 0.2)) * drift;
    m = m * wear_tint(vec3f(0.5, 0.45, 0.38), grit * 0.5);
    // A few slabs have cracked right across, and grit packs the crack.
    // Damage gathers where the yard works hardest, in a few bays along the lanes, and
    // leaves the ground between them quiet.
    let worked = wear_worked(p) * (1.0 - smoothstep(4.0, 11.0, lane_edge));
    if slab.z > 0.86 {
        let crack = wear_crack(p, 5.5, 13.0 + slab.x * 30.0);
        m = m * mix(1.0, mix(0.68, 0.45, worked), crack);
    } else if slab.z > 0.8 && worked > 0.5 {
        // Others were broken out and patched: a rectangle of newer or older concrete
        // inside a saw cut.
        let patch_half = 1.1 + 1.1 * slab.xy;
        let patch_rel = abs((fract(slab_uv) - 0.5) * APRON_SLAB - (slab.yw - 0.5) * 1.6) - patch_half;
        let patch_d = max(patch_rel.x, patch_rel.y) + (apron_noise(p * 3.0) - 0.5) * 0.04;
        m = m * mix(1.0, select(0.9, 1.05, slab.w > 0.45) * mix(0.9, 1.1, apron_noise(p * 4.1 + 9.0)), 1.0 - smoothstep(-0.04, 0.03, patch_d));
        m = m * (1.0 - 0.2 * (1.0 - smoothstep(0.02, 0.09, abs(patch_d))) * smoothstep(0.25, 0.6, apron_noise(p * 1.9 + 5.0)));
    }
    // Corners broken off where wheels cross the joints: a crack cutting the corner, the
    // piece inside it sunk and dirtier, its edge spalled ragged.
    let corner_hash = apron_cell_hash(floor(slab_uv + 0.5) * 2.0 + step(vec2f(0.5), fract(slab_uv)) + vec2f(211.0, 83.0));
    if corner_hash.x > 0.86 {
        let reach = 0.45 + 0.9 * corner_hash.y;
        let cut = to_edge.x * mix(0.7, 1.3, corner_hash.z) + to_edge.y * mix(1.3, 0.7, corner_hash.z)
            + (apron_noise(p * 2.6) - 0.5) * 0.4 + (apron_noise(p * 8.0) - 0.5) * 0.12 - reach;
        let piece = 1.0 - smoothstep(-0.05, 0.03, cut);
        m = m * mix(1.0, mix(0.7, 0.86, corner_hash.w), piece) * (1.0 - 0.6 * (1.0 - smoothstep(0.02, 0.09, abs(cut))));
    }
    // Chips spalled out of the joints' arrises.
    let spall = smoothstep(0.66, 0.78, apron_noise(p * 3.4 + 61.0)) * (1.0 - smoothstep(0.03, 0.17, edge));
    m = m * mix(1.0, 0.56, spall);
    // Grit and old weathering: pale scoured speckle over darker, algae-dull ground.
    let speckle = apron_noise(p * 6.5 + 19.0) * 0.6 + apron_noise(p * 2.9 + 47.0) * 0.4;
    m = m * mix(0.96, 1.03, smoothstep(0.25, 0.75, speckle));
    // Run-off stains: broad damp shapes, dark within a darker tide line.
    // They spread over several slabs at once, and leave whole stretches between them clean.
    let stain_level = apron_noise(p / 11.0 + 87.0) * 0.74 + apron_noise(p / 2.3 + 23.0) * 0.2 + apron_noise(p * 1.4) * 0.06;
    let stained = smoothstep(0.6, 0.64, stain_level);
    let tide = smoothstep(0.585, 0.605, stain_level) * (1.0 - smoothstep(0.605, 0.65, stain_level));
    m = m * wear_tint(vec3f(0.7, 0.69, 0.68), stained * mix(0.6, 0.85, worked)) * wear_tint(vec3f(0.6, 0.56, 0.5), tide * mix(0.4, 0.6, worked));
    roughness = mix(roughness, 0.8, stained * 0.6);
    // Old stains: rust washed off steel, an old diesel spill or lime leached out
    // of the concrete, weathered pale at their heart and dark at their tide line.
    let old_cell = floor(p / APRON_OLD_STAIN_CELL);
    let old_hash = apron_hash(old_cell + vec2f(71.0, 13.0));
    let old_at = (old_cell + 0.25 + 0.5 * old_hash.xy) * APRON_OLD_STAIN_CELL;
    let old_dir = vec2f(cos(old_hash.w * 6.283), sin(old_hash.w * 6.283));
    let old_kind = fract(old_hash.y * 5.3 + old_hash.w * 2.1);
    let rusty = old_kind > 0.62;
    let has_old = step(fract(old_hash.x * 7.3 + old_hash.y * 3.1), 0.55);
    if has_old != 0.0 {
        let old_stretch = select(1.0 + 1.8 * fract(old_hash.z * 3.7), 2.8 + 2.2 * fract(old_hash.z * 3.7), rusty);
        let old_shape = apron_blotch(p, old_at, old_dir, old_stretch, select(1.4 + 2.6 * old_hash.z, 0.9 + 1.4 * old_hash.z, rusty),
            (apron_noise(p * 0.7 + old_hash.xy * 30.0) - 0.5) * 0.9);
        let old_stain = 1.0 - smoothstep(0.55, 1.0, old_shape);
        let old_line = smoothstep(0.75, 0.92, old_shape) * (1.0 - smoothstep(0.92, 1.05, old_shape));
        var old_tint = select(vec3f(1.07, 1.05, 1.0), vec3f(0.74, 0.74, 0.75), old_kind < 0.3);
        var old_rim = vec3f(0.66, 0.62, 0.57);
        if rusty && old_stain > 0.0 {
            // Drawn out along the way the water ran off, in rivulets with a dark
            // core and a pale orange fringe, never one even tinted wash.
            let old_rel = p - old_at;
            let run_u = dot(old_rel, old_dir);
            let run_v = dot(old_rel, vec2f(-old_dir.y, old_dir.x));
            let rivulets = apron_noise(vec2f(run_v * 4.6, run_u * 0.3) + old_hash.xy * 50.0);
            let core = (1.0 - smoothstep(0.05, 0.7, old_shape)) * smoothstep(0.42, 0.72, rivulets);
            old_tint = mix(vec3f(0.95, 0.8, 0.66), vec3f(0.5, 0.31, 0.19), core) * mix(0.86, 1.08, rivulets);
            old_rim = vec3f(0.84, 0.66, 0.5);
        }
        m = m * wear_tint(old_tint, old_stain * select(0.45, 0.7, rusty));
        m = m * wear_tint(old_rim, old_line * select(0.6, 0.35, rusty) + old_stain * 0.15);
    }
    // A few slabs soaked dark by years of drips where machines stood.
    let soaked = step(0.9, slab.y) * smoothstep(0.2, 0.7, apron_noise(p / 2.3 + slab.zw * 11.0) + 0.25);
    m = m * wear_tint(vec3f(0.62, 0.56, 0.5), soaked * 0.3);
    roughness = mix(roughness, 0.8, soaked * 0.5);
    // The print of a container that stood here: the ground under it kept clean of
    // the yard's grime, dirt banked along its sides and rust squares where its
    // castings stood.
    let print_cell = floor(p / APRON_FOOTPRINT_CELL);
    let print_hash = apron_hash(print_cell + vec2f(13.0, 61.0));
    if print_hash.w > 0.5 {
        let half_length = select(APRON_FOOTPRINT_HALF_LENGTHS.x, APRON_FOOTPRINT_HALF_LENGTHS.y, print_hash.z > 0.45);
        let along_x = print_hash.y > 0.5;
        let half = select(vec2f(APRON_FOOTPRINT_HALF_WIDTH, half_length), vec2f(half_length, APRON_FOOTPRINT_HALF_WIDTH), along_x);
        let centre = (print_cell + 0.5 + (print_hash.xy - 0.5) * 0.35) * APRON_FOOTPRINT_CELL;
        // Clear of the lanes, the yard's edge and the containers standing now.
        let lanes = apron_lane_offsets(centre);
        let clear = step(half.x + 0.6, abs(lanes.x) - lanes.z) * step(half.y + 0.6, abs(lanes.y) - lanes.w)
            * step(max(abs(centre.x) + half.x, abs(centre.y) + half.y), APRON_ARENA - 2.0)
            * smoothstep(0.5, 1.5, fixture.x);
        if clear > 0.0 {
            let rel = p - centre;
            let q = abs(rel) - half;
            let box_d = max(q.x, q.y);
            let fray = (apron_noise(p * 3.3) - 0.5) * 0.08;
            let inside = (1.0 - smoothstep(-0.12, 0.02, box_d + fray)) * clear;
            let rim_d = (box_d - 0.05 + fray) * (1.0 / 0.11);
            let rim = exp(-rim_d * rim_d) * clear * smoothstep(0.25, 0.6, apron_noise(p * 1.7 + 9.0) + 0.2);
            let corner = sign(rel) * (half - 0.1);
            let to_corner = abs(rel - corner);
            let casting_d = max(to_corner.x, to_corner.y);
            let casting = max(
                1.0 - smoothstep(0.07, 0.1, casting_d),
                (1.0 - smoothstep(0.1, 0.32 + mottle * 0.2, casting_d)) * 0.45 * smoothstep(0.35, 0.65, mottle),
            ) * clear;
            m = m * wear_tint(vec3f(1.03, 1.03, 1.02) / max(grime, 0.5), inside * 0.3);
            m = m * wear_tint(vec3f(0.6, 0.55, 0.48), rim * 0.6);
            m = m * wear_tint(vec3f(0.62, 0.36, 0.2), casting * 0.8);
        }
    }
    // Tyre dirt cut across the corners where trucks swing off a lane.
    let corner_dirt = (1.0 - smoothstep(0.0, 2.4, lane_edge)) * 0.72;
    m = m * wear_tint(vec3f(0.58, 0.54, 0.49), corner_dirt * 0.6);
    // Straddle carriers working the bays: pairs of broad wheel paths running with
    // the nearest lane, polished dark and grimy, in and out along their runs.
    let track_along_z = abs(offsets.x) - offsets.z < abs(offsets.y) - offsets.w;
    let track_across = select(p.y, p.x, track_along_z);
    let track_run = select(p.x, p.y, track_along_z);
    let track_cell = floor(track_across / APRON_TRACK_CELL);
    let track_hash = apron_hash(vec2f(track_cell, select(3.0, 7.0, track_along_z)));
    let track_centre = (track_cell + 0.3 + 0.4 * track_hash.x) * APRON_TRACK_CELL;
    let track_off = abs(abs(track_across - track_centre) - (1.5 + 0.5 * track_hash.y)) / (0.42 + 0.3 * track_hash.z);
    let track_clear = smoothstep(1.0, 2.5, fixture.x);
    let tracks = exp(-track_off * track_off) * step(0.25, track_hash.w) * track_clear * 0.71
        * smoothstep(0.2, 0.5, apron_noise(vec2f(track_run / 13.0, track_cell * 3.1 + 0.5)));
    m = m * wear_tint(vec3f(0.46, 0.44, 0.42), tracks * 0.85);
    roughness = mix(roughness, 0.8, tracks * 0.6);
    // Rubber and diesel soot polished into the slabs where trucks swing off a lane
    // into the bays: broad bands running with the lane, darkest beside it.
    let pull_off = max(lane_edge, 0.0);
    if pull_off < APRON_POLISH_REACH {
        let band = apron_noise(vec2f(track_run / 19.0, track_across / 4.5) + 41.0);
        let tyre = apron_noise(vec2f(track_run / 7.0, track_across * 2.1) + 3.0);
        let polish = (1.0 - smoothstep(0.6, APRON_POLISH_REACH, pull_off + (mottle - 0.5) * 2.0))
            * smoothstep(0.38, 0.68, band) * mix(0.55, 1.0, smoothstep(0.35, 0.75, tyre)) * track_clear;
        m = m * wear_tint(vec3f(0.6, 0.58, 0.56), polish * 0.65);
        roughness = mix(roughness, 0.82, polish * 0.5);
    }
    // Grime banked against the fixed cover, and rust where containers stand on
    // their castings.
    let banked = (1.0 - smoothstep(0.0, 1.6 + mottle * 1.4, fixture.x)) * smoothstep(0.35, 0.6, mottle);
    m = m * wear_tint(vec3f(0.66, 0.6, 0.52), banked * 0.5);
    m = m * wear_tint(vec3f(0.85, 0.55, 0.34), fixture.y * 0.75);
    // Rubber arcs left by turning straddle carriers: a pair of wheel tracks on a
    // circle, fading in and out along it.
    let scuff_cell = floor(p / APRON_SCUFF_CELL);
    let scuff_hash = apron_hash(scuff_cell + vec2f(91.0, 37.0));
    if fract(scuff_hash.z * 5.7) >= 0.5 {
        let scuff_at = (scuff_cell + 0.5 + (scuff_hash.xy - 0.5) * 0.15) * APRON_SCUFF_CELL;
        let scuff_radius = 3.0 + 2.6 * scuff_hash.z;
        let scuff_rel = p - scuff_at;
        let scuff_d = length(scuff_rel);
        let scuff_dir = vec2f(cos(scuff_hash.w * 6.283), sin(scuff_hash.w * 6.283));
        let scuff_span = smoothstep(0.45, 0.9, dot(scuff_rel / max(scuff_d, 1e-3), scuff_dir));
        let inner_track = (scuff_d - scuff_radius) * (1.0 / 0.2);
        let outer_track = (scuff_d - scuff_radius - 1.7) * (1.0 / 0.2);
        let scuff = (exp(-inner_track * inner_track) + exp(-outer_track * outer_track)) * scuff_span
            * smoothstep(0.3, 0.7, apron_noise(vec2f(scuff_d * 4.0, atan2(scuff_rel.y, scuff_rel.x) * 9.0)) + 0.3);
        m = m * wear_tint(vec3f(0.38, 0.37, 0.36), clamp(scuff, 0.0, 1.0) * 0.72);
        roughness = mix(roughness, 0.82, clamp(scuff, 0.0, 1.0));
    }
    // The ways through the yard: two wheel paths a tank's width apart, rubbed dark and
    // smooth, weaving a little and thinning out between the bays.
    let q = abs(p);
    let quarter = select(0.0, 1.0, p.x > 0.0) + select(0.0, 2.0, p.y > 0.0);
    let route = select(WEAR_ROUTES.x, WEAR_ROUTES.y, q.x > (WEAR_ROUTES.x + WEAR_ROUTES.y) * 0.5);
    let route_off = q.x - route + (apron_noise(vec2f(p.y / 11.0, route + quarter * 7.0)) - 0.5) * 2.2;
    let path = (abs(route_off) - WEAR_GAUGE) * (1.0 / 0.28);
    let passed = smoothstep(0.28, 0.62, apron_noise(vec2f(p.y / 12.0, route * 3.0 + quarter * 5.0)));
    let paths = (exp(-path * path) * mix(0.15, 1.0, passed) + (1.0 - smoothstep(0.9, 2.6, abs(route_off))) * 0.28)
        * smoothstep(0.3, 1.2, fixture.x);
    m = m * wear_tint(vec3f(0.4, 0.375, 0.345), clamp(paths, 0.0, 1.0) * 0.68 * mix(0.8, 1.1, mottle));
    roughness = mix(roughness, 0.8, clamp(paths, 0.0, 1.0) * 0.6);
    // Two cut-outs, in opposite yards: one made good in cold-lay asphalt, a plain bay
    // between the saw's cuts; one in new concrete, an L that starts from a slab joint. Each
    // keeps the yard's own dirt and has a grain of its own.
    if quarter == 0.0 || quarter == 3.0 {
        let tarred = quarter == 0.0;
        let mend_at = q - select(vec2f(12.0, 30.0), vec2f(14.6, 32.2), tarred);
        let mend_bay = abs(mend_at - select(vec2f(1.5, 1.1), vec2f(1.7, 1.15), tarred)) - select(vec2f(1.5, 1.1), vec2f(1.7, 1.15), tarred);
        let mend_leg = abs(mend_at - vec2f(0.65, 2.2)) - vec2f(0.65, 1.7);
        let mend_d = min(max(mend_bay.x, mend_bay.y), select(max(mend_leg.x, mend_leg.y), 1e3, tarred));
        let ragged = (apron_noise(p * 2.3 + 15.0) - 0.5) * 0.24 + (apron_noise(p * 6.1 + 33.0) - 0.5) * 0.14;
        let own_grain = mix(0.86, 1.12, apron_noise(p * 4.3 + 61.0)) * mix(0.97, 1.03, apron_noise(vec2f(p.x * 0.7, p.y * 5.0)));
        let filled = 1.0 - smoothstep(-0.05, 0.04, mend_d + select(0.02, 0.35, tarred) * ragged);
        m = m * wear_tint(select(vec3f(1.05, 1.08, 1.12), vec3f(0.56, 0.555, 0.56), tarred) * own_grain, filled * 0.9);
        // Tar squeezed out over the cut by a hand's width here and there, and the saw's own
        // hairline, run on past the corners.
        let tar = (1.0 - smoothstep(0.04, 0.14, abs(mend_d + ragged * 0.6))) * smoothstep(0.3, 0.6, apron_noise(p * 1.6 + 27.0));
        let sawn = select(1e3, abs(mend_bay.x), mend_bay.y < 0.4);
        let sawn_across = select(1e3, abs(mend_bay.y), mend_bay.x < 0.4);
        let hairline = 1.0 - smoothstep(0.01, 0.08, min(sawn, sawn_across));
        m = m * (1.0 - tar * select(0.25, 0.62, tarred)) * (1.0 - hairline * 0.24);
        roughness = mix(roughness, 0.86, filled);
    }
    // The drain channel: a dark cast grating between pale new kerbs, and the dirt that rain
    // leaves on its way there.
    let drain_x = min(q.x - WEAR_DRAIN_SPAN.x, WEAR_DRAIN_SPAN.y - q.x);
    if drain_x > 0.0 {
        let drain_d = abs(q.y - WEAR_DRAIN_Z);
        let runs = apron_noise(vec2f(p.x * 1.7, quarter * 9.0 + 3.0));
        m = m * wear_tint(vec3f(0.62, 0.57, 0.5), (1.0 - smoothstep(0.2, 0.5 + 1.8 * runs, drain_d)) * 0.6 * smoothstep(0.42, 0.68, runs));
        m = mix(m, vec3f(0.98, 0.99, 1.0) * mix(0.8, 1.0, runs), (1.0 - smoothstep(0.4, 0.5, drain_d)) * 0.25);
        // Cast in lengths of a metre and a half, a bar of light between them.
        let bar = smoothstep(0.03, 0.1, abs(fract(p.x / 1.5) - 0.5) * 1.5);
        // Silted level with the slabs over much of its length: open and dark only in short
        // stretches, never one ruled band across the yard.
        let open = smoothstep(0.5, 0.66, apron_noise(vec2f(p.x / 2.6, quarter * 17.0 + 1.0)));
        let channel = (1.0 - smoothstep(WEAR_DRAIN_HALF - 0.05, WEAR_DRAIN_HALF + 0.05, drain_d)) * mix(0.22, 0.85, open);
        m = mix(m, vec3f(0.33, 0.32, 0.305) * mix(0.8, 1.15, runs) * mix(1.4, 1.0, bar), channel);
        roughness = mix(roughness, 0.7, channel);
    }
    let parked = wear_parked(p, fixture.x);
    m = m * wear_tint(vec3f(0.3, 0.28, 0.26), parked * 0.8);
    roughness = mix(roughness, 0.72, parked);
    // One leak a yard drove off dripping: the pool where the truck stood, then a long broken
    // trail or two after it, wandering as it went.
    let leak = apron_hash(vec2f(quarter * 5.0 + 3.0, 207.0));
    let leak_at = select(vec2f(16.0 + 6.0 * leak.x, 27.0 + 3.0 * leak.y), vec2f(37.5 + 4.0 * leak.x, 8.0 + 8.0 * leak.y), p.x > 0.0);
    let leak_u = q.y - leak_at.y;
    let leak_v = q.x - leak_at.x - leak_u * (leak.z - 0.5) * 0.5 + (apron_noise(vec2f(leak_u * 0.45, quarter * 11.0)) - 0.5) * 1.1 * smoothstep(0.0, 1.5, leak_u);
    let leak_d = min(abs(leak_v), abs(leak_v - 0.3 - leak_u * 0.09) + 1e3 * step(leak.w, 0.4));
    let leak_drops = smoothstep(0.34, 0.5, apron_noise(vec2f(leak_u * 1.7, quarter * 13.0 + 5.0)));
    let leak_trail = (1.0 - smoothstep(0.07, 0.2, leak_d)) * step(0.0, leak_u) * (1.0 - smoothstep(3.5, 9.0, leak_u)) * leak_drops;
    let leak_pool = 1.0 - smoothstep(0.35, 0.7, length(vec2f(leak_v, leak_u * 0.6)) + (apron_noise(p * 2.7) - 0.5) * 0.5);
    let leaked = max(leak_trail * 0.8, leak_pool);
    m = m * wear_tint(vec3f(0.26, 0.245, 0.23), leaked * 0.85);
    roughness = mix(roughness, 0.7, leaked);
    // Fresh oil: a spill in some cells (more of them beside the containers, where
    // handlers park), dark and still wet at its core with a thin-film sheen, and a
    // drip trailing off it.
    let stain_cell = floor(p / APRON_STAIN_CELL);
    let spill = apron_hash(stain_cell + vec2f(5.0, 29.0));
    let near_cover = 1.0 - smoothstep(1.0, 7.0, fixture.x);
    if fract(spill.x * 13.7 + spill.y * 7.1) <= 0.05 + 0.28 * near_cover {
        let spill_at = (stain_cell + 0.2 + 0.6 * spill.xy) * APRON_STAIN_CELL;
        let spill_dir = vec2f(cos(spill.w * 6.283), sin(spill.w * 6.283));
        let spill_radius = 0.25 + 0.9 * spill.z * spill.z;
        let shape = apron_blotch(p, spill_at, spill_dir, 1.4 + 1.5 * fract(spill.w * 9.7), spill_radius,
            (apron_noise(p * 1.9 + spill.xy * 40.0) - 0.5) * 0.9 + (apron_noise(p * 5.3 + spill.xy * 40.0) - 0.5) * 0.5);
        let drip_at = spill_at + spill_dir * spill_radius * (1.6 + spill.y);
        let drip = apron_blotch(p, drip_at, spill_dir, 1.0, 0.12 + 0.12 * spill.x, (apron_noise(p * 6.0) - 0.5) * 0.5);
        let oil = max(1.0 - smoothstep(0.55, 1.0, shape), (1.0 - smoothstep(0.6, 1.0, drip)) * 0.8);
        let oil_core = 1.0 - smoothstep(0.0, 0.7, shape);
        // A thin film's colours brighten the dark oil a little; they never darken
        // it into a ring.
        let film = smoothstep(0.2, 0.42, shape) * (1.0 - smoothstep(0.42, 0.62, shape));
        let film_tint = 0.9 + 0.3 * cos(6.283 * (shape * 2.6 + vec3f(0.0, 0.33, 0.67)));
        m = m * wear_tint(vec3f(0.24, 0.23, 0.22), oil * mix(0.55, 0.8, spill.z));
        m = m * wear_tint(film_tint * 1.25, film * 0.3);
        m = m * (1.0 - oil_core * 0.5);
        // Oil soaked into dusty concrete is a dark stain with a faint sheen, not a
        // mirror.
        roughness = mix(roughness, 0.72, oil);
        roughness = mix(roughness, 0.66, oil_core);
    }
    // Salt bloom from the spray along the foot of the boundary wall.
    let salt_reach = 1.0 - smoothstep(0.0, 2.2 + mottle * 2.0, -outside - 0.8);
    if salt_reach > 0.0 {
        let salt = salt_reach * smoothstep(0.45, 0.7, apron_noise(p * 0.9 + 17.0));
        m = m * wear_tint(vec3f(1.12, 1.12, 1.1) + 0.03 / WEAR_ALBEDO, salt * 0.45);
    }
    return vec4f(m, roughness);
}

// An asphalt lane's wear at `p`, `across` metres from its centre line: the binder
// oxidised paler and browner where the traffic thins and ravelled at the edges,
// each relaid section its own age, wheel paths a shade darker, darkest before a
// crossing, single tyres' lines, cracks and crazing, cut-out repairs and oil spots.
fn wear_asphalt(p: vec2f, along_z: bool, grime: f32, mottle: f32, offsets: vec4f, fixture: vec2f) -> vec4f {
    let across = select(offsets.y, offsets.x, along_z);
    let half = select(offsets.w, offsets.z, along_z);
    let lane_along = select(p.x, p.y, along_z);
    // The wheel paths weave with the drivers and fade out for stretches, each side of the
    // lane on its own: ruled straight and even they read as stripes from the air.
    let side = select(0.0, 1.0, across > 0.0) + select(0.0, 5.0, along_z);
    let weave = (apron_noise(vec2f(lane_along / 8.5, side * 9.1 + 2.3)) - 0.5) * 1.3;
    let polish = smoothstep(0.3, 0.72, apron_noise(vec2f(lane_along / 5.2, across * 0.55 + side * 7.7)));
    let traffic = apron_traffic(across + weave, half) * vec2f(mix(0.1, 1.15, polish), 1.0);
    let worn = apron_noise(p / 11.0 + 5.0);
    let ravel = smoothstep(half - 1.1, half - 0.15, abs(across)) * (0.5 + 0.5 * mottle);
    // Lines of rubber laid by single tyres: narrow, wandering a little with the
    // drivers, each its own width and strength and coming and going along the lane,
    // thickest on the wheel paths.
    let steer = across + (apron_noise(vec2f(lane_along / 17.0, 3.7)) - 0.5) * 1.3 + weave * 0.5;
    let tyre_cell = floor(steer / WEAR_TYRE_CELL);
    let tyre_hash = apron_hash(vec2f(tyre_cell + 31.0, floor(lane_along / 41.0) + select(9.0, 23.0, along_z)));
    let tyre_off = abs(steer - (tyre_cell + 0.3 + 0.4 * tyre_hash.x) * WEAR_TYRE_CELL);
    let tyre_half = 0.05 + 0.08 * tyre_hash.y;
    let tyre_runs = smoothstep(0.46, 0.62, apron_noise(vec2f(lane_along / 3.8, tyre_cell * 7.3 + 1.5)) + traffic.x * 0.12);
    let tyre = (1.0 - smoothstep(tyre_half * 0.6, tyre_half + 0.05, tyre_off)) * tyre_runs * step(0.4, tyre_hash.z + traffic.x * 0.3)
        * mix(0.35, 1.0, tyre_hash.w) * mix(0.7, 1.0, apron_noise(vec2f(across * 14.0, lane_along * 1.1)));
    // Oil dripped down the middle of each traffic half, spot by spot.
    let drip_cell = floor(p / WEAR_DRIP_CELL);
    let drip_hash = apron_hash(drip_cell + vec2f(57.0, 19.0));
    var drips = 0.0;
    let worked = wear_worked(p);
    if drip_hash.w > 0.94 - traffic.y * 0.12 - worked * 0.35 {
        let drip_at = (drip_cell + 0.25 + 0.5 * drip_hash.xy) * WEAR_DRIP_CELL;
        let drip_shape = length(p - drip_at) / (0.1 + 0.34 * drip_hash.z * drip_hash.z) + (apron_noise(p * 5.0) - 0.5) * 0.9;
        drips = 1.0 - smoothstep(0.55, 1.15, drip_shape);
    }
    let lane_centre = select(p.y - offsets.y, p.x - offsets.x, along_z);
    let lane_seed = apron_cell_hash(vec2f(lane_centre, 71.0));
    let section = apron_cell_hash(vec2f(floor(lane_along / APRON_SECTION + lane_seed.x), lane_centre * 0.37 + 5.0));
    let oxidised = clamp(worn * (1.0 - traffic.x * 0.7) + (section.y - 0.5) * 0.6, 0.0, 1.0);
    var m = mix(0.88, 1.1, section.x) * mix(vec3f(0.96), vec3f(1.3, 1.285, 1.25), oxidised) * mix(1.0, 1.2, ravel) * grime;
    // Braking and pulling away polish the wheel paths hardest in the last stretch
    // before a crossing lane.
    let crossing_off = select(offsets.x, offsets.y, along_z);
    let crossing_half = select(offsets.z, offsets.w, along_z);
    let braking = 1.0 - smoothstep(0.0, 9.0, abs(crossing_off) - crossing_half);
    m = m * mix(1.0, 0.93, traffic.x) * mix(1.0, 0.88, braking * traffic.x);
    // Cracks: long ones wandering down the lane, crazing where its base has failed.
    let failed = smoothstep(0.76, 0.86, apron_noise(p / 4.3 + 71.0));
    var cracks = wear_crack(p, 4.6, 29.0) * step(0.3, section.w);
    if failed > 0.0 {
        cracks = max(cracks, wear_crazing(p + (apron_noise(p * 2.3) - 0.5) * 0.35, 0.52) * failed * 0.6);
    }
    m = m * mix(1.0, mix(0.72, 0.52, worked), cracks);
    // Repairs cut square into the lane: fresh black asphalt or an old grey one, tar
    // run round the saw cut.
    let patch_uv = vec2f(lane_along, across + half) / WEAR_PATCH_CELL;
    let patch_cell = floor(patch_uv);
    let patch_hash = apron_hash(patch_cell + vec2f(lane_centre * 0.7 + 3.0, select(131.0, 57.0, along_z)));
    if patch_hash.w > 0.3 && wear_worked((patch_cell + 0.5) * WEAR_PATCH_CELL + lane_centre) > 0.5 {
        let patch_half = vec2f(1.6 + 1.9 * patch_hash.z, 0.8 + 0.8 * fract(patch_hash.z * 7.3));
        let patch_rel = abs((patch_uv - patch_cell - 0.3 - 0.4 * patch_hash.xy) * WEAR_PATCH_CELL) - patch_half
            + (apron_noise(p * 3.0) - 0.5) * 0.05;
        let patch_d = max(patch_rel.x, patch_rel.y);
        let fresh = fract(patch_hash.x * 9.1) > 0.4;
        let patch_in = 1.0 - smoothstep(-0.04, 0.03, patch_d);
        m = mix(m, vec3f(select(1.2, 0.72, fresh)) * grime, patch_in * 0.85);
        m = m * (1.0 - 0.3 * (1.0 - smoothstep(0.03, 0.1, abs(patch_d))));
    }
    m = m * wear_tint(vec3f(0.5, 0.49, 0.48), tyre * 0.75);
    m = m * wear_tint(vec3f(0.36, 0.35, 0.34), drips * 0.85);
    m = m * mix(0.9, 1.1, smoothstep(0.25, 0.75, apron_noise(p * 5.5 + 11.0)));
    m = m * wear_tint(vec3f(0.85, 0.55, 0.34), fixture.y * 0.5);
    var roughness = mix(0.9, 0.82, oxidised);
    roughness = mix(roughness, 0.76, traffic.x * 0.8);
    roughness = mix(roughness, 0.74, tyre);
    roughness = mix(roughness, 0.7, drips);
    // The drainage channel along the open edges is precast concrete: the lane's
    // binder and traffic stop at it, its dirt shades it.
    let edge_d = half - abs(across);
    let open_edge = smoothstep(0.0, 0.25, abs(crossing_off) - crossing_half);
    let gutter = (1.0 - smoothstep(APRON_GUTTER - 0.06, APRON_GUTTER + 0.06, edge_d)) * open_edge;
    let channel = grime * mix(0.72, 1.0, smoothstep(0.3, 0.7, mottle));
    m = mix(m, vec3f(channel), gutter);
    roughness = mix(roughness, WEAR_CONCRETE_ROUGHNESS, gutter);
    return vec4f(m, roughness);
}

@fragment
fn fs_bake(input: BakeOut) -> @location(0) vec4f {
    let p = (input.uv - 0.5) * APRON_WEAR_EXTENT;
    // The yard's mottling, its grime and its largest scale: whole bays bleached by
    // the sun and others darkened by years of traffic and run-off, held within a
    // few steps of value so the shadows stay the darkest thing on the yard.
    let mottle = apron_noise(p / 9.0) * 0.6 + apron_noise(p / 2.7 + 7.0) * 0.4;
    let broad = apron_noise(p / 43.0 + 3.0) * 0.65 + apron_noise(p / 15.0 + 8.0) * 0.35;
    let vast = apron_noise(p / 71.0 + 21.0) * 0.7 + apron_noise(p / 29.0 + 5.0) * 0.3;
    let grime = mix(0.93, 1.04, smoothstep(0.25, 0.75, mottle)) * mix(0.84, 1.1, smoothstep(0.28, 0.72, broad))
        * mix(0.84, 1.14, smoothstep(0.25, 0.75, vast));
    let offsets = apron_lane_offsets(p);
    let lane_edge = min(abs(offsets.x) - offsets.z, abs(offsets.y) - offsets.w);
    let fixture = apron_fixture(p, mottle);
    let outside = max(abs(p.x), abs(p.y)) - APRON_ARENA;
    // The lanes along x are laid over those along z where they cross.
    let along_x = abs(offsets.y) < offsets.w && abs(p.x) < APRON_LANE_REACH;
    let along_z = abs(offsets.x) < offsets.z && abs(p.y) < APRON_LANE_REACH;
    var wear = vec4f(0.0);
    if along_x || along_z {
        wear = wear_asphalt(p, !along_x, grime, mottle, offsets, fixture);
    } else {
        wear = wear_concrete(p, grime, mottle, offsets, fixture, outside);
    }
    // Rubber scrubbed off in the turns, over slabs and lanes alike.
    let turning = wear_turning(p, offsets);
    wear = vec4f(wear.rgb * wear_tint(vec3f(0.36, 0.35, 0.34), turning * select(0.7, 0.55, along_x || along_z)), mix(wear.a, 0.8, turning));
    // Contact occlusion against fixed cover and the boundary wall, and the damp
    // hollows that hold water after a shower, deepest as puddles: water lies only
    // where the yard is low, in the sawn joints, along the lanes' edges where the
    // camber drains, round the drain covers and at the foot of the wall.
    // Crates and drums shade less far out, and shade the line where they stand darkest.
    let standing = wear_standing(p);
    let near_standing = max(min(standing.x, standing.y), 0.0);
    let contact = max(
        // A tight dark line at the foot, where no light gets in, then quickly out into the open.
        (1.0 - smoothstep(0.04, 0.3, fixture.x)) * 0.36 + (1.0 - smoothstep(0.0, 1.0, fixture.x)) * 0.26 + (1.0 - smoothstep(0.0, 3.2, fixture.x)) * 0.12,
        (1.0 - smoothstep(0.05, 0.4, near_standing)) * 0.4 + (1.0 - smoothstep(0.0, 1.5, near_standing)) * 0.3,
    );
    let hollow = apron_noise(p / 7.0 + 3.3) * 0.7 + apron_noise(p / 2.1) * 0.3;
    let slab_uv = p / APRON_SLAB;
    let to_edge = (0.5 - abs(fract(slab_uv) - 0.5)) * APRON_SLAB;
    let edge = min(to_edge.x, to_edge.y);
    let cover_cell = floor(p / APRON_COVER_CELL);
    let cover_hash = apron_cell_hash(cover_cell + vec2f(41.0, 7.0));
    let cover_d = length(p - (cover_cell + 0.25 + 0.5 * cover_hash.xy) * APRON_COVER_CELL);
    let has_cover = step(0.72, cover_hash.w) * step(0.9, abs(lane_edge)) * step(1.5, fixture.x);
    let low = max(
        max(1.0 - smoothstep(0.12, 0.7, edge), 1.0 - smoothstep(0.25, 1.4, abs(lane_edge))),
        max((1.0 - smoothstep(0.6, 2.4, cover_d)) * has_cover, 1.0 - smoothstep(0.3, 2.0, -outside)),
    );
    // Whole patches of the yard dry late: soaked through dark, with an uneven rim, and
    // the slabs' joints darker still inside them.
    let sodden = apron_noise(p / 8.5 + 171.0) * 0.72 + apron_noise(p / 1.9 + 83.0) * 0.2 + apron_noise(p * 1.7 + 7.0) * 0.08;
    var damp = max(smoothstep(0.79, 0.86, hollow) * low, smoothstep(0.565, 0.6, sodden) * mix(0.8, 1.0, low));
    var puddle = smoothstep(0.86, 0.9, hollow) * low;
    let asphalt = along_x || along_z;
    if !asphalt {
        // Rain left standing in strips along the lanes' edges, where the camber
        // runs it off, broken into runs so it never outlines a lane evenly.
        let gutter_run = apron_noise(p / 5.5 + 31.0);
        let gutter = (1.0 - smoothstep(0.04, 0.16 + gutter_run * 0.2, abs(lane_edge) + (mottle - 0.5) * 0.12))
            * smoothstep(0.62, 0.78, gutter_run) * smoothstep(0.4, 1.2, fixture.x);
        damp = max(damp, smoothstep(0.0, 0.45, gutter));
        puddle = max(puddle, smoothstep(0.5, 0.8, gutter));
    }
    var m = wear.rgb * (1.0 - contact * select(1.0, 0.8, asphalt));
    m = m * mix(1.0, select(0.68, 0.82, asphalt), damp) * mix(1.0, select(0.66, 0.72, asphalt), puddle);
    // Standing water is a dull sheen under the yard's dust film, never a mirror.
    var roughness = mix(wear.a, 0.86, damp);
    roughness = mix(roughness, 0.74, puddle);
    // Rust bleeding out round a cast-iron cover's frame.
    let cover_radius = 0.34 + 0.12 * cover_hash.z;
    let cover_rust = (1.0 - smoothstep(cover_radius, cover_radius + 0.25 + mottle * 0.3, cover_d))
        * step(cover_radius, cover_d) * has_cover * smoothstep(0.3, 0.6, mottle);
    m = m * wear_tint(vec3f(0.8, 0.55, 0.38), cover_rust * select(0.6, 0.5, asphalt));
    // The ring a drum rusts into the ground round its foot.
    let drum_rust = 1.0 - smoothstep(0.02, 0.2 + mottle * 0.3, abs(standing.y));
    m = m * wear_tint(vec3f(0.85, 0.55, 0.35), drum_rust * 0.6);
    return vec4f(clamp(m / APRON_WEAR_RANGE, vec3f(0.0), vec3f(1.0)), roughness);
}
