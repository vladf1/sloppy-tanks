//! A broken office and entry before a Senda home, and its fallen bodies: its house's
//! model of it cut into the parts of its structure (`sim::entry_structure`). Each triangle
//! of the model belongs to one of the entry's faces (a wall, the porch's front, a roof) and
//! is cut in that face's plane to the cells of the parts drawn, as a house's walls are;
//! where a neighbour is gone the cut edge is torn. A whole entry is its model uncut
//! (`imported_house::standing_entry`).
//!
//! Drawn in the entry cover's frame at its design's size; the cover turns and scales it.

use std::sync::Arc;

use glam::{DMat4, DVec2, DVec3};

use super::batching::batch;
use super::building_kit::Surface;
use super::house_collapse::{ShardClip, WallTear, clip_meshes, deck_breaks, torn_edge, wall_breaks};
use super::house_model::{cottage_scale, paint_cottage, paint_cottage_whole};
use super::house_parts_model::{cell_sides, uncast_small};
use super::imported_house::{EntrySource, entry_source};
use super::tank_kit::{Kit, KitMeshes};
use crate::geometry::{Mesh, widen};
use crate::scene::Node;
use crate::sim::entry_structure::{
    EntryCell, EntryFace, EntryFrame, EntryPartKind, ROOF_DECK, WALL_TOP, entry_structure,
};
use crate::sim::house_fracture::{PartPlane, ShardRegion};
use crate::sim::house_layout::HousePlan;
use crate::sim::math::Random;
use crate::sim::structure::{PartSet, Structure};

/// The room's concrete floor (m thick), which a gutted entry shows.
const ROOM_FLOOR: f64 = 0.04;
/// How deep (m) the wall faces a torn stucco edge joins at a corner are.
const CORNER: f64 = 0.25;

/// An entry with its parts in `broken` gone, for its cover at `(x, z)` with a box of
/// `size` (width, height, depth), all in the design's metres.
pub(super) fn broken_entry(plan: HousePlan, x: f64, z: f64, size: DVec3, broken: &PartSet) -> Option<Node> {
    let cut = Cut::new(plan, x, z, size)?;
    let standing = PartSet::from_indices(
        (0..cut.layout.parts.len()).filter(|&index| !broken.contains(index)),
    );
    let mut group = cut.draw(&standing);
    // Its slab stays on the ground, which a tank driving in rolls over.
    if let Some((min, max)) = cut.frame.room_floor() {
        let mut floor = Kit::new();
        floor.block(
            Surface::Concrete,
            DVec3::new(max.x - min.x, ROOM_FLOOR, max.y - min.y),
            DMat4::from_translation(DVec3::new((min.x + max.x) / 2.0, ROOM_FLOOR / 2.0, (min.y + max.y) / 2.0)),
        );
        cut.paint(&mut group, floor);
    }
    batch(&mut group);
    Some(group)
}

/// The parts `parts` of an entry ([`broken_entry`]) fallen together, drawn as they stood.
pub(super) fn fallen_entry(plan: HousePlan, x: f64, z: f64, size: DVec3, parts: &PartSet) -> Option<Node> {
    let cut = Cut::new(plan, x, z, size)?;
    let mut group = cut.draw(parts);
    batch(&mut group);
    let (low, high) = parts.iter().fold(
        (DVec3::INFINITY, DVec3::NEG_INFINITY),
        |(low, high), index| (low.min(cut.layout.part(index).min), high.max(cut.layout.part(index).max)),
    );
    uncast_small(&mut group, (high - low).max_element());
    Some(group)
}

/// An entry's model and structure, to cut.
struct Cut {
    frame: EntryFrame,
    layout: Arc<Structure>,
    size: DVec3,
    source: EntrySource,
}

impl Cut {
    fn new(plan: HousePlan, x: f64, z: f64, size: DVec3) -> Option<Self> {
        Some(Self {
            frame: EntryFrame::of(plan, size)?,
            layout: entry_structure(plan, size)?,
            size,
            source: entry_source(plan, x, z, (size.x, size.z, size.y))?,
        })
    }

    fn paint(&self, group: &mut Node, kit: Kit<Surface>) {
        let design = &self.source.design;
        paint_cottage(group, kit.finish_scaled(cottage_scale(design)), design, &self.source.palette);
    }

