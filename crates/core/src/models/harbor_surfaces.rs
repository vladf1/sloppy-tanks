//! Port of `harbor-surfaces.ts`: dock concrete and painted steel with real-world
//! UV scale, shared by harbor scenery, containers and quarry machinery, and the
//! quay apron's world-space concrete and paint ([`apron_box`], [`marking`]).

use std::sync::Arc;

use glam::DVec3;

use crate::geometry::math::hex_to_linear;
use crate::geometry::{Mesh, box_geometry, merge_geometries};
use crate::scene::{Effect, Material, Node, Side, TextureRef, Wrap};

use super::effects_scenery::{
    APRON_WEAR, ApronMode, DOCK_GRAIN, HARBOR_APRON, HARBOR_APRON_WEAR, HARBOR_SHORE,
};
use super::harbor_models::{CONTAINER_METALNESS, CONTAINER_ROUGHNESS, container_wear};
use super::model_primitives::{Cache, shadow_receiver, shadowed, span_between};

/// The two harbor surface tiles.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum HarborSurface {
    Dock,
    Steel,
}

impl HarborSurface {
    /// World metres per tile.
    fn tile(self) -> f64 {
        match self {
            HarborSurface::Dock => 10.0,
            HarborSurface::Steel => 4.0,
        }
    }
}

const DOCK_TEXTURE: &str = "textures/harbor/dock.webp";
const STEEL_TEXTURE: &str = "textures/harbor/steel.webp";
/// Hull plating: painted steel, a little glossier than the cargo.
const HULL_METALNESS: f32 = 0.25;
const HULL_ROUGHNESS: f32 = 0.6;
/// Relief of the dock concrete's bump.
const DOCK_BUMP: f32 = 0.035;
/// Roughness of bare quay concrete and of road paint.
const APRON_ROUGHNESS: f32 = 0.92;
const PAINT_ROUGHNESS: f32 = 0.84;
/// A spawn pad's steel tread plate (the effect polishes and paints it further).
const PAD_METALNESS: f32 = 0.55;
const PAD_ROUGHNESS: f32 = 0.5;

static MATERIALS: Cache<(HarborSurface, u32), Material> = Cache::new("harbor_surfaces::MATERIALS");
static GEOMETRIES: Cache<(HarborSurface, [u64; 3]), Mesh> =
    Cache::new("harbor_surfaces::GEOMETRIES");
static APRON_MATERIALS: Cache<(ApronMode, u32), Material> =
    Cache::new("harbor_surfaces::APRON_MATERIALS");
static MARKINGS: Cache<([u64; 3], u32), Mesh> = Cache::new("harbor_surfaces::MARKINGS");

/// The ground's baked wear (linear data, clamped at the edge of its square).
fn apron_wear() -> TextureRef {
    TextureRef {
        srgb: false,
        flip_y: false,
        ..TextureRef::generated(HARBOR_APRON_WEAR)
    }
}

fn dock_tile(wrap: Wrap) -> TextureRef {
    TextureRef {
        wrap,
        anisotropy: 4,
        ..TextureRef::file(DOCK_TEXTURE)
    }
}

/// `harborMaterial(kind, color)`: the tile as albedo and bump.
pub fn harbor_material(kind: HarborSurface, color: u32) -> Arc<Material> {
    MATERIALS.get_or_insert((kind, color), || {
        let (path, bump_scale, metalness, roughness) = match kind {
            HarborSurface::Dock => (DOCK_TEXTURE, DOCK_BUMP, 0.0, 0.95),
            HarborSurface::Steel => (STEEL_TEXTURE, 0.012, 0.3, 0.68),
        };
        let texture = TextureRef {
            wrap: Wrap::Mirror,
            anisotropy: 4,
            ..TextureRef::file(path)
        };
        Material {
            map: Some(texture.clone()),
            bump_map: Some(texture),
            bump_scale,
            ..Material::standard(color, metalness, roughness)
        }
    })
}

