// The cover rocks' broken stone, baked once (`effects::bakes::QUARRY_ROCK_RELIEF`)
// after `quarry_rock_pages.wgsl`'s page layout: two repeating pages side by side, a
// quarried face (fractured beds, offset joints, chipped arrises) and a caprock top
// (sheets of stone flaking off in steps, wandering joints, pits). Each texel holds the
// relief's slope along the page's u and v (rg), how open the stone is to the sky
// (b: 0 deep in a crack, 1 on a lip) and its own tone (a: 0.5 the stone's mean).
//
// `sandstone.wgsl` reads one page per pixel, so all of this costs a rock pixel one
// sample. Everything repeats over a page: each noise wraps at its own lattice period.

// A hash of a lattice corner that repeats every `period` cells: two numbers in [0, 1).
fn rock_hash(cell: vec2f, period: vec2f, salt: f32) -> vec2f {
    let c = cell - floor(cell / period) * period;
    var q = fract(vec3f(c.x, c.y, c.x + salt) * vec3f(0.1031, 0.1030, 0.0973) + salt * 0.137);
    q += dot(q, q.yzx + 33.33);
    return fract((q.xx + q.yz) * q.zy);
}

// Smooth value noise in [0, 1], repeating every `period` cells.
fn rock_noise(p: vec2f, period: vec2f, salt: f32) -> f32 {
    let i = floor(p);
    let f = p - i;
    let u = f * f * (3.0 - 2.0 * f);
    return mix(
        mix(rock_hash(i, period, salt).x, rock_hash(i + vec2f(1.0, 0.0), period, salt).x, u.x),
        mix(rock_hash(i + vec2f(0.0, 1.0), period, salt).x, rock_hash(i + vec2f(1.0, 1.0), period, salt).x, u.x),
        u.y,
    );
}

// Four octaves of it, `cells` across the page at the first.
fn rock_fbm(uv: vec2f, cells: vec2f, salt: f32) -> f32 {
    return rock_noise(uv * cells, cells, salt) * 0.5
        + rock_noise(uv * cells * 2.0, cells * 2.0, salt + 3.0) * 0.26
        + rock_noise(uv * cells * 4.0, cells * 4.0, salt + 7.0) * 0.15
        + rock_noise(uv * cells * 8.0, cells * 8.0, salt + 11.0) * 0.09;
}

struct RockRelief {
    // Metres above the stone's mean plane.
    height: f32,
    // Openness and tone, as stored.
    open: f32,
    tone: f32,
}

// Stone struck into facets: each cell of a jittered lattice is a plane tipped its own
// way, so neighbours meet along sharp, irregular breaks. About -1 to 1.
fn rock_facets(uv: vec2f, cells: vec2f, salt: f32) -> f32 {
    let g = uv * cells;
    let id = floor(g);
    var nearest = 8.0;
    var height = 0.0;
    for (var j = -1; j <= 1; j++) {
        for (var i = -1; i <= 1; i++) {
            let o = vec2f(f32(i), f32(j));
            let at = rock_hash(id + o, cells, salt);
            let away = g - (id + o + at);
            let d = dot(away, away);
            if d < nearest {
                nearest = d;
                let tip = rock_hash(id + o, cells, salt + 1.0) - 0.5;
                height = dot(tip, away) * 1.6 + (rock_hash(id + o, cells, salt + 2.0).x - 0.5) * 0.7;
            }
        }
    }
    return height;
}

// Beds on the face page.
const FACE_BEDS = 9.0;

