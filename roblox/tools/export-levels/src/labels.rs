//! The painted lettering on Harbor Havoc's apron (`harbor_scenery::paint_label`: the
//! lane titles, the loading square's and the bays' marks). The original draws every
//! label from one sheet the browser writes with canvas text, a row per label, which the
//! port cannot load: the bake would leave them out. The port lays each as text on a flat
//! part instead (`MapVisuals.placeScenery`), its canvas row stretched over the label's
//! plane as the sheet's is. Each label's text and paint come from the sheet's drawing
//! steps (`canvas_texture`), its row from its UVs, and its place, size and turn from its
//! plane in the world.

use std::fmt::Write as _;

use glam::{DMat4, DVec2, DVec3};
use sloppy_core::models::effects_scenery::{CanvasOp, HARBOR_LABEL_TEXTURE, canvas_texture};
use sloppy_core::scene::{Node, TextureSource};

/// One label: its text and paint (`#rrggbb`), the centre of its plane (metres), its
/// width along the reading direction and depth toward the text's top, and its turn
/// about +Y from reading along +X with its top toward -Z (radians).
#[derive(Debug)]
pub struct Label {
    pub text: &'static str,
    pub color: &'static str,
    pub centre: DVec3,
    pub width: f64,
    pub depth: f64,
    pub yaw: f64,
    /// The canvas's text: its em size and widest run (pixels of a sheet row), the row's
    /// size and its font's CSS weight.
    pub font_px: f64,
    pub max_width: f64,
}

/// The sheet row size the labels' canvas text is laid out in, pixels.
pub const ROW_PIXELS: DVec2 = DVec2::new(1024.0, 256.0);

/// Takes the labels out of `root` (so the bake leaves their planes out) and returns
/// them in the order they were drawn.
pub fn take(root: &mut Node) -> Vec<Label> {
    let Some(sheet) = canvas_texture(HARBOR_LABEL_TEXTURE) else {
        return Vec::new();
    };
    let rows: Vec<_> = sheet
        .ops
        .iter()
        .filter_map(|op| match op {
            CanvasOp::FillText {
                text,
                color,
                font,
                max_width,
                ..
            } => Some((
                *text,
                *color,
                font_px(font),
                max_width.unwrap_or(ROW_PIXELS.x),
            )),
            _ => None,
        })
        .collect();
    let mut labels = Vec::new();
    walk(root, DMat4::IDENTITY, &rows, &mut labels);
    labels
}

/// The pixel size in a CSS font shorthand ("900 140px sans-serif").
fn font_px(font: &str) -> f64 {
    font.split_whitespace()
        .find_map(|word| word.strip_suffix("px")?.parse().ok())
        .expect("a font with a pixel size")
}

type Row = (&'static str, &'static str, f64, f64);

/// Corners of a label's plane in the batched mesh: its two triangles, unindexed.
const PLANE_CORNERS: usize = 6;

fn walk(node: &mut Node, parent: DMat4, rows: &[Row], out: &mut Vec<Label>) {
    let world = node.world_matrix(parent);
    let is_label = node.drawable.as_ref().is_some_and(|d| {
        matches!(d.material.map.as_ref().map(|m| &m.source),
            Some(TextureSource::Generated(key)) if *key == HARBOR_LABEL_TEXTURE)
    });
    if is_label {
        let drawable = node.drawable.take().unwrap();
        let mesh = &drawable.mesh;
        let at = |i: usize| world.transform_point3(sloppy_core::geometry::widen(mesh.positions[i]));
        let uv = |i: usize| DVec2::new(mesh.uvs[i][0] as f64, mesh.uvs[i][1] as f64);
        // The batch keeps each label's plane in turn, as its two triangles' corners.
        assert!(
            mesh.indices.is_none() && mesh.positions.len().is_multiple_of(PLANE_CORNERS),
            "label planes are two unindexed triangles each"
        );
        for quad in (0..mesh.positions.len()).step_by(PLANE_CORNERS) {
            let corners: Vec<usize> = (quad..quad + PLANE_CORNERS).collect();
            let (u_low, u_high, v_low, v_high) = corners.iter().fold(
                (
                    f64::INFINITY,
                    f64::NEG_INFINITY,
                    f64::INFINITY,
                    f64::NEG_INFINITY,
                ),
                |(a, b, c, d), &i| {
                    let t = uv(i);
                    (a.min(t.x), b.max(t.x), c.min(t.y), d.max(t.y))
                },
            );
            let corner = |u: f64, v: f64| {
                *corners
                    .iter()
                    .find(|&&i| uv(i).x == u && uv(i).y == v)
                    .expect("a plane's corner")
            };
            let origin = at(corner(u_low, v_low));
            // The sheet's rows run down from its top, uploaded at v = 1, and the text's
            // top is up the row.
            let right = at(corner(u_high, v_low)) - origin;
            let up = at(corner(u_low, v_high)) - origin;
            let row = rows.len() - 1 - (v_low * rows.len() as f64).round() as usize;
            let (text, color, font_px, max_width) = rows[row];
            out.push(Label {
                text,
                color,
                centre: origin + (right + up) / 2.0,
                width: right.length(),
                depth: up.length(),
                yaw: (-right.z).atan2(right.x),
                font_px,
                max_width,
            });
        }
    }
    for child in &mut node.children {
        walk(child, world, rows, out);
    }
}

fn number(value: f64) -> String {
    let text = format!("{:.3}", value);
    let text = text.trim_end_matches('0').trim_end_matches('.');
    if text == "-0" {
        "0".to_string()
    } else {
        text.to_string()
    }
}

/// The labels as the scenery module's `labels` table (`MeshData.Label`).
pub fn luau(labels: &[Label]) -> String {
    let mut out = String::from("{\n");
    for label in labels {
        writeln!(
            out,
            "\t\t{{ text = \"{}\", color = 0x{}, center = {{ {}, {}, {} }}, width = {}, depth = {}, yaw = {}, fontPx = {}, maxWidth = {} }},",
            label.text,
            label.color.trim_start_matches('#'),
            number(label.centre.x),
            number(label.centre.y),
            number(label.centre.z),
            number(label.width),
            number(label.depth),
            number(label.yaw),
            number(label.font_px),
            number(label.max_width),
        )
        .unwrap();
    }
    out.push_str("\t}");
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use sloppy_core::models::build_scenery;
    use sloppy_core::sim::maps::MapTheme;

    /// The harbor's lane titles, the loading square's mark and the bays' marks come out
    /// flat on the apron, reading along +X, the size the original paints them.
    #[test]
    fn the_harbor_labels_lie_on_the_apron() {
        let mut root = build_scenery(MapTheme::Harbor).root().clone();
        let labels = take(&mut root);
        assert_eq!(labels.len(), 2 + 1 + 8, "{labels:?}");
        let title = labels.iter().find(|l| l.text == "HARBOR HAVOC").unwrap();
        assert!(
            (title.centre - DVec3::new(-27.25, 0.035, -45.0)).length() < 0.05,
            "{title:?}"
        );
        assert!((title.width - 24.0).abs() < 1e-3 && (title.depth - 3.6).abs() < 1e-3);
        assert!(title.yaw.abs() < 1e-6 && title.font_px == 140.0);
        assert_eq!(labels.iter().filter(|l| l.text == "B2").count(), 4);
        // Taken out: a second look finds none.
        assert!(take(&mut root).is_empty());
    }
}
