//! Chips, clods and flecks (`particle-effects.ts`): one bounded instanced draw
//! of small irregular shards, lit like the scene (hot clods and sparky flecks
//! glow through the chip effect's emissive), plus the pooled blasts and glowing
//! sparks it forwards events to.

use std::f64::consts::TAU;

use glam::{Mat4, Quat, Vec3};
use sloppy_core::geometry::{Mesh, icosahedron_geometry};
use sloppy_core::sim::senda_entries::is_entry;
use sloppy_core::sim::{CoverKind, DeathStyle, SimEvent, SimEventType};

use super::explosions::ExplosionEffects;
use super::explosions::blast_scale;
use super::ground::Ground;
use super::pool::{PoolBuffer, pose, record};
use super::random::CosmeticRandom;
use super::sparks::{BLAST_SPARKS, Burst, EMBERS, METAL_SPARKS, STONE_SPARKS, Sparks};
use super::walls::{Strike, WallMaterial};
use crate::color::hex_to_linear;
use crate::presentation::posing::euler_xyz;

pub const MAX_PARTICLES: usize = 1200;
/// Heavier than real gravity, like the simulation's: chips and plates drop and
/// land rather than drifting about like leaves.
const PARTICLE_GRAVITY: f64 = 15.0;
/// Particles never draw below the ground.
const MIN_HEIGHT: f64 = 0.1;
/// Splinters are long thin chips.
const SPLINTER_STRETCH: Vec3 = Vec3::new(0.4, 2.4, 0.4);
/// Chips and clods are flattened, uneven lumps rather than round beads.
const CHIP_STRETCH: Vec3 = Vec3::new(1.0, 0.8, 0.9);
/// Torn plate and flakes of paint are thin sheet, longer than they are wide.
const PLATE_STRETCH: Vec3 = Vec3::new(1.5, 0.12, 0.85);
/// A resting chip's, plate's or splinter's centre stands this share of its size off the
/// ground (a plate's tilt props it up more than its thickness).
const CHIP_REST: f64 = 0.55;
const PLATE_REST: f64 = 0.24;
const SPLINTER_REST: f64 = 0.52;
/// A shell striking a container's steel: a hard shower of sparks off the face,
/// and flakes of its paint and bare metal knocked off it ([minimum, span]).
const SHEET_SPARKS: Burst = Burst {
    count: 48,
    speed: [3.0, 18.0],
    lift: 0.6,
    life: [0.25, 0.95],
    width: 0.13,
    color: [3.8, 1.6, 0.36],
    gravity: 17.0,
    scatter: 0.12,
    stagger: 0.04,
    hide: 0.0,
    cools: true,
};
const FLAKES: usize = 7;
/// Mostly small flakes and a few torn strips of the panel.
const FLAKE_SIZE: [f64; 2] = [0.06, 0.15];
const BARE_STEEL: u32 = 0x5c6063;
/// How much darker torn sheet is than the container's paint, which its panels show only
/// through the grime of `container_wear`, and the red-brown primer under it.
const WORN_PAINT: f32 = 0.42;
const STEEL_PRIMER: u32 = 0x4c3329;
/// Concrete and stone spall knocked off a wall by a shell: count, life (s),
/// size (m) and the grey it is (mixed with the ground's dust at the hit).
const SPALL: usize = 20;
const SPALL_LIFE: [f64; 2] = [9.0, 5.0];
const SPALL_SIZE: [f64; 2] = [0.05, 0.08];
const SPALL_COLORS: [u32; 4] = [0x8a847a, 0xa49e93, 0x6c6862, 0x938b7f];
/// Spall comes in every size, from grit to lumps under half a metre across:
/// metre-wide ones lay about like cut gems.
const SPALL_SCALES: [f64; 5] = [1.9, 0.8, 1.35, 0.6, 1.0];

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Particle {
    pub splinter: bool,
    pub x: f64,
    pub y: f64,
    pub z: f64,
    pub vx: f64,
    pub vy: f64,
    pub vz: f64,
    pub life: f64,
    pub max: f64,
    pub size: f64,
    /// Linear RGB.
    pub color: [f32; 3],
    /// Seconds a clod flung out of a fireball glows before it cools to its color.
    pub hot: f64,
    /// The share of its color a fleck shines with (sparks and pickup glitter),
    /// beside the light it catches.
    pub glow: f32,
    /// Lands, bounces and slides to rest on the ground instead of falling through.
    pub rests: bool,
    /// A flat plate or flake rather than a chunky chip.
    pub plate: bool,
    /// The linear RGB of a clod's top once it is cold: its grass or dry crust.
    pub cap: Option<[f32; 3]>,
    /// Its rotation once it lies still, which never changes after: most pieces in the
    /// pool lie on the ground, and posing each from its Euler angles every frame took
    /// most of the particles' update.
    pub lying_turn: Option<Quat>,
    /// While it lies still: the bits of where it lay, its size and its heat when its
    /// record was written, which nothing else about a lying piece changes. Unchanged,
    /// its record is not posed and written again.
    pub lying_record: Option<[u32; 5]>,
}

/// A piece's own turn (rad), fixed for its life by its random lifetime.
fn piece_turn(q: &Particle) -> f32 {
    ((q.max * 7919.0).fract() * 977.0) as f32
}

/// The height of the split face across the shard's top.
fn split(x: f32) -> f32 {
    0.5 - 0.22 * x
}

/// The particles' shared mesh: an icosahedron whose corners are pushed in and
/// out by a fixed hash of where they sit and then sheared off along two
/// fracture planes, so every chip is a lopsided, broken shard with flat freshly
/// split faces beside its rough skin, never a round bead or a hexagon in
/// silhouette however it lands. The vertex colours are the chip effect's: red shades the
/// faces, green marks the faces on top, where a clod carries its grass or crust.
pub fn shard_mesh() -> Mesh {
    let mut mesh = icosahedron_geometry(1.0, 0);
    for corner in &mut mesh.positions {
        let [x, y, z] = *corner;
        let h = ((x * 12.9898 + y * 78.233 + z * 37.719).sin() * 43_758.547)
            .fract()
            .abs();
        let k = 0.78 + 0.34 * h;
        let (x, y, z) = (x * k * 1.08, y * k * 0.95, z * k * 0.92);
        // A split face across the top and a chipped corner.
        let y = y.min(split(x));
        let x = x.min(0.7 + 0.25 * z);
        *corner = [x, y, z];
    }
    mesh.compute_vertex_normals();
    mesh.colors = mesh
        .positions
        .as_chunks::<3>()
        .0
        .iter()
        .zip(mesh.normals.as_chunks::<3>().0)
        .flat_map(|(corners, [normal, ..])| {
            let top = normal[1] > CAP_SLOPE;
            // Earth caught in the pits and under the lump is darker than its skin, each
            // face by its own amount.
            let [x, _, z] = corners[0].map(|c| c * 7.3);
            let grain = ((x * 3.1 + z * 5.7).sin() * 0.5 + 0.5) * FACE_GRAIN;
            let shade = FACE_SHADES.0 + (FACE_SHADES.1 - FACE_SHADES.0) * (normal[1] * 0.5 + 0.5);
            [[shade - grain, if top { 1.0 } else { 0.0 }, 0.0]; 3]
        })
        .collect();
    mesh
}

