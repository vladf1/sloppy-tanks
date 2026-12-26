//! Analytic, pooled cosmetic blasts (`explosion-effects.ts`), layered like a
//! film explosion: a white flash core, a fireball of boiling puffs that burns out
//! from its rim while separate smoke rolls off its top, rises on its own heat,
//! spreads, thins and drifts on the wind, a skirt of the ground's own dust racing
//! out low and a lingering haze; on the ground a fire glow, a hot shockwave, a
//! dusty ring and a scorch whose ember rim cools and fades over many seconds.
//! Each blast also lights its surroundings (`lights`). Shell hits raise a small
//! flash, a star of glints and a puff of smoke or grit in the same slots, and
//! cargo crates raise wood dust: a puff from a struck face, a rolling cloud when
//! one bursts. Every puff, ring and scorch is rebuilt each frame into three
//! shared instanced draws; no textures or physics bodies.

use std::f64::consts::{PI, TAU};

use glam::{Mat4, Vec3};
use sloppy_core::geometry::math::smoothstep;
use sloppy_core::sim::math::Point3;

use sloppy_core::sim::simulation_rules::{
    DEBRIS_LANDING_FORCE_MIN, DEBRIS_LANDING_GAP_SECONDS, DEBRIS_LANDING_HEIGHT_MAX,
    DEBRIS_LANDING_MEMORY, DEBRIS_LANDING_REPEAT_SECONDS,
};
use sloppy_core::sim::{CoverKind, DeathStyle, SimEvent, SimEventType};

use super::Flash;
use super::ground::Ground;
use super::pool::{PoolBuffer, record};
use super::random::CosmeticRandom;
use super::sparks::{flame, glow, ground_glow};

use super::spawn_pad_decks::SpawnPadDecks;
use super::walls::{Strike, WallMaterial, Walls};
use super::wood_chips::{CRATE_HEIGHT, HIT_HEIGHT};
use crate::color::hex_to_linear;

pub const MAX_EXPLOSIONS: usize = 40;
/// A plain blast's lifetime; tank and drum blasts take their look's.
pub const EXPLOSION_LIFETIME: f64 = 2.8;
pub const PUFFS_PER_BLAST: usize = 40;
/// Scorches left on the ground at once; the oldest makes room.
pub const MAX_SCORCHES: usize = 40;
/// Marks shells leave on hard walls at once; the oldest makes room.
pub const MAX_WALL_MARKS: usize = 24;
/// A wall mark lasts this long, fading over its last part (s).
const WALL_MARK_LIFETIME: f64 = 40.0;
/// A mark's diameter (m), never more than its face has room for, and how far it
/// stands off the face (a container's ribs stand proud of its skin).
const WALL_MARK_SIZE: f64 = 2.4;
const WALL_MARK_STANDOFF: f32 = 0.16;
/// Ground decals a frame may hold: a dust ring and a shockwave per blast, every
/// scorch and every wall mark.
pub const DECAL_CAPACITY: usize = MAX_EXPLOSIONS * 2 + MAX_SCORCHES + MAX_WALL_MARKS;
/// A scorch cools and then fades out over this many seconds.
pub const SCORCH_LIFETIME: f64 = 45.0;
/// A burnout's thin smoke outlasts a normal blast.
const BURNOUT_LIFETIME: f64 = 3.6;
/// A burnout's fireball against a cook-off's: the hull holds most of it in.
const BURNOUT_FIRE_SCALE: f64 = 0.72;
/// Billows of fire and smoke a burnout rolls up off the hull.
const BURNOUT_BILLOWS: usize = 4;
/// A dust collapse (timber) and a shell hit's puff.
const COLLAPSE_LIFETIME: f64 = 3.2;
/// A watchtower's crash dust: earth and timber tan, and how much farther its second
/// skirt rolls.
const TOWER_DUST: u32 = 0xb59c76;
const TOWER_CRASH_SPREAD: f64 = 1.5;
/// The scuffed patch a fallen tower leaves: each churned stain's size (m) and how far
/// apart (m) they lie along it; the splinter dust strewn round it.
const TOWER_SCUFF: (f64, f64) = (3.8, 1.9);
const TOWER_SPLINTERS: u32 = 0xa88a62;
const TOWER_SPLINTER_PATCHES: usize = 6;
const TOWER_SPLINTER_SIZE: f64 = 1.2;
const COLLAPSE_DUST: f64 = 1.35;
/// A cottage's collapse dust: how long it hangs, when its walls start to strike
/// the ground (s after the break) and over how long they go on landing, how many
/// bursts the landings raise round the footprint and how far (m) from its centre
/// they burst and roll out.
const HOUSE_DUST_LIFETIME: f64 = 4.6;
const HOUSE_IMPACT: f64 = 0.4;
const HOUSE_LANDINGS: f64 = 0.9;
const HOUSE_BILLOWS: usize = 8;
const HOUSE_FOOT: f64 = 2.7;
const HOUSE_ROLL: f64 = 2.0;
/// The ground surge the roof drives out as it lands on the wreck: when it lands
/// (s after the break) and over how long its slabs go on landing, its billows, how
/// fast (per s) they roll out and how far (m) past the footprint, how high (m)
/// the upper ones climb, and when they have thinned away ([minimum, span] s).
const SURGE_AT: (f64, f64) = (0.5, 0.35);
const SURGE_BILLOWS: usize = 14;
const SURGE_RATE: f64 = 2.2;
const SURGE_REACH: f64 = 3.8;
const SURGE_RISE: f64 = 1.6;
const SURGE_END: (f64, f64) = (2.4, 0.7);
/// How squat the surge's billows are against a plain puff: the ones along the
/// ground and the ones that climb off it, so the ring hugs the ground as a low,
/// lumpy roll rather than a ring of round blobs.
const SURGE_SQUAT: (f64, f64) = (0.6, 0.85);
/// The core of plaster dust boiling up off the pile: its puffs, one born this
/// long (s) after another, how fast (per s) they climb, how high (m) the top one
/// goes, and when they have thinned away ([minimum, span] s).
const HOUSE_CORE: usize = 4;
const CORE_STAGGER: f64 = 0.07;
const CORE_RATE: f64 = 0.9;
const CORE_RISE: f64 = 2.0;
const CORE_END: (f64, f64) = (2.7, 0.6);
/// A collapsed cottage's footprint stains: the churned earth under the heap (two
/// overlapping, m across, and how far apart), and the lobes of plaster dust round
/// it, overlapping into a ragged ring: how far (m) from its centre they lie and
/// how wide they are.
const FOOTPRINT_CHURN: (f64, f64) = (11.0, 1.2);
const FOOTPRINT_LOBES: usize = 5;
const FOOTPRINT_REACH: f64 = 4.2;
const FOOTPRINT_LOBE: f64 = 7.5;
/// Plaster and mortar dust, paler than the ground's.
const PLASTER_DUST: u32 = 0xb9ab95;
/// A cottage's collapse dust: plaster, mortar and soot together.
const RUBBLE_DUST: u32 = 0x8e8476;
/// How far (m) round a fallen cottage landing debris raises the wreck's dust, the
/// share of the soil's dust in it, how far it is drawn to grey and its shade.
const RUIN_DUST_REACH: f64 = 4.0;
const RUIN_DUST_SOIL: f64 = 0.25;
const RUIN_DUST_MUTING: f64 = 0.5;
const RUIN_DUST_SHADE: f64 = 0.6;
/// A shell through a cottage's siding: the share of plaster in its dust against
/// the paint, and the shade the dust takes so it never glows over the wall.
const SIDING_PLASTER: f64 = 0.7;
const SIDING_DUST_SHADE: f64 = 0.92;
/// A siding hit's dust: how long it lasts (s), its billows, how fast (m/s) they
/// climb off the face and when they have thinned away (s), and the scale of the
/// ring it sheds at the wall's foot. It is gone within about a second, so the
/// breach reads between shells instead of behind a standing ball of dust.
const SIDING_HIT_LIFETIME: f64 = 1.4;
const SIDING_BILLOWS: usize = 4;
/// How close together (m, s) parts broken by one shell share one burst.
const BREACH_APART: f64 = 1.6;
const BREACH_SECONDS: f64 = 0.06;
const SIDING_RISE: [f64; 2] = [1.3, 0.9];
const SIDING_THIN: [f64; 2] = [0.08, 1.0];
const SIDING_RING: f64 = 0.3;
/// A shell in a fallen cottage's pile: how long its dust lasts (s); the billows
/// it blows out low over the pile and when they have thinned (s); and the column
/// that boils up off it: its puffs, one born this long (s) after another, how
/// high (m) the top one climbs, how fast (per s) they get there, how much taller
/// than round they are and when they have thinned away (s).
const RUBBLE_HIT_LIFETIME: f64 = 3.0;
const RUBBLE_BURST: usize = 3;
const RUBBLE_BURST_THIN: [f64; 2] = [0.1, 0.8];
const RUBBLE_COLUMN: usize = 5;
const RUBBLE_STAGGER: f64 = 0.04;
const RUBBLE_RISE: f64 = 4.5;
const RUBBLE_RISE_RATE: f64 = 2.5;
const RUBBLE_STRETCH: f64 = 1.3;
const RUBBLE_THIN: [f64; 2] = [0.35, 2.7];
const HIT_LIFETIME: f64 = 1.1;
/// Grit off a wall hangs and settles longer than a hull's puff of smoke.
const STONE_HIT_LIFETIME: f64 = 2.0;
/// A holed container smokes from its breach a while after the hit: how long,
/// and the wisps cycling up out of it (s per trip).
const SHEET_HIT_LIFETIME: f64 = 3.2;
const BREACH_WISPS: usize = 3;
const WISP_CYCLE: f64 = 1.4;
/// Dust rings show for the first part of a blast only; the shockwave for less.
const RING_SECONDS: f64 = 0.75;
const SHOCK_SECONDS: f64 = 0.42;
const RING_HEIGHT: f64 = 0.07;
const SCORCH_HEIGHT: f64 = 0.062;
/// A ring spreads from `RING_START` to `RING_START + RING_SPREAD` metres (times
/// the blast scale); it clears every spawn pad deck it can reach.
const RING_START: f64 = 0.65;
const RING_SPREAD: f64 = 3.6;
const SHOCK_START: f64 = 0.6;
const SHOCK_SPREAD: f64 = 5.4;
/// The flash core: how long it burns (s), its diameter (m, times the scale) and
/// the wider orange bloom around it.
/// One smooth fall over a few frames: enough to read as the blast's first instant,
/// over before it can hide or bleach the hull beside it.
const FLASH_SECONDS: f64 = 0.1;
const FLASH_SIZE: f64 = 3.2;
/// How high the flash stands (m, times the scale): on open ground, and on a vehicle's
/// deck, which hid a flash in the middle of its hull.
const FLASH_HEIGHT: f64 = 0.9;
const HULL_FLASH_HEIGHT: f64 = 1.8;
const FLASH_COLOR: [f32; 3] = [3.4, 2.9, 2.2];
/// Heat every fireball lobe adds over its first frames, falling away with this
/// time constant (s): the blast is white-hot before it is orange.
const FLASH_HEAT: f64 = 1.3;
const FLASH_HEAT_SECONDS: f64 = 0.04;
/// The white-hot seams a vehicle's flash shows round its hull for its first
/// frames: each glow's diameter (m, times the scale) and colour.
const SEAM_FLASH_SECONDS: f64 = 0.08;
const SEAM_FLASH_SIZE: f64 = 1.3;
const SEAM_FLASH_COLOR: [f32; 3] = [3.2, 2.6, 1.7];
const BLOOM_SECONDS: f64 = 0.15;
const BLOOM_SIZE: f64 = 3.4;
const BLOOM_COLOR: [f32; 3] = [1.8, 0.62, 0.12];
/// How dense a blast's column is at its thickest; it leaves the fire black with soot and
/// pales as it climbs.
const COLUMN_DENSITY: f64 = 0.62;
/// The share of its density a blast's column has at its foot, over what blew up.
const COLUMN_FOOT: f64 = 0.4;
/// How brightly a burning vehicle lights that foot from below (0..1).
const COLUMN_EMBERS: f64 = 0.3;
/// The way to the sun over the ground (x, z), the same on every map, and how much
/// brighter a column's billows stand on that side than in its middle, and its lee
/// darker, so the column has a lit flank and a shaded one.
const SUNWARD: [f64; 2] = [-0.87, 0.49];
const SUNWARD_SHADE: f64 = 0.35;
/// Puffs are slightly flattened.
const PUFF_HEIGHT: f64 = 0.9;
/// How fast a blast's low dust lifts off the ground as it thins (m/s).
const SKIRT_LIFT: f64 = 0.5;
/// A blast's dust skirt lies this many times wider than tall and the wind goes on
/// drawing it out by this much a second.
const SKIRT_DRAWN: f64 = 1.4;
const SKIRT_DRAW_RATE: f64 = 0.2;
/// The hottest a fireball puff starts (the puff shader's heat).
const FIRE_HEAT: f64 = 1.6;
/// Heat falls by this factor of e over a look's `fire_life`.
const COOLING: f64 = 2.8;
/// Upward acceleration of a blast's soot once its fire is out (m/s²).
const SOOT_BUOYANCY: f64 = 5.0;
/// A blast's soot thins away over this many seconds once its fire is out.
const SOOT_SECONDS: f64 = 1.7;
/// How dense a lobe's soot is once its fire is out and the least time (s) it takes to
/// thin away: over a vehicle, whose wreck must stay in sight, and over open ground.
const HULL_SOOT: (f64, f64) = (0.66, 0.85);
const GROUND_SOOT: (f64, f64) = (0.5, 1.3);
/// A fire puff burns out (thins to nothing from its rim) as its heat falls
/// through this range.
const BURN_OUT: [f64; 2] = [0.1, 0.42];
const FIRE_PUFFS: usize = 16;
/// The last of them: licks of flame that tear off the ball's top, climb away from it
/// and burn out small, each at its own speed (m/s, [slowest, span], times the scale).
const FIRE_LICKS: usize = 5;
const LICK_CLIMB: [f64; 2] = [3.6, 5.0];
/// How long (s) a lick's soot takes to thin away.
const LICK_SOOT: f64 = 0.6;
const SMOKE_PUFFS: usize = 5;
/// A vehicle's fireball bursts out of its turret ring as one mass that rolls out over
/// the hull, breaks into black smoke from its rim and is gone before the wreck's fire
/// takes hold: the ring its outer lobes start on (m, times the scale) and how high on
/// the hull, and where its middle lobes start, over the deck.
const HULL_SEAMS: f64 = 0.35;
const HULL_SEAM_HEIGHT: f64 = 0.85;
const HULL_HATCH_HEIGHT: f64 = 1.35;
/// How far its outer lobes roll out (m, [least, span], times the look's spread), and how
/// much smaller the furthest are than those that stay by the ring.
const HULL_ROLL: [f64; 2] = [0.45, 1.25];
const HULL_ROLL_TAPER: f64 = 0.4;
/// Its second pop comes this much sooner, before the first has left the hull bare.
const HULL_LATE: f64 = 0.4;
/// How much faster (1/s shares of the look's cooling) the furthest lobes burn to soot.
const RIM_COOLING: f64 = 1.3;
/// How high a vehicle's hatch lobes jet, as a share of the eruption's column: a
/// burst out of the hatches, never a pillar standing on the hull.
const HULL_COLUMN: f64 = 0.7;
/// A blast on open ground bursts from a fist-sized heart low over the ground,
/// its lobes bigger and closer packed than a vehicle's: one rolling ball with
/// a broken rim rather than a ring of pops.
const GROUND_SEAMS: f64 = 0.4;
const GROUND_LOBES: [f64; 2] = [0.8, 1.39];
/// How high a ground blast's middle jets, against a vehicle's.
const GROUND_COLUMN: f64 = 0.75;
const GROUND_SEAM_HEIGHT: f64 = 0.3;
const GROUND_HATCH_HEIGHT: f64 = 0.55;
const SKIRT_PUFFS: usize = 7;
/// The wind every blast's and wreck's smoke drifts on (m/s).
pub const WIND: [f64; 2] = [0.9, -0.35];
/// The light a blast throws on everything around it: peak intensity (times its
/// scale squared), reach (m) and height over the blast (m, times its scale).
const BLAST_LIGHT: f64 = 34.0;
/// The share of a blast's light that gets out of the cottage it went off in: the rest
/// is held in by the walls, which the lights do not shadow.
const ENCLOSED_LIGHT: f64 = 0.12;
/// A blast's scale inside a cottage, its fireball no bigger than the room.
const ENCLOSED_SCALE: f64 = 0.3;
/// The height of a fireball's middle over its foot, at scale 1 (m).
const ENCLOSED_FIRE_MIDDLE: f64 = 1.0;
/// How far (m) a burst's fire and soot in a room keep inside the wall it came in through.
const ROOM_CLEARANCE: f64 = 0.08;
/// How far toward a wall a puff's card reaches, in radii: pulled toward the eye by
/// most of a radius, and a radius (to its corner, √2) across.
const CARD_REACH: f64 = 2.05;
/// The share of the way to the wall a lobe in a room may be wide.
const ROOM_PUFF_SHARE: f64 = 0.9;
/// How far (m) a burst in a room is drawn back toward the hole it came in by.
const ENCLOSED_SETBACK: f64 = 0.2;
/// How far out from where it went off a blast against a house's wall burns (m).
const EAVE_CLEARANCE: f32 = 1.3;
/// How much higher (m) that blast's light hangs, to reach the tiles over both eaves.
const EAVE_LIGHT_LIFT: f64 = 3.2;
pub const BLAST_LIGHT_DISTANCE: f32 = 15.0;
/// How much bigger a shell's burst in a fallen cottage's pile is than its hit on a
/// wall: the pile's loose dust goes up with it.
const RUBBLE_HIT_SCALE: f64 = 1.4;
/// How far (m) a shell hit's flash reaches: the struck face and the ground at its
/// foot. Point lights cast no shadow, so a longer reach lit a cottage's far gable
/// through its walls (from below, its soffits and vent louvres) at every hit.
pub const HIT_LIGHT_DISTANCE: f32 = 3.0;