// A quarried face: beds of uneven thickness, each broken by joints of its own into
// blocks that stand proud or have dropped back, their edges knocked off.
fn rock_face(uv: vec2f) -> RockRelief {
    let rough = rock_fbm(uv, vec2f(6.0, 9.0), 1.0);
    let fine = rock_fbm(uv, vec2f(26.0, 40.0), 5.0);
    // Edges wander and fray instead of running as masonry.
    let fray = (rock_noise(uv * vec2f(7.0, 7.0), vec2f(7.0), 21.0) - 0.5) * 0.055
        + (rock_noise(uv * vec2f(30.0, 30.0), vec2f(30.0), 23.0) - 0.5) * 0.02;
    let y = (uv.y + fray) * FACE_BEDS;
    // The bed holding the point: partings jitter about an even lattice.
    var bed = floor(y);
    var low = bed + (rock_hash(vec2f(bed, 3.0), vec2f(FACE_BEDS, 64.0), 2.0).x - 0.5) * 0.8;
    if y < low {
        bed -= 1.0;
        low = bed + (rock_hash(vec2f(bed, 3.0), vec2f(FACE_BEDS, 64.0), 2.0).x - 0.5) * 0.8;
    }
    var high = bed + 1.0 + (rock_hash(vec2f(bed + 1.0, 3.0), vec2f(FACE_BEDS, 64.0), 2.0).x - 0.5) * 0.8;
    if y >= high {
        bed += 1.0;
        low = high;
        high = bed + 1.0 + (rock_hash(vec2f(bed + 1.0, 3.0), vec2f(FACE_BEDS, 64.0), 2.0).x - 0.5) * 0.8;
    }
    let bed_hash = rock_hash(vec2f(bed, 17.0), vec2f(FACE_BEDS, 64.0), 4.0);
    // Its joints: thick beds part into few wide blocks, thin ones into many.
    let blocks = 3.0 + floor(bed_hash.x * 4.0);
    let joint_fray = (rock_noise(vec2f(uv.y * 24.0, bed), vec2f(24.0, 64.0), 31.0) - 0.5) * 0.05
        + (rock_noise(uv * vec2f(9.0, 13.0), vec2f(9.0, 13.0), 33.0) - 0.5) * 0.05;
    let x = (uv.x + joint_fray) * blocks;
    let row = bed - floor(bed / FACE_BEDS) * FACE_BEDS + 40.0;
    var block = floor(x);
    var left = block + (rock_hash(vec2f(block, row), vec2f(blocks, 128.0), 6.0).x - 0.5) * 0.7;
    if x < left {
        block -= 1.0;
        left = block + (rock_hash(vec2f(block, row), vec2f(blocks, 128.0), 6.0).x - 0.5) * 0.7;
    }
    var right = block + 1.0 + (rock_hash(vec2f(block + 1.0, row), vec2f(blocks, 128.0), 6.0).x - 0.5) * 0.7;
    if x >= right {
        block += 1.0;
        left = right;
        right = block + 1.0 + (rock_hash(vec2f(block + 1.0, row), vec2f(blocks, 128.0), 6.0).x - 0.5) * 0.7;
    }
    let own = rock_hash(vec2f(block, row), vec2f(blocks, 128.0), 8.0);
    let own2 = rock_hash(vec2f(block, row), vec2f(blocks, 128.0), 12.0);
    // Metres to the block's partings and joints.
    let to_bed = min(y - low, high - y) / FACE_BEDS * ROCK_FACE_METRES;
    // Most joints are tight: a hairline and a small step; a few have opened.
    let left_open = rock_hash(vec2f(block, row), vec2f(blocks, 128.0), 14.0).x;
    let right_open = rock_hash(vec2f(block + 1.0, row), vec2f(blocks, 128.0), 14.0).x;
    let joint_open = smoothstep(0.55, 0.85, select(right_open, left_open, x - left < right - x));
    let to_joint = min(x - left, right - x) / blocks * ROCK_FACE_METRES;
    // The partings open and pinch shut along their run too.
    let parted = 0.25 + 0.75 * smoothstep(0.35, 0.62, rock_noise(vec2f(uv.x * 8.0, bed), vec2f(8.0, 64.0), 35.0));
    // Arrises weather round, more on some blocks; the corners go first.
    let worn = 0.03 + 0.13 * own2.x * own2.x;
    let edge_bed = (1.0 - smoothstep(0.0, worn, to_bed)) * (0.35 + 0.65 * parted);
    let edge_joint = (1.0 - smoothstep(0.0, worn, to_joint)) * (0.1 + 0.9 * joint_open);
    let edge = min(edge_bed * edge_bed + edge_joint * edge_joint, 1.4);
    let crack = max((1.0 - smoothstep(0.01, 0.035, to_bed)) * parted, (1.0 - smoothstep(0.004, 0.024, to_joint)) * (0.12 + 0.88 * joint_open));
    let facets = rock_facets(uv + vec2f(fray, fray * 0.6), vec2f(9.0, 15.0), 101.0);
    // Spalls: scoops where a flake has come off the face, sharp above, fading below.
    let spall_field = rock_fbm(uv, vec2f(5.0, 7.0), 41.0) + (fine - 0.5) * 0.12;
    let spall = smoothstep(0.55, 0.585, spall_field);
    // Thin laminae weathered in relief along the softer beds.
    let lamina = rock_noise(vec2f(uv.x * 5.0, (uv.y + fray * 0.4) * 84.0), vec2f(5.0, 84.0), 51.0);
    let soft = smoothstep(0.45, 0.75, bed_hash.y);
    var r: RockRelief;
    r.height = (own.x - 0.5) * 0.05 + (bed_hash.y - 0.5) * 0.16 - edge * 0.06 - crack * 0.04
        + facets * 0.075 + (rough - 0.5) * 0.2 + (fine - 0.5) * 0.045
        - spall * 0.035 + (lamina - 0.5) * (0.012 + 0.03 * soft);
    r.open = clamp(1.0 - crack * 0.75 - edge * 0.2 - spall * 0.12 + (rough - 0.5) * 0.5 + (fine - 0.5) * 0.35 - (1.0 - lamina) * 0.16 * soft, 0.0, 1.0);
    // Each block its own shade, fresh pale stone where it spalled.
    r.tone = clamp(0.5 + (own.y - 0.5) * 0.16 + (bed_hash.y - 0.5) * 0.5 + facets * 0.12 + spall * 0.12 + (fine - 0.5) * 0.4 + (rough - 0.5) * 0.3, 0.0, 1.0);
    return r;
}

