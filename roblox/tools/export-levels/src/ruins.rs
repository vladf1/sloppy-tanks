//! How each house comes apart in the Roblox port (`HouseCollapse`): the house's own
//! standing mesh (its cover model, `Cover_<map>`) split into the bodies the original's
//! structure breaks a cottage into, so a destroyed house falls as its own pieces
//! without a second copy of its geometry in the download.
//!
//! The port destroys a cover all at once when its hit points run out, so a house's
//! collapse is laid out here once: every part but the footings comes down, in the
//! bodies the original's landing breaks the cottage's falls into (`Structure::falls`,
//! then `Structure::landing`: each element's group cut by a slanting line into two to
//! four runs, roof sheets along their own breaks). Which body a triangle of the
//! standing mesh belongs to is read off the original's own cut of that body
//! (`HouseDebris::body`, the region of the cottage's model its parts are drawn from):
//! a triangle goes with the body whose cut model passes through it, and one that spans
//! two is halved until each half lies in one. What lies at the plinth's top or below
//! it, or well clear of every body (the plinth, steps, path and yard), is the ruin
//! (body 0) and stays; the ground floor's boards inside the plinth, which a standing
//! house hides, are added to it. A dead cover blocks nothing in the port, so no stub of
//! wall is left standing where tanks may now drive: the bottom course falls too.
//!
//! The split mesh replaces the cover's (same look standing: the halves are coplanar and
//! keep the vertex attributes), its triangles ordered by body so each body is a run of
//! each chunk's triangles. `Ruins_<map>.luau` lists, by cover index, every body and the
//! runs of each chunk of the cover's model.

use std::collections::HashMap;
use std::fmt::Write;
use std::path::Path;

use glam::{DMat4, DVec3};
use sloppy_core::models::{HouseDebris, structural_house};
use sloppy_core::scene::Node;
use sloppy_core::sim::arena::CoverDef;
use sloppy_core::sim::house_layout::{HouseDesign, WALL_DEPTH};
use sloppy_core::sim::house_structure::{PartKind, part_plane, shared_house_structure};
use sloppy_core::sim::structure::{Breaking, PartSet, Structure};
use sloppy_core::sim::types::CoverKind;

use crate::bake::{Baked, Baker};
use crate::encode::MAX_TRIANGLES;

/// A triangle point this close (m) to a body's cut model lies in that body.
const ON_BODY: f64 = 0.25;
/// Points no higher than this over the plinth's top (m, design frame) stay with the
/// ruin.
const PLINTH_MARGIN: f64 = 0.02;
/// A point whose two nearest bodies' models lie within this (m) of each other's
/// distance is on their cut, and names neither.
const AMBIGUOUS: f64 = 0.02;
/// How far (m, in plan) past the walls a point clear of every body still goes with the
/// nearest one (gutters, eaves, porch canopies); further out it is the yard's.
const ATTACHED_REACH: f64 = 1.0;
/// The spatial index's cell (m).
const GRID: f64 = 0.25;
/// The ground floor's boards reach no higher than this (m, design frame).
const FLOOR_TOP: f64 = 0.1;

pub fn is_house(def: &CoverDef) -> bool {
    def.kind == CoverKind::House
}

/// One body of a house's collapse.
struct Body {
    /// Its lowest part or landing piece index (the original staggers a fallen piece's
    /// life by it, structure_physics.rs `add_debris`).
    first: usize,
    /// Stands on its edge: alone it tips out over its foot (`drop_fall`).
    upright: bool,
    /// Brick (the chimney), or glass that shatters rather than falls.
    brick: bool,
    glass: bool,
    /// The coarse landing's body it belongs to (1-based): the bodies of one land whole
    /// together when the debris budget is short (`Structure::landing` with `coarse`).
    coarse: usize,
    /// Its cut model, in the cover's frame.
    mesh: Baked,
}

/// What a split house adds to the port's data.
pub struct HouseSplit {
    /// Each body's Luau entry, in body order (1-based in Luau; body 0 is the ruin).
    bodies: Vec<String>,
    /// For each chunk of the cover's model in order, its runs of triangles as
    /// (body, count).
    runs: Vec<Vec<(usize, usize)>>,
    /// The plinth's box in the cover's frame: its turn about Y, width, depth and height
    /// (m), on the ground at the cover's centre. The fallen pieces land on it.
    plinth: [f64; 4],
}

/// Every unit (part or landing piece) of `layout` that a fallen body of the cottage
/// can hold, by the sheet it was broken from.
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