/// The light hangs high over the fire, so a hull beside or under it is lit
/// warm, not blown out.
const LIGHT_HEIGHT: f64 = 4.2;
const LIGHT_LIFT: f64 = 0.8;
/// A shell hit's brief light: its peak and how fast it dies (1/s). It fades over
/// several frames even at 30 fps; a brighter flash gone within one such frame
/// strobed the shade around every hit.
const HIT_LIGHT: f64 = 11.0;
const HIT_LIGHT_DECAY: f64 = 9.0;
/// A blast's opening flash in its light: its peak (times the fire's) and decay
/// (1/s), slow enough to span several frames for the same reason.
const BLAST_FLASH: f64 = 0.55;
const BLAST_FLASH_DECAY: f64 = 12.0;
/// The fireball's light: its mean share of the fire and how far it wavers. A ±15%
/// waver, partly at 9.5 Hz, shimmered over walls and shade near every blast.
const BLAST_FIRE_LIGHT_MEAN: f64 = 0.85;
const BLAST_FIRE_LIGHT_WAVER: f64 = 0.04;
/// The light's color at the white flash and through the fire.
const FLASH_LIGHT_COLOR: u32 = 0xffe4c8;
const FIRE_LIGHT_COLOR: u32 = 0xffa465;
/// The fire's light on the ground: its diameter (m, times the scale, up to the
/// largest) and how many times brighter it makes the ground under it, in the flash and
/// in the fire. A drum's burning fuel lights a smaller patch, less.
const GROUND_GLOW_SIZE: f64 = 10.0;
const GROUND_GLOW_MAX_SIZE: f64 = 13.0;
const FUEL_GLOW_SIZE: f64 = 6.0;
const FUEL_GLOW: f64 = 0.7;
const GROUND_FLASH_COLOR: [f32; 3] = [6.0, 4.4, 2.2];
const GROUND_GLOW_COLOR: [f32; 3] = [5.5, 3.0, 0.8];
/// Blasts and burning wrecks lighting the ground at once.
pub const MAX_GROUND_GLOWS: usize = 24;
/// A drum's spilled fuel burns as one pool where it stood, a low sheet of flame
/// across the spill with a taller tongue over its middle: (width, height) of each
/// (m, times the scale), between these times (s).
const FUEL_FLAMES: [[f64; 2]; 2] = [[1.7, 0.9], [0.85, 1.45]];
/// The pool's flames stand on the ground's surface (m), so their ragged root
/// shows rather than the ground cutting them along a line.
const FUEL_FIRE_ROOT: f32 = 0.08;
/// Balls of fire rolling up off the burning fuel, each this long a climb (s);
/// they use the puff slots a tank's turret jet would.
const FUEL_BALLS: usize = 3;
const FUEL_BALL_CYCLE: f64 = 0.9;
const FUEL_FIRE: [f64; 2] = [0.25, 2.6];
/// The oily plume the burning fuel feeds: puffs cycling up it, a puff's trip
/// (s) and the plume's height (m, times the blast's scale).
const FUEL_PLUME: usize = 5;
const FUEL_PLUME_CYCLE: f64 = 2.6;
const FUEL_PLUME_HEIGHT: f64 = 5.5;
/// How much taller than wide a cook-off's gouts leave the turret ring; they round out as
/// they cool. Drawn as additive flames the jet stood over bright sand as beams of light.
const JET_STRETCH: f64 = 1.0;
const JET_ROUNDS_OUT: f64 = 0.35;
/// The decal shader's kinds (`blast_ring.wgsl`).
const DUST_RING: f32 = 0.0;
const SHOCK_RING: f32 = 1.0;
const SCORCH: f32 = 2.0;
const STEEL_MARK: f32 = 4.0;
const POWDER: f32 = 5.0;
/// A concrete hit's powder stain: how far out from the face it lies and how
/// wide it is (m).
const POWDER_REACH: f64 = 0.55;
const POWDER_SIZE: f64 = 2.0;
/// Soot off a shell striking a steel wall.
const STEEL_SOOT: u32 = 0x3d3a37;

// Charcoal, a little cool: under a low sun a mid grey drifted as tan as the dust.
const SMOKE: u32 = 0x4b4c4f;
const TANK_SMOKE: u32 = 0x2f2f31;
const DUST: u32 = 0xaa9273;
/// How far the ground's dust greys and what share of its brightness it keeps in the air.
const LIFTED_MUTING: f64 = 0.35;
const LIFTED_SHADE: f64 = 0.82;
/// A struck tank's oily smoke, and how far it is thrown back toward the gun against a
/// wall's grit.
const HIT_SMOKE: u32 = 0x37373a;
const STEEL_THROW: f64 = 0.8;
/// A struck wall's grit.
const GRIT: u32 = 0xb4ada2;
/// Crushed concrete: a pale powder, paler than the wall's weathered skin.
const CONCRETE_POWDER: u32 = 0xc6cad0;
/// A hit's white-hot point and its bloom (linear color and opacity): warm on
/// steel, a cold white crack of light on concrete.
const HIT_FLASH: [f32; 4] = [2.6, 1.7, 0.75, 1.0];
const HIT_BLOOM: [f32; 4] = [1.8, 0.65, 0.14, 0.4];
const STONE_FLASH: [f32; 4] = [2.5, 2.3, 2.0, 0.9];
const STONE_BLOOM: [f32; 4] = [1.1, 0.95, 0.75, 0.2];

/// Dust a heavy piece of debris kicks up where it lands: how long it hangs,
/// the contact force (N) below which a landing raises none and at which it
/// raises the most, how low (m) the piece's centre must be to be landing rather
/// than knocking against other debris in the air, and how soon (s) the same piece
/// or any piece at all may raise dust again.
const LANDING_LIFETIME: f64 = 1.7;
const LANDING_FORCE: [f64; 2] = [DEBRIS_LANDING_FORCE_MIN, 2500.0];
const LANDING_HEIGHT: f64 = DEBRIS_LANDING_HEIGHT_MAX;
const LANDING_REPEAT: f64 = DEBRIS_LANDING_REPEAT_SECONDS;
const LANDING_GAP: f64 = DEBRIS_LANDING_GAP_SECONDS;
/// A landing's dust skirt scale: [lightest, added for the hardest].
const LANDING_DUST: [f64; 2] = [0.45, 0.85];
/// The dust a felled tree's snap shakes up round its stump (a landing's scale).
const TREE_SNAP_DUST: f64 = 0.55;
/// Pieces remembered for `LANDING_REPEAT`.
const LANDING_MEMORY: usize = DEBRIS_LANDING_MEMORY;

/// Wood dust: a struck face's puff and a burst crate's cloud last this long.
const WOOD_HIT_LIFETIME: f64 = 0.9;
const WOOD_BURST_LIFETIME: f64 = 2.2;
/// Warm sawdust rolling low, and the paler dust that rises and blows out.
const SAWDUST: u32 = 0xbda483;
const SAWDUST_LIGHT: u32 = 0xcfbc9d;
/// A burst's ring spreads at this scale; its cloud scales with the crate's height.
const WOOD_RING_SCALE: f64 = 0.6;
/// Low billows of sawdust that settle round a burst crate and linger.
const SETTLING_DUST: usize = 4;
/// How much of a burst crate's dust is the ground's own.
const CRATE_DUST_SOIL: f64 = 0.55;
const SETTLING_BLOWN: f64 = 1.2;

/// The dust a cargo crate raises.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum WoodDust {
    /// A puff of sawdust blown out of a struck face, back toward the gun, or on
    /// with the shell from a loose board it burst.
    Hit,
    /// A crate bursting apart: a cloud rolling out low, a jet blowing on along the
    /// killing shot and a plume rising over the wreck.
    Burst,
}

/// What a shell struck, for its hit puff.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Struck {
    /// A tank's armour: a flash and a gout of dark smoke.
    Steel,
    /// A wall, rock or building: a flash and a puff of grit.
    Stone,
    /// A container's sheet steel: a flash, a shower of sparks and a little soot.
    Sheet,
    /// A cottage's siding: a flash and plaster dust that bursts out of the hole
    /// and climbs off the face on the wind, so the breach shows again between
    /// shells.
    Siding,
    /// A fallen cottage's pile: a flash and a column of plaster dust boiling up
    /// off it and drifting away.
    Rubble,
    /// Parts broken out of a cottage's siding by a shell flying on through, or by a hull:
    /// their dust alone.
    Breach,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
enum Kind {
    #[default]
    Blast,
    Tank,
    Barrel,
    Burnout,
    /// A collapse without fire (timber): dust only.
    Collapse,
    /// A cottage coming down: a burst at its foot, then the dust its roof and walls
    /// drive out as they hit, rolling out low round the footprint and hanging over
    /// the heap for seconds.
    HouseFall,
    Wood(WoodDust),
    Hit(Struck),
    /// Heavy debris slamming down: a skirt of the ground's dust.
    Landing,
    /// A watchtower's top crashing down: earth and timber dust rolling out low where
    /// it struck and settling within a few seconds, no column.
    TowerCrash,
}

/// How a fireball erupts: lobes bursting out round its source ("seams") and the
/// rest jetting up out of its middle ("hatches"), some of them a beat late.
#[derive(Clone, Copy, Debug)]
struct Shape {
    seams: usize,
    /// The arc the seam lobes span (rad): all round, or out of one side.
    arc: f64,
    /// How far the seam lobes fly out and how fast they rise (times the scale).
    reach: f64,
    rise: f64,
    /// How high the middle lobes jet.
    column: f64,
    /// Lobes from this index burst this many seconds late: a second pop.
    late_from: usize,
    late: f64,
    size: f64,
}

/// Four eruptions, picked at random and never twice running: a ring of fire
/// out of every seam, a flank blown out of one side with a pop on the other, a
/// geyser up the middle, and a small burst swallowed by a bigger second one.
const SHAPES: [Shape; 4] = [
    Shape {
        seams: 7,
        arc: TAU,
        reach: 1.0,
        rise: 0.8,
        column: 1.0,
        late_from: usize::MAX,
        late: 0.0,
        size: 1.0,
    },
    Shape {
        seams: 6,
        arc: 3.8,
        reach: 1.4,
        rise: 0.7,
        column: 0.8,
        late_from: 8,
        late: 0.13,
        size: 1.08,
    },
    Shape {
        seams: 4,
        arc: TAU,
        reach: 0.75,
        rise: 0.6,
        column: 1.9,
        late_from: usize::MAX,
        late: 0.0,
        size: 0.92,
    },
    Shape {
        seams: 6,
        arc: TAU,
        reach: 0.85,
        rise: 0.9,
        column: 1.25,
        late_from: 5,
        late: 0.11,
        size: 1.0,
    },
];

/// A fiery blast's silhouette and timing.
#[derive(Clone, Copy, Debug)]
struct Look {
    lifetime: f64,
    fire_size: f64,
    fire_spread: f64,
    /// Seconds over which the fireball cools into smoke.
    fire_life: f64,
    fire_rise: f64,
    smoke: u32,
    smoke_size: f64,
    smoke_rise: f64,
    /// Sideways drift of the whole cloud (m/s).
    drift: f64,
}

const BLAST: Look = Look {
    lifetime: EXPLOSION_LIFETIME,
    fire_size: 0.98,
    fire_spread: 0.85,
    fire_life: 0.5,
    fire_rise: 1.2,
    smoke: SMOKE,
    smoke_size: 0.92,
    smoke_rise: 2.6,
    drift: 0.35,
};

// Distinct silhouettes and timing: a tall column, a wide rolling cloud and a
// drifting plume, cycled so consecutive deaths differ. A kill's fireball is
// bigger than a hull; it bursts within a few frames, burns through the first
// half second and rolls over into a column of soot.
const TANK_BLASTS: [Look; 3] = [
    Look {
        lifetime: 4.2,
        fire_size: 1.15,
        fire_spread: 0.9,
        fire_life: 0.6,
        fire_rise: 1.8,
        smoke: TANK_SMOKE,
        smoke_size: 1.25,
        smoke_rise: 3.4,
        drift: 0.3,
    },
    Look {
        lifetime: 3.9,
        fire_size: 1.22,
        fire_spread: 1.12,
        fire_life: 0.56,
        fire_rise: 1.1,
        smoke: 0x343335,
        smoke_size: 1.3,
        smoke_rise: 2.8,
        drift: 0.25,
    },
    Look {
        lifetime: 4.0,
        fire_size: 1.1,
        fire_spread: 1.0,
        fire_life: 0.58,
        fire_rise: 1.4,
        smoke: 0x323234,
        smoke_size: 1.22,
        smoke_rise: 3.1,
        drift: 1.2,
    },
];

// A drum's fuel flashes over in a ball smaller than a tank's ammunition but well
// over the drum's own size, and its oily smoke lingers.
const BARREL_BLASTS: [Look; 3] = [
    Look {
        lifetime: 6.0,
        fire_size: 1.02,
        fire_spread: 0.76,
        fire_life: 0.5,
        fire_rise: 1.9,
        smoke: 0x2a292b,
        smoke_size: 1.1,
        smoke_rise: 3.0,
        drift: 0.3,
    },
    Look {
        lifetime: 6.0,
        fire_size: 0.97,
        fire_spread: 0.68,
        fire_life: 0.5,
        fire_rise: 2.1,
        smoke: 0x282729,
        smoke_size: 1.05,
        smoke_rise: 3.2,
        drift: 1.3,
    },
    Look {
        lifetime: 6.0,
        fire_size: 0.99,
        fire_spread: 0.72,
        fire_life: 0.5,
        fire_rise: 2.2,
        smoke: 0x2d2b2d,
        smoke_size: 1.08,
        smoke_rise: 3.3,
        drift: 0.6,
    },
];

#[derive(Clone, Copy, Debug, Default)]
struct Blast {
    active: bool,
    kind: Kind,
    x: f64,
    z: f64,
    age: f64,
    scale: f64,
    phase: f64,
    variant: usize,
    /// The eruption (`SHAPES`) of a fiery blast.
    shape: usize,
    tempo: f64,
    /// Linear color of the ground's dust where it went off.
    dust: [f64; 3],
    /// A wood blast's or hit's height (the struck point, or the crate's top) and
    /// its unit horizontal direction (out of the struck face, or along the
    /// killing shot), zero when unknown.
    y: f64,
    direction: [f64; 2],
    /// Gone off inside a cottage: its walls hold in most of its light.
    enclosed: bool,
    /// Inside a cottage, the unit direction to the wall it came in through and how far
    /// that wall is (m): its fire and soot stay on the room's side of it.
    room: Option<([f64; 2], f64)>,
    /// Beside a house, under its eaves.
    under_eaves: bool,
    /// What its fireball, column and skirt puffs draw from its phase.
    draws: BlastDraws,
}

/// A blast's per-puff hashes and bearings. They follow from its phase and eruption
/// alone, so they are worked out on its first frame instead of every frame: they
/// were most of a blast's transcendentals.
#[derive(Clone, Copy, Debug)]
struct BlastDraws {
    /// The phase and eruption they were drawn for (NaN: not yet).
    phase: f64,
    shape: usize,
    phase_cos: f64,
    phase_sin: f64,
    /// The fireball's build (squat and wide or tall and narrow).
    build: f64,
    fireball: [PuffDraw<4>; FIRE_PUFFS],
    column: [PuffDraw<3>; SMOKE_PUFFS],
    skirt: [PuffDraw<3>; SKIRT_PUFFS],
}

/// One puff's hashes and the cosine and sine of its bearing.
#[derive(Clone, Copy, Debug)]
struct PuffDraw<const N: usize> {
    r: [f64; N],
    cos: f64,
    sin: f64,
}

impl<const N: usize> Default for PuffDraw<N> {
    fn default() -> Self {
        Self {
            r: [0.0; N],
            cos: 0.0,
            sin: 0.0,
        }
    }
}

impl<const N: usize> PuffDraw<N> {
    fn new(r: [f64; N], angle: f64) -> Self {
        Self {
            r,
            cos: angle.cos(),
            sin: angle.sin(),
        }
    }
}

impl Default for BlastDraws {
    fn default() -> Self {
        Self {
            phase: f64::NAN,
            shape: 0,
            phase_cos: 0.0,
            phase_sin: 0.0,
            build: 0.0,
            fireball: [PuffDraw::default(); FIRE_PUFFS],
            column: [PuffDraw::default(); SMOKE_PUFFS],
            skirt: [PuffDraw::default(); SKIRT_PUFFS],
        }
    }
}

impl BlastDraws {
    fn new(b: &Blast) -> Self {
        let phase = b.phase;
        let shape = SHAPES[b.shape % SHAPES.len()];
        let fireball = std::array::from_fn(|j| {
            let jf = j as f64;
            let r3 = hash(phase * 2.71 + jf * 2.239);
            let angle = if j < shape.seams {
                let k = (jf + 0.5) / shape.seams as f64 - 0.5;
                phase + k * shape.arc + (r3 - 0.5) * shape.arc / shape.seams as f64 * 0.7
            } else {
                phase + jf * 2.399
            };
            let r = [
                hash(phase * 0.53 + jf * 1.371),
                hash(phase * 1.91 + jf * 0.713),
                r3,
                hash(phase * 3.17 + jf * 0.389),
            ];
            PuffDraw::new(r, angle)
        });
        let column = std::array::from_fn(|j| {
            let jf = j as f64;
            let r = [
                hash(phase * 0.91 + jf * 3.137),
                hash(phase * 1.37 + jf * 1.618),
                hash(phase * 2.11 + jf * 0.433),
            ];
            // Golden-angle placement keeps the column's billows from lining up.
            PuffDraw::new(r, phase + jf * 2.399)
        });
        let skirt = std::array::from_fn(|j| {
            let jf = j as f64;
            let r = [
                hash(phase + jf * 1.913),
                hash(phase * 1.7 + jf * 0.577),
                hash(phase * 2.3 + jf * 2.719),
            ];
            // Uneven gaps and reaches: a burst of billows, not a stamped ring.
            PuffDraw::new(r, phase + jf * 2.399 + (r[1] - 0.5) * 1.1)
        });
        Self {
            phase,
            shape: b.shape,
            phase_cos: phase.cos(),
            phase_sin: phase.sin(),
            build: hash(phase * 4.13 + 0.37),
            fireball,
            column,
            skirt,
        }
    }

    /// Whether these are `b`'s.
    fn of(&self, b: &Blast) -> bool {
        self.phase == b.phase && self.shape == b.shape
    }
}

/// A shell's mark on a container: a sooty dent with a hot heart.
#[derive(Clone, Copy, Debug, Default)]
struct WallMark {
    /// Its decal's placement, standing on the wall's face, which a mark keeps for life.
    world: Mat4,
    /// The wall's color, linear.
    color: [f32; 3],
    age: f64,
    phase: f64,
}

impl Blast {
    /// How far (m) a burst in a room is drawn up off the ground: its fireball is
    /// built about the ground at its small scale, which put it at the wall's foot.
    fn enclosed_lift(&self) -> f64 {
        if self.enclosed {
            (self.y - ENCLOSED_FIRE_MIDDLE * self.scale).max(0.0)
        } else {
            0.0
        }
    }

    fn look(&self) -> Look {
        match self.kind {
            Kind::Tank | Kind::Burnout => TANK_BLASTS[self.variant],
            Kind::Barrel => BARREL_BLASTS[self.variant],
            _ => BLAST,
        }
    }

