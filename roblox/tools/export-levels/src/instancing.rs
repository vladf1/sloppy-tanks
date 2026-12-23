//! Scenery the port draws as clones of a few shared meshes rather than as unique
//! geometry: the original's instanced meshes (Pine Village's meadow tufts, flowers
//! and garden greens) and its background trees.
//!
//! An instanced mesh is exported once per colour pattern and placed per instance with
//! the instance's own transform and a part colour, which Roblox multiplies into the
//! mesh's vertex colours. The colour is fitted to what the instance baked as before
//! (its tint, the meadow under a tuft and the far haze): the export bakes every
//! instance as it did, then divides out the shared mesh's colours.
//!
//! Background trees reach the exporter merged into the scenery (Pine Village's forest
//! batches a sector's trees into one mesh), so each is recognised from its trunk and
//! rebuilt with [`tree_model`] to check it. A tree draws as one of a few trees of its
//! family and detail grown at its own place, spot, height, crown width and turn, and
//! coloured to its own mean bark and foliage colours: its limbs and cards lie as that
//! variant's do.

use std::fmt::Write as _;
use std::sync::Arc;

use glam::{DMat3, DMat4, DQuat, DVec3};
use sloppy_core::geometry::Mesh;
use sloppy_core::models::{TreeDetail, TreeShape, tree_model, tree_part};
use sloppy_core::scene::{Instance, Material, Node, TextureSource};
use sloppy_core::sim::tree_proportions::tree_proportions;

use crate::bake::{Baked, Baker, linear_to_srgb, srgb_to_linear};
use crate::encode::{Group, MAX_TRIANGLES};

/// `mesh`'s triangles' corners, de-indexed, through `matrix`.
fn corners(mesh: &Mesh, matrix: DMat4, out: &mut Vec<DVec3>) {
    let at = |i: usize| {
        let p = mesh.positions[i];
        matrix.transform_point3(DVec3::new(p[0] as f64, p[1] as f64, p[2] as f64))
    };
    match &mesh.indices {
        Some(indices) => out.extend(indices.iter().map(|&i| at(i as usize))),
        None => out.extend((0..mesh.positions.len()).map(at)),
    }
}

/// Every visible drawable's corners under `node`, depth first in child order: the
/// order `batch` merges a tree's parts in.
fn node_corners(node: &Node, parent: DMat4, out: &mut Vec<DVec3>) {
    if !node.visible {
        return;
    }
    let world = node.world_matrix(parent);
    if let Some(drawable) = &node.drawable {
        corners(&drawable.mesh, world, out);
    }
    for child in &node.children {
        node_corners(child, world, out);
    }
}

/// A background tree as the original grew it.
#[derive(Clone, Debug)]
pub struct Tree {
    pub shape: TreeShape,
    pub detail: TreeDetail,
    /// The height its trunk stands on.
    pub footing: f64,
    /// Corners it spans in the stream it was read from.
    corners: usize,
}

impl Tree {
    /// The tree's model standing at its place, in the frame it was read in.
    fn model(&self) -> Node {
        let mut tree = tree_model(&self.shape, self.detail);
        tree.position.y = self.footing;
        tree
    }

    fn family(&self) -> u32 {
        tree_proportions(self.shape.x, self.shape.z, 1.0, 1.0, 1.0).family
    }

    /// Its drawn height and turn (`tree_proportions`).
    fn height_and_twist(&self) -> (f64, f64) {
        let p = tree_proportions(
            self.shape.x,
            self.shape.z,
            self.shape.w,
            self.shape.d,
            self.shape.h,
        );
        (p.height, p.twist)
    }
}

