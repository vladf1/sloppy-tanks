//! Harbor Havoc's spawn pads and sea-wall parapet as the original's apron shader
//! paints them (`effects/harbor_apron.wgsl`, `pad_surface` and `parapet_surface`),
//! baked into vertex colours at their mean over the shader's fine detail.
//!
//! A pad's deck is a disc of steel tread plate: the bake lays it out again as rings
//! along the shader's radial bands (the hatch, the plate, the hazard rim in sectors of
//! team paint and black) with the broad team chevron that points into the arena on it,
//! each at the mean of the shader over its area. The steel is metal, so its colour is
//! what a matte surface needs to look as bright under the harbor's light: its diffuse
//! share plus the sky it mirrors.
//!
//! The parapet's faces keep their geometry; each corner takes the shader's mean
//! there: the cap paler, the flat top trodden dark, rain and splashed road dirt down
//! the faces and salt on the sea side. The hazard paint keeps its diagonal stripes
//! ([`paint_hazard`]): from the air they are what edges the quay, and at their mean
//! they read as an olive smear. The inner chamfer and a kerb band cut from the foot of
//! the apron side sample one tile of stripes, run by run along the wall, each run
//! painted or left to the ghost of its old coat as the shader's are.

use glam::{DVec2, DVec3};

use crate::bake::{Baked, Image};
use crate::harbor_water::{light_up, mirrored_sky, water_noise};

const APRON_LUMA: DVec3 = DVec3::new(0.2126, 0.7152, 0.0722);

// `harbor_apron.wgsl`'s pad: radius, the rim's inner edge, the team paint's kept
// saturation, the hatch, and the chevron: its tip (metres from the centre, toward the
// arena), how far its arms fall back per metre across, half its width and its reach.
const PAD_RADIUS: f64 = 2.65;
const PAD_RIM: f64 = 2.33;
const PAD_SATURATION: f64 = 0.72;
const PAD_HATCH: f64 = 0.6;
const CHEVRON_TIP: f64 = 1.12;
const CHEVRON_SWEEP: f64 = 1.1;
const CHEVRON_HALF: f64 = 0.36;
const CHEVRON_REACH: f64 = 1.5;
/// The chips' mean width along the chevron's edges (`PAD_CHIP_REACH`), which narrows it.
const CHEVRON_WORN: f64 = 0.03;
/// `PAD_METALNESS` (harbor_surfaces.rs): the deck's steel, which the paint covers.
const PAD_METALNESS: f64 = 0.55;
/// The dielectric reflectance Roblox's own lighting already gives every surface.
const DIELECTRIC_F0: f64 = 0.04;
/// Rings of the deck between these radii (the hatch, then the plate, dustier toward the
/// rim), with their segments.
const DECK_BANDS: [(f64, f64, usize); 4] = [
    (0.0, PAD_HATCH, 12),
    (PAD_HATCH, 1.2, 24),
    (1.2, 1.8, 24),
    (1.8, PAD_RIM, 24),
];
/// Sectors of the hazard rim: `fract((around + r) × 0.9)` makes 14 stripe pairs at
/// the rim's middle.
const RIM_SECTORS: usize = 28;
/// Lift of the chevron's paint over the deck, metres.
const CHEVRON_LIFT: f64 = 0.008;

