// Harbor Havoc's surfaces worked out in world space (`effects_scenery::HARBOR_APRON`),
// so slabs, stains and wear never repeat with a texture tile. Extra texture 0 is
// the dock concrete tile, the grain of every mode; its broad blotches are divided
// out (a high-pass against a blurred sample) so they never stamp a pattern.
// params[0].x is the `ApronMode`: 0 concrete, 1 asphalt lane along z, 2 asphalt
// lane along x, 3 alpha-tested marking, 4 transparent label (its map is the
// lettering), 5 quay wall faces (the horizontal coordinate follows the face, y
// climbs out of the water), 6 ship hull plating (7, the far shore, is the
// `harbor_shore.wgsl` effect of its own), 8 a spawn pad's
// steel deck (team paint in the vertex color, the pad's own coordinates in the uv),
// 10 a cover
// container's paint (standard, over its wear tile), shaded per box, 11 the sea
// wall's parapet round the apron, 12 a precast barrier.
//
// The modes fall into three kinds, one shader for all of them (`registry.rs`): the
// ground (`apron_ground`, concrete and asphalt), the paint blended over it
// (`apron_paint`) and the structures (`apron_structure`).
// The ground covers most of the screen, so it works out only its crisp detail per
// pixel (grain, slab joints and tones, covers, the asphalt's aggregate, sections and
// gutters); everything else is still and is baked once into the wear texture, extra
// texture 1 (`harbor_apron_wear.wgsl`): grime, stains, oil, wheel tracks, tyre lines,
// cracks, patches, broken corners, prints, damp and puddles, contact shade. Worked out
// per pixel, those layers cost the harbor's main view several milliseconds a frame.

const APRON_LUMA = vec3f(0.2126, 0.7152, 0.0722);
// Slab edge in metres; the joints are sawn on this grid and every third one is a
// sealed expansion joint.
const APRON_SLAB = 6.0;
const APRON_EXPANSION = 18.0;
// Half width of a sawn joint and of an expansion joint's sealant, metres.
const APRON_JOINT = 0.014;
const APRON_SEALANT = 0.022;
// Width of the worn arris either side of a joint, metres: it catches the sun on
// one side and falls into shade on the other.
const APRON_ARRIS = 0.07;
// Mean linear luminance of the dock tile, so its grain multiplies around 1.
const APRON_TILE_MEAN = 0.2;
// How far the grain's contrast is drawn out into the concrete's grit.
const APRON_GRIT = 1.4;
// Mip bias of the blurred grain sample that the high-pass divides by.
const APRON_GRAIN_BLUR = 5.0;
// Oil spills, utility covers, the yard's old weathered stains, the rubber arcs of
// turning trucks and ghosts of removed paint are scattered on these grids, metres.
const APRON_STAIN_CELL = 7.0;
const APRON_COVER_CELL = 13.0;
const APRON_OLD_STAIN_CELL = 17.0;
const APRON_SCUFF_CELL = 15.0;
const APRON_GHOST_CELL = 11.0;
const APRON_TRACK_CELL = 9.0;
// Some cells of this grid keep the print of a container that stood there for a
// season: half its width and half the lengths of a 20 and a 40 foot box, metres.
const APRON_FOOTPRINT_CELL = 16.0;
const APRON_FOOTPRINT_HALF_WIDTH = 1.22;
const APRON_FOOTPRINT_HALF_LENGTHS = vec2f(3.03, 6.1);
// Linear color of the tar sealant run into the joints and over the worst cracks.
// The grid the road paint's cracks lie in, metres.
const APRON_CRACK_CELL = 0.5;
const APRON_TAR = vec3f(0.028, 0.027, 0.028);
// What the lanes' binder keeps of its paint colour: bitumen, clearly darker than the slabs so
// the roads read first from the air, never near black, where shadows and wrecks would drown.
// It cancels the paint's blue, which the sky's light alone turned navy in shade.
const APRON_BINDER = vec3f(0.545, 0.55, 0.55);
// The sunlight that the yard throws back onto its own shade: a share of the sun's, warm, too
// little to see where the sun lies, so one shadow keeps one colour over slab and lane. The
// pale slabs show the sky's blue more: theirs is warmer and takes a little of the blue away
// (their wear texture gives it back in the sun, `WEAR_BLEACH`).
const APRON_WARM_FILL = vec3f(0.0115, 0.009, 0.0);
const APRON_SLAB_FILL = vec3f(0.019, 0.014, -0.023);
// Length of a relaid stretch of asphalt lane, metres.
const APRON_SECTION = 23.0;
// Harbor water level (`harbor_water::HARBOR_WATER_HEIGHT`) and how far the tide
// stains the quay wall above it.
const APRON_SEA_LEVEL = -2.2;
const APRON_TIDE = 1.0;
// Spacing of the quay wall's vertical expansion joints, metres.
const APRON_WALL_JOINT = 12.0;
// Farthest a container's casting rust reaches from the casting, metres (with a
// margin over the 1.2 m its widest fade spans).
const APRON_CASTING_REACH = 1.25;
// Inner face of the boundary wall (`sim::data::ARENA`).
const APRON_ARENA = 60.0;
// How far into the bays the trucks' rubber polishes the slabs beside a lane, metres.
const APRON_POLISH_REACH = 9.0;
// Distance of a truck's wheel paths from the middle of its traffic half, metres.
const APRON_WHEEL_OFFSET = 0.9;
// Width of the drainage channel along a lane's open edges (outside its painted
// edge line, `harbor_scenery::EDGE_LINE_INSET`), and the pitch of its gratings.
const APRON_GUTTER = 0.26;
const APRON_GRATE_PITCH = 13.0;
// Traffic lanes as (centre, half width): along z (centre x), then along x (centre
// z), as `harbor_scenery::LANES_ALONG_Z` and `LANES_ALONG_X`, and how far each
// runs from the arena's centre along its length.
const APRON_LANES_Z = array<vec2f, 3>(vec2f(-52.0, 5.0), vec2f(0.0, 7.5), vec2f(52.0, 5.0));
const APRON_LANES_X = array<vec2f, 3>(vec2f(-45.0, 5.0), vec2f(0.0, 5.0), vec2f(45.0, 5.0));
const APRON_LANE_REACH = 59.0;
// Fixed cover standing on the apron as (centre x, centre z, half x, half z), as
// laid out in `harbor_layout`: the twelve indestructible containers, which rust
// where their castings stand, and six concrete barriers. Ground beside them
// darkens with contact occlusion and collects grime. The layout is symmetric, so
// each set is listed for one quadrant: the containers and the side barriers
// mirror across both axes (measured from |x|, |z|), the end barriers across the
// centre (measured from the point turned into the north half). Of a box and its
// mirror images the one in the point's own quadrant is the nearest whenever any
// is within 54 m, far beyond the 7 m where the ground stops taking their shade.
const APRON_CONTAINER_QUADRANT = array<vec4f, 3>(
    vec4f(30.0, 12.0, 3.0, 7.0),
    vec4f(30.0, 32.0, 3.0, 7.0),
    vec4f(13.0, 8.0, 6.0, 2.5),
);
const APRON_SIDE_BARRIER = vec4f(43.0, 0.0, 0.6, 5.0);
const APRON_END_BARRIERS = array<vec4f, 2>(
    vec4f(10.0, 55.0, 4.0, 0.55),
    vec4f(34.0, 55.0, 4.0, 0.55),
);
// The wear texture covers this square round the arena's centre, metres
// (`effects::bakes::HARBOR_APRON_WEAR`), and holds the ground's color multiplier
// over this range in rgb and its roughness in a.
const APRON_WEAR_EXTENT = 128.0;
const APRON_WEAR_RANGE = 2.0;
// A spawn pad's radius (`harbor_scenery::PAD_RADIUS`), the inner edge of its hazard
// rim and the radius of its bolt circle, metres.
const PAD_RADIUS = 2.65;
const PAD_RIM = 2.33;
const PAD_BOLTS = 1.92;
// The chevron that points into the arena: how far out its tip is painted, how far its
// arms sweep back per metre across, half its stroke, and how far across they reach.
const PAD_CHEVRON_TIP = 1.12;
const PAD_CHEVRON_SWEEP = 1.1;
const PAD_CHEVRON_HALF = 0.36;
const PAD_CHEVRON_REACH = 1.5;
// How much of the team's saturation a pad's paint keeps.
const PAD_SATURATION = 0.72;
// How far in from its edges the chevron's paint chips, metres.
const PAD_CHIP_REACH = 0.14;
// Cover containers each stand inside one cell of this grid (`harbor_layout`), so
// a box takes one shade of its line's color from its cell.
const CONTAINER_CELL = 20.0;
// Height of a cover container (`harbor_layout`), metres, and the linear color of its
// rust.
const CONTAINER_HEIGHT = 3.6;
const CONTAINER_RUST = vec3f(0.082, 0.04, 0.025);
// The oxide red of the orange line's reddest boxes, to their paint's red.
const CONTAINER_OXIDE = vec3f(0.385, 0.068, 0.079);
// Section of a container's roof rails (`harbor_models::RAIL`), metres, and the
// distances from the camera between which its paint's finest wear fades out.
const CONTAINER_RAIL = 0.16;
// Bays of five wall ribs and of three roof ribs in one repeat of the wear tile
// (`harbor_models::TILE_RIBS`, `TILE_ROOF_RIBS`).
// (and the roof ribs in a repeat: a rib's crest is the first two fifths of its pitch, its
// groove from half to nine tenths, `PROFILE_BREAKS`).
const CONTAINER_ROOF_RIBS = 16.0;
const CONTAINER_WALL_BAYS = 2.4;
const CONTAINER_ROOF_BAYS = 16.0 / 3.0;
const CONTAINER_NEAR = vec2f(5.0, 10.0);
// The wear tile's alpha runs from 1 where the paint is sound to `RUSTIEST_ALPHA` (0.35,
// `generate-harbor-textures.ts`) at the heart of the rust: the scale back to 0..1.
const CONTAINER_RUST_SPAN = 1.0 / 0.65;
// How far a box's paint turns round the color wheel from its line's, radians.
const CONTAINER_HUE_SPREAD = 0.85;
// Share of the sunlight that the apron throws back up onto a container's walls.
const CONTAINER_BOUNCE = 0.045;
// The same off the sky and the water onto the ships' white upperworks, cooler.
const ENAMEL_FILL = vec3f(0.022, 0.03, 0.042);

