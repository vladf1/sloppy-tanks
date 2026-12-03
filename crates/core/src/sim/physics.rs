//! The Rapier boundary. Game math is f64 like the previous JS numbers; Rapier works in f32,
//! so values narrow exactly where the old code crossed into the physics engine.

use std::collections::HashMap;
use std::hash::{BuildHasherDefault, Hasher};
use std::sync::Mutex;

use rapier3d::glamx::Vec3A;
use rapier3d::parry::partitioning::{BvhNode, TraversalAction};
use rapier3d::parry::shape::TypedCompositeShape;
use rapier3d::prelude::*;

use super::math::{Point3, Quat4};

/// A map keyed by Rapier handles, looked up per contact pair every tick. Only looked up,
/// never iterated, so its hash cannot change what the simulation does.
pub type HandleMap<K, V> = HashMap<K, V, BuildHasherDefault<HandleHasher>>;

/// rustc's FxHash for the world's own arena handles (index and generation), where
/// SipHash's resistance to chosen keys buys nothing.
#[derive(Default)]
pub struct HandleHasher(u64);

impl Hasher for HandleHasher {
    fn write(&mut self, bytes: &[u8]) {
        for &byte in bytes {
            self.write_u64(u64::from(byte));
        }
    }

    fn write_u32(&mut self, word: u32) {
        self.write_u64(u64::from(word));
    }

    fn write_u64(&mut self, word: u64) {
        self.0 = (self.0.rotate_left(5) ^ word).wrapping_mul(0x517c_c1b7_2722_0a95);
    }

    fn finish(&self) -> u64 {
        self.0
    }
}

/// Packed 32-bit collision groups (memberships high, filter low), tested with AND like the
/// previous engine.
pub fn interaction_groups(bits: u32) -> InteractionGroups {
    InteractionGroups::new(
        Group::from_bits_retain(bits >> 16),
        Group::from_bits_retain(bits & 0xffff),
        InteractionTestMode::And,
    )
}

/// A scene-query filter accepting colliders compatible with the packed `groups`.
pub fn query_filter(groups: u32) -> QueryFilter<'static> {
    QueryFilter::default().groups(interaction_groups(groups))
}

/// Whether `world.cast_ray(ray, max_toi, solid, filter)` hits anything, answered at the
/// first collider it hits rather than after searching on for the nearest one.
///
/// The world's cast (`Bvh::cast_ray`, a best-first `find_best`) visits a node only while its
/// box's entry time is below the best time found so far, which stays `max_toi` until a
/// collider is hit, and reports a hit once some visited collider's own cast returns a time
/// below `max_toi`. This walk prunes by the same box entry time (`entry_time`, the same
/// arithmetic as parry's private SIMD box test) against `max_toi` and tests each leaf with
/// the same cast, so it reaches every collider the world's cast could report first and
/// stops at the first one: whether anything was hit is the same, bit for bit.
pub fn ray_hits_any(
    world: &PhysicsWorld,
    ray: &Ray,
    max_toi: Real,
    solid: bool,
    filter: QueryFilter<'_>,
) -> bool {
    let pipeline = world.query_pipeline_with_filter(filter);
    let inverse = InverseRay::new(ray);
    let mut hit = false;
    pipeline.bvh.traverse(|node| {
        let entry = inverse.entry_time(node);
        if !(entry < max_toi && entry != Real::MAX) {
            return TraversalAction::Prune;
        }
        if let Some(leaf) = node.leaf_data()
            && pipeline
                .map_typed_part_at(leaf, |pose, part, _| match pose {
                    Some(pose) => part.cast_ray(pose, ray, max_toi, solid),
                    None => part.cast_local_ray(ray, max_toi, solid),
                })
                .flatten()
                .is_some_and(|time| time < max_toi)
        {
            hit = true;
            return TraversalAction::EarlyExit;
        }
        TraversalAction::Continue
    });
    hit
}

/// A ray as parry's BVH ray cast tests boxes with it: its origin and the reciprocal of its
/// direction, a direction component below `f32::EPSILON` standing for `±1/EPSILON`.
struct InverseRay {
    origin: Vec3A,
    inverse_direction: Vec3A,
}

impl InverseRay {
    fn new(ray: &Ray) -> Self {
        let inverse = ray.dir.map(|component| {
            if component.abs() < Real::EPSILON {
                component.signum() / Real::EPSILON
            } else {
                1.0 / component
            }
        });
        Self {
            origin: Vec3A::from(ray.origin),
            inverse_direction: Vec3A::from(inverse),
        }
    }

    /// The ray's time entering `node`'s box, or `Real::MAX` when it misses: parry's
    /// `BvhNode::cast_inv_ray_simd`, operation for operation.
    fn entry_time(&self, node: &BvhNode) -> Real {
        let near = (Vec3A::from(node.mins()) - self.origin) * self.inverse_direction;
        let far = (Vec3A::from(node.maxs()) - self.origin) * self.inverse_direction;
        let entry = near.min(far).max_element();
        let exit = near.max(far).min_element();
        if exit >= entry && exit >= 0.0 {
            entry
        } else {
            Real::MAX
        }
    }
}

