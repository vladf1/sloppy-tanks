//! The ground's relief under what is drawn. The simulation plays on a level floor on
//! every map; on Senda the drawn ground rolls over the tract's surveyed heights
//! (`sim::senda_terrain`), so the renderer raises each thing it draws by the ground's
//! height under it. Presentation and effects keep reckoning over the level floor and
//! are raised last: tanks and cover as they are placed, effect records as they upload.
//! Shells fly straight instead (`presentation::shell_flight`).

use glam::{Mat4, Quat, Vec2, Vec3};
use sloppy_core::sim::senda_terrain::{senda_height, senda_slope};

use crate::camera::PerspectiveCamera;
use crate::draw_list::InstanceRecord;
use crate::presentation::theme::Theme;

/// How high (m) over the ground a thing stops leaning with it, and by when it stands
/// level: a tank or wreck thrown up turns level as it leaves the slope.
const LEAN_HEIGHTS: (f32, f32) = (0.6, 3.0);
/// Half the span (m) a hull's height is taken over, so it rides the ground's facets.
const SEAT_REACH: f64 = 1.2;
/// The steps (m) a pointer's ray is walked in and how often the crossing is halved.
const PICK_STEP: f32 = 1.0;
const PICK_REACH: f32 = 400.0;
const PICK_HALVINGS: usize = 12;

/// How a pool's records take the ground's relief ([`Relief::raise_record`]).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Lay {
    /// Raised, keeping its shape and turn: chips, dust and glows.
    #[default]
    Upright,
    /// Raised and sheared along the ground's slope: tread marks.
    Sloped,
    /// Left as it is, for what is already placed over the ground: shells.
    Placed,
    /// Laid over the ground across its whole spread, clear of its bumps: blast rings.
    Spread,
    /// The same for firelight, which also clears the planting on the ground.
    Light,
    /// A beam along its y axis, each end raised by the ground under it.
    Span,
    /// The smoke puffs, which carry the ground's height to their shader.
    Puff,
    /// The streak pool: flights slope with the ground, firelight lies on it.
    Streak,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Relief {
    /// The level floor every other map is drawn on.
    #[default]
    Flat,
    Senda,
}

impl Relief {
    pub fn of(theme: Theme) -> Relief {
        match theme {
            Theme::Senda => Relief::Senda,
            _ => Relief::Flat,
        }
    }

    pub fn is_flat(self) -> bool {
        self == Relief::Flat
    }

    /// The ground's height (m) at `(x, z)`.
    pub fn height(self, x: f64, z: f64) -> f64 {
        match self {
            Relief::Flat => 0.0,
            Relief::Senda => senda_height(x, z),
        }
    }

    fn height_at(self, at: Vec3) -> f32 {
        self.height(f64::from(at.x), f64::from(at.z)) as f32
    }

    /// The height a hull at `(x, z)` rides at: the ground's over its footprint.
    pub fn seat(self, x: f64, z: f64) -> f64 {
        if self.is_flat() {
            return 0.0;
        }
        let r = SEAT_REACH;
        [(r, r), (r, -r), (-r, r), (-r, -r)]
            .map(|(dx, dz)| self.height(x + dx, z + dz))
            .iter()
            .sum::<f64>()
            / 4.0
    }

    /// The ground's slope at `(x, z)`: metres up a metre along x and along z.
    pub fn slope(self, x: f64, z: f64) -> Vec2 {
        match self {
            Relief::Flat => Vec2::ZERO,
            Relief::Senda => senda_slope(x, z).as_vec2(),
        }
    }

    /// The turn from level ground to the ground at `(x, z)`.
    pub fn lean(self, x: f64, z: f64) -> Quat {
        if self.is_flat() {
            return Quat::IDENTITY;
        }
        let slope = self.slope(x, z);
        Quat::from_rotation_arc(Vec3::Y, Vec3::new(-slope.x, 1.0, -slope.y).normalize())
    }

