//! The game's runtime files of `public/`, by their path there
//! (`textures/ground/village-ground.webp`): embedded in a native binary (`build.rs`); in
//! a page, the fonts and previews `index.html` fetches beside the Wasm, the sounds it
//! makes (`audio/<name>.wav`, `src/sounds.ts`) and the files the shell [`request`]s,
//! which it leaves in `globalThis.sloppyFiles` (the
//! renderer fetches its textures itself).

use std::borrow::Cow;

#[cfg(not(target_arch = "wasm32"))]
include!(concat!(env!("OUT_DIR"), "/assets.rs"));

/// The embedded file at `path`.
#[cfg(not(target_arch = "wasm32"))]
pub fn file(path: &str) -> Option<&'static [u8]> {
    FILES
        .binary_search_by(|(key, _)| (*key).cmp(path))
        .ok()
        .map(|index| FILES[index].1)
}

/// A runtime file, or why there is none yet.
pub enum Asset {
    Ready(Cow<'static, [u8]>),
    /// A page is still downloading it: ask again later.
    #[cfg_attr(not(target_arch = "wasm32"), allow(dead_code))]
    Loading,
    /// Not embedded, or its download failed.
    Missing,
}

impl Asset {
    /// The bytes, if they are here.
    pub fn ready(self) -> Option<Cow<'static, [u8]>> {
        match self {
            Asset::Ready(bytes) => Some(bytes),
            Asset::Loading | Asset::Missing => None,
        }
    }
}

/// The runtime file at `path`.
#[cfg(not(target_arch = "wasm32"))]
pub fn load(path: &str) -> Asset {
    file(path).map_or(Asset::Missing, |bytes| Asset::Ready(Cow::Borrowed(bytes)))
}

/// Start downloading the runtime file at `path` unless the page has it or is fetching it;
/// [`load`] then reports it loading until it arrives. A native binary embeds every file.
#[cfg(not(target_arch = "wasm32"))]
pub fn request(_path: &str) {}

/// Start downloading the runtime file at `path` unless the page has it or is fetching it;
/// [`load`] then reports it loading until it arrives.
#[cfg(target_arch = "wasm32")]
pub fn request(path: &str) {
    use wasm_bindgen::JsCast;
    let fetch = js_sys::Reflect::get(&js_sys::global(), &"sloppyRequestFile".into())
        .ok()
        .and_then(|fetch| fetch.dyn_into::<js_sys::Function>().ok());
    if let Some(fetch) = fetch {
        let _ = fetch.call1(&wasm_bindgen::JsValue::UNDEFINED, &path.into());
    }
}

/// A runtime file of a page, left in the page's memory.
#[cfg(target_arch = "wasm32")]
pub enum PageFile {
    Ready(js_sys::Uint8Array),
    /// The page is still downloading or making it.
    Loading,
    /// The page neither fetched nor made it, or its download failed.
    Missing,
}

/// The runtime file at `path` as the page left it in `sloppyFiles`: its bytes once
/// arrived, its pending download until then, `null` once that failed, nothing for a
/// file it neither fetched nor made.
#[cfg(target_arch = "wasm32")]
pub fn page_file(path: &str) -> PageFile {
    use wasm_bindgen::JsCast;
    let global = js_sys::global();
    let Ok(files) = js_sys::Reflect::get(&global, &"sloppyFiles".into()) else {
        return PageFile::Missing;
    };
    if !files.is_object() {
        return PageFile::Missing;
    }
    let file = js_sys::Reflect::get(&files, &path.into()).unwrap_or_default();
    match file.dyn_into::<js_sys::Uint8Array>() {
        Ok(bytes) => PageFile::Ready(bytes),
        Err(file) if file.is_null() || file.is_undefined() => PageFile::Missing,
        Err(_) => PageFile::Loading,
    }
}

/// The runtime file at `path` as the page left it, its bytes copied in once arrived
/// (the page keeps its own for a later ask).
#[cfg(target_arch = "wasm32")]
pub fn load(path: &str) -> Asset {
    match page_file(path) {
        PageFile::Ready(bytes) => Asset::Ready(Cow::Owned(bytes.to_vec())),
        PageFile::Loading => Asset::Loading,
        PageFile::Missing => Asset::Missing,
    }
}

/// An image file the browser decodes off the main thread: its pixels once there (the
/// browser's, for the overlay to upload, `overlay::upload`), `None` if it failed.
#[cfg(target_arch = "wasm32")]
pub struct Decoding(std::rc::Rc<std::cell::RefCell<Option<Option<web_sys::ImageBitmap>>>>);

#[cfg(target_arch = "wasm32")]
impl Decoding {
    /// The decoded image (or `None` for a failed decode) once the browser has it.
    pub fn take(&self) -> Option<Option<web_sys::ImageBitmap>> {
        self.0.borrow_mut().take()
    }
}

// The pixels are the bytes egui uploads for an image it is given: the canvas's
// unpremultiplied RGBA, premultiplied in gamma space as `Color32::from_rgba_unmultiplied`
// rounds (ecolor's `mul_frac_round`), handed over as a bitmap that keeps them as they
// are (exact, like the renderer's generated textures).
#[cfg(target_arch = "wasm32")]
#[wasm_bindgen::prelude::wasm_bindgen(
    inline_js = "const exact = { premultiplyAlpha: 'none', colorSpaceConversion: 'none' };
