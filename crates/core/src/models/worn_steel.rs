//! Painted steel members that have stood outdoors for years: plated in panels whose
//! paint has faded unevenly, dark at the welded seams between them, chipped to primer
//! and bare metal along the arrises, with rust running down from the seams and the top
//! edges. All of it is vertex color over the shared steel tile, so a worn member draws
//! with the plain [`steel_box`]es beside it.

use glam::DVec3;

use super::batching::vertex_material;
use super::harbor_surfaces::steel_box;
use crate::geometry::Mesh;
use crate::geometry::math::hex_to_linear;
use crate::scene::Node;
use crate::sim::math::Random;

/// World metres per repeat of the steel tile, as [`steel_box`] maps it.
const TILE: f64 = 4.0;
/// Half the width of a seam's dark line, metres, and the share of the light it keeps.
const SEAM: f64 = 0.05;
const SEAM_SHADE: f64 = 0.4;
/// The band along an arris over which its wear fades into sound paint: a share of the
/// face's width, within metres.
const EDGE_SHARE: f64 = 0.12;
const EDGE_BAND: (f64, f64) = (0.03, 0.12);
/// Faces narrower than this (m) take no band of their own.
const BANDED: f64 = 0.3;
/// Faces at least this wide (m) have a line of points down their middle too.
const BROAD: f64 = 1.2;
/// The share of an arris's points that are chipped, and how far through.
const CHIPPED: f64 = 0.55;
const CHIP: (f64, f64) = (0.35, 0.9);
/// What shows through a chip: rust, or bare steel.
const RUST: u32 = 0x6b3a1f;
const BARE: u32 = 0x8f8b82;
/// The share of the points under a seam or a top edge that rust runs from, and how
/// strongly; it fades down the face to these shares at its middle and foot.
const RUNS: f64 = 0.45;
const RUN: (f64, f64) = (0.35, 0.85);
const RUN_FADE: [f64; 2] = [0.45, 0.08];
/// How unevenly the panels' paint faded, and the mottle within one.
const PANEL_TONE: (f64, f64) = (0.8, 1.08);
const MOTTLE: (f64, f64) = (0.93, 1.06);
/// Light a face turned up or down has lost or gained: bleached above, sooty beneath.
const BLEACHED: f64 = 1.1;
const SOOTY: f64 = 0.68;

/// A worn steel box standing upright, plated in panels about `panel` metres long.
pub(super) fn worn_box(w: f64, h: f64, d: f64, color: u32, panel: f64, seed: u32) -> Node {
    worn(DVec3::new(w, h, d), DVec3::NEG_Y, color, panel, seed)
}

fn worn(size: DVec3, down: DVec3, color: u32, panel: f64, seed: u32) -> Node {
    let mut node = steel_box(size.x, size.y, size.z, color);
    if let Some(drawable) = &mut node.drawable {
        drawable.mesh = worn_mesh(size, down, hex_to_linear(color), panel, seed).into();
        drawable.material = vertex_material(&drawable.material);
    }
    node
}

/// What a line of a face's grid lies on.
#[derive(Clone, Copy, PartialEq)]
enum Line {
    /// The face's outline.
    End,
    /// The middle of a seam, and beside one (`true` on its far side).
    Seam,
    Beside(bool),
    /// Within a panel.
    Within,
}

/// The grid lines along a face `length` long, plated in panels about `panel` long.
fn lines_along(length: f64, panel: f64, rng: &mut Random) -> Vec<(f64, Line)> {
    let panels = (length / panel).round().max(1.0) as usize;
    let step = length / panels as f64;
    let mut lines = vec![(-length / 2.0, Line::End)];
    for k in 0..panels {
        let start = -length / 2.0 + step * k as f64;
        if k > 0 {
            lines.extend([
                (start - SEAM, Line::Beside(false)),
                (start, Line::Seam),
                (start + SEAM, Line::Beside(true)),
            ]);
        }
    }
    if panels == 1 {
        lines.push((length * rng.range(-0.15, 0.15), Line::Within));
    }
    lines.push((length / 2.0, Line::End));
    lines
}

