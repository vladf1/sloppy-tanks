//! Port of `quarry-surfaces.ts`: the layered sandstone material, ledge rocks,
//! merged rubble and the feathered sand footings around rock cover. The shading
//! is the renderer's ([`effects_scenery::SANDSTONE`], [`effects_scenery::SAND_DRIFT`]).

use std::collections::HashMap;
use std::f64::consts::PI;
use std::sync::{Arc, OnceLock};

use glam::DVec3;

use crate::geometry::math::{compose, quat_from_euler, transform_point};
use crate::geometry::{Mesh, icosahedron_geometry, octahedron_geometry, widen};
use crate::scene::{Effect, Material, Node, TextureRef, Wrap};

use super::effects_scenery::{GRIT, QUARRY_ROCK_RELIEF, ROCK_RELIEF, SAND_DRIFT, SANDSTONE, SOIL};
use super::model_primitives::{Cache, shadowed};
use super::quarry_terrain::{quarry_grit_texture, quarry_soil_texture};
use crate::sim::math::Random;
use crate::sim::quarry_rock_shape::quarry_rock_shape;

pub const SANDSTONE_TEXTURE: &str = "textures/quarry/sandstone.webp";
/// Normals crease above this angle, keeping ledges sharp and shoulders round.
const ROCK_CREASE: f64 = PI / 5.0;

/// `sandstoneMaterial()`: one shared material for every rock, bench and rubble
/// mesh. `map` is the sandstone photo the effect samples triplanar in world space.
pub fn sandstone_material() -> Arc<Material> {
    static MATERIAL: crate::models::shared_values::SharedOnce<Material> =
        crate::models::shared_values::SharedOnce::new("quarry_surfaces::sandstone_material");
    MATERIAL
        .get_or_init(|| {
            Arc::new(Material {
                map: Some(TextureRef {
                    wrap: Wrap::Mirror,
                    anisotropy: 4,
                    ..TextureRef::file(SANDSTONE_TEXTURE)
                }),
                vertex_colors: true,
                effect: Effect::Custom {
                    name: SANDSTONE,
                    params: Vec::new(),
                },
                extra_textures: vec![
                    (SOIL, quarry_soil_texture()),
                    (GRIT, quarry_grit_texture()),
                    (ROCK_RELIEF, rock_relief_texture()),
                ],
                ..Material::standard(0xffffff, 0.0, 0.95)
            })
        })
        .clone()
}

/// The arena rocks' baked relief: data, not colour, repeating.
fn rock_relief_texture() -> TextureRef {
    TextureRef {
        wrap: Wrap::Repeat,
        srgb: false,
        flip_y: false,
        anisotropy: 4,
        ..TextureRef::generated(QUARRY_ROCK_RELIEF)
    }
}

/// Quarried rocks by size, variant and what they stand on.
static ROCKS: Cache<([u64; 3], u32, RockSetting), Mesh> = Cache::new("quarry_surfaces::ROCKS");
/// Sand skirts of rocks by footprint and variant.
static SKIRTS: Cache<([u64; 2], u32), Mesh> = Cache::new("quarry_surfaces::SKIRTS");

/// Collision ring levels of `quarry_rock_shape`, toe to cap rim, and its sides.
const SHAPE_LEVELS: [f64; 7] = [0.0, 0.07, 0.28, 0.44, 0.72, 0.88, 1.0];
const SHAPE_SIDES: usize = 16;
/// Target thickness of one massive sandstone bed, in metres.
const BED_THICKNESS: f64 = 1.25;
/// Target width of one column of the eroded face, in metres.
const COLUMN_WIDTH: f64 = 1.0;
/// The face beds climb to this fraction of the collision levels; the rounded
/// shoulder above leans back to the cap.
const FACE_TOP: f64 = 0.88;
/// How far, as a fraction of the face, a block's partings step up or down from
/// its neighbours'.
const BED_STEP: f64 = 0.045;
/// Rocks narrower than this, in metres, are boulders: one or two beds, no kit.
const BOULDER_SPAN: f64 = 3.0;
/// Added to `uv.y` (wear) on a sawn, drilled face, for the shader's drill
/// traces. A vertex attribute would keep the rock from merging with its footing.
pub(super) const SAWN: f64 = 3.0;
/// Added to `uv.y` (wear) on a loose stone (scree, spoil, chips), which the
/// shader settles into the floor's value instead of shading as an outcrop's foot.
const LOOSE: f32 = 6.0;
/// `uv.y` of the sand skirt the shader shades as the floor around it.
pub(super) const SKIRT: f64 = -3.0;

/// How a bed weathers: hard caprock juts out as a ledge over an undercut, soft
/// beds recess between them.
#[derive(Clone, Copy, PartialEq)]
pub enum Bed {
    Hard,
    Medium,
    Soft,
}

/// Rows of one bed, bottom to top: (fraction of the bed, outward offset in
/// units of the rock's relief, wear). Wear is the shader's chipped-edge (+1)
/// or cavity (-1) term, carried in `uv.y`.
pub fn bed_rows(bed: Bed) -> [(f64, f64, f64); 4] {
    match bed {
        Bed::Hard => [
            (0.0, -0.55, -1.0),
            (0.22, 0.85, 0.0),
            (0.78, 1.0, 0.25),
            (1.0, 0.72, 1.0),
        ],
        Bed::Medium => [
            (0.0, -0.25, -0.6),
            (0.2, 0.15, 0.0),
            (0.8, 0.25, 0.1),
            (1.0, 0.1, 0.6),
        ],
        Bed::Soft => [
            (0.0, -0.65, -0.7),
            (0.25, -0.5, -0.35),
            (0.75, -0.45, -0.3),
            (1.0, -0.55, -0.2),
        ],
    }
}

/// The quarried-sandstone kits the outcrops are cut from. Every kit keeps to its
/// collision shape; they differ in how the beds part and the blocks break.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Kit {
    /// Massive beds with one face sawn flat and drilled when the block was cut.
    Sawn,
    /// Blocks parted by deep joints, standing at different heights.
    Split,
    /// A hard caprock overhanging softer, undercut beds.
    Capped,
    /// Beds dipping across the block, one corner broken away onto the sand.
    Tilted,
}

fn rock_kit(variant: u32) -> Kit {
    match (variant / 3) % 4 {
        0 => Kit::Sawn,
        1 => Kit::Split,
        2 => Kit::Capped,
        _ => Kit::Tilted,
    }
}

/// How one bed of an outcrop's face weathers.
#[derive(Clone, Copy, PartialEq)]
enum Course {
    /// Thick, massive sandstone: near-vertical, a parting notch at its base and a
    /// rounded lip.
    Massive,
    /// Soft, thin-bedded stone recessed under the beds above.
    Recessed,
    /// Hard caprock jutting out over an undercut.
    Caprock,
}

/// Rows of one course, bottom to top: (fraction of the bed, outward offset in
/// relief units, wear).
fn course_rows(course: Course) -> [(f64, f64, f64); 4] {
    match course {
        Course::Massive => [
            (0.0, -0.7, -0.9),
            (0.07, 0.1, -0.1),
            (0.84, 0.3, 0.15),
            (1.0, 0.0, 0.85),
        ],
        Course::Recessed => [
            (0.0, -0.6, -0.6),
            (0.3, -0.85, -0.5),
            (0.75, -0.8, -0.45),
            (1.0, -0.6, -0.3),
        ],
        Course::Caprock => [
            (0.0, -0.6, -1.0),
            (0.1, 1.05, 0.0),
            (0.86, 1.2, 0.2),
            (1.0, 0.8, 1.0),
        ],
    }
}

/// `sandstoneRock(w, h, d, variant)`: a quarried sandstone outcrop around the
/// collision shape (`quarry_rock_shape`), from one of four kits (sawn and
/// drilled, split by joints, caprocked, tilted). A few massive beds part along
/// thin notches; vertical joints break them into blocks that stand proud, sit
/// back and top out at their own heights; corners are chipped and the fallen
/// pieces lie at the toe with the scree, on a sand skirt shaded like the floor.
/// `uv.x` names each bed for the shader's strata palette and `uv.y` carries the
/// chipped-edge/cavity wear, plus `SAWN` on sawn faces.
pub fn sandstone_rock(w: f64, h: f64, d: f64, variant: u32, setting: RockSetting) -> Node {
    shadowed(
        sandstone_rock_mesh(w, h, d, variant, setting),
        sandstone_material(),
    )
}

/// What a sandstone rock stands on, which decides where its scree rests.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum RockSetting {
    /// Bare ground level with the rock's base.
    Ground,
    /// Its own sand skirt ([`sandstone_footing_height`]; cover rocks).
    Drift,
    /// Another rock: a slab with no scree or skirt, since stones shed around its
    /// toe would hang in the air, and an undercut base ([`STACKED_UNDERCUT`]) so
    /// that toe fits on the lower rock's cap while its upper beds jut out.
    Stacked,
}

/// The toe outline of a [`sandstone_rock`], in the rock's own space: where it
/// meets what it stands on.
pub fn sandstone_rock_toe(
    w: f64,
    h: f64,
    d: f64,
    variant: u32,
    setting: RockSetting,
) -> Vec<DVec3> {
    let mut grid = rock_grid(w, h, d, variant, setting);
    grid.truncate(SHAPE_SIDES);
    grid
}

/// The cached mesh of a [`sandstone_rock`].
pub fn sandstone_rock_mesh(
    w: f64,
    h: f64,
    d: f64,
    variant: u32,
    setting: RockSetting,
) -> Arc<Mesh> {
    let key = ([w, h, d].map(f64::to_bits), variant, setting);
    ROCKS.get_or_insert(key, || quarried_rock(w, h, d, variant, setting))
}

/// How far a stacked slab's lowest collision rings are drawn in toward its axis,
/// toe first: an undercut soft base under the jutting beds above.
const STACKED_UNDERCUT: [f64; 4] = [0.64, 0.68, 0.88, 0.97];