    /// The ground's frame at `(x, z)`: what stands there over the level floor, placed
    /// about that point, stands on the ground through it.
    pub fn frame(self, x: f64, z: f64) -> Mat4 {
        if self.is_flat() {
            return Mat4::IDENTITY;
        }
        let at = Vec3::new(x as f32, 0.0, z as f32);
        let up = Vec3::Y * self.height(x, z) as f32;
        Mat4::from_rotation_translation(self.lean(x, z), at + up) * Mat4::from_translation(-at)
    }

    /// A pose over the level floor, as it stands over the ground: raised under its
    /// middle and, near the ground, leaning with it.
    pub fn settle(self, position: Vec3, rotation: Quat) -> (Vec3, Quat) {
        if self.is_flat() {
            return (position, rotation);
        }
        let (x, z) = (f64::from(position.x), f64::from(position.z));
        let (near, far) = LEAN_HEIGHTS;
        let level = ((position.y - near) / (far - near)).clamp(0.0, 1.0);
        let lean = self.lean(x, z).slerp(Quat::IDENTITY, level);
        let foot = Vec3::new(position.x, self.seat(x, z) as f32, position.z);
        (foot + lean * (Vec3::Y * position.y), lean * rotation)
    }

    /// `at` over the level floor, raised over the ground.
    pub fn raise(self, at: Vec3) -> Vec3 {
        if self.is_flat() {
            return at;
        }
        at + Vec3::Y * self.height_at(at)
    }

    /// `at` over the ground, brought down over the level floor: what [`raise`](Self::raise)
    /// takes back to it.
    pub fn lower(self, at: Vec3) -> Vec3 {
        if self.is_flat() {
            return at;
        }
        at - Vec3::Y * self.height_at(at)
    }

    /// `slope` over the ground at `at` as it is over the level floor.
    pub fn lower_slope(self, at: Vec3, slope: Vec3) -> Vec3 {
        if self.is_flat() {
            return slope;
        }
        let ground = self.slope(f64::from(at.x), f64::from(at.z));
        slope - Vec3::Y * (ground.x * slope.x + ground.y * slope.z)
    }

    /// The point over the level floor under a screen position: where the ray through
    /// `ndc` first comes within `height` of the ground. On level ground, exactly
    /// [`PerspectiveCamera::pick_ground`].
    pub fn pick(self, camera: &PerspectiveCamera, ndc: Vec2, height: f32) -> Option<Vec3> {
        if self.is_flat() {
            return camera.pick_ground(ndc, height);
        }
        let inverse = camera.view_projection().inverse();
        let through = inverse.project_point3(Vec3::new(ndc.x, ndc.y, 0.5));
        let direction = (through - camera.position).normalize();
        let over = |t: f32| {
            let at = camera.position + direction * t;
            at.y - self.height_at(at) - height
        };
        let mut from = 0.0;
        while from < PICK_REACH {
            let to = from + PICK_STEP;
            if over(to) <= 0.0 {
                let (mut above, mut below) = (from, to);
                for _ in 0..PICK_HALVINGS {
                    let middle = (above + below) / 2.0;
                    if over(middle) > 0.0 {
                        above = middle;
                    } else {
                        below = middle;
                    }
                }
                return Some((camera.position + direction * below).with_y(height));
            }
            from = to;
        }
        None
    }

