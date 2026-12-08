//! The harbor's water as the gameplay camera sees it, baked into vertex colours: the
//! original's harbor branch of `water.wgsl` (`fs_water`), its still layers at their
//! own colour and its moving foam at its mean over time and the ripple tile.
//!
//! The water body runs from the silty green against the quays through the basin's
//! teal to the dredged channel's blue, darkens in the lee of every face, pales over the
//! rubble toe at a quay's foot and lies in broad tide bands; foam slaps white along
//! every quay, pier and hull and frays into a skirt of lace a few metres out. The bake
//! lays the water's flat tiles out again as a grid fine enough for those layers (cut
//! along the quays' and piers' faces at the foam's reach) and colours each corner.
//! The mirror's moving detail (the sun's glints, the swell's rows down the view, the
//! wind's whitecaps, the tugs' wakes) stays out: it lives in the movement.
//!
//! The port's water colour (`HARBOR_WATER`) was calibrated in a playtest against the
//! original's open basin: the body takes its colour in proportion to the original's
//! there, and the foam the lit white the port's lighting gives a surface of its
//! lighting-equivalent albedo.

use glam::{DVec2, DVec3};

use crate::bake::{Baked, srgb_to_linear};

// `water.wgsl`'s harbor constants: the hulls (centre x, z, half x, z), which way each
// bow points, the piers and warehouse quays (centre, half size), and the basin's
// half size (`WaterShore::Basin`).
const HULLS: [[f64; 4]; 3] = [
    [-7.0, -80.0, 35.0, 7.0],
    [-77.0, -8.85, 5.95, 29.75],
    [77.0, 15.72, 5.04, 25.2],
];
const HULL_BOWS: [f64; 3] = [1.0, -1.0, 1.0];
const HULL_ROUNDING: f64 = 1.0;
const PIERS: [[f64; 4]; 8] = [
    [-40.0, -65.0, 7.0, 4.5],
    [40.0, -65.0, 7.0, 4.5],
    [-65.5, 16.0, 3.375, 5.25],
    [65.5, -20.0, 3.375, 5.25],
    [-65.0, 43.0, 3.5, 6.5],
    [65.0, 43.0, 3.5, 6.5],
    [-115.0, 0.0, 11.0, 66.0],
    [115.0, 0.0, 11.0, 66.0],
];
const PIER_ROUNDING: f64 = 0.3;
const BASIN_HALF: f64 = 62.0;

const FOAM_COLOR: DVec3 = DVec3::new(0.8, 0.85, 0.85);
const CREST_COLOR: DVec3 = DVec3::new(0.035, 0.19, 0.17);
const HARBOR_SHALLOW: DVec3 = DVec3::new(0.034, 0.105, 0.078);
const HARBOR_BASIN: DVec3 = DVec3::new(0.012, 0.062, 0.078);
const HARBOR_DEEP: DVec3 = DVec3::new(0.004, 0.022, 0.052);
const HARBOR_CONTACT: DVec3 = DVec3::new(0.006, 0.026, 0.026);
const TOE_COLOR: DVec3 = DVec3::new(0.11, 0.2, 0.15);
const TOE_CLARITY: f64 = 1.1;
const TOE_FOOT: f64 = 0.25;
const TOE_SHELF: f64 = 0.3;
const TOE_SHOW: f64 = 0.5;
const HARBOR_F0: f64 = 0.07;
const HARBOR_CHANNEL: f64 = 34.0;