fn smoothstep(edge0: f64, edge1: f64, x: f64) -> f64 {
    let t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

fn mix(a: f64, b: f64, t: f64) -> f64 {
    a + (b - a) * t
}

fn desaturate(color: DVec3, keep: f64) -> DVec3 {
    DVec3::splat(color.dot(APRON_LUMA)).lerp(color, keep)
}

/// What a matte surface needs as its colour to look like the original's surface of
/// `color` and `metalness` from the gameplay camera: its diffuse share and the sky its
/// steel mirrors beyond the dielectric sheen both have.
fn lit_equivalent(color: DVec3, metalness: f64) -> DVec3 {
    let f0 = DVec3::splat(DIELECTRIC_F0).lerp(color, metalness);
    color * (1.0 - metalness)
        + (f0 - DVec3::splat(DIELECTRIC_F0)).max(DVec3::ZERO) * mirrored_sky() / light_up()
}

/// What a sample of the deck shows: bare plate, team chevron paint, or the rim's
/// paint (black or team) where its stripes lie.
#[derive(Clone, Copy)]
enum PadLayer {
    Plate,
    Chevron,
    Rim { team_stripe: bool },
}

/// `pad_surface` at `pad` (metres from the pad's centre), the grain at its mean: its
/// lit-equivalent colour.
fn pad_sample(pad: DVec2, steel: DVec3, team_vertex: DVec3, layer: PadLayer) -> DVec3 {
    let pad_r = pad.length();
    let diamond_q = DVec2::new(pad.x + pad.y, pad.x - pad.y) * 2.6;
    let cell = diamond_q - diamond_q.floor() - 0.5;
    let flip = ((diamond_q.x.floor() + diamond_q.y.floor()) * 0.5).rem_euclid(1.0) >= 0.5;
    let diamond_d = if flip {
        cell.x.abs() + cell.y.abs() * 0.3
    } else {
        cell.x.abs() * 0.3 + cell.y.abs()
    };
    let lug = if diamond_d < 0.17 { 1.0 } else { 0.0 };
    let team = desaturate(team_vertex, PAD_SATURATION);
    let worn_noise = water_noise(pad * 1.7 + 3.0);
    let worn = smoothstep(0.35, 0.8, worn_noise * 0.6 + 0.35) * (1.0 - smoothstep(0.4, 1.8, pad_r));
    let mut deck = steel * mix(0.9, 1.08, 0.75) * mix(1.0, 1.35, lug);
    deck = deck.lerp(DVec3::new(0.36, 0.38, 0.39), worn * (0.4 + lug * 0.4));
    let dust = smoothstep(
        0.3,
        0.75,
        (1.0 - worn_noise) * 0.6 + smoothstep(0.9, 2.5, pad_r) * 0.5,
    ) * (1.0 - worn * 0.5);
    deck = deck.lerp(
        DVec3::new(0.15, 0.142, 0.128) * mix(0.85, 1.15, 0.5),
        dust * 0.55,
    );
    let chip = smoothstep(
        0.34,
        0.42,
        worn_noise * 0.62
            + if let PadLayer::Rim { .. } = layer {
                0.4
            } else {
                0.42
            }
            - lug * 0.04,
    );
    let hatch = if pad_r < PAD_HATCH { 1.0 } else { 0.0 };
    let seam = 1.0 - smoothstep(0.0, 0.025, (pad_r - PAD_HATCH).abs());
    let mut color = deck.lerp(deck * DVec3::new(0.85, 0.9, 0.95) * 1.1, hatch);
    let (painted, stripe) = match layer {
        PadLayer::Plate => (0.0, 0.5),
        PadLayer::Chevron => {
            color = color.lerp(team * mix(0.44, 0.76, 0.5) * mix(1.0, 0.72, dust), chip);
            (chip, 0.5)
        }
        PadLayer::Rim { team_stripe } => {
            let stripe = if team_stripe { 1.0 } else { 0.0 };
            let rim_paint =
                DVec3::new(0.035, 0.037, 0.04).lerp(team * 0.7, stripe) * mix(0.8, 1.0, worn_noise);
            color = color.lerp(rim_paint * mix(0.85, 1.05, 0.5), chip);
            (1.0, stripe)
        }
    };
    color *= 1.0 - seam * 0.6;
    color *= mix(0.78, 1.0, lug)
        * mix(
            1.0,
            0.82,
            smoothstep(2.0, 2.6, pad_r) * (1.0 - stripe * 0.3),
        );
    lit_equivalent(color, mix(PAD_METALNESS, 0.0, painted))
}

/// Traffic has worn the port's pads as the web's: how much of the chevron's and the rim's
/// paint is gone to the deck's steel, on average and either way of it from place to place.
const CHEVRON_GONE: (f64, f64) = (0.42, 0.7);
const RIM_GONE: (f64, f64) = (0.72, 0.6);
/// How many runs an arm of the chevron is cut into, for its wear.
const CHEVRON_RUNS: usize = 5;

/// `paint` at `p` (world plan) where its wear has left some of it on `deck`.
fn worn_paint(paint: DVec3, deck: DVec3, (gone, spread): (f64, f64), p: DVec2) -> DVec3 {
    let gone = gone + (water_noise(p * 1.9 + 7.0) - 0.5) * 2.0 * spread;
    paint.lerp(deck, gone.clamp(0.08, 0.95))
}

/// Metres one tile of the road paint's chips spans, and its pixels.
pub const MARKING_TILE: f64 = 4.0;
const MARKING_PIXELS: usize = 256;
/// The light the paint keeps under its grime, and what shows where it is gone: asphalt,
/// as a share of the paint it multiplies.
const MARKING_AGED: DVec3 = DVec3::new(0.74, 0.7, 0.62);
const MARKING_BARE: f64 = 0.2;
/// The share of the chips' noise under which paint is gone (`apron_paint`'s `lost`).
const MARKING_LOST: f64 = 0.4;

/// A tile of the lanes' and bays' paint as `apron_paint` wears it, multiplied into each
/// mark's own colour: chips a few centimetres across, grime and tyre marks.
pub fn marking_tile() -> Image {
    use crate::water_tiles::noise;
    let encode = |v: f64| (crate::bake::linear_to_srgb(v).clamp(0.0, 1.0) * 255.0).round() as u8;
    let mut pixels = Vec::with_capacity(MARKING_PIXELS * MARKING_PIXELS * 3);
    for row in 0..MARKING_PIXELS {
        for col in 0..MARKING_PIXELS {
            let uv = (DVec2::new(col as f64, row as f64) + 0.5) / MARKING_PIXELS as f64;
            let at = |cells: f64, shift: f64| noise(uv * cells + shift, DVec2::splat(cells)) + 0.5;
            let ragged = at(25.0, 11.0) * 0.5 + at(67.0, 3.0) * 0.5;
            let age = at(4.0, 1.0);
            let lost = MARKING_LOST + (age - 0.5) * 0.3;
            let held = smoothstep(lost - 0.04, lost + 0.04, ragged);
            let grime = 1.0 - 0.3 * at(9.0, 5.0) * at(33.0, 2.0) - 0.12 * age;
            let light = DVec3::splat(MARKING_BARE).lerp(MARKING_AGED * grime, held);
            pixels.extend(light.to_array().map(encode));
        }
    }
    let mut image = Image {
        width: MARKING_PIXELS,
        height: MARKING_PIXELS,
        channels: 3,
        pixels,
    };
    crate::palette::limit(&mut [&mut image.pixels], 48);
    image
}

/// The mean of `pad_sample` over the part of the annulus `[r0, r1]` that `keep`
/// accepts, on a fixed stratified pattern.
fn pad_mean(
    r0: f64,
    r1: f64,
    steel: DVec3,
    team: DVec3,
    layer: PadLayer,
    keep: impl Fn(DVec2) -> bool,
) -> DVec3 {
    const RINGS: usize = 24;
    const SPOKES: usize = 180;
    let mut sum = DVec3::ZERO;
    let mut weight = 0.0f64;
    for i in 0..RINGS {
        // Equal-area rings.
        let t = (i as f64 + 0.5) / RINGS as f64;
        let r = (r0 * r0 + (r1 * r1 - r0 * r0) * t).sqrt();
        for j in 0..SPOKES {
            let angle = (j as f64 + 0.5 + 0.37 * i as f64) / SPOKES as f64 * std::f64::consts::TAU;
            let p = DVec2::new(angle.cos(), angle.sin()) * r;
            if keep(p) {
                sum += pad_sample(p, steel, team, layer);
                weight += 1.0;
            }
        }
    }
    sum / weight.max(1.0)
}

/// The chevron's two arms on a pad whose arena lies toward `inward` (1 or -1) along x:
/// each a parallelogram from the tip back to its reach.
fn chevron_arms(inward: f64) -> [[DVec2; 4]; 2] {
    let half = (CHEVRON_HALF - CHEVRON_WORN) * (1.0 + CHEVRON_SWEEP * CHEVRON_SWEEP).sqrt();
    [1.0, -1.0].map(|side| {
        let at = |across: f64, off: f64| {
            DVec2::new(
                (CHEVRON_TIP - across * CHEVRON_SWEEP + off) * inward,
                across * side,
            )
        };
        [
            at(0.0, -half),
            at(0.0, half),
            at(CHEVRON_REACH, half),
            at(CHEVRON_REACH, -half),
        ]
    })
}

/// Whether the chevron pointing along +x covers `p`.
fn in_chevron(p: DVec2) -> bool {
    let sweep = p.x - CHEVRON_TIP + p.y.abs() * CHEVRON_SWEEP;
    sweep.abs() / (1.0 + CHEVRON_SWEEP * CHEVRON_SWEEP).sqrt() < CHEVRON_HALF
        && p.y.abs() <= CHEVRON_REACH
}

/// Pushes a triangle facing up (+y), whichever way its corners run.
fn push_up(out: &mut Baked, corners: [DVec3; 3], colors: [DVec3; 3]) {
    let [a, b, c] = corners;
    let order = if (b - a).cross(c - a).y >= 0.0 {
        [0, 1, 2]
    } else {
        [0, 2, 1]
    };
    let start = out.positions.len() as u32;
    for k in order {
        out.positions.push(corners[k]);
        out.normals.push(DVec3::Y);
        out.colors.push(crate::grade::hues(colors[k]));
        out.uvs.push(DVec2::ZERO);
    }
    out.indices.extend([start, start + 1, start + 2]);
    out.textures.push(0);
}

/// The pad's colours, worked out once per team: its deck bands, chevron, rim stripes
/// and sides.
struct PadColors {
    bands: [DVec3; DECK_BANDS.len()],
    chevron: DVec3,
    rim: [DVec3; 2],
    side: DVec3,
}

fn pad_colors(steel: DVec3, team: DVec3) -> PadColors {
    let bands = DECK_BANDS
        .map(|(r0, r1, _)| pad_mean(r0, r1, steel, team, PadLayer::Plate, |p| !in_chevron(p)));
    let chevron = pad_mean(0.0, PAD_RIM, steel, team, PadLayer::Chevron, in_chevron);
    let rim = [false, true].map(|team_stripe| {
        pad_mean(
            PAD_RIM,
            PAD_RADIUS,
            steel,
            team,
            PadLayer::Rim { team_stripe },
            |_| true,
        )
    });
    // The sides: stripes of near black and team paint at 0.7, half each.
    let side = DVec3::new(0.04, 0.045, 0.05).lerp(desaturate(team, PAD_SATURATION) * 0.7, 0.5);
    PadColors {
        bands,
        chevron,
        rim,
        side,
    }
}

/// Bakes spawn pads' decks (`ApronMode::Pad`); one mesh may hold many pads of either
/// team, as the scenery merges what shares a material. Each deck's top (the triangles
/// joined through shared corners into one pad) is laid out again round its own centre as
/// the shader's bands, rim sectors and chevron; the sides take the stripes' mean, and the
/// bottom, which faces the ground, is left out.
/// `corner_normals` are in world space and `teams` are the corners' team colours.
#[allow(clippy::too_many_arguments)]
pub fn bake_pad(
    positions: &[DVec3],
    corner_normals: &[DVec3],
    teams: &[DVec3],
    steel: DVec3,
    indices: &[u32],
    mirrored: bool,
    out: &mut Baked,
) {
    let mut palettes: Vec<(DVec3, PadColors)> = Vec::new();
    for &team in teams {
        if !palettes.iter().any(|(t, _)| (*t - team).length() < 1e-6) {
            palettes.push((team, pad_colors(steel, team)));
        }
    }
    let colors_of = |team: DVec3| -> &PadColors {
        &palettes
            .iter()
            .find(|(t, _)| (*t - team).length() < 1e-6)
            .expect("every corner's team")
            .1
    };
    let mut tops: Vec<[usize; 3]> = Vec::new();
    let mut emitted: Vec<([usize; 3], DVec3)> = Vec::new();
    for tri in indices.as_chunks::<3>().0 {
        let order = if mirrored {
            [tri[0], tri[2], tri[1]]
        } else {
            [tri[0], tri[1], tri[2]]
        }
        .map(|i| i as usize);
        let up = order.iter().all(|&i| corner_normals[i].y > 0.5);
        let down = order.iter().all(|&i| corner_normals[i].y < -0.5);
        if up {
            tops.push(order);
        } else if !down {
            emitted.push((order, colors_of(teams[order[0]]).side));
        }
    }
    for (order, color) in emitted {
        let start = out.positions.len() as u32;
        for i in order {
            out.positions.push(positions[i]);
            out.normals.push(corner_normals[i]);
            out.colors.push(crate::grade::hues(color));
            out.uvs.push(DVec2::ZERO);
        }
        out.indices.extend([start, start + 1, start + 2]);
        out.textures.push(0);
    }
    for pad in pads(positions, &tops) {
        let corners = pad.iter().flat_map(|t| tops[*t]);
        let lo = corners
            .clone()
            .fold(DVec3::INFINITY, |a, i| a.min(positions[i]));
        let hi = corners
            .clone()
            .fold(DVec3::NEG_INFINITY, |a, i| a.max(positions[i]));
        deck(
            out,
            (lo + hi) / 2.0,
            hi.y,
            colors_of(teams[tops[pad[0]][0]]),
        );
    }
}

/// Groups the deck tops' triangles into pads: those joined through corners at the
/// same place.
fn pads(positions: &[DVec3], tops: &[[usize; 3]]) -> Vec<Vec<usize>> {
    let key = |p: DVec3| [p.x, p.y, p.z].map(|v| (v * 1000.0).round() as i64);
    let mut parent: Vec<usize> = (0..tops.len()).collect();
    fn root(parent: &mut [usize], mut t: usize) -> usize {
        while parent[t] != t {
            parent[t] = parent[parent[t]];
            t = parent[t];
        }
        t
    }
    let mut first_at: std::collections::HashMap<[i64; 3], usize> = Default::default();
    for (t, tri) in tops.iter().enumerate() {
        for &i in tri {
            let other = *first_at.entry(key(positions[i])).or_insert(t);
            let (a, b) = (root(&mut parent, t), root(&mut parent, other));
            if a != b {
                parent[a] = b;
            }
        }
    }
    let mut groups: Vec<(usize, Vec<usize>)> = Vec::new();
    for t in 0..tops.len() {
        let r = root(&mut parent, t);
        match groups.iter_mut().find(|(g, _)| *g == r) {
            Some((_, members)) => members.push(t),
            None => groups.push((r, vec![t])),
        }
    }
    groups.into_iter().map(|(_, members)| members).collect()
}

/// One pad's deck top round `centre` at `height`: its bands, rim sectors and chevron.
fn deck(out: &mut Baked, centre: DVec3, height: f64, colors: &PadColors) {
    let at = |p: DVec2, lift: f64| DVec3::new(centre.x + p.x, height + lift, centre.z + p.y);
    let polar = |r: f64, angle: f64| DVec2::new(angle.cos(), angle.sin()) * r;
    let turn = std::f64::consts::TAU;
    for (band, &(r0, r1, segments)) in DECK_BANDS.iter().enumerate() {
        let color = colors.bands[band];
        for k in 0..segments {
            let (a0, a1) = (
                k as f64 / segments as f64 * turn,
                (k + 1) as f64 / segments as f64 * turn,
            );
            let outer = [at(polar(r1, a0), 0.0), at(polar(r1, a1), 0.0)];
            if r0 <= 0.0 {
                push_up(out, [at(DVec2::ZERO, 0.0), outer[0], outer[1]], [color; 3]);
            } else {
                let inner = [at(polar(r0, a0), 0.0), at(polar(r0, a1), 0.0)];
                push_up(out, [inner[0], outer[0], outer[1]], [color; 3]);
                push_up(out, [inner[0], outer[1], inner[1]], [color; 3]);
            }
        }
    }
    for k in 0..RIM_SECTORS {
        let color = colors.rim[k % 2];
        let (a0, a1) = (
            k as f64 / RIM_SECTORS as f64 * turn,
            (k + 1) as f64 / RIM_SECTORS as f64 * turn,
        );
        let inner = [at(polar(PAD_RIM, a0), 0.0), at(polar(PAD_RIM, a1), 0.0)];
        let outer = [
            at(polar(PAD_RADIUS, a0), 0.0),
            at(polar(PAD_RADIUS, a1), 0.0),
        ];
        let deck = colors.bands[DECK_BANDS.len() - 1];
        let worn = |p: DVec3| worn_paint(color, deck, RIM_GONE, DVec2::new(p.x, p.z));
        for corners in [
            [inner[0], outer[0], outer[1]],
            [inner[0], outer[1], inner[1]],
        ] {
            push_up(out, corners, corners.map(worn));
        }
    }
    let inward = if centre.x > 0.0 { -1.0 } else { 1.0 };
    for [a, b, c, d] in chevron_arms(inward) {
        let deck = colors.bands[1];
        let worn = |p: DVec3| worn_paint(colors.chevron, deck, CHEVRON_GONE, DVec2::new(p.x, p.z));
        for run in 0..CHEVRON_RUNS {
            let [t0, t1] = [run, run + 1].map(|k| k as f64 / CHEVRON_RUNS as f64);
            let [p, q, r, s] = [a.lerp(d, t0), b.lerp(c, t0), b.lerp(c, t1), a.lerp(d, t1)]
                .map(|p| at(p, CHEVRON_LIFT));
            for corners in [[p, q, r], [p, r, s]] {
                push_up(out, corners, corners.map(worn));
            }
        }
    }
}

// `harbor_apron.wgsl`'s parapet: the wall's middle line (metres from the arena's
// centre), its half thickness and the cap's overhang, and the linear hazard paints.
const PARAPET_MIDDLE: f64 = 61.0;
const PARAPET_HALF: f64 = 1.0;
const PARAPET_OVERHANG: f64 = 0.05;
const HAZARD_YELLOW: DVec3 = DVec3::new(0.62, 0.405, 0.075);
const HAZARD_BLACK: DVec3 = DVec3::new(0.016, 0.017, 0.019);

/// The shares of a face the shader's noise-driven layers cover, over its value noise:
/// rain streaks (`smoothstep(0.46, 0.8, runs)`), scuffs
/// (`smoothstep(0.62, 0.86, noise)`), salt (`smoothstep(0.58, 0.82, runs)`) and the
/// mean of `mottle` (0.5).
fn noise_share(edge0: f64, edge1: f64) -> f64 {
    const N: usize = 64;
    let mut sum = 0.0;
    for i in 0..N {
        for j in 0..N {
            let p = DVec2::new(i as f64 * 0.37 + 0.11, j as f64 * 0.41 + 0.23);
            sum += smoothstep(edge0, edge1, water_noise(p));
        }
    }
    sum / (N * N) as f64
}

struct ParapetShares {
    rain: f64,
    scuff: f64,
    salt: f64,
}

fn parapet_shares() -> &'static ParapetShares {
    static SHARES: std::sync::OnceLock<ParapetShares> = std::sync::OnceLock::new();
    SHARES.get_or_init(|| ParapetShares {
        rain: noise_share(0.46, 0.8),
        scuff: noise_share(0.62, 0.86),
        salt: noise_share(0.58, 0.82),
    })
}

