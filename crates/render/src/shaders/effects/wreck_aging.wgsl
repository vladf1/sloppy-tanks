// Burnt wrecks (`wreck_model.rs`): plates of scorched steel, rust and ash with the
// last of the paint burning back in sharp-edged patches, and the track belts' links.
// Presentation feeds instance_data = (brightness, 1, upright, -) per instance, so one
// shared wreck model serves every age; otherwise params[0].x is the brightness. It
// falls from 0.8 at death to 0.2 a few seconds later.
//
// The plates' look is baked into the scorch tile (`generate-tank-textures.ts`), which
// sticks to the metal as it tumbles: its rgb is the heat-greyed steel with rust along
// its seams, its alpha a field of fine streaks that run the way soot does. The vertex
// alpha says how near a fire's mouth the metal lies, and the vertex color what covers
// the steel where the soot spared it (team paint on the sides, ash on top, rust along
// the edges). Materials without that tile arrive with alpha 1 and sooted vertex colors
// of their own.

// The streak field's range in the tile's alpha (`STREAK_LOW` and `_HIGH`), and the
// alpha above which there is no tile.
const WRECK_FIELD: vec2f = vec2f(0.7, 0.94);
const WRECK_TILE_ALPHA: f32 = 0.97;
// Soot: its color over the steel's own, how far a streak carries it past the solid
// black round an opening, and the heat over which it fades in.
const WRECK_SOOT: vec3f = vec3f(0.036, 0.034, 0.0325);
const WRECK_SOOT_STREAK: f32 = 0.42;
// Soot runs down upright plates; on decks it settles, and long streaks looked planked.
const WRECK_DECK_STREAK: f32 = 0.8;
const WRECK_SOOT_FADE: vec2f = vec2f(0.05, 0.85);
// The share of a plate burnt bare at death and once burnt out, far from the fire, and
// half the width (in that share) of the paint's ragged edge and of the ash's.
const WRECK_BARE_FRESH: f32 = 0.35;
const WRECK_BARE_BURNT: f32 = 0.6;
const WRECK_EDGE: vec2f = vec2f(0.1, 0.45);
const WRECK_ASH_COVER: f32 = 0.3;
// How far the fire darkens the paint and ash it leaves, and the steel, once burnt out.
const WRECK_COVER_CHAR: f32 = 0.7;
// The share of its color burnt paint loses, so no wreck passes for a live tank.
const WRECK_COVER_FADE: f32 = 0.6;
const WRECK_STEEL_CHAR: f32 = 0.9;
// Gear, guns and rubber, sooted already, at death and burnt out.
const WRECK_GEAR_CHAR: vec2f = vec2f(1.0, 0.85);
// Track belts keep their link UVs (`vehicle_paint.wgsl`), lifted by this many faces
// (`BELT_UV_LIFT` in Rust): u counts links, v's fraction runs across the face.
const WRECK_BELT_V: f32 = 32.0;
const WRECK_BELT_STEEL: vec3f = vec3f(0.05, 0.046, 0.043);
const WRECK_BELT_RUST: vec3f = vec3f(0.17, 0.08, 0.036);

fn wreck_belt(uv: vec2f, links_per_pixel: f32) -> vec3f {
    let phase = fract(uv.x);
    let across = fract(uv.y);
    let soft = clamp(links_per_pixel, 0.03, 0.25);
    // A dark joint between links, and the raised middle of each shoe rusted or bare.
    let shoe = smoothstep(0.04, 0.04 + soft, phase) * (1.0 - smoothstep(0.96 - soft, 0.96, phase));
    let link = lattice_hash(vec2i(vec2f(floor(uv.x), floor(uv.y))));
    let rim = smoothstep(0.3, 0.5, abs(across - 0.5));
    let steel = mix(WRECK_BELT_STEEL, WRECK_BELT_RUST, clamp(link * 0.8 + rim * 0.4, 0.0, 1.0));
    let resolved = 1.0 - smoothstep(0.25, 0.6, links_per_pixel);
    return steel * mix(0.7, 0.2 + 0.9 * shoe, resolved);
}

// The bed of a burnt-out well or hatch (a disc whose uv spans it): black clinker with
// coals alight in its gaps, thickest against the wall, where they redden the rim.
fn wreck_embers(s: ptr<function, Surface>, uv: vec2f, lit: f32) {
    let out = length(uv * 2.0 - 1.0);
    let heap = value_noise(uv * 4.0 + vec2f(5.3, 1.7));
    let coal = value_noise(uv * 13.0 + vec2f(2.1, 8.4));
    let wall = smoothstep(0.45, 1.0, out);
    let heat = smoothstep(0.5, 0.82, heap * 0.5 + coal * 0.5 + wall * 0.2);
    let breathe = 0.8 + 0.2 * sin(frame.camera_position.w * 2.1 + heap * 9.0);
    let light = (*s).emissive * lit;
    (*s).color *= 0.35 + 0.9 * coal;
    (*s).emissive = light * (heat * breathe * mix(vec3f(0.55, 0.3, 0.2), vec3f(1.5, 2.4, 2.0), heat * heat)
        + vec3f(0.1, 0.06, 0.05) * wall);
}

