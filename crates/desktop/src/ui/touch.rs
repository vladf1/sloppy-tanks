//! The touch controls over the arena (`touch-controls.ts`, `touch-controls.css`): the
//! drive and fire sticks, light glass rings whose rims light toward the push; the mine
//! button, a navy key whose slim gold rim refills as the mine re-arms; the zoom pair;
//! and the coach mark that explains the fire stick until the player has used it. They are
//! painted, not widgets: `crate::touch` hit-tests the same layout, so egui never sees
//! the fingers that use them.

use egui::{
    Align2, Color32, Id, LayerId, Mesh, Order, Painter, Pos2, Rect, Shape, Stroke, Vec2, pos2, vec2,
};

use super::UiState;
use super::icons::Art;
use super::paint::{self, hex, hexa};
use super::theme::{GOLD, GOLD_HOT, bold_font};
use crate::input::{FireStage, TouchInput};
use crate::touch::{
    MINE_RADIUS, PHONE_BASE_INSET, TouchLayout, ZOOM_RADIUS, stick_base, stick_tag,
};
use sloppy_render::presentation::input::STICK_RADIUS;

/// How far the stick's base ring sits inside its square (a phone's smaller one keeps
/// more of its ring), and the knob's radius.
const BASE_INSET: f32 = 18.0;
const KNOB_RADIUS: f32 = 27.0;
/// The knob's light rim, where the light on its domed face sits (a share of the face's
/// height from its top), and the radius of its grip ring.
const KNOB_RIM: f32 = 2.0;
const KNOB_LIGHT_TOP: f32 = 0.28;
const KNOB_GRIP: f32 = 17.0;
/// The mine key's navy face inside its gold rim, as a share of the key's radius.
const MINE_FACE: f32 = 34.4 / MINE_RADIUS;
/// Seconds the fire hint shows each time the controls appear, and its fade.
const HINT_SECONDS: f64 = 9.0;
const HINT_FADE: f64 = 0.5;
/// Seconds one pulse of the hint's target ring takes.
const HINT_PULSE: f64 = 1.6;
/// The hint's target ring's border, and how far inside it the gold dot keeps.
const HINT_RING_BORDER: f32 = 3.0;
const HINT_DOT_INSET: f32 = 7.0;
/// The fire hint's top on a phone held upright: under the top row of keys and the kill
/// feed's first row.
const PHONE_UPRIGHT_HINT_TOP: f32 = 102.0;
/// The fire hint's top on a tablet whose score takes the top-left corner: under the
/// score and its YOUR TEAM tab.
const CORNER_SCORE_HINT_TOP: f32 = 106.0;

/// What the touch controls show this frame.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct TouchView {
    pub input: TouchInput,
    pub first_person: bool,
    /// The player has touched the arena: the fire hint has done its job.
    pub learned: bool,
    /// The player can act; a wreck shows only the zoom pair (`#hud.dead`).
    pub acting: bool,
}

/// Paint the touch controls over the arena. A phone's zoom pair is the HUD's, in its
/// top row. A wreck's zoom pair goes on the HUD's `backdrop`, under the respawn card
/// that covers part of it on an upright tablet.
pub fn controls(
    context: &egui::Context,
    art: &Art,
    state: &UiState,
    touch: &TouchView,
    backdrop: &Painter,
) {
    let painter = if touch.acting {
        context.layer_painter(LayerId::new(Order::Middle, Id::unique("touch controls")))
    } else {
        backdrop.clone()
    };
    let layout = TouchLayout::of(context);
    if touch.acting {
        sticks(&painter, &layout, &touch.input, touch.first_person);
    }
    if touch.acting
        && let (Some(hud), Some(mine)) = (&state.hud, layout.mine)
    {
        let cooldown = hud.human.mine_cooldown;
        let total = state.mine_total.max(cooldown);
        let ready = if cooldown > 0.0 && total > 0.0 {
            (1.0 - cooldown / total) as f32
        } else {
            1.0
        };
        mine_key(&painter, art, mine, layout.mine_radius, cooldown, ready);
    }
    // The first-person view sits in the turret and has no zoom.
    if !crate::touch::phone() && !touch.first_person {
        zoom_key(&painter, layout.zoom_in.center(), "+");
        zoom_key(&painter, layout.zoom_out.center(), "−");
    }
    let shown = state.touch_shown;
    if touch.acting && !touch.learned && shown < HINT_SECONDS + HINT_FADE {
        let opacity = (1.0 - (shown - HINT_SECONDS).max(0.0) / HINT_FADE) as f32;
        fire_hint(context, &painter, opacity, touch.first_person);
    }
}