// The sea wall's parapet (`harbor_surfaces::harbor_parapet`, the boundary cover of
// `sim::harbor_layout`): its height and the depth of its capping beam, the length
// of a capping stone and of a precast panel, the kerb band's height, the line down
// the middle of the wall (metres from the arena's centre), the inner arris of its
// cap, and the pitch and reach of the bollards on its top (`harbor_scenery`), whose
// bases weep rust down both faces.
const PARAPET_TOP = 1.2;
const PARAPET_CAP = 0.3;
// How far the capping beam overhangs the panels, and the chamfer along its top
// arrises (`harbor_surfaces::PARAPET_CHAMFER`), metres.
const PARAPET_OVERHANG = 0.05;
const PARAPET_CHAMFER = 0.2;
// Length of a run of the wall repainted in one go, metres.
const PARAPET_PAINT_RUN = 9.0;
const PARAPET_STONE = 2.0;
const PARAPET_PANEL = 4.0;
const PARAPET_KERB = 0.32;
const PARAPET_MIDDLE = 61.0;
// Half the wall's thickness (`sim::arena::BOUNDARY_THICKNESS`), metres.
const PARAPET_HALF = 1.0;
const PARAPET_BOLLARDS = 24.0;
const PARAPET_BOLLARD_REACH = 48.0;
// Heights of the two rows of form-tie plugs down each panel, their pitch along it
// and their radius, metres.
const PARAPET_TIE_ROWS = vec2f(0.5, 0.84);
const PARAPET_TIE_PITCH = 1.0;
const PARAPET_TIE_RADIUS = 0.022;
// Period of the diagonal hazard stripes along the kerb band and along the inner
// chamfer, metres, and the linear hazard paints (`harbor_scenery::LINE_YELLOW` and a near
// black).
const PARAPET_KERB_STRIPE = 1.1;
const PARAPET_TOP_STRIPE = 1.2;
const HAZARD_YELLOW = vec3f(0.62, 0.405, 0.075);
const HAZARD_BLACK = vec3f(0.016, 0.017, 0.019);

// A precast barrier's segment length and height (`concrete_surfaces`,
// `harbor_layout`), the pitch of its hazard stripes, metres, and the uv.x offset of its
// striped segments (`effects_scenery::BARRIER_STRIPED`).
const BARRIER_SEGMENT = 2.0;
const BARRIER_HEIGHT = 1.6;
const BARRIER_STRIPE = 0.62;
const BARRIER_STRIPED = 10.0;

fn apron_hash(cell: vec2f) -> vec4f {
    var p = fract(cell.xyxy * vec4f(0.1031, 0.1030, 0.0973, 0.1099));
    p = p + dot(p, p.wzxy + 33.33);
    return fract((p.xxyz + p.yzzw) * p.zywx);
}

// Four values in [0, 1) for a cell of whole coordinates, from one integer hash: about
// half the work of `apron_hash`, for the cells the ground looks up at every pixel
// (its wear bake looks up the same ones, so a cover's rust ring and a lane section's
// tone line up with what the pixel draws).
fn apron_cell_hash(cell: vec2f) -> vec4f {
    let c = vec2i(cell);
    var h = (bitcast<u32>(c.x) * 1597334677u) ^ (bitcast<u32>(c.y) * 3812015801u);
    h = (h ^ (h >> 16u)) * 2246822519u;
    h = (h ^ (h >> 13u)) * 3266489917u;
    h = h ^ (h >> 16u);
    return vec4f((vec4u(h) >> vec4u(0u, 8u, 16u, 24u)) & vec4u(255u)) * (1.0 / 256.0) + 0.5 / 256.0;
}

fn apron_noise(p: vec2f) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let u = f * f * (3.0 - 2.0 * f);
    let a = apron_hash(i).x;
    let b = apron_hash(i + vec2f(1.0, 0.0)).x;
    let c = apron_hash(i + vec2f(0.0, 1.0)).x;
    let d = apron_hash(i + vec2f(1.0, 1.0)).x;
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// The same noise and hash per pixel, from the ground noise tile
// (`ground_noise.wgsl`): the wear bake keeps the arithmetic ones, the surfaces,
// drawn over most of the frame, look them up.
fn apron_pixel_noise(p: vec2f) -> f32 {
    return ground_noise(p).x;
}

fn apron_pixel_hash(cell: vec2f) -> vec4f {
    return vec4f(ground_hash(cell), ground_hash(cell + vec2f(113.0, 57.0)));
}

fn apron_box_distance(p: vec2f, b: vec4f) -> f32 {
    let q = abs(p - b.xy) - b.zw;
    return length(max(q, vec2f(0.0))) + min(max(q.x, q.y), 0.0);
}

// Wheel polish and the oil strip between the wheel paths, for a point `across`
// metres from the centre of a lane `half` metres wide.
fn apron_traffic(across: f32, half: f32) -> vec2f {
    let offset = abs(abs(across) - half * 0.5);
    let wheels = (offset - APRON_WHEEL_OFFSET) * (1.0 / 0.4);
    let strip = offset * (1.0 / 0.3);
    return vec2f(exp(-wheels * wheels), exp(-strip * strip)) * step(abs(across), half);
}

// Offset from the centre of the nearest lane along z (x) and along x (y), with
// those lanes' half widths (z, w).
fn apron_lane_offsets(p: vec2f) -> vec4f {
    var out = vec4f(1e3, 1e3, 1.0, 1.0);
    for (var i = 0; i < 3; i++) {
        let along_z = APRON_LANES_Z[i];
        if abs(p.x - along_z.x) < abs(out.x) {
            out.x = p.x - along_z.x;
            out.z = along_z.y;
        }
        let along_x = APRON_LANES_X[i];
        if abs(p.y - along_x.x) < abs(out.y) {
            out.y = p.y - along_x.x;
            out.w = along_x.y;
        }
    }
    return out;
}

// A blotch of `radius` metres around `at`, stretched `stretch` times along `dir`,
// its rim broken by `warp`: 0 at its centre, 1 on its rim.
fn apron_blotch(p: vec2f, at: vec2f, dir: vec2f, stretch: f32, radius: f32, warp: f32) -> f32 {
    let rel = p - at;
    let local = vec2f(dot(rel, dir) / stretch, dot(rel, vec2f(-dir.y, dir.x)));
    return length(local) / radius + warp;
}

// Tilt `n` by the world-space gradient of a height field whose screen derivatives
// are `dh` (Mikkelsen's surface gradient, as the standard bump).
fn apron_relief(n: vec3f, dpx: vec3f, dpy: vec3f, dh: vec2f) -> vec3f {
    let r1 = cross(dpy, n);
    let r2 = cross(n, dpx);
    let det = dot(dpx, r1);
    let gradient = sign(det) * (dh.x * r1 + dh.y * r2);
    return normalize(abs(det) * n - gradient);
}

// `c` turned `angle` radians round the grey axis: the same paint in another hue.
fn apron_hue(c: vec3f, angle: f32) -> vec3f {
    let k = vec3f(0.57735027);
    let cs = cos(angle);
    return max(c * cs + cross(k, c) * sin(angle) + k * dot(k, c) * (1.0 - cs), vec3f(0.0));
}

// The dock tile's grain at `p` with its broad blotches divided out, at two scales
// and angles so neither repeats.
fn apron_grain(p: vec2f) -> vec3f {
    let turned = vec2f(p.x * 0.8 - p.y * 0.6, p.x * 0.6 + p.y * 0.8);
    let grain_a = textureSample(extra_texture0, extra_sampler0, p / 4.7).rgb;
    let grain_b = textureSample(extra_texture0, extra_sampler0, turned / 9.3 + 0.31).rgb;
    let blur_a = textureSampleBias(extra_texture0, extra_sampler0, p / 4.7, APRON_GRAIN_BLUR).rgb;
    let blur_b = textureSampleBias(extra_texture0, extra_sampler0, turned / 9.3 + 0.31, APRON_GRAIN_BLUR).rgb;
    return grain_a / max(blur_a, vec3f(0.02)) * 0.6 + grain_b / max(blur_b, vec3f(0.02)) * 0.4;
}

// The same for asphalt, whose finer aggregate is sampled beside it: one layer, without its
// tint, so the lanes read half as many texels.
fn apron_binder_grain(p: vec2f) -> f32 {
    let grain = dot(textureSample(extra_texture0, extra_sampler0, p / 4.7).rgb, APRON_LUMA);
    let blur = dot(textureSampleBias(extra_texture0, extra_sampler0, p / 4.7, APRON_GRAIN_BLUR).rgb, APRON_LUMA);
    return mix(1.0, grain / max(blur, 0.02), 0.75);
}

// Metres from `p` on the yard to the nearest fixed cover or the boundary wall's
// inner face (x), and the rust round the containers' castings near it (y).
fn apron_fixture(p: vec2f, mottle: f32) -> vec2f {
    let outside = max(abs(p.x), abs(p.y)) - APRON_ARENA;
    var fixture = select(-outside, 1e3, outside > 0.0);
    var castings = 0.0;
    let mirrored = abs(p);
    let north = select(p, -p, p.y < 0.0);
    for (var i = 0; i < 3; i++) {
        let b = APRON_CONTAINER_QUADRANT[i];
        let distance = apron_box_distance(mirrored, b);
        fixture = min(fixture, distance);
        // A casting sits inside its container's footprint, so it is at least
        // `distance` away, and its rust reaches at most 1.2 m.
        if distance < APRON_CASTING_REACH {
            let corner = b.xy + sign(mirrored - b.xy) * (b.zw - 0.1);
            castings = max(castings, 1.0 - smoothstep(0.05, 0.6 + mottle * 0.6, length(mirrored - corner)));
        }
    }
    fixture = min(fixture, apron_box_distance(mirrored, APRON_SIDE_BARRIER));
    fixture = min(fixture, apron_box_distance(north, APRON_END_BARRIERS[0]));
    fixture = min(fixture, apron_box_distance(north, APRON_END_BARRIERS[1]));
    return vec2f(fixture, castings);
}

