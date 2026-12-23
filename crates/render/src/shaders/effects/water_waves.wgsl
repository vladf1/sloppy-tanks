// The water's wave page (`effects::bakes::WATER_WAVES`): one repeating tile of
// wind-driven water, drawn once and sampled by every water body at several scales.
// r, g the surface's slope along the tile's u and v (0.5 is level, `WAVE_SLOPE` per
// unit), b its height, a foam lace: the web of bubbles left between the holes that
// open as foam breaks up, 1 along its threads.

const WAVE_SLOPE = 7.0;

fn wave_hash(cell: vec2f, period: vec2f) -> vec2f {
    let c = cell - floor(cell / period) * period;
    let q = fract(vec3f(c.xyx) * vec3f(0.1031, 0.1030, 0.0973) + 0.137);
    let r = q + dot(q, q.yzx + 33.33);
    return fract((r.xx + r.yz) * r.zy);
}

// Gradient noise repeating every `period` cells, -0.7..0.7.
fn wave_noise(p: vec2f, period: vec2f) -> f32 {
    let i = floor(p);
    let f = p - i;
    let u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    let a = dot(wave_hash(i, period) * 2.0 - 1.0, f);
    let b = dot(wave_hash(i + vec2f(1.0, 0.0), period) * 2.0 - 1.0, f - vec2f(1.0, 0.0));
    let c = dot(wave_hash(i + vec2f(0.0, 1.0), period) * 2.0 - 1.0, f - vec2f(0.0, 1.0));
    let d = dot(wave_hash(i + vec2f(1.0, 1.0), period) * 2.0 - 1.0, f - vec2f(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// One train of waves: rounded troughs between sharp crests, 0..1.
fn wave_train(p: vec2f, period: vec2f) -> f32 {
    let ridge = 1.0 - min(abs(wave_noise(p, period)) * 2.4, 1.0);
    return ridge * ridge;
}

// The surface's height at `uv`: crests across the wind (v), bent and broken so none
// runs far, with shorter waves riding on them.
fn wave_height(uv: vec2f) -> f32 {
    let bend = vec2f(
        wave_noise(uv * 3.0 + 1.7, vec2f(3.0)),
        wave_noise(uv * 3.0 + vec2f(5.2, 8.1), vec2f(3.0)),
    ) * 0.09;
    let q = uv + bend;
    return wave_train(q * vec2f(4.0, 7.0), vec2f(4.0, 7.0)) * 0.55
        + wave_train(q * vec2f(9.0, 14.0) + 3.0, vec2f(9.0, 14.0)) * 0.29
        + wave_train(q * vec2f(21.0, 28.0) + 7.0, vec2f(21.0, 28.0)) * 0.16;
}

// The distance to the seam between the holes round a point: that between its two
// nearest cells of a lattice repeating every `period` cells, in cells.
fn lace_seam(p: vec2f, period: vec2f) -> f32 {
    let cell = floor(p);
    var nearest = 9.0;
    var second = 9.0;
    for (var y = -1; y <= 1; y++) {
        for (var x = -1; x <= 1; x++) {
            let at = cell + vec2f(f32(x), f32(y));
            let d = length(p - at - 0.1 - 0.8 * wave_hash(at + 11.0, period));
            second = min(second, max(d, nearest));
            nearest = min(nearest, d);
        }
    }
    return second - nearest;
}

fn wave_lace(uv: vec2f) -> f32 {
    let bend = vec2f(
        wave_noise(uv * 11.0 + 2.3, vec2f(11.0)),
        wave_noise(uv * 11.0 + vec2f(7.9, 4.4), vec2f(11.0)),
    ) * 0.05;
    let q = uv + bend;
    let broad = 1.0 - smoothstep(0.0, 0.62, lace_seam(q * 7.0, vec2f(7.0)));
    let fine = 1.0 - smoothstep(0.0, 0.7, lace_seam(q * 17.0 + 0.4, vec2f(17.0)));
    let drift = 0.5 + 0.8 * wave_noise(uv * 5.0, vec2f(5.0));
    return clamp(max(broad, fine * 0.8) * 0.72 + broad * fine * 0.3 + (drift - 0.5) * 0.35, 0.0, 1.0);
}

@fragment
fn fs_bake(input: BakeOut) -> @location(0) vec4f {
    let step = 1.0 / 512.0;
    let height = wave_height(input.uv);
    let slope = vec2f(
        wave_height(input.uv + vec2f(step, 0.0)) - wave_height(input.uv - vec2f(step, 0.0)),
        wave_height(input.uv + vec2f(0.0, step)) - wave_height(input.uv - vec2f(0.0, step)),
    ) / (2.0 * step);
    return vec4f(clamp(slope / (2.0 * WAVE_SLOPE) + 0.5, vec2f(0.0), vec2f(1.0)), height, wave_lace(input.uv));
}
