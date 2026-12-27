//! The screens' artwork: the page's SVG icons (`HUD_ICONS` and `CAUSE_ICONS` in
//! `ui-markup.ts`, Battle Setup's logo, symbols and map art) rasterized once into egui
//! textures, and Battle Setup's tank renders (`previews/tanks.webp`). Shapes rather
//! than font glyphs, since the system's text faces lack most symbols.

use std::cell::RefCell;
use std::collections::HashMap;

use egui::{Color32, ColorImage, Pos2, Rect, TextureHandle, TextureOptions, pos2, vec2};
use sloppy_core::sim::{Team, VehicleKind};

use super::paint;
#[cfg(not(target_arch = "wasm32"))]
use crate::assets::Asset;

/// How a layer of an icon is painted.
#[derive(Clone, Copy)]
enum Paint {
    /// Filled with SVG's default nonzero rule.
    Fill,
    /// Filled with `fill-rule="evenodd"` (holes cut by inner rings).
    EvenOdd,
    /// Stroked this wide, with round joins and caps.
    Stroke(f32),
    /// Filled `offset` away and blurred, at `opacity`: a CSS shadow, whose `blur`
    /// radius is twice the Gaussian's deviation.
    Shadow {
        offset: [f32; 2],
        blur: f32,
        opacity: f32,
    },
}

/// One `<path>` of an icon, in its colour (white for icons the screens tint).
struct Layer {
    paint: Paint,
    color: u32,
    path: &'static str,
}

const fn fill(path: &'static str) -> Layer {
    Layer {
        paint: Paint::Fill,
        color: 0xffffff,
        path,
    }
}

const fn even_odd(path: &'static str) -> Layer {
    Layer {
        paint: Paint::EvenOdd,
        color: 0xffffff,
        path,
    }
}

const fn stroke(width: f32, path: &'static str) -> Layer {
    Layer {
        paint: Paint::Stroke(width),
        color: 0xffffff,
        path,
    }
}

const fn colored(color: u32, path: &'static str) -> Layer {
    Layer {
        paint: Paint::Fill,
        color,
        path,
    }
}

/// CSS `text-shadow: <offset> <blur> <color>` at `opacity` (the colour's alpha).
const fn shadow(
    offset: [f32; 2],
    blur: f32,
    color: u32,
    opacity: f32,
    path: &'static str,
) -> Layer {
    Layer {
        paint: Paint::Shadow {
            offset,
            blur,
            opacity,
        },
        color,
        path,
    }
}

/// CSS `transform: rotate(..) skewX(..)` about `centre`, in degrees and view units.
#[derive(Clone, Copy)]
struct Tilt {
    rotate: f32,
    skew_x: f32,
    centre: [f32; 2],
}

impl Tilt {
    /// The transform as a function of a point, its trigonometry worked out once.
    fn transform(self) -> impl Fn(Pos2) -> Pos2 {
        let [centre_x, centre_y] = self.centre;
        let skew = self.skew_x.to_radians().tan();
        let (sin, cos) = self.rotate.to_radians().sin_cos();
        move |point| {
            let y = point.y - centre_y;
            let x = point.x - centre_x + skew * y;
            pos2(centre_x + cos * x - sin * y, centre_y + sin * x + cos * y)
        }
    }
}

/// An icon: its name, SVG view box (x, y, width, height), texels per unit, the
/// transform its layers are drawn through, if any, and its layers.
struct Source {
    name: &'static str,
    view: [f32; 4],
    scale: f32,
    tilt: Option<Tilt>,
    layers: &'static [Layer],
}

/// Texels per unit of the 24-unit icons: crisp at twice their largest size in points.
const ICON_SCALE: f32 = 3.0;
const ICON_VIEW: [f32; 4] = [0.0, 0.0, 24.0, 24.0];

const fn icon(name: &'static str, layers: &'static [Layer]) -> Source {
    Source {
        name,
        view: ICON_VIEW,
        scale: ICON_SCALE,
        tilt: None,
        layers,
    }
}

/// A map card's landscape (`.map-row .choice-card` in `style.css`), right half only.
const MAP_ART_VIEW: [f32; 4] = [60.0, 0.0, 180.0, 80.0];

/// Battle Setup's logo, the page's `.setup-brand`: SLOPPY at 27 px over a gold TANKS
/// at 41 px on 0.82 lines, with their `text-shadow`s, tilted about the centre of its
/// layout box (CSS pixels: TANKS's width in Impact by the two lines). The view keeps
/// the room around the box for the tilt and the shadows that the page's capture had.
pub const LOGO_BOX: [f32; 2] = [104.36, 55.76];
const LOGO_MARGIN: f32 = 24.0;
const LOGO_VIEW: [f32; 4] = [-LOGO_MARGIN, -LOGO_MARGIN, 152.0, 104.0];