// Sunlight thrown back off the harbor's ripples, dancing on a face rising from
// the water: a moving web of bright lines, strongest just above the waterline.
fn apron_caustics(along: f32, y: f32, footprint: f32) -> f32 {
    let t = frame.camera_position.w;
    let height = y - APRON_SEA_LEVEL;
    let a = apron_pixel_noise(vec2f(along * 1.6 + t * 0.4, y * 3.0 - t * 0.25));
    let b = apron_pixel_noise(vec2f(along * 2.1 - t * 0.33 + 9.0, y * 3.6 + t * 0.22));
    let web = clamp(1.0 - abs(a - b) * 2.4, 0.0, 1.0);
    let web2 = web * web;
    // Faded where a pixel spans the web, so it never crawls at a distance.
    return web2 * web2 * web2 * smoothstep(0.08, 0.4, height) * (1.0 - smoothstep(0.4, 1.8, height))
        * (1.0 - smoothstep(0.03, 0.12, footprint));
}

// ------------------------------------------------------------------ the ground

// The ground's baked wear at `p`: its color multiplier (rgb) and roughness (a).
fn apron_wear(p: vec2f) -> vec4f {
    let wear = textureSample(extra_texture1, extra_sampler1, p * (1.0 / APRON_WEAR_EXTENT) + 0.5);
    return vec4f(wear.rgb * APRON_WEAR_RANGE, wear.a);
}

// Concrete slabs and asphalt lanes: the base color, grain and the crisp detail a
// pixel resolves from the gameplay camera, times the baked wear. A layer costs the
// whole apron even where it is skipped (the registers it holds slow every pixel),
// so whatever the bake can resolve is left to it.
fn apron_ground(s: ptr<function, Surface>, f: EffectFragment) {
    let mode = material.params[0].x;
    let asphalt = mode > 0.5;
    let along_z = mode < 1.5;
    let p = f.world.xz;
    // Every sample and derivative first, in control flow uniform across the draw.
    let wear = apron_wear(p);
    var grain = vec3f(1.0);
    var grain_luma = 1.0;
    var fine = 1.0;
    if !asphalt {
        grain = apron_grain(p);
    } else {
        grain_luma = apron_binder_grain(p);
        let turned = vec2f(p.x * 0.8 - p.y * 0.6, p.x * 0.6 + p.y * 0.8);
        fine = dot(textureSample(extra_texture0, extra_sampler0, turned / 1.3 + 0.17).rgb, APRON_LUMA) / APRON_TILE_MEAN;
    }
    let dpx = dpdx(f.world);
    let dpy = dpdy(f.world);
    // One pixel's footprint in metres anti-aliases every edge: the joints, the
    // covers and the gutters are all laid out in metres on the flat yard.
    let footprint = length(abs(dpx) + abs(dpy));
    let aa = max(footprint * 0.7, 1e-4);
    let slab_uv = p / APRON_SLAB;
    let to_edge = (0.5 - abs(fract(slab_uv) - 0.5)) * APRON_SLAB;
    let edge = min(to_edge.x, to_edge.y);
    let to_expansion = (0.5 - abs(fract(p / APRON_EXPANSION) - 0.5)) * APRON_EXPANSION;
    let expansion = min(to_expansion.x, to_expansion.y);
    // Relief: the sawn joints with their worn arrises, and the aggregate standing
    // proud of an asphalt lane's binder, fading where a pixel spans its detail.
    var relief = 0.0;
    if asphalt {
        relief = smoothstep(0.8, 1.9, fine) * 0.006 * (1.0 - smoothstep(0.02, 0.08, footprint));
    } else {
        relief = -(1.0 - smoothstep(0.0, APRON_ARRIS + footprint, edge)) * 0.009
            - (1.0 - smoothstep(0.0, 0.05 + footprint, expansion)) * 0.01;
    }
    let relief_dh = vec2f(dpdx(relief), dpdy(relief));

    var color = (*s).color;
    var roughness = wear.a;
    var tilt = vec3f(0.0);
    if !asphalt {
        // Concrete: each pour its own tone and hue with a trowel gradient, newer
        // replacement slabs, and the grit of the worn surface; then the sawn joints,
        // hairlines from the gameplay camera, with tar run thinly into the sealed ones.
        let slab = apron_cell_hash(floor(slab_uv) + vec2f(17.0, 5.0));
        let patched = step(slab.y, 0.09);
        // Close to its neighbours': a wide step between slabs reads as a chequerboard
        // from the air, so the yard's broad stains carry its tone instead.
        let tone = mix(0.86, 0.976, slab.x) * mix(1.0, 1.035, patched);
        let hue = mix(vec3f(1.018, 1.0, 0.97), vec3f(0.97, 0.998, 1.025), slab.w);
        let pour = 1.0 + dot(fract(slab_uv) - 0.5, slab.zw - 0.5) * 0.16;
        let grit = max(vec3f(1.0) + (grain - 1.0) * APRON_GRIT, vec3f(0.2));
        color = material.color.rgb * f.tint.rgb * grit * tone * hue * pour;
        let groove = clamp((APRON_JOINT - edge) / aa + 0.5, 0.0, 1.0) * min(1.0, 2.0 * APRON_JOINT / aa);
        let sealed = step(0.35, slab.z);
        let sealant = clamp((APRON_SEALANT - expansion) / aa + 0.5, 0.0, 1.0) * min(1.0, 2.0 * APRON_SEALANT / aa) * sealed;
        color = color * (1.0 - groove * 0.42);
        color = mix(color, APRON_TAR * 1.6, sealant * 0.6);
        roughness = mix(roughness, 0.75, sealant);
        // No two slabs were laid dead level: each tilts a hair its own way and
        // catches the low sun a shade differently.
        tilt = vec3f(slab.z - 0.5, 0.0, slab.w - 0.5) * 0.04;
        // A cast-iron utility cover in some cells, clear of the lane edges.
        let cover_cell = floor(p / APRON_COVER_CELL);
        let cover_hash = apron_cell_hash(cover_cell + vec2f(41.0, 7.0));
        if cover_hash.w >= 0.72 {
            let cover_d = length(p - (cover_cell + 0.25 + 0.5 * cover_hash.xy) * APRON_COVER_CELL);
            let cover_radius = 0.34 + 0.12 * cover_hash.z;
            let offsets = apron_lane_offsets(p);
            let clear = step(0.9, min(abs(offsets.x) - offsets.z, abs(offsets.y) - offsets.w));
            let cover = clamp((cover_radius - cover_d) / aa + 0.5, 0.0, 1.0) * clear;
            let gap = clamp(0.5 - abs(cover_d - cover_radius - 0.02) / aa * 0.7, 0.0, 1.0) * clear;
            let rim = clamp((cover_d - cover_radius + 0.05) / aa + 0.5, 0.0, 1.0);
            // The iron is dark whatever the wear does to the concrete round it.
            color = mix(color, vec3f(0.05, 0.048, 0.046) * mix(1.0, 1.4, rim) / max(wear.rgb, vec3f(0.2)), cover) * (1.0 - gap * 0.7);
            roughness = mix(roughness, 0.5, cover);
        }
    } else {
        // Asphalt lanes: dark binder with pale aggregate standing proud of it,
        // ravelled toward the edges, the paving joint down the middle and between
        // relaid sections, and a precast drainage channel along each edge the lane
        // shares with the apron.
        let offsets = apron_lane_offsets(p);
        let across = select(offsets.y, offsets.x, along_z);
        let half = select(offsets.w, offsets.z, along_z);
        let lane_along = select(p.x, p.y, along_z);
        let aggregate = smoothstep(1.25, 2.0, fine) - (1.0 - smoothstep(0.25, 0.6, fine)) * 0.6;
        // Relaid a stretch at a time, each section meeting the next at a straight
        // transverse joint.
        let lane_centre = select(p.y - offsets.y, p.x - offsets.x, along_z);
        let lane_seed = apron_cell_hash(vec2f(lane_centre, 71.0));
        let section_at = lane_along / APRON_SECTION + lane_seed.x;
        let section = apron_cell_hash(vec2f(floor(section_at), lane_centre * 0.37 + 5.0));
        let section_edge = (0.5 - abs(fract(section_at) - 0.5)) * APRON_SECTION;
        let section_joint = (1.0 - smoothstep(0.01, 0.05 + footprint, section_edge)) * step(0.35, section.z);
        let centre_joint = (1.0 - smoothstep(0.015, 0.05, abs(across))) * step(0.5, section.x);
        let base = material.color.rgb * APRON_BINDER * f.tint.rgb * mix(0.9, 1.06, grain_luma * 0.5) * mix(0.96, 1.04, section.y);
        color = base * (1.0 + aggregate * mix(0.55, 0.85, smoothstep(half - 1.1, half - 0.15, abs(across))));
        color = color * (1.0 - centre_joint * 0.45) * (1.0 - section_joint * 0.4);
        // The channel along the open edges: a pale concrete gutter, dirt washed into
        // its slot, and a cast grating every so often. None across a crossing lane.
        let edge_d = half - abs(across);
        let open_edge = smoothstep(0.0, 0.25, abs(select(offsets.x, offsets.y, along_z)) - select(offsets.z, offsets.w, along_z));
        let gutter = (1.0 - smoothstep(APRON_GUTTER - aa, APRON_GUTTER + aa, edge_d)) * open_edge;
        if gutter > 0.0 {
            let slot = 1.0 - smoothstep(0.025, 0.025 + aa * 1.5, abs(edge_d - APRON_GUTTER * 0.6));
            let grate_at = fract(lane_along / APRON_GRATE_PITCH + lane_seed.y) * APRON_GRATE_PITCH - APRON_GRATE_PITCH * 0.5;
            let grate = step(abs(grate_at), 0.45) * step(edge_d, APRON_GUTTER - 0.04);
            var channel = vec3f(0.3, 0.29, 0.27) * mix(0.88, 1.06, grain_luma * 0.5 + 0.25) * (1.0 - slot * 0.75);
            channel = mix(channel, vec3f(0.03, 0.03, 0.032), grate);
            color = mix(color, channel, gutter);
        }
    }
    (*s).normal = normalize(apron_relief((*s).normal, dpx, dpy, relief_dh) + tilt);
    (*s).color = color * wear.rgb;
    (*s).emissive = (*s).color * frame.sun_color.rgb * select(APRON_SLAB_FILL, APRON_WARM_FILL, asphalt);
    (*s).roughness = roughness;
}


