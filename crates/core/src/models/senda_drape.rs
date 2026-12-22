//! Lays Senda's scenery, built on a level floor, over the level's ground
//! ([`senda_terrain`](crate::sim::senda_terrain)): every vertex rises by the ground's
//! height under it. The height is linear over the triangles of its grid, so a triangle
//! that spans the grid's lines is cut along them first: the paving's layers, a few
//! millimetres apart, then keep their distances exactly, however coarse each was built.

use std::collections::HashMap;
use std::sync::Arc;

use glam::{DMat4, DVec2, DVec3};

use super::tree_models::tree_part;
use crate::geometry::math::{normal_matrix, smoothstep, transform_point};
use crate::geometry::{Attribute, Mesh, narrow, widen};
use crate::scene::Node;
use crate::sim::senda_terrain::{TERRAIN_REACH, TERRAIN_STEP, Terrain, terrain};

/// How far (design m) the ground may leave a triangle's own plane before it is cut: for
/// the paving's stacked layers, for walls, which only run along it, and for the yard a
/// house's model carries.
const FLATNESS: f64 = 0.0012;
const WALL_FLATNESS: f64 = 0.03;
const YARD_FLATNESS: f64 = 0.004;
/// How far (design m) a wall's or a house's foot reaches under the ground it stands on,
/// and up to what height over the level floor its foot counts.
const FOOTING: f64 = 0.25;
const FOOT: f64 = 0.03;
/// Below the first of these heights (design m) a structure's outdoor parts lie on the
/// ground (its driveway, path, steps and planting); above the second they stand level
/// with it. How far (design m) outside its walls the ground takes over from its pad.
const YARD_HEIGHTS: (f64, f64) = (0.35, 0.9);
const YARD_EDGE: f64 = 0.35;
/// How far (design m) from a background tree's middle its trunk meets the ground.
const TREE_FOOT: f64 = 0.18;
/// How far (design m) either side of a vertex the slope its normal leans by is measured,
/// so the ground is lit as a rolling slope rather than facet by facet.
const NORMAL_REACH: f64 = 0.9;

/// Drapes everything under `root`, whose own frame has `metre` of its units to the
/// design's metre.
pub(super) fn drape(root: &mut Node, metre: f64) {
    let ground = terrain();
    let design = DMat4::from_scale(DVec3::splat(1.0 / metre));
    for child in &mut root.children {
        drape_node(child, design, ground, &Lay::Ground);
    }
}

/// How a mesh takes the ground.
enum Lay {
    /// Every vertex rises by the ground under it.
    Ground,
    /// The same over the ground's height at its middle, `base`, its foot sunk in it.
    #[cfg_attr(sloppy_geometry_only, allow(dead_code))]
    Wall { base: f64 },
    /// Level on its pad, at `base`, but for the low parts outside its walls, a box about
    /// `centre` reaching `half` along each of `axes`, which lie on the ground.
    #[cfg_attr(sloppy_geometry_only, allow(dead_code))]
    Structure {
        base: f64,
        centre: DVec2,
        axes: [DVec2; 2],
        half: DVec2,
    },
}

impl Lay {
    fn flatness(&self) -> f64 {
        match self {
            Lay::Ground => FLATNESS,
            Lay::Wall { .. } => WALL_FLATNESS,
            Lay::Structure { .. } => YARD_FLATNESS,
        }
    }

    /// How much (0 to 1) of the ground's shape a vertex takes.
    fn share(&self, at: DVec3) -> f64 {
        let Lay::Structure {
            centre, axes, half, ..
        } = self
        else {
            return 1.0;
        };
        let offset = DVec2::new(at.x, at.z) - *centre;
        let out = DVec2::new(offset.dot(axes[0]).abs(), offset.dot(axes[1]).abs()) - *half;
        let outside = smoothstep(out.x.max(out.y), 0.0, YARD_EDGE);
        outside * (1.0 - smoothstep(at.y, YARD_HEIGHTS.0, YARD_HEIGHTS.1))
    }

    /// How far a vertex built over the level floor rises over its model's base.
    fn rise(&self, at: DVec3, ground: &Terrain) -> f64 {
        let foot = if at.y < FOOT { FOOTING } else { 0.0 };
        let height = ground.height(DVec2::new(at.x, at.z));
        match self {
            Lay::Ground => height,
            Lay::Wall { base } => height - base - foot,
            Lay::Structure { base, .. } => {
                let share = self.share(at);
                (height - base) * share - foot * (1.0 - share)
            }
        }
    }
}

