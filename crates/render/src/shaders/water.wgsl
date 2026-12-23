// Planar-reflection water: the harbor basin and the village creek. Both take their
// waves from one baked page at several scales, mix the mirrored scene into a body
// coloured by depth by the angle of view, and let foam through a lace of bubbles.
// The harbor reads what stands in it from a baked field and draws the wakes of the
// tugs working the side channels. Every layer drifts at one rate. Group 0 is the main
// view's frame; the reflection is rendered first with the mirror camera.

struct Water {
    // Unit vector toward the sun.
    sun_direction: vec4f,
    sun_color: vec4f,
    // x which water (0 the harbor basin, 1 a creek along uv.y), y distortion scale,
    // z surface height, w wave time.
    settings: vec4f,
}

@group(1) @binding(0) var<uniform> water: Water;
@group(1) @binding(1) var water_normals: texture_2d<f32>;
@group(1) @binding(2) var water_sampler: sampler;
@group(1) @binding(3) var reflection: texture_2d<f32>;
@group(1) @binding(4) var reflection_sampler: sampler;
// The wave page (`effects::bakes::WATER_WAVES`), repeating, and the harbor's still
// layers (`HARBOR_WATER_FIELD`); a creek has no field and binds the page twice.
@group(1) @binding(5) var water_waves: texture_2d<f32>;
@group(1) @binding(7) var harbor_field: texture_2d<f32>;

// The wave page's mean height.
const WAVE_MIDDLE = 0.42;
// How the harbor's field is laid out (`effects/harbor_water_field.wgsl`).
const FIELD_SIZE = 320.0;
const FIELD_REACH = 40.0;
const FIELD_LEAD = 1.0;

struct WaterOut {
    @builtin(position) clip: vec4f,
    @location(0) world: vec3f,
    @location(1) uv: vec2f,
}

// The tugs' loops (`harbor_vessels::TUG_LANES`): centre x, half the straight
// along z, turning radius and metres along the loop at time 0; their speed
// (`TUG_SPEED`, m/s) and the hull's half length. Wakes are drawn from where each
// tug was along its loop, so they follow it round the turns.
const TUGS = array<vec4f, 2>(
    vec4f(-93.5, 46.0, 5.0, 0.0),
    vec4f(93.0, 38.0, 4.5, 120.0),
);
const TUG_SPEED = 3.2;
const TUG_HALF_LENGTH = 6.0;
const TUG_HALF_BEAM = 2.3;
// Seconds a wake lasts, and the half angle of its Kelvin arms (tan 19.5°).
const WAKE_SECONDS = 24.0;
const KELVIN_SLOPE = 0.354;
const WATER_PI = 3.14159265;