/// Faces turned up more than this carry a clod's grass or crust.
const CAP_SLOPE: f32 = 0.55;

/// How light a chip's faces are, looking down and looking up, and how much darker one of
/// them may be than its neighbour.
const FACE_SHADES: (f32, f32) = (0.5, 1.15);
const FACE_GRAIN: f32 = 0.22;

/// Life and size pairs are [minimum, random span]. Chosen once per event.
struct Style {
    count: u32,
    life: [f64; 2],
    size: [f64; 2],
    speed: f64,
    scatter: f64,
    height: f64,
    lift: f64,
}

/// Bark and wood chips from the trunk; the crown's leaves are `leaves.rs`.
const TREE_HIT: Style = Style {
    count: 7,
    life: [0.45, 0.35],
    size: [0.05, 0.06],
    speed: 3.8,
    scatter: 0.55,
    height: 0.7,
    lift: 1.8,
};
const PICKUP: Style = Style {
    count: 24,
    life: [0.5, 0.3],
    size: [0.12, 0.1],
    speed: 5.0,
    scatter: 0.0,
    height: 1.3,
    lift: 4.0,
};
const EXPLOSION: Style = Style {
    count: 18,
    life: [0.35, 0.45],
    size: [0.22, 0.5],
    speed: 1.2,
    scatter: 0.0,
    height: 0.8,
    lift: 0.0,
};
/// Clods of the ground a fiery blast throws, beside its sparks; they leave the
/// fireball glowing, cool to the ground's color, bounce and settle.
const CLODS: usize = 14;
const CLOD_SIZE: [f64; 2] = [0.07, 0.15];
/// How much lighter a clod's dry top is than the damp earth it broke from.
const DRY_CRUST: f32 = 1.2;
/// A shell bursting within this distance (m) of a crate or timber wall went off
/// against it: a fused shell bursts a metre past the part it broke.
const WOOD_BURST_REACH: f64 = 1.2;
/// A landing clod keeps this share of its fall speed, and this share of its
/// slide; it lies still for its last moments before it shrinks away.
const CLOD_BOUNCE: f64 = 0.32;
const CLOD_SLIDE: f64 = 0.55;
/// A piece lying on the ground slides to a stop at this rate (1/s): about
/// `CLOD_SLIDE` thirty times a second.
const SLIDE_DRAG: f64 = 18.0;
const CLOD_SHRINK: f64 = 0.2;
/// Seconds a clod lies where it landed ([minimum, random span]).
const CLOD_LIFE: [f64; 2] = [5.0, 3.0];
/// Bark and splinters a felled tree's trunk bursts from its stump as it snaps.
const SNAP_SPLINTERS: usize = 16;
/// Torn hull plate a kill scatters around its wreck: count, life (s), size (m),
/// and the scorched steel it is; it lies in the scorch long after the smoke.
const SCRAP: usize = 10;
const SCRAP_LIFE: [f64; 2] = [16.0, 8.0];
const SCRAP_SIZE: [f64; 2] = [0.1, 0.18];
/// Torn skin of a burst drum: curled plates of its red paint, blistered and
/// charred, lying round the scorch long after the smoke.
const DRUM_SCRAP: usize = 7;
const DRUM_SCRAP_SIZE: [f64; 2] = [0.16, 0.16];
const DRUM_SCRAP_COLORS: [u32; 3] = [0x8f2a1a, 0x5c4e44, 0x5a2a1c];
const SCRAP_COLORS: [u32; 3] = [0x4f4238, 0x7a4f33, 0x3f352d];
const CLOD_GLOW: [f32; 3] = [2.2, 0.62, 0.09];
const HURT: Style = Style {
    count: 12,
    life: [0.22, 0.16],
    size: [0.09, 0.09],
    speed: 6.0,
    scatter: 0.9,
    height: 2.1,
    lift: 1.5,
};
const IMPACT: Style = Style {
    count: 4,
    life: [0.1, 0.2],
    size: [0.04, 0.09],
    speed: 4.0,
    scatter: 0.0,
    height: 1.0,
    lift: 0.0,
};

/// Dark bark and pale fresh wood torn from a trunk.
const TREE_CHIP_COLORS: [u32; 3] = [0x6b5038, 0x8a6a4a, 0xc9a978];
const EXPLOSION_COLORS: [u32; 6] = [0x536779, 0xff9250, 0xffc569, 0x536779, 0xffc569, 0xff9250];
const HURT_COLORS: [u32; 3] = [0xffd9a0, 0xffa040, 0xff7a2a];
const SPARK_COLOR: u32 = 0xffdf91;

#[derive(Clone, Debug)]
pub struct ParticleEffects {
    pub particles: Vec<Particle>,
    pub explosions: ExplosionEffects,
    pub sparks: Sparks,
    pub records: PoolBuffer,
}

impl Default for ParticleEffects {
    fn default() -> Self {
        Self {
            particles: Vec::with_capacity(MAX_PARTICLES),
            explosions: ExplosionEffects::default(),
            sparks: Sparks::default(),
            records: PoolBuffer::new(MAX_PARTICLES),
        }
    }
}

impl ParticleEffects {
    pub fn reset(&mut self) {
        self.explosions.reset();
        self.sparks.reset();
        self.particles.clear();
        self.records.clear();
    }