const SOURCES: &[Source] = &[
    // The ammunition and kill-feed weapons: every one points right, the way the feed
    // reads from killer to victim.
    icon(
        "standard",
        &[fill(
            "M5 9h8.6c3.2 0 6 1.4 7.9 3-1.9 1.6-4.7 3-7.9 3H5zM2 8.4h2v7.2H2z",
        )],
    ),
    icon(
        "spread",
        &[fill(
            "M4 10.6h7.3c2.3 0 4.2.6 5.6 1.4-1.4.8-3.3 1.4-5.6 1.4H4zM5.1 3.6l6.8 2.6c2.2.8 3.8 2 4.8 3.2-1.6.3-3.6.2-5.7-.6L4.2 6.2zM4.2 17.8l6.8-2.6c2.1-.8 4.1-.9 5.7-.6-1 1.2-2.6 2.4-4.8 3.2l-6.8 2.6z",
        )],
    ),
    icon(
        "rocket",
        &[fill(
            "M6 10h8l1.6-1.4h1.2c2.4 0 4.4 1.6 5.7 3.4-1.3 1.8-3.3 3.4-5.7 3.4h-1.2L14 14H6zM7 10 4 5h3.4L11 10zM7 14l-3 5h3.4L11 14zM1.5 11h3.5v2H1.5z",
        )],
    ),
    icon(
        "ricochet",
        &[fill(
            "M2.6 5.4 8.4 15l5.2-7.6 3.5 5.1 1.6-1.1.9 6.3-5.9-2.2 1.6-1.1-1.7-2.5-5.3 7.7L.7 6.6z",
        )],
    ),
    icon(
        "piercing",
        &[fill(
            "M2 10.8h13.2V7.4L22.5 12l-7.3 4.6v-3.4H2zM8.2 3h2.6v6.3H8.2zM8.2 14.7h2.6V21H8.2z",
        )],
    ),
    icon(
        "mine",
        &[fill(
            "M12 6.2a6.3 6.3 0 1 1 0 12.6 6.3 6.3 0 0 1 0-12.6zM10.9 2.4h2.2v3.2h-2.2zM10.9 19.4h2.2v3.2h-2.2zM2 11.4h3.2v2.2H2zM18.8 11.4H22v2.2h-3.2zM4.3 5.3l1.6-1.6 2.3 2.3-1.6 1.6zM15.8 17l1.6-1.6 2.3 2.3-1.6 1.6zM4.3 19.7 6.6 17.4l1.6 1.6-2.3 2.3zM15.8 8l2.3-2.3 1.6 1.6-2.3 2.3z",
        )],
    ),
    icon(
        "drum",
        &[even_odd(
            "M6 3h12l1 2.2v13.6L18 21H6l-1-2.2V5.2zM5 8h14v1.6H5zm0 6.4h14V16H5z",
        )],
    ),
    icon(
        "blast",
        &[fill(
            "m12 1.5 2.3 5.6 5.4-2.7-1.9 5.8 5.7 1.8-5.6 2.4 2.8 5.3-5.8-1.8-1.7 5.8-2.4-5.5-5.4 2.8 1.8-5.8L1.5 13l5.6-2.4-2.7-5.3 5.7 1.8z",
        )],
    ),
    // The corner toolbar.
    icon(
        "eye",
        &[
            stroke(
                2.0,
                "M2 12s3.6-6.2 10-6.2S22 12 22 12s-3.6 6.2-10 6.2S2 12 2 12z",
            ),
            fill("M15 12a3 3 0 1 1-6 0 3 3 0 1 1 6 0z"),
        ],
    ),
    icon(
        "expand",
        &[stroke(
            2.2,
            "M3.5 9V3.5H9M15 3.5h5.5V9M20.5 15v5.5H15M9 20.5H3.5V15",
        )],
    ),
    icon(
        "collapse",
        &[stroke(
            2.2,
            "M9 3.5V9H3.5M20.5 9H15V3.5M15 20.5V15h5.5M3.5 15H9v5.5",
        )],
    ),
    icon("pause", &[fill("M6.5 4h4v16h-4zM13.5 4h4v16h-4z")]),
    icon(
        "gear",
        &[
            stroke(
                1.8,
                "M10.23 4.61L10.8 1.87h2.4l.57 2.74 2.2.91 2.34-1.53 1.7 1.7-1.53 2.34.91 2.2 2.74.57v2.4l-2.74.57-.91 2.2 1.53 2.34-1.7 1.7-2.34-1.53-2.2.91-.57 2.74h-2.4l-.57-2.74-2.2-.91-2.34 1.53-1.7-1.7 1.53-2.34-.91-2.2-2.74-.57v-2.4l2.74-.57.91-2.2-1.53-2.34 1.7-1.7 2.34 1.53z",
            ),
            stroke(1.8, "M15.2 12a3.2 3.2 0 1 1-6.4 0 3.2 3.2 0 1 1 6.4 0z"),
        ],
    ),
    icon(
        "close",
        &[fill(
            "M6.4 5 12 10.6 17.6 5 19 6.4 13.4 12l5.6 5.6-1.4 1.4-5.6-5.6L6.4 19 5 17.6l5.6-5.6L5 6.4z",
        )],
    ),
    // Effects and the tank panel.
    icon(
        "target",
        &[stroke(
            2.2,
            "M12 4.5a7.5 7.5 0 1 1 0 15 7.5 7.5 0 0 1 0-15zM12 1v6M12 17v6M1 12h6M17 12h6",
        )],
    ),
    icon(
        "shield",
        &[fill(
            "M12 1.8 21 5v6.4c0 5.4-3.7 9.4-9 11-5.3-1.6-9-5.6-9-11V5z",
        )],
    ),
    icon(
        "hull",
        &[fill(
            "M9.2 2.5h5.6a1 1 0 0 1 1 1v5.7h5.7a1 1 0 0 1 1 1v5.6a1 1 0 0 1-1 1h-5.7v5.7a1 1 0 0 1-1 1H9.2a1 1 0 0 1-1-1v-5.7H2.5a1 1 0 0 1-1-1v-5.6a1 1 0 0 1 1-1h5.7V3.5a1 1 0 0 1 1-1z",
        )],
    ),
    icon(
        "rapid",
        &[fill(
            "M2.5 5h4.2l6 7-6 7H2.5l6-7zm8.5 0h4.2l6 7-6 7H11l6-7z",
        )],
    ),
    icon(
        "boost",
        &[fill("M14.2 1.5 4 13.6h6.4L8.8 22.5 20 9.8h-6.6z")],
    ),
    icon(
        "repair",
        &[fill(
            "M15.6 2.2a6 6 0 0 0-5.9 7.6L2.6 16.9a2.2 2.2 0 0 0 3.1 3.1l7.1-7.1a6 6 0 0 0 7.6-5.9l-3.4 3.4-3.1-.9-.9-3.1z",
        )],
    ),
    icon(
        "lock",
        &[even_odd(
            "M12 2.5a5 5 0 0 1 5 5V10h1.2c.9 0 1.6.7 1.6 1.6v8.3c0 .9-.7 1.6-1.6 1.6H5.8c-.9 0-1.6-.7-1.6-1.6v-8.3c0-.9.7-1.6 1.6-1.6H7V7.5a5 5 0 0 1 5-5zm0 2.6a2.4 2.4 0 0 0-2.4 2.4V10h4.8V7.5A2.4 2.4 0 0 0 12 5.1zm0 8.2a1.7 1.7 0 0 0-.9 3.1v2h1.8v-2a1.7 1.7 0 0 0-.9-3.1z",
        )],
    ),
    icon(
        "skull",
        &[even_odd(
            "M12 2c5 0 8.5 3.4 8.5 8.1 0 2.6-1.1 4.5-3 5.6V19a1.5 1.5 0 0 1-1.5 1.5h-1.2V18h-1.6v2.5h-2.4V18H9.2v2.5H8A1.5 1.5 0 0 1 6.5 19v-3.3c-1.9-1.1-3-3-3-5.6C3.5 5.4 7 2 12 2zM8.6 9.2a2 2 0 1 0 0 4 2 2 0 0 0 0-4zm6.8 0a2 2 0 1 0 0 4 2 2 0 0 0 0-4zM12 13.4l-1.3 2.3h2.6z",
        )],
    ),
    icon(
        "star",
        &[fill(
            "M12 2l2.9 6.9 7.1.6-5.4 4.7 1.7 7.3L12 17.6l-6.3 3.9 1.7-7.3L2 9.5l7.1-.6z",
        )],
    ),
    icon(
        "infinity",
        &[stroke(
            2.4,
            "M12 12c-2-2.7-3.6-4-5.5-4a4 4 0 0 0 0 8c1.9 0 3.5-1.3 5.5-4s3.6-4 5.5-4a4 4 0 0 1 0 8c-1.9 0-3.5-1.3-5.5-4z",
        )],
    ),
    // The dialogs' button marks (`ACTION_ICONS`).
    icon("resume", &[fill("M7 4.5v15l12.5-7.5z")]),
    icon(
        "sliders",
        &[fill(
            "M4 6.5h9.2a2.8 2.8 0 0 1 5.6 0H20v2h-1.2a2.8 2.8 0 0 1-5.6 0H4zm0 9h1.2a2.8 2.8 0 0 1 5.6 0H20v2h-9.2a2.8 2.8 0 0 1-5.6 0H4z",
        )],
    ),
    icon("end", &[fill("M5 3.5h2v17H5zM8.5 4h10l-2.5 4 2.5 4h-10z")]),
    icon(
        "again",
        &[fill(
            "M12 4.5a7.5 7.5 0 1 1-7.1 9.9l2.1-.7A5.3 5.3 0 1 0 8.4 8L11 10.5H4V3.5l2.9 2.9A7.5 7.5 0 0 1 12 4.5z",
        )],
    ),
    icon(
        "setup",
        &[fill("M4 4h7v7H4zm9 0h7v7h-7zM4 13h7v7H4zm9 0h7v7h-7z")],
    ),
    icon(
        "reset",
        &[stroke(2.0, "M4 12a8 8 0 1 0 2.4-5.7M4 4v4.5h4.5")],
    ),
    icon(
        "power",
        &[stroke(2.2, "M12 3v8M7.1 6.2a7.5 7.5 0 1 0 9.8 0")],
    ),
    // Battle Setup's symbols.
    // Safari's Share mark (a tray with an arrow out of it), for the Home Screen tip.
    icon(
        "share",
        &[stroke(
            1.8,
            "M8.5 9H7a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-8a2 2 0 0 0-2-2h-1.5M12 14.5V3M8.5 6.5 12 3l3.5 3.5",
        )],
    ),
    icon("team", &[stroke(2.0, "M6 21V4h11l-2.5 4 2.5 4H6")]),
    icon(
        "solo",
        &[stroke(
            2.0,
            "M19 12a7 7 0 1 1-14 0 7 7 0 1 1 14 0zM12 2v5M12 17v5M2 12h5M17 12h5",
        )],
    ),
    icon(
        "village",
        &[stroke(2.0, "M12 3 7 10h3l-4 6h12l-4-6h3zM12 16v5")],
    ),
    icon(
        "harbor",
        &[stroke(
            2.0,
            "M14 5a2 2 0 1 1-4 0 2 2 0 1 1 4 0zM12 7v14M8 11h8M5 14a7 7 0 0 0 14 0",
        )],
    ),
    icon("quarry", &[stroke(2.0, "M2 20 9 8l4 6 3-4 6 10z")]),
    icon(
        "stress",
        &[stroke(
            2.0,
            "M4 4h16v16H4zM4 9.3h16M4 14.7h16M9.3 4v16M14.7 4v16",
        )],
    ),
    icon(
        "yard",
        &[stroke(
            2.0,
            "M3 20h18M4 20v-6.5h7.5V20M12.5 20v-6.5H20V20M8.2 13.5V7h7.5v6.5",
        )],
    ),
    // A two-storey house with its garage door.
    icon(
        "neighborhood",
        &[stroke(
            2.0,
            "M3 11 12 4l9 7M5 9.5V20h14V9.5M8 20v-5h8v5M8 17h8M10 8.5h4v3h-4z",
        )],
    ),
    // The setup backdrop's two tanks on watch.
    Source {
        name: "backdrop-tank",
        view: [0.0, 0.0, 132.0, 52.0],
        scale: 3.0,
        tilt: None,
        layers: &[fill(
            "M6 36h108a8 8 0 0 1 0 16H6a8 8 0 0 1 0-16zM0 36l9-11h102l9 11zM34 25l6-13 37-2 9 6v9zM84 13h46v4H84z",
        )],
    },
    Source {
        name: "art-village",
        view: MAP_ART_VIEW,
        scale: 2.0,
        tilt: None,
        layers: &[
            colored(0x3c8a52, "M60 80c20-22 50-30 90-28s70 12 90 4v24z"),
            colored(0x2a6a40, "M100 80c25-14 60-18 90-12s40 4 50 0v12z"),
            colored(
                0x1f5534,
                "M118 32l7.14 13.5h-3.57l7.65 10.5h-4.08l6.12 6h-26.52l6.12-6h-4.08l7.65-10.5h-3.57z",
            ),
            colored(
                0x1a4a2d,
                "M132 24l8.568 16.2h-4.284l9.18 12.6h-4.896l7.344 7.2h-31.824l7.344-7.2h-4.896l9.18-12.6h-4.284z",
            ),
            colored(
                0x1a4a2d,
                "M226 24l8.092 15.3h-4.046l8.67 11.9h-4.624l6.936 6.8h-30.056l6.936-6.8h-4.624l8.67-11.9h-4.046z",
            ),
            colored(
                0x1f5534,
                "M214 36l6.188 11.7h-3.094l6.63 9.1h-3.536l5.304 5.2h-22.984l5.304-5.2h-3.536l6.63-9.1h-3.094z",
            ),
            colored(0xefe6cf, "M160 52h34v18h-34z"),
            colored(0xb8463a, "M155 53l22-15 22 15z"),
            colored(0x5a3b28, "M173 60h7v10h-7z"),
            colored(0x7fb3d9, "M163 56h6v5h-6zM185 56h6v5h-6z"),
        ],
    },
    Source {
        name: "art-harbor",
        view: MAP_ART_VIEW,
        scale: 2.0,
        tilt: None,
        layers: &[
            colored(
                0xe0aa35,
                "M150 18h4v50h-4zM176 18h4v50h-4zM144 16h66v5h-66zM196 21h3v14h-3z",
            ),
            colored(0x2b2f3a, "M190 35h14v8h-14z"),
            colored(0xc2502f, "M118 52h30v14h-30z"),
            colored(0x2f7f70, "M150 52h30v14h-30z"),
            colored(0x3b5fa8, "M134 38h30v14h-30z"),
            colored(0xd48a2a, "M182 52h30v14h-30z"),
            colored(0x1f5f99, "M60 80V68h180v12z"),
            colored(
                0x5aa6dd,
                "M90 70h22v2H90zM150 74h30v2h-30zM200 69h20v2h-20z",
            ),
        ],
    },
    Source {
        name: "art-quarry",
        view: MAP_ART_VIEW,
        scale: 2.0,
        tilt: None,
        layers: &[
            colored(0xc98f4e, "M110 80V44l14-6h30l8 10h20l10-14h28l20 12v34z"),
            colored(0xa8703a, "M110 80V58h30l6-6h40l8 8h46v20z"),
            colored(0x8a5a2e, "M150 80l6-10h24l6 4h54v6z"),
            colored(0xe3b072, "M124 38h30l-6 4h-20zM192 34h28l-8 4h-18z"),
            colored(0x7a4e28, "M128 70h8l3 4h-14zM206 66h10l2 5h-14z"),
        ],
    },
    // The Neighborhood: a stucco house under clay, its front gable over the garage and a
    // one-storey wing under its own hip, a street tree and the kerb.
    Source {
        name: "art-neighborhood",
        view: MAP_ART_VIEW,
        scale: 2.0,
        tilt: None,
        layers: &[
            colored(0x6f9a52, "M60 80c20-10 50-14 90-12s70 6 90 0v12z"),
            colored(0xd9cfbd, "M60 80v-5h180v5z"),
            colored(0xd2ad7a, "M146 46h58v29h-58z"),
            colored(0xc79f6c, "M176 44l15-12 15 12v31h-30z"),
            colored(0x9a4f3c, "M140 47l13-12h42l13 12z"),
            colored(0x8a4434, "M172 45l19-15 19 15h-5l-14-10-14 10z"),
            colored(0xdcb888, "M122 59h30v16h-30z"),
            colored(0x9a4f3c, "M117 60l17-11 22 11z"),
            colored(0x5a3b28, "M182 60h20v15h-20zM181 46h20v8h-20z"),
            colored(
                0xf1ead8,
                "M184 48h7v5h-7zM193 48h7v5h-7zM154 51h8v7h-8zM130 64h9v6h-9z",
            ),
            colored(0x4e6b78, "M150 51h3v7h-3z"),
            colored(0x6b4a33, "M226 60h3v15h-3z"),
            colored(0x2f6a3e, "M227.5 44a11 11 0 1 0 0.1 0z"),
        ],
    },
    // Each word paints its shadows under it, the second word over the first.
    Source {
        name: "logo",
        view: LOGO_VIEW,
        scale: 3.0,
        tilt: Some(Tilt {
            rotate: -4.0,
            skew_x: -6.0,
            centre: [LOGO_BOX[0] / 2.0, LOGO_BOX[1] / 2.0],
        }),
        layers: &[
            shadow([0.0, 6.0], 18.0, 0x000000, 0xaa as f32 / 255.0, LOGO_SLOPPY),
            shadow([0.0, 3.0], 0.0, 0x0b1a30, 1.0, LOGO_SLOPPY),
            colored(0xffffff, LOGO_SLOPPY),
            shadow([0.0, 6.0], 22.0, 0xff9d1c, 0x55 as f32 / 255.0, LOGO_TANKS),
            shadow([0.0, 3.0], 0.0, 0x7a4a0a, 1.0, LOGO_TANKS),
            colored(0xffcf38, LOGO_TANKS),
        ],
    },
];

