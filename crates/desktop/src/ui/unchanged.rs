//! Telling a pass that draws exactly what the last one drew, so the frame loop draws the
//! last tessellation again (and, on WebGPU and natively, skips uploading it) instead of
//! tessellating the same shapes once more. A menu that sits still, and the battle HUD
//! between its refreshes, draw the same shapes frame after frame.
//!
//! The pass itself still runs every frame: the screens read the clock, poll the network
//! and answer input while they lay out, and checks read the AccessKit tree it builds.
//! Only its output is compared, so nothing a screen does can go stale.
//!
//! A pass is recorded as words: everything tessellating its shapes reads, in order (the
//! pixel size, egui's tessellation options and font atlas size, every shape's clip rect,
//! transform and contents). A mesh or galley that something else also holds (a mesh
//! [`super::paint::memo_mesh`] keeps, a galley in egui's text cache) cannot change while
//! it is shared, so it is recorded by its address and held until the next record, which
//! keeps the address from naming anything else meanwhile. One that only its shape holds
//! (a pooled mesh refilled each frame) is recorded by its contents. A shape whose drawing
//! the record cannot describe (a paint callback, a colour computed by a function) makes
//! the pass incomparable, as does a pass that changes a texture (the font atlas, whose
//! size and prepared discs the tessellator reads, among them).

use std::sync::Arc;

use egui::epaint::text::{Glyph, PlacedRow, Row, RowVisuals};
use egui::epaint::{
    Brush, CircleShape, ClippedShape, ColorMode, CubicBezierShape, EllipseShape, PathShape,
    PathStroke, QuadraticBezierShape, RectShape, StrokeKind, TextShape, Vertex,
    tessellator::TessellationOptions,
};
use egui::{Color32, Galley, Mesh, Pos2, Rect, Shape, Stroke, TextureId, Vec2};

/// The last pass's record, which the pass being recorded is compared with and written
/// over as it goes (one copy, not two: a busy screen's pooled meshes take hundreds of KB
/// of words), with the shared meshes and galleys each pass names by address.
#[derive(Default)]
pub struct ShapeRecord {
    words: Vec<u32>,
    /// How many words of `words` the pass being recorded has written.
    at: usize,
    /// Whether every word so far matched the last pass's (which `words` then still holds
    /// past `at`).
    matching: bool,
    meshes: Vec<Arc<Mesh>>,
    last_meshes: Vec<Arc<Mesh>>,
    galleys: Vec<Arc<Galley>>,
    last_galleys: Vec<Arc<Galley>>,
    /// Whether `last` describes the pass before this one completely.
    last_complete: bool,
    /// Passes compared in a row that differed from the one before.
    misses: u32,
    /// Passes left to go unrecorded.
    rest: u32,
}

/// The most passes a screen that changes every frame (Battle Setup's sweeping lights, a
/// room's name tags over moving tanks) goes unrecorded between two recorded in a row,
/// which is how long a screen that then holds still may wait to keep its tessellation.
const LONGEST_REST: u32 = 15;

impl ShapeRecord {
    /// Record `output`, a pass `context` ran: true when it draws exactly what the pass
    /// before it drew, so that pass's tessellation is this one's. The caller tessellates
    /// every pass this is false for.
    ///
    /// After passes that kept differing the record rests, writing nothing, for longer
    /// each time (up to [`LONGEST_REST`]): it costs a little of what tessellating does,
    /// which a screen that changes every frame pays for nothing.
    pub fn same_as_last(&mut self, context: &egui::Context, output: &egui::FullOutput) -> bool {
        (self.at, self.matching) = (0, true);
        let complete = if self.rest > 0 {
            self.rest -= 1;
            false
        } else {
            output.textures_delta.is_empty() && self.write_pass(context, output)
        };
        let compared = complete && self.last_complete;
        let same = compared && self.matching && self.at == self.words.len();
        self.words.truncate(self.at);
        if same {
            self.misses = 0;
        } else if compared {
            self.misses += 1;
            if self.misses >= 2 {
                self.rest = (1 << (self.misses - 2).min(4)).min(LONGEST_REST);
            }
        }
        std::mem::swap(&mut self.meshes, &mut self.last_meshes);
        std::mem::swap(&mut self.galleys, &mut self.last_galleys);
        // The record before this one is done with: what it held may go. (Both were held
        // while this one was written, so no address it names could be reused.)
        self.meshes.clear();
        self.galleys.clear();
        self.last_complete = complete;
        same
    }

