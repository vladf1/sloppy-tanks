//! The menus and HUD: egui laid out each frame from the window's input, then drawn
//! over the renderer's frame in the same window texture before it is shown: with
//! egui-wgpu on the renderer's wgpu device (natively, and on the browser's WebGPU), or
//! with egui_glow on its WebGL2 context (the page's `webgl` build).

use std::sync::Arc;

#[cfg(not(feature = "webgl"))]
use egui_wgpu::ScreenDescriptor;
use sloppy_render::gpu::Renderer;
#[cfg(not(feature = "webgl"))]
use sloppy_render::wgpu;
use winit::event::WindowEvent;
use winit::window::Window;

#[cfg(not(feature = "webgl"))]
type Painter = egui_wgpu::Renderer;
#[cfg(feature = "webgl")]
type Painter = egui_glow::Painter;

/// The painter on the renderer's device.
#[cfg(not(feature = "webgl"))]
fn painter(renderer: &Renderer) -> Result<Painter, String> {
    let (device, _) = renderer.device();
    Ok(egui_wgpu::Renderer::new(
        device,
        renderer.surface_format(),
        Default::default(),
    ))
}

/// The painter on the renderer's WebGL2 context, through a glow handle of its own.
#[cfg(feature = "webgl")]
#[expect(
    clippy::arc_with_non_send_sync,
    reason = "egui_glow takes its context in an Arc; a page has one thread"
)]
fn painter(renderer: &Renderer) -> Result<Painter, String> {
    let gl = egui_glow::glow::Context::from_webgl2_context(renderer.webgl_context());
    egui_glow::Painter::new(Arc::new(gl), "", None, false).map_err(|error| error.to_string())
}

/// A page's decoded image waiting for the overlay of its screens' context to upload it,
/// then the texture it became. Its pixels stay in the browser until they go to the GPU,
/// never through the Wasm heap, where Battle Setup's 1920×800 tank sheet kept 6 MB for
/// good. The texture holds the bytes egui would upload for the image (premultiplied as
/// `assets::decode` leaves them) and samples as its own textures do.
#[cfg(target_arch = "wasm32")]
pub struct Upload(std::rc::Rc<std::cell::Cell<Option<Option<egui::TextureId>>>>);

#[cfg(target_arch = "wasm32")]
impl Upload {
    /// The texture once uploaded, `Some(None)` if it could not be.
    pub fn texture(&self) -> Option<Option<egui::TextureId>> {
        self.0.get()
    }
}

#[cfg(target_arch = "wasm32")]
struct PendingUpload {
    context: egui::Context,
    image: web_sys::ImageBitmap,
    upload: std::rc::Weak<std::cell::Cell<Option<Option<egui::TextureId>>>>,
}

#[cfg(target_arch = "wasm32")]
thread_local! {
    static UPLOADS: std::cell::RefCell<Vec<PendingUpload>> = const {
        std::cell::RefCell::new(Vec::new())
    };
}

/// Give `image` to the overlay drawing `context` to upload at its next frame.
#[cfg(target_arch = "wasm32")]
pub fn upload(context: &egui::Context, image: web_sys::ImageBitmap) -> Upload {
    let upload = std::rc::Rc::default();
    UPLOADS.with_borrow_mut(|uploads| {
        uploads.push(PendingUpload {
            context: context.clone(),
            image,
            upload: std::rc::Rc::downgrade(&upload),
        });
    });
    context.request_repaint();
    Upload(upload)
}

/// The images waiting for `context`'s overlay, taken.
#[cfg(target_arch = "wasm32")]
fn take_uploads(context: &egui::Context) -> Vec<PendingUpload> {
    UPLOADS.with_borrow_mut(|uploads| {
        uploads
            .extract_if(.., |pending| pending.context == *context)
            .collect()
    })
}