// ------------------------------------------------------------------ the paint

// Paint: flaked in old zones and where wheels pass, dirtied and rubbered by the
// traffic, its color faded by the sun and pitted by the aggregate it was rolled
// onto. Stencilled lettering is a thinner coat than the road lines: it wears
// through sooner, in fine flakes drawn out along the lane where the tyres run over
// it, so the words stay legible and the wear reads as tyre polish.
fn apron_paint(s: ptr<function, Surface>, f: EffectFragment) {
    let mode = material.params[0].x;
    let lettering = mode > 3.5;
    let p = f.world.xz;
    let turned = vec2f(p.x * 0.8 - p.y * 0.6, p.x * 0.6 + p.y * 0.8);
    let fine = dot(textureSample(extra_texture0, extra_sampler0, turned / 1.3 + 0.17).rgb, APRON_LUMA) / APRON_TILE_MEAN;
    let offsets = apron_lane_offsets(p);
    let traffic_z = apron_traffic(offsets.x, offsets.z);
    let traffic_x = apron_traffic(offsets.y, offsets.w);
    let traffic = max(max(traffic_z.x, traffic_x.x), max(traffic_z.y, traffic_x.y) * 0.6);
    let age = apron_pixel_noise(p / 13.0 + 31.0);
    // Paint goes in chips a few centimetres across, broken by the stones under it, never
    // along one smooth level of a noise, which draws contour lines: few where the line is
    // sound, most of it in the wheel paths.
    let ragged = apron_pixel_noise(p * 6.3 + 11.0) * 0.5 + apron_pixel_noise(p * 17.0) * 0.5;
    let chips = ragged + (fine - 1.0) * 0.1;
    var lost = select(0.17 + 0.2 * smoothstep(0.45, 0.85, age) + traffic * 0.2, min(0.1 + traffic * 0.36, 0.38), lettering);
    if !lettering && f.uv.x > 0.5 {
        // An arrow (`harbor_surfaces::arrow_marking`) must still point the way: it loses at
        // most a third of its paint, and that from its edges, uv.x running 1 to 2 inward.
        lost = min(lost, 0.4) - 0.14 * (f.uv.x - 1.0);
    }
    let chip_aa = max(fwidth(chips), 0.02);
    let worn = smoothstep(lost - chip_aa, lost + chip_aa, chips);
    // The ground's own wear goes on through the paint: tyre lines and grime over it, the
    // shade beside cover, and the asphalt back in sight where it has cracked or been
    // patched since. The paint's film breaks over the stones it was rolled onto.
    let ground = apron_wear(p).rgb;
    let broken = 1.0 - smoothstep(0.42, 0.66, dot(ground, APRON_LUMA));
    // Then its own cracks: a short one, nearly straight, in about half the cells of a grid.
    let crack_at = ground_hash(floor(p / APRON_CRACK_CELL) + vec2f(31.0, 87.0));
    let crack_dir = vec2f(cos(crack_at.x * 6.283), sin(crack_at.x * 6.283));
    let crack_rel = (fract(p / APRON_CRACK_CELL) - 0.5) * APRON_CRACK_CELL;
    let crack_d = abs(dot(crack_rel, vec2f(-crack_dir.y, crack_dir.x)) + (ragged - 0.5) * 0.06);
    let crack_aa = max(length(fwidth(p)) * 0.7, 0.004);
    let crack = (1.0 - smoothstep(0.004, 0.004 + crack_aa, crack_d)) * step(0.45, crack_at.y)
        * step(abs(dot(crack_rel, crack_dir)), APRON_CRACK_CELL * 0.5 * crack_at.y);
    let film = smoothstep(0.62, 0.9, fine) * (1.0 - 0.75 * crack);
    var color = (*s).color;
    if !lettering {
        color = material.color.rgb * f.vertex_color.rgb * f.tint.rgb;
    }
    // Traffic yellow keeps its colour, or it is lost on the sunlit slabs.
    let yellow = smoothstep(0.3, 0.7, 1.0 - color.b / max(color.r, 1e-4));
    let chroma = dot(color, APRON_LUMA);
    color = mix(color, vec3f(chroma) * vec3f(1.02, 1.0, 0.95), age * 0.25 * (1.0 - yellow));
    let dirt = clamp(age * 0.75 + (fine - 1.0) * 0.12 + traffic * 0.4 - 0.2, 0.0, 1.0);
    color = mix(color, color * vec3f(0.6, 0.58, 0.53), dirt * (0.6 - 0.35 * yellow)) * (1.0 + 0.15 * yellow);
    let rubber = traffic * smoothstep(0.4, 0.7, fine * 0.5);
    color = mix(color, color * vec3f(0.45, 0.44, 0.43), rubber * 0.5);
    color = color * mix(0.62, 0.9, clamp(fine - 0.3, 0.0, 1.0)) * mix(vec3f(1.0), min(ground, vec3f(1.1)), 0.6);
    (*s).color = color;
    if lettering {
        (*s).opacity = (*s).opacity * mix(0.2, 0.9, worn) * mix(1.0, 0.85, age) * (1.0 - rubber * 0.3) * (1.0 - broken * 0.5);
    } else {
        (*s).opacity = worn * mix(0.2, 0.86, film) * (1.0 - broken * 0.7);
    }
}

// ------------------------------------------------------------------ the structures