beyond_geometry! {
    /// The height (m) one of Senda's covers stands at: the ground's under its middle, and
    /// for a house and what is built onto its front or back, its house's pad's.
    pub fn stand_height(cover: &super::CoverShape) -> f64 {
        use super::cover_model::{SendaStand, senda_stand};
        use crate::sim::kinds::CoverKind;
        use crate::sim::senda_layout::SENDA_SCALE;
        let mut at = DVec2::new(cover.x, cover.z) / SENDA_SCALE;
        let stand = senda_stand(cover.kind, cover.color);
        if stand == SendaStand::Structure && cover.kind != CoverKind::House {
            // It keeps its house's level: the pad begins behind it.
            let half = cover.d / (2.0 * SENDA_SCALE);
            at -= stand_axes(cover)[1] * (half + ENTRY_TO_PAD);
        }
        terrain().height(at) * SENDA_SCALE
    }

    /// The directions (design x/z) a cover's width and depth run in.
    fn stand_axes(cover: &super::CoverShape) -> [DVec2; 2] {
        let turn = crate::sim::arena::box_turn(cover.kind, cover.house_plan);
        let (sin, cos) = turn.sin_cos();
        [DVec2::new(cos, -sin), DVec2::new(sin, cos)]
    }

    /// How far (design m) behind an entry its house's pad is measured.
    const ENTRY_TO_PAD: f64 = 1.0;

    /// Stands a cover's model, built on the level floor, on the ground at its place: a
    /// wall runs along the ground, a house or an entry stands level on its pad with its
    /// yard on the ground, and anything else stands on the ground under its middle.
    pub fn stand_cover(model: &mut Node, cover: &super::CoverShape) {
        use super::cover_model::{SendaStand, senda_stand};
        use crate::sim::senda_layout::SENDA_SCALE;
        let height = stand_height(cover);
        let base = height / SENDA_SCALE;
        let lay = match senda_stand(cover.kind, cover.color) {
            SendaStand::Wall => Some(Lay::Wall { base }),
            SendaStand::Structure => Some(Lay::Structure {
                base,
                centre: DVec2::new(cover.x, cover.z) / SENDA_SCALE,
                axes: stand_axes(cover),
                half: DVec2::new(cover.w, cover.d) / (2.0 * SENDA_SCALE),
            }),
            SendaStand::Post => None,
        };
        if let Some(lay) = lay {
            let design = DMat4::from_scale(DVec3::splat(1.0 / SENDA_SCALE));
            drape_node(model, design, terrain(), &lay);
        }
        model.position.y += height;
    }
}

/// The height (design m) a background tree's foot stands at: the lowest ground about its
/// trunk, so no side of it hangs over a slope.
fn tree_foot(at: DVec2, ground: &Terrain) -> f64 {
    [DVec2::X, DVec2::NEG_X, DVec2::Y, DVec2::NEG_Y]
        .map(|way| ground.height(at + way * TREE_FOOT))
        .into_iter()
        .fold(ground.height(at), f64::min)
}