pub fn vector(x: f64, y: f64, z: f64) -> Vector {
    Vector::new(x as f32, y as f32, z as f32)
}

pub fn to_vector(point: Point3) -> Vector {
    vector(point.x, point.y, point.z)
}

pub fn from_vector(value: Vector) -> Point3 {
    Point3::new(value.x as f64, value.y as f64, value.z as f64)
}

pub fn from_rotation(value: Rotation) -> Quat4 {
    Quat4 {
        x: value.x as f64,
        y: value.y as f64,
        z: value.z as f64,
        w: value.w as f64,
    }
}

/// Rapier normalizes a quaternion given from outside, as the JS bindings did.
pub fn to_rotation(value: Quat4) -> Rotation {
    Rotation::from_xyzw(
        value.x as f32,
        value.y as f32,
        value.z as f32,
        value.w as f32,
    )
    .normalize()
}

/// The authored hulls built so far, by their points' bits: a hull never changes, and
/// every drum, tooth and hedgehog of a size and variant shares one, as does each
/// cottage garden prop with itself in later rounds (each reset and each client's
/// predicted copy took its quickhull again).
static AUTHORED_HULLS: Mutex<Vec<(Vec<u32>, SharedShape)>> = Mutex::new(Vec::new());

/// A convex hull from xyz triples.
pub fn convex_hull(points: &[f32]) -> ColliderBuilder {
    let key: &[u32] = bytemuck::cast_slice(points);
    let built = |hulls: &[(Vec<u32>, SharedShape)]| {
        hulls
            .iter()
            .find(|(other, _)| other.as_slice() == key)
            .map(|(_, shape)| shape.clone())
    };
    if let Some(shape) = built(&AUTHORED_HULLS.lock().expect("authored hulls")) {
        return ColliderBuilder::new(shape);
    }
    let vectors: Vec<Vector> = points
        .as_chunks::<3>()
        .0
        .iter()
        .map(|p| Vector::new(p[0], p[1], p[2]))
        .collect();
    let shape = SharedShape::convex_hull(&vectors).expect("authored hull points are not degenerate");
    AUTHORED_HULLS
        .lock()
        .expect("authored hulls")
        .push((key.to_vec(), shape.clone()));
    ColliderBuilder::new(shape)
}

/// Contact-force events collected during a world step, drained in report order.
#[derive(Default)]
pub struct ContactForces {
    events: Mutex<Vec<ContactForce>>,
}

#[derive(Clone, Copy, Debug)]
pub struct ContactForce {
    pub collider1: ColliderHandle,
    pub collider2: ColliderHandle,
    pub total_force_magnitude: f32,
}

impl ContactForces {
    pub fn drain(&self) -> Vec<ContactForce> {
        std::mem::take(
            &mut *self
                .events
                .lock()
                .unwrap_or_else(|poison| poison.into_inner()),
        )
    }

    /// Return the drained storage after consuming it. Preserve any events that arrived
    /// meanwhile, even though normal simulation steps collect and consume synchronously.
    pub(crate) fn recycle(&self, mut drained: Vec<ContactForce>) {
        drained.clear();
        let mut events = self
            .events
            .lock()
            .unwrap_or_else(|poison| poison.into_inner());
        if events.is_empty() {
            *events = drained;
        }
    }

    pub fn clear(&self) {
        self.events
            .lock()
            .unwrap_or_else(|poison| poison.into_inner())
            .clear();
    }
}

impl EventHandler for ContactForces {
    fn handle_collision_event(
        &self,
        _bodies: &RigidBodySet,
        _colliders: &ColliderSet,
        _event: CollisionEvent,
        _contact_pair: Option<&ContactPair>,
    ) {
    }

    fn handle_contact_force_event(
        &self,
        _dt: Real,
        _bodies: &RigidBodySet,
        _colliders: &ColliderSet,
        contact_pair: &ContactPair,
        total_force_magnitude: Real,
    ) {
        self.events
            .lock()
            .unwrap_or_else(|poison| poison.into_inner())
            .push(ContactForce {
                collider1: contact_pair.collider1,
                collider2: contact_pair.collider2,
                total_force_magnitude,
            });
    }

    fn handle_soft_body_tear_event(&self, _soft_bodies: &SoftBodySet, _event: &SoftBodyTearEvent) {}
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recycling_contact_storage_keeps_newly_collected_events() {
        let forces = ContactForces::default();
        let bodies = RigidBodySet::new();
        let colliders = ColliderSet::new();
        let pair = ContactPair::default();
        forces.handle_contact_force_event(1.0 / 60.0, &bodies, &colliders, &pair, 10.0);
        let drained = forces.drain();
        assert_eq!(drained.len(), 1);
        forces.handle_contact_force_event(1.0 / 60.0, &bodies, &colliders, &pair, 20.0);
        forces.recycle(drained);
        let remaining = forces.drain();
        assert_eq!(remaining.len(), 1);
        assert_eq!(remaining[0].total_force_magnitude, 20.0);
        forces.recycle(remaining);
        assert!(
            forces.drain().is_empty(),
            "recycling does not repeat old contacts"
        );
    }
}