    fn lifetime(&self) -> f64 {
        match self.kind {
            Kind::Wood(WoodDust::Hit) => WOOD_HIT_LIFETIME,
            Kind::Wood(WoodDust::Burst) => WOOD_BURST_LIFETIME,
            Kind::Burnout => BURNOUT_LIFETIME,
            Kind::Collapse => COLLAPSE_LIFETIME,
            Kind::HouseFall => HOUSE_DUST_LIFETIME,
            Kind::Hit(Struck::Stone) => STONE_HIT_LIFETIME,
            Kind::Hit(Struck::Steel) => HIT_LIFETIME,
            Kind::Hit(Struck::Sheet) => SHEET_HIT_LIFETIME,
            Kind::Hit(Struck::Siding | Struck::Breach) => SIDING_HIT_LIFETIME,
            Kind::Hit(Struck::Rubble) => RUBBLE_HIT_LIFETIME,
            Kind::Landing => LANDING_LIFETIME,
            Kind::TowerCrash => COLLAPSE_LIFETIME,
            Kind::Blast | Kind::Tank | Kind::Barrel => self.look().lifetime,
        }
    }

    /// How brightly the blast lights its surroundings `t` seconds in: the
    /// flash's spike, then the flickering fireball until it burns out.
    fn fire_light(&self, t: f64, look: &Look) -> f64 {
        // A short flash, then the fire's glow.
        let flash = (-t * BLAST_FLASH_DECAY).exp();
        let fire = burning(fire_heat(t, COOLING / look.fire_life));
        let flicker = BLAST_FIRE_LIGHT_MEAN
            + BLAST_FIRE_LIGHT_WAVER
                * (t * 37.0 + self.phase * 5.0).sin()
                * (t * 23.0 + self.phase).sin();
        BLAST_FLASH * flash + 0.6 * fire * flicker
    }
}

#[derive(Clone, Copy, Debug, Default)]
struct Scorch {
    /// Its decal's placement on the ground, which a scorch keeps for life.
    world: Mat4,
    age: f64,
    phase: f64,
    /// The ground's dust, for the rim of dirt the blast threw out; a powder
    /// stain's own powder.
    dust: [f64; 3],
    /// The decal's look: a blast's scorch, or the powder a concrete hit spills.
    kind: f32,
}

fn linear(hex: u32) -> [f64; 3] {
    hex_to_linear(hex).map(f64::from)
}

/// The ground's dust as a blast lifts it: hung in the air it greys and darkens, where
/// the lanes' ochre at full strength read as mustard clouds over the cobbles.
fn blast_dust(ground: Ground, x: f64, z: f64) -> [f64; 3] {
    let dust = ground.dust(x, z);
    let grey = 0.2126 * dust[0] + 0.7152 * dust[1] + 0.0722 * dust[2];
    scaled(mixed(dust, [grey; 3], LIFTED_MUTING), LIFTED_SHADE)
}

fn scaled(color: [f64; 3], factor: f64) -> [f64; 3] {
    color.map(|c| c * factor)
}

fn mixed(a: [f64; 3], b: [f64; 3], t: f64) -> [f64; 3] {
    [0, 1, 2].map(|i| a[i] + (b[i] - a[i]) * t)
}

/// A burst drum's spilled fuel: a pool of low flame on the ground where it stood,
/// catching just after the fireball and guttering out, with its glow.
fn fuel_fire(b: &Blast, t: f64, lifetime: f64, streaks: &mut PoolBuffer) -> f64 {
    let fire = smoothstep(t, FUEL_FIRE[0], FUEL_FIRE[0] + 0.2)
        * (1.0 - smoothstep(t, FUEL_FIRE[1], lifetime * 0.95));
    if fire <= 0.01 {
        return 0.0;
    }
    let s = b.scale as f32;
    let up = Vec3::new(WIND[0] as f32 * 0.25, 1.0, WIND[1] as f32 * 0.25).normalize();
    for (j, [width, height]) in FUEL_FLAMES.into_iter().enumerate() {
        let jf = j as f64;
        // One rate for every flame, each with its own phase.
        let breathe = (t * 7.0 + b.phase * 3.0 + jf * 2.1).sin() as f32;
        flame(
            streaks,
            Vec3::new(b.x as f32, FUEL_FIRE_ROOT, b.z as f32),
            (up + Vec3::new(0.08 * breathe, 0.0, -0.05 * breathe)).normalize(),
            width as f32 * s,
            height as f32 * s * (0.92 + 0.08 * breathe) * (0.5 + 0.5 * fire as f32),
            (b.phase * 0.17 + jf * 0.23).fract() as f32,
            [1.05, 1.0, 1.0, (fire * 0.65) as f32],
        );
    }
    fire
}

/// A plain blast's scale from its event's radius: a shell's interception stays a
/// pop, a rocket or a mine a fist of fire no bigger than a tank's own death.
pub fn blast_scale(size: f64) -> f64 {
    (size / 5.2).clamp(0.55, 1.1)
}

/// `1 - e^(-rate·age)`: fast at first, settling toward 1.
fn settle(age: f64, rate: f64) -> f64 {
    1.0 - (-age * rate).exp()
}

/// A repeatable 0..1 value for a puff, so every puff of a blast differs in size,
/// timing and reach without drawing cosmetic randomness each frame.
fn hash(value: f64) -> f64 {
    ((value * 12.9898 + 78.233).sin() * 43_758.545_3)
        .fract()
        .abs()
}

/// How hot a fireball puff burns `age` seconds in, with `rate` its cooling.
fn fire_heat(age: f64, rate: f64) -> f64 {
    FIRE_HEAT * (-age * rate).exp()
}

/// 1 while a puff at `heat` burns, falling to 0 as it burns out.
fn burning(heat: f64) -> f64 {
    smoothstep(heat, BURN_OUT[0], BURN_OUT[1])
}

/// One puff's look for the puff shader.
#[derive(Clone, Copy, Debug)]
struct Puff {
    position: [f64; 3],
    size: f64,
    color: [f64; 3],
    opacity: f64,
    seed: f64,
    heat: f64,
    erosion: f64,
    softness: f64,
    /// Fire below lighting the smoke's underside (0..1).
    underglow: f64,
}

/// The puff shader's underglow levels, packed above the seed's fraction.
const UNDERGLOW_LEVELS: f64 = 15.0;

/// Push a puff record into `pool` (`puff.wgsl`).
fn push_puff(pool: &mut PoolBuffer, puff: Puff) {
    push_stretched_puff(pool, puff, 1.0);
}

/// Push a puff `stretch` times as tall as a plain one: a jet of fire or a
/// lobe flattened as it bursts out.
fn push_stretched_puff(pool: &mut PoolBuffer, puff: Puff, stretch: f64) {
    push_shaped_puff(pool, puff, 1.0, stretch);
}

/// Push a puff the wind has drawn out to `draw` times its width and flattened by as
/// much, so it covers no more of the screen: dust and gunsmoke lying low.
fn push_drawn_puff(pool: &mut PoolBuffer, puff: Puff, draw: f64) {
    push_shaped_puff(pool, puff, draw, 1.0 / draw);
}

fn push_shaped_puff(pool: &mut PoolBuffer, puff: Puff, width: f64, height: f64) {
    if puff.size <= 0.0 || puff.opacity <= 0.003 {
        return;
    }
    // Billboards ignore rotation, so the pose is translation × scale only.
    let world = Mat4::from_scale_rotation_translation(
        Vec3::new(
            (puff.size * width) as f32,
            (puff.size * PUFF_HEIGHT * height) as f32,
            puff.size as f32,
        ),
        glam::Quat::IDENTITY,
        Vec3::new(
            puff.position[0] as f32,
            puff.position[1] as f32,
            puff.position[2] as f32,
        ),
    );
    let [r, g, b] = puff.color.map(|c| c as f32);
    pool.push(record(
        world,
        [r, g, b, puff.opacity.min(1.0) as f32],
        [
            (puff.seed.fract().abs() + (puff.underglow.clamp(0.0, 1.0) * UNDERGLOW_LEVELS).round())
                as f32,
            puff.heat as f32,
            puff.erosion.clamp(0.0, 1.0) as f32,
            puff.softness as f32,
        ],
    ));
}

/// Pooled blasts and scorches; `puffs` and `rings` are rebuilt each update, and
/// other effects append their own puffs after it.
#[derive(Clone, Debug)]
pub struct ExplosionEffects {
    blasts: [Blast; MAX_EXPLOSIONS],
    cursor: usize,
    tank_sequence: usize,
    barrel_sequence: usize,
    last_shape: usize,
    scorches: [Scorch; MAX_SCORCHES],
    scorch_count: usize,
    scorch_cursor: usize,
    pub puffs: PoolBuffer,
    pub rings: PoolBuffer,
    /// Firelight on the ground, under the smoke: these blasts' and the burning wrecks'.
    pub ground_glows: PoolBuffer,
    /// The current map's spawn pads, which rings on or beside them ride over.
    pub pads: SpawnPadDecks,
    /// The current map's ground, for the dust blasts kick up.
    pub ground: Ground,
    /// The round's solid cover: what a shell struck, and what smoke rolls round.
    pub walls: Walls,
    marks: [WallMark; MAX_WALL_MARKS],
    mark_count: usize,
    mark_cursor: usize,
    /// Seconds of effect time, and the debris pieces that last raised landing
    /// dust (id, when), so a piece settling or resting does not keep puffing.
    clock: f64,
    landings: [(u32, f64); LANDING_MEMORY],
    landing_cursor: usize,
    last_landing: f64,
}

impl Default for ExplosionEffects {
    fn default() -> Self {
        Self {
            blasts: [Blast::default(); MAX_EXPLOSIONS],
            cursor: 0,
            tank_sequence: 0,
            barrel_sequence: 0,
            last_shape: 0,
            scorches: [Scorch::default(); MAX_SCORCHES],
            scorch_count: 0,
            scorch_cursor: 0,
            puffs: PoolBuffer::new(super::PUFF_CAPACITY),
            rings: PoolBuffer::new(DECAL_CAPACITY),
            ground_glows: PoolBuffer::new(MAX_GROUND_GLOWS),
            pads: SpawnPadDecks::default(),
            ground: Ground::default(),
            walls: Walls::default(),
            marks: [WallMark::default(); MAX_WALL_MARKS],
            mark_count: 0,
            mark_cursor: 0,
            clock: 0.0,
            landings: [(0, f64::NEG_INFINITY); LANDING_MEMORY],
            landing_cursor: 0,
            last_landing: f64::NEG_INFINITY,
        }
    }
}

impl ExplosionEffects {
    /// A piece of debris striking the ground or other debris (`DebrisImpact`):
    /// a hard landing raises the ground's dust under it, once per piece.
    pub fn landing(&mut self, event: &SimEvent) {
        let (Some(force), Some(height), Some(id)) = (event.force, event.height, event.id) else {
            return;
        };
        if height > LANDING_HEIGHT
            || force < LANDING_FORCE[0]
            || self.clock - self.last_landing < LANDING_GAP
            || self
                .landings
                .iter()
                .any(|&(piece, at)| piece == id && self.clock - at < LANDING_REPEAT)
        {
            return;
        }
        self.landings[self.landing_cursor] = (id, self.clock);
        self.landing_cursor = (self.landing_cursor + 1) % LANDING_MEMORY;
        self.last_landing = self.clock;
        let strength = (force / LANDING_FORCE[0]).ln() / (LANDING_FORCE[1] / LANDING_FORCE[0]).ln();
        self.dust_skirt(
            event.x,
            event.z,
            LANDING_DUST[0] + LANDING_DUST[1] * strength.clamp(0.0, 1.0),
            (f64::from(id) * 2.399).rem_euclid(TAU),
        );
    }

    /// A skirt of the ground's dust rolling out low from `(x, z)` at `scale`.
    fn dust_skirt(&mut self, x: f64, z: f64, scale: f64, phase: f64) {
        let dust = self.landing_dust(x, z);
        let blast = &mut self.blasts[self.cursor];
        self.cursor = (self.cursor + 1) % MAX_EXPLOSIONS;
        *blast = Blast {
            active: true,
            kind: Kind::Landing,
            x,
            z,
            scale,
            phase,
            tempo: 1.0,
            dust,
            ..Blast::default()
        };
    }

    /// The dust a piece landing at `(x, z)` raises: the ground's, or on and round a
    /// fallen cottage the wreck's own: crushed plaster and mortar with a little of
    /// the soil, muted and darkened, since the ground's dust (the lanes' ochre)
    /// thinning over the grass round a pile read as mustard-yellow blobs.
    fn landing_dust(&self, x: f64, z: f64) -> [f64; 3] {
        let ground = blast_dust(self.ground, x, z);
        if self.walls.in_ruin(x, z, RUIN_DUST_REACH) {
            let dust = mixed(linear(RUBBLE_DUST), ground, RUIN_DUST_SOIL);
            let grey = 0.2126 * dust[0] + 0.7152 * dust[1] + 0.0722 * dust[2];
            scaled(mixed(dust, [grey; 3], RUIN_DUST_MUTING), RUIN_DUST_SHADE)
        } else {
            ground
        }
    }

    pub fn event(&mut self, event: &SimEvent, random: &mut CosmeticRandom) {
        // The snap raises dust at the stump, the landing where the trunk fell.
        if matches!(event.kind, SimEventType::Destroy | SimEventType::Landing)
            && event.cover_kind == Some(CoverKind::Tree)
        {
            let phase = random.next_f64() * TAU;
            self.dust_skirt(event.x, event.z, TREE_SNAP_DUST, phase);
            return;
        }
        // A shell bursting inside a cottage: its dust bursts out of the hole it came in
        // by, back toward the gun; the fire stays in the room.
        if event.kind == SimEventType::Explosion
            && event.cover_kind == Some(CoverKind::House)
            && let Some(hole) = event.from
        {
            let mut out = SimEvent::at(SimEventType::Shatter, hole.x, hole.z);
            out.cover_kind = Some(CoverKind::House);
            out.height = Some(hole.y);
            out.from = Some(Point3::new(event.x, hole.y, event.z));
            self.event(&out, random);
        }
        let fire = matches!(event.kind, SimEventType::Explosion | SimEventType::Death);
        // A part broken out of a cottage's outer wall, a boarded window too, bursts out of
        // that face as a siding hit's does: thrown on with the shell its dust stayed in the
        // room, unseen under the roof. A shell breaks several parts at once: one burst.
        let breach = self.walls.breached(event);
        if let Some(strike) = breach
            && self.blasts.iter().any(|blast| {
                blast.active
                    && matches!(blast.kind, Kind::Hit(Struck::Siding | Struck::Breach))
                    && blast.age < BREACH_SECONDS
                    && (blast.x - f64::from(strike.point.x))
                        .hypot(blast.z - f64::from(strike.point.z))
                        < BREACH_APART
            })
        {
            return;
        }
        let wood = match (event.kind, event.cover_kind) {
            _ if breach.is_some() => None,
            (SimEventType::Impact, Some(CoverKind::Cargo))
            | (
                SimEventType::Shatter,
                Some(CoverKind::Cargo | CoverKind::Tower | CoverKind::House),
            ) => Some(WoodDust::Hit),
            (SimEventType::Destroy, Some(CoverKind::Cargo)) => Some(WoodDust::Burst),
            _ => None,
        };
        // A shell's hit on a tank (it names a height) or on hard cover (none):
        // a container's steel or stone, on the face nearest the impact.
        let strike = (event.kind == SimEventType::Impact
            && event.cover_kind.is_none()
            && event.height.is_none())
        .then(|| self.walls.strike(event.x, 1.0, event.z))
        .flatten()
        .or(breach);
        // A shell bursting in a fallen cottage's pile: a dull hit in its dust.
        let rubble =
            event.kind == SimEventType::Impact && event.cover_kind == Some(CoverKind::House);
        let struck = match event.kind {
            _ if breach.is_some() => Some(Struck::Breach),
            SimEventType::Impact if rubble => Some(Struck::Rubble),
            SimEventType::Impact if event.cover_kind.is_none() => Some(if event.height.is_some() {
                Struck::Steel
            } else {
                match strike.map(|strike| strike.material) {
                    Some(WallMaterial::Steel) => Struck::Sheet,
                    Some(WallMaterial::Siding) => Struck::Siding,
                    _ => Struck::Stone,
                }
            }),
            SimEventType::Ricochet => Some(Struck::Stone),
            _ => None,
        };
        // Barrels also emit an explosion; do not double their fireball/dust budget.
        if !fire
            && wood.is_none()
            && struck.is_none()
            && (event.kind != SimEventType::Destroy
                || matches!(event.cover_kind, Some(CoverKind::Tree | CoverKind::Drum)))
        {
            return;
        }
        let size = event.size.unwrap_or(3.0);
        let tank = event.kind == SimEventType::Death;
        let barrel =
            event.kind == SimEventType::Explosion && event.cover_kind == Some(CoverKind::Drum);
        let kind = if let Some(wood) = wood {
            Kind::Wood(wood)
        } else if let Some(struck) = struck {
            Kind::Hit(struck)
        } else if tank && event.death_style == Some(DeathStyle::Burnout) {
            Kind::Burnout
        } else if tank {
            Kind::Tank
        } else if barrel {
            Kind::Barrel
        } else if fire {
            Kind::Blast
        } else if event.cover_kind == Some(CoverKind::House) {
            Kind::HouseFall
        } else if event.cover_kind == Some(CoverKind::Tower) {
            Kind::TowerCrash
        } else {
            Kind::Collapse
        };
        let blast = &mut self.blasts[self.cursor];
        self.cursor = (self.cursor + 1) % MAX_EXPLOSIONS;
        *blast = Blast {
            active: true,
            kind,
            x: event.x,
            z: event.z,
            dust: blast_dust(self.ground, event.x, event.z),
            enclosed: event.kind == SimEventType::Explosion
                && event.cover_kind == Some(CoverKind::House),
            ..Blast::default()
        };
        blast.variant = if tank {
            self.tank_sequence += 1;
            (self.tank_sequence - 1) % TANK_BLASTS.len()
        } else if barrel {
            self.barrel_sequence += 1;
            (self.barrel_sequence - 1) % BARREL_BLASTS.len()
        } else {
            0
        };
        // Cosmetic draw order: tempo, scale, barrel scale, phase.
        blast.tempo = if tank || barrel {
            0.9 + random.next_f64() * 0.2
        } else {
            1.0
        };
        // Kills are the hero blasts; ordnance stays compact so the scale reads
        // from a shell's interception up to a drum.
        blast.scale = if tank {
            (size / 3.0) * (1.0 + random.next_f64() * 0.15)
        } else {
            blast_scale(size)
        };
        if barrel {
            blast.scale *= 0.74 + random.next_f64() * 0.1;
        }
        // A shell's burst in a room stays in the room, at the height it went off, drawn
        // a little back toward the hole it came in by, clear of a wall it struck from
        // inside, whose face its fire would show through.
        // Against a house's wall it burns out from the face, clear of the eave that hid
        // most of it from the overhead camera.
        if kind == Kind::Blast
            && !blast.enclosed
            && let Some(face) = self.walls.strike(event.x, HIT_HEIGHT, event.z)
            && face.material == WallMaterial::Siding
        {
            blast.x += f64::from(face.normal.x * EAVE_CLEARANCE);
            blast.z += f64::from(face.normal.z * EAVE_CLEARANCE);
            blast.under_eaves = true;
        }
        if blast.enclosed {
            blast.scale = ENCLOSED_SCALE;
            blast.y = event.height.unwrap_or(1.0);
            if let Some(hole) = event.from {
                let (dx, dz) = (hole.x - event.x, hole.z - event.z);
                let length = dx.hypot(dz);
                if length > 1e-6 {
                    let back = (length * 0.5).min(ENCLOSED_SETBACK);
                    blast.x += dx / length * back;
                    blast.z += dz / length * back;
                    blast.room = Some(([dx / length, dz / length], length - back));
                }
            }
        }
        // Timber and a tower going down raise more dust than a shell's pop.
        if kind == Kind::Collapse {
            blast.scale *= COLLAPSE_DUST;
        }
        blast.phase = random.next_f64() * TAU;
        if fire {
            // A different eruption from the last one.
            let step = 1 + (random.next_f64() * (SHAPES.len() - 1) as f64) as usize;
            self.last_shape = (self.last_shape + step) % SHAPES.len();
            blast.shape = self.last_shape;
        }
        let mut wall_mark = None;
        if let Kind::Hit(_) = kind {
            blast.scale = 1.0;
            blast.y = event.height.unwrap_or(1.0);
            if let Some(from) = event.from {
                let (dx, dz) = (from.x - event.x, from.z - event.z);
                let length = dx.hypot(dz);
                if length > 1e-6 {
                    blast.direction = [dx / length, dz / length];
                }
            }
            // A hard wall's hit bursts out of the face it struck, and marks it.
            if let Some(strike) = strike {
                blast.x = f64::from(strike.point.x);
                blast.z = f64::from(strike.point.z);
                blast.y = f64::from(strike.point.y);
                blast.direction = [f64::from(strike.normal.x), f64::from(strike.normal.z)];
                // The dust is the wall's own: grey concrete grit, not the ground's.
                blast.dust = match strike.material {
                    WallMaterial::Steel => mixed(linear(strike.color), linear(GRIT), 0.45),
                    // In the quarry the walls are the ground's own sandstone, whose
                    // dust is rusty, not concrete's grey.
                    WallMaterial::Stone if self.ground == Ground::Quarry => {
                        mixed(linear(strike.color), blast.dust, 0.6)
                    }
                    WallMaterial::Stone => {
                        mixed(linear(strike.color), linear(CONCRETE_POWDER), 0.75)
                    }
                    // Pale plaster and lath dust with a little of the paint in it,
                    // never the ground's brown, which read as a second fireball.
                    WallMaterial::Siding => scaled(
                        mixed(linear(strike.color), linear(PLASTER_DUST), SIDING_PLASTER),
                        SIDING_DUST_SHADE,
                    ),
                };
                wall_mark = Some((strike, blast.phase, blast.dust));
            }
            if rubble {
                // A bigger, taller burst off a pile than off a wall face.
                blast.scale = RUBBLE_HIT_SCALE;
                // Plaster, lath and paint dust off the pile, not the ground's.
                let paint = event.color.unwrap_or(PLASTER_DUST);
                blast.dust = scaled(
                    mixed(linear(paint), linear(PLASTER_DUST), SIDING_PLASTER),
                    SIDING_DUST_SHADE,
                );
            }
        }
        if let Some(wood) = wood {
            let (y, direction) = match wood {
                WoodDust::Hit => (
                    event.height.unwrap_or(HIT_HEIGHT),
                    // A struck face puffs back toward the gun; a burst board's dust
                    // flies on with the shell.
                    event.from.map(|from| {
                        let back = [from.x - event.x, from.z - event.z];
                        if event.kind == SimEventType::Shatter {
                            back.map(|v| -v)
                        } else {
                            back
                        }
                    }),
                ),
                WoodDust::Burst => (
                    event.height.unwrap_or(CRATE_HEIGHT),
                    event.from.map(|from| [event.x - from.x, event.z - from.z]),
                ),
            };
            blast.y = y;
            blast.scale = match wood {
                WoodDust::Hit => 1.0,
                WoodDust::Burst => (y / CRATE_HEIGHT).clamp(0.8, 1.3),
            };
            if let Some([dx, dz]) = direction {
                let length = dx.hypot(dz);
                if length > 1e-6 {
                    blast.direction = [dx / length, dz / length];
                }
            }
        }
        let footprint =
            (kind == Kind::HouseFall).then_some((blast.x, blast.z, blast.phase, blast.dust));
        let scuff =
            (kind == Kind::TowerCrash).then_some((blast.x, blast.z, blast.phase, blast.dust));
        // Fiery blasts char the ground where they went off.
        let scorch = match kind {
            // The floor boards cover the ground a blast in a room would char.
            Kind::Blast if blast.enclosed => None,
            Kind::Blast => Some(6.8),
            Kind::Barrel => Some(8.0),
            Kind::Tank => Some(9.6),
            Kind::Burnout => Some(7.0),
            _ => None,
        };
        if let Some(diameter) = scorch {
            let (x, z, phase, dust) = (blast.x, blast.z, blast.phase, blast.dust);
            let diameter = diameter * blast.scale;
            self.stain(x, z, diameter, phase, dust, SCORCH);
        }
        if let Some((x, z, phase, ground)) = footprint {
            self.house_footprint(x, z, phase, ground);
        }
        if let Some((x, z, phase, ground)) = scuff {
            self.tower_scuff(x, z, phase, ground);
        }
        if let Some((strike, phase, powder)) = wall_mark {
            // Crushed concrete spills pale powder on the ground at the wall's foot. The
            // quarry's rocks stand in banked sand, which would bury part of a flat stain
            // and cut it along a line.
            if strike.material == WallMaterial::Stone && self.ground != Ground::Quarry {
                let out = POWDER_REACH + 0.5 * hash(phase);
                self.stain(
                    f64::from(strike.point.x + strike.normal.x * out as f32),
                    f64::from(strike.point.z + strike.normal.z * out as f32),
                    POWDER_SIZE * (0.8 + 0.4 * hash(phase * 1.7)),
                    phase,
                    powder,
                    POWDER,
                );
            }
            if strike.marked {
                self.mark(strike, phase);
            }
        }
    }