// Linear colors of the harbor's own grade: churned white foam, the bright teal a
// sunlit swell shows through its crest, and the water body from the silty green
// against the quays through the basin's teal to the dredged channel's blue.
const FOAM_COLOR = vec3f(0.8, 0.85, 0.85);
const CREST_COLOR = vec3f(0.05, 0.14, 0.12);
const HARBOR_SHALLOW = vec3f(0.034, 0.085, 0.064);
const HARBOR_BASIN = vec3f(0.012, 0.05, 0.062);
const HARBOR_DEEP = vec3f(0.004, 0.022, 0.052);
// The dark wet shade the water takes in the lee of a quay face or a hull: the
// sky half hidden and the swell slapping back, so a wall stands in its water
// instead of floating on a lit sheet.
const HARBOR_CONTACT = vec3f(0.006, 0.026, 0.026);
// The rubble toe the quays and piers stand on, seen through the water: its lit
// stone, the metres of water that hide half of it, how deep it lies at a wall's
// foot and how fast it shelves away, and the most of it that ever shows.
const TOE_COLOR = vec3f(0.11, 0.2, 0.15);
const TOE_CLARITY = 1.1;
const TOE_FOOT = 0.25;
const TOE_SHELF = 0.3;
const TOE_SHOW = 0.5;
// Fresnel reflectance of the harbor water seen straight down: real water's 2%
// lifted a little so the sky still tints it from above, without hiding the
// water's own depth colour.
const HARBOR_F0 = 0.07;
// How far above the sky's own gradient a reflected highlight may rise: brighter
// cloud tops broken up by the swell read as a tiled white pattern from above, so
// they are held down to it, while the darker cranes, hulls and shores mirror whole.
const HARBOR_CLOUD_CEILING = 1.12;
// The hue a facet's gathered sky light takes, over its brightness.
const SKY_GATHERED = vec3f(0.86, 0.94, 0.94);
const WATER_LUMA = vec3f(0.2126, 0.7152, 0.0722);
// Metres from the nearest face where the basin turns to channel.
const HARBOR_CHANNEL = 34.0;
// Metres from the eye over which the mirror turns glossy, the screen fraction its
// streaks reach down the view at most, the share of sky the far facets show and
// the most the water ever mirrors at a grazing angle.
const HARBOR_GLOSSY_NEAR = 35.0;
const HARBOR_GLOSSY_FAR = 190.0;
const HARBOR_SMEAR = 0.011;
const HARBOR_SKY_SHARE = 0.3;
const HARBOR_MIRROR_MAX = 0.9;
// Shadow-map texels between the water shadow's taps, and how dark the water body
// goes in the shade of a hull or crane (the sky still lights it).
const WATER_SHADOW_SPREAD = 1.5;
const WATER_SHADE = 0.42;
// The share of the scene's haze the harbor's own water takes.
const HARBOR_FOG_SHARE = 0.72;

// The creek's ribbon (`village_landscape::stream_geometry`): half its width, the metres
// one unit of uv.y spans, how deep the bed is cut and how far the water stands below
// the valley floor.
const CREEK_HALF_WIDTH = 6.5;
const CREEK_PITCH = 1.5;
const CREEK_DEPTH = 3.35;
const CREEK_SHELF = 1.8;
// Linear colors: the deep water, the silt and gravel of its bed, and its foam.
const CREEK_WATER = vec3f(0.024, 0.06, 0.045);
const CREEK_BED = vec3f(0.145, 0.135, 0.07);
const CREEK_FOAM = vec3f(0.42, 0.5, 0.47);

fn water_hash(p: vec2f) -> f32 {
    var q = fract(p * vec2f(0.1031, 0.1030));
    q = q + dot(q, q.yx + 33.33);
    return fract((q.x + q.y) * q.x);
}

fn water_noise(p: vec2f) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let u = f * f * (3.0 - 2.0 * f);
    return mix(
        mix(water_hash(i), water_hash(i + vec2f(1.0, 0.0)), u.x),
        mix(water_hash(i + vec2f(0.0, 1.0)), water_hash(i + vec2f(1.0, 1.0)), u.x),
        u.y,
    );
}

// Where `p` lies against a tug's stadium loop: x the metres along the loop of
// its nearest point (as `harbor_vessels::tug_pose` counts them), y the signed
// metres off the loop, positive outside it.
fn tug_loop_place(p: vec2f, lane: vec4f) -> vec2f {
    let half = lane.y;
    let radius = lane.z;
    let straight = 2.0 * half;
    let turn = WATER_PI * radius;
    if abs(p.y) <= half {
        if p.x >= lane.x {
            return vec2f(p.y + half, p.x - lane.x - radius);
        }
        return vec2f(straight + turn + half - p.y, lane.x - p.x - radius);
    }
    if p.y > half {
        let q = p - vec2f(lane.x, half);
        return vec2f(straight + atan2(q.y, q.x) * radius, length(q) - radius);
    }
    let q = p - vec2f(lane.x, -half);
    return vec2f(2.0 * straight + turn + (atan2(q.y, q.x) + WATER_PI) * radius, length(q) - radius);
}

