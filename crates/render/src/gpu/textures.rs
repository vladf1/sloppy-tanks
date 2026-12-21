//! Textures: `public/` files fetched and decoded by the browser in workers
//! (`createImageBitmap`), plus pixels generated at runtime, which arrive as a JS
//! `ImageData`; the backend uploads both straight from the browser object
//! (`copyExternalImageToTexture`, `texSubImage2D`), so generated pixels never need a
//! copy in the engine's linear memory (which never shrinks). Uploads flip Y like
//! Three's `flipY` (unless the reference clears `flip_y`), so UV (0,0) is the image's
//! bottom-left; mip levels are rendered from the level above. Until a texture
//! arrives, materials sample a white placeholder.
//!
//! Natively the files are embedded in the binary ([`set_asset_files`]), decode on a
//! thread of their own, and upload with `write_texture`.

use std::collections::HashMap;
#[cfg(not(target_arch = "wasm32"))]
use std::sync::{Arc, Mutex, OnceLock};
#[cfg(target_arch = "wasm32")]
use std::{cell::RefCell, rc::Rc};

use sloppy_core::models::effects_scenery::QUARRY_SOIL_TEXTURE;
use sloppy_core::scene::{TextureRef, TextureSource, Wrap};
#[cfg(target_arch = "wasm32")]
use wasm_bindgen::prelude::*;
#[cfg(target_arch = "wasm32")]
use wasm_bindgen_futures::JsFuture;

use super::backend::{Frame, Gpu, MaterialBinding, Sampler, Texture, TextureView, Uploader};
use crate::effects::bakes::{TextureBake, bake_for};
use crate::effects::ground_noise::{GROUND_NOISE, GROUND_NOISE_SIZE, ground_noise_pixels};

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct TextureKey {
    pub source: TextureSource,
    pub srgb: bool,
    pub mipmaps: bool,
    pub flip_y: bool,
}

impl TextureKey {
    pub fn of(texture: &TextureRef) -> Self {
        Self {
            source: texture.source.clone(),
            srgb: texture.srgb,
            mipmaps: texture.mipmaps,
            flip_y: texture.flip_y,
        }
    }
}

/// What a material sampler filters and wraps with.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct SamplerKey {
    pub wrap: Wrap,
    pub anisotropy: u16,
    pub mipmaps: bool,
}

#[derive(Default)]
struct TextureEntry {
    texture: Option<Texture>,
    bytes: u64,
    /// Still downloading or awaiting generated pixels.
    loading: bool,
}

/// Decoded pixels the backend uploads from.
pub enum Pixels {
    #[cfg(target_arch = "wasm32")]
    Bitmap(web_sys::ImageBitmap),
    Image(ImageData),
}

impl Pixels {
    pub fn size(&self) -> (u32, u32) {
        match self {
            #[cfg(target_arch = "wasm32")]
            Pixels::Bitmap(bitmap) => (bitmap.width(), bitmap.height()),
            Pixels::Image(image) => (image.width(), image.height()),
        }
    }
}

/// RGBA8 pixels, rows top first: the browser's `ImageData`.
#[cfg(target_arch = "wasm32")]
pub type ImageData = web_sys::ImageData;

/// RGBA8 pixels, rows top first, shared by every texture variant that uploads them.
#[cfg(not(target_arch = "wasm32"))]
#[derive(Clone)]
pub struct ImageData {
    width: u32,
    height: u32,
    pub pixels: Arc<Vec<u8>>,
}

#[cfg(not(target_arch = "wasm32"))]
impl ImageData {
    pub fn width(&self) -> u32 {
        self.width
    }

    pub fn height(&self) -> u32 {
        self.height
    }
}

/// RGBA8 rows (top first) as the pixels a generated texture uploads from.
#[cfg(not(target_arch = "wasm32"))]
pub fn image_data(width: u32, height: u32, rgba: Vec<u8>) -> Result<ImageData, String> {
    let len = rgba.len();
    if len != width as usize * height as usize * 4 {
        return Err(format!("{len} bytes for a {width}x{height} image"));
    }
    Ok(ImageData {
        width,
        height,
        pixels: Arc::new(rgba),
    })
}