    /// The dust and churned earth a cottage's collapse leaves round its footprint:
    /// a dark stain of soil and rubble under the heap, and lobes of pale plaster
    /// dust where the walls fell and the surge rolled out, feathered into the
    /// ground and lasting as long as a scorch.
    fn house_footprint(&mut self, x: f64, z: f64, phase: f64, ground: [f64; 3]) {
        let plaster = linear(PLASTER_DUST);
        let (churn, apart) = FOOTPRINT_CHURN;
        for side in [-0.5, 0.5] {
            self.stain(
                x + phase.cos() * apart * side,
                z + phase.sin() * apart * side,
                churn,
                phase + side,
                scaled(ground, 0.45),
                POWDER,
            );
        }
        for k in 0..FOOTPRINT_LOBES {
            let kf = k as f64;
            let angle =
                phase * 1.3 + kf * TAU / FOOTPRINT_LOBES as f64 + (hash(phase + kf) - 0.5) * 0.6;
            let reach = FOOTPRINT_REACH * (0.85 + 0.3 * hash(phase * 1.7 + kf * 0.9));
            let diameter = FOOTPRINT_LOBE * (0.8 + 0.4 * hash(phase * 2.3 + kf * 1.3));
            self.stain(
                x + angle.cos() * reach,
                z + angle.sin() * reach,
                diameter,
                phase + kf * 0.37,
                scaled(plaster, 1.08 - 0.12 * hash(phase * 0.7 + kf)),
                POWDER,
            );
        }
    }

    /// Where a watchtower's top crashed down: the ground scuffed and churned dark in a
    /// patch the length of the wreck, strewn with pale splinter dust that stays once
    /// the ruin has cleared.
    fn tower_scuff(&mut self, x: f64, z: f64, phase: f64, ground: [f64; 3]) {
        let (size, apart) = TOWER_SCUFF;
        for side in [-1.0, 0.0, 1.0] {
            self.stain(
                x + phase.cos() * apart * side,
                z + phase.sin() * apart * side,
                size * (0.85 + 0.3 * hash(phase + side)),
                phase + side,
                scaled(ground, 0.38),
                POWDER,
            );
        }
        let timber = linear(TOWER_SPLINTERS);
        for k in 0..TOWER_SPLINTER_PATCHES {
            let kf = k as f64;
            let angle = phase * 1.7 + kf * TAU / TOWER_SPLINTER_PATCHES as f64;
            let reach = apart * (0.6 + 0.9 * hash(phase * 1.3 + kf));
            self.stain(
                x + angle.cos() * reach,
                z + angle.sin() * reach,
                TOWER_SPLINTER_SIZE * (0.7 + 0.6 * hash(phase * 2.1 + kf)),
                phase + kf * 0.41,
                scaled(timber, 0.9 + 0.2 * hash(phase + kf * 1.9)),
                POWDER,
            );
        }
    }

    /// Leave a ground decal that lasts: a scorch or a powder stain.
    fn stain(&mut self, x: f64, z: f64, diameter: f64, phase: f64, dust: [f64; 3], kind: f32) {
        let y = self.pads.decal_height(x, z, diameter * 0.5, SCORCH_HEIGHT);
        let world = Mat4::from_translation(Vec3::new(x as f32, y as f32, z as f32))
            * Mat4::from_scale(Vec3::new(diameter as f32, 1.0, diameter as f32));
        self.scorches[self.scorch_cursor] = Scorch {
            world,
            age: 0.0,
            phase,
            dust,
            kind,
        };
        self.scorch_cursor = (self.scorch_cursor + 1) % MAX_SCORCHES;
        self.scorch_count = (self.scorch_count + 1).min(MAX_SCORCHES);
    }

    pub fn reset(&mut self) {
        for blast in &mut self.blasts {
            blast.active = false;
        }
        self.cursor = 0;
        self.landings = [(0, f64::NEG_INFINITY); LANDING_MEMORY];
        self.last_landing = f64::NEG_INFINITY;
        self.tank_sequence = 0;
        self.barrel_sequence = 0;
        self.scorch_count = 0;
        self.scorch_cursor = 0;
        self.mark_count = 0;
        self.mark_cursor = 0;
        self.walls.clear();
        self.puffs.clear();
        self.rings.clear();
        self.ground_glows.clear();
    }

    /// Offer every live blast's and hit's light to `lights`, which keeps the
    /// brightest.
    pub fn lights(&self, lights: &mut [Flash]) {
        for blast in self.blasts.iter().filter(|blast| blast.active) {
            let t = blast.age * blast.tempo;
            let s = blast.scale;
            let (intensity, height) = match blast.kind {
                Kind::Blast | Kind::Tank | Kind::Barrel => (
                    BLAST_LIGHT
                        * s
                        * blast.fire_light(t, &blast.look())
                        * if blast.enclosed { ENCLOSED_LIGHT } else { 1.0 },
                    LIGHT_HEIGHT * s
                        + LIGHT_LIFT
                        + blast.enclosed_lift()
                        + if blast.under_eaves {
                            EAVE_LIGHT_LIFT
                        } else {
                            0.0
                        },
                ),
                Kind::Burnout => (
                    BLAST_LIGHT * BURNOUT_FIRE_SCALE * s * blast.fire_light(t, &blast.look()),
                    LIGHT_HEIGHT * s * BURNOUT_FIRE_SCALE + LIGHT_LIFT,
                ),
                Kind::Hit(Struck::Breach) => continue,
                Kind::Hit(_) => (HIT_LIGHT * (-t * HIT_LIGHT_DECAY).exp(), blast.y + 0.6),
                _ => continue,
            };
            if !super::light_admitted(lights, intensity as f32) {
                continue;
            }
            let position = Vec3::new(blast.x as f32, height as f32, blast.z as f32);
            super::offer_light(
                lights,
                Flash {
                    position,
                    intensity: intensity as f32,
                    color: if t < 0.07 {
                        FLASH_LIGHT_COLOR
                    } else {
                        FIRE_LIGHT_COLOR
                    },
                    point: matches!(blast.kind, Kind::Hit(_)),
                    blocker: self.walls.light_blocker(position),
                },
            );
        }
    }

    /// Live blasts, for tests and stats.
    pub fn active(&self) -> usize {
        self.blasts.iter().filter(|blast| blast.active).count()
    }

    /// Scorches still on the ground.
    pub fn scorches(&self) -> usize {
        self.scorch_count
    }

    /// Age every blast and scorch and rebuild the puffs and decals; flash cores
    /// go into `streaks`, the additive pool.
    pub fn update(&mut self, dt: f64, streaks: &mut PoolBuffer) {
        self.clock += dt.max(0.0);
        self.puffs.clear();
        self.rings.clear();
        self.ground_glows.clear();
        self.scorch_decals(dt);
        self.wall_marks(dt);
        for index in 0..MAX_EXPLOSIONS {
            let mut blast = self.blasts[index];
            if blast.active {
                self.advance(&mut blast, dt, streaks);
                self.blasts[index] = blast;
            }
        }
    }

    fn scorch_decals(&mut self, dt: f64) {
        // Oldest first, so younger scorches draw over older ones.
        let first = (self.scorch_cursor + MAX_SCORCHES - self.scorch_count) % MAX_SCORCHES;
        let mut expired = 0;
        for i in 0..self.scorch_count {
            let scorch = &mut self.scorches[(first + i) % MAX_SCORCHES];
            scorch.age += dt.max(0.0);
            if scorch.age >= SCORCH_LIFETIME {
                expired += 1;
                continue;
            }
            let strength = 1.0 - smoothstep(scorch.age, SCORCH_LIFETIME * 0.55, SCORCH_LIFETIME);
            let appear = smoothstep(scorch.age, 0.0, 0.08);
            let [r, g, b] = scorch.dust.map(|c| c as f32);
            self.rings.push(record(
                scorch.world,
                [r, g, b, 1.0],
                [
                    scorch.age as f32,
                    scorch.phase as f32,
                    scorch.kind,
                    (strength * appear) as f32,
                ],
            ));
        }
        // Expired scorches are always the oldest ones.
        self.scorch_count -= expired;
    }

    /// Leave a shell's mark where it struck a container.
    fn mark(&mut self, strike: Strike, phase: f64) {
        let diameter = (WALL_MARK_SIZE as f32).min(strike.room * 2.3);
        if diameter < 0.2 {
            return;
        }
        self.marks[self.mark_cursor] = WallMark {
            world: Mat4::from_scale_rotation_translation(
                Vec3::new(diameter, 1.0, diameter),
                glam::Quat::from_rotation_arc(Vec3::Y, strike.normal),
                strike.point + strike.normal * WALL_MARK_STANDOFF,
            ),
            color: hex_to_linear(strike.color),
            age: 0.0,
            phase,
        };
        self.mark_cursor = (self.mark_cursor + 1) % MAX_WALL_MARKS;
        self.mark_count = (self.mark_count + 1).min(MAX_WALL_MARKS);
    }

    /// Every wall mark, as a decal standing on its face, oldest first; the tint is
    /// the container's own paint.
    fn wall_marks(&mut self, dt: f64) {
        let first = (self.mark_cursor + MAX_WALL_MARKS - self.mark_count) % MAX_WALL_MARKS;
        let mut expired = 0;
        for i in 0..self.mark_count {
            let mark = &mut self.marks[(first + i) % MAX_WALL_MARKS];
            mark.age += dt.max(0.0);
            if mark.age >= WALL_MARK_LIFETIME {
                expired += 1;
                continue;
            }
            let strength = 1.0 - smoothstep(mark.age, WALL_MARK_LIFETIME * 0.6, WALL_MARK_LIFETIME);
            let appear = smoothstep(mark.age, 0.0, 0.04);
            let [r, g, b] = mark.color;
            self.rings.push(record(
                mark.world,
                [r, g, b, 1.0],
                [
                    mark.age as f32,
                    mark.phase as f32,
                    STEEL_MARK,
                    (strength * appear) as f32,
                ],
            ));
        }
        self.mark_count -= expired;
    }

    /// Wall marks on containers, for tests.
    pub fn wall_mark_count(&self) -> usize {
        self.mark_count
    }

    fn puff(&mut self, puff: Puff) {
        push_puff(&mut self.puffs, puff);
    }

    fn advance(&mut self, b: &mut Blast, dt: f64, streaks: &mut PoolBuffer) {
        b.age += dt.max(0.0);
        let look = b.look();
        let lifetime = b.lifetime();
        let t = b.age * b.tempo;
        if t >= lifetime {
            b.active = false;
            return;
        }
        if !b.draws.of(b) {
            b.draws = BlastDraws::new(b);
        }
        match b.kind {
            Kind::Wood(wood) => self.wood_dust(b, wood, t, lifetime),
            Kind::Hit(struck) => self.hit(b, struck, t, streaks),
            Kind::Burnout => {
                // The ammunition goes inside the hull: a smaller fireball bursts
                // out of its seams and hatches, lighting the ground, and the
                // hull smokes on.
                let mut inner = *b;
                inner.scale *= BURNOUT_FIRE_SCALE;
                self.ground_glow(&inner, t, &look);
                self.skirt(&inner, t, b.dust);
                self.fireball(&inner, t, &look, linear(TANK_SMOKE), streaks);
                self.burnout(b, t);
                self.burnout_flare(b, t);
                self.ring(b, t, inner.scale);
            }
            Kind::Landing => self.skirt(b, t, scaled(b.dust, 1.05)),
            Kind::TowerCrash => {
                // The ground's earth with the timber's tan in it, lit the same from
                // every side: no dark column standing over the wreck.
                let dust = mixed(b.dust, linear(TOWER_DUST), 0.5);
                self.skirt(b, t, dust);
                let mut wider = *b;
                wider.scale *= TOWER_CRASH_SPREAD;
                wider.phase += 1.3;
                self.skirt(&wider, t - 0.15, scaled(dust, 1.08));
                self.haze(b, t, lifetime, scaled(dust, 1.12));
            }
            Kind::Collapse => {
                let dust = linear(DUST);
                self.haze(b, t, lifetime, dust);
                self.skirt(b, t, mixed(b.dust, dust, 0.5));
                self.column(b, t, lifetime, &BLAST, scaled(dust, 1.1), false);
                self.ring(b, t, b.scale);
            }
            Kind::HouseFall => {
                // Crushed plaster, mortar and soot off the walls, greyer and darker
                // than the siding, with the ground's earth in it: the cloud shapes
                // the collapse instead of melting into the walls' cream.
                let dust = mixed(b.dust, linear(RUBBLE_DUST), 0.75);
                self.skirt(b, t, dust);
                self.house_dust(b, t, dust);
                if t > HOUSE_IMPACT {
                    self.ring(b, t - HOUSE_IMPACT, b.scale);
                }
            }
            Kind::Blast | Kind::Tank | Kind::Barrel => {
                let smoke = linear(look.smoke);
                // No sitting haze: the column carries the smoke up and away,
                // and a broad faint disc over the ground read as a flat decal.
                // Inside a cottage the walls and roof hold the ground's dust and the
                // column in; only the flash in the room and what bursts out of the
                // hole show.
                if !b.enclosed {
                    self.ground_glow(b, t, &look);
                    self.skirt(b, t, b.dust);
                    self.column(b, t, lifetime, &look, smoke, true);
                }
                if b.kind == Kind::Tank {
                    self.turret_jet(b, t, smoke);
                }
                if b.kind == Kind::Barrel {
                    let fire = fuel_fire(b, t, lifetime, streaks);
                    self.fuel_glow(b, fire);
                    self.fuel_smoke(b, t, lifetime, smoke);
                    self.fuel_plume(b, t, lifetime, smoke);
                }
                self.fireball(b, t, &look, smoke, streaks);
                let s = b.scale;
                let flash_height = if b.kind == Kind::Tank {
                    HULL_FLASH_HEIGHT
                } else {
                    FLASH_HEIGHT
                };
                let center = Vec3::new(
                    b.x as f32,
                    (flash_height * s + b.enclosed_lift()) as f32,
                    b.z as f32,
                );
                // A burst in a room draws no flash sprite: a camera-facing glow wider
                // than the room's depth showed past the cottage's corner, outside.
                if t < BLOOM_SECONDS && !b.enclosed {
                    let k = t / BLOOM_SECONDS;
                    let [r, g, bl] = BLOOM_COLOR;
                    glow(
                        streaks,
                        center,
                        (BLOOM_SIZE * s * (0.7 + 0.5 * k)) as f32,
                        [r, g, bl, ((1.0 - k) * (1.0 - k) * 0.3) as f32],
                    );
                }
                if t < FLASH_SECONDS && !b.enclosed {
                    let k = t / FLASH_SECONDS;
                    let [r, g, bl] = FLASH_COLOR;
                    glow(
                        streaks,
                        center,
                        (FLASH_SIZE * s * (0.7 + 0.5 * k)) as f32,
                        [r, g, bl, ((1.0 - k) * (1.0 - k).sqrt() * 0.9) as f32],
                    );
                }
                // The room's floor and walls hold the shock and the ring on the ground.
                if !b.enclosed {
                    self.shock(b, t, b.scale);
                    self.ring(b, t, b.scale);
                }
            }
        }
    }

