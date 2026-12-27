//! Entity records and the enums shared by simulation, presentation and the wire protocol.
//! Enum names serialize exactly as the TypeScript string unions did, because they appear in
//! JSON messages and HUD data. Timers are seconds; aim and heading are radians around Y.

use rapier3d::prelude::{ColliderHandle, RigidBodyHandle};
use serde::{Deserialize, Deserializer, Serialize, Serializer};

use super::bot_personalities::BotPersonality;
use super::debris_physics::DebrisMaterial;
use super::humvee_tactics::HumveeTactics;
pub use super::kinds::{CoverKind, FragmentShape, PickupKind, Team, VehicleKind, WreckPart};
pub use super::math::{Point3, Quat4, Vec2};
use super::timber_layout::{TimberJoin, TimberWall};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Weapon {
    #[default]
    Standard,
    Spread,
    Rocket,
    Ricochet,
    Piercing,
    Tow,
}

impl Weapon {
    pub const fn as_str(self) -> &'static str {
        match self {
            Weapon::Standard => "standard",
            Weapon::Spread => "spread",
            Weapon::Rocket => "rocket",
            Weapon::Ricochet => "ricochet",
            Weapon::Piercing => "piercing",
            Weapon::Tow => "tow",
        }
    }

    /// The limited ammunition this weapon draws from, if any.
    pub const fn special(self) -> Option<SpecialAmmo> {
        match self {
            Weapon::Spread => Some(SpecialAmmo::Spread),
            Weapon::Rocket => Some(SpecialAmmo::Rocket),
            Weapon::Ricochet => Some(SpecialAmmo::Ricochet),
            Weapon::Piercing => Some(SpecialAmmo::Piercing),
            Weapon::Standard | Weapon::Tow => None,
        }
    }
}

/// Ammunition that crates refill and tanks carry in limited amounts.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum SpecialAmmo {
    Spread,
    Rocket,
    Ricochet,
    Piercing,
}

impl SpecialAmmo {
    pub const ALL: [SpecialAmmo; 4] = [
        SpecialAmmo::Spread,
        SpecialAmmo::Rocket,
        SpecialAmmo::Ricochet,
        SpecialAmmo::Piercing,
    ];

    pub const fn weapon(self) -> Weapon {
        match self {
            SpecialAmmo::Spread => Weapon::Spread,
            SpecialAmmo::Rocket => Weapon::Rocket,
            SpecialAmmo::Ricochet => Weapon::Ricochet,
            SpecialAmmo::Piercing => Weapon::Piercing,
        }
    }
}

/// Rounds carried per special ammunition type, in `SpecialAmmo::ALL` order.
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct AmmoInventory {
    pub spread: f64,
    pub rocket: f64,
    pub ricochet: f64,
    pub piercing: f64,
}

impl AmmoInventory {
    pub fn get(&self, kind: SpecialAmmo) -> f64 {
        match kind {
            SpecialAmmo::Spread => self.spread,
            SpecialAmmo::Rocket => self.rocket,
            SpecialAmmo::Ricochet => self.ricochet,
            SpecialAmmo::Piercing => self.piercing,
        }
    }

    pub fn get_mut(&mut self, kind: SpecialAmmo) -> &mut f64 {
        match kind {
            SpecialAmmo::Spread => &mut self.spread,
            SpecialAmmo::Rocket => &mut self.rocket,
            SpecialAmmo::Ricochet => &mut self.ricochet,
            SpecialAmmo::Piercing => &mut self.piercing,
        }
    }

    pub fn values(&self) -> [f64; 4] {
        [self.spread, self.rocket, self.ricochet, self.piercing]
    }
}

/// A named weapon, or a step through the ammunition order (-1 previous, 1 next).
/// Serialized as the weapon string or the number, like the TS `Weapon | -1 | 1`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AmmoSelection {
    Weapon(Weapon),
    Step(i8),
}

impl Serialize for AmmoSelection {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        match self {
            AmmoSelection::Weapon(weapon) => weapon.serialize(serializer),
            AmmoSelection::Step(step) => serializer.serialize_i8(*step),
        }
    }
}

impl<'de> Deserialize<'de> for AmmoSelection {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        #[derive(Deserialize)]
        #[serde(untagged)]
        enum Raw {
            Weapon(Weapon),
            Step(i8),
        }
        match Raw::deserialize(deserializer)? {
            Raw::Weapon(weapon) => Ok(AmmoSelection::Weapon(weapon)),
            Raw::Step(step @ (-1 | 1)) => Ok(AmmoSelection::Step(step)),
            Raw::Step(other) => Err(serde::de::Error::custom(format!(
                "invalid ammo step {other}"
            ))),
        }
    }
}