/// The collision shape's rings (`SHAPE_SIDES` points each, toe first) and its cap
/// centre last; a stacked slab's lowest rings are undercut.
fn rock_grid(w: f64, h: f64, d: f64, variant: u32, setting: RockSetting) -> Vec<DVec3> {
    let shape = quarry_rock_shape(w, h, d, variant);
    let mut grid: Vec<DVec3> = shape
        .positions
        .as_chunks::<3>()
        .0
        .iter()
        .map(|p| widen(*p))
        .collect();
    if setting == RockSetting::Stacked {
        for (ring, scale) in STACKED_UNDERCUT.into_iter().enumerate() {
            for p in &mut grid[ring * SHAPE_SIDES..(ring + 1) * SHAPE_SIDES] {
                p.x *= scale;
                p.z *= scale;
            }
        }
    }
    grid
}

fn quarried_rock(w: f64, h: f64, d: f64, variant: u32, setting: RockSetting) -> Mesh {
    let grid = rock_grid(w, h, d, variant, setting);
    let center = grid[grid.len() - 1];
    let mut rng = Random::new(812.0 + f64::from(variant) * 7.0 + 0.5);
    let outcrop = w.max(d) >= BOULDER_SPAN;
    let kit = rock_kit(variant);
    let perimeter: f64 = (0..SHAPE_SIDES)
        .map(|s| grid[SHAPE_SIDES + s].distance(grid[SHAPE_SIDES + (s + 1) % SHAPE_SIDES]))
        .sum();
    let split = ((perimeter / SHAPE_SIDES as f64 / COLUMN_WIDTH).round() as usize).clamp(1, 3);
    let columns = SHAPE_SIDES * split;
    // A point of the collision surface at a column and a level fraction.
    let surface = |column: usize, t: f64| -> DVec3 {
        let t = t.clamp(0.0, 1.0);
        let ring = SHAPE_LEVELS
            .windows(2)
            .position(|pair| t <= pair[1])
            .unwrap_or(SHAPE_LEVELS.len() - 2);
        let f = ((t - SHAPE_LEVELS[ring]) / (SHAPE_LEVELS[ring + 1] - SHAPE_LEVELS[ring]))
            .clamp(0.0, 1.0);
        let side = column / split;
        let along = (column % split) as f64 / split as f64;
        let point = |ring: usize| {
            let a = grid[ring * SHAPE_SIDES + side];
            let b = grid[ring * SHAPE_SIDES + (side + 1) % SHAPE_SIDES];
            a + (b - a) * along
        };
        point(ring) + (point(ring + 1) - point(ring)) * f
    };
    // Horizontal outward normal of each column, from the outline at mid height.
    let outward: Vec<DVec3> = (0..columns)
        .map(|c| {
            let before = surface((c + columns - 1) % columns, 0.4);
            let after = surface((c + 1) % columns, 0.4);
            let tangent = after - before;
            let mut n = DVec3::new(tangent.z, 0.0, -tangent.x).normalize_or_zero();
            let here = surface(c, 0.4);
            if n.dot(DVec3::new(here.x, 0.0, here.z)) < 0.0 {
                n = -n;
            }
            n
        })
        .collect();
    // Outcrops weather deeper than boulders: ledges jut and undercuts bite.
    let relief = if outcrop {
        (0.08 * h.min(w.min(d))).clamp(0.03, 0.36)
    } else {
        (0.065 * h.min(w.min(d))).clamp(0.03, 0.3)
    };

    // Courses: a few massive beds with thin partings; the kits vary the stack.
    let face_top = if outcrop { FACE_TOP } else { 1.0 };
    let beds = ((h * face_top / BED_THICKNESS).round() as usize).clamp(1, 4);
    let mut courses: Vec<(f64, Course)> = (0..beds)
        .map(|_| {
            // Thin flaggy beds between thick massive ones, never a stack of
            // equal slabs.
            let weight = if rng.next() < 0.3 {
                rng.range(0.28, 0.55)
            } else {
                rng.range(0.9, 2.1)
            };
            (weight, Course::Massive)
        })
        .collect();
    if outcrop {
        match kit {
            Kit::Capped => {
                // Soft beds undercut beneath a thick caprock.
                courses = vec![
                    (rng.range(0.9, 1.2), Course::Recessed),
                    (rng.range(0.25, 0.4), Course::Recessed),
                    (rng.range(0.8, 1.1), Course::Massive),
                    (rng.range(0.7, 0.9), Course::Caprock),
                ];
            }
            Kit::Split | Kit::Tilted | Kit::Sawn => {
                // A thin recessive parting somewhere in the middle of the stack.
                if beds >= 2 {
                    let at = 1 + (rng.next() * (beds - 1) as f64) as usize;
                    courses.insert(at, (rng.range(0.18, 0.3), Course::Recessed));
                }
                // Some outcrops keep a harder bed on top, jutting over the
                // softer stone it shelters.
                if kit != Kit::Sawn && beds >= 2 && rng.next() < 0.6 {
                    let last = courses.len() - 1;
                    courses[last].1 = Course::Caprock;
                    courses[last].0 *= 0.7;
                }
            }
        }
    }
    let total: f64 = courses.iter().map(|(weight, _)| weight).sum();
    let mut boundaries = vec![0.0];
    for (weight, _) in &courses {
        boundaries.push(boundaries.last().unwrap() + weight / total * face_top);
    }
    // Tilted beds: the partings dip across the block.
    let dip = if outcrop && kit == Kit::Tilted {
        let angle = rng.range(0.0, PI * 2.0);
        DVec3::new(angle.cos(), 0.0, angle.sin()) * rng.range(0.06, 0.1)
    } else {
        DVec3::ZERO
    };
    let extent = w.max(d) / 2.0;
    let origin = DVec3::new(center.x, 0.0, center.z);

    // Joint planes: a systematic set of near-parallel joints cuts across the long
    // axis and splits the caprock into slabs. Each joint is snapped to the outline
    // columns it leaves by, so slabs, faces and the notches down them share
    // vertices and no gap opens where they meet.
    let top_ring: Vec<DVec3> = (0..columns).map(|c| surface(c, FACE_TOP)).collect();
    let mut joint_ends: Vec<(usize, usize)> = Vec::new();
    if outcrop {
        let long_axis = if w >= d { DVec3::X } else { DVec3::Z };
        let long = w.max(d);
        let count = if kit == Kit::Split {
            ((long / 4.0).round() as usize).clamp(2, 3)
        } else {
            ((long / 5.0).round() as usize).clamp(1, 3)
        };
        let set_angle = rng.range(-0.25, 0.25);
        for i in 0..count {
            let spacing = long / (count + 1) as f64;
            let s = -long / 2.0 + spacing * (i + 1) as f64 + rng.range(-0.3, 0.3) * spacing;
            let angle = set_angle + rng.range(-0.3, 0.3);
            let (sin, cos) = angle.sin_cos();
            let normal = DVec3::new(
                long_axis.x * cos - long_axis.z * sin,
                0.0,
                long_axis.x * sin + long_axis.z * cos,
            );
            let side = |c: usize| (top_ring[c] - origin).dot(normal) - s;
            let mut ends = Vec::new();
            for c in 0..columns {
                let n = (c + 1) % columns;
                let (a, b) = (side(c), side(n));
                if (a < 0.0) != (b < 0.0) {
                    ends.push(if a.abs() <= b.abs() { c } else { n });
                }
            }
            let clear = |e: usize| {
                joint_ends.iter().all(|&(a, b)| {
                    [a, b].iter().all(|&o| {
                        let gap = (e as isize - o as isize).rem_euclid(columns as isize);
                        gap.min(columns as isize - gap) >= 2
                    })
                })
            };
            if let [a, b] = ends[..]
                && a != b
                && clear(a)
                && clear(b)
            {
                joint_ends.push((a.min(b), a.max(b)));
            }
        }
    }
    let joint_column = |c: usize| joint_ends.iter().any(|&(a, b)| a == c || b == c);

    // Slabs: each outline segment (column c to c + 1) belongs to the slab on its
    // side of every joint.
    let joint_lines: Vec<(DVec3, DVec3)> = joint_ends
        .iter()
        .map(|&(a, b)| {
            let along = top_ring[b] - top_ring[a];
            (
                top_ring[a],
                DVec3::new(-along.z, 0.0, along.x).normalize_or_zero(),
            )
        })
        .collect();
    let slab_of_point = |p: DVec3| -> usize {
        joint_lines
            .iter()
            .enumerate()
            .map(|(i, &(at, normal))| usize::from((p - at).dot(normal) > 0.0) << i)
            .sum()
    };
    let segment_slab: Vec<usize> = (0..columns)
        .map(|c| slab_of_point((top_ring[c] + top_ring[(c + 1) % columns]) * 0.5))
        .collect();
    let slab_ids: Vec<usize> = {
        let mut ids = segment_slab.clone();
        ids.sort_unstable();
        ids.dedup();
        ids
    };
    let slab_count = slab_ids.iter().max().map_or(1, |&m| m + 1);

    // Each slab's top is a plane: its own height, tipped a few degrees, so the
    // slabs catch the light differently and step up or down at every joint.
    let mut slab_base = vec![0.0f64; slab_count];
    let mut slab_tilt = vec![DVec3::ZERO; slab_count];
    let mut slab_anchor = vec![origin; slab_count];
    let plane = |base: &[f64], tilt: &[DVec3], anchor: &[DVec3], slab: usize, p: DVec3| {
        base[slab] + tilt[slab].dot(DVec3::new(p.x, 0.0, p.z) - anchor[slab])
    };
    {
        let tilt_limit = if outcrop { 0.035 } else { 0.03 };
        for &slab in &slab_ids {
            let members: Vec<usize> = (0..columns).filter(|&c| segment_slab[c] == slab).collect();
            let crown =
                members.iter().map(|&c| surface(c, 1.0).y).sum::<f64>() / members.len() as f64;
            let anchor = members.iter().map(|&c| top_ring[c]).sum::<DVec3>() / members.len() as f64;
            slab_anchor[slab] = DVec3::new(anchor.x, 0.0, anchor.z);
            slab_tilt[slab] = DVec3::new(
                rng.range(-tilt_limit, tilt_limit),
                0.0,
                rng.range(-tilt_limit, tilt_limit),
            );
            slab_base[slab] = crown * rng.range(0.955, 0.985);
        }
        // Step every joint by at least `step` at both of its ends.
        // Low steps: one caprock broken along its joints, not a stack of plates.
        let step = h * if kit == Kit::Split { 0.05 } else { 0.035 };
        // A slab lowered for one joint can close another: settle a few times.
        for &(a, b) in joint_ends.iter().cycle().take(joint_ends.len() * 3) {
            let left = segment_slab[(a + columns - 1) % columns];
            let right = segment_slab[a];
            let (low, high) = if slab_base[left] <= slab_base[right] {
                (left, right)
            } else {
                (right, left)
            };
            let gap = [top_ring[a], top_ring[b]]
                .iter()
                .map(|&e| {
                    plane(&slab_base, &slab_tilt, &slab_anchor, high, e)
                        - plane(&slab_base, &slab_tilt, &slab_anchor, low, e)
                })
                .fold(f64::INFINITY, f64::min);
            if gap < step {
                slab_base[low] -= step - gap;
            }
        }
    }
    let slab_height = |slab: usize, p: DVec3| plane(&slab_base, &slab_tilt, &slab_anchor, slab, p);

    // Blocks down the faces: runs of columns split by vertical joints, broken at
    // every joint plane and between them; each stands proud or sits back as a
    // unit with one flat face.
    let mut cuts_at: Vec<usize> = joint_ends.iter().flat_map(|&(a, b)| [a, b]).collect();
    if cuts_at.is_empty() {
        cuts_at.push((rng.next() * columns as f64) as usize % columns);
    }
    cuts_at.sort_unstable();
    let mut block_of = vec![0usize; columns];
    let mut joints = vec![false; columns];
    let mut deep_joint = vec![false; columns];
    let mut block_push = Vec::new();
    let mut block_bed_push = Vec::new();
    // Each block's partings sit a little higher or lower than its neighbours':
    // the beds step at the joints instead of running round the rock as one line.
    let mut block_bed_shift: Vec<f64> = Vec::new();
    let mut block_starts = Vec::new();
    // Where a block's face runs through a parting unbroken: the bed boundary
    // dies out across that block instead of ringing the rock like a layer cake.
    let mut block_fused: Vec<Vec<bool>> = Vec::new();
    for (i, &from) in cuts_at.iter().enumerate() {
        let to = cuts_at[(i + 1) % cuts_at.len()];
        let mut length = (to + columns - from) % columns;
        if length == 0 {
            length = columns;
        }
        let mut at = 0;
        while at < length {
            let mut run = if outcrop {
                4 + (rng.next() * 5.0) as usize
            } else {
                length
            };
            if length - at - run.min(length - at) < 2 {
                run = length - at;
            }
            let start = (from + at) % columns;
            let block = block_push.len();
            for k in 0..run {
                block_of[(start + k) % columns] = block;
            }
            block_starts.push((start, run));
            joints[start] = outcrop;
            deep_joint[start] =
                outcrop && (joint_column(start) || (kit == Kit::Split && rng.next() < 0.5));
            block_push.push(rng.range(-0.45, 0.45));
            block_bed_push.push(
                (0..courses.len())
                    .map(|_| rng.range(-0.2, 0.2))
                    .collect::<Vec<f64>>(),
            );
            // One shift for all of a block's partings, so no thin bed inverts.
            block_bed_shift.push(if outcrop {
                rng.range(-BED_STEP, BED_STEP)
            } else {
                0.0
            });
            block_fused.push(
                (0..courses.len())
                    .map(|k| {
                        let plain = k > 0
                            && courses[k].1 == Course::Massive
                            && courses[k - 1].1 == Course::Massive;
                        outcrop && k > 0 && rng.next() < if plain { 0.6 } else { 0.2 }
                    })
                    .collect(),
            );
            at += run;
        }
    }
    // The sawn face: columns facing one way, cut flat through every bed.
    let sawn_side = {
        let angle = (rng.next() * 4.0).floor() * PI / 2.0 + 0.3;
        DVec3::new(angle.cos(), 0.0, angle.sin())
    };
    let sawn: Vec<bool> = outward
        .iter()
        .map(|n| outcrop && kit == Kit::Sawn && n.dot(sawn_side) > 0.72)
        .collect();
    // Chipped corners: columns at the outline's corners lose a bite per bed.
    let mut chipped = vec![0.0f64; courses.len() * columns];
    if outcrop {
        for c in (0..columns).step_by(split * 2) {
            for k in 0..courses.len() {
                if !sawn[c] && rng.next() < 0.4 {
                    let bite = rng.range(1.2, 2.2);
                    chipped[k * columns + c] = bite;
                    if split > 1 && rng.next() < 0.5 {
                        chipped[k * columns + (c + 1) % columns] = bite * 0.5;
                    }
                }
            }
        }
    }
    // The tilted kit's broken corner: the upper beds of one corner gone.
    let broken = if outcrop && kit == Kit::Tilted {
        Some((rng.next() * 8.0).floor() as usize * split * 2)
    } else {
        None
    };
    let broken_by = |c: usize| -> f64 {
        broken.map_or(0.0, |corner| {
            let distance = (c as isize - corner as isize).rem_euclid(columns as isize);
            let distance = distance.min(columns as isize - distance) as f64;
            (1.0 - distance / (split as f64 * 1.6)).max(0.0)
        })
    };
    // The arris round the top: a narrow chamfer, bitten deep where a corner of
    // the caprock has spalled off.
    let arris = if outcrop {
        (0.035 * w.min(d)).clamp(0.05, 0.2)
    } else {
        (0.16 * w.min(d)).clamp(0.05, 0.4)
    };
    let mut spall = vec![0.0f64; columns];
    for c in 0..columns {
        if outcrop && !sawn[c] && rng.next() < 0.22 {
            let bite = rng.range(2.0, 3.6);
            spall[c] = spall[c].max(bite);
            spall[(c + 1) % columns] = spall[(c + 1) % columns].max(bite * rng.range(0.3, 0.7));
            spall[(c + columns - 1) % columns] =
                spall[(c + columns - 1) % columns].max(bite * rng.range(0.2, 0.6));
        }
    }
    // Each slab weathered its own arris: some edges crisp, some worn round.
    let slab_arris: Vec<f64> = (0..slab_count)
        .map(|_| if outcrop { rng.range(0.45, 1.9) } else { 1.0 })
        .collect();
    let chamfer: Vec<(f64, f64)> = (0..columns)
        .map(|c| {
            let bite = 1.0 + spall[c];
            let width = arris * rng.range(0.75, 1.25) * bite * slab_arris[segment_slab[c]];
            let drop = arris * rng.range(0.7, 1.15) * bite.powf(0.8);
            (width, if outcrop { drop } else { drop * 1.6 })
        })
        .collect();
    // Where each column's face tops out: under the lower slab at a joint, so the
    // joint opens as a notch down the face.
    let column_top: Vec<f64> = (0..columns)
        .map(|c| {
            let before = slab_height(segment_slab[(c + columns - 1) % columns], top_ring[c]);
            let after = slab_height(segment_slab[c], top_ring[c]);
            before.min(after) - chamfer[c].1
        })
        .collect();

    // Rows of the face, bottom to top.
    struct Row {
        course: usize,
        u: f64,
        offset: f64,
        wear: f64,
    }
    let mut rows = Vec::new();
    for (k, &(_, course)) in courses.iter().enumerate() {
        for (u, offset, wear) in course_rows(course) {
            // Rows shared with the bed below are only emitted once.
            if k > 0 && u == 0.0 {
                // The parting notch sits just above the previous bed's lip.
                rows.push(Row {
                    course: k,
                    u: 0.04,
                    offset,
                    wear,
                });
                continue;
            }
            rows.push(Row {
                course: k,
                u,
                offset,
                wear,
            });
        }
    }
    let chips: Vec<f64> = (0..rows.len() * columns)
        .map(|_| rng.range(-0.15, 0.15))
        .collect();
    let mut points = Vec::with_capacity(rows.len() * columns);
    let mut wears = Vec::with_capacity(rows.len() * columns);
    let mut cuts = Vec::with_capacity(rows.len() * columns);
    let last_course = courses.len() - 1;
    for (r, row) in rows.iter().enumerate() {
        for c in 0..columns {
            let toe = r == 0;
            let local = surface(c, 0.5);
            let tilt = dip.dot(DVec3::new(local.x, 0.0, local.z)) / extent;
            let block = block_of[c];
            let level = |k: usize| {
                let base = boundaries[k];
                if k == 0 || k == courses.len() {
                    base
                } else {
                    (base + tilt * face_top + block_bed_shift[block]).clamp(0.02, face_top - 0.02)
                }
            };
            let (from, to) = (level(row.course), level(row.course + 1));
            let t = from + (to - from) * row.u;
            // A fused parting: the notch and the lip under it flatten into the
            // face of the bed.
            let fused = |k: usize| k < courses.len() && block_fused[block][k];
            let mid = course_rows(courses[row.course].1)[2].1;
            let (offset, row_wear) = if row.u < 0.1 && fused(row.course) {
                (mid, 0.05)
            } else if row.u > 0.99 && fused(row.course + 1) {
                (mid, 0.1)
            } else {
                (row.offset, row.wear)
            };
            let mut push = offset
                + block_push[block]
                + block_bed_push[block][row.course]
                + chips[r * columns + c];
            let mut worn = row_wear + block_push[block].max(0.0) * 0.4;
            let bite = chipped[row.course * columns + c];
            if bite > 0.0 {
                push -= bite;
                worn = 1.0;
            }
            let lost = broken_by(c) * f64::from(u8::from(row.course + 2 > courses.len()));
            if lost > 0.0 {
                push -= lost * 3.2;
                worn = worn.max(lost);
            }
            if joints[c] {
                push -= if deep_joint[c] { JOINT_NOTCH } else { 1.0 };
                worn = -1.0;
            }
            let cut = sawn[c] && !joints[c];
            if cut {
                // Cut straight through the beds: only the partings show, as seams.
                push = row.offset.min(0.0) * 0.25;
                worn = row.wear.min(0.0) * 0.4;
            }
            if toe {
                push = 0.0;
            }
            let mut p = surface(c, t);
            p += outward[c] * push * relief;
            points.push(p);
            wears.push(worn.clamp(-1.0, 1.0));
            cuts.push(cut);
        }
    }
    // The top bed climbs or settles to meet its slab, column by column.
    let top_row = rows.len() - 1;
    let course_start = rows
        .iter()
        .position(|row| row.course == last_course)
        .unwrap_or(0)
        .max(1)
        - 1;
    for c in 0..columns {
        let y0 = points[course_start * columns + c].y;
        let y1 = points[top_row * columns + c].y;
        let target = column_top[c].max(y0 + (y1 - y0) * 0.35);
        let scale = if y1 - y0 > 1e-6 {
            (target - y0) / (y1 - y0)
        } else {
            1.0
        };
        for r in course_start + 1..=top_row {
            let p = &mut points[r * columns + c];
            p.y = y0 + (p.y - y0) * scale;
        }
    }
    // Each block's face is one flat plane per row: struck faces, not a rounded loaf.
    for &(start, run) in &block_starts {
        if run < 3 || !outcrop {
            continue;
        }
        let normal = (0..=run)
            .map(|k| outward[(start + k) % columns])
            .sum::<DVec3>()
            .normalize_or_zero();
        for r in 1..rows.len() {
            let inner: Vec<usize> = (1..run)
                .map(|k| (start + k) % columns)
                .filter(|&c| !sawn[c])
                .collect();
            if inner.len() < 2 {
                continue;
            }
            let mean = inner
                .iter()
                .map(|&c| points[r * columns + c].dot(normal))
                .sum::<f64>()
                / inner.len() as f64;
            for &c in &inner {
                let p = &mut points[r * columns + c];
                let off = mean - p.dot(normal);
                *p += DVec3::new(normal.x, 0.0, normal.z) * off * BLOCK_FLATNESS;
            }
        }
    }

    let shades: Vec<f64> = (0..courses.len() + 2)
        .map(|_| rng.range(0.93, 1.05))
        .collect();
    let layer_base = f64::from(1 + (variant * 5) % 61);
    let mut positions: Vec<f64> = Vec::new();
    let mut uvs: Vec<f64> = Vec::new();
    let mut colors: Vec<[f32; 3]> = Vec::new();
    let mut corner = |p: DVec3, layer: f64, wear: f64, shade: f64, cut: bool| {
        positions.extend([p.x, p.y, p.z]);
        uvs.extend([layer, if cut { wear + SAWN } else { wear }]);
        // Baked occlusion: partings and joints hold shade, chipped lips catch
        // light, and the foot of the rock sits in the shade of the ground.
        let rise = (p.y / (h * 0.5)).clamp(0.0, 1.0);
        let dust = 0.76 + 0.24 * rise * rise * (3.0 - 2.0 * rise);
        let cavity = 1.0 + wear.min(0.0) * 0.22 + wear.clamp(0.0, 1.0) * 0.05;
        let s = shade * dust * cavity;
        colors.push([(s * 1.01) as f32, s as f32, (s * 0.99) as f32]);
    };
    for r in 0..rows.len() - 1 {
        let course = rows[r + 1].course;
        let layer = layer_base + course as f64;
        let shade = shades[course.min(shades.len() - 1)] * FACE_VALUE;
        let (a, b) = (r * columns, (r + 1) * columns);
        for c in 0..columns {
            let n = (c + 1) % columns;
            for v in [a + c, b + c, a + n, a + n, b + c, b + n] {
                corner(points[v], layer, wears[v], shade, cuts[v]);
            }
        }
    }
    // The caprock: one plane per slab, inside the chamfer round the top of the
    // face, stepping down at each joint.
    let cap_layer = layer_base + (courses.len() + 1) as f64;
    let shade = shades[last_course];
    let rim = |c: usize, slab: usize| {
        let p = points[top_row * columns + c] - outward[c] * chamfer[c].0;
        DVec3::new(p.x, slab_height(slab, p), p.z)
    };
    // A spalled rim has weathered like the cap it borders: worn, not a fresh pale face.
    let rim_wear = |c: usize| if spall[c] > 0.0 { 0.35 } else { 0.2 };
    let face_top = top_row * columns;
    for c in 0..columns {
        let n = (c + 1) % columns;
        let slab = segment_slab[c];
        // The chamfer: face top to the slab's rim.
        corner(
            points[face_top + c],
            cap_layer,
            wears[face_top + c].clamp(0.0, 0.3),
            shade,
            false,
        );
        corner(
            rim(c, slab),
            cap_layer,
            rim_wear(c),
            shade * RIM_LIGHT,
            false,
        );
        corner(
            points[face_top + n],
            cap_layer,
            wears[face_top + n].clamp(0.0, 0.3),
            shade,
            false,
        );
        corner(
            points[face_top + n],
            cap_layer,
            wears[face_top + n].clamp(0.0, 0.3),
            shade,
            false,
        );
        corner(
            rim(c, slab),
            cap_layer,
            rim_wear(c),
            shade * RIM_LIGHT,
            false,
        );
        corner(
            rim(n, slab),
            cap_layer,
            rim_wear(n),
            shade * RIM_LIGHT,
            false,
        );
        // Where two slabs meet at a column, close the notch between their rims.
        let before = segment_slab[(c + columns - 1) % columns];
        if before != slab {
            let (high, low) = if slab_height(before, top_ring[c]) > slab_height(slab, top_ring[c]) {
                (before, slab)
            } else {
                (slab, before)
            };
            let mut tri = [points[face_top + c], rim(c, high), rim(c, low)];
            let toward = slab_anchor[low] - slab_anchor[high];
            if (tri[1] - tri[0]).cross(tri[2] - tri[0]).dot(toward) < 0.0 {
                tri.swap(1, 2);
            }
            for (k, p) in tri.into_iter().enumerate() {
                corner(p, cap_layer, if k == 2 { -0.8 } else { 0.4 }, shade, false);
            }
        }
    }
    for &slab in &slab_ids {
        // The slab's outline in ring order: its own arcs of the rim, closed by the
        // joints it shares with its neighbours.
        let outline: Vec<usize> = (0..columns)
            .filter(|&c| {
                segment_slab[c] == slab || segment_slab[(c + columns - 1) % columns] == slab
            })
            .collect();
        let rims: Vec<DVec3> = outline.iter().map(|&c| rim(c, slab)).collect();
        let middle = rims.iter().sum::<DVec3>() / rims.len() as f64;
        let swell = if outcrop {
            h * rng.range(-0.012, 0.018)
        } else {
            h * 0.04
        };
        let crown = DVec3::new(middle.x, slab_height(slab, middle) + swell, middle.z);
        // Rims along a joint sit under the step of a higher neighbour: in its shade.
        let wear_of = |c: usize| {
            if joint_column(c) {
                let other = if segment_slab[c] == slab {
                    segment_slab[(c + columns - 1) % columns]
                } else {
                    segment_slab[c]
                };
                if slab_height(other, top_ring[c]) > slab_height(slab, top_ring[c]) {
                    -0.8
                } else {
                    0.2
                }
            } else {
                rim_wear(c)
            }
        };
        for i in 0..rims.len() {
            let j = (i + 1) % rims.len();
            let mut tri = [crown, rims[j], rims[i]];
            let mut wear = [0.05, wear_of(outline[j]), wear_of(outline[i])];
            if (tri[1] - tri[0]).cross(tri[2] - tri[0]).y < 0.0 {
                tri.swap(1, 2);
                wear.swap(1, 2);
            }
            for (p, w) in tri.into_iter().zip(wear) {
                corner(p, cap_layer, w, shade, false);
            }
        }
    }
    // The step at each joint: a low wall from the higher slab's edge down to the
    // lower one, fresh along its top and shaded at its foot.
    for &(a, b) in &joint_ends {
        let one = segment_slab[(a + columns - 1) % columns];
        let two = segment_slab[a];
        let (high, low) = if slab_height(one, top_ring[a]) > slab_height(two, top_ring[a]) {
            (one, two)
        } else {
            (two, one)
        };
        let quad = [rim(a, high), rim(b, high), rim(b, low), rim(a, low)];
        let toward = slab_anchor[low] - slab_anchor[high];
        let facing = (quad[1] - quad[0]).cross(quad[3] - quad[0]).dot(toward);
        let order: [usize; 6] = if facing >= 0.0 {
            [0, 1, 3, 3, 1, 2]
        } else {
            [0, 3, 1, 1, 3, 2]
        };
        for k in order {
            let wear = if k < 2 { 0.25 } else { -1.0 };
            corner(quad[k], cap_layer, wear, shade * 0.97, false);
        }
    }
    let mut geometry = Mesh::from_f64(&positions, &[], &uvs, None);
    geometry.colors = colors;
    let mut stone_corners = 0;
    if outcrop {
        weather_edges(&mut geometry, EDGE_SPAN);
        stone_corners = geometry.positions.len();
        if setting == RockSetting::Drift {
            hug_collider(&mut geometry, &grid);
        }
    }
    if outcrop && setting != RockSetting::Stacked {
        // The sand skirt, then scree and fallen blocks resting on it.
        let skirt = skirt_mesh(w, d, variant);
        let banked = mesh_triangles(&skirt);
        let rest = |x: f64, z: f64| surface_height(&banked, x, z).unwrap_or(0.0).max(0.0);
        let toe: Vec<DVec3> = (0..columns).map(|c| surface(c, 0.0)).collect();
        let mut stones = scree_stones(&toe, &outward, h, &rest, &mut rng);
        for c in 0..columns {
            let fell = chipped[c] > 0.0
                || chipped.get(columns + c).is_some_and(|&bite| bite > 0.0)
                || broken_by(c) > 0.5
                || spall[c] > 2.5;
            if fell && rng.next() < 0.55 {
                let size = rng.range(0.55, 1.0).min(h * 0.24);
                let p = toe[c] + outward[c] * (size * 0.55 + rng.range(0.0, 0.4));
                let height = size * rng.range(0.6, 0.85);
                stones.push(RubbleStone {
                    x: p.x,
                    y: rest(p.x, p.z) + height * STONE_SEAT,
                    z: p.z,
                    w: size,
                    h: height,
                    d: size * rng.range(0.7, 1.0),
                    rot_y: rng.range(-PI, PI),
                    shade: rng.range(0.85, 1.02),
                });
            }
        }
        let scree = scatter_mesh(&stones);
        geometry.positions.extend(&scree.positions);
        geometry.uvs.extend(&scree.uvs);
        geometry.colors.extend(&scree.colors);
        geometry.positions.extend(&skirt.positions);
        geometry.uvs.extend(&skirt.uvs);
        geometry.colors.extend(&skirt.colors);
    }
    let mut geometry = geometry.to_creased_normals(ROCK_CREASE);
    level_cap(&mut geometry, stone_corners, cap_layer as f32);
    geometry
}