/// A soft round shadow under a thumb control.
fn drop_shadow(painter: &Painter, center: Pos2, radius: f32) {
    painter.add(shadow(painter.ctx(), center, radius));
}

/// The shape of [`drop_shadow`].
fn shadow(context: &egui::Context, center: Pos2, radius: f32) -> Shape {
    paint::radial(
        context,
        center + vec2(0.0, 5.0),
        Vec2::splat(radius + 12.0),
        &[
            (0.0, hexa(0x000000, 0.4)),
            (radius / (radius + 12.0), hexa(0x000000, 0.3)),
            (1.0, Color32::TRANSPARENT),
        ],
    )
}

/// Where a knob's meshes are kept: a resting knob's where it rests, and a held one's
/// round the origin, moved to the knob by [`at_knob`]. A held knob follows the thumb,
/// so a mesh kept where it stood would be built again every frame it moves, where
/// moving a copy skips its trigonometry and colours.
fn knob_mesh_place(knob: Pos2, held: bool) -> Pos2 {
    if held { Pos2::ZERO } else { knob }
}

/// `shape`, built at [`knob_mesh_place`], drawn at `knob`.
fn at_knob(painter: &Painter, knob: Pos2, held: bool, shape: Shape) {
    painter.add(if held {
        paint::moved(shape, knob.to_vec2())
    } else {
        shape
    });
}

/// A disc of `radius` filled with a radial gradient centred on `light`, which need not
/// be its centre (`radial-gradient(circle at …)`): `stops` are shares of `reach`, where
/// the gradient ends. Its edge fades over a point, as egui's own shapes do.
pub(super) fn lit_disc(
    context: &egui::Context,
    center: Pos2,
    radius: f32,
    light: Pos2,
    reach: f32,
    stops: &[(f32, Color32)],
) -> Shape {
    let key = paint::key_floats([center.x, center.y, radius, light.x, light.y, reach])
        .chain(paint::key_stops(stops));
    paint::memo_mesh(context, paint::MeshKind::LitDisc, key, || {
        lit_disc_mesh(center, radius, light, reach, stops)
    })
}

/// The mesh of [`lit_disc`].
fn lit_disc_mesh(
    center: Pos2,
    radius: f32,
    light: Pos2,
    reach: f32,
    stops: &[(f32, Color32)],
) -> Mesh {
    const RINGS: u32 = 12;
    const SEGMENTS: u32 = 48;
    const FEATHER: f32 = 1.0;
    let color_at = |point: Pos2| {
        let share = point.distance(light) / reach;
        let mut previous = stops[0];
        for &stop in stops {
            if share <= stop.0 {
                let span = (stop.0 - previous.0).max(f32::EPSILON);
                return paint::mix(previous.1, stop.1, (share - previous.0) / span);
            }
            previous = stop;
        }
        previous.1
    };
    let mut mesh = paint::mesh_with_capacity(
        1 + ((RINGS + 1) * SEGMENTS) as usize,
        ((1 + 2 * RINGS) * SEGMENTS) as usize,
    );
    mesh.colored_vertex(center, color_at(center));
    // The last ring is the feather's outside, its colours gone to nothing.
    for ring in 1..=RINGS + 1 {
        let distance = if ring > RINGS {
            radius + FEATHER / 2.0
        } else {
            (radius - FEATHER / 2.0) * ring as f32 / RINGS as f32
        };
        for segment in 0..SEGMENTS {
            let angle = segment as f32 / SEGMENTS as f32 * std::f32::consts::TAU;
            let direction = vec2(angle.cos(), angle.sin());
            let color = if ring > RINGS {
                Color32::TRANSPARENT
            } else {
                color_at(center + direction * distance)
            };
            mesh.colored_vertex(center + direction * distance, color);
        }
    }
    for segment in 0..SEGMENTS {
        mesh.add_triangle(0, 1 + segment, 1 + (segment + 1) % SEGMENTS);
    }
    for ring in 0..RINGS {
        for segment in 0..SEGMENTS {
            let a = 1 + ring * SEGMENTS + segment;
            let b = 1 + ring * SEGMENTS + (segment + 1) % SEGMENTS;
            mesh.add_triangle(a, b, a + SEGMENTS);
            mesh.add_triangle(b, b + SEGMENTS, a + SEGMENTS);
        }
    }
    mesh
}

