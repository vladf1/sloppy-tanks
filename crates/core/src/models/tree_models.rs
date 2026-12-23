//! Six tree families (pine, spruce, fir, oak, birch, aspen), seeded by position:
//! textured limbs and alpha-tested foliage cards (needle sprays on conifers, leaf
//! sprigs on broadleaves). The cards shade as one rounded crown: their normals lean
//! out of the crown and their vertex colors darken its interior and underside, so
//! a crown reads as a soft mass of leaves instead of the faceted lobes
//! `tree-models.ts` drew.
//!
//! A full-detail tree (a cover) is an unnamed group at the tree's x/z holding
//! [`tree_part::STUMP`] (batched bark and roots, then the hidden
//! [`tree_part::CUT_SURFACE`]) and [`tree_part::CROWN`]. The crown holds the
//! shedding boughs first (named by the damage stage that drops them, see
//! [`tree_part::BRANCH_STAGE_1`]), each centred on its own bounds, then the batched
//! trunk and foliage. A background tree is one unbatched group (itself named
//! `trunk-and-crown`, as in the TypeScript) without stump or boughs, and its
//! foliage does not sway: it bakes into world-space scenery.
//!
//! Proportions (family, height, stump) come from the simulation's
//! [`tree_proportions`], which also sizes the tree's collider and stump.

use std::f64::consts::PI;
use std::sync::Arc;

use glam::{DMat4, DVec3};

use super::batching::{batch, paint_mesh};
use super::effects_scenery::FOLIAGE;
use super::model_primitives::{Cache, shadowed, span_between};
use crate::geometry::math::{
    hex_to_linear, lerp_color, multiply_hex, quat_from_euler, smoothstep, transform_point,
};
use crate::geometry::{CylinderGeometry, Mesh, narrow, node_bounds};
use crate::scene::{Color, Effect, Material, Node, Side, TextureRef, TextureSource};
use crate::sim::grown_layout::{TreePart, grown_layout, grows};
use crate::sim::math::Random;
use crate::sim::tree_layout::{
    BROADLEAF_STEM_TOP, CONIFER_STEM_TOP, GOLDEN_ANGLE, LayoutDetail, tree_layout,
};

mod grown_crown;
mod tree_growth;
use crate::sim::tree_proportions::{TreeProportions, tree_proportions};
pub use grown_crown::grown_pieces;
pub use tree_growth::tree_pieces;

/// Node names that presentation looks up on a full-detail tree.
pub mod tree_part {
    /// The trunk, boughs and foliage (TS `userData.crown`): hidden when felled.
    pub const CROWN: &str = "trunk-and-crown";
    /// The rooted stump group that stays after the tree is felled.
    pub const STUMP: &str = "rooted-stump";
    /// The splintered end grain on the stump (TS `userData.cutSurface`): shown when felled.
    pub const CUT_SURFACE: &str = "exposed-wood";
    /// A bough dropped at the first damage (TS `name = "shedding-branch"` with
    /// `userData.dropStage = 1`); the stage lives in the name here.
    pub const BRANCH_STAGE_1: &str = "shedding-branch-1";
    /// A bough dropped at 35% health (`dropStage = 2`).
    pub const BRANCH_STAGE_2: &str = "shedding-branch-2";
}

/// `TREE_FAMILIES`, indexed by [`TreeProportions::family`].
pub const TREE_FAMILIES: [&str; 6] = ["Pine", "Spruce", "Fir", "Oak", "Birch", "Aspen"];

/// Where a tree grows and its authored footprint and height (`Pick<Cover, ...>`).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct TreeShape {
    pub x: f64,
    pub z: f64,
    pub w: f64,
    pub d: f64,
    pub h: f64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TreeDetail {
    /// A cover tree: stump, boughs that shed, batched crown.
    Full,
    /// Distant scenery: fewer tiers, clumps and cards, no stump or bark limbs.
    /// Each tree's colour lives in its vertex colours, so a whole forest cell
    /// draws in four materials (bark, birch bark, needles, leaves).
    Background,
    /// Far woods on the ranges' feet and the valley's rim: a background tree
    /// with fewer whorls, clumps and cards, seen only across the valley.
    Distant,
}

impl TreeDetail {
    fn background(self) -> bool {
        self != TreeDetail::Full
    }

    fn layout(self) -> LayoutDetail {
        match self {
            TreeDetail::Full => LayoutDetail::Full,
            TreeDetail::Background => LayoutDetail::Background,
            TreeDetail::Distant => LayoutDetail::Distant,
        }
    }
}

/// What a tree's crown sheds when it is hit or felled, for presentation's falling
/// leaves: needles or leaves, their average sRGB color, and the crown's height
/// range and horizontal radius above the tree's base.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct TreeFoliage {
    pub conifer: bool,
    pub color: u32,
    pub bottom: f64,
    pub top: f64,
    pub radius: f64,
}