/// The bodies a destroyed cottage comes down as (fine), and the coarse landing's.
fn landings(layout: &Structure) -> (Vec<PartSet>, Vec<PartSet>) {
    let falling = PartSet::from_indices(
        (0..layout.parts.len()).filter(|&index| !layout.parts[index].footing),
    );
    let (mut fine, mut coarse) = (Vec::new(), Vec::new());
    for fall in layout.falls(&PartSet::EMPTY, &falling, DVec3::ZERO) {
        fine.extend(layout.landing(&fall.parts, false));
        coarse.extend(layout.landing(&fall.parts, true));
    }
    (fine, coarse)
}

/// The design frame of a point in the cover's frame (`Structure::to_local`, unscaled).
fn design_point(design: &HouseDesign, p: DVec3) -> DVec3 {
    let (sin, cos) = design.yaw().sin_cos();
    DVec3::new(p.x * cos - p.z * sin, p.y, p.x * sin + p.z * cos) / design.scale()
}

/// Triangles of the bodies' cut models, bucketed by the grid cells within [`ON_BODY`]
/// of them.
struct Index {
    triangles: Vec<([DVec3; 3], usize)>,
    cells: HashMap<(i64, i64, i64), Vec<u32>>,
    /// Each body's bounds.
    bounds: Vec<(DVec3, DVec3)>,
}

fn cell(p: DVec3) -> (i64, i64, i64) {
    (
        (p.x / GRID).floor() as i64,
        (p.y / GRID).floor() as i64,
        (p.z / GRID).floor() as i64,
    )
}

impl Index {
    fn new(bodies: &[Body]) -> Self {
        let mut index = Index {
            triangles: Vec::new(),
            cells: HashMap::new(),
            bounds: Vec::new(),
        };
        for (b, body) in bodies.iter().enumerate() {
            let mesh = &body.mesh;
            let mut low = DVec3::splat(f64::INFINITY);
            let mut high = DVec3::splat(f64::NEG_INFINITY);
            for tri in mesh.indices.as_chunks::<3>().0 {
                let corners = [
                    mesh.positions[tri[0] as usize],
                    mesh.positions[tri[1] as usize],
                    mesh.positions[tri[2] as usize],
                ];
                let id = index.triangles.len() as u32;
                index.triangles.push((corners, b));
                let a = corners[0].min(corners[1]).min(corners[2]);
                let z = corners[0].max(corners[1]).max(corners[2]);
                low = low.min(a);
                high = high.max(z);
                let (c0, c1) = (cell(a - ON_BODY), cell(z + ON_BODY));
                for i in c0.0..=c1.0 {
                    for j in c0.1..=c1.1 {
                        for k in c0.2..=c1.2 {
                            index.cells.entry((i, j, k)).or_default().push(id);
                        }
                    }
                }
            }
            index.bounds.push((low, high));
        }
        index
    }

    /// The body nearest `p` within [`ON_BODY`], if any, and whether it is clearly
    /// nearer than any other: on a cut, both bodies' models come as near, and a torn
    /// edge's splinters reach a little past it.
    fn nearest(&self, p: DVec3) -> Option<(usize, bool)> {
        let ids = self.cells.get(&cell(p))?;
        // The nearest distance to each body met.
        let mut near: Vec<(usize, f64)> = Vec::new();
        for &id in ids {
            let (corners, body) = &self.triangles[id as usize];
            let d = point_triangle_distance(p, corners);
            if d >= ON_BODY {
                continue;
            }
            match near.iter_mut().find(|(b, _)| b == body) {
                Some((_, best)) => *best = best.min(d),
                None => near.push((*body, d)),
            }
        }
        near.sort_by(|a, b| a.1.total_cmp(&b.1).then(a.0.cmp(&b.0)));
        let &(body, d) = near.first()?;
        let clear = near.get(1).is_none_or(|&(_, other)| other - d >= AMBIGUOUS);
        Some((body, clear))
    }

    /// The body whose bounds lie nearest `p`.
    fn nearest_bounds(&self, p: DVec3) -> usize {
        let mut best = (f64::INFINITY, 0);
        for (b, (low, high)) in self.bounds.iter().enumerate() {
            let d = (p.clamp(*low, *high) - p).length();
            if d < best.0 {
                best = (d, b);
            }
        }
        best.1
    }
}

