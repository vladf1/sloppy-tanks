//! A structural cottage's model: the cottage's own walls, roof and chimney cut into
//! its parts ([`Structure`]), drawn from the parts that stand (or, for a fallen
//! body, from the parts that fell together). Each part is its cells of the model
//! clipped from the part of the cottage they lie in; where a neighbour is gone the
//! cut edge is torn timber bristling with splinters (a wall's siding, sheathing and
//! lining, a roof's covering and deck), never a clean cut. The attic floor and the
//! partition, which the cottage's model does not draw, are plain lined boards.
//!
//! A cottage whose parts all stand is drawn uncut. Everything is batched, one draw per
//! material.
//!
//! A house standing larger than its design (Senda's: [`HouseDesign::scale`]) is built
//! to its design, from its design's layout and at its place in design metres (its paint
//! follows from where it stands), and drawn scaled about its ground centre, as its
//! structure stands scaled
//! ([`standing_house_structure`](crate::sim::house_structure::standing_house_structure)):
//! its fallen bodies' models match their colliders. The scale goes on the turned node
//! under the model's root, which keeps the root's own placement.

use std::sync::Arc;

use glam::{DMat4, DVec2, DVec3};

use super::batching::batch;
use super::building_kit::Surface;
use super::house_collapse::{ShardClip, WallTear, clip_mesh, clip_meshes, roof_breaks, wall_breaks};
use super::house_model::{footing, standing_house, CottagePiece, CottagePieces, cottage_scale, cottage_shingles, paint_cottage, paint_cottage_whole};
use super::tank_kit::Kit;
use crate::scene::Node;
use crate::sim::house_fracture::{EdgeKind, ShardRegion, Side};
use crate::sim::house_layout::{HouseDesign, HousePlan, WALL_DEPTH, WallFinish, design_place};
use crate::sim::house_structure::{
    PartCell, PartKind, part_outline, part_plane, shared_house_structure,
};
use crate::sim::math::Random;
use crate::sim::structure::{PartSet, Structure};

/// Cells reach this far or further past their part to its outer edges.
const OUTER: f64 = 25.0;
/// Two cell edges this close lie on one line.
const ON_LINE: f64 = 1e-6;
/// An attic floor's boards over its plastered ceiling (m), and the ground floor's.
const FLOOR_BOARDS: f64 = 0.04;
/// Floorboards' width (m), and their seams' width and how proud of them they are
/// drawn, as are a partition's studs of its plaster.
const BOARD_WIDTH: f64 = 0.16;
const SEAM_WIDTH: f64 = 0.012;
const SEAM_PROUD: f64 = 0.003;
/// A partition's studs: their spacing and width (m).
const STUD_SPACING: f64 = 0.45;
const STUD_WIDTH: f64 = 0.045;
/// How far (m) the footing stands proud of the wall's face.
const PLINTH_LIP: f64 = 0.05;
/// A part's side this close (m) to the cottage's outline is on its face.
const ON_FACE: f64 = 0.01;

/// The standing cottage for a cottage cover box, drawn from its parts not in
/// `broken`, with its plinth and yard (the layout is the design's: see the module's
/// notes).
#[allow(clippy::too_many_arguments)]
pub fn structural_house(
    group: &mut Node,
    x: f64,
    z: f64,
    w: f64,
    d: f64,
    h: f64,
    plan: Option<HousePlan>,
    broken: &PartSet,
) {
    let layout = shared_house_structure(&HouseDesign::for_cover(x, z, w, d, h, plan));
    let mut build = HouseBuild::new(layout, x, z, broken);
    while !build.step() {}
    group.children.push(build.finish_cottage());
}

