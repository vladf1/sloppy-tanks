// Tree foliage cards' surface (`effects_scenery::FOLIAGE`), shared with every lit
// surface variant (`EffectDefinition::shared_surface`). The standard shader flips a
// double-sided card's normal on its back face; foliage normals point out of the
// crown instead, so both faces keep them.

// Where the leaves' columns of the tree atlas start (`TreeSurface::atlas_column`): the
// limbs' bark shares the material and lets no light through.
const LEAVES_FROM: f32 = 768.0 / 1792.0;
// The opacity under which a texel shows nothing, well below every cutoff.
const EMPTY: f32 = 0.02;
// Sunlight that comes through leaves, turned yellow-green on the way: the share that
// scatters about the whole crown, which keeps its shaded cards leafy rather than black,
// and the most that shines through toward a viewer looking up the sun's rays, most at
// the crown's rim where the leaves are few.
const LEAF_LIGHT: vec3f = vec3f(0.95, 1.0, 0.7);
const LEAF_SCATTER: f32 = 0.055;
const LEAF_THROUGH: f32 = 0.3;

// The overhead camera looks straight at the player's tank (`CameraRig`), so a crown that
// comes between them opens round that line of sight: whole tufts of its leaves go, all of
// them (THIN_MOST) within THIN_CORE metres of it, none past THIN_EDGE, and the limbs stay.
const THIN_CORE: f32 = 1.9;
const THIN_EDGE: f32 = 4.2;
const THIN_MOST: f32 = 1.1;
// Leaves thin over these metres as they come in front of the tank's depth, and over this
// tilt and these heights as the camera climbs out of the seat, so none go in one frame.
const THIN_DEPTH: vec2f = vec2f(-1.0, 2.0);
const OVERHEAD_TILT: vec2f = vec2f(0.3, 0.76);
const OVERHEAD_HEIGHTS: vec2f = vec2f(4.0, 16.0);
// The height the camera looks at, and how high the overview stands above it at least.
const AIMED_HEIGHT: f32 = 0.7;
const OVERVIEW_HEIGHT: f32 = 52.0;

// The share of the leaves at `world` that go so the player's tank shows.
fn thinned(world: vec3f) -> f32 {
    let eye = frame.camera_position.xyz;
    let forward = cross(frame.camera_up.xyz, frame.camera_right.xyz);
    if -forward.y < OVERHEAD_TILT.x || eye.y < OVERHEAD_HEIGHTS.x || eye.y > OVERVIEW_HEIGHT {
        return 0.0;
    }
    let tank = (AIMED_HEIGHT - eye.y) / forward.y;
    let along = dot(world - eye, forward);
    let off = length(world - eye - forward * along) * tank / along;
    return THIN_MOST
        * (1.0 - smoothstep(THIN_CORE, THIN_EDGE, off))
        * smoothstep(THIN_DEPTH.x, THIN_DEPTH.y, tank - along)
        * smoothstep(OVERHEAD_TILT.x, OVERHEAD_TILT.y, -forward.y)
        * smoothstep(OVERHEAD_HEIGHTS.x, OVERHEAD_HEIGHTS.y, eye.y);
}

fn effect_surface(s: ptr<function, Surface>, f: EffectFragment) {
    if !f.front_facing {
        (*s).normal = -(*s).normal;
    }
    // Most of a card is the empty space round its leaves, which nothing below changes.
    if f.uv.x > LEAVES_FROM && (*s).opacity > EMPTY {
        let against = max(-dot(f.view_direction, frame.sun_direction.xyz), 0.0);
        let rim = 1.0 - abs(dot((*s).normal, f.view_direction));
        let through = LEAF_SCATTER + LEAF_THROUGH * against * against * rim;
        (*s).emissive = (*s).color * LEAF_LIGHT * frame.sun_color.rgb * through;
        // Rounded tufts fixed to the card, each with its own turn to go: the root spreads
        // the turns evenly, so the crown thins at one pace rather than all at once.
        let wave = sin(f.uv.x * 120.0) * sin(f.uv.y * 34.0);
        let tuft = 0.56 + 0.46 * sign(wave) * sqrt(abs(wave));
        (*s).opacity *= smoothstep(-0.06, 0.06, tuft - thinned(f.world));
    }
}
