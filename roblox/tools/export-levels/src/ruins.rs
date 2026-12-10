//! How each house comes apart in the Roblox port (`HouseCollapse`): the bodies the
//! original's structure breaks a cottage into, each drawn as the original draws a
//! fallen body (`HouseDebris::body`: its parts cut from the cottage's model, every
//! broken edge torn timber), as meshes of their own in the map's `Bodies_<map>` group,
//! which uploads as a Roblox model like any other: a damaged house swaps its standing
//! mesh for its bodies at its first hit without building anything, and nothing of them
//! stays in the place.
//!
//! The bodies are the original's landing of a cottage's falls (`Structure::falls`, then
//! `Structure::landing`: each element's group cut by a slanting line into two to four
//! runs, roof sheets along their own breaks), less the wall's bottom course: its panels
//! that stand on the plinth no higher than the original's stub top (`STUB_TOP`) are
//! bodies of their own, run by run, which a tipping wall snaps off over and which stand
//! on as the ruin, blocking tanks and shells, unless a shell broke them out. Body 0 is
//! what stays in any case: the plinth, steps, path and yard and the ground floor's
//! boards (`structural_house` with every part but the footings gone).
//!
//! `Ruins_<map>.luau` lists, by cover index, every body: its meshes (chunk ids in
//! `Bodies_<map>`), how it falls, its stub's box, and the bodies that hold it up with
//! the best share of the original's supports between their parts (0 the ground), so the
//! port can tell which bodies a hole leaves hanging (`Structure::stability`, body by
//! body).

use std::collections::HashMap;
use std::fmt::Write;
use std::path::Path;

use glam::{DMat4, DVec3};
use sloppy_core::models::{
    HouseDebris, TreeDetail, TreeShape, cover_model, structural_house, tower_debris, tree_foliage,
};
use sloppy_core::scene::Node;
use sloppy_core::sim::arena::CoverDef;
use sloppy_core::sim::house_layout::HouseDesign;
use sloppy_core::sim::house_structure::PartKind;
use sloppy_core::sim::house_structure::shared_house_structure;
use sloppy_core::sim::structure::{Breaking, PartSet, PartShape, Role, Structure};
use sloppy_core::sim::tower_structure::tower_structure;
use sloppy_core::sim::tree_proportions::tree_proportions;
use sloppy_core::sim::types::CoverKind;

use crate::bake::{Baked, Baker};
use crate::encode::{self, MAX_TRIANGLES};

/// The top (m, build frame) of a wall's bottom course: a tipping strip of wall breaks
/// off over it, leaving the stub (house_structure.rs `STUB_TOP`).
const STUB_TOP: f64 = 1.5;

pub fn is_house(def: &CoverDef) -> bool {
    def.kind == CoverKind::House
}

/// What a split house adds to the port's data.
pub struct HouseSplit {
    /// Each body's Luau entry, in body order (1-based in Luau; body 0 is the ruin).
    bodies: Vec<String>,
    /// The ruin's chunk ids.
    ruin: Vec<usize>,
    /// The plinth's box in the cover's frame: its turn about Y, width, depth and height
    /// (m), on the ground at the cover's centre. The fallen pieces land on it. A
    /// tower's is its footings' spread, which it tips over the edge of.
    plinth: [f64; 4],
    tower: bool,
    /// A tower's parts as shells meet them while it stands, in the build frame (m):
    /// each box's centre, half size and turn (a quaternion, x y z w); a hull's bounds.
    hits: Vec<[f64; 10]>,
}

/// The part a unit (a part, or a landing piece broken from a sheet) stands for.
fn sheet_of(layout: &Structure, unit: usize) -> usize {
    if unit < layout.parts.len() {
        return unit;
    }
    layout
        .breakups
        .iter()
        .find(|breakup| breakup.pieces.iter().any(|&piece| piece as usize == unit))
        .and_then(|breakup| breakup.needs.iter().next())
        .unwrap_or(unit)
}