/// A cottage's model built a step at a time, so a page can spread a damaged cottage's
/// rebuild over frames: its pieces first, then one wall or roof slope a step, then its
/// rooms, plinth and yard.
pub struct HouseBuild {
    x: f64,
    z: f64,
    /// Where it stands in its design's metres, and how many times its design it stands.
    at: (f64, f64),
    scale: f64,
    layout: Arc<Structure>,
    standing: PartSet,
    /// Whether a gap shows its rooms.
    open: bool,
    /// The cottage's pieces from its first step on: its own, or ones it shares
    /// ([`HouseBuild::use_pieces`]).
    pieces: Option<Arc<HouseDebris>>,
    next: usize,
    group: Node,
}

impl HouseBuild {
    /// The build of the cottage at `(x, z)` laid out as `layout` (its design's
    /// [`shared_house_structure`], which the caller keeps for the cottage rather than laying
    /// it out again for every rebuild), with its parts in `broken` gone.
    pub fn new(layout: Arc<Structure>, x: f64, z: f64, broken: &PartSet) -> Self {
        let standing = PartSet::from_indices(
            (0..layout.parts.len()).filter(|&index| !broken.contains(index)),
        );
        let scale = layout.design().expect("a cottage").scale();
        Self {
            x,
            z,
            at: (design_place(x, scale), design_place(z, scale)),
            scale,
            layout,
            standing,
            // A whole cottage shows nothing of its rooms: they are drawn once a gap
            // opens.
            open: !broken.is_empty(),
            pieces: None,
            next: 0,
            group: Node::group(""),
        }
    }

    /// The cottage's layout the build draws.
    pub fn layout(&self) -> &Arc<Structure> {
        &self.layout
    }

    /// Whether the build's next step is the one that builds its pieces, which
    /// [`HouseBuild::use_pieces`] can take instead.
    pub fn needs_pieces(&self) -> bool {
        self.open && self.pieces.is_none()
    }

    /// The step that builds the pieces ([`HouseBuild::needs_pieces`]), taking the
    /// cottage's pieces built already for its looks or bodies
    /// ([`HouseDebris::with_ground`] of the build's layout).
    pub fn use_pieces(&mut self, pieces: Arc<HouseDebris>) {
        debug_assert!(self.needs_pieces() && Arc::ptr_eq(&pieces.layout, &self.layout));
        self.pieces = Some(pieces);
    }

    /// One step of the build; true once it is done.
    pub fn step(&mut self) -> bool {
        if !self.open {
            // A whole cottage is the standing model, built in one step.
            if self.next == 0 {
                let design = self.layout.design().expect("a cottage");
                let (x, z) = self.at;
                self.group = super::imported_house::standing_imported(design, x, z)
                    .unwrap_or_else(|| standing_house(design, x, z));
                self.next = 1;
            }
            return true;
        }
        let Some(source) = &mut self.pieces else {
            self.pieces = Some(Arc::new(HouseDebris::with_ground(self.layout.clone(), self.x, self.z)));
            return false;
        };
        if self.next < source.pieces.parts.len() {
            let pieces = &source.pieces;
            piece_into(&mut self.group, &self.layout, pieces, &pieces.parts[self.next], &self.standing);
            // Each piece is drawn once: unless the pieces are shared, the model now holds
            // what it kept of its meshes.
            if let Some(own) = Arc::get_mut(source) {
                let piece = &mut own.pieces.parts[self.next];
                piece.meshes = Vec::new();
                piece.shingles = None;
                piece.nodes = Vec::new();
            }
            self.next += 1;
            return false;
        }
        true
    }

