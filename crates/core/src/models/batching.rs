//! Port of `batch()` from `batching.ts`: merge a group's direct mesh children into
//! one mesh per draw material, baking their local transforms into the vertices.
//!
//! Opaque standard paint is baked into vertex colors so parts that differ only in
//! color share one white vertex-color material (and one draw); team paint keeps its
//! emissive glow as a material uniform. Parts of other materials merge per material.

use std::borrow::Borrow;
use std::sync::{Arc, Mutex};

use glam::DVec3;

use super::model_primitives::shadowed;
use crate::geometry::math::{compose, hex_to_linear};
use crate::geometry::{Attribute, Mesh};
use crate::scene::{Color, Effect, Material, Node, Shading};

/// The shared white clones: one per distinct painted material. They were keyed by
/// some of its fields, the others coming from whichever material asked first, so a
/// clone could depend on the order models were built in (scenery before or after
/// another map's covers), which the page's geometry cache must not.
static VERTEX_MATERIALS: Mutex<Vec<Arc<Material>>> = Mutex::new(Vec::new());

/// Whether a material's paint can be baked into vertex colors: opaque standard
/// surfaces without per-pixel alpha, vertex colors, an emissive map or custom
/// shading. The renderer batches parts at runtime by the same rule.
pub fn is_paintable(material: &Material) -> bool {
    material.shading == Shading::Standard
        && material.effect == Effect::None
        && !material.transparent
        && material.opacity == 1.0
        && material.alpha_test == 0.0
        && !material.vertex_colors
        && material.emissive_map.is_none()
}

/// The white, vertex-colored stand-in for a paintable material.
pub fn painted(material: &Material) -> Material {
    Material {
        color: Color(0xffffff),
        vertex_colors: true,
        ..material.clone()
    }
}

/// `vertexMaterial(source)`: the shared vertex-color clone for opaque standard
/// paint, or the source itself for anything else (unlit, transparent, cut-out,
/// already vertex-colored, emissive-mapped, or a custom effect).
pub fn vertex_material(source: &Arc<Material>) -> Arc<Material> {
    if !is_paintable(source) {
        return source.clone();
    }
    shared_vertex_material(&VERTEX_MATERIALS, painted(source))
}

/// The shared vertex material equal to `material`, which becomes it if none is.
fn shared_vertex_material(
    cache: &Mutex<Vec<Arc<Material>>>,
    material: impl Borrow<Material> + Into<Arc<Material>>,
) -> Arc<Material> {
    let mut materials = cache.lock().expect("vertex material cache");
    if let Some(held) = materials
        .iter()
        .find(|held| held.as_ref() == material.borrow())
    {
        return held.clone();
    }
    let material = material.into();
    materials.push(material.clone());
    material
}

/// Each shared vertex material's address (`shared_values::VERTEX_MATERIALS`).
pub(super) fn each_vertex_material(visit: &mut dyn FnMut(usize)) {
    for material in VERTEX_MATERIALS
        .lock()
        .expect("vertex material cache")
        .iter()
    {
        visit(Arc::as_ptr(material) as usize);
    }
}

/// The vertex material to use for one a model read back from the geometry cache
/// brings: the shared one equal to it, else this one, shared from now on.
pub(super) fn adopt_vertex_material(material: Arc<Material>) -> Arc<Material> {
    shared_vertex_material(&VERTEX_MATERIALS, material)
}

/// A mesh part and the paint to bake into its vertices, if its batch uses a
/// vertex-color material.
type PaintedPart = (Node, Option<Color>);

/// What a part's baked copy (de-indexed, moved into its parent's frame, its paint as
/// a vertex color) holds, read from its mesh without making that copy.
struct BakedLayout {
    vertices: usize,
    normals: bool,
    uvs: bool,
    colors: bool,
    /// Its attributes' names, sorted.
    names: Vec<&'static str>,
}

fn part_mesh(node: &Node) -> &Mesh {
    &node
        .drawable
        .as_ref()
        .expect("batched parts are meshes")
        .mesh
}