/// The embedded file at a `TextureSource::File` path (relative to `public/`).
#[cfg(not(target_arch = "wasm32"))]
pub type AssetFiles = fn(&str) -> Option<&'static [u8]>;

#[cfg(not(target_arch = "wasm32"))]
static ASSET_FILES: OnceLock<AssetFiles> = OnceLock::new();

/// Where native texture files come from: the binary that embeds them says so once,
/// before the renderer loads any.
#[cfg(not(target_arch = "wasm32"))]
pub fn set_asset_files(files: AssetFiles) {
    let _ = ASSET_FILES.set(files);
}

/// The embedded file `path` decoded to RGBA8, rows top first.
#[cfg(not(target_arch = "wasm32"))]
fn decode_file(path: &str) -> Result<ImageData, String> {
    let bytes = ASSET_FILES
        .get()
        .and_then(|files| files(path))
        .ok_or_else(|| format!("{path}: not embedded"))?;
    let image = image::load_from_memory(bytes).map_err(|error| format!("{path}: {error}"))?;
    let image = image.into_rgba8();
    let (width, height) = image.dimensions();
    image_data(width, height, image.into_raw())
}

/// A texture file a page cuts out of another file instead of downloading it: the file
/// that holds its texels, and their left, top, width and height there.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct FileCrop {
    pub of: &'static str,
    pub rect: [u32; 4],
}

const TREE_ATLAS: &str = "textures/trees/atlas.webp";

/// The textures a page cuts out of a file it downloads anyway. The village's breakable
/// trees map their bark, birch bark and growth rings as textures of their own, and the
/// tree atlas every village arena draws holds the same three surfaces in its first
/// columns (`scripts/generate-tree-atlas.ts` stacks each 256 px surface twice in a
/// 512 px column), so the page decodes them from the atlas's file rather than fetch
/// three more (51 KB). The native apps embed every file and decode each as it is.
pub const FILE_CROPS: &[(&str, FileCrop)] = &[
    ("textures/trees/bark.webp", tree_atlas_crop(0)),
    ("textures/trees/birch.webp", tree_atlas_crop(256)),
    ("textures/trees/rings.webp", tree_atlas_crop(512)),
];

const fn tree_atlas_crop(left: u32) -> FileCrop {
    FileCrop {
        of: TREE_ATLAS,
        rect: [left, 0, 256, 256],
    }
}

/// Where a page finds `path`'s texels when it does not download the file itself.
#[cfg(target_arch = "wasm32")]
fn file_crop(path: &str) -> Option<FileCrop> {
    FILE_CROPS
        .iter()
        .find(|(file, _)| *file == path)
        .map(|&(_, crop)| crop)
}

/// Finished loads, filled by the browser's promises or native decode threads.
#[derive(Clone, Default)]
struct LoadedQueue(
    #[cfg(target_arch = "wasm32")] Rc<RefCell<Vec<Loaded>>>,
    #[cfg(not(target_arch = "wasm32"))] Arc<Mutex<Vec<Loaded>>>,
);

impl LoadedQueue {
    /// A bake used by exactly one texture key. Its GPU entry survives round
    /// resets, so only the queued upload needs to own the source pixels.
    fn queue_soil(&self, entries: &mut HashMap<TextureKey, TextureEntry>, image: ImageData) {
        let key = TextureKey::of(&TextureRef::generated(QUARRY_SOIL_TEXTURE));
        entries.entry(key.clone()).or_default().loading = true;
        self.push(Loaded {
            key,
            result: Ok(Pixels::Image(image)),
        });
    }

    fn push(&self, loaded: Loaded) {
        #[cfg(target_arch = "wasm32")]
        self.0.borrow_mut().push(loaded);
        #[cfg(not(target_arch = "wasm32"))]
        self.0
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .push(loaded);
    }

    fn take(&self) -> Vec<Loaded> {
        #[cfg(target_arch = "wasm32")]
        let taken = std::mem::take(&mut *self.0.borrow_mut());
        #[cfg(not(target_arch = "wasm32"))]
        let taken = std::mem::take(
            &mut *self
                .0
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner()),
        );
        taken
    }
}