/// Stems' radial segments, conifer's and broadleaf's (`tree_models::geometry`): a
/// tree's corners start with its trunk's `2 × segments` triangles.
const STEMS: [(usize, bool); 2] = [(7, true), (8, false)];
/// The share of its height where a conifer's and a broadleaf's trunk ends
/// (`tree_layout`'s `trunk_top`).
const CONIFER_TRUNK: f64 = 0.98;
const BROADLEAF_TRUNK: f64 = 0.78;
/// How far a rebuilt tree's corners may lie from the stream's, metres: the stream
/// carries `f32` positions.
const MATCH: f64 = 2e-3;

/// The background tree whose corners start `stream` at `at`, rebuilt from its trunk:
/// its foot is the trunk's bottom ring's centre, which seeds its family, its crown
/// width follows from the ring's radius, and its height from the trunk's top. Only a
/// tree whose rebuilt corners all match the stream counts.
fn recognize(stream: &[DVec3], at: usize) -> Option<Tree> {
    for (segments, conifer) in STEMS {
        let Some(trunk) = stream.get(at..at + segments * 2 * 3) else {
            continue;
        };
        let (low, high) = trunk
            .iter()
            .fold((f64::INFINITY, f64::NEG_INFINITY), |(l, h), p| {
                (l.min(p.y), h.max(p.y))
            });
        if high - low < 0.5 {
            continue;
        }
        let middle = (low + high) / 2.0;
        let bottom: Vec<DVec3> = trunk.iter().copied().filter(|p| p.y < middle).collect();
        let top: Vec<DVec3> = trunk.iter().copied().filter(|p| p.y >= middle).collect();
        if bottom.len() != top.len() {
            continue;
        }
        let base = bottom.iter().sum::<DVec3>() / bottom.len() as f64;
        let summit = top.iter().sum::<DVec3>() / top.len() as f64;
        let radius = bottom.iter().map(|p| p.distance(base)).sum::<f64>() / bottom.len() as f64;
        if radius < 0.01
            || bottom
                .iter()
                .any(|p| (p.distance(base) - radius).abs() > radius * 0.02)
        {
            continue;
        }
        let unit = tree_proportions(base.x, base.z, 1.0, 1.0, 1.0);
        if (unit.family < 3) != conifer {
            continue;
        }
        // `tree_proportions`' trunk radius per metre of crown width.
        let girth = match unit.family {
            3 => 0.14,
            4 | 5 => 0.1,
            _ => 0.12,
        };
        let w = radius / girth;
        let trunk_share = if conifer {
            CONIFER_TRUNK
        } else {
            BROADLEAF_TRUNK
        };
        let h = (summit.y - base.y) / trunk_share / unit.height;
        let shape = TreeShape {
            x: base.x,
            z: base.z,
            w,
            d: w,
            h,
        };
        for detail in [TreeDetail::Background, TreeDetail::Distant] {
            let mut tree = Tree {
                shape,
                detail,
                footing: base.y,
                corners: 0,
            };
            let mut rebuilt = Vec::new();
            node_corners(&tree.model(), DMat4::IDENTITY, &mut rebuilt);
            let Some(slice) = stream.get(at..at + rebuilt.len()) else {
                continue;
            };
            if slice
                .iter()
                .zip(&rebuilt)
                .all(|(a, b)| a.distance(*b) < MATCH)
            {
                tree.corners = rebuilt.len();
                return Some(tree);
            }
        }
    }
    None
}

/// Whether `node` draws merged background trees: the trees' atlas, still (cover
/// trees sway).
fn tree_atlas(node: &Node) -> bool {
    node.drawable.as_ref().is_some_and(|d| {
        d.instances.is_none()
            && d.material.effect == sloppy_core::scene::Effect::None
            && matches!(d.material.map.as_ref().map(|m| &m.source),
                Some(TextureSource::File(f)) if f.ends_with("trees/atlas.webp"))
    })
}

/// Every tree in a merged mesh's corners, or none if any stretch of it is not one.
fn trees_in(stream: &[DVec3]) -> Option<Vec<Tree>> {
    let mut trees = Vec::new();
    let mut at = 0;
    while at < stream.len() {
        let tree = recognize(stream, at)?;
        at += tree.corners;
        trees.push(tree);
    }
    Some(trees)
}