/// How much of a cap facet's lean its shading keeps: the cap is a few broad triangles,
/// and lit as they lie they read as folded paper, not as weathered stone. Its ledges and
/// breaks are baked instead (`quarry_rock_bake.wgsl`'s top page).
const CAP_LEAN: f32 = 0.3;
/// The least a cap corner's shade may be: a notch's depth ([`NOTCH_SHADE`]) baked into one
/// corner spread over the whole of its broad triangles.
const CAP_SHADE: f32 = 0.92;

/// Shade a cap (bed `layer` of the first `corners` corners) as nearly level stone. Its
/// chamfers and the steps at its joints keep their own shade.
fn level_cap(mesh: &mut Mesh, corners: usize, layer: f32) {
    let shading = mesh.normals.iter_mut().zip(&mut mesh.colors);
    for ((normal, color), uv) in shading.zip(&mesh.uvs).take(corners) {
        if uv[0] == layer && normal[1] > 0.75 {
            *color = color.map(|c| c.max(CAP_SHADE));
            let [x, y, z] = [normal[0] * CAP_LEAN, normal[1], normal[2] * CAP_LEAN];
            let length = (x * x + y * y + z * z).sqrt();
            *normal = [x / length, y / length, z / length];
        }
    }
}

/// How far a cover rock's drawn stone may stand off the shape shells hit, metres.
const COLLIDER_REACH: f64 = 0.1;