// The logo's words in its layout box (CSS pixels, y down): Anton's outlines, each letter
// stretched into the box the page's Impact gave it. Written by
// `scripts/generate-logo-outlines.ts`; edit the fit there.
const LOGO_SLOPPY: &str = concat!(
    // S
    "M7.15 22.5q-3.51 0-5.09-1.51-1.57-1.52-1.57-4.79v-2.27h5.31v2.85q0 0.7 0.23 1.06 0.23 0.37 0.79 0.37 0.61 0 0.83-0.29 0.22-0.29 0.22-1.01 0-0.97-0.22-1.6-0.22-0.64-0.77-1.23-0.55-0.58-1.54-1.38l-2.26-1.84q-2.59-2.09-2.59-4.8 0-2.82 1.54-4.31 1.55-1.49 4.45-1.49 3.53 0 5.03 1.63 1.5 1.63 1.5 5.07h-5.46v-1.64q0-0.37-0.24-0.57-0.24-0.2-0.68-0.2-0.53 0-0.76 0.24-0.23 0.24-0.23 0.62 0 0.41 0.27 0.91 0.27 0.49 1.09 1.15l2.9 2.39q0.88 0.71 1.63 1.52 0.74 0.8 1.19 1.87 0.46 1.08 0.46 2.62 0 3.08-1.35 4.86-1.35 1.77-4.68 1.77z",
    // L
    "M15.22 22.05v-21.35h4.56v17.45h4.36v3.9z",
    // O
    "M31.64 22.5q-3.11 0-4.76-1.61-1.66-1.6-1.66-4.62v-10.22q0-2.84 1.64-4.31 1.65-1.48 4.78-1.48 3.13 0 4.78 1.48 1.64 1.47 1.64 4.31v10.22q0 3.02-1.66 4.62-1.65 1.61-4.76 1.61zM31.68 18.21q0.99 0 0.99-1.73v-10.5q0-1.43-0.96-1.43-1.1 0-1.1 1.46v10.49q0 0.95 0.25 1.33 0.25 0.38 0.82 0.38z",
    // P
    "M40.43 22.05v-21.35h6.48q2.04 0 3.24 0.81 1.21 0.8 1.72 2.27 0.52 1.47 0.52 3.48 0 1.94-0.43 3.39-0.44 1.46-1.56 2.26-1.12 0.81-3.16 0.81h-1.78v8.33zM45.46 9.63h0.11q1.23 0 1.5-0.6 0.27-0.59 0.27-1.84 0-1.16-0.27-1.75-0.26-0.58-1.24-0.58h-0.37z",
    // P
    "M54.28 22.05v-21.35h6.48q2.04 0 3.24 0.81 1.21 0.8 1.72 2.27 0.52 1.47 0.52 3.48 0 1.94-0.43 3.39-0.44 1.46-1.56 2.26-1.12 0.81-3.16 0.81h-1.78v8.33zM59.31 9.63h0.11q1.23 0 1.5-0.6 0.27-0.59 0.27-1.84 0-1.16-0.27-1.75-0.26-0.58-1.24-0.58h-0.37z",
    // Y
    "M70.89 22.05v-7.06l-4.07-14.29h5.33l1.27 6.96 1.27-6.96h5.32l-4.05 14.29v7.06z",
);
const LOGO_TANKS: &str = concat!(
    // T
    "M4.94 55.08v-25.79h-4.87v-6.62h18.42v6.62h-4.87v25.79z",
    // A
    "M17.12 55.08l3.85-32.41h13.73l3.78 32.41h-7.91l-0.56-5.15h-4.28l-0.49 5.15zM26.33 44.35h3.03l-1.67-15.75h0.09z",
    // N
    "M40.19 55.08v-32.41h8.12l3.19 15.05-0.19-15.05h7.7v32.41h-7.74l-3.48-15.72 0.19 15.72z",
    // K
    "M62.69 55.08v-32.41h8.18l-0.18 12.55 3.38-12.55h8.34l-4.43 14.86 5.33 17.55h-8.58l-3.99-15.22 0.17 15.22z",
    // S
    "M93.78 55.76q-5.34 0-7.72-2.3-2.39-2.3-2.39-7.27v-3.45h8.06v4.34q0 1.06 0.35 1.61 0.34 0.55 1.2 0.55 0.92 0 1.25-0.44 0.34-0.43 0.34-1.53 0-1.47-0.33-2.43-0.33-0.97-1.17-1.86-0.83-0.89-2.33-2.11l-3.43-2.78q-3.94-3.18-3.94-7.29 0-4.28 2.34-6.55 2.35-2.26 6.75-2.26 5.36 0 7.64 2.47 2.27 2.47 2.27 7.71h-8.28v-2.5q0-0.55-0.36-0.86-0.37-0.3-1.03-0.3-0.81 0-1.16 0.36-0.35 0.36-0.35 0.95 0 0.62 0.41 1.37 0.4 0.74 1.65 1.75l4.4 3.62q1.34 1.09 2.47 2.31 1.13 1.22 1.82 2.85 0.69 1.63 0.69 3.97 0 4.69-2.05 7.38-2.05 2.69-7.1 2.69z",
);

