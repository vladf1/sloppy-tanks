// Tread marks (tracks.ts): a mark keeps its strength for four seconds, then fades
// out by TRACK_LIFETIME (24 s). instance_data = (birth s, strength, 1 on
// paving, 1 on sand); params[0].x is the trail clock in simulation seconds, written by the
// pool each frame, so marks freeze with the simulation while paused. Marks are as long as
// their spacing, so they join into one rut.
const TRACK_RUT = vec3f(0.036, 0.026, 0.017);
const TRACK_LIP = vec3f(0.17, 0.13, 0.085);
// Dry sand gives way less: its own darker red, faint enough that ruts never hide a mine.
const TRACK_SAND = vec3f(0.11, 0.038, 0.019);
const TRACK_SAND_LIP = vec3f(0.13, 0.062, 0.036);
const TRACK_SAND_STRENGTH = 0.7;
// The dirt and rubber a belt leaves on paving.
const TRACK_SCUFF = vec3f(0.05, 0.041, 0.031);
// The belt's cleats: how many print in a mark (a whole number, so they run on from mark to
// mark), how far their shallow chevron sweeps back at the belt's edges (in cleats), how much
// they deepen the rut, and the age (s) by which they have crumbled, long before it fades.
const TRACK_CLEATS = 2.0;
const TRACK_CHEVRON = 0.55;
const TRACK_CLEAT_DEPTH = 0.3;
const TRACK_CLEAT_AGE = 9.0;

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
    // The pixel's size in cleats: they show from the play camera and nearer, and settle to
    // their average before they could shimmer.
    let cleat = f.uv.y * TRACK_CLEATS;
    let cleat_view = 1.0 - smoothstep(0.2, 0.5, fwidth(cleat));
    let paved = f.instance_data.z;
    let sand = f.instance_data.w;
    // Fine crumbling on earth; on paving, patches a stride long where the belt left dirt.
    let grain = track_noise(f.world.xz * mix(3.6, 1.3, paved));
    let edge = across + (grain - 0.5) * 0.24;
    // -1 between the cleats, 1 under one, softer where the earth crumbled.
    let press = cos((cleat + across * TRACK_CHEVRON) * 6.2831853) * TRACK_CLEAT_DEPTH * mix(0.5, 1.0, grain)
        * cleat_view * (1.0 - smoothstep(1.0, TRACK_CLEAT_AGE, age));
    // Earth takes a broad pressed band, a little darker under each cleat, that ends in the
    // soft lip it squeezed out.
    let side = 1.0 - smoothstep(0.74, 1.0, edge);
    let lip = smoothstep(0.7, 0.92, edge);
    let floor_color = mix(TRACK_RUT, TRACK_SAND, sand) * (1.15 - press * 0.5);
    let rut = mix(floor_color, mix(TRACK_LIP, TRACK_SAND_LIP, sand), lip);
    let sunk = mix(1.06 + press, 0.6, lip) * (0.7 + 0.5 * grain)
        * mix(1.0, TRACK_SAND_STRENGTH, sand);
    // Paving takes no print: only faint, broken scuffs of dirt.
    let scuff = 0.85 * smoothstep(0.3, 0.7, grain);
    (*s).color = mix(rut, TRACK_SCUFF, paved);
    (*s).opacity *= f.instance_data.y * side * mix(sunk, scuff, paved) * (1.0 - smoothstep(4.0, 24.0, age));
}