impl PickupKind {
    pub const fn special_ammo(self) -> Option<SpecialAmmo> {
        match self {
            PickupKind::Spread => Some(SpecialAmmo::Spread),
            PickupKind::Rocket => Some(SpecialAmmo::Rocket),
            PickupKind::Ricochet => Some(SpecialAmmo::Ricochet),
            PickupKind::Piercing => Some(SpecialAmmo::Piercing),
            _ => None,
        }
    }

    /// The weapon whose ammunition this crate carries, if any.
    pub const fn weapon(self) -> Option<Weapon> {
        match self.special_ammo() {
            Some(ammo) => Some(ammo.weapon()),
            None => None,
        }
    }
}

/// The sole input boundary for humans, bots, recordings, and remote peers.
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VehicleCommand {
    pub move_x: f64,
    pub move_z: f64,
    pub aim: f64,
    pub fire: bool,
    pub mine: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ammo_selection: Option<AmmoSelection>,
}

impl VehicleCommand {
    /// No movement, no fire, aim at north.
    pub const fn idle() -> Self {
        Self {
            move_x: 0.0,
            move_z: 0.0,
            aim: 0.0,
            fire: false,
            mine: false,
            ammo_selection: None,
        }
    }

    /// Idle, but keeping the given turret aim.
    pub const fn idle_aiming(aim: f64) -> Self {
        let mut command = Self::idle();
        command.aim = aim;
        command
    }
}

/// A multiplayer seat's tank assignment.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PlayerAssignment {
    pub player_id: String,
    pub name: String,
    pub team: Team,
    pub slot: usize,
    pub kind: VehicleKind,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Driver {
    Human,
    #[default]
    Bot,
    Idle,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum BotMode {
    #[default]
    Advance,
    Fight,
    Retreat,
    Pickup,
    Escort,
}

/// Bot memory survives between decisions; steering and recovery update every fixed tick.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Brain {
    pub humvee: Option<HumveeTactics>,
    pub personality: BotPersonality,
    pub ultra_aggressive: bool,
    pub last_seen: Vec2,
    pub decision: f64,
    /// Target tank id; zero when there is none.
    pub target: u32,
    pub memory: f64,
    pub reaction: f64,
    pub fire_delay: f64,
    pub aim_error: f64,
    pub path: Vec<Vec2>,
    pub goal: Vec2,
    pub last: Vec2,
    pub stuck: f64,
    pub recovery: f64,
    pub recovery_goal: Vec2,
    pub recoveries: u32,
    pub avoidance: Vec2,
    pub avoidance_time: f64,
    /// Pickup id; zero when there is none.
    pub pickup_target: u32,
    pub nav_version: u32,
    pub mode: BotMode,
    /// The enemy whose shell last hit this tank; zero when there is none.
    pub attacker: u32,
    /// Where that enemy was when its shell hit.
    pub attacked_from: Vec2,
    /// Seconds this tank still favors, or looks for, its attacker.
    pub alarm: f64,
}

/// Who fired a shell or laid a mine, as they were then: the owner's life, and whether
/// a fill bot (rather than a player's seat) fired it. Damage, kills and XP follow this,
/// not whoever holds the owner's seat when the ordnance strikes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Firer {
    pub life: u32,
    pub fill_bot: bool,
}