// The tugs' wakes at `p`, `time` seconds into the presentation clock: x foam,
// y the ridges of the Kelvin arms and the transverse waves between them (they
// roughen the surface), z the propeller wash churned up behind the stern.
fn tug_wakes(p: vec2f, time: f32) -> vec3f {
    var out = vec3f(0.0);
    for (var i = 0; i < 2; i++) {
        add_tug_wake(&out, p, time, i);
    }
    return out;
}

// The sun's shadow on the water: what the moored hulls, the cranes and the quay
// throw across the basin, from four hardware-filtered taps spread wide, since a
// shadow on rippled water has a soft edge. Outside the shadow map the sun is clear.
fn water_shadow(world: vec3f) -> f32 {
    let size = frame.shadow.z;
    if size <= 0.0 {
        return 1.0;
    }
    let position = frame.shadow_matrix * vec4f(world, 1.0);
    let projected = position.xyz / position.w;
    let coord = vec3f(projected.x, 1.0 - projected.y, projected.z + frame.shadow.x);
    let spread = WATER_SHADOW_SPREAD * max(frame.shadow.w, 1.0) / size;
    var sum = 0.0;
    for (var i = 0; i < 4; i++) {
        let corner = vec2f(f32(i & 1), f32(i >> 1u)) * 2.0 - 1.0;
        sum += textureSampleCompareLevel(shadow_map, shadow_sampler, coord.xy + corner * spread, coord.z);
    }
    let inside = coord.x >= 0.0 && coord.x <= 1.0 && coord.y >= 0.0 && coord.y <= 1.0 && coord.z <= 1.0;
    return select(1.0, sum * 0.25, inside);
}

// Tug `i`'s wake added to `tug_wakes`'s `out` (a function of its own, so the loop
// over the tugs needs no `continue` and unrolls).
fn add_tug_wake(wakes: ptr<function, vec3f>, p: vec2f, time: f32, i: i32) {
    var out = *wakes;
    let lane = TUGS[i];
    let perimeter = 2.0 * (2.0 * lane.y + WATER_PI * lane.z);
    let boat = (lane.w + time * TUG_SPEED) % perimeter;
    let place = tug_loop_place(p, lane);
    let across = abs(place.y);
    if across > 26.0 {
        return;
    }
    // Inside the loop the wake dies away toward its middle line, where the nearest
    // point jumps to the other side.
    let settled = smoothstep(-lane.z, -lane.z * 0.45, place.y);
    // Metres behind the tug's middle along its loop, and ahead of it.
    let behind = ((boat - place.x) % perimeter + perimeter) % perimeter;
    let ahead = perimeter - behind;
    if ahead < TUG_HALF_LENGTH + 1.0 {
        // Bow wave: a collar of white water pushed off the stem and shoulders.
        let shoulder = TUG_HALF_BEAM * (1.0 - smoothstep(TUG_HALF_LENGTH - 2.5, TUG_HALF_LENGTH + 0.3, ahead));
        let collar = exp(-pow((across - shoulder - 0.35) / 0.4, 2.0));
        out.x = max(out.x, collar * 0.9);
        out.y = out.y + collar;
    }
    let age = behind / TUG_SPEED;
    if age < WAKE_SECONDS {
        let fade = exp(-age / 7.0) * settled;
        // From the bow, the arms spread at the Kelvin angle.
        let from_bow = behind + TUG_HALF_LENGTH;
        let arm = TUG_HALF_BEAM + from_bow * KELVIN_SLOPE;
        let arm_width = 0.35 + age * 0.06;
        let arm_line = exp(-pow((across - arm) / arm_width, 2.0)) * fade;
        let inside = 1.0 - smoothstep(arm * 0.55, arm, across);
        let transverse = (0.5 + 0.5 * cos(from_bow * 1.4)) * inside * fade;
        // Propeller wash: white and churned off the stern, widening and
        // settling into a glassy scar whose edges the swell breaks up and
        // bends, so it never reads as a band with straight sides.
        let stern = smoothstep(TUG_HALF_LENGTH - 1.0, TUG_HALF_LENGTH + 1.0, behind);
        let wander = (water_noise(vec2f(behind * 0.09, f32(i) * 7.0)) - 0.5) * (0.6 + age * 0.12);
        let ragged = water_noise(vec2f(behind * 0.45, across * 0.6 + f32(i) * 3.0));
        let wash_width = (1.2 + age * 0.22) * (0.7 + 0.6 * ragged);
        let off_axis = abs(place.y + wander);
        let wash = (1.0 - smoothstep(wash_width * 0.3, wash_width, off_axis)) * exp(-age / 4.5) * stern * settled;
        let scar = (1.0 - smoothstep(wash_width * 0.4, wash_width * 1.2, off_axis)) * exp(-age / 9.0) * stern * settled
            * smoothstep(0.25, 0.6, ragged + 0.2);
        // The arms break white only close behind the boat; further back they
        // are ridges that roughen the surface.
        let arm_foam = arm_line * 0.6 * smoothstep(1.0, 4.0, from_bow) * exp(-age / 2.5);
        out.x = max(out.x, max(wash, arm_foam));
        out.y = out.y + arm_line + transverse * 0.45;
        out.z = max(out.z, max(wash, scar * 0.5));
    }
    *wakes = out;
}