    /// The fire's light on the ground around it: pale and brightest in the flash, then
    /// the fire's own orange, gone as the fireball burns out.
    fn ground_glow(&mut self, b: &Blast, t: f64, look: &Look) {
        let strength = b.fire_light(t, look);
        if strength <= 0.01 {
            return;
        }
        let diameter = (GROUND_GLOW_SIZE * b.scale * look.fire_size).min(GROUND_GLOW_MAX_SIZE);
        let y = self
            .pads
            .decal_height(b.x, b.z, diameter * 0.5, RING_HEIGHT + 0.03);
        let flash = (-t * BLAST_FLASH_DECAY).exp() as f32;
        let light = [0, 1, 2]
            .map(|i| GROUND_GLOW_COLOR[i] + (GROUND_FLASH_COLOR[i] - GROUND_GLOW_COLOR[i]) * flash);
        let [r, g, bl] = light;
        ground_glow(
            &mut self.ground_glows,
            Vec3::new(b.x as f32, y as f32, b.z as f32),
            diameter as f32,
            [r, g, bl, strength.min(1.0) as f32],
        );
    }

    /// Spilled fuel burning at `fire` (0..1) lights the ground round its pool.
    fn fuel_glow(&mut self, b: &Blast, fire: f64) {
        if fire <= 0.0 {
            return;
        }
        let [r, g, bl] = GROUND_GLOW_COLOR;
        ground_glow(
            &mut self.ground_glows,
            Vec3::new(b.x as f32, FUEL_FIRE_ROOT, b.z as f32),
            (FUEL_GLOW_SIZE * b.scale) as f32,
            [r, g, bl, (FUEL_GLOW * fire) as f32],
        );
    }

    /// A broad, faint haze that settles over the blast and lingers, drifting.
    fn haze(&mut self, b: &Blast, t: f64, lifetime: f64, color: [f64; 3]) {
        let s = b.scale;
        for j in 0..2 {
            let age = t - 0.35 - j as f64 * 0.25;
            if age <= 0.0 {
                continue;
            }
            let angle = b.phase + PI * j as f64 + 0.8;
            let reach = (0.6 + 1.2 * settle(age, 1.2)) * s;
            self.puff(Puff {
                position: [
                    b.x + angle.cos() * reach + WIND[0] * age * 0.8,
                    (0.7 + 0.25 * age) * s,
                    b.z + angle.sin() * reach + WIND[1] * age * 0.8,
                ],
                size: (2.4 + 1.3 * age) * s,
                color,
                opacity: (age / 0.5).min(1.0)
                    * 0.1
                    * (1.0 - smoothstep(t, lifetime * 0.45, lifetime)),
                seed: b.phase * 0.37 + j as f64 * 0.21,
                heat: 0.0,
                erosion: smoothstep(t, lifetime * 0.3, lifetime) * 0.75,
                softness: 1.0,
                underglow: 0.0,
            });
        }
    }

    /// The ground's dust racing out low from under the blast: billows of
    /// different sizes and timing that roll out, spread and thin away.
    fn skirt(&mut self, b: &Blast, t: f64, color: [f64; 3]) {
        let s = b.scale;
        for (j, draw) in b.draws.skirt.iter().enumerate() {
            let jf = j as f64;
            let [r1, r2, r3] = draw.r;
            let age = t - r1 * 0.07;
            let end = 0.9 + 0.5 * r3;
            // Past its end the billow has thinned to nothing.
            if age <= 0.0 || age >= end {
                continue;
            }
            let reach = (0.9 + (1.9 + 2.4 * r3) * settle(age, 3.0 + 3.0 * r2)) * s;
            let size = (0.5 + 0.3 * r1 + (0.75 + 0.5 * r2) * age.sqrt()) * s;
            let puff = Puff {
                position: [
                    b.x + draw.cos * reach + WIND[0] * age * 0.9,
                    0.1 * s + size * 0.15 + SKIRT_LIFT * age,
                    b.z + draw.sin * reach + WIND[1] * age * 0.9,
                ],
                size,
                color: scaled(color, 0.8 + 0.25 * r2),
                opacity: (age / 0.05).min(1.0)
                    * (0.2 + 0.14 * r3)
                    * (1.0 - smoothstep(age, 0.25, end))
                    * (0.9 * s / size).clamp(0.35, 1.0),
                seed: b.phase * 0.53 + jf * 0.137,
                heat: 0.0,
                erosion: smoothstep(age, 0.2, end) * 0.55,
                softness: 0.8 + 0.2 * r1,
                underglow: 0.0,
            };
            push_drawn_puff(&mut self.puffs, puff, SKIRT_DRAWN + SKIRT_DRAW_RATE * age);
        }
    }

    /// The smoke rolling off the top of the fireball: puffs born small just
    /// above the fire that rise on its heat, swell, thin out and drift on the
    /// wind; `glows` lights their undersides with the fire while it burns.
    fn column(
        &mut self,
        b: &Blast,
        t: f64,
        lifetime: f64,
        look: &Look,
        smoke: [f64; 3],
        glows: bool,
    ) {
        let s = b.scale;
        let fire = if glows {
            burning(fire_heat(t, COOLING / look.fire_life))
        } else {
            0.0
        };
        // The burning hull goes on lighting the column's foot after the fireball.
        let embers = if glows {
            COLUMN_EMBERS * (1.0 - smoothstep(t, 0.8, 2.6))
        } else {
            0.0
        };
        let (phase_cos, phase_sin) = (b.draws.phase_cos, b.draws.phase_sin);
        for (j, draw) in b.draws.column.iter().enumerate() {
            let jf = j as f64;
            let [r1, r2, r3] = draw.r;
            let born = 0.085 + jf * 0.05 + r1 * 0.04;
            let age = t - born;
            let life = lifetime - born;
            // By 85% of its life the billow has thinned to nothing.
            if age <= 0.0 || age >= life * 0.85 {
                continue;
            }
            let spread = (0.25 + 0.95 * settle(age, 1.6)) * s * (0.55 + 0.6 * r3);
            let rise = look.smoke_rise * s.sqrt() * (0.7 + 0.5 * r2);
            let y = (1.3 + 0.5 * r1) * s
                + rise * settle(age, 0.8) / 0.8
                + 0.5 * SOOT_BUOYANCY * 0.5 * age * age;
            let carry = age * (0.6 + 0.3 * y);
            let size = (0.55 + 1.25 * age.sqrt()) * s * look.smoke_size * (0.8 + 0.4 * r2);
            // The same smoke spread over a bigger billow is thinner.
            let thin = (1.15 * s * look.smoke_size / size)
                .clamp(0.3, 1.0)
                .powf(0.8);
            self.puff(Puff {
                position: [
                    b.x + draw.cos * spread + WIND[0] * carry + phase_cos * age * look.drift * 0.4,
                    y,
                    b.z + draw.sin * spread + WIND[1] * carry + phase_sin * age * look.drift * 0.4,
                ],
                size,
                color: scaled(
                    smoke,
                    (0.85 + 0.2 * r3)
                        * (0.5 + 0.5 * smoothstep(age, 0.1, 1.1))
                        * (1.0 + SUNWARD_SHADE * (SUNWARD[0] * draw.cos + SUNWARD[1] * draw.sin)),
                ),
                // Thinning as it climbs, so the column frays out overhead rather
                // than standing as one dark mass.
                opacity: (age / 0.2).min(1.0)
                    * COLUMN_DENSITY
                    * thin
                    * (COLUMN_FOOT + (1.0 - COLUMN_FOOT) * smoothstep(y, 1.6 * s, 3.4 * s))
                    * (1.0 - 0.55 * smoothstep(y, 2.5 * s, 7.5 * s))
                    * (1.0 - smoothstep(age, life * 0.3, life * 0.85)),
                seed: b.phase * 0.71 + jf * 0.173,
                heat: 0.0,
                erosion: smoothstep(age, life * 0.25, life) * 0.85,
                softness: 0.32 + 0.22 * r1,
                underglow: fire.max(embers) * (1.0 - smoothstep(age, 0.3, 1.5)),
            });
        }
    }

    /// The fireball: lobes of white-hot fire burst out of the source within a few
    /// frames, a vehicle's out of its hull's seams and hatches round its middle so
    /// the hull stays in sight, and fly out and up. Each lobe cools from its rim
    /// through orange and deep red into the soot it carries, so a dark sooty rim
    /// takes over within a third of a second while the hearts burn on a beat
    /// longer. A few small licks tear off the top, climb away and burn out. The soot
    /// then climbs on its own heat, each lobe at its own rate so the cloud tears apart
    /// as it rises, swells, pales and thins on the wind: the blast leaves rising wisps, never a sitting ball.
    fn fireball(
        &mut self,
        b: &Blast,
        t: f64,
        look: &Look,
        smoke: [f64; 3],
        streaks: &mut PoolBuffer,
    ) {
        let s = b.scale;
        let shape = SHAPES[b.shape % SHAPES.len()];
        let cooling = COOLING / look.fire_life;
        let vehicle = matches!(b.kind, Kind::Tank | Kind::Burnout);
        let (source, seam_height, hatch_height, [spread, lobe], column) = if vehicle {
            (
                HULL_SEAMS,
                HULL_SEAM_HEIGHT,
                HULL_HATCH_HEIGHT,
                [1.0, 1.0],
                shape.column * HULL_COLUMN,
            )
        } else {
            (
                GROUND_SEAMS,
                GROUND_SEAM_HEIGHT,
                GROUND_HATCH_HEIGHT,
                GROUND_LOBES,
                shape.column * GROUND_COLUMN,
            )
        };
        // A vehicle's soot thins sooner: it hung over the wreck as one grey mass.
        let (soot_veil, soot_seconds) = if vehicle { HULL_SOOT } else { GROUND_SOOT };
        // Every blast its own build: some squat and wide, some tall and narrow.
        let build = b.draws.build;
        let spread = spread * (0.78 + 0.44 * build);
        let column = column * (1.15 - 0.4 * build);
        let (phase_cos, phase_sin) = (b.draws.phase_cos, b.draws.phase_sin);
        for (j, draw) in b.draws.fireball.iter().enumerate() {
            let jf = j as f64;
            let [r1, r2, r3, r4] = draw.r;
            let late = j >= shape.late_from;
            let wait = match (late, vehicle) {
                (false, _) => 0.0,
                (true, false) => shape.late,
                (true, true) => shape.late * HULL_LATE,
            };
            let age = t - r1 * 0.035 - wait;
            // Once its soot has thinned to nothing (`gone` below) the lobe is spent. A
            // lick is too thin to leave much.
            let lick = j >= FIRE_PUFFS - FIRE_LICKS;
            let soot_end = if lick {
                LICK_SOOT
            } else {
                soot_seconds + 0.7 * r3
            };
            if age <= 0.0 || (age - look.fire_life * 0.5).max(0.0) >= soot_end {
                continue;
            }
            let seam = j < shape.seams;
            // Most of the way out within a tenth of a second.
            let out = settle(age, 22.0 + 10.0 * r2);
            // Seam lobes fan out over the eruption's arc; the middle ones keep the
            // golden angle (`BlastDraws`).
            let (reach, height, size) = if seam {
                let [least, span] = if vehicle { HULL_ROLL } else { [0.26, 0.46] };
                let reach =
                    source + (least + span * r3) * shape.reach * look.fire_spread * spread * out;
                let height = seam_height + 0.3 * r2 + 1.0 * shape.rise * out;
                // A few big lobes among smaller ones, all wide enough to meet their
                // neighbours: one rolling fireball, not a ring of pops.
                let size = 0.24 + (0.53 + 0.7 * r1 * r1) * out;
                let size = if vehicle {
                    size * (1.32 - HULL_ROLL_TAPER * r3)
                } else {
                    size
                };
                (reach, height, size)
            } else if lick {
                // Still climbing when the ball has stopped growing, and thinning out.
                let climb = (LICK_CLIMB[0] + LICK_CLIMB[1] * r2) * settle(age, 2.6) / 2.6;
                let reach = 0.2 + (0.4 + 0.9 * r3) * out;
                let size = 0.16 + (0.3 + 0.32 * r1) * out;
                (reach, hatch_height + 0.35 * column * out + climb, size)
            } else {
                let reach = 0.1 + 0.5 * r3 * out;
                let height = hatch_height + column * (1.0 + 1.3 * r3) * settle(age, 6.0 + 3.0 * r2);
                let size = 0.2 + (0.44 + 0.62 * r1 * r1) * out;
                (reach, height, size)
            };
            // White-hot for the flash's first frames, then the lobe's own cooling.
            // A vehicle's rim turns to soot first, so its ball blackens from outside in.
            let rim = if vehicle && seam {
                RIM_COOLING * r3
            } else {
                0.0
            };
            let heat = fire_heat(age, cooling * (0.72 + 0.6 * r4 + rim))
                + if late { 0.4 } else { 1.0 } * FLASH_HEAT * (-age / FLASH_HEAT_SECONDS).exp();
            let fire = burning(heat);
            // Soot rises on its own heat once the fire is out, each lobe at its own
            // rate, so the cloud tears apart into rising wisps.
            let soot_age = (age - look.fire_life * 0.5).max(0.0);
            let buoyancy = SOOT_BUOYANCY * (0.55 + 0.9 * r2);
            let climb = 0.5 * buoyancy * soot_age * soot_age;
            let lift =
                (height + look.fire_rise * age * 0.6) * s + climb * s.sqrt() + b.enclosed_lift();
            let reach = (reach + 0.35 * soot_age) * s;
            // The burning part shrinks back a little as it cools; the soot it
            // leaves keeps spreading.
            let size = size * lobe * (0.84 + 0.16 * fire) * s * look.fire_size * shape.size
                + (0.29 + 0.26 * r2) * soot_age * s.sqrt();
            let pale = smoothstep(soot_age, 0.1, 0.1 + SOOT_SECONDS);
            let carry = soot_age * soot_age * 0.5;
            let mut x =
                b.x + draw.cos * reach + phase_cos * age * look.drift * 0.5 + WIND[0] * carry;
            let mut z =
                b.z + draw.sin * reach + phase_sin * age * look.drift * 0.5 + WIND[1] * carry;
            // In a room, a lobe stays its whole size short of the wall the shell came in
            // through: a ball reaching past it bloomed on the outside of the siding.
            let mut size = size;
            if let Some(([ux, uz], wall)) = b.room {
                // Its card stands toward the eye and spans its radius each way
                // (`puff_vertex.wgsl`): seen at a slant through the hole, a card
                // nearer the wall than that drew over the siding beside it.
                size = size.min(ROOM_PUFF_SHARE * wall / CARD_REACH);
                let along = (x - b.x) * ux + (z - b.z) * uz;
                let limit = wall - size * CARD_REACH - ROOM_CLEARANCE;
                if along > limit {
                    x -= ux * (along - limit);
                    z -= uz * (along - limit);
                }
            }
            // Each outer lobe of the first burst starts from a white-hot point at the turret
            // ring; a late one's stood alone over the dark hull as a pale ball.
            if vehicle && seam && !late && age < SEAM_FLASH_SECONDS {
                let k = age / SEAM_FLASH_SECONDS;
                let [r, g, bl] = SEAM_FLASH_COLOR;
                glow(
                    streaks,
                    Vec3::new(x as f32, lift as f32, z as f32),
                    (SEAM_FLASH_SIZE * s * (0.6 + 0.6 * k)) as f32,
                    [r, g, bl, ((1.0 - k) * (1.0 - k) * 0.55) as f32],
                );
            }
            // Fire is dense; its soot is a veil that thins as it climbs and
            // spreads, never a sitting balloon.
            let veil = soot_veil + (0.98 - soot_veil) * fire;
            let gone = 1.0 - smoothstep(soot_age, 0.2, soot_end);
            // Jets up the middle burst tall, lobes out of the seams wide; both
            // round out as they turn to soot.
            let burst = match (seam, vehicle) {
                _ if lick => 1.45 + 0.35 * r4,
                (true, true) => 0.8 + 0.15 * r4,
                (true, false) => 1.0 + 0.2 * r4,
                (false, true) => 1.05 + 0.25 * r4,
                (false, false) => 1.0 + 0.2 * r4,
            };
            // Soot climbing on its own heat draws out into rising billows.
            let stretch = 1.0 + (burst - 1.0) * fire + 0.4 * smoothstep(soot_age, 0.15, 1.2);
            push_stretched_puff(
                &mut self.puffs,
                Puff {
                    position: [x, lift, z],
                    size,
                    color: scaled(smoke, 0.42 + 0.75 * pale),
                    opacity: (age / 0.015).min(1.0) * veil * gone,
                    seed: b.phase * 0.29 + jf * 0.311,
                    heat,
                    erosion: (smoothstep(soot_age, 0.0, 1.4 + 0.6 * r3) * 0.85)
                        .max(0.25 * (1.0 - fire)),
                    softness: (1.0 - fire) * (0.3 + 0.35 * pale),
                    underglow: (heat / 0.45).min(1.0) * 0.85,
                },
                stretch,
            );
        }
    }

