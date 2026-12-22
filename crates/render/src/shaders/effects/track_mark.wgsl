// Tread marks (tracks.ts): a mark keeps its strength for four seconds, then fades
// out by TRACK_LIFETIME (24 s; on grass and dirt by TRACK_EARTH_AGE). instance_data =
// (birth s, strength, ground: 1 paving, 0 earth, -1 sand, heading); params[0].x is the
// trail clock in simulation seconds, written by the pool each frame, so marks freeze with
// the simulation while paused.
//
// A mark is the print of one cleat, as long as the marks' spacing: a bar pressed across the
// belt, and a strip of ground left standing before the next, so a trail reads as two bands
// of separate prints from the play camera. The bar's edge toward the sun lies in shade and
// a rim of thrown earth past the other catches light, so it is a dent and not paint.
const TRACK_RUT = vec3f(0.036, 0.026, 0.017);
const TRACK_LIP = vec3f(0.26, 0.2, 0.125);
// Dry sand gives way less: its own darker red, faint enough that ruts never hide a mine.
const TRACK_SAND = vec3f(0.1, 0.036, 0.018);
const TRACK_SAND_LIP = vec3f(0.6, 0.31, 0.17);
// The dirt and rubber a belt leaves on paving, which takes no dent.
const TRACK_SCUFF = vec3f(0.018, 0.016, 0.014);
// Grass and dirt: a soft band of pressed ground, bruised where the turf held and torn to
// bare earth where it did not, with a cleat's print only here and there. It springs back by
// this age (s).
const TRACK_EARTH_AGE = 22.0;
const TRACK_EARTH_TORN = vec3f(0.038, 0.026, 0.015);
// Where along a mark its cleat lies, and how far its shallow chevron sweeps back at the
// belt's edges (in marks).
const CLEAT_START = 0.2;
const CLEAT_END = 0.72;
const TRACK_CHEVRON = 0.16;
// How dark the ground between the cleats is against that under them: earth, sand, paving.
const TRACK_BAND = vec3f(0.3, 0.2, 0.16);

fn track_hash(p: vec2f) -> f32 {
    var q = fract(vec3f(p.x, p.y, p.x) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

fn track_noise(p: vec2f) -> f32 {
    let cell = floor(p);
    let f = fract(p);
    let u = f * f * (3.0 - 2.0 * f);
    let a = track_hash(cell);
    let b = track_hash(cell + vec2f(1.0, 0.0));
    let c = track_hash(cell + vec2f(0.0, 1.0));
    let d = track_hash(cell + vec2f(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

fn effect_surface(s: ptr<function, Surface>, f: EffectFragment) {
    let age = material.params[0].x - f.instance_data.x;
    let across = abs(f.uv.x * 2.0 - 1.0);
    // The pixel's size in marks: edges soften with it, and from afar the cleats settle to
    // their average before they could shimmer.
    let soft = fwidth(f.uv.y);
    let paved = max(f.instance_data.z, 0.0);
    let sand = max(-f.instance_data.z, 0.0);
    let grain = track_noise(f.world.xz * 3.6);
    // Old prints crumble: more of each breaks away as it ages, patch by patch.
    let gone = mix(TRACK_EARTH_AGE, 24.0, paved + sand);
    let worn = smoothstep(3.0, gone, age) * 0.95;
    let whole = smoothstep(worn - 0.12, worn + 0.12, grain + 0.1);
    let along = fract(f.uv.y + across * TRACK_CHEVRON) + (grain - 0.5) * 0.1;
    let blur = 0.05 + soft;
    let cleat = smoothstep(CLEAT_START - blur, CLEAT_START + blur, along)
        * (1.0 - smoothstep(CLEAT_END - blur, CLEAT_END + blur, along));
    let side = 1.0 - smoothstep(0.76, 0.94, across + (grain - 0.5) * 0.2);
    // How far the mark runs toward the sun, -1..1, its far end (uv.y 1) the sunward one at 1.
    // (uv.y runs back along the heading.)
    let sunward = -dot(vec2f(sin(f.instance_data.w), cos(f.instance_data.w)), normalize(frame.sun_direction.xz));
    let shaded = clamp((along * 2.0 - CLEAT_START - CLEAT_END) / (CLEAT_END - CLEAT_START), -1.0, 1.0) * sunward;
    let past = select(along - CLEAT_END, CLEAT_START - along, sunward > 0.0);
    let rim = smoothstep(-0.02 - soft, 0.05, past) * (1.0 - smoothstep(0.1, 0.2 + soft, past))
        * abs(sunward) * (1.0 - paved);
    let band = dot(TRACK_BAND, vec3f(1.0 - paved - sand, sand, paved));
    let dent = mix(band, 1.0 + 0.4 * shaded * (1.0 - paved), cleat) * mix(1.5, 1.25, sand)
        * mix(1.0, 0.48 + 0.31 * grain, paved);
    let pressed = mix(mix(TRACK_RUT, TRACK_SAND, sand), TRACK_SCUFF, paved);
    (*s).color = mix(pressed, mix(TRACK_LIP, TRACK_SAND_LIP, sand), rim);
    (*s).opacity *= f.instance_data.y * side * mix(dent, 0.75, rim) * whole * (1.0 - smoothstep(4.0, gone, age));
    if paved + sand < 0.5 {
        // How far the ground gave way: a slow wander over a tank's length, frayed by the grain.
        let p = f.world.xz;
        let slow = 0.5 + 0.25 * (sin(p.x * 1.1 + 2.1 * sin(p.y * 0.83)) + sin(p.y * 1.37 + 1.7 * sin(p.x * 0.61 + 1.0)));
        let torn = smoothstep(0.35, 0.85, slow * 0.7 + grain * 0.45);
        // Two marks in five bit deep enough to leave a cleat, each to its own depth.
        let bite = smoothstep(0.55, 0.95, fract(f.instance_data.x * 13.7 + slow * 0.6)) * torn;
        let band_edge = 1.0 - smoothstep(0.6, 1.0, across + (grain - 0.5) * 0.5);
        (*s).color = mix(mix(TRACK_RUT, TRACK_EARTH_TORN, torn * 0.7), TRACK_LIP, rim * bite * 0.4);
        let pressed_earth = mix(0.76, 1.55, torn) * mix(0.6, 1.1, cleat) + cleat * bite * 0.5;
        (*s).opacity = material.color.a * f.tint.a * f.instance_data.y * band_edge * pressed_earth * whole
            * (1.0 - smoothstep(4.0, gone, age));
    }
}
