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
//! `Bodies_<map>`), how it falls, its stub's box and its original members.
//! Each Frame module holds a single cottage's supports, braces and balance.

use std::fmt::Write;
use std::path::Path;

use glam::{DMat4, DVec3};
use sloppy_core::models::{
    HouseDebris, TreeDetail, TreeShape, cover_model, structural_house, structure_debris,
    tower_debris, tree_foliage,
};
use sloppy_core::scene::Node;
use sloppy_core::sim::arena::CoverDef;
use sloppy_core::sim::entry_structure::{EntryPartKind, standing_entry_structure};
use sloppy_core::sim::house_layout::HouseDesign;
use sloppy_core::sim::house_structure::PartKind;
use sloppy_core::sim::house_structure::shared_house_structure;
use sloppy_core::sim::senda_entries;
use sloppy_core::sim::structure::{Breaking, PartSet, PartShape, Role, Structure};
use sloppy_core::sim::tower_structure::tower_structure;
use sloppy_core::sim::tree_proportions::tree_proportions;
use sloppy_core::sim::tree_structure::{TREE_BUTT, TREE_TRUNK, tree_structure};
use sloppy_core::sim::types::CoverKind;

use crate::bake::{Baked, Baker};
use crate::encode::{self, MAX_TRIANGLES};

/// The top (m, build frame) of a wall's bottom course: a tipping strip of wall breaks
/// off over it, leaving the stub (house_structure.rs `STUB_TOP`).
const STUB_TOP: f64 = 1.5;

/// How thick (m) the slab is that fallen pieces of an entry land on.
const ENTRY_SLAB: f64 = 0.05;
/// The highest (m, as it stands) an entry's sill reaches: its piers reach the window's head.
const ENTRY_SILL: f64 = 0.9;

pub fn is_house(def: &CoverDef) -> bool {
    def.kind == CoverKind::House
}

/// The office and entry before a Neighborhood home, which comes apart as houses do.
pub fn is_entry(def: &CoverDef) -> bool {
    def.kind == CoverKind::Concrete && senda_entries::is_entry(def.color)
}

/// The index in `covers` of the house entry `def` stands before: the nearest of its plan.
pub fn home_of(covers: &[CoverDef], def: &CoverDef) -> usize {
    let gap = |house: &CoverDef| (house.x - def.x).hypot(house.z - def.z);
    (0..covers.len())
        .filter(|&i| is_house(&covers[i]) && covers[i].house_plan == def.house_plan)
        .min_by(|&a, &b| gap(&covers[a]).total_cmp(&gap(&covers[b])))
        .expect("an entry stands before a house")
}

/// A shared MeshPart can't tint or fade just one of its joints.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum HouseDraw {
    Fixed,
    BreakUp,
    Individual,
}

/// One appearance of a body mesh in a house. Body zero is the permanent base.
pub struct HouseChunk {
    pub body: usize,
    pub source: usize,
    pub draw: HouseDraw,
}