/// The distance from `p` to the triangle `t` (Ericson, Real-Time Collision Detection
/// 5.1.5).
fn point_triangle_distance(p: DVec3, t: &[DVec3; 3]) -> f64 {
    let (a, b, c) = (t[0], t[1], t[2]);
    let (ab, ac, ap) = (b - a, c - a, p - a);
    let (d1, d2) = (ab.dot(ap), ac.dot(ap));
    if d1 <= 0.0 && d2 <= 0.0 {
        return (p - a).length();
    }
    let bp = p - b;
    let (d3, d4) = (ab.dot(bp), ac.dot(bp));
    if d3 >= 0.0 && d4 <= d3 {
        return (p - b).length();
    }
    let vc = d1 * d4 - d3 * d2;
    if vc <= 0.0 && d1 >= 0.0 && d3 <= 0.0 {
        let v = d1 / (d1 - d3);
        return (p - (a + ab * v)).length();
    }
    let cp = p - c;
    let (d5, d6) = (ab.dot(cp), ac.dot(cp));
    if d6 >= 0.0 && d5 <= d6 {
        return (p - c).length();
    }
    let vb = d5 * d2 - d1 * d6;
    if vb <= 0.0 && d2 >= 0.0 && d6 <= 0.0 {
        let w = d2 / (d2 - d6);
        return (p - (a + ac * w)).length();
    }
    let va = d3 * d6 - d5 * d4;
    if va <= 0.0 && (d4 - d3) >= 0.0 && (d5 - d6) >= 0.0 {
        let w = (d4 - d3) / ((d4 - d3) + (d5 - d6));
        return (p - (b + (c - b) * w)).length();
    }
    let denom = 1.0 / (va + vb + vc);
    let (v, w) = (vb * denom, vc * denom);
    (p - (a + ab * v + ac * w)).length()
}

/// Splits house meshes by body.
struct Splitter<'a> {
    design: &'a HouseDesign,
    index: Index,
    plinth: f64,
    /// The design-frame planes bodies meet along, by axis (x, y, z): the edges of the
    /// cells their parts are drawn from, which are square to the build frame (a wall's
    /// along its wall and up it, a roof sheet's in plan), and the plinth's top.
    planes: [Vec<f64>; 3],
}

impl Splitter<'_> {
    /// The body (1-based; 0 the ruin) the cover-frame point `p` lies in, and whether
    /// that is clear-cut: a cut only follows clear owners, along the planes between
    /// them, and a triangle the rest decide goes whole to most of its points' owner.
    fn owner(&self, p: DVec3) -> Sample {
        let local = design_point(self.design, p);
        if local.y <= self.plinth + PLINTH_MARGIN {
            return Sample {
                owner: 0,
                clear: true,
            };
        }
        if let Some((body, clear)) = self.index.nearest(p) {
            return Sample {
                owner: body + 1,
                clear,
            };
        }
        let near_house = local.x.abs() <= self.design.w / 2.0 + ATTACHED_REACH
            && local.z.abs() <= self.design.d / 2.0 + ATTACHED_REACH;
        let owner = if near_house {
            self.index.nearest_bounds(p) + 1
        } else {
            0
        };
        Sample {
            owner,
            clear: false,
        }
    }

    /// Sample points over triangle `t` (a barycentric grid finer on a larger one) with
    /// their owners.
    fn samples(&self, t: [DVec3; 3]) -> Vec<(DVec3, Sample)> {
        let longest = (t[1] - t[0])
            .length()
            .max((t[2] - t[1]).length())
            .max((t[0] - t[2]).length());
        let n = ((longest / SAMPLE_SPACING).ceil() as usize).clamp(2, MAX_SAMPLE_STEPS);
        let mut out = Vec::new();
        // Interior points of the grid (corners and edges lie on neighbours too).
        for i in 0..=n {
            for j in 0..=(n - i) {
                let k = n - i - j;
                let (a, b, c) = (
                    i as f64 + 1.0 / 3.0,
                    j as f64 + 1.0 / 3.0,
                    k as f64 + 1.0 / 3.0,
                );
                let sum = a + b + c;
                let p = (t[0] * a + t[1] * b + t[2] * c) / sum;
                out.push((p, self.owner(p)));
            }
        }
        out
    }
}

/// Who a point of the standing mesh belongs to.
#[derive(Clone, Copy)]
struct Sample {
    owner: usize,
    clear: bool,
}

/// A sample point every this far (m) across a triangle, at most this many steps along
/// an edge: a body's cell is never narrower than a stud bay.
const SAMPLE_SPACING: f64 = 0.25;
const MAX_SAMPLE_STEPS: usize = 12;
/// How many times a triangle is cut at most.
const MAX_CUTS: u32 = 16;
/// Planes this close (m) are one.
const PLANE_MERGE: f64 = 1e-4;
/// A plane must pass this far (m) inside a triangle to cut it.
const CUT_MARGIN: f64 = 1e-4;

/// A mesh being split by axis planes: its vertices grow as triangles are cut, the
/// point where a plane crosses an edge shared between the triangles either side.
struct Cutting {
    mesh: Baked,
    crossings: HashMap<(u32, u32, usize, u64), u32>,
}

