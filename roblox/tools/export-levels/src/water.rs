//! The original's water bodies as regions for the Roblox port's terrain water
//! (`src/server/TerrainWater.luau`), printed as `src/shared/WaterData.luau`.
//!
//! The original draws the village creek and the harbor basin with its water pass
//! (`water.wgsl`, `WaterSettings`); the port fills the same regions with Roblox
//! terrain water, which waves, reflects and refracts on its own, instead of baking a
//! flat-coloured surface into the scenery meshes. The regions come from the water
//! nodes the scenery builds (`water_surface`: `village-creek`, `harbor-water`), so
//! they follow any change to the original's geometry:
//!
//! - the creek's ribbon (`stream_geometry`) is pairs of edge vertices along its
//!   centreline; each pair gives a centre and a half width;
//! - the harbor's surface is quads (tiles near the port, four broad ones beyond);
//!   they are merged into as few rectangles as cover the same area.
//!
//! Positions stay in the original's metres; the port converts them with `Config.M`.

use std::fmt::Write;

use glam::{DMat4, DVec3};
use sloppy_core::models::build_scenery;
use sloppy_core::scene::Node;
use sloppy_core::sim::maps::MapTheme;

fn number(value: f64) -> String {
    let rounded = (value * 1000.0).round() / 1000.0;
    let text = format!("{rounded:?}");
    text.strip_suffix(".0").map(str::to_string).unwrap_or(text)
}

/// The world positions of `node`'s mesh vertices and its triangle indices.
fn world_mesh(node: &Node, parent: DMat4) -> (Vec<DVec3>, Vec<u32>) {
    let world = node.world_matrix(parent);
    let drawable = node
        .drawable
        .as_ref()
        .expect("a water node draws its surface");
    let mesh = &drawable.mesh;
    let positions = mesh
        .positions
        .iter()
        .map(|p| world.transform_point3(DVec3::new(p[0] as f64, p[1] as f64, p[2] as f64)))
        .collect();
    let indices = mesh
        .indices
        .clone()
        .unwrap_or_else(|| (0..mesh.positions.len() as u32).collect());
    (positions, indices)
}

/// One sample along the creek: its centre on the plan (metres) and half its width.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct CreekSample {
    pub x: f64,
    pub z: f64,
    pub half_width: f64,
}

/// The creek's surface height and its samples, from the ribbon's vertex pairs.
pub fn creek(scenery: &Node) -> (f64, Vec<CreekSample>) {
    let (node, parent) = scenery
        .find_with_parent_world("village-creek", DMat4::IDENTITY)
        .expect("the village scenery has its creek");
    let (positions, _) = world_mesh(node, parent);
    let height = positions[0].y;
    let samples = positions
        .as_chunks::<2>()
        .0
        .iter()
        .map(|pair| {
            let centre = (pair[0] + pair[1]) / 2.0;
            CreekSample {
                x: centre.x,
                z: centre.z,
                half_width: (pair[1] - pair[0]).length() / 2.0,
            }
        })
        .collect();
    (height, samples)
}

/// An axis-aligned rectangle on the plan: min x, min z, max x, max z (metres).
pub type Rect = [f64; 4];

/// Merges rectangles that share a whole edge until none do, so a tiled surface
/// becomes the few rectangles that cover it.
fn merge(mut rects: Vec<Rect>) -> Vec<Rect> {
    let close = |a: f64, b: f64| (a - b).abs() < 1e-6;
    loop {
        let mut merged = false;
        'search: for i in 0..rects.len() {
            for j in 0..rects.len() {
                if i == j {
                    continue;
                }
                let (a, b) = (rects[i], rects[j]);
                // b directly east of a, same z span; or directly south, same x span.
                let east = close(a[2], b[0]) && close(a[1], b[1]) && close(a[3], b[3]);
                let south = close(a[3], b[1]) && close(a[0], b[0]) && close(a[2], b[2]);
                if east || south {
                    rects[i] = [
                        a[0].min(b[0]),
                        a[1].min(b[1]),
                        a[2].max(b[2]),
                        a[3].max(b[3]),
                    ];
                    rects.swap_remove(j);
                    merged = true;
                    break 'search;
                }
            }
        }
        if !merged {
            return rects;
        }
    }
}