/// The quay apron's world-space concrete or paint ([`HARBOR_APRON`]). Concrete
/// modes bump with the dock tile at the mesh UVs; markings take their paint from
/// vertex colors so every color shares one draw, as do ship hulls (over the steel
/// tile) and the far shore.
pub fn apron_material(mode: ApronMode, color: u32) -> Arc<Material> {
    APRON_MATERIALS.get_or_insert((mode, color), || {
        let effect = Effect::Custom {
            name: if mode == ApronMode::Shore {
                HARBOR_SHORE
            } else {
                HARBOR_APRON
            },
            params: vec![mode as u8 as f32],
        };
        let extra_textures = vec![(DOCK_GRAIN, dock_tile(Wrap::Repeat))];
        match mode {
            ApronMode::Concrete | ApronMode::LaneAlongZ | ApronMode::LaneAlongX => Material {
                bump_map: Some(dock_tile(Wrap::Mirror)),
                bump_scale: DOCK_BUMP,
                effect,
                extra_textures: vec![
                    (DOCK_GRAIN, dock_tile(Wrap::Repeat)),
                    (APRON_WEAR, apron_wear()),
                ],
                ..Material::standard(color, 0.0, APRON_ROUGHNESS)
            },
            ApronMode::QuayWall => Material {
                bump_map: Some(dock_tile(Wrap::Mirror)),
                bump_scale: DOCK_BUMP,
                effect,
                extra_textures,
                ..Material::standard(color, 0.0, APRON_ROUGHNESS)
            },
            // Blended rather than alpha-tested, like the lettering: the chips fade
            // out over the effect's soft flake edge, and the paint shares the
            // apron's one shader instead of compiling alpha-tested variants of
            // its own (`harbor_scenery::PAINT_RENDER_ORDER` draws it first).
            ApronMode::Marking => Material {
                vertex_colors: true,
                transparent: true,
                depth_write: false,
                effect,
                extra_textures: vec![
                    (DOCK_GRAIN, dock_tile(Wrap::Repeat)),
                    (APRON_WEAR, apron_wear()),
                ],
                ..Material::standard(color, 0.0, PAINT_ROUGHNESS)
            },
            ApronMode::Label => Material {
                transparent: true,
                depth_write: false,
                effect,
                extra_textures: vec![
                    (DOCK_GRAIN, dock_tile(Wrap::Repeat)),
                    (APRON_WEAR, apron_wear()),
                ],
                ..Material::standard(color, 0.0, PAINT_ROUGHNESS)
            },
            ApronMode::Hull => Material {
                map: Some(TextureRef {
                    wrap: Wrap::Mirror,
                    anisotropy: 4,
                    ..TextureRef::file(STEEL_TEXTURE)
                }),
                vertex_colors: true,
                effect,
                extra_textures,
                ..Material::standard(color, HULL_METALNESS, HULL_ROUGHNESS)
            },
            ApronMode::Pad => Material {
                vertex_colors: true,
                effect,
                extra_textures,
                ..Material::standard(color, PAD_METALNESS, PAD_ROUGHNESS)
            },
            ApronMode::Container => Material {
                map: Some(container_wear()),
                vertex_colors: true,
                effect,
                extra_textures,
                ..Material::standard(color, CONTAINER_METALNESS, CONTAINER_ROUGHNESS)
            },
            // Walls cast shadows from their sun-facing side, as the shared
            // concrete does, so no sliver of lit ground shows along a shaded foot.
            ApronMode::Parapet => Material {
                bump_map: Some(dock_tile(Wrap::Mirror)),
                bump_scale: DOCK_BUMP,
                shadow_side: Some(Side::Front),
                effect,
                extra_textures,
                ..Material::standard(color, 0.0, APRON_ROUGHNESS)
            },
            ApronMode::Barrier => Material {
                vertex_colors: true,
                shadow_side: Some(Side::Front),
                effect,
                extra_textures,
                ..Material::standard(color, 0.0, APRON_ROUGHNESS)
            },
            ApronMode::Shore => Material {
                vertex_colors: true,
                fog: false,
                effect,
                extra_textures,
                ..Material::standard(color, 0.0, 1.0)
            },
        }
    })
}