impl Cutting {
    /// The vertex where the plane `axis = value` crosses the edge `a`–`b` at
    /// `k` from `a`.
    fn crossing(&mut self, a: u32, b: u32, axis: usize, value: f64, k: f64) -> u32 {
        let (key, k) = if a < b {
            ((a, b), k)
        } else {
            ((b, a), 1.0 - k)
        };
        let id = (key.0, key.1, axis, value.to_bits());
        if let Some(&v) = self.crossings.get(&id) {
            return v;
        }
        let (i, j) = (key.0 as usize, key.1 as usize);
        let m = &mut self.mesh;
        m.positions.push(m.positions[i].lerp(m.positions[j], k));
        m.normals.push(
            m.normals[i]
                .lerp(m.normals[j], k)
                .normalize_or(m.normals[i]),
        );
        m.colors.push(m.colors[i].lerp(m.colors[j], k));
        m.uvs.push(m.uvs[i].lerp(m.uvs[j], k));
        let v = (m.positions.len() - 1) as u32;
        self.crossings.insert(id, v);
        v
    }

    /// Triangle `tri` (texture `texture`) into `out` as (body, corners, texture), cut
    /// along the planes between the bodies it spans.
    fn split(
        &mut self,
        splitter: &Splitter,
        tri: [u32; 3],
        texture: u16,
        cuts: u32,
        out: &mut Vec<(usize, [u32; 3], u16)>,
    ) {
        let p = tri.map(|i| self.mesh.positions[i as usize]);
        let samples = splitter.samples(p);
        let mut clear = samples.iter().filter(|(_, sample)| sample.clear);
        let uniform = match clear.next() {
            Some((_, first)) => clear.all(|(_, sample)| sample.owner == first.owner),
            None => true,
        };
        if uniform || cuts >= MAX_CUTS {
            out.push((majority(&samples), tri, texture));
            return;
        }
        let local = p.map(|q| design_point(splitter.design, q));
        let local_samples: Vec<(DVec3, usize)> = samples
            .iter()
            .filter(|(_, sample)| sample.clear)
            .map(|&(q, sample)| (design_point(splitter.design, q), sample.owner))
            .collect();
        // The crossing plane that best parts the samples: fewest owners mixed on its
        // sides, then the one nearest the triangle's middle.
        let middle = (local[0] + local[1] + local[2]) / 3.0;
        let mut best: Option<(usize, f64, usize, f64)> = None;
        for axis in 0..3 {
            let low = local.iter().map(|q| q[axis]).fold(f64::INFINITY, f64::min);
            let high = local
                .iter()
                .map(|q| q[axis])
                .fold(f64::NEG_INFINITY, f64::max);
            for &value in &splitter.planes[axis] {
                if value <= low + CUT_MARGIN || value >= high - CUT_MARGIN {
                    continue;
                }
                let mixed = |below: bool| {
                    let mut owners: Vec<usize> = local_samples
                        .iter()
                        .filter(|(q, _)| (q[axis] < value) == below)
                        .map(|&(_, owner)| owner)
                        .collect();
                    owners.sort_unstable();
                    owners.dedup();
                    owners.len().saturating_sub(1)
                };
                let score = mixed(true) + mixed(false);
                let off = (middle[axis] - value).abs();
                if best.is_none_or(|(s, o, _, _)| score < s || (score == s && off < o)) {
                    best = Some((score, off, axis, value));
                }
            }
        }
        let Some((_, _, axis, value)) = best else {
            out.push((majority(&samples), tri, texture));
            return;
        };
        // Cut: one corner alone on one side, the other two on the other (a corner on
        // the plane goes with neither and makes two triangles).
        let d = local.map(|q| q[axis] - value);
        let lone = (0..3).find(|&i| {
            let (j, k) = ((i + 1) % 3, (i + 2) % 3);
            d[i] * d[j] < 0.0 && d[i] * d[k] < 0.0
        });
        match lone {
            Some(i) => {
                let (j, k) = ((i + 1) % 3, (i + 2) % 3);
                let (a, b, c) = (tri[i], tri[j], tri[k]);
                let ab = self.crossing(a, b, axis, value, d[i] / (d[i] - d[j]));
                let ac = self.crossing(a, c, axis, value, d[i] / (d[i] - d[k]));
                self.split(splitter, [a, ab, ac], texture, cuts + 1, out);
                self.split(splitter, [ab, b, c], texture, cuts + 1, out);
                self.split(splitter, [ab, c, ac], texture, cuts + 1, out);
            }
            None => {
                // A corner on the plane: cut the opposite edge.
                let Some(i) = (0..3).find(|&i| d[i].abs() <= CUT_MARGIN) else {
                    out.push((majority(&samples), tri, texture));
                    return;
                };
                let (j, k) = ((i + 1) % 3, (i + 2) % 3);
                let (a, b, c) = (tri[i], tri[j], tri[k]);
                let bc = self.crossing(b, c, axis, value, d[j] / (d[j] - d[k]));
                self.split(splitter, [a, b, bc], texture, cuts + 1, out);
                self.split(splitter, [a, bc, c], texture, cuts + 1, out);
            }
        }
    }
}