/// Shade a corner takes for each metre it was pulled out of a notch, and the most.
const NOTCH_SHADE: (f64, f64) = (1.5, 0.55);
/// The least all the passes together leave a corner: a notch's shade spreads over the broad
/// faces round it, and deeper it stood on them as a black blot.
const NOTCH_DARKEST: f32 = 0.62;

/// Pull a cover rock's corners to within [`COLLIDER_REACH`] of its collision shape
/// (`grid`, as [`rock_grid`] gives it), so no shell bursts on air beside the stone or
/// flies through its edge. The beds, joints and spalls keep that much depth, and what a
/// notch gives up is baked as shade ([`NOTCH_SHADE`]), so it still reads as deep.
fn hug_collider(mesh: &mut Mesh, grid: &[DVec3]) {
    let hull = collider_faces(grid);
    let center = grid[grid.len() - 1] * 0.5;
    // Corners that meet share a place, so each place is worked out once.
    let mut places: Vec<DVec3> = Vec::new();
    let mut known: HashMap<[u32; 3], usize> = HashMap::with_capacity(mesh.positions.len() / 3);
    let corners: Vec<usize> = mesh
        .positions
        .iter()
        .map(|p| {
            *known.entry(p.map(f32::to_bits)).or_insert_with(|| {
                places.push(widen(*p));
                places.len() - 1
            })
        })
        .collect();
    let faces = corners.as_chunks::<3>().0;
    // The places a pass must measure: those the last one drew out or held.
    let mut stirred = vec![true; places.len()];
    let mut shades = vec![[1.0f32; 1 + FILL_SPREADS.len()]; places.len()];
    hold_places(&mut places, &mut stirred, &mut shades, 0, &hull, center);
    for (pass, spread) in FILL_SPREADS.into_iter().enumerate() {
        fill_out(&mut places, faces, &mut stirred, grid, spread);
        hold_places(
            &mut places,
            &mut stirred,
            &mut shades,
            pass + 1,
            &hull,
            center,
        );
    }
    let shared = mesh.positions.iter_mut().zip(&mut mesh.colors);
    for ((position, color), &place) in shared.zip(&corners) {
        *position = places[place].to_array().map(|v| v as f32);
        let shade = shades[place].iter().product::<f32>().max(NOTCH_DARKEST);
        *color = color.map(|c| c * shade);
    }
}