    /// The parts in `draw`, torn where their neighbours are gone.
    fn draw(&self, draw: &PartSet) -> Node {
        let mut group = Node::group("");
        let mut torn = Kit::new();
        match &self.source.meshes {
            Some(meshes) => {
                for (face, meshes) in self.faces(meshes) {
                    self.face_into(&mut group, &mut torn, face, meshes, draw);
                }
                self.corners(&mut torn, draw);
            }
            None => self.stand_in(&mut torn, draw),
        }
        self.undersides(&mut torn, draw);
        self.paint(&mut group, torn);
        group
    }

    /// The model's triangles by the face each is cut on.
    fn faces(&self, meshes: &[(Surface, Arc<Mesh>)]) -> Vec<(EntryFace, KitMeshes<Surface>)> {
        let mut faces: Vec<(EntryFace, Vec<(Surface, Mesh)>)> = Vec::new();
        for (surface, mesh) in meshes {
            let paved = matches!(surface, Surface::Concrete | Surface::Stone);
            for triangle in 0..mesh.triangle_count() {
                let corners = [0, 1, 2].map(|k| match &mesh.indices {
                    Some(indices) => indices[triangle * 3 + k] as usize,
                    None => triangle * 3 + k,
                });
                let points = corners.map(|i| widen(mesh.positions[i]));
                let face = self.frame.face_of(points, paved);
                let at = faces.iter().position(|(other, _)| *other == face).unwrap_or_else(|| {
                    faces.push((face, Vec::new()));
                    faces.len() - 1
                });
                let finishes = &mut faces[at].1;
                if finishes.last().is_none_or(|(other, _)| other != surface) {
                    finishes.push((*surface, Mesh::default()));
                }
                let out = &mut finishes.last_mut().expect("just added").1;
                for i in corners {
                    out.positions.push(mesh.positions[i]);
                    out.normals.push(mesh.normals[i]);
                    out.uvs.push(mesh.uvs[i]);
                    if let Some(color) = mesh.colors.get(i) {
                        out.colors.push(*color);
                    }
                }
            }
        }
        faces
            .into_iter()
            .map(|(face, meshes)| {
                let meshes = meshes.into_iter().map(|(surface, mesh)| (surface, Arc::new(mesh)));
                (face, meshes.collect())
            })
            .collect()
    }

    /// The plane `face` is cut in, its walls' outer side out of it, and whether that turns
    /// its cells' first axis round.
    fn plane(&self, face: EntryFace) -> (PartPlane, bool) {
        match face {
            EntryFace::Front => (
                PartPlane { origin: DVec3::Z * self.size.z / 2.0, s: DVec3::X, t: DVec3::Y },
                false,
            ),
            EntryFace::Roof(_) | EntryFace::Floor => {
                (PartPlane { origin: DVec3::ZERO, s: DVec3::X, t: DVec3::Z }, false)
            }
            _ => {
                let (away, x) = self.frame.side(face);
                let s = if away { -DVec3::Z } else { DVec3::Z };
                (PartPlane { origin: DVec3::X * x, s, t: DVec3::Y }, away)
            }
        }
    }