/// A tree and the frame its shape is in (the scenery's scale, for the Neighborhood).
pub struct PlacedTree {
    tree: Tree,
    frame: DMat4,
}

/// An instanced mesh of the original's and the frame its instances are in.
pub struct InstancedMesh {
    mesh: Arc<Mesh>,
    material: Arc<Material>,
    frame: DMat4,
    instances: Vec<Instance>,
}

/// What `extract` took out of a scenery.
#[derive(Default)]
pub struct Extracted {
    trees: Vec<PlacedTree>,
    instanced: Vec<InstancedMesh>,
}

/// Takes the background trees and instanced meshes out of `root`, so the rest bakes
/// as unique geometry. A merged mesh in which not every stretch is a tree stays whole.
pub fn extract(root: &mut Node) -> Extracted {
    let mut out = Extracted::default();
    take(root, DMat4::IDENTITY, &mut out);
    out
}

fn take(node: &mut Node, parent: DMat4, out: &mut Extracted) {
    if !node.visible {
        return;
    }
    let world = node.world_matrix(parent);
    if let Some(drawable) = &node.drawable {
        if let Some(instances) = &drawable.instances {
            let mirrored = instances
                .iter()
                .any(|i| (world * i.matrix).determinant() <= 0.0);
            if instances.len() > 1 && !mirrored {
                out.instanced.push(InstancedMesh {
                    mesh: drawable.mesh.clone(),
                    material: drawable.material.clone(),
                    frame: world,
                    instances: instances.clone(),
                });
                node.drawable = None;
            }
        } else if tree_atlas(node) {
            let mut stream = Vec::new();
            corners(&drawable.mesh, DMat4::IDENTITY, &mut stream);
            if let Some(trees) = trees_in(&stream) {
                out.trees.extend(
                    trees
                        .into_iter()
                        .map(|tree| PlacedTree { tree, frame: world }),
                );
                node.drawable = None;
            }
        }
    }
    let mut kept = Vec::with_capacity(node.children.len());
    for mut child in std::mem::take(&mut node.children) {
        // A background tree left whole (the Neighborhood's): its group is the tree.
        if child.visible && child.name == tree_part::CROWN && child.drawable.is_none() {
            let mut stream = Vec::new();
            node_corners(&child, DMat4::IDENTITY, &mut stream);
            if let Some(tree) = recognize(&stream, 0).filter(|t| t.corners == stream.len()) {
                out.trees.push(PlacedTree { tree, frame: world });
                continue;
            }
        }
        take(&mut child, world, out);
        kept.push(child);
    }
    node.children = kept;
}

/// The variants grown per tree family and detail, picked across the trees' shapes
/// (height over crown width), so a slim spruce draws as a slim one.
const TREE_VARIANTS: usize = 2;
/// Distances from the arena's centre (metres) between which a tree variant is hazed
/// apart: the haze clears over the arena and its band (`haze.rs`) and thickens out to
/// the far plane.
const HAZE_BANDS: [f64; 0] = [];
/// How far apart (sRGB, 0 to 1) two instances' colours, each over its own mean, may
/// lie at any corner and still share one mesh: past it they differ in more than a tint
/// (a tuft's seed heads).
const PATTERN_TOLERANCE: f64 = 0.12;
/// The share of a variant's corners whose colour may saturate when the variant is
/// brightened for clones brighter than it (a part colour only darkens).
const LIFT_CLIPS: f64 = 0.02;

/// sRGB, 0 to 1, of a linear colour.
fn srgb(c: DVec3) -> DVec3 {
    DVec3::new(
        linear_to_srgb(c.x),
        linear_to_srgb(c.y),
        linear_to_srgb(c.z),
    )
    .clamp(DVec3::ZERO, DVec3::ONE)
}

