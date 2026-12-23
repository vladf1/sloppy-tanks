//! Port of `wreck-model.ts`: the burnt-out assemblies a destroyed vehicle leaves.
//!
//! Extract the part from a live model, center it, flatten every mesh into one
//! group with its transform baked, and batch once. Presentation registers each of
//! the chassis × assemblies once per page and draws instances of it for either team,
//! so the wreck is built on request rather than cached: a cache kept every wreck's
//! vertices on the CPU for good after the GPU had them (about 20 MB of the heap).
//!
//! The batched paint is then scorched: the plates take the scorch tile's burnt steel,
//! blackest round the openings the fire came out of ([`FireSource`]), under ash on the
//! faces that looked up and the last of the team paint on the sheltered sides, and the
//! gear is sooted. The vertices hold how much of each cover lies there and the instance
//! says whose paint it was: a copy of every wreck per team took 20 MB of the GPU's
//! memory on every map. Presentation burns the paint back and darkens the whole wreck
//! further as it ages.

use std::sync::{Arc, OnceLock};

use glam::{DMat4, DQuat, DVec2, DVec3};

use super::batching::batch;
use super::humvee_model::wreck_openings as humvee_wreck_openings;
use super::tank_model::{WreckPose, tank_model_variant, wreck_openings, wreck_pose};
use super::tank_surfaces::{
    burn_off_markings, is_camouflaged, is_signal_panel, is_track_belt, scorched_paint_material,
    paint_shares, sooted_gear_material, sooted_glass,
};
use super::{Team, VehicleKind, part};
use crate::geometry::{Attribute, Mesh, VERTEX_ALPHA};
use crate::geometry::math::{compose, decompose, hex_to_linear};
use crate::geometry::node_bounds;
use crate::scene::{Color, Node};
use crate::sim::data::vehicle;
use crate::sim::tank_dimensions::tank_hull;

pub use crate::sim::types::WreckPart;

/// Intact wrecks are centred on this fixed point rather than their bounds, so
/// they rest where the live vehicle stood.
const INTACT_CENTER: DVec3 = DVec3::new(0.0, 0.55, 0.0);

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum VentShape {
    Round,
    /// The long edge rises by this much per metre along the vehicle's Z axis.
    Rectangle {
        slope: f64,
    },
}

/// An opening a burning wreck's fire comes out of, in the wreck piece's own
/// centred frame before the vehicle scale (the frame [`wreck_model`] builds in).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct WreckVent {
    /// The middle of the opening's top.
    pub center: DVec3,
    /// Its half size across (x) and along (z) the vehicle.
    pub half_size: DVec2,
    pub shape: VentShape,
    /// How deep its floor lies below its top: zero for grilles and hatches on a
    /// flat deck, the well's depth for the open turret ring.
    pub depth: f64,
    /// The main blaze, which feeds the smoke column; the others lick out beside it.
    pub main: bool,
}

/// Where a wreck piece burns, main blaze first. A tracked hull that lost its
/// turret burns only through the exposed turret ring. Intact wrecks burn through
/// the engine bay and hatches, or the gunner's ring on a Humvee.
pub fn wreck_vents(kind: VehicleKind, wreck_part: WreckPart) -> &'static [WreckVent] {
    static VENTS: OnceLock<[[Vec<WreckVent>; 2]; 4]> = OnceLock::new();
    let vents = VENTS.get_or_init(|| {
        VehicleKind::ALL
            .map(|kind| [WreckPart::Intact, WreckPart::Hull].map(|part| vents(kind, part)))
    });
    match wreck_part {
        WreckPart::Intact => &vents[kind.index()][0],
        WreckPart::Hull => &vents[kind.index()][1],
        WreckPart::Turret | WreckPart::TurretBarrel | WreckPart::Barrel => &[],
    }
}

