//! Battle Setup's tank pictures: the original's own renders (`public/previews/tanks.webp`,
//! scripts/generate-previews.mjs), cut as crates/desktop's `Art::tank` cuts them. That
//! sheet is 1920 × 800, past the 1024 pixels Roblox draws an uploaded image at, so each
//! team's three windows (560 × 300, at their half-pixel origins in their 640 × 400
//! cells) are stacked into an atlas of their own, Scout, Balanced, Heavy from the top,
//! and the same with every window flipped for a picture that faces right (`Art::tank`
//! swaps the window's u for that).

use crate::bake::Image;

/// A picture's window, and its origin in each kind's cell (`Art::tank`).
const WINDOW: (usize, usize) = (560, 300);
const CELL: (f64, f64) = (640.0, 400.0);
const ORIGINS: [(f64, f64); 3] = [(64.0, 38.0), (75.5, 31.0), (46.5, 32.5)];
/// The sheet's rows, by team.
const TEAMS: [&str; 2] = ["blue", "red"];

/// The sheet's pixel at `(x, y)` (continuous, pixel centres at halves), bilinear.
fn sample(sheet: &image::RgbaImage, x: f64, y: f64) -> [f64; 4] {
    let (x, y) = (x - 0.5, y - 0.5);
    let (x0, y0) = (x.floor(), y.floor());
    let (fx, fy) = (x - x0, y - y0);
    let texel = |dx: f64, dy: f64| {
        let px = ((x0 + dx) as i64).clamp(0, sheet.width() as i64 - 1) as u32;
        let py = ((y0 + dy) as i64).clamp(0, sheet.height() as i64 - 1) as u32;
        sheet.get_pixel(px, py).0.map(f64::from)
    };
    let corners = [
        (texel(0.0, 0.0), (1.0 - fx) * (1.0 - fy)),
        (texel(1.0, 0.0), fx * (1.0 - fy)),
        (texel(0.0, 1.0), (1.0 - fx) * fy),
        (texel(1.0, 1.0), fx * fy),
    ];
    // Weighted by alpha, so the transparent texels round a tank add no dark fringe.
    let alpha: f64 = corners.iter().map(|(c, w)| c[3] * w).sum();
    let mut out = [0.0, 0.0, 0.0, alpha];
    for channel in 0..3 {
        out[channel] = if alpha > 0.0 {
            corners
                .iter()
                .map(|(c, w)| c[channel] * c[3] * w)
                .sum::<f64>()
                / alpha
        } else {
            corners.iter().map(|(c, w)| c[channel] * w).sum()
        };
    }
    out
}

/// The four atlases (`previews_tanks_<team>` and `..._mirrored`), named as the
/// exporter's other images are.
pub fn tank_previews() -> Vec<(String, Image)> {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../public/previews/tanks.webp"
    );
    let sheet = image::open(path)
        .unwrap_or_else(|error| panic!("{path}: {error}"))
        .to_rgba8();
    assert_eq!(
        (sheet.width(), sheet.height()),
        (1920, 800),
        "the tank sheet's layout"
    );
    let mut atlases = Vec::new();
    for (row, team) in TEAMS.iter().enumerate() {
        for mirrored in [false, true] {
            let (width, height) = (WINDOW.0, WINDOW.1 * ORIGINS.len());
            let mut pixels = Vec::with_capacity(width * height * 4);
            for (column, origin) in ORIGINS.iter().enumerate() {
                for y in 0..WINDOW.1 {
                    for x in 0..WINDOW.0 {
                        let from = if mirrored { WINDOW.0 - 1 - x } else { x };
                        let texel = sample(
                            &sheet,
                            column as f64 * CELL.0 + origin.0 + from as f64 + 0.5,
                            row as f64 * CELL.1 + origin.1 + y as f64 + 0.5,
                        );
                        pixels.extend(texel.map(|v| v.round().clamp(0.0, 255.0) as u8));
                    }
                }
            }
            let suffix = if mirrored { "_mirrored" } else { "" };
            atlases.push((
                format!("previews_tanks_{team}{suffix}"),
                Image {
                    width,
                    height,
                    channels: 4,
                    pixels,
                },
            ));
        }
    }
    atlases
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_window_holds_a_tank_with_a_clear_margin() {
        for (name, image) in tank_previews() {
            assert_eq!((image.width, image.height), (560, 900), "{name}");
            for kind in 0..3 {
                let alpha =
                    |x: usize, y: usize| image.pixels[((kind * 300 + y) * image.width + x) * 4 + 3];
                assert!(alpha(280, 150) > 200, "{name} {kind}'s middle");
                assert!(alpha(1, 1) < 8, "{name} {kind}'s corner");
                // A clear corner alone missed the Heavy's cropped muzzle.
                // Allow the translucent ground shadow along the edges.
                for y in 0..WINDOW.1 {
                    assert!(
                        alpha(0, y) < 245 && alpha(WINDOW.0 - 1, y) < 245,
                        "{name} {kind} clipped at y={y}"
                    );
                }
            }
        }
    }
}