/// What a split house adds to the port's data.
pub struct HouseSplit {
    pub chunks: Vec<HouseChunk>,
    frame: Option<String>,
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
/// than the stub top, it stays when the house falls. An entry's is the sill under its
/// window.
fn is_stub(layout: &Structure, index: usize) -> bool {
    let part = &layout.parts[index];
    if let Role::Entry(role) = &part.role {
        return role.kind == EntryPartKind::Wall && part.grounded && part.max.y <= ENTRY_SILL;
    }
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
        .map(|chunk| group.chunk(chunk, crate::simplify::debris))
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
    floor: bool,
    /// The coarse landing's body it lands whole with when the debris budget is short.
    coarse: usize,
}

impl Body {
    // HouseCollapse.release shatters fixed sections in place. Only untinted
    // sheets and floors break up instead of fading when FallenPieces clears them.
    fn draw(&self) -> HouseDraw {
        if self.stub || self.brick || self.glass {
            HouseDraw::Fixed
        } else if self.roof && (self.sheet || self.floor) {
            HouseDraw::BreakUp
        } else {
            HouseDraw::Individual
        }
    }
}

#[test]
fn hybrid_keeps_dusted_walls_and_fading_gables_individual() {
    let mut body = Body {
        parts: PartSet::EMPTY,
        chunks: vec![],
        first: 0,
        upright: true,
        brick: false,
        glass: false,
        stub: false,
        roof: false,
        sheet: false,
        floor: false,
        coarse: 1,
    };
    assert_eq!(body.draw(), HouseDraw::Individual);
    body.roof = true;
    assert_eq!(body.draw(), HouseDraw::Individual);
    body.sheet = true;
    assert_eq!(body.draw(), HouseDraw::BreakUp);
    body.sheet = false;
    body.floor = true;
    assert_eq!(body.draw(), HouseDraw::BreakUp);
    body.brick = true;
    assert_eq!(body.draw(), HouseDraw::Fixed);
}

/// A landing groups many structural parts into one drawable. Keep the standing
/// graph separately so a single nail cannot support a whole floor. Indices here
/// are one-based like the Luau arrays, including joints and alternative braces.
fn frame(layout: &Structure) -> String {
    use sloppy_core::sim::structure::{FALL_BELOW, FIRM, end_rank};
    let tipping = layout.tipping.expect("a house's balance rule");
    let indices = |list: &[u16]| {
        let mut text = String::from("{");
        for &index in list {
            write!(text, "{},", index + 1).unwrap();
        }
        text.push('}');
        text
    };
    let mut out = format!(
        "--!strict\n-- Generated by ruins.rs from house_structure.rs. Each support lists\n\
         -- its part, share, end (1 either, 2 or 3 a particular end) and seat.\n\
         return {{ firm = {FIRM}, fallBelow = {FALL_BELOW}, rise = {}, margin = {}, landingSpeed = {}, members = {{\n",
        tipping.rise, tipping.margin, layout.debris.landing_speed
    );
    for (i, part) in layout.parts.iter().enumerate() {
        let c = part.mass_center;
        write!(
            out,
            "\t{{ mass={:.6}, center=Vector3.new({:.5},{:.5},{:.5}), seat={}, joints={}, holds={{",
            part.mass,
            c.x,
            c.y,
            c.z,
            part.seat_needed,
            indices(&layout.joints[i])
        )
        .unwrap();
        for hold in &layout.supports[i] {
            write!(
                out,
                "{},{},{},{},",
                hold.by + 1,
                hold.share,
                end_rank(hold.end) + 1,
                hold.seat
            )
            .unwrap();
        }
        out.push('}');
        for (condition, name) in [
            (part.grounded, "ground"),
            (part.footing, "footing"),
            (part.anchor, "anchor"),
            (part.upright, "upright"),
            (is_stub(layout, i), "stub"),
        ] {
            if condition {
                write!(out, ", {name}=true").unwrap();
            }
        }
        if let Some(beam) = part.beam {
            write!(out, ", beam={beam}").unwrap();
        }
        if !part.contacts.is_empty() {
            out.push_str(", contacts={");
            for p in &part.contacts {
                write!(out, "Vector2.new({:.5},{:.5}),", p.x, p.y).unwrap();
            }
            out.push('}');
        }
        if !part.braces.is_empty() {
            out.push_str(", braces={");
            for brace in &part.braces {
                write!(
                    out,
                    "{{any={}, all={}, via={{",
                    indices(&brace.any),
                    indices(&brace.all)
                )
                .unwrap();
                for (via, others) in &brace.via {
                    write!(out, "{{{}, {}}},", via + 1, indices(others)).unwrap();
                }
                out.push_str("}},");
            }
            out.push('}');
        }
        out.push_str(" },\n");
    }
    out.push_str("} }\n");
    out
}

/// A map with more houses than this comes apart in the original's coarse landing
/// (each element's group whole, the debris budget's fallback): the Neighborhood's forty
/// cottages in the fine one would be thousands of meshes, past what the place's scripts
/// and an upload hold.
const FINE_HOUSES: usize = 20;

/// Splits the house cover `def` into its bodies, their meshes stored in `group`; a map
/// of `houses` houses past [`FINE_HOUSES`] in the coarse landing. The yard that stays of
/// one `on_relief` lies on the ground round its level pad, as the standing house's does.
pub fn split_house(
    baker: &mut Baker,
    def: &CoverDef,
    on_relief: bool,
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
        if let [id] = chunks.as_slice() {
            group.single_bodies.insert(*id);
        }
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
            floor: parts.iter().all(|unit| kind(unit) == Some(PartKind::Floor)),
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
    if on_relief {
        let shape = crate::meshes::shape(def);
        let standing = cover_model(&shape, TreeDetail::Full);
        let mut placed = Node {
            position: standing.position,
            rotation: standing.rotation,
            children: vec![ruin],
            ..Node::default()
        };
        sloppy_core::models::stand_cover(&mut placed, &shape);
        ruin = placed.children.remove(0);
    }
    let ruin = store(baker, group, &ruin);

    let scale = design.scale();
    let entries = bodies
        .iter()
        .map(|body| {
            let mut entry = format!("{{ first = {}, coarse = {}", body.first, body.coarse);
            for (flag, name) in [
                (body.upright, "upright"),
                (body.brick, "brick"),
                (body.glass, "glass"),
                (body.stub, "stub"),
                (body.roof, "roof"),
                (body.sheet, "sheet"),
                (body.floor, "floor"),
            ] {
                if flag {
                    write!(entry, ", {name} = true").unwrap();
                }
            }
            entry.push_str(", chunks = {");
            for id in &body.chunks {
                write!(entry, "{id},").unwrap();
            }
            entry.push_str("}, members = {");
            let members =
                PartSet::from_indices(body.parts.iter().map(|unit| sheet_of(&layout, unit)));
            for member in members.iter() {
                assert!(member < layout.parts.len());
                write!(entry, "{},", member + 1).unwrap();
            }
            entry.push('}');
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
        chunks: bodies
            .iter()
            .enumerate()
            .flat_map(|(index, body)| {
                body.chunks.iter().map(move |&source| HouseChunk {
                    body: index + 1,
                    source,
                    draw: body.draw(),
                })
            })
            .chain(ruin.iter().map(|&source| HouseChunk {
                body: 0,
                source,
                draw: HouseDraw::Fixed,
            }))
            .collect(),
        frame: Some(frame(&layout)),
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

/// The bodies of an entry: its street wall piece by piece (piers, sill, window, header),
/// each side wall and the porch beside it whole, and its roof two sheets at a time. Finer,
/// the Neighborhood's entries added a third to its houses' meshes. A porch without a room
/// comes apart post by post.
fn entry_bodies(layout: &Structure) -> Vec<Vec<usize>> {
    let glass = |index: usize| layout.parts[index].material.breaking == Breaking::Glass;
    let room = (0..layout.parts.len()).any(glass);
    let mut bodies: Vec<(u16, Vec<usize>)> = Vec::new();
    for (index, part) in layout.parts.iter().enumerate() {
        let Role::Entry(role) = &part.role else {
            unreachable!("an entry's part")
        };
        let most = match role.kind {
            EntryPartKind::Ledger | EntryPartKind::Floor => continue,
            EntryPartKind::Sheet => 2,
            _ if !room => 1,
            _ if (0..layout.parts.len())
                .any(|other| glass(other) && layout.parts[other].element == part.element) =>
            {
                1
            }
            _ => usize::MAX,
        };
        match bodies.last_mut() {
            Some((element, parts)) if *element == part.element && parts.len() < most => {
                parts.push(index);
            }
            _ => bodies.push((part.element, vec![index])),
        }
    }
    bodies.into_iter().map(|(_, parts)| parts).collect()
}

/// Splits the entry cover `def` into its bodies (`entry_bodies`), each wall's (`coarse`)
/// falling together. Its slab stays, its foot in the ground of a map `on_relief`.
pub fn split_entry(
    baker: &mut Baker,
    def: &CoverDef,
    on_relief: bool,
    group: &mut encode::Group,
) -> HouseSplit {
    let plan = def.house_plan.expect("an entry's house plan");
    let layout =
        standing_entry_structure(plan, DVec3::new(def.w, def.h, def.d)).expect("a framed entry");
    let shape = crate::meshes::shape(def);
    let mut elements: Vec<u16> = Vec::new();
    let mut bodies: Vec<String> = Vec::new();
    let mut chunks = Vec::new();
    let mut gone = PartSet::EMPTY;
    for parts in entry_bodies(&layout) {
        let first = parts[0];
        let set = PartSet::from_indices(parts.iter().copied());
        gone = gone.union(&set);
        let part = &layout.parts[first];
        let mut node = structure_debris(&shape, &set);
        // Drawn in the cover's frame, which the port turns.
        for child in &mut node.children {
            child.rotation = glam::DQuat::IDENTITY;
        }
        let ids = store(baker, group, &node);
        if let [id] = ids.as_slice() {
            group.single_bodies.insert(*id);
        }
        if ids.is_empty() {
            continue;
        }
        let stub = is_stub(&layout, first);
        let sheet = matches!(&part.role, Role::Entry(role) if role.kind == EntryPartKind::Sheet);
        let glass = part.material.breaking == Breaking::Glass;
        if !elements.contains(&part.element) {
            elements.push(part.element);
        }
        let element = elements.iter().position(|&element| element == part.element);
        let coarse = if stub { 0 } else { element.unwrap() + 1 };
        let mut entry = format!("{{ first = {first}, coarse = {coarse}");
        for (flag, name) in [
            (part.upright, "upright"),
            (glass, "glass"),
            (stub, "stub"),
            (sheet, "roof"),
            (sheet, "sheet"),
        ] {
            if flag {
                write!(entry, ", {name} = true").unwrap();
            }
        }
        entry.push_str(", chunks = {");
        for id in &ids {
            write!(entry, "{id},").unwrap();
        }
        entry.push_str("}, members = {");
        for index in &parts {
            write!(entry, "{},", index + 1).unwrap();
        }
        entry.push('}');
        if stub {
            let (center, size) = ((part.min + part.max) / 2.0, part.max - part.min);
            write!(
                entry,
                ", box = {{ {:.4}, {:.4}, {:.4}, {:.4}, {:.4}, {:.4} }}",
                center.x, center.y, center.z, size.x, size.y, size.z
            )
            .unwrap();
        }
        entry.push_str(" }");
        bodies.push(entry);
        let draw = if stub || glass {
            HouseDraw::Fixed
        } else if sheet {
            HouseDraw::BreakUp
        } else {
            HouseDraw::Individual
        };
        chunks.extend(ids.iter().map(|&source| HouseChunk {
            body: bodies.len(),
            source,
            draw,
        }));
    }
    let mut left = shape;
    left.broken = gone;
    let mut ruin = cover_model(&left, TreeDetail::Full);
    if on_relief {
        sloppy_core::models::stand_cover(&mut ruin, &left);
    }
    ruin.position = DVec3::ZERO;
    ruin.rotation = glam::DQuat::IDENTITY;
    let ruin = store(baker, group, &ruin);
    chunks.extend(ruin.iter().map(|&source| HouseChunk {
        body: 0,
        source,
        draw: HouseDraw::Fixed,
    }));
    HouseSplit {
        chunks,
        frame: Some(frame(&layout)),
        bodies,
        ruin,
        plinth: [0.0, def.w, def.d, ENTRY_SLAB],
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
        chunks: Vec::new(),
        frame: None,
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
    // Each placed tree has its own balance, even where the port shares a crown mesh.
    // Ask the simulation which way its trunk tips when the butt breaks.
    let layout = tree_structure(def.x, def.z, def.w, def.d, def.h);
    let down = layout.giving_way(&PartSet::from_indices([TREE_BUTT]), DVec3::ZERO);
    let (_, (_, way)) = down
        .tips
        .iter()
        .find(|(parts, _)| parts.contains(TREE_TRUNK))
        .expect("cut tree tips on its stump");
    let foliage = tree_foliage(&TreeShape {
        x: def.x,
        z: def.z,
        w: def.w,
        d: def.d,
        h: def.h,
    });
    format!(
        "tree = {{ conifer = {}, foliage = 0x{:06x}, bottom = {:.3}, top = {:.3}, radius = {:.3}, \
         stump = {:.3}, stumpRadius = {:.3}, trunkRadius = {:.3}, height = {:.3}, \
         tipX = {:.6}, tipZ = {:.6} }}",
        foliage.conifer,
        foliage.color,
        foliage.bottom,
        foliage.top,
        foliage.radius,
        own.stump_height,
        own.stump_radius,
        own.radius,
        own.height,
        way.x,
        way.y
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
    // Lists are written without spaces: Studio's sync sets a script's Source, which takes
    // at most 199,999 characters.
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
         -- `glass` shatters, `members` indexes the matching Frame module. A stub's\n\
         -- `box` is its centre and size in the build frame (m), turned by `plinth.turn`.\n\
         -- `plinth` is the plinth's box in the cover's frame (turn about Y, then width,\n\
         -- depth and height in metres, standing on the ground at its centre), which the\n\
         -- fallen pieces land on. A tree's `tree` is what its fall needs (ruins.rs\n\
         -- `tree_entry`).\n\n\
         return {{\n"
    );
    for (index, house) in houses {
        if let Some(frame) = &house.frame {
            let path = dir.join(format!("Frame_{map}_{}.luau", index + 1));
            std::fs::write(path, frame).unwrap();
        }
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
    assert!(
        out.len() < encode::MAX_SCRIPT,
        "Ruins_{map} is too long a script"
    );
    std::fs::write(path, out).unwrap();
}