/// The length of a per-vertex array of `length` items once `mesh` is de-indexed: an
/// empty one stays empty (`Mesh::to_non_indexed`).
fn corners(mesh: &Mesh, length: usize) -> usize {
    match &mesh.indices {
        Some(indices) if length > 0 => indices.len(),
        Some(_) => 0,
        None => length,
    }
}

/// The number of values of `mesh`'s `attribute` once the mesh is de-indexed.
fn attribute_corners(mesh: &Mesh, attribute: &Attribute) -> usize {
    match &mesh.indices {
        Some(indices) if !attribute.per_instance => {
            indices.len() * usize::from(attribute.item_size)
        }
        _ => attribute.data.len(),
    }
}

fn baked_layout((node, paint): &PaintedPart) -> BakedLayout {
    let mesh = part_mesh(node);
    let vertices = corners(mesh, mesh.positions.len());
    let mut names: Vec<&'static str> = mesh.attributes.iter().map(|a| a.name).collect();
    names.sort_unstable();
    BakedLayout {
        vertices,
        normals: corners(mesh, mesh.normals.len()) > 0,
        uvs: corners(mesh, mesh.uvs.len()) > 0,
        colors: if paint.is_some() {
            vertices > 0
        } else {
            corners(mesh, mesh.colors.len()) > 0
        },
        names,
    }
}

/// `merge_geometries` of the parts de-indexed, moved into their parent's frame and
/// painted (their paint as a vertex color, when the batch uses a vertex-color
/// material), bit for bit, but written straight into the merged mesh: a baked copy of
/// every part beside the merge doubled the heap's peak for merged scenery (the quarry
/// walls run to hundreds of thousands of vertices). Each part's mesh goes once merged.
fn merge_baked(parts: Vec<PaintedPart>) -> Option<Mesh> {
    let layouts: Vec<BakedLayout> = parts.iter().map(baked_layout).collect();
    let filled = || {
        parts
            .iter()
            .zip(&layouts)
            .filter(|(_, layout)| layout.vertices > 0)
    };
    let Some(((template_node, _), template)) = filled().next() else {
        // Nothing to draw: the first part's attributes, empty.
        let first = part_mesh(&parts.first()?.0);
        return Some(Mesh {
            attributes: first
                .attributes
                .iter()
                .map(|attribute| Attribute {
                    data: Vec::new(),
                    ..attribute.clone()
                })
                .collect(),
            ..Mesh::default()
        });
    };
    // Like mergeGeometries, parts with mismatched attributes produce nothing.
    let layout = |layout: &BakedLayout| (layout.normals, layout.uvs, layout.colors);
    if !filled()
        .all(|(_, other)| layout(other) == layout(template) && other.names == template.names)
    {
        return None;
    }
    // Sized up front, as merge_geometries sizes its merge.
    let vertices: usize = filled().map(|(_, layout)| layout.vertices).sum();
    let sized = |present: bool| if present { vertices } else { 0 };
    let mut attributes = Vec::with_capacity(part_mesh(template_node).attributes.len());
    for attribute in &part_mesh(template_node).attributes {
        let mut values = 0;
        for ((node, _), _) in filled() {
            let source = part_mesh(node).attribute(attribute.name)?;
            if source.item_size != attribute.item_size {
                return None;
            }
            values += attribute_corners(part_mesh(node), source);
        }
        attributes.push(Attribute {
            data: Vec::with_capacity(values),
            ..attribute.clone()
        });
    }
    let mut merged = Mesh {
        positions: Vec::with_capacity(vertices),
        normals: Vec::with_capacity(sized(template.normals)),
        uvs: Vec::with_capacity(sized(template.uvs)),
        colors: Vec::with_capacity(sized(template.colors)),
        indices: None,
        attributes,
    };
    for ((node, paint), layout) in parts.into_iter().zip(layouts) {
        if layout.vertices == 0 {
            continue;
        }
        let transform = compose(node.position, node.rotation, node.scale);
        let paint = paint.map(|Color(hex)| hex_to_linear(hex).map(|channel| channel as f32));
        merged.extend_baked(part_mesh(&node), &transform, paint);
    }
    Some(merged)
}

