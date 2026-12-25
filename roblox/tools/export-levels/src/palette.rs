//! Few colours for the ground images. Their grain is noise, which a PNG packs only by
//! having few values to tell apart: a palette of their own takes a third of the bytes
//! that three free channels do, at the same resolution, and the grain hides its steps.

/// Colours a map's ground images share.
pub const GROUND_COLORS: usize = 96;

/// One colour of an image (its [`axes`]) and its say in the palette.
type Shown = ([f32; 3], f32);

/// How much more a step of hue counts than one of lightness, which the grain hides, and
/// how a colour's say grows with the texels that show it: a stain's few keep a colour of
/// their own beside a lawn's many.
const HUE: f32 = 1.9;
const SAY: f32 = 0.5;

/// `texel` as lightness and two hue axes.
fn axes(texel: [u8; 3]) -> [f32; 3] {
    let [r, g, b] = texel.map(f32::from);
    let y = 0.3 * r + 0.59 * g + 0.11 * b;
    [y, (r - y) * HUE, (b - y) * HUE * 0.7]
}

/// The texel at `axes`.
fn texel([y, red, blue]: [f32; 3]) -> [u8; 3] {
    let (r, b) = (y + red / HUE, y + blue / (HUE * 0.7));
    let g = (y - 0.3 * r - 0.11 * b) / 0.59;
    [r, g, b].map(|v| v.round().clamp(0.0, 255.0) as u8)
}

/// The `colors` that the images' texels lie nearest to: split along the widest spread first,
/// then moved to the middles of the texels each one holds.
fn colors_of(images: &[&mut Vec<u8>], colors: usize) -> Vec<[f32; 3]> {
    let mut count = std::collections::BTreeMap::new();
    for texel in images.iter().flat_map(|rgb| rgb.as_chunks::<3>().0) {
        *count.entry(*texel).or_insert(0u32) += 1;
    }
    let shown: Vec<Shown> = count
        .into_iter()
        .map(|(texel, count)| (axes(texel), (count as f32).powf(SAY)))
        .collect();
    let mut boxes = vec![shown.clone()];
    // The channel a box spreads widest over, and its texels' summed square distance there.
    let spread = |held: &[Shown]| -> (usize, f32) {
        let weight: f32 = held.iter().map(|s| s.1).sum();
        (0..3)
            .map(|c| {
                let mean = held.iter().map(|s| s.0[c] * s.1).sum::<f32>() / weight;
                let off = held.iter().map(|s| (s.0[c] - mean).powi(2) * s.1);
                (c, off.sum::<f32>())
            })
            .max_by(|a, b| a.1.total_cmp(&b.1))
            .expect("three channels")
    };
    while boxes.len() < colors {
        let widest = (0..boxes.len())
            .filter(|&b| boxes[b].len() > 1)
            .map(|b| (b, spread(&boxes[b])))
            .max_by(|a, b| a.1.1.total_cmp(&b.1.1));
        let Some((at, (channel, _))) = widest else {
            break;
        };
        let mut held = boxes.swap_remove(at);
        held.sort_by(|a, b| a.0[channel].total_cmp(&b.0[channel]));
        let half = held.iter().map(|s| s.1).sum::<f32>() / 2.0;
        let mut below = 0.0;
        let cut = held.iter().position(|s| {
            below += s.1;
            below >= half
        });
        let rest = held.split_off(cut.unwrap_or(0).clamp(1, held.len() - 1));
        boxes.extend([held, rest]);
    }
    let middle = |held: &[Shown]| -> [f32; 3] {
        let weight: f32 = held.iter().map(|s| s.1).sum();
        std::array::from_fn(|c| held.iter().map(|s| s.0[c] * s.1).sum::<f32>() / weight)
    };
    let mut middles: Vec<[f32; 3]> = boxes.iter().map(|held| middle(held)).collect();
    for _ in 0..12 {
        let mut held = vec![Vec::new(); middles.len()];
        for color in &shown {
            held[nearest(color.0, &middles)].push(*color);
        }
        for (at, held) in middles.iter_mut().zip(&held) {
            if !held.is_empty() {
                *at = middle(held);
            }
        }
    }
    middles
}