// The sea wall's parapet: precast panels under a capping beam of shorter stones,
// set half a stone off the panels' joints; two rows of form-tie plugs down each
// panel, some weeping rust; rain-washed streaks running down from the cap and rust
// from under the bollards; road dirt splashed up the apron side and the black
// scuffs of tanks rubbing along it; and hazard paint in diagonal stripes on the
// kerb band and along the top, each panel painted in its own year and chipped to
// the concrete where hulls and boots wear it. Salt blooms on the sea side.
fn parapet_surface(s: ptr<function, Surface>, f: EffectFragment) {
    let n = (*s).normal;
    let runs_z = abs(f.world.x) > abs(f.world.z);
    let along = select(f.world.x, f.world.z, runs_z);
    let outward = max(abs(f.world.x), abs(f.world.z));
    let y = f.world.y;
    let top = n.y > 0.5;
    let face = select(1.0, 0.0, top);
    let inner_side = select(0.0, 1.0, outward < PARAPET_MIDDLE);
    let inner = inner_side * face;
    // The chamfers along the cap's top arrises, and the flat top between them.
    let chamfer = select(0.0, 1.0, top && n.y < 0.95);
    let flat_top = select(0.0, 1.0, n.y >= 0.95);
    let outer = face - inner;
    // Which of the four walls: so no two walls wear alike.
    let wall = select(0.0, 2.0, runs_z) + select(0.0, 1.0, f.world.x + f.world.z > 0.0);
    // Every sample and derivative first, in control flow uniform across the draw.
    let p = select(vec2f(along, y), vec2f(along, outward), top);
    let grain = apron_grain(p);
    let grain_luma = dot(grain, APRON_LUMA);
    let footprint = length(fwidth(f.world));
    let panel_edge = (0.5 - abs(fract(along / PARAPET_PANEL) - 0.5)) * PARAPET_PANEL;
    let panel_aa = max(fwidth(panel_edge), 1e-4);
    let stone_edge = (0.5 - abs(fract(along / PARAPET_STONE + 0.5) - 0.5)) * PARAPET_STONE;
    let stone_aa = max(fwidth(stone_edge), 1e-4);
    let y_aa = max(fwidth(y), 1e-4);
    let kerb_u = (along + y) / PARAPET_KERB_STRIPE;
    let kerb_aa = max(fwidth(kerb_u), 1e-3);
    // Down the inner chamfer the stripes slant with the height; across the flat
    // top they slant across it, so the band reads as one coat over the arris.
    let top_u = (along + select((PARAPET_TOP - y) * 4.0, PARAPET_MIDDLE - outward + 0.4, n.y >= 0.95)) / PARAPET_TOP_STRIPE;
    let top_aa = max(fwidth(top_u), 1e-3);
    let tie_x = fract(along / PARAPET_TIE_PITCH) * PARAPET_TIE_PITCH - PARAPET_TIE_PITCH * 0.5;
    let tie_row = select(PARAPET_TIE_ROWS.x, PARAPET_TIE_ROWS.y, y > (PARAPET_TIE_ROWS.x + PARAPET_TIE_ROWS.y) * 0.5);
    let tie_d = length(vec2f(tie_x, y - tie_row));
    let tie_aa = max(fwidth(tie_d), 1e-4);
    // Paint chips: fine, so wear reads as scraped and flaked paint rather than
    // blocks of a mask; where it is worn is decided by `wear` below.
    let flakes = apron_pixel_noise(p * vec2f(3.7, 8.3) + wall * 17.0) * 0.8 + (grain_luma - 1.0) * 0.2;
    let flake_aa = max(fwidth(flakes), 0.02);

    // The cap: its top and the band of its faces above the precast body.
    let cap = max(1.0 - face, smoothstep(PARAPET_TOP - PARAPET_CAP - y_aa, PARAPET_TOP - PARAPET_CAP + y_aa, y));
    let body = 1.0 - cap;
    let panel = apron_pixel_hash(vec2f(floor(along / PARAPET_PANEL), wall * 7.0 + 3.0));
    let stone = apron_pixel_hash(vec2f(floor(along / PARAPET_STONE + 0.5), wall * 7.0 + 41.0));
    // Sawn joints: between the panels down the body, between the stones on the cap.
    let panel_joint = clamp((0.012 - panel_edge) / panel_aa + 0.5, 0.0, 1.0) * body;
    let stone_joint = clamp((0.008 - stone_edge) / stone_aa + 0.5, 0.0, 1.0) * cap;
    let joint_fringe = (1.0 - smoothstep(0.0, 0.12 + grain_luma * 0.05, select(panel_edge, stone_edge, cap > 0.5)))
        * (1.0 - smoothstep(0.03, 0.12, footprint));
    // Form-tie plugs, some weeping a thin run of rust.
    let tie = (1.0 - smoothstep(PARAPET_TIE_RADIUS - tie_aa, PARAPET_TIE_RADIUS + tie_aa, tie_d)) * body * face
        * (1.0 - smoothstep(0.02, 0.06, footprint));
    let tie_hash = apron_pixel_hash(vec2f(floor(along / PARAPET_TIE_PITCH), tie_row * 10.0 + wall * 5.0));
    let tie_run_x = tie_x / (0.01 + 0.018 * tie_hash.y);
    let tie_run = exp(-tie_run_x * tie_run_x) * step(y, tie_row)
        * exp(-(tie_row - y) / (0.08 + 0.3 * tie_hash.z)) * step(0.55, tie_hash.x) * body * face;
    // Rain running off the cap leaves dark streaks down the faces, rust weeps from
    // under each bollard, and road dirt is splashed up the apron side.
    let runs = apron_pixel_noise(vec2f(along * 2.6 + wall * 9.0, y * 0.25));
    let rain = smoothstep(0.46, 0.8, runs) * smoothstep(-0.4, 1.0, y) * body * face;
    let bollard_at = clamp(round(along / PARAPET_BOLLARDS) * PARAPET_BOLLARDS, -PARAPET_BOLLARD_REACH, PARAPET_BOLLARD_REACH);
    let bollard_off = (along - bollard_at + (grain_luma - 1.0) * 0.06) / (0.18 + 0.2 * runs);
    let bollard_rust = exp(-bollard_off * bollard_off) * smoothstep(0.1, 1.0, y) * face;
    let splash = (1.0 - smoothstep(0.0, 0.3 + runs * 0.35, y)) * inner;
    // Tanks rubbing along the apron side: black streaks of rubber and steel low on
    // the face, scraping the paint off as they go.
    let scuff = smoothstep(0.62, 0.86, apron_pixel_noise(vec2f(along * 0.42 + wall * 5.0, y * 6.0)) + (grain_luma - 1.0) * 0.1)
        * (1.0 - smoothstep(0.22, 0.7, y)) * inner;
    // Salt dried white down the sea side, thickest low where the spray lands.
    let salt = smoothstep(0.58, 0.82, runs + (grain_luma - 1.0) * 0.2)
        * (1.0 - smoothstep(0.3, 1.1, y)) * outer;

    // Hazard paint: a kerb band of broad diagonal stripes on the apron side and
    // a coping stripe along the cap's inner chamfer, the flat top left bare
    // concrete, so from the air the wall reads as a concrete quay edged in
    // safety paint rather than a painted frame. Laid in runs: each stretch painted in
    // its own year, half of them long since left to the ghost of the old coat, and the
    // rest worn away a metre or two at a time where the wall's own mottle is weakest.
    let run = apron_pixel_hash(vec2f(floor(along / PARAPET_PAINT_RUN + wall * 0.37), wall * 13.0 + 5.0));
    let bevel_coat = select(1.0, 0.0, run.z < 0.46);
    let kerb_coat = select(1.0, 0.0, run.w < 0.42);
    let kerb_zone = (1.0 - smoothstep(PARAPET_KERB - y_aa, PARAPET_KERB + y_aa, y)) * inner;
    let bevel_zone = chamfer * inner_side;
    let kerb = kerb_zone * kerb_coat;
    let top_band = bevel_zone * bevel_coat;
    let age = smoothstep(0.1, 0.95, select(panel.y, stone.y, top)) * mix(0.5, 1.0, run.x);
    // Wear goes where things hit the paint: the kerb's foot and the corners of the
    // panels, where tracks and hulls catch them; the bevel's arrises, where boots
    // step up onto the wall; round the bollards, where mooring lines chafe; and
    // the joints between the stones. The open middle of a stripe keeps its coat.
    let bevel_mid = PARAPET_TOP - PARAPET_CHAMFER * 0.5;
    let band_edge = smoothstep(PARAPET_CHAMFER * 0.25, PARAPET_CHAMFER * 0.5, abs(y - bevel_mid));
    let kerb_foot = 1.0 - smoothstep(0.0, 0.14, y);
    let corners = 1.0 - smoothstep(0.0, 0.35, select(panel_edge, stone_edge, top));
    let chafe = 1.0 - smoothstep(0.4, 1.6, abs(along - bollard_at));
    let wear = select(kerb_foot * 0.7 + corners * 0.35, band_edge * 0.25 * chamfer + corners * 0.2 + chafe * 0.4, top);
    let mottle = apron_pixel_noise(p * vec2f(0.6, 1.4) + wall * 3.0);
    let lost = smoothstep(0.46, 0.8, mottle);
    let threshold = 0.1 + age * 0.14 + wear * 0.42 + scuff * 0.45 + lost * 0.6;
    let painted = smoothstep(threshold - flake_aa, threshold + flake_aa, flakes) * max(kerb, top_band);
    // Ghost of the paint left in the scrapes and on the runs not repainted:
    // stained concrete, not bare white.
    let paint_ghost = max(kerb_zone * mix(0.45, 1.0, kerb_coat), bevel_zone * mix(0.45, 1.0, bevel_coat)) * (1.0 - painted);
    // Where a pixel spans a stripe the pair blends to its mean, so the band never
    // breaks into a crawling dotted line from the air.
    let stripe_raw = select(
        smoothstep(0.5 - kerb_aa, 0.5 + kerb_aa, fract(kerb_u)),
        smoothstep(0.5 - top_aa, 0.5 + top_aa, fract(top_u)),
        top,
    );
    let stripe = mix(stripe_raw, 0.45, smoothstep(0.2, 0.45, select(kerb_aa, top_aa, top)));
    let faded = mix(HAZARD_YELLOW, vec3f(dot(HAZARD_YELLOW, APRON_LUMA)) * vec3f(1.25, 1.1, 0.85), 0.2 + age * 0.4) * mix(0.8, 0.6, age);
    var hazard = mix(faded, HAZARD_BLACK + vec3f(0.018, 0.017, 0.015) * (1.0 + age), stripe) * mix(0.9, 1.06, grain_luma * 0.5 + 0.25);

    // Concrete: each panel and stone its own pour, the cap paler and smoother.
    let tone = mix(0.86, 1.08, panel.x) * mix(1.0, mix(1.04, 1.18, stone.x), cap);
    let hue = mix(vec3f(1.03, 1.0, 0.95), vec3f(0.97, 1.0, 1.03), panel.z);
    var color = material.color.rgb * f.tint.rgb * grain * tone * hue * mix(0.88, 1.06, mottle);
    color = mix(color, color * vec3f(0.6, 0.58, 0.53), rain * 0.7);
    color = mix(color, color * vec3f(0.78, 0.5, 0.3), clamp(bollard_rust * 0.7 + tie_run * 0.8, 0.0, 1.0));
    color = mix(color, color * vec3f(1.1, 1.1, 1.08) + vec3f(0.04), salt * 0.6);
    color = mix(color, color * vec3f(0.6, 0.55, 0.48), splash * 0.6);
    // Bare aggregate at the chipped edges of the joints.
    color = color * (1.0 - joint_fringe * 0.16);
    color = mix(color, color * vec3f(0.78, 0.74, 0.62), paint_ghost * 0.55);
    color = mix(color, hazard * mix(1.0, 0.7, splash), painted);
    color = mix(color, color * vec3f(0.3, 0.3, 0.31), scuff * 0.7);
    color = mix(color, color * 0.35, tie);
    color = color * (1.0 - panel_joint * 0.7) * (1.0 - stone_joint * 0.6);
    // The cap's arrises, rounded and worn smooth, catch the light along the top of
    // the wall: a bevel that draws the wall's edge, not a flat painted band.
    let cap_edge = select(PARAPET_TOP - PARAPET_CHAMFER - y, PARAPET_HALF + PARAPET_OVERHANG - PARAPET_CHAMFER - abs(outward - PARAPET_MIDDLE), top) + chamfer;
    let arris = (1.0 - smoothstep(0.0, 0.05 + footprint, cap_edge)) * (1.0 - painted);
    color = color * (1.0 + arris * 0.22);
    // The flat top: dirt trodden along its middle and lichen in rosettes on the
    // sea side, so the wall's top never reads as a clean painted band.
    let trodden = (1.0 - smoothstep(0.15, 0.55, abs(outward - PARAPET_MIDDLE + (mottle - 0.5) * 0.4)))
        * smoothstep(0.3, 0.7, mottle);
    let lichen = smoothstep(0.66, 0.78, flakes * 0.7 + (grain_luma - 1.0) * 0.3)
        * smoothstep(PARAPET_MIDDLE + 0.2, PARAPET_MIDDLE + 0.7, outward);
    color = color * mix(1.0, mix(0.64, 0.52, trodden) * mix(0.86, 1.06, mottle), flat_top * (1.0 - painted * 0.75));
    color = mix(color, color * vec3f(0.62, 0.66, 0.5), lichen * flat_top * (1.0 - painted) * 0.7);
    // Contact shade at the apron and under the cap's overhang.
    color = color * mix(1.0, mix(0.6, 1.0, smoothstep(0.0, 0.32, y)), inner);
    color = color * (1.0 - 0.22 * smoothstep(PARAPET_TOP - PARAPET_CAP - 0.14, PARAPET_TOP - PARAPET_CAP, y) * body * face);
    var roughness = mix(0.92, 0.84, cap);
    roughness = mix(roughness, 0.7, painted);
    roughness = mix(roughness, 0.62, scuff);
    // Relief: the joints and plugs sunk into the face, faded where a pixel spans them.
    let relief = -(panel_joint + stone_joint) * 0.01 - tie * 0.006 - (1.0 - smoothstep(0.0, 0.06, cap_edge)) * 0.012;
    let relief_dh = vec2f(dpdx(relief), dpdy(relief));
    (*s).normal = apron_relief(n, dpdx(f.world), dpdy(f.world), relief_dh);
    (*s).color = color;
    (*s).roughness = roughness;
    (*s).metalness = 0.0;
}

