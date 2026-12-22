//! Port of `model-primitives.ts`: shared materials, box and cylinder parts.
//!
//! Cached geometry and materials are shared across rounds; callers own only
//! transforms. Caches are keyed like the TypeScript (by value), so equal requests
//! return the same `Arc` and the renderer can batch parts that share them.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};

use glam::{DMat4, DVec3};

use super::shared_values;
use crate::geometry::math::{compose, decompose, normalize, quat_from_unit_vectors};
use crate::geometry::{Mesh, box_geometry, cylinder_geometry, rounded_box_geometry};
use crate::scene::{Color, Material, Node};

pub use crate::sim::model_data::TEAM_COLORS;

/// Default metalness and roughness of `material()`.
pub const DEFAULT_METALNESS: f64 = 0.05;
pub const DEFAULT_ROUGHNESS: f64 = 0.65;
/// Default corner radius of `box()`.
pub const DEFAULT_BOX_RADIUS: f64 = 0.06;
/// Metalness of `cylinder()` parts.
pub const CYLINDER_METALNESS: f64 = 0.2;
/// Team paint glows faintly and skips tone mapping so it stays saturated.
const TEAM_EMISSIVE_INTENSITY: f32 = 0.04;

/// A process-wide cache of shared values keyed by their construction parameters.
/// Named caches are listed in `shared_values`, so a model the page's geometry cache
/// reads back shares their values as a built one would.
pub(crate) struct Cache<K, V> {
    /// Unique among the shared stores, or empty for a cache keyed by addresses,
    /// which no other run can match.
    name: &'static str,
    entries: OnceLock<Mutex<HashMap<K, Arc<V>>>>,
}

impl<K: std::hash::Hash + Eq + Send + 'static, V: Send + Sync + 'static> Cache<K, V> {
    pub(crate) const fn new(name: &'static str) -> Self {
        Self {
            name,
            entries: OnceLock::new(),
        }
    }

    /// A cache keyed by addresses: never listed, never refilled from a file.
    pub(crate) const fn private() -> Self {
        Self::new("")
    }

    pub(crate) fn get_or_insert(&'static self, key: K, build: impl FnOnce() -> V) -> Arc<V> {
        let entries = self.entries.get_or_init(|| {
            if !self.name.is_empty() {
                shared_values::register(self);
            }
            Mutex::new(HashMap::new())
        });
        if let Some(value) = entries.lock().expect("cache lock").get(&key) {
            return value.clone();
        }
        // A value the geometry cache read back for this key stands in for building it.
        let read_back = (!self.name.is_empty())
            .then(|| shared_values::take(self.name, shared_values::key_hash(&key)))
            .flatten();
        // Build outside the lock: builders may use other caches (or this one).
        let value = read_back.unwrap_or_else(|| Arc::new(build()));
        entries
            .lock()
            .expect("cache lock")
            .entry(key)
            .or_insert(value)
            .clone()
    }

    /// The value under `key`, if built.
    pub(crate) fn get(&self, key: &K) -> Option<Arc<V>> {
        self.entries
            .get()?
            .lock()
            .expect("cache lock")
            .get(key)
            .cloned()
    }

    /// Drop every entry; values still held elsewhere live on, and a later
    /// `get_or_insert` builds its value again.
    pub(crate) fn clear(&self) {
        if let Some(entries) = self.entries.get() {
            entries.lock().expect("cache lock").clear();
        }
    }
}

impl<K: std::hash::Hash + Eq + Send + 'static, V: Send + Sync + 'static> shared_values::SharedStore
    for Cache<K, V>
{
    fn name(&self) -> &'static str {
        self.name
    }

    fn each(&self, visit: &mut dyn FnMut(u64, usize)) {
        if let Some(entries) = self.entries.get() {
            for (key, value) in entries.lock().expect("cache lock").iter() {
                visit(shared_values::key_hash(key), Arc::as_ptr(value) as usize);
            }
        }
    }

    fn find(&self, key: u64) -> Option<Box<dyn std::any::Any>> {
        let entries = self.entries.get()?.lock().expect("cache lock");
        entries
            .iter()
            .find(|(held, _)| shared_values::key_hash(*held) == key)
            .map(|(_, value)| Box::new(value.clone()) as Box<dyn std::any::Any>)
    }
}

static MATERIALS: Cache<(u32, u64, u64), Material> = Cache::new("model_primitives::MATERIALS");
static BOXES: Cache<[u64; 4], Mesh> = Cache::new("model_primitives::BOXES");
static CYLINDERS: Cache<(u64, u64, u32), Mesh> = Cache::new("model_primitives::CYLINDERS");

/// `material(color, metalness, roughness)`: a shared MeshStandardMaterial. Team
/// colors also glow with their own color.
pub fn material(color: u32, metalness: f64, roughness: f64) -> Arc<Material> {
    MATERIALS.get_or_insert((color, metalness.to_bits(), roughness.to_bits()), || {
        let mut material = Material::standard(color, metalness as f32, roughness as f32);
        if TEAM_COLORS.contains(&color) {
            material.emissive = Color(color);
            material.emissive_intensity = TEAM_EMISSIVE_INTENSITY;
            material.tone_mapped = false;
        }
        material
    })
}

/// `material(color)` with the default metalness and roughness.
pub fn paint(color: u32) -> Arc<Material> {
    material(color, DEFAULT_METALNESS, DEFAULT_ROUGHNESS)
}