    /// The built cottage, turned into the world about its ground centre and as many
    /// times its design as it stands.
    fn finish_cottage(self) -> Node {
        let scale = DVec3::splat(self.scale);
        if !self.open {
            let mut group = self.group;
            group.scale = scale;
            return group;
        }
        let Self {
            layout,
            standing,
            pieces,
            mut group,
            ..
        } = self;
        let mut source = pieces.expect("built");
        let ground = match Arc::get_mut(&mut source) {
            Some(own) => std::mem::take(&mut own.pieces.ground),
            None => source.pieces.ground.clone(),
        };
        let pieces = &source.pieces;
        let design = layout.design().expect("a cottage");
        rooms_into(&mut group, &layout, pieces, &standing, true);
        // The ground floor laid on the ground inside the footing, which a gutted cottage
        // shows and a tank driving in rolls over: a village cottage's boards, a tract
        // house's concrete slab; and the footing under the parts still standing.
        let mut floor = Kit::new();
        floor.block(
            if design.garage.is_some() {
                Surface::Concrete
            } else {
                Surface::Sheathing
            },
            DVec3::new(design.w - 2.0 * WALL_DEPTH, FLOOR_BOARDS, design.d - 2.0 * WALL_DEPTH),
            DMat4::from_translation(DVec3::new(0.0, FLOOR_BOARDS / 2.0, 0.0)),
        );
        footings(&mut floor, &layout, &standing);
        paint_cottage(&mut group, floor.finish_scaled(cottage_scale(design)), design, &pieces.palette);
        flatten_into(&mut group, ground);
        // One draw per finish for the whole cottage, its plinth and yard with it.
        batch(&mut group);
        group.set_rotation_euler(0.0, design.yaw(), 0.0);
        group.scale = scale;
        group
    }

    /// The built cottage as its cover's model (`cover_model`): placed at its ground
    /// centre.
    pub fn finish(self) -> Node {
        let position = DVec3::new(self.x, 0.0, self.z);
        Node {
            position,
            children: vec![self.finish_cottage()],
            ..Node::default()
        }
    }
}

/// The fieldstone footing under each of `standing`'s parts on the ground (the outer walls'
/// lowest parts and the corner posts), from the ground to the plinth's top and a little
/// proud of the wall's face: one course of the plinth that goes with its part.
fn footings(kit: &mut Kit<Surface>, layout: &Structure, standing: &PartSet) {
    let design = layout.design().expect("a cottage");
    let half = DVec2::new(design.w / 2.0, design.d / 2.0);
    for index in standing.iter() {
        let part = &layout.parts[index];
        if !part.grounded || !(part.house().wall.is_some() || part.house().kind == PartKind::Post) {
            continue;
        }
        let (mut min, mut max) = (part.min, part.max);
        for (axis, plan) in [(0, 0), (2, 1)] {
            if max[axis] >= half[plan] - ON_FACE {
                max[axis] += PLINTH_LIP;
            }
            if min[axis] <= -half[plan] + ON_FACE {
                min[axis] -= PLINTH_LIP;
            }
        }
        let (min, max) = (min.with_y(0.0), max.with_y(design.roof().plinth));
        kit.block(footing(design), max - min, DMat4::from_translation((min + max) / 2.0));
    }
}

/// The parts `parts` of the cottage for a cover box, fallen together: drawn about the
/// cottage's ground centre, turned into the world as the cottage stood and as large. A
/// page drawing several of a cottage's bodies at once builds one [`HouseDebris`] for them
/// all.
#[allow(clippy::too_many_arguments)]
pub fn house_debris(
    x: f64,
    z: f64,
    w: f64,
    d: f64,
    h: f64,
    plan: Option<HousePlan>,
    parts: &PartSet,
) -> Node {
    let layout = shared_house_structure(&HouseDesign::for_cover(x, z, w, d, h, plan));
    HouseDebris::new(layout, x, z).body(parts)
}

/// What a cottage's fallen bodies, and with its plinth and yard its damaged looks
/// ([`HouseBuild`]), are cut from: its layout and its finished pieces. Building the
/// pieces is most of a body's cost and a millisecond of a look's, so a page shares one
/// between a collapse's looks and bodies; they are the source the models are cut and
/// batched from, never what the models draw.
pub struct HouseDebris {
    layout: Arc<Structure>,
    pieces: CottagePieces,
}

