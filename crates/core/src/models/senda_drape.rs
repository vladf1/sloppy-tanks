//! Lays Senda's scenery, built on a level floor, over the level's ground
//! ([`senda_terrain`](crate::sim::senda_terrain)): every vertex rises by the ground's
//! height under it. The height is linear over the triangles of its grid, so a triangle
//! that spans the grid's lines is cut along them first: the paving's layers, a few
//! millimetres apart, then keep their distances exactly, however coarse each was built.

use std::collections::HashMap;
use std::sync::Arc;

use glam::{DMat4, DVec2, DVec3};

use crate::geometry::math::{normal_matrix, transform_point};
use crate::geometry::{Attribute, Mesh, narrow, widen};
use crate::scene::Node;
use crate::sim::senda_terrain::{TERRAIN_REACH, TERRAIN_STEP, Terrain, terrain};

/// How far (design m) the ground may leave a triangle's own plane before it is cut: for
/// the paving's stacked layers, and for walls, which only run along it.
const FLATNESS: f64 = 0.0012;
const WALL_FLATNESS: f64 = 0.03;
/// How far (design m) a wall's foot reaches under the ground it follows, and up to what
/// height over the level floor its foot counts.
const FOOTING: f64 = 0.2;
const FOOT: f64 = 0.03;
/// How far (design m) either side of a vertex the slope its normal leans by is measured,
/// so the ground is lit as a rolling slope rather than facet by facet.
const NORMAL_REACH: f64 = 0.9;

/// Drapes everything under `root`, whose own frame has `metre` of its units to the
/// design's metre.
pub(super) fn drape(root: &mut Node, metre: f64) {
    let ground = terrain();
    let design = DMat4::from_scale(DVec3::splat(1.0 / metre));
    for child in &mut root.children {
        drape_node(child, design, ground, false);
    }
}

beyond_geometry! {
    /// Stands a cover's model, built on the level floor, on the ground at its place: a
    /// wall runs along the ground, its foot sunk in it, and anything else stands on the
    /// ground's height under its middle.
    pub fn stand_cover(model: &mut Node, kind: crate::sim::kinds::CoverKind, x: f64, z: f64) {
        use crate::sim::kinds::CoverKind;
        use crate::sim::senda_layout::SENDA_SCALE;
        if matches!(kind, CoverKind::Concrete | CoverKind::Boundary) {
            let design = DMat4::from_scale(DVec3::splat(1.0 / SENDA_SCALE));
            drape_node(model, design, terrain(), true);
        } else {
            model.position.y += crate::sim::senda_terrain::senda_height(x, z);
        }
    }
}

fn drape_node(node: &mut Node, parent: DMat4, ground: &Terrain, wall: bool) {
    let world = node.world_matrix(parent);
    if let Some(drawable) = &mut node.drawable {
        let back = world.inverse();
        if let Some(instances) = &mut drawable.instances {
            for instance in instances {
                let placed = world * instance.matrix;
                let at = placed.w_axis;
                let rise = DVec3::Y * ground.height(DVec2::new(at.x, at.z));
                instance.matrix = back * DMat4::from_translation(rise) * placed;
            }
        } else {
            drawable.mesh = Arc::new(draped(&drawable.mesh, &world, &back, ground, wall));
        }
    }
    for child in &mut node.children {
        drape_node(child, world, ground, wall);
    }
}

/// A vertex being cut: its place in the design's frame and where its other values lie
/// between the source triangle's corners.
#[derive(Clone, Copy)]
struct Cut {
    at: DVec3,
    share: DVec3,
}

impl Cut {
    fn lerp(self, other: Cut, t: f64) -> Cut {
        Cut {
            at: self.at.lerp(other.at, t),
            share: self.share.lerp(other.share, t),
        }
    }
}

