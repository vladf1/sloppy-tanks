//! The walkable tops of each theme's spawn pads, so ground decals (tread marks,
//! blast rings) and mines lying on a pad draw on its deck instead of under it.
//!
//! The pads are presentation scenery: tanks drive over them at ground height and
//! the simulation never sees them. This is the renderer's own footprint of those
//! models, one flat deck, so a lookup only chooses a drawn height; it never moves
//! a mine, a mark or a blast in the simulation. The decks are `create_spawn_pads`'
//! hardstands and the harbor's steel plates (`HarborScenery`); the tests measure
//! the real pad meshes to keep them in step.

use std::f64::consts::{PI, TAU};

use sloppy_core::models::{SPAWN_PAD_RADIUS, SPAWN_PAD_TOP};
use sloppy_core::sim::arena::spawn_positions;
use sloppy_core::sim::{RenderState, Team, Vec2};

/// Ground decals on a pad sit this far above its deck: several depth-buffer steps
/// at the farthest overhead zoom (like the player ring's clearance), before their
/// polygon offset.
pub const PAD_DECAL_LIFT: f64 = 0.02;

/// The flat top of a theme's pads, centred on the spawn point: a disc with `sides`
/// corners, one of them on +Z (`CylinderGeometry`), and the height of its highest mark.
#[derive(Clone, Copy, Debug, PartialEq)]
struct Deck {
    radius: f64,
    sides: u32,
    top: f64,
}

/// The concrete hardstand of the village, the quarry, Senda and the extra levels.
const HARDSTAND: Deck = Deck {
    radius: SPAWN_PAD_RADIUS,
    sides: 32,
    top: SPAWN_PAD_TOP,
};

/// The harbor's twelve-sided steel plate.
const STEEL_PLATE: Deck = Deck {
    radius: 2.65,
    sides: 12,
    top: 0.06 + 0.04,
};

impl Deck {
    /// Whether the deck, or any point within `margin` of it, covers the point
    /// `(dx, dz)` from its centre.
    fn covers(&self, dx: f64, dz: f64, margin: f64) -> bool {
        let r = dx.hypot(dz);
        let sector = TAU / f64::from(self.sides);
        // Angle from the nearest side's midpoint, which lies half a sector past each
        // corner. The circle trims the grown corners.
        let angle = dx.atan2(dz).rem_euclid(sector) - sector / 2.0;
        r * angle.cos() <= self.radius * (PI / f64::from(self.sides)).cos() + margin
            && r <= self.radius + margin
    }
}

/// The spawn-pad decks of the current map, rebuilt when the theme or scale changes.
#[derive(Clone, Debug, PartialEq)]
pub struct SpawnPadDecks {
    theme: String,
    scale: f64,
    deck: Deck,
    /// The spawn points the pads lie on.
    centers: Vec<Vec2>,
}

impl Default for SpawnPadDecks {
    fn default() -> Self {
        Self::new("village", 1.0)
    }
}

impl SpawnPadDecks {
    /// Pads of the theme's scenery: the harbor has steel plates, every other map the
    /// hardstand (extra levels place it at their scale).
    pub fn new(theme: &str, scale: f64) -> Self {
        // Themed scenery places its pads for the standard arena.
        let placement = if matches!(theme, "village" | "harbor" | "quarry") {
            1.0
        } else {
            scale
        };
        Self {
            theme: theme.to_owned(),
            scale,
            deck: if theme == "harbor" {
                STEEL_PLATE
            } else {
                HARDSTAND
            },
            centers: [Team::Blue, Team::Red]
                .into_iter()
                .flat_map(|team| spawn_positions(team, placement))
                .collect(),
        }
    }

    /// Follow the rendered map; cheap when nothing changed.
    pub fn sync(&mut self, state: &RenderState) {
        if self.theme != state.map_theme || self.scale != state.map_scale {
            *self = Self::new(&state.map_theme, state.map_scale);
        }
    }