impl HouseDebris {
    /// The pieces of the cottage at `(x, z)` laid out as `layout` (its design's
    /// [`shared_house_structure`]).
    pub fn new(layout: Arc<Structure>, x: f64, z: f64) -> Self {
        Self::built(layout, x, z, false)
    }

    /// [`HouseDebris::new`] with the plinth and yard too, for [`HouseBuild::use_pieces`].
    pub fn with_ground(layout: Arc<Structure>, x: f64, z: f64) -> Self {
        Self::built(layout, x, z, true)
    }

    /// The pieces, finished at the cottage's place in its design's metres.
    fn built(layout: Arc<Structure>, x: f64, z: f64, ground: bool) -> Self {
        let design = layout.design().expect("a cottage");
        let scale = design.scale();
        let (x, z) = (design_place(x, scale), design_place(z, scale));
        let pieces = super::imported_house::house_pieces(design, x, z, ground);
        Self { layout, pieces }
    }

    /// The body of its parts `parts`, as [`house_debris`] draws it.
    pub fn body(&self, parts: &PartSet) -> Node {
        let layout = &*self.layout;
        let design = layout.design().expect("a cottage");
        let scale = design.scale();
        let mut node = parts_node(layout, &self.pieces, parts, true);
        batch(&mut node);
        // A small piece casts no shadow: a collapse brings down dozens, each a shadow draw
        // per finish, and only the big sections' shadows show from the battlefield.
        let (low, high) = parts.iter().fold(
            (DVec3::INFINITY, DVec3::NEG_INFINITY),
            |(low, high), index| (low.min(layout.part(index).min), high.max(layout.part(index).max)),
        );
        uncast_small(&mut node, (high - low).max_element() * scale);
        node.set_rotation_euler(0.0, design.yaw(), 0.0);
        node.scale = DVec3::splat(scale);
        let mut root = Node::group("house-debris");
        root.children.push(node);
        root
    }
}

/// Less of a pane than this (m) in the next part's cell is its frame's play, not a cut.
const PANE_SLIVER: f64 = 0.02;
/// How far a window's frame reaches past its glass, which runs in under it (m).
const PANE_FRAME: f64 = 0.02;
/// Loose pieces smaller than this (m) across cast no shadow.
const SHADOWLESS_UNDER: f64 = 1.8;

/// A fallen piece `across` (m) casts a shadow only when it is big enough for it to show.
pub(super) fn uncast_small(node: &mut Node, across: f64) {
    if across < SHADOWLESS_UNDER {
        uncast(node);
    }
}

fn uncast(node: &mut Node) {
    if let Some(drawable) = &mut node.drawable {
        drawable.cast_shadow = false;
    }
    for child in &mut node.children {
        uncast(child);
    }
}

/// The model of `draw`'s parts in the build frame, to batch.
fn parts_node(layout: &Structure, pieces: &CottagePieces, draw: &PartSet, inside: bool) -> Node {
    let mut group = Node::group("");
    for piece in &pieces.parts {
        piece_into(&mut group, layout, pieces, piece, draw);
    }
    rooms_into(&mut group, layout, pieces, draw, inside);
    group
}

