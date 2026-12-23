//! Spawn pads: a low concrete hardstand in a rusted steel kerb, painted in the team's
//! colour with a broad chevron that points into the arena and a broken band round it.
//! Tanks have worn the paint through, chipped it and printed their tracks across.
//!
//! Every pad of a team is one instanced mesh. Its paint, dirt, prints and chips are
//! vertex colours over the concrete every map with these pads already loads.

use std::f64::consts::{FRAC_PI_4, PI, TAU};

use glam::{DMat4, DVec2, DVec3};

use super::batching::vertex_material;
use super::concrete_surfaces::concrete_material;
use super::model_primitives::{Cache, TEAM_COLORS, shadow_receiver};
use crate::geometry::Mesh;
use crate::geometry::math::{hex_to_linear, smoothstep};
use crate::scene::{Instance, Node};
use crate::sim::arena::spawn_positions;
use crate::sim::kinds::Team;
use crate::sim::math::Random;
use crate::sim::math::Vec2;

/// Radius of a pad over its kerb, and the height of its highest mark. The renderer
/// lifts tread marks, mines and rings over it (`effects::spawn_pad_decks`).
pub const SPAWN_PAD_RADIUS: f64 = 2.62;
pub const SPAWN_PAD_TOP: f64 = 0.16;
/// Heights of the slab, the paint on it and the prints and chips over the paint: a
/// depth-buffer step or two apart at the farthest zoom.
const SLAB_TOP: f64 = 0.14;
const PAINT_TOP: f64 = 0.15;
/// Inner edge of the steel kerb round the slab.
const KERB_INNER: f64 = 2.46;
const SECTORS: usize = 32;
/// Rings of the slab's vertices, which carry its stains.
const SLAB_RINGS: [f64; 6] = [0.45, 0.95, 1.4, 1.8, 2.15, KERB_INNER];
/// The painted band round the slab: its edges, and its arcs' share of the circle.
const BAND: [f64; 2] = [1.98, 2.36];
const BAND_ARCS: usize = 8;
const BAND_FILL: f64 = 0.9;
/// The chevron, pointing along +x: its tip, its arms' feet and how wide they are painted.
const CHEVRON_TIP: f64 = 1.5;
const CHEVRON_FOOT: [f64; 2] = [-0.55, 1.5];
const CHEVRON_WIDTH: f64 = 0.7;
/// Tracks drive over the pad this far either side of its middle; their prints are
/// bars this long and wide at this pitch, and this share of them has worn away.
const TRACK_AT: f64 = 0.98;
const PRINT: [f64; 2] = [0.5, 0.085];
const PRINT_PITCH: f64 = 0.2;
const PRINTS_LOST: f64 = 0.34;
/// Chips knocked out of the paint, their radii, and how far in from a stroke's edge
/// their middles lie: the strokes themselves stay whole, so they read at once.
const CHIPS: usize = 40;
const CHIP_EDGE: f64 = 0.05;
const CHIP: [f64; 2] = [0.03, 0.13];
/// Metres one tile of the concrete spans on a pad, its average colour, and the pad's own
/// concrete, kerb and dirt (sRGB).
const TILE: f64 = 2.6;
const CONCRETE_AVERAGE: u32 = 0xb5afa5;
const SLAB: u32 = 0x8d877b;
const KERB: u32 = 0x4a3a30;
const KERB_BARE: u32 = 0x6d6a66;
const DIRT: u32 = 0x5c4d3b;
/// Worn paint against the team's own colour: how much of its saturation it keeps, and
/// how bright it still is.
const PAINT_SATURATION: f64 = 0.82;
const PAINT_WEAR: f64 = 0.64;

/// `color` as the vertex colour that paints it over the concrete's average.
fn over_concrete(color: u32) -> [f64; 3] {
    let (paint, average) = (hex_to_linear(color), hex_to_linear(CONCRETE_AVERAGE));
    std::array::from_fn(|k| paint[k] / average[k])
}

/// The team's paint, greyed by sun and dust, as a vertex colour.
fn faded_paint(team: Team) -> [f64; 3] {
    let own = hex_to_linear(TEAM_COLORS[team.index()]);
    let grey = 0.2126 * own[0] + 0.7152 * own[1] + 0.0722 * own[2];
    let average = hex_to_linear(CONCRETE_AVERAGE);
    std::array::from_fn(|k| (grey + (own[k] - grey) * PAINT_SATURATION) / average[k])
}