    /// `face`'s triangles of the parts in `draw` into `group`, their torn edges into
    /// `torn`.
    fn face_into(
        &self,
        group: &mut Node,
        torn: &mut Kit<Surface>,
        face: EntryFace,
        meshes: KitMeshes<Surface>,
        draw: &PartSet,
    ) {
        let (plane, turned) = self.plane(face);
        let turn = |min: DVec2, max: DVec2| {
            if turned {
                [DVec2::new(-max.x, min.y), DVec2::new(-min.x, max.y)]
            } else {
                [min, max]
            }
        };
        let cells: Vec<(usize, [DVec2; 2])> = self
            .cells()
            .filter(|(_, cell)| cell.face == face)
            .map(|(index, cell)| (index, turn(cell.min, cell.max)))
            .collect();
        let drawn: Vec<(usize, [DVec2; 2])> =
            cells.iter().copied().filter(|(index, _)| draw.contains(*index)).collect();
        if drawn.is_empty() {
            return;
        }
        let (design, palette) = (&self.source.design, &self.source.palette);
        if drawn.len() == cells.len() {
            paint_cottage_whole(group, meshes, design, palette);
            return;
        }
        let boxes: Vec<[DVec2; 2]> = drawn.iter().map(|(_, cell)| *cell).collect();
        let region = ShardRegion {
            cells: boxes.iter().map(|cell| cell_sides(cell, &boxes)).collect(),
        };
        let tear = tear_of(&meshes);
        paint_cottage_whole(
            group,
            clip_meshes(&meshes, &ShardClip::new(&plane, &region)),
            design,
            palette,
        );
        let window = drawn
            .iter()
            .any(|(index, _)| self.layout.part(*index).entry().kind == EntryPartKind::Window);
        let openings: Vec<[f64; 4]> = self
            .frame
            .openings(face, window)
            .into_iter()
            .map(|[s0, t0, s1, t1]| {
                let [min, max] = turn(DVec2::new(s0, t0), DVec2::new(s1, t1));
                [min.x, min.y, max.x, max.y]
            })
            .collect();
        let half = self.size / 2.0;
        let top = WALL_TOP * self.frame.lift();
        for ((index, cell), sides) in drawn.iter().zip(&region.cells) {
            let one = ShardRegion { cells: vec![sides.clone()] };
            let mut rng = self.random(*index);
            match face {
                EntryFace::Roof(k) => {
                    let (min, max) = self.frame.roof_plan(k);
                    let cover = |x: f64, z: f64| self.frame.roof_top(k, x, z);
                    deck_breaks(torn, &plane, &outline(min, max), &one, &cover, ROOF_DECK, &mut rng);
                }
                EntryFace::Floor => {}
                _ => {
                    let along = if face == EntryFace::Front {
                        let middle = (cell[0].x.max(-half.x) + cell[1].x.min(half.x)) / 2.0;
                        if !self.frame.walls(face, middle) {
                            continue;
                        }
                        (-half.x, half.x)
                    } else {
                        if !self.frame.walls(face, 0.0) {
                            continue;
                        }
                        // The front's cells take the wall's last stretch.
                        let ends = turn(DVec2::new(-half.z, 0.0), DVec2::new(half.z - CORNER, 0.0));
                        (ends[0].x, ends[1].x)
                    };
                    let outline = outline(DVec2::new(along.0, 0.0), DVec2::new(along.1, top));
                    wall_breaks(torn, &plane, &outline, &one, &openings, tear, &mut rng);
                }
            }
        }
    }

    /// The torn corners where a side wall's street end met a front pier and one of them is
    /// gone: the two are cut on different faces.
    fn corners(&self, torn: &mut Kit<Surface>, draw: &PartSet) {
        let parts = &self.layout.parts;
        let top = WALL_TOP * self.frame.lift();
        for (side, face) in self.cells().filter(|(_, cell)| {
            matches!(cell.face, EntryFace::Outer | EntryFace::Inner) && cell.max.x > self.size.z
        }) {
            if !self.frame.walls(face.face, 0.0) {
                continue;
            }
            let wall = &parts[side];
            // The pier the wall runs into: on the street face over the same x.
            let Some(pier) = (0..parts.len()).find(|&k| {
                let part = &parts[k];
                part.entry().kind == EntryPartKind::Wall
                    && part.element != wall.element
                    && part.min.z > wall.max.z - 0.01
                    && part.min.x <= wall.min.x + 0.01
                    && part.max.x >= wall.max.x - 0.01
            }) else {
                continue;
            };
            let (stands, meets) = (draw.contains(side), draw.contains(pier));
            if stands == meets {
                continue;
            }
            let (plane, turned) = self.plane(face.face);
            let sign = if turned { -1.0 } else { 1.0 };
            let s = (self.size.z / 2.0 - CORNER) * sign;
            let top = if stands { top } else { parts[pier].max.y };
            let out = DVec2::new(if stands { sign } else { -sign }, 0.0);
            let mut rng = self.random(if stands { side } else { pier });
            torn_edge(
                torn,
                &plane,
                (DVec2::new(s, 0.0), DVec2::new(s, top)),
                out,
                &[],
                WallTear::Slab(Surface::Siding),
                &mut rng,
            );
        }
    }