/// Harbor Havoc's sun, toward it (theme.rs), and its light on the water's diffuse
/// term (`water.sun_color`, the sun's colour times its intensity over π).
fn sun() -> DVec3 {
    DVec3::new(-50.0, 30.0, 38.0).normalize()
}
fn sun_color() -> DVec3 {
    hex_linear(0xffcf9c) * (3.9 / std::f64::consts::PI)
}
/// The sky the water mirrors under the gameplay camera, which looks 52 degrees down:
/// the harbor's zenith blue nearly unmixed with its horizon (`sky_gradient` 52 degrees
/// up, times `sky_intensity`).
pub fn mirrored_sky() -> DVec3 {
    let toward_horizon = (1.0 - 52f64.to_radians().sin()).powf(3.2);
    (hex_linear(0x2e68c0).lerp(hex_linear(0xe2dcd4), toward_horizon)) * 1.15
}
/// The gameplay camera's view of the water: the cosine between the eye and the
/// surface's normal (52 degrees down), and the metres a pixel spans there.
const VIEW_COSINE: f64 = 0.788;
const PIXEL: f64 = 0.04;

/// The original's lighting of an upward face under the harbor's sun and fill
/// (standard.wgsl: sun and hemisphere fill over π), per unit albedo.
pub fn light_up() -> DVec3 {
    let sun_light = sun_color() * sun().y;
    let fill = hex_linear(0xa0b2cc) * (1.85 / std::f64::consts::PI);
    sun_light + fill
}

fn hex_linear(hex: u32) -> DVec3 {
    DVec3::new(
        srgb_to_linear(((hex >> 16) & 255) as f64 / 255.0),
        srgb_to_linear(((hex >> 8) & 255) as f64 / 255.0),
        srgb_to_linear((hex & 255) as f64 / 255.0),
    )
}