@vertex
fn vs_water(@location(0) position: vec3f, @location(2) uv: vec2f) -> WaterOut {
    let world = position + vec3f(0.0, water.settings.z, 0.0);
    var out: WaterOut;
    out.clip = frame.view_projection * vec4f(world, 1.0);
    out.world = world;
    out.uv = uv;
    return out;
}

// The wave page at `p` metres, `tile` metres across, turned by the unit vector `axis`
// and drifting `drift` tiles: x, z the surface's slope over the world's x and z, y the
// height above its middle, w the foam lace.
fn waves(p: vec2f, axis: vec2f, tile: f32, drift: vec2f, blur: f32) -> vec4f {
    let turned = vec2f(p.x * axis.x + p.y * axis.y, p.y * axis.x - p.x * axis.y);
    let page = textureSampleBias(water_waves, water_sampler, turned / tile + drift, blur);
    let slope = page.xy * 2.0 - 1.0;
    return vec4f(slope.x * axis.x - slope.y * axis.y, page.z - WAVE_MIDDLE, slope.x * axis.y + slope.y * axis.x, page.w);
}

// What foam covers where it lies `amount` thick (0..1) over the lace: threads first,
// then all but the holes.
fn foam_cover(lace: f32, amount: f32) -> f32 {
    return smoothstep(1.0 - amount, 1.5 - amount * 0.85, lace) * smoothstep(0.0, 0.12, amount);
}

@fragment
fn fs_water(input: WaterOut) -> @location(0) vec4f {
    // How much water one pixel spans: ripples, lace and glitter fade out where they
    // would only shimmer.
    let footprint = length(fwidth(input.world));
    if water.settings.x < 0.5 {
        // The harbor's water takes less of the sea mist than the air over it would
        // give: the basin keeps its colour and mirrors the far terminal instead of
        // fading to one pale band under the coast.
        let color = harbor_water(input, footprint);
        return vec4f(mix(color, apply_fog(color, input.world), HARBOR_FOG_SHARE), 1.0);
    }
    return vec4f(apply_fog(creek_water(input, footprint), input.world), 1.0);
}