    /// The top of the pad deck within `radius` of `(x, z)`: what a mine of that
    /// radius, or a ring spreading that far, has to clear.
    pub fn top_within(&self, x: f64, z: f64, radius: f64) -> Option<f64> {
        let reach = self.deck.radius + radius;
        self.centers
            .iter()
            .map(|center| (x - center.x, z - center.z))
            .any(|(dx, dz)| {
                dx.abs() <= reach && dz.abs() <= reach && self.deck.covers(dx, dz, radius)
            })
            .then_some(self.deck.top)
    }

    /// The height of a ground decal at `(x, z)`: `ground` on open ground, or
    /// just above the deck within `radius` on a pad.
    pub fn decal_height(&self, x: f64, z: f64, radius: f64, ground: f64) -> f64 {
        self.top_within(x, z, radius)
            .map_or(ground, |top| ground.max(top + PAD_DECAL_LIFT))
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use glam::{DMat4, DVec3};
    use sloppy_core::geometry::widen;
    use sloppy_core::models::{HarborScenery, create_spawn_pads};
    use sloppy_core::scene::Node;
    use std::sync::LazyLock;

    /// Pad decks are ankle-high; anything above is a post, a cap or a vessel.
    const DECK_CEILING: f64 = 0.3;

    type Triangle = [DVec3; 3];

    /// The triangles of `node` below the deck ceiling that reach into the square of
    /// half-size `extent` around `center`.
    fn triangles_near(node: &Node, center: Vec2, extent: f64) -> Vec<Triangle> {
        let mut triangles = Vec::new();
        node.traverse(DMat4::IDENTITY, &mut |part, world| {
            let Some(drawable) = &part.drawable else {
                return;
            };
            let matrices: Vec<DMat4> = match &drawable.instances {
                None => vec![world],
                Some(instances) => instances.iter().map(|i| world * i.matrix).collect(),
            };
            let mesh = &drawable.mesh;
            let count = mesh.indices.as_ref().map_or(mesh.positions.len(), Vec::len);
            let index = |i: usize| mesh.indices.as_ref().map_or(i, |ix| ix[i] as usize);
            for matrix in matrices {
                for t in (0..count).step_by(3) {
                    let triangle = [0, 1, 2]
                        .map(|k| matrix.transform_point3(widen(mesh.positions[index(t + k)])));
                    let low = triangle.iter().all(|p| p.y < DECK_CEILING);
                    let near = |f: fn(&DVec3) -> f64, c: f64| {
                        let (min, max) = triangle
                            .iter()
                            .map(f)
                            .fold((f64::MAX, f64::MIN), |(a, b), v| (a.min(v), b.max(v)));
                        max >= c - extent && min <= c + extent
                    };
                    if low && near(|p| p.x, center.x) && near(|p| p.z, center.z) {
                        triangles.push(triangle);
                    }
                }
            }
        });
        triangles
    }

    /// The highest triangle over `(x, z)`: the surface a decal there must clear.
    fn surface_top<'a>(
        triangles: impl IntoIterator<Item = &'a Triangle>,
        x: f64,
        z: f64,
    ) -> Option<f64> {
        triangles
            .into_iter()
            .filter_map(|&[a, b, c]| height_over(a, b, c, x, z))
            .fold(None, |top: Option<f64>, y| {
                Some(top.map_or(y, |t| t.max(y)))
            })
    }

    /// Side of a [`DeckSurface`] bin, metres.
    const BIN: f64 = 0.1;

    /// The deck triangles around a spawn point, binned by their footprint so a
    /// height lookup tests only the few triangles whose bounds hold the point: the
    /// tests sample tens of thousands of points against thousands of triangles.
    pub(crate) struct DeckSurface {
        triangles: Vec<Triangle>,
        /// Corner of bin (0, 0), the low X and Z of the sampled square.
        origin: Vec2,
        side: usize,
        bins: Vec<Vec<u32>>,
    }