fn smoothstep(edge0: f64, edge1: f64, x: f64) -> f64 {
    let t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

fn mix(a: f64, b: f64, t: f64) -> f64 {
    a + (b - a) * t
}

fn rounded_box_distance(p: DVec2, centre: DVec2, half: DVec2, radius: f64) -> f64 {
    let q = (p - centre).abs() - half + radius;
    q.max(DVec2::ZERO).length() + q.x.max(q.y).min(0.0) - radius
}

/// `water_hash` and `water_noise`.
fn water_hash(p: DVec2) -> f64 {
    let fract = |v: f64| v - v.floor();
    let mut q = DVec2::new(fract(p.x * 0.1031), fract(p.y * 0.1030));
    let d = q.dot(DVec2::new(q.y, q.x) + 33.33);
    q += d;
    fract((q.x + q.y) * q.x)
}

pub fn water_noise(p: DVec2) -> f64 {
    let i = p.floor();
    let f = p - i;
    let u = f * f * (DVec2::splat(3.0) - 2.0 * f);
    let a = water_hash(i);
    let b = water_hash(i + DVec2::new(1.0, 0.0));
    let c = water_hash(i + DVec2::new(0.0, 1.0));
    let d = water_hash(i + DVec2::new(1.0, 1.0));
    mix(mix(a, b, u.x), mix(c, d, u.x), u.y)
}

/// `hull_distance`.
fn hull_distance(p: DVec2, i: usize) -> f64 {
    let [x, z, hx, hz] = HULLS[i];
    let along_x = hx > hz;
    let q = p - DVec2::new(x, z);
    let (along, across) = if along_x { (q.x, q.y) } else { (q.y, q.x) };
    let (reach, breadth) = if along_x { (hx, hz) } else { (hz, hx) };
    let u = along * HULL_BOWS[i] / reach;
    let bow = if u > 0.86 {
        mix(0.69, 0.0, (u - 0.86) / 0.14)
    } else {
        mix(1.0, 0.69, (u - 0.66) / 0.2)
    };
    let taper = if u > 0.66 {
        bow
    } else if u < -0.89 {
        mix(1.0, 0.69, (-u - 0.89) / 0.11)
    } else {
        1.0
    };
    rounded_box_distance(
        DVec2::new(along, across),
        DVec2::ZERO,
        DVec2::new(reach, breadth * taper.clamp(0.0, 1.0)),
        HULL_ROUNDING,
    )
}

/// `harbor_shore`: metres to the nearest quay face, hull or pier, how much churn that
/// face throws up, and 1 where it stands on a rubble toe (a quay or pier).
fn shore(p: DVec2) -> (f64, f64, f64) {
    let mut out = (p.x.abs().max(p.y.abs()) - BASIN_HALF, 0.55, 1.0);
    for (i, &[x, z, hx, hz]) in HULLS.iter().enumerate() {
        let along = if hx > hz { p.x - x } else { p.y - z };
        let reach = hx.max(hz);
        let d = hull_distance(p, i);
        if d < out.0 {
            out = (
                d,
                0.06 + 0.84 * smoothstep(0.55, 1.0, along.abs() / reach),
                0.0,
            );
        }
    }
    for [x, z, hx, hz] in PIERS {
        let d = rounded_box_distance(p, DVec2::new(x, z), DVec2::new(hx, hz), PIER_ROUNDING);
        if d < out.0 {
            out = (d, 0.7, 1.0);
        }
    }
    out
}

/// The ripple tile's channels and the noise the foam reads, drawn at scattered
/// places and times: the foam's mean over the moving water is its mean over these.
struct Draw {
    breakup: f64,
    lace: f64,
    gust: f64,
    slaps: f64,
    phase: f64,
}

const DRAWS: usize = 128;

fn draws() -> &'static [Draw] {
    static DRAWN: std::sync::OnceLock<Vec<Draw>> = std::sync::OnceLock::new();
    DRAWN.get_or_init(|| {
        let path = std::path::PathBuf::from(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../../public/textures/water/normals.webp"
        ));
        let tile = image::open(&path)
            .expect("the water's ripple tile")
            .to_rgba8();
        let (w, h) = (tile.width(), tile.height());
        // A fixed stream (an LCG), so the export is reproducible.
        let mut state: u64 = 0x2545_f491_4f6c_dd1d;
        let mut next = || {
            state = state
                .wrapping_mul(6_364_136_223_846_793_005)
                .wrapping_add(1_442_695_040_888_963_407);
            (state >> 11) as f64 / (1u64 << 53) as f64
        };
        let mut texel = |channel: usize| {
            let x = (next() * w as f64) as u32 % w;
            let y = (next() * h as f64) as u32 % h;
            tile.get_pixel(x, y).0[channel] as f64 / 255.0
        };
        (0..DRAWS)
            .map(|_| {
                let breakup = texel(0);
                let lace = texel(1);
                let gust = smoothstep(0.38, 0.62, texel(0) * 0.6 + texel(1) * 0.4);
                let slaps_noise = water_noise(DVec2::new(texel(0) * 97.0, texel(1) * 89.0));
                let slaps = smoothstep(0.45, 0.8, slaps_noise + lace * 0.25 - 0.1);
                Draw {
                    breakup,
                    lace,
                    gust,
                    slaps,
                    phase: texel(2) * std::f64::consts::TAU,
                }
            })
            .collect()
    })
}