    /// The bytes the record's words take (`frame_cost.rs` reports it).
    #[cfg(test)]
    pub fn word_bytes(&self) -> usize {
        self.words.capacity() * size_of::<u32>()
    }

    /// Record `words`: compared with the last pass's while they match, written over it
    /// from the first that does not.
    fn put(&mut self, words: &[u32]) {
        let end = self.at + words.len();
        if self.matching {
            if self.words.get(self.at..end) == Some(words) {
                self.at = end;
                return;
            }
            self.matching = false;
            self.words.truncate(self.at);
        }
        self.words.extend_from_slice(words);
        self.at = end;
    }

    fn word(&mut self, word: u32) {
        self.put(&[word]);
    }

    fn float(&mut self, value: f32) {
        self.word(value.to_bits());
    }

    fn floats<const N: usize>(&mut self, values: [f32; N]) {
        self.put(&values.map(f32::to_bits));
    }

    fn flag(&mut self, value: bool) {
        self.word(u32::from(value));
    }

    fn length(&mut self, length: usize) {
        self.word(length as u32);
    }

    fn address<T>(&mut self, pointer: *const T) {
        let address = pointer as usize as u64;
        self.put(&[address as u32, (address >> 32) as u32]);
    }

    fn pos(&mut self, pos: Pos2) {
        self.floats([pos.x, pos.y]);
    }

    fn vec(&mut self, vec: Vec2) {
        self.floats([vec.x, vec.y]);
    }

    fn rect(&mut self, rect: Rect) {
        self.floats([rect.min.x, rect.min.y, rect.max.x, rect.max.y]);
    }

    fn color(&mut self, color: Color32) {
        self.word(u32::from_le_bytes(color.to_array()));
    }

    fn texture(&mut self, texture: TextureId) {
        let (kind, id) = match texture {
            TextureId::Managed(id) => (0, id),
            TextureId::User(id) => (1, id),
        };
        self.put(&[kind, id as u32, (id >> 32) as u32]);
    }

    fn stroke(&mut self, stroke: Stroke) {
        let Stroke { width, color } = stroke;
        self.float(width);
        self.color(color);
    }

    fn stroke_kind(&mut self, kind: StrokeKind) {
        self.word(match kind {
            StrokeKind::Inside => 0,
            StrokeKind::Middle => 1,
            StrokeKind::Outside => 2,
        });
    }

    /// False for a colour computed by a function, which no record describes.
    fn path_stroke(&mut self, stroke: &PathStroke) -> bool {
        let PathStroke { width, color, kind } = stroke;
        self.float(*width);
        self.stroke_kind(*kind);
        match color {
            ColorMode::Solid(color) => {
                self.color(*color);
                true
            }
            ColorMode::UV(_) => false,
        }
    }

    /// Write the pass; false when part of it cannot be recorded.
    fn write_pass(&mut self, context: &egui::Context, output: &egui::FullOutput) -> bool {
        self.float(output.pixels_per_point);
        let options = context.tessellation_options(|options| *options);
        self.options(&options);
        let [width, height] = context.fonts(|fonts| fonts.font_image_size());
        self.length(width);
        self.length(height);
        self.length(output.shapes.len());
        output.shapes.iter().all(|clipped| self.clipped(clipped))
    }