    impl DeckSurface {
        /// The triangles of `node` that reach into the square of half-size `extent`
        /// around `center`.
        fn near(node: &Node, center: Vec2, extent: f64) -> Self {
            // A rounding error's margin, so a point a barycentric test accepts on a
            // triangle's edge always falls in one of its bins.
            const MARGIN: f64 = 1e-9;
            let triangles = triangles_near(node, center, extent);
            let origin = Vec2::new(center.x - extent, center.z - extent);
            let side = (extent * 2.0 / BIN).ceil() as usize + 1;
            let last = (side - 1) as f64;
            let mut bins = vec![Vec::new(); side * side];
            for (index, triangle) in triangles.iter().enumerate() {
                let range = |f: fn(&DVec3) -> f64, low: f64| {
                    let (min, max) = triangle
                        .iter()
                        .map(f)
                        .fold((f64::MAX, f64::MIN), |(a, b), v| (a.min(v), b.max(v)));
                    let bin = |v: f64| ((v - low) / BIN).floor().clamp(0.0, last) as usize;
                    bin(min - MARGIN)..=bin(max + MARGIN)
                };
                for i in range(|p| p.x, origin.x) {
                    for j in range(|p| p.z, origin.z) {
                        bins[i * side + j].push(index as u32);
                    }
                }
            }
            Self {
                triangles,
                origin,
                side,
                bins,
            }
        }

        /// The highest triangle over `(x, z)`, as a scan of every triangle finds it.
        pub(crate) fn top(&self, x: f64, z: f64) -> Option<f64> {
            let bin = |v: f64, low: f64| {
                let cell = ((v - low) / BIN).floor();
                (cell >= 0.0 && cell < self.side as f64).then_some(cell as usize)
            };
            match (bin(x, self.origin.x), bin(z, self.origin.z)) {
                (Some(i), Some(j)) => surface_top(
                    self.bins[i * self.side + j]
                        .iter()
                        .map(|&index| &self.triangles[index as usize]),
                    x,
                    z,
                ),
                // Outside the binned square, whose clamped edge bins hold only the
                // triangles reaching into it.
                _ => surface_top(&self.triangles, x, z),
            }
        }
    }

    /// Half-size of the square around a spawn point the pad tests sample.
    const SAMPLED_EXTENT: f64 = 4.7;