fn mix(a: [f64; 3], b: [f64; 3], t: f64) -> [f64; 3] {
    std::array::from_fn(|k| a[k] + (b[k] - a[k]) * t)
}

fn scaled(a: [f64; 3], t: f64) -> [f64; 3] {
    a.map(|v| v * t)
}

/// Smooth noise in 0..1 over the pad, for its stains.
fn blotch(p: DVec2, scale: f64) -> f64 {
    let q = p * scale + DVec2::new(37.2, 11.7);
    let cell = q.floor();
    let f = q - cell;
    let u = f * f * (DVec2::splat(3.0) - 2.0 * f);
    let at = |dx: f64, dy: f64| {
        let (x, y) = ((cell.x + dx) as i32, (cell.y + dy) as i32);
        Random::new(f64::from(x.wrapping_mul(7_919) ^ y.wrapping_mul(104_729))).next()
    };
    let low = at(0.0, 0.0) + (at(1.0, 0.0) - at(0.0, 0.0)) * u.x;
    let high = at(0.0, 1.0) + (at(1.0, 1.0) - at(0.0, 1.0)) * u.x;
    low + (high - low) * u.y
}

/// A mesh in the pad's frame, built from flat, upward polygons.
#[derive(Default)]
struct Pad {
    mesh: Mesh,
    paint: [f64; 3],
}

impl Pad {
    fn vertex(&mut self, p: DVec2, y: f64, normal: DVec3, color: [f64; 3]) -> u32 {
        let index = self.mesh.positions.len() as u32;
        self.mesh.positions.push([p.x as f32, y as f32, p.y as f32]);
        self.mesh.normals.push(normal.as_vec3().to_array());
        self.mesh
            .uvs
            .push([(p.x / TILE) as f32, (p.y / TILE) as f32]);
        self.mesh.colors.push(color.map(|c| c as f32));
        index
    }

    /// A triangle seen from above, whichever way its corners run.
    fn triangle(&mut self, corners: [u32; 3]) {
        let [a, b, c] = corners.map(|i| {
            let [x, _, z] = self.mesh.positions[i as usize];
            DVec2::new(x.into(), z.into())
        });
        let up = (b - a).perp_dot(c - a) < 0.0;
        let [i, j, k] = corners;
        self.mesh
            .indices
            .get_or_insert_with(Vec::new)
            .extend(if up { [i, j, k] } else { [i, k, j] });
    }

    /// A strip of quads between two lines of vertices.
    fn strip(&mut self, a: &[u32], b: &[u32]) {
        for (a, b) in a.windows(2).zip(b.windows(2)) {
            self.triangle([a[0], a[1], b[1]]);
            self.triangle([a[0], b[1], b[0]]);
        }
    }

    /// A flat convex polygon round `centre`.
    fn fan(&mut self, points: &[DVec2], y: f64, color: impl Fn(DVec2) -> [f64; 3]) {
        let corners: Vec<u32> = points
            .iter()
            .map(|&p| self.vertex(p, y, DVec3::Y, color(p)))
            .collect();
        for pair in corners[1..].windows(2) {
            self.triangle([corners[0], pair[0], pair[1]]);
        }
    }

    /// The bare slab's colour at `p`: blotched, dirty toward the kerb where the wind
    /// leaves the ground's dust, and dark with oil where engines stand.
    fn slab(&self, p: DVec2) -> [f64; 3] {
        let r = p.length();
        let tone = 0.74 + 0.5 * blotch(p, 1.1);
        let dirt =
            (smoothstep(r, 1.2, KERB_INNER) * 0.55 + 0.7 * blotch(p, 1.9) - 0.2).clamp(0.0, 0.85);
        let oil = smoothstep(blotch(p * 1.3 + DVec2::splat(9.0), 1.2), 0.6, 0.95) * 0.5;
        let concrete = scaled(over_concrete(SLAB), tone);
        scaled(mix(concrete, over_concrete(DIRT), dirt), 1.0 - oil)
    }

    /// The team's paint at `p`, a little dusty in patches.
    fn painted(&self, p: DVec2) -> [f64; 3] {
        let patch = smoothstep(blotch(p + DVec2::splat(4.0), 2.6), 0.4, 0.9);
        let tone = PAINT_WEAR * (0.8 + 0.4 * blotch(p, 1.7));
        mix(scaled(self.paint, tone), self.slab(p), 0.05 + 0.13 * patch)
    }