    fn options(&mut self, options: &TessellationOptions) {
        let TessellationOptions {
            feathering,
            feathering_size_in_pixels,
            coarse_tessellation_culling,
            prerasterized_discs,
            round_text_to_pixels,
            round_line_segments_to_pixels,
            round_rects_to_pixels,
            debug_paint_clip_rects,
            debug_paint_text_rects,
            debug_ignore_clip_rects,
            bezier_tolerance,
            epsilon,
            parallel_tessellation,
            validate_meshes,
        } = *options;
        for flag in [
            feathering,
            coarse_tessellation_culling,
            prerasterized_discs,
            round_text_to_pixels,
            round_line_segments_to_pixels,
            round_rects_to_pixels,
            debug_paint_clip_rects,
            debug_paint_text_rects,
            debug_ignore_clip_rects,
            parallel_tessellation,
            validate_meshes,
        ] {
            self.flag(flag);
        }
        self.floats([feathering_size_in_pixels, bezier_tolerance, epsilon]);
    }

    fn clipped(&mut self, clipped: &ClippedShape) -> bool {
        let ClippedShape {
            clip_rect,
            shape,
            transform_after_tessellation: transform,
        } = clipped;
        self.rect(*clip_rect);
        self.vec(transform.translation);
        self.float(transform.scaling);
        self.shape(shape)
    }

    fn shape(&mut self, shape: &Shape) -> bool {
        match shape {
            Shape::Noop => {
                self.word(0);
                true
            }
            Shape::Vec(shapes) => {
                self.word(1);
                self.length(shapes.len());
                shapes.iter().all(|shape| self.shape(shape))
            }
            Shape::Circle(circle) => {
                let CircleShape {
                    center,
                    radius,
                    fill,
                    stroke,
                } = circle;
                self.word(2);
                self.pos(*center);
                self.float(*radius);
                self.color(*fill);
                self.stroke(*stroke);
                true
            }
            Shape::Ellipse(ellipse) => {
                let EllipseShape {
                    center,
                    radius,
                    fill,
                    stroke,
                    angle,
                } = ellipse;
                self.word(3);
                self.pos(*center);
                self.vec(*radius);
                self.color(*fill);
                self.stroke(*stroke);
                self.float(*angle);
                true
            }
            Shape::LineSegment { points, stroke } => {
                self.word(4);
                points.iter().for_each(|point| self.pos(*point));
                self.stroke(*stroke);
                true
            }
            Shape::Path(path) => {
                let PathShape {
                    points,
                    closed,
                    fill,
                    stroke,
                } = path;
                self.word(5);
                self.length(points.len());
                points.iter().for_each(|point| self.pos(*point));
                self.flag(*closed);
                self.color(*fill);
                self.path_stroke(stroke)
            }
            Shape::Band(band) => {
                let egui::epaint::BandShape {
                    points,
                    fill,
                    stroke,
                    stroke_kind,
                    angle,
                } = band;
                self.word(6);
                self.length(points.len());
                for point in points {
                    let egui::epaint::BandPoint { x, y } = *point;
                    self.floats([x, y.min, y.max]);
                }
                self.color(*fill);
                self.stroke(*stroke);
                self.stroke_kind(*stroke_kind);
                self.float(*angle);
                true
            }
            Shape::Rect(rect) => {
                self.word(7);
                self.rect_shape(rect);
                true
            }
            Shape::Text(text) => {
                self.word(8);
                self.text(text);
                true
            }
            Shape::Mesh(mesh) => {
                self.word(9);
                if Arc::strong_count(mesh) > 1 || Arc::weak_count(mesh) > 0 {
                    // Shared, so it cannot change while the record holds it.
                    self.word(1);
                    self.address(Arc::as_ptr(mesh));
                    self.meshes.push(Arc::clone(mesh));
                } else {
                    self.word(0);
                    self.mesh(mesh);
                }
                true
            }
            Shape::QuadraticBezier(bezier) => {
                let QuadraticBezierShape {
                    points,
                    closed,
                    fill,
                    stroke,
                } = bezier;
                self.word(10);
                points.iter().for_each(|point| self.pos(*point));
                self.flag(*closed);
                self.color(*fill);
                self.path_stroke(stroke)
            }
            Shape::CubicBezier(bezier) => {
                let CubicBezierShape {
                    points,
                    closed,
                    fill,
                    stroke,
                } = bezier;
                self.word(11);
                points.iter().for_each(|point| self.pos(*point));
                self.flag(*closed);
                self.color(*fill);
                self.path_stroke(stroke)
            }
            // What a callback draws is its own.
            Shape::Callback(_) => false,
        }
    }