    /// `record` of a pool laid as `lay`, raised over the ground.
    pub fn raise_record(self, lay: Lay, record: &mut InstanceRecord) {
        if self.is_flat() {
            return;
        }
        let at = record.translation();
        let ground = self.height_at(at);
        let rows = &mut record.world_rows;
        // The rise of each axis along a slope.
        let shear = |rows: &mut [[f32; 4]; 3], slope: Vec2| {
            for axis in 0..3 {
                rows[1][axis] += slope.x * rows[0][axis] + slope.y * rows[2][axis];
            }
        };
        let slope = || self.slope(f64::from(at.x), f64::from(at.z));
        match lay {
            Lay::Placed => {}
            Lay::Upright => rows[1][3] += ground,
            Lay::Sloped => {
                shear(rows, slope());
                rows[1][3] += ground;
            }
            Lay::Spread | Lay::Light => {
                let axis = |k: usize| Vec3::new(rows[0][k], 0.0, rows[2][k]) / 2.0;
                let (across, along) = (axis(0), axis(2));
                let (plane, clear) = self.laid(at, across, along);
                shear(rows, plane);
                rows[1][3] += ground + clear;
                if lay == Lay::Light {
                    record.data[0] = PLANTING_CLEAR;
                }
            }
            Lay::Span => {
                let half = Vec3::new(rows[0][1], rows[1][1], rows[2][1]) / 2.0;
                let (low, high) = (self.height_at(at - half), self.height_at(at + half));
                rows[1][1] += high - low;
                rows[1][3] += (low + high) / 2.0;
            }
            Lay::Puff => {
                rows[1][3] += ground;
                record.data[3] = pack_ground(record.data[3], ground);
            }
            Lay::Streak => {
                let slope = slope();
                let [x, y, z, kind] = record.data;
                if kind > 4.5 {
                    // An opening's glow lies in the plane its direction is the normal of
                    // (`streak_vertex.wgsl`), which leans with the wreck.
                    record.data[0] = x - slope.x * y;
                    record.data[2] = z - slope.y * y;
                } else {
                    record.data[1] = y + slope.x * x + slope.y * z;
                }
                rows[1][3] += ground;
            }
        }
    }

    /// The slope a flat thing about `at`, reaching `across` and `along`, is laid at, and
    /// how far it stands off the ground under its middle to clear the ground under it.
    fn laid(self, at: Vec3, across: Vec3, along: Vec3) -> (Vec2, f32) {
        let ground = self.height_at(at);
        let reach = across.length().max(along.length()).max(0.1);
        let rise =
            |step: Vec3| (self.height_at(at + step) - self.height_at(at - step)) / (2.0 * reach);
        let plane = Vec2::new(rise(Vec3::X * reach), rise(Vec3::Z * reach));
        let mut clear = 0.0_f32;
        for (u, v) in LAID_PROBES {
            let step = across * u + along * v;
            let bump = self.height_at(at + step) - ground - plane.x * step.x - plane.y * step.z;
            clear = clear.max(bump);
        }
        (plane, clear.min(LAID_CLEAR))
    }
}

/// Where across a flat decal its clearance is taken, and the most it may stand off.
const LAID_PROBES: [(f32, f32); 12] = [
    (0.4, 0.0),
    (-0.4, 0.0),
    (0.0, 0.4),
    (0.0, -0.4),
    (0.8, 0.0),
    (-0.8, 0.0),
    (0.0, 0.8),
    (0.0, -0.8),
    (0.55, 0.55),
    (0.55, -0.55),
    (-0.55, 0.55),
    (-0.55, -0.55),
];
const LAID_CLEAR: f32 = 0.35;
/// How much nearer the eye (m) firelight is drawn, so the bank's groundcover, up to a
/// third of a metre tall, does not cut it into patches (`ground_light.wgsl`).
const PLANTING_CLEAR: f32 = 0.45;

/// A puff's softness (0..1) with the ground's height packed above it, in steps the
/// puff shader unpacks (`puff_vertex.wgsl`, `puff.wgsl`); on the level floor it carries
/// the softness alone.
fn pack_ground(softness: f32, ground: f32) -> f32 {
    let level = ((ground + PACK_LOWEST) / PACK_STEP).round().max(0.0) + 1.0;
    level * 2.0 + softness.clamp(0.0, 1.0)
}
const PACK_LOWEST: f32 = 8.0;
const PACK_STEP: f32 = 0.05;

#[cfg(test)]
mod tests {
    use super::*;

    /// A sloping spot of Senda's: the bank under the parkway.
    const BANK: (f64, f64) = (15.0, -58.0);

    fn camera(over: Vec3) -> PerspectiveCamera {
        let mut camera = PerspectiveCamera::new(38.0, 0.1, 400.0);
        camera.aspect = 1.6;
        camera.look_at(over + Vec3::new(0.0, 27.0, 21.0), over);
        camera
    }