fn vents(kind: VehicleKind, wreck_part: WreckPart) -> Vec<WreckVent> {
    let offset = wreck_center(kind, wreck_part);
    let vent = |(top, half_size): (DVec3, DVec2), shape, depth, main| WreckVent {
        center: top - offset,
        half_size,
        shape,
        depth,
        main,
    };
    match wreck_openings(kind) {
        Some(tank) if wreck_part == WreckPart::Hull => {
            let (top, size, depth) = tank.ring;
            vec![vent((top, size), VentShape::Round, depth, true)]
        }
        Some(tank) => {
            // The largest grille feeds the smoke column. Keep a separate source
            // on each other grille so the steel between them stays clear.
            let mut grilles = tank.engine;
            grilles.sort_by(|a, b| b.1.element_product().total_cmp(&a.1.element_product()));
            grilles
                .into_iter()
                .enumerate()
                .map(|(i, g)| vent(g, VentShape::Rectangle { slope: 0.0 }, 0.0, i == 0))
                .chain(tank.hatches.map(|h| vent(h, VentShape::Round, 0.0, false)))
                .collect()
        }
        None => {
            let [left, right, ring] = humvee_wreck_openings();
            let hood = VentShape::Rectangle {
                slope: super::humvee_model::HOOD_SLOPE,
            };
            vec![
                vent(left, hood, 0.0, true),
                vent(right, hood, 0.0, false),
                vent(ring, VentShape::Round, 0.0, false),
            ]
        }
    }
}

/// The point a wreck piece is centred on (`build_wreck`): a whole wreck's fixed
/// rest point, a hull's bounds measured once with the live vehicle's (the open
/// turret ring stays inside them), divided out of the vehicle scale.
fn wreck_center(kind: VehicleKind, wreck_part: WreckPart) -> DVec3 {
    match wreck_part {
        WreckPart::Intact => INTACT_CENTER,
        _ => tank_hull(kind).center / vehicle(kind).scale,
    }
}

/// `wreckModel(kind, team, part)`: a flat group of batched meshes in the part's
/// centred frame, the same for both teams ([`burn_paint`]). The vehicle's overall
/// scale is not applied (the parts leave the scaled root), as in the TypeScript.
#[inline(never)]
pub fn wreck_model(kind: VehicleKind, wreck_part: WreckPart) -> Arc<Node> {
    Arc::new(build_wreck(kind, wreck_part))
}

fn take_child(parent: &mut Node, name: &str) -> Node {
    let index = parent
        .children
        .iter()
        .position(|child| child.name == name)
        .unwrap_or_else(|| panic!("vehicle models have a {name} part"));
    parent.children.remove(index)
}