    /// Whether the chevron or the band is painted at `p`.
    fn is_painted(p: DVec2) -> bool {
        let r = p.length();
        let arc = (p.y.atan2(p.x) / TAU * BAND_ARCS as f64).rem_euclid(1.0) - 0.5;
        let on_band = r > BAND[0] && r < BAND[1] && arc.abs() < BAND_FILL / 2.0;
        on_band || chevron_across(p).abs() < CHEVRON_WIDTH / 2.0
    }

    /// How far `p` lies inside the edge of the nearer stroke; negative outside both.
    fn paint_edge(p: DVec2) -> f64 {
        let r = p.length();
        let arc = (p.y.atan2(p.x) / TAU * BAND_ARCS as f64).rem_euclid(1.0) - 0.5;
        let end = (BAND_FILL / 2.0 - arc.abs()) * TAU / BAND_ARCS as f64 * r;
        let band = (r - BAND[0]).min(BAND[1] - r).min(end);
        band.max(CHEVRON_WIDTH / 2.0 - chevron_across(p).abs())
    }

    fn surface(&self, p: DVec2) -> [f64; 3] {
        if Self::is_painted(p) {
            self.painted(p)
        } else {
            self.slab(p)
        }
    }
}

/// The middle of the chevron's stroke: its tip's and an arm's foot (+z side).
fn chevron_spine() -> [DVec2; 2] {
    [
        DVec2::new(CHEVRON_TIP - CHEVRON_WIDTH * 0.62, 0.0),
        DVec2::from_array(CHEVRON_FOOT),
    ]
}

/// How far `p` lies across the nearer arm from its middle; infinite past its ends.
fn chevron_across(p: DVec2) -> f64 {
    let [tip, foot] = chevron_spine();
    let p = DVec2::new(p.x, p.y.abs());
    let along = (foot - tip).normalize();
    let t = (p - tip).dot(along);
    if t < -CHEVRON_WIDTH / 2.0 || t > tip.distance(foot) {
        return f64::INFINITY;
    }
    (p - tip).perp_dot(along)
}

fn polar(r: f64, angle: f64) -> DVec2 {
    DVec2::from_angle(angle) * r
}

/// The slab and its steel kerb, down to the ground.
fn slab(pad: &mut Pad) {
    let ring = |pad: &mut Pad, r: f64| -> Vec<u32> {
        (0..=SECTORS)
            .map(|k| {
                let p = polar(r, k as f64 / SECTORS as f64 * TAU);
                pad.vertex(p, SLAB_TOP, DVec3::Y, pad.slab(p))
            })
            .collect()
    };
    let centre = pad.vertex(DVec2::ZERO, SLAB_TOP, DVec3::Y, pad.slab(DVec2::ZERO));
    let mut inner = ring(pad, SLAB_RINGS[0]);
    for pair in inner.windows(2) {
        pad.triangle([centre, pair[0], pair[1]]);
    }
    for &r in &SLAB_RINGS[1..] {
        let outer = ring(pad, r);
        pad.strip(&inner, &outer);
        inner = outer;
    }
    // The kerb: a flat steel ring, rusted, bare where tracks climb it, then its side.
    let steel = |p: DVec2| {
        let bare = smoothstep(blotch(p, 1.6), 0.45, 0.9);
        let rust = scaled(over_concrete(KERB), 0.7 + 0.6 * blotch(p, 3.1));
        mix(rust, over_concrete(KERB_BARE), bare)
    };
    let line = |pad: &mut Pad, r: f64, y: f64, out: bool, shade: f64| -> Vec<u32> {
        (0..=SECTORS)
            .map(|k| {
                let p = polar(r, k as f64 / SECTORS as f64 * TAU);
                let normal = if out {
                    DVec3::new(p.x, 0.0, p.y).normalize()
                } else {
                    DVec3::Y
                };
                pad.vertex(p, y, normal, scaled(steel(p), shade))
            })
            .collect()
    };
    let top = [
        line(pad, KERB_INNER, SLAB_TOP + 0.004, false, 0.8),
        line(pad, SPAWN_PAD_RADIUS, SLAB_TOP + 0.004, false, 1.0),
    ];
    pad.strip(&top[0], &top[1]);
    let side = [
        line(pad, SPAWN_PAD_RADIUS, SLAB_TOP + 0.004, true, 0.8),
        line(pad, SPAWN_PAD_RADIUS, 0.0, true, 0.45),
    ];
    let indices = pad.mesh.indices.get_or_insert_with(Vec::new);
    for (a, b) in side[0].windows(2).zip(side[1].windows(2)) {
        indices.extend([a[0], a[1], b[1], a[0], b[1], b[0]]);
    }
}