/// The owner most clear samples have (most samples, when none is clear), the lowest
/// among equals.
fn majority(samples: &[(DVec3, Sample)]) -> usize {
    let any_clear = samples.iter().any(|(_, sample)| sample.clear);
    let mut counts: Vec<(usize, usize)> = Vec::new();
    for &(_, sample) in samples
        .iter()
        .filter(|(_, sample)| sample.clear || !any_clear)
    {
        let owner = sample.owner;
        match counts.iter_mut().find(|(o, _)| *o == owner) {
            Some((_, n)) => *n += 1,
            None => counts.push((owner, 1)),
        }
    }
    counts
        .iter()
        .max_by(|a, b| a.1.cmp(&b.1).then(b.0.cmp(&a.0)))
        .map_or(0, |&(owner, _)| owner)
}

/// The design-frame planes along the edges of `units`' cells, and the plinth's top.
fn cell_planes(design: &HouseDesign, layout: &Structure, units: &[usize]) -> [Vec<f64>; 3] {
    let mut planes: [Vec<f64>; 3] = Default::default();
    // A cell edge at `b` along the plane axis `axis` (a unit vector square to the
    // build frame) from `origin`.
    let mut add = |origin: DVec3, axis: DVec3, b: f64| {
        if b.abs() >= FAR_CELL {
            return;
        }
        let Some(a) = (0..3).find(|&a| axis[a].abs() > 0.999) else {
            return;
        };
        planes[a].push(origin[a] + axis[a] * b);
    };
    for &unit in units {
        for cell in &layout.part(unit).house().cells {
            let plane = part_plane(design, cell.part);
            for b in [cell.min.x, cell.max.x] {
                add(plane.origin, plane.s, b);
            }
            for b in [cell.min.y, cell.max.y] {
                add(plane.origin, plane.t, b);
            }
        }
    }
    planes[1].push(design.roof().plinth + PLINTH_MARGIN);
    for axis in &mut planes {
        axis.sort_by(f64::total_cmp);
        axis.dedup_by(|a, b| (*a - *b).abs() < PLANE_MERGE);
    }
    planes
}

/// Cell edges this far (m) or further out are a part's open outer edge, not a cut.
const FAR_CELL: f64 = 20.0;

/// The ground floor's boards of the cottage for `def`, which its ruin shows (cover
/// frame).
fn floor(baker: &mut Baker, def: &CoverDef, design: &HouseDesign, layout: &Structure) -> Baked {
    let broken = PartSet::from_indices(
        (0..layout.parts.len()).filter(|&index| !layout.parts[index].footing),
    );
    let mut group = Node::default();
    structural_house(
        &mut group,
        def.x,
        def.z,
        def.w,
        def.d,
        def.h,
        def.house_plan,
        &broken,
    );
    let mut mesh = Baked::default();
    baker.bake_into(&group, DMat4::IDENTITY, &mut mesh, &|_| false);
    let (half_w, half_d) = (design.w / 2.0 - WALL_DEPTH, design.d / 2.0 - WALL_DEPTH);
    mesh.filter(|c: DVec3| {
        let local = design_point(design, c);
        local.y <= FLOOR_TOP && local.x.abs() < half_w && local.z.abs() < half_d
    })
}