/// The tank sheet's size, and one tank's cell in it: a column per tank, a row per team.
const SHEET_SIZE: [f32; 2] = [1920.0, 800.0];
const SHEET_CELL: [f32; 2] = [640.0, 400.0];
/// The window round each tank's visible bounds (Battle Setup's `viewBox`), so the
/// chassis sizes stay comparable.
const PREVIEW_SIZE: [f32; 2] = [560.0, 300.0];

/// The source window in sheet pixels. A Humvee shows as the middle tank.
fn tank_window(kind: VehicleKind, team: Team) -> Rect {
    let (column, x, y) = match kind {
        VehicleKind::Scout => (0.0, 64.0, 38.0),
        VehicleKind::Heavy => (2.0, 46.5, 32.5),
        VehicleKind::Balanced | VehicleKind::Humvee => (1.0, 75.5, 31.0),
    };
    Rect::from_min_size(
        pos2(
            column * SHEET_CELL[0] + x,
            team.index() as f32 * SHEET_CELL[1] + y,
        ),
        PREVIEW_SIZE.into(),
    )
}

/// The textures the screens draw: icons by name, each rasterized the first time a
/// screen draws it (rasterizing all of them held Battle Setup's first frame), and the
/// tank sheet.
pub struct Art {
    icons: RefCell<HashMap<&'static str, TextureHandle>>,
    tanks: Preview,
}

/// A preview image of `public/`, which a page may still be downloading or decoding:
/// the screens draw without it meanwhile (and for good if it never comes).
enum Preview {
    #[cfg(not(target_arch = "wasm32"))]
    Shown(TextureHandle),
    Loading,
    /// The browser decodes a page's preview off the main thread; Rust's WebP decoder
    /// took about 90 ms of the page's first frame.
    #[cfg(target_arch = "wasm32")]
    Bitmap(js_sys::Promise),
    #[cfg(target_arch = "wasm32")]
    Decoding(crate::assets::Decoding),
    /// Then the overlay uploads its pixels from the browser to the GPU, never through
    /// the Wasm heap.
    #[cfg(target_arch = "wasm32")]
    Uploading(crate::overlay::Upload),
    #[cfg(target_arch = "wasm32")]
    Uploaded(egui::TextureId),
    Missing,
}

impl Preview {
    fn texture(&self) -> Option<egui::TextureId> {
        match self {
            #[cfg(not(target_arch = "wasm32"))]
            Preview::Shown(texture) => Some(texture.id()),
            #[cfg(target_arch = "wasm32")]
            Preview::Uploaded(texture) => Some(*texture),
            _ => None,
        }
    }
}

/// The preview image at `path`: an egui texture natively, its decode in a page.
#[cfg(not(target_arch = "wasm32"))]
fn preview(context: &egui::Context, path: &str, name: &str) -> Preview {
    let bytes = match crate::assets::load(path) {
        Asset::Ready(bytes) => bytes,
        Asset::Loading => return Preview::Loading,
        Asset::Missing => return Preview::Missing,
    };
    let Ok(image) = image::load_from_memory(&bytes) else {
        return Preview::Missing;
    };
    let image = image.into_rgba8();
    let size = [image.width() as usize, image.height() as usize];
    let pixels = ColorImage::from_rgba_unmultiplied(size, image.as_raw());
    Preview::Shown(context.load_texture(name, pixels, TextureOptions::LINEAR))
}

