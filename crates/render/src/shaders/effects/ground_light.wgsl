// Firelight on the ground: how much brighter the fire makes what is already drawn
// there (`BlendMode::Brighten`: drawn × (1 + this)), so it takes the ground's own colour
// and texture, in the sun or in shade, and covers nothing. The mesh is a unit quad
// facing up. Tint = the light's linear HDR colour under the fire and its strength.
// Data.x = how much farther (m) in front of the ground it is drawn, over tall planting.
// How far (m) it is drawn in front of the ground it lies on.
const GROUND_LIGHT_NEARER: f32 = 0.12;
// How fast the light falls off from the fire, over its radius squared.
const GROUND_LIGHT_FALLOFF: f32 = 6.0;

fn effect_world(w: ptr<function, EffectWorld>, v: EffectVertex) {
    // A little nearer the eye along its own sight line, so ruts, kerbs and turf that
    // rise through the plane never cut the light along an edge.
    (*w).position += normalize(frame.camera_position.xyz - (*w).position)
        * (GROUND_LIGHT_NEARER + v.instance_data.x);
}

fn effect_surface(s: ptr<function, Surface>, f: EffectFragment) {
    let point = f.uv * 2.0 - 1.0;
    let square = min(dot(point, point), 1.0);
    let edge = 1.0 - square;
    let fall = edge * edge / (1.0 + GROUND_LIGHT_FALLOFF * square);
    // Yellow by the fire, a little redder far from it.
    let hue = vec3f(1.0, 1.0 - 0.3 * square, 1.0 - 0.6 * square);
    (*s).color *= hue * fall * (*s).opacity;
    (*s).opacity = 1.0;
}