/// An inset shade along a disc's top edge (`depth` above zero) or bottom edge (below):
/// `color` at the rim, fading out `depth` in, like a CSS `inset` box shadow moved
/// vertically.
pub(super) fn inner_edge(
    context: &egui::Context,
    center: Pos2,
    radius: f32,
    depth: f32,
    color: Color32,
) -> Shape {
    let key = paint::key_floats([center.x, center.y, radius, depth])
        .chain([u32::from_le_bytes(color.to_array())]);
    paint::memo_mesh(context, paint::MeshKind::InnerEdge, key, || {
        inner_edge_mesh(center, radius, depth, color)
    })
}

/// The mesh of [`inner_edge`].
fn inner_edge_mesh(center: Pos2, radius: f32, depth: f32, color: Color32) -> Mesh {
    const STEPS: u32 = 32;
    let mut mesh = paint::mesh_with_capacity(2 * (STEPS as usize + 1), 2 * STEPS as usize);
    for step in 0..=STEPS {
        let x = radius * (2.0 * step as f32 / STEPS as f32 - 1.0);
        let half = (radius * radius - x * x).max(0.0).sqrt();
        let (rim, inner) = if depth > 0.0 {
            (-half, (depth - half).min(half))
        } else {
            (half, (half + depth).max(-half))
        };
        mesh.colored_vertex(center + vec2(x, rim), color);
        mesh.colored_vertex(center + vec2(x, inner), Color32::TRANSPARENT);
        if step > 0 {
            let base = (step - 1) * 2;
            mesh.add_triangle(base, base + 1, base + 2);
            mesh.add_triangle(base + 1, base + 3, base + 2);
        }
    }
    mesh
}

/// The drive stick's look: a blue knob whose rim lights toward the drive.
const DRIVE_LOOK: StickLook = StickLook {
    glow: 0x6fd2ff,
    light: 0xe8f8ff,
    knob: [0x6f97c4, 0x2b4f7f, 0x12274a],
    sight: false,
};
/// The fire stick's: a gunmetal knob with a gold sight, lit gold toward its aim.
const FIRE_LOOK: StickLook = StickLook {
    glow: 0xffb347,
    light: 0xfff0c8,
    knob: [0x9a8a72, 0x4f4436, 0x221b14],
    sight: true,
};

/// A thumb stick's colours: the rim light's glow and core, the knob face's gradient
/// from its light to its rim, and whether the knob carries a gun sight.
struct StickLook {
    glow: u32,
    light: u32,
    knob: [u32; 3],
    sight: bool,
}

/// The two thumb sticks: the drive stick, and the fire stick, which aims only while
/// dragged out and says so when brought back to cancel its shot.
fn sticks(painter: &Painter, layout: &TouchLayout, input: &TouchInput, first_person: bool) {
    let phone = crate::touch::phone();
    let drive = input.drive.map(|(_, origin)| pos2(origin.0, origin.1));
    stick(
        painter,
        layout.stick,
        drive,
        input.knob,
        &DRIVE_LOOK,
        (!phone).then(|| (stick_tag(layout.stick, false), "DRIVE")),
    );
    let fire = input
        .fire
        .map(|fire| stick_base(layout.fire, pos2(fire.origin.0, fire.origin.1)));
    // Clear the phone's lower rim for the moving knob. Bring the tag back
    // when returning to the landing point cancels the shot.
    let label = (!phone || fire.is_none()).then_some((layout.fire_tag, "FIRE"));
    let (knob, label) = match input.fire {
        Some(fire) if first_person => ((fire.knob.0, 0.0), label),
        Some(fire) if fire.stage == FireStage::Cancelled => {
            (fire.knob, Some((layout.fire_tag, "CANCEL")))
        }
        Some(fire) if fire.stage == FireStage::Aiming => (fire.knob, label),
        _ => ((0.0, 0.0), label),
    };
    stick(painter, layout.fire, fire, knob, &FIRE_LOOK, label);
}