/// `parapet_surface` at a corner of the sea wall (`ApronMode::Parapet`), its fine
/// detail at its mean: `color` is the material's (times any tint), `p` the corner and
/// `n` its world normal.
pub fn parapet_color(color: DVec3, p: DVec3, n: DVec3) -> DVec3 {
    let shares = parapet_shares();
    let outward = p.x.abs().max(p.z.abs());
    let y = p.y;
    let top = n.y > 0.5;
    let face = if top { 0.0 } else { 1.0 };
    let inner_side = if outward < PARAPET_MIDDLE { 1.0 } else { 0.0 };
    let inner = inner_side * face;
    let outer = face - inner;
    let flat_top = if n.y >= 0.95 { 1.0 } else { 0.0 };
    // The capping beam overhangs the panels, so its faces stand further out.
    let cap = if top || (outward - PARAPET_MIDDLE).abs() > PARAPET_HALF + PARAPET_OVERHANG * 0.5 {
        1.0
    } else {
        0.0
    };
    let body = 1.0 - cap;
    // Each panel and stone its own pour at their mean, the cap paler; the mottle's
    // mean.
    let tone = 0.97 * mix(1.0, 1.11, cap);
    let mut c = color * tone * DVec3::new(1.0, 1.0, 0.99) * 0.97;
    let rain = shares.rain * smoothstep(-0.4, 1.0, y) * body * face;
    c = c.lerp(c * DVec3::new(0.6, 0.58, 0.53), rain * 0.7);
    let salt = shares.salt * (1.0 - smoothstep(0.3, 1.1, y)) * outer;
    c = c.lerp(c * DVec3::new(1.1, 1.1, 1.08) + 0.04, salt * 0.6);
    // Road dirt splashed up the apron side, to 0.3-0.65 m.
    let splash = (1.0 - smoothstep(0.0, 0.48, y)) * inner;
    c = c.lerp(c * DVec3::new(0.6, 0.55, 0.48), splash * 0.6);
    // The bare aggregate at the joints' chipped edges. The hazard paint on the inner
    // chamfer and the kerb band is [`paint_hazard`]'s.
    c *= 0.98;
    let scuff = shares.scuff * (1.0 - smoothstep(0.22, 0.7, y)) * inner;
    c = c.lerp(c * DVec3::new(0.3, 0.3, 0.31), scuff * 0.7);
    // The flat top: dirt trodden along its middle (a fifth of its width at the
    // mottle's mean) and the mottle's own range.
    let trodden = 0.2;
    c *= mix(1.0, mix(0.64, 0.52, trodden) * 0.96, flat_top);
    // Contact shade at the apron's edge.
    c *= mix(1.0, contact_shade(y), inner);
    c
}