/// The faces of a cover rock's collision shape, from its rings and cap centre (`grid`).
fn collider_faces(grid: &[DVec3]) -> Vec<[DVec3; 3]> {
    let rings = grid.len() / SHAPE_SIDES;
    let mut hull: Vec<[DVec3; 3]> = Vec::with_capacity(SHAPE_SIDES * (rings * 2 - 1));
    for side in 0..SHAPE_SIDES {
        let next = (side + 1) % SHAPE_SIDES;
        for ring in 0..rings - 1 {
            let at = |ring: usize, side: usize| grid[ring * SHAPE_SIDES + side];
            let (a, b) = (at(ring, side), at(ring, next));
            let (up, up_next) = (at(ring + 1, side), at(ring + 1, next));
            hull.extend([[a, up, b], [b, up, up_next]]);
        }
        let cap = (rings - 1) * SHAPE_SIDES;
        hull.push([grid[grid.len() - 1], grid[cap + next], grid[cap + side]]);
    }
    hull
}

/// A place as the mesh holds it: every pass measures the corners it would draw.
fn stored(p: DVec3) -> DVec3 {
    widen(p.to_array().map(|v| v as f32))
}

/// Bring each of the `stirred` places to within [`COLLIDER_REACH`] of `hull`, round
/// `center`, and note in `shades` how much shade this `pass` gives the ones that stood in
/// a notch. The ones it moved stay stirred.
fn hold_places(
    places: &mut [DVec3],
    stirred: &mut [bool],
    shades: &mut [[f32; 1 + FILL_SPREADS.len()]],
    pass: usize,
    hull: &[[DVec3; 3]],
    center: DVec3,
) {
    // Most places already lie close, and most faces far off: a ball round each face
    // rules those out without measuring to it.
    let balls: Vec<([DVec3; 3], DVec3, f64)> = hull
        .iter()
        .map(|&face| {
            let middle = (face[0] + face[1] + face[2]) / 3.0;
            let radius = face.iter().map(|p| p.distance(middle)).fold(0.0, f64::max);
            (face, middle, radius)
        })
        .collect();
    // Corners come in the order the faces run, so the face the last one lay on is mostly
    // this one's too: it settles those that lie close, and bounds the search for the rest.
    let mut last = 0;
    for ((place, stirred), shades) in places.iter_mut().zip(stirred).zip(shades) {
        if !*stirred {
            continue;
        }
        *place = stored(*place);
        let p = *place;
        let guess = closest_on_triangle(p, hull[last]).distance(p);
        if guess <= COLLIDER_REACH {
            *stirred = false;
            continue;
        }
        // A hair over the guess, so faces as near as that one still go by their order.
        let bound = guess * (1.0 + 1e-9);
        let mut nearest = (f64::INFINITY, p, hull[0]);
        for (face, &(triangle, middle, radius)) in balls.iter().enumerate() {
            let reach = nearest.0.min(bound) + radius;
            if middle.distance_squared(p) >= reach * reach {
                continue;
            }
            let on = closest_on_triangle(p, triangle);
            let away = on.distance(p);
            if away < nearest.0 {
                nearest = (away, on, triangle);
                last = face;
            }
            if away <= COLLIDER_REACH {
                break;
            }
        }
        let away = nearest.0;
        *stirred = away > COLLIDER_REACH;
        if !*stirred {
            continue;
        }
        *place = stored(nearest.1 + (p - nearest.1) * (COLLIDER_REACH / away));
        let [a, b, c] = nearest.2;
        let normal = (b - a).cross(c - a);
        let outward = normal * normal.dot(a - center).signum();
        if outward.dot(p - nearest.1) < 0.0 {
            let shade = 1.0 - ((away - COLLIDER_REACH) * NOTCH_SHADE.0).min(NOTCH_SHADE.1);
            shades[pass] = shade as f32;
        }
    }
}

/// How far a corner may be drawn to fill the collision shape's, metres.
const FILL_REACH: f64 = 1.1;
/// How far about a stretch of the shape its stone is looked for, metres.
const FILL_SEARCH: f64 = 0.6;
/// How far round that corner the stone follows it, metres: broadly, then closely where the
/// first pass left the shape bare.
const FILL_SPREADS: [f64; 2] = [1.3, 0.7];