/// RGBA8 rows (top first) as the `ImageData` a generated texture uploads from. The
/// pixels are copied into JavaScript: the upload comes on a later frame, and an
/// `ImageData` over Wasm memory would by then read whatever reused the freed bytes,
/// or nothing once the memory grew and detached its buffer.
#[cfg(target_arch = "wasm32")]
pub fn image_data(width: u32, height: u32, rgba: Vec<u8>) -> Result<web_sys::ImageData, JsValue> {
    let pixels = js_sys::Uint8ClampedArray::from(rgba.as_slice());
    web_sys::ImageData::new_with_js_u8_clamped_array_and_sh(&pixels, width, height)
}

struct Loaded {
    key: TextureKey,
    result: Result<Pixels, String>,
}

/// WebGL cannot flip an `ImageBitmap` while uploading it, so that build decodes
/// files the reference flips upside down instead (`texture_bitmap`).
#[cfg(target_arch = "wasm32")]
const FLIP_BITMAPS_ON_DECODE: bool = cfg!(feature = "webgl");

// Texture files download and decode in a few workers (`createImageBitmap` of the
// file's blob, unpremultiplied and without colour conversion), which hand the page the
// bitmap. On the main thread every way cost it the decode: Chrome decoded a bitmap of a
// decoded `<img>` again (about 80 ms for the village's textures), and uploading the
// `<img>` itself was as slow there and premultiplied alpha in WebKit; WebKit decoded
// `createImageBitmap(blob)` on the main thread, one file after another. A worker's
// bitmap has the same texels, and WebKit uploads it in about two thirds of the time
// a bitmap of an `<img>` took. The page does not start them beside the binary, whose
// bandwidth they took; an arena's build fetches its files as it begins
// (`prefetchTexture`), after Battle Setup's first frame, and the decode takes the
// fetched blob.
//
// A built game page names its runtime files by content hash, so browsers keep them for
// good: its manifest (`globalThis.sloppyAssets`, from `scripts/hashed-assets.ts`) maps a
// file's path under `public/` to its URL (the plain file on the dev server). Pages
// without one, the tools and fixtures, fetch the path under their asset base.
#[cfg(target_arch = "wasm32")]
#[wasm_bindgen(inline_js = r#"export function uploadsImageData() {
  return !/\bFirefox\//.test(navigator.userAgent);
}

export function imageDataBitmap(image) {
  return createImageBitmap(image, { premultiplyAlpha: "none", colorSpaceConversion: "none" });
}

export function assetUrl(base, path) {
  return globalThis.sloppyAssets?.[path] ?? base + path;
}

// Self-contained: the worker and the page's fallback decode the same texels.
async function decodeBitmap({ url, file, flip, crop }) {
  if (!file) {
    const response = await fetch(url);
    if (!response.ok) throw new Error(response.status + " " + response.statusText);
    file = await response.blob();
  }
  return createImageBitmap(file, ...(crop ?? []), {
    premultiplyAlpha: "none",
    colorSpaceConversion: "none",
    ...(flip ? { imageOrientation: "flipY" } : {}),
  });
}

const DECODER = `const decode = ${decodeBitmap};
onmessage = async ({ data }) => {
  const { id } = data;
  try {
    const bitmap = await decode(data);
    postMessage({ id, bitmap }, [bitmap]);
  } catch (error) {
    postMessage({ id, error: String(error?.message ?? error) });
  }
};`;
// WebKit decodes one file at a time in each worker; four finish the village's files
// about when an `<img>` for each did, and eight were no faster.
let decoderLimit = 4;
const decoders = [];
let nextId = 0;
let decoderUrl;

// A failed worker cannot send the replies that release arena preparation.
// Keep the working ones and finish only the lost requests on the page.
function retire(entry, reason) {
  const index = decoders.indexOf(entry);
  if (index < 0) return;
  console.warn("Texture decoder worker retired:", reason);
  decoders.splice(index, 1);
  decoderLimit = decoders.length;
  entry.worker.terminate();
  for (const { request, resolve } of entry.waiting.values()) resolve(decodeBitmap(request));
  entry.waiting.clear();
}