/// The grid lines across a face `width` wide.
fn lines_across(width: f64, rng: &mut Random) -> Vec<(f64, Line)> {
    let half = width / 2.0;
    let mut lines = vec![(-half, Line::End)];
    if width >= BANDED {
        // Broad faces also carry a run or two down their middle.
        let middle = width >= BROAD;
        let band = (width * EDGE_SHARE).clamp(EDGE_BAND.0, EDGE_BAND.1);
        let share = rng.range(0.35, 0.65);
        lines.extend([(-half + band, Line::Within), (half - band, Line::Within)]);
        if middle {
            lines.insert(2, (-half + width * share, Line::Within));
        }
    }
    lines.push((half, Line::End));
    lines
}

fn mix(a: [f64; 3], b: [f64; 3], t: f64) -> [f64; 3] {
    std::array::from_fn(|k| a[k] + (b[k] - a[k]) * t)
}

/// The mesh of a worn box of `size` (its middle at the origin) in `paint` (linear), water
/// running down it along `down`.
pub(super) fn worn_mesh(size: DVec3, down: DVec3, paint: [f64; 3], panel: f64, seed: u32) -> Mesh {
    let mut rng = Random::new(f64::from(seed % 100_003) + 0.37);
    let size = size.to_array();
    let down = down.to_array();
    let long = (0..3).fold(0, |best, k| if size[k] > size[best] { k } else { best });
    let mut mesh = Mesh {
        indices: Some(Vec::new()),
        ..Mesh::default()
    };
    for axis in 0..3 {
        let along = if long == axis { (axis + 1) % 3 } else { long };
        let across = 3 - axis - along;
        for sign in [-1.0, 1.0] {
            let facing = -sign * down[axis];
            // Nobody sees the wear on an underside.
            let (rows, columns) = if facing < -0.7 {
                let ends =
                    |length: f64| vec![(-length / 2.0, Line::End), (length / 2.0, Line::End)];
                (ends(size[along]), ends(size[across]))
            } else {
                (
                    lines_along(size[along], panel, &mut rng),
                    lines_across(size[across], &mut rng),
                )
            };
            let shade = if facing > 0.5 {
                BLEACHED
            } else if facing < -0.5 {
                SOOTY
            } else {
                1.0
            };
            // Which way water runs down this face, along it or across it.
            let (fall_along, fall_across) = (down[along], down[across]);
            let runs_along = fall_along.abs() >= fall_across.abs();
            let steep = fall_along.abs().max(fall_across.abs()) > 0.5;
            let base = mesh.positions.len() as u32;
            // One rust run per column for members it runs along, per row for the others.
            let mut sources = vec![0.0; columns.len()];
            let mut tone = rng.range(PANEL_TONE.0, PANEL_TONE.1);
            let order: Vec<usize> = if fall_along >= 0.0 {
                (0..rows.len()).collect()
            } else {
                (0..rows.len()).rev().collect()
            };
            // Colors are worked out from the top down, then laid out in grid order.
            let mut colors = vec![[0.0f32; 3]; rows.len() * columns.len()];
            for row in order {
                let line = rows[row].1;
                if line == Line::Seam {
                    tone = rng.range(PANEL_TONE.0, PANEL_TONE.1);
                }
                let below_seam = line == Line::Beside(fall_along >= 0.0);
                if below_seam || (line == Line::End && sources.iter().all(|&s| s == 0.0)) {
                    for source in &mut sources {
                        *source = if rng.next() < RUNS {
                            rng.range(RUN.0, RUN.1)
                        } else {
                            0.0
                        };
                    }
                }
                let run = if rng.next() < RUNS {
                    rng.range(RUN.0, RUN.1)
                } else {
                    0.0
                };
                for (column, &(c, cross)) in columns.iter().enumerate() {
                    let mottle = rng.range(MOTTLE.0, MOTTLE.1);
                    let mut color = paint.map(|c| c * tone * shade * mottle);
                    let rust = if !steep {
                        0.0
                    } else if runs_along {
                        sources[column]
                            * match line {
                                Line::Within => RUN_FADE[0],
                                Line::Beside(far) if far != (fall_along >= 0.0) => RUN_FADE[1],
                                _ => 1.0,
                            }
                    } else {
                        // Down across the face: strong at its top edge, gone at its foot.
                        let fallen = 0.5 + fall_across.signum() * c / size[across];
                        run * (1.0 - fallen * (1.0 - RUN_FADE[1]))
                    };
                    color = mix(color, hex_to_linear(RUST), rust);
                    if cross == Line::End && size[across] >= BANDED && rng.next() < CHIPPED {
                        let under = if rng.next() < 0.5 { RUST } else { BARE };
                        color = mix(color, hex_to_linear(under), rng.range(CHIP.0, CHIP.1));
                    }
                    if line == Line::Seam {
                        color = color.map(|c| c * SEAM_SHADE);
                    }
                    colors[row * columns.len() + column] = color.map(|c| c as f32);
                }
            }
            for &(l, _) in &rows {
                for &(c, _) in &columns {
                    let mut p = [0.0; 3];
                    p[axis] = sign * size[axis] / 2.0;
                    p[along] = l;
                    p[across] = c;
                    let mut normal = [0.0f32; 3];
                    normal[axis] = sign as f32;
                    // As `steel_box` maps the tile, so members beside each other match.
                    let u = if axis == 0 { p[2] } else { p[0] };
                    let v = if axis == 1 { p[2] } else { p[1] };
                    mesh.positions.push(p.map(|v| v as f32));
                    mesh.normals.push(normal);
                    mesh.uvs.push([(u / TILE) as f32, (v / TILE) as f32]);
                }
            }
            mesh.colors.extend(colors);
            // Counter-clockwise seen from outside.
            let cyclic = (along + 1) % 3 == across;
            let flip = cyclic == (sign < 0.0);
            let indices = mesh.indices.as_mut().expect("indexed");
            let width = columns.len() as u32;
            for row in 0..rows.len() as u32 - 1 {
                for column in 0..width - 1 {
                    let a = base + row * width + column;
                    let (b, c, d) = (a + width, a + width + 1, a + 1);
                    if flip {
                        indices.extend([a, c, b, a, d, c]);
                    } else {
                        indices.extend([a, b, c, a, c, d]);
                    }
                }
            }
        }
    }
    mesh
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Every triangle faces the way its normal says, covers the plain box's surface and
    /// carries a color of its own.
    #[test]
    fn a_worn_member_is_a_closed_box() {
        for (size, down) in [
            (DVec3::new(0.9, 17.0, 0.9), DVec3::NEG_Y),
            (DVec3::new(9.0, 1.1, 0.6), DVec3::NEG_Y),
            (
                DVec3::new(0.2, 3.0, 7.0),
                DVec3::new(0.3, -0.4, 0.6).normalize(),
            ),
        ] {
            let mesh = worn_mesh(size, down, [0.5; 3], 3.5, 11);
            assert_eq!(mesh.colors.len(), mesh.positions.len());
            let mut area = 0.0;
            for triangle in mesh.indices.as_ref().unwrap().as_chunks::<3>().0 {
                let [a, b, c] =
                    triangle.map(|i| DVec3::from(mesh.positions[i as usize].map(f64::from)));
                let normal = DVec3::from(mesh.normals[triangle[0] as usize].map(f64::from));
                let cross = (b - a).cross(c - a);
                assert!(cross.dot(normal) > 0.0, "{size}: a triangle faces inward");
                area += cross.length() / 2.0;
            }
            let expected = 2.0 * (size.x * size.y + size.y * size.z + size.z * size.x);
            assert!(
                (area - expected).abs() < 1e-3 * expected,
                "{area} of {expected}"
            );
        }
    }
}