/// A painted stroke `width` across along `spine`, its edges ragged where it flaked.
fn stroke(pad: &mut Pad, spine: &[(DVec2, DVec2)], width: f64, rng: &mut Random) {
    let lines: [Vec<u32>; 3] = [-0.5, 0.0, 0.5].map(|side| {
        spine
            .iter()
            .map(|&(p, across)| {
                let flaked = if side == 0.0 {
                    0.0
                } else {
                    rng.range(-0.015, 0.045)
                };
                let p = p + across * side * (width - 2.0 * flaked);
                pad.vertex(p, PAINT_TOP, DVec3::Y, pad.painted(p))
            })
            .collect()
    });
    pad.strip(&lines[0], &lines[1]);
    pad.strip(&lines[1], &lines[2]);
}

/// The team's marks: the chevron that points into the arena and the band round it.
fn paint(pad: &mut Pad, rng: &mut Random) {
    const STEPS: usize = 14;
    let [tip, foot] = chevron_spine();
    let arm = (foot - tip).normalize();
    let outer = DVec2::new(arm.y, -arm.x);
    // The strokes are mitred at the tip: the first square section along an arm is where
    // its inner edge has left the axis.
    let first = CHEVRON_WIDTH / 2.0 * outer.y / arm.y + 0.02;
    let length = tip.distance(foot);
    let section = |k: usize| {
        let along = first + (length - first) * k as f64 / STEPS as f64;
        (tip + arm * along, outer)
    };
    let mirror = DVec2::new(1.0, -1.0);
    let spine: Vec<(DVec2, DVec2)> = (0..=STEPS)
        .rev()
        .map(|k| {
            let (p, across) = section(k);
            (p * mirror, across * mirror)
        })
        .chain([(tip, DVec2::X / outer.x)])
        .chain((0..=STEPS).map(section))
        .collect();
    stroke(pad, &spine, CHEVRON_WIDTH, rng);
    let middle = (BAND[0] + BAND[1]) / 2.0;
    for arc in 0..BAND_ARCS {
        let span = TAU / BAND_ARCS as f64 * BAND_FILL;
        let centre = (arc as f64 + 0.5) * FRAC_PI_4;
        let start = centre - span / 2.0 + rng.range(0.0, 0.08);
        let end = centre + span / 2.0 - rng.range(0.0, 0.08);
        let spine: Vec<(DVec2, DVec2)> = (0..=10)
            .map(|k| {
                let angle = start + (end - start) * f64::from(k) / 10.0;
                (polar(middle, angle), polar(1.0, angle))
            })
            .collect();
        stroke(pad, &spine, BAND[1] - BAND[0], rng);
    }
}