fn linear(c: DVec3) -> DVec3 {
    DVec3::new(
        srgb_to_linear(c.x),
        srgb_to_linear(c.y),
        srgb_to_linear(c.z),
    )
}

/// The mean sRGB colour of `mesh`'s corners on triangles sampling `texture`.
fn mean_color(mesh: &Baked, texture: u16) -> Option<DVec3> {
    let mut sum = DVec3::ZERO;
    let mut count = 0.0;
    for (t, tri) in mesh.indices.as_chunks::<3>().0.iter().enumerate() {
        if mesh.textures[t] != texture {
            continue;
        }
        for &i in tri {
            sum += srgb(mesh.colors[i as usize]);
            count += 1.0;
        }
    }
    (count > 0.0).then(|| sum / count)
}

/// One shared mesh and where its clones go.
struct Variant {
    /// Its chunks, one per image or material, in the variant's own frame.
    chunks: Vec<Baked>,
    placements: Vec<Placement>,
}

/// A clone's place: the variant's frame in the world (metres) and a colour per chunk
/// (sRGB, 0 to 1) that multiplies its vertex colours.
struct Placement {
    matrix: DMat4,
    colors: Vec<DVec3>,
}

/// How far the export had to bend colours to fit them, for the export's summary.
#[derive(Default)]
struct Fit {
    /// Clones whose colour asked for more than the part colour's 1 in some channel.
    clipped: usize,
    /// The largest share a clipped colour lost.
    clip_worst: f64,
    clip_sum: f64,
    clones: usize,
    /// The largest and summed difference (sRGB, 0 to 1) between an instanced clone's
    /// corner colours and what it baked as before (trees are other shapes).
    worst: f64,
    sum: f64,
    corners: usize,
}

impl Variant {
    /// Scales the variant's vertex colours up so its clones' colours fit under 1 (a
    /// part colour cannot brighten), as far as all but its brightest
    /// [`LIFT_CLIPS`] of corners allow.
    fn settle(&mut self, fit: &mut Fit) {
        for (k, chunk) in self.chunks.iter_mut().enumerate() {
            let brightest = DVec3::from_array([0, 1, 2].map(|axis| {
                let mut values: Vec<f64> = chunk.colors.iter().map(|&c| srgb(c)[axis]).collect();
                values.sort_by(f64::total_cmp);
                let at =
                    ((values.len() as f64 * (1.0 - LIFT_CLIPS)) as usize).min(values.len() - 1);
                values[at].max(1e-6)
            }));
            let wanted = self
                .placements
                .iter()
                .fold(DVec3::ONE, |m, p| m.max(p.colors[k]));
            let lift = wanted.min(DVec3::ONE / brightest).max(DVec3::ONE);
            for c in &mut chunk.colors {
                *c = linear(srgb(*c) * lift);
            }
            for p in &mut self.placements {
                p.colors[k] /= lift;
            }
        }
        for p in &mut self.placements {
            fit.clones += 1;
            let over = p.colors.iter().fold(1.0f64, |m, c| m.max(c.max_element()));
            fit.clip_worst = fit.clip_worst.max(1.0 - 1.0 / over);
            if over > 1.0 + 1.0 / 255.0 {
                fit.clip_sum += 1.0 - 1.0 / over;
                fit.clipped += 1;
            }
            for c in &mut p.colors {
                *c = c.clamp(DVec3::ZERO, DVec3::ONE);
            }
        }
    }
}

