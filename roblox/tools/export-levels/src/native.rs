//! Surfaces the Roblox port draws with Roblox's own materials instead of shipped
//! images: Roblox already holds their textures (and normal and roughness maps) on
//! every client, so they cost no download, no EditableImage and no texture memory.
//!
//! A triangle that takes a Roblox material names it with a texture id at or above
//! [`MATERIAL_BIT`] (`Baked::textures`, where images take 1..). Its chunk keeps its
//! UVs, which Roblox tiles the material by on a MeshPart, and its vertex colours carry
//! what the image's texels used to multiply in: the texture's colour averaged over
//! the triangle's footprint (the bake's untextured path), or the ground image's
//! colour round the vertex. The index module names the material
//! (`chunks = { { at, size, material = "Brick" } }`) and `MeshData` sets it.
//!
//! What stays an image: cut-out cards (the tree atlas), the tanks' armour wear, the
//! pickups' stencils, the drums' hazard bands, the containers' ribbing and the solar
//! panels' cells, which no Roblox material draws, and the Village arena's and the
//! Quarry's ground, whose crisp paths, ruts, paving and soil plates a vertex colour
//! cannot carry.

use glam::{DVec2, DVec3};
use sloppy_core::scene::{Effect, Material, TextureRef, TextureSource};

use crate::bake::Baked;

/// Texture ids at or above this name a Roblox material (`MATERIALS[id - MATERIAL_BIT]`).
pub const MATERIAL_BIT: u16 = 0x8000;

/// The texture id of untextured triangles whose vertices carry an opacity
/// (`Baked::alphas`): the harbor's foam over the terrain water. It keeps them in chunks
/// of their own, which `MeshData` draws as see-through parts, so the opaque scenery
/// around them stays in Roblox's opaque pass.
pub const SEE_THROUGH: u16 = MATERIAL_BIT - 1;

/// The Roblox materials the port uses, by their `Enum.Material` names.
const MATERIALS: [&str; 13] = [
    "Asphalt",
    "Brick",
    "Cobblestone",
    "Concrete",
    "Grass",
    "Ground",
    "Metal",
    "Plaster",
    "RoofShingles",
    "Sand",
    "Sandstone",
    "Wood",
    "WoodPlanks",
];

/// Each material's brightness in Roblox, as a share of a SmoothPlastic face's of the
/// same colour (linear luma), by [`MATERIALS`]' order: Roblox multiplies a part's vertex
/// colours by its material's own texture, which is far from white (Ground draws under
/// half as bright). Measured in Studio from grey (0.5) slabs of each material laid flat
/// side by side in a match's sun, seen from the gameplay camera. Only the brightness is
/// divided out: dividing each channel (Grass measured 0.69, 0.67, 0.56) also took the
/// materials' warmth out and left the Neighborhood's lawn grey (saturation 0.24 against
/// the web's 0.47-0.52), where keeping it gave 0.40-0.43 at the same brightness.
const MATERIAL_BRIGHTNESS: [f64; 13] = [
    // Asphalt lifts dark vertex colours far more than the grey slab showed (1.13), and
    // the more the darker they are: calibrated instead on its one use, the harbor's
    // lanes, against the web (value 0.26-0.32, which the same lanes on SmoothPlastic
    // matched). 2.67 left them at 0.34-0.37; this gives 0.30-0.32.
    4.2, // Asphalt
    1.09, // Brick
    0.89, // Cobblestone
    0.79, // Concrete
    0.67, // Grass
    0.43, // Ground
    0.70, // Metal
    0.73, // Plaster
    0.55, // RoofShingles
    0.94, // Sand
    1.01, // Sandstone
    0.63, // Wood
    0.67, // WoodPlanks
];

/// The vertex colour (linear) that draws as bright as `color` under texture id `id`:
/// divided by its Roblox material's brightness; other ids keep theirs. Clamped at
/// white, the most a vertex colour holds.
pub fn under_material(id: u16, color: DVec3) -> DVec3 {
    if !is_material(id) {
        return color;
    }
    (color / MATERIAL_BRIGHTNESS[(id - MATERIAL_BIT) as usize]).min(DVec3::ONE)
}

pub(crate) fn id(name: &str) -> u16 {
    let index = MATERIALS
        .iter()
        .position(|m| *m == name)
        .expect("a material the port lists");
    MATERIAL_BIT + index as u16
}

/// Whether texture id `id` names a Roblox material rather than an image.
pub fn is_material(id: u16) -> bool {
    id >= MATERIAL_BIT
}

/// The `Enum.Material` name texture id `id` stands for, if it names one.
pub fn name(id: u16) -> Option<&'static str> {
    is_material(id).then(|| MATERIALS[(id - MATERIAL_BIT) as usize])
}