/// A box with planar world-scale UVs chosen by each face's normal.
fn tiled_box(kind: HarborSurface, w: f64, h: f64, d: f64) -> Arc<Mesh> {
    GEOMETRIES.get_or_insert((kind, [w, h, d].map(f64::to_bits)), || {
        let mut geometry = box_geometry(w, h, d);
        let tile = kind.tile();
        for i in 0..geometry.positions.len() {
            let [x, y, z] = geometry.positions[i].map(f64::from);
            let [nx, ny, _] = geometry.normals[i].map(f64::from);
            let u = if nx.abs() > 0.5 { z } else { x };
            let v = if ny.abs() > 0.5 { z } else { y };
            geometry.uvs[i] = [(u / tile) as f32, (v / tile) as f32];
        }
        geometry
    })
}

/// `harborBox(w, h, d, color, kind = "steel")`: a box with planar world-scale UVs
/// chosen by each face's normal.
pub fn harbor_box(w: f64, h: f64, d: f64, color: u32, kind: HarborSurface) -> Node {
    shadowed(tiled_box(kind, w, h, d), harbor_material(kind, color))
}

/// A slab of quay apron: dock-tile UVs for the bump, world-space concrete on top.
/// It only receives shadows; the apron is the ground they fall on.
pub fn apron_box(w: f64, h: f64, d: f64, color: u32, mode: ApronMode) -> Node {
    shadow_receiver(
        tiled_box(HarborSurface::Dock, w, h, d),
        apron_material(mode, color),
    )
}

/// Depth of the parapet's capping beam, how far it overhangs the precast body on
/// each face (enough for its edge to throw a shadow line) and the chamfer worn
/// along both its top arrises, metres: the bevel the hazard paint runs along.
const PARAPET_CAP: f64 = 0.3;
const PARAPET_OVERHANG: f64 = 0.05;
const PARAPET_CHAMFER: f64 = 0.2;
/// The parapet's precast concrete: warm and pale, as the quay's own.
const PARAPET_CONCRETE: u32 = 0xb8b3a6;

/// The parapet's capping beam, `length` long and `depth` across, from `bottom` to
/// `top`, its long axis along x or z: a vertical face each side up to a chamfer
/// along each top arris, and the flat top between them. Flat-shaded, each face its
/// own vertices; no underside, which sits on the body.
fn chamfered_cap(length: f64, depth: f64, bottom: f64, top: f64, along_x: bool) -> Mesh {
    let half = depth / 2.0;
    let c = PARAPET_CHAMFER;
    // The profile across the beam as (across, height), round from one foot.
    let profile = [
        (-half, bottom),
        (-half, top - c),
        (-half + c, top),
        (half - c, top),
        (half, top - c),
        (half, bottom),
    ];
    let point = |along: f64, (across, y): (f64, f64)| {
        if along_x {
            [along, y, across]
        } else {
            [across, y, along]
        }
    };
    let (mut positions, mut normals, mut indices) = (Vec::new(), Vec::new(), Vec::<u32>::new());
    let mut quad = |corners: [[f64; 3]; 4], normal: [f64; 3]| {
        let base = (positions.len() / 3) as u32;
        for corner in corners {
            positions.extend(corner);
            normals.extend(normal);
        }
        indices.extend([base, base + 1, base + 2, base, base + 2, base + 3]);
    };
    let ends = [-length / 2.0, length / 2.0];
    for pair in profile.windows(2) {
        let (a, b) = (pair[0], pair[1]);
        // Outward normal of the profile edge a -> b (the profile runs clockwise
        // seen from +along when along is x, so the outward side is to the left).
        let (dx, dy) = (b.0 - a.0, b.1 - a.1);
        let len = (dx * dx + dy * dy).sqrt();
        let (nx, ny) = (-dy / len, dx / len);
        let normal = point(0.0, (nx, ny));
        let corners = [
            point(ends[0], a),
            point(ends[1], a),
            point(ends[1], b),
            point(ends[0], b),
        ];
        quad(corners, normal);
    }
    // End caps, fanned from the profile's first corner.
    for (end, sign) in [(ends[0], -1.0), (ends[1], 1.0)] {
        let normal = point(sign, (0.0, 0.0));
        let base = (positions.len() / 3) as u32;
        for &corner in &profile {
            positions.extend(point(end, corner));
            normals.extend(normal);
        }
        for i in 1..profile.len() as u32 - 1 {
            indices.extend([base, base + i, base + i + 1]);
        }
    }
    let mut mesh = Mesh::from_f64(&positions, &normals, &[], Some(indices));
    mesh.uvs = vec![[0.0, 0.0]; mesh.positions.len()];
    // Wind every triangle to face its normal, whichever way the profile ran.
    let indices = mesh.indices.as_mut().expect("indexed");
    for triangle in indices.as_chunks_mut::<3>().0 {
        let [a, b, c] = triangle.map(|i| glam::Vec3::from(mesh.positions[i as usize]));
        let normal = glam::Vec3::from(mesh.normals[triangle[0] as usize]);
        if (b - a).cross(c - a).dot(normal) < 0.0 {
            triangle.swap(1, 2);
        }
    }
    mesh
}