/// The apron's contact shade on the wall's apron side `y` metres up.
fn contact_shade(y: f64) -> f64 {
    mix(0.6, 1.0, smoothstep(0.0, PARAPET_KERB, y))
}

// `harbor_apron.wgsl`'s hazard paint: the kerb band's height, the stripes' periods
// along the kerb and down the chamfer, the cap's top, the runs painted in their own
// year (metres), and the share of runs left to the ghost of their old coat, on the
// chamfer and on the kerb.
const PARAPET_KERB: f64 = 0.32;
const PARAPET_KERB_STRIPE: f64 = 1.1;
const PARAPET_TOP: f64 = 1.2;
const PARAPET_TOP_STRIPE: f64 = 1.2;
const PARAPET_PAINT_RUN: f64 = 9.0;
const BEVEL_GHOSTS: f64 = 0.46;
const KERB_GHOSTS: f64 = 0.42;
/// The paint's mean age (`age`: the panels' wear at its mean, half to all of it by run).
const HAZARD_AGE: f64 = 0.375;
/// The wall's concrete as the stripes' flakes bare it (linear).
const HAZARD_CONCRETE: DVec3 = DVec3::new(0.33, 0.33, 0.3);
/// The stain a ghost run's old coat leaves on the concrete, and how much of it shows.
const GHOST_STAIN: DVec3 = DVec3::new(0.78, 0.74, 0.62);
const GHOST_SHOWS: f64 = 0.55 * 0.45;
/// How much of a painted run's coat still holds (`lost` and the foot's wear took the rest).
const HAZARD_HOLDS: f64 = 0.8;
/// Pixels per side of the stripe tile, and samples per pixel side its edges average.
const HAZARD_PIXELS: usize = 64;
const HAZARD_SAMPLES: usize = 4;