// Cover container: its line's color turned a little warmer or cooler, faded by salt and
// sun, chalkier on some boxes and on every roof, then the wear tile's weather
// (`generate-harbor-textures.ts`), laid on the modelled ribs: its color is the grime,
// scratches, dents and patches, its alpha how sound the paint is. The rust is that
// slope cut at a height of this box's own, lower toward its corners, where castings and
// spreaders knock it, so it keeps to seams, folds and rails, with a stained rim, a
// crisp edge and a dark core, and no two boxes of one tile rust alike.
fn container_surface(s: ptr<function, Surface>, f: EffectFragment) {
    // The arithmetic hash, not the noise tile's: it picks each box's paint, and the
    // yard's colors were chosen with it.
    let variant = apron_hash(floor(f.world.xz / CONTAINER_CELL) + vec2f(5.0, 77.0));
    let n = (*s).normal;
    let roof = n.y > 0.5;
    var decay = (1.0 - (*s).opacity) * CONTAINER_RUST_SPAN;
    // Metres to the box's edge and to its nearest corner, in plan. The containers mirror
    // across both axes, so the box is the nearest of those in the point's own quadrant.
    var box_edge = 1e3;
    var corner = 1e3;
    let mirrored = abs(f.world.xz);
    for (var i = 0; i < 3; i++) {
        let b = APRON_CONTAINER_QUADRANT[i];
        let d = abs(apron_box_distance(mirrored, b));
        if d < box_edge {
            box_edge = d;
            let q = abs(mirrored - b.xy) - b.zw;
            corner = length(q);
        }
    }
    // One bay of the sheet let in new and painted since, at a place of the box's own.
    let bay_at = f.uv.x * select(CONTAINER_WALL_BAYS, CONTAINER_ROOF_BAYS, roof);
    let bay = floor(bay_at);
    let bays = select(4.0, 3.0, roof);
    let repaired = step(abs(bay - bays * floor(bay / bays) - floor(variant.z * bays)), 0.5);
    decay = decay * (1.0 - 0.45 * repaired);
    // How far gone this box is: some lines keep their boxes painted, others run them
    // to rust.
    let age = smoothstep(0.15, 0.95, variant.w);
    let broad = apron_pixel_noise(f.world.xz * 0.45 + variant.xy * 30.0 + vec2f(f.world.y * 0.3));
    let knocked = 1.0 - smoothstep(0.1, 1.3, corner);
    let sound = mix(0.74, 0.46, age) - knocked * 0.2 - (broad - 0.5) * 0.36;
    // Seen from the seat, a wall shows what its tile is too coarse for: flakes along the
    // rust's edge, brush marks and pocks in the paint. Past a few metres neither would
    // cover a pixel, and the camera overhead never comes this near.
    let near = 1.0 - smoothstep(CONTAINER_NEAR.x, CONTAINER_NEAR.y, distance(f.world, frame.camera_position.xyz));
    var flakes = 0.5;
    var brushed = 0.5;
    if near > 0.0 {
        let along = f.world.x + f.world.z;
        let fine = ground_noise(vec2f(along, f.world.y) * 95.0);
        let coarse = ground_noise(vec2f(along, f.world.y) * 27.0);
        flakes = mix(0.5, fine.x * 0.45 + coarse.x * 0.55, near);
        // Dust in the brush marks, and pocks where the paint has lifted.
        let marks = ground_noise(vec2f(along * 130.0, f.world.y * 9.0)).x;
        brushed = mix(0.5, marks * 0.35 + fine.y * 0.35 + coarse.y * 0.3 - smoothstep(0.76, 0.86, fine.x * 0.6 + coarse.y * 0.4) * 0.7, near);
        decay = decay * (1.0 + (flakes - 0.5) * 2.2);
    }
    // On a roof the rust fades out in the rain's own runs; a wall's keeps a crisp edge.
    let rust = smoothstep(sound - select(0.0, 0.18, roof), sound + select(0.1, 0.2, roof), decay);
    var stain = smoothstep(sound - 0.34, sound, decay);
    let core = smoothstep(sound + 0.1, sound + 0.42, decay);

    var paint = apron_hue((*s).color, (variant.x - 0.5) * CONTAINER_HUE_SPREAD);
    let fade = smoothstep(0.45, 1.0, variant.y);
    // The orange line's reddest boxes wear a deep oxide red, darker than any red tank.
    let red = smoothstep(-0.16, -0.02, (paint.b - paint.g) / max(paint.r, 1e-4)) * step(max(paint.g, paint.b), paint.r * 0.6);
    paint = mix(paint, paint.r * CONTAINER_OXIDE, red);
    // Paint keeps its color where it is sound, and only the oldest coats have chalked:
    // dirt, rust and shade carry the wear, not a pale wash over the whole box. The
    // green line's enamel is a dark industrial one: under the low sun its full color
    // glowed.
    let green = (1.0 - smoothstep(0.65, 0.95, paint.b / max(paint.g, 1e-4))) * step(paint.r, paint.g * 0.7);
    let bleached = mix(0.24, 0.16, green) + 0.1 * fade * (1.0 - red) - 0.03 * red;
    paint = paint * mix(vec3f(1.0), vec3f(0.76, 0.8, 0.86), green);
    paint = mix(paint, vec3f(dot(paint, APRON_LUMA)) * vec3f(1.04, 1.03, 1.0) + 0.006, bleached);
    paint = paint * mix(0.82, 1.04, variant.z) * mix(0.9, 1.06, broad) * mix(0.76, 1.24, brushed);
    // The new sheet's paint is a shade off the box's, lighter on some and darker on others,
    // between two welded seams.
    let bay_edge = min(fract(bay_at), 1.0 - fract(bay_at));
    let sheet = select(paint * vec3f(0.76, 0.77, 0.8), mix(paint, vec3f(dot(paint, APRON_LUMA)), 0.22) * 1.32, variant.y > 0.5);
    paint = mix(paint, sheet * mix(0.55, 1.0, smoothstep(0.0, 0.045, bay_edge)), repaired);
    if roof {
        // Rain stands in the grooves and dries there to a dull film, more at the box's own
        // places; rust runs down them from the frame, each its own way; and boots and
        // spreaders rub the ridges' shoulders bright. Nothing lies across the ribs: a stain
        // that ignored them read as dirt on the lens. The roof lies sunk in its frame, whose
        // rails shade it, and the rails' worn outer edge catches the light.
        let inside = box_edge - CONTAINER_RAIL;
        let ribs = f.uv.x * CONTAINER_ROOF_RIBS;
        let rib = fract(ribs);
        let groove = smoothstep(0.42, 0.5, rib) * (1.0 - smoothstep(0.9, 0.98, rib)) * step(0.0, inside);
        let own = fract(floor(ribs) * 0.7549 + variant.x * 5.0);
        // Deep and turned from the low sun, a groove still takes the light its ridges throw
        // into it; only its low spots and its ends lie darker, fading along it.
        let low_spot = max(smoothstep(0.42, 0.88, broad), 0.7 * (1.0 - smoothstep(0.1, 0.9, inside)));
        paint = paint * mix(vec3f(1.0), mix(vec3f(1.2), vec3f(0.96, 0.95, 0.92), low_spot), groove);
        (*s).emissive = (*s).emissive + paint * frame.sun_color.rgb * CONTAINER_BOUNCE * groove * (1.0 - 0.5 * low_spot) * mix(0.35, 0.8, own);
        stain = max(stain, groove * (1.0 - smoothstep(0.0, 0.2 + 1.5 * own * own, inside)) * mix(0.5, 1.0, age));
        paint = paint * (1.0 + 0.1 * (1.0 - smoothstep(0.02, 0.06, abs(rib - 0.37))) * step(0.0, inside));
        paint = paint * select(1.0 + 0.4 * (1.0 - smoothstep(0.02, 0.08, box_edge)), mix(0.5, 1.0, smoothstep(-0.02, 0.42, inside)), inside > 0.0);
    }
    paint = mix(paint, paint * vec3f(0.78, 0.58, 0.42), stain * 0.75);
    paint = mix(paint, CONTAINER_RUST * mix(1.2, 0.32, core) * mix(0.8, 1.2, broad), rust);
    if abs(n.y) < 0.5 {
        // Light thrown up off the sunlit apron fills the walls' shaded side, so
        // their corrugation never sinks into black: strongest low down.
        let bounce = (1.0 - smoothstep(0.0, CONTAINER_HEIGHT * 1.4, f.world.y)) * 0.7 + 0.3;
        (*s).emissive = (*s).emissive + paint * frame.sun_color.rgb * CONTAINER_BOUNCE * bounce;
    }
    (*s).color = paint;
    (*s).opacity = 1.0;
    (*s).roughness = mix(mix((*s).roughness, 0.8, max(fade, 0.35)), 0.94, max(rust, stain * 0.5));
    (*s).metalness = (*s).metalness * (1.0 - rust);
}