/// Upload `context`'s waiting images on the WebGPU device and register them with
/// `painter`, keeping each texture in `textures`.
#[cfg(all(target_arch = "wasm32", not(feature = "webgl")))]
fn upload_images(
    context: &egui::Context,
    painter: &mut Painter,
    textures: &mut Vec<wgpu::Texture>,
    device: &wgpu::Device,
    queue: &wgpu::Queue,
) {
    for pending in take_uploads(context) {
        let image = pending.image;
        if let Some(upload) = pending.upload.upgrade() {
            let size = wgpu::Extent3d {
                width: image.width(),
                height: image.height(),
                depth_or_array_layers: 1,
            };
            // egui-wgpu's own textures' format, and its sampler for `TextureOptions::LINEAR`.
            let texture = device.create_texture(&wgpu::TextureDescriptor {
                label: Some("overlay image"),
                size,
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format: wgpu::TextureFormat::Rgba8Unorm,
                usage: wgpu::TextureUsages::TEXTURE_BINDING
                    | wgpu::TextureUsages::COPY_DST
                    | wgpu::TextureUsages::RENDER_ATTACHMENT,
                view_formats: &[],
            });
            queue.copy_external_image_to_texture(
                &wgpu::CopyExternalImageSourceInfo {
                    source: wgpu::ExternalImageSource::ImageBitmap(image.clone()),
                    origin: wgpu::Origin2d::ZERO,
                    flip_y: false,
                },
                wgpu::CopyExternalImageDestInfo {
                    texture: &texture,
                    mip_level: 0,
                    origin: wgpu::Origin3d::ZERO,
                    aspect: wgpu::TextureAspect::All,
                    color_space: wgpu::PredefinedColorSpace::Srgb,
                    premultiplied_alpha: false,
                },
                size,
            );
            let view = texture.create_view(&wgpu::TextureViewDescriptor::default());
            let id = painter.register_native_texture(device, &view, wgpu::FilterMode::Linear);
            textures.push(texture);
            upload.set(Some(Some(id)));
            context.request_repaint();
        }
        image.close();
    }
}

/// Upload `context`'s waiting images on `painter`'s WebGL2 context and register them,
/// during a canvas frame (`Renderer::present`'s overlay, which leaves uploads unflipped
/// and the renderer's state to be reclaimed after).
#[cfg(feature = "webgl")]
fn upload_images(context: &egui::Context, painter: &mut Painter) {
    use egui_glow::glow::{self, HasContext};
    for pending in take_uploads(context) {
        let image = pending.image;
        if let Some(upload) = pending.upload.upgrade() {
            let gl = painter.gl().clone();
            // egui_glow's own textures' format and parameters for `TextureOptions::LINEAR`.
            let texture = unsafe { gl.create_texture() }
                .ok()
                .inspect(|&texture| unsafe {
                    gl.bind_texture(glow::TEXTURE_2D, Some(texture));
                    for (parameter, value) in [
                        (glow::TEXTURE_MAG_FILTER, glow::LINEAR),
                        (glow::TEXTURE_MIN_FILTER, glow::LINEAR),
                        (glow::TEXTURE_WRAP_S, glow::CLAMP_TO_EDGE),
                        (glow::TEXTURE_WRAP_T, glow::CLAMP_TO_EDGE),
                    ] {
                        gl.tex_parameter_i32(glow::TEXTURE_2D, parameter, value as i32);
                    }
                    gl.tex_image_2d_with_image_bitmap(
                        glow::TEXTURE_2D,
                        0,
                        glow::RGBA8 as i32,
                        glow::RGBA,
                        glow::UNSIGNED_BYTE,
                        &image,
                    );
                });
            upload.set(Some(
                texture.map(|texture| painter.register_native_texture(texture)),
            ));
            context.request_repaint();
        }
        image.close();
    }
}

/// One frame of laid-out UI, ready to draw: the overlay's tessellation and these texture
/// changes.
pub struct Painted {
    textures: egui::TexturesDelta,
    pixels_per_point: f32,
    /// The pass drew exactly what the last one drew.
    pub same: bool,
    /// How long until egui wants the next pass (`Duration::MAX`: until an event).
    pub repaint_after: std::time::Duration,
}

pub struct Overlay {
    pub context: egui::Context,
    input: egui_winit::State,
    painter: Painter,
    window: Arc<Window>,
    /// The last pass's shapes, to tell a pass that draws the same ones.
    record: crate::ui::unchanged::ShapeRecord,
    /// The last tessellated pass, drawn again while the passes draw the same shapes.
    primitives: Vec<egui::ClippedPrimitive>,
    /// The screen `primitives` were last uploaded for, while the painter's buffers
    /// still hold them.
    #[cfg(not(feature = "webgl"))]
    uploaded: Option<([u32; 2], f32)>,
    /// The browser's text entry under egui's text fields (`text_entry.rs`).
    #[cfg(target_arch = "wasm32")]
    text_entry: Option<crate::text_entry::TextEntry>,
    /// The mouse's last position, in points, where its button lets go.
    #[cfg(target_arch = "wasm32")]
    pointer: Option<egui::Pos2>,
    /// The textures of the images it uploaded (`upload`), which its painter only views.
    #[cfg(all(target_arch = "wasm32", not(feature = "webgl")))]
    images: Vec<wgpu::Texture>,
}