/// One thumb stick in `square`. Held, the base moves under the thumb (`origin`, up to
/// `STICK_ANCHOR_SHIFT` off centre) and the knob follows the finger (`knob`, in stick
/// radii) to the rim.
fn stick(
    painter: &Painter,
    square: Rect,
    origin: Option<Pos2>,
    knob: (f32, f32),
    look: &StickLook,
    tag: Option<(Rect, &str)>,
) {
    let phone = crate::touch::phone();
    let held = origin.is_some();
    let center = square.center();
    let base_radius = square.width() / 2.0 - if phone { PHONE_BASE_INSET } else { BASE_INSET };
    let base = origin.unwrap_or(center);
    // The faint ring round the knob sits at 39% of the way to the base's corner (a
    // `circle` gradient reaches its box's farthest corner), clear of the knob: its 12%
    // light over the navy there.
    let corner = (base_radius - 2.0) * std::f32::consts::SQRT_2 / base_radius;
    painter.add(paint::radial(
        painter.ctx(),
        base,
        Vec2::splat(base_radius),
        &[
            (0.0, hexa(0x0a1730, 0.2)),
            (0.38 * corner, hexa(0x0a1730, 0.38)),
            (0.39 * corner, hexa(0x414f66, 0.46)),
            (0.41 * corner, hexa(0x0a1730, 0.4)),
            (1.0, hexa(0x0a1730, 0.55)),
        ],
    ));
    painter.circle_stroke(
        base,
        base_radius - 1.0,
        Stroke::new(1.0, hexa(0x000000, 0.4)),
    );
    painter.circle_stroke(
        base,
        base_radius,
        Stroke::new(
            2.0,
            if held {
                hexa(0xffffff, 0.7)
            } else {
                // A phone's smaller ring is a touch firmer at the rim.
                hexa(0xdff0ff, if phone { 0.55 } else { 0.4 })
            },
        ),
    );
    if held {
        painter.circle_stroke(
            base,
            base_radius + 3.0,
            Stroke::new(4.0, hexa(0xdff0ff, 0.15)),
        );
    }
    // Four direction ticks inside the rim.
    let tick = hexa(0xbfe2ff, 0.4);
    for (dx, dy) in [(0.0, -1.0), (0.0, 1.0), (-1.0, 0.0), (1.0, 0.0)] {
        let direction = vec2(dx, dy);
        let outer = base + direction * (base_radius - 6.0);
        painter.line_segment([outer, outer - direction * 8.0], Stroke::new(2.0, tick));
    }
    let (x, y) = knob;
    let push = x.hypot(y);
    if push > 0.0 {
        // The rim lights toward the push, brighter the further the knob is pushed.
        let angle = x.atan2(-y);
        let glow = push.min(1.0) * 0.95;
        for (width, color) in [
            (8.0, hexa(look.glow, 0.3 * glow)),
            (3.0, hexa(look.light, glow)),
        ] {
            paint::arc(
                painter,
                base,
                base_radius + 1.0,
                angle - std::f32::consts::FRAC_PI_4,
                std::f32::consts::FRAC_PI_2,
                Stroke::new(width, color),
            );
        }
    }
    let knob = base + vec2(x, y) * STICK_RADIUS / push.max(1.0);
    let context = painter.ctx();
    let place = knob_mesh_place(knob, held);
    at_knob(painter, knob, held, shadow(context, place, KNOB_RADIUS));
    painter.circle_filled(knob, KNOB_RADIUS + 3.0, hexa(0x06102a, 0.4));
    if held {
        painter.circle_filled(knob, KNOB_RADIUS + 8.0, hexa(look.glow, 0.18));
    }
    // A domed glass cap inside its 2 px rim (`circle at 50% 28%` of the face, out to its
    // farthest corner): lit across its upper half, dark only toward the rim, with a
    // light edge along its top and a shade along its bottom.
    let face = KNOB_RADIUS - KNOB_RIM;
    let light = place - vec2(0.0, face * (1.0 - 2.0 * KNOB_LIGHT_TOP));
    let reach = face.hypot(face * (1.0 + (1.0 - 2.0 * KNOB_LIGHT_TOP)));
    let stops = [
        (0.0, hex(look.knob[0])),
        (0.45, hex(look.knob[1])),
        (0.8, hex(look.knob[2])),
    ];
    let cap = lit_disc(context, place, KNOB_RADIUS, light, reach, &stops);
    at_knob(painter, knob, held, cap);
    let (lit, shaded) = (hexa(0xffffff, 0.28), hexa(0x000000, 0.3));
    at_knob(
        painter,
        knob,
        held,
        inner_edge(context, place, face, 3.0, lit),
    );
    at_knob(
        painter,
        knob,
        held,
        inner_edge(context, place, face, -7.0, shaded),
    );
    if look.sight {
        // A gun sight on the knob: a gold ring and four ticks toward its centre.
        let sight = Stroke::new(1.6, if held { GOLD_HOT } else { GOLD });
        painter.circle_stroke(knob, KNOB_GRIP - 3.0, sight);
        for (dx, dy) in [(0.0, -1.0), (0.0, 1.0), (-1.0, 0.0), (1.0, 0.0)] {
            let direction = vec2(dx, dy);
            let outer = knob + direction * (KNOB_GRIP + 2.0);
            painter.line_segment([outer, outer - direction * 9.0], sight);
        }
    } else {
        painter.circle_stroke(knob, KNOB_GRIP, Stroke::new(1.2, hexa(0xffffff, 0.18)));
    }
    painter.circle_stroke(
        knob,
        KNOB_RADIUS - KNOB_RIM / 2.0,
        Stroke::new(KNOB_RIM, if held { Color32::WHITE } else { hex(0xe8f4ff) }),
    );
    let Some((tag, name)) = tag else { return };
    painter.rect_filled(tag, 255, hexa(0x06102a, 0.77));
    painter.rect_stroke(
        tag,
        255,
        Stroke::new(1.0, hexa(0x9fd0ff, 0.2)),
        egui::StrokeKind::Inside,
    );
    paint::text(
        painter,
        tag.center(),
        Align2::CENTER_CENTER,
        name,
        bold_font(12.0),
        hex(0xe6f0fa),
        2.4,
    );
}