/// Whether part `index` is the wall's bottom course: standing on the plinth no higher
/// than the stub top, it stays when the house falls.
fn is_stub(layout: &Structure, index: usize) -> bool {
    let part = &layout.parts[index];
    !part.footing && part.grounded && part.max.y <= STUB_TOP
}

/// The bodies a destroyed cottage comes down as (fine) and the coarse landing's, then
/// the stubs' runs (each wall's whole bottom course when `coarse_stubs`).
fn landings(layout: &Structure, coarse_stubs: bool) -> (Vec<PartSet>, Vec<PartSet>, Vec<PartSet>) {
    let stubs = PartSet::from_indices((0..layout.parts.len()).filter(|&i| is_stub(layout, i)));
    let falling = PartSet::from_indices(
        (0..layout.parts.len()).filter(|&i| !layout.parts[i].footing && !stubs.contains(i)),
    );
    let (mut fine, mut coarse) = (Vec::new(), Vec::new());
    for fall in layout.falls(&PartSet::EMPTY, &falling, DVec3::ZERO) {
        let parts = PartSet::from_indices(fall.parts.iter().filter(|&i| !stubs.contains(i)));
        if parts.is_empty() {
            continue;
        }
        fine.extend(layout.landing(&parts, false));
        coarse.extend(layout.landing(&parts, true));
    }
    let stub_runs = if stubs.is_empty() {
        Vec::new()
    } else {
        layout.landing(&stubs, coarse_stubs)
    };
    (fine, coarse, stub_runs)
}

/// `node` baked in the cover's frame, its chunks stored in `group`: their ids.
fn store(baker: &mut Baker, group: &mut encode::Group, node: &Node) -> Vec<usize> {
    let mut mesh = Baked::default();
    baker.bake_into(node, DMat4::IDENTITY, &mut mesh, &|_| false);
    mesh.chunks(MAX_TRIANGLES)
        .iter()
        .filter(|chunk| chunk.triangle_count() > 0)
        .map(|chunk| group.chunk(chunk))
        .collect()
}

/// One body of a house's collapse.
struct Body {
    parts: PartSet,
    chunks: Vec<usize>,
    /// Its lowest part or landing piece index (the original staggers a fallen piece's
    /// life by it, structure_physics.rs `add_debris`).
    first: usize,
    upright: bool,
    brick: bool,
    glass: bool,
    stub: bool,
    /// Of the roof the levelled cottage loses (its sheets, ridge or chimney, or nothing
    /// but gable and attic floor): it falls when the house is levelled, while walls
    /// still held up stand on as the ruin (house_structure.rs `LEVELLED`).
    roof: bool,
    /// Holds a roof sheet: of a slope, which the port lets fall whole (where `roof` also
    /// marks bodies of gable or attic floor alone).
    sheet: bool,
    /// The coarse landing's body it lands whole with when the debris budget is short.
    coarse: usize,
}

/// A map with more houses than this comes apart in the original's coarse landing
/// (each element's group whole, the debris budget's fallback): the Neighborhood's forty
/// cottages in the fine one would be thousands of meshes, past what the place's scripts
/// and an upload hold.
const FINE_HOUSES: usize = 20;