fn build_wreck(kind: VehicleKind, wreck_part: WreckPart) -> Node {
    // Either team's vehicle: they differ only in paint, which burns to shares of it.
    let mut source = (*tank_model_variant(kind, Team::Blue, wreck_part == WreckPart::Hull)).clone();
    let hull = take_child(&mut source, part::HULL);
    let mut turret = take_child(&mut source, part::TURRET);
    let pose = wreck_pose(kind);
    if let Some(pose) = &pose
        && matches!(wreck_part, WreckPart::Intact | WreckPart::TurretBarrel)
    {
        knock_askew(&mut turret, pose, wreck_part == WreckPart::Intact);
    }
    let mut result = Node::group("wreck");
    result.children = match wreck_part {
        WreckPart::Intact => vec![hull, turret],
        WreckPart::Hull => vec![hull],
        WreckPart::Barrel => vec![take_child(&mut turret, part::BARREL)],
        WreckPart::Turret => {
            take_child(&mut turret, part::BARREL);
            vec![turret]
        }
        WreckPart::TurretBarrel => vec![turret],
    };
    let center = if wreck_part == WreckPart::Intact {
        INTACT_CENTER
    } else {
        node_bounds(&result, DMat4::IDENTITY).center()
    };
    for child in &mut result.children {
        child.position -= center;
    }
    let mut flat = Node::group("wreck");
    collect_meshes(&result, DMat4::IDENTITY, &mut flat.children);
    // Soot dulls the windows: glass batches with the rest as plain paint.
    for drawable in flat
        .children
        .iter_mut()
        .filter_map(|child| child.drawable.as_mut())
    {
        if let Some(glass) = sooted_glass(&drawable.material) {
            drawable.material = glass;
        }
    }
    // Cloth recognition panels burn away with the vehicle.
    flat.children.retain(|child| {
        child
            .drawable
            .as_ref()
            .is_none_or(|drawable| !is_signal_panel(&drawable.material))
    });
    batch(&mut flat);
    let fires = fire_sources(kind, wreck_part, center);
    for child in &mut flat.children {
        if let Some(drawable) = &mut child.drawable
            && drawable.material.vertex_colors
        {
            let mut mesh = (*drawable.mesh).clone();
            if is_camouflaged(&drawable.material) {
                burn_off_markings(&mut mesh);
                paint_shares(&mut mesh);
                burn_paint(&mut mesh, &fires);
                drawable.material = scorched_paint_material();
            } else if is_track_belt(&drawable.material) {
                // The aging shader draws the links from their UVs, told apart by the lift.
                for uv in &mut mesh.uvs {
                    uv[1] += BELT_UV_LIFT;
                }
                drawable.material = sooted_gear_material();
            } else {
                scorch(&mut mesh, &fires);
                // Embers keep the material that glows.
                if drawable.material.map.is_none() && drawable.material.emissive == Color(0) {
                    drawable.material = sooted_gear_material();
                }
            }
            drawable.mesh = Arc::new(mesh);
        }
    }
    // The wheels, belts, rubber and sooted glass now share one material and one draw.
    batch(&mut flat);
    flat
}

/// Added to a wreck's track belt UVs' v, far past any other part's
/// (`WRECK_BELT_V` in `wreck_aging.wgsl`).
const BELT_UV_LIFT: f32 = 64.0;

/// Turn a wreck's turret on its ring and droop its gun on the trunnions, rotating
/// the parts about those axes; with `hatches_blown`, embers glow in its hatches.
fn knock_askew(turret: &mut Node, pose: &WreckPose, hatches_blown: bool) {
    let about = |pivot: DVec3, rotation: DQuat| {
        DMat4::from_translation(pivot)
            * DMat4::from_quat(rotation)
            * DMat4::from_translation(-pivot)
    };
    let traverse = about(pose.ring, DQuat::from_rotation_y(pose.turret_yaw));
    let droop = about(pose.trunnion, DQuat::from_rotation_x(pose.gun_droop));
    if let Some(barrel) = turret
        .children
        .iter_mut()
        .find(|child| child.name == part::BARREL)
    {
        set_matrix(barrel, droop * barrel.local_matrix());
    }
    if hatches_blown {
        turret.children.push(pose.embers.clone());
    }
    let local = turret.local_matrix();
    set_matrix(turret, traverse * local);
}

fn set_matrix(node: &mut Node, matrix: DMat4) {
    let (position, rotation, scale) = decompose(&matrix);
    node.position = position;
    node.rotation = rotation;
    node.scale = scale;
}

/// A place the fire came out of, in a wreck piece's own frame: soot is blackest
/// within `radius` of `center` and thins over about `reach` metres past it.
struct FireSource {
    center: DVec3,
    radius: f64,
    reach: f64,
}

/// How far soot spreads from a turret ring, an engine grille and a hatch.
const RING_REACH: f64 = 0.6;
const ENGINE_REACH: f64 = 0.42;
const HATCH_REACH: f64 = 0.25;