/// The mine key of `radius` (a tablet's [`MINE_RADIUS`], a phone's smaller): armed, or
/// its rim refilling while the seconds count down. A smaller key scales its icon and
/// type with it.
fn mine_key(painter: &Painter, art: &Art, center: Pos2, radius: f32, cooldown: f64, ready: f32) {
    let cooling = cooldown > 0.0;
    let scale = radius / MINE_RADIUS;
    let face = MINE_FACE * radius;
    drop_shadow(painter, center, radius);
    painter.circle_filled(center, radius, hexa(0xffffff, 0.12));
    paint::arc(
        painter,
        center,
        radius - 1.5,
        0.0,
        std::f32::consts::TAU * ready,
        Stroke::new(3.0, GOLD),
    );
    if cooling {
        painter.circle_filled(center, face, hex(0x13294a));
        painter.circle_stroke(center, radius - 0.5, Stroke::new(1.0, hexa(0xbfe2ff, 0.27)));
    } else {
        painter.add(paint::radial(
            painter.ctx(),
            center,
            Vec2::splat(face),
            &[(0.0, hex(0x183460)), (1.0, hex(0x0b1a33))],
        ));
        painter.add(paint::radial(
            painter.ctx(),
            center - vec2(0.0, radius * 0.56),
            vec2(radius * 0.6, radius * 0.4),
            &[(0.0, hexa(0xffffff, 0.12)), (1.0, Color32::TRANSPARENT)],
        ));
    }
    let icon = Rect::from_center_size(center - vec2(0.0, 7.0 * scale), Vec2::splat(26.0 * scale));
    if !cooling {
        art.icon(
            painter,
            "mine",
            icon.translate(vec2(0.0, 1.0)),
            hexa(0x000000, 0.55),
        );
    }
    art.icon(
        painter,
        "mine",
        icon,
        if cooling { hex(0x6d84a0) } else { GOLD_HOT },
    );
    let seconds = paint::short(format_args!("{cooldown:.1}s"));
    let label = if cooling { &*seconds } else { "MINE" };
    paint::text(
        painter,
        center + vec2(0.0, 15.0 * scale),
        Align2::CENTER_CENTER,
        label,
        bold_font((12.0 * scale).max(10.0)),
        if cooling {
            hex(0xa1b4c6)
        } else {
            hex(0xe9f2fb)
        },
        1.4,
    );
}