/// The preview image at `path`: an egui texture natively, its decode in a page.
#[cfg(target_arch = "wasm32")]
fn preview(context: &egui::Context, path: &str, _name: &str) -> Preview {
    use crate::assets::PageFile;
    match crate::assets::page_file(path) {
        PageFile::Ready(bytes) => Preview::Decoding(crate::assets::decode(
            &crate::assets::decode_bitmap(&bytes),
            context,
        )),
        PageFile::Loading => Preview::Loading,
        PageFile::Missing => Preview::Missing,
    }
}

const TANK_SHEET: &str = "previews/tanks.webp";
const TANK_SHEET_NAME: &str = "tank previews";

impl Art {
    pub fn new(context: &egui::Context) -> Self {
        Self {
            tanks: preview(context, TANK_SHEET, TANK_SHEET_NAME),
            ..Self::icons_only()
        }
    }

    #[cfg(target_arch = "wasm32")]
    pub fn preload_tanks() -> Option<Self> {
        let crate::assets::PageFile::Ready(bytes) = crate::assets::page_file(TANK_SHEET) else {
            return None;
        };
        Some(Self {
            tanks: Preview::Bitmap(crate::assets::decode_bitmap(&bytes)),
            ..Self::icons_only()
        })
    }

    /// A room owns a separate overlay and never draws Setup's tank sheet.
    /// Avoid decoding and uploading a second copy when the player joins.
    pub fn icons_only() -> Self {
        Self {
            icons: RefCell::default(),
            tanks: Preview::Missing,
        }
    }

    /// Take up a preview that has arrived or been decoded since the last frame.
    pub fn refresh(&mut self, context: &egui::Context) {
        match &self.tanks {
            Preview::Loading => self.tanks = preview(context, TANK_SHEET, TANK_SHEET_NAME),
            #[cfg(target_arch = "wasm32")]
            Preview::Bitmap(pending) => {
                self.tanks = Preview::Decoding(crate::assets::decode(pending, context))
            }
            #[cfg(target_arch = "wasm32")]
            Preview::Decoding(decoding) => {
                if let Some(image) = decoding.take() {
                    self.tanks = image.map_or(Preview::Missing, |image| {
                        Preview::Uploading(crate::overlay::upload(context, image))
                    });
                }
            }
            #[cfg(target_arch = "wasm32")]
            Preview::Uploading(upload) => {
                if let Some(texture) = upload.texture() {
                    self.tanks = texture.map_or(Preview::Missing, Preview::Uploaded);
                }
            }
            #[cfg(not(target_arch = "wasm32"))]
            Preview::Shown(_) => {}
            #[cfg(target_arch = "wasm32")]
            Preview::Uploaded(_) => {}
            Preview::Missing => {}
        }
    }

    /// Whether a preview is still downloading or decoding.
    pub fn pending(&self) -> bool {
        self.tanks.texture().is_none() && !matches!(self.tanks, Preview::Missing)
    }

    /// Icon `name`'s texture, rasterized on its first draw.
    pub(super) fn texture(&self, context: &egui::Context, name: &str) -> Option<egui::TextureId> {
        let mut icons = self.icons.borrow_mut();
        if let Some(texture) = icons.get(name) {
            return Some(texture.id());
        }
        let source = SOURCES.iter().find(|source| source.name == name)?;
        let texture = context.load_texture(
            format!("icon {}", source.name),
            rasterize(source),
            TextureOptions::LINEAR,
        );
        let id = texture.id();
        icons.insert(source.name, texture);
        Some(id)
    }

    /// Paint the logo with its layout box's top-left at `origin`, as the page places
    /// `.setup-brand`.
    pub fn logo(&self, painter: &egui::Painter, origin: Pos2) {
        self.logo_scaled(painter, origin, 1.0);
    }

    /// The logo at `scale` of its size, as a narrow window's smaller `.setup-brand`.
    pub fn logo_scaled(&self, painter: &egui::Painter, origin: Pos2, scale: f32) {
        let [x, y, width, height] = LOGO_VIEW;
        let rect = Rect::from_min_size(origin + vec2(x, y) * scale, vec2(width, height) * scale);
        self.icon(painter, "logo", rect, Color32::WHITE);
    }

    /// Paint icon `name` into `rect`, tinted (white keeps a coloured icon's colours).
    pub fn icon(&self, painter: &egui::Painter, name: &str, rect: Rect, tint: Color32) {
        if let Some(texture) = self.texture(painter.ctx(), name) {
            painter.add(paint::image(
                texture,
                rect,
                Rect::from_min_max(pos2(0.0, 0.0), pos2(1.0, 1.0)),
                tint,
            ));
        }
    }

    /// Paint icon `name` mirrored left to right.
    pub fn icon_flipped(&self, painter: &egui::Painter, name: &str, rect: Rect, tint: Color32) {
        if let Some(texture) = self.texture(painter.ctx(), name) {
            painter.add(paint::image(
                texture,
                rect,
                Rect::from_min_max(pos2(1.0, 0.0), pos2(0.0, 1.0)),
                tint,
            ));
        }
    }

    /// Icon `name`'s view box: its left, top, width and height in its drawing's units.
    pub fn view(&self, name: &str) -> [f32; 4] {
        SOURCES
            .iter()
            .find(|source| source.name == name)
            .map_or([0.0, 0.0, 1.0, 1.0], |source| source.view)
    }

    /// The width over height of icon `name`.
    pub fn aspect(&self, name: &str) -> f32 {
        SOURCES
            .iter()
            .find(|source| source.name == name)
            .map_or(1.0, |source| source.view[2] / source.view[3])
    }

    /// Paint the render of a player's `kind` in `team`'s paint, fit inside `rect` at
    /// `scale` of its height and centred; `mirrored` faces it the other way, like CSS
    /// `scaleX(-1)` on a setup poster.
    pub fn tank(
        &self,
        painter: &egui::Painter,
        kind: VehicleKind,
        team: Team,
        rect: Rect,
        scale: f32,
        mirrored: bool,
    ) {
        let Some(texture) = self.tanks.texture() else {
            return;
        };
        let window = tank_window(kind, team);
        let mut uv = Rect::from_min_max(
            pos2(window.min.x / SHEET_SIZE[0], window.min.y / SHEET_SIZE[1]),
            pos2(window.max.x / SHEET_SIZE[0], window.max.y / SHEET_SIZE[1]),
        );
        if mirrored {
            std::mem::swap(&mut uv.min.x, &mut uv.max.x);
        }
        let aspect = PREVIEW_SIZE[0] / PREVIEW_SIZE[1];
        let mut height = rect.height() * scale;
        if height * aspect > rect.width() * scale {
            height = rect.width() * scale / aspect;
        }
        let size = egui::vec2(height * aspect, height);
        painter.add(paint::image(
            texture,
            Rect::from_center_size(rect.center(), size),
            uv,
            Color32::WHITE,
        ));
    }
}