/// Where the fire came out of a wreck piece centred on `center`: the turret ring, the
/// engine deck's grilles and the blown hatches.
fn fire_sources(kind: VehicleKind, wreck_part: WreckPart, center: DVec3) -> Vec<FireSource> {
    let source = |(top, half): (DVec3, DVec2), reach| FireSource {
        center: top - center,
        radius: half.min_element(),
        reach,
    };
    let hull = matches!(wreck_part, WreckPart::Intact | WreckPart::Hull);
    let turret = wreck_part != WreckPart::Hull && wreck_part != WreckPart::Barrel;
    let mut sources = Vec::new();
    if let Some(tank) = wreck_openings(kind) {
        sources.push(source((tank.ring.0, tank.ring.1), RING_REACH));
        if hull {
            sources.extend(tank.engine.iter().map(|&grille| source(grille, ENGINE_REACH)));
        }
        if turret {
            // A turret thrown without its gun is not knocked round (`build_wreck`).
            let hatches = match wreck_pose(kind) {
                Some(pose) if wreck_part == WreckPart::Turret => {
                    pose.hatches.map(|(top, radius)| (top, DVec2::splat(radius)))
                }
                _ => tank.hatches,
            };
            sources.extend(hatches.map(|hatch| source(hatch, HATCH_REACH)));
        }
    } else {
        let [left, right, ring] = humvee_wreck_openings();
        sources.push(source(ring, RING_REACH));
        if hull {
            sources.extend([left, right].map(|vent| source(vent, ENGINE_REACH)));
        }
    }
    sources
}

/// How sooted a point is: 1 at a fire's mouth, fading to 0.
fn soot_at(sources: &[FireSource], p: DVec3) -> f64 {
    sources
        .iter()
        .map(|fire| {
            let past = (p.distance(fire.center) - fire.radius).max(0.0) / fire.reach;
            (-past * past * 0.5).exp()
        })
        .fold(0.0, f64::max)
}

/// The longest side a burnt plate's triangle keeps where soot fades, and far from any
/// fire, growing by `SIDE_GROWTH` per metre between: a deck that was two triangles then
/// carries the fade, and plates the soot never reaches stay as they were.
const FINE_SIDE: f64 = 0.5;
const PLATE_SIDE: f64 = 2.0;
const SIDE_GROWTH: f64 = 1.5;
/// Triangles narrower than this (chamfers, ribs, trim) stay whole: too thin for a fade
/// to show.
const THIN_STRIP: f64 = 0.12;
/// Triangles a plate mesh may grow to, as a multiple of its own: a bound on the
/// splitting, well above what any wreck needs.
const MOST_SPLITS: usize = 3;

/// Split a non-indexed mesh's triangles at the middles of their sides until its vertices
/// can carry the soot of `sources`. Whether a side splits depends on that side alone, so
/// the plates that share it split it alike. `values` holds one number per vertex, split
/// with them.
fn split_plates(mesh: &mut Mesh, values: &mut Vec<f32>, sources: &[FireSource]) {
    fn middle<const N: usize>(a: [f32; N], b: [f32; N]) -> [f32; N] {
        std::array::from_fn(|c| (a[c] + b[c]) * 0.5)
    }
    // A side's length over the longest it may keep.
    let excess = |mesh: &Mesh, a: usize, b: usize| {
        let [a, b] = [a, b].map(|i| DVec3::from(mesh.positions[i].map(f64::from)));
        let length = a.distance(b);
        if length <= FINE_SIDE {
            return 0.0;
        }
        let middle = a.lerp(b, 0.5);
        let clear = sources
            .iter()
            .map(|fire| {
                middle.distance(fire.center) - length / 2.0 - fire.radius - 2.0 * fire.reach
            })
            .fold(f64::INFINITY, f64::min);
        length / (FINE_SIDE + SIDE_GROWTH * clear.max(0.0)).min(PLATE_SIDE)
    };
    // A triangle's height over its longest side.
    let width = |mesh: &Mesh, corner: usize| {
        let p = [0, 1, 2].map(|k| DVec3::from(mesh.positions[corner + k].map(f64::from)));
        let longest = (0..3)
            .map(|k| p[k].distance(p[(k + 1) % 3]))
            .fold(0.0, f64::max);
        (p[1] - p[0]).cross(p[2] - p[0]).length() / longest.max(1e-9)
    };
    let most = mesh.positions.len() * MOST_SPLITS;
    let mut triangle = 0;
    while triangle * 3 + 2 < mesh.positions.len() && mesh.positions.len() < most {
        let corner = triangle * 3;
        let sides = [0, 1, 2].map(|k| excess(mesh, corner + k, corner + (k + 1) % 3));
        let k = (0..3).fold(0, |best, k| if sides[k] > sides[best] { k } else { best });
        if sides[k] <= 1.0 || width(mesh, corner) < THIN_STRIP {
            triangle += 1;
            continue;
        }
        // This triangle keeps corners a and c, a copy takes b and c.
        let (a, b, c) = (corner + k, corner + (k + 1) % 3, corner + (k + 2) % 3);
        macro_rules! split {
            ($list:expr, $middle:expr) => {
                let m = $middle;
                let (end, far) = ($list[b], $list[c]);
                $list[b] = m;
                $list.extend([m, end, far]);
            };
        }
        split!(mesh.positions, middle(mesh.positions[a], mesh.positions[b]));
        split!(mesh.normals, middle(mesh.normals[a], mesh.normals[b]));
        split!(mesh.uvs, middle(mesh.uvs[a], mesh.uvs[b]));
        split!(mesh.colors, middle(mesh.colors[a], mesh.colors[b]));
        split!(values, (values[a] + values[b]) * 0.5);
    }
}