/// `piece`'s cells of `draw`'s parts into `group`: the piece as built when all of them
/// are drawn, else cut to them with torn edges where their neighbours are gone.
fn piece_into(
    group: &mut Node,
    layout: &Structure,
    pieces: &CottagePieces,
    piece: &CottagePiece,
    draw: &PartSet,
) {
    let design = layout.design().expect("a cottage");
    let mut cells: Vec<(usize, PartCell)> = layout
        .parts
        .iter()
        .enumerate()
        .flat_map(|(index, part)| {
            part.house().cells
                .iter()
                .filter(|cell| cell.part == piece.part)
                .map(move |cell| (index, *cell))
        })
        .collect();
    let outline = part_outline(design, piece.part);
    if let Some(wall) = piece.part.wall_index() {
        let top = outline.iter().fold(0.0, |top: f64, q| top.max(q.y));
        keep_panes_whole(&mut cells, &pieces.panes[wall], top);
    }
    let mut drawn: Vec<(usize, PartCell)> = cells
        .iter()
        .copied()
        .filter(|(index, _)| draw.contains(*index))
        .collect();
    // The pieces a landing broke a part into, drawn as their own cells of it.
    let whole = drawn.len() == cells.len();
    let first = layout.parts.len();
    let before = drawn.len();
    drawn.extend(layout.pieces.iter().enumerate().flat_map(|(k, part)| {
        let index = first + k;
        let cells: Vec<(usize, PartCell)> = if draw.contains(index) {
            part.house()
                .cells
                .iter()
                .filter(|cell| cell.part == piece.part)
                .map(|cell| (index, *cell))
                .collect()
        } else {
            Vec::new()
        };
        cells
    }));
    if drawn.is_empty() {
        return;
    }
    if whole && drawn.len() == before {
        // All of it: the part as built, sharing its meshes.
        paint_cottage_whole(group, piece.meshes.clone(), design, &pieces.palette);
        if let Some(shingles) = &piece.shingles {
            group.children.push(cottage_shingles(shingles.clone(), &pieces.palette));
        }
        group.children.extend(piece.nodes.iter().cloned());
        return;
    }
    let plane = part_plane(design, piece.part);
    // The drawn cells cut out of the piece in one pass over its meshes, each
    // triangle projected once and clipped by the cells it reaches.
    let boxes: Vec<[DVec2; 2]> = drawn.iter().map(|(_, cell)| [cell.min, cell.max]).collect();
    let region = ShardRegion {
        cells: boxes.iter().map(|cell| cell_sides(cell, &boxes)).collect(),
    };
    let clip = ShardClip::new(&plane, &region);
    paint_cottage(
        group,
        clip_meshes(&piece.meshes, &clip),
        design,
        &pieces.palette,
    );
    if let Some(shingles) = &piece.shingles
        && let Some(mesh) = clip_mesh(shingles, &clip)
    {
        group.children.push(cottage_shingles(Arc::new(mesh), &pieces.palette));
    }
    group.children.extend(
        piece
            .nodes
            .iter()
            .filter(|node| region.contains(plane.project(node.position)))
            .cloned(),
    );
    // Torn timber along each cell's edges where its neighbours are gone, all of the
    // piece's in one kit. Board ends keep clear of a window or door still in the wall,
    // but tear on into one that went.
    let openings = pieces.openings.clone().map(|openings| {
        openings
            .into_iter()
            .filter(|o| {
                let middle = DVec2::new((o[0] + o[2]) / 2.0, (o[1] + o[3]) / 2.0);
                drawn.iter().any(|(_, cell)| {
                    middle.x > cell.min.x && middle.x < cell.max.x && middle.y > cell.min.y && middle.y < cell.max.y
                })
            })
            .collect::<Vec<_>>()
    });
    let mut torn = Kit::new();
    // Clapboards break off board by board; stucco and brick crack through.
    let tear = match design.style.walls {
        WallFinish::Clapboard => WallTear::Boards,
        WallFinish::Stucco | WallFinish::Brick => WallTear::Slab(Surface::Siding),
    };
    for (&(index, _), sides) in drawn.iter().zip(&region.cells) {
        let cell = ShardRegion {
            cells: vec![sides.clone()],
        };
        let mut rng = Random::new(f64::from(design.variant) * 7.0 + index as f64 * 13.0 + 3.0);
        if let Some(wall) = piece.part.wall_index() {
            wall_breaks(&mut torn, &plane, &outline, &cell, &openings[wall], tear, &mut rng);
        } else if piece.part.is_roof() {
            roof_breaks(&mut torn, &plane, &outline, &cell, &pieces.roof, &mut rng);
        }
    }
    paint_cottage(group, torn.finish_scaled(cottage_scale(design)), design, &pieces.palette);
}

