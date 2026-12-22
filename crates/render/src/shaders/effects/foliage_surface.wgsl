// Tree foliage cards' surface (`effects_scenery::FOLIAGE`), shared with every lit
// surface variant (`EffectDefinition::shared_surface`). The standard shader flips a
// double-sided card's normal on its back face; foliage normals point out of the
// crown instead, so both faces keep them.

// Where the leaves' columns of the tree atlas start (`TreeSurface::atlas_column`): the
// limbs' bark shares the material and lets no light through.
const LEAVES_FROM: f32 = 768.0 / 1792.0;
// Sunlight that comes through leaves, turned yellow-green on the way: the share that
// scatters about the whole crown, which keeps its shaded cards leafy rather than black,
// and the most that shines through toward a viewer looking up the sun's rays, most at
// the crown's rim where the leaves are few.
const LEAF_LIGHT: vec3f = vec3f(0.92, 1.06, 0.5);
const LEAF_SCATTER: f32 = 0.075;
const LEAF_THROUGH: f32 = 0.3;

// The overhead camera looks straight at the player's tank (`CameraRig`), so a crown that
// comes between them thins out round that line of sight: whole tufts of its leaves go,
// most within THIN_CORE metres of it, none past THIN_EDGE, and the limbs stay.
const THIN_CORE: f32 = 1.9;
const THIN_EDGE: f32 = 4.2;
const THIN_MOST: f32 = 0.68;
// The height the camera looks at, and the tilt and heights that tell it from the seat,
// the overview and the water's mirror.
const AIMED_HEIGHT: f32 = 0.7;
const OVERHEAD_TILT: f32 = 0.7;
const OVERHEAD_HEIGHTS: vec2f = vec2f(12.0, 52.0);

// The share of the leaves at `world` that go so the player's tank shows.
fn thinned(world: vec3f) -> f32 {
    let eye = frame.camera_position.xyz;
    let forward = cross(frame.camera_up.xyz, frame.camera_right.xyz);
    if forward.y > -OVERHEAD_TILT || eye.y < OVERHEAD_HEIGHTS.x || eye.y > OVERHEAD_HEIGHTS.y {
        return 0.0;
    }
    let tank = (AIMED_HEIGHT - eye.y) / forward.y;
    let along = dot(world - eye, forward);
    let off = length(world - eye - forward * along) * tank / along;
    return THIN_MOST * (1.0 - smoothstep(THIN_CORE, THIN_EDGE, off)) * step(along, tank);
}

fn effect_surface(s: ptr<function, Surface>, f: EffectFragment) {
    if !f.front_facing {
        (*s).normal = -(*s).normal;
    }
    if f.uv.x > LEAVES_FROM {
        let against = max(-dot(f.view_direction, frame.sun_direction.xyz), 0.0);
        let rim = 1.0 - abs(dot((*s).normal, f.view_direction));
        let through = LEAF_SCATTER + LEAF_THROUGH * against * against * rim;
        (*s).emissive = (*s).color * LEAF_LIGHT * frame.sun_color.rgb * through;
        // Rounded tufts fixed to the card, each with its own turn to go.
        let tuft = 0.54 + 0.46 * sin(f.uv.x * 210.0) * sin(f.uv.y * 60.0);
        (*s).opacity *= smoothstep(-0.06, 0.06, tuft - thinned(f.world));
    }
}