/// The water's still colour and its mean foam at `p` (scene-linear, before the
/// tone curve), for the gameplay camera; without the tide bands unless `banded`.
fn water_at(p: DVec2, banded: bool) -> (DVec3, f64) {
    let (shore, churn, toe_face) = shore(p);
    let draws = draws();
    // `fs_water`'s body: silt, basin and channel by distance from the faces.
    let mut body = HARBOR_BASIN
        .lerp(HARBOR_SHALLOW, toe_face)
        .lerp(HARBOR_BASIN, smoothstep(0.5, 10.0, shore));
    body = body.lerp(HARBOR_DEEP, smoothstep(10.0, HARBOR_CHANNEL, shore));
    // The tide bands at the clock's start (they drift a metre in minutes), held at
    // their mean so the calibrated basin keeps its colour.
    if banded {
        let tide = water_noise(p / 47.0) * 0.6 + water_noise(p / 19.0) * 0.4;
        body *= mix(0.72, 1.06, smoothstep(0.2, 0.8, tide)) / TIDE_MEAN;
    }
    // The rubble toe at the faces' feet (its blocks at their mean).
    let toe_depth = TOE_FOOT + shore.max(0.0) * TOE_SHELF;
    let toe = toe_face * (-toe_depth / TOE_CLARITY).exp2();
    body = body.lerp(TOE_COLOR * 0.95, toe * TOE_SHOW);
    // The lee of every face, its edge wandering with the swell.
    let lee = draws
        .iter()
        .map(|d| 1.0 - smoothstep(0.0, mix(6.0, 3.2, toe_face) + d.breakup * 1.6, shore))
        .sum::<f64>()
        / DRAWS as f64;
    body = body.lerp(HARBOR_CONTACT, lee * mix(0.85, 0.7, toe_face));
    let diffuse = sun().y * sun_color() * 0.5;
    let scatter = body * (DVec3::splat(0.8) + diffuse * 0.35) + CREST_COLOR * CREST_MEAN;
    let reflectance = HARBOR_F0 + (1.0 - HARBOR_F0) * (1.0 - VIEW_COSINE).powi(5);
    let albedo = scatter.lerp(mirrored_sky(), reflectance);

    // The foam's terms (`fs_water`), each at its mean over the draws.
    let footprint = PIXEL;
    let detail = 1.0 - smoothstep(0.08, 0.35, footprint);
    let mut foam = 0.0;
    for d in draws {
        let line_reach = mix(
            0.12 + d.breakup * 0.3,
            0.3 + d.breakup * 0.55 + d.lace * 0.25,
            toe_face,
        ) + footprint * 1.4;
        let line = (1.0 - smoothstep(0.04, line_reach, shore))
            * mix(0.5, 1.0, churn)
            * mix(
                d.slaps,
                1.0,
                mix(churn * churn, 0.35 + 0.65 * churn, toe_face),
            )
            * mix(
                1.0,
                smoothstep(0.25, 0.55, d.lace + d.breakup * 0.5),
                toe_face * 0.6,
            );
        let skirt_lace = smoothstep(
            0.42,
            0.72,
            d.lace * 0.55 + d.breakup * 0.45 + d.gust * 0.2 + d.slaps * 0.15,
        );
        let skirt = toe_face
            * (1.0 - smoothstep(0.3, 2.2 + d.breakup * 2.0 + churn * 1.5, shore))
            * skirt_lace;
        let collar_lace = mix(
            smoothstep(0.42, 0.7, d.breakup + d.gust * 0.25),
            smoothstep(0.3, 0.55, d.breakup + d.lace * 0.45 - churn * 0.15),
            detail,
        );
        let collar =
            (1.0 - smoothstep(0.1, 0.3 + churn * (0.4 + d.breakup * 0.8), shore)) * collar_lace;
        let ring = (shore * 2.1 + d.phase + d.breakup * 2.5).sin() * 0.5 + 0.5;
        let wash = smoothstep(0.6, 0.92, ring)
            * (1.0 - smoothstep(0.2, 1.0 + churn * 3.0, shore))
            * smoothstep(0.4, 0.64, d.lace)
            * detail;
        let flecks = smoothstep(0.72, 0.82, d.lace * d.breakup * 1.6)
            * (1.0 - smoothstep(1.5, 6.0 + churn * 6.0, shore))
            * detail;
        foam += (line * 0.85 + collar * 0.75 + skirt * 0.42 + wash * 0.5 + flecks * 0.35)
            .clamp(0.0, 1.0);
    }
    (albedo, foam / DRAWS as f64)
}

/// The tide bands' mean factor, and the swell crests' mean lift
/// (`clamp(noise.y * 0.9 + 0.15) × max(dot(-sun.xz, normal.xz) × 4 + 0.4, 0) × 0.35`
/// over a gently rippled surface).
const TIDE_MEAN: f64 = 0.89;
const CREST_MEAN: f64 = 0.03;

/// The open basin the port's calibration measured: the channel between the west
/// quay and the warehouse quay, about 18 m from the nearest face (a pier) and clear of
/// the moored hull.
const CALIBRATED_WATER: DVec2 = DVec2::new(-83.0, 60.0);