/// The rooms of `draw`'s parts (attic floor strips and the partition) into `group`,
/// when `inside` shows them.
fn rooms_into(group: &mut Node, layout: &Structure, pieces: &CottagePieces, draw: &PartSet, inside: bool) {
    let design = layout.design().expect("a cottage");
    let mut rooms = Kit::new();
    for index in draw.iter().filter(|_| inside) {
        let Some(part) = layout.parts.get(index) else {
            continue;
        };
        let size = part.max - part.min;
        let middle = part.middle();
        match part.house().kind {
            // Boards over a plastered ceiling, their seams dark between them.
            PartKind::Floor => {
                let boards = DVec3::new(size.x, FLOOR_BOARDS, size.z);
                rooms.block(
                    Surface::Sheathing,
                    boards,
                    DMat4::from_translation(DVec3::new(middle.x, part.max.y - FLOOR_BOARDS / 2.0, middle.z)),
                );
                let seams = (size.z / BOARD_WIDTH).floor() as usize;
                for k in 1..seams {
                    let z = part.min.z + size.z * k as f64 / seams as f64;
                    rooms.block(
                        Surface::Wood,
                        DVec3::new(size.x, SEAM_PROUD, SEAM_WIDTH),
                        DMat4::from_translation(DVec3::new(middle.x, part.max.y + SEAM_PROUD / 2.0, z)),
                    );
                }
                let ceiling = DVec3::new(size.x, size.y - FLOOR_BOARDS, size.z);
                rooms.block(
                    Surface::Lining,
                    ceiling,
                    DMat4::from_translation(DVec3::new(middle.x, part.min.y + ceiling.y / 2.0, middle.z)),
                );
            }
            // Lath and plaster on studs, which stand proud of it where it is torn.
            PartKind::Partition => {
                rooms.block(Surface::Lining, size, DMat4::from_translation(middle));
                let studs = (size.x / STUD_SPACING).round().max(1.0) as usize;
                for k in 0..=studs {
                    let x = part.min.x + size.x * k as f64 / studs as f64;
                    rooms.block(
                        Surface::Sheathing,
                        DVec3::new(STUD_WIDTH, size.y, size.z + 2.0 * SEAM_PROUD),
                        DMat4::from_translation(DVec3::new(x, middle.y, middle.z)),
                    );
                }
            }
            _ => {}
        }
    }
    paint_cottage(group, rooms.finish_scaled(cottage_scale(design)), design, &pieces.palette);
}

/// `node`'s children into `group`, carrying its transform onto them: the yard's
/// props join the cottage's draws.
fn flatten_into(group: &mut Node, node: Node) {
    let matrix = node.local_matrix();
    for mut child in node.children {
        let (scale, rotation, translation) =
            (matrix * child.local_matrix()).to_scale_rotation_translation();
        child.position = translation;
        child.rotation = rotation;
        child.scale = scale;
        group.children.push(child);
    }
}