/// One tile of the hazard paint, sRGB and graded: yellow where `fract(u + v)` is
/// under a half and black above, so a face whose UVs run `(along + y) / period` (the
/// kerb) or `(along + 4 (top - y)) / period` (the chamfer) slants its stripes as the
/// shader's do.
pub fn hazard_stripes() -> Image {
    let yellow = HAZARD_YELLOW.lerp(
        DVec3::splat(HAZARD_YELLOW.dot(APRON_LUMA)) * DVec3::new(1.25, 1.1, 0.85),
        0.2 + HAZARD_AGE * 0.4,
    ) * mix(0.8, 0.6, HAZARD_AGE);
    let black = HAZARD_BLACK + DVec3::new(0.018, 0.017, 0.015) * (1.0 + HAZARD_AGE);
    // Between the flakes shows the stained concrete under the old coat.
    let bare = HAZARD_CONCRETE * DVec3::ONE.lerp(GHOST_STAIN, 0.55);
    let encode = |v: f64| (crate::bake::linear_to_srgb(v).clamp(0.0, 1.0) * 255.0).round() as u8;
    let mut pixels = Vec::with_capacity(HAZARD_PIXELS * HAZARD_PIXELS * 3);
    for row in 0..HAZARD_PIXELS {
        for col in 0..HAZARD_PIXELS {
            let mut dark = 0.0;
            for sy in 0..HAZARD_SAMPLES {
                for sx in 0..HAZARD_SAMPLES {
                    let at = |k: usize, s: usize| {
                        (k as f64 + (s as f64 + 0.5) / HAZARD_SAMPLES as f64) / HAZARD_PIXELS as f64
                    };
                    if (at(col, sx) + at(row, sy)).fract() >= 0.5 {
                        dark += 1.0;
                    }
                }
            }
            let share = dark / (HAZARD_SAMPLES * HAZARD_SAMPLES) as f64;
            let color = crate::grade::hues(bare.lerp(yellow.lerp(black, share), HAZARD_HOLDS));
            pixels.extend([encode(color.x), encode(color.y), encode(color.z)]);
        }
    }
    Image {
        width: HAZARD_PIXELS,
        height: HAZARD_PIXELS,
        channels: 3,
        pixels,
    }
}