    /// A tank's ammunition cooking off: a jet of fire shooting up from the turret
    /// ring, burning out as it climbs.
    fn turret_jet(&mut self, b: &Blast, t: f64, smoke: [f64; 3]) {
        let s = b.scale;
        for j in 0..3 {
            let jf = j as f64;
            let age = t - 0.05 - jf * 0.07;
            if age <= 0.0 {
                continue;
            }
            let heat = fire_heat(age, 4.5 + jf * 0.8);
            // Each gout leans its own way, climbs its own height and swells to
            // its own size, so the jet never reads as a stack of equal balls.
            let r1 = hash(b.phase * 1.21 + jf * 0.917);
            let r2 = hash(b.phase * 0.67 + jf * 1.733);
            let lean = b.phase + jf * 2.399;
            let off = (0.15 + 0.55 * r1) * jf.min(1.0);
            let stretch = 1.0 + JET_STRETCH * (-age / JET_ROUNDS_OUT).exp();
            push_stretched_puff(
                &mut self.puffs,
                Puff {
                    position: [
                        b.x + lean.cos() * off + WIND[0] * age * 0.6,
                        (1.2 + (3.2 + 3.0 * r2) * settle(age, 3.0) * (1.0 - 0.22 * jf)) * s,
                        b.z + lean.sin() * off + WIND[1] * age * 0.6,
                    ],
                    size: (0.4 + 0.35 * r1 + (0.6 + 0.5 * r2) * age.sqrt()) * s,
                    color: scaled(smoke, 0.7),
                    opacity: (age / 0.04).min(1.0) * 0.95 * burning(heat),
                    seed: b.phase * 0.43 + jf * 0.5,
                    heat,
                    erosion: (1.0 - smoothstep(heat, 0.3, 1.2)) * 0.8,
                    softness: 0.0,
                    underglow: 0.0,
                },
                stretch,
            );
        }
    }

    /// The spilled fuel's body of fire: balls of flame rolling up off the pool
    /// that cool into oily black smoke, so the drum's spot keeps burning after
    /// the fireball (in the puff slots a tank's turret jet would use).
    /// Black oily smoke the burning fuel feeds: a plume that climbs off the
    /// puddle, leans on the wind and pales and spreads as it rises, for as
    /// long as the fuel burns.
    fn fuel_plume(&mut self, b: &Blast, t: f64, lifetime: f64, smoke: [f64; 3]) {
        let fed = smoothstep(t, 0.5, 1.1) * (1.0 - smoothstep(t, FUEL_FIRE[1], lifetime));
        if fed <= 0.01 {
            return;
        }
        let s = b.scale;
        for j in 0..FUEL_PLUME {
            let jf = j as f64;
            // One rate for every puff, each with its own phase.
            let cycle = (t - 0.5) / FUEL_PLUME_CYCLE + jf / FUEL_PLUME as f64;
            if cycle < 0.0 {
                continue;
            }
            let a = cycle.fract();
            let lap = cycle.floor();
            let swirl = (lap * 2.3 + jf + b.phase * 3.0).sin() * (0.2 + 0.5 * a);
            let lean = a * a * FUEL_PLUME_CYCLE * 0.8;
            let size = (0.7 + 2.1 * a.powf(0.8)) * s;
            self.puff(Puff {
                position: [
                    b.x + WIND[0] * lean + swirl,
                    (0.6 + FUEL_PLUME_HEIGHT * a.powf(0.85)) * s,
                    b.z + WIND[1] * lean - swirl * 0.6,
                ],
                size,
                color: scaled(smoke, 0.5 + 0.6 * a),
                opacity: fed * smoothstep(a, 0.0, 0.12) * (1.0 - smoothstep(a, 0.35, 1.0)) * 0.7,
                seed: b.phase * 0.61 + lap * 0.37 + jf * 0.19,
                heat: 0.0,
                erosion: smoothstep(a, 0.3, 1.0) * 0.8,
                softness: 0.12 + 0.3 * a,
                underglow: fed * (1.0 - a).powi(4) * 0.5,
            });
        }
    }

    fn fuel_smoke(&mut self, b: &Blast, t: f64, lifetime: f64, smoke: [f64; 3]) {
        let fire = smoothstep(t, FUEL_FIRE[0], FUEL_FIRE[0] + 0.25)
            * (1.0 - smoothstep(t, FUEL_FIRE[1], lifetime * 0.95));
        if fire <= 0.01 {
            return;
        }
        let s = b.scale;
        for j in 0..FUEL_BALLS {
            let jf = j as f64;
            // One rate for every ball, each with its own phase.
            let cycle = t / FUEL_BALL_CYCLE + jf / FUEL_BALLS as f64 + b.phase;
            let a = cycle.fract();
            let lap = cycle.floor();
            let angle = b.phase + (lap + jf) * 2.399;
            let reach = 0.35 * s;
            self.puff(Puff {
                position: [
                    b.x + angle.cos() * reach + WIND[0] * a * 0.9,
                    (0.25 + 2.2 * a) * s,
                    b.z + angle.sin() * reach + WIND[1] * a * 0.9,
                ],
                size: (0.35 + 0.6 * a) * s,
                color: scaled(smoke, 0.55),
                opacity: fire * (a / 0.1).min(1.0) * (1.0 - a * a) * 0.6,
                seed: b.phase * 0.47 + lap * 0.61 + jf * 0.3,
                heat: fire * (1.0 - a) * 0.95,
                erosion: smoothstep(a, 0.35, 1.0) * 0.8,
                softness: 0.15,
                underglow: 0.0,
            });
        }
    }

    /// A burnout's moment: the ammunition goes inside the hull, so fire jets out
    /// of its hatches and a gout of fire and black smoke rolls up off it, much
    /// smaller than a cook-off's fireball.
    fn burnout_flare(&mut self, b: &Blast, t: f64) {
        let s = b.scale;
        let smoke = linear(TANK_SMOKE);
        for j in 0..BURNOUT_BILLOWS {
            let jf = j as f64;
            let age = t - 0.02 - jf * 0.05;
            if age <= 0.0 {
                continue;
            }
            let angle = b.phase + jf * 2.399;
            let heat = fire_heat(age, 4.2 + jf * 0.6);
            let reach = (0.3 + 0.5 * settle(age, 6.0)) * s;
            self.puff(Puff {
                position: [
                    b.x + angle.cos() * reach + WIND[0] * age * 0.5,
                    (1.0 + 2.2 * settle(age, 2.5) + 0.3 * jf) * s,
                    b.z + angle.sin() * reach + WIND[1] * age * 0.5,
                ],
                size: (0.75 + 0.9 * age.sqrt()) * s,
                color: scaled(smoke, 0.6),
                opacity: (age / 0.03).min(1.0)
                    * 0.9
                    * (1.0 - smoothstep(age, 0.6, BURNOUT_LIFETIME - 0.3)),
                seed: b.phase * 0.51 + jf * 0.37,
                heat,
                erosion: smoothstep(age, 0.4, BURNOUT_LIFETIME) * 0.8,
                softness: 0.15,
                underglow: (heat / 0.45).min(1.0) * 0.8,
            });
        }
    }

    /// A burnout: a small internal flash, then thin exhaust-like smoke; no
    /// shockwave.
    fn burnout(&mut self, b: &Blast, t: f64) {
        let s = b.scale;
        for j in 0..3 {
            let age = t - j as f64 * 0.18;
            if age <= 0.0 {
                continue;
            }
            self.puff(Puff {
                position: [
                    b.x + WIND[0] * age * 0.6,
                    (1.1 + j as f64 * 0.3 + age * 0.85) * s,
                    b.z + WIND[1] * age * 0.6,
                ],
                size: (0.4 + age.sqrt() * 0.5) * s,
                color: linear(TANK_SMOKE),
                opacity: (age * 7.0).min(1.0) * (1.0 - smoothstep(t, 1.5, 2.7)) * 0.6,
                seed: b.phase * 0.3 + j as f64 * 0.27,
                heat: 0.0,
                erosion: smoothstep(t, 1.0, 2.7) * 0.8,
                softness: 0.3,
                underglow: 0.6 * (-age * 3.0).exp(),
            });
        }
        if t < 0.2 {
            let heat = fire_heat(t, 7.0);
            self.puff(Puff {
                position: [b.x, 0.9 * s, b.z],
                size: 0.65 * s,
                color: linear(TANK_SMOKE),
                opacity: burning(heat),
                seed: b.phase,
                heat,
                erosion: 0.0,
                softness: 0.0,
                underglow: 0.0,
            });
        }
    }

    /// A shell's hit: a white-hot point in an orange bloom, a star of glints, a
    /// burst of fire that burns out at once and a gout of smoke or grit.
    fn hit(&mut self, b: &Blast, struck: Struck, t: f64, streaks: &mut PoolBuffer) {
        let y = b.y.max(0.3);
        if struck == Struck::Breach {
            self.siding_dust(b, t, y, b.dust);
            return;
        }
        let at = Vec3::new(b.x as f32, y as f32, b.z as f32);
        // A small hot point in a warm bloom, kept below white so the struck
        // hull keeps its silhouette; the sparks carry the rest.
        // A wall takes the full force of the shell: a bigger, longer flash.
        let wall = struck != Struck::Steel;
        let (flash_seconds, flare) = match struck {
            Struck::Sheet => (0.14, 2.3),
            Struck::Stone | Struck::Siding | Struck::Breach | Struck::Rubble => (0.12, 1.8),
            Struck::Steel => (0.1, 1.5),
        };
        // Concrete and plaster flash white and burst into powder; only steel burns.
        let powder = matches!(struck, Struck::Stone | Struck::Siding | Struck::Rubble);
        let (core, bloom) = if powder {
            (STONE_FLASH, STONE_BLOOM)
        } else {
            (HIT_FLASH, HIT_BLOOM)
        };
        if t < flash_seconds {
            let k = t / flash_seconds;
            let fade = (1.0 - k) as f32;
            let [r, g, bl, a] = core;
            glow(
                streaks,
                at,
                ((0.45 + 0.3 * k) * flare) as f32,
                [r, g, bl, fade * a],
            );
            let [r, g, bl, a] = bloom;
            glow(
                streaks,
                at,
                ((1.6 + 0.8 * k) * flare) as f32,
                [r, g, bl, fade * fade * a],
            );
        }
        let (color, softness, rise) = match struck {
            Struck::Steel => (linear(HIT_SMOKE), 0.3, 2.1),
            Struck::Sheet => (linear(STEEL_SOOT), 0.3, 1.2),
            Struck::Stone | Struck::Siding | Struck::Breach | Struck::Rubble => (b.dust, 0.85, 0.8),
        };
        let heat = fire_heat(t, 9.0);
        if !powder && burning(heat) > 0.0 {
            // A wall's burst blows out of its face, not back into it.
            let [ox, oz] = if wall { b.direction } else { [0.0; 2] };
            let size = (0.4 + 0.8 * t.sqrt()) * if wall { 1.5 } else { 1.0 };
            self.puff(Puff {
                position: [
                    b.x + ox * (0.2 + size * 0.6),
                    y + t * 0.6,
                    b.z + oz * (0.2 + size * 0.6),
                ],
                size,
                color: scaled(color, 0.6),
                opacity: (t / 0.02).min(1.0) * burning(heat),
                seed: b.phase * 0.91,
                heat,
                erosion: (1.0 - smoothstep(heat, 0.3, 1.2)) * 0.8,
                softness: 0.0,
                underglow: 0.0,
            });
        }
        match struck {
            Struck::Siding => {
                self.ring(b, t, SIDING_RING);
                self.siding_dust(b, t, y, color);
                return;
            }
            // A ring on the ground under a pile read as a flat disc on its slabs.
            Struck::Rubble => {
                self.rubble_dust(b, t, y, color);
                return;
            }
            _ => {}
        }
        let stone = struck == Struck::Stone;
        let life = if stone {
            STONE_HIT_LIFETIME
        } else {
            HIT_LIFETIME
        };
        if struck == Struck::Sheet {
            self.breach_smoke(b, t, y);
        }
        // A wall blows its grit or soot out of the face it struck, each billow
        // its own distance and size; a hull's smoke is thrown back off the plate, clear
        // of the tank it would hide.
        let [bx, bz] = b.direction.map(|d| if wall { d } else { d * STEEL_THROW });
        if stone {
            self.grit_fall(b, t, color);
        }
        // What the hit shakes off the wall settles round its foot in a ring.
        if wall {
            self.ring(b, t, if stone { 0.42 } else { 0.3 });
        }
        let billows = if wall { 4 } else { 3 };
        for j in 0..billows {
            let jf = j as f64;
            let age = t - 0.03 - jf * 0.04;
            if age <= 0.0 {
                continue;
            }
            let r = hash(b.phase * 1.3 + jf * 0.77);
            let angle = b.phase + jf * TAU / 3.0;
            let reach = (0.1 + 0.3 * settle(age, 4.0)) * if wall { 0.6 } else { 1.0 };
            let blown = (0.5 + 0.9 * r) * settle(age, 5.0) * (1.0 - 0.2 * jf);
            let size = match struck {
                Struck::Stone => (0.45 + 1.25 * age.sqrt()) * (0.75 + 0.5 * r),
                Struck::Sheet => (0.4 + 0.95 * age.sqrt()) * (0.8 + 0.4 * r),
                Struck::Steel | Struck::Siding | Struck::Breach | Struck::Rubble => {
                    0.4 + 0.9 * age.sqrt()
                }
            };
            // Held a little over its own radius out of the face, so the wall's
            // soft fade thins only the billow's far edge, never the whole of it.
            let out = blown + size * 0.55;
            self.puff(Puff {
                position: [
                    b.x + angle.cos() * reach + bx * out + WIND[0] * age * 0.6,
                    y + age * rise * (0.7 + 0.3 * jf),
                    b.z + angle.sin() * reach + bz * out + WIND[1] * age * 0.6,
                ],
                size,
                color: scaled(color, 0.9 + jf * 0.07),
                opacity: (age / 0.05).min(1.0)
                    * if stone { 0.7 } else { 0.6 }
                    * (1.0 - smoothstep(age, 0.25, life)),
                seed: b.phase * 0.61 + jf * 0.23,
                heat: 0.0,
                erosion: smoothstep(age, 0.2, life) * 0.9,
                softness,
                underglow: if j == 0 {
                    0.7 * (-age * 6.0).exp()
                } else {
                    0.0
                },
            });
        }
    }

    /// Plaster and paint dust out of a cottage's holed siding: billows burst out
    /// of the hole, then climb off the face and drift away on the wind, thinning
    /// as they go, gone within about a second. Nothing pools at the wall's foot,
    /// where a standing ball of dust hid the breach's framing between shells.
    fn siding_dust(&mut self, b: &Blast, t: f64, y: f64, color: [f64; 3]) {
        let [bx, bz] = b.direction;
        for j in 0..SIDING_BILLOWS {
            let jf = j as f64;
            let age = t - 0.02 - jf * 0.035;
            if age <= 0.0 {
                continue;
            }
            let r = hash(b.phase * 1.3 + jf * 0.77);
            let r2 = hash(b.phase * 0.59 + jf * 1.41);
            let size = (0.35 + 0.85 * age.sqrt()) * (0.8 + 0.4 * r);
            // Blown out of the hole fast, held a little over its radius clear of
            // the face, and spread along it.
            let out = (0.25 + 0.8 * r) * settle(age, 7.0) + size * 0.5;
            let along = (r2 - 0.5) * 1.1 * settle(age, 5.0);
            let climb = (SIDING_RISE[0] + SIDING_RISE[1] * r2) * age + 0.4 * age * age;
            let thin = 1.0 - smoothstep(age, SIDING_THIN[0], SIDING_THIN[1]);
            self.puff(Puff {
                position: [
                    b.x + bx * out - bz * along + WIND[0] * age,
                    y + climb,
                    b.z + bz * out + bx * along + WIND[1] * age,
                ],
                size,
                color: scaled(color, 0.95 + jf * 0.05),
                opacity: (age / 0.04).min(1.0) * 0.62 * thin * thin.sqrt(),
                seed: b.phase * 0.61 + jf * 0.23,
                heat: 0.0,
                erosion: smoothstep(age, 0.1, SIDING_THIN[1] - 0.1) * 0.95,
                softness: 0.85,
                underglow: if j == 0 {
                    0.5 * (-age * 8.0).exp()
                } else {
                    0.0
                },
            });
        }
    }

    /// A shell bursting in a fallen cottage's pile: a few billows blown out low
    /// across the pile, and a column of plaster dust boiling up off it, each puff
    /// climbing to its own height and drifting off on the wind as it thins.
    fn rubble_dust(&mut self, b: &Blast, t: f64, y: f64, color: [f64; 3]) {
        for j in 0..RUBBLE_BURST {
            let jf = j as f64;
            let age = t - 0.02 - jf * 0.03;
            if age <= 0.0 {
                continue;
            }
            let r = hash(b.phase * 1.7 + jf * 0.61);
            let angle = b.phase + jf * TAU / RUBBLE_BURST as f64 + (r - 0.5) * 0.9;
            let reach = (0.5 + 1.0 * r) * settle(age, 4.0);
            let size = (0.4 + 0.8 * age.sqrt()) * (0.8 + 0.4 * r);
            self.puff(Puff {
                position: [
                    b.x + angle.cos() * reach + WIND[0] * age * 0.6,
                    y + size * 0.3 + 0.3 * settle(age, 2.0),
                    b.z + angle.sin() * reach + WIND[1] * age * 0.6,
                ],
                size,
                color: scaled(color, 0.92),
                opacity: (age / 0.04).min(1.0)
                    * 0.4
                    * (1.0 - smoothstep(age, RUBBLE_BURST_THIN[0], RUBBLE_BURST_THIN[1])),
                seed: b.phase * 0.47 + jf * 0.31,
                heat: 0.0,
                erosion: smoothstep(age, 0.1, RUBBLE_BURST_THIN[1]) * 0.9,
                softness: 0.8,
                underglow: 0.0,
            });
        }
        for j in 0..RUBBLE_COLUMN {
            let jf = j as f64;
            let age = t - 0.03 - jf * RUBBLE_STAGGER;
            if age <= 0.0 {
                continue;
            }
            let r = hash(b.phase * 2.3 + jf * 0.83);
            let r2 = hash(b.phase * 0.71 + jf * 1.97);
            // The first thrown climbs highest and leans furthest downwind; the
            // rest fill the column below it.
            let top = RUBBLE_RISE * (1.0 - 0.75 * (jf + r) / RUBBLE_COLUMN as f64);
            let climb = top * settle(age, RUBBLE_RISE_RATE);
            let size = (0.35 + 0.95 * age.sqrt()) * (0.75 + 0.35 * r2);
            let wander = (r2 - 0.5) * 0.6;
            let drift = age * (0.4 + 0.25 * climb);
            push_stretched_puff(
                &mut self.puffs,
                Puff {
                    position: [
                        b.x + WIND[0] * drift + WIND[1] * wander,
                        y + 0.2 + climb + size * 0.3,
                        b.z + WIND[1] * drift - WIND[0] * wander,
                    ],
                    size,
                    color: scaled(color, 0.9 + 0.04 * jf),
                    opacity: (age / 0.06).min(1.0)
                        * 0.5
                        * (1.0 - 0.08 * jf)
                        * (1.0 - smoothstep(age, RUBBLE_THIN[0], RUBBLE_THIN[1])),
                    seed: b.phase * 0.83 + jf * 0.37,
                    heat: 0.0,
                    erosion: smoothstep(age, 0.2, RUBBLE_THIN[1]) * 0.9,
                    softness: 0.8,
                    underglow: 0.0,
                },
                RUBBLE_STRETCH,
            );
        }
    }