    fn rect_shape(&mut self, shape: &RectShape) {
        let RectShape {
            rect,
            corner_radius,
            fill,
            stroke,
            stroke_kind,
            round_to_pixels,
            blur_width,
            brush,
            angle,
        } = shape;
        let egui::CornerRadius { nw, ne, sw, se } = *corner_radius;
        self.rect(*rect);
        self.word(u32::from_le_bytes([nw, ne, sw, se]));
        self.color(*fill);
        self.stroke(*stroke);
        self.stroke_kind(*stroke_kind);
        self.word(match round_to_pixels {
            None => 0,
            Some(false) => 1,
            Some(true) => 2,
        });
        self.float(*blur_width);
        match brush.as_deref() {
            None => self.word(0),
            Some(Brush {
                fill_texture_id,
                uv,
            }) => {
                self.word(1);
                self.texture(*fill_texture_id);
                self.rect(*uv);
            }
        }
        self.float(*angle);
    }

    fn mesh(&mut self, mesh: &Mesh) {
        let Mesh {
            indices,
            vertices,
            texture_id,
        } = mesh;
        self.texture(*texture_id);
        self.length(indices.len());
        self.put(indices);
        self.length(vertices.len());
        for vertex in vertices {
            let Vertex { pos, uv, color } = *vertex;
            self.put(&[
                pos.x.to_bits(),
                pos.y.to_bits(),
                uv.x.to_bits(),
                uv.y.to_bits(),
                u32::from_le_bytes(color.to_array()),
            ]);
        }
    }

    fn text(&mut self, text: &TextShape) {
        let TextShape {
            pos,
            galley,
            underline,
            fallback_color,
            override_text_color,
            opacity_factor,
            angle,
        } = text;
        self.pos(*pos);
        self.stroke(*underline);
        self.color(*fallback_color);
        match override_text_color {
            None => self.word(0),
            Some(color) => {
                self.word(1);
                self.color(*color);
            }
        }
        self.floats([*opacity_factor, *angle]);
        if Arc::strong_count(galley) > 1 || Arc::weak_count(galley) > 0 {
            // Shared (egui's text cache holds it), so it cannot change while held.
            self.word(1);
            self.address(Arc::as_ptr(galley));
            self.galleys.push(Arc::clone(galley));
        } else {
            // A copy scaled on a transformed layer, refilled from frame to frame.
            self.word(0);
            self.galley(galley);
        }
    }

    /// A galley's contents as tessellation reads them. Its layout job is held by the
    /// galley's address, as egui's cache shares it.
    fn galley(&mut self, galley: &Galley) {
        let Galley {
            job,
            rows,
            elided,
            rect,
            mesh_bounds,
            num_vertices,
            num_indices,
            pixels_per_point,
            ..
        } = galley;
        self.flag(job.is_empty());
        self.flag(*elided);
        self.rect(*rect);
        self.rect(*mesh_bounds);
        self.length(*num_vertices);
        self.length(*num_indices);
        self.float(*pixels_per_point);
        self.length(rows.len());
        for placed in rows {
            let PlacedRow {
                pos,
                row,
                ends_with_newline,
            } = placed;
            self.pos(*pos);
            self.flag(*ends_with_newline);
            self.row(row);
        }
    }