// Precast barrier: cast concrete a tone of its own per segment, its arrises chipped to
// the aggregate where hulls and forks have knocked them, rain streaks down its stem,
// road dirt and black scuffs over its plinth and a foot sunk in wet grime; hazard
// stripes on the row's end segments, worn through where it has been scraped.
fn barrier_surface(s: ptr<function, Surface>, f: EffectFragment) {
    let n = (*s).normal;
    let y = f.world.y;
    // One of them holds still along each long face, so this runs along either.
    let along = f.world.x + f.world.z;
    let height = f.uv.y;
    let striped = f.uv.x > BARRIER_STRIPED * 0.5;
    let segment = fract(select(f.uv.x, f.uv.x - BARRIER_STRIPED, striped));
    let top = n.y > 0.9;
    let p = select(vec2f(along, y * 1.2), f.world.xz, top);
    let grain = apron_grain(p * 1.6);
    let grain_luma = dot(grain, APRON_LUMA);
    let blotch = apron_pixel_noise(p * 1.3 + 7.0);
    let ragged = apron_pixel_noise(p * 5.3 + 31.0) * 0.4 + apron_pixel_noise(p * 15.0) * 0.5 + 0.05 + (grain_luma - 1.0) * 0.3;
    let streak = apron_pixel_noise(vec2f(along * 6.1, y * 0.55 + 3.0));
    let stripe_u = (along + y * 0.9) / BARRIER_STRIPE;
    let stripe_aa = max(fwidth(stripe_u), 1e-3);

    var color = (*s).color * mix(vec3f(1.0), grain, 1.3) * mix(0.66, 0.98, blotch);
    // The stripes, between the plinth and the chamfer.
    if striped {
        let band = smoothstep(0.45, 0.47, height) * (1.0 - smoothstep(0.95, 0.965, height));
        let stripe = clamp((abs(fract(stripe_u) - 0.5) - 0.25) / stripe_aa + 0.5, 0.0, 1.0);
        let holds = smoothstep(0.3, 0.42, ragged * 0.7 + blotch * 0.3 + (grain_luma - 1.0) * 0.1);
        color = mix(color, mix(HAZARD_BLACK * 2.0, HAZARD_YELLOW * 0.75, stripe) * mix(0.75, 1.05, blotch), band * holds * 0.85);
    }
    // Rain streaks from the top, dirt splashed over the plinth, the wet foot.
    let runs = smoothstep(0.5, 0.78, streak) * smoothstep(0.1, 0.5, height) * select(1.0, 0.3, top);
    color = color * mix(vec3f(1.0), vec3f(0.6, 0.575, 0.54), runs * 0.75);
    let splash = 1.0 - smoothstep(0.1, 0.42 + streak * 0.3, height);
    color = color * mix(vec3f(1.0), vec3f(0.5, 0.46, 0.4), splash * 0.75);
    let foot = 1.0 - smoothstep(0.03, 0.15 + ragged * 0.12, height);
    color = color * mix(vec3f(1.0), vec3f(0.38, 0.36, 0.33), foot * 0.85);
    // Tracks and bumpers rub black along the break of the slope.
    let scuff = smoothstep(0.56, 0.72, apron_pixel_noise(vec2f(along * 0.9, y * 9.0 + 5.0)))
        * (1.0 - smoothstep(0.05, 0.3, abs(height - 0.36)));
    color = color * mix(1.0, 0.45, scuff * 0.8);
    // Chips along the top arrises, the plinth's and the segment's ends, metres.
    let to_end = min(segment, 1.0 - segment) * BARRIER_SEGMENT;
    let to_arris = select(min(abs(height - 0.965), abs(height - 0.22) * 1.6) * BARRIER_HEIGHT, 0.12, top);
    var depth = 0.005 + 0.15 * smoothstep(0.45, 0.8, ragged) - min(to_end, to_arris);
    // Half the segments have lost a corner outright, broken back to the aggregate, on
    // the side toward +x or +z that the play camera sees: down that face and in across
    // the top, whose height runs on from 1 to 2 away from that side.
    let corner = floor(f.uv.x) * 2.0 + select(0.0, 1.0, segment > 0.5);
    let knocked = ground_hash(vec2f(corner, floor(f.world.x / 22.0) * 7.0 + 53.0));
    let bite = 0.16 + 0.34 * knocked.y;
    let from_arris = select((1.0 - height) * BARRIER_HEIGHT, (height - 1.0) * 0.85, top);
    let broken = bite - to_end - from_arris * 1.1 + (ragged - 0.5) * 0.3;
    depth = max(depth, select(-1.0, broken, knocked.x > 0.4 && (top || n.x + n.z > 0.0)));
    let chip = smoothstep(0.0, 0.02, depth);
    // The break shades off from its rim, where it steps in, to pale stone inside it.
    let rim = 1.0 - smoothstep(0.0, 0.14, depth);
    color = mix(color, vec3f(0.17, 0.155, 0.135) * mix(0.5, 1.4, grain_luma * 0.5) * mix(1.0, 0.72, rim), chip * 0.8);
    (*s).color = color;
    (*s).roughness = mix((*s).roughness, 0.72, max(foot, scuff) * 0.6);
}

// Spawn pad: a gunmetal tread plate polished where tanks turn on it, a hazard rim
// and a broad chevron of team paint that points into the arena, all chipped
// to the steel and dusty, so from the air the pads mark the spawns without competing
// with the tanks.
fn pad_surface(s: ptr<function, Surface>, f: EffectFragment) {
    let grain = apron_grain(f.world.xz);
    let grain_luma = dot(grain, APRON_LUMA);
    let footprint = length(fwidth(f.world));
    let pad = f.uv * PAD_RADIUS;
    let pad_r = length(pad);
    let pad_aa = max(fwidth(pad_r), 1e-4);
    // The lugs of its tread plate, which alternate their lie from one diamond to
    // the next.
    let diamond_q = vec2f(pad.x + pad.y, pad.x - pad.y) * 2.6;
    let diamond_cell = fract(diamond_q) - 0.5;
    let diamond_flip = step(0.5, fract((floor(diamond_q.x) + floor(diamond_q.y)) * 0.5));
    let lug_long = abs(diamond_cell.x) * 0.3 + abs(diamond_cell.y);
    let lug_cross = abs(diamond_cell.x) + abs(diamond_cell.y) * 0.3;
    let diamond_d = mix(lug_long, lug_cross, diamond_flip);
    let diamond_aa = max(fwidth(diamond_d), 1e-4);
    let lug = 1.0 - smoothstep(0.17 - diamond_aa, 0.17 + diamond_aa, diamond_d);
    let relief = lug * 0.012 * (1.0 - smoothstep(0.02, 0.06, footprint))
        - (1.0 - smoothstep(0.0, 0.05, abs(pad_r - 0.6))) * 0.01;
    let relief_dh = vec2f(dpdx(relief), dpdy(relief));
    let team = mix(vec3f(dot(f.vertex_color.rgb, APRON_LUMA)), f.vertex_color.rgb, PAD_SATURATION);
    let angle = atan2(pad.y, pad.x);
    let side = abs((*s).normal.y) < 0.5;
    let worn_noise = apron_pixel_noise(pad * 1.7 + 3.0);
    let worn = smoothstep(0.35, 0.8, worn_noise * 0.6 + (grain_luma - 1.0) * 0.3 + 0.35)
        * (1.0 - smoothstep(0.4, 1.8, pad_r));
    var deck = material.color.rgb * mix(0.9, 1.08, grain_luma * 0.5 + 0.25) * mix(1.0, 1.35, lug);
    deck = mix(deck, vec3f(0.36, 0.38, 0.39), worn * (0.4 + lug * 0.4));
    // The yard's dust tracked over the plate, thickest toward the rim where it
    // blows in off the concrete, so the pad sits in the yard rather than on it.
    let dust = smoothstep(0.3, 0.75, (1.0 - worn_noise) * 0.6 + smoothstep(0.9, 2.5, pad_r) * 0.5
        + (grain_luma - 1.0) * 0.2) * (1.0 - worn * 0.5);
    deck = mix(deck, vec3f(0.15, 0.142, 0.128) * mix(0.85, 1.15, grain_luma * 0.5), dust * 0.55);
    // Hazard rim: diagonal stripes of team paint and black round the bevel.
    let around = angle * pad_r;
    let stripe_aa = max(fwidth(around), 1e-3) * 0.9;
    let stripe = smoothstep(0.5 - stripe_aa, 0.5 + stripe_aa, fract((around + pad_r) * 0.9));
    let rim = smoothstep(PAD_RIM - pad_aa, PAD_RIM + pad_aa, pad_r);
    let rim_paint = mix(vec3f(0.035, 0.037, 0.04), team * 0.7, stripe) * mix(0.8, 1.0, worn_noise);
    let inward = select(1.0, -1.0, f.world.x > 0.0);
    let sweep = pad.x * inward - PAD_CHEVRON_TIP + abs(pad.y) * PAD_CHEVRON_SWEEP;
    let chevron_d = abs(sweep) / sqrt(1.0 + PAD_CHEVRON_SWEEP * PAD_CHEVRON_SWEEP) - PAD_CHEVRON_HALF;
    let chevron = (1.0 - smoothstep(-pad_aa, pad_aa, chevron_d)) * step(abs(pad.y), PAD_CHEVRON_REACH);
    // Chipped along the chevron's edges and scraped off the lugs' tops there; whole
    // inside, so it reads at once.
    let edge = 1.0 - smoothstep(0.0, PAD_CHIP_REACH, abs(chevron_d));
    let chip = smoothstep(0.34, 0.42, worn_noise * 0.62 + (grain_luma - 1.0) * 0.22 + 0.42 - edge * 0.26 - lug * 0.04);
    let paint = chevron * chip;
    // Bolt circle and the central hatch's seam.
    let bolt_angle = round(angle / 0.3926991) * 0.3926991;
    let bolt_d = length(pad - vec2f(cos(bolt_angle), sin(bolt_angle)) * PAD_BOLTS);
    let bolt = 1.0 - smoothstep(0.045 - pad_aa, 0.045 + pad_aa, bolt_d);
    let seam = 1.0 - smoothstep(0.0, 0.025 + pad_aa, abs(pad_r - 0.6));
    let hatch = 1.0 - smoothstep(0.6 - pad_aa, 0.6 + pad_aa, pad_r);
    var color = mix(deck, deck * vec3f(0.85, 0.9, 0.95) * 1.1, hatch);
    color = mix(color, team * mix(0.44, 0.76, grain_luma * 0.5) * mix(1.0, 0.72, dust), paint);
    color = mix(color, rim_paint * mix(0.85, 1.05, grain_luma * 0.5), rim * chip);
    color = mix(color, vec3f(0.5, 0.5, 0.48), bolt);
    color = color * (1.0 - seam * 0.6);
    // Dirt from the tracks gathers in the tread plate's valleys and at the rim.
    color = color * mix(0.78, 1.0, lug) * mix(1.0, 0.82, smoothstep(2.0, 2.6, pad_r) * (1.0 - stripe * 0.3));
    if side {
        let band = smoothstep(0.45, 0.55, fract(around * 0.9 + f.world.y * 3.0));
        color = mix(vec3f(0.04, 0.045, 0.05), team * 0.7, band);
    }
    (*s).color = color;
    (*s).roughness = mix(mix(mix(0.66, 0.42, worn), 0.9, dust), 0.66, max(paint, rim));
    (*s).metalness = mix(0.55, 0.0, max(paint, rim));
    (*s).normal = apron_relief((*s).normal, dpdx(f.world), dpdy(f.world), relief_dh);
}