    /// Thin smoke curling out of a container's breach as its scorched paint
    /// smoulders: wisps that rise along the face and drift off on the wind.
    fn breach_smoke(&mut self, b: &Blast, t: f64, y: f64) {
        let fade = smoothstep(t, 0.25, 0.6) * (1.0 - smoothstep(t, 1.6, SHEET_HIT_LIFETIME));
        if fade <= 0.01 {
            return;
        }
        let [bx, bz] = b.direction;
        let soot = linear(STEEL_SOOT);
        for j in 0..BREACH_WISPS {
            let jf = j as f64;
            // One rate for every wisp, each with its own phase.
            let a = (t / WISP_CYCLE + jf / BREACH_WISPS as f64).fract();
            let size = 0.25 + 0.7 * a;
            self.puff(Puff {
                position: [
                    b.x + bx * (0.15 + size * 0.5) + WIND[0] * a * 1.2,
                    y + 0.1 + 1.6 * a,
                    b.z + bz * (0.15 + size * 0.5) + WIND[1] * a * 1.2,
                ],
                size,
                color: scaled(soot, 0.9 + 0.5 * a),
                opacity: fade * smoothstep(a, 0.0, 0.15) * (1.0 - smoothstep(a, 0.3, 1.0)) * 0.55,
                seed: b.phase * 0.83 + jf * 0.29,
                heat: 0.0,
                erosion: smoothstep(a, 0.2, 1.0) * 0.8,
                softness: 0.5,
                underglow: 0.0,
            });
        }
    }

    /// Grit shaken off a struck wall pouring down its face and pooling at its
    /// foot.
    fn grit_fall(&mut self, b: &Blast, t: f64, color: [f64; 3]) {
        let [bx, bz] = b.direction;
        for j in 0..2 {
            let jf = j as f64;
            let age = t - 0.12 - jf * 0.1;
            if age <= 0.0 {
                continue;
            }
            let side = if j == 0 { 1.0 } else { -1.0 };
            let spread = 0.3 + 0.6 * settle(age, 2.5);
            let size = 0.45 + 0.9 * age.sqrt();
            self.puff(Puff {
                position: [
                    b.x + bx * (0.35 + 0.3 * settle(age, 3.0)) - bz * side * spread,
                    0.15 + size * 0.35,
                    b.z + bz * (0.35 + 0.3 * settle(age, 3.0)) + bx * side * spread,
                ],
                size,
                color: scaled(color, 1.05),
                opacity: (age / 0.15).min(1.0)
                    * 0.5
                    * (1.0 - smoothstep(age, 0.4, STONE_HIT_LIFETIME - 0.22)),
                seed: b.phase * 0.37 + jf * 0.41,
                heat: 0.0,
                erosion: smoothstep(age, 0.3, STONE_HIT_LIFETIME) * 0.85,
                softness: 0.6,
                underglow: 0.0,
            });
        }
    }

    /// The shockwave's dust front racing out over the ground.
    fn shock(&mut self, b: &Blast, t: f64, s: f64) {
        if t >= SHOCK_SECONDS {
            return;
        }
        let radius = ((SHOCK_START + SHOCK_SPREAD * settle(t, 7.0)) * s) as f32;
        let reach = (SHOCK_START + SHOCK_SPREAD) * s;
        let y = self.pads.decal_height(b.x, b.z, reach, RING_HEIGHT + 0.004) as f32;
        let world = Mat4::from_translation(Vec3::new(b.x as f32, y, b.z as f32))
            * Mat4::from_scale(Vec3::new(radius * 2.0, 1.0, radius * 2.0));
        let strength = (1.0 - t / SHOCK_SECONDS).powi(2);
        let [r, g, bl] = b.dust.map(|c| c as f32);
        self.rings.push(record(
            world,
            [r, g, bl, 1.0],
            [t as f32, b.phase as f32, SHOCK_RING, strength as f32],
        ));
    }

    /// The blast's dusty ground ring over its first moments, spreading at scale
    /// `s`, in the ground's dust color.
    fn ring(&mut self, b: &Blast, t: f64, s: f64) {
        if t >= RING_SECONDS {
            return;
        }
        let radius = ((RING_START + RING_SPREAD * settle(t, 5.0)) * s) as f32;
        // One height for the ring's whole spread, so it never steps mid-blast.
        let reach = (RING_START + RING_SPREAD) * s;
        let y = self.pads.decal_height(b.x, b.z, reach, RING_HEIGHT) as f32;
        let world = Mat4::from_translation(Vec3::new(b.x as f32, y, b.z as f32))
            * Mat4::from_scale(Vec3::new(radius * 2.0, 1.0, radius * 2.0));
        let [r, g, bl] = b.dust.map(|c| c as f32);
        self.rings.push(record(
            world,
            [r, g, bl, 1.0],
            [t as f32, b.phase as f32, DUST_RING, 1.0],
        ));
    }

    /// A cottage's collapse dust: as the walls strike the ground, bursts roll out
    /// low round the footprint; when the roof lands on the wreck it drives a wide,
    /// dark surge out across the yard, its upper billows climbing pale off it,
    /// while a core of plaster dust boils up off the pile, its lit crown paler
    /// than its shadowed foot. All of it settles and thins within about three
    /// seconds, so the heap stands clear again rather than behind a lingering
    /// smear.
    fn house_dust(&mut self, b: &Blast, t: f64, dust: [f64; 3]) {
        for j in 0..SURGE_BILLOWS {
            let jf = j as f64;
            let r1 = hash(b.phase * 0.71 + jf * 1.913);
            let r2 = hash(b.phase * 1.37 + jf * 0.557);
            let r3 = hash(b.phase * 2.29 + jf * 1.181);
            let age = t - SURGE_AT.0 - r1 * SURGE_AT.1;
            if age <= 0.0 {
                continue;
            }
            // Every other billow rolls along the ground, dark with the soil and
            // rubble it scours up; the rest climb off it paler and thinner.
            let ground = j % 2 == 0;
            // Spread round the footprint, bunched a little so the ring is lumpy
            // rather than even.
            let angle = b.phase * 0.9 + jf * TAU / SURGE_BILLOWS as f64 + (r2 - 0.5) * 0.9;
            let roll = settle(age, SURGE_RATE * (0.8 + 0.4 * r3));
            let reach = HOUSE_FOOT * (0.6 + 0.25 * r3)
                + SURGE_REACH * (0.65 + 0.35 * r2) * roll * if ground { 1.0 } else { 0.75 };
            let size = if ground {
                1.3 + 0.5 * r2 + 1.8 * roll
            } else {
                1.0 + 0.4 * r2 + 1.5 * roll
            };
            let squat = if ground { SURGE_SQUAT.0 } else { SURGE_SQUAT.1 };
            let end = SURGE_END.0 + SURGE_END.1 * r3;
            let climb = if ground { 0.2 } else { 1.0 };
            push_stretched_puff(
                &mut self.puffs,
                Puff {
                    position: [
                        b.x + angle.cos() * reach + WIND[0] * age * 0.3,
                        0.08 + size * squat * 0.34
                            + SURGE_RISE * climb * settle(age, 0.9) * (0.5 + 0.5 * r1),
                        b.z + angle.sin() * reach + WIND[1] * age * 0.3,
                    ],
                    size,
                    // Darker where it boils off the ground, paler as it climbs.
                    color: scaled(
                        dust,
                        if ground { 0.5 } else { 0.78 } + 0.12 * r3 + 0.1 * settle(age, 1.2),
                    ),
                    opacity: (age / 0.08).min(1.0)
                        * if ground {
                            0.56 + 0.12 * r1
                        } else {
                            0.32 + 0.1 * r1
                        }
                        * (1.0 - smoothstep(age, 0.7, end)),
                    seed: b.phase * 0.53 + jf * 0.173,
                    heat: 0.0,
                    erosion: smoothstep(age, 0.3, end) * 0.9,
                    softness: if ground { 0.35 } else { 0.5 } + 0.15 * r1,
                    underglow: 0.0,
                },
                squat,
            );
        }
        for j in 0..HOUSE_BILLOWS {
            let jf = j as f64;
            let r1 = hash(b.phase * 1.31 + jf * 2.113);
            let r2 = hash(b.phase * 0.77 + jf * 0.919);
            let r3 = hash(b.phase * 2.03 + jf * 1.447);
            // Burst where a wall strikes the ground, one after another as the
            // walls go down round the footprint.
            let age = t - HOUSE_IMPACT - r1 * HOUSE_LANDINGS;
            if age <= 0.0 {
                continue;
            }
            let angle = b.phase + jf * TAU / HOUSE_BILLOWS as f64 + (r2 - 0.5) * 0.5;
            let roll = settle(age, 1.4 + 0.4 * r2);
            let reach = HOUSE_FOOT * (0.85 + 0.3 * r3) + HOUSE_ROLL * roll;
            let size = 0.7 + 0.3 * r2 + 1.3 * roll;
            let end = 2.2 + 0.8 * r3;
            push_stretched_puff(
                &mut self.puffs,
                Puff {
                    position: [
                        b.x + angle.cos() * reach + WIND[0] * age * 0.3,
                        0.1 + size * 0.26 + 0.4 * settle(age, 0.8),
                        b.z + angle.sin() * reach + WIND[1] * age * 0.3,
                    ],
                    size,
                    color: scaled(dust, 0.74 + 0.2 * r3),
                    opacity: (age / 0.08).min(1.0)
                        * (0.36 + 0.1 * r1)
                        * (1.0 - smoothstep(age, 0.6, end)),
                    seed: b.phase * 0.43 + jf * 0.191,
                    heat: 0.0,
                    erosion: smoothstep(age, 0.3, end) * 0.85,
                    softness: 0.4 + 0.2 * r1,
                    underglow: 0.0,
                },
                SURGE_SQUAT.1,
            );
        }
        for j in 0..HOUSE_CORE {
            let jf = j as f64;
            let r1 = hash(b.phase * 0.83 + jf * 1.771);
            let r2 = hash(b.phase * 1.57 + jf * 0.613);
            let r3 = hash(b.phase * 2.41 + jf * 2.293);
            // Driven up out of the pile as the roof lands on it, one after another.
            let age = t - SURGE_AT.0 - jf * CORE_STAGGER;
            if age <= 0.0 {
                continue;
            }
            let angle = b.phase * 1.7 + jf * 2.399 + (r2 - 0.5) * 0.6;
            let spread = HOUSE_FOOT * (0.15 + 0.3 * r3) + 0.6 * settle(age, 0.8);
            let rise = settle(age, CORE_RATE * (0.8 + 0.4 * r1));
            let size = 0.8 + 0.3 * r2 + 1.2 * rise;
            // The upper puffs catch the sun; the low ones sit in their own shade.
            let height = CORE_RISE * (0.45 + 0.55 * jf / HOUSE_CORE as f64) * rise;
            let end = CORE_END.0 + CORE_END.1 * r3;
            self.puff(Puff {
                position: [
                    b.x + angle.cos() * spread + WIND[0] * age * 0.4,
                    0.6 + size * 0.3 + height,
                    b.z + angle.sin() * spread + WIND[1] * age * 0.4,
                ],
                size,
                color: scaled(dust, 0.6 + 0.3 * (height / CORE_RISE) + 0.08 * r2),
                opacity: (age / 0.15).min(1.0)
                    * (0.28 + 0.08 * r3)
                    * (1.0 - smoothstep(age, 0.6, end)),
                seed: b.phase * 0.61 + jf * 0.237,
                heat: 0.0,
                erosion: smoothstep(age, 0.3, end) * 0.9,
                softness: 0.45 + 0.2 * r1,
                underglow: 0.0,
            });
        }
    }

    /// A cargo crate's dust, in the blast's puff slots: thin, and mostly the ground's own,
    /// so it stays under the turret of a tank that drives through the crate.
    fn wood_dust(&mut self, b: &Blast, wood: WoodDust, t: f64, lifetime: f64) {
        let s = b.scale;
        // Without a known direction, the blast's own phase picks one.
        let [dx, dz] = if b.direction == [0.0; 2] {
            [b.phase.cos(), b.phase.sin()]
        } else {
            b.direction
        };
        let fade = 1.0 - smoothstep(t, lifetime * 0.25, lifetime);
        let erosion = smoothstep(t, lifetime * 0.2, lifetime) * 0.8;
        let raised = mixed(linear(SAWDUST), b.dust, CRATE_DUST_SOIL);
        match wood {
            WoodDust::Hit => {
                // Three small puffs blown out of the face, fanning along it.
                for j in 0..3 {
                    let side = j as f64 - 1.0;
                    let age = t - j as f64 * 0.025;
                    if age <= 0.0 {
                        continue;
                    }
                    let reach = 0.1 + 0.7 * settle(age, 4.5) * (1.0 - 0.25 * side.abs());
                    let fan = side * (0.1 + age * 0.4);
                    self.puff(Puff {
                        position: [
                            b.x + dx * reach - dz * fan,
                            b.y + age * 0.3 - side.abs() * 0.08,
                            b.z + dz * reach + dx * fan,
                        ],
                        size: 0.2 + 0.45 * age.sqrt(),
                        color: scaled(linear(SAWDUST), 0.95 + side * 0.04),
                        opacity: (age / 0.04).min(1.0) * fade * 0.5,
                        seed: b.phase * 0.4 + j as f64 * 0.3,
                        heat: 0.0,
                        erosion,
                        softness: 0.6,
                        underglow: 0.0,
                    });
                }
            }
            WoodDust::Burst => {
                // Five billows roll out low from under the crate, held clear of the
                // ground they would cut into...
                for j in 0..5 {
                    let jf = j as f64;
                    let age = t - jf * 0.02;
                    if age <= 0.0 {
                        continue;
                    }
                    let angle = b.phase + jf * TAU / 5.0 + (j % 2) as f64 * 0.3;
                    let roll = (0.9 + 1.9 * settle(age, 3.5)) * s;
                    let drift = age * 0.45 * s;
                    let size = (0.8 + 0.7 * age.sqrt()) * s;
                    self.puff(Puff {
                        position: [
                            b.x + angle.cos() * roll + dx * drift,
                            0.15 * s + size * 0.35,
                            b.z + angle.sin() * roll + dz * drift,
                        ],
                        size,
                        color: scaled(raised, 0.88 + jf * 0.035),
                        opacity: (age / 0.08).min(1.0) * fade * 0.42,
                        seed: b.phase * 0.2 + jf * 0.19,
                        heat: 0.0,
                        erosion,
                        softness: 0.5,
                        underglow: 0.0,
                    });
                }
                // ...a jet blows on out of the far side along the shot...
                let jet = (0.5 + 2.6 * settle(t, 3.2)) * s;
                self.puff(Puff {
                    position: [b.x + dx * jet, (0.45 + t * 0.15) * b.y, b.z + dz * jet],
                    size: (0.55 + 0.8 * t.sqrt()) * s,
                    color: linear(SAWDUST_LIGHT),
                    opacity: (t / 0.05).min(1.0) * fade * 0.45,
                    seed: b.phase * 0.9,
                    heat: 0.0,
                    erosion,
                    softness: 0.5,
                    underglow: 0.0,
                });
                // ...and a plume rises over the wreck.
                for j in 0..2 {
                    let jf = j as f64;
                    let age = t - 0.06 - jf * 0.08;
                    if age <= 0.0 {
                        continue;
                    }
                    let angle = b.phase + PI * jf;
                    self.puff(Puff {
                        position: [
                            b.x + angle.cos() * 0.35 * s + dx * age * 0.6,
                            b.y * (0.4 + jf * 0.15) + age * 0.3 * s,
                            b.z + angle.sin() * 0.35 * s + dz * age * 0.6,
                        ],
                        size: (0.5 + 0.7 * age.sqrt()) * s,
                        color: scaled(linear(SAWDUST_LIGHT), 0.97 - jf * 0.05),
                        opacity: (age / 0.1).min(1.0) * fade * 0.24,
                        seed: b.phase * 0.6 + jf * 0.41,
                        heat: 0.0,
                        erosion,
                        softness: 0.6,
                        underglow: 0.0,
                    });
                }
                // ...and a low ring of it settles on the ground round the wreck,
                // lingering and drifting off on the wind.
                for j in 0..SETTLING_DUST {
                    let jf = j as f64;
                    let age = t - 0.25 - jf * 0.06;
                    if age <= 0.0 {
                        continue;
                    }
                    let angle = b.phase + 0.7 + jf * TAU / SETTLING_DUST as f64;
                    let roll = (1.4 + 1.2 * settle(age, 1.4)) * s;
                    let size = (1.0 + 0.55 * age.sqrt()) * s;
                    // Its ring is blown on along the shot like the rest of the cloud.
                    let blown = (SETTLING_BLOWN + 0.4 * age) * s;
                    self.puff(Puff {
                        position: [
                            b.x + angle.cos() * roll + dx * blown + WIND[0] * age * 0.35,
                            0.25 * s + size * 0.3,
                            b.z + angle.sin() * roll + dz * blown + WIND[1] * age * 0.35,
                        ],
                        size,
                        color: scaled(raised, 0.92 + 0.04 * jf),
                        opacity: (age / 0.3).min(1.0)
                            * 0.24
                            * (1.0 - smoothstep(t, lifetime * 0.55, lifetime)),
                        seed: b.phase * 0.33 + jf * 0.29,
                        heat: 0.0,
                        erosion: smoothstep(t, lifetime * 0.35, lifetime) * 0.8,
                        softness: 0.8,
                        underglow: 0.0,
                    });
                }
                self.ring(b, t, WOOD_RING_SCALE * s);
            }
        }
    }
}

/// Puffs between the camera and the player's tank thin out to this share of
/// their opacity, so a blast's smoke never hides the player.
const SEE_THROUGH: f32 = 0.08;
/// The sight line is kept clear this wide around its axis (m): a hull and the
/// ground around it.
const SIGHT_RADIUS: f32 = 3.0;

