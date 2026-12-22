// Tread marks (tracks.ts): a mark keeps its strength for four seconds, then fades
// out by TRACK_LIFETIME (24 s). instance_data = (birth s, strength, ground: 1 paving,
// 0 earth, -1 sand, heading); params[0].x is the trail clock in simulation seconds, written
// by the pool each frame, so marks freeze with the simulation while paused.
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
    let worn = smoothstep(3.0, 24.0, age) * 0.95;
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
    (*s).opacity *= f.instance_data.y * side * mix(dent, 0.75, rim) * whole * (1.0 - smoothstep(4.0, 24.0, age));
}