/// An icon's coverage, layer over layer, as an egui image.
fn rasterize(source: &Source) -> ColorImage {
    let [x, y, width, height] = source.view;
    let size = [
        (width * source.scale).ceil() as usize,
        (height * source.scale).ceil() as usize,
    ];
    let mut rgba = vec![[0.0f32; 4]; size[0] * size[1]];
    let tilt = source.tilt.map(Tilt::transform);
    for layer in source.layers {
        let mut polygons = parse(layer.path);
        let even_odd = matches!(layer.paint, Paint::EvenOdd);
        if let Paint::Stroke(width) = layer.paint {
            polygons = outline(&polygons, width / 2.0);
        }
        let (offset, blur, opacity) = match layer.paint {
            Paint::Shadow {
                offset,
                blur,
                opacity,
            } => (egui::Vec2::from(offset), blur, opacity),
            _ => (egui::Vec2::ZERO, 0.0, 1.0),
        };
        // A shadow moves in the layer's own axes, before the tilt, like CSS.
        let transformed: Vec<Vec<Pos2>> = polygons
            .into_iter()
            .map(|(points, _)| {
                points
                    .into_iter()
                    .map(|point| {
                        let point = point + offset;
                        let point = tilt.as_ref().map_or(point, |tilt| tilt(point));
                        pos2((point.x - x) * source.scale, (point.y - y) * source.scale)
                    })
                    .collect()
            })
            .collect();
        let mut coverage = fill_coverage(&transformed, even_odd, size);
        // A layer covers nothing outside its outline's bounds, unless blurred.
        let [columns, rows] = if blur > 0.0 {
            gaussian_blur(&mut coverage, size, blur / 2.0 * source.scale);
            [0..size[0], 0..size[1]]
        } else {
            bounds(&transformed, size)
        };
        let color = [
            ((layer.color >> 16) & 0xff) as f32 / 255.0,
            ((layer.color >> 8) & 0xff) as f32 / 255.0,
            (layer.color & 0xff) as f32 / 255.0,
        ];
        for row in rows {
            let start = row * size[0];
            let texels = start + columns.start..start + columns.end;
            for (pixel, &alpha) in rgba[texels.clone()].iter_mut().zip(&coverage[texels]) {
                blend(pixel, color, alpha.min(1.0) * opacity);
            }
        }
    }
    let pixels = rgba
        .iter()
        .map(|&[red, green, blue, alpha]| match to_byte(alpha) {
            // What `from_rgba_unmultiplied` makes of any colour without opacity.
            0 => Color32::TRANSPARENT,
            alpha => {
                Color32::from_rgba_unmultiplied(to_byte(red), to_byte(green), to_byte(blue), alpha)
            }
        })
        .collect();
    ColorImage::new(size, pixels)
}

/// Paint `color` at `alpha` over `pixel`: straight-alpha "over".
fn blend(pixel: &mut [f32; 4], color: [f32; 3], alpha: f32) {
    if alpha <= 0.0 {
        return;
    }
    // Fully covered: what the blend below gives exactly, without its divisions.
    if alpha == 1.0 {
        *pixel = [color[0], color[1], color[2], 1.0];
        return;
    }
    let out = alpha + pixel[3] * (1.0 - alpha);
    for channel in 0..3 {
        pixel[channel] =
            (color[channel] * alpha + pixel[channel] * pixel[3] * (1.0 - alpha)) / out.max(1e-6);
    }
    pixel[3] = out;
}

/// `(channel.clamp(0.0, 1.0) * 255.0).round() as u8`, exactly: Wasm has no instruction
/// for `f32::round`, whose library call took a fifth of the logo's rasterizing, while a
/// truncation is one and the fraction it leaves is exact.
fn to_byte(channel: f32) -> u8 {
    let scaled = channel.clamp(0.0, 1.0) * 255.0;
    let whole = scaled as u8;
    whole + u8::from(scaled - f32::from(whole) >= 0.5)
}

/// The texel columns and rows `polygons` can cover, with a texel to spare each side
/// for crossings that round past an end.
fn bounds(polygons: &[Vec<Pos2>], size: [usize; 2]) -> [std::ops::Range<usize>; 2] {
    let points = polygons.iter().flatten();
    let min = points
        .clone()
        .fold(pos2(f32::INFINITY, f32::INFINITY), |min, &point| {
            min.min(point)
        });
    let max = points.fold(pos2(f32::NEG_INFINITY, f32::NEG_INFINITY), |max, &point| {
        max.max(point)
    });
    let texel = |value: f32, size: usize| (value.max(0.0) as usize).min(size);
    [
        texel(min.x.floor() - 1.0, size[0])..texel(max.x.ceil() + 1.0, size[0]),
        texel(min.y.floor() - 1.0, size[1])..texel(max.y.ceil() + 1.0, size[1]),
    ]
}

/// Sub-rows per texel row: vertical antialiasing (horizontal coverage is exact).
const SUBROWS: usize = 4;

/// Each texel's covered share by `polygons` (closed implicitly).
fn fill_coverage(polygons: &[Vec<Pos2>], even_odd: bool, size: [usize; 2]) -> Vec<f32> {
    let [width, height] = size;
    // The edges crossing each texel row, so that a row only looks at its own.
    let mut edges: Vec<Vec<(Pos2, Pos2)>> = vec![Vec::new(); height];
    let row = |y: f32| (y.max(0.0) as usize).min(height);
    for polygon in polygons {
        for (index, &from) in polygon.iter().enumerate() {
            let to = polygon[(index + 1) % polygon.len()];
            if from.y != to.y {
                let rows = row(from.y.min(to.y).floor())..row(from.y.max(to.y).ceil());
                for row_edges in &mut edges[rows] {
                    row_edges.push((from, to));
                }
            }
        }
    }
    let mut coverage = vec![0.0f32; width * height];
    let mut crossings: Vec<(f32, i32)> = Vec::new();
    for (row, row_edges) in edges.iter().enumerate() {
        for sub in 0..SUBROWS {
            let y = row as f32 + (sub as f32 + 0.5) / SUBROWS as f32;
            crossings.clear();
            for &(from, to) in row_edges {
                let (low, high) = if from.y < to.y {
                    (from, to)
                } else {
                    (to, from)
                };
                if y >= low.y && y < high.y {
                    let x = low.x + (y - low.y) * (high.x - low.x) / (high.y - low.y);
                    crossings.push((x, if to.y > from.y { 1 } else { -1 }));
                }
            }
            crossings.sort_by(|a, b| a.0.total_cmp(&b.0));
            let mut winding = 0;
            for pair in 0..crossings.len().saturating_sub(1) {
                winding += crossings[pair].1;
                let inside = if even_odd {
                    winding % 2 != 0
                } else {
                    winding != 0
                };
                if inside {
                    let line = &mut coverage[row * width..(row + 1) * width];
                    add_span(line, crossings[pair].0, crossings[pair + 1].0);
                }
            }
        }
    }
    coverage
}

/// Add a sub-row's span from `start` to `end` to a texel row.
fn add_span(line: &mut [f32], start: f32, end: f32) {
    let start = start.max(0.0);
    let end = end.min(line.len() as f32);
    if end <= start {
        return;
    }
    let share = 1.0 / SUBROWS as f32;
    let first = start.floor() as usize;
    let last = (end.ceil() as usize).min(line.len());
    for (texel, value) in line.iter_mut().enumerate().take(last).skip(first) {
        let overlap = end.min(texel as f32 + 1.0) - start.max(texel as f32);
        if overlap > 0.0 {
            *value += overlap * share;
        }
    }
}

/// Blur `coverage`, `size` texels, by a Gaussian `deviation` texels wide: three box
/// blurs each way, whose variances add up to its. Nothing is drawn outside.
fn gaussian_blur(coverage: &mut [f32], size: [usize; 2], deviation: f32) {
    // A box of 2r + 1 texels has a variance of r(r + 1) / 3: the three take the two
    // whole radii round the one that would do alone, as many of each as come closest.
    let variance = |radius: usize| (radius * (radius + 1)) as f32 / 3.0;
    let small = (((1.0 + 4.0 * deviation * deviation).sqrt() - 1.0) / 2.0).floor() as usize;
    let large = ((deviation * deviation - 3.0 * variance(small))
        / (variance(small + 1) - variance(small)))
    .round()
    .clamp(0.0, 3.0) as usize;
    let width = size[0];
    let mut line = Vec::new();
    for pass in 0..3 {
        let radius = if pass < large { small + 1 } else { small };
        if radius == 0 {
            continue;
        }
        for row in coverage.chunks_exact_mut(width) {
            box_blur_row(row, radius, &mut line);
        }
        box_blur_columns(coverage, width, radius);
    }
}