// Ship hull plating: welded seams, plates dished between the frames, rust running down
// from the scuppers and the deck edge, a slimy band at the waterline under a dried salt
// line, the black rub of fenders and the blotchy fade of a hull painted in sections.
fn hull_surface(s: ptr<function, Surface>, f: EffectFragment) {
    let faces_x = abs((*s).normal.x) > abs((*s).normal.z);
    let along = select(f.world.x, f.world.z, faces_x);
    let grain = apron_grain(vec2f(along, f.world.y));
    let grain_luma = dot(grain, APRON_LUMA);
    let footprint = length(fwidth(f.world));
    let plate = (0.5 - abs(fract(vec2f(along / 2.4, (f.world.y + 0.2) / 1.6)) - 0.5)) * vec2f(2.4, 1.6);
    let plate_aa = max(fwidth(plate.x) + fwidth(plate.y), 1e-4);
    let height = f.world.y - APRON_SEA_LEVEL;
    let mottle = apron_pixel_noise(vec2f(along, f.world.y) / 9.0);
    let seam = clamp((0.012 - min(plate.x, plate.y)) / plate_aa + 0.5, 0.0, 1.0);
    let run_cell = floor(along / 2.7);
    let run_hash = apron_pixel_hash(vec2f(run_cell, 13.0));
    let run_x = (run_cell + 0.2 + 0.6 * run_hash.x) * 2.7;
    let run_top = 5.0 - run_hash.w * 0.6;
    let run_length = 1.0 + 3.5 * run_hash.z;
    // A run fans out as it goes down, dark under its scupper.
    let run_fall = clamp((run_top - height) / run_length, 0.0, 1.0);
    let run_width = (0.07 + 0.15 * run_hash.y) * (0.7 + 0.9 * run_fall);
    let run_d = (along - run_x + (mottle - 0.5) * 0.08) / run_width;
    let run = exp(-run_d * run_d) * (1.0 - run_fall * run_fall) * (1.0 - smoothstep(run_top - 0.15, run_top + 0.1, height))
        * step(0.3, run_hash.z);
    // Thin weeping all along the deck edge, drawn out down the plates, and less of it on
    // the deckhouse above.
    let weep = apron_pixel_noise(vec2f(along * 2.3, height * 0.2 + 5.0));
    let bleed = smoothstep(0.52, 0.8, weep) * smoothstep(1.2, 4.6, height) * (0.4 + mottle)
        * (1.0 - 0.6 * smoothstep(5.3, 6.0, height));
    let water = height + (weep - 0.5) * 0.16;
    let slime = 1.0 - smoothstep(0.1, 0.5 + mottle * 0.4, water);
    let salt = smoothstep(0.55, 0.8, water) * (1.0 - smoothstep(0.85, 1.35, water)) * (1.0 - slime);
    // Low on the side the fenders bear: bright scrapes along it, and black rubber.
    let rubbed = apron_pixel_noise(vec2f(along * 0.35, height * 6.0));
    let bearing = (1.0 - smoothstep(1.6, 3.2, height)) * smoothstep(0.5, 1.0, height);
    let scrape = smoothstep(0.7, 0.84, rubbed) * bearing;
    let rubber = (1.0 - smoothstep(0.2, 0.36, rubbed)) * bearing;
    let section = apron_pixel_hash(vec2f(floor(along / 9.0), floor(height / 2.5)) + 3.0).x;
    // The upperworks' white enamel: smoother than the hull's plates and lit by the sky and
    // the water where the sun misses it, or its shaded walls read as bare concrete.
    let enamel = smoothstep(5.3, 6.0, height) * smoothstep(0.3, 0.5, f.vertex_color.b);
    var color = (*s).color * mix(mix(0.88, 1.06, section) * mix(0.92, 1.05, mottle) * mix(0.9, 1.04, grain_luma * 0.5 + 0.25), 1.06, enamel * 0.8);
    color = color * (1.0 - seam * 0.32);
    color = mix(color, color * vec3f(1.15, 1.12, 1.08) + vec3f(0.02), scrape * 0.5);
    color = color * (1.0 - rubber * 0.45);
    color = mix(color, vec3f(0.33, 0.32, 0.29), salt * 0.24);
    color = mix(color, mix(vec3f(0.19, 0.075, 0.028), vec3f(0.07, 0.028, 0.014), run * run), clamp(run * 0.9 + bleed * 0.45, 0.0, 0.92));
    color = mix(color, vec3f(0.026, 0.042, 0.027), slime * 0.85);
    var roughness = mix((*s).roughness, 0.85, run);
    roughness = mix(roughness, 0.4, slime);
    // The plates dish between the frames, 0.8 m apart, so the low sun ripples along the
    // side; faded where a pixel spans a frame.
    let dish = cos(along * 7.854) * (0.03 + 0.05 * section) * (1.0 - smoothstep(0.1, 0.35, footprint));
    (*s).normal = normalize((*s).normal + select(vec3f(1.0, 0.0, 0.0), vec3f(0.0, 0.0, 1.0), faces_x) * dish);
    (*s).color = color;
    (*s).roughness = roughness;
    (*s).emissive = (*s).emissive + frame.sun_color.rgb * apron_caustics(along, f.world.y, footprint) * 0.022
        + color * ENAMEL_FILL * dot(frame.sun_color.rgb, APRON_LUMA) * enamel;
}

// Quay wall: weathered concrete panels, a dark wet tide band crusted with barnacles
// and hung with weed at the waterline, rust and lime streaks running down from the top
// and the weep holes that drain the yard, each with its stain.
// A quay's top is ground like the apron: its grain lies in x/z, not stretched along
// a face's height.
fn quay_wall_surface(s: ptr<function, Surface>, f: EffectFragment) {
    let faces_x = abs((*s).normal.x) > abs((*s).normal.z);
    let along = select(f.world.x, f.world.z, faces_x);
    let face = select(0.0, 1.0, abs((*s).normal.y) < 0.5);
    let p = select(f.world.xz, vec2f(along, f.world.y), face > 0.5);
    let grain = apron_grain(p);
    let grain_luma = dot(grain, APRON_LUMA);
    let footprint = length(fwidth(f.world));
    let wall_edge = (0.5 - abs(fract(along / APRON_WALL_JOINT) - 0.5)) * APRON_WALL_JOINT;
    let wall_aa = max(fwidth(wall_edge), 1e-4);
    let mottle = apron_pixel_noise(p / 9.0);
    let broad = apron_pixel_noise(p / 43.0 + 3.0);
    // Held within a few steps of value, so the stains read as wear.
    let grime = mix(0.88, 1.07, smoothstep(0.25, 0.75, mottle)) * mix(0.8, 1.14, smoothstep(0.25, 0.75, broad));
    let height = f.world.y - APRON_SEA_LEVEL;
    // Fine detail fades where a pixel spans it, so the tide line stays a soft
    // ragged edge from across the basin instead of breaking into speckle.
    let resolved = 1.0 - smoothstep(0.03, 0.12, footprint);
    let ragged = (mottle - 0.5) * 0.35 + (grain_luma - 1.0) * 0.08 * resolved;
    // Runs and joints belong to the faces; a quay's top only weathers.
    let runs = apron_pixel_noise(vec2f(along * 2.7, f.world.y * 0.3));
    let fringe = apron_pixel_noise(vec2f(along * 2.9 + 19.0, f.world.y * 0.35)) - 0.5;
    let wet = 1.0 - smoothstep(APRON_TIDE * 0.45, APRON_TIDE, height + ragged + fringe * 0.5);
    let weed = 1.0 - smoothstep(0.1, 0.5, height + ragged * 0.6 + fringe * 0.9);
    let barnacles = smoothstep(0.62, 0.72, apron_pixel_noise(vec2f(along * 6.0, f.world.y * 6.0)))
        * (1.0 - smoothstep(0.25, 0.6, abs(height - 0.32 - ragged * 0.4))) * resolved;
    let rust = smoothstep(0.6, 0.78, runs) * smoothstep(-2.5, -0.4, f.world.y) * 0.55 * face;
    let lime = (1.0 - smoothstep(0.2, 0.36, runs)) * 0.6 * face;
    // A weep hole to every 4 m or so and the stain down from it.
    let weep_cell = floor(along / 4.0);
    let weep = ground_hash(vec2f(weep_cell, 29.0));
    let weep_at = vec2f(along - (weep_cell + 0.25 + 0.5 * weep.x) * 4.0, f.world.y + 0.42 + 0.12 * weep.y);
    let hole = (1.0 - smoothstep(0.075, 0.075 + max(footprint, 0.01), length(weep_at))) * face;
    let weep_d = weep_at.x / (0.1 - weep_at.y * 0.12);
    let stain = exp(-weep_d * weep_d) * (1.0 - smoothstep(-0.08, 0.04, weep_at.y)) * (0.45 + 0.55 * weep.y) * face;
    let joint = clamp((0.03 - wall_edge) / wall_aa + 0.5, 0.0, 1.0) * face;
    var color = material.color.rgb * f.tint.rgb * grain * grime;
    color = mix(color, color * vec3f(1.1, 1.08, 1.02), lime * (1.0 - wet));
    color = mix(color, color * vec3f(0.58, 0.44, 0.33), rust * (1.0 - wet));
    color = mix(color, color * vec3f(0.3, 0.33, 0.31), wet);
    color = mix(color, vec3f(0.03, 0.055, 0.032) * mix(1.0, grain_luma, resolved), weed * 0.85);
    color = mix(color, vec3f(0.42, 0.42, 0.38) * grain_luma, barnacles * 0.7);
    color = color * (1.0 - joint * 0.55) * mix(vec3f(1.0), vec3f(0.4, 0.33, 0.26), stain * 0.85) * (1.0 - hole * 0.85);
    (*s).color = color;
    (*s).roughness = mix((*s).roughness, 0.35, max(wet * (1.0 - barnacles), stain * 0.5));
    (*s).emissive = (*s).emissive + frame.sun_color.rgb * apron_caustics(along, f.world.y, footprint) * 0.03 * face;
}

// The structures round the yard, each mode its own function. `mode` is a material
// uniform, so the branches are uniform control flow and the samples and
// derivatives each mode needs run inside its own.
fn apron_structure(s: ptr<function, Surface>, f: EffectFragment) {
    let mode = material.params[0].x;
    if mode > 11.5 {
        barrier_surface(s, f);
    } else if mode > 10.5 {
        parapet_surface(s, f);
    } else if mode > 9.5 {
        container_surface(s, f);
    } else if mode > 7.5 {
        pad_surface(s, f);
    } else if mode > 5.5 {
        hull_surface(s, f);
    } else {
        quay_wall_surface(s, f);
    }
}