/// The Roblox material a tiling texture becomes, by its file. Each keeps its
/// surface's look in kind: boards for clapboard and siding, render for stucco, the
/// village wall's fieldstone as cobbles.
pub fn tile_material(map: &TextureRef) -> Option<u16> {
    let TextureSource::File(path) = map.source else {
        return None;
    };
    let name = match path {
        "textures/houses/stone.webp" => "Cobblestone",
        "textures/trees/bark.webp" | "textures/trees/birch.webp" => "Wood",
        "textures/houses/clapboard.webp"
        | "textures/houses/siding.webp"
        | "textures/wood/timber.webp" => "WoodPlanks",
        "textures/houses/brick.webp" => "Brick",
        "textures/houses/shingles.webp" => "RoofShingles",
        "textures/houses/stucco.webp" => "Plaster",
        "textures/walls/weathered-concrete.webp" => "Concrete",
        "textures/quarry/sandstone.webp" => "Sandstone",
        "textures/harbor/steel.webp" => "Metal",
        "textures/ground/dry-grass.webp" => "Grass",
        "textures/ground/packed-dirt.webp" => "Ground",
        _ => return None,
    };
    Some(id(name))
}

/// Whether ground image `index` of map `map_id` (`ground::grounds`) gives way to Roblox
/// materials: the harbor's concrete whole and the village's valley (its fifth, 340 m
/// image), but not the village's arena, whose paths and ruts need the image, nor the
/// quarry's soil, whose light and dark zones, ruts and plate cracks Sand under a
/// 1.8 m vertex grid flattened to one even brown.
pub fn native_ground_tile(map_id: &str, index: usize) -> bool {
    match map_id {
        "Harbor" => true,
        "Village" => index == 4,
        _ => false,
    }
}

/// How a ground material draws natively: its Roblox material, the grid (metres) its
/// triangles are cut along so the vertex colours can follow the ground image, and
/// how far round each vertex the image's colour is gathered.
pub struct NativeGround {
    pub material: u16,
    pub cell: Option<f64>,
    pub reach: f64,
}

/// Metres one tile of a ground material spans: its UVs are world X/Z over this.
pub const GROUND_TILE: f64 = 4.0;

/// The native look of a ground material (`bake::is_ground`), or None to keep the
/// image.
pub fn ground(material: &Material) -> Option<NativeGround> {
    let Effect::Custom { name, params } = &material.effect else {
        return None;
    };
    match *name {
        // The apron's twelve triangles span the quay: cut them to 3 m, so a vertex
        // stands at the middle of each six-metre slab (keeping its own tone) and on
        // each joint, and the oil stains keep their place as broad patches.
        "harbor-apron" => Some(NativeGround {
            material: id(if params.first() == Some(&0.0) {
                "Concrete"
            } else {
                "Asphalt"
            }),
            cell: Some(3.0),
            reach: 1.5,
        }),
        // The valley's grid is 3 m: its fields and the creek's muddy banks keep their
        // place, its hedgerows and furrows go.
        "meadow-sway" => Some(NativeGround {
            material: id("Grass"),
            cell: None,
            reach: 1.5,
        }),
        _ => None,
    }
}

/// A ground triangle's corner: where it lies, its normal and the colour the ground
/// image multiplied there (linear RGB: the material's and the mesh's vertex colour).
#[derive(Clone, Copy, Debug)]
pub struct GroundVertex {
    pub position: DVec3,
    pub normal: DVec3,
    pub tint: DVec3,
}

impl GroundVertex {
    fn lerp(&self, other: &GroundVertex, t: f64) -> GroundVertex {
        GroundVertex {
            position: self.position.lerp(other.position, t),
            normal: self.normal.lerp(other.normal, t),
            tint: self.tint.lerp(other.tint, t),
        }
    }
}

/// Clips convex `polygon` to the side of the plane `along(v) = level` that `keep_above`
/// picks (Sutherland-Hodgman).
fn clip(
    polygon: &[GroundVertex],
    along: impl Fn(&GroundVertex) -> f64,
    level: f64,
    keep_above: bool,
) -> Vec<GroundVertex> {
    let inside = |v: &GroundVertex| (along(v) >= level) == keep_above || along(v) == level;
    let mut out = Vec::with_capacity(polygon.len() + 2);
    for (i, a) in polygon.iter().enumerate() {
        let b = &polygon[(i + 1) % polygon.len()];
        if inside(a) {
            out.push(*a);
        }
        if inside(a) != inside(b) {
            let t = (level - along(a)) / (along(b) - along(a));
            out.push(a.lerp(b, t.clamp(0.0, 1.0)));
        }
    }
    out
}