    /// The decking under each drawn roof sheet, which a room without its front shows and a
    /// fallen sheet lands on.
    fn undersides(&self, torn: &mut Kit<Surface>, draw: &PartSet) {
        self.sheets(draw, |k, corners| {
            let under = corners.map(|p| {
                DVec3::new(p.x, self.frame.roof_top(k, p.x, p.y) - ROOF_DECK * self.frame.lift(), p.y)
            });
            torn.quad(Surface::Sheathing, under, -DVec3::Y);
        });
    }

    /// Every flat piece of the sheets in `draw` in plan, with its roof.
    fn sheets(&self, draw: &PartSet, mut each: impl FnMut(usize, [DVec2; 4])) {
        for (_, cell) in self.cells().filter(|(index, _)| draw.contains(*index)) {
            let EntryFace::Roof(k) = cell.face else {
                continue;
            };
            let (min, max) = self.frame.roof_plan(k);
            let (from, to) = (cell.min.x.max(min.x), cell.max.x.min(max.x));
            let (across, out) = self.frame.roof_folds(k);
            let lines = |low: f64, high: f64, folds: &[f64]| {
                let mut lines = vec![low];
                lines.extend(folds.iter().copied().filter(|&at| at > low + 0.01 && at < high - 0.01));
                lines.push(high);
                lines
            };
            let (xs, zs) = (lines(from, to, &across), lines(min.y, max.y, &out));
            for x in xs.windows(2) {
                for z in zs.windows(2) {
                    each(
                        k,
                        [(x[0], z[0]), (x[1], z[0]), (x[1], z[1]), (x[0], z[1])]
                            .map(|(x, z)| DVec2::new(x, z)),
                    );
                }
            }
        }
    }

    /// The parts in `draw` before the house's model is in: stucco blocks and tiles.
    fn stand_in(&self, kit: &mut Kit<Surface>, draw: &PartSet) {
        for index in draw.iter() {
            let part = self.layout.part(index);
            let coat = match part.entry().kind {
                EntryPartKind::Ledger | EntryPartKind::Sheet => continue,
                EntryPartKind::Window => Surface::Glass,
                EntryPartKind::Floor => Surface::Concrete,
                EntryPartKind::Post => Surface::Trim,
                EntryPartKind::Wall | EntryPartKind::Header => Surface::Siding,
            };
            kit.block(coat, part.max - part.min, DMat4::from_translation(part.middle()));
        }
        self.sheets(draw, |k, corners| {
            let over = corners.map(|p| DVec3::new(p.x, self.frame.roof_top(k, p.x, p.y), p.y));
            kit.quad(Surface::Roof, over, DVec3::Y);
        });
    }

    fn cells(&self) -> impl Iterator<Item = (usize, EntryCell)> + '_ {
        let parts = self.layout.parts.iter().enumerate();
        parts.flat_map(|(index, part)| part.entry().cells.iter().map(move |cell| (index, *cell)))
    }

    fn random(&self, part: usize) -> Random {
        Random::new(f64::from(self.source.design.variant) * 7.0 + part as f64 * 13.0 + 5.0)
    }
}

/// The finish a face tears in: its brick's where it is mostly brick, else its stucco's.
fn tear_of(meshes: &KitMeshes<Surface>) -> WallTear {
    let area = |finish: Surface| {
        let of = meshes.iter().filter(|(surface, _)| *surface == finish);
        of.flat_map(|(_, mesh)| mesh.positions.as_chunks::<3>().0)
            .map(|t| {
                let [a, b, c] = t.map(widen);
                (b - a).cross(c - a).length()
            })
            .sum::<f64>()
    };
    WallTear::Slab(if area(Surface::Brick) > area(Surface::Siding) {
        Surface::Brick
    } else {
        Surface::Siding
    })
}