    /// Drop every chip over the box `half_w` × `half_d` about `(x, z)`: rebuilt cover's
    /// footprint and the ground round it.
    pub fn clear_round(&mut self, x: f64, z: f64, half_w: f64, half_d: f64) {
        let (records, mut index) = (&mut self.records, 0);
        self.particles.retain(|chip| {
            let outside = (chip.x - x).abs() > half_w || (chip.z - z).abs() > half_d;
            if !outside {
                records.forget(index);
            }
            index += 1;
            outside
        });
        self.records.compact();
    }

    /// Spawn the event's particles and blast. Returns whether it deserves the
    /// explosion light flash.
    pub fn event(&mut self, event: &SimEvent, random: &mut CosmeticRandom) -> bool {
        use SimEventType as T;
        self.explosions.event(event, random);
        let pickup = matches!(event.kind, T::Pickup | T::Promotion);
        let hurt = event.kind == T::Hurt;
        let explosion = matches!(event.kind, T::Explosion | T::Death | T::Destroy);
        let cover_effect = matches!(event.kind, T::Destroy | T::Impact);
        // A crate's, a timber wall's and a fallen cottage's splinters are lit wood in
        // the struck wood's own colour (`wood_chips.rs`): these grey-lit faceted chips
        // read as stone round them.
        // So are the stucco and framing of a home's entry coming down.
        if cover_effect
            && (matches!(
                event.cover_kind,
                Some(CoverKind::Cargo | CoverKind::Timber | CoverKind::House)
            ) || event.color.is_some_and(is_entry))
        {
            return false;
        }
        let tree = cover_effect && event.cover_kind == Some(CoverKind::Tree);
        let chip_hit = event.kind == T::Impact && tree;
        // A felled tree's falling trunk and crown carry the moment: the snap
        // only bursts bark and splinters from the stump.
        if tree && !chip_hit {
            if event.kind == T::Destroy {
                self.snap(event, random);
            }
            return false;
        }
        let style = if chip_hit {
            &TREE_HIT
        } else if pickup {
            &PICKUP
        } else if explosion {
            &EXPLOSION
        } else if hurt {
            &HURT
        } else {
            &IMPACT
        };
        // The fire/smoke billboards carry blast volume; sparks and clods the rest.
        let tank_death = event.kind == T::Death;
        let burnout = tank_death && event.death_style == Some(DeathStyle::Burnout);
        let fiery = event.kind == T::Explosion || tank_death;
        if explosion && !fiery {
            return false;
        }
        // A gun's own flash and smoke are the muzzle flashes' (`muzzle.rs`).
        if event.kind == T::Shot {
            return false;
        }
        self.sparks_for(event, fiery, burnout, chip_hit, random);
        // A pickup's light streaks carry the moment; no confetti.
        if event.kind == T::Pickup {
            return false;
        }
        if fiery {
            if !burnout && !self.bursts_in_wood(event) {
                self.clods(event, random);
            }
            return !burnout;
        }
        let count = style.count as i64;
        let speed = style.speed;
        let accent = event.color;
        let color_at = |i: usize| -> u32 {
            if tree {
                TREE_CHIP_COLORS[i % TREE_CHIP_COLORS.len()]
            } else if pickup {
                if i.is_multiple_of(4) {
                    0xffffff
                } else {
                    accent.unwrap_or(0xffffff)
                }
            } else if explosion {
                EXPLOSION_COLORS[i % EXPLOSION_COLORS.len()]
            } else if hurt {
                HURT_COLORS[i % HURT_COLORS.len()]
            } else {
                accent.unwrap_or(SPARK_COLOR)
            }
        };
        let life_scale = if tree { 1.6 } else { 1.0 };
        let mut i = 0usize;
        while (i as i64) < count && self.particles.len() < MAX_PARTICLES {
            // Draw order matches the former object literal: life, x, y, z, vx, vy, vz, size.
            let life = (style.life[0] + random.next_f64() * style.life[1]) * life_scale;
            let x = event.x + (random.next_f64() - 0.5) * style.scatter;
            let y = if chip_hit {
                0.7 + random.next_f64() * 0.4
            } else {
                style.height
            };
            let z = event.z + (random.next_f64() - 0.5) * style.scatter;
            let vx = (random.next_f64() - 0.5) * speed;
            let vy = style.lift + random.next_f64() * speed;
            let vz = (random.next_f64() - 0.5) * speed;
            let size = style.size[0] + random.next_f64() * style.size[1];
            self.particles.push(Particle {
                splinter: tree,
                x,
                y,
                z,
                vx,
                vy,
                vz,
                life,
                max: life,
                size,
                color: hex_to_linear(color_at(i)),
                hot: 0.0,
                glow: if tree { 0.0 } else { 0.9 },
                rests: false,
                plate: false,
                cap: None,
                lying_turn: None,
                lying_record: None,
            });
            i += 1;
        }
        let stone_hit =
            (event.kind == T::Impact && event.cover_kind.is_none() && event.height.is_none())
                || event.kind == T::Ricochet;
        if stone_hit {
            let strike = self.wall_strike(event);
            match strike.map(|strike| strike.material) {
                Some(WallMaterial::Steel) => self.flakes(event, strike, random),
                // A cottage's painted boards and plaster are lit wood
                // (`wood_chips.rs`).
                Some(WallMaterial::Siding) => {}
                _ => self.spall(event, strike, random),
            }
        }
        false
    }

    /// The hard wall an impact naming no cover struck, if one stands there.
    fn wall_strike(&self, event: &SimEvent) -> Option<Strike> {
        if event.kind != SimEventType::Impact || event.height.is_some() {
            return None;
        }
        self.explosions.walls.strike(event.x, 1.0, event.z)
    }

    /// Where a wall hit's debris leaves from and the way it flies: out of the
    /// struck face, else back toward the gun.
    fn burst_from(event: &SimEvent, strike: Option<Strike>) -> ([f64; 3], Option<(f64, f64)>) {
        match strike {
            Some(strike) => (
                strike.point.to_array().map(f64::from),
                Some((f64::from(strike.normal.x), f64::from(strike.normal.z))),
            ),
            None => (
                [event.x, 1.0, event.z],
                event.from.map(|from| {
                    let (dx, dz) = (from.x - event.x, from.z - event.z);
                    let length = dx.hypot(dz).max(1e-6);
                    (dx / length, dz / length)
                }),
            ),
        }
    }