/// Harbor Havoc's sea wall parapet, `w` × `h` × `d` and centred on its middle
/// like the concrete wall it replaces: a precast body under a capping beam that
/// overhangs both long faces and is chamfered along both top arrises. Joints,
/// stains and paint are the apron effect's ([`ApronMode::Parapet`]); the collider
/// stays the cover's own box.
pub fn harbor_parapet(w: f64, h: f64, d: f64) -> Node {
    static PARAPETS: Cache<[u64; 3], Mesh> = Cache::new("harbor_surfaces::PARAPETS");
    let mesh = PARAPETS.get_or_insert([w, h, d].map(f64::to_bits), || {
        let along_x = w > d;
        let mut body = box_geometry(w, h - PARAPET_CAP, d);
        body.translate(0.0, -PARAPET_CAP / 2.0, 0.0);
        let (length, depth) = if along_x { (w, d) } else { (d, w) };
        let cap = chamfered_cap(
            length,
            depth + 2.0 * PARAPET_OVERHANG,
            h / 2.0 - PARAPET_CAP,
            h / 2.0,
            along_x,
        );
        merge_geometries(&[&body, &cap]).expect("boxes share a layout")
    });
    shadowed(mesh, apron_material(ApronMode::Parapet, PARAPET_CONCRETE))
}

/// A thin painted marking on the apron (or a wall top), chipped by the effect.
/// Its paint is a vertex color, so [`batch`](super::batching::batch) merges every
/// marking into one draw.
pub fn marking(w: f64, h: f64, d: f64, color: u32) -> Node {
    let mesh = MARKINGS.get_or_insert(([w, h, d].map(f64::to_bits), color), || {
        let mut geometry = visible_faces(box_geometry(w, h, d), [w, h, d]);
        let [r, g, b] = hex_to_linear(color);
        geometry.colors = vec![[r as f32, g as f32, b as f32]; geometry.positions.len()];
        geometry
    });
    shadow_receiver(mesh, apron_material(ApronMode::Marking, 0xffffff))
}