    /// Each theme's real pad decks (the harbor's inside its whole scenery) around
    /// the blue and red middle spawn points at scale 1, built once for the tests
    /// that sample them.
    pub(crate) fn theme_deck_surfaces() -> &'static [(&'static str, [DeckSurface; 2])] {
        static SURFACES: LazyLock<Vec<(&'static str, [DeckSurface; 2])>> = LazyLock::new(|| {
            pad_models()
                .into_iter()
                .map(|(theme, pads)| (theme, team_deck_surfaces(&pads, 1.0)))
                .collect()
        });
        &SURFACES
    }

    /// The deck surfaces around each team's middle spawn point, blue first.
    fn team_deck_surfaces(pads: &Node, scale: f64) -> [DeckSurface; 2] {
        [Team::Blue, Team::Red]
            .map(|team| DeckSurface::near(pads, spawn_positions(team, scale)[1], SAMPLED_EXTENT))
    }

    /// Height of a non-vertical triangle above `(x, z)`, if it covers that point.
    fn height_over(a: DVec3, b: DVec3, c: DVec3, x: f64, z: f64) -> Option<f64> {
        let det = (b.z - c.z) * (a.x - c.x) + (c.x - b.x) * (a.z - c.z);
        if det.abs() < 1e-12 {
            return None;
        }
        let u = ((b.z - c.z) * (x - c.x) + (c.x - b.x) * (z - c.z)) / det;
        let v = ((c.z - a.z) * (x - c.x) + (a.x - c.x) * (z - c.z)) / det;
        let w = 1.0 - u - v;
        (u >= 0.0 && v >= 0.0 && w >= 0.0).then_some(u * a.y + v * b.y + w * c.y)
    }

    /// Every sample on and around one pad per team: a decal lifted there clears
    /// the real deck without floating far above it, and lifts only where a deck is.
    fn assert_decks_match(theme: &str, surfaces: &[DeckSurface; 2], scale: f64) {
        const STEP: f64 = 0.05;
        const EXTENT: f64 = 4.6;
        // Where a flat-sided footprint stands in for a chevron or a gapped rim.
        const EDGE: f64 = 0.1;
        const MAX_FLOAT: f64 = 0.045;
        let decks = SpawnPadDecks::new(theme, scale);
        for (team, surface) in [Team::Blue, Team::Red].into_iter().zip(surfaces) {
            let center = spawn_positions(team, scale)[1];
            let steps = (EXTENT * 2.0 / STEP) as usize;
            // Offset off the exact tier edges the grid would otherwise hit.
            let at = |i: usize, j: usize| {
                (
                    center.x - EXTENT + i as f64 * STEP + 0.0013,
                    center.z - EXTENT + j as f64 * STEP + 0.0017,
                )
            };
            // The deck under each sample; floors and ground paint under the 7.5 cm tread
            // marks are not pad decks.
            let decks_under: Vec<Vec<Option<f64>>> = (0..=steps)
                .map(|i| {
                    (0..=steps)
                        .map(|j| {
                            let (x, z) = at(i, j);
                            surface.top(x, z).filter(|&y| y > 0.05)
                        })
                        .collect()
                })
                .collect();
            let reach = (EDGE / STEP) as usize;
            let mut lifted = 0;
            for i in 0..=steps {
                for j in 0..=steps {
                    let (x, z) = at(i, j);
                    let height = decks.decal_height(x, z, 0.0, 0.0);
                    if let Some(deck) = decks_under[i][j] {
                        lifted += 1;
                        assert!(
                            height > deck + 0.004 && height < deck + MAX_FLOAT,
                            "{theme} decal {height} over deck {deck} at {x} {z}"
                        );
                    } else if height > 0.0 {
                        // A lift off the model must hug a deck edge.
                        let near = (i.saturating_sub(reach)..=(i + reach).min(steps)).any(|a| {
                            (j.saturating_sub(reach)..=(j + reach).min(steps))
                                .any(|b| decks_under[a][b].is_some())
                        });
                        assert!(
                            near,
                            "{theme} decal lifted to {height} off the pad at {x} {z}"
                        );
                    }
                }
            }
            assert!(lifted > 1000, "{theme} sampled only {lifted} deck points");
        }
    }

    /// Each theme's real pad models (the harbor's inside its whole scenery).
    fn pad_models() -> [(&'static str, Node); 3] {
        [
            ("village", create_spawn_pads(1.0)),
            ("harbor", HarborScenery::new().root),
            ("quarry", create_spawn_pads(1.0)),
        ]
    }

    #[test]
    fn decks_follow_every_themes_spawn_pad_models() {
        for (theme, surfaces) in theme_deck_surfaces() {
            assert_decks_match(theme, surfaces, 1.0);
        }
        let superstress = team_deck_surfaces(&create_spawn_pads(0.65), 0.65);
        assert_decks_match("superstress", &superstress, 0.65);
    }

    #[test]
    fn open_ground_keeps_its_decal_height() {
        for theme in ["village", "harbor", "quarry", "stress-test"] {
            let decks = SpawnPadDecks::new(theme, 1.0);
            let top = |x, z| decks.top_within(x, z, 0.0);
            for (x, z) in [(0.0, 0.0), (-40.0, -23.0), (53.0, 11.5), (-53.0, 30.0)] {
                assert_eq!(top(x, z), None, "{theme} {x} {z}");
                assert_eq!(decks.decal_height(x, z, 0.0, 0.075), 0.075);
            }
            assert!(top(-53.0, -23.0).is_some(), "{theme} pad centre");
            assert!(top(53.0, 46.0).is_some(), "{theme} red pad");
        }
    }

    #[test]
    fn a_radius_reaches_the_pad_from_beside_it() {
        let decks = SpawnPadDecks::new("village", 1.0);
        // Four metres in front of a blue pad's middle: past its kerb.
        assert_eq!(decks.top_within(-49.0, 0.0, 0.0), None);
        assert_eq!(decks.top_within(-49.0, 0.0, 1.2), None);
        assert_eq!(decks.top_within(-49.0, 0.0, 1.5), Some(SPAWN_PAD_TOP));
    }
}