fn outline(min: DVec2, max: DVec2) -> Vec<DVec2> {
    vec![min, DVec2::new(max.x, min.y), max, DVec2::new(min.x, max.y)]
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::imported_house::shipped_entry_source;
    use crate::sim::senda_entries::entry_covers;
    use crate::sim::senda_layout::senda_houses;

    /// Every shape of entry on the street (a model on one side of the garage or the
    /// other), with its shipped model.
    fn entries() -> Vec<(HousePlan, Cut)> {
        let mut entries: Vec<(HousePlan, Cut)> = Vec::new();
        for cover in entry_covers(&senda_houses()) {
            let plan = cover.house_plan.expect("its house's plan");
            let alike = |other: &HousePlan| other.style / 3 == plan.style / 3 && other.garage == plan.garage;
            if entries.iter().any(|(other, _)| alike(other)) {
                continue;
            }
            let size = DVec3::new(cover.w, cover.h, cover.d);
            let cut = Cut {
                frame: EntryFrame::of(plan, size).expect("a frame"),
                layout: entry_structure(plan, size).expect("a structure"),
                size,
                source: shipped_entry_source(plan, (size.x, size.z, size.y)).expect("a model"),
            };
            entries.push((plan, cut));
        }
        assert!(entries.len() >= 9, "only {} entries", entries.len());
        entries
    }

    fn area(meshes: &KitMeshes<Surface>) -> f64 {
        meshes
            .iter()
            .flat_map(|(_, mesh)| {
                (0..mesh.triangle_count()).map(|t| {
                    let [a, b, c] = [0, 1, 2].map(|k| {
                        let i = mesh.indices.as_ref().map_or(t * 3 + k, |all| all[t * 3 + k] as usize);
                        widen(mesh.positions[i])
                    });
                    (b - a).cross(c - a).length() / 2.0
                })
            })
            .sum()
    }

    /// The parts share out the whole model between them: nothing of it is drawn twice, or
    /// by none, once it is cut.
    #[test]
    fn an_entrys_parts_share_out_its_model() {
        for (plan, cut) in entries() {
            let meshes = cut.source.meshes.clone().expect("a model");
            let mut sorted = 0.0;
            for (face, meshes) in cut.faces(&meshes) {
                let whole = area(&meshes);
                sorted += whole;
                let (plane, turned) = cut.plane(face);
                let boxes: Vec<[DVec2; 2]> = cut
                    .cells()
                    .filter(|(_, cell)| cell.face == face)
                    .map(|(_, cell)| match turned {
                        true => [DVec2::new(-cell.max.x, cell.min.y), DVec2::new(-cell.min.x, cell.max.y)],
                        false => [cell.min, cell.max],
                    })
                    .collect();
                let drawn: f64 = boxes
                    .iter()
                    .map(|cell| {
                        let region = ShardRegion { cells: vec![cell_sides(cell, &boxes)] };
                        area(&clip_meshes(&meshes, &ShardClip::new(&plane, &region)))
                    })
                    .sum();
                assert!(
                    (drawn - whole).abs() < 0.02 * whole + 0.01,
                    "{plan:?}: {face:?} draws {drawn:.2} of {whole:.2} m²"
                );
            }
            let model = area(&meshes);
            assert!((sorted - model).abs() < 0.001 * model, "{plan:?}: {sorted} of {model} m²");
        }
    }

    /// Every part draws something where it stands: none is an unseen body.
    #[test]
    fn every_part_of_an_entry_is_drawn_where_it_stands() {
        for (plan, cut) in entries() {
            for index in 0..cut.layout.parts.len() {
                let part = cut.layout.part(index);
                if part.entry().kind == EntryPartKind::Ledger {
                    continue;
                }
                let node = cut.draw(&PartSet::from_indices([index]));
                let (mut low, mut high) = (DVec3::INFINITY, DVec3::NEG_INFINITY);
                node.traverse(DMat4::IDENTITY, &mut |node, world| {
                    for p in node.drawable.iter().flat_map(|draw| &draw.mesh.positions) {
                        let p = world.transform_point3(widen(*p));
                        (low, high) = (low.min(p), high.max(p));
                    }
                });
                let kind = part.entry().kind;
                assert!(low.x <= high.x, "{plan:?}: {kind:?} {index} draws nothing");
                let middle = part.middle();
                assert!(
                    (middle - middle.clamp(low, high)).length() < 0.25,
                    "{plan:?}: {kind:?} {index} at {middle:.2} is drawn at {low:.2}..{high:.2}"
                );
            }
        }
    }
}