impl Overlay {
    /// The overlay over `renderer`'s frames. In a page the canvas then shows each frame
    /// once the overlay has drawn over it, not as soon as the scene is drawn.
    pub fn new(window: Arc<Window>, renderer: &mut Renderer) -> Result<Self, String> {
        #[cfg(target_arch = "wasm32")]
        renderer.present_late();
        let context = egui::Context::default();
        crate::ui::theme::install(&context);
        // A page's system is its browser's to say: Cmd is a Mac's command key (egui-winit
        // reads it for the canvas's shortcuts, the text entry for its own).
        #[cfg(target_arch = "wasm32")]
        let mac = {
            let agent = web_sys::window()
                .and_then(|window| window.navigator().user_agent().ok())
                .unwrap_or_default();
            let os = egui::os::OperatingSystem::from_user_agent(&agent);
            context.set_os(os);
            os.is_mac()
        };
        // Checks find widgets by their labels in egui's AccessKit tree.
        if crate::automation::enabled() {
            context.enable_accesskit();
        }
        let input = egui_winit::State::new(
            context.clone(),
            egui::ViewportId::ROOT,
            &window,
            Some(window.scale_factor() as f32),
            None,
            None,
        );
        let painter = painter(renderer)?;
        #[cfg(target_arch = "wasm32")]
        let text_entry = {
            use winit::platform::web::WindowExtWebSys;
            window
                .canvas()
                .and_then(|canvas| crate::text_entry::TextEntry::new(canvas, mac))
        };
        Ok(Self {
            context,
            input,
            painter,
            window,
            record: Default::default(),
            primitives: Vec::new(),
            #[cfg(not(feature = "webgl"))]
            uploaded: None,
            #[cfg(target_arch = "wasm32")]
            text_entry,
            #[cfg(target_arch = "wasm32")]
            pointer: None,
            #[cfg(all(target_arch = "wasm32", not(feature = "webgl")))]
            images: Vec::new(),
        })
    }

    /// Hand a window event to egui; true when egui used it (a click on a button, typing
    /// in a field), so the game should not see it.
    ///
    /// While the cursor is locked for first person the hidden pointer stays parked
    /// wherever it was, so `pointer` is false and egui sees no pointer events: a
    /// click there is a shot, as on the page under pointer lock. While the battle has
    /// the keyboard `keys` is false: a HUD button that took focus would otherwise
    /// swallow the drive keys, Space and Esc.
    pub fn event(&mut self, event: &WindowEvent, pointer: bool, keys: bool) -> bool {
        let skipped = match event {
            WindowEvent::CursorMoved { .. }
            | WindowEvent::CursorEntered { .. }
            | WindowEvent::CursorLeft { .. }
            | WindowEvent::MouseInput { .. }
            | WindowEvent::MouseWheel { .. } => !pointer,
            WindowEvent::KeyboardInput { .. } | WindowEvent::Ime(_) => !keys,
            _ => false,
        };
        #[cfg(target_arch = "wasm32")]
        if let Some(entry) = &self.text_entry {
            // What a text field's element heard came first.
            entry.hand_over(self.input.egui_input_mut());
            // The canvas handing the keys to the element is not the page losing focus:
            // egui would hide the field's caret and let go of its held keys.
            if matches!(event, WindowEvent::Focused(false)) && entry.has_focus() {
                return false;
            }
        }
        let consumed = !skipped && self.input.on_window_event(&self.window, event).consumed;
        #[cfg(target_arch = "wasm32")]
        if !skipped {
            self.focus_text_on_release(event);
        }
        consumed
    }