/// A corner of a parapet triangle while it is cut into the paint's bands and runs.
#[derive(Clone, Copy)]
struct Corner {
    p: DVec3,
    n: DVec3,
    c: DVec3,
    uv: DVec2,
}

impl Corner {
    fn lerp(&self, other: &Corner, t: f64) -> Corner {
        Corner {
            p: self.p.lerp(other.p, t),
            n: self.n.lerp(other.n, t),
            c: self.c.lerp(other.c, t),
            uv: self.uv.lerp(other.uv, t),
        }
    }
}

/// Clips convex `polygon` to the side of `along(v) = level` that `keep_above` picks.
fn clip(
    polygon: &[Corner],
    along: &dyn Fn(&Corner) -> f64,
    level: f64,
    keep_above: bool,
) -> Vec<Corner> {
    let inside = |v: &Corner| (along(v) >= level) == keep_above || along(v) == level;
    let mut out = Vec::with_capacity(polygon.len() + 2);
    for (i, a) in polygon.iter().enumerate() {
        let b = &polygon[(i + 1) % polygon.len()];
        if inside(a) {
            out.push(*a);
        }
        if inside(a) != inside(b) {
            let t = (level - along(a)) / (along(b) - along(a));
            out.push(a.lerp(b, t));
        }
    }
    out
}