// A caprock top: broad quiet planes parted by a few long fractures, one or two of them
// wide open and the rest closing to hairlines, with a sheet of stone peeled back here and
// there. Dust settles in the shallow basins between.
fn rock_top(uv: vec2f) -> RockRelief {
    let warp = vec2f(rock_fbm(uv, vec2f(5.0), 61.0), rock_fbm(uv, vec2f(5.0), 67.0)) - 0.5;
    let fine = rock_fbm(uv, vec2f(34.0), 71.0);
    let broad = rock_fbm(uv, vec2f(2.0), 73.0);
    // Ledges: the stone has weathered back in two sheets, each a riser along a level of
    // the broad field with a chipped rim above it and shade and sand below. Their run is
    // ragged, and each dies out along parts of it, so it never closes on itself.
    let chipped = (rock_noise(uv * 21.0, vec2f(21.0), 109.0) - 0.5) * 0.05;
    let level = broad + warp.x * 0.3 + chipped + (fine - 0.5) * 0.08;
    let peeled = smoothstep(vec2f(0.36), vec2f(0.56), vec2f(rock_noise(uv * 3.0, vec2f(3.0), 89.0), rock_noise(uv * 3.0, vec2f(3.0), 97.0)));
    let above = level - vec2f(0.44, 0.57);
    let rises = dot(smoothstep(vec2f(-0.01), vec2f(0.01), above), 0.3 + 0.7 * peeled);
    let foot = dot((1.0 - smoothstep(vec2f(0.0), vec2f(0.035), abs(above + 0.018))), peeled);
    let lip = dot((1.0 - smoothstep(vec2f(0.0), vec2f(0.022), abs(above - 0.022))), peeled);
    // Sand banked against each riser, thinning away from it.
    let drifted = dot(smoothstep(vec2f(-0.13), vec2f(-0.03), above) * (1.0 - step(vec2f(0.0), above)), peeled);
    // Fractures: the borders of a few big slabs, bent and ragged as they run. Each border has its own strength.
    let cells = vec2f(2.0);
    let ragged = (vec2f(rock_noise(uv * 13.0, vec2f(13.0), 103.0), rock_noise(uv * 13.0, vec2f(13.0), 107.0)) - 0.5) * 0.034;
    let g = (uv + warp * 0.13 + ragged + (fine - 0.5) * 0.03) * cells;
    let id = floor(g);
    var f1 = 8.0;
    var f2 = 8.0;
    var slab = id;
    var beside = id;
    for (var j = -1; j <= 1; j++) {
        for (var i = -1; i <= 1; i++) {
            let o = vec2f(f32(i), f32(j));
            let h = rock_hash(id + o, cells, 81.0);
            let d = length(id + o + 0.1 + h * 0.8 - g);
            if d < f1 {
                f2 = f1;
                beside = slab;
                f1 = d;
                slab = id + o;
            } else if d < f2 {
                f2 = d;
                beside = id + o;
            }
        }
    }
    let own = rock_hash(slab, cells, 83.0);
    let other = rock_hash(beside, cells, 83.0);
    let to_joint = (f2 - f1) / cells.x * ROCK_TOP_METRES;
    // The pair of slabs names the border, the same from either side.
    let strength = smoothstep(0.25, 0.75, fract((own.x + other.x) * 7.31 + own.y * other.y * 5.7));
    // It narrows and widens along its run, and never breaks off.
    let run = 0.45 + 0.55 * smoothstep(0.35, 0.7, rock_noise(uv * 5.0, vec2f(5.0), 87.0));
    let gape = mix(0.012, 0.085, strength * run);
    let joint = (1.0 - smoothstep(gape * 0.45, gape, to_joint)) * mix(0.3, 1.0, strength);
    let shoulder = (1.0 - smoothstep(0.0, 0.26, to_joint)) * strength * run;
    // Dust in the basins fills the fine relief there.
    let basin = max(smoothstep(0.5, 0.36, broad + warp.y * 0.2 + (fine - 0.5) * 0.2), drifted * 0.85);
    let bare = 1.0 - basin * 0.7;
    let pit = smoothstep(0.72, 0.84, rock_noise(uv * 58.0, vec2f(58.0), 91.0)) * smoothstep(0.5, 0.7, rock_noise(uv * 5.0, vec2f(5.0), 93.0)) * bare;
    let facets = rock_facets(uv + warp * 0.05, vec2f(7.0), 111.0) * bare;
    var r: RockRelief;
    r.height = rises * 0.085 + facets * 0.035 + (own.x - 0.5) * 0.06 * strength - shoulder * shoulder * 0.06 - joint * 0.1
        + (broad - 0.5) * 0.08 + (fine - 0.5) * 0.07 * bare - pit * 0.02;
    r.open = clamp(0.86 - joint * 0.85 - shoulder * 0.1 - foot * 0.42 + lip * 0.14 - pit * 0.35 + (fine - 0.5) * 0.4 * bare, 0.0, 1.0);
    r.tone = clamp(0.48 + (own.y - 0.5) * 0.16 + facets * 0.1 + basin * 0.3 + shoulder * 0.1 + lip * 0.3 - foot * 0.12 + (fine - 0.5) * 0.5 * bare, 0.0, 1.0);
    return r;
}

@fragment
fn fs_bake(input: BakeOut) -> @location(0) vec4f {
    let top = input.uv.x >= 0.5;
    // Undo the page's gutters: they repeat the page's other edge.
    let across = (fract(input.uv.x * 2.0) - ROCK_PAGE_GUTTER) / (1.0 - 2.0 * ROCK_PAGE_GUTTER);
    let uv = vec2f(across, input.uv.y) + 1.0;
    let reach = 1.0 / 900.0;
    var here: RockRelief;
    var u: f32;
    var v: f32;
    var metres: f32;
    if top {
        metres = ROCK_TOP_METRES;
        here = rock_top(uv);
        u = rock_top(uv + vec2f(reach, 0.0)).height;
        v = rock_top(uv + vec2f(0.0, reach)).height;
    } else {
        metres = ROCK_FACE_METRES;
        here = rock_face(uv);
        u = rock_face(uv + vec2f(reach, 0.0)).height;
        v = rock_face(uv + vec2f(0.0, reach)).height;
    }
    let slope = (vec2f(u, v) - here.height) / (reach * metres);
    return vec4f(clamp(slope / ROCK_SLOPE_RANGE, vec2f(-1.0), vec2f(1.0)) * 0.5 + 0.5, here.open, here.tone);
}