    /// Chips of concrete or stone a shell knocks off a wall: lumps of every size,
    /// their broken faces paler than the weathered skin, burst out of the face,
    /// fall, bounce and settle in the grit at its foot.
    fn spall(&mut self, event: &SimEvent, strike: Option<Strike>, random: &mut CosmeticRandom) {
        let dust = self.explosions.ground.dust(event.x, event.z);
        let skin = strike.map(|strike| hex_to_linear(strike.color));
        let quarry = self.explosions.ground == Ground::Quarry;
        let soil = self.explosions.ground.soil(event.x, event.z);
        let ([x, y, z], back) = Self::burst_from(event, strike);
        for i in 0..SPALL {
            if self.particles.len() >= MAX_PARTICLES {
                return;
            }
            let life = SPALL_LIFE[0] + random.next_f64() * SPALL_LIFE[1];
            let (bx, bz) = back.unwrap_or((random.next_f64() - 0.5, random.next_f64() - 0.5));
            // Knocked out of the face and dropping close under it.
            let spread = 2.2;
            let vx = bx * 2.6 + (random.next_f64() - 0.5) * spread;
            let vz = bz * 2.6 + (random.next_f64() - 0.5) * spread;
            let vy = 1.5 + random.next_f64() * 3.5;
            // A few heavy chunks among the grit.
            let size = (SPALL_SIZE[0] + random.next_f64() * SPALL_SIZE[1])
                * SPALL_SCALES[i % SPALL_SCALES.len()];
            // Sandstone breaks rusty like the quarry's own rubble; the rest grey.
            let broken = if quarry {
                soil.clods[i % soil.clods.len()]
            } else {
                SPALL_COLORS[i % SPALL_COLORS.len()]
            };
            let grey = hex_to_linear(broken);
            let color = match skin {
                Some(skin) => [0, 1, 2].map(|c| {
                    // Broken stone is darker and greyer than the weathered skin.
                    let fresh = 0.6 + 0.17 * (i % 3) as f32;
                    (skin[c] * 0.45 + grey[c] * 0.55) * fresh
                }),
                None => [0, 1, 2].map(|c| grey[c] * 0.7 + dust[c] as f32 * 0.3),
            };
            self.particles.push(Particle {
                splinter: false,
                x,
                y,
                z,
                vx,
                vy,
                vz,
                life,
                max: life,
                size,
                color,
                hot: 0.0,
                glow: 0.0,
                rests: true,
                plate: false,
                cap: None,
                lying_turn: None,
                lying_record: None,
            });
        }
    }

    /// Flakes of paint and bare steel a shell knocks off a container: thin,
    /// spinning, and they settle flat at its foot.
    fn flakes(&mut self, event: &SimEvent, strike: Option<Strike>, random: &mut CosmeticRandom) {
        let paint = strike.map_or(hex_to_linear(BARE_STEEL), |strike| {
            hex_to_linear(strike.color)
        });
        let [bare, primer] = [BARE_STEEL, STEEL_PRIMER].map(hex_to_linear);
        let ([x, y, z], back) = Self::burst_from(event, strike);
        let (bx, bz) = back.unwrap_or((0.0, 0.0));
        for i in 0..FLAKES {
            if self.particles.len() >= MAX_PARTICLES {
                return;
            }
            let life = SPALL_LIFE[0] + random.next_f64() * SPALL_LIFE[1];
            let vx = bx * 2.2 + (random.next_f64() - 0.5) * 3.0;
            let vz = bz * 2.2 + (random.next_f64() - 0.5) * 3.0;
            let vy = 1.0 + random.next_f64() * 2.5;
            let color = match i % 7 {
                0 | 3 => bare,
                5 => primer,
                _ => paint.map(|c| c * WORN_PAINT),
            };
            self.particles.push(Particle {
                splinter: false,
                x,
                y,
                z,
                vx,
                vy,
                vz,
                life,
                max: life,
                size: FLAKE_SIZE[0] + random.next_f64().powi(2) * FLAKE_SIZE[1],
                color,
                hot: if i % 3 == 0 { 0.35 } else { 0.0 },
                glow: 0.0,
                rests: true,
                plate: true,
                cap: None,
                lying_turn: None,
                lying_record: None,
            });
        }
    }

    /// Glowing sparks: a blast's spray, steel struck by a shell, or grit off a
    /// wall or a ricochet.
    fn sparks_for(
        &mut self,
        event: &SimEvent,
        fiery: bool,
        burnout: bool,
        chip_hit: bool,
        random: &mut CosmeticRandom,
    ) {
        use SimEventType as T;
        let at = |y: f64| Vec3::new(event.x as f32, y as f32, event.z as f32);
        if fiery {
            let size = event.size.unwrap_or(3.0) as f32;
            let mut burst = BLAST_SPARKS;
            burst.speed = burst.speed.map(|v| v * (size / 4.5).clamp(0.7, 1.25));
            // The fireball that hides them is as big as the blast.
            burst.hide *= blast_scale(f64::from(size)) as f32
                * if event.kind == T::Death { 1.3 } else { 1.0 };
            let mut embers = EMBERS;
            if burnout {
                burst.count = 6;
                embers.count = 5;
            } else if event.kind == T::Death {
                burst.count = 40;
                embers.count = 22;
            }
            self.sparks.burst(at(0.9), Vec3::ZERO, 1.0, &burst, random);
            self.sparks.burst(at(1.3), Vec3::Y, 0.9, &embers, random);
            return;
        }
        match event.kind {
            T::Hurt if event.size.unwrap_or(0.0) > 0.0 => {
                let mut burst = METAL_SPARKS;
                burst.count = 8;
                self.sparks.burst(at(1.4), Vec3::ZERO, 1.0, &burst, random);
            }
            T::Impact if !chip_hit && event.cover_kind.is_none() => {
                // Glancing back off the struck face, a wall's or toward the gun.
                let back = event.from.map_or(Vec3::ZERO, |from| {
                    Vec3::new((from.x - event.x) as f32, 0.4, (from.z - event.z) as f32)
                });
                match (event.height, self.wall_strike(event)) {
                    (Some(y), _) => self.sparks.burst(at(y), back, 0.85, &METAL_SPARKS, random),
                    (None, Some(strike)) => {
                        let burst = match strike.material {
                            WallMaterial::Steel => &SHEET_SPARKS,
                            WallMaterial::Stone | WallMaterial::Siding => &STONE_SPARKS,
                        };
                        let out = strike.normal + Vec3::Y * 0.35;
                        self.sparks.burst(strike.point, out, 0.8, burst, random);
                    }
                    (None, None) => self
                        .sparks
                        .burst(at(1.0), back, 0.85, &STONE_SPARKS, random),
                }
            }
            T::Ricochet => {
                self.sparks
                    .burst(at(1.0), Vec3::ZERO, 1.0, &STONE_SPARKS, random);
            }
            _ => {}
        }
    }