/// The trees' variants: per family and detail, up to [`TREE_VARIANTS`] of its trees
/// grown at the origin, each tree placed as the variant nearest its shape. The far
/// haze adds light, which a part colour cannot (it only multiplies), so each variant
/// is hazed per band of distance as its band's middle tree is.
fn tree_variants(
    baker: &mut Baker,
    map_id: &str,
    trees: &[PlacedTree],
    fit: &mut Fit,
) -> Vec<Variant> {
    let mut kinds: Vec<(u32, bool)> = Vec::new();
    for placed in trees {
        let key = (
            placed.tree.family(),
            placed.tree.detail == TreeDetail::Distant,
        );
        if !kinds.contains(&key) {
            kinds.push(key);
        }
    }
    kinds.sort();
    let aspect = |t: &Tree| (t.height_and_twist().0 / t.shape.w).ln();
    let haze = crate::haze::for_map(map_id);
    let mut out = Vec::new();
    for key in kinds {
        let mut members: Vec<&PlacedTree> = trees
            .iter()
            .filter(|p| (p.tree.family(), p.tree.detail == TreeDetail::Distant) == key)
            .collect();
        members.sort_by(|a, b| aspect(&a.tree).total_cmp(&aspect(&b.tree)));
        let count = TREE_VARIANTS.min(members.len());
        let picks: Vec<&Tree> = (0..count)
            .map(|i| {
                &members[((i as f64 + 0.5) / count as f64 * members.len() as f64) as usize].tree
            })
            .collect();
        // Each tree's pick, haze band, placement and own colours.
        let mut placed: Vec<(usize, usize, DMat4, Baked)> = Vec::new();
        for member in &members {
            let tree = &member.tree;
            let pick = (0..picks.len())
                .min_by(|&a, &b| {
                    (aspect(picks[a]) - aspect(tree))
                        .abs()
                        .total_cmp(&(aspect(picks[b]) - aspect(tree)).abs())
                })
                .unwrap();
            let (height, twist) = tree.height_and_twist();
            let (pick_height, pick_twist) = picks[pick].height_and_twist();
            let across = tree.shape.w / picks[pick].shape.w;
            let matrix = member.frame
                * DMat4::from_translation(DVec3::new(tree.shape.x, tree.footing, tree.shape.z))
                * DMat4::from_rotation_y(twist - pick_twist)
                * DMat4::from_scale(DVec3::new(across, height / pick_height, across));
            let foot = matrix.w_axis.truncate();
            let reach = foot.x.hypot(foot.z);
            let band = HAZE_BANDS.iter().filter(|&&edge| reach > edge).count();
            // Its own colours as the scenery baked them, hazed where it stands.
            let mut own = Baked::default();
            baker.bake_into(&tree.model(), member.frame, &mut own, &|_| false);
            crate::haze::apply(haze, &mut own, |image, at| baker.image_mean(image, at));
            placed.push((pick, band, matrix, own));
        }
        for (index, pick) in picks.iter().enumerate() {
            for band in 0..=HAZE_BANDS.len() {
                let mut mine: Vec<&(usize, usize, DMat4, Baked)> = placed
                    .iter()
                    .filter(|p| p.0 == index && p.1 == band)
                    .collect();
                if mine.is_empty() {
                    continue;
                }
                mine.sort_by(|a, b| {
                    let reach = |m: &DMat4| m.w_axis.x.hypot(m.w_axis.z);
                    reach(&a.2).total_cmp(&reach(&b.2))
                });
                let middle = mine[mine.len() / 2].2;
                let mut model = tree_model(&pick.shape, pick.detail);
                model.position = DVec3::ZERO;
                let mut mesh = Baked::default();
                baker.bake_into(&model, DMat4::IDENTITY, &mut mesh, &|_| false);
                // Hazed as it stands in the middle tree's place, kept in its own frame.
                let mut there = mesh.clone();
                let turn = DMat3::from_mat4(middle).inverse().transpose();
                for (p, n) in there.positions.iter_mut().zip(there.normals.iter_mut()) {
                    *p = middle.transform_point3(*p);
                    *n = (turn * *n).normalize_or_zero();
                }
                crate::haze::apply(haze, &mut there, |image, at| baker.image_mean(image, at));
                mesh.colors = there.colors;
                let chunks = mesh.chunks(MAX_TRIANGLES);
                let means: Vec<Option<DVec3>> = chunks
                    .iter()
                    .map(|c| mean_color(c, c.textures[0]))
                    .collect();
                let placements = mine
                    .iter()
                    .map(|(_, _, matrix, own)| Placement {
                        matrix: *matrix,
                        colors: chunks
                            .iter()
                            .zip(&means)
                            .map(
                                |(chunk, mean)| match (mean_color(own, chunk.textures[0]), mean) {
                                    (Some(own), Some(mean)) => own / mean.max(DVec3::splat(1e-4)),
                                    _ => DVec3::ONE,
                                },
                            )
                            .collect(),
                    })
                    .collect();
                let mut variant = Variant { chunks, placements };
                variant.settle(fit);
                out.push(variant);
            }
        }
    }
    out
}