    /// A press let go on a text field: its element takes the page's focus inside the
    /// browser's gesture, the only time iOS brings up its keyboard for it (the frame's
    /// focus comes too late there).
    #[cfg(target_arch = "wasm32")]
    fn focus_text_on_release(&mut self, event: &WindowEvent) {
        use winit::event::{ElementState, MouseButton, TouchPhase};
        let scale = self.window.scale_factor();
        let point = |position: winit::dpi::PhysicalPosition<f64>| {
            let logical = position.to_logical::<f32>(scale);
            egui::pos2(logical.x, logical.y)
        };
        let released = match event {
            WindowEvent::CursorMoved { position, .. } => {
                self.pointer = Some(point(*position));
                None
            }
            WindowEvent::MouseInput {
                state: ElementState::Released,
                button: MouseButton::Left,
                ..
            } => self.pointer,
            WindowEvent::Touch(touch) if touch.phase == TouchPhase::Ended => {
                Some(point(touch.location))
            }
            _ => None,
        };
        if let (Some(point), Some(entry)) = (released, &self.text_entry)
            && crate::text_entry::field_at(&self.context, point)
        {
            entry.focus();
        }
    }

    /// Whether egui wants the pointer (it is over a window or a widget).
    pub fn wants_pointer(&self) -> bool {
        self.context.egui_wants_pointer_input() || self.context.is_pointer_over_egui()
    }

    /// Whether a text field has the keyboard (typing a name or a room code).
    pub fn typing(&self) -> bool {
        self.context.text_edit_focused()
    }

    /// Lay out this frame's UI with `build`, on the window's size in points as the
    /// engines take it. A pass that draws exactly the shapes the last one drew keeps the
    /// last tessellation (`ui/unchanged.rs`).
    pub fn run(&mut self, build: impl FnMut(&egui::Context)) -> Painted {
        #[cfg(target_arch = "wasm32")]
        if let Some(entry) = &self.text_entry {
            entry.before_pass(&self.context, self.input.egui_input_mut());
        }
        let mut input = self.input.take_egui_input(&self.window);
        #[cfg(target_os = "ios")]
        if let Some(insets) = crate::ios::safe_area_insets(&self.window) {
            input.safe_area_insets = Some(insets);
        }
        let (width, height, scale) = crate::app::css_size(&self.window);
        input.screen_rect = Some(egui::Rect::from_min_size(
            egui::Pos2::ZERO,
            egui::vec2(width as f32, height as f32),
        ));
        // Rasterise text and shapes at the canvas's ratio, which a 3x phone's caps, so
        // nothing is drawn finer only to be shrunk.
        let canvas_ratio =
            scale.min(sloppy_render::presentation::view_settings::CAMERA.max_canvas_pixel_ratio);
        if let Some(viewport) = input.viewports.get_mut(&input.viewport_id) {
            viewport.native_pixels_per_point = Some(canvas_ratio as f32);
        }
        let (mut output, same) = crate::ui::paint::run_recorded_pass(
            &self.context,
            input,
            Some(&mut self.record),
            build,
        );
        if let Some(update) = output.platform_output.accesskit_update.take() {
            crate::automation::seen(&self.context, &update);
        }
        #[cfg(target_arch = "wasm32")]
        if let Some(entry) = &mut self.text_entry {
            entry.after_pass(&self.context, &mut output.platform_output);
        }
        self.input
            .handle_platform_output(&self.window, output.platform_output);
        if !same {
            // Freed first, so the page's heap never holds two passes' tessellations.
            self.primitives = Vec::new();
            self.primitives = self
                .context
                .tessellate(output.shapes, output.pixels_per_point);
            #[cfg(not(feature = "webgl"))]
            {
                self.uploaded = None;
            }
        }
        Painted {
            textures: output.textures_delta,
            pixels_per_point: output.pixels_per_point,
            same,
            repaint_after: output
                .viewport_output
                .get(&egui::ViewportId::ROOT)
                .map_or(std::time::Duration::ZERO, |viewport| viewport.repaint_delay),
        }
    }

    /// The frame's pixels per point of egui's: the window texture can be smaller than
    /// the window (the renderer caps its pixel ratio), so egui's points map to the
    /// texture's own pixels.
    fn pixels_per_point(&self, target_width: u32, painted: &Painted) -> f32 {
        let (width, _, _) = crate::app::css_size(&self.window);
        if width > 0.0 {
            target_width as f32 / width as f32
        } else {
            painted.pixels_per_point
        }
    }