/// Appends convex `polygon` as a fan of triangles sampling `texture`.
fn push_polygon(out: &mut Baked, polygon: &[Corner], texture: u16) {
    if polygon.len() < 3 {
        return;
    }
    let start = out.positions.len() as u32;
    for corner in polygon {
        out.positions.push(corner.p);
        out.normals.push(corner.n.normalize_or_zero());
        out.colors.push(corner.c);
        out.uvs.push(corner.uv);
    }
    for k in 1..polygon.len() as u32 - 1 {
        out.indices.extend([start, start + k, start + k + 1]);
        out.textures.push(texture);
    }
}

/// Paints the hazard stripes on the parapet triangles baked from `first_index` on
/// (`parapet_color`'s): the inner chamfer whole, and the apron side below the kerb
/// line, cut off the rest of the face. Each stretch is cut at the paint runs; a
/// painted run samples `image` ([`hazard_stripes`]) under the apron's splash and
/// contact shade, a ghost run keeps the concrete under its old coat's stain.
pub fn paint_hazard(out: &mut Baked, first_index: usize, image: u16) {
    let triangles = out.indices[first_index..].as_chunks::<3>().0.to_vec();
    let textures = out.textures.split_off(first_index / 3);
    out.indices.truncate(first_index);
    for (triangle, texture) in triangles.into_iter().zip(textures) {
        let corners = triangle.map(|i| {
            let i = i as usize;
            Corner {
                p: out.positions[i],
                n: out.normals[i],
                c: out.colors[i],
                uv: out.uvs[i],
            }
        });
        let centre = (corners[0].p + corners[1].p + corners[2].p) / 3.0;
        let normal = (corners[0].n + corners[1].n + corners[2].n).normalize_or_zero();
        let inner_side = centre.x.abs().max(centre.z.abs()) < PARAPET_MIDDLE;
        let chamfer = inner_side && normal.y > 0.5 && normal.y < 0.95;
        let low = corners.iter().map(|c| c.p.y).fold(f64::INFINITY, f64::min);
        let kerb = inner_side && normal.y <= 0.5 && low < PARAPET_KERB;
        if !chamfer && !kerb {
            out.indices.extend(triangle);
            out.textures.push(texture);
            continue;
        }
        let height = |c: &Corner| c.p.y;
        let band = if chamfer {
            corners.to_vec()
        } else {
            push_polygon(out, &clip(&corners, &height, PARAPET_KERB, true), texture);
            clip(&corners, &height, PARAPET_KERB, false)
        };
        // Which of the four walls, and the runs along it (`run`'s cell).
        let runs_z = centre.x.abs() > centre.z.abs();
        let wall =
            if runs_z { 2.0 } else { 0.0 } + if centre.x + centre.z > 0.0 { 1.0 } else { 0.0 };
        let along = move |c: &Corner| if runs_z { c.p.z } else { c.p.x };
        let run_of = |a: f64| a / PARAPET_PAINT_RUN + wall * 0.37;
        let (first, last) = band
            .iter()
            .fold((f64::INFINITY, f64::NEG_INFINITY), |(lo, hi), c| {
                (lo.min(run_of(along(c))), hi.max(run_of(along(c))))
            });
        let mut rest = band;
        for run in first.floor() as i64..last.ceil() as i64 {
            let end = ((run + 1) as f64 - wall * 0.37) * PARAPET_PAINT_RUN;
            let mut piece = clip(&rest, &along, end, false);
            rest = clip(&rest, &along, end, true);
            if piece.len() < 3 {
                continue;
            }
            let coat =
                crate::ground::ground_hash(DVec2::new(run as f64 + 113.0, wall * 13.0 + 62.0));
            let painted = if chamfer {
                coat.x >= BEVEL_GHOSTS
            } else {
                coat.y >= KERB_GHOSTS
            };
            for corner in &mut piece {
                let (a, y) = (along(corner), corner.p.y);
                if !painted {
                    corner.c *= DVec3::ONE.lerp(GHOST_STAIN, GHOST_SHOWS);
                } else if chamfer {
                    corner.uv = DVec2::new(a, (PARAPET_TOP - y) * 4.0) / PARAPET_TOP_STRIPE;
                    corner.c = DVec3::ONE;
                } else {
                    corner.uv = DVec2::new(a, y) / PARAPET_KERB_STRIPE;
                    let splash = 1.0 - smoothstep(0.0, 0.48, y);
                    corner.c = DVec3::splat(mix(1.0, 0.7, splash) * contact_shade(y));
                }
            }
            push_polygon(out, &piece, if painted { image } else { texture });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(hex: u32) -> DVec3 {
        DVec3::new(
            crate::bake::srgb_to_linear(((hex >> 16) & 255) as f64 / 255.0),
            crate::bake::srgb_to_linear(((hex >> 8) & 255) as f64 / 255.0),
            crate::bake::srgb_to_linear((hex & 255) as f64 / 255.0),
        )
    }

    /// The pad's plate reads as grey steel, not as the team's paint: its colour
    /// keeps close to neutral, while the chevron and the team's rim stripes carry
    /// the knocked-back team colour.
    #[test]
    fn the_pad_is_steel_with_team_paint() {
        let team = hex(0x008cff);
        let colors = pad_colors(hex(0x3a4850), team);
        let plate = colors.bands[1];
        assert!(plate.z < plate.x * 3.0, "plate stays grey steel: {plate}");
        assert!(
            colors.chevron.z > colors.chevron.x * 2.0,
            "the chevron is blue: {}",
            colors.chevron
        );
        assert!(
            colors.rim[1].z > colors.rim[0].z * 3.0,
            "team stripes and black"
        );
    }

    /// The chevron points into the arena from either team's side, and stays on the deck.
    #[test]
    fn the_chevron_points_into_the_arena() {
        for inward in [1.0, -1.0] {
            for arm in chevron_arms(inward) {
                assert!(arm[1].x * inward > arm[2].x * inward, "{arm:?}");
                assert!(arm.iter().all(|p| p.length() < PAD_RIM), "{arm:?}");
            }
        }
    }

    /// The parapet's flat top is darker than its faces' clean concrete.
    #[test]
    fn the_parapet_top_is_trodden() {
        let concrete = hex(0xb8b3a6);
        let face = parapet_color(concrete, DVec3::new(-30.0, 0.8, -62.0), DVec3::Z * -1.0);
        let top = parapet_color(concrete, DVec3::new(-30.0, 1.2, -61.0), DVec3::Y);
        assert!(top.y < face.y * 0.75, "trodden top {top} vs face {face}");
    }

    /// The stripe tile is yellow and black in about equal shares, not their mean.
    #[test]
    fn the_hazard_tile_is_striped() {
        let tile = hazard_stripes();
        let (mut yellow, mut black) = (0, 0);
        for p in tile.pixels.as_chunks::<3>().0 {
            if p[0] > 140 && u32::from(p[2]) * 4 < u32::from(p[0]) * 3 {
                yellow += 1;
            } else if p[0] < 90 {
                black += 1;
            }
        }
        let total = tile.width * tile.height;
        assert!(
            yellow * 10 > total * 4 && black * 10 > total * 4,
            "{yellow} yellow, {black} black of {total}"
        );
    }

    /// Along the south wall's inner side: the chamfer takes the stripes run by run, and
    /// the apron side's kerb band is cut off the face below it, which keeps its own
    /// image and colour.
    #[test]
    fn the_quay_edge_is_painted_in_stripes() {
        let mut out = Baked::default();
        let quad = |out: &mut Baked, corners: [DVec3; 4], normal: DVec3| {
            let start = out.positions.len() as u32;
            for p in corners {
                out.positions.push(p);
                out.normals.push(normal);
                out.colors.push(DVec3::splat(0.4));
                out.uvs.push(DVec2::ZERO);
            }
            out.indices
                .extend([start, start + 1, start + 2, start, start + 2, start + 3]);
            out.textures.extend([7, 7]);
        };
        let z = -60.0;
        quad(
            &mut out,
            [(-30.0, 0.0), (30.0, 0.0), (30.0, 1.0), (-30.0, 1.0)]
                .map(|(x, y)| DVec3::new(x, y, z)),
            DVec3::Z,
        );
        quad(
            &mut out,
            [
                (-30.0, 1.0, z),
                (30.0, 1.0, z),
                (30.0, 1.2, z - 0.2),
                (-30.0, 1.2, z - 0.2),
            ]
            .map(|(x, y, z)| DVec3::new(x, y, z)),
            DVec3::new(0.0, 0.7, 0.7).normalize(),
        );
        paint_hazard(&mut out, 0, 99);
        let mut painted = 0;
        let mut kept_face_low = f64::INFINITY;
        for (t, tri) in out.textures.iter().zip(
            out.indices
                .as_chunks::<3>()
                .0
                .iter()
                .map(|t| [t[0], t[1], t[2]]),
        ) {
            let ys = tri.map(|i| out.positions[i as usize].y);
            if *t == 99 {
                painted += 1;
                let uvs = tri.map(|i| out.uvs[i as usize]);
                assert!(
                    uvs.iter().any(|uv| uv.x.abs() > 1.0),
                    "stripes tile along the wall"
                );
            } else if ys.iter().all(|y| *y <= 1.0) {
                kept_face_low = kept_face_low.min(ys.iter().cloned().fold(f64::INFINITY, f64::min));
            }
        }
        assert!(
            painted >= 8,
            "most runs of both bands are painted: {painted}"
        );
        assert!(
            kept_face_low >= 0.0,
            "the face above the kerb keeps its image"
        );
        assert!(
            out.textures
                .iter()
                .zip(out.indices.as_chunks::<3>().0)
                .any(|(t, tri)| *t == 7
                    && tri
                        .iter()
                        .all(|&i| out.positions[i as usize].y >= PARAPET_KERB - 1e-9)
                    && tri
                        .iter()
                        .any(|&i| (out.positions[i as usize].y - PARAPET_KERB).abs() < 1e-9)),
            "the face is cut at the kerb line"
        );
    }
}