/// Splits the house cover `def` into its bodies, their meshes stored in `group`; a map
/// of `houses` houses past [`FINE_HOUSES`] in the coarse landing.
pub fn split_house(
    baker: &mut Baker,
    def: &CoverDef,
    group: &mut encode::Group,
    houses: usize,
) -> HouseSplit {
    let design = HouseDesign::for_cover(def.x, def.z, def.w, def.d, def.h, def.house_plan);
    let layout = shared_house_structure(&design);
    let debris = HouseDebris::new(layout.clone(), def.x, def.z);
    let few = houses <= FINE_HOUSES;
    let (fine, coarse, stubs) = landings(&layout, !few);
    let fine = if few { fine } else { coarse.clone() };
    let coarse_of = |unit: usize| {
        let sheet = sheet_of(&layout, unit);
        coarse
            .iter()
            .position(|body| body.contains(unit) || body.contains(sheet))
            .map_or(0, |at| at + 1)
    };
    let mut bodies: Vec<Body> = Vec::new();
    for (parts, stub) in fine
        .iter()
        .map(|parts| (parts, false))
        .chain(stubs.iter().map(|parts| (parts, true)))
    {
        let chunks = store(baker, group, &debris.body(parts));
        if chunks.is_empty() {
            continue;
        }
        let first = parts.iter().next().unwrap_or(0);
        let all = |breaking: Breaking| {
            parts
                .iter()
                .all(|unit| layout.part(unit).material.breaking == breaking)
        };
        let kind = |unit: usize| match &layout.part(unit).role {
            Role::House(role) => Some(role.kind),
            _ => None,
        };
        let roof = parts.iter().any(|unit| {
            matches!(
                kind(unit),
                Some(PartKind::Sheet | PartKind::Ridge | PartKind::Chimney)
            )
        }) || parts
            .iter()
            .all(|unit| matches!(kind(unit), Some(PartKind::Gable | PartKind::Floor)));
        let sheet = parts
            .iter()
            .any(|unit| matches!(kind(unit), Some(PartKind::Sheet)));
        bodies.push(Body {
            parts: *parts,
            roof,
            sheet,
            chunks,
            first,
            upright: parts.iter().all(|unit| layout.part(unit).upright),
            brick: all(Breaking::Bricks),
            glass: all(Breaking::Glass),
            stub,
            coarse: if stub { 0 } else { coarse_of(first) },
        });
    }
    // The ruin: everything but the footings gone leaves the plinth, yard and floor.
    let gone = PartSet::from_indices(
        (0..layout.parts.len()).filter(|&index| !layout.parts[index].footing),
    );
    let mut ruin = Node::default();
    structural_house(
        &mut ruin,
        def.x,
        def.z,
        def.w,
        def.d,
        def.h,
        def.house_plan,
        &gone,
    );
    let ruin = store(baker, group, &ruin);

    // Which body each part is in (1-based), and the best share each body takes from
    // each other body holding up its parts (0 the ground).
    let mut body_of: HashMap<usize, usize> = HashMap::new();
    for (b, body) in bodies.iter().enumerate() {
        for unit in body.parts.iter() {
            body_of.entry(sheet_of(&layout, unit)).or_insert(b + 1);
        }
    }
    let scale = design.scale();
    let entries = bodies
        .iter()
        .enumerate()
        .map(|(b, body)| {
            let mut held: Vec<(usize, f32)> = Vec::new();
            let mut hold = |by: usize, share: f32| match held.iter_mut().find(|(o, _)| *o == by) {
                Some((_, best)) => *best = best.max(share),
                None => held.push((by, share)),
            };
            for unit in body.parts.iter() {
                let part = sheet_of(&layout, unit);
                if part >= layout.parts.len() {
                    continue;
                }
                if layout.parts[part].grounded {
                    hold(0, 1.0);
                }
                for support in &layout.supports[part] {
                    let by = support.by as usize;
                    if layout.parts[by].footing {
                        hold(0, support.share);
                    } else if let Some(&other) = body_of.get(&by)
                        && other != b + 1
                    {
                        hold(other, support.share);
                    }
                }
            }
            held.sort_by_key(|(by, _)| *by);
            let mut entry = format!("{{ first = {}, coarse = {}", body.first, body.coarse);
            for (flag, name) in [
                (body.upright, "upright"),
                (body.brick, "brick"),
                (body.glass, "glass"),
                (body.stub, "stub"),
                (body.roof, "roof"),
                (body.sheet, "sheet"),
            ] {
                if flag {
                    write!(entry, ", {name} = true").unwrap();
                }
            }
            entry.push_str(", chunks = {");
            for id in &body.chunks {
                write!(entry, " {id},").unwrap();
            }
            entry.push_str(" }, held = {");
            for (by, share) in &held {
                write!(entry, " {by}, {:.3},", share).unwrap();
            }
            entry.push_str(" }");
            if body.stub {
                // The stub's box in the build frame (m, scaled), which stands on in the
                // ruin and blocks tanks and shells.
                let (low, high) = body.parts.iter().fold(
                    (DVec3::splat(f64::INFINITY), DVec3::splat(f64::NEG_INFINITY)),
                    |(low, high), unit| {
                        let part = layout.part(unit);
                        (low.min(part.min), high.max(part.max))
                    },
                );
                let (center, size) = ((low + high) / 2.0 * scale, (high - low) * scale);
                write!(
                    entry,
                    ", box = {{ {:.4}, {:.4}, {:.4}, {:.4}, {:.4}, {:.4} }}",
                    center.x, center.y, center.z, size.x, size.y, size.z
                )
                .unwrap();
            }
            entry.push_str(" }");
            entry
        })
        .collect();
    HouseSplit {
        bodies: entries,
        ruin,
        plinth: [
            design.yaw(),
            design.w * scale,
            design.d * scale,
            design.roof().plinth * scale,
        ],
        tower: false,
        hits: Vec::new(),
    }
}