/// Pushes ground triangle `corners` into `out` drawn with `native`'s material: clipped
/// to each cell of its grid it overlaps, each vertex coloured by its tint times
/// `image(position)` (the ground image's ungraded linear colour round it, over
/// `native.reach`), graded, with world-planar UVs.
pub fn push_ground(
    corners: [GroundVertex; 3],
    native: &NativeGround,
    image: impl Fn(DVec3) -> DVec3,
    out: &mut Baked,
) {
    let mut polygons: Vec<Vec<GroundVertex>> = Vec::new();
    match native.cell {
        None => polygons.push(corners.to_vec()),
        Some(cell) => {
            let lo = corners[0]
                .position
                .min(corners[1].position)
                .min(corners[2].position);
            let hi = corners[0]
                .position
                .max(corners[1].position)
                .max(corners[2].position);
            let x = |v: &GroundVertex| v.position.x;
            let z = |v: &GroundVertex| v.position.z;
            let mut i = (lo.x / cell).floor();
            while i * cell < hi.x {
                let column = clip(
                    &clip(&corners, x, i * cell, true),
                    x,
                    (i + 1.0) * cell,
                    false,
                );
                let mut j = (lo.z / cell).floor();
                while column.len() >= 3 && j * cell < hi.z {
                    let piece = clip(
                        &clip(&column, z, j * cell, true),
                        z,
                        (j + 1.0) * cell,
                        false,
                    );
                    if piece.len() >= 3 {
                        polygons.push(piece);
                    }
                    j += 1.0;
                }
                i += 1.0;
            }
        }
    }
    for polygon in polygons {
        let start = out.positions.len() as u32;
        for v in &polygon {
            let p = v.position;
            out.positions.push(p);
            out.normals.push(v.normal.normalize_or_zero());
            out.colors.push(crate::grade::hues(v.tint * image(p)));
            out.uvs.push(DVec2::new(p.x, p.z) / GROUND_TILE);
        }
        // A convex polygon in its corners' winding: a fan.
        for k in 1..polygon.len() as u32 - 1 {
            let [a, b, c] = [0, k, k + 1].map(|n| out.positions[(start + n) as usize]);
            if (b - a).cross(c - a).length_squared() < 1e-12 {
                continue;
            }
            out.indices.extend([start, start + k, start + k + 1]);
            out.textures.push(native.material);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A colour under a material comes out as bright as that colour once Roblox
    /// multiplies the material's brightness back in, up to white; images and plain
    /// triangles keep theirs.
    #[test]
    fn vertex_colours_undo_their_materials_brightness() {
        let color = DVec3::new(0.2, 0.18, 0.12);
        for (index, brightness) in MATERIAL_BRIGHTNESS.iter().enumerate() {
            let id = MATERIAL_BIT + index as u16;
            let drawn = under_material(id, color) * *brightness;
            assert!(
                (drawn - color).abs().max_element() < 1e-9,
                "{}",
                MATERIALS[index]
            );
        }
        assert_eq!(under_material(id("Ground"), DVec3::ONE), DVec3::ONE);
        assert_eq!(under_material(0, color), color);
        assert_eq!(under_material(7, color), color);
    }

    fn corner(x: f64, z: f64) -> GroundVertex {
        GroundVertex {
            position: DVec3::new(x, 0.0, z),
            normal: DVec3::Y,
            tint: DVec3::ONE,
        }
    }

    /// A ground triangle cut along a grid covers the same area, every piece within
    /// one cell, sampling the image at its own corners.
    #[test]
    fn ground_cuts_along_its_grid() {
        let native = NativeGround {
            material: id("Concrete"),
            cell: Some(1.5),
            reach: 0.75,
        };
        let mut out = Baked::default();
        let tri = [corner(0.0, 0.0), corner(0.0, 10.0), corner(10.0, 0.0)];
        push_ground(tri, &native, |p| DVec3::splat(0.1 + p.x * 0.01), &mut out);
        let mut area = 0.0;
        for t in out.indices.chunks_exact(3) {
            let [a, b, c] = [0, 1, 2].map(|k| out.positions[t[k] as usize]);
            area += (b - a).cross(c - a).length() / 2.0;
            let (lo, hi) = (a.min(b).min(c), a.max(b).max(c));
            assert!(hi.x - lo.x <= 1.5 + 1e-9 && hi.z - lo.z <= 1.5 + 1e-9);
        }
        assert!((area - 50.0).abs() < 1e-6, "{area}");
        assert!(out.textures.iter().all(|&t| name(t) == Some("Concrete")));
        // About two triangles a cell, not the slivers repeated cuts leave.
        assert!(
            out.textures.len() <= 2 * 8 * 8,
            "{} triangles",
            out.textures.len()
        );
        // UVs are world metres over the tile; colours follow x.
        let far = out.positions.iter().position(|p| p.x > 9.9).unwrap();
        assert!((out.uvs[far].x - 10.0 / GROUND_TILE).abs() < 1e-9);
        let near = out.positions.iter().position(|p| p.x < 0.1).unwrap();
        assert!(out.colors[far].x > out.colors[near].x);
    }

    #[test]
    fn material_ids_round_trip() {
        for m in MATERIALS {
            assert_eq!(name(id(m)), Some(m));
        }
        assert_eq!(name(5), None);
    }
}