/// Average each value over the `2 * radius + 1` around it, with a running sum. Those
/// whose window holds only the zeros before the first value average to zero exactly,
/// so the sum starts where that value enters.
fn box_blur_row(values: &mut [f32], radius: usize, line: &mut Vec<f32>) {
    let Some(first) = values.iter().position(|&value| value != 0.0) else {
        return;
    };
    let values = &mut values[first.saturating_sub(radius)..];
    line.clear();
    line.extend_from_slice(values);
    let share = 1.0 / (2 * radius + 1) as f32;
    let mut sum: f32 = line.iter().take(radius).sum();
    for (index, value) in values.iter_mut().enumerate() {
        if let Some(entering) = line.get(index + radius) {
            sum += entering;
        }
        *value = sum * share;
        if index >= radius {
            sum -= line[index - radius];
        }
    }
}

/// `box_blur_row` down every column at once, a row at a time, so that the running
/// sums stay in cache; it too starts with the first row whose window holds a value.
fn box_blur_columns(values: &mut [f32], width: usize, radius: usize) {
    let Some(first) = values.iter().position(|&value| value != 0.0) else {
        return;
    };
    let values = &mut values[(first / width).saturating_sub(radius) * width..];
    let source = values.to_vec();
    let rows: Vec<&[f32]> = source.chunks_exact(width).collect();
    let share = 1.0 / (2 * radius + 1) as f32;
    let mut sums = vec![0.0f32; width];
    let add = |sums: &mut [f32], row: &[f32], sign: f32| {
        for (sum, value) in sums.iter_mut().zip(row) {
            *sum += sign * value;
        }
    };
    for row in rows.iter().take(radius) {
        add(&mut sums, row, 1.0);
    }
    for (index, out) in values.chunks_exact_mut(width).enumerate() {
        if let Some(entering) = rows.get(index + radius) {
            add(&mut sums, entering, 1.0);
        }
        for (value, sum) in out.iter_mut().zip(&sums) {
            *value = sum * share;
        }
        if index >= radius {
            add(&mut sums, rows[index - radius], -1.0);
        }
    }
}

/// A stroke as fill polygons: a quad per segment and a disc at every point (round
/// joins and caps), all wound the same way so the nonzero rule unites them.
fn outline(paths: &[(Vec<Pos2>, bool)], half: f32) -> Vec<(Vec<Pos2>, bool)> {
    let mut polygons = Vec::new();
    for (points, closed) in paths {
        let count = points.len();
        let segments = if *closed {
            count
        } else {
            count.saturating_sub(1)
        };
        for index in 0..segments {
            let from = points[index];
            let to = points[(index + 1) % count];
            let direction = to - from;
            if direction.length() < 1e-4 {
                continue;
            }
            let normal = direction.normalized().rot90() * half;
            polygons.push(clockwise(vec![
                from + normal,
                to + normal,
                to - normal,
                from - normal,
            ]));
        }
        for &point in points {
            let disc = (0..12)
                .map(|step| {
                    let angle = step as f32 / 12.0 * std::f32::consts::TAU;
                    point + egui::vec2(angle.cos(), angle.sin()) * half
                })
                .collect();
            polygons.push(clockwise(disc));
        }
    }
    polygons
        .into_iter()
        .map(|polygon| (polygon, true))
        .collect()
}

/// `polygon` wound one fixed way.
fn clockwise(mut polygon: Vec<Pos2>) -> Vec<Pos2> {
    let area: f32 = polygon
        .iter()
        .zip(polygon.iter().cycle().skip(1))
        .map(|(a, b)| a.x * b.y - b.x * a.y)
        .sum();
    if area < 0.0 {
        polygon.reverse();
    }
    polygon
}

/// The SVG path data's numbers and commands.
struct Tokens<'a> {
    text: &'a [u8],
    at: usize,
}

impl Tokens<'_> {
    fn skip_separators(&mut self) {
        while self.at < self.text.len()
            && (self.text[self.at].is_ascii_whitespace() || self.text[self.at] == b',')
        {
            self.at += 1;
        }
    }

    fn command(&mut self) -> Option<u8> {
        self.skip_separators();
        let byte = *self.text.get(self.at)?;
        if byte.is_ascii_alphabetic() {
            self.at += 1;
            Some(byte)
        } else {
            None
        }
    }

    fn at_number(&mut self) -> bool {
        self.skip_separators();
        self.text
            .get(self.at)
            .is_some_and(|byte| byte.is_ascii_digit() || matches!(byte, b'-' | b'+' | b'.'))
    }

    fn number(&mut self) -> f32 {
        self.skip_separators();
        let start = self.at;
        if matches!(self.text.get(self.at), Some(b'-' | b'+')) {
            self.at += 1;
        }
        let mut dot = false;
        while let Some(&byte) = self.text.get(self.at) {
            if byte.is_ascii_digit() {
                self.at += 1;
            } else if byte == b'.' && !dot {
                dot = true;
                self.at += 1;
            } else if byte == b'e' || byte == b'E' {
                self.at += 1;
                if matches!(self.text.get(self.at), Some(b'-' | b'+')) {
                    self.at += 1;
                }
            } else {
                break;
            }
        }
        std::str::from_utf8(&self.text[start..self.at])
            .ok()
            .and_then(|text| text.parse().ok())
            .unwrap_or(0.0)
    }

    /// An arc's flag, which may be written without a separator ("011").
    fn flag(&mut self) -> bool {
        self.skip_separators();
        let byte = self.text.get(self.at).copied();
        self.at += 1;
        byte == Some(b'1')
    }
}

/// Flattened subpaths of SVG path data, each with whether it was closed.
fn parse(data: &str) -> Vec<(Vec<Pos2>, bool)> {
    let mut tokens = Tokens {
        text: data.as_bytes(),
        at: 0,
    };
    let mut paths: Vec<(Vec<Pos2>, bool)> = Vec::new();
    let mut current = Pos2::ZERO;
    let mut start = Pos2::ZERO;
    let mut last_control: Option<Pos2> = None;
    let mut command = b'M';
    let mut open = false;
    loop {
        if let Some(next) = tokens.command() {
            command = next;
        } else if !tokens.at_number() {
            break;
        }
        let relative = command.is_ascii_lowercase();
        let base = if relative { current } else { Pos2::ZERO };
        let point = |tokens: &mut Tokens, base: Pos2| {
            let x = tokens.number();
            let y = tokens.number();
            pos2(base.x + x, base.y + y)
        };
        let mut control = None;
        match command.to_ascii_uppercase() {
            b'M' => {
                current = point(&mut tokens, base);
                start = current;
                paths.push((vec![current], false));
                open = true;
                // Further pairs are lines.
                command = if relative { b'l' } else { b'L' };
            }
            b'Z' => {
                if let Some(path) = paths.last_mut() {
                    path.1 = true;
                }
                current = start;
                open = false;
            }
            upper => {
                if !open {
                    paths.push((vec![current], false));
                    start = current;
                    open = true;
                }
                let path = &mut paths.last_mut().expect("a subpath is open").0;
                match upper {
                    b'L' => current = point(&mut tokens, base),
                    b'H' => current.x = base.x + tokens.number(),
                    b'V' => current.y = base.y + tokens.number(),
                    b'C' | b'S' => {
                        let first = if upper == b'C' {
                            point(&mut tokens, base)
                        } else {
                            last_control.map_or(current, |previous| current + (current - previous))
                        };
                        let second = point(&mut tokens, base);
                        let end = point(&mut tokens, base);
                        cubic(path, current, first, second, end);
                        control = Some(second);
                        current = end;
                    }
                    b'Q' => {
                        let middle = point(&mut tokens, base);
                        let end = point(&mut tokens, base);
                        let first = current + (middle - current) * (2.0 / 3.0);
                        let second = end + (middle - end) * (2.0 / 3.0);
                        cubic(path, current, first, second, end);
                        current = end;
                    }
                    b'A' => {
                        let radii = egui::vec2(tokens.number(), tokens.number());
                        let rotation = tokens.number();
                        let large = tokens.flag();
                        let sweep = tokens.flag();
                        let end = point(&mut tokens, base);
                        arc(path, current, radii, rotation, large, sweep, end);
                        current = end;
                    }
                    _ => {
                        // An unknown command: stop rather than loop on it.
                        break;
                    }
                }
                if !matches!(upper, b'C' | b'S' | b'Q' | b'A') {
                    path.push(current);
                }
            }
        }
        last_control = control;
    }
    paths.retain(|(points, _)| points.len() > 1);
    paths
}