/// Thin every puff in `puffs` that covers the sight line from `eye` to `target`
/// (the player's tank), most where the line passes through its middle.
pub fn clear_sight_line(
    puffs: &mut PoolBuffer,
    eye: Vec3,
    target: Vec3,
    keep: std::ops::Range<usize>,
) {
    let sight = target - eye;
    let length_squared = sight.length_squared();
    if length_squared < 1e-6 {
        return;
    }
    for (index, puff) in puffs.records_mut().iter_mut().enumerate() {
        if keep.contains(&index) {
            continue;
        }
        let center = puff.translation();
        let along = ((center - eye).dot(sight) / length_squared).clamp(0.0, 1.0);
        let miss = center.distance(eye + sight * along);
        // The card spans its scale either side of the centre.
        let radius = Vec3::from_slice(&puff.world_rows[0][..3]).length();
        let t = ((miss - SIGHT_RADIUS) / radius).clamp(0.0, 1.0);
        let clear = t * t * (3.0 - 2.0 * t);
        puff.tint[3] *= SEE_THROUGH + (1.0 - SEE_THROUGH) * clear;
    }
}

/// A puff written by another effect (muzzle smoke, burning wrecks) into the
/// shared puff pool, with the same look as the blasts' puffs, drawn out `draw` times by
/// the wind.
#[allow(clippy::too_many_arguments)]
pub fn smoke_puff(
    pool: &mut PoolBuffer,
    position: Vec3,
    size: f32,
    color: [f32; 3],
    opacity: f32,
    seed: f32,
    heat: f32,
    erosion: f32,
    softness: f32,
    underglow: f32,
    draw: f32,
) {
    push_drawn_puff(
        pool,
        Puff {
            position: position.to_array().map(f64::from),
            size: f64::from(size),
            color: color.map(f64::from),
            opacity: f64::from(opacity),
            seed: f64::from(seed),
            heat: f64::from(heat),
            erosion: f64::from(erosion),
            softness: f64::from(softness),
            underglow: f64::from(underglow),
        },
        f64::from(draw),
    );
}

#[cfg(test)]
mod tests {
    use super::*;

    fn event(kind: SimEventType, size: Option<f64>) -> SimEvent {
        SimEvent {
            size,
            ..SimEvent::at(kind, 0.0, 0.0)
        }
    }

    fn y(pool: &PoolBuffer, index: usize) -> f32 {
        pool.records()[index].translation().y
    }

    fn update(effects: &mut ExplosionEffects, dt: f64) {
        let mut streaks = PoolBuffer::new(256);
        effects.update(dt, &mut streaks);
    }

    fn heat(pool: &PoolBuffer) -> f32 {
        pool.records().iter().map(|r| r.data[1]).fold(0.0, f32::max)
    }

    fn rings_of(pool: &PoolBuffer, kind: f32) -> usize {
        pool.records().iter().filter(|r| r.data[2] == kind).count()
    }

    #[test]
    fn a_burst_in_a_room_keeps_its_fire_and_soot_inside_the_wall_it_came_through() {
        let mut random = CosmeticRandom::default();
        let mut effects = ExplosionEffects::default();
        let mut streaks = PoolBuffer::new(16);
        // A shell through the wall at z = 1 bursting a metre inside.
        let mut event = SimEvent::at(SimEventType::Explosion, 0.0, 0.0);
        event.size = Some(1.4);
        event.height = Some(1.0);
        event.cover_kind = Some(CoverKind::House);
        event.from = Some(Point3::new(0.0, 1.0, 1.0));
        effects.event(&event, &mut random);
        for _ in 0..40 {
            effects.update(0.05, &mut streaks);
            // Its fire, that is: the dust it blows out of the hole is meant to be outside.
            for record in effects.puffs.records().iter().filter(|r| r.data[1] > 0.05) {
                let (z, size) = (record.world_rows[2][3], record.world_rows[0][0]);
                let card = z + size * CARD_REACH as f32;
                assert!(
                    card <= 1.0,
                    "its card reaches {:.2} m past the wall",
                    card - 1.0
                );
            }
            streaks.clear();
        }
    }

    #[test]
    fn a_window_shot_out_of_a_cottage_bursts_its_dust_outward_once() {
        let mut random = CosmeticRandom::default();
        let mut effects = ExplosionEffects::default();
        effects.walls.sync(&sloppy_core::sim::RenderState {
            covers: vec![sloppy_core::sim::render_state::RenderCover {
                kind: CoverKind::House,
                w: 5.0,
                d: 7.0,
                h: 4.9,
                alive: true,
                ..Default::default()
            }],
            ..Default::default()
        });
        // Three boards of one window in the wall at z = 3.5, shot from outside.
        for x in [-0.2, 0.0, 0.3] {
            let mut event = SimEvent::at(SimEventType::Shatter, x, 3.4);
            event.height = Some(1.4);
            event.cover_kind = Some(CoverKind::House);
            event.from = Some(Point3::new(0.0, 1.4, 12.0));
            effects.event(&event, &mut random);
        }
        assert_eq!(effects.active(), 1, "one burst for the shell");
        let mut streaks = PoolBuffer::new(16);
        effects.update(0.3, &mut streaks);
        assert!(!effects.puffs.is_empty());
        assert!(
            effects
                .puffs
                .records()
                .iter()
                .all(|r| r.translation().z > 3.5)
        );
        assert!(streaks.is_empty(), "dust alone: nothing went off");
        // A partition deep inside keeps its dust in the room.
        let mut event = SimEvent::at(SimEventType::Shatter, 0.0, 0.5);
        event.cover_kind = Some(CoverKind::House);
        effects.event(&event, &mut random);
        assert_eq!(effects.blasts[1].kind, Kind::Wood(WoodDust::Hit));
    }

    #[test]
    fn blast_sequence_burns_cools_into_smoke_then_completely_retires() {
        let mut random = CosmeticRandom::default();
        let mut effects = ExplosionEffects::default();
        let mut streaks = PoolBuffer::new(16);
        effects.event(
            &SimEvent {
                size: Some(5.0),
                ..SimEvent::at(SimEventType::Explosion, 4.0, -2.0)
            },
            &mut random,
        );
        effects.update(0.03, &mut streaks);
        assert_eq!(streaks.len(), 2, "the flash core and its bloom");
        assert_eq!(effects.ground_glows.len(), 1, "its light on the ground");
        assert!(heat(&effects.puffs) > 1.0, "a white-hot fireball");
        assert_eq!(rings_of(&effects.rings, SHOCK_RING), 1);
        assert_eq!(rings_of(&effects.rings, DUST_RING), 1);
        assert_eq!(rings_of(&effects.rings, SCORCH), 1);
        let mut lights = [Flash::default(); 3];
        effects.lights(&mut lights);
        assert!(lights.iter().any(|light| light.intensity > 10.0));
        streaks.clear();
        effects.update(0.6, &mut streaks);
        assert!(heat(&effects.puffs) < 0.3, "the fire has cooled into smoke");
        assert_eq!(rings_of(&effects.rings, SHOCK_RING), 0);
        assert!(streaks.is_empty(), "the fire has burnt out");
        assert!(effects.puffs.len() > 10);
        // The smoke has risen well clear of the ground on the fire's heat.
        let top = (0..effects.puffs.len())
            .map(|i| y(&effects.puffs, i))
            .fold(0.0, f32::max);
        assert!(top > 2.2, "{top}");
        update(&mut effects, EXPLOSION_LIFETIME);
        assert_eq!(effects.puffs.len(), 0);
        assert_eq!(effects.active(), 0);
        assert_eq!(rings_of(&effects.rings, SCORCH), 1, "the scorch lingers");
        update(&mut effects, SCORCH_LIFETIME);
        assert_eq!(effects.rings.len(), 0);
        assert_eq!(effects.scorches(), 0);
    }

    #[test]
    fn rings_ride_over_the_spawn_pads_they_reach_for_their_whole_spread() {
        for theme in ["village", "harbor", "quarry"] {
            let mut random = CosmeticRandom::default();
            let mut effects = ExplosionEffects {
                pads: SpawnPadDecks::new(theme, 1.0),
                ..ExplosionEffects::default()
            };
            // On a blue pad, and in the open centre of the arena.
            for (x, z) in [(-53.0, 0.0), (0.0, 30.0)] {
                effects.event(
                    &SimEvent {
                        size: Some(4.5),
                        ..SimEvent::at(SimEventType::Explosion, x, z)
                    },
                    &mut random,
                );
            }
            let deck = effects.pads.top_within(-53.0, 0.0, 0.0).expect("pad deck");
            let mut heights = Vec::new();
            for _ in 0..8 {
                update(&mut effects, 0.06);
                let dust: Vec<_> = effects
                    .rings
                    .records()
                    .iter()
                    .filter(|r| r.data[2] == DUST_RING)
                    .collect();
                assert_eq!(dust.len(), 2);
                let on_pad = dust[0].translation().y;
                assert!(f64::from(on_pad) > deck + 0.015, "{theme} ring {on_pad}");
                heights.push(on_pad);
                assert!((f64::from(dust[1].translation().y) - RING_HEIGHT).abs() < 1e-6);
            }
            assert!(
                heights.iter().all(|&h| h == heights[0]),
                "{theme} ring steps"
            );
        }
    }

    #[test]
    fn chain_reactions_reuse_bounded_buffers_and_reset_without_leftovers() {
        let mut random = CosmeticRandom::default();
        let mut effects = ExplosionEffects::default();
        for i in 0..1000 {
            effects.event(
                &SimEvent {
                    size: Some(100.0),
                    ..SimEvent::at(SimEventType::Explosion, i as f64, 0.0)
                },
                &mut random,
            );
        }
        update(&mut effects, 0.18);
        assert_eq!(rings_of(&effects.rings, DUST_RING), MAX_EXPLOSIONS);
        assert_eq!(effects.scorches(), MAX_SCORCHES);
        assert!(effects.rings.len() <= DECAL_CAPACITY);
        assert!(effects.puffs.len() <= MAX_EXPLOSIONS * PUFFS_PER_BLAST);
        assert!(effects.puffs.len() >= MAX_EXPLOSIONS * 15);
        assert!(effects.puffs.records().iter().all(|r| {
            r.world_rows
                .as_flattened()
                .iter()
                .chain(&r.tint)
                .chain(&r.data)
                .all(|v| v.is_finite())
        }));
        effects.reset();
        update(&mut effects, 0.0);
        assert_eq!(effects.puffs.len(), 0);
        assert_eq!(effects.rings.len(), 0);
        assert_eq!(effects.puffs.capacity(), super::super::PUFF_CAPACITY);
    }

    #[test]
    fn tank_deaths_have_taller_darker_longer_smoke() {
        let mut random = CosmeticRandom::constant(0.5);
        let mut tank = ExplosionEffects::default();
        let mut shell = ExplosionEffects::default();
        tank.event(&event(SimEventType::Death, Some(3.0)), &mut random);
        shell.event(&event(SimEventType::Explosion, Some(3.0)), &mut random);
        update(&mut tank, 0.75);
        update(&mut shell, 0.75);
        let top = |pool: &PoolBuffer| (0..pool.len()).map(|i| y(pool, i)).fold(0.0, f32::max);
        assert!(top(&tank.puffs) > top(&shell.puffs) + 0.5);
        let darkest = |pool: &PoolBuffer| {
            pool.records()
                .iter()
                .map(|r| r.tint[0])
                .fold(f32::MAX, f32::min)
        };
        assert!(darkest(&tank.puffs) < darkest(&shell.puffs));
        let shell_cleanup = EXPLOSION_LIFETIME - 0.75 + 0.01;
        update(&mut tank, shell_cleanup);
        update(&mut shell, shell_cleanup);
        assert_eq!(shell.puffs.len(), 0);
        assert!(!tank.puffs.is_empty());
        let longest_tank_blast = TANK_BLASTS
            .iter()
            .map(|look| look.lifetime)
            .fold(0.0, f64::max);
        update(&mut tank, longest_tank_blast);
        assert_eq!(tank.puffs.len(), 0);
    }

    #[test]
    fn mixed_tank_deaths_and_blasts_still_fit_the_shared_pool() {
        let mut random = CosmeticRandom::default();
        let mut effects = ExplosionEffects::default();
        for i in 0..100 {
            let kind = if i % 2 == 1 {
                SimEventType::Death
            } else {
                SimEventType::Explosion
            };
            effects.event(&SimEvent::at(kind, i as f64, 0.0), &mut random);
        }
        update(&mut effects, 0.37);
        assert!(effects.puffs.len() <= MAX_EXPLOSIONS * PUFFS_PER_BLAST);
        assert!(effects.puffs.len() >= MAX_EXPLOSIONS * 15);
        assert_eq!(rings_of(&effects.rings, DUST_RING), MAX_EXPLOSIONS);
        effects.reset();
        effects.event(
            &SimEvent::at(SimEventType::Explosion, 0.0, 0.0),
            &mut random,
        );
        update(&mut effects, EXPLOSION_LIFETIME);
        assert_eq!(
            effects.puffs.len(),
            0,
            "reused tank slot must not retain its long lifetime"
        );
    }

    #[test]
    fn consecutive_tank_and_barrel_blasts_have_different_silhouettes() {
        for kind in [SimEventType::Death, SimEventType::Explosion] {
            let mut random = CosmeticRandom::default();
            let mut effects = ExplosionEffects::default();
            let mut signatures = Vec::new();
            for _ in 0..3 {
                let mut blast = event(kind, Some(3.0));
                if kind == SimEventType::Explosion {
                    blast.cover_kind = Some(CoverKind::Drum);
                }
                effects.event(&blast, &mut random);
                update(&mut effects, 0.45);
                signatures.push(
                    effects
                        .puffs
                        .records()
                        .iter()
                        .flat_map(|r| r.world_rows.into_iter().flatten())
                        .collect::<Vec<_>>(),
                );
                update(&mut effects, 4.0);
            }
            assert_ne!(signatures[0], signatures[1]);
            assert_ne!(signatures[1], signatures[2]);
        }
    }

    #[test]
    fn shell_hits_flash_and_puff_without_scorch_and_only_walls_shed_dust_rings() {
        let mut random = CosmeticRandom::constant(0.5);
        let mut effects = ExplosionEffects::default();
        let mut streaks = PoolBuffer::new(16);
        let mut steel = SimEvent::at(SimEventType::Impact, 0.0, 0.0);
        steel.height = Some(1.0);
        effects.event(&steel, &mut random);
        effects.event(&SimEvent::at(SimEventType::Ricochet, 3.0, 0.0), &mut random);
        effects.update(0.02, &mut streaks);
        assert_eq!(streaks.len(), 4, "each a hot point and its bloom");
        assert_eq!(
            effects.puffs.len(),
            1,
            "steel bursts into fire; stone only into powder"
        );
        assert_eq!(
            rings_of(&effects.rings, DUST_RING),
            1,
            "the wall's grit settles round its foot; the hull sheds none"
        );
        assert_eq!(effects.scorches(), 0);
        update(&mut effects, STONE_HIT_LIFETIME);
        assert_eq!(effects.active(), 0);
    }

    fn cargo(kind: SimEventType, height: f64) -> SimEvent {
        SimEvent {
            cover_kind: Some(CoverKind::Cargo),
            height: Some(height),
            // The shell flew toward +x.
            from: Some(sloppy_core::sim::Point3::new(-1.0, height, 0.0)),
            ..SimEvent::at(kind, 0.0, 0.0)
        }
    }

    #[test]
    fn crate_hits_puff_toward_the_gun_and_bursts_roll_a_lasting_cloud() {
        let mut random = CosmeticRandom::constant(0.5);
        let mut effects = ExplosionEffects::default();
        effects.event(&cargo(SimEventType::Impact, 1.2), &mut random);
        update(&mut effects, 0.3);
        assert_eq!(effects.rings.len(), 0, "a hit raises no ground ring");
        assert_eq!(effects.puffs.len(), 3);
        assert!(effects.puffs.records().iter().all(|r| {
            let at = r.translation();
            at.x < 0.0 && at.y > 1.0 && r.tint[3] < 0.6
        }));
        update(&mut effects, WOOD_HIT_LIFETIME);
        assert_eq!(effects.active(), 0);

        effects.event(&cargo(SimEventType::Destroy, 2.4), &mut random);
        update(&mut effects, 0.3);
        assert_eq!(
            effects.puffs.len(),
            8 + 1,
            "and the first of the settling dust"
        );
        assert_eq!(effects.rings.len(), 1);
        let drift = |effects: &ExplosionEffects| {
            let puffs = effects.puffs.records();
            puffs.iter().map(|r| r.translation().x).sum::<f32>() / puffs.len() as f32
        };
        assert!(drift(&effects) > 0.3, "the dust blows on along the shot");
        update(&mut effects, 1.15);
        assert_eq!(
            effects.puffs.len(),
            8 + SETTLING_DUST,
            "the cloud lingers and settles round the wreck"
        );
        assert!(drift(&effects) > 0.6);
        update(&mut effects, WOOD_BURST_LIFETIME);
        assert_eq!(effects.puffs.len(), 0);
        assert_eq!(effects.active(), 0);
    }

    #[test]
    fn tree_landing_raises_ground_dust_only_at_the_impact() {
        let mut effects = ExplosionEffects::default();
        let mut random = CosmeticRandom::default();
        let mut landing = SimEvent::at(SimEventType::Landing, 3.0, -6.0);
        landing.cover_kind = Some(CoverKind::House);
        effects.event(&landing, &mut random);
        assert_eq!(effects.active(), 0);
        landing.cover_kind = Some(CoverKind::Tree);
        effects.event(&landing, &mut random);
        assert_eq!(effects.active(), 1);
        let dust = effects.blasts.iter().find(|b| b.active).unwrap();
        assert!(dust.kind == Kind::Landing);
        assert_eq!((dust.x, dust.z), (landing.x, landing.z));
    }

    #[test]
    fn trees_and_drums_destroyed_raise_no_fiery_blast() {
        let mut random = CosmeticRandom::default();
        let mut effects = ExplosionEffects::default();
        for kind in [CoverKind::Tree, CoverKind::Drum] {
            let mut destroy = SimEvent::at(SimEventType::Destroy, 0.0, 0.0);
            destroy.cover_kind = Some(kind);
            effects.event(&destroy, &mut random);
        }
        effects.event(&SimEvent::at(SimEventType::Hurt, 0.0, 0.0), &mut random);
        assert_eq!(effects.active(), 1, "only the felled tree's dust");
        assert!(
            effects
                .blasts
                .iter()
                .any(|b| b.active && b.kind == Kind::Landing)
        );
        let mut timber = SimEvent::at(SimEventType::Destroy, 0.0, 0.0);
        timber.cover_kind = Some(CoverKind::Timber);
        effects.event(&timber, &mut random);
        assert_eq!(effects.active(), 2);
    }

    #[test]
    fn a_collapsed_cottage_leaves_its_footprint_in_dust() {
        let mut random = CosmeticRandom::default();
        let mut effects = ExplosionEffects::default();
        let mut destroy = SimEvent::at(SimEventType::Destroy, 0.0, 0.0);
        destroy.cover_kind = Some(CoverKind::House);
        destroy.size = Some(7.0);
        effects.event(&destroy, &mut random);
        assert_eq!(effects.scorches(), FOOTPRINT_LOBES + 2);
        update(&mut effects, HOUSE_DUST_LIFETIME);
        assert_eq!(effects.active(), 0);
        assert_eq!(rings_of(&effects.rings, POWDER), FOOTPRINT_LOBES + 2);
    }
}