/// What tanks left: their tracks' prints, over paint and concrete alike, and the chips
/// their links knocked out of the paint.
fn wear(pad: &mut Pad, rng: &mut Random) {
    let bars = (2.0 * KERB_INNER / PRINT_PITCH) as usize;
    for side in [-1.0, 1.0] {
        let drift = rng.range(-0.05, 0.05);
        for bar in 0..bars {
            let x = -KERB_INNER + PRINT_PITCH * (bar as f64 + 0.5);
            let lost = rng.next() < PRINTS_LOST;
            let depth = rng.range(0.55, 0.8);
            let z = side * TRACK_AT + drift * x;
            let half = DVec2::from_array(PRINT) / 2.0;
            // In three lengths, so a bar takes on what it crosses.
            for k in 0..3 {
                let from = z - half.x + PRINT[0] / 3.0 * f64::from(k);
                let to = from + PRINT[0] / 3.0;
                let middle = DVec2::new(x, (from + to) / 2.0);
                if lost || rng.next() < 0.14 || middle.length() > KERB_INNER - 0.1 {
                    continue;
                }
                let under = pad.surface(middle);
                // Only a trace on the paint, which stays clean enough to read.
                let color = if Pad::is_painted(middle) {
                    scaled(under, 0.5 + 0.5 * depth)
                } else {
                    scaled(mix(under, over_concrete(DIRT), 0.45), depth)
                };
                let points = [(-half.y, from), (half.y, from), (half.y, to), (-half.y, to)];
                pad.fan(
                    &points.map(|(dx, z)| DVec2::new(x + dx, z)),
                    SPAWN_PAD_TOP,
                    |_| color,
                );
            }
        }
    }
    let mut left = CHIPS;
    for _ in 0..CHIPS * 12 {
        let at = polar(BAND[1] * rng.next().sqrt(), rng.range(0.0, TAU));
        if left == 0 {
            break;
        }
        if Pad::paint_edge(at).abs() > CHIP_EDGE {
            continue;
        }
        left -= 1;
        let radius = CHIP[0] + (CHIP[1] - CHIP[0]) * rng.next().powi(2);
        let turn = rng.range(0.0, PI);
        let points: Vec<DVec2> = (0..6)
            .map(|k| {
                let p = polar(radius * rng.range(0.6, 1.1), f64::from(k) / 6.0 * TAU);
                at + DVec2::from_angle(turn).rotate(p * DVec2::new(1.35, 0.8))
            })
            .collect();
        let bare = pad.slab(at);
        pad.fan(&points, SPAWN_PAD_TOP, |_| bare);
    }
}

fn pad_mesh(team: Team) -> Mesh {
    let mut pad = Pad {
        paint: faded_paint(team),
        ..Pad::default()
    };
    let mut rng = Random::new(4_057.0 + team.index() as f64);
    slab(&mut pad);
    paint(&mut pad, &mut rng);
    wear(&mut pad, &mut rng);
    pad.mesh
}

/// Both teams' pads at the spawn points of an arena at `scale`: one draw a team.
pub fn create_spawn_pads(scale: f64) -> Node {
    static PADS: Cache<usize, Mesh> = Cache::new("spawn_pads::PADS");
    let mut pads = Node::group("spawn-pads");
    let material = vertex_material(&concrete_material());
    for team in [Team::Blue, Team::Red] {
        let mesh = PADS.get_or_insert(team.index(), || pad_mesh(team));
        // Too low to cast a shadow that shows, and its flat top would shade itself.
        let mut node = shadow_receiver(mesh, material.clone());
        // The chevron points along +x, into the arena from the blue side.
        let turn = if team == Team::Blue { 0.0 } else { PI };
        if let Some(drawable) = &mut node.drawable {
            drawable.instances = Some(
                spawn_positions(team, scale)
                    .map(|Vec2 { x, z }| Instance {
                        matrix: DMat4::from_translation(DVec3::new(x, 0.0, z))
                            * DMat4::from_rotation_y(turn),
                        color: None,
                    })
                    .to_vec(),
            );
        }
        pads.children.push(node);
    }
    pads
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_pad_is_flat_upward_and_within_its_stated_size() {
        for team in [Team::Blue, Team::Red] {
            let mesh = pad_mesh(team);
            let indices = mesh.indices.as_ref().unwrap();
            assert!(indices.len() / 3 < 1_600, "{} triangles", indices.len() / 3);
            for p in &mesh.positions {
                let [x, y, z] = p.map(f64::from);
                assert!(x.hypot(z) < SPAWN_PAD_RADIUS + 1e-6 && y <= SPAWN_PAD_TOP + 1e-6);
            }
            for t in indices.chunks(3) {
                let [a, b, c] = [t[0], t[1], t[2]]
                    .map(|i| DVec3::from_array(mesh.positions[i as usize].map(f64::from)));
                assert!((b - a).cross(c - a).y > -1e-9, "a face looks down");
            }
        }
    }

    #[test]
    fn the_team_paint_covers_enough_to_read_at_once() {
        let mut painted = 0;
        let mut all = 0;
        for i in -26..=26 {
            for j in -26..=26 {
                let p = DVec2::new(f64::from(i), f64::from(j)) * 0.1;
                if p.length() < KERB_INNER {
                    all += 1;
                    painted += usize::from(Pad::is_painted(p));
                }
            }
        }
        assert!(painted * 100 > all * 25, "{painted} of {all}");
    }
}