fn zoom_key(painter: &Painter, center: Pos2, label: &str) {
    drop_shadow(painter, center, ZOOM_RADIUS);
    painter.add(paint::radial(
        painter.ctx(),
        center,
        Vec2::splat(ZOOM_RADIUS),
        &[(0.0, hex(0x183460)), (1.0, hex(0x0b1a33))],
    ));
    painter.add(paint::radial(
        painter.ctx(),
        center - vec2(0.0, ZOOM_RADIUS * 0.56),
        vec2(ZOOM_RADIUS * 0.6, ZOOM_RADIUS * 0.4),
        &[(0.0, hexa(0xffffff, 0.12)), (1.0, Color32::TRANSPARENT)],
    ));
    painter.circle_stroke(
        center,
        ZOOM_RADIUS - 1.0,
        Stroke::new(2.0, hexa(0xbfe2ff, 0.3)),
    );
    paint::text(
        painter,
        center,
        Align2::CENTER_CENTER,
        label,
        bold_font(24.0),
        hex(0xe9f2fb),
        0.0,
    );
}

/// How to aim and fire: a tag in the top-left corner, the one corner no HUD and no
/// thumb uses, with a target ring that breathes; under the score where a narrow tablet's
/// score takes that corner. A phone's tighter corner has the tag level with its score;
/// held upright, where the zoom pair takes that corner, under it.
fn fire_hint(context: &egui::Context, painter: &Painter, opacity: f32, first_person: bool) {
    let viewport = context.viewport_rect();
    let content = context.content_rect();
    let (left, top) = if super::hud::score_in_corner(context) {
        (24.0, CORNER_SCORE_HINT_TOP)
    } else if !crate::touch::phone() {
        (24.0, 14.0)
    } else if viewport.height() > viewport.width() {
        (10.0, PHONE_UPRIGHT_HINT_TOP)
    } else {
        (10.0, 6.0)
    };
    let origin = pos2(
        (viewport.left() + left).max(content.left()),
        (viewport.top() + top).max(content.top()),
    );
    let title = paint::galley(
        painter,
        if first_person {
            "HOLD FIRE"
        } else {
            "FIRE STICK"
        },
        bold_font(12.0),
        Color32::WHITE,
        1.4,
        f32::INFINITY,
    );
    let note = paint::galley(
        painter,
        if first_person {
            "Slide sideways to turn"
        } else {
            "Drag to aim, lift to fire"
        },
        egui::FontId::proportional(12.0),
        hex(0xd9e8f6),
        0.0,
        f32::INFINITY,
    );
    let ring = 28.0;
    let text_width = title.size().x.max(note.size().x);
    let size = vec2(6.0 + ring + 9.0 + text_width + 14.0, 38.0);
    let tag = Rect::from_min_size(origin, size);
    let alpha = |color: Color32| color.gamma_multiply(opacity);
    painter.rect_filled(
        tag.translate(vec2(0.0, 6.0)),
        255,
        alpha(hexa(0x000000, 0.25)),
    );
    painter.rect_filled(tag, 255, alpha(hexa(0x06102a, 0.72)));
    painter.rect_stroke(
        tag,
        255,
        Stroke::new(1.0, alpha(hexa(0x9fd0ff, 0.2))),
        egui::StrokeKind::Inside,
    );
    let center = pos2(tag.left() + 6.0 + ring / 2.0, tag.center().y);
    let time = context.input(|input| input.time);
    let pulse = ((time % HINT_PULSE) / HINT_PULSE) as f32;
    painter.circle_stroke(
        center,
        (ring / 2.0 + 1.5) * (1.0 + 0.7 * pulse),
        Stroke::new(2.0, alpha(hexa(0xffffff, 0.7 * (1.0 - pulse)))),
    );
    painter.circle_stroke(
        center,
        (ring - HINT_RING_BORDER) / 2.0,
        Stroke::new(HINT_RING_BORDER, alpha(Color32::WHITE)),
    );
    // The dot sits 7 px inside the ring's 3 px border, in a dark 2 px outline.
    let dot = ring / 2.0 - HINT_RING_BORDER - HINT_DOT_INSET;
    painter.circle_filled(center, dot + 2.0, alpha(hexa(0x06102a, 0.6)));
    painter.circle_filled(center, dot, alpha(GOLD));
    let text_left = center.x + ring / 2.0 + 9.0;
    let title_height = title.size().y;
    painter.galley_with_override_text_color(
        pos2(text_left, tag.center().y - title_height),
        title,
        alpha(Color32::WHITE),
    );
    painter.galley_with_override_text_color(
        pos2(text_left, tag.center().y),
        note,
        alpha(hex(0xd9e8f6)),
    );
    // The ring breathes, so the frame after this one differs.
    context.request_repaint();
}
