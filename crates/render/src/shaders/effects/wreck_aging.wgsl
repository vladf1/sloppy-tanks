// Burnt wrecks (`wreck_model.rs`): plates of scorched steel, rust and ash with the
// last of the paint burning back in sharp-edged patches, and the track belts' links.
// Presentation feeds instance_data = (brightness, 1, upright, team) per instance, so one
// shared wreck model serves every age and both teams; otherwise params[0].x is the
// brightness. It falls from 0.8 at death to 0.2 a few seconds later.
//
// The plates' look is baked into the scorch tile (`generate-tank-textures.ts`), which
// sticks to the metal as it tumbles: its rgb is the heat-greyed steel with rust along
// its seams, its alpha a field of fine streaks that run the way soot does. The vertex
// alpha says how near a fire's mouth the metal lies, and the vertex color how much of
// each cover lies on the steel where the soot spared it: team paint (red channel, on the
// sides; params[1] and [2] are the teams'), ash (green, on top), rust (blue, on edges).
// Materials without that tile arrive with alpha 1 and sooted vertex colors of their own.

// The streak field's range in the tile's alpha (`STREAK_LOW` and `_HIGH`), and the
// alpha above which there is no tile.
const WRECK_FIELD: vec2f = vec2f(0.7, 0.94);
const WRECK_TILE_ALPHA: f32 = 0.97;
// Soot: its color over the steel's own, the share of the plate under it that still
// shows where it is solid, how far a streak carries it past the solid black round an
// opening, and the heat over which it fades in.
const WRECK_SOOT: vec3f = vec3f(0.0125, 0.0115, 0.011);
const WRECK_SOOT_SHOWS: f32 = 0.22;
const WRECK_SOOT_STREAK: f32 = 0.42;
// Soot runs down upright plates; on decks it settles, and long streaks looked planked.
const WRECK_DECK_STREAK: f32 = 0.8;
const WRECK_SOOT_FADE: vec2f = vec2f(0.2, 1.02);
// How far past the openings the char's front stands at death and once burnt out, and
// how much the plates' blotches and flecks (per tile of 4 m) tear it.
const WRECK_FRONT: vec2f = vec2f(0.06, 0.12);
const WRECK_RAGGED: vec2f = vec2f(0.7, 0.35);
const WRECK_BLOTCHES: vec2f = vec2f(5.2, 19.0);
// The pale ash along that front.
const WRECK_ASH_RIM: f32 = 0.6;
// Bare metal: the tile's steel darkened and cooled, and the dull rust that blooms on it.
const WRECK_STEEL_TINT: vec3f = vec3f(0.4, 0.46, 0.55);
const WRECK_PLATE_RUST: vec3f = vec3f(0.052, 0.025, 0.014);
const WRECK_RUSTED: f32 = 0.7;
// How much of the char has flaked off where it did.
const WRECK_FLAKED: f32 = 0.6;
// Dents per tile, and their depth in metres.
const WRECK_DENTS: vec2f = vec2f(3.4, 2.9);
// The metal's brightness in the folds between dents and in the dents.
const WRECK_FOLDS: vec2f = vec2f(0.45, 1.2);
const WRECK_DENT_DEPTH: f32 = 0.55;
// The share of a plate burnt bare at death and once burnt out, far from the fire, and
// half the width (in that share) of the paint's ragged edge and of the ash's.
const WRECK_BARE_FRESH: f32 = 0.35;
const WRECK_BARE_BURNT: f32 = 0.6;
// Ash and the edges' rust. These and the metal below lie far under their real albedo:
// at the maps' exposure 0.05 already shows as a sunlit tan.
const WRECK_ASH: vec3f = vec3f(0.088, 0.086, 0.084);
const WRECK_RUST: vec3f = vec3f(0.085, 0.036, 0.017);
const WRECK_EDGE: vec2f = vec2f(0.1, 0.45);
const WRECK_ASH_COVER: f32 = 0.3;
// How far the fire darkens the paint and ash it leaves, and the steel, once burnt out.
const WRECK_COVER_CHAR: f32 = 0.7;
// The share of its color burnt paint loses, so no wreck passes for a live tank.
const WRECK_COVER_FADE: f32 = 0.6;
const WRECK_STEEL_CHAR: f32 = 0.9;
// Gear, guns and rubber, sooted already, at death and burnt out.
const WRECK_GEAR_CHAR: vec2f = vec2f(0.8, 0.55);
// Track belts keep their link UVs (`vehicle_paint.wgsl`), lifted by this many faces
// (`BELT_UV_LIFT` in Rust): u counts links, v's fraction runs across the face.
const WRECK_BELT_V: f32 = 32.0;
const WRECK_BELT_STEEL: vec3f = vec3f(0.026, 0.025, 0.025);
const WRECK_BELT_RUST: vec3f = vec3f(0.075, 0.034, 0.017);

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
    let dent = abs(value_noise(f.uv * WRECK_DENTS + vec2f(11.3, 4.9)) - 0.5) * WRECK_DENT_DEPTH;
    let dent_change = vec2f(dpdx(dent), dpdy(dent));
    let world_dx = dpdx(f.world);
    let world_dy = dpdy(f.world);
    let brightness = select(material.params[0].x, f.instance_data.x, f.instance_data.y > 0.5);
    let burnt_out = 1.0 - smoothstep(0.3, 0.8, brightness);
    let alpha = (*s).opacity / max(f.vertex_color.a * f.tint.a, 1e-3);
    // The vertex alpha is the live paint's data, not a wreck's opacity.
    (*s).opacity = f.tint.a;
    // Sooted gear, like the plates' char, keeps the sun's broad sheen off its black.
    (*s).metalness = 0.6;
    let up = smoothstep(0.2, 0.9, (*s).normal.y);
    if f.uv.y > WRECK_BELT_V {
        (*s).color = wreck_belt(f.uv, links_per_pixel) * f.tint.rgb;
        (*s).roughness = 0.8;
    } else if alpha < WRECK_TILE_ALPHA {
        let shares = f.vertex_color.rgb;
        let paint = mix(material.params[1].rgb, material.params[2].rgb, f.instance_data.w);
        let left = (paint * shares.r + WRECK_ASH * shares.g + WRECK_RUST * shares.b) * f.tint.rgb;
        let left_grey = dot(left, vec3f(0.2126, 0.7152, 0.0722)) * vec3f(1.12, 0.98, 0.86);
        let cover = mix(left, left_grey, burnt_out * WRECK_COVER_FADE);
        let steel = (*s).color / max(shares * f.tint.rgb, vec3f(1e-3)) * mix(1.0, WRECK_STEEL_CHAR, burnt_out);
        let field = (alpha - WRECK_FIELD.x) / (WRECK_FIELD.y - WRECK_FIELD.x);
        let fire = f.vertex_color.a * 2.0 - 1.0;
        let bare = mix(WRECK_BARE_FRESH, WRECK_BARE_BURNT, burnt_out);
        let edge = mix(WRECK_EDGE.x, WRECK_EDGE.y, up);
        let kept = smoothstep(bare - edge, bare + edge, 1.0 - field) * mix(1.0, WRECK_ASH_COVER, up);
        let blotch = value_noise(f.uv * WRECK_BLOTCHES.x + vec2f(3.7, 1.9));
        let fleck = value_noise(f.uv * WRECK_BLOTCHES.y + vec2f(7.1, 2.3));
        // Dull rust blooms where the heat stripped the plate to bare metal.
        let rusted = smoothstep(0.5, 0.72, (1.0 - blotch) * 0.65 + fleck * 0.35);
        let metal = mix(steel * WRECK_STEEL_TINT, WRECK_PLATE_RUST * (0.7 + 0.6 * fleck), rusted * WRECK_RUSTED);
        // Soot settles in the folds of the buckled plates and the dents between are scoured.
        let folded = metal * mix(WRECK_FOLDS.x, WRECK_FOLDS.y, smoothstep(0.0, 0.45, dent / WRECK_DENT_DEPTH * 2.0));
        let plate = mix(folded, cover * mix(0.9, WRECK_COVER_CHAR, burnt_out), kept);
        // The char's ragged front creeps out from the openings as the wreck burns.
        let ragged = (blotch - 0.5) * WRECK_RAGGED.x + (fleck - 0.5) * WRECK_RAGGED.y
            + (field - 0.5) * WRECK_SOOT_STREAK * mix(1.0, WRECK_DECK_STREAK, up);
        let front = fire + mix(WRECK_FRONT.x, WRECK_FRONT.y, burnt_out) + ragged;
        // Away from the mouth itself, blisters burst and flakes of bare metal show through.
        let flaked = smoothstep(0.52, 0.7, fleck * 0.7 + field * 0.3) * (1.0 - smoothstep(0.55, 0.95, fire)) * WRECK_FLAKED;
        let soot = smoothstep(WRECK_SOOT_FADE.x, WRECK_SOOT_FADE.y, front) * (1.0 - flaked);
        // Fine pale ash lies where the char ends, on faces it can rest on.
        let ashy = smoothstep(0.1, 0.5, soot) * (1.0 - smoothstep(0.5, 0.95, soot))
            * smoothstep(0.35, 0.75, fleck) * up * WRECK_ASH_RIM;
        // The plate shows through, so its seams still read in the black.
        (*s).color = mix(mix(plate, WRECK_SOOT + plate * WRECK_SOOT_SHOWS, soot), WRECK_ASH, ashy);
        // Bare steel still answers the sun a little; soot, paint and ash lie flat.
        let shine = (1.0 - kept) * (1.0 - soot) * (1.0 - rusted);
        (*s).roughness = mix(0.9, 0.62, shine);
        // Soot swallows light: as metal, its black keeps the sun's broad sheen off it too.
        (*s).metalness = mix(0.3 * shine, 0.75, soot);
        // The heat buckled the plates: shallow dents that meet in creases (Mikkelsen's
        // surface-gradient bump, from the height's derivatives).
        let across = cross(world_dy, (*s).normal);
        let along = cross((*s).normal, world_dx);
        let area = dot(world_dx, across);
        (*s).normal = normalize(abs(area) * (*s).normal
            - sign(area) * (dent_change.x * across + dent_change.y * along) + (*s).normal * 1e-12);
        // Seams torn by the blast glow and cool within seconds: thin cracks that
        // breathe at one rate, each with its own phase.
        let heat = smoothstep(0.35, 0.8, brightness);
        if heat > 0.0 {
            let sparse = smoothstep(0.55, 0.75, value_noise(f.uv * 3.2 + vec2f(3.7, 1.9)));
            if sparse > 0.0 {
                let crack = value_noise(f.uv * 14.0 + vec2f(7.1, 2.3));
                let seam = (1.0 - smoothstep(0.0, 0.022, abs(crack - 0.5))) * sparse * (1.0 - 0.6 * up);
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