/// Hands each of `panes` whole to the part that holds most of it. An imported model's
/// upper windows are wider than the structure's columns or stand off their middles, and a
/// cell's edge through the glass would leave half a window standing beside a hole. The
/// parts next to it give up the strip of their cells with the pane and its frame, as the
/// bays give up their windows' shutters; only the model is cut differently, not the parts.
/// `top` is the wall's, which the highest cells run on past.
pub(super) fn keep_panes_whole(cells: &mut Vec<(usize, PartCell)>, panes: &[[f64; 4]], top: f64) {
    for (k, pane) in panes.iter().enumerate() {
        let (low, high) = (DVec2::new(pane[0], pane[1]), DVec2::new(pane[2], pane[3]));
        let shared = |cell: &PartCell| cell.max.min(high) - cell.min.max(low);
        let area = |cell: &PartCell| {
            let shared = shared(cell).max(DVec2::ZERO);
            shared.x * shared.y
        };
        let Some(&(owner, _)) = cells.iter().max_by(|a, b| area(&a.1).total_cmp(&area(&b.1))) else {
            return;
        };
        let mut strips = Vec::new();
        for (index, cell) in cells.iter_mut() {
            if *index == owner || shared(cell).min_element() < PANE_SLIVER {
                continue;
            }
            // From a side the pane comes in over, to its far edge there: the strip that
            // takes the least of the cell.
            let size = cell.max.min(DVec2::new(OUTER, top)) - cell.min.max(DVec2::splat(-OUTER));
            let strip = (0..2)
                .flat_map(|axis| [(axis, true), (axis, false)])
                .filter_map(|(axis, from_min)| {
                    let (enters, cut, depth) = if from_min {
                        let cut = (high[axis] + frame_beside(panes, k, axis, false)).min(cell.max[axis]);
                        (low[axis] < cell.min[axis] + PANE_SLIVER, cut, cut - cell.min[axis])
                    } else {
                        let cut = (low[axis] - frame_beside(panes, k, axis, true)).max(cell.min[axis]);
                        (high[axis] > cell.max[axis] - PANE_SLIVER, cut, cell.max[axis] - cut)
                    };
                    enters.then_some((axis, from_min, cut, depth / size[axis]))
                })
                .min_by(|a, b| a.3.total_cmp(&b.3));
            let Some((axis, from_min, cut, _)) = strip else {
                continue;
            };
            let mut given = *cell;
            if from_min {
                given.max[axis] = cut;
                cell.min[axis] = cut;
            } else {
                given.min[axis] = cut;
                cell.max[axis] = cut;
            }
            strips.push((owner, given));
        }
        cells.retain(|(_, cell)| (cell.max - cell.min).min_element() > 0.0);
        cells.extend(strips);
    }
}

/// How much frame goes with pane `k`'s glass on one side of it: up to halfway to the next
/// pane that way.
fn frame_beside(panes: &[[f64; 4]], k: usize, axis: usize, before: bool) -> f64 {
    let (pane, across) = (panes[k], 1 - axis);
    panes
        .iter()
        .filter(|other| other[across] < pane[across + 2] && pane[across] < other[across + 2])
        .map(|other| {
            if before {
                pane[axis] - other[axis + 2]
            } else {
                other[axis] - pane[axis + 2]
            }
        })
        .filter(|gap| *gap >= 0.0)
        .fold(PANE_FRAME, |frame, gap| frame.min(gap / 2.0))
}

/// A drawn cell's sides in its part's plane: an edge where a drawn neighbour carries
/// on is no edge, one along a gone neighbour is broken (torn timber), and the part's
/// outer edges are left to the model.
pub(super) fn cell_sides(cell: &[DVec2; 2], drawn: &[[DVec2; 2]]) -> Vec<Side> {
    let [min, max] = *cell;
    let inside = (min + max) / 2.0;
    let inside = DVec2::new(
        inside.x.clamp(-OUTER, OUTER),
        inside.y.clamp(-OUTER, OUTER),
    );
    let mut sides = Vec::new();
    // (the edge's line, which axis it crosses, the span along it)
    let edges = [
        (min.x, 0, (min.y, max.y), -1.0),
        (max.x, 0, (min.y, max.y), 1.0),
        (min.y, 1, (min.x, max.x), -1.0),
        (max.y, 1, (min.x, max.x), 1.0),
    ];
    for (at, axis, (from, to), out) in edges {
        if at.abs() >= OUTER {
            continue;
        }
        // How much of the edge drawn neighbours across it cover.
        let covered: f64 = drawn
            .iter()
            .filter(|other| *other != cell)
            .filter(|[low, high]| {
                let near = if out < 0.0 { high[axis] } else { low[axis] };
                (near - at).abs() < ON_LINE
            })
            .map(|[low, high]| {
                let along = 1 - axis;
                (to.min(high[along]) - from.max(low[along])).max(0.0)
            })
            .sum();
        let (span_from, span_to) = (from.max(-OUTER), to.min(OUTER));
        let kind = if covered >= (span_to - span_from) - ON_LINE {
            EdgeKind::Band
        } else {
            EdgeKind::Broken
        };
        let (a, b) = if axis == 0 {
            (DVec2::new(at, 0.0), DVec2::new(at, 1.0))
        } else {
            (DVec2::new(0.0, at), DVec2::new(1.0, at))
        };
        sides.push(Side::through(a, b, inside, kind));
    }
    sides
}


