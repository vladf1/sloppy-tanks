// Billowing smoke, fire and dust puffs: a camera-facing quad shaded as a lumpy,
// sun-lit ball whose rim boils with value noise. A hot puff glows through a
// blackbody ramp and burns out from its cooling rim; smoke over a fire glows from
// below. The instance transform is translation × scale only, so the offset from
// its origin is the scaled corner.
// Tint = linear smoke albedo and opacity; instance_data = (seed 0..1 plus the
// underglow level 0..15 above it, heat 0..1.5, erosion 0..1 that eats the puff
// from its rim into wisps, softness 0 billow .. 1 haze, with the height of rolling
// ground packed above it).
fn puff_hash(p: vec2f) -> f32 {
    var q = fract(vec3f(p.x, p.y, p.x) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

// Value noise and its slope (x the value, yz the gradient), from the same four
// hashes: the slope turns the billows' normals, so their light follows the very
// lumps that shape the rim.
fn puff_noise(p: vec2f) -> vec3f {
    let cell = floor(p);
    let f = fract(p);
    let u = f * f * (3.0 - 2.0 * f);
    let du = 6.0 * f * (1.0 - f);
    let a = puff_hash(cell);
    let b = puff_hash(cell + vec2f(1.0, 0.0)) - a;
    let c = puff_hash(cell + vec2f(0.0, 1.0)) - a;
    let d = puff_hash(cell + vec2f(1.0, 1.0)) - a - b - c;
    return vec3f(a + b * u.x + c * u.y + d * u.x * u.y, du * (vec2f(b, c) + d * u.yx));
}

// Linear HDR blackbody-ish ramp: deep red embers, red, orange, yellow, white
// core. The output pass's tone curve maps these to saturated fire, not cream.
fn puff_fire(t: f32) -> vec3f {
    var c = mix(vec3f(0.32, 0.04, 0.01), vec3f(1.05, 0.11, 0.015), smoothstep(0.03, 0.18, t));
    c = mix(c, vec3f(2.0, 0.42, 0.035), smoothstep(0.18, 0.4, t));
    c = mix(c, vec3f(2.8, 0.95, 0.1), smoothstep(0.4, 0.7, t));
    c = mix(c, vec3f(3.6, 1.85, 0.4), smoothstep(0.75, 1.1, t));
    c = mix(c, vec3f(4.6, 3.3, 1.6), smoothstep(1.15, 1.6, t));
    return c;
}

// A soft staircase over the fire ramp: the temperature settles into a few broad
// bands with soft steps between them, a hint of a toon fireball that still falls
// off smoothly from its white heart to its red rim.
fn puff_bands(t: f32) -> f32 {
    let f = t * 4.0;
    let step = floor(f) + smoothstep(0.2, 0.8, fract(f));
    return mix(t, step / 4.0, 0.12);
}

// Smoke thins as the wall behind it comes within this distance (m) along the
// view, like a soft particle against the depth buffer, so no wall cuts a billow
// along a hard line; and as the ground does, within a shorter one.
const PUFF_WALL_SOFTNESS: f32 = 1.2;
const PUFF_GROUND_SOFTNESS: f32 = 0.3;
// Smoke this close to the camera (m) thins away, so a billow drifting up past a
// low camera never becomes a flat curtain over the view.
const PUFF_NEAR_FADE: vec2f = vec2f(2.5, 8.5);
// Fire is gone in a few frames, so it may burn closer: a cockpit sees its own gun's flash.
const PUFF_FIRE_NEAR_FADE: vec2f = vec2f(1.2, 3.5);

// How much of a puff survives at world point `p`: the ground's and the walls'
// soft-particle fade along the view. The walls are material.params: up to three
// boxes as (centre x, centre z, half width, half depth) standing on the ground,
// their heights in params[3].xyz and their count in params[3].w (`walls.rs`).
fn puff_wall_fade(p: vec3f, ground: f32, fiery: f32) -> f32 {
    let ray = normalize(p - frame.camera_position.xyz);
    // Every component away from zero, so the slabs' divisions stay finite.
    let dir = select(ray, vec3f(1e-4), abs(ray) < vec3f(1e-4));
    let near = mix(PUFF_NEAR_FADE, PUFF_FIRE_NEAR_FADE, fiery);
    var fade = smoothstep(near.x, near.y, length(p - frame.camera_position.xyz));
    if dir.y < 0.0 {
        fade = min(fade, smoothstep(0.0, PUFF_GROUND_SOFTNESS, (p.y - ground) / -dir.y));
    }
    let count = material.params[3].w;
    if count > 0.5 {
        fade = min(fade, puff_box_fade(p, dir, material.params[0], material.params[3].x));
    }
    if count > 1.5 {
        fade = min(fade, puff_box_fade(p, dir, material.params[1], material.params[3].y));
    }
    if count > 2.5 {
        fade = min(fade, puff_box_fade(p, dir, material.params[2], material.params[3].z));
    }
    return fade;
}

// The fade at `p` for the wall box the view ray from it may strike: how far along
// the ray the box's surface lies, through the slabs of its faces.
fn puff_box_fade(p: vec3f, dir: vec3f, wall: vec4f, height: f32) -> f32 {
    let low = vec3f(wall.x - wall.z, 0.0, wall.y - wall.w);
    let high = vec3f(wall.x + wall.z, height, wall.y + wall.w);
    let t0 = (low - p) / dir;
    let t1 = (high - p) / dir;
    let enter = max(max(min(t0.x, t1.x), min(t0.y, t1.y)), min(t0.z, t1.z));
    let leave = min(min(max(t0.x, t1.x), max(t0.y, t1.y)), max(t0.z, t1.z));
    if leave < max(enter, 0.0) {
        return 1.0;
    }
    return smoothstep(0.0, PUFF_WALL_SOFTNESS, max(enter, 0.0));
}

// Below this heat a puff's fire never reaches the ramp's first glow (temperature
// 0.03 after the bands' 0.6 floor and the core and noise gains of at most 1.3).
const PUFF_FIRE_MIN_HEAT: f32 = 0.038;

// Smoke puffs pile up deep over a burning wreck and a blast, so most of a frame's
// puff pixels are hidden or empty: the noise runs only inside the card's circle,
// and the lighting and fire only where the puff has density. The skipped pixels
// get exactly the zero opacity they would have computed.
fn effect_surface(s: ptr<function, Surface>, f: EffectFragment) {
    let point = f.uv * 2.0 - 1.0;
    let radius = length(point);
    var density = 0.0;
    if radius < 1.0 {
        let packed = f.instance_data.x;
        let seed = fract(packed);
        let heat = f.instance_data.y;
        let erosion = f.instance_data.z;
        let level = floor(f.instance_data.w * 0.5);
        let softness = f.instance_data.w - level * 2.0;
        let ground = select(0.0, (level - 1.0) * 0.05 - 8.0, level > 0.5);
        let fiery = smoothstep(0.04, 0.25, heat);
        // Each puff turns its noise its own way, and the noise boils slowly upward.
        let turn = seed * 6.2831853;
        let c = cos(turn);
        let sn = sin(turn);
        let p = vec2f(c * point.x - sn * point.y, sn * point.x + c * point.y);
        let offset = vec2f(seed * 37.1, seed * 91.7);
        // Slow enough that a billow's outline drifts rather than trembles. A hot
        // puff churns on as it cools, driven by its falling heat: a boil rate that
        // changed with heat would scale the whole running time, so a cooling puff's
        // noise would leap to a new pattern every frame and its density flicker,
        // the more the longer the game has run.
        let boil = vec2f(0.0, frame.camera_position.w * 0.16 - heat * 0.25);
        // Cauliflower silhouette: where the noise swells a billow bulges past the rim,
        // and where it sinks a fold cuts in; haze is softer. Erosion pulls the rim in,
        // most in the folds, so an old puff frays into wisps from the outside instead
        // of going full of holes. Fine noise breaks the rim's outline so no billow
        // reads as a clean disc.
        let lumpiness = mix(0.62, 0.34, softness);
        // Fire fills its card nearly to the edge, since most of its wide feather is faint.
        let rim = mix(mix(0.8, 0.94, softness), 0.96, fiery);
        let n1 = puff_noise(p * 2.1 + offset - boil);
        // The edge falls with every octave, each in 0..1: where even the finer ones
        // at their fullest leave it past the rim, the puff is empty.
        let swell = lumpiness + 0.42 * erosion;
        let base = radius + 0.55 * lumpiness + 0.78 * erosion;
        if base - swell * (0.55 * n1.x + 0.45) - 0.02 < rim {
            let n2 = puff_noise(p * 4.6 + offset * 1.7 - boil * 1.5);
            var n3 = vec3f(0.5, 0.0, 0.0);
            if base - swell * (0.55 * n1.x + 0.3 * n2.x + 0.15) - 0.02 < rim {
                n3 = puff_noise(p * 9.3 + offset * 2.3 - boil * 1.8);
            }
            let noise = n1.x * 0.55 + n2.x * 0.3 + n3.x * 0.15;
            let edge = base - swell * noise - (n3.x - 0.5) * 0.04;
            // Fire thins out over a wide band, ragged with the noise: a glowing gas has
            // no outline, and an edge as crisp as a billow's made its lobes read as clay.
            let feather = mix(mix(0.2, 0.56, softness), 0.5, fiery) + erosion * 0.16;
            // The card's own edge is always clear, however far the noise pushes the
            // rim, so no puff shows the straight side of its quad.
            let window = 1.0 - smoothstep(0.8, 1.0, radius);
            // Behind that soft edge fire is thick: its opacity builds fast inward, or a
            // blast seen from beside it against a wall washed out into a pale veil.
            let body = 1.0 - smoothstep(rim - feather, rim, edge);
            density = mix(body, body * (2.0 - body), fiery) * window * puff_wall_fade(f.world, ground, fiery);
            if density > 0.0 {
                // The billows' slope, turned back from the noise's frame to the card's.
                let slope = n1.yz * 1.15 + n2.yz * 1.38 + n3.yz * 0.4;
                let tilt = vec2f(c * slope.x + sn * slope.y, c * slope.y - sn * slope.x);
                (*s).color = puff_color((*s).color, point, radius, floor(packed) / 15.0, heat, softness, fiery, n1.x, n2.x, noise, tilt, f.view_direction);
            }
        }
    }
    (*s).opacity *= density;
}

// A visible puff pixel's color: the lit lumpy ball, its fire and its underglow.
fn puff_color(
    albedo: vec3f,
    point: vec2f,
    radius: f32,
    underglow: f32,
    heat: f32,
    softness: f32,
    fiery: f32,
    n1: f32,
    n2: f32,
    noise: f32,
    tilt: vec2f,
    view_direction: vec3f,
) -> vec3f {
    // A lumpy ball: each billow bulges toward the eye with its own lit and shaded
    // face, softer on haze.
    let bulge = sqrt(max(1.0 - radius * radius, 0.0));
    let lumps = tilt * mix(0.62, 0.3, softness);
    let normal = normalize(
        frame.camera_right.xyz * (point.x - lumps.x) + frame.camera_up.xyz * (point.y - lumps.y)
            + view_direction * (bulge * 0.8 + 0.25),
    );
    let sun = dot(normal, frame.sun_direction.xyz);
    // Folds between billows see neither the sun nor much of the sky.
    let open = smoothstep(0.2, 0.62, noise);
    let direct = smoothstep(-0.05, 0.85, sun) * (0.5 + 0.5 * open);
    // The fill keeps the sky's and ground's brightness but little of their hue:
    // grass bounce would turn dust olive and a dusk sky smoke lilac.
    let fill = mix(frame.ground_color.rgb, frame.sky_color.rgb, normal.y * 0.5 + 0.5);
    let hemisphere = mix(vec3f(dot(fill, vec3f(0.2126, 0.7152, 0.0722))), fill, 0.3);
    // Shaded bellies: billows facing down sit in the cloud's own shadow, and the
    // ball's lower half in the shade of its upper half.
    let belly = mix(0.4, 1.0, smoothstep(-0.5, 0.6, normal.y));
    let self_shadow = mix(0.55, 1.05, smoothstep(-0.9, 0.6, point.y + (n1 - 0.5) * 0.6));
    let occlusion = (0.6 + 0.4 * open) * belly * self_shadow;
    // The shade side cools toward the sky's blue against the warm sunlit one.
    // A low sun is orange enough to turn charcoal smoke and concrete dust the same tan, so
    // only half of its hue reaches a billow.
    let sun_light = mix(vec3f(dot(frame.sun_color.rgb, vec3f(0.2126, 0.7152, 0.0722))), frame.sun_color.rgb, 0.5);
    let lit = sun_light * direct * 1.75 * mix(0.6, 1.0, self_shadow);
    var color = albedo * (lit + hemisphere * occlusion * vec3f(0.7, 0.75, 0.86)) * RECIPROCAL_PI;

    var glow = 0.0;
    if heat > PUFF_FIRE_MIN_HEAT {
        // Fire: hottest at the core and in the dense noise, settling into toon bands.
        // As a fire puff cools its rim goes first, through deep red into the soot it
        // carries, so a fireball keeps a dark smoky rim and then turns to smoke.
        let core = clamp(1.0 - radius * 0.85, 0.0, 1.0);
        // The first frames burn white nearly to the rim; then the soot closes in from it.
        let flash = smoothstep(1.5, 2.6, heat);
        let reach = mix(core * core, sqrt(core), flash);
        let soot = 0.95 * (1.0 - smoothstep(0.35, 1.0, heat)) * radius * (1.12 - noise);
        // Mostly the billows' own noise over its broadest octave, so the fire cools in
        // ragged lobes rather than speckles or discs, sharpened so it splits into bright
        // billows with dark creases of soot laced between them.
        let broad = mix(n1 * 0.85 + n2 * 0.15, noise, 0.75);
        let lobes = smoothstep(0.28, 0.74, broad);
        // The creases cut the outside of a lobe deepest and its heart least: a cold
        // middle inside a burning rim read as a flat ring, and a smooth one as a disc.
        let split = mix(0.15 + 1.05 * lobes, mix(0.45 + 0.85 * lobes, 1.1, flash), core * core);
        let temperature = max(puff_bands(heat * (0.14 + 0.86 * reach) * split) - soot, 0.0);
        glow = smoothstep(0.05, 0.32, temperature);
        // Fire deepens into its folds, and only a little toward its underside: it lights
        // itself, and a shaded belly made each lobe a painted ball.
        let lobe = 0.62 + 0.2 * smoothstep(-0.35, 0.85, dot(normal, frame.camera_up.xyz) * 0.7 + (n2 - 0.5) * 0.9)
            + 0.36 * smoothstep(0.3, 0.68, noise);
        color = mix(color, puff_fire(temperature) * mix(1.0, lobe, fiery), glow);
    }
    if underglow > 0.0 {
        // Smoke over a fire glows from below with its light.
        let lit_from_below = underglow * (1.0 - glow) * clamp(0.7 - normal.y, 0.08, 1.0)
            * (1.0 - smoothstep(-0.7, 0.5, point.y));
        color += vec3f(1.9, 0.5, 0.07) * lit_from_below * (0.25 + 0.75 * open);
    }
    return color;
}