const CURVE_STEPS: usize = 12;

fn cubic(path: &mut Vec<Pos2>, from: Pos2, first: Pos2, second: Pos2, to: Pos2) {
    for step in 1..=CURVE_STEPS {
        let t = step as f32 / CURVE_STEPS as f32;
        let u = 1.0 - t;
        let point = from.to_vec2() * (u * u * u)
            + first.to_vec2() * (3.0 * u * u * t)
            + second.to_vec2() * (3.0 * u * t * t)
            + to.to_vec2() * (t * t * t);
        path.push(point.to_pos2());
    }
}

/// An SVG elliptical arc (endpoint form, SVG 1.1 F.6.5) as points.
fn arc(
    path: &mut Vec<Pos2>,
    from: Pos2,
    radii: egui::Vec2,
    rotation_degrees: f32,
    large: bool,
    sweep: bool,
    to: Pos2,
) {
    let (mut rx, mut ry) = (radii.x.abs(), radii.y.abs());
    if rx < 1e-6 || ry < 1e-6 || from == to {
        path.push(to);
        return;
    }
    let (sin, cos) = rotation_degrees.to_radians().sin_cos();
    let half = (from - to) / 2.0;
    let x1 = cos * half.x + sin * half.y;
    let y1 = -sin * half.x + cos * half.y;
    let lambda = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry);
    if lambda > 1.0 {
        rx *= lambda.sqrt();
        ry *= lambda.sqrt();
    }
    let numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1;
    let denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1;
    let sign = if large == sweep { -1.0 } else { 1.0 };
    let coefficient = sign * (numerator / denominator).max(0.0).sqrt();
    let cx1 = coefficient * rx * y1 / ry;
    let cy1 = -coefficient * ry * x1 / rx;
    let middle = (from.to_vec2() + to.to_vec2()) / 2.0;
    let center = egui::vec2(cos * cx1 - sin * cy1, sin * cx1 + cos * cy1) + middle;
    let angle = |ux: f32, uy: f32, vx: f32, vy: f32| (ux * vy - uy * vx).atan2(ux * vx + uy * vy);
    let start = angle(1.0, 0.0, (x1 - cx1) / rx, (y1 - cy1) / ry);
    let mut delta = angle(
        (x1 - cx1) / rx,
        (y1 - cy1) / ry,
        (-x1 - cx1) / rx,
        (-y1 - cy1) / ry,
    );
    if !sweep && delta > 0.0 {
        delta -= std::f32::consts::TAU;
    } else if sweep && delta < 0.0 {
        delta += std::f32::consts::TAU;
    }
    let steps = ((delta.abs() / (std::f32::consts::PI / 16.0)).ceil() as usize).max(2);
    for step in 1..=steps {
        let theta = start + delta * step as f32 / steps as f32;
        let (s, c) = theta.sin_cos();
        path.push(pos2(
            center.x + rx * c * cos - ry * s * sin,
            center.y + rx * c * sin + ry * s * cos,
        ));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(not(target_arch = "wasm32"))]
    #[test]
    fn tank_windows_keep_the_whole_silhouette_including_the_barrel() {
        use VehicleKind::{Balanced, Heavy, Scout};
        let sheet = image::load_from_memory(crate::assets::file(TANK_SHEET).unwrap())
            .unwrap()
            .into_rgba8();
        assert_eq!(
            sheet.dimensions(),
            (SHEET_SIZE[0] as u32, SHEET_SIZE[1] as u32)
        );
        let [width, height] = SHEET_CELL.map(|size| size as u32);
        for team in [Team::Blue, Team::Red] {
            for (column, kind) in [Scout, Balanced, Heavy].into_iter().enumerate() {
                // Each opaque pixel must fit all the way to its edges.
                let centers = tank_window(kind, team).shrink(0.5);
                let left = column as u32 * width;
                let top = team.index() as u32 * height;
                let mut clipped = 0;
                for y in top..top + height {
                    for x in left..left + width {
                        // Translucent shadow can bleed past the crop.
                        if sheet.get_pixel(x, y)[3] == 255
                            && !centers.contains(pos2(x as f32 + 0.5, y as f32 + 0.5))
                        {
                            clipped += 1;
                        }
                    }
                }
                assert_eq!(clipped, 0, "{team:?} {kind:?} lost opaque pixels");
            }
        }
    }

    #[test]
    fn every_icon_parses_and_covers_some_texels() {
        for source in SOURCES {
            let image = rasterize(source);
            let covered = image.pixels.iter().filter(|pixel| pixel.a() > 128).count();
            assert!(covered > 20, "{} covers {covered} texels", source.name);
        }
    }

    #[test]
    fn even_odd_rings_leave_holes() {
        // The drum's bands cut through its body: the middle of a band is empty.
        let drum = SOURCES.iter().find(|source| source.name == "drum").unwrap();
        let image = rasterize(drum);
        let at = |x: f32, y: f32| {
            image.pixels[(y * ICON_SCALE) as usize * image.size[0] + (x * ICON_SCALE) as usize].a()
        };
        assert!(at(12.0, 5.5) > 200);
        assert!(at(12.0, 8.8) < 40);
    }

    #[test]
    fn bytes_round_like_f32_round() {
        let round = |channel: f32| (channel.clamp(0.0, 1.0) * 255.0).round() as u8;
        // Every value near each rounding boundary, then a sweep, and the out-of-range.
        let near_halves = (0..=255).flat_map(|byte| {
            let half = (byte as f32 + 0.5) / 255.0;
            (-64..=64).map(move |ulps| f32::from_bits(half.to_bits().wrapping_add_signed(ulps)))
        });
        let sweep = (0..=100_000).map(|step| step as f32 / 100_000.0);
        for channel in near_halves.chain(sweep).chain([-1.0, 2.0, f32::NAN]) {
            assert_eq!(to_byte(channel), round(channel), "{channel:e}");
        }
    }

    #[test]
    fn a_blur_keeps_the_ink_and_spreads_it_by_the_deviation() {
        let size = [121, 121];
        for deviation in [1.5, 6.0, 12.0] {
            let mut coverage = vec![0.0; size[0] * size[1]];
            coverage[60 * size[0] + 60] = 1.0;
            gaussian_blur(&mut coverage, size, deviation);
            let total: f32 = coverage.iter().sum();
            let spread = |axis: fn(usize) -> usize| {
                coverage
                    .iter()
                    .enumerate()
                    .map(|(index, value)| (axis(index) as f32 - 60.0).powi(2) * value)
                    .sum::<f32>()
                    .sqrt()
            };
            assert!((total - 1.0).abs() < 1e-3, "{deviation}: {total}");
            for measured in [spread(|index| index % 121), spread(|index| index / 121)] {
                assert!(
                    (measured / deviation - 1.0).abs() < 0.06,
                    "{deviation}: {measured}"
                );
            }
        }
    }
}