/// What lies on a wreck's plates where the scorch tile's field keeps it: ash on the
/// faces that looked up when it burnt, and the scorched paint, this share of its
/// brightness, on the sheltered sides.
const PAINT_KEPT: f64 = 0.8;
/// Either team's dark trim as shares of its paint and of the ash: their blend lands
/// within a few sRGB steps of both trims.
const TRIM_SHARES: (f64, f64) = (0.23, 0.16);
/// Upward normals between which a face changes from paint to ash.
const ASH_UP: (f64, f64) = (0.35, 0.75);
/// The share of rust along the plates' chamfered edges.
const EDGE_RUSTED: f64 = 0.7;
/// Live paint's vertex alphas above this mark a chamfer (`paint_alpha`).
const CHAMFER_ALPHA: f32 = 0.51;
/// The least any share is: the aging shader divides the tile by them.
const LEAST_SHARE: f64 = 0.02;

/// Vertex colors of a wreck's burnt plates (see `wreck_aging.wgsl`): how much team
/// paint, ash and rust cover them, and in the alpha, 0.5 to 1, how sooted they are. The
/// tile brings the burnt steel under it. `mesh` holds [`paint_shares`].
fn burn_paint(mesh: &mut Mesh, sources: &[FireSource]) {
    let count = mesh.positions.len();
    let mut alphas = mesh
        .attributes
        .iter()
        .find(|attribute| attribute.name == VERTEX_ALPHA)
        .map_or_else(|| vec![0.0; count], |attribute| attribute.data.clone());
    mesh.attributes.clear();
    split_plates(mesh, &mut alphas, sources);
    for (i, alpha) in alphas.iter_mut().enumerate() {
        let up = f64::from(mesh.normals[i][1]);
        let ashen = smooth01((up - ASH_UP.0) / (ASH_UP.1 - ASH_UP.0));
        let rusted = if *alpha > CHAMFER_ALPHA { EDGE_RUSTED } else { 0.0 };
        let color = &mut mesh.colors[i];
        let painted = PAINT_KEPT * (1.0 - ashen) * (1.0 - rusted);
        let [paint, trim, _] = color.map(|share| f64::from(share) * painted);
        let shares = [
            paint + trim * TRIM_SHARES.0,
            ashen * (1.0 - rusted) + trim * TRIM_SHARES.1,
            rusted,
        ];
        *color = shares.map(|share| share.max(LEAST_SHARE) as f32);
        let position = DVec3::from(mesh.positions[i].map(f64::from));
        *alpha = (0.5 + 0.5 * soot_at(sources, position)) as f32;
    }
    mesh.set_attribute(Attribute::vertex(VERTEX_ALPHA, 1, alphas));
}

