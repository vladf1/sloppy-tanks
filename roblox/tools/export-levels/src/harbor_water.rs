//! The harbor's water as the gameplay camera sees it: the original's still layers
//! (`water.wgsl` `harbor_water`) in vertex colours, and its foam as a band of lace.
//!
//! The water body runs from the silty green against the quays through the basin's teal
//! to the dredged channel's blue, pales over the rubble toe at a quay's foot, darkens in
//! the lee of every face and lies in broad tide bands. The bake lays the water's flat
//! tiles out again as a grid fine enough for those layers (cut along the quays' and
//! piers' faces) and colours each corner. The foam slapping along the walls and round
//! the hulls' ends is a second, see-through grid over it, each corner as opaque as the
//! foam there lies thick, drawn through the lace tile (`water_tiles::lace`). The waves
//! are a tile the water draws through (`water_tiles::swell`); the wind's whitecaps
//! and the tugs' wakes stay out.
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
const CREST_COLOR: DVec3 = DVec3::new(0.05, 0.14, 0.12);
const HARBOR_SHALLOW: DVec3 = DVec3::new(0.034, 0.085, 0.064);
const HARBOR_BASIN: DVec3 = DVec3::new(0.012, 0.05, 0.062);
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
/// surface's normal (52 degrees down).
const VIEW_COSINE: f64 = 0.788;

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

/// The water's still colour at `p` (scene-linear, before the tone curve), for the
/// gameplay camera; without the tide bands unless `banded`.
fn water_at(p: DVec2, banded: bool) -> DVec3 {
    let (shore, _, toe_face) = shore(p);
    let off = shore.max(0.0);
    // `harbor_water`'s body: the basin's teal, the channel's blue, silt by the walls.
    let mut body = HARBOR_BASIN.lerp(HARBOR_DEEP, smoothstep(8.0, HARBOR_CHANNEL, off));
    let silt = toe_face * (1.0 - smoothstep(0.5, 11.0, off));
    body = body.lerp(HARBOR_SHALLOW, silt * 0.85);
    // The bands the tide mixes silt into, held at their mean so the calibrated basin
    // keeps its colour.
    if banded {
        let tide = water_noise(p / 47.0) * 0.6 + water_noise(p / 19.0) * 0.4;
        body *= mix(0.75, 1.15, smoothstep(0.2, 0.8, tide)) / TIDE_MEAN;
    }
    // The rubble toe at the faces' feet.
    let toe = toe_face * (-(TOE_FOOT + off * TOE_SHELF) / TOE_CLARITY).exp2();
    body = body.lerp(TOE_COLOR * 0.9, toe * TOE_SHOW);
    // The lee of every face.
    let lee = 1.0 - smoothstep(0.0, 1.0, off / mix(6.5, 3.4, toe_face));
    body = body.lerp(HARBOR_CONTACT, lee * 0.75);
    let scatter = body * (0.82 + 0.3 * sun().y) + CREST_COLOR * CREST_MEAN;
    let reflectance = HARBOR_F0 + (1.0 - HARBOR_F0) * (1.0 - VIEW_COSINE).powi(5);
    let color = scatter.lerp(mirrored_sky(), reflectance);
    // The dark wet line right at a wall or a hull.
    color * mix(0.3, 1.0, smoothstep(0.0, 0.45, off))
}

/// How thick the foam lies at `p`, 0..1, between the swell's surges (`harbor_water`:
/// `slap` and `drift` along the walls, `lap` along the hulls, `ends` round them).
fn foam_at(p: DVec2) -> f64 {
    let (shore, churn, toe_face) = shore(p);
    let off = shore.max(0.0);
    let slap = (1.0 - smoothstep(0.1, 2.0, off)) * 0.75;
    let drift = (1.0 - smoothstep(1.0, 5.0, off)) * 0.12;
    let lap = (1.0 - smoothstep(0.05, 0.9, off)) * 0.45;
    let ends = smoothstep(0.35, 0.8, churn) * (1.0 - smoothstep(0.3, 4.5, off));
    // Slaps and lulls along a wall, metres long.
    let lull = mix(0.45, 1.0, smoothstep(0.3, 0.7, water_noise(p / 3.7)));
    mix(lap.max(ends * 0.55), slap.max(drift) * lull, toe_face)
}

/// The tide bands' mean factor, and the swell crests' mean lift.
const TIDE_MEAN: f64 = 0.95;
const CREST_MEAN: f64 = 0.03;

/// The open basin the port's calibration measured: the channel between the west
/// quay and the warehouse quay, about 18 m from the nearest face (a pier) and clear of
/// the moored hull.
const CALIBRATED_WATER: DVec2 = DVec2::new(-83.0, 60.0);

/// The port's water at `p`: the original's still colour in proportion to the
/// calibrated `water` at the open basin.
fn port_color(p: DVec2, water: DVec3) -> DVec3 {
    let reference = water_at(CALIBRATED_WATER, false);
    water_at(p, true) * water / reference.max(DVec3::splat(1e-4))
}