/// `paintMesh(mesh)`: give one standalone mesh the shared vertex-color material of
/// batched parts, baking its paint into a new color attribute (the geometry keeps
/// its index). Meshes whose material keeps its own shader are unchanged.
pub fn paint_mesh(node: &mut Node) {
    let Some(drawable) = &mut node.drawable else {
        return;
    };
    let source = &drawable.material;
    let painted = vertex_material(source);
    if Arc::ptr_eq(&painted, source) {
        return;
    }
    let [r, g, b] = hex_to_linear(source.color.0);
    let mesh = Arc::make_mut(&mut drawable.mesh);
    mesh.colors = vec![[r as f32, g as f32, b as f32]; mesh.positions.len()];
    drawable.material = painted;
}

/// [`batch`] a group's direct mesh children square by square: parts whose bounds
/// centre in the same `cell`-metre square of the x/z plane merge together, so a view
/// culls the squares it cannot see instead of drawing one merge that spans the map.
pub fn batch_in_cells(group: &mut Node, cell: f64) {
    let mut cells: Vec<((i64, i64), Node)> = Vec::new();
    let mut kept = Vec::new();
    for child in std::mem::take(&mut group.children) {
        let Some(drawable) = child.drawable.as_ref().filter(|d| d.instances.is_none()) else {
            kept.push(child);
            continue;
        };
        let (low, high) = drawable.mesh.positions.iter().fold(
            (DVec3::splat(f64::INFINITY), DVec3::splat(f64::NEG_INFINITY)),
            |(low, high), p| {
                let p = DVec3::new(p[0].into(), p[1].into(), p[2].into());
                (low.min(p), high.max(p))
            },
        );
        let centre = compose(child.position, child.rotation, child.scale)
            .transform_point3((low + high) / 2.0);
        let key = (
            (centre.x / cell).floor() as i64,
            (centre.z / cell).floor() as i64,
        );
        match cells.iter_mut().find(|(at, _)| *at == key) {
            Some((_, square)) => square.children.push(child),
            None => {
                let mut square = Node::group("");
                square.children.push(child);
                cells.push((key, square));
            }
        }
    }
    group.children = kept;
    for (_, mut square) in cells {
        batch(&mut square);
        group.children.append(&mut square.children);
    }
}