/// Soot and blistered rust (sRGB) of a burnt-out hull.
const SOOT: u32 = 0x1d1916;
const RUST: u32 = 0x6b3b22;
/// Soot coverage: the least any vertex gets, how much the blotches add and the
/// extra on upward faces.
const SOOT_MIN: f64 = 0.3;
const SOOT_BLOTCH: f64 = 0.42;
const SOOT_TOP: f64 = 0.12;
/// Blotch scale (per metre) and how much of a rust patch shows.
const SCORCH_FREQUENCY: f64 = 2.3;
const RUST_STRENGTH: f64 = 0.55;

/// Burn the vertex colors of a batched wreck mesh, black at the mouths of `sources`.
fn scorch(mesh: &mut Mesh, sources: &[FireSource]) {
    let soot = hex_to_linear(SOOT);
    let rust = hex_to_linear(RUST);
    let normals = mesh.normals.clone();
    let (mut blotches, mut rust_patches) = (ValueNoise::new(), ValueNoise::new());
    for (i, color) in mesh.colors.iter_mut().enumerate() {
        let p = DVec3::from(mesh.positions[i].map(f64::from)) * SCORCH_FREQUENCY;
        let up = normals.get(i).map_or(0.0, |n| f64::from(n[1]).max(0.0));
        let blotch = blotches.at(p);
        let rusty = smooth01((rust_patches.at(p * 1.7 + DVec3::splat(19.3)) - 0.58) / 0.12);
        let position = DVec3::from(mesh.positions[i].map(f64::from));
        let burnt = (SOOT_MIN + SOOT_BLOTCH * blotch + SOOT_TOP * up)
            .max(soot_at(sources, position))
            .min(0.95);
        for c in 0..3 {
            let paint = f64::from(color[c]);
            let rusted = paint + (rust[c] - paint) * rusty * RUST_STRENGTH;
            color[c] = (rusted + (soot[c] - rusted) * burnt) as f32;
        }
    }
}