pub fn is_tower(def: &CoverDef) -> bool {
    def.kind == CoverKind::Tower
}

/// Splits the watchtower cover `def` into the bodies its landing breaks it into
/// (`Structure::landing` of every part but the footings: legs snapped where they strike,
/// the deck and roof broken up), drawn as the original draws them (`tower_debris`) in
/// the cover's frame, their meshes stored in `group`, and its footings as the ruin. The
/// port tips the whole frame over as one and lets it come apart as it lands.
pub fn split_tower(baker: &mut Baker, def: &CoverDef, group: &mut encode::Group) -> HouseSplit {
    let layout = tower_structure();
    let standing = PartSet::from_indices(
        (0..layout.parts.len()).filter(|&index| !layout.parts[index].footing),
    );
    let mut bodies = Vec::new();
    for parts in layout.landing(&standing, false) {
        let chunks = store(baker, group, &tower_debris(def.color, &parts));
        if chunks.is_empty() {
            continue;
        }
        let mut entry = format!(
            "{{ first = {}, chunks = {{",
            parts.iter().next().unwrap_or(0)
        );
        for id in &chunks {
            write!(entry, " {id},").unwrap();
        }
        entry.push_str(" } }");
        bodies.push(entry);
    }
    let mut shape = crate::meshes::shape(def);
    shape.broken = standing;
    let mut ruin = cover_model(&shape, TreeDetail::Full);
    ruin.position = DVec3::ZERO;
    ruin.rotation = glam::DQuat::IDENTITY;
    let ruin = store(baker, group, &ruin);
    // The footings' spread: the frame tips over the edge of the footing on the side it
    // falls to.
    let (low, high) = (0..layout.parts.len())
        .filter(|&index| layout.parts[index].footing)
        .fold(
            (DVec3::splat(f64::INFINITY), DVec3::splat(f64::NEG_INFINITY)),
            |(low, high), index| {
                (
                    low.min(layout.parts[index].min),
                    high.max(layout.parts[index].max),
                )
            },
        );
    HouseSplit {
        bodies,
        ruin,
        plinth: [layout.yaw, high.x - low.x, high.z - low.z, high.y.max(0.0)],
        tower: true,
        hits: standing
            .iter()
            .flat_map(|index| layout.parts[index].shapes.iter())
            .map(|shape| match shape {
                PartShape::Box {
                    center,
                    half,
                    rotation,
                } => [
                    center.x, center.y, center.z, half.x, half.y, half.z, rotation.x, rotation.y,
                    rotation.z, rotation.w,
                ],
                PartShape::Hull(points) => {
                    let (low, high) = points.iter().fold(
                        (DVec3::splat(f64::INFINITY), DVec3::splat(f64::NEG_INFINITY)),
                        |(low, high), p| (low.min(*p), high.max(*p)),
                    );
                    let (center, half) = ((low + high) / 2.0, (high - low) / 2.0);
                    [
                        center.x, center.y, center.z, half.x, half.y, half.z, 0.0, 0.0, 0.0, 1.0,
                    ]
                }
            })
            .collect(),
    }
}