    fn row(&mut self, row: &Row) {
        let Row {
            glyphs,
            size,
            visuals,
            ..
        } = row;
        let RowVisuals {
            mesh,
            mesh_bounds,
            glyph_index_start,
            glyph_vertex_range,
        } = visuals;
        self.vec(*size);
        self.mesh(mesh);
        self.rect(*mesh_bounds);
        self.length(*glyph_index_start);
        self.length(glyph_vertex_range.start);
        self.length(glyph_vertex_range.end);
        self.length(glyphs.len());
        for glyph in glyphs {
            self.glyph(glyph);
        }
    }

    fn glyph(&mut self, glyph: &Glyph) {
        let Glyph {
            chr,
            pos,
            advance_width,
            line_height,
            font_ascent,
            font_height,
            font_face_ascent,
            font_face_height,
            uv_rect,
            is_color,
            first_vertex,
            ..
        } = *glyph;
        // egui does not name the type of a glyph's place in the atlas.
        let (offset, size, min, max) = (uv_rect.offset, uv_rect.size, uv_rect.min, uv_rect.max);
        self.word(u32::from(chr));
        self.pos(pos);
        self.floats([
            advance_width,
            line_height,
            font_ascent,
            font_height,
            font_face_ascent,
            font_face_height,
        ]);
        self.vec(offset);
        self.vec(size);
        self.put(&[
            u32::from(min[0]) | u32::from(min[1]) << 16,
            u32::from(max[0]) | u32::from(max[1]) << 16,
        ]);
        self.flag(is_color);
        self.word(first_vertex);
    }
}

#[cfg(test)]
mod tests {
    use egui::{LayerId, Painter, pos2, vec2};

    use super::*;
    use crate::ui::paint;

    /// Run a pass drawing `draw` on the background layer: whether it drew what the pass
    /// before it drew.
    fn pass(context: &egui::Context, record: &mut ShapeRecord, draw: impl Fn(&Painter)) -> bool {
        let (mut output, same) = paint::run_recorded_pass(
            context,
            egui::RawInput::default(),
            Some(record),
            |context| draw(&context.layer_painter(LayerId::background())),
        );
        // No GPU here to take the font atlas.
        output.textures_delta.clear();
        same
    }

    const STOPS: [(f32, Color32); 2] = [(0.0, Color32::RED), (1.0, Color32::BLUE)];

    /// A screen of text, a rect, a kept mesh and a pooled one, in `glow`.
    fn screen(text: &'static str, glow: Color32) -> impl Fn(&Painter) {
        move |painter| {
            painter.text(
                pos2(10.0, 10.0),
                egui::Align2::LEFT_TOP,
                text,
                egui::FontId::proportional(14.0),
                Color32::WHITE,
            );
            painter.rect_filled(
                Rect::from_min_size(pos2(5.0, 40.0), vec2(30.0, 8.0)),
                2,
                glow,
            );
            painter.add(paint::radial(
                painter.ctx(),
                pos2(50.0, 50.0),
                vec2(9.0, 9.0),
                &STOPS,
            ));
            painter.add(paint::frame_radial(
                pos2(80.0, 50.0),
                vec2(9.0, 9.0),
                &[(0.0, glow), (1.0, Color32::TRANSPARENT)],
            ));
        }
    }

    #[test]
    fn a_pass_that_draws_the_same_shapes_keeps_the_last_tessellation() {
        let context = egui::Context::default();
        let mut record = ShapeRecord::default();
        // The first pass fills the font atlas, so the next has nothing to compare with.
        assert!(!pass(&context, &mut record, screen("KILLS", Color32::GOLD)));
        assert!(!pass(&context, &mut record, screen("KILLS", Color32::GOLD)));
        assert!(pass(&context, &mut record, screen("KILLS", Color32::GOLD)));
        assert!(pass(&context, &mut record, screen("KILLS", Color32::GOLD)));
        // A pooled mesh refilled in other colours, and a rect's fill.
        assert!(!pass(
            &context,
            &mut record,
            screen("KILLS", Color32::GREEN)
        ));
        assert!(pass(&context, &mut record, screen("KILLS", Color32::GREEN)));
        // Other text (its glyphs already in the atlas).
        assert!(!pass(
            &context,
            &mut record,
            screen("SKILL", Color32::GREEN)
        ));
        assert!(pass(&context, &mut record, screen("SKILL", Color32::GREEN)));
    }