fn harbor_water(input: WaterOut, footprint: f32) -> vec3f {
    let t = water.settings.w;
    let p = input.world.xz;
    let detail = 1.0 - smoothstep(0.08, 0.35, footprint);
    // Gusts and slicks: broad, slowly drifting patches where the wind roughens the
    // water or leaves it glassy, so no wave tile reads as a grid.
    let gust_a = textureSample(water_normals, water_sampler, p / 173.0 + vec2f(t * 0.0021, t * 0.0013)).r;
    let gust_b = textureSample(water_normals, water_sampler, vec2f(p.y, -p.x) / 91.0 - vec2f(t * 0.0017, 0.0)).g;
    let gust = smoothstep(0.38, 0.62, gust_a * 0.6 + gust_b * 0.4);
    // The swell rolling in, the chop riding on it across its line, and ripples. Near by both
    // are read some mips down: the page's sharp folds, drawn large, mirrored the sky as pale
    // curled strokes that read as scribbles, where broad soft slopes read as swell.
    let soft = 1.0 - smoothstep(0.05, 0.3, footprint);
    let swell = waves(p, vec2f(0.94, 0.34), 47.0, vec2f(t * 0.004, t * 0.027), 2.2 * soft);
    let chop = waves(p, vec2f(0.77, -0.64), 15.5, vec2f(-t * 0.013, t * 0.043), 3.4 * soft);
    let ripple = textureSample(water_normals, water_sampler, p / 3.1 + vec2f(t * 0.031, -t * 0.023)).rg * 2.0 - 1.0;
    // Foam's web, frayed by a finer one so its cells never show.
    let web = textureSample(water_waves, water_sampler, p / 8.3 + vec2f(swell.y * 0.06, t * 0.011)).a;
    let fray = textureSample(water_waves, water_sampler, vec2f(p.y, -p.x) / 3.4 + vec2f(t * 0.017, chop.y * 0.05));
    let lace = web * 0.5 + fray.a * 0.36 + fray.b * 0.24;

    // What stands in the water here.
    let field = textureSampleLevel(harbor_field, reflection_sampler, p / FIELD_SIZE + 0.5, 0.0);
    let metres = field.rg * field.rg * (FIELD_REACH + FIELD_LEAD) - FIELD_LEAD;
    let wall = max(metres.x, 0.0);
    let hull = max(metres.y, 0.0);
    let shore = min(wall, hull);
    let wake = tug_wakes(p, frame.camera_position.w);

    // Walls and hulls keep the wind off the water beside them.
    let exposure = mix(0.45, 1.0, smoothstep(1.0, 16.0, shore)) * mix(0.6, 1.2, gust);
    let slope = (swell.xz * 0.3 + chop.xz * 0.24) * exposure
        + ripple * 0.13 * (0.5 + 0.5 * gust) * mix(0.25, 1.0, detail) * (1.0 + wake.y * 0.6 + wake.z * 0.6);
    let height = (swell.y * 0.75 + chop.y * 0.5) * exposure;
    let normal = normalize(vec3f(-slope.x, 1.0, -slope.y));
    let world_to_eye = frame.camera_position.xyz - input.world;
    let range = length(world_to_eye);
    let eye = world_to_eye / range;
    let sun = water.sun_direction.xyz;
    let sun_color = water.sun_color.rgb;
    // Where a pixel spans many ripples the mirror and the glints take the calmer mean
    // surface, so far water shades as one soft sheen instead of streaks of the tile.
    let blurred = smoothstep(0.06, 0.45, footprint);
    let mirror_normal = normalize(mix(normal, vec3f(0.0, 1.0, 0.0), 0.65 * blurred));

    // The body: silty green over a quay's foot, the basin's teal, then the dredged
    // channel's blue, in broad bands where the tide mixes silt into the water.
    let silt = 1.0 - smoothstep(0.5, 11.0, wall);
    var body = mix(HARBOR_BASIN, HARBOR_DEEP, smoothstep(8.0, HARBOR_CHANNEL, shore));
    body = mix(body, HARBOR_SHALLOW, silt * 0.85) * mix(0.75, 1.15, gust_b);
    // Waves: dark troughs, and crests thin enough that the sun shines through.
    body = body * clamp(1.0 + height * 1.35, 0.4, 1.8);
    let lit_side = clamp(dot(slope, -normalize(sun.xz)) * 1.6 + 0.45, 0.0, 1.0);
    let crest = smoothstep(0.02, 0.42, height) * lit_side;
    // The quays' rubble toe, bent by the swell and gone into the depth a few metres out.
    let toe_depth = TOE_FOOT + wall * TOE_SHELF + (lace - 0.5) * 0.35;
    let toe = exp2(-toe_depth / TOE_CLARITY);
    body = mix(body, TOE_COLOR * mix(0.55, 1.25, lace), toe * TOE_SHOW);
    // Shade along hulls and quay faces, where the sky is half hidden; its edge wanders
    // with the swell so it never rules a line.
    let lee = 1.0 - smoothstep(0.0, 1.0, min(wall / 3.4, hull / 6.5) - swell.y * 0.5);
    body = mix(body, HARBOR_CONTACT, lee * 0.75);
    // Churned wash is aerated: paler and greener under the foam.
    let aerated = clamp(wake.z * 1.4 + field.b * 0.5, 0.0, 1.0);
    var scatter = body * (0.82 + 0.3 * max(dot(sun, normal), 0.0)) + CREST_COLOR * (crest * 0.24 + wake.y * 0.12);
    scatter = mix(scatter, CREST_COLOR * 1.4, aerated * 0.4);

    // The mirror: smeared into streaks down the view, more the farther off, and never
    // brighter than the sky's own gradient, since cloud tops broken up by the swell
    // read as a tiled white pattern from above.
    let far = smoothstep(HARBOR_GLOSSY_NEAR, HARBOR_GLOSSY_FAR, range);
    let distortion = mirror_normal.xz * (0.001 + 1.0 / range) * water.settings.y;
    let screen = input.clip.xy * frame.viewport.zw;
    let mirror_uv = vec2f(1.0 - screen.x, screen.y) + distortion;
    let smear = vec2f(normal.x * 0.004, HARBOR_SMEAR) * mix(0.25, 1.0, far);
    // The haze's light still to add, its share in alpha (`mirrored_haze`).
    let streaked = mirrored_haze(textureSampleLevel(reflection, reflection_sampler, mirror_uv, 0.0) * 0.4
        + textureSampleLevel(reflection, reflection_sampler, mirror_uv + smear * 1.6, 0.0) * 0.3
        + textureSampleLevel(reflection, reflection_sampler, mirror_uv - smear * 1.6, 0.0) * 0.3,
        input.world, water.settings.z);
    var reflected = streaked;
    var sky = streaked;
    if atmosphere_on() {
        let ray = reflect(-eye, mirror_normal);
        // A facet gathers light from round its ray, haze and cloud with the blue.
        let clear_sky = sky_gradient(normalize(vec3f(ray.x, max(ray.y, 0.0) + 0.12, ray.z)));
        sky = mix(clear_sky, vec3f(dot(clear_sky, WATER_LUMA)) * SKY_GATHERED, 0.45);
        // Held by brightness, not per channel, so a red hull keeps its colour, if paler.
        let ceiling = dot(sky, WATER_LUMA) * HARBOR_CLOUD_CEILING;
        let held = streaked * min(1.0, ceiling / max(dot(streaked, WATER_LUMA), 1e-4));
        reflected = mix(mix(held, dot(held, WATER_LUMA) * SKY_GATHERED, 0.35), sky, max(far * HARBOR_SKY_SHARE, exposure * 0.42) * (0.6 + 0.4 * gust));
    }
    // By the view's angle, the facets turned away from the eye showing more sky; even
    // at grazing angles some of the water body shows through the swell.
    let theta = clamp(dot(eye, mirror_normal), 0.0, 1.0);
    let away = clamp(dot(slope, normalize(eye.xz + vec2f(1e-4, 0.0))), 0.0, 1.0);
    let reflectance = HARBOR_F0 * (mix(1.25, 0.6, exposure) + away * 2.2) + (1.0 - HARBOR_F0) * pow(1.0 - theta, 5.0);
    let mirror_weight = clamp(reflectance * mix(1.2, 0.9, gust) * (1.0 - aerated * 0.5), 0.0, HARBOR_MIRROR_MAX);

    // The hulls', cranes' and quay's shade, its edge bent by the waves it falls on: the
    // sun's glints and its light through the swell go out; the mirrored sky stays.
    let bent = input.world + vec3f(slope.x, 0.0, slope.y) * 1.2;
    let sunlit = min(water_shadow(bent), 1.0 - field.a * 0.9);
    // The sun's broad sheen far down the water, and near by sparse glints where a
    // ripple on a wave's flank tilts its facet to the sun.
    let half_way = normalize(sun + eye);
    let sheen = pow(max(dot(half_way, mirror_normal), 0.0), 40.0) * blurred * 0.4;
    // They gather on the few crests the wind has roughened, never strewn over the water.
    let facet = normalize(vec3f(ripple * 1.1 - slope * 1.6, 1.0).xzy);
    let glint = smoothstep(0.955, 0.995, dot(facet, half_way)) * smoothstep(0.08, 0.26, height) * smoothstep(0.3, 0.7, gust) * (1.0 - smoothstep(0.05, 0.16, footprint));
    var color = mix(scatter * mix(WATER_SHADE, 1.0, sunlit), reflected * mix(0.75, 1.0, sunlit), mirror_weight)
        + sun_color * (sheen + glint * 0.9) * sunlit;

    // Foam, as an amount that the lace lets through: the swell surging against the
    // walls, broken along them into slaps and lulls and dragged out as it falls back;
    // a thin lap along the hulls, heavier round their ends; the wakes; whitecaps on
    // the open water's crests where it gusts.
    let surge = swell.y * 1.6 + chop.y * 0.8 + 0.5;
    let slap = (1.0 - smoothstep(0.1, 1.0 + clamp(surge, 0.0, 1.0) * 2.6, wall)) * clamp(0.3 + surge * 0.5, 0.0, 0.85);
    let drift = (1.0 - smoothstep(1.0, 8.0, wall)) * smoothstep(0.35, 0.75, gust_a * 0.5 + surge * 0.35) * 0.45;
    let lap = (1.0 - smoothstep(0.05, 0.9, hull)) * clamp(surge * 0.7, 0.1, 0.6);
    let ends = field.b * clamp(0.35 + surge * 0.6, 0.0, 0.9);
    let whitecap = smoothstep(0.16, 0.4, height) * gust * smoothstep(8.0, 26.0, shore) * 0.4;
    let amount = clamp(max(max(slap, drift), max(max(lap, ends), max(wake.x * 0.95, whitecap))), 0.0, 1.0);
    let foam = foam_cover(lace, amount);
    let lit_foam = FOAM_COLOR * (0.62 + 0.38 * max(dot(sun, normal), 0.0)) * mix(0.5, 1.0, sunlit);
    color = mix(color, lit_foam, foam * 0.82);
    // Right at a wall or a hull the water lies in its shade: a dark wet line that
    // seats them in the water.
    return color * mix(0.3, 1.0, smoothstep(0.0, 0.45 + footprint, shore));
}