/// Splits the house cover `def`'s standing mesh `mesh` (cover frame) by body in place:
/// its triangles are cut where they span bodies and ordered by body, the ruin's
/// first, with the ground floor's boards added to the ruin.
pub fn split_house(baker: &mut Baker, def: &CoverDef, mesh: &mut Baked) -> HouseSplit {
    let design = HouseDesign::for_cover(def.x, def.z, def.w, def.d, def.h, def.house_plan);
    let layout = shared_house_structure(&design);
    let debris = HouseDebris::new(layout.clone(), def.x, def.z);
    let (fine, coarse) = landings(&layout);
    let coarse_of = |unit: usize| {
        let sheet = sheet_of(&layout, unit);
        coarse
            .iter()
            .position(|body| body.contains(unit) || body.contains(sheet))
            .map_or(0, |at| at + 1)
    };
    let mut bodies = Vec::new();
    for parts in &fine {
        // The rooms (attic floor, partition) are not drawn in a standing house: what
        // its mesh has is the walls, roof and chimney.
        let drawn = PartSet::from_indices(parts.iter().filter(|&unit| {
            !matches!(
                layout.part(unit).house().kind,
                PartKind::Floor | PartKind::Partition
            )
        }));
        if drawn.is_empty() {
            continue;
        }
        let mut cut = Baked::default();
        baker.bake_into(&debris.body(&drawn), DMat4::IDENTITY, &mut cut, &|_| false);
        if cut.triangle_count() == 0 {
            continue;
        }
        let first = parts.iter().next().unwrap_or(0);
        let all = |breaking: Breaking| {
            parts
                .iter()
                .all(|unit| layout.part(unit).material.breaking == breaking)
        };
        bodies.push(Body {
            first,
            upright: parts.iter().all(|unit| layout.part(unit).upright),
            brick: all(Breaking::Bricks),
            glass: all(Breaking::Glass),
            coarse: coarse_of(first),
            mesh: cut,
        });
    }
    let units: Vec<usize> = fine.iter().flat_map(|parts| parts.iter()).collect();
    let splitter = Splitter {
        design: &design,
        index: Index::new(&bodies),
        plinth: design.roof().plinth,
        planes: cell_planes(&design, &layout, &units),
    };
    let mut halving = Cutting {
        mesh: std::mem::take(mesh),
        crossings: HashMap::new(),
    };
    let triangles: Vec<([u32; 3], u16)> = halving
        .mesh
        .indices
        .as_chunks::<3>()
        .0
        .iter()
        .zip(&halving.mesh.textures)
        .map(|(tri, &texture)| ([tri[0], tri[1], tri[2]], texture))
        .collect();
    let mut owned = Vec::with_capacity(triangles.len());
    for (tri, texture) in triangles {
        halving.split(&splitter, tri, texture, 0, &mut owned);
    }
    // The floor's boards join the ruin.
    let floor = floor(baker, def, &design, &layout);
    let base = halving.mesh.positions.len() as u32;
    halving.mesh.positions.extend(&floor.positions);
    halving.mesh.normals.extend(&floor.normals);
    halving.mesh.colors.extend(&floor.colors);
    halving.mesh.uvs.extend(&floor.uvs);
    for (tri, &texture) in floor.indices.as_chunks::<3>().0.iter().zip(&floor.textures) {
        owned.push((0, [tri[0] + base, tri[1] + base, tri[2] + base], texture));
    }
    // By body, stably: each body a run of every texture's triangles.
    owned.sort_by_key(|(body, _, _)| *body);
    let mut split = halving.mesh;
    split.indices = owned.iter().flat_map(|(_, tri, _)| *tri).collect();
    split.textures = owned.iter().map(|(_, _, texture)| *texture).collect();
    let owners: Vec<usize> = owned.iter().map(|(body, _, _)| *body).collect();
    let runs = chunk_runs(&split, &owners);
    // `RUIN_PREVIEW=<dir>` draws each split house to check the bodies by eye.
    if let Ok(dir) = std::env::var("RUIN_PREVIEW") {
        preview(Path::new(&dir), def, &split, &owners);
    }
    *mesh = split;
    let entries = bodies
        .iter()
        .map(|body| {
            let mut entry = format!("{{ first = {}, coarse = {}", body.first, body.coarse);
            for (flag, name) in [
                (body.upright, "upright"),
                (body.brick, "brick"),
                (body.glass, "glass"),
            ] {
                if flag {
                    write!(entry, ", {name} = true").unwrap();
                }
            }
            entry.push_str(" }");
            entry
        })
        .collect();
    let scale = design.scale();
    HouseSplit {
        bodies: entries,
        runs,
        plinth: [
            design.yaw(),
            design.w * scale,
            design.d * scale,
            design.roof().plinth * scale,
        ],
    }
}

/// The runs of bodies in each chunk `Baked::chunks` cuts `mesh` into, as (body,
/// count): the same walk over textures in first-seen order and their triangles in
/// order, starting a chunk where it does.
fn chunk_runs(mesh: &Baked, owners: &[usize]) -> Vec<Vec<(usize, usize)>> {
    let mut textures: Vec<u16> = Vec::new();
    for &texture in &mesh.textures {
        if !textures.contains(&texture) {
            textures.push(texture);
        }
    }
    let mut out = Vec::new();
    for texture in textures {
        let mut runs: Vec<(usize, usize)> = Vec::new();
        let (mut triangles, mut vertices) = (0usize, std::collections::HashSet::new());
        for (t, tri) in mesh.indices.as_chunks::<3>().0.iter().enumerate() {
            if mesh.textures[t] != texture {
                continue;
            }
            if triangles >= MAX_TRIANGLES || vertices.len() + 3 > 65535 {
                out.push(std::mem::take(&mut runs));
                triangles = 0;
                vertices.clear();
            }
            vertices.extend(tri.iter().copied());
            triangles += 1;
            match runs.last_mut() {
                Some((body, count)) if *body == owners[t] => *count += 1,
                _ => runs.push((owners[t], 1)),
            }
        }
        if !runs.is_empty() {
            out.push(runs);
        }
    }
    out
}