fn smooth01(x: f64) -> f64 {
    let t = x.clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

/// Smooth 3D value noise in [0, 1] on a unit lattice. It keeps the corner values
/// of the last cell it sampled: a batched wreck lists its vertices triangle by
/// triangle, part by part, so runs of them fall in one cell (the lattice is about
/// 0.4 m) and hashing its eight corners for every vertex was most of a wreck's
/// build.
struct ValueNoise {
    cell: DVec3,
    /// The cell's corners, x fastest, then y, then z.
    corners: [f64; 8],
}

impl ValueNoise {
    fn new() -> Self {
        Self {
            cell: DVec3::NAN,
            corners: [0.0; 8],
        }
    }

    fn at(&mut self, p: DVec3) -> f64 {
        let cell = p.floor();
        let f = p - cell;
        let s = f * f * (DVec3::splat(3.0) - 2.0 * f);
        // NaN never equals itself, so the first sample (and any NaN cell) hashes.
        if cell != self.cell {
            self.cell = cell;
            self.corners = [0, 1, 2, 3, 4, 5, 6, 7].map(|k| {
                lattice_value(
                    cell + DVec3::new(f64::from(k & 1), f64::from(k >> 1 & 1), f64::from(k >> 2)),
                )
            });
        }
        let c = self.corners;
        let lerp = |a: f64, b: f64, t: f64| a + (b - a) * t;
        let x00 = lerp(c[0], c[1], s.x);
        let x10 = lerp(c[2], c[3], s.x);
        let x01 = lerp(c[4], c[5], s.x);
        let x11 = lerp(c[6], c[7], s.x);
        lerp(lerp(x00, x10, s.y), lerp(x01, x11, s.y), s.z)
    }
}

/// The noise's value at a lattice corner.
fn lattice_value(q: DVec3) -> f64 {
    let mut h = (q.x as i64).wrapping_mul(73_856_093)
        ^ (q.y as i64).wrapping_mul(19_349_663)
        ^ (q.z as i64).wrapping_mul(83_492_791);
    h = (h ^ (h >> 13)).wrapping_mul(0x5bd1_e995);
    (h ^ (h >> 15)).rem_euclid(1000) as f64 / 999.0
}

/// Every mesh in the tree, in traversal order, with its parent's world transform
/// applied (`mesh.applyMatrix4(mesh.parent.matrixWorld)`): the product is
/// decomposed back into position, rotation and scale, so a sheared product loses
/// its shear exactly as Three.js did.
fn collect_meshes(node: &Node, parent_world: DMat4, out: &mut Vec<Node>) {
    // Hidden alternatives (the liveries a wreck does not wear), the live turret's deck
    // occlusion and the team's skirt signs stay out.
    if !node.visible || [part::TURRET_OCCLUSION, part::SKIRT_SIGN].contains(&node.name.as_str()) {
        return;
    }
    let world = parent_world * compose(node.position, node.rotation, node.scale);
    if node.drawable.is_some() {
        let (position, rotation, scale) = decompose(&world);
        out.push(Node {
            position,
            rotation,
            scale,
            children: Vec::new(),
            ..node.clone()
        });
    }
    for child in &node.children {
        collect_meshes(child, world, out);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use glam::Vec3Swizzles;

    use crate::geometry::Aabb;
    use crate::models::tank_surfaces::ember_material;

    #[test]
    fn splitting_a_plate_ends_on_its_own_and_keeps_its_surface() {
        let area = |mesh: &Mesh| -> f64 {
            mesh.positions
                .as_chunks::<3>()
                .0
                .iter()
                .map(|t| {
                    let p = t.map(|v| DVec3::from(v.map(f64::from)));
                    (p[1] - p[0]).cross(p[2] - p[0]).length() / 2.0
                })
                .sum()
        };
        let fire = [FireSource {
            center: DVec3::ZERO,
            radius: 0.5,
            reach: RING_REACH,
        }];
        for (width, length) in [(3.0, 6.0), (0.3, 6.0), (0.05, 6.0)] {
            let mut deck = crate::geometry::box_geometry(width, 0.4, length).to_non_indexed();
            // Many copies, so that the bound on splitting is far off.
            for _ in 0..4 {
                let copy = deck.clone();
                deck.positions.extend(copy.positions);
                deck.normals.extend(copy.normals);
                deck.uvs.extend(copy.uvs);
            }
            deck.colors = vec![[1.0; 3]; deck.positions.len()];
            let (before, whole) = (deck.positions.len(), area(&deck));
            let mut values = vec![0.0; before];
            split_plates(&mut deck, &mut values, &fire);
            assert_eq!(values.len(), deck.positions.len());
            assert!((area(&deck) - whole).abs() < whole * 1e-4);
        }
        for kind in VehicleKind::ALL {
            for part in [WreckPart::Intact, WreckPart::Hull, WreckPart::Turret] {
                let mut burnt = 0;
                for child in &wreck_model(kind, part).children {
                    let drawable = child.drawable.as_ref().unwrap();
                    if Arc::ptr_eq(&drawable.material, &scorched_paint_material()) {
                        burnt = drawable.mesh.positions.len();
                    }
                }
                assert!(burnt > 0 && burnt < 45_000, "{kind:?} {part:?}: {burnt}");
            }
        }
    }

    /// The bounds of a wreck's glowing embers: the open turret ring's floor, or
    /// the blown hatches. Batching bakes their paint into vertex colours but keeps
    /// their glow.
    fn embers(kind: VehicleKind, wreck_part: WreckPart) -> Aabb {
        let ember = ember_material();
        let mut glow = Node::group("embers");
        glow.children = wreck_model(kind, wreck_part)
            .children
            .iter()
            .filter(|child| {
                child.drawable.as_ref().is_some_and(|drawable| {
                    drawable.material.emissive == ember.emissive
                        && drawable.material.emissive_intensity == ember.emissive_intensity
                })
            })
            .cloned()
            .collect();
        node_bounds(&glow, DMat4::IDENTITY)
    }

    #[test]
    fn wrecks_burn_out_of_their_openings() {
        for kind in VehicleKind::ALL {
            for part in [WreckPart::Intact, WreckPart::Hull] {
                let vents = wreck_vents(kind, part);
                assert_eq!(vents.iter().filter(|vent| vent.main).count(), 1);
                assert!(vents[0].main, "{kind:?} {part:?}: the main blaze first");
                let bounds = node_bounds(&wreck_model(kind, part), DMat4::IDENTITY);
                for vent in vents {
                    // Over the piece and up on it (an intact wreck's turret stands
                    // above its engine deck), neither floating above it nor buried
                    // in its belly.
                    let (low, high) = (bounds.min - 0.01, bounds.max + 0.01);
                    let c = vent.center;
                    assert!(
                        c.x - vent.half_size.x >= low.x
                            && c.x + vent.half_size.x <= high.x
                            && c.z - vent.half_size.y >= low.z
                            && c.z + vent.half_size.y <= high.z
                            && c.y > bounds.min.y + 0.4 * bounds.size().y
                            && c.y <= high.y,
                        "{kind:?} {part:?} {vent:?} {bounds:?}"
                    );
                }
            }
            for part in [
                WreckPart::Turret,
                WreckPart::TurretBarrel,
                WreckPart::Barrel,
            ] {
                assert!(wreck_vents(kind, part).is_empty());
            }
            if kind == VehicleKind::Humvee {
                let [left, right, ring] = wreck_vents(kind, WreckPart::Intact) else {
                    panic!("two hood vents and the gunner's ring");
                };
                assert!(matches!(left.shape, VentShape::Rectangle { slope } if slope < 0.0));
                assert_eq!(left.shape, right.shape);
                assert!(left.center.x + left.half_size.x < 0.0);
                assert!(right.center.x - right.half_size.x > 0.0);
                assert_eq!(ring.shape, VentShape::Round);
                continue;
            }
            // The turret ring's fire stands in its smouldering well, and a burnout's
            // hatch fires in the hatches whose embers glow.
            let ring = embers(kind, WreckPart::Hull);
            let [vent] = wreck_vents(kind, WreckPart::Hull) else {
                panic!("{kind:?}: only the exposed turret well should burn");
            };
            assert!(
                (ring.center() - vent.center).xz().length() < 0.01,
                "{kind:?} {ring:?} {vent:?}"
            );
            assert!(
                (ring.size().x / 2.0 - vent.half_size.x).abs() < 0.01,
                "{kind:?} {ring:?} {vent:?}"
            );
            // Its flames rise from the well's floor.
            assert!(
                (ring.max.y - (vent.center.y - vent.depth)).abs() < 0.01,
                "{kind:?} {ring:?} {vent:?}"
            );
            let hatches = embers(kind, WreckPart::Intact);
            let [grilles @ .., first, second] = wreck_vents(kind, WreckPart::Intact) else {
                panic!("{kind:?}: engine deck and two hatches");
            };
            assert_eq!(vent.shape, VentShape::Round);
            assert!(grilles.len() >= 2);
            for (i, a) in grilles.iter().enumerate() {
                assert_eq!(a.shape, VentShape::Rectangle { slope: 0.0 });
                for b in &grilles[i + 1..] {
                    let gap = (a.center - b.center).xz().abs() - a.half_size - b.half_size;
                    assert!(gap.max_element() > 0.0, "metal separates the grilles");
                }
            }
            assert_eq!(
                (first.shape, second.shape),
                (VentShape::Round, VentShape::Round)
            );
            let middle = (first.center + second.center) / 2.0;
            assert!((hatches.center() - middle).xz().length() < 0.03, "{kind:?}");
        }
    }
}