fn draped(mesh: &Mesh, world: &DMat4, back: &DMat4, ground: &Terrain, wall: bool) -> Mesh {
    let flatness = if wall { WALL_FLATNESS } else { FLATNESS };
    let places: Vec<DVec3> = mesh
        .positions
        .iter()
        .map(|p| transform_point(world, widen(*p)))
        .collect();
    let indices: Vec<u32> = match &mesh.indices {
        Some(indices) => indices.clone(),
        None => (0..mesh.positions.len() as u32).collect(),
    };
    let mut out = Mesh {
        attributes: mesh
            .attributes
            .iter()
            .map(|attribute| Attribute {
                name: attribute.name,
                item_size: attribute.item_size,
                data: if attribute.per_instance {
                    attribute.data.clone()
                } else {
                    Vec::with_capacity(attribute.data.len())
                },
                per_instance: attribute.per_instance,
            })
            .collect(),
        ..Mesh::default()
    };
    let mut kept = vec![u32::MAX; places.len()];
    let mut made: HashMap<[u32; 5], u32> = HashMap::new();
    let mut draped_indices: Vec<u32> = Vec::with_capacity(indices.len());
    // Normals follow a surface leaning with the ground: the lift's inverse transpose.
    let to_world = normal_matrix(world);
    let to_node = normal_matrix(back);
    let mut push = |triangle: &[u32], cut: Cut| -> u32 {
        let index = out.positions.len() as u32;
        let flat = DVec2::new(cut.at.x, cut.at.z);
        let foot = if wall && cut.at.y < FOOT {
            FOOTING
        } else {
            0.0
        };
        let lifted = cut.at + DVec3::Y * (ground.height(flat) - foot);
        out.positions.push(narrow(transform_point(back, lifted)));
        let corners = [0, 1, 2].map(|k| triangle[k] as usize);
        let share = cut.share.to_array();
        if !mesh.normals.is_empty() {
            let normal: DVec3 = (0..3)
                .map(|k| widen(mesh.normals[corners[k]]) * share[k])
                .sum();
            let n = (to_world * normal).normalize_or_zero();
            let slope = |step: DVec2| {
                (ground.height(flat + step) - ground.height(flat - step)) / (2.0 * NORMAL_REACH)
            };
            let leaned = DVec3::new(
                n.x - slope(DVec2::X * NORMAL_REACH) * n.y,
                n.y,
                n.z - slope(DVec2::Y * NORMAL_REACH) * n.y,
            );
            out.normals
                .push(narrow((to_node * leaned).normalize_or_zero()));
        }
        if !mesh.uvs.is_empty() {
            out.uvs.push(blend(&mesh.uvs, corners, share));
        }
        if !mesh.colors.is_empty() {
            out.colors.push(blend(&mesh.colors, corners, share));
        }
        for (attribute, source) in out.attributes.iter_mut().zip(&mesh.attributes) {
            if source.per_instance {
                continue;
            }
            let size = usize::from(source.item_size);
            for item in 0..size {
                let value: f64 = (0..3)
                    .map(|k| f64::from(source.data[corners[k] * size + item]) * share[k])
                    .sum();
                attribute.data.push(value as f32);
            }
        }
        index
    };
    let mut pieces: Vec<Vec<Cut>> = Vec::new();
    for triangle in indices.chunks_exact(3) {
        let corners = [0, 1, 2].map(|k| places[triangle[k] as usize]);
        if lies_flat(corners, ground, flatness) {
            for (k, &source) in triangle.iter().enumerate() {
                let known = &mut kept[source as usize];
                if *known == u32::MAX {
                    let mut share = [0.0; 3];
                    share[k] = 1.0;
                    *known = push(
                        triangle,
                        Cut {
                            at: corners[k],
                            share: DVec3::from_array(share),
                        },
                    );
                }
                draped_indices.push(*known);
            }
            continue;
        }
        cut_along_grid(corners, &mut pieces);
        for piece in &pieces {
            let fan: Vec<u32> = piece
                .iter()
                .map(|&cut| {
                    // The same edge point of the triangle beside this one is one vertex
                    // where both read the same source corners.
                    let key = edge_key(triangle, cut);
                    match key.and_then(|key| made.get(&key).copied()) {
                        Some(index) => index,
                        None => {
                            let index = push(triangle, cut);
                            if let Some(key) = key {
                                made.insert(key, index);
                            }
                            index
                        }
                    }
                })
                .collect();
            for k in 1..fan.len() - 1 {
                draped_indices.extend([fan[0], fan[k], fan[k + 1]]);
            }
        }
    }
    out.indices = Some(draped_indices);
    out
}