fn drape_node(node: &mut Node, parent: DMat4, ground: &Terrain, lay: &Lay) {
    let world = node.world_matrix(parent);
    // A background tree stands upright whatever its ground does (and the Roblox export
    // knows it by its shape).
    if matches!(lay, Lay::Ground) && node.name == tree_part::CROWN {
        let rise = DVec3::Y * tree_foot(DVec2::new(world.w_axis.x, world.w_axis.z), ground);
        node.position += parent.inverse().transform_vector3(rise);
        return;
    }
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
            drawable.mesh = Arc::new(draped(&drawable.mesh, &world, &back, ground, lay));
        }
    }
    for child in &mut node.children {
        drape_node(child, world, ground, lay);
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

fn draped(mesh: &Mesh, world: &DMat4, back: &DMat4, ground: &Terrain, lay: &Lay) -> Mesh {
    let flatness = lay.flatness();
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
        positions: Vec::with_capacity(mesh.positions.len()),
        normals: Vec::with_capacity(mesh.normals.len()),
        uvs: Vec::with_capacity(mesh.uvs.len()),
        colors: Vec::with_capacity(mesh.colors.len()),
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
        let lifted = cut.at + DVec3::Y * lay.rise(cut.at, ground);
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
            let taken = lay.share(cut.at) * n.y;
            let leaned = DVec3::new(
                n.x - slope(DVec2::X * NORMAL_REACH) * taken,
                n.y,
                n.z - slope(DVec2::Y * NORMAL_REACH) * taken,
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
    for triangle in indices.as_chunks::<3>().0 {
        let corners = [0, 1, 2].map(|k| places[triangle[k] as usize]);
        let level = corners.iter().all(|&at| lay.share(at) == 0.0);
        if level || lies_flat(corners, ground, flatness) {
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
    trim(&mut out);
    out
}

/// Gives back the room a mesh's lists grew by and did not fill: a quarter of the scenery's
/// memory, which would last until its upload, and the page's heap never shrinks.
fn trim(mesh: &mut Mesh) {
    mesh.positions.shrink_to_fit();
    mesh.normals.shrink_to_fit();
    mesh.uvs.shrink_to_fit();
    mesh.colors.shrink_to_fit();
    if let Some(indices) = &mut mesh.indices {
        indices.shrink_to_fit();
    }
    for attribute in &mut mesh.attributes {
        attribute.data.shrink_to_fit();
    }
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
            for triangle in indices.as_chunks::<3>().0 {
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

    /// Every vertex of `node`, in the design's metres.
    fn places(node: &Node, parent: DMat4, out: &mut Vec<DVec3>) {
        let world = node.world_matrix(parent);
        if let Some(drawable) = &node.drawable {
            let positions = &drawable.mesh.positions;
            out.extend(positions.iter().map(|p| transform_point(&world, widen(*p))));
        }
        for child in &node.children {
            places(child, world, out);
        }
    }

    /// A cover's vertices as built on the level floor, and once stood on the ground.
    fn stood(cover: &super::super::CoverShape) -> (Vec<DVec3>, Vec<DVec3>) {
        use super::super::{TreeDetail, cover_model};
        let design = DMat4::from_scale(DVec3::splat(1.0 / crate::sim::senda_layout::SENDA_SCALE));
        let mut model = cover_model(cover, TreeDetail::Full);
        let (mut level, mut raised) = (Vec::new(), Vec::new());
        places(&model, design, &mut level);
        stand_cover(&mut model, cover);
        places(&model, design, &mut raised);
        (level, raised)
    }

    fn senda_covers(kind: crate::sim::kinds::CoverKind) -> Vec<super::super::CoverShape> {
        let covers = (crate::sim::senda_layout::SENDA_MAP.layout)();
        let of_kind = covers.iter().filter(|cover| cover.kind == kind);
        of_kind
            .map(|def| super::super::CoverShape {
                kind,
                x: def.x,
                z: def.z,
                w: def.w,
                d: def.d,
                h: def.h,
                color: def.color,
                timber_join: def.timber_join,
                house_plan: def.house_plan,
                broken: Default::default(),
                cracked: Default::default(),
            })
            .collect()
    }

    #[test]
    fn a_house_stands_level_with_its_yard_on_the_ground() {
        let ground = terrain();
        let houses = senda_covers(crate::sim::kinds::CoverKind::House);
        assert!(!houses.is_empty());
        for house in houses.iter().step_by(6) {
            let scale = crate::sim::senda_layout::SENDA_SCALE;
            let pad = ground.height(DVec2::new(house.x, house.z) / scale);
            let (level, raised) = stood(house);
            let top = |places: &[DVec3]| places.iter().map(|p| p.y).fold(f64::MIN, f64::max);
            assert!((top(&raised) - top(&level) - pad).abs() < 1e-4);
            let (half_w, half_d) = (house.w / 2.0 / scale, house.d / 2.0 / scale);
            let clear = half_w.hypot(half_d) + YARD_EDGE;
            let far = |p: &&DVec3| {
                let off = DVec2::new(p.x - house.x / scale, p.z - house.z / scale);
                off.length() > clear && p.y < pad + YARD_HEIGHTS.0
            };
            // What lies beyond the walls lies on the ground, not at the pad's level.
            for p in raised.iter().filter(far) {
                let over = p.y - ground.height(DVec2::new(p.x, p.z));
                assert!((-0.3..1.2).contains(&over), "{over} at {p}");
            }
        }
    }

    #[test]
    fn a_wall_follows_the_ground_from_end_to_end() {
        let ground = terrain();
        for wall in senda_covers(crate::sim::kinds::CoverKind::Boundary)
            .iter()
            .step_by(9)
        {
            let (level, raised) = stood(wall);
            let top = level.iter().map(|p| p.y).fold(f64::MIN, f64::max);
            for p in &raised {
                let over = p.y - ground.height(DVec2::new(p.x, p.z));
                assert!(
                    (-FOOTING - 1e-3..top + 1e-3).contains(&over),
                    "{over} at {p}"
                );
            }
            let foot = raised
                .iter()
                .map(|p| p.y - ground.height(DVec2::new(p.x, p.z)));
            assert!(
                foot.fold(f64::MAX, f64::min) < -0.1,
                "its foot is in the ground"
            );
        }
    }
}