/// Persistent entity identity. The body and colliders are recreated for each life.
#[derive(Clone, Debug, Default)]
pub struct Tank {
    pub id: u32,
    pub name: String,
    pub team: Team,
    pub human: bool,
    /// Boards and the kill feed mark this tank as a bot: a fill bot, a pilot program in a
    /// player's seat, or a bot standing in for an away player (`human` still holds for
    /// both of those, since the seat stays a player's).
    pub bot: bool,
    /// While a bot stands in for this seat's away player, the player's name, which the
    /// tank shows again when they return; the stand-in shows a bot's name meanwhile.
    pub away_player: Option<String>,
    pub player_id: Option<String>,
    pub driver: Driver,
    /// Changes on death or reassignment, independently of the scoreboard.
    pub life: u32,
    /// The life on which the seat's current occupant took it over (a player joining, a
    /// fill bot or stand-in taking over, a player returning). Ordnance fired on an
    /// earlier life than this was an earlier occupant's, and credits nobody.
    pub seat_life: u32,
    pub kind: VehicleKind,
    pub body: RigidBodyHandle,
    /// The hull collider that touches cover and the ground (the first collider).
    pub collider: ColliderHandle,
    pub hp: f64,
    pub alive: bool,
    pub respawn: f64,
    pub protection: f64,
    pub selected_ammo: Weapon,
    pub ammo: AmmoInventory,
    pub shield: f64,
    pub shield_points: f64,
    pub rapid: f64,
    pub speed: f64,
    pub laser: f64,
    /// Seconds until the laser defense can zap again, counted from this tick's projectile sweep.
    pub laser_recharge: f64,
    pub cooldown: f64,
    pub mine_cooldown: f64,
    pub aim: f64,
    pub heading: f64,
    /// Planar position at the start of the current tick, and the rest pose of a dead tank.
    pub previous: Vec2,
    pub recoil: f64,
    pub kills: u32,
    pub damage_dealt: f64,
    pub life_kills: u32,
    pub best_life_kills: u32,
    pub highest_rank: usize,
    pub deaths: u32,
    pub xp: f64,
    pub last_combat: f64,
    pub command: VehicleCommand,
    pub brain: Brain,
}

impl Tank {
    /// Ordnance this tank fires or lays now.
    pub fn firer(&self) -> Firer {
        Firer {
            life: self.life,
            fill_bot: !self.human,
        }
    }
}

/// Original dimensions and last navigation footprint for movable cover.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CoverMotion {
    pub origin_x: f64,
    pub origin_z: f64,
    pub w: f64,
    pub d: f64,
    pub x: f64,
    pub z: f64,
    pub nav_w: f64,
    pub nav_d: f64,
    pub check_at: f64,
}

/// Axis-aligned cover footprint: w/d/h are full dimensions in world metres.
#[derive(Clone, Debug)]
pub struct Cover {
    pub id: u32,
    pub kind: CoverKind,
    pub x: f64,
    pub z: f64,
    pub w: f64,
    pub d: f64,
    pub h: f64,
    /// Infinite for indestructible cover.
    pub hp: f64,
    pub max_hp: f64,
    pub alive: bool,
    pub destructible: bool,
    /// Invalid (removed from the world) once destroyed, except a felled tree's stump.
    pub body: RigidBodyHandle,
    pub collider: ColliderHandle,
    pub color: u32,
    pub timber_join: Option<TimberJoin>,
    /// A house its map lays out; see [`super::house_layout::HousePlan`].
    pub house_plan: Option<super::house_layout::HousePlan>,
    pub motion: Option<CoverMotion>,
    /// When level rules first saw this cover destroyed; the base game never reads it.
    pub fallen_at: Option<f64>,
    /// A cottage's, a watchtower's, a timber wall's or a crate's structure: its parts,
    /// which of them are gone and their colliders.
    pub structure: Option<super::structure_physics::StructureState>,
}

/// Planar projectile state. vx/vz are metres per second; life is remaining seconds.
#[derive(Clone, Debug, PartialEq, Default)]
pub struct Shot {
    pub id: u32,
    pub x: f64,
    pub z: f64,
    /// Combat height at the muzzle; hit detection remains on the arena plane. Defaults to 1.
    pub y: Option<f64>,
    pub recap_hit: bool,
    /// Render height at the muzzle; may differ from the combat lane.
    pub visual_y: Option<f64>,
    /// Target selected when a bot-fired TOW is launched; guidance is render-independent.
    pub target_id: Option<u32>,
    pub target_life: Option<u32>,
    pub owner: u32,
    /// Owner's life generation when fired, to keep XP attached to that life.
    pub owner_life: Option<u32>,
    /// A fill bot fired it (a multiplayer difficulty scales fill bots' damage).
    pub owner_fill_bot: bool,
    pub team: Team,
    pub vx: f64,
    pub vz: f64,
    pub damage: f64,
    pub bounces: u32,
    /// Set by the first bounce. Until then the shell passes through the tank that fired it,
    /// whose hull it starts beside; a reflected shell can strike its shooter.
    pub ricocheted: bool,
    pub life: f64,
    pub weapon: Weapon,
    /// One shell interception for a fresh piercing round, zero otherwise.
    pub piercing: u32,
    /// Metres an HE shell that struck a cottage flies on before it bursts.
    pub fuse: Option<f64>,
    /// Two fresh piercing rounds pass through each other exactly once.
    pub pierced_shot: Option<u32>,
    /// The bodies a structure's part came down as when this shell broke it and flew on
    /// (an HE round on its fuse, an armour-piercing round): it went through that part, so
    /// it never meets them again where they start, round it.
    pub loosened: Vec<RigidBodyHandle>,
    /// A defense gets one chance per projectile, even after a miss or bounce.
    pub laser_checked_by: Vec<u32>,
    /// The trees whose leaves it has flown through ([`SimEventType::Rustle`]).
    pub rustled: Vec<u32>,
}