/// Writes `Ruins_<map>.luau`: by cover index, each split house's bodies and the runs
/// of its model's chunks.
pub fn write(dir: &Path, map: &str, houses: &[(usize, HouseSplit)]) {
    let path = dir.join(format!("Ruins_{map}.luau"));
    if houses.is_empty() {
        let _ = std::fs::remove_file(&path);
        return;
    }
    let mut out = format!(
        "--!strict\n\
         -- GENERATED by roblox/tools/export-levels (ruins.rs): do not edit.\n\
         -- {map}'s houses as they come apart, by cover index: the bodies each one's parts\n\
         -- fall as (the original's landing of a cottage's falls), and for each chunk of\n\
         -- its model in Cover_{map} the runs of its triangles by body, as (body, count)\n\
         -- pairs; body 0 is the ruin that stays (plinth, floor, yard). A body's `first`\n\
         -- is its lowest part (its lifetime's stagger), `coarse` the coarse landing's body\n\
         -- it lands whole with when the debris budget is short; `upright` bodies tip out\n\
         -- over their foot, `glass` shatters rather than falls. `plinth` is the plinth's\n\
         -- box in the cover's frame (turn about Y, then width, depth and height in metres,\n\
         -- standing on the ground at its centre), which the fallen pieces land on.\n\n\
         return {{\n"
    );
    for (index, house) in houses {
        writeln!(out, "\t[{}] = {{\n\t\tbodies = {{", index + 1).unwrap();
        for body in &house.bodies {
            writeln!(out, "\t\t\t{body},").unwrap();
        }
        out.push_str("\t\t},\n\t\truns = {\n");
        for runs in &house.runs {
            out.push_str("\t\t\t{");
            for (body, count) in runs {
                write!(out, " {body}, {count},").unwrap();
            }
            out.push_str(" },\n");
        }
        let [yaw, w, d, h] = house.plinth;
        writeln!(
            out,
            "\t\t}},\n\t\tplinth = {{ turn = {yaw:.6}, w = {w:.4}, d = {d:.4}, h = {h:.4} }},\n\t}},"
        )
        .unwrap();
    }
    out.push_str("}\n");
    std::fs::write(path, out).unwrap();
}