/// The foliage a tree at `c` grows (see [`TreeFoliage`]).
pub fn tree_foliage(c: &TreeShape) -> TreeFoliage {
    let TreeProportions { family, height, .. } = tree_proportions(c.x, c.z, c.w, c.d, c.h);
    let conifer = family < 3;
    TreeFoliage {
        conifer,
        color: foliage_color(family),
        bottom: height * if conifer { 0.25 } else { 0.42 },
        top: height * 0.92,
        radius: c.w.min(c.d) * 0.42,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
enum TreeSurface {
    Bark,
    Birch,
    Rings,
    /// Broadleaf sprig cards (`leaf-sprigs.webp`, see [`OAK_CELLS`]).
    LeafSprigs,
    ConiferSpray,
}

impl TreeSurface {
    fn texture(self) -> &'static str {
        match self {
            TreeSurface::Bark => "textures/trees/bark.webp",
            TreeSurface::Birch => "textures/trees/birch.webp",
            TreeSurface::Rings => "textures/trees/rings.webp",
            TreeSurface::LeafSprigs => "textures/trees/leaf-sprigs.webp",
            TreeSurface::ConiferSpray => "textures/trees/conifer-spray.webp",
        }
    }

    fn foliage(self) -> bool {
        matches!(self, TreeSurface::LeafSprigs | TreeSurface::ConiferSpray)
    }
}

/// Foliage below this texture alpha is cut out.
const FOLIAGE_CUTOFF: f32 = 0.35;

/// Every tree surface side by side in one texture (`generate-tree-atlas.ts`), so a
/// tree's crown, each of its boughs and a whole cell of background trees draw in
/// one material: limbs, foliage and cut wood share its alpha-tested, double-sided
/// surface (bark is opaque in it). Width and height in texels.
const TREE_ATLAS: &str = "textures/trees/atlas.webp";
const TREE_ATLAS_SIZE: [f64; 2] = [1792.0, 512.0];
/// Texels kept clear of a column's edges, so filtering never reaches the next one.
const TREE_ATLAS_INSET: f64 = 1.5;
/// Bark relief over the whole atlas: the foliage takes a little of it too.
const TREE_ATLAS_BUMP: f32 = 0.035;

impl TreeSurface {
    /// Its column of [`TREE_ATLAS`]: left edge and width in texels, and the
    /// fraction of the column's height one tile of the surface fills (the 256 px
    /// surfaces stack twice in their 512 px column).
    fn atlas_column(self) -> (f64, f64, f64) {
        match self {
            TreeSurface::Bark => (0.0, 256.0, 0.5),
            TreeSurface::Birch => (256.0, 256.0, 0.5),
            TreeSurface::Rings => (512.0, 256.0, 0.5),
            TreeSurface::LeafSprigs => (768.0, 512.0, 1.0),
            TreeSurface::ConiferSpray => (1280.0, 512.0, 1.0),
        }
    }

    /// The surface whose own texture a material maps, if any.
    fn of(material: &Material) -> Option<Self> {
        let path = match &material.map.as_ref()?.source {
            TextureSource::File(path) => *path,
            TextureSource::Generated(_) => return None,
        };
        [
            TreeSurface::Bark,
            TreeSurface::Birch,
            TreeSurface::Rings,
            TreeSurface::LeafSprigs,
            TreeSurface::ConiferSpray,
        ]
        .into_iter()
        .find(|kind| kind.texture() == path)
    }
}

/// The atlas material, swaying like foliage or (background trees) still.
static ATLAS_SURFACES: Cache<bool, Material> = Cache::new("tree_models::ATLAS_SURFACES");

fn atlas_surface(sway: bool) -> Arc<Material> {
    ATLAS_SURFACES.get_or_insert(sway, || {
        let map = TextureRef {
            anisotropy: 4,
            ..TextureRef::file(TREE_ATLAS)
        };
        Material {
            map: Some(map.clone()),
            roughness: 1.0,
            metalness: 0.0,
            bump_map: Some(map),
            bump_scale: TREE_ATLAS_BUMP,
            alpha_test: FOLIAGE_CUTOFF,
            alpha_to_coverage: true,
            side: Side::Double,
            vertex_colors: true,
            effect: if sway {
                Effect::Custom {
                    name: FOLIAGE,
                    params: Vec::new(),
                }
            } else {
                Effect::None
            },
            ..Material::default()
        }
    })
}

/// Move every tree surface under `node` onto the atlas: UVs into the surface's
/// column, the material's tint into the vertex colours.
fn into_atlas(node: &mut Node, sway: bool) {
    let atlas = atlas_surface(sway);
    let mut stack = vec![node];
    while let Some(node) = stack.pop() {
        if let Some(drawable) = &mut node.drawable
            && let Some(kind) = TreeSurface::of(&drawable.material)
        {
            let (left, width, tile) = kind.atlas_column();
            let [r, g, b] = hex_to_linear(drawable.material.color.0).map(|c| c as f32);
            // Batched and tinted meshes are the tree's own: convert them in place.
            let mesh = Arc::make_mut(&mut drawable.mesh);
            for uv in &mut mesh.uvs {
                let u = f64::from(uv[0]).clamp(0.0, 1.0);
                let texel = left + TREE_ATLAS_INSET + u * (width - 2.0 * TREE_ATLAS_INSET);
                uv[0] = (texel / TREE_ATLAS_SIZE[0]) as f32;
                uv[1] = (f64::from(uv[1]) * tile) as f32;
            }
            if drawable.material.vertex_colors && mesh.colors.len() == mesh.positions.len() {
                for color in &mut mesh.colors {
                    *color = [color[0] * r, color[1] * g, color[2] * b];
                }
            } else {
                mesh.colors = vec![[r, g, b]; mesh.positions.len()];
            }
            drawable.material = atlas.clone();
        }
        stack.extend(node.children.iter_mut());
    }
}

/// Shared tree materials by surface, color, whether foliage sways and whether
/// vertex colours carry the tint (background trees).
static SURFACES: Cache<(TreeSurface, u32, bool, bool), Material> =
    Cache::new("tree_models::SURFACES");
static GEOMETRY: Cache<TreeGeometry, Mesh> = Cache::new("tree_models::GEOMETRY");

/// `surface(kind, color)`: shared textured tree materials. Foliage cards are
/// alpha-tested, drawn from both sides with alpha to coverage and shaded by their
/// vertex colors; `sway` gives them the [`FOLIAGE`] effect.
fn surface(kind: TreeSurface, color: u32, sway: bool) -> Arc<Material> {
    surface_with(kind, color, sway, false)
}

/// A background tree's white material: its tint, and every tree's own variation,
/// are in the mesh's vertex colours, so trees of every family merge per cell.
fn tinted_surface(kind: TreeSurface) -> Arc<Material> {
    surface_with(kind, 0xffffff, false, true)
}

fn surface_with(kind: TreeSurface, color: u32, sway: bool, tinted: bool) -> Arc<Material> {
    SURFACES.get_or_insert((kind, color, sway, tinted), || {
        let map = TextureRef {
            anisotropy: 4,
            ..TextureRef::file(kind.texture())
        };
        let foliage = kind.foliage();
        Material {
            map: Some(map.clone()),
            color: Color(color),
            roughness: 1.0,
            metalness: 0.0,
            bump_map: (!foliage).then_some(map),
            bump_scale: if kind == TreeSurface::Bark {
                0.055
            } else {
                0.018
            },
            alpha_test: if foliage { FOLIAGE_CUTOFF } else { 0.0 },
            alpha_to_coverage: foliage,
            side: if foliage { Side::Double } else { Side::Front },
            vertex_colors: foliage || tinted,
            effect: if sway {
                Effect::Custom {
                    name: FOLIAGE,
                    params: Vec::new(),
                }
            } else {
                Effect::None
            },
            ..Material::default()
        }
    })
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
enum TreeGeometry {
    Stem,
    ConiferStem,
    /// A broadleaf trunk, tapering as it divides into the crown's limbs.
    BroadleafStem,
    Branch,
    Root,
    StumpBark(u32),
    StumpCut(u32),
}

fn open_cylinder(radius_top: f64, radial_segments: u32) -> Mesh {
    CylinderGeometry {
        radius_top,
        radius_bottom: 1.0,
        height: 1.0,
        radial_segments,
        height_segments: 1,
        open_ended: true,
    }
    .build()
}

fn geometry(kind: TreeGeometry) -> Arc<Mesh> {
    GEOMETRY.get_or_insert(kind, || match kind {
        TreeGeometry::Stem => open_cylinder(0.6, 8),
        TreeGeometry::ConiferStem => open_cylinder(CONIFER_STEM_TOP, 7),
        TreeGeometry::BroadleafStem => open_cylinder(BROADLEAF_STEM_TOP, 8),
        TreeGeometry::Branch => open_cylinder(0.6, 5),
        TreeGeometry::Root => open_cylinder(0.3, 6),
        TreeGeometry::StumpBark(variant) => stump_geometry(variant).0,
        TreeGeometry::StumpCut(variant) => stump_geometry(variant).1,
    })
}

/// `stumpGeometry(variant)`: irregular flared bark and the matching splintered
/// break, with long slivers standing up from the end grain where the trunk tore.
fn stump_geometry(variant: u32) -> (Mesh, Mesh) {
    let mut rng = Random::new(f64::from(variant) * 17597.0 + 79.0);
    let sides = 10u32;
    let radii: Vec<f64> = (0..sides).map(|_| rng.range(0.9, 1.1)).collect();
    let tops: Vec<f64> = (0..sides).map(|_| rng.range(0.91, 1.09)).collect();
    let angle = |j: f64| (j / f64::from(sides)) * PI * 2.0;
    let mut vertices = Vec::new();
    let mut uvs = Vec::new();
    let mut indices = Vec::new();
    for row in 0..3u32 {
        for i in 0..=sides {
            let j = i % sides;
            let a = angle(f64::from(j));
            let radius = radii[j as usize] * [1.5, 1.12, 1.0][row as usize];
            let top = tops[j as usize];
            vertices.extend_from_slice(&[
                a.sin() * radius,
                if row == 2 { top } else { f64::from(row) * 0.42 },
                a.cos() * radius,
            ]);
            uvs.extend_from_slice(&[
                f64::from(i) / f64::from(sides),
                if row == 2 {
                    top * 0.55
                } else {
                    f64::from(row) * 0.23
                },
            ]);
            if row < 2 && i < sides {
                let n = row * (sides + 1) + i;
                indices.extend_from_slice(&[
                    n,
                    n + 1,
                    n + sides + 1,
                    n + 1,
                    n + sides + 2,
                    n + sides + 1,
                ]);
            }
        }
    }
    let mut bark = Mesh::from_f64(&vertices, &[], &uvs, Some(indices));
    bark.compute_vertex_normals();
    // The break: the bark rim, an inner ring of slivers (every third one long) and
    // a raised heart, faceted like torn wood.
    let rim = |j: u32| {
        let a = angle(f64::from(j % sides));
        let r = radii[(j % sides) as usize];
        DVec3::new(a.sin() * r, tops[(j % sides) as usize], a.cos() * r)
    };
    let inner: Vec<DVec3> = (0..sides)
        .map(|j| {
            let a = angle(f64::from(j) + 0.5);
            let r = rng.range(0.42, 0.62);
            let rise = if j % 3 == 0 {
                rng.range(0.45, 0.8)
            } else {
                rng.range(0.02, 0.22)
            };
            DVec3::new(a.sin() * r, 1.0 + rise, a.cos() * r)
        })
        .collect();
    let heart = DVec3::new(rng.range(-0.1, 0.1), 1.0 + rng.range(0.15, 0.35), 0.0);
    let mut cap_vertices = Vec::new();
    let mut cap_uvs = Vec::new();
    let mut corner = |p: DVec3| {
        cap_vertices.extend_from_slice(&[p.x, p.y, p.z]);
        cap_uvs.extend_from_slice(&[0.5 + p.x / 2.4, 0.5 + p.z / 2.4]);
    };
    for j in 0..sides {
        let (a, b) = (inner[j as usize], inner[((j + 1) % sides) as usize]);
        for p in [rim(j), rim(j + 1), a, a, rim(j + 1), b, heart, a, b] {
            corner(p);
        }
    }
    let mut cut = Mesh::from_f64(&cap_vertices, &[], &cap_uvs, None);
    cut.compute_vertex_normals();
    (bark, cut)
}

/// The light the foot of a trunk keeps at the ground, and how high (m) its shade reaches.
const FOOT_LIGHT: f32 = 0.5;
const FOOT_SHADE: f32 = 0.55;

/// Darken a batched stump toward the ground its roots dive into, so it stands in the
/// soil rather than on it.
fn shade_foot(stump: &mut Node) {
    for drawable in stump
        .children
        .iter_mut()
        .filter_map(|n| n.drawable.as_mut())
    {
        let mesh = Arc::make_mut(&mut drawable.mesh);
        for (color, position) in mesh.colors.iter_mut().zip(&mesh.positions) {
            let up = (position[1] / FOOT_SHADE).clamp(0.0, 1.0);
            *color = color.map(|c| c * (FOOT_LIGHT + (1.0 - FOOT_LIGHT) * up));
        }
    }
}

/// `mesh(parent, geo, mat, x, y, z, sx, sy, sz)`: a shadowed part, appended.
fn add_mesh(
    parent: &mut Node,
    mesh: Arc<Mesh>,
    material: Arc<Material>,
    position: DVec3,
    scale: DVec3,
) -> &mut Node {
    let mut node = shadowed(mesh, material);
    node.position = position;
    node.scale = scale;
    parent.children.push(node);
    parent.children.last_mut().expect("just pushed")
}

/// `limb(parent, mat, from, to, radius, root)`: a tapered open cylinder from `from`
/// to `to`.
fn limb(
    parent: &mut Node,
    material: Arc<Material>,
    from: DVec3,
    to: DVec3,
    radius: f64,
    root: bool,
) -> &mut Node {
    let kind = if root {
        TreeGeometry::Root
    } else if radius < 0.15 {
        TreeGeometry::Branch
    } else {
        TreeGeometry::Stem
    };
    let mut node = shadowed(geometry(kind), material);
    node.scale = DVec3::new(radius, (to - from).length(), radius);
    parent.children.push(span_between(node, from, to));
    parent.children.last_mut().expect("just pushed")
}

/// Leaf tint per family; it multiplies the foliage texture.
const LEAF_COLORS: [u32; 6] = [0xa9b892, 0x97ab9a, 0xa6b795, 0xb4b99a, 0xbcc39e, 0xc6c39a];
/// Bark tint per family: warm pine, grey-brown spruce, fir and oak; the pale
/// families use their own birch bark colors.
const BARK_COLORS: [u32; 4] = [0xb89c86, 0x9e9286, 0xa6998c, 0x9e9488];
const BIRCH_COLORS: [u32; 2] = [0xe5ddc5, 0xc4c6a0];
const RINGS_COLOR: u32 = 0xd9b77f;
/// The average color of each foliage texture's leaves, for colors derived from it.
const SPRIG_GREEN: u32 = 0x738a45;
const SPRAY_GREEN: u32 = 0x7a915b;
/// Golden-angle step between successive whorls, lobes and cards.
/// The cells of `leaf-sprigs.webp` as (u0, v0, u1, v1) with V up the image: two
/// lobed oak sprigs across its top half, two small ovate sprigs below. Each sprig's
/// twig enters at the bottom centre of its cell.
const OAK_CELLS: [[f64; 4]; 2] = [[0.0, 0.5, 0.5, 1.0], [0.5, 0.5, 1.0, 1.0]];
const OVATE_CELLS: [[f64; 4]; 2] = [[0.0, 0.0, 0.5, 0.5], [0.5, 0.0, 1.0, 0.5]];

/// A unit hash of a tree's seed, for its own colour: kept off the tree's random
/// stream, so its shape stays the one the simulation sized.
fn seed_unit(seed: u32, salt: u32) -> f64 {
    let mut h = seed.wrapping_mul(0x9e37_79b9) ^ salt.wrapping_mul(0x85eb_ca6b);
    h ^= h >> 15;
    h = h.wrapping_mul(0x2c1b_3c6d);
    h ^= h >> 12;
    h = h.wrapping_mul(0x297a_2d39);
    h ^= h >> 15;
    f64::from(h) / 4_294_967_296.0
}

/// Late-summer colour turning in some broadleaves: aspen and birch gold, oak russet.
const TURNING_GOLD: u32 = 0xf0c85a;
const TURNING_RUSSET: u32 = 0xd8955a;

/// How a tree is coloured.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum TreeLook {
    /// Its family's leaves and bark.
    #[default]
    Family,
    /// The Neighborhood's parkway trees: sycamores in autumn leaf on pale mottled
    /// trunks, whatever family shaped them.
    StreetSycamore,
}

/// The parkway sycamores' leaves, linear tints over the sprig texture's green (they may
/// pass 1: the product stays a leaf's colour): a fresh mid green, on some trees going to
/// olive; the share of a tree's sprays that have yellowed, least and most, and what
/// yellowing makes of their green; each tree this much lighter or darker either way. Their
/// bark, birch's pale bark darker.
const SYCAMORE_GREEN: [f64; 3] = [0.54, 0.6, 0.6];
const SYCAMORE_OLIVE: [f64; 3] = [0.62, 0.61, 0.66];
const SYCAMORE_TURNING: (f64, f64) = (0.05, 0.3);
/// How gradually sprays yellow, from the first to turn to those still green.
const TURNING_SPREAD: f64 = 0.3;
const YELLOWED: [f64; 3] = [1.13, 1.02, 1.0];
const SYCAMORE_VALUE: f64 = 0.14;
const SYCAMORE_BARK: u32 = 0xcdc3ad;

/// Leaves are lighter than their texture's and families' colours multiply to: this much,
/// so a crown in the sun is about as light as the lawn and never the brightest green.
const LEAF_LIFT: f64 = 1.06;
/// The hues a species' trees come in (deep green, olive and a cooler grey-green), and how
/// far one tree's lightness strays from its own either way.
const OWN_HUES: [[f64; 3]; 3] = [[0.86, 0.94, 0.86], [1.12, 0.97, 0.88], [0.92, 1.0, 1.12]];
const OWN_VALUE: f64 = 0.12;

/// A cover tree's own linear leaf tint over its family's colour, so neighbours of one
/// species differ.
fn own_tint(seed: u32) -> [f64; 3] {
    let value = LEAF_LIFT * (1.0 + (seed_unit(seed, 14) - 0.5) * 2.0 * OWN_VALUE);
    let hue = (seed_unit(seed, 15) * OWN_HUES.len() as f64) as usize;
    OWN_HUES[hue.min(OWN_HUES.len() - 1)].map(|c| c * value)
}

/// A tree's bark surface, its bark's sRGB colour, its foliage material's colour and its
/// leaves' linear tint, for its `look`, `family` and `seed`.
fn look_colors(look: TreeLook, family: u32, seed: u32) -> (TreeSurface, u32, u32, [f64; 3]) {
    match look {
        TreeLook::Family if family == 4 || family == 5 => (
            TreeSurface::Birch,
            BIRCH_COLORS[family as usize - 4],
            LEAF_COLORS[family as usize],
            own_tint(seed),
        ),
        TreeLook::Family => (
            TreeSurface::Bark,
            BARK_COLORS[family as usize],
            LEAF_COLORS[family as usize],
            own_tint(seed),
        ),
        TreeLook::StreetSycamore => {
            let leaf = lerp_color(SYCAMORE_GREEN, SYCAMORE_OLIVE, seed_unit(seed, 11));
            let value = 1.0 + (seed_unit(seed, 13) - 0.5) * 2.0 * SYCAMORE_VALUE;
            (
                TreeSurface::Birch,
                SYCAMORE_BARK,
                0xffffff,
                leaf.map(|c| c * value),
            )
        }
    }
}

/// The share of a tree's sprays that have yellowed, for its `look` and `seed`.
fn yellowed_share(look: TreeLook, seed: u32) -> f64 {
    let (least, most) = SYCAMORE_TURNING;
    match look {
        TreeLook::Family => 0.0,
        TreeLook::StreetSycamore => least + (most - least) * seed_unit(seed, 12),
    }
}

/// A background tree's linear foliage and bark tints: its family's colours, each
/// tree a little lighter or darker, warmer or cooler than its neighbours, spruce
/// bluer, and a few broadleaves already turning, so a wood reads as many trees.
fn background_tints(seed: u32, family: u32) -> ([f64; 3], [f64; 3]) {
    let leaf = hex_to_linear(LEAF_COLORS[family as usize]);
    let value = LEAF_LIFT * (0.8 + seed_unit(seed, 1) * 0.32);
    let warm = (seed_unit(seed, 2) - 0.45) * 0.16 + if family == 1 { -0.05 } else { 0.0 };
    let mut leaf = [
        leaf[0] * value * (1.0 + warm),
        leaf[1] * value,
        leaf[2] * value * (1.0 - warm * 1.5),
    ];
    let turning = seed_unit(seed, 3);
    if family >= 4 && turning < 0.16 {
        leaf = lerp_color(leaf, hex_to_linear(TURNING_GOLD), 0.4 + turning * 2.5);
    } else if family == 3 && turning < 0.07 {
        leaf = lerp_color(leaf, hex_to_linear(TURNING_RUSSET), 0.35 + turning * 3.0);
    }
    let bark = if family >= 4 {
        hex_to_linear(BIRCH_COLORS[family as usize - 4])
    } else {
        hex_to_linear(BARK_COLORS[family as usize])
    };
    let shade = 0.85 + seed_unit(seed, 4) * 0.25;
    (leaf, bark.map(|c| c * shade))
}

/// The average sRGB color of a family's foliage.
fn foliage_color(family: u32) -> u32 {
    let green = if family < 3 { SPRAY_GREEN } else { SPRIG_GREEN };
    multiply_hex(green, LEAF_COLORS[family as usize])
}

/// The light on a crown's underside, on its flanks and on its top (linear, per channel):
/// cool, plain and warm.
const UNDERSIDE_LIGHT: [f64; 3] = [0.34, 0.47, 0.62];
const FLANK_LIGHT: [f64; 3] = [0.8, 0.88, 0.92];
const CROWN_LIGHT: [f64; 3] = [2.1, 1.78, 1.2];
/// The share of the cards at a crown's rim whose young leaves glow in the sun, how far out
/// (a share of the crown) the rim starts, and the glow.
const GLOWING_SHARE: f64 = 0.09;
const GLOWING_FROM: f64 = 0.72;
const GLOWING: [f64; 3] = [1.85, 1.6, 1.0];
/// What a card keeps of its light where its twig leaves the clump and at its leaves'
/// tips, so each clump of leaves reads as a rounded cluster with a dark heart; and how
/// much lighter or darker whole clumps are than their crown.
const CARD_HEART: f64 = 0.54;
const CARD_TIPS: f64 = 1.18;
const CLUMP_VALUE: f64 = 0.22;
/// How far down a crown's side its cards still count as seen from overhead.
const SEEN_FROM_SIDE: f64 = 0.8;
/// How much a leaf's shading normal follows the crown's volume, its own clump's and its
/// card's.
const NORMAL_SHARES: [f64; 3] = [0.46, 0.44, 0.1];

/// The rounded volume a crown's foliage shades as.
#[derive(Clone, Copy, Debug)]
enum CrownShape {
    /// A broadleaf crown: an ellipsoid.
    Round { center: DVec3, radii: DVec3 },
    /// A conifer: a cone around the leaning trunk (`lean` is the trunk's offset
    /// per metre of height) from `base` up to `top`, `radius` wide at its base.
    Cone {
        lean: DVec3,
        base: f64,
        top: f64,
        radius: f64,
    },
}

impl CrownShape {
    /// Where a point sits in the crown: the outward direction of the crown's
    /// surface there, and how deep inside it is (0 at the heart, 1 at the surface).
    fn locate(&self, p: DVec3) -> (DVec3, f64, f64) {
        match *self {
            CrownShape::Round { center, radii } => {
                let offset = (p - center) / radii;
                let outward = (offset / radii).normalize_or(DVec3::Y);
                (outward, offset.length(), offset.y)
            }
            CrownShape::Cone {
                lean,
                base,
                top,
                radius,
            } => {
                let span = top - base;
                let mut radial = p - lean * p.y;
                radial.y = 0.0;
                let local = radius * ((top - p.y) / span).clamp(0.08, 1.0);
                let outward =
                    (radial.normalize_or(DVec3::X) + DVec3::Y * (radius / span)).normalize();
                (
                    outward,
                    radial.length() / local,
                    (p.y - base) / span * 2.0 - 1.0,
                )
            }
        }
    }

    /// Light reaching a point of foliage, per channel: dim deep inside, warm and bright
    /// on the crown's sunlit top, cool and dark underneath.
    fn light(depth: f64, height: f64) -> [f64; 3] {
        let inside = 0.55 + 0.45 * smoothstep(depth, 0.2, 1.0);
        let flank = lerp_color(UNDERSIDE_LIGHT, FLANK_LIGHT, smoothstep(height, -0.8, -0.2));
        lerp_color(flank, CROWN_LIGHT, smoothstep(height, -0.1, 0.7)).map(|c| inside * c)
    }
}

/// One foliage card: corners counter-clockwise from the bottom left, its atlas
/// cell, its tint, and the clump its normals bulge from.
struct Card {
    corners: [DVec3; 4],
    cell: [f64; 4],
    tint: [f64; 3],
    clump: DVec3,
}

/// A card's color variation from its two draws: a little lighter or darker, a little
/// yellower or bluer.
fn card_tint_of(light: f64, warm: f64) -> [f64; 3] {
    [light * (1.0 + warm), light, light * (1.0 - warm * 1.6)]
}

/// A clump's own lightness, from where it grows: every card of it shares it.
fn clump_value(clump: DVec3) -> f64 {
    1.0 + (seed_unit(place_seed(clump), 21) - 0.5) * 2.0 * CLUMP_VALUE
}

/// A seed from a place in a crown, so what is drawn there takes none of the tree's draws.
fn place_seed(at: DVec3) -> u32 {
    let key = |v: f64| (v * 64.0).round() as i64 as u32;
    key(at.x) ^ key(at.y).rotate_left(11) ^ key(at.z).rotate_left(22)
}

/// The smallest four-cornered outline round the leaves in each cell of the foliage
/// textures (`OAK_CELLS`, `OVATE_CELLS`, then the conifer's spray), as shares across and up
/// the cell from its bottom left, counter-clockwise: a card is cut to it, since a card's
/// empty corners cost every pass that draws them as much as its leaves do.
const OAK_OUTLINES: [[[f64; 2]; 4]; 2] = [
    [[0.074, 0.0], [1.0, 0.0], [1.0, 0.828], [0.074, 0.828]],
    [[0.004, 0.0], [0.98, 0.0], [0.901, 0.906], [0.004, 0.666]],
];
const OVATE_OUTLINES: [[[f64; 2]; 4]; 2] = [
    [[0.101, 0.0], [0.995, 0.0], [0.826, 0.958], [0.0, 0.573]],
    [[0.043, 0.0], [0.982, 0.0], [0.835, 0.835], [0.043, 0.696]],
];
const SPRAY_OUTLINE: [[f64; 2]; 4] = [[0.219, 0.0], [0.793, 0.0], [0.965, 0.979], [0.134, 0.979]];

/// The outline of the leaves in the texture's `cell`, mirrored as the cell is.
fn cell_outline(cell: [f64; 4]) -> [[f64; 2]; 4] {
    let [u0, v0, u1, _] = cell;
    let outlines = if v0 > 0.0 {
        OAK_OUTLINES
    } else {
        OVATE_OUTLINES
    };
    if (u1 - u0).abs() > 0.75 {
        return SPRAY_OUTLINE;
    }
    if u0 < u1 {
        return outlines[usize::from(u0 > 0.25)];
    }
    let [a, b, c, d] = outlines[usize::from(u1 > 0.25)].map(|[s, t]| [1.0 - s, t]);
    [b, a, d, c]
}

/// The foliage mesh of `cards`, shaded as part of `shape`: normals lean out of the
/// crown and out of each card's clump, vertex colors carry the card's tint dimmed
/// by the skylight its position receives and toward its clump's heart. Each card is
/// wound to face out of the crown, so the side seen from outside keeps its normals in
/// the still trees too, whose material flips them on a card's back. The cards at the top
/// and outside of the crown come first, so from overhead they hide the ones inside it
/// before those are shaded. `turning` is the share of its sprays that have yellowed.
fn foliage_mesh(cards: &[&Card], shape: &CrownShape, tint: [f64; 3], turning: f64) -> Mesh {
    let mut positions = Vec::with_capacity(cards.len() * 6);
    let mut normals = Vec::with_capacity(cards.len() * 6);
    let mut uvs = Vec::with_capacity(cards.len() * 6);
    let mut colors = Vec::with_capacity(cards.len() * 6);
    // Each card's place located once, not again at every comparison.
    let mut seen: Vec<(f64, &Card)> = cards
        .iter()
        .map(|card| {
            let (outward, depth, _) = shape.locate(card.corners.iter().sum::<DVec3>() / 4.0);
            (depth * (outward.y + SEEN_FROM_SIDE), *card)
        })
        .collect();
    seen.sort_by(|(a, _), (b, _)| b.total_cmp(a));
    for (_, card) in seen {
        let [u0, v0, u1, v1] = card.cell;
        let outline = cell_outline(card.cell);
        let corner_uvs = outline.map(|[s, t]| [u0 + (u1 - u0) * s, v0 + (v1 - v0) * t]);
        let corners = outline.map(|[s, t]| {
            let [a, b, c, d] = card.corners;
            a.lerp(b, s).lerp(d.lerp(c, s), t)
        });
        let [a, b, c, d] = card.corners;
        let face = (b - a).cross(d - a).normalize_or(DVec3::Y);
        let (out, reach, _) = shape.locate((a + c) / 2.0);
        let outward_first = face.dot(out + DVec3::Y * 0.4) >= 0.0;
        let order = if outward_first {
            [0, 1, 2, 0, 2, 3]
        } else {
            [0, 2, 1, 0, 3, 2]
        };
        let value = clump_value(card.clump);
        let turned = if turning > 0.0 {
            let clump = seed_unit(place_seed(card.clump), 22);
            let own = seed_unit(place_seed((a + c) / 2.0), 24);
            ((turning + TURNING_SPREAD * (own - 0.5) - clump) / TURNING_SPREAD + 0.5)
                .clamp(0.0, 1.0)
        } else {
            0.0
        };
        let glows =
            reach > GLOWING_FROM && seed_unit(place_seed((a + c) / 2.0), 23) < GLOWING_SHARE;
        let own: [f64; 3] = std::array::from_fn(|k| {
            card.tint[k]
                * tint[k]
                * (1.0 + (YELLOWED[k] - 1.0) * turned)
                * if glows { GLOWING[k] } else { 1.0 }
        });
        let mut along = outline.into_iter();
        // Each corner shaded once: the card's two triangles share two of them.
        let shaded = corners.map(|p| {
            let (outward, depth, height) = shape.locate(p);
            let face = if face.dot(outward) < 0.0 { -face } else { face };
            let bulge = (p - card.clump).normalize_or(outward);
            let [round, bulging, flat] = NORMAL_SHARES;
            let normal = (outward * round + bulge * bulging + face * flat).normalize_or(outward);
            let [_, t] = along.next().unwrap_or_default();
            let clump = value * (CARD_HEART + (CARD_TIPS - CARD_HEART) * t);
            let light = CrownShape::light(depth, height).map(|k| k * clump);
            (
                narrow(normal),
                [0, 1, 2].map(|k| (own[k] * light[k]) as f32),
            )
        });
        for index in order {
            let (normal, color) = shaded[index];
            positions.push(narrow(corners[index]));
            normals.push(normal);
            uvs.push(corner_uvs[index].map(|v| v as f32));
            colors.push(color);
        }
    }
    Mesh {
        positions,
        normals,
        uvs,
        colors,
        ..Mesh::default()
    }
}

/// Where new boughs and cards go: straight into the crown, or into a shedding group.
struct Crown {
    node: Node,
    detail: TreeDetail,
    /// Foliage cards with the crown child index of their bough (`None`: the crown).
    cards: Vec<(Option<usize>, Card)>,
}

impl Crown {
    /// `branchParent(stage)`: the crown for fixed foliage, or a new shedding bough
    /// group (full detail only). Returns the index of the bough among the crown's
    /// children, or `None` for the crown itself.
    fn branch_parent(&mut self, stage: u32) -> Option<usize> {
        if self.detail.background() || stage == 0 {
            return None;
        }
        let name = if stage == 1 {
            tree_part::BRANCH_STAGE_1
        } else {
            tree_part::BRANCH_STAGE_2
        };
        self.node.children.push(Node::group(name));
        Some(self.node.children.len() - 1)
    }

    fn parent(&mut self, bough: Option<usize>) -> &mut Node {
        match bough {
            Some(index) => &mut self.node.children[index],
            None => &mut self.node,
        }
    }

    fn card(&mut self, bough: Option<usize>, card: Card) {
        self.cards.push((bough, card));
    }

    /// Add the three crossed cards of a needle spray: its local Z runs from the
    /// branch along the spray, X across it, and `transform` places it.
    fn spray(&mut self, bough: Option<usize>, transform: DMat4, tint: [f64; 3]) {
        let clump = transform_point(&transform, DVec3::new(0.0, 0.0, 0.5));
        // Distant sprays cross two cards instead of three.
        let crossed = if self.detail == TreeDetail::Distant {
            2
        } else {
            3
        };
        for card in 0..crossed {
            let angle = (f64::from(card) * PI) / f64::from(crossed);
            let (cos, sin) = (angle.cos(), angle.sin());
            let corner =
                |x: f64, z: f64| transform_point(&transform, DVec3::new(x * cos, x * sin, z));
            self.card(
                bough,
                Card {
                    corners: [
                        corner(-0.5, 0.0),
                        corner(0.5, 0.0),
                        corner(0.5, 1.0),
                        corner(-0.5, 1.0),
                    ],
                    cell: [0.0, 0.0, 1.0, 1.0],
                    tint,
                    clump,
                },
            );
        }
    }

    /// Build each parent's foliage mesh from its cards, shaded as `shape`.
    fn grow_foliage(
        &mut self,
        material: &Arc<Material>,
        shape: &CrownShape,
        tint: [f64; 3],
        turning: f64,
    ) {
        let cards = std::mem::take(&mut self.cards);
        let mut parents: Vec<Option<usize>> = Vec::new();
        for (parent, _) in &cards {
            if !parents.contains(parent) {
                parents.push(*parent);
            }
        }
        for parent in parents {
            let mine: Vec<&Card> = cards
                .iter()
                .filter(|(p, _)| *p == parent)
                .map(|(_, card)| card)
                .collect();
            let mut mesh = foliage_mesh(&mine, shape, tint, turning);
            if parent.is_some() {
                // A shed bough lands any way up: half its shading bulges from its
                // own middle, so whichever side faces the sky is lit.
                let (low, high) = mine.iter().flat_map(|card| card.corners).fold(
                    (DVec3::splat(f64::MAX), DVec3::splat(f64::MIN)),
                    |(low, high), p| (low.min(p), high.max(p)),
                );
                let middle = ((low + high) / 2.0).as_vec3();
                for (normal, position) in mesh.normals.iter_mut().zip(&mesh.positions) {
                    let own = (glam::Vec3::from(*position) - middle).normalize_or_zero();
                    *normal = (glam::Vec3::from(*normal) + own)
                        .normalize_or(glam::Vec3::Y)
                        .to_array();
                }
            }
            self.parent(parent)
                .children
                .push(shadowed(Arc::new(mesh), material.clone()));
        }
    }
}

/// `treeModel(c, detail)`.
pub fn tree_model(c: &TreeShape, detail: TreeDetail) -> Node {
    standing_tree_model(c, detail, TreeLook::Family, &|_| true)
}

/// [`tree_model`] with only the parts of a cover tree that `keep` picks: what still
/// stands of it once a shell snapped limbs off.
pub fn standing_tree_model(
    c: &TreeShape,
    detail: TreeDetail,
    look: TreeLook,
    keep: &dyn Fn(TreePart) -> bool,
) -> Node {
    let TreeProportions {
        seed,
        family,
        twist,
        height,
        radius,
        stump_height,
        ..
    } = tree_proportions(c.x, c.z, c.w, c.d, c.h);
    let full = detail == TreeDetail::Full;
    let conifer = family < 3;
    let (bark_surface, bark_color, leaf_color, leaf_tint) = look_colors(look, family, seed);
    let foliage_surface = if conifer {
        TreeSurface::ConiferSpray
    } else {
        TreeSurface::LeafSprigs
    };
    let (bark, foliage, tints) = if full {
        (
            surface(bark_surface, bark_color, false),
            surface(foliage_surface, leaf_color, true),
            None,
        )
    } else {
        let tints = match look {
            TreeLook::Family => background_tints(seed, family),
            TreeLook::StreetSycamore => (leaf_tint, hex_to_linear(bark_color)),
        };
        (
            tinted_surface(bark_surface),
            tinted_surface(foliage_surface),
            Some(tints),
        )
    };
    let rings = surface(TreeSurface::Rings, RINGS_COLOR, false);
    let mut group = Node {
        position: DVec3::new(c.x, 0.0, c.z),
        ..Node::default()
    };
    let mut crown = Crown {
        node: Node::group(tree_part::CROWN),
        detail,
        cards: Vec::new(),
    };
    let variant = seed % 24;
    // A full-detail broadleaf grows limb by limb from the skeleton the simulation builds
    // its parts from; every other tree from its own layout, the same for a cover tree's.
    let branched = (full && grows(family)).then(|| grown_layout(c.x, c.z, c.w, c.d, c.h));
    let grown = branched
        .is_none()
        .then(|| tree_layout(c.x, c.z, c.w, c.d, c.h, detail.layout()));
    if full {
        let mut stump = Node::group(tree_part::STUMP);
        let scale = DVec3::new(radius, stump_height, radius);
        // The stump keeps its family's bark, so it draws with every other stump of it:
        // a sycamore's foot is the darker, rougher part of its trunk anyway.
        let stump_bark = match look {
            TreeLook::Family => bark.clone(),
            TreeLook::StreetSycamore => {
                let (surface_kind, color, _, _) = look_colors(TreeLook::Family, family, seed);
                surface(surface_kind, color, false)
            }
        };
        add_mesh(
            &mut stump,
            geometry(TreeGeometry::StumpBark(variant)),
            stump_bark.clone(),
            DVec3::ZERO,
            scale,
        )
        .set_rotation_euler(0.0, twist, 0.0);
        // Buttress roots flare from the stump and dive into the ground.
        let roots = match (&branched, &grown) {
            (Some(branched), _) => &branched.roots,
            (_, Some(grown)) => &grown.roots,
            _ => unreachable!("a grown tree or a laid out one"),
        };
        for root in roots {
            limb(
                &mut stump,
                stump_bark.clone(),
                root.from,
                root.to,
                root.radius,
                true,
            );
        }
        batch(&mut stump);
        shade_foot(&mut stump);
        let cut = add_mesh(
            &mut stump,
            geometry(TreeGeometry::StumpCut(variant)),
            rings.clone(),
            DVec3::ZERO,
            scale,
        );
        cut.set_rotation_euler(0.0, twist, 0.0);
        cut.name = tree_part::CUT_SURFACE.to_string();
        paint_mesh(cut);
        cut.visible = false;
        group.children.push(stump);
    }
    let trunk_base = if full { stump_height * 0.88 } else { 0.0 };
    // A grown broadleaf grows its own trunk with its limbs.
    if let Some(grown) = grown.as_ref().filter(|_| keep(TreePart::Trunk)) {
        let trunk = limb(
            &mut crown.node,
            bark.clone(),
            DVec3::new(0.0, trunk_base, 0.0),
            grown.trunk_top,
            radius,
            false,
        );
        if let Some(drawable) = &mut trunk.drawable {
            drawable.mesh = geometry(if conifer {
                TreeGeometry::ConiferStem
            } else {
                TreeGeometry::BroadleafStem
            });
            if let Some((_, bark_tint)) = tints {
                // The tinted trunk is the tree's own: background trees merge per cell.
                let mut mesh = (*drawable.mesh).clone();
                let color = bark_tint.map(|c| c as f32);
                mesh.colors = vec![color; mesh.positions.len()];
                drawable.mesh = Arc::new(mesh);
            }
        }
    }
    if full {
        // The torn underside of the trunk: hidden in the stump while the tree
        // stands, the splintered end of the log once it falls.
        let end = add_mesh(
            &mut crown.node,
            geometry(TreeGeometry::StumpCut((variant + 7) % 24)),
            rings,
            DVec3::new(0.0, trunk_base + stump_height * 0.55, 0.0),
            DVec3::new(radius * 0.85, stump_height * 0.55, radius * 0.85),
        );
        end.rotation = quat_from_euler(PI, twist, 0.0);
    }
    let shape = match (&branched, &grown) {
        (Some(branched), _) => grown_crown::add_grown_crown(&mut crown, branched, &bark, keep),
        (_, Some(grown)) if conifer && detail == TreeDetail::Distant => distant_conifer(
            &mut crown.node,
            c,
            &mut grown.rest.clone(),
            family,
            twist,
            height,
            grown.lean,
            tints.map_or([1.0; 3], |(leaf, _)| leaf),
        ),
        (_, Some(grown)) => tree_growth::add_tree_crown(&mut crown, grown, &bark, true, 0, keep),
        _ => unreachable!("a grown tree or a laid out one"),
    };
    let tint = tints.map_or(leaf_tint, |(leaf, _)| leaf);
    crown.grow_foliage(&foliage, &shape, tint, yellowed_share(look, seed));
    let mut crown = crown.node;
    if full {
        let offset = group.position;
        let world = DMat4::from_translation(offset);
        for bough in crown
            .children
            .iter_mut()
            .filter(|child| child.drawable.is_none())
        {
            batch(bough);
            // Pivot each falling bough around its own center, not around the trunk.
            let center = node_bounds(bough, world).center() - offset;
            for child in &mut bough.children {
                if let Some(drawable) = &mut child.drawable {
                    Arc::make_mut(&mut drawable.mesh).translate(-center.x, -center.y, -center.z);
                }
            }
            bough.position = center;
        }
        batch(&mut crown);
        into_atlas(&mut crown, true);
        group.children.push(crown);
    } else {
        // The background crown is the tree group itself.
        crown.position = group.position;
        group = crown;
        into_atlas(&mut group, false);
    }
    group
}

/// A texel of [`TREE_ATLAS`]'s birch column with no marks within five texels,
/// read the same way up or flipped (its column UV), and its linear colour: a far
/// conifer's solid crown samples only it, so its vertex colours carry its green.
const PLAIN_ATLAS_UV: [f64; 2] = [0.4585, 0.0957];
const PLAIN_ATLAS_COLOR: [f64; 3] = [0.791, 0.753, 0.665];
/// The conifer spray's average linear colour, which a far conifer's solid crown
/// matches so it reads as the same wood as the card trees nearer by.
const NEEDLE_COLOR: [f64; 3] = [0.29, 0.37, 0.18];
/// Points round each whorl of a far conifer: alternately reaching boughs and the
/// notches between them, so its silhouette is branchy rather than a cone.
const DISTANT_WHORL_POINTS: u32 = 8;

/// A far conifer's crown as solid whorls (its trunk is drawn by the caller):
/// stacked, drooping skirts of boughs, lit at their tips and dark in their
/// notches. Seen only across the valley, it keeps a crisp, branchy silhouette
/// where a few crossed cards thinned into streaks, in a quarter of the triangles.
#[allow(clippy::too_many_arguments)]
fn distant_conifer(
    crown: &mut Node,
    c: &TreeShape,
    rng: &mut Random,
    family: u32,
    twist: f64,
    height: f64,
    lean: (f64, f64),
    tint: [f64; 3],
) -> CrownShape {
    // Pines carry a high, open crown of few whorls; spruce and fir skirt the
    // ground in many.
    let (tiers, base) = match family {
        0 => (3, 0.34),
        1 => (5, 0.07),
        _ => (4, 0.11),
    };
    let width = c.w * (if family == 2 { 0.44 } else { 0.5 }) * 1.18;
    let lean = DVec3::new(lean.0 / height, 0.0, lean.1 / height);
    let color = |light: f64| {
        [0, 1, 2].map(|k| (NEEDLE_COLOR[k] * tint[k] * light / PLAIN_ATLAS_COLOR[k]) as f32)
    };
    let mut positions = Vec::new();
    let mut normals = Vec::new();
    let mut uvs = Vec::new();
    let mut colors = Vec::new();
    let mut indices = Vec::new();
    let mut vertex = |p: DVec3, n: DVec3, light: f64| {
        positions.extend([p.x, p.y, p.z]);
        normals.extend([n.x, n.y, n.z]);
        uvs.extend(PLAIN_ATLAS_UV);
        colors.push(color(light));
        (positions.len() / 3 - 1) as u32
    };
    for i in 0..tiers {
        let t = f64::from(i) / f64::from(tiers);
        let bottom = height * (base + (0.86 - base) * t);
        let top = if i == tiers - 1 {
            height
        } else {
            bottom + (height - bottom) * 0.58
        };
        let reach = width * (1.0 - t * 0.78) * rng.range(0.9, 1.1);
        // Lower whorls lie in the crown's shade.
        let shade = 0.78 + 0.22 * t;
        let apex = vertex(lean * top + DVec3::Y * top, DVec3::Y, shade);
        let turn = twist + f64::from(i) * GOLDEN_ANGLE;
        let first = apex + 1;
        for k in 0..DISTANT_WHORL_POINTS {
            let bough = k % 2 == 0;
            let angle = turn
                + f64::from(k) * std::f64::consts::TAU / f64::from(DISTANT_WHORL_POINTS)
                + rng.range(-0.12, 0.12);
            let out = if bough {
                reach * rng.range(0.88, 1.12)
            } else {
                reach * rng.range(0.6, 0.72)
            };
            let radial = DVec3::new(angle.sin(), 0.0, angle.cos());
            // The boughs droop at their tips.
            let y = bottom - if bough { reach * 0.16 } else { -reach * 0.04 };
            let p = lean * y + DVec3::Y * y + radial * out;
            let normal = (radial * 0.72 + DVec3::Y * 0.6).normalize();
            vertex(p, normal, shade * if bough { 0.72 } else { 0.5 });
        }
        for k in 0..DISTANT_WHORL_POINTS {
            let next = (k + 1) % DISTANT_WHORL_POINTS;
            indices.extend([apex, first + k, first + next]);
        }
    }
    let mut mesh = Mesh::from_f64(&positions, &normals, &uvs, Some(indices));
    mesh.colors = colors;
    crown
        .children
        .push(shadowed(Arc::new(mesh), tinted_surface(TreeSurface::Birch)));
    CrownShape::Cone {
        lean,
        base: height * (base - 0.08),
        top: height * 1.02,
        radius: width * 1.05,
    }
}

/// A shrub's sprig card in a clump at `tip` with ellipsoid `radii`: the `k`th of `count`
/// spread over the clump from `phase`, its twig toward the inside and its leaves
/// reaching out and up, `size` metres across.
#[allow(clippy::too_many_arguments)]
fn shrub_card(
    rng: &mut Random,
    tip: DVec3,
    radii: DVec3,
    k: u32,
    count: u32,
    phase: f64,
    size: f64,
    cells: &[[f64; 4]; 2],
) -> Card {
    let y = 1.0 - (f64::from(k) + 0.5) / f64::from(count) * 1.7;
    let ring = (1.0 - y * y).max(0.0).sqrt();
    let theta = phase + f64::from(k) * GOLDEN_ANGLE;
    let direction = DVec3::new(theta.cos() * ring, y, theta.sin() * ring);
    let center = tip + direction * radii * rng.range(0.3, 0.75);
    let outward = (direction + DVec3::Y * 0.3).normalize();
    let wander = DVec3::new(
        rng.range(-1.0, 1.0),
        rng.range(-1.0, 1.0),
        rng.range(-1.0, 1.0),
    );
    // Sprigs face out of the clump like shingles, so the shrub shows leaves rather
    // than card edges, and grow up and outward from a twig inside it.
    let face = (outward + wander * 0.4).normalize_or(outward);
    let rise = outward * 0.6 + DVec3::Y + wander * 0.3;
    let up = (rise - face * rise.dot(face)).normalize_or(face.any_orthonormal_vector());
    let across = up.cross(face);
    let size = size * rng.range(0.88, 1.18);
    // The leafy mass sits a little below the card's middle.
    let bottom = center - up * size * 0.42;
    let half = across * size * 0.5;
    let mut cell = cells[usize::from(rng.next() < 0.5)];
    if rng.next() < 0.5 {
        cell.swap(0, 2);
    }
    let light = rng.range(0.82, 1.12);
    let warm = rng.range(-0.05, 0.07);
    Card {
        corners: [
            bottom - half,
            bottom + half,
            bottom + half + up * size,
            bottom - half + up * size,
        ],
        cell,
        tint: card_tint_of(light, warm),
        clump: tip,
    }
}

/// What a shrub's leaves keep of a tree's sunlight, a cooler share of it (linear).
const SHRUB_COOLER: [f64; 3] = [0.78, 0.92, 1.12];

/// A leafy shrub for scenery: clumps of small-leaved sprig cards over an ellipsoid of
/// `radii` round `middle` (world space, under a node at the origin), shaded as one
/// rounded mass like a crown, in `color` (the sRGB its leaves average) with each card a
/// little lighter or darker. It draws in the background trees' atlas material, so a
/// cell of shrubs and trees merges into one draw. `seed` picks its cards.
pub fn leafy_shrub(middle: DVec3, radii: DVec3, color: u32, seed: u32) -> Node {
    let mut rng = Random::new(f64::from(seed) * 7.31 + 0.5);
    let (sprig, wanted) = (hex_to_linear(SPRIG_GREEN), hex_to_linear(color));
    // The crown's skylight dims its leaves by about this much on average, and warms its sunny
    // side: a small shrub is mostly that side, and went mustard in a tree's full warmth.
    let tint = [0, 1, 2].map(|k| wanted[k] / sprig[k] / 0.82 * SHRUB_COOLER[k]);
    let clumps = if radii.x.max(radii.z) > 0.6 { 5 } else { 4 };
    let cards_per_clump = 8;
    let size = radii.x.max(radii.z);
    let mut cards = Vec::with_capacity((clumps * cards_per_clump) as usize);
    for j in 0..clumps {
        let angle = rng.range(0.0, PI * 2.0);
        // The first tuft crowns the shrub; the rest shoulder out round it, each its own
        // size, so its outline is lobed.
        let (reach, rise, share) = if j == 0 {
            (0.12, rng.range(0.1, 0.32), 0.58)
        } else {
            (
                rng.range(0.42, 0.62),
                rng.range(-0.32, 0.08),
                rng.range(0.42, 0.66),
            )
        };
        let tip = middle
            + DVec3::new(
                angle.cos() * radii.x * reach,
                rise * radii.y,
                angle.sin() * radii.z * reach,
            );
        let clump = radii * share;
        let phase = rng.range(0.0, PI * 2.0);
        for k in 0..cards_per_clump {
            cards.push(shrub_card(
                &mut rng,
                tip,
                clump,
                k,
                cards_per_clump,
                phase,
                // A sprig or two of each tuft stands out past the others.
                size * if k % 4 == 1 { 1.3 } else { 0.98 },
                &OVATE_CELLS,
            ));
        }
    }
    let shape = CrownShape::Round {
        center: middle,
        radii,
    };
    let refs: Vec<&Card> = cards.iter().collect();
    let mesh = foliage_mesh(&refs, &shape, tint, 0.0);
    let mut node = shadowed(Arc::new(mesh), tinted_surface(TreeSurface::LeafSprigs));
    into_atlas(&mut node, false);
    node
}

/// The damage stage a tree's boughs show: two drop after the first damage, two
/// more at 35% health (`setTreeDamage`).
pub fn tree_branch_stage(health_ratio: f64) -> u32 {
    if health_ratio >= 1.0 {
        0
    } else if health_ratio > 0.35 {
        1
    } else {
        2
    }
}

/// The drop stage of a shedding bough node, from its name.
pub fn branch_drop_stage(node: &Node) -> Option<u32> {
    match node.name.as_str() {
        tree_part::BRANCH_STAGE_1 => Some(1),
        tree_part::BRANCH_STAGE_2 => Some(2),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A card cut to an outline that left its cell would show a neighbour's leaves, and one
    /// wound the other way would face into the crown.
    #[test]
    fn cards_are_cut_inside_their_cells_and_keep_their_winding() {
        let spray = [0.0, 0.0, 1.0, 1.0];
        for cell in OAK_CELLS.into_iter().chain(OVATE_CELLS).chain([spray]) {
            let [u0, v0, u1, v1] = cell;
            for cell in [cell, [u1, v0, u0, v1]] {
                let outline = cell_outline(cell);
                assert!(
                    outline
                        .iter()
                        .flatten()
                        .all(|share| (0.0..=1.0).contains(share))
                );
                let area: f64 = (0..4)
                    .map(|k| {
                        let ([x0, y0], [x1, y1]) = (outline[k], outline[(k + 1) % 4]);
                        (x0 * y1 - x1 * y0) / 2.0
                    })
                    .sum();
                assert!(area > 0.5 && area < 0.8, "{cell:?} is cut to {area}");
            }
        }
    }
}