function decoder() {
  if (!decoderLimit) return null;
  const idle = decoders.find((entry) => entry.waiting.size === 0);
  if (idle || decoders.length === decoderLimit) {
    return idle ?? decoders.reduce((a, b) => (b.waiting.size < a.waiting.size ? b : a));
  }
  let worker;
  try {
    decoderUrl ??= URL.createObjectURL(new Blob([DECODER], { type: "text/javascript" }));
    worker = new Worker(decoderUrl);
  } catch (error) {
    console.warn("Texture decoder worker could not start:", error);
    decoderLimit = decoders.length;
    return null;
  }
  const entry = { worker, waiting: new Map() };
  worker.onerror = worker.onmessageerror = (event) => {
    event.preventDefault();
    retire(entry, event.message || event.type);
  };
  worker.onmessage = ({ data }) => {
    const pending = entry.waiting.get(data.id);
    if (!pending) {
      data.bitmap?.close();
      return;
    }
    const { resolve, reject } = pending;
    entry.waiting.delete(data.id);
    if (data.error) reject(new Error(data.error));
    else resolve(data.bitmap);
  };
  decoders.push(entry);
  return entry;
}

// Files fetched ahead of their decodes, by absolute URL: each stays until the last of
// the `uses` decodes it was fetched for has taken it (a file some textures are cut out
// of is fetched once for all of them).
const fetched = new Map();

export function prefetchTexture(url, uses) {
  const href = new URL(url, document.baseURI).href;
  const earlier = fetched.get(href);
  if (earlier) {
    earlier.uses += uses;
    return;
  }
  const file = fetch(href).then((response) => (response.ok ? response.blob() : null));
  // A failed fetch leaves the decode to fetch the file itself and report why.
  fetched.set(href, { file: file.catch(() => null), uses });
}

function takePrefetch(href) {
  const early = fetched.get(href);
  if (early && --early.uses <= 0) fetched.delete(href);
  return early;
}

export function discardTexture(url) {
  takePrefetch(new URL(url, document.baseURI).href);
}

// The bitmap of the file at `url`, or of the `crop` of it (left, top, width, height).
export function textureBitmap(url, flip, crop) {
  // The worker's base is its blob URL, so it fetches an absolute one.
  const href = new URL(url, document.baseURI).href;
  const early = takePrefetch(href);
  const decode = (file) => {
    const entry = decoder();
    const request = { id: nextId++, url: href, file, flip, crop };
    if (!entry) return decodeBitmap(request);
    return new Promise((resolve, reject) => {
      entry.waiting.set(request.id, { request, resolve, reject });
      try {
        entry.worker.postMessage(request);
      } catch (error) {
        retire(entry, error);
      }
    });
  };
  return early ? early.file.then(decode) : decode(null);
}"#)]
extern "C" {
    #[wasm_bindgen(js_name = assetUrl)]
    fn asset_url(base: &str, path: &str) -> String;
    #[wasm_bindgen(js_name = textureBitmap)]
    fn texture_bitmap(url: &str, flip: bool, crop: Option<Vec<u32>>) -> js_sys::Promise;
    #[wasm_bindgen(js_name = prefetchTexture)]
    fn prefetch_texture(url: &str, uses: u32);
    #[wasm_bindgen(js_name = discardTexture)]
    fn discard_texture(url: &str);
    #[wasm_bindgen(js_name = uploadsImageData)]
    fn uploads_image_data() -> bool;
    #[wasm_bindgen(js_name = imageDataBitmap)]
    fn image_data_bitmap(image: &ImageData) -> js_sys::Promise;
}

#[cfg(target_arch = "wasm32")]
async fn fetch_bitmap(
    url: &str,
    flip_y: bool,
    crop: Option<FileCrop>,
) -> Result<web_sys::ImageBitmap, JsValue> {
    let crop = crop.map(|crop| crop.rect.to_vec());
    JsFuture::from(texture_bitmap(url, flip_y && FLIP_BITMAPS_ON_DECODE, crop))
        .await?
        .dyn_into()
}

/// Holds in-flight file reservations while the shell changes renderers.
#[cfg(target_arch = "wasm32")]
pub struct TexturePrefetch {
    paths: Vec<&'static str>,
    asset_base: String,
}

#[cfg(target_arch = "wasm32")]
impl Drop for TexturePrefetch {
    fn drop(&mut self) {
        for &path in &self.paths {
            discard_prefetch(&self.asset_base, path);
        }
    }
}

#[cfg(target_arch = "wasm32")]
fn discard_prefetch(asset_base: &str, path: &str) {
    let file = file_crop(path).map_or(path, |crop| crop.of);
    discard_texture(&asset_url(asset_base, file));
}