/// Where the collision shape still stands more than [`COLLIDER_REACH`] proud of the drawn
/// stone (a broken corner, a chamfer across its rim), draw the nearest corner out to it.
/// The mesh's triangles are `faces`, by place; what is drawn is marked `stirred`.
fn fill_out(
    places: &mut [DVec3],
    faces: &[[usize; 3]],
    stirred: &mut [bool],
    grid: &[DVec3],
    spread: f64,
) {
    let rings = grid.len() / SHAPE_SIDES;
    let at = |ring: usize, side: usize| grid[ring * SHAPE_SIDES + side % SHAPE_SIDES];
    let around = |[a, b, c]: [DVec3; 3]| (a.min(b).min(c), a.max(b).max(c));
    // The box round each triangle, kept up as its corners are drawn, so looking for the
    // few near a point reads no corner.
    let mut boxes: Vec<(DVec3, DVec3)> =
        faces.iter().map(|t| around(t.map(|i| places[i]))).collect();
    let boxes = boxes.as_mut_slice();
    // The triangles that meet at each place, as a run of `meeting` from its `first`, whose
    // boxes follow it when it is drawn.
    let mut first = vec![0usize; places.len() + 1];
    for &place in faces.iter().flatten() {
        first[place + 1] += 1;
    }
    for place in 0..places.len() {
        first[place + 1] += first[place];
    }
    let mut next = first.clone();
    let mut meeting = vec![0usize; faces.len() * 3];
    for (face, corners) in faces.iter().enumerate() {
        for &place in corners {
            meeting[next[place]] = face;
            next[place] += 1;
        }
    }
    let (mut course, mut about): (Vec<usize>, Vec<usize>) = Default::default();
    let mut close: Vec<usize> = Vec::new();
    for ring in (1..rings).rev() {
        // The faces at this ring's height, then those about one side of it: the exact
        // measure below runs on a handful.
        let level = (at(ring, 0) + at(ring - 1, 0)).y * 0.5;
        let margin = (at(ring, 0).y - at(ring - 1, 0).y).abs() * 0.5 + FILL_SEARCH;
        course.clear();
        course.extend((0..faces.len()).filter(|&face| {
            let (low, high) = boxes[face];
            level > low.y - margin && level < high.y + margin
        }));
        for side in 0..SHAPE_SIDES {
            let here = at(ring, side);
            let margin = FILL_SEARCH * 3.0;
            about.clear();
            about.extend(course.iter().copied().filter(|&face| {
                let (low, high) = boxes[face];
                here.x > low.x - margin
                    && here.x < high.x + margin
                    && here.z > low.z - margin
                    && here.z < high.z + margin
            }));
            let below = (here + at(ring - 1, side)) * 0.5;
            for target in [here, (here + at(ring, side + 1)) * 0.5, below] {
                let filled = about.iter().any(|&face| {
                    let (low, high) = boxes[face];
                    target.cmpgt(low - COLLIDER_REACH).all()
                        && target.cmplt(high + COLLIDER_REACH).all()
                        && closest_on_triangle(target, faces[face].map(|i| places[i]))
                            .distance(target)
                            < COLLIDER_REACH
                });
                if filled {
                    continue;
                }
                // Only places this near can be the one drawn, or come along with it.
                let reach = FILL_REACH + spread;
                close.clear();
                close.extend(places.iter().enumerate().filter_map(|(i, place)| {
                    let off = *place - target;
                    (off.x.abs() < reach && off.y.abs() < reach && off.z.abs() < reach).then_some(i)
                }));
                let Some(nearest) = close.iter().map(|&i| places[i]).min_by(|a, b| {
                    let away = |p: &DVec3| p.distance_squared(target);
                    away(a).total_cmp(&away(b))
                }) else {
                    continue;
                };
                let pull = target - nearest;
                if pull.length() > FILL_REACH {
                    continue;
                }
                // The stone round it comes along, less the farther off it lies, so the
                // corner swells out instead of tearing into a shard.
                close.retain(|&i| {
                    let off = places[i].distance(nearest) / spread;
                    let drawn = off < 1.0;
                    if drawn {
                        places[i] += pull * (1.0 - off * off).powi(2);
                        stirred[i] = true;
                    }
                    drawn
                });
                for &place in &close {
                    for &face in &meeting[first[place]..first[place + 1]] {
                        boxes[face] = around(faces[face].map(|i| places[i]));
                    }
                }
            }
        }
    }
}

/// The point of a triangle nearest to `p` (Ericson, Real-Time Collision Detection 5.1.5).
fn closest_on_triangle(p: DVec3, [a, b, c]: [DVec3; 3]) -> DVec3 {
    let (ab, ac) = (b - a, c - a);
    let (d1, d2) = (ab.dot(p - a), ac.dot(p - a));
    if d1 <= 0.0 && d2 <= 0.0 {
        return a;
    }
    let (d3, d4) = (ab.dot(p - b), ac.dot(p - b));
    if d3 >= 0.0 && d4 <= d3 {
        return b;
    }
    let vc = d1 * d4 - d3 * d2;
    if vc <= 0.0 && d1 >= 0.0 && d3 <= 0.0 {
        return a + ab * (d1 / (d1 - d3));
    }
    let (d5, d6) = (ab.dot(p - c), ac.dot(p - c));
    if d6 >= 0.0 && d5 <= d6 {
        return c;
    }
    let vb = d5 * d2 - d1 * d6;
    if vb <= 0.0 && d2 >= 0.0 && d6 <= 0.0 {
        return a + ac * (d2 / (d2 - d6));
    }
    let va = d3 * d6 - d5 * d4;
    if va <= 0.0 && d4 >= d3 && d5 >= d6 {
        return b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6)));
    }
    let share = 1.0 / (va + vb + vc);
    a + ab * (vb * share) + ac * (vc * share)
}

/// How much paler the knocked-off rim of a cap is than the stone behind it.
const RIM_LIGHT: f64 = 1.16;
/// Edges of an outcrop longer than this are broken in two, metres.
const EDGE_SPAN: f64 = 1.7;
/// How far weathering moves a corner of the drawn stone, metres.
const EDGE_WEAR: f64 = 0.05;

/// Break the straight edges of a rock or a cut block (a non-indexed mesh) longer than
/// `span` metres and knock its corners about, so its lips and arrises run ragged instead
/// of ruled. Each corner moves by its place alone, so the triangles that share it stay
/// joined; the toe stays on the ground.
pub(super) fn weather_edges(mesh: &mut Mesh, span: f64) {
    type Corner = ([f32; 3], [f32; 2], [f32; 3]);
    let middle = |a: Corner, b: Corner| -> Corner {
        (
            std::array::from_fn(|k| (a.0[k] + b.0[k]) * 0.5),
            // Beds are named by the first coordinate, which a triangle shares.
            [a.1[0], (a.1[1] + b.1[1]) * 0.5],
            std::array::from_fn(|k| (a.2[k] + b.2[k]) * 0.5),
        )
    };
    let long = |a: Corner, b: Corner| widen(a.0).distance(widen(b.0)) > span;
    let mut corners: Vec<Corner> = Vec::with_capacity(mesh.positions.len() * 3);
    for t in 0..mesh.positions.len() / 3 {
        let [a, b, c]: [Corner; 3] = std::array::from_fn(|k| {
            let i = t * 3 + k;
            (mesh.positions[i], mesh.uvs[i], mesh.colors[i])
        });
        // Each long edge splits at its middle, whichever triangle asks, so no gap opens.
        let (ab, bc, ca) = (middle(a, b), middle(b, c), middle(c, a));
        match (long(a, b), long(b, c), long(c, a)) {
            (false, false, false) => corners.extend([a, b, c]),
            (true, false, false) => corners.extend([a, ab, c, ab, b, c]),
            (false, true, false) => corners.extend([a, b, bc, a, bc, c]),
            (false, false, true) => corners.extend([a, b, ca, ca, b, c]),
            (true, true, false) => corners.extend([ab, b, bc, a, ab, bc, a, bc, c]),
            (false, true, true) => corners.extend([bc, c, ca, a, b, bc, a, bc, ca]),
            (true, false, true) => corners.extend([a, ab, ca, ab, b, c, ab, c, ca]),
            (true, true, true) => {
                corners.extend([a, ab, ca, ab, b, bc, ca, bc, c, ab, bc, ca]);
            }
        }
    }
    // Hashed from whole millimetres of the place, so corners that meet move alike, and
    // without a sine, whose last bits differ between platforms.
    let nudge = |p: DVec3, salt: u32| {
        let mut hash = salt.wrapping_mul(0x9e37_79b9);
        for axis in p.to_array() {
            hash = (hash ^ (axis * 1000.0).round() as i32 as u32).wrapping_mul(0x85eb_ca6b);
            hash ^= hash >> 15;
        }
        f64::from(hash) / f64::from(u32::MAX) - 0.5
    };
    mesh.positions.clear();
    mesh.uvs.clear();
    mesh.colors.clear();
    for (position, uv, color) in corners {
        let p = widen(position);
        let grounded = (p.y / 0.4).clamp(0.0, 1.0);
        let moved = p + DVec3::new(nudge(p, 1), nudge(p, 2) * 0.7, nudge(p, 3))
            * (2.0 * EDGE_WEAR * grounded);
        mesh.positions
            .push([moved.x as f32, moved.y as f32, moved.z as f32]);
        mesh.uvs.push(uv);
        mesh.colors.push(color);
    }
}

/// How deep a joint plane notches the faces it leaves by, in units of relief: a
/// narrow crack, not a pinch between lumps.
const JOINT_NOTCH: f64 = 1.7;
/// Vertex shade of an outcrop's faces against its caprock, so its top reads a
/// step brighter than its sides from the overhead camera.
const FACE_VALUE: f64 = 0.88;
/// How far each block's face is drawn onto one plane (1 = flat).
const BLOCK_FLATNESS: f64 = 1.0;

/// Stones per metre of an outcrop's toe.
const SCREE_DENSITY: f64 = 1.7;

/// Scree at an outcrop's toe: fallen blocks leaning on the face, then chips that
/// thin out and shrink across the sand apron. Ankle-high, so it never reads as
/// cover; the skirt half-buries the stones nearest the face. The shed stones
/// rest on what `rest` (x, z) reads as the surface there.
fn scree_stones(
    toe: &[DVec3],
    outward: &[DVec3],
    h: f64,
    rest: &impl Fn(f64, f64) -> f64,
    rng: &mut Random,
) -> Vec<RubbleStone> {
    let perimeter: f64 = (0..toe.len())
        .map(|c| toe[c].distance(toe[(c + 1) % toe.len()]))
        .sum();
    let count = (perimeter * SCREE_DENSITY) as usize;
    (0..count)
        .map(|i| {
            let c = (rng.next() * toe.len() as f64) as usize % toe.len();
            let n = (c + 1) % toe.len();
            let at = toe[c] + (toe[n] - toe[c]) * rng.next();
            let out = (outward[c] + outward[n]).normalize_or_zero();
            let block = i % 7 == 0;
            let reach = if block {
                rng.range(0.05, 0.35)
            } else {
                rng.next().powf(1.8) * 1.6 + 0.1
            };
            let fade = 1.0 - reach / 1.8;
            let size = if block {
                rng.range(0.4, 0.75).min(h * 0.25)
            } else {
                rng.range(0.08, 0.3) * (0.55 + fade * 0.6)
            };
            let p = at + out * (reach + size * 0.35);
            let height = size * rng.range(0.4, 0.75);
            RubbleStone {
                x: p.x,
                y: rest(p.x, p.z) + height * STONE_SEAT,
                z: p.z,
                w: size,
                h: height,
                d: size * rng.range(0.6, 1.1),
                rot_y: rng.range(-PI, PI),
                shade: rng.range(0.72, 1.0),
            }
        })
        .collect()
}