/// What names a cut vertex on one of its triangle's edges or corners, the same for both
/// triangles along the edge; none for one inside the triangle.
fn edge_key(triangle: &[u32], cut: Cut) -> Option<[u32; 5]> {
    const NONE: f64 = 1e-9;
    let share = cut.share.to_array();
    let mut ends: Vec<(u32, f64)> = (0..3)
        .filter(|&k| share[k] > NONE)
        .map(|k| (triangle[k], share[k]))
        .collect();
    ends.sort_by_key(|&(corner, _)| corner);
    let place = |v: f64| (v * 1024.0).round() as i64 as u32;
    match ends[..] {
        [(corner, _)] => Some([corner, corner, 0, 0, 0]),
        [(a, _), (b, _)] => Some([a, b, place(cut.at.x), place(cut.at.y), place(cut.at.z)]),
        _ => None,
    }
}

fn blend<const N: usize>(values: &[[f32; N]], corners: [usize; 3], share: [f64; 3]) -> [f32; N] {
    std::array::from_fn(|i| {
        (0..3)
            .map(|k| f64::from(values[corners[k]][i]) * share[k])
            .sum::<f64>() as f32
    })
}

/// Whether the ground under a triangle is as flat as the triangle itself: at every node
/// of the grid under it, and halfway along its edges.
fn lies_flat(corners: [DVec3; 3], ground: &Terrain, flatness: f64) -> bool {
    let flat = corners.map(|p| DVec2::new(p.x, p.z));
    let heights = flat.map(|p| ground.height(p));
    let (low, high) = (
        flat[0].min(flat[1]).min(flat[2]),
        flat[0].max(flat[1]).max(flat[2]),
    );
    if (low.max(DVec2::splat(-TERRAIN_REACH)))
        .cmpge(high.min(DVec2::splat(TERRAIN_REACH)))
        .all()
    {
        return true;
    }
    for k in 0..3 {
        let (a, b) = (k, (k + 1) % 3);
        // Along an edge the ground bends only where it crosses the grid's lines.
        let steps = (flat[a].distance(flat[b]) / (TERRAIN_STEP * 0.33)).ceil() as usize;
        for step in 1..steps.max(2) {
            let t = step as f64 / steps.max(2) as f64;
            let off = ground.height(flat[a].lerp(flat[b], t))
                - (heights[a] + (heights[b] - heights[a]) * t);
            if off.abs() > flatness {
                return false;
            }
        }
    }
    let area = (flat[1] - flat[0]).perp_dot(flat[2] - flat[0]);
    if area.abs() < 1e-9 {
        return true;
    }
    let (from, to) = ((low / TERRAIN_STEP).ceil(), (high / TERRAIN_STEP).floor());
    let mut z = from.y;
    while z <= to.y {
        let mut x = from.x;
        while x <= to.x {
            let p = DVec2::new(x, z) * TERRAIN_STEP;
            let u = (p - flat[0]).perp_dot(flat[2] - flat[0]) / area;
            let v = (flat[1] - flat[0]).perp_dot(p - flat[0]) / area;
            if u >= 0.0 && v >= 0.0 && u + v <= 1.0 {
                let plane =
                    heights[0] + (heights[1] - heights[0]) * u + (heights[2] - heights[0]) * v;
                if (ground.height(p) - plane).abs() > flatness {
                    return false;
                }
            }
            x += 1.0;
        }
        z += 1.0;
    }
    true
}