/// What the port's tree fall (`TreeFall`) needs of cover tree `def`, as a Luau
/// field: the original's foliage it sheds leaves from (`tree_foliage`: conifer, colour,
/// the crown's bottom, top and radius) and its stump's height, where it snaps, and
/// radius, which tanks meet once it is felled (`tree_proportions`), in metres.
pub fn tree_entry(def: &CoverDef) -> String {
    let own = tree_proportions(def.x, def.z, def.w, def.d, def.h);
    let foliage = tree_foliage(&TreeShape {
        x: def.x,
        z: def.z,
        w: def.w,
        d: def.d,
        h: def.h,
    });
    format!(
        "tree = {{ conifer = {}, foliage = 0x{:06x}, bottom = {:.3}, top = {:.3}, radius = {:.3}, \
         stump = {:.3}, stumpRadius = {:.3} }}",
        foliage.conifer,
        foliage.color,
        foliage.bottom,
        foliage.top,
        foliage.radius,
        own.stump_height,
        own.stump_radius
    )
}

/// Writes `Ruins_<map>.luau`: by cover index, each split house's and tower's bodies
/// and each tree's `tree_entry`.
pub fn write(dir: &Path, map: &str, houses: &[(usize, HouseSplit)], trees: &[(usize, String)]) {
    let path = dir.join(format!("Ruins_{map}.luau"));
    if houses.is_empty() && trees.is_empty() {
        let _ = std::fs::remove_file(&path);
        return;
    }
    let mut out = format!(
        "--!strict\n\
         -- GENERATED by roblox/tools/export-levels (ruins.rs): do not edit.\n\
         -- {map}'s houses and watchtowers as they come apart, by cover index. A tower's\n\
         -- bodies are its landing's (it tips over whole, then comes apart), its `ruin` its\n\
         -- footings and its `plinth` their spread. A house's each body is the original's\n\
         -- landing of a cottage's falls or a run of its walls' bottom course (`stub`), drawn\n\
         -- by the chunks `chunks` of Meshes/Bodies_{map} (cover frame); `ruin` is what stays\n\
         -- in any case (plinth, steps, yard, floor). A body's `first` is its lowest part\n\
         -- (its lifetime's stagger), `coarse` the coarse landing's body it lands whole with\n\
         -- when the debris budget is short; `upright` bodies tip out over their foot,\n\
         -- `glass` shatters rather than falls; `held` lists (body, share) pairs, the best\n\
         -- share of support each body holding it up passes on (0 the ground); a stub's\n\
         -- `box` is its centre and size in the build frame (m), turned by `plinth.turn`.\n\
         -- `plinth` is the plinth's box in the cover's frame (turn about Y, then width,\n\
         -- depth and height in metres, standing on the ground at its centre), which the\n\
         -- fallen pieces land on. A tree's `tree` is what its fall needs (ruins.rs\n\
         -- `tree_entry`).\n\n\
         return {{\n"
    );
    for (index, house) in houses {
        writeln!(out, "\t[{}] = {{", index + 1).unwrap();
        if house.tower {
            out.push_str("\t\ttower = true,\n\t\thits = {\n");
            for hit in &house.hits {
                out.push_str("\t\t\t{");
                for value in hit {
                    write!(out, " {value:.4},").unwrap();
                }
                out.push_str(" },\n");
            }
            out.push_str("\t\t},\n");
        }
        out.push_str("\t\tbodies = {\n");
        for body in &house.bodies {
            writeln!(out, "\t\t\t{body},").unwrap();
        }
        out.push_str("\t\t},\n\t\truin = {");
        for id in &house.ruin {
            write!(out, " {id},").unwrap();
        }
        let [yaw, w, d, h] = house.plinth;
        writeln!(
            out,
            " }},\n\t\tplinth = {{ turn = {yaw:.6}, w = {w:.4}, d = {d:.4}, h = {h:.4} }},\n\t}},"
        )
        .unwrap();
    }
    for (index, tree) in trees {
        writeln!(out, "\t[{}] = {{ {tree} }},", index + 1).unwrap();
    }
    out.push_str("}\n");
    std::fs::write(path, out).unwrap();
}