/// The port's water at `p`: the original's still colour in proportion to the
/// calibrated `water` at the open basin, then its mean foam as a lit white.
fn port_color(p: DVec2, water: DVec3) -> DVec3 {
    let (albedo, foam) = water_at(p, true);
    // The tide bands at their mean there.
    let (reference, _) = water_at(CALIBRATED_WATER, false);
    let body = albedo * water / reference.max(DVec3::splat(1e-4));
    let lit_foam = FOAM_COLOR * (0.7 + 0.3 * sun().y) / light_up();
    body.lerp(lit_foam.min(DVec3::ONE), foam * 0.92)
}

/// Metres between the grid's lines: near a face, in the open basin, and the shore
/// distances (metres off each quay and pier face) the grid is cut along, where the
/// foam and the lee change fastest.
const NEAR_CELL: f64 = 2.0;
const OPEN_CELL: f64 = 5.0;
const NEAR_REACH: f64 = 12.0;
const FACE_CUTS: [f64; 9] = [0.0, 0.25, 0.55, 0.9, 1.4, 2.2, 3.2, 4.6, 6.5];

/// The lines across `[min, max]` along one axis: a regular grid of `cell` plus the
/// cuts off the faces that run across this axis (at `faces`, each with the side the
/// water lies on).
fn lines(min: f64, max: f64, cell: f64, faces: &[(f64, f64)]) -> Vec<f64> {
    let mut out = vec![min, max];
    let steps = ((max - min) / cell).round().max(1.0) as usize;
    for k in 1..steps {
        out.push(min + (max - min) * k as f64 / steps as f64);
    }
    for &(face, side) in faces {
        for cut in FACE_CUTS {
            let at = face + side * cut;
            if at > min + 1e-6 && at < max - 1e-6 {
                out.push(at);
            }
        }
    }
    out.sort_by(f64::total_cmp);
    out.dedup_by(|a, b| (*a - *b).abs() < 0.05);
    out
}

/// Faces across one axis: where each stands, and the side the water lies on.
type Faces = Vec<(f64, f64)>;

/// The quay and pier faces running across x (at an x, the water on `side`) and
/// across z.
fn faces() -> (Faces, Faces) {
    let mut along_x = vec![(-BASIN_HALF, -1.0), (BASIN_HALF, 1.0)];
    let mut along_z = along_x.clone();
    for [x, z, hx, hz] in PIERS {
        along_x.extend([(x - hx, -1.0), (x + hx, 1.0)]);
        along_z.extend([(z - hz, -1.0), (z + hz, 1.0)]);
    }
    (along_x, along_z)
}

/// Bakes the harbor's water: its flat rectangles (pairs of triangles sharing a
/// bounding box) laid out again as a grid at `height`, each corner in the water's
/// colour there; `water` is the port's calibrated open-basin colour.
pub fn bake(positions: &[DVec3], indices: &[u32], water: DVec3, out: &mut Baked) {
    let mut rectangles: Vec<[f64; 4]> = Vec::new();
    let mut height = 0.0;
    for tri in indices.as_chunks::<3>().0 {
        let corners = [0, 1, 2].map(|k| positions[tri[k] as usize]);
        height = corners[0].y;
        let lo = corners[0].min(corners[1]).min(corners[2]);
        let hi = corners[0].max(corners[1]).max(corners[2]);
        let rect = [lo.x, lo.z, hi.x, hi.z].map(|v| (v * 1000.0).round() / 1000.0);
        if !rectangles.contains(&rect) {
            rectangles.push(rect);
        }
    }
    let (across_x, across_z) = faces();
    for [x0, z0, x1, z1] in rectangles {
        // Near a face the fine grid; the open sea's broad quads keep their size.
        let nearest = [
            DVec2::new(x0, z0),
            DVec2::new(x1, z0),
            DVec2::new(x0, z1),
            DVec2::new(x1, z1),
            DVec2::new((x0 + x1) / 2.0, (z0 + z1) / 2.0),
        ]
        .iter()
        .map(|&c| shore(c).0)
        .fold(f64::INFINITY, f64::min);
        let span = (x1 - x0).max(z1 - z0);
        let cell = if span > 100.0 {
            span
        } else if nearest - span < NEAR_REACH {
            NEAR_CELL
        } else {
            OPEN_CELL
        };
        let xs = lines(x0, x1, cell, if cell < span { &across_x } else { &[] });
        let zs = lines(z0, z1, cell, if cell < span { &across_z } else { &[] });
        let row = xs.len();
        let start = out.positions.len() as u32;
        for &z in &zs {
            for &x in &xs {
                out.positions.push(DVec3::new(x, height, z));
                out.normals.push(DVec3::Y);
                out.colors
                    .push(crate::grade::hues(port_color(DVec2::new(x, z), water)));
                out.uvs.push(DVec2::ZERO);
            }
        }
        for j in 0..zs.len() - 1 {
            for i in 0..row - 1 {
                let a = start + (j * row + i) as u32;
                let b = a + 1;
                let c = a + row as u32;
                let d = c + 1;
                // Facing up: (c - a) × (b - a) is +y.
                out.indices.extend([a, c, b, b, c, d]);
                out.textures.extend([0, 0]);
            }
        }
    }
}