    /// Draw `painted` over the frame's `view`, in the frame's own `encoder`.
    #[cfg(not(feature = "webgl"))]
    pub fn paint(
        &mut self,
        painted: &Painted,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        encoder: &mut wgpu::CommandEncoder,
        view: &wgpu::TextureView,
        target: (u32, u32),
    ) {
        let screen = ScreenDescriptor {
            size_in_pixels: [target.0, target.1],
            pixels_per_point: self.pixels_per_point(target.0, painted),
        };
        // Unless the painter's buffers still hold the primitives, uploaded for this
        // screen.
        let uploaded = (screen.size_in_pixels, screen.pixels_per_point);
        if self.uploaded != Some(uploaded) {
            // Only paint callbacks return command buffers of their own, and the menus
            // have none, so nothing is submitted ahead of the frame's encoder.
            let callbacks =
                self.painter
                    .update_buffers(device, queue, encoder, &self.primitives, &screen);
            debug_assert!(callbacks.is_empty(), "the overlay has no paint callbacks");
            self.uploaded = Some(uploaded);
        }
        {
            let pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("overlay"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view,
                    depth_slice: None,
                    resolve_target: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Load,
                        store: wgpu::StoreOp::Store,
                    },
                })],
                ..Default::default()
            });
            self.painter
                .render(&mut pass.forget_lifetime(), &self.primitives, &screen);
        }
    }

    /// Apply the frame's texture changes, whether or not the window shows the frame:
    /// later changes only patch what these create.
    #[cfg(not(feature = "webgl"))]
    pub fn update_textures(
        &mut self,
        painted: &mut Painted,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
    ) {
        for (id, deltas) in &painted.textures.set {
            for delta in deltas {
                self.painter.update_texture(device, queue, *id, delta);
            }
        }
        painted.textures.set.clear();
    }

    /// Free the textures the frame let go of, once it has drawn.
    #[cfg(not(feature = "webgl"))]
    pub fn free_textures(&mut self, painted: &mut Painted) {
        for id in &painted.textures.free {
            self.painter.free_texture(id);
        }
        painted.textures.free.clear();
    }

    /// Show the renderer's frame with `painted` over it; between rounds, on a window
    /// cleared to the backdrop.
    #[cfg(not(feature = "webgl"))]
    pub fn present(&mut self, renderer: &mut Renderer, mut painted: Painted) {
        let target = renderer.size();
        let (device, queue) = renderer.device();
        #[cfg(target_arch = "wasm32")]
        upload_images(
            &self.context,
            &mut self.painter,
            &mut self.images,
            device,
            queue,
        );
        self.update_textures(&mut painted, device, queue);
        let [red, green, blue, _] = crate::ui::theme::BACKDROP.to_normalized_gamma_f32();
        let clear = wgpu::Color {
            r: f64::from(red),
            g: f64::from(green),
            b: f64::from(blue),
            a: 1.0,
        };
        renderer.present(clear, |device, queue, encoder, view| {
            self.paint(&painted, device, queue, encoder, view, target);
        });
        self.free_textures(&mut painted);
    }

    /// Show the renderer's frame with `painted` over it, on WebGL; between rounds, on a
    /// canvas cleared to the backdrop.
    #[cfg(feature = "webgl")]
    pub fn present(&mut self, renderer: &mut Renderer, mut painted: Painted) {
        let [red, green, blue, _] = crate::ui::theme::BACKDROP.to_normalized_gamma_f32();
        let pixels_per_point = self.pixels_per_point(renderer.size().0, &painted);
        let (painter, primitives) = (&mut self.painter, &self.primitives);
        let context = &self.context;
        renderer.present([red, green, blue], |(width, height)| {
            upload_images(context, painter);
            painter.paint_and_update_textures(
                [width, height],
                pixels_per_point,
                primitives,
                &mut painted.textures,
            );
        });
    }
}

/// egui_glow's GL objects (the uploaded images' textures among them) go with the
/// overlay, before the next engine's, and so do the images it had yet to upload.
#[cfg(target_arch = "wasm32")]
impl Drop for Overlay {
    fn drop(&mut self) {
        for pending in take_uploads(&self.context) {
            pending.image.close();
        }
        #[cfg(not(feature = "webgl"))]
        for texture in self.images.drain(..) {
            texture.destroy();
        }
        #[cfg(feature = "webgl")]
        self.painter.destroy();
    }
}