    /// Whether a shell went off in or against wood: in a cottage's room, or through a
    /// crate's or timber wall's face. It throws no clods of the ground there: they
    /// flew out through the cottage's walls, and the harbour paving's grey lumps
    /// round a burst crate read as stone among its splinters, which the parts it broke
    /// throw (`wood_chips.rs`).
    fn bursts_in_wood(&self, event: &SimEvent) -> bool {
        event.kind == SimEventType::Explosion
            && (event.cover_kind == Some(CoverKind::House)
                || self
                    .explosions
                    .walls
                    .wooden_near(event.x, event.z, WOOD_BURST_REACH))
    }

    /// Clods of the ground a blast throws up and out; they fall back and roll.
    fn clods(&mut self, event: &SimEvent, random: &mut CosmeticRandom) {
        let soil = self.explosions.ground.soil(event.x, event.z);
        let speed = 2.0 * event.size.unwrap_or(3.0).min(7.0);
        for i in 0..CLODS {
            if self.particles.len() >= MAX_PARTICLES {
                return;
            }
            let life = CLOD_LIFE[0] + random.next_f64() * CLOD_LIFE[1];
            let vx = (random.next_f64() - 0.5) * speed;
            let vy = 3.5 + random.next_f64() * 5.0;
            let vz = (random.next_f64() - 0.5) * speed;
            // Mostly crumbs, and a few lumps.
            let size = CLOD_SIZE[0] + random.next_f64().powi(2) * CLOD_SIZE[1];
            let color = soil.clods[i % soil.clods.len()];
            // One in three of a meadow's is turf, brown earth under its grass.
            let (color, cap) = match soil.sod() {
                Some(sod) if i % soil.clods.len() == 1 => (soil.clods[0], hex_to_linear(sod)),
                _ => (color, hex_to_linear(color).map(|c| c * DRY_CRUST)),
            };
            self.particles.push(Particle {
                splinter: false,
                x: event.x,
                y: 0.6,
                z: event.z,
                vx,
                vy,
                vz,
                life,
                max: life,
                size,
                color: hex_to_linear(color),
                // A few embers among dark clods, so they read as earth flung out
                // of the fire, not glowing confetti inside it.
                hot: if i % 4 == 0 { 0.4 } else { 0.0 },
                glow: 0.0,
                rests: true,
                plate: false,
                cap: Some(cap),
                lying_turn: None,
                lying_record: None,
            });
        }
        if event.kind == SimEventType::Death {
            self.scrap(event, random);
        }
        if event.cover_kind == Some(CoverKind::Drum) {
            self.drum_scrap(event, random);
        }
    }

    /// The burst drum's skin: a few big curled plates thrown out low, still
    /// hot, that land and lie round the scorch.
    fn drum_scrap(&mut self, event: &SimEvent, random: &mut CosmeticRandom) {
        for i in 0..DRUM_SCRAP {
            if self.particles.len() >= MAX_PARTICLES {
                return;
            }
            let life = SCRAP_LIFE[0] + random.next_f64() * SCRAP_LIFE[1];
            let angle = (i as f64 + random.next_f64() * 0.8) * TAU / DRUM_SCRAP as f64;
            let speed = 1.5 + random.next_f64() * 3.0;
            self.particles.push(Particle {
                splinter: false,
                x: event.x,
                y: 0.8,
                z: event.z,
                vx: angle.cos() * speed,
                vy: 2.5 + random.next_f64() * 3.5,
                vz: angle.sin() * speed,
                life,
                max: life,
                size: DRUM_SCRAP_SIZE[0] + random.next_f64() * DRUM_SCRAP_SIZE[1],
                color: hex_to_linear(DRUM_SCRAP_COLORS[i % DRUM_SCRAP_COLORS.len()]),
                hot: 0.6,
                glow: 0.0,
                rests: true,
                plate: true,
                cap: None,
                lying_turn: None,
                lying_record: None,
            });
        }
    }

    /// The snap of a felled trunk: bark and pale splinters burst out round the
    /// stump, fall, and lie in the grass.
    fn snap(&mut self, event: &SimEvent, random: &mut CosmeticRandom) {
        for i in 0..SNAP_SPLINTERS {
            if self.particles.len() >= MAX_PARTICLES {
                return;
            }
            let life = 4.0 + random.next_f64() * 3.0;
            let angle = (i as f64 + random.next_f64() * 0.9) * TAU / SNAP_SPLINTERS as f64;
            let speed = 1.5 + random.next_f64() * 3.5;
            self.particles.push(Particle {
                splinter: true,
                x: event.x + angle.cos() * 0.2,
                y: 0.4 + random.next_f64() * 0.8,
                z: event.z + angle.sin() * 0.2,
                vx: angle.cos() * speed,
                vy: 1.5 + random.next_f64() * 3.0,
                vz: angle.sin() * speed,
                life,
                max: life,
                size: 0.06 + random.next_f64() * 0.08,
                color: hex_to_linear(TREE_CHIP_COLORS[i % TREE_CHIP_COLORS.len()]),
                hot: 0.0,
                glow: 0.0,
                rests: true,
                plate: false,
                cap: None,
                lying_turn: None,
                lying_record: None,
            });
        }
    }

    /// Plates and bolts torn off a killed hull: thrown low, glowing at first,
    /// they land and lie scattered round the wreck.
    fn scrap(&mut self, event: &SimEvent, random: &mut CosmeticRandom) {
        for i in 0..SCRAP {
            if self.particles.len() >= MAX_PARTICLES {
                return;
            }
            let life = SCRAP_LIFE[0] + random.next_f64() * SCRAP_LIFE[1];
            let angle = (i as f64 + random.next_f64() * 0.8) * TAU / SCRAP as f64;
            let speed = 2.5 + random.next_f64() * 3.5;
            self.particles.push(Particle {
                splinter: false,
                x: event.x,
                y: 1.0,
                z: event.z,
                vx: angle.cos() * speed,
                vy: 2.0 + random.next_f64() * 3.0,
                vz: angle.sin() * speed,
                life,
                max: life,
                size: SCRAP_SIZE[0] + random.next_f64() * SCRAP_SIZE[1],
                color: hex_to_linear(SCRAP_COLORS[i % SCRAP_COLORS.len()]),
                hot: 0.3,
                glow: 0.0,
                rests: true,
                plate: i % 2 == 0,
                cap: None,
                lying_turn: None,
                lying_record: None,
            });
        }
    }