// The Village's creek: clear shallow water over a silty bed, greener and darker down
// the middle, running along `uv.y`.
fn creek_water(input: WaterOut, footprint: f32) -> vec3f {
    let t = water.settings.w;
    let p = input.world.xz;
    let detail = 1.0 - smoothstep(0.08, 0.35, footprint);
    // Metres from the middle, and along the stream (about `CREEK_PITCH` a uv unit).
    let off = (input.uv.x * 2.0 - 1.0) * CREEK_HALF_WIDTH;
    let along = input.uv.y * CREEK_PITCH;
    // The current: long waves drawn out along the stream, and ripples it carries.
    let flow = textureSample(water_waves, water_sampler, vec2f(along / 38.0 - t * 0.045, off / 14.0));
    let chop = textureSample(water_waves, water_sampler, vec2f(along / 21.0 - t * 0.077, off / 11.0 + 0.37));
    let ripple = textureSample(water_normals, water_sampler, p / 3.1 + vec2f(t * 0.031, -t * 0.023)).rg * 2.0 - 1.0;
    let bed = textureSample(water_waves, water_sampler, p / 5.3 + ripple * 0.012).ba;
    let slope = (flow.rg * 2.0 - 1.0) * 0.15 + (chop.rg * 2.0 - 1.0) * 0.07 + ripple * 0.045 * detail;
    let height = (flow.b - WAVE_MIDDLE) * 0.6 + (chop.b - WAVE_MIDDLE) * 0.35;
    let normal = normalize(vec3f(-slope.x, 1.0, -slope.y));
    let world_to_eye = frame.camera_position.xyz - input.world;
    let range = length(world_to_eye);
    let eye = world_to_eye / range;
    let sun = water.sun_direction.xyz;
    let sun_color = water.sun_color.rgb;

    // The bed shelves as `village_landscape::valley_height_at` cuts it: its light comes
    // back through the water over it, the reds going first.
    let depth = CREEK_DEPTH * (1.0 - smoothstep(3.0, 8.6, abs(off) + (bed.x - 0.4) * 1.3)) - CREEK_SHELF;
    let clear = exp(-max(depth, 0.0) * vec3f(1.15, 0.6, 0.85));
    let ground = CREEK_BED * mix(0.6, 1.35, bed.y) * mix(0.75, 1.0, bed.x);
    var scatter = mix(CREEK_WATER * clamp(1.0 + height * 1.4, 0.4, 1.9), ground, clear);
    scatter = scatter * (0.8 + 0.3 * max(dot(sun, normal), 0.0));

    let distortion = normal.xz * (0.001 + 1.0 / range) * water.settings.y;
    let screen = input.clip.xy * frame.viewport.zw;
    let mirror = textureSampleLevel(reflection, reflection_sampler, vec2f(1.0 - screen.x, screen.y) + distortion, 0.0);
    let clear_mirror = mirrored_haze(mirror, input.world, water.settings.z);
    let mirrored = mix(clear_mirror, dot(clear_mirror, WATER_LUMA) * SKY_GATHERED, 0.5);
    let away = clamp(dot(slope, normalize(eye.xz + vec2f(1e-4, 0.0))), 0.0, 1.0);
    let reflectance = 0.06 + away * 0.2 + 0.85 * pow(1.0 - max(dot(normal, eye), 0.0), 5.0);
    let half_way = normalize(sun + eye);
    let facet = normalize(vec3f(ripple * 0.9 - slope * 2.2, 1.0).xzy);
    let glint = smoothstep(0.985, 1.0, dot(facet, half_way)) * smoothstep(0.14, 0.32, height) * (1.0 - smoothstep(0.05, 0.16, footprint));
    var color = mix(scatter, mirrored, clamp(reflectance, 0.0, 0.92)) + sun_color * glint * 0.35;

    // Foam where the current breaks against the banks, and riffles' threads down it.
    let bank = CREEK_HALF_WIDTH - abs(off);
    let edge = (1.0 - smoothstep(0.15, 1.35, bank)) * clamp(0.58 + height * 1.2, 0.25, 0.9);
    let riffle = smoothstep(0.16, 0.5, height) * 0.14;
    let foam = foam_cover(chop.a * 0.5 + bed.y * 0.6, max(edge, riffle)) * 0.72;
    color = mix(color, CREEK_FOAM, foam);
    // Damp shade where the water meets the bank.
    return color * mix(0.55, 1.0, smoothstep(0.0, 0.6, bank));
}