/// The harbor water's height and the rectangles its quads cover.
pub fn harbor(scenery: &Node) -> (f64, Vec<Rect>) {
    let (node, parent) = scenery
        .find_with_parent_world("harbor-water", DMat4::IDENTITY)
        .expect("the harbor scenery has its water");
    let (positions, indices) = world_mesh(node, parent);
    let height = positions[0].y;
    // `harbor_water_mesh` writes each quad as two triangles over four vertices.
    let rects = indices
        .as_chunks::<6>()
        .0
        .iter()
        .map(|quad| {
            let mut rect = [
                f64::INFINITY,
                f64::INFINITY,
                f64::NEG_INFINITY,
                f64::NEG_INFINITY,
            ];
            for &i in quad {
                let p = positions[i as usize];
                rect = [
                    rect[0].min(p.x),
                    rect[1].min(p.z),
                    rect[2].max(p.x),
                    rect[3].max(p.z),
                ];
            }
            rect
        })
        .collect();
    (height, merge(rects))
}

/// `src/shared/WaterData.luau`.
pub fn module() -> String {
    let mut out = String::from(
        "--!strict\n\
         -- GENERATED by roblox/tools/export-levels (`--water`) from crates/core: do not edit by hand.\n\
         -- The original's water bodies (`water_surface`: the village creek, the harbor basin) as\n\
         -- regions the port fills with terrain water (`TerrainWater`), in metres: the surface\n\
         -- height, the creek's centreline samples with half its width, and the rectangles\n\
         -- (min x, min z, max x, max z) the harbor's surface covers.\n\n\
         return {\n",
    );
    let village = build_scenery(MapTheme::Village);
    let (height, samples) = creek(village.root());
    writeln!(
        out,
        "\tVillage = {{\n\t\theight = {},\n\t\tcreek = {{",
        number(height)
    )
    .unwrap();
    for s in &samples {
        writeln!(
            out,
            "\t\t\t{{ {}, {}, {} }},",
            number(s.x),
            number(s.z),
            number(s.half_width)
        )
        .unwrap();
    }
    out.push_str("\t\t},\n\t},\n");
    let harbor_scenery = build_scenery(MapTheme::Harbor);
    let (height, rects) = harbor(harbor_scenery.root());
    writeln!(
        out,
        "\tHarbor = {{\n\t\theight = {},\n\t\trects = {{",
        number(height)
    )
    .unwrap();
    for r in &rects {
        writeln!(
            out,
            "\t\t\t{{ {}, {}, {}, {} }},",
            number(r[0]),
            number(r[1]),
            number(r[2]),
            number(r[3])
        )
        .unwrap();
    }
    out.push_str("\t\t},\n\t},\n}\n");
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The creek's ribbon is 6.5 m either side of its centreline, give or take its
    /// 0.55 m wobble, at the creek's mirror height, and runs outside the arena.
    #[test]
    fn the_creek_keeps_its_width_and_height() {
        let village = build_scenery(MapTheme::Village);
        let (height, samples) = creek(village.root());
        assert!((height - -2.65).abs() < 1e-9);
        assert_eq!(samples.len(), 161);
        for s in &samples {
            assert!((5.9..=7.1).contains(&s.half_width), "{s:?}");
            assert!(s.x.abs().max(s.z.abs()) > 60.0, "{s:?} inside the arena");
        }
    }

    /// The merged rectangles cover the harbor's quads exactly: the same area, no
    /// overlap, and none of them inside the square left open under the apron.
    #[test]
    fn the_harbor_rectangles_cover_its_quads() {
        let harbor_scenery = build_scenery(MapTheme::Harbor);
        let (height, rects) = harbor(harbor_scenery.root());
        assert!((height - -2.2).abs() < 1e-9);
        let area: f64 = rects.iter().map(|r| (r[2] - r[0]) * (r[3] - r[1])).sum();
        assert!(
            (area - (640.0 * 640.0 - 120.0 * 120.0)).abs() < 1e-6,
            "{area}"
        );
        for (i, a) in rects.iter().enumerate() {
            for b in &rects[i + 1..] {
                let overlap = (a[2].min(b[2]) - a[0].max(b[0])).max(0.0)
                    * (a[3].min(b[3]) - a[1].max(b[1])).max(0.0);
                assert!(overlap < 1e-9, "{a:?} overlaps {b:?}");
            }
            let in_hole = a[0] >= -60.0 && a[2] <= 60.0 && a[1] >= -60.0 && a[3] <= 60.0;
            assert!(!in_hole, "{a:?} lies under the apron");
        }
        assert!(rects.len() <= 12, "{} rectangles", rects.len());
    }
}