/// The least mean foam a grid cell's corner needs for the foam band to keep the cell.
const FOAM_MIN: f64 = 0.02;
/// Metres the foam band floats over the water's mirror height: above the terrain
/// water's waves (`WaterPlan`: the harbor's are 0.1 studs), still flush from overhead.
pub const FOAM_LIFT: f64 = 0.12;

/// The harbor's foam alone, for the port's terrain water (`bake::TERRAIN_WATER`): the
/// same grid as [`bake`], kept only where some corner foams, `FOAM_LIFT` above the
/// water, each corner the original's lit foam white at the opacity the original mixes
/// it in with (`fs_water`: `mix(albedo, lit_foam, foam * 0.92)`), so the band blends
/// over Roblox's water as the original's foam over its own. Its triangles are
/// see-through (`native::SEE_THROUGH`).
pub fn bake_foam(positions: &[DVec3], indices: &[u32], out: &mut Baked) {
    let lit_foam =
        crate::grade::hues((FOAM_COLOR * (0.7 + 0.3 * sun().y) / light_up()).min(DVec3::ONE));
    let mut rectangles: Vec<[f64; 4]> = Vec::new();
    let mut height = 0.0;
    for tri in indices.as_chunks::<3>().0 {
        let corners = [0, 1, 2].map(|k| positions[tri[k] as usize]);
        height = corners[0].y;
        let lo = corners[0].min(corners[1]).min(corners[2]);
        let hi = corners[0].max(corners[1]).max(corners[2]);
        let rect = [lo.x, lo.z, hi.x, hi.z].map(|v| (v * 1000.0).round() / 1000.0);
        if !rectangles.contains(&rect) {
            rectangles.push(rect);
        }
    }
    let (across_x, across_z) = faces();
    for [x0, z0, x1, z1] in rectangles {
        let span = (x1 - x0).max(z1 - z0);
        let nearest = [
            DVec2::new(x0, z0),
            DVec2::new(x1, z0),
            DVec2::new(x0, z1),
            DVec2::new(x1, z1),
            DVec2::new((x0 + x1) / 2.0, (z0 + z1) / 2.0),
        ]
        .iter()
        .map(|&c| shore(c).0)
        .fold(f64::INFINITY, f64::min);
        // The open sea's broad quads and tiles far from every face never foam.
        if span > 100.0 || nearest - span >= NEAR_REACH {
            continue;
        }
        let xs = lines(x0, x1, NEAR_CELL, &across_x);
        let zs = lines(z0, z1, NEAR_CELL, &across_z);
        let foam: Vec<Vec<f64>> = zs
            .iter()
            .map(|&z| {
                xs.iter()
                    .map(|&x| water_at(DVec2::new(x, z), false).1)
                    .collect()
            })
            .collect();
        for j in 0..zs.len() - 1 {
            for i in 0..xs.len() - 1 {
                let corners = [(i, j), (i, j + 1), (i + 1, j), (i + 1, j + 1)];
                if corners.iter().all(|&(a, b)| foam[b][a] < FOAM_MIN) {
                    continue;
                }
                let start = out.positions.len() as u32;
                for (a, b) in corners {
                    out.push_alpha((foam[b][a] * 0.92).clamp(0.0, 1.0));
                    out.positions
                        .push(DVec3::new(xs[a], height + FOAM_LIFT, zs[b]));
                    out.normals.push(DVec3::Y);
                    out.colors.push(lit_foam);
                    out.uvs.push(DVec2::ZERO);
                }
                // Facing up, as `bake` winds its grid.
                let (a, c, b, d) = (start, start + 1, start + 2, start + 3);
                out.indices.extend([a, c, b, b, c, d]);
                out.textures
                    .extend([crate::native::SEE_THROUGH, crate::native::SEE_THROUGH]);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Foam slaps white along the quay and fades into the open basin, which keeps the
    /// calibrated colour; the lee of the wall is darker than the open water.
    #[test]
    fn the_quay_foams_and_the_basin_keeps_its_colour() {
        let water = hex_linear(0x325e7e);
        let open = port_color(CALIBRATED_WATER, water);
        assert!(
            (open - water).length() < water.length() * 0.15,
            "{open} vs {water}"
        );
        let at_wall = port_color(DVec2::new(-BASIN_HALF - 0.05, 60.0), water);
        assert!(at_wall.x > open.x * 4.0, "white at the wall: {at_wall}");
        let (_, foam_far) = water_at(DVec2::new(-BASIN_HALF - 8.0, 60.0), false);
        assert!(foam_far < 0.02, "no foam 8 m out ({foam_far})");
        // Beside the long hull's flank (no rubble toe there), and 15 m out.
        let (lee, _) = water_at(DVec2::new(-7.0, -88.5), false);
        let (basin, _) = water_at(DVec2::new(-7.0, -102.0), false);
        assert!(lee.y < basin.y * 0.8, "the lee is darker: {lee} vs {basin}");
    }

    /// The grid is cut along the foam's reach off the quay.
    #[test]
    fn the_grid_is_cut_at_the_faces() {
        let xs = lines(-80.0, -60.0, NEAR_CELL, &faces().0);
        assert!(xs.iter().any(|&x| (x + 62.25).abs() < 1e-9));
        assert!(xs.windows(2).all(|w| w[1] > w[0]));
    }

    /// Over terrain water only the foam stays: a see-through band hugging the faces,
    /// opaque nowhere, lifted off the mirror height.
    #[test]
    fn the_foam_band_hugs_the_faces() {
        // A 20 m tile off the west quay (x -80..-60 holds its face at -62).
        let positions = [
            DVec3::new(-80.0, -2.2, 40.0),
            DVec3::new(-60.0, -2.2, 40.0),
            DVec3::new(-60.0, -2.2, 60.0),
            DVec3::new(-80.0, -2.2, 60.0),
        ];
        let mut out = Baked::default();
        bake_foam(&positions, &[0, 1, 2, 0, 2, 3], &mut out);
        assert!(out.triangle_count() > 0);
        assert!(
            out.textures
                .iter()
                .all(|&t| t == crate::native::SEE_THROUGH)
        );
        for (i, p) in out.positions.iter().enumerate() {
            assert!((p.y - (-2.2 + FOAM_LIFT)).abs() < 1e-9);
            assert!(out.alpha(i) < 0.95);
            assert!(
                shore(DVec2::new(p.x, p.z)).0 < NEAR_REACH,
                "{p} far from a face"
            );
        }
        assert!(
            (0..out.positions.len()).any(|i| out.alpha(i) > 0.3),
            "the line is white"
        );
    }
}