/// Cuts a triangle along the grid's lines: those of constant x and z, and the diagonals
/// its cells split along.
fn cut_along_grid(corners: [DVec3; 3], pieces: &mut Vec<Vec<Cut>>) {
    pieces.clear();
    pieces.push(
        corners
            .iter()
            .zip([DVec3::X, DVec3::Y, DVec3::Z])
            .map(|(&at, share)| Cut { at, share })
            .collect(),
    );
    let lines: [fn(DVec3) -> f64; 3] = [|p| p.x, |p| p.z, |p| p.x + p.z];
    let mut cut = Vec::new();
    for (family, line) in lines.into_iter().enumerate() {
        let reach = if family == 2 { 2.0 } else { 1.0 } * TERRAIN_REACH;
        for piece in pieces.drain(..) {
            split_by(piece, line, reach, &mut cut);
        }
        std::mem::swap(pieces, &mut cut);
    }
}

/// Cuts a convex piece where `line` passes each multiple of the grid's step within
/// `reach`.
fn split_by(mut piece: Vec<Cut>, line: fn(DVec3) -> f64, reach: f64, out: &mut Vec<Vec<Cut>>) {
    const TOUCH: f64 = 1e-6;
    let high = piece.iter().map(|c| line(c.at)).fold(f64::MIN, f64::max);
    let low = piece.iter().map(|c| line(c.at)).fold(f64::MAX, f64::min);
    let mut at = ((low.max(-reach) + TOUCH) / TERRAIN_STEP).ceil() * TERRAIN_STEP;
    while at < high.min(reach) - TOUCH {
        let (mut below, mut above) = (Vec::new(), Vec::new());
        for k in 0..piece.len() {
            let (a, b) = (piece[k], piece[(k + 1) % piece.len()]);
            let (da, db) = (line(a.at) - at, line(b.at) - at);
            if da <= TOUCH {
                below.push(a);
            }
            if da >= -TOUCH {
                above.push(a);
            }
            if (da < -TOUCH && db > TOUCH) || (da > TOUCH && db < -TOUCH) {
                let crossing = a.lerp(b, da / (da - db));
                below.push(crossing);
                above.push(crossing);
            }
        }
        if below.len() > 2 {
            out.push(below);
        }
        if above.len() < 3 {
            return;
        }
        piece = above;
        at += TERRAIN_STEP;
    }
    out.push(piece);
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::plane_geometry_segments;
    use crate::scene::Material;

    #[test]
    fn a_coarse_slab_and_a_fine_one_lie_on_the_same_ground() {
        let ground = terrain();
        for segments in [1, 7, 40] {
            let mut plane = plane_geometry_segments(40.0, 30.0, segments, segments);
            plane.rotate_x(-std::f64::consts::FRAC_PI_2);
            let mut root = Node::group("");
            let mut slab = Node::mesh(Arc::new(plane), Arc::new(Material::default()));
            slab.position = DVec3::new(9.3, 0.05, -41.7);
            root.children.push(slab);
            drape(&mut root, 1.0);
            let slab = &root.children[0];
            let mesh = &slab.drawable.as_ref().unwrap().mesh;
            let indices = mesh.indices.as_ref().unwrap();
            let mut area = 0.0;
            for triangle in indices.chunks_exact(3) {
                let at =
                    [0, 1, 2].map(|k| widen(mesh.positions[triangle[k] as usize]) + slab.position);
                let middle = (at[0] + at[1] + at[2]) / 3.0;
                let off = middle.y - 0.05 - ground.height(DVec2::new(middle.x, middle.z));
                assert!(off.abs() < 0.002, "{off} at {middle} of {segments}");
                area += (at[1] - at[0]).cross(at[2] - at[0]).y / 2.0;
            }
            assert!((area - 1200.0).abs() < 0.05, "{area}");
        }
    }
}