/// Debug: four oblique views of a split house, each body a flat colour (the ruin grey),
/// shaded by facing, as `<dir>/house_<x>_<z>.png`.
fn preview(dir: &Path, def: &CoverDef, mesh: &Baked, owners: &[usize]) {
    const SIZE: usize = 360;
    let mut image = image::RgbImage::new((SIZE * 2) as u32, (SIZE * 2) as u32);
    let palette = |body: usize| -> DVec3 {
        if body == 0 {
            return DVec3::splat(0.45);
        }
        let h = (body as f64 * 0.618_034).fract() * 6.0;
        let x = 1.0 - (h % 2.0 - 1.0).abs();
        let (r, g, b) = match h as u32 {
            0 => (1.0, x, 0.0),
            1 => (x, 1.0, 0.0),
            2 => (0.0, 1.0, x),
            3 => (0.0, x, 1.0),
            4 => (x, 0.0, 1.0),
            _ => (1.0, 0.0, x),
        };
        DVec3::new(r, g, b) * 0.8 + 0.2
    };
    let reach = mesh
        .positions
        .iter()
        .fold(0.0f64, |m, p| m.max(p.x.abs()).max(p.z.abs()).max(p.y));
    let light = DVec3::new(0.4, 0.8, 0.3).normalize();
    for view in 0..4 {
        let yaw = std::f64::consts::FRAC_PI_4 + view as f64 * std::f64::consts::FRAC_PI_2;
        let pitch: f64 = 0.6;
        let (sy, cy) = yaw.sin_cos();
        let (sp, cp) = pitch.sin_cos();
        let project = |p: DVec3| {
            let x = p.x * cy - p.z * sy;
            let z = p.x * sy + p.z * cy;
            let y = p.y * cp - z * sp;
            let depth = p.y * sp + z * cp;
            let scale = SIZE as f64 / (2.4 * reach);
            (
                SIZE as f64 / 2.0 + x * scale,
                SIZE as f64 * 0.6 - y * scale,
                depth,
            )
        };
        let mut depth = vec![f64::NEG_INFINITY; SIZE * SIZE];
        let (ox, oy) = ((view % 2) * SIZE, (view / 2) * SIZE);
        for (t, tri) in mesh.indices.as_chunks::<3>().0.iter().enumerate() {
            let p = [0, 1, 2].map(|k| mesh.positions[tri[k] as usize]);
            let normal = (p[1] - p[0]).cross(p[2] - p[0]).normalize_or_zero();
            let shade = 0.35 + 0.65 * normal.dot(light).abs();
            let color = palette(owners[t]) * shade;
            let q = p.map(project);
            let (x0, x1) = (
                q.iter().map(|v| v.0).fold(f64::INFINITY, f64::min),
                q.iter().map(|v| v.0).fold(f64::NEG_INFINITY, f64::max),
            );
            let (y0, y1) = (
                q.iter().map(|v| v.1).fold(f64::INFINITY, f64::min),
                q.iter().map(|v| v.1).fold(f64::NEG_INFINITY, f64::max),
            );
            let area =
                (q[1].0 - q[0].0) * (q[2].1 - q[0].1) - (q[2].0 - q[0].0) * (q[1].1 - q[0].1);
            if area.abs() < 1e-9 {
                continue;
            }
            for y in (y0.floor().max(0.0) as usize)..=(y1.ceil().min(SIZE as f64 - 1.0) as usize) {
                for x in
                    (x0.floor().max(0.0) as usize)..=(x1.ceil().min(SIZE as f64 - 1.0) as usize)
                {
                    let (px, py) = (x as f64 + 0.5, y as f64 + 0.5);
                    let w0 = ((q[1].0 - px) * (q[2].1 - py) - (q[2].0 - px) * (q[1].1 - py)) / area;
                    let w1 = ((q[2].0 - px) * (q[0].1 - py) - (q[0].0 - px) * (q[2].1 - py)) / area;
                    let w2 = 1.0 - w0 - w1;
                    if w0 < 0.0 || w1 < 0.0 || w2 < 0.0 {
                        continue;
                    }
                    let d = w0 * q[0].2 + w1 * q[1].2 + w2 * q[2].2;
                    if d > depth[y * SIZE + x] {
                        depth[y * SIZE + x] = d;
                        let c = color.clamp(DVec3::ZERO, DVec3::ONE) * 255.0;
                        image.put_pixel(
                            (ox + x) as u32,
                            (oy + y) as u32,
                            image::Rgb([c.x as u8, c.y as u8, c.z as u8]),
                        );
                    }
                }
            }
        }
    }
    let _ = std::fs::create_dir_all(dir);
    image
        .save(dir.join(format!("house_{}_{}.png", def.x.round(), def.z.round())))
        .unwrap();
}

#[cfg(test)]
mod tests {
    use super::*;
    use glam::DVec2;

    #[test]
    fn distance_to_a_triangle() {
        let t = [DVec3::ZERO, DVec3::X, DVec3::Z];
        assert!((point_triangle_distance(DVec3::new(0.2, 1.0, 0.2), &t) - 1.0).abs() < 1e-12);
        assert!((point_triangle_distance(DVec3::new(-1.0, 0.0, 0.0), &t) - 1.0).abs() < 1e-12);
        assert!(
            (point_triangle_distance(DVec3::new(1.0, 0.0, 1.0), &t) - 0.5f64.sqrt()).abs() < 1e-12
        );
    }

    #[test]
    fn runs_follow_the_chunks() {
        let mut mesh = Baked::default();
        for i in 0..6u32 {
            mesh.positions.extend([DVec3::ZERO; 3]);
            mesh.normals.extend([DVec3::Y; 3]);
            mesh.colors.extend([DVec3::ONE; 3]);
            mesh.uvs.extend([DVec2::ZERO; 3]);
            mesh.indices.extend([i * 3, i * 3 + 1, i * 3 + 2]);
            mesh.textures.push(if i % 2 == 0 { 0 } else { 3 });
        }
        let owners = [0, 0, 1, 1, 1, 2];
        let runs = chunk_runs(&mesh, &owners);
        // Texture 0 first (triangles 0, 2, 4), then texture 3 (1, 3, 5).
        assert_eq!(
            runs,
            vec![vec![(0, 1), (1, 2)], vec![(0, 1), (1, 1), (2, 1)]]
        );
        let chunks = mesh.chunks(MAX_TRIANGLES);
        assert_eq!(chunks.len(), runs.len());
        for (chunk, runs) in chunks.iter().zip(&runs) {
            assert_eq!(
                chunk.triangle_count(),
                runs.iter().map(|r| r.1).sum::<usize>()
            );
        }
    }
}