/// A box's faces that can be seen once it lies on the apron or a wall top: never
/// its underside, nor an edge face under a twentieth of its broadest face (a
/// stripe's 2 cm sides, a kerb band's top). Hundreds of hazard stripes then cost
/// two triangles each instead of twelve, in every pass that draws them.
fn visible_faces(mesh: Mesh, [w, h, d]: [f64; 3]) -> Mesh {
    const EDGE_FACE: f64 = 0.05;
    let broadest = (w * h).max(w * d).max(h * d);
    let keep = |normal: [f32; 3]| {
        let area = if normal[0].abs() > 0.5 {
            h * d
        } else if normal[1].abs() > 0.5 {
            w * d
        } else {
            w * h
        };
        normal[1] > -0.5 && area >= broadest * EDGE_FACE
    };
    let indices = mesh.indices.clone().unwrap_or_default();
    let mut out = Mesh {
        indices: Some(Vec::new()),
        ..Mesh::default()
    };
    let mut remap = vec![u32::MAX; mesh.positions.len()];
    for triangle in indices.as_chunks::<3>().0 {
        if !keep(mesh.normals[triangle[0] as usize]) {
            continue;
        }
        for &index in triangle {
            let index = index as usize;
            if remap[index] == u32::MAX {
                remap[index] = out.positions.len() as u32;
                out.positions.push(mesh.positions[index]);
                out.normals.push(mesh.normals[index]);
                out.uvs.push(mesh.uvs[index]);
            }
            out.indices.as_mut().expect("indexed").push(remap[index]);
        }
    }
    out
}

/// A painted lane arrow flat on the apron, pointing along +z from its centre: a
/// shaft and a head, 3.4 m long. Vertex-colored like [`marking`]; its uv.x runs from 1 at
/// its edges to 2 along its middle, where `harbor_apron.wgsl` keeps the paint.
pub fn arrow_marking(color: u32) -> Node {
    static ARROWS: Cache<u32, Mesh> = Cache::new("harbor_surfaces::ARROWS");
    let mesh = ARROWS.get_or_insert(color, || {
        let (shaft, head, length, head_length) = (0.14, 0.55, 3.4, 1.2);
        let (tail, neck, tip) = (-length / 2.0, length / 2.0 - head_length, length / 2.0);
        // The outline's points first, then those down the middle. Counter-clockwise seen
        // from above, so the faces point up.
        const EDGE_POINTS: usize = 7;
        let positions = [
            [-shaft, 0.0, neck],
            [shaft, 0.0, neck],
            [-shaft, 0.0, tail],
            [shaft, 0.0, tail],
            [0.0, 0.0, tip],
            [head, 0.0, neck],
            [-head, 0.0, neck],
            [0.0, 0.0, neck],
            [0.0, 0.0, tail],
            [0.0, 0.0, neck + head_length / 3.0],
        ];
        let flat: Vec<f64> = positions.iter().flatten().copied().collect();
        let indices = vec![
            0, 7, 2, 7, 8, 2, 7, 1, 8, 1, 3, 8, 4, 5, 9, 5, 6, 9, 6, 4, 9,
        ];
        let mut mesh = Mesh::from_f64(&flat, &[], &[], Some(indices));
        mesh.compute_vertex_normals();
        mesh.uvs = (0..positions.len())
            .map(|i| [if i < EDGE_POINTS { 1.0 } else { 2.0 }, 0.0])
            .collect();
        let [r, g, b] = hex_to_linear(color);
        mesh.colors = vec![[r as f32, g as f32, b as f32]; positions.len()];
        mesh
    });
    shadow_receiver(mesh, apron_material(ApronMode::Marking, 0xffffff))
}

/// `harborBox(w, h, d, color)` in painted steel.
pub fn steel_box(w: f64, h: f64, d: f64, color: u32) -> Node {
    harbor_box(w, h, d, color, HarborSurface::Steel)
}

/// `beam(group, a, b, width, color)`: a painted steel member between two points.
pub fn steel_beam(group: &mut Node, a: [f64; 3], b: [f64; 3], width: f64, color: u32) {
    let (from, to) = (DVec3::from_array(a), DVec3::from_array(b));
    let mesh = steel_box(width, from.distance(to), width, color);
    group.children.push(span_between(mesh, from, to));
}