    #[test]
    fn a_level_floor_leaves_everything_as_it_was() {
        let record = InstanceRecord::new(
            &Mat4::from_translation(Vec3::new(3.0, 0.5, -7.0)),
            [0.5; 4],
            [0.1, 0.2, 0.3, 0.4],
        );
        for lay in [
            Lay::Upright,
            Lay::Sloped,
            Lay::Placed,
            Lay::Spread,
            Lay::Light,
            Lay::Span,
            Lay::Puff,
            Lay::Streak,
        ] {
            let mut raised = record;
            Relief::Flat.raise_record(lay, &mut raised);
            assert_eq!(raised, record);
        }
        let camera = camera(Vec3::ZERO);
        let ndc = Vec2::new(0.3, -0.2);
        assert_eq!(
            Relief::Flat.pick(&camera, ndc, 1.0),
            camera.pick_ground(ndc, 1.0)
        );
        assert_eq!(Relief::Flat.frame(4.0, 5.0), Mat4::IDENTITY);
    }

    #[test]
    fn the_pointer_picks_the_point_drawn_under_it() {
        let (x, z) = BANK;
        let relief = Relief::Senda;
        let over = relief.raise(Vec3::new(x as f32, 1.0, z as f32));
        let camera = camera(over);
        for (dx, dz) in [(0.0, 0.0), (9.0, -6.0), (-12.0, 4.0), (3.0, 7.0)] {
            let wanted = Vec3::new(x as f32 + dx, 1.0, z as f32 + dz);
            let drawn = camera.project(relief.raise(wanted));
            let picked = relief
                .pick(&camera, Vec2::new(drawn.x, drawn.y), 1.0)
                .expect("ground under the pointer");
            assert!(picked.distance(wanted) < 0.05, "{picked} for {wanted}");
        }
    }

    #[test]
    fn a_beam_joins_what_both_its_ends_were_raised_with() {
        let relief = Relief::Senda;
        let (from, to) = (Vec3::new(10.0, 1.5, -60.0), Vec3::new(14.0, 1.2, -48.0));
        let along = to - from;
        let world = Mat4::from_scale_rotation_translation(
            Vec3::new(1.0, along.length(), 1.0),
            Quat::from_rotation_arc(Vec3::Y, along.normalize()),
            (from + to) / 2.0,
        );
        let mut record = InstanceRecord::new(&world, [1.0; 4], [0.0; 4]);
        relief.raise_record(Lay::Span, &mut record);
        let world = record.world();
        for (end, wanted) in [(-0.5, from), (0.5, to)] {
            let end = world.transform_point3(Vec3::Y * end);
            assert!(end.distance(relief.raise(wanted)) < 1e-3, "{end}");
        }
    }

    #[test]
    fn what_rests_leans_with_the_ground_and_what_flies_does_not() {
        let relief = Relief::Senda;
        let (x, z) = BANK;
        assert!(relief.slope(x, z).length() > 0.1, "the bank slopes");
        let at = Vec3::new(x as f32, 0.4, z as f32);
        let (rested, turn) = relief.settle(at, Quat::IDENTITY);
        assert!((turn * Vec3::Y).y < 0.995);
        assert!((rested.y - 0.4 - relief.height(x, z) as f32).abs() < 0.1);
        let (_, turn) = relief.settle(at.with_y(6.0), Quat::IDENTITY);
        assert!((turn * Vec3::Y).y > 0.9999);
    }

    #[test]
    fn a_puff_keeps_its_softness_beside_the_packed_ground() {
        for (softness, ground) in [(0.0, 0.0), (0.55, 12.34), (1.0, -1.6)] {
            let packed = pack_ground(softness, ground);
            let level = (packed / 2.0).floor().min(((packed - 0.5) / 2.0).round());
            assert!((packed - level * 2.0 - softness).abs() < 1e-3);
            let unpacked = (level - 1.0) * PACK_STEP - PACK_LOWEST;
            assert!((unpacked - ground).abs() <= PACK_STEP / 2.0 + 1e-3);
        }
    }
}