/// Metres between the grid's lines: near a face, in the open basin, and the shore
/// distances (metres off each quay and pier face) the grid is cut along, where the
/// foam and the lee change fastest.
const NEAR_CELL: f64 = 4.0;
const OPEN_CELL: f64 = 16.0;
const NEAR_REACH: f64 = 12.0;
const FACE_CUTS: [f64; 6] = [0.0, 0.3, 0.8, 1.6, 3.0, 6.0];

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
pub fn bake(positions: &[DVec3], indices: &[u32], water: DVec3, swell: u16, out: &mut Baked) {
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
                let at = DVec2::new(x, z);
                out.colors.push(under_swell(
                    crate::grade::hues(port_color(at, water)),
                    swell,
                ));
                out.uvs.push(swell_uv(at, swell));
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
                out.textures.extend([swell, swell]);
            }
        }
    }
}

/// A water vertex's colour and image coordinates where the water draws through image
/// `swell` (`water_tiles::swell`; 0 none): the tile's mean light divided out, and the plan
/// turned off the quays' axes so its rows of waves do not run along them.
pub fn under_swell(color: DVec3, swell: u16) -> DVec3 {
    if swell == 0 {
        return color;
    }
    (color / crate::water_tiles::SWELL_MEAN).min(DVec3::ONE)
}
pub fn swell_uv(at: DVec2, swell: u16) -> DVec2 {
    if swell == 0 {
        return DVec2::ZERO;
    }
    DVec2::from_angle(0.42).rotate(at) / crate::water_tiles::SWELL_TILE
}

/// The least foam a grid cell's corner needs for the foam band to keep the cell.
const FOAM_MIN: f64 = 0.14;
/// Metres the foam band floats over the water, still flush from overhead.
pub const FOAM_LIFT: f64 = 0.12;
/// Metres the foam's lace tile spans (`water.wgsl`: the web and its fray, 8.3 and 3.4).
pub const LACE_TILE: f64 = 7.0;

/// The harbor's foam over [`bake`]'s water: the same grid, kept only where some corner
/// foams, `FOAM_LIFT` above the water, each corner the original's lit foam white as
/// opaque as the foam lies thick there. Its triangles are see-through
/// (`native::SEE_THROUGH`) and drawn through the lace tile, which `MeshData` gives them.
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
            .map(|&z| xs.iter().map(|&x| foam_at(DVec2::new(x, z))).collect())
            .collect();
        for j in 0..zs.len() - 1 {
            for i in 0..xs.len() - 1 {
                let corners = [(i, j), (i, j + 1), (i + 1, j), (i + 1, j + 1)];
                if corners.iter().all(|&(a, b)| foam[b][a] < FOAM_MIN) {
                    continue;
                }
                let start = out.positions.len() as u32;
                for (a, b) in corners {
                    out.push_alpha(((foam[b][a] - FOAM_MIN) / (1.0 - FOAM_MIN)).clamp(0.0, 1.0));
                    out.positions
                        .push(DVec3::new(xs[a], height + FOAM_LIFT, zs[b]));
                    out.normals.push(DVec3::Y);
                    out.colors.push(lit_foam);
                    out.uvs.push(DVec2::new(xs[a], zs[b]) / LACE_TILE);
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

    /// The basin keeps the calibrated colour, silt greens the water by the quay and
    /// every face darkens the water at its foot.
    #[test]
    fn the_basin_keeps_its_colour_and_the_quays_their_silt() {
        let water = hex_linear(0x325e7e);
        let open = port_color(CALIBRATED_WATER, water);
        assert!(
            (open - water).length() < water.length() * 0.3,
            "{open} vs {water}"
        );
        let silty = port_color(DVec2::new(-BASIN_HALF - 5.0, 60.0), water);
        assert!(
            silty.y / silty.z > open.y / open.z * 1.1,
            "{silty} vs {open}"
        );
        let foot = port_color(DVec2::new(-BASIN_HALF - 0.05, 60.0), water);
        assert!(foot.y < silty.y * 0.6, "the wall's foot is dark: {foot}");
    }

    /// Foam slaps along a quay and laps at a hull's ends, and leaves the basin clear.
    #[test]
    fn the_quay_foams() {
        let along = |off: f64| {
            (0..40)
                .map(|k| foam_at(DVec2::new(-BASIN_HALF - off, -60.0 + k as f64 * 0.2)))
                .sum::<f64>()
                / 40.0
        };
        assert!(along(0.2) > 0.3, "{}", along(0.2));
        assert!(along(8.5) < 0.02, "{}", along(8.5));
    }

    /// The grid is cut along the foam's reach off the quay.
    #[test]
    fn the_grid_is_cut_at_the_faces() {
        let xs = lines(-80.0, -60.0, NEAR_CELL, &faces().0);
        assert!(xs.iter().any(|&x| (x + 62.3).abs() < 1e-9));
        assert!(xs.windows(2).all(|w| w[1] > w[0]));
    }

    /// The foam is a see-through band hugging the faces, lifted off the water.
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
            assert!(out.alpha(i) <= 1.0);
            assert!(
                shore(DVec2::new(p.x, p.z)).0 < NEAR_REACH,
                "{p} far from a face"
            );
        }
        assert!(
            (0..out.positions.len()).any(|i| out.alpha(i) > 0.3),
            "the wall foams"
        );
    }
}