export async function decodeBitmap(bytes) {
  try {
    return await createImageBitmap(new Blob([bytes]), exact);
  } catch {
    return null;
  }
}
export async function decodeImage(pending) {
  const bitmap = await pending;
  if (!bitmap) return null;
  const canvas = typeof OffscreenCanvas === 'function'
    ? new OffscreenCanvas(bitmap.width, bitmap.height)
    : Object.assign(document.createElement('canvas'), { width: bitmap.width, height: bitmap.height });
  const context = canvas.getContext('2d');
  context.drawImage(bitmap, 0, 0);
  bitmap.close();
  const image = context.getImageData(0, 0, canvas.width, canvas.height);
  const data = image.data;
  // Most of the tank sheet is transparent. Clear those pixels in one store.
  const pixels = new Uint32Array(data.buffer, data.byteOffset, data.length / 4);
  for (let i = 0; i < data.length; i += 4) {
    const alpha = data[i + 3];
    if (alpha === 255) continue;
    if (alpha === 0) {
      pixels[i >> 2] = 0;
      continue;
    }
    for (let channel = i; channel < i + 3; channel++) {
      const product = data[channel] * alpha + 128;
      data[channel] = (product + (product >> 8)) >> 8;
    }
  }
  return createImageBitmap(image, exact);
}"
)]
extern "C" {
    #[wasm_bindgen(js_name = decodeBitmap)]
    pub fn decode_bitmap(bytes: &js_sys::Uint8Array) -> js_sys::Promise;
    #[wasm_bindgen(js_name = decodeImage)]
    fn decode_image(bitmap: &js_sys::Promise) -> js_sys::Promise;
}

/// Convert the browser’s decoded bitmap into pixels that stay there: a
/// 1920×800 preview copied into the heap kept 6 MB of it for good. `context` repaints
/// once it has.
#[cfg(target_arch = "wasm32")]
pub fn decode(bitmap: &js_sys::Promise, context: &egui::Context) -> Decoding {
    use wasm_bindgen::JsCast;
    let decoding = Decoding(std::rc::Rc::default());
    let slot = std::rc::Rc::clone(&decoding.0);
    let context = context.clone();
    let promise = decode_image(bitmap);
    wasm_bindgen_futures::spawn_local(async move {
        let decoded = wasm_bindgen_futures::JsFuture::from(promise)
            .await
            .ok()
            .and_then(|value| value.dyn_into::<web_sys::ImageBitmap>().ok());
        *slot.borrow_mut() = Some(decoded);
        context.request_repaint();
    });
    decoding
}

#[cfg(test)]
mod tests {
    use std::path::Path;

    /// The models name their textures by page path, so every texture the page serves
    /// must be embedded under that path for the app to draw it.
    #[test]
    fn every_texture_in_public_is_embedded_by_its_page_path() {
        let public = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../public");
        let mut directories = vec![public.join("textures")];
        let mut textures = 0;
        while let Some(directory) = directories.pop() {
            for entry in std::fs::read_dir(&directory).expect("a texture folder") {
                let path = entry.expect("a texture folder entry").path();
                if path.is_dir() {
                    directories.push(path);
                } else if path
                    .extension()
                    .is_some_and(|extension| extension == "webp")
                {
                    let relative = path.strip_prefix(&public).expect("under public/");
                    let key = relative.to_string_lossy().replace('\\', "/");
                    assert!(super::file(&key).is_some(), "{key} is not embedded");
                    textures += 1;
                }
            }
        }
        assert!(textures > 0, "public/textures holds the game's textures");
        assert!(super::file("textures/missing.webp").is_none());
    }

    /// The page cuts some textures out of a file it downloads anyway
    /// (`sloppy_render::gpu::FILE_CROPS`) where the apps decode a file of their own:
    /// both must show the same opaque surface. The sheet is a lossy copy, so its texels
    /// sit a few levels from the file's; a crop of the wrong place is tens away.
    #[test]
    fn the_textures_a_page_crops_match_the_files_the_apps_decode() {
        /// Mean difference per colour channel, of 255 (the copies measure 1 to 3.2).
        const CLOSE: f64 = 6.0;
        let decode = |path: &str| {
            let bytes = super::file(path).unwrap_or_else(|| panic!("{path} is not embedded"));
            image::load_from_memory(bytes)
                .unwrap_or_else(|error| panic!("{path}: {error}"))
                .into_rgba8()
        };
        for (path, crop) in sloppy_render::gpu::FILE_CROPS {
            let file = decode(path);
            let sheet = decode(crop.of);
            let [left, top, width, height] = crop.rect;
            assert_eq!(file.dimensions(), (width, height), "{path}");
            let mut difference = 0;
            for (x, y, texel) in file.enumerate_pixels() {
                let cut = sheet.get_pixel(left + x, top + y);
                assert_eq!(cut[3], 255, "{path} is opaque in {}", crop.of);
                for channel in 0..3 {
                    difference += u64::from(texel[channel].abs_diff(cut[channel]));
                }
            }
            let mean = difference as f64 / f64::from(width * height * 3);
            assert!(mean < CLOSE, "{path} differs from its crop by {mean}");
        }
    }
}