/// Sand banked against an outcrop's toe: a low skirt from the face out onto the
/// floor, sinking just under it at its rim. The shader shades it as the floor
/// (`uv.y` [`SKIRT`]), so it needs no blending and joins the rock's draw. It
/// follows the collision toe, which depends on the footprint alone.
fn skirt_mesh(w: f64, d: f64, variant: u32) -> Arc<Mesh> {
    SKIRTS.get_or_insert(([w, d].map(f64::to_bits), variant), || {
        let grid = rock_grid(w, 1.0, d, variant, RockSetting::Ground);
        // Two columns per side of the outline, so the drift swells smoothly.
        let toe: Vec<DVec3> = (0..SHAPE_SIDES * 2)
            .map(|c| {
                let (a, b) = (grid[c / 2], grid[(c / 2 + 1) % SHAPE_SIDES]);
                a + (b - a) * (c % 2) as f64 * 0.5
            })
            .collect();
        let outward: Vec<DVec3> = (0..toe.len())
            .map(|c| {
                let tangent = toe[(c + 1) % toe.len()] - toe[(c + toe.len() - 1) % toe.len()];
                let n = DVec3::new(tangent.z, 0.0, -tangent.x).normalize_or_zero();
                if n.dot(DVec3::new(toe[c].x, 0.0, toe[c].z)) < 0.0 {
                    -n
                } else {
                    n
                }
            })
            .collect();
        let mut rng = Random::new(1907.0 + f64::from(variant) * 3.0);
        sand_skirt(&toe, &outward, &mut rng)
    })
}

/// How much further a skirt runs out on an outcrop's lee (+x, downwind) and how
/// much shorter on its scoured windward side, as fractions of its reach.
const SKIRT_LEE: f64 = 0.8;
const SKIRT_SCOUR: f64 = 0.35;
/// Height of a skirt where it banks against the face: windward and lee, metres.
const SKIRT_BANK: (f64, f64) = (0.18, 0.34);
/// A skirt's profile out from the face: (fraction of its reach, fraction of its
/// bank height). Concave, like a drift resting at the sand's angle of repose.
const SKIRT_PROFILE: [(f64, f64); 4] = [(0.0, 1.0), (0.22, 0.52), (0.55, 0.18), (1.0, -0.06)];

fn sand_skirt(toe: &[DVec3], outward: &[DVec3], rng: &mut Random) -> Mesh {
    let columns = toe.len();
    let reach: Vec<f64> = (0..columns).map(|_| rng.range(0.7, 1.6)).collect();
    // Smooth the reach so the drift swells and thins instead of zigzagging.
    let reach: Vec<f64> = (0..columns)
        .map(|c| {
            (reach[(c + columns - 1) % columns] + reach[c] * 2.0 + reach[(c + 1) % columns]) / 4.0
        })
        .collect();
    // The wind banks sand into a tail on the lee and scours the windward foot.
    let lee: Vec<f64> = (0..columns).map(|c| outward[c].x).collect();
    let reach: Vec<f64> = (0..columns)
        .map(|c| reach[c] * (1.0 + SKIRT_LEE * lee[c].max(0.0) - SKIRT_SCOUR * (-lee[c]).max(0.0)))
        .collect();
    let bank: Vec<f64> = (0..columns)
        .map(|c| SKIRT_BANK.0 + (SKIRT_BANK.1 - SKIRT_BANK.0) * (lee[c] * 0.5 + 0.5))
        .collect();
    let ring = |c: usize, f: f64, h: f64| -> DVec3 {
        let p = toe[c] + outward[c] * (reach[c] * f - 0.12);
        // The rim sinks just under the floor, whatever the bank's height.
        let y = if h < 0.0 { -0.012 } else { bank[c] * h };
        DVec3::new(p.x, y, p.z)
    };
    let mut positions: Vec<f64> = Vec::new();
    for c in 0..columns {
        let n = (c + 1) % columns;
        for pair in SKIRT_PROFILE.windows(2) {
            let ((f0, y0), (f1, y1)) = (pair[0], pair[1]);
            for p in [
                ring(c, f0, y0),
                ring(n, f0, y0),
                ring(c, f1, y1),
                ring(c, f1, y1),
                ring(n, f0, y0),
                ring(n, f1, y1),
            ] {
                positions.extend([p.x, p.y, p.z]);
            }
        }
    }
    // Face up whichever way the outline winds.
    let corner =
        |i: usize| DVec3::new(positions[i * 3], positions[i * 3 + 1], positions[i * 3 + 2]);
    if (corner(1) - corner(0)).cross(corner(2) - corner(0)).y < 0.0 {
        for triangle in positions.as_chunks_mut::<9>().0 {
            let second: [f64; 3] = [triangle[3], triangle[4], triangle[5]];
            triangle.copy_within(6..9, 3);
            triangle[6..9].copy_from_slice(&second);
        }
    }
    let count = positions.len() / 3;
    let mut mesh = Mesh::from_f64(&positions, &[], &[], None);
    mesh.uvs = vec![[0.0, SKIRT as f32]; count];
    mesh.colors = vec![[1.0; 3]; count];
    mesh
}

/// A [`RubbleStone`]'s centre stands this many of its heights above the surface it
/// rests on. Its squashed underside reaches 0.126 to 0.21 heights below the centre
/// ([`stones_from`]), so every stone touches or sinks slightly into that surface.
pub const STONE_SEAT: f64 = 0.12;

/// The sand skirt of a cover rock (in the rock's space) at x/z, or the ground's
/// level (0) beyond it: where loose stones around a cover rock rest.
pub fn sandstone_footing_height(w: f64, d: f64, variant: u32, x: f64, z: f64) -> f64 {
    surface_height(&mesh_triangles(&skirt_mesh(w, d, variant)), x, z)
        .unwrap_or(0.0)
        .max(0.0)
}

/// Every triangle of `mesh`, indexed or not, for [`surface_height`].
pub fn mesh_triangles(mesh: &Mesh) -> Vec<[DVec3; 3]> {
    let corner = |i: u32| widen(mesh.positions[i as usize]);
    match &mesh.indices {
        Some(indices) => indices
            .as_chunks::<3>()
            .0
            .iter()
            .map(|t| t.map(corner))
            .collect(),
        None => mesh
            .positions
            .as_chunks::<3>()
            .0
            .iter()
            .map(|t| t.map(widen))
            .collect(),
    }
}

/// The highest point of `triangles` straight above or below x/z, if any.
pub fn surface_height(triangles: &[[DVec3; 3]], x: f64, z: f64) -> Option<f64> {
    triangles
        .iter()
        .filter_map(|&[a, b, c]| {
            let det = (b.z - c.z) * (a.x - c.x) + (c.x - b.x) * (a.z - c.z);
            if det.abs() < 1e-12 {
                return None;
            }
            let u = ((b.z - c.z) * (x - c.x) + (c.x - b.x) * (z - c.z)) / det;
            let v = ((c.z - a.z) * (x - c.x) + (a.x - c.x) * (z - c.z)) / det;
            (u >= 0.0 && v >= 0.0 && u + v <= 1.0)
                .then_some(u * a.y + v * b.y + (1.0 - u - v) * c.y)
        })
        .reduce(f64::max)
}

/// One fragment of [`sandstone_rubble`], in world metres.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct RubbleStone {
    pub x: f64,
    pub y: f64,
    pub z: f64,
    /// Footprint and height, in metres.
    pub w: f64,
    pub h: f64,
    pub d: f64,
    pub rot_y: f64,
    /// Per-stone brightness; hue comes from the shared sandstone strata.
    pub shade: f64,
}

/// The strata palette entry (`uv.x`) of a loose stone: one bed of a rock.
pub fn rubble_layer(stone: usize) -> f32 {
    (1 + (stone * 7) % 37) as f32
}

/// `roughenStone(vertex, stone)`: push a unit stone's corner in or out by a
/// per-stone hash of that corner, so shared corners stay welded and no two stones
/// read as dice.
pub fn roughen_stone(vertex: DVec3, stone: f64) -> DVec3 {
    let hash = (stone * 12.9898 + vertex.x * 78.233 + vertex.y * 37.719 + vertex.z * 11.131).sin();
    let r = hash * 43758.5453 - (hash * 43758.5453).floor();
    vertex * (0.72 + r * 0.5)
}

/// `sandstoneRubble(stones)`: 20-triangle fragments merged into one sandstone mesh
/// (loose rubble and gravel where a full ledge rock would spend ten times the
/// triangles on stones a few pixels wide). Flat facets keep them angular.
pub fn sandstone_rubble(stones: &[RubbleStone]) -> Node {
    shadowed(Arc::new(stone_mesh(stones)), sandstone_material())
}

/// Stones narrower than this, in metres, are 8-triangle chips in a scatter; wider
/// ones keep the 20-triangle rubble shape.
const CHIP_SPAN: f64 = 0.42;

/// Loose scree, talus and spoil: chips for the small stones and rubble shapes for
/// the big ones, merged into one sandstone mesh that casts and receives shadows,
/// so it joins the scenery batch of its cell.
pub fn sandstone_scatter(stones: &[RubbleStone]) -> Node {
    shadowed(Arc::new(scatter_mesh(stones)), sandstone_material())
}