fn nearest(color: [f32; 3], among: &[[f32; 3]]) -> usize {
    let apart = |other: &[f32; 3]| -> f32 { (0..3).map(|c| (color[c] - other[c]).powi(2)).sum() };
    (0..among.len())
        .min_by(|&a, &b| apart(&among[a]).total_cmp(&apart(&among[b])))
        .expect("a palette")
}

/// Moves every texel of the RGB `images` to the nearest of `colors` colours that they
/// share, so images laid side by side keep one look over their seams.
pub fn limit(images: &mut [&mut Vec<u8>], colors: usize) {
    let palette = colors_of(images, colors);
    let mut known = std::collections::HashMap::new();
    for shown in images.iter_mut().flat_map(|rgb| rgb.as_chunks_mut::<3>().0) {
        *shown = *known
            .entry(*shown)
            .or_insert_with(|| texel(palette[nearest(axes(*shown), &palette)]));
    }
}

/// `rgb` as an indexed PNG, or nothing if it shows more colours than one can hold.
pub fn png(rgb: &[u8], width: usize, height: usize) -> Option<Vec<u8>> {
    let mut palette: Vec<[u8; 3]> = Vec::new();
    let mut at = std::collections::HashMap::new();
    let mut indices = Vec::with_capacity(rgb.len() / 3);
    for texel in rgb.as_chunks::<3>().0 {
        let index = *at.entry(*texel).or_insert_with(|| {
            palette.push(*texel);
            palette.len() - 1
        });
        indices.push(u8::try_from(index).ok()?);
    }
    let mut file = Vec::new();
    let mut encoder = png::Encoder::new(&mut file, width as u32, height as u32);
    encoder.set_color(png::ColorType::Indexed);
    encoder.set_depth(png::BitDepth::Eight);
    encoder.set_palette(palette.concat());
    encoder.set_compression(png::Compression::High);
    encoder.set_filter(png::Filter::NoFilter);
    let mut writer = encoder.write_header().expect("a png's header");
    writer.write_image_data(&indices).expect("a png's pixels");
    writer.finish().expect("a png's end");
    Some(file)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Grainy lawn with a small rust stain, the stain in one image alone.
    fn ground(stained: bool) -> Vec<u8> {
        (0..64 * 64)
            .flat_map(|i: usize| {
                let grain = (i * 2_654_435_761 >> 7) as u8 % 40;
                if stained && i % 64 < 6 && i / 64 < 6 {
                    [150 + grain / 4, 80 + grain / 4, 40]
                } else {
                    [70 + grain, 120 + grain, 60 + grain]
                }
            })
            .collect()
    }

    #[test]
    fn images_share_a_few_colors_and_a_small_stain_keeps_its_own() {
        let (mut stained, mut clean) = (ground(true), ground(false));
        limit(&mut [&mut stained, &mut clean], 12);
        let shown: std::collections::HashSet<[u8; 3]> = [&stained, &clean]
            .into_iter()
            .flat_map(|rgb| rgb.as_chunks::<3>().0)
            .copied()
            .collect();
        assert!(shown.len() <= 12);
        let [r, g, _] = stained.as_chunks::<3>().0[0];
        assert!(r > g + 40, "the rust turned green");
        let lawn = |rgb: &[u8]| rgb[rgb.len() / 2..].to_vec();
        assert_eq!(lawn(&stained), lawn(&clean));
    }

    #[test]
    fn an_indexed_png_reads_back() {
        let mut rgb = ground(true);
        limit(&mut [&mut rgb], 200);
        let file = png(&rgb, 64, 64).expect("few enough colours");
        assert_eq!(
            image::load_from_memory(&file).unwrap().to_rgb8().into_raw(),
            rgb
        );
        let many: Vec<u8> = (0..300u32)
            .flat_map(|i| [i as u8, (i >> 8) as u8, 0])
            .collect();
        assert!(png(&many, 300, 1).is_none());
    }
}