    pub fn update(&mut self, dt: f64, time: f64) {
        self.sparks.update(dt);
        self.explosions.update(dt, &mut self.sparks.records);
        // Resting pieces slide to a stop by the same share every frame.
        let keep = (-SLIDE_DRAG * dt).exp();
        let (records, mut index) = (&mut self.records, 0);
        self.particles.retain_mut(|q| {
            index += 1;
            q.life -= dt;
            if q.life <= 0.0 {
                records.forget(index - 1);
                return false;
            }
            let rest = q.size
                * if q.splinter {
                    SPLINTER_REST
                } else if q.plate {
                    PLATE_REST
                } else {
                    CHIP_REST
                };
            q.x += q.vx * dt;
            q.z += q.vz * dt;
            // A piece lying on the ground stays on it. Gravity sank it a hair every
            // frame and the landing below lifted it back without fall speed, so it
            // swapped between its lying and tumbling poses every other frame and
            // shook and flickered where it lay.
            if q.rests && q.vy == 0.0 && q.y <= rest {
                q.vx *= keep;
                q.vz *= keep;
                return true;
            }
            q.y += q.vy * dt;
            q.vy -= PARTICLE_GRAVITY * dt;
            // Clods and spall land, bounce and slide to rest on the ground.
            if q.rests && q.y < rest && q.vy < 0.0 {
                q.y = rest;
                q.vy = if q.vy < -1.5 {
                    -q.vy * CLOD_BOUNCE
                } else {
                    0.0
                };
                q.vx *= CLOD_SLIDE;
                q.vz *= CLOD_SLIDE;
            }
            true
        });
        // The records follow the pieces; a piece lying still keeps its record, moved
        // up as older pieces go, and is not posed again.
        self.records.compact();
        self.write_records(time);
    }