/// An instanced mesh's variants: one per colour pattern its instances bake to, each
/// instance placed by its own transform and coloured to its own mean.
fn instanced_variants(
    baker: &mut Baker,
    map_id: &str,
    set: &InstancedMesh,
    fit: &mut Fit,
) -> Vec<Variant> {
    let mut shape = Baked::default();
    baker.bake_mesh(&set.mesh, &set.material, DMat4::IDENTITY, None, &mut shape);
    // Per variant: its pattern (corner colours over their mean) and its instances'
    // transforms and own colours.
    type Members = Vec<(DMat4, Vec<DVec3>)>;
    let mut patterns: Vec<(Vec<DVec3>, Members)> = Vec::new();
    for instance in &set.instances {
        let matrix = set.frame * instance.matrix;
        let mut own = Baked::default();
        baker.bake_mesh(&set.mesh, &set.material, matrix, instance.color, &mut own);
        crate::haze::apply(crate::haze::for_map(map_id), &mut own, |image, at| {
            baker.image_mean(image, at)
        });
        assert_eq!(
            own.positions.len(),
            shape.positions.len(),
            "an instance bakes as its mesh"
        );
        let colors: Vec<DVec3> = own.colors.iter().map(|&c| srgb(c)).collect();
        let mean = (colors.iter().sum::<DVec3>() / colors.len() as f64).max(DVec3::splat(1e-4));
        let pattern: Vec<DVec3> = colors.iter().map(|&c| c / mean).collect();
        let near = patterns.iter_mut().find(|(p, _)| {
            p.iter()
                .zip(&pattern)
                .all(|(a, b)| ((*a - *b) * mean).abs().max_element() < PATTERN_TOLERANCE)
        });
        match near {
            Some((_, members)) => members.push((matrix, colors)),
            None => patterns.push((pattern, vec![(matrix, colors)])),
        }
    }
    let mut out = Vec::new();
    for (pattern, members) in patterns {
        // The pattern at full brightness in each channel; a clone's colour brings it
        // down to its own.
        let peak = pattern.iter().fold(DVec3::splat(1e-6), |m, &p| m.max(p));
        let mut mesh = shape.clone();
        for (c, p) in mesh.colors.iter_mut().zip(&pattern) {
            *c = linear(*p / peak);
        }
        let placements = members
            .iter()
            .map(|(matrix, colors)| Placement {
                matrix: *matrix,
                colors: vec![colors.iter().sum::<DVec3>() / colors.len() as f64 * peak],
            })
            .collect();
        let mut variant = Variant {
            chunks: vec![mesh],
            placements,
        };
        variant.settle(fit);
        // What a clone shows against what it baked as before.
        let drawn: Vec<DVec3> = variant.chunks[0].colors.iter().map(|&c| srgb(c)).collect();
        for ((_, colors), placement) in members.iter().zip(&variant.placements) {
            for (want, base) in colors.iter().zip(&drawn) {
                let error = (*base * placement.colors[0] - *want).abs().max_element();
                fit.worst = fit.worst.max(error);
                fit.sum += error;
                fit.corners += 1;
            }
        }
        out.push(variant);
    }
    out
}