/// A mesh part that casts and receives shadows.
pub fn shadowed(mesh: Arc<Mesh>, material: Arc<Material>) -> Node {
    let mut node = Node::mesh(mesh, material);
    if let Some(drawable) = &mut node.drawable {
        drawable.cast_shadow = true;
        drawable.receive_shadow = true;
    }
    node
}

/// A mesh part that only receives shadows.
pub fn shadow_receiver(mesh: Arc<Mesh>, material: Arc<Material>) -> Node {
    let mut node = Node::mesh(mesh, material);
    if let Some(drawable) = &mut node.drawable {
        drawable.receive_shadow = true;
    }
    node
}

/// `box(w, h, d, color, r)`: a rounded box (one segment) when `radius > 0`,
/// otherwise a plain box; geometry is shared per size and radius.
pub fn box_part(width: f64, height: f64, depth: f64, color: u32, radius: f64) -> Node {
    let key = [width, height, depth, radius].map(f64::to_bits);
    let mesh = BOXES.get_or_insert(key, || {
        if radius > 0.0 {
            rounded_box_geometry(width, height, depth, 1, radius)
        } else {
            box_geometry(width, height, depth)
        }
    });
    shadowed(mesh, paint(color))
}

/// `cylinder(radius, height, color, sides)`: a y-axis cylinder with slightly
/// metallic paint; geometry is shared per radius, height and side count.
pub fn cylinder_part(radius: f64, height: f64, color: u32, sides: u32) -> Node {
    let mesh = CYLINDERS.get_or_insert((radius.to_bits(), height.to_bits(), sides), || {
        cylinder_geometry(radius, radius, height, sides)
    });
    shadowed(mesh, material(color, CYLINDER_METALNESS, DEFAULT_ROUGHNESS))
}

/// A round `mesh` knocked out of true, each corner in or out by up to `amount` of its
/// distance from the middle and its normal tipped by up to `ruffle`: a stone, or a clump
/// of leaves. Corners at one place move together, so it stays closed.
pub(super) fn lumpy(mut mesh: Mesh, amount: f64, ruffle: f64) -> Mesh {
    // Hashed from whole sixty-fourths, so every platform builds the same mesh.
    let noise = |p: [f32; 3], salt: u32| {
        let mixed = p
            .iter()
            .fold(salt.wrapping_mul(0x9e37_79b9) ^ 0x5bd1_e995, |h, v| {
                let h =
                    (h ^ (f64::from(*v) * 64.0).round() as i32 as u32).wrapping_mul(0x85eb_ca6b);
                h ^ (h >> 15)
            });
        f64::from(mixed.wrapping_mul(0x2c1b_3c6d) >> 8) / f64::from(1u32 << 23) - 1.0
    };
    for (position, normal) in mesh.positions.iter_mut().zip(&mut mesh.normals) {
        let at = *position;
        let reach = 1.0 + noise(at, 0) * amount;
        *position = at.map(|v| (f64::from(v) * reach) as f32);
        let tipped = DVec3::from_array(normal.map(f64::from))
            + DVec3::new(noise(at, 1), noise(at, 2), noise(at, 3)) * ruffle;
        *normal = tipped.normalize_or(DVec3::Y).to_array().map(|v| v as f32);
    }
    mesh
}

/// `put(parent, obj, x, y, z)`: position a part and append it to its parent.
pub fn put(parent: &mut Node, mut child: Node, x: f64, y: f64, z: f64) {
    child.position = DVec3::new(x, y, z);
    parent.children.push(child);
}

/// A part rotated by Euler angles (Three's XYZ order), for `put`.
pub fn rotated(mut node: Node, x: f64, y: f64, z: f64) -> Node {
    node.set_rotation_euler(x, y, z);
    node
}

/// `object.applyMatrix4(matrix)` for an object with automatic matrix updates:
/// premultiply its composed matrix and decompose the product back into the
/// node's position, rotation and scale.
pub fn apply_matrix_to_node(node: &mut Node, matrix: &DMat4) {
    let product = *matrix * compose(node.position, node.rotation, node.scale);
    let (position, rotation, scale) = decompose(&product);
    node.position = position;
    node.rotation = rotation;
    node.scale = scale;
}

/// `child.applyMatrix4(group.matrix)` for each of `group`'s children, appended to
/// `parent`: bakes an assembly's transform into its parts so a later batch merges
/// them with the parent's other parts.
pub fn adopt_children(parent: &mut Node, group: Node) {
    let matrix = compose(group.position, group.rotation, group.scale);
    for mut child in group.children {
        apply_matrix_to_node(&mut child, &matrix);
        parent.children.push(child);
    }
}

/// A part stretched between two points along its local y axis (the scenery's
/// `beam` helpers): positioned at the midpoint and turned from +y to the segment.
pub fn span_between(mut part: Node, from: DVec3, to: DVec3) -> Node {
    part.position = (from + to) * 0.5;
    part.rotation = quat_from_unit_vectors(DVec3::Y, normalize(to - from));
    part
}

/// `beam(group, a, b, width, color)`: a square box part between two authored
/// points (timbers, crane braces, rails, rigging and mooring lines).
pub(super) fn beam(group: &mut Node, a: [f64; 3], b: [f64; 3], width: f64, color: u32) {
    let (from, to) = (DVec3::from_array(a), DVec3::from_array(b));
    let part = box_part(width, from.distance(to), width, color, 0.0);
    group.children.push(span_between(part, from, to));
}