/// `batch(group)`: replace the group's direct, non-instanced mesh children with
/// one merged mesh per draw material, appended after the remaining children in
/// order of first use. Nested groups (movable assemblies) are left alone. Merged
/// meshes cast and receive shadows and have an identity transform.
pub fn batch(group: &mut Node) {
    let mut batches: Vec<(Arc<Material>, Vec<PaintedPart>)> = Vec::new();
    let mut kept = Vec::with_capacity(group.children.len());
    for child in std::mem::take(&mut group.children) {
        let Some(drawable) = child.drawable.as_ref().filter(|d| d.instances.is_none()) else {
            kept.push(child);
            continue;
        };
        let source = drawable.material.clone();
        let material = vertex_material(&source);
        let paint = (!Arc::ptr_eq(&material, &source)).then_some(source.color);
        match batches.iter_mut().find(|(m, _)| Arc::ptr_eq(m, &material)) {
            Some((_, parts)) => parts.push((child, paint)),
            None => batches.push((material, vec![(child, paint)])),
        }
    }
    group.children = kept;
    for (material, parts) in batches {
        if let Some(merged) = merge_baked(parts) {
            group.children.push(shadowed(Arc::new(merged), material));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::{box_geometry, merge_geometries, sphere_geometry};
    use glam::DQuat;

    /// The batch as it was before it merged in place: every part baked into a copy of
    /// its own, then the copies merged. [`batch`] must give the same meshes, bit for bit.
    fn batch_through_copies(group: &mut Node) {
        fn baked_part(node: Node, paint: Option<Color>) -> Mesh {
            let transform = compose(node.position, node.rotation, node.scale);
            let mesh = node.drawable.expect("batched parts are meshes").mesh;
            let mut baked = match Arc::try_unwrap(mesh) {
                Ok(mesh) if mesh.indices.is_none() => mesh,
                Ok(mesh) => mesh.to_non_indexed(),
                Err(shared) => shared.to_non_indexed(),
            };
            baked.apply_matrix4(&transform);
            if let Some(Color(hex)) = paint {
                let [r, g, b] = hex_to_linear(hex);
                baked.colors = vec![[r as f32, g as f32, b as f32]; baked.positions.len()];
            }
            baked
        }
        let mut batches: Vec<(Arc<Material>, Vec<PaintedPart>)> = Vec::new();
        let mut kept = Vec::new();
        for child in std::mem::take(&mut group.children) {
            let Some(drawable) = child.drawable.as_ref().filter(|d| d.instances.is_none()) else {
                kept.push(child);
                continue;
            };
            let source = drawable.material.clone();
            let material = vertex_material(&source);
            let paint = (!Arc::ptr_eq(&material, &source)).then_some(source.color);
            match batches.iter_mut().find(|(m, _)| Arc::ptr_eq(m, &material)) {
                Some((_, parts)) => parts.push((child, paint)),
                None => batches.push((material, vec![(child, paint)])),
            }
        }
        group.children = kept;
        for (material, parts) in batches {
            let baked: Vec<Mesh> = parts
                .into_iter()
                .map(|(node, paint)| baked_part(node, paint))
                .collect();
            if let Some(merged) = merge_geometries(&baked.iter().collect::<Vec<_>>()) {
                group.children.push(shadowed(Arc::new(merged), material));
            }
        }
    }

    /// Every stored bit of a mesh, its arrays' capacities and its attributes' settings.
    fn bits(mesh: &Mesh) -> Vec<u64> {
        let mut bits = vec![
            mesh.positions.capacity() as u64,
            mesh.normals.capacity() as u64,
            mesh.uvs.capacity() as u64,
            mesh.colors.capacity() as u64,
            u64::from(mesh.indices.is_some()),
        ];
        let floats = mesh.positions.iter().flatten();
        let floats = floats.chain(mesh.normals.iter().flatten());
        let floats = floats.chain(mesh.uvs.iter().flatten());
        let floats = floats.chain(mesh.colors.iter().flatten());
        bits.extend(floats.map(|v| u64::from(v.to_bits())));
        for attribute in &mesh.attributes {
            bits.push(attribute.name.len() as u64);
            bits.push(u64::from(attribute.item_size) << 1 | u64::from(attribute.per_instance));
            bits.push(attribute.data.capacity() as u64);
            bits.extend(attribute.data.iter().map(|v| u64::from(v.to_bits())));
        }
        bits
    }

    fn part(mesh: Arc<Mesh>, material: &Arc<Material>, at: [f64; 3], turn: f64) -> Node {
        let mut node = Node::mesh(mesh, material.clone());
        node.position = DVec3::from_array(at);
        node.rotation = DQuat::from_euler(glam::EulerRot::YXZ, turn, turn * 0.3, -turn * 0.7);
        node.scale = DVec3::new(1.0, 1.5 + turn, 0.75);
        node
    }

    /// Groups covering what a batch meets: indexed and non-indexed meshes, held by one
    /// part or shared, painted or already vertex-coloured, extra attributes, parts
    /// without vertices and layouts that cannot merge.
    fn groups() -> Vec<Node> {
        let paint = Arc::new(Material::standard(0x8a6b3c, 0.8, 0.1));
        let other_paint = Arc::new(Material::standard(0x335577, 0.8, 0.1));
        let unlit = Arc::new(Material {
            shading: crate::scene::Shading::Basic,
            ..Material::standard(0x223344, 1.0, 0.0)
        });
        let coloured = Arc::new(Material {
            vertex_colors: true,
            ..Material::standard(0xffffff, 0.6, 0.0)
        });
        let sphere = Arc::new(sphere_geometry(0.7, 9, 6));
        let box_mesh = Arc::new(box_geometry(1.0, 2.0, 0.5));
        let flat = Arc::new(box_geometry(0.4, 0.4, 3.0).to_non_indexed());
        let mut swaying = box_geometry(2.0, 1.0, 1.0);
        let corners = swaying.vertex_count();
        swaying.set_attribute(Attribute::vertex(
            "sway",
            2,
            (0..corners * 2).map(|i| i as f32 * 0.25).collect(),
        ));
        swaying.colors = vec![[0.2, 0.4, 0.6]; corners];
        let swaying = Arc::new(swaying);
        let mut tinted = sphere_geometry(0.3, 5, 4);
        tinted.colors = vec![[0.9, 0.1, 0.3]; tinted.vertex_count()];
        let tinted = Arc::new(tinted);
        let empty = Arc::new(Mesh::default());

        let mut mixed = Node::group("mixed");
        mixed.children = vec![
            part(sphere.clone(), &paint, [1.0, 0.0, 2.0], 0.3),
            part(
                Arc::new(box_geometry(3.0, 0.2, 1.0)),
                &other_paint,
                [0.0, 1.0, 0.0],
                1.1,
            ),
            part(empty.clone(), &paint, [0.0, 0.0, 0.0], 0.0),
            part(flat.clone(), &paint, [-4.0, 0.5, 1.0], -0.4),
            part(
                Arc::new(box_geometry(1.0, 1.0, 1.0).to_non_indexed()),
                &unlit,
                [2.0, 0.0, -1.0],
                2.0,
            ),
            part(sphere.clone(), &unlit, [5.0, 2.0, 0.0], 0.9),
            part(swaying.clone(), &coloured, [0.0, 0.0, 7.0], 0.2),
            part(swaying.clone(), &coloured, [3.0, 0.0, 7.0], 1.7),
            part(box_mesh.clone(), &paint, [9.0, 1.0, 1.0], 3.0),
            part(flat, &other_paint, [1.0, 1.0, -9.0], 0.05),
            Node::group("assembly"),
        ];
        // Parts without vertices only.
        let mut nothing = Node::group("nothing");
        nothing.children = vec![
            part(empty.clone(), &paint, [0.0; 3], 0.0),
            part(empty, &unlit, [1.0; 3], 0.0),
        ];
        // One vertex-coloured part without the attribute the others have: no merge.
        let mut mismatched = Node::group("mismatched");
        mismatched.children = vec![
            part(swaying.clone(), &coloured, [0.0; 3], 0.1),
            part(tinted, &coloured, [1.0; 3], 0.2),
            part(sphere, &paint, [2.0; 3], 0.4),
        ];
        vec![mixed, nothing, mismatched]
    }

    #[test]
    fn batching_in_place_gives_the_meshes_of_batching_through_copies() {
        for (mut group, mut reference) in groups().into_iter().zip(groups()) {
            batch(&mut group);
            batch_through_copies(&mut reference);
            assert_eq!(
                group.children.len(),
                reference.children.len(),
                "{}",
                group.name
            );
            for (made, expected) in group.children.iter().zip(&reference.children) {
                let (Some(made), Some(expected)) = (&made.drawable, &expected.drawable) else {
                    assert_eq!(made.name, expected.name);
                    continue;
                };
                assert_eq!(made.material, expected.material, "{}", group.name);
                assert_eq!(bits(&made.mesh), bits(&expected.mesh), "{}", group.name);
            }
        }
    }

    #[test]
    fn a_painted_lookup_reuses_an_equal_decoded_material() {
        let cache = Mutex::new(Vec::new());
        let source = Material::standard(0xab3412, 0.2, 0.5);
        let decoded = Arc::new(painted(&source));
        let adopted = shared_vertex_material(&cache, decoded.clone());
        assert!(Arc::ptr_eq(&decoded, &adopted));
        assert!(Arc::ptr_eq(
            &decoded,
            &shared_vertex_material(&cache, painted(&source))
        ));

        let other_color = Material {
            color: Color(0x009977),
            ..source
        };
        assert!(Arc::ptr_eq(
            &decoded,
            &shared_vertex_material(&cache, painted(&other_color))
        ));
    }
}