pub struct TextureStore {
    entries: HashMap<TextureKey, TextureEntry>,
    loaded: LoadedQueue,
    generated: HashMap<&'static str, ImageData>,
    /// Requested textures that a bake draws (`effects::bakes`), until it has.
    bakes: Vec<TextureKey>,
    samplers: HashMap<SamplerKey, Sampler>,
    /// Files [`Self::prefetch`] fetched that no request has taken yet.
    prefetched: Vec<&'static str>,
    /// Files first requested since the last prefetch that it did not fetch, while
    /// counting ([`Self::end_prefetch`] stops).
    unlisted: Option<Vec<&'static str>>,
    uploader: Uploader,
    asset_base: String,
    /// Bumped whenever a texture becomes ready, so materials rebuild bind groups.
    pub generation: u64,
    pub failures: Vec<String>,
}

#[cfg(target_arch = "wasm32")]
impl Drop for TextureStore {
    fn drop(&mut self) {
        // Joining a room drops the old renderer even partway through a build.
        self.keep_prefetched(&[]);
    }
}

impl TextureStore {
    pub fn new(gpu: &Gpu, asset_base: String) -> Self {
        Self {
            entries: HashMap::new(),
            loaded: LoadedQueue::default(),
            generated: HashMap::new(),
            bakes: Vec::new(),
            samplers: HashMap::new(),
            prefetched: Vec::new(),
            unlisted: None,
            uploader: Uploader::new(gpu),
            asset_base,
            generation: 0,
            failures: Vec::new(),
        }
    }

