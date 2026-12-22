// The harbor basin's still layers (`effects::bakes::HARBOR_WATER_FIELD`), drawn once
// over the 320 m round the port and read by the water with one tap: r the metres to
// the nearest quay or pier face and g to the nearest moored hull, both packed by
// `field_pack`, b how much what stands there churns the water (a hull's bow and
// transom, the buoys and the wake the tide draws off them), a the hulls' shade.

// Metres across the page, and the distance and lead its channels hold (`water.wgsl`).
const FIELD_SIZE = 320.0;
const FIELD_REACH = 40.0;
const FIELD_LEAD = 1.0;
// Half the square quay (`WaterShore::Basin`).
const FIELD_QUAY = 62.0;
// Toward the harbor's sun (`theme.rs`), which never moves.
const FIELD_SUN = vec3f(-50.0, 30.0, 38.0);

// What stands in the harbor basin besides the quay, as (centre x, centre z, half
// x, half z) in metres, axis-aligned: the moored hulls (`harbor_vessels::SHIPS`,
// an outline from x -34 to 36 and z ±7 before each ship's scale and quarter-turn
// yaw; the sheer boot-top band meets the water at the full outline), then the
// crane plinths (`CRANES`, 14 × 9 m), the forklift berths and the
// warehouse quays (`harbor_scenery`). Foam and hull shade hug these footprints: a
// footprint wider than the hull left a band of water inside it, which foamed into
// an even white outline round every ship.
const HULLS = array<vec4f, 3>(
    vec4f(-7.0, -80.0, 35.0, 7.0),
    vec4f(-77.0, -8.85, 5.95, 29.75),
    vec4f(77.0, 15.72, 5.04, 25.2),
);
// Which way along its long axis each hull's bow points (`harbor_vessels::SHIPS`
// yaw), and its waterline taper (`harbor_vessels::OUTLINE`) as fractions of the
// half length from the middle: the bow narrows from 0.66 to the shoulder at 0.86
// (at 0.69 of the beam) and to the stem at 1, the stern from 0.89 to 0.69 of the
// beam at the transom.
const HULL_BOWS = array<f32, 3>(1.0, -1.0, 1.0);
const HULL_ROUNDING = 1.0;
// Height above the water of the hulls' shadow-casting bulk (freeboard and the
// lower tiers of cargo), metres.
const HULL_SHADOW_HEIGHT = 7.0;
const PIERS = array<vec4f, 8>(
    vec4f(-40.0, -65.0, 7.0, 4.5),
    vec4f(40.0, -65.0, 7.0, 4.5),
    vec4f(-65.5, 16.0, 3.375, 5.25),
    vec4f(65.5, -20.0, 3.375, 5.25),
    vec4f(-65.0, 43.0, 3.5, 6.5),
    vec4f(65.0, 43.0, 3.5, 6.5),
    vec4f(-115.0, 0.0, 11.0, 66.0),
    vec4f(115.0, 0.0, 11.0, 66.0),
);
// The channel buoys (`harbor_scenery::BUOYS`), x and z, the radius of their
// floats, and the way the tide streams past them (unit x/z): each sits in a
// collar of lapping foam and trails a short wake downstream.
const BUOYS = array<vec2f, 8>(
    vec2f(-74.0, -101.0),
    vec2f(52.0, -106.0),
    vec2f(-41.0, 86.0),
    vec2f(12.0, 99.0),
    vec2f(58.0, 83.0),
    vec2f(-141.0, -18.0),
    vec2f(139.0, 28.0),
    vec2f(-96.0, 92.0),
);
const BUOY_RADIUS = 0.8;
const TIDE = vec2f(0.8, 0.6);

fn rounded_box_distance(p: vec2f, footprint: vec4f, radius: f32) -> f32 {
    let q = abs(p - footprint.xy) - footprint.zw + radius;
    return length(max(q, vec2f(0.0))) + min(max(q.x, q.y), 0.0) - radius;
}