impl Shot {
    /// Who fired it, as they were then.
    pub fn firer(&self) -> Option<Firer> {
        self.owner_life.map(|life| Firer {
            life,
            fill_bot: self.owner_fill_bot,
        })
    }

    /// The combat lane height, one metre when a test or probe leaves it unset.
    pub fn combat_y(&self) -> f64 {
        self.y.unwrap_or(1.0)
    }

    /// The shell as it stands for resolving a contact, which reads neither the bodies it
    /// passes through nor the defenses that tried it: a copy with those lists empty, so
    /// a contact clones no list.
    pub(crate) fn contact_copy(&self) -> Shot {
        Shot {
            loosened: Vec::new(),
            laser_checked_by: Vec::new(),
            rustled: Vec::new(),
            ..*self
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Mine {
    pub id: u32,
    pub owner: u32,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub owner_life: Option<u32>,
    /// A fill bot laid it (a multiplayer difficulty scales fill bots' damage).
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub owner_fill_bot: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub damage: Option<f64>,
    pub team: Team,
    pub x: f64,
    pub z: f64,
    pub arm: f64,
    pub life: f64,
}

impl Mine {
    /// Who laid it, as they were then.
    pub fn firer(&self) -> Option<Firer> {
        self.owner_life.map(|life| Firer {
            life,
            fill_bot: self.owner_fill_bot,
        })
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Pickup {
    pub id: u32,
    pub kind: PickupKind,
    pub x: f64,
    pub z: f64,
    pub available: bool,
    pub cooldown: f64,
    /// Starting duration for the current cooldown, used by the refill indicator.
    pub cooldown_duration: f64,
}

/// A physical debris piece; bounded by `Simulation::max_fragments`.
#[derive(Clone, Debug, Default)]
pub struct Fragment {
    pub id: u32,
    pub body: RigidBodyHandle,
    pub life: f64,
    pub size: f64,
    pub color: u32,
    pub shape: Option<FragmentShape>,
    pub dimensions: Option<Point3>,
    pub material: Option<DebrisMaterial>,
    pub source_kind: Option<CoverKind>,
    /// The parts of a structure this body is (they fell together), and how it is
    /// landing and settling.
    pub structure: Option<super::structure_physics::StructureDebris>,
    pub expires_at: Option<f64>,
    /// Simulation timestamp for the 2.5-second tank wreck darkening.
    pub created_at: Option<f64>,
    pub wreck: Option<VehicleKind>,
    pub part: Option<WreckPart>,
    pub team: Option<Team>,
}

impl Fragment {
    /// The parts of a structure this body is, if it is one's.
    pub fn structure_parts(&self) -> Option<super::structure::PartSet> {
        self.structure.map(|debris| debris.parts)
    }

    /// Whether this body is fallen parts of the structure of cover `cover` (by index).
    pub fn of_structure(&self, cover: usize) -> bool {
        self.structure.is_some_and(|debris| debris.cover == cover)
    }

    /// A plain fragment record for `body`; callers set the optional fields they need.
    pub fn new(id: u32, body: RigidBodyHandle, life: f64, size: f64, color: u32) -> Self {
        Self {
            id,
            body,
            life,
            size,
            color,
            ..Self::default()
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum DamageCause {
    Standard,
    Spread,
    Rocket,
    Ricochet,
    Piercing,
    Tow,
    Mine,
    Drum,
    Interception,
    Explosion,
}

impl DamageCause {
    /// The serialized name.
    pub const fn as_str(self) -> &'static str {
        match self {
            DamageCause::Standard => "standard",
            DamageCause::Spread => "spread",
            DamageCause::Rocket => "rocket",
            DamageCause::Ricochet => "ricochet",
            DamageCause::Piercing => "piercing",
            DamageCause::Tow => "tow",
            DamageCause::Mine => "mine",
            DamageCause::Drum => "drum",
            DamageCause::Interception => "interception",
            DamageCause::Explosion => "explosion",
        }
    }

    /// Whether the damage came from a fired round (rocket splash included), rather than a
    /// mine, a drum, an interception or another explosion.
    pub const fn fired(self) -> bool {
        matches!(
            self,
            DamageCause::Standard
                | DamageCause::Spread
                | DamageCause::Rocket
                | DamageCause::Ricochet
                | DamageCause::Piercing
                | DamageCause::Tow
        )
    }
}

impl From<Weapon> for DamageCause {
    fn from(weapon: Weapon) -> Self {
        match weapon {
            Weapon::Standard => DamageCause::Standard,
            Weapon::Spread => DamageCause::Spread,
            Weapon::Rocket => DamageCause::Rocket,
            Weapon::Ricochet => DamageCause::Ricochet,
            Weapon::Piercing => DamageCause::Piercing,
            Weapon::Tow => DamageCause::Tow,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct DamageSource {
    pub cause: DamageCause,
    pub origin: Vec2,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum SimEventType {
    DebrisImpact,
    Notice,
    Shot,
    Impact,
    Explosion,
    Destroy,
    Death,
    Pickup,
    Respawn,
    Hurt,
    Ricochet,
    Laser,
    Promotion,
    /// A shell burst a loose crate section or watchtower piece into splinters and
    /// flew on: `x`/`z`/`height` where, `size` the piece's longest side, `color` its
    /// paint, `cover_kind` what it came from and `from` a point back along the shell.
    Shatter,
    /// A shell flew through a tree's leaves: `x`/`z`/`height` where, `id` the tree's
    /// cover. They spray; nothing breaks.
    Rustle,
    /// First contact of a falling tree or roof, at the fallen body's position.
    Landing,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum DeathStyle {
    Burnout,
}

/// A presentation/audio cue produced by one tick. Consumers drain `Simulation::events`;
/// the queue is capped at `SIMULATION_RULES.max_pending_events`.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SimEvent {
    #[serde(rename = "type")]
    pub kind: SimEventType,
    /// This impact shares its sound with a bounce. Set before prediction
    /// can separate the two effects, without adding a field to the wire format.
    #[serde(skip)]
    pub ricochet_contact: bool,
    pub x: f64,
    pub z: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub owner: Option<u32>,
    /// The life the owner fired on. A death with a life and no owner was dealt by an
    /// earlier occupant of a seat's ordnance: its killer is unknown, not the yard.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub owner_life: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub weapon: Option<Weapon>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub team: Option<Team>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub size: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub color: Option<u32>,
    /// Where the effect came from: a laser's beam origin, or for a cargo crate's
    /// impact or destruction a point a metre back along the shell or blast that
    /// struck it, which its splinters fly away from.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from: Option<Point3>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub death_style: Option<DeathStyle>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub material: Option<DebrisMaterial>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub force: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub damage_source: Option<DamageSource>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cover_kind: Option<CoverKind>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub height: Option<f64>,
}

impl SimEvent {
    /// Whether the viewer's weapon hit an enemy, including a hit that wrecked it.
    pub fn is_enemy_hit_by(&self, viewer: u32, team: Option<Team>) -> bool {
        matches!(self.kind, SimEventType::Hurt | SimEventType::Death)
            && self.owner == Some(viewer)
            && self.team != team
    }

    /// An event of `kind` at a planar position with every optional field unset.
    pub fn at(kind: SimEventType, x: f64, z: f64) -> Self {
        Self {
            kind,
            ricochet_contact: false,
            x,
            z,
            id: None,
            owner: None,
            owner_life: None,
            weapon: None,
            team: None,
            size: None,
            label: None,
            color: None,
            from: None,
            death_style: None,
            material: None,
            force: None,
            damage_source: None,
            cover_kind: None,
            height: None,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum MatchPhase {
    #[default]
    Ready,
    Playing,
    Paused,
    Results,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Match {
    pub phase: MatchPhase,
    pub time: f64,
    pub scores: [u32; 2],
    pub overtime: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ended_early: Option<bool>,
    pub winner: Option<Team>,
    pub round: u32,
}

impl TimberWall {
    /// A timber cover's wall.
    pub fn of(cover: &Cover) -> Self {
        Self {
            x: cover.x,
            z: cover.z,
            w: cover.w,
            h: cover.h,
            d: cover.d,
            color: cover.color,
            join: cover.timber_join,
        }
    }
}