#[cfg(test)]
mod tests {
    use super::super::house_model::cottage_pieces;
    use super::*;
    use crate::sim::house_layout::{GarageSide, HousePlan, SENDA_STYLES};

    fn senda() -> Vec<HouseDesign> {
        let mut designs = Vec::new();
        for style in 0..SENDA_STYLES.len() as u8 {
            for garage in [GarageSide::Left, GarageSide::Right] {
                let plan = HousePlan { style, street: 2, angle: 0, garage };
                for (w, d) in [(5.4, 6.4), (7.0, 7.5)] {
                    designs.push(HouseDesign::planned(-12.0, 20.0, w, d, 7.0, plan));
                }
            }
        }
        designs
    }

    /// Every window, door and garage door leaf the model cuts lies in the cells of one
    /// window or door part of the structure, so a part drawn alone carries its opening
    /// whole and a torn edge never runs through glass.
    #[test]
    fn a_garage_houses_openings_lie_in_its_structures_window_and_door_parts() {
        for design in senda() {
            // A style drawn from a Blender model is not drawn by this coded model;
            // imported_house's tests check its openings.
            if crate::sim::house_layout::house_model(&design).is_some() {
                continue;
            }
            let layout = shared_house_structure(&design);
            let pieces = cottage_pieces(&design, -12.0, 20.0, false);
            for (wall, openings) in pieces.openings.iter().enumerate() {
                for &[u0, y0, u1, y1] in openings.iter().filter(|o| o[3] <= pieces.roof.wall) {
                    let framed = layout.parts.iter().any(|part| {
                        let role = part.house();
                        matches!(role.kind, PartKind::Window | PartKind::Door)
                            && role.wall == Some(wall)
                            && role.cells.first().is_some_and(|cell| {
                                cell.min.x <= u0 + 1e-6
                                    && cell.max.x >= u1 - 1e-6
                                    && cell.min.y <= y0 + 1e-6
                                    && cell.max.y >= y1 - 1e-6
                            })
                    });
                    assert!(framed, "{:?} wall {wall}: opening {u0:.2}..{u1:.2} x {y0:.2}..{y1:.2}", design.style.form);
                }
            }
        }
    }

    /// A garage house builds whole, with its garage door shot out and as fallen bodies of
    /// its door wall, for both garage sides of every type.
    #[test]
    fn a_garage_house_builds_standing_broken_and_fallen() {
        for design in senda() {
            let layout = shared_house_structure(&design);
            let door_wall = PartSet::from_indices(
                (0..layout.parts.len()).filter(|&index| layout.parts[index].house().wall == Some(design.door_wall)),
            );
            let mut whole = HouseBuild::new(layout.clone(), -12.0, 20.0, &PartSet::EMPTY);
            while !whole.step() {}
            assert!(!whole.finish().children.is_empty());
            let leaves = PartSet::from_indices(door_wall.iter().filter(|&index| layout.parts[index].house().kind == PartKind::Door));
            let mut broken = HouseBuild::new(layout.clone(), -12.0, 20.0, &leaves);
            while !broken.step() {}
            assert!(!broken.finish().children.is_empty());
            let body = HouseDebris::new(layout.clone(), -12.0, 20.0).body(&door_wall);
            assert!(!body.children.is_empty());
        }
    }
}