    /// Fetch the files of `paths` this store has not loaded, ahead of the requests
    /// that decode them, and count the files requested from now on that it did not.
    pub fn prefetch(&mut self, paths: &[&'static str]) {
        let interrupted = !self.prefetched.is_empty();
        // Each file to download, with how many of the paths decode from it
        // (`FILE_CROPS`).
        #[cfg(target_arch = "wasm32")]
        let mut downloads: Vec<(&'static str, u32)> = Vec::new();
        for &path in paths {
            if self.prefetched.contains(&path) || self.has_file(path) {
                continue;
            }
            #[cfg(target_arch = "wasm32")]
            {
                let file = file_crop(path).map_or(path, |crop| crop.of);
                match downloads.iter_mut().find(|(listed, _)| *listed == file) {
                    Some((_, uses)) => *uses += 1,
                    None => downloads.push((file, 1)),
                }
            }
            self.prefetched.push(path);
        }
        #[cfg(target_arch = "wasm32")]
        for (file, uses) in downloads {
            prefetch_texture(&asset_url(&self.asset_base, file), uses);
        }
        // Register new crops before retiring old ones in case they share an atlas.
        if interrupted {
            self.keep_prefetched(paths);
        }
        self.unlisted = (!paths.is_empty()).then(Vec::new);
    }

    /// Hold file reservations after this store goes away, so its successor can
    /// reserve the same downloads before releasing these uses.
    #[cfg(target_arch = "wasm32")]
    pub fn hold_prefetch(&mut self) -> Option<TexturePrefetch> {
        (!self.prefetched.is_empty()).then(|| TexturePrefetch {
            paths: std::mem::take(&mut self.prefetched),
            asset_base: self.asset_base.clone(),
        })
    }

    /// Release one reserved decode for each path the interrupted build never used.
    fn keep_prefetched(&mut self, paths: &[&'static str]) {
        self.prefetched.retain(|&path| {
            let keep = paths.contains(&path);
            #[cfg(target_arch = "wasm32")]
            if !keep {
                discard_prefetch(&self.asset_base, path);
            }
            keep
        });
    }

    /// Stop counting, and report the files the last [`Self::prefetch`] fetched that
    /// nothing requested (downloaded for nothing) and those requested since that it
    /// left out (fetched late): its list has gone stale.
    pub fn end_prefetch(&mut self) {
        let unused = &self.prefetched;
        let unlisted = self.unlisted.take().unwrap_or_default();
        if unused.is_empty() && unlisted.is_empty() {
            return;
        }
        let message = format!(
            "The arena's texture prefetch is stale: fetched but unused {unused:?}, used but not \
             fetched {unlisted:?} (round_texture_files)"
        );
        self.keep_prefetched(&[]);
        #[cfg(target_arch = "wasm32")]
        web_sys::console::error_1(&message.into());
        #[cfg(not(target_arch = "wasm32"))]
        eprintln!("{message}");
    }

    fn has_file(&self, path: &str) -> bool {
        self.entries
            .keys()
            .any(|key| matches!(key.source, TextureSource::File(file) if file == path))
    }

    /// Start loading a texture if it is new.
    pub fn request(&mut self, texture: &TextureRef) {
        let key = TextureKey::of(texture);
        if self.entries.contains_key(&key) {
            return;
        }
        if let TextureSource::File(path) = key.source {
            if let Some(index) = self.prefetched.iter().position(|&file| file == path) {
                self.prefetched.swap_remove(index);
            } else if !self.has_file(path)
                && let Some(unlisted) = &mut self.unlisted
            {
                unlisted.push(path);
            }
        }
        self.entries.insert(
            key.clone(),
            TextureEntry {
                texture: None,
                bytes: 0,
                loading: true,
            },
        );
        match &key.source {
            #[cfg(target_arch = "wasm32")]
            TextureSource::File(path) => {
                let path = *path;
                let crop = file_crop(path);
                let url = asset_url(&self.asset_base, crop.map_or(path, |crop| crop.of));
                let loaded = self.loaded.clone();
                wasm_bindgen_futures::spawn_local(async move {
                    let result = fetch_bitmap(&url, key.flip_y, crop)
                        .await
                        .map(Pixels::Bitmap)
                        .map_err(|error| format!("{path} ({url}): {}", js_message(&error)));
                    loaded.push(Loaded { key, result });
                });
            }
            #[cfg(not(target_arch = "wasm32"))]
            TextureSource::File(path) => {
                let path = format!("{}{}", self.asset_base, path);
                let loaded = self.loaded.clone();
                std::thread::spawn(move || {
                    let result = decode_file(&path).map(Pixels::Image);
                    loaded.push(Loaded { key, result });
                });
            }
            TextureSource::Generated(name) => {
                if *name == GROUND_NOISE && !self.generated.contains_key(name) {
                    let size = GROUND_NOISE_SIZE as u32;
                    match image_data(size, size, ground_noise_pixels()) {
                        Ok(image) => {
                            self.generated.insert(GROUND_NOISE, image);
                        }
                        Err(error) => self
                            .failures
                            .push(format!("{GROUND_NOISE}: {}", js_message(&error))),
                    }
                }
                if let Some(image) = self.generated.get(name) {
                    self.loaded.push(Loaded {
                        key,
                        result: Ok(Pixels::Image(image.clone())),
                    });
                } else if bake_for(name).is_some() {
                    self.bakes.push(key);
                }
            }
        }
    }

    /// Gameplay's 16 MiB soil bake needs no CPU cache for later variants.
    pub fn set_quarry_soil(&mut self, image: ImageData) {
        self.loaded.queue_soil(&mut self.entries, image);
    }

    /// Provide (or replace) runtime-generated pixels, rows top to bottom like a
    /// canvas. Every variant of the key re-uploads on the next frame.
    pub fn set_generated(&mut self, name: &'static str, image: ImageData) {
        let keys: Vec<_> = self
            .entries
            .keys()
            .filter(|key| key.source == TextureSource::Generated(name))
            .cloned()
            .collect();
        for key in keys {
            self.loaded.push(Loaded {
                key,
                result: Ok(Pixels::Image(image.clone())),
            });
        }
        self.generated.insert(name, image);
    }

    /// Upload everything that finished loading. Returns true when any texture
    /// became ready. Loaded textures wait (still pending) until the backend's mipmap
    /// blits have compiled.
    pub fn drain(&mut self, gpu: &Gpu) -> bool {
        if !self.uploader.ready(gpu) {
            return false;
        }
        let loaded = self.loaded.take();
        let changed = !loaded.is_empty();
        for Loaded { key, result } in loaded {
            let Some(entry) = self.entries.get_mut(&key) else {
                continue;
            };
            // Firefox's WebGPU takes no `ImageData` as an upload's source (its
            // `GPUCopyExternalImageSourceInfo` names only bitmaps, images and canvases), so
            // there generated pixels first become a bitmap, exact without premultiplying
            // or converting colour, and come back as one. A page cannot ask the queue
            // whether it takes `ImageData` without a call that panics inside wgpu.
            #[cfg(all(target_arch = "wasm32", not(feature = "webgl")))]
            if let Ok(Pixels::Image(image)) = &result
                && !uploads_image_data()
            {
                let bitmap = image_data_bitmap(image);
                let loaded = self.loaded.clone();
                wasm_bindgen_futures::spawn_local(async move {
                    let result = JsFuture::from(bitmap)
                        .await
                        .and_then(|bitmap| bitmap.dyn_into())
                        .map(Pixels::Bitmap)
                        .map_err(|error| format!("{key:?}: {}", js_message(&error)));
                    loaded.push(Loaded { key, result });
                });
                continue;
            }
            entry.loading = false;
            match result {
                Err(message) => {
                    #[cfg(target_arch = "wasm32")]
                    web_sys::console::error_1(&format!("Texture failed: {message}").into());
                    #[cfg(not(target_arch = "wasm32"))]
                    eprintln!("Texture failed: {message}");
                    self.failures.push(message);
                }
                Ok(pixels) => {
                    let (width, height) = pixels.size();
                    let levels = if key.mipmaps {
                        32 - width.max(height).max(1).leading_zeros()
                    } else {
                        1
                    };
                    let flip_y = match &pixels {
                        #[cfg(target_arch = "wasm32")]
                        Pixels::Bitmap(_) => key.flip_y && !FLIP_BITMAPS_ON_DECODE,
                        Pixels::Image(_) => key.flip_y,
                    };
                    // Replacing the entry's texture drops (destroys) the old one.
                    entry.texture = Some(self.uploader.upload(gpu, &key, &pixels, levels, flip_y));
                    // Both backends copy the pixels at once, so a bitmap can go now.
                    #[cfg(target_arch = "wasm32")]
                    if let Pixels::Bitmap(bitmap) = pixels {
                        bitmap.close();
                    }
                    entry.bytes = (width as u64 * height as u64 * 4 * 4).div_ceil(3);
                }
            }
        }
        if changed {
            self.generation += 1;
        }
        changed
    }

    /// The texture's view, or the white placeholder while it loads or for none.
    pub fn view(&self, texture: Option<&TextureRef>) -> &TextureView {
        texture
            .and_then(|texture| self.entries.get(&TextureKey::of(texture)))
            .and_then(|entry| entry.texture.as_ref())
            .map_or(self.uploader.placeholder(), |texture| &texture.view)
    }

    // A wgpu sampler is a handle that clones; a WebGL one is a `Copy` name.
    #[allow(clippy::clone_on_copy)]
    pub fn sampler(&mut self, gpu: &Gpu, texture: Option<&TextureRef>) -> Sampler {
        let key = texture.map_or(
            SamplerKey {
                wrap: Wrap::Clamp,
                anisotropy: 1,
                mipmaps: false,
            },
            |t| SamplerKey {
                wrap: t.wrap,
                anisotropy: (t.anisotropy as u16).clamp(1, 16),
                mipmaps: t.mipmaps,
            },
        );
        self.samplers
            .entry(key)
            .or_insert_with(|| Uploader::sampler(gpu, key))
            .clone()
    }

    /// The requested textures a bake draws (`effects::bakes`) that it has not yet.
    pub fn bakes_due(&self) -> Vec<(TextureKey, &'static TextureBake)> {
        self.bakes
            .iter()
            .filter_map(|key| match key.source {
                TextureSource::Generated(name) => Some((key.clone(), bake_for(name)?)),
                TextureSource::File(_) => None,
            })
            .collect()
    }

    /// Whether `bake` can draw now: its pipeline and the mip blits are ready. The
    /// first ask starts its background compile.
    pub fn bake_ready(&mut self, gpu: &Gpu, bake: &'static TextureBake) -> bool {
        self.uploader.ready(gpu) && self.uploader.ready_to_bake(gpu, bake)
    }

    /// Whether `texture` has arrived or failed (it no longer waits).
    pub fn loaded(&self, texture: &TextureRef) -> bool {
        self.entries
            .get(&TextureKey::of(texture))
            .is_some_and(|entry| !entry.loading)
    }

    /// Draw `bake` into its texture `key` and render its mip levels, reading the frame
    /// and the binding of its source's material when it has one; it must be ready
    /// ([`Self::bake_ready`]).
    pub fn bake(
        &mut self,
        gpu: &Gpu,
        key: &TextureKey,
        bake: &'static TextureBake,
        inputs: Option<(&Frame, &MaterialBinding)>,
    ) {
        self.bakes.retain(|due| due != key);
        if let Some(entry) = self.entries.get_mut(key) {
            entry.texture = Some(self.uploader.bake(gpu, bake, inputs));
            entry.bytes = bake.bytes();
            entry.loading = false;
            self.generation += 1;
        }
    }

    /// Textures still downloading or awaiting generated pixels.
    pub fn pending(&self) -> usize {
        self.entries.values().filter(|entry| entry.loading).count()
    }

    pub fn count(&self) -> usize {
        self.entries
            .values()
            .filter(|e| e.texture.is_some())
            .count()
    }

    pub fn bytes(&self) -> u64 {
        self.entries.values().map(|e| e.bytes).sum()
    }
}

#[cfg(target_arch = "wasm32")]
pub fn js_message(value: &JsValue) -> String {
    value
        .dyn_ref::<js_sys::Error>()
        .map(|error| String::from(error.message()))
        .or_else(|| value.as_string())
        .unwrap_or_else(|| format!("{value:?}"))
}

/// Native errors are already messages.
#[cfg(not(target_arch = "wasm32"))]
fn js_message(message: &str) -> String {
    message.to_owned()
}

#[cfg(all(test, not(target_arch = "wasm32")))]
mod tests {
    use super::*;

    #[test]
    fn only_the_pending_upload_owns_the_soil_pixels() {
        let key = TextureKey::of(&TextureRef::generated(QUARRY_SOIL_TEXTURE));
        let mut entries = HashMap::new();
        let loaded = LoadedQueue::default();
        // First supply before a material request, then replace an existing entry.
        for _ in 0..2 {
            let image = image_data(1, 1, vec![10, 20, 30, 255]).unwrap();
            let pixels = Arc::downgrade(&image.pixels);
            loaded.queue_soil(&mut entries, image);
            let batch = loaded.take();
            assert_eq!(batch.len(), 1);
            assert_eq!(batch[0].key, key);
            assert_eq!(pixels.strong_count(), 1);
            assert!(entries[&key].loading);
            drop(batch);
            assert_eq!(pixels.strong_count(), 0);
            // Taking the queue does not signal readiness. A deferred bitmap
            // conversion can still be waiting to return the same key.
            assert!(entries[&key].loading);
            entries.get_mut(&key).unwrap().loading = false;
        }
        assert_eq!(entries.len(), 1);
    }

    #[test]
    fn all_quarry_soil_uses_share_one_gpu_texture() {
        use sloppy_core::models::{MapTheme, build_scenery};

        let scenery = build_scenery(MapTheme::Quarry);
        let expected = TextureKey::of(&TextureRef::generated(QUARRY_SOIL_TEXTURE));
        let mut uses = 0;
        scenery
            .root()
            .traverse(glam::DMat4::IDENTITY, &mut |node, _| {
                let Some(drawable) = &node.drawable else {
                    return;
                };
                for texture in super::super::resources::texture_slots(&drawable.material)
                    .into_iter()
                    .flatten()
                {
                    if texture.source == expected.source {
                        assert_eq!(TextureKey::of(texture), expected);
                        uses += 1;
                    }
                }
            });
        assert!(uses > 0);
    }

    #[test]
    fn a_native_image_shares_the_supplied_pixel_buffer() {
        let rgba = vec![10, 20, 30, 255, 40, 50, 60, 127];
        let original = rgba.as_ptr();
        let image = image_data(1, 2, rgba).unwrap();
        assert_eq!(image.pixels.as_ptr(), original);
        assert!(Arc::ptr_eq(&image.pixels, &image.clone().pixels));
        assert_eq!((image.width(), image.height()), (1, 2));
        assert_eq!(image.pixels.as_slice(), [10, 20, 30, 255, 40, 50, 60, 127]);
        assert!(image_data(2, 2, vec![0; 8]).is_err());
    }
}