// Metres from `p` to the waterline of hull `i`, negative inside: its half beam
// where the point lies along the hull, so the water hugs the pointed bow and the
// tapered stern, not a box round them.
fn hull_distance(p: vec2f, i: i32) -> f32 {
    let hull = HULLS[i];
    let along_x = hull.z > hull.w;
    let q = p - hull.xy;
    let along = select(q.y, q.x, along_x);
    let across = select(q.x, q.y, along_x);
    let reach = select(hull.w, hull.z, along_x);
    let breadth = select(hull.z, hull.w, along_x);
    let u = along * HULL_BOWS[i] / reach;
    let bow = select(mix(1.0, 0.69, (u - 0.66) / 0.2), mix(0.69, 0.0, (u - 0.86) / 0.14), u > 0.86);
    let taper = select(select(1.0, mix(1.0, 0.69, (-u - 0.89) / 0.11), u < -0.89), bow, u > 0.66);
    return rounded_box_distance(vec2f(along, across), vec4f(0.0, 0.0, reach, breadth * clamp(taper, 0.0, 1.0)), HULL_ROUNDING);
}

// How deep in the moored hulls' shadow `p` lies, 0..1: the sun-lit shadow map ends
// at the arena's margin, so each hull's freeboard and cargo are swept away from the
// sun as its outline raised step by step, with a soft edge for the rippled water.
fn hull_shade(p: vec2f) -> f32 {
    let reach = -FIELD_SUN.xz / FIELD_SUN.y;
    var shade = 0.0;
    for (var i = 0; i < 3; i++) {
        // Only hulls whose shadow could reach this far are swept.
        if hull_distance(p, i) <= HULL_SHADOW_HEIGHT * length(reach) + 2.0 {
            for (var k = 1; k <= 4; k++) {
                let d = hull_distance(p - reach * (HULL_SHADOW_HEIGHT * f32(k) * 0.25), i);
                shade = max(shade, 1.0 - smoothstep(-1.2, 1.4, d));
            }
        }
    }
    return shade;
}

// Metres as the page stores them: fine close to a face, coarse out in the channel.
fn field_pack(metres: f32) -> f32 {
    return sqrt(clamp((metres + FIELD_LEAD) / (FIELD_REACH + FIELD_LEAD), 0.0, 1.0));
}

@fragment
fn fs_bake(input: BakeOut) -> @location(0) vec4f {
    let p = (input.uv - 0.5) * FIELD_SIZE;
    var wall = max(abs(p.x), abs(p.y)) - FIELD_QUAY;
    for (var i = 0; i < 8; i++) {
        wall = min(wall, rounded_box_distance(p, PIERS[i], 0.3));
    }
    var hull = 1e3;
    var churn = 0.0;
    for (var i = 0; i < 3; i++) {
        let d = hull_distance(p, i);
        hull = min(hull, d);
        // Moored, so no bow wave: the swell slaps white round the bow and the transom
        // and only laps along the flat sides, where an even white outline would read as
        // a sticker round the hull.
        let along_x = HULLS[i].z > HULLS[i].w;
        let q = p - HULLS[i].xy;
        let along = abs(select(q.y, q.x, along_x)) / select(HULLS[i].w, HULLS[i].z, along_x);
        churn = max(churn, smoothstep(0.62, 1.0, along) * (1.0 - smoothstep(0.3, 4.5, d)));
    }
    // The buoys: a collar where the swell laps each float and the tide's short wake.
    for (var i = 0; i < 8; i++) {
        let q = p - BUOYS[i];
        let off = length(q) - BUOY_RADIUS;
        let down = dot(q, TIDE);
        let side = abs(dot(q, vec2f(-TIDE.y, TIDE.x)));
        let trail = (1.0 - smoothstep(0.3, 1.1 + max(down, 0.0) * 0.12, side)) * smoothstep(0.0, 1.0, down)
            * (1.0 - smoothstep(2.0, 11.0, down));
        churn = max(churn, max(1.0 - smoothstep(0.1, 1.1, off), trail * 0.7));
    }
    return vec4f(field_pack(wall), field_pack(hull), churn, hull_shade(p));
}