fn effect_surface(s: ptr<function, Surface>, f: EffectFragment) {
    // Derivatives first, in uniform control flow.
    let links_per_pixel = fwidth(f.uv.x);
    let brightness = select(material.params[0].x, f.instance_data.x, f.instance_data.y > 0.5);
    let burnt_out = smoothstep(0.8, 0.3, brightness);
    let alpha = (*s).opacity / max(f.vertex_color.a * f.tint.a, 1e-3);
    // The vertex alpha is the live paint's data, not a wreck's opacity.
    (*s).opacity = f.tint.a;
    let up = smoothstep(0.2, 0.9, (*s).normal.y);
    if f.uv.y > WRECK_BELT_V {
        (*s).color = wreck_belt(f.uv, links_per_pixel) * f.tint.rgb;
        (*s).roughness = 0.8;
    } else if alpha < WRECK_TILE_ALPHA {
        let left = f.vertex_color.rgb * f.tint.rgb;
        let left_grey = dot(left, vec3f(0.2126, 0.7152, 0.0722)) * vec3f(1.12, 0.98, 0.86);
        let cover = mix(left, left_grey, burnt_out * WRECK_COVER_FADE);
        let steel = (*s).color / max(left, vec3f(1e-3)) * mix(1.0, WRECK_STEEL_CHAR, burnt_out);
        let field = (alpha - WRECK_FIELD.x) / (WRECK_FIELD.y - WRECK_FIELD.x);
        let fire = f.vertex_color.a * 2.0 - 1.0;
        let bare = mix(WRECK_BARE_FRESH, WRECK_BARE_BURNT, burnt_out);
        let edge = mix(WRECK_EDGE.x, WRECK_EDGE.y, up);
        let kept = smoothstep(bare - edge, bare + edge, 1.0 - field) * mix(1.0, WRECK_ASH_COVER, up);
        let plate = mix(steel, cover * mix(0.9, WRECK_COVER_CHAR, burnt_out), kept);
        let soot = smoothstep(
            WRECK_SOOT_FADE.x,
            WRECK_SOOT_FADE.y,
            fire + (field - 0.5) * WRECK_SOOT_STREAK * mix(1.0, WRECK_DECK_STREAK, up) * smoothstep(0.0, 0.25, fire + 0.1),
        );
        // A little of the plate shows through, so seams still read in the black.
        (*s).color = mix(plate, WRECK_SOOT + plate * 0.14, soot);
        // Bare steel still answers the sun a little; soot, paint and ash lie flat.
        let shine = (1.0 - kept) * (1.0 - soot);
        (*s).roughness = mix(0.9, 0.7, shine);
        (*s).metalness = 0.25 * shine;
        // Seams torn by the blast glow and cool within seconds: thin cracks that
        // breathe at one rate, each with its own phase.
        let heat = smoothstep(0.35, 0.8, brightness);
        if heat > 0.0 {
            let sparse = smoothstep(0.55, 0.75, value_noise(f.uv * 3.2 + vec2f(3.7, 1.9)));
            if sparse > 0.0 {
                let crack = value_noise(f.uv * 14.0 + vec2f(7.1, 2.3));
                let seam = smoothstep(0.022, 0.0, abs(crack - 0.5)) * sparse * (1.0 - 0.6 * up);
                let breathe = 0.65 + 0.35 * sin(frame.camera_position.w * 3.1 + sparse * 11.0);
                (*s).emissive += mix(vec3f(0.9, 0.12, 0.02), vec3f(1.8, 0.5, 0.08), heat) * seam * breathe * heat;
            }
        }
    } else {
        // Cloth and rubber lose their color as they char.
        let grey = dot((*s).color, vec3f(0.2126, 0.7152, 0.0722)) * vec3f(1.05, 0.98, 0.92);
        (*s).color = mix((*s).color, grey, burnt_out * 0.8) * mix(WRECK_GEAR_CHAR.x, WRECK_GEAR_CHAR.y, burnt_out);
        (*s).roughness = 0.85;
        // Embers glow only from faces turned up toward the fire, deep in a hatch or the
        // turret well, never as a disc on an upturned belly: a hull on its side or its
        // roof (instance_data.z) shows none.
        let upright = select(1.0, smoothstep(0.6, 0.9, f.instance_data.z), f.instance_data.y > 0.5);
        let lit = brightness * 0.55 * up * upright;
        if (*s).emissive.r > 0.0 && lit > 0.0 {
            wreck_embers(s, f.uv, lit);
        } else {
            (*s).emissive = vec3f(0.0);
        }
    }
}