    #[test]
    fn a_pass_that_draws_only_the_start_of_the_last_one_is_drawn_afresh() {
        let context = egui::Context::default();
        let mut record = ShapeRecord::default();
        let circles = |count: usize| {
            move |painter: &Painter| {
                for index in 0..count {
                    painter.circle_filled(pos2(10.0 * index as f32, 20.0), 4.0, Color32::GOLD);
                }
            }
        };
        // The first pass fills the font atlas, so the next has nothing to compare with.
        pass(&context, &mut record, circles(3));
        pass(&context, &mut record, circles(3));
        assert!(pass(&context, &mut record, circles(3)));
        // Every word matches the last pass's as far as it goes, but it ends sooner.
        assert!(!pass(&context, &mut record, circles(2)));
        assert!(pass(&context, &mut record, circles(2)));
        assert!(!pass(&context, &mut record, circles(3)));
        assert!(pass(&context, &mut record, circles(3)));
    }

    #[test]
    fn a_shared_mesh_is_named_by_its_address_and_held_until_the_next_record() {
        let context = egui::Context::default();
        let mut record = ShapeRecord::default();
        let kept = Arc::new(paint::radial_mesh(pos2(5.0, 5.0), vec2(4.0, 4.0), &STOPS));
        let draw = |mesh: &Arc<Mesh>| {
            let mesh = Arc::clone(mesh);
            move |painter: &Painter| {
                painter.add(Shape::Mesh(Arc::clone(&mesh)));
            }
        };
        pass(&context, &mut record, draw(&kept));
        pass(&context, &mut record, draw(&kept));
        assert!(pass(&context, &mut record, draw(&kept)));
        // Held, so its address can name no other mesh before the next record.
        assert_eq!(Arc::strong_count(&kept), 2);
        // An equal mesh elsewhere is another mesh to the record: drawn afresh.
        let copy = Arc::new((*kept).clone());
        assert!(!pass(&context, &mut record, draw(&copy)));
        assert_eq!(Arc::strong_count(&kept), 1);
    }

    #[test]
    fn a_paint_callback_is_drawn_afresh_every_frame() {
        let context = egui::Context::default();
        let mut record = ShapeRecord::default();
        let callback = |painter: &Painter| {
            painter.add(egui::PaintCallback {
                rect: Rect::from_min_size(pos2(0.0, 0.0), vec2(4.0, 4.0)),
                callback: Arc::new(0_u8),
            });
        };
        for _ in 0..4 {
            assert!(!pass(&context, &mut record, callback));
        }
    }

    #[test]
    fn a_screen_that_keeps_changing_is_recorded_less_often_and_kept_once_still() {
        let context = egui::Context::default();
        let mut record = ShapeRecord::default();
        let circle = |x: f32| {
            move |painter: &Painter| {
                painter.circle_filled(pos2(x, 20.0), 6.0, Color32::GOLD);
            }
        };
        let mut rested = 0;
        for frame in 0..200 {
            assert!(!pass(&context, &mut record, circle(frame as f32)));
            assert!(record.rest <= LONGEST_REST);
            rested += u32::from(record.rest > 0);
        }
        assert!(rested > 150, "rested {rested} of 200 passes");
        // Still: kept within a rest and the two passes recorded after it.
        let still = (0..LONGEST_REST + 2)
            .position(|_| pass(&context, &mut record, circle(500.0)))
            .expect("a still screen keeps its tessellation");
        assert!(still <= LONGEST_REST as usize + 1);
        assert_eq!(record.misses, 0);
    }
}
