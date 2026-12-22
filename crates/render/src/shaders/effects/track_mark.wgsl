// Tread marks (tracks.ts): a mark keeps its strength for four seconds, then fades
// out by TRACK_LIFETIME (24 s). instance_data = (birth s, strength); params[0].x
// is the trail clock in simulation seconds, written by the pool each frame, so
// marks freeze with the simulation while paused. Each mark is one grouser's
// imprint, as long as the grousers' spacing, so they join into one rut.
const TRACK_RUT = vec3f(0.036, 0.026, 0.017);
const TRACK_LIP = vec3f(0.34, 0.27, 0.185);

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
    let along = abs(f.uv.y * 2.0 - 1.0);
    let grain = track_noise(f.world.xz * 3.6);
    let edge = across + (grain - 0.5) * 0.24;
    let side = 1.0 - smoothstep(0.72, 1.0, edge);
    let press = 1.0 - smoothstep(0.3, 0.75, along + (grain - 0.5) * 0.3);
    // A broad pressed band, each grouser's bite darker across it where the ground took it,
    // and the earth it squeezed out along both sides as a soft, paler lip.
    let lip = smoothstep(0.62, 0.84, edge);
    (*s).color = mix(TRACK_RUT * mix(1.5, 0.8, press), TRACK_LIP, lip);
    (*s).opacity *= f.instance_data.y * side * mix(mix(0.8, 1.55, press * smoothstep(0.25, 0.6, grain)), 0.95, lip) * (0.7 + 0.5 * grain)
        * (1.0 - smoothstep(4.0, 24.0, age));
}
