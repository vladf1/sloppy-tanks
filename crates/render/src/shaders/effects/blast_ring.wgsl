// A blast's ground decals, one look per instance: instance_data = (age s, phase
// rad, kind, strength). Kind 0 is the dust a blast throws out low (tint = the
// ground's dust color), kind 1 the shock front racing ahead of it: one continuous
// band of lifted dust, frayed by noise as it spreads (tint the same dust), kind 2
// the scorch it leaves behind: a shallow charred bowl in a wide bloom of soot, grey
// ash settled round it and the soil it threw out (tint the dust), with embers that
// flicker and cool, faded out by `strength` as it ages. Kinds 3 and 4 stand on a wall's face where a
// shell struck it: a chipped crater in stone (tint = the wall's color) and a sooty
// dent in steel with a hot heart that cools within a second or two. Kind 5 is the
// pale powder a concrete hit spills on the ground at the wall's foot.
fn ring_hash(p: vec2f) -> f32 {
    var q = fract(vec3f(p.x, p.y, p.x) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

fn ring_noise(p: vec2f) -> f32 {
    let cell = floor(p);
    let f = fract(p);
    let u = f * f * (3.0 - 2.0 * f);
    let a = ring_hash(cell);
    let b = ring_hash(cell + vec2f(1.0, 0.0));
    let c = ring_hash(cell + vec2f(0.0, 1.0));
    let d = ring_hash(cell + vec2f(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// How much sun reaches a loose decal: dust and powder lying in a wall's shade are as
// dark as the ground there, which one tap of the sun's shadow map tells.
fn ring_sun(world: vec3f) -> f32 {
    let position = frame.shadow_matrix * vec4f(world + vec3f(0.0, 0.08, 0.0), 1.0);
    let projected = position.xyz / position.w;
    let at = vec2f(projected.x, 1.0 - projected.y);
    let depth = projected.z + frame.shadow.x;
    let lit = textureSampleCompareLevel(shadow_map, shadow_sampler, at, min(depth, 1.0));
    let beyond = any(at < vec2f(0.0)) || any(at > vec2f(1.0));
    return mix(0.42, 1.0, select(lit, 1.0, beyond));
}

fn effect_surface(s: ptr<function, Surface>, f: EffectFragment) {
    let point = f.uv * 2.0 - 1.0;
    let radius = length(point);
    // Every shape ends at `inside`'s rim: the quad's corners, a quarter of it, are empty.
    if radius > 0.98 {
        (*s).opacity = 0.0;
        return;
    }
    let age = f.instance_data.x;
    let phase = f.instance_data.y;
    let kind = f.instance_data.z;
    let strength = f.instance_data.w;
    let seed = vec2f(cos(phase), sin(phase)) * 13.7;
    // A domain warp breaks every ring into irregular lobes with no repeating
    // pattern around it.
    let warp = vec2f(ring_noise(point * 2.3 + seed), ring_noise(point * 2.3 - seed + 5.1)) - 0.5;
    let n = ring_noise((point + warp * 0.5) * 3.1 + seed) * 0.6 + ring_noise(point * 7.3 - seed) * 0.4;
    // Nothing reaches the quad's edge, however far the warp pushes a shape.
    let inside = 1.0 - smoothstep(0.82, 0.98, radius);
    if kind < 0.5 {
        // Dust thrown out low: a broad, clumpy wave thickest just behind its front.
        let ragged = length(point + warp * 0.35) + (n - 0.5) * 0.18;
        let band = smoothstep(0.3, 0.84, ragged) * (1.0 - smoothstep(0.84, 1.0, ragged));
        let clumps = smoothstep(0.3, 0.75, ring_noise((point + warp) * 4.3 + seed * 0.7));
        let fade = smoothstep(0.0, 0.05, age) * (1.0 - smoothstep(0.1, 0.7, age));
        (*s).color *= (0.85 + 0.25 * n) * ring_sun(f.world);
        (*s).opacity *= band * (0.3 + 0.7 * clumps) * fade * 0.48 * inside;
    } else if kind < 1.5 {
        // The shock front: one unbroken band of lifted dust racing out, a pale
        // crest leading a darker trough, fraying into gaps as it weakens.
        let r = length(point + warp * 0.12);
        let crest = smoothstep(0.7, 0.92, r) * (1.0 - smoothstep(0.92, 0.985, r));
        let trough = smoothstep(0.5, 0.8, r) * (1.0 - smoothstep(0.8, 0.9, r));
        let fray = smoothstep(0.75 - 0.55 * strength, 1.0 - 0.45 * strength, ring_noise(point * 5.5 + seed) * 0.6 + n * 0.5);
        let hot = 1.0 - smoothstep(0.0, 0.07, age);
        // The crest is lifted dust, a shade paler than the ground, never a
        // bright drawn circle.
        let pale = (*s).color * 1.12 + vec3f(0.03, 0.028, 0.024);
        let dark = (*s).color * 0.55;
        let mixed_color = mix(dark, pale, crest / max(crest + trough * 0.6, 1e-4));
        (*s).color = mix(mixed_color * ring_sun(f.world), vec3f(1.6, 0.75, 0.28), hot * 0.45);
        (*s).opacity = clamp(crest * 0.55 + trough * 0.4, 0.0, 1.0) * fray * strength * inside;
    } else if kind > 4.5 {
        // Powder a concrete hit spilled at the wall's foot: a pale, patchy
        // stain, feathered into the ground, thicker where the grit lies.
        let r = length(point + warp * 0.8) + (n - 0.5) * 0.45;
        let stain = 1.0 - smoothstep(0.05, 0.8, r);
        let turned = vec2f(point.x * 0.8 - point.y * 0.6, point.x * 0.6 + point.y * 0.8);
        let grain = smoothstep(0.3, 0.8, ring_noise(turned * 8.0 + warp * 3.0 + seed) * 0.5 + n * 0.5);
        let settle_in = smoothstep(0.1, 0.6, age);
        (*s).color *= (0.88 + 0.16 * grain) * ring_sun(f.world);
        (*s).opacity = stain * (0.22 + 0.3 * grain) * settle_in * strength * inside;
    } else if kind > 2.5 {
        wall_mark(s, point, radius, warp, n, seed, age, strength * inside);
    } else {
        // From the rim in: soil thrown out in a ragged ring, a wide bloom of soot,
        // grey ash settled in patches round the burn, and the burn itself, black at
        // its heart, sunk into a shallow bowl whose lip catches the sun.
        let turned = vec2f(point.x * 0.8 - point.y * 0.6, point.x * 0.6 + point.y * 0.8);
        let fine = ring_noise(turned * 11.0 + warp * 2.0 - seed * 1.3);
        let grit = ring_noise(turned.yx * 23.0 + warp * 9.0 + seed * 2.3);
        let around = point / max(radius, 1e-4);
        // Streaks the blast blew outward, each its own length; none in the burn's
        // heart, where every direction meets in one point.
        let rays = ring_noise(around * 4.2 + seed) * 0.6 + ring_noise(around * 9.0 - seed) * 0.4;
        let blown = mix(0.5, rays, smoothstep(0.12, 0.42, radius));
        let r = length(point + warp * 0.3) + (n - 0.5) * 0.26 + (fine - 0.5) * 0.1 + (grit - 0.5) * 0.05;
        let reach = r - (blown - 0.5) * 0.34;
        let burn = 1.0 - smoothstep(0.17, 0.46, r - (blown - 0.5) * 0.2);
        let bloom = 1.0 - smoothstep(0.2, 0.78, reach);
        let ash = smoothstep(0.24, 0.4, r) * (1.0 - smoothstep(0.46, 0.72, reach)) * smoothstep(0.4, 0.76, fine * 0.4 + n * 0.45 + grit * 0.15);
        let clods = smoothstep(0.36, 0.74, fine * 0.4 + blown * 0.4 + grit * 0.2);
        let thrown = smoothstep(0.36, 0.52, r) * (1.0 - smoothstep(0.6, 0.98, reach)) * clods;
        // The bowl's far wall and the lip's near side face the sun.
        let toward_sun = dot(vec2f(around.x, -around.y), frame.sun_direction.xz) * smoothstep(0.05, 0.25, radius);
        let lip = smoothstep(0.4, 0.5, r) * (1.0 - smoothstep(0.56, 0.74, r));
        let bowl = smoothstep(0.1, 0.26, r) * (1.0 - smoothstep(0.36, 0.46, r));
        let relief = 1.0 + 0.5 * toward_sun * (lip - bowl);
        let sunlit = ring_sun(f.world);
        // Each layer over the one below it.
        let soil = (*s).color * vec3f(0.98, 0.9, 0.8) * (0.17 + 0.2 * grit) * relief * sunlit;
        var alpha = thrown * 0.55;
        var color = soil * alpha;
        let soot_alpha = bloom * (0.42 + 0.2 * n + 0.16 * grit);
        color = color * (1.0 - soot_alpha) + vec3f(0.05, 0.041, 0.033) * relief * soot_alpha;
        alpha += soot_alpha * (1.0 - alpha);
        let ash_alpha = ash * 0.28;
        color = color * (1.0 - ash_alpha) + vec3f(0.115, 0.1, 0.085) * relief * sunlit * ash_alpha;
        alpha += ash_alpha * (1.0 - alpha);
        let burn_alpha = burn * (0.84 + 0.1 * fine);
        color = color * (1.0 - burn_alpha) + mix(vec3f(0.034, 0.028, 0.023), vec3f(0.012, 0.0105, 0.01), burn) * (0.6 + 0.8 * grit) * relief * burn_alpha;
        alpha += burn_alpha * (1.0 - alpha);
        color /= max(alpha, 1e-4);
        var embers = 0.0;
        // The last ember is out by then, and most scorches on the field are older.
        if age < 14.0 {
            // Embers lie in patches round the burn's edge and through its heart,
            // never a continuous glowing ring; the hottest die within seconds and a
            // few smoulder on.
            let ring = smoothstep(0.2, 0.34, r) * (1.0 - smoothstep(0.36, 0.54, r));
            let speck = ring_noise(point * 7.0 + seed * 2.0);
            // One rate for every ember, each with its own phase: a rate that varied
            // across the decal would scale the running time into per-pixel sparkle.
            // The phase drifts slowly across the scorch: a phase that ran steeply
            // with fine noise would draw its gradient as bands of light.
            let ember_phase = ring_noise(point * 4.0 + seed * 3.0) * 6.2831853;
            let flicker = 0.6 + 0.4 * sin(frame.camera_position.w * 6.0 + ember_phase);
            let cool = exp(-age / 1.8);
            let smoulder = 0.14 * (1.0 - smoothstep(4.0, 14.0, age)) * smoothstep(0.7, 0.95, speck);
            // Broken into coals by the finer noise: the broad patches alone read as
            // flat orange cut-outs.
            let coals = smoothstep(0.34, 0.72, speck);
            embers = ((ring * smoothstep(0.55, 0.85, n) * coals * 0.9 + smoothstep(0.6, 0.9, speck) * burn * 0.7) * cool
                + smoulder * burn) * flicker;
            color += mix(vec3f(1.1, 0.1, 0.02), vec3f(3.2, 0.95, 0.15), cool * smoothstep(0.1, 0.7, embers)) * embers;
        }
        (*s).color = color;
        (*s).opacity = clamp(max(alpha, embers), 0.0, 1.0) * strength * inside;
    }
}

// A shell's mark on a container: the sheet punched in and torn open: a black
// breach with jagged petals of bare steel bent back round it, a dent ring of
// shaded and lit metal, blistered paint and a soot fan, the torn edges glowing
// as they cool.
fn wall_mark(
    s: ptr<function, Surface>,
    point: vec2f,
    radius: f32,
    warp: vec2f,
    n: f32,
    seed: vec2f,
    age: f32,
    strength: f32,
) {
    let fine = ring_noise(point * 11.0 - seed * 1.3);
    let r = length(point + warp * 0.3) + (fine - 0.5) * 0.1 + (n - 0.5) * 0.12;
    let edge = 1.0 - smoothstep(0.8, 0.98, r);
    let around = point / max(radius, 1e-4);
    // One side of every hole is in the shade of its lip: a fixed direction in
    // the mark's own frame, turned by its phase so no two marks match.
    let lit_side = dot(around, normalize(seed));
    let paint = (*s).color;
    let angle = atan2(point.y, point.x);
    // Petals: the breach's edge pushed in and out by angle, so the hole is a
    // torn star rather than a round punch.
    let petals = ring_noise(vec2f(angle * 2.2, 0.0) + seed) * 0.6 + ring_noise(vec2f(angle * 5.1, 1.7) - seed) * 0.4;
    let breach = 0.17 + 0.24 * petals * petals;
    let hole = 1.0 - smoothstep(breach - 0.015, breach + 0.015, r);
    let lip = smoothstep(breach - 0.01, breach + 0.02, r) * (1.0 - smoothstep(breach + 0.05, breach + 0.15 + 0.08 * petals, r));
    // The dent: the sheet sags in toward the breach, darker on its shaded
    // side and bright where it faces the light.
    let dent = smoothstep(0.85, 0.3, r) * (1.0 - hole);
    let slope = dent * smoothstep(0.15, 0.6, r);
    let shade = 1.0 - 0.55 * slope * smoothstep(-0.2, 0.8, -lit_side);
    let shine = slope * smoothstep(0.3, 0.9, lit_side);
    let streaks = ring_noise(around * 3.5 + seed) * 0.6 + ring_noise(around * 7.0 - seed) * 0.4;
    let soot = (1.0 - smoothstep(0.3, 0.7 + 0.3 * streaks, r)) * (0.6 + 0.4 * n);
    let blister = smoothstep(0.45, 0.58, r) * (1.0 - smoothstep(0.66, 0.82, r + (fine - 0.5) * 0.2)) * smoothstep(0.35, 0.65, fine);
    let bare = vec3f(0.55, 0.56, 0.58) * (0.75 + 0.35 * fine);
    var color = paint * shade;
    color = mix(color, vec3f(0.035, 0.03, 0.026), soot * 0.85);
    color = mix(color, vec3f(0.16, 0.08, 0.04), blister * 0.7);
    color = mix(color, bare, lip);
    color += bare * shine * 0.6;
    color = mix(color, vec3f(0.004), hole);
    // The torn edges stay hot for a few seconds after the hit.
    let hot = exp(-age / 1.8) * (lip + 0.6 * hole * smoothstep(0.0, breach, r));
    color += mix(vec3f(1.4, 0.18, 0.03), vec3f(4.0, 1.7, 0.4), exp(-age / 0.35)) * hot;
    let alpha = max(max(hole, lip), max(soot * 0.95, max(slope * 0.8, blister * 0.75)));
    (*s).color = color;
    (*s).opacity = clamp(alpha, 0.0, 1.0) * edge * strength;
}