/// The bytes of a variant's placements: u32 count and colours per clone, then per
/// clone f32 position (metres), rotation quaternion (x, y, z, w) and scale along the
/// variant's own axes, and an sRGB colour (u8 × 3) per chunk. `MeshData.placements`
/// reads them.
fn placement_bytes(variant: &Variant, colors: usize) -> Vec<u8> {
    let mut out = Vec::new();
    out.extend((variant.placements.len() as u32).to_le_bytes());
    out.extend((colors as u32).to_le_bytes());
    for p in &variant.placements {
        let (scale, rotation, translation) = p.matrix.to_scale_rotation_translation();
        let rebuilt = DMat4::from_scale_rotation_translation(scale, rotation, translation);
        assert!(
            rebuilt.abs_diff_eq(p.matrix, 1e-6 * p.matrix.w_axis.length().max(1.0)),
            "a clone's transform is a turn, a scale along its own axes and a move"
        );
        let rotation: DQuat = rotation.normalize();
        for v in [
            translation.x,
            translation.y,
            translation.z,
            rotation.x,
            rotation.y,
            rotation.z,
            rotation.w,
            scale.x,
            scale.y,
            scale.z,
        ] {
            out.extend((v as f32).to_le_bytes());
        }
        for c in &p.colors {
            for v in c.clamp(DVec3::ZERO, DVec3::ONE).to_array() {
                out.push((v * 255.0).round() as u8);
            }
        }
    }
    out
}