    /// Write the record of every piece that is new, flies, tumbles or changes.
    fn write_records(&mut self, time: f64) {
        let time = time as f32;
        for (index, q) in self.particles.iter_mut().enumerate() {
            let position = Vec3::new(q.x as f32, q.y.max(MIN_HEIGHT) as f32, q.z as f32);
            let size = if q.rests {
                (q.size * (q.life / q.max / CLOD_SHRINK).min(1.0)) as f32
            } else {
                (q.size * q.life / q.max) as f32
            };
            let lying = q.rests && q.vy == 0.0 && q.vx.abs() + q.vz.abs() < 0.05;
            // A hot clod's glow, which cools over its first moments.
            let heat = if q.hot > 0.0 {
                let glow = (1.0 - (q.max - q.life) / q.hot).clamp(0.0, 1.0) as f32;
                glow * glow
            } else {
                0.0
            };
            let still =
                lying.then(|| [position.x, position.y, position.z, size, heat].map(f32::to_bits));
            if still.is_some() && still == q.lying_record {
                continue;
            }
            q.lying_record = still;
            // Each piece's own turn, fixed for its life: its slot in the pool moves
            // as older pieces expire, and a turn taken from that would jolt pieces
            // lying still.
            let turn = piece_turn(q);
            let world = if q.splinter && lying {
                // A splinter lies along the ground where it fell.
                let rotation = *q.lying_turn.get_or_insert_with(|| {
                    let spin = turn * 1.7;
                    euler_xyz(0.08 * spin.sin(), spin, std::f32::consts::FRAC_PI_2)
                });
                Mat4::from_scale_rotation_translation(SPLINTER_STRETCH * size, rotation, position)
            } else if q.splinter {
                let spin = turn;
                pose(
                    position,
                    Vec3::new(time * 5.0 + spin, time * 3.0 + spin, time * 4.0),
                    SPLINTER_STRETCH * size,
                )
            } else if q.rests {
                // A clod, chip or plate tumbles while it flies and lies flat where
                // it comes to rest, never balanced on an edge.
                let spin = turn * 1.7;
                let stretch = if q.plate { PLATE_STRETCH } else { CHIP_STRETCH };
                if lying {
                    let rotation = *q.lying_turn.get_or_insert_with(|| {
                        let tilt = 0.12 * spin.sin();
                        euler_xyz(tilt, spin, tilt * 0.7)
                    });
                    Mat4::from_scale_rotation_translation(stretch * size, rotation, position)
                } else {
                    let tumble = (q.vx.abs() + q.vz.abs() + q.vy.abs()).min(6.0) as f32;
                    let turn = time * tumble * 0.8;
                    pose(
                        position,
                        Vec3::new(turn + spin, turn * 0.7 + spin * 0.5, spin),
                        stretch * size,
                    )
                }
            } else {
                // Every fleck tumbles on its own axes.
                let spin = turn * 2.3;
                pose(
                    position,
                    Vec3::new(time * 4.0 + spin, time * 3.0 + spin * 0.7, spin),
                    CHIP_STRETCH * size,
                )
            };
            let mut color = q.color;
            let mut emissive = color.map(|c| c * q.glow);
            if q.hot > 0.0 {
                // A hot clod shines through its own color and cools to it.
                color = color.map(|c| c * (1.0 - 0.8 * heat));
                emissive = CLOD_GLOW.map(|c| c * heat);
            }
            let [r, g, b] = color;
            let ([er, eg, eb], two_colors) = match q.cap {
                Some(cap) if heat == 0.0 => (cap, 1.0),
                _ => (emissive, 0.0),
            };
            self.records.write(
                index,
                record(world, [r, g, b, 1.0], [er, eg, eb, two_colors]),
            );
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::draw_list::InstanceRecord;
    use sloppy_core::sim::RenderState;
    use sloppy_core::sim::render_state::RenderCover;

    fn at(kind: SimEventType) -> SimEvent {
        SimEvent::at(kind, 0.0, 0.0)
    }

    fn with_cover(kind: SimEventType, cover: CoverKind) -> SimEvent {
        SimEvent {
            cover_kind: Some(cover),
            ..at(kind)
        }
    }

    #[test]
    fn barrel_destruction_is_not_counted_twice_and_wood_collapse_has_no_fireball() {
        let mut random = CosmeticRandom::default();
        let mut particles = ParticleEffects::default();
        assert!(!particles.event(
            &with_cover(SimEventType::Destroy, CoverKind::Drum),
            &mut random
        ));
        particles.update(0.06, 0.06);
        assert_eq!(particles.explosions.puffs.len(), 0);
        assert_eq!(particles.particles.len(), 0);
        let blast = SimEvent {
            size: Some(5.0),
            ..at(SimEventType::Explosion)
        };
        assert!(particles.event(&blast, &mut random));
        particles.update(0.06, 0.12);
        // A dust ring, a shock front and a scorch; clods and glowing sparks.
        assert_eq!(particles.explosions.rings.len(), 3);
        assert_eq!(particles.particles.len(), CLODS);
        assert_eq!(particles.records.len(), CLODS);
        assert!(!particles.sparks.is_empty());
        particles.reset();
        assert!(!particles.event(
            &with_cover(SimEventType::Destroy, CoverKind::Timber),
            &mut random
        ));
        particles.update(0.06, 0.06);
        assert!(
            particles.explosions.puffs.records()[0].tint[0] < 1.0,
            "collapse produces dust, not the bright fire core"
        );
        assert!(particles.particles.is_empty(), "its splinters are lit wood");
    }

    #[test]
    fn a_shell_bursting_in_wood_throws_no_clods_of_the_ground() {
        let mut random = CosmeticRandom::default();
        let mut particles = ParticleEffects::default();
        particles.explosions.walls.sync(&RenderState {
            covers: vec![RenderCover {
                kind: CoverKind::Cargo,
                x: 10.0,
                w: 2.8,
                h: 2.4,
                d: 2.8,
                alive: true,
                ..RenderCover::default()
            }],
            ..RenderState::default()
        });
        let burst = |x: f64, cover_kind: Option<CoverKind>| SimEvent {
            size: Some(1.4),
            height: Some(1.0),
            cover_kind,
            ..SimEvent::at(SimEventType::Explosion, x, 0.0)
        };
        // A metre past a crate's far face, and in a cottage's room.
        particles.event(&burst(12.2, None), &mut random);
        particles.event(&burst(-20.0, Some(CoverKind::House)), &mut random);
        assert!(particles.particles.is_empty());
        // In the open it digs up the ground.
        particles.event(&burst(-5.0, None), &mut random);
        assert_eq!(particles.particles.len(), CLODS);
    }

    #[test]
    fn a_meadow_throws_turf_and_other_ground_only_its_own_crust() {
        let mesh = shard_mesh();
        assert_eq!(mesh.colors.len(), mesh.positions.len());
        let capped = mesh.colors.iter().filter(|c| c[1] == 1.0).count();
        assert!(capped >= 3 && capped < mesh.colors.len() / 2, "{capped}");
        assert!(mesh.colors.iter().all(|c| (0.2..1.2).contains(&c[0])));
        for ground in [Ground::Quarry, Ground::Harbor] {
            assert_eq!(ground.soil(0.0, 0.0).sod(), None);
        }
        // Off the lanes and the square.
        assert!(Ground::Senda.soil(1e3, 1e3).sod().is_some());
    }

    #[test]
    fn landed_spall_and_clods_lie_still() {
        let mut random = CosmeticRandom::default();
        let mut particles = ParticleEffects::default();
        // A shell striking hard cover (spall, the path steel's paint flakes share)
        // and a blast's clods.
        particles.event(&at(SimEventType::Impact), &mut random);
        particles.event(
            &SimEvent {
                size: Some(3.0),
                ..at(SimEventType::Death)
            },
            &mut random,
        );
        let step = 1.0 / 60.0;
        let mut time = 0.0;
        for _ in 0..120 {
            time += step;
            particles.update(step, time);
        }
        let lying: Vec<usize> = (0..particles.particles.len())
            .filter(|&i| particles.particles[i].rests)
            .collect();
        assert!(!lying.is_empty());
        // Two seconds on, every piece that rests has landed; frame after frame its
        // pose holds still (only its shrink at the end of its life may change it).
        for _ in 0..30 {
            let before: Vec<_> = lying
                .iter()
                .map(|&i| particles.records.records()[i].world())
                .collect();
            time += step;
            particles.update(step, time);
            for (&i, before) in lying.iter().zip(&before) {
                let q = &particles.particles[i];
                assert!(q.vy == 0.0, "a landed piece keeps no fall speed");
                assert!(
                    particles.records.records()[i]
                        .world()
                        .abs_diff_eq(*before, 1e-3),
                    "a landed piece moved or turned"
                );
            }
        }
    }

    /// The records as the pool held them when it rewrote every piece every frame:
    /// each piece's own, in the pieces' order.
    fn rebuilt(particles: &ParticleEffects, time: f64) -> Vec<InstanceRecord> {
        let mut fresh = particles.clone();
        fresh.records.clear();
        for q in &mut fresh.particles {
            q.lying_record = None;
        }
        // Posing alone: no time passes.
        fresh.write_records(time);
        fresh.records.records().to_vec()
    }

    #[test]
    fn lying_pieces_keep_their_records_in_the_pieces_order() {
        let mut random = CosmeticRandom::seeded(11);
        let mut particles = ParticleEffects::default();
        let step = 1.0 / 60.0;
        let mut time = 0.0;
        let (mut uploaded, mut full) = (0, 0);
        for frame in 0..900 {
            let before = particles.particles.len();
            // Blasts, kills and wall hits keep coming while earlier pieces lie and go.
            if frame % 40 == 0 {
                let x = (frame / 40) as f64 * 1.7 - 9.0;
                particles.event(
                    &SimEvent {
                        size: Some(3.0),
                        ..SimEvent::at(SimEventType::Death, x, 2.0)
                    },
                    &mut random,
                );
                particles.event(&SimEvent::at(SimEventType::Impact, -x, 1.0), &mut random);
                particles.event(&SimEvent::at(SimEventType::Hurt, x, -3.0), &mut random);
            }
            time += step;
            particles.update(step, time);
            // Every piece's record is the one rewriting it would give, in its place.
            let held = particles.records.records().to_vec();
            let fresh = rebuilt(&particles, time);
            assert!(
                bytemuck::cast_slice::<_, u8>(&held) == bytemuck::cast_slice::<_, u8>(&fresh),
                "frame {frame}: a record differs from its piece's own"
            );
            assert_eq!(particles.records.len(), particles.particles.len());
            // A frame no piece came or went in rewrites only what moved or changed.
            let quiet = frame % 40 != 0 && particles.particles.len() == before;
            particles.records.take_dirty(|_, records| {
                if quiet {
                    uploaded += records.len();
                }
            });
            if quiet {
                full += particles.records.len();
            }
        }
        assert!(
            uploaded * 2 < full,
            "lying pieces stay unsent: {uploaded} of {full} records uploaded"
        );
        particles.reset();
        assert!(particles.records.is_empty());
    }

    #[test]
    fn tank_deaths_throw_clods_and_sparks() {
        let mut random = CosmeticRandom::constant(0.5);
        let mut particles = ParticleEffects::default();
        particles.event(
            &SimEvent {
                size: Some(3.0),
                ..at(SimEventType::Death)
            },
            &mut random,
        );
        assert_eq!(particles.particles.len(), CLODS + SCRAP);
        assert!(
            particles
                .particles
                .iter()
                .all(|p| p.vy >= 2.5 && p.life >= 0.9)
        );
        assert_eq!(particles.sparks.len(), 40 + 22, "sparks and embers");
    }

    #[test]
    fn burnout_bursts_a_contained_fireball_with_no_shockwave_or_clods() {
        let mut random = CosmeticRandom::default();
        let mut particles = ParticleEffects::default();
        let burnout = SimEvent {
            death_style: Some(DeathStyle::Burnout),
            size: Some(3.0),
            ..at(SimEventType::Death)
        };
        assert!(!particles.event(&burnout, &mut random));
        assert!(particles.particles.is_empty());
        assert_eq!(
            particles.sparks.len(),
            6 + 5,
            "a few sparks and embers, no clods"
        );
        particles.update(0.5, 0.5);
        assert!(
            particles
                .explosions
                .rings
                .records()
                .iter()
                .all(|r| r.data[2] != 1.0),
            "a scorch and a ring of dust, but no shock front"
        );
        let puffs = particles.explosions.puffs.len();
        assert!(
            puffs > 3 + 4 && puffs <= super::super::explosions::PUFFS_PER_BLAST,
            "a fireball out of the hull's seams beside the smoke and the gout: {puffs}"
        );
    }

    /// `cover-hit-effects.test.ts`, particle part: a tree's hit chips its bark, its
    /// felling snaps splinters off the stump. A tree's leaves are the leaf fall's
    /// (`leaves.rs`), and a crate's, a timber wall's and a fallen cottage's splinters
    /// lit wood chips (`wood_chips.rs`), not particles.
    #[test]
    fn cover_hits_chip_trees_and_leave_sawn_wood_to_the_wood_chips() {
        let mut random = CosmeticRandom::constant(0.5);
        let chips = |p: &ParticleEffects| p.particles.iter().filter(|q| q.splinter).count();
        for cover in [CoverKind::Cargo, CoverKind::Timber, CoverKind::House] {
            for kind in [SimEventType::Impact, SimEventType::Destroy] {
                let mut wood = ParticleEffects::default();
                assert!(!wood.event(&with_cover(kind, cover), &mut random));
                assert!(
                    wood.particles.is_empty(),
                    "{cover:?} {kind:?}: its wood is not particles"
                );
            }
        }
        let mut hit = ParticleEffects::default();
        hit.event(
            &with_cover(SimEventType::Impact, CoverKind::Tree),
            &mut random,
        );
        assert!(chips(&hit) > 0, "a tree hit chips");
        assert_eq!(chips(&hit), hit.particles.len());
        let mut felled = ParticleEffects::default();
        felled.event(
            &with_cover(SimEventType::Destroy, CoverKind::Tree),
            &mut random,
        );
        assert_eq!(
            chips(&felled),
            SNAP_SPLINTERS,
            "the felled trunk snaps off its stump in splinters"
        );
    }

    #[test]
    fn event_styles_have_their_counts_and_the_pool_is_bounded() {
        let mut random = CosmeticRandom::default();
        let mut particles = ParticleEffects::default();
        let mut shot = at(SimEventType::Shot);
        shot.color = Some(0x008cff);
        particles.event(&shot, &mut random);
        assert_eq!(
            particles.particles.len(),
            0,
            "muzzle flashes are muzzle.rs's"
        );
        particles.event(&at(SimEventType::Ricochet), &mut random);
        let stone = IMPACT.count as usize + SPALL;
        assert_eq!(particles.particles.len(), stone, "sparks and spall");
        assert_eq!(particles.sparks.len(), STONE_SPARKS.count);
        particles.event(&at(SimEventType::Hurt), &mut random);
        assert_eq!(particles.particles.len(), stone + HURT.count as usize);
        let sparks = particles.sparks.len();
        particles.event(&at(SimEventType::Pickup), &mut random);
        assert_eq!(
            particles.particles.len(),
            stone + HURT.count as usize,
            "a pickup throws no confetti"
        );
        assert_eq!(particles.sparks.len(), sparks, "nor light");
        particles.event(&at(SimEventType::Promotion), &mut random);
        assert_eq!(
            particles.particles.len(),
            stone + (HURT.count + PICKUP.count) as usize
        );
        for _ in 0..200 {
            particles.event(&at(SimEventType::Promotion), &mut random);
        }
        assert_eq!(particles.particles.len(), MAX_PARTICLES);
        particles.update(1.0 / 60.0, 1.0);
        assert!(particles.records.len() <= MAX_PARTICLES);
        assert!(particles.records.records().iter().all(|r| {
            r.world_rows.as_flattened().iter().all(|v| v.is_finite()) && r.translation().y >= 0.1
        }));
        // Spall lies longest.
        let longest = SPALL_LIFE[0] + SPALL_LIFE[1];
        for _ in 0..(longest * 60.0) as usize + 1 {
            particles.update(1.0 / 60.0, 1.0);
        }
        assert!(particles.particles.is_empty());
        assert!(particles.records.is_empty(), "an empty pool draws nothing");
    }
}