/// The merged mesh of [`sandstone_scatter`].
pub fn scatter_mesh(stones: &[RubbleStone]) -> Mesh {
    let (small, big): (Vec<RubbleStone>, Vec<RubbleStone>) =
        stones.iter().partition(|stone| stone.w < CHIP_SPAN);
    let (rubble, blocks): (Vec<RubbleStone>, Vec<RubbleStone>) =
        big.into_iter().partition(|stone| stone.w < BLOCK_SPAN);
    let mut mesh = chip_mesh(&small);
    for part in [stone_mesh(&rubble), block_mesh(&blocks)] {
        mesh.positions.extend(part.positions);
        mesh.normals.extend(part.normals);
        mesh.uvs.extend(part.uvs);
        mesh.colors.extend(part.colors);
    }
    mesh
}

/// Stones at least this wide, in metres, are broken sandstone blocks: square
/// beds with their corners knocked off, not round lumps.
const BLOCK_SPAN: f64 = 0.62;
/// How far a broken block's corners are knocked back, as a fraction of its
/// half size.
const BLOCK_CORNER: f64 = 0.32;

/// The merged, flat-faceted broken blocks of [`scatter_mesh`].
fn block_mesh(stones: &[RubbleStone]) -> Mesh {
    static BLOCK: OnceLock<Mesh> = OnceLock::new();
    stones_from(BLOCK.get_or_init(broken_block), stones)
}

/// A unit cube (half size 0.5) with every corner knocked off: six octagonal
/// faces and eight corner facets, non-indexed so each facet stays flat.
fn broken_block() -> Mesh {
    let t = 1.0 - BLOCK_CORNER;
    let mut positions: Vec<f64> = Vec::new();
    let mut push = |a: DVec3, b: DVec3, c: DVec3| {
        // Wind each facet outward.
        let (b, c) = if (b - a).cross(c - a).dot(a + b + c) < 0.0 {
            (c, b)
        } else {
            (b, c)
        };
        for p in [a, b, c] {
            positions.extend((p * 0.5).to_array());
        }
    };
    for axis in 0..3 {
        for sign in [-1.0, 1.0] {
            // The octagon on this face, in order round it.
            let (u, v) = ((axis + 1) % 3, (axis + 2) % 3);
            let ring: Vec<DVec3> = [
                (1.0, t),
                (t, 1.0),
                (-t, 1.0),
                (-1.0, t),
                (-1.0, -t),
                (-t, -1.0),
                (t, -1.0),
                (1.0, -t),
            ]
            .iter()
            .map(|&(a, b)| {
                let mut p = [0.0; 3];
                p[axis] = sign;
                p[u] = a;
                p[v] = b;
                DVec3::from_array(p)
            })
            .collect();
            for k in 1..ring.len() - 1 {
                push(ring[0], ring[k], ring[k + 1]);
            }
        }
    }
    for x in [-1.0, 1.0] {
        for y in [-1.0, 1.0] {
            for z in [-1.0, 1.0] {
                push(
                    DVec3::new(x * t, y, z),
                    DVec3::new(x, y * t, z),
                    DVec3::new(x, y, z * t),
                );
            }
        }
    }
    Mesh::from_f64(&positions, &[], &[], None)
}

/// How far a loose stone's crown is flattened toward its widest section.
const STONE_CROWN: f64 = 0.62;

/// The merged 8-triangle chips of [`scatter_mesh`] and outcrop scree.
fn chip_mesh(stones: &[RubbleStone]) -> Mesh {
    static CHIP: OnceLock<Mesh> = OnceLock::new();
    stones_from(
        CHIP.get_or_init(|| octahedron_geometry(0.5, 0).to_non_indexed()),
        stones,
    )
}

/// The merged, flat-faceted stones of [`sandstone_rubble`].
fn stone_mesh(stones: &[RubbleStone]) -> Mesh {
    static PEBBLE: OnceLock<Mesh> = OnceLock::new();
    stones_from(
        PEBBLE.get_or_init(|| icosahedron_geometry(0.5, 0).to_non_indexed()),
        stones,
    )
}

/// One copy of the unit `pebble` per stone, roughened, placed and shaded.
fn stones_from(pebble: &Mesh, stones: &[RubbleStone]) -> Mesh {
    let per_stone = pebble.positions.len();
    let mut positions = Vec::with_capacity(stones.len() * per_stone);
    let mut uvs = Vec::with_capacity(stones.len() * per_stone);
    let mut colors = Vec::with_capacity(stones.len() * per_stone);
    for (s, stone) in stones.iter().enumerate() {
        // A pebble-specific tilt: a few stones sit on edge, most lie flat.
        let jitter = ((s * 7919) % 13) as f64;
        let rotation = quat_from_euler(
            (jitter - 6.0) * 0.05,
            stone.rot_y,
            (((jitter * 5.0) % 13.0) - 6.0) * 0.04,
        );
        let matrix = compose(
            DVec3::new(stone.x, stone.y, stone.z),
            rotation,
            DVec3::new(stone.w, stone.h, stone.d),
        );
        for (v, corner) in pebble.positions.iter().enumerate() {
            let mut vertex = roughen_stone(widen(*corner), s as f64);
            // Squash the lower half so stones rest on, and sink into, the ground,
            // and flatten the crown: broken stone lies on its widest face, a slab
            // or a flake, never a standing pyramid.
            if vertex.y < 0.0 {
                vertex.y *= 0.35;
            } else {
                vertex.y *= STONE_CROWN;
            }
            let vertex = transform_point(&matrix, vertex);
            positions.push([vertex.x as f32, vertex.y as f32, vertex.z as f32]);
            // Each stone is a chip of one bed, freshly broken along its edges.
            uvs.push([rubble_layer(s), 0.35 + LOOSE]);
            // Facet-level variation plus darker undersides where stones meet soil.
            let facet = 0.94 + (((v / 3) * 37 + s * 11) % 9) as f64 * 0.015;
            let under = if vertex.y < stone.y { 0.82 } else { 1.0 };
            let shade = stone.shade * facet * under;
            colors.push([shade as f32, shade as f32, (shade * 0.98) as f32]);
        }
    }
    let mut geometry = Mesh {
        positions,
        uvs,
        colors,
        ..Mesh::default()
    };
    geometry.compute_vertex_normals();
    geometry
}

/// The drift material of rock footings: soil-coloured sand with world-space grit,
/// blended over the ground ([`SAND_DRIFT`]).
pub fn sand_drift_material() -> Arc<Material> {
    static MATERIAL: crate::models::shared_values::SharedOnce<Material> =
        crate::models::shared_values::SharedOnce::new("quarry_surfaces::sand_drift_material");
    MATERIAL
        .get_or_init(|| {
            Arc::new(Material {
                map: Some(quarry_soil_texture()),
                vertex_colors: true,
                transparent: true,
                depth_write: false,
                // Keeps the drift above the coplanar floor.
                polygon_offset: Some((-1.0, -1.0)),
                effect: Effect::Custom {
                    name: SAND_DRIFT,
                    params: Vec::new(),
                },
                extra_textures: vec![(GRIT, quarry_grit_texture())],
                ..Material::standard(0xffffff, 0.0, 1.0)
            })
        })
        .clone()
}

/// `sandstoneFooting(w, d, variant)`: the sand around a rock's footprint. It is
/// now the rock's own skirt ([`sandstone_rock`]), shaded as the floor in the
/// rock's draw, so the footing is an empty group: one blended draw fewer per
/// rock.
pub fn sandstone_footing(_w: f64, _d: f64, _variant: u32) -> Node {
    Node::group("")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sim::kinds::CoverKind;
    use crate::sim::quarry_layout::quarry_layout;
    use crate::sim::quarry_rock_shape::quarry_rock_variant;

    /// The drawn rock walks the collision shape's rings by `SHAPE_LEVELS` and
    /// `SHAPE_SIDES`, so the two must agree on its layout.
    #[test]
    fn rock_grid_has_the_collision_rings_and_cap() {
        for setting in [RockSetting::Ground, RockSetting::Stacked] {
            let grid = rock_grid(2.0, 1.0, 3.0, 5, setting);
            assert_eq!(grid.len(), SHAPE_LEVELS.len() * SHAPE_SIDES + 1);
        }
    }

    /// Shells hit a cover rock where it is drawn: no corner of its stone stands off the
    /// collision shape, and next to none of that shape stands proud of the stone.
    #[test]
    fn cover_rocks_are_drawn_where_shells_hit_them() {
        // The east half mirrors the west.
        let layout = quarry_layout();
        let rocks = layout
            .iter()
            .filter(|c| c.kind == CoverKind::Rock && c.x <= 0.0);
        for rock in rocks {
            let variant = quarry_rock_variant(rock.x, rock.z);
            let grid = rock_grid(rock.w, rock.h, rock.d, variant, RockSetting::Drift);
            let hull = collider_faces(&grid);
            let mesh = sandstone_rock_mesh(rock.w, rock.h, rock.d, variant, RockSetting::Drift);
            // The stone itself, without the scree and the skirt at its toe.
            let stone: Vec<[DVec3; 3]> = mesh_triangles(&mesh)
                .into_iter()
                .zip(mesh.uvs.as_chunks::<3>().0)
                .filter(|(_, uvs)| uvs[0][1] > -1.5 && uvs[0][1] < 4.5)
                .map(|(triangle, _)| triangle)
                .collect();
            let off = |p: DVec3, faces: &[[DVec3; 3]]| {
                faces
                    .iter()
                    .map(|&face| closest_on_triangle(p, face).distance(p))
                    .fold(f64::INFINITY, f64::min)
            };
            for &p in stone.iter().flatten() {
                let away = off(p, &hull);
                assert!(away < COLLIDER_REACH + 0.01, "{away} at {p}");
            }
            let gaps: Vec<f64> = grid[SHAPE_SIDES..]
                .iter()
                .map(|&p| off(p, &stone))
                .collect();
            let widest = gaps.iter().copied().fold(0.0, f64::max);
            let close = gaps
                .iter()
                .filter(|&&gap| gap < COLLIDER_REACH * 1.3)
                .count();
            assert!(widest < 0.3, "{widest}");
            assert!(close * 10 >= gaps.len() * 9, "{close} of {}", gaps.len());
        }
    }
}