/// Bakes `extracted`'s variants into `group` and returns the module's `instances`
/// table: per variant its chunks (each chunk of a variant takes its clone's colour of
/// that chunk), its placements' data chunk and their count.
pub fn write(group: &mut Group, baker: &mut Baker, map_id: &str, extracted: Extracted) -> String {
    let mut fit = Fit::default();
    let mut variants = tree_variants(baker, map_id, &extracted.trees, &mut fit);
    for set in &extracted.instanced {
        variants.extend(instanced_variants(baker, map_id, set, &mut fit));
    }
    let mut out = String::from("{\n");
    for variant in &variants {
        // A variant chunk past the triangle cap splits; its parts share its colour.
        let mut ids = Vec::new();
        let mut colors = Vec::new();
        for (k, chunk) in variant.chunks.iter().enumerate() {
            for part in chunk.chunks(MAX_TRIANGLES) {
                ids.push(group.chunk(&part, crate::simplify::visual));
                colors.push(k);
            }
        }
        let expanded = Variant {
            chunks: Vec::new(),
            placements: variant
                .placements
                .iter()
                .map(|p| Placement {
                    matrix: p.matrix,
                    colors: colors.iter().map(|&k| p.colors[k]).collect(),
                })
                .collect(),
        };
        let placements = group.data(placement_bytes(&expanded, ids.len()));
        out.push_str("\t\t{ chunks = {");
        for id in &ids {
            write!(out, " {id},").unwrap();
        }
        writeln!(
            out,
            " }}, placements = {placements}, count = {} }},",
            variant.placements.len()
        )
        .unwrap();
    }
    out.push_str("\t}");
    eprintln!(
        "{map_id}: {} trees and {} instances as {} variants of {} clones ({} clipped, at most {:.3}); instanced colour error mean {:.4}, worst {:.4}",
        extracted.trees.len(),
        extracted
            .instanced
            .iter()
            .map(|s| s.instances.len())
            .sum::<usize>(),
        variants.len(),
        fit.clones,
        fit.clipped,
        fit.clip_worst,
        fit.sum / fit.corners.max(1) as f64,
        fit.worst,
    );
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use sloppy_core::models::build_scenery;
    use sloppy_core::sim::maps::MAPS;
    use sloppy_core::sim::senda_layout::SENDA_MAP;

    /// The meadow's plants: hundreds of each, where a team's spawn decks are a handful.
    fn meadow(found: &Extracted) -> impl Iterator<Item = &InstancedMesh> {
        found
            .instanced
            .iter()
            .filter(|set| set.instances.len() > 60)
    }

    /// Every background tree of Pine Village's forest and the Neighborhood's scenery is
    /// recognised and rebuilt exactly, and the meadow's meshes are instanced.
    #[test]
    fn the_background_trees_are_recognised() {
        let mut village = build_scenery(MAPS[0].theme.unwrap()).root().clone();
        let found = extract(&mut village);
        assert!(
            found.trees.len() > 300,
            "{} village trees",
            found.trees.len()
        );
        assert_eq!(meadow(&found).count(), 3, "tufts, flowers and greens");
        let mut neighborhood = build_scenery(SENDA_MAP.theme.unwrap()).root().clone();
        let found = extract(&mut neighborhood);
        assert_eq!(found.trees.len(), 96);
        assert_eq!(meadow(&found).count(), 0);
    }

    #[test]
    #[ignore]
    fn probe_tolerance() {
        let mut baker = crate::meshes::baker();
        let mut root = build_scenery(MAPS[0].theme.unwrap()).root().clone();
        baker.set_ground("Village", crate::ground::grounds("Village", &root));
        let found = extract(&mut root);
        let mut fit = Fit::default();
        let variants = tree_variants(&mut baker, "Village", &found.trees, &mut fit);
        println!(
            "{} trees: {} variants, clipped {} mean {:.3} at most {:.3}",
            found.trees.len(),
            variants.len(),
            fit.clipped,
            fit.clip_sum / fit.clipped.max(1) as f64,
            fit.clip_worst
        );
        for set in &found.instanced {
            let mut fit = Fit::default();
            let variants = instanced_variants(&mut baker, "Village", set, &mut fit);
            println!(
                "{} instances: {} variants, error mean {:.4} worst {:.4}, clipped {}",
                set.instances.len(),
                variants.len(),
                fit.sum / fit.corners as f64,
                fit.worst,
                fit.clipped
            );
        }
    }

    /// A clone placed by its placement lies where the instance it stands for did, and
    /// its colours stay close to the instance's own.
    #[test]
    fn placements_put_clones_where_instances_were() {
        let mut baker = crate::meshes::baker();
        let mut root = build_scenery(MAPS[0].theme.unwrap()).root().clone();
        baker.set_ground("Village", crate::ground::grounds("Village", &root));
        let found = extract(&mut root);
        let set = meadow(&found).next().expect("the meadow's tufts");
        let subset = InstancedMesh {
            mesh: set.mesh.clone(),
            material: set.material.clone(),
            frame: set.frame,
            instances: set.instances[..60].to_vec(),
        };
        let mut fit = Fit::default();
        let variants = instanced_variants(&mut baker, "Village", &subset, &mut fit);
        let mut placed = 0;
        for variant in &variants {
            for p in &variant.placements {
                let instance = subset
                    .instances
                    .iter()
                    .find(|i| (set.frame * i.matrix).abs_diff_eq(p.matrix, 1e-9))
                    .expect("a placement per instance");
                let mut own = Baked::default();
                baker.bake_mesh(
                    &set.mesh,
                    &set.material,
                    set.frame * instance.matrix,
                    None,
                    &mut own,
                );
                let (scale, rotation, translation) = p.matrix.to_scale_rotation_translation();
                for (a, b) in variant.chunks[0].positions.iter().zip(&own.positions) {
                    let moved = translation + rotation * (scale * *a);
                    assert!(moved.distance(*b) < 1e-6, "{moved} vs {b}");
                }
                placed += 1;
            }
        }
        assert_eq!(placed, 60);
        assert!(
            fit.sum / (fit.corners as f64) < 0.025,
            "colours fit: mean {}",
            fit.sum / fit.corners as f64
        );
    }
}
