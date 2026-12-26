//! Which sounds a drained event batch plays, how loud and from which side
//! (`src/game/audio.ts` before the shells only played them). Both shells start the
//! planned sounds as they come; the page's Howler and the desktop's kira keep only the
//! voices and the master volume.
//!
//! Rate limits keep a burst of bot shots, blasts or breaking cover from stacking into
//! noise. They run on the frame clock the shell passes to `frame`, whether or not the
//! shell is playing sound yet.

use serde::{Serialize, Serializer};
use sloppy_core::sim::{
    CoverKind, DeathStyle, GameMode, Match, MatchPhase, SimEventType, Team, Vec2, Weapon,
};

use crate::events::PendingEvent;

/// Milliseconds a throttled kind waits after it last played.
const HIT_INTERVAL_MS: f64 = 80.0;
const IMPACT_INTERVAL_MS: f64 = 25.0;
const BOT_SHOT_INTERVAL_MS: f64 = 35.0;
const EXPLOSION_INTERVAL_MS: f64 = 70.0;
const DESTRUCTION_INTERVAL_MS: f64 = 80.0;
const LANDING_INTERVAL_MS: f64 = 260.0;
const LASER_INTERVAL_MS: f64 = 50.0;
/// Events farther than this from the listener stay silent.
const AUDIBLE_DISTANCE: f64 = 38.0;
/// Like Roblox's SoundPlanner, let a nearby effect follow a distant one even
/// if it arrives in the next frame, before the interval expires.
const CLOSE_DISTANCE: f64 = 12.0;
/// The distance at which the fade would reach zero; `MIN_DISTANCE_GAIN` holds it above.
const FADE_DISTANCE: f64 = 40.0;
const MIN_DISTANCE_GAIN: f64 = 0.05;
/// Sideways distance at which a sound is fully in one speaker.
const STEREO_DISTANCE: f64 = 25.0;
/// The player's own hit tick: quiet and centred.
const HIT_GAIN: f64 = 0.14;
/// Each kind's gain at the listener, before the distance fade.
const EXPLOSION_GAIN: f64 = 0.45;
const DESTRUCTION_GAIN: f64 = 0.24;
// Let the player hear their own fire through a close volley. Guided
// launches keep full volume as a warning, regardless of the shooter.
const SHOT_GAIN: f64 = 0.25;
const FIELD_SHOT_GAIN: f64 = 0.16;
const LASER_GAIN: f64 = 0.12;
const OTHER_GAIN: f64 = 0.18;
/// A shorter, higher contact for a shell that keeps flying. Use the impact
/// pool so bounces never displace a player's muzzle sound.
const BOUNCE_RATE: f32 = 1.75;
/// Warn of a guided Hunter launch with a higher rocket report.
const TOW_RATE: f32 = 1.32;

/// Battle effects and result stings, each one file `audio/<name>.mp3` of the shells.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Sound {
    Shot,
    ShotSpread,
    ShotRocket,
    ShotRicochet,
    ShotPiercing,
    Explosion,
    WoodBreak,
    RubbleBreak,
    TreeFell,
    TreeLand,
    RoofLand,
    TowerLand,
    MineSet,
    Impact,
    Pickup,
    Hit,
    Laser,
    Promotion,
    Victory,
    Defeat,
}

impl Sound {
    pub const ALL: [Sound; 20] = [
        Sound::Shot,
        Sound::ShotSpread,
        Sound::ShotRocket,
        Sound::ShotRicochet,
        Sound::ShotPiercing,
        Sound::Explosion,
        Sound::WoodBreak,
        Sound::RubbleBreak,
        Sound::TreeFell,
        Sound::TreeLand,
        Sound::RoofLand,
        Sound::TowerLand,
        Sound::MineSet,
        Sound::Impact,
        Sound::Pickup,
        Sound::Hit,
        Sound::Laser,
        Sound::Promotion,
        Sound::Victory,
        Sound::Defeat,
    ];

    /// The file name, which is also how the page's JSON names the sound.
    pub const fn name(self) -> &'static str {
        match self {
            Sound::Shot => "shot",
            Sound::ShotSpread => "shot-spread",
            Sound::ShotRocket => "shot-rocket",
            Sound::ShotRicochet => "shot-ricochet",
            Sound::ShotPiercing => "shot-piercing",
            Sound::Explosion => "explosion",
            Sound::WoodBreak => "wood-break",
            Sound::RubbleBreak => "rubble-break",
            Sound::TreeFell => "tree-fell",
            Sound::TreeLand => "tree-land",
            Sound::RoofLand => "roof-land",
            Sound::TowerLand => "tower-land",
            Sound::MineSet => "mine-set",
            Sound::Impact => "impact",
            Sound::Pickup => "pickup",
            Sound::Hit => "hit",
            Sound::Laser => "laser",
            Sound::Promotion => "promotion",
            Sound::Victory => "victory",
            Sound::Defeat => "defeat",
        }
    }
}

impl Serialize for Sound {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(self.name())
    }
}

/// One sound to start: which, how loud (linear, before the master volume) and where
/// (-1 left to 1 right).
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
pub struct PlannedSound {
    pub sound: Sound,
    /// The typed shells control pitch. Preserve the engine's event JSON.
    #[serde(skip)]
    pub playback_rate: f32,
    pub gain: f64,
    pub pan: f64,
}

/// Roblox's knockout chime, pitched above an ammunition pickup.
const KNOCKOUT: PlannedSound = PlannedSound {
    sound: Sound::Pickup,
    playback_rate: 1.45,
    gain: 0.14,
    pan: 0.0,
};

/// The final score gets one musical sting. The tank's own destruction
/// already closes a failed Solo run.
pub fn result_cues(
    previous: Option<&Match>,
    result: &Match,
    viewer: Team,
    mode: GameMode,
) -> &'static [PlannedSound] {
    const WIN: [PlannedSound; 1] = [PlannedSound {
        sound: Sound::Victory,
        playback_rate: 1.0,
        gain: 0.46,
        pan: 0.0,
    }];
    const LOSS: [PlannedSound; 1] = [PlannedSound {
        sound: Sound::Defeat,
        ..WIN[0]
    }];
    if result.phase != MatchPhase::Results
        || result.ended_early == Some(true)
        || previous.is_some_and(|old| old.phase == MatchPhase::Results && old.round == result.round)
    {
        return &[];
    }
    match result.winner {
        Some(team) if team == viewer => &WIN,
        Some(_) if mode == GameMode::Team => &LOSS,
        _ => &[],
    }
}

/// One rate-limited family of field sounds. A close sound restarts the wait
/// for both ranges. A distant one only starts a wait for other distant sounds.
#[derive(Clone, Debug, Default)]
struct SoundLimit {
    last: Option<f64>,
    close: bool,
    /// Slot in this batch where a louder event can replace an earlier one.
    replaceable: Option<usize>,
}

/// The frame clock and when each throttled kind last played, in milliseconds.
#[derive(Clone, Debug, Default)]
pub struct SoundPlanner {
    now: f64,
    hit: Option<f64>,
    near_impacts: [Option<f64>; 2],
    far_left_impact: SoundLimit,
    far_right_impact: SoundLimit,
    shot: SoundLimit,
    tow: SoundLimit,
    explosion: SoundLimit,
    destruction: SoundLimit,
    landing: SoundLimit,
    laser: SoundLimit,
}

impl SoundPlanner {
    /// The `now` the shell passed to `frame`: the next drain hears its events then.
    pub fn set_clock(&mut self, now: f64) {
        self.now = now;
    }

    /// The sounds `events` play, in order, heard from `listener` whose screen right is
    /// `right` (first person turns it with the view).
    pub fn plan(
        &mut self,
        events: &[PendingEvent],
        listener: Vec2,
        right: Vec2,
    ) -> Vec<PlannedSound> {
        let mut sounds = Vec::new();
        self.plan_into(events, listener, right, &mut sounds);
        sounds
    }

    /// [`SoundPlanner::plan`] onto the end of `sounds`.
    pub fn plan_into(
        &mut self,
        events: &[PendingEvent],
        listener: Vec2,
        right: Vec2,
        sounds: &mut Vec<PlannedSound>,
    ) {
        // Earlier batches have already started playing. Only this drain's
        // voices can be replaced, even when two drains share a timestamp.
        self.shot.replaceable = None;
        self.tow.replaceable = None;
        self.explosion.replaceable = None;
        self.destruction.replaceable = None;
        self.landing.replaceable = None;
        self.laser.replaceable = None;
        self.far_left_impact.replaceable = None;
        self.far_right_impact.replaceable = None;
        let start = sounds.len();
        let mut knockout = false;
        for pending in events {
            knockout |= pending.player_hit
                && pending
                    .feedback
                    .feed
                    .as_ref()
                    .is_some_and(|row| row.own_kill);
            self.event(pending, listener, right, sounds);
        }
        // Confirm the score even when the wreck is far away or a recent hit
        // silences the tick. One chime covers a volley or its promotion.
        if knockout
            && !sounds[start..]
                .iter()
                .any(|cue| cue.sound == Sound::Promotion)
        {
            sounds.push(KNOCKOUT);
        }
    }

    /// The player's hit tick first, then the event's own sound if it is near enough and
    /// its kind has not played too recently.
    fn event(
        &mut self,
        pending: &PendingEvent,
        listener: Vec2,
        right: Vec2,
        sounds: &mut Vec<PlannedSound>,
    ) {
        let now = self.now;
        let event = &pending.event;
        // One quiet, centred tick even when several spread pellets land together.
        if pending.player_hit && ready(self.hit, now, HIT_INTERVAL_MS) {
            self.hit = Some(now);
            sounds.push(PlannedSound {
                sound: Sound::Hit,
                playback_rate: 1.0,
                gain: HIT_GAIN,
                pan: 0.0,
            });
        }
        let distance = (event.x - listener.x).hypot(event.z - listener.z);
        if distance > AUDIBLE_DISTANCE {
            return;
        }
        // The sound, its kind's gain, and for a throttled kind when it last played and
        // how long it waits. A silent event (a drum's shell, another tank's promotion)
        // spends no interval.
        let (sound, kind_gain, mut throttle) = match event.kind {
            SimEventType::Shot if event.weapon == Some(Weapon::Tow) => (
                Sound::ShotRocket,
                SHOT_GAIN,
                Some((&mut self.tow, BOT_SHOT_INTERVAL_MS)),
            ),
            SimEventType::Shot => (
                shot_sound(event.weapon),
                if pending.own {
                    SHOT_GAIN
                } else {
                    FIELD_SHOT_GAIN
                },
                Some((&mut self.shot, BOT_SHOT_INTERVAL_MS)),
            ),
            // Other tanks’ burnouts stay inside the hull. The player's own destruction
            // also closes a failed Solo run, which has no separate loss cue.
            SimEventType::Death
                if !pending.own && event.death_style == Some(DeathStyle::Burnout) =>
            {
                return;
            }
            SimEventType::Explosion | SimEventType::Death => (
                Sound::Explosion,
                EXPLOSION_GAIN,
                Some((&mut self.explosion, EXPLOSION_INTERVAL_MS)),
            ),
            SimEventType::Laser => (
                Sound::Laser,
                LASER_GAIN,
                Some((&mut self.laser, LASER_INTERVAL_MS)),
            ),
            // The tower already announces destruction at deck contact. A tree
            // snaps before it lands, and a slope can fall off a standing house.
            SimEventType::Landing | SimEventType::Shatter | SimEventType::Destroy => {
                let Some(sound) = destruction_sound(event.kind, event.cover_kind) else {
                    return;
                };
                let throttle = match sound {
                    Sound::TowerLand | Sound::TreeLand | Sound::RoofLand => {
                        (&mut self.landing, LANDING_INTERVAL_MS)
                    }
                    _ => (&mut self.destruction, DESTRUCTION_INTERVAL_MS),
                };
                (sound, DESTRUCTION_GAIN, Some(throttle))
            }
            // Match the pickup toast. A nearby tank collecting a crate should
            // never sound like the player's own ammunition was refilled.
            SimEventType::Pickup if pending.own => (Sound::Pickup, OTHER_GAIN, None),
            SimEventType::Promotion if pending.own => (Sound::Promotion, OTHER_GAIN, None),
            // The bounce already rang, possibly on an earlier predicted frame.
            SimEventType::Impact if event.ricochet_contact => return,
            SimEventType::Impact | SimEventType::Ricochet => (Sound::Impact, OTHER_GAIN, None),
            _ => return,
        };
        let planned = PlannedSound {
            sound,
            playback_rate: match event.kind {
                SimEventType::Ricochet => BOUNCE_RATE,
                SimEventType::Shot if event.weapon == Some(Weapon::Tow) => TOW_RATE,
                _ => 1.0,
            },
            gain: kind_gain * distance_gain(distance),
            pan: stereo_pan(Vec2::new(event.x, event.z), listener, right),
        };
        // Keep two close impacts and the loudest stop on each distant flank
        // in this batch. A ricochet shares the sample but has its own cue.
        if event.kind == SimEventType::Impact {
            if distance <= CLOSE_DISTANCE {
                let [first, second] = &mut self.near_impacts;
                if ready(*first, now, IMPACT_INTERVAL_MS) {
                    *first = Some(now);
                } else if ready(*second, now, IMPACT_INTERVAL_MS) {
                    *second = Some(now);
                } else {
                    return;
                }
            } else {
                let flank = if planned.pan < 0.0 {
                    &mut self.far_left_impact
                } else {
                    &mut self.far_right_impact
                };
                throttle = Some((flank, IMPACT_INTERVAL_MS));
            }
        }
        if let Some((limit, interval)) = throttle {
            // The player's own shots always play, and restart the bots' interval.
            let own_shot = pending.own && event.kind == SimEventType::Shot;
            let close = distance <= CLOSE_DISTANCE;
            if !own_shot {
                if let Some(slot) = limit.replaceable {
                    if planned.gain > sounds[slot].gain {
                        sounds[slot] = planned;
                        limit.close = close;
                    }
                    return;
                }
                if (limit.close || !close) && !ready(limit.last, now, interval) {
                    return;
                }
            }
            limit.last = Some(now);
            limit.close = close || own_shot;
            limit.replaceable = (!own_shot).then_some(sounds.len());
        }
        sounds.push(planned);
    }
}

/// Whether a kind that last played at `last` may play again at `now`.
fn ready(last: Option<f64>, now: f64, interval: f64) -> bool {
    last.is_none_or(|last| now - last >= interval)
}

/// A weapon's firing sound; a shot that names none fired a standard shell.
fn shot_sound(weapon: Option<Weapon>) -> Sound {
    match weapon.unwrap_or_default() {
        Weapon::Standard => Sound::Shot,
        Weapon::Spread => Sound::ShotSpread,
        Weapon::Rocket | Weapon::Tow => Sound::ShotRocket,
        Weapon::Ricochet => Sound::ShotRicochet,
        Weapon::Piercing => Sound::ShotPiercing,
    }
}

/// Drums emit a separate blast event, so their shell plays nothing of its own. A shell
/// bursting a loose crate board or a watchtower part (`shatter`) breaks wood.
fn destruction_sound(kind: SimEventType, cover_kind: Option<CoverKind>) -> Option<Sound> {
    match (kind, cover_kind) {
        (SimEventType::Landing, Some(CoverKind::Tree)) => Some(Sound::TreeLand),
        (SimEventType::Landing, Some(CoverKind::House)) => Some(Sound::RoofLand),
        (SimEventType::Destroy, Some(CoverKind::Tower)) => Some(Sound::TowerLand),
        (SimEventType::Shatter, _) => Some(Sound::WoodBreak),
        (SimEventType::Destroy, Some(CoverKind::Drum)) => None,
        (SimEventType::Destroy, Some(CoverKind::Tree)) => Some(Sound::TreeFell),
        (SimEventType::Destroy, Some(CoverKind::Timber | CoverKind::Cargo)) => {
            Some(Sound::WoodBreak)
        }
        (SimEventType::Destroy, _) => Some(Sound::RubbleBreak),
        _ => None,
    }
}

/// Distance fade, never quite silent within the audible range.
fn distance_gain(distance: f64) -> f64 {
    (1.0 - distance / FADE_DISTANCE).max(MIN_DISTANCE_GAIN)
}

/// Stereo position from how far the event lies along screen right.
fn stereo_pan(event: Vec2, listener: Vec2, right: Vec2) -> f64 {
    let across = (event.x - listener.x) * right.x + (event.z - listener.z) * right.z;
    (across / STEREO_DISTANCE).clamp(-1.0, 1.0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use sloppy_core::sim::SimEvent;

    const ORIGIN: Vec2 = Vec2 { x: 0.0, z: 0.0 };
    const RIGHT: Vec2 = Vec2 { x: 1.0, z: 0.0 };
    const SILENT: [Sound; 0] = [];

    #[test]
    fn result_cues_follow_the_final_score_once_and_stay_quiet_on_early_exits() {
        use sloppy_core::sim::match_state::new_match;
        let mut result = new_match(3);
        let cues = |old: Option<&Match>, state: &Match| {
            result_cues(old, state, Team::Blue, GameMode::Team)
        };
        result.winner = Some(Team::Blue);
        assert!(cues(None, &result).is_empty());
        result.phase = MatchPhase::Results;
        let win = cues(None, &result);
        assert_eq!(win.len(), 1);
        assert_eq!(
            (win[0].sound, win[0].pan, win[0].playback_rate),
            (Sound::Victory, 0.0, 1.0)
        );
        assert_eq!(result_cues(None, &result, Team::Blue, GameMode::Solo), win);
        assert!(cues(Some(&result), &result).is_empty());
        let mut next = result.clone();
        next.round += 1;
        assert_eq!(cues(Some(&result), &next), win);
        result.ended_early = Some(true);
        assert!(cues(None, &result).is_empty());
        result.ended_early = None;
        result.winner = None;
        assert!(cues(None, &result).is_empty());
        result.winner = Some(Team::Red);
        assert!(matches!(
            cues(None, &result),
            [PlannedSound {
                sound: Sound::Defeat,
                ..
            }]
        ));
        assert!(result_cues(None, &result, Team::Blue, GameMode::Solo).is_empty());
    }

    fn event(kind: SimEventType, x: f64, z: f64) -> PendingEvent {
        PendingEvent {
            event: SimEvent::at(kind, x, z),
            player_hit: false,
            own: false,
            damage_angle: None,
            feedback: Default::default(),
        }
    }

    fn destroy(cover_kind: CoverKind) -> PendingEvent {
        let mut destroy = event(SimEventType::Destroy, 0.0, 0.0);
        destroy.event.cover_kind = Some(cover_kind);
        destroy
    }

    /// The sounds `events` play at `now` (ms) from the origin, facing north.
    fn plan_at(planner: &mut SoundPlanner, now: f64, events: &[PendingEvent]) -> Vec<Sound> {
        planner.set_clock(now);
        planner
            .plan(events, ORIGIN, RIGHT)
            .iter()
            .map(|planned| planned.sound)
            .collect()
    }

    /// The one sound `event` plays on a fresh planner.
    fn only(event: &PendingEvent) -> Option<PlannedSound> {
        let sounds = SoundPlanner::default().plan(std::slice::from_ref(event), ORIGIN, RIGHT);
        assert!(sounds.len() <= 1, "{sounds:?}");
        sounds.first().copied()
    }

    #[test]
    fn distant_impacts_leave_room_for_two_nearby_stops_and_recover_independently() {
        let mut planner = SoundPlanner::default();
        let impact = |x| event(SimEventType::Impact, x, 0.0);
        let flanks = [impact(-20.0), impact(-19.0), impact(20.0), impact(19.0)];
        let sounds = planner.plan(&flanks, ORIGIN, RIGHT);
        assert_eq!(
            sounds,
            [only(&flanks[1]).unwrap(), only(&flanks[3]).unwrap()]
        );
        let close = |planner: &mut SoundPlanner, now| plan_at(planner, now, &[impact(12.0)]);
        assert_eq!(close(&mut planner, 1.0), [Sound::Impact]);
        assert_eq!(close(&mut planner, 2.0), [Sound::Impact]);
        assert_eq!(close(&mut planner, 25.0), SILENT);
        assert_eq!(plan_at(&mut planner, 25.0, &flanks), [Sound::Impact; 2]);
        assert_eq!(close(&mut planner, 26.0), [Sound::Impact]);
        assert_eq!(close(&mut planner, 27.0), [Sound::Impact]);
    }

    #[test]
    fn each_flank_keeps_its_loudest_impact_only_within_the_current_drain() {
        for side in [-1.0, 1.0] {
            let faint = event(SimEventType::Impact, side * 38.0, 0.0);
            let loud = event(SimEventType::Impact, side * 13.0, 0.0);
            let expected = only(&loud).unwrap();
            for batch in [[faint.clone(), loud.clone()], [loud.clone(), faint.clone()]] {
                let mut planner = SoundPlanner::default();
                assert_eq!(planner.plan(&batch, ORIGIN, RIGHT), [expected]);
            }

            let mut planner = SoundPlanner::default();
            let mut sounds = planner.plan(std::slice::from_ref(&faint), ORIGIN, RIGHT);
            let next = std::slice::from_ref(&loud);
            planner.plan_into(next, ORIGIN, RIGHT, &mut sounds);
            assert_eq!(sounds, [only(&faint).unwrap()]);
            assert_eq!(plan_at(&mut planner, 24.0, next), SILENT);
            assert_eq!(plan_at(&mut planner, 25.0, next), [Sound::Impact]);
        }
    }

    #[test]
    fn impact_limits_follow_the_camera_and_leave_bounces_and_own_hits_alone() {
        let mut planner = SoundPlanner::default();
        let right = Vec2::new(0.0, 1.0);
        let impact = |z| event(SimEventType::Impact, 0.0, z);
        let pair = [impact(-20.0), impact(20.0)];
        let sounds = planner.plan(
            &[impact(-39.0), pair[0].clone(), pair[1].clone()],
            ORIGIN,
            right,
        );
        assert_eq!(sounds.len(), 2);
        assert_eq!((sounds[0].pan, sounds[1].pan), (-0.8, 0.8));

        let mut contact = impact(0.0);
        contact.event.ricochet_contact = true;
        let burst = [contact, impact(0.0), impact(0.0), impact(0.0)];
        assert_eq!(plan_at(&mut planner, 0.0, &burst), [Sound::Impact; 2]);
        let bounce = event(SimEventType::Ricochet, 0.0, 0.0);
        let wreck = room_wreck(Some(7), 8, Team::Red);
        let sounds = planner.plan(&[impact(0.0), bounce, wreck], ORIGIN, right);
        assert_eq!(sounds.len(), 3);
        assert_eq!(sounds[0].playback_rate, BOUNCE_RATE);
        assert_eq!(sounds[1].sound, Sound::Hit);
        assert_eq!(sounds[2], KNOCKOUT);
    }

    #[test]
    fn a_bounce_and_its_contact_make_one_sound_but_separate_contacts_still_play() {
        let mut bounce = event(SimEventType::Ricochet, 4.0, 8.0);
        bounce.event.size = Some(0.6);
        bounce.event.id = Some(7);
        let mut contact = event(SimEventType::Impact, 4.0, 8.0);
        contact.event.size = Some(0.6);
        let mut paired = contact.clone();
        paired.event.ricochet_contact = true;
        let plan = |events: &[PendingEvent]| SoundPlanner::default().plan(events, ORIGIN, RIGHT);
        let single = plan(std::slice::from_ref(&bounce));
        assert_eq!(single.len(), 1);
        let stop = only(&contact).unwrap();
        assert!(single[0].playback_rate > stop.playback_rate);
        assert_eq!(stop.playback_rate, 1.0);
        assert_eq!(single[0].sound, Sound::Impact);
        assert_eq!((single[0].gain, single[0].pan), (stop.gain, stop.pan));
        assert_eq!(plan(&[bounce.clone(), paired]), single);
        assert_eq!(plan(&[bounce.clone(), contact.clone()]), [single[0], stop]);
        assert_eq!(plan(&[contact.clone(), contact.clone()]).len(), 2);
    }

    #[test]
    fn a_late_ricochet_contact_is_silent_without_hiding_a_hit_or_another_impact() {
        let mut planner = SoundPlanner::default();
        let bounce = event(SimEventType::Ricochet, 4.0, 8.0);
        assert_eq!(plan_at(&mut planner, 0.0, &[bounce]), [Sound::Impact]);
        let stop = event(SimEventType::Impact, 4.0, 8.0);
        let mut contact = stop.clone();
        contact.event.ricochet_contact = true;
        assert_eq!(
            plan_at(&mut planner, 17.0, std::slice::from_ref(&contact)),
            SILENT
        );
        contact.player_hit = true;
        assert_eq!(
            plan_at(&mut planner, 34.0, &[contact, stop]),
            [Sound::Hit, Sound::Impact]
        );
    }

    #[test]
    fn gain_fades_with_distance_to_a_floor() {
        assert_eq!(distance_gain(0.0), 1.0);
        assert!((distance_gain(20.0) - 0.5).abs() < 1e-12);
        assert_eq!(distance_gain(39.0), MIN_DISTANCE_GAIN);
        let blast = only(&event(SimEventType::Explosion, 0.0, 20.0)).unwrap();
        assert!((blast.gain - EXPLOSION_GAIN * 0.5).abs() < 1e-12);
    }

    #[test]
    fn stereo_pans_along_the_listeners_right_which_first_person_turns() {
        assert!((stereo_pan(Vec2::new(12.5, 3.0), ORIGIN, RIGHT) - 0.5).abs() < 1e-12);
        assert_eq!(stereo_pan(Vec2::new(-30.0, 0.0), ORIGIN, RIGHT), -1.0);
        // First person turned a quarter: screen right is world -Z.
        let turned = Vec2::new(0.0, -1.0);
        assert_eq!(stereo_pan(Vec2::new(0.0, 50.0), ORIGIN, turned), -1.0);
        // An explosion 30 m along +Z: centred facing north, fully right facing +X.
        let blast = [event(SimEventType::Explosion, 0.0, 30.0)];
        let pans = [RIGHT, Vec2::new(0.0, 1.0)]
            .map(|right| SoundPlanner::default().plan(&blast, ORIGIN, right)[0].pan);
        assert_eq!(pans, [0.0, 1.0]);
    }

    #[test]
    fn cover_destruction_uses_material_sounds_while_drums_defer_to_their_blast() {
        for wood in [CoverKind::Timber, CoverKind::Cargo] {
            assert_eq!(
                destruction_sound(SimEventType::Destroy, Some(wood)),
                Some(Sound::WoodBreak)
            );
        }
        for rubble in [CoverKind::Rock, CoverKind::Concrete, CoverKind::House] {
            assert_eq!(
                destruction_sound(SimEventType::Destroy, Some(rubble)),
                Some(Sound::RubbleBreak)
            );
        }
        assert_eq!(
            destruction_sound(SimEventType::Destroy, None),
            Some(Sound::RubbleBreak)
        );
        assert_eq!(
            destruction_sound(SimEventType::Destroy, Some(CoverKind::Drum)),
            None
        );
        assert_eq!(destruction_sound(SimEventType::Death, None), None);
        assert_eq!(
            destruction_sound(SimEventType::Impact, Some(CoverKind::Tree)),
            None
        );
        // A shell bursting a loose crate board or breaking a watchtower part.
        for kind in [CoverKind::Cargo, CoverKind::Tower] {
            assert_eq!(
                destruction_sound(SimEventType::Shatter, Some(kind)),
                Some(Sound::WoodBreak)
            );
        }
    }

    #[test]
    fn events_choose_their_sound_and_kind_gain() {
        let mut shot = event(SimEventType::Shot, 0.0, 0.0);
        let voice = only(&shot).unwrap();
        assert_eq!((voice.sound, voice.gain), (Sound::Shot, FIELD_SHOT_GAIN));
        shot.own = true;
        assert_eq!(only(&shot).unwrap().gain, SHOT_GAIN);
        for (weapon, sound) in [
            (Weapon::Standard, Sound::Shot),
            (Weapon::Spread, Sound::ShotSpread),
            (Weapon::Rocket, Sound::ShotRocket),
            (Weapon::Tow, Sound::ShotRocket),
            (Weapon::Ricochet, Sound::ShotRicochet),
            (Weapon::Piercing, Sound::ShotPiercing),
        ] {
            shot.event.weapon = Some(weapon);
            let voice = only(&shot).unwrap();
            assert_eq!(voice.sound, sound);
            if weapon == Weapon::Tow {
                assert!(voice.playback_rate > 1.2);
            } else {
                assert_eq!(voice.playback_rate, 1.0);
            }
        }
        let voice = only(&event(SimEventType::Death, 0.0, 0.0)).unwrap();
        assert_eq!(
            (voice.sound, voice.gain),
            (Sound::Explosion, EXPLOSION_GAIN)
        );
        let voice = only(&destroy(CoverKind::House)).unwrap();
        assert_eq!(
            (voice.sound, voice.gain),
            (Sound::RubbleBreak, DESTRUCTION_GAIN)
        );
        let voice = only(&event(SimEventType::Ricochet, 0.0, 0.0)).unwrap();
        assert_eq!((voice.sound, voice.gain), (Sound::Impact, OTHER_GAIN));
        let mut pickup = event(SimEventType::Pickup, 0.0, 0.0);
        assert_eq!(only(&pickup), None);
        pickup.own = true;
        let voice = only(&pickup).unwrap();
        assert_eq!((voice.sound, voice.gain), (Sound::Pickup, OTHER_GAIN));
        let voice = only(&event(SimEventType::Laser, 0.0, 0.0)).unwrap();
        assert_eq!((voice.sound, voice.gain), (Sound::Laser, LASER_GAIN));
        // Only the viewer's own promotion chimes.
        let mut promotion = event(SimEventType::Promotion, 0.0, 0.0);
        assert_eq!(only(&promotion), None);
        promotion.own = true;
        assert_eq!(
            only(&promotion).map(|voice| voice.sound),
            Some(Sound::Promotion)
        );
        for silent in [
            SimEventType::Respawn,
            SimEventType::Hurt,
            SimEventType::Notice,
            SimEventType::DebrisImpact,
        ] {
            assert_eq!(only(&event(silent, 0.0, 0.0)), None, "{silent:?}");
        }
    }

    #[test]
    fn far_events_are_silent_but_the_hit_tick_still_plays_centred() {
        let mut hit = event(SimEventType::Impact, 39.0, 0.0);
        hit.player_hit = true;
        let sounds = SoundPlanner::default().plan(&[hit], ORIGIN, RIGHT);
        assert_eq!(
            sounds,
            [PlannedSound {
                sound: Sound::Hit,
                playback_rate: 1.0,
                gain: HIT_GAIN,
                pan: 0.0
            }]
        );
        assert!(only(&event(SimEventType::Impact, 0.0, 38.0)).is_some());
    }

    #[test]
    fn rate_limits_throttle_bots_but_not_the_players_shots() {
        let mut planner = SoundPlanner::default();
        let bot = event(SimEventType::Shot, 0.0, 0.0);
        let mut own = event(SimEventType::Shot, 0.0, 0.0);
        own.own = true;
        assert_eq!(
            plan_at(&mut planner, 1000.0, std::slice::from_ref(&bot)),
            [Sound::Shot]
        );
        assert_eq!(
            plan_at(&mut planner, 1020.0, std::slice::from_ref(&bot)),
            SILENT
        );
        assert_eq!(
            plan_at(&mut planner, 1020.0, std::slice::from_ref(&own)),
            [Sound::Shot]
        );
        // The player's shot also restarts the bot interval.
        assert_eq!(
            plan_at(&mut planner, 1040.0, std::slice::from_ref(&bot)),
            SILENT
        );
        assert_eq!(
            plan_at(&mut planner, 1055.0, std::slice::from_ref(&bot)),
            [Sound::Shot]
        );

        let blast = [event(SimEventType::Explosion, 0.0, 0.0)];
        assert_eq!(plan_at(&mut planner, 1000.0, &blast), [Sound::Explosion]);
        assert_eq!(plan_at(&mut planner, 1069.0, &blast), SILENT);
        assert_eq!(plan_at(&mut planner, 1070.0, &blast), [Sound::Explosion]);

        // Several pellets landing together tick once.
        let mut hit = event(SimEventType::Hurt, 0.0, 0.0);
        hit.player_hit = true;
        let pellets = [hit.clone(), hit.clone(), hit];
        let mut planner = SoundPlanner::default();
        let ticks = [0.0, 40.0, 80.0, 100.0].map(|now| plan_at(&mut planner, now, &pellets));
        assert_eq!(ticks, [vec![Sound::Hit], vec![], vec![Sound::Hit], vec![]]);
    }

    #[test]
    fn nearby_sounds_win_a_batch_and_can_follow_a_faint_sound_next_frame() {
        use SimEventType::*;
        for (mut far, mut near, interval) in [
            (
                event(Shot, 0.0, 0.0),
                event(Shot, 0.0, 0.0),
                BOT_SHOT_INTERVAL_MS,
            ),
            (
                event(Explosion, 0.0, 0.0),
                event(Death, 0.0, 0.0),
                EXPLOSION_INTERVAL_MS,
            ),
            (
                destroy(CoverKind::House),
                destroy(CoverKind::Tree),
                DESTRUCTION_INTERVAL_MS,
            ),
            (
                event(Laser, 0.0, 0.0),
                event(Laser, 0.0, 0.0),
                LASER_INTERVAL_MS,
            ),
        ] {
            far.event.x = -38.0;
            near.event.x = 2.0;
            let expected = only(&near).unwrap();
            for batch in [[far.clone(), near.clone()], [near.clone(), far.clone()]] {
                let mut planner = SoundPlanner::default();
                assert_eq!(planner.plan(&batch, ORIGIN, RIGHT), [expected]);
            }
            let mut planner = SoundPlanner::default();
            assert_eq!(
                plan_at(&mut planner, 0.0, std::slice::from_ref(&far)).len(),
                1
            );
            assert_eq!(
                plan_at(&mut planner, 1.0, std::slice::from_ref(&near)),
                [expected.sound]
            );
            assert_eq!(
                plan_at(&mut planner, interval, &[near, far.clone()]),
                SILENT
            );
            assert_eq!(plan_at(&mut planner, interval + 1.0, &[far]).len(), 1);
        }
    }

    #[test]
    fn a_nearby_bot_cannot_replace_the_players_own_shot() {
        let mut own = event(SimEventType::Shot, 2.0, 0.0);
        own.own = true;
        own.event.weapon = Some(Weapon::Rocket);
        let bot = event(SimEventType::Shot, 0.0, 0.0);
        assert_eq!(
            plan_at(&mut SoundPlanner::default(), 1.0, &[own, bot]),
            [Sound::ShotRocket]
        );
    }

    #[test]
    fn guided_launch_warnings_survive_muzzle_crowding_and_limit_their_own_bursts() {
        let mut own = event(SimEventType::Shot, 0.0, 0.0);
        own.own = true;
        let bot = event(SimEventType::Shot, 1.0, 0.0);
        let mut tow = event(SimEventType::Shot, 9.0, 0.0);
        tow.event.weapon = Some(Weapon::Tow);
        let mut planner = SoundPlanner::default();
        planner.plan(&[own], ORIGIN, RIGHT);
        planner.set_clock(1.0);
        let volley = [tow.clone(), bot.clone(), tow.clone()];
        let warning = only(&tow).unwrap();
        assert_eq!(
            (warning.sound, warning.playback_rate),
            (Sound::ShotRocket, TOW_RATE)
        );
        assert_eq!(planner.plan(&volley, ORIGIN, RIGHT), [warning]);
        planner.set_clock(2.0);
        assert!(
            planner
                .plan(std::slice::from_ref(&tow), ORIGIN, RIGHT)
                .is_empty()
        );

        planner.set_clock(1.0 + BOT_SHOT_INTERVAL_MS);
        assert_eq!(
            planner.plan(&[tow, bot.clone()], ORIGIN, RIGHT),
            [warning, only(&bot).unwrap()]
        );
    }

    #[test]
    fn a_viewers_burnout_still_closes_the_run() {
        let mut burnout = event(SimEventType::Death, 0.0, 0.0);
        burnout.event.death_style = Some(DeathStyle::Burnout);
        burnout.own = true;
        assert_eq!(only(&burnout).unwrap().sound, Sound::Explosion);
    }

    #[test]
    fn a_burnout_keeps_the_hit_tick_and_leaves_the_blast_to_the_explosive() {
        let mut burnout = event(SimEventType::Death, 0.0, 0.0);
        burnout.event.death_style = Some(DeathStyle::Burnout);
        assert_eq!(only(&burnout), None);
        let blast = event(SimEventType::Explosion, 3.0, 0.0);
        assert_eq!(
            SoundPlanner::default().plan(&[blast.clone(), burnout.clone()], ORIGIN, RIGHT),
            [only(&blast).unwrap()]
        );

        burnout.player_hit = true;
        let mut planner = SoundPlanner::default();
        assert_eq!(plan_at(&mut planner, 0.0, &[burnout]), [Sound::Hit]);
        assert_eq!(plan_at(&mut planner, 1.0, &[blast]), [Sound::Explosion]);
    }

    /// A room death with the viewer in blue seat 7. The feed carries the
    /// server's credit even when the tank that fired has since respawned.
    fn room_wreck(killer: Option<u32>, victim: u32, team: Team) -> PendingEvent {
        use crate::feedback::event_feedback;
        use crate::hud::Scoreboard;
        let mut wreck = event(SimEventType::Death, 4.0, 0.0);
        wreck.event.owner = killer;
        wreck.event.owner_life = Some(1);
        wreck.event.id = Some(victim);
        wreck.event.team = Some(team);
        wreck.event.death_style = Some(DeathStyle::Burnout);
        wreck.own = victim == 7;
        wreck.player_hit = wreck.event.is_enemy_hit_by(7, Some(Team::Blue));
        wreck.feedback = event_feedback(&wreck.event, wreck.own, 7, &Scoreboard::Rendered(&[]));
        wreck
    }

    #[test]
    fn a_credited_knockout_sounds_once_even_after_a_hit_and_beyond_earshot() {
        use crate::events::{EventBatch, take_events_into};
        let mut planner = SoundPlanner::default();
        let mut hit = event(SimEventType::Hurt, 4.0, 0.0);
        hit.player_hit = true;
        assert_eq!(plan_at(&mut planner, 0.0, &[hit]), [Sound::Hit]);
        planner.set_clock(10.0);
        let mut batch = EventBatch::default();
        let mut drain = |mut queue: Vec<PendingEvent>| {
            take_events_into(&mut queue, (0.0, 0.0), (1.0, 0.0), &mut planner, &mut batch);
            batch.sounds.clone()
        };
        let burnout = room_wreck(Some(7), 8, Team::Red);
        let mut distant = room_wreck(Some(7), 9, Team::Red);
        distant.event.death_style = None;
        distant.event.x = AUDIBLE_DISTANCE + 1.0;
        let chime = PlannedSound {
            sound: Sound::Pickup,
            gain: 0.14,
            playback_rate: 1.45,
            pan: 0.0,
        };
        assert_eq!(drain(vec![burnout.clone()]), [chime]);
        assert!(drain(vec![]).is_empty());
        assert_eq!(drain(vec![distant.clone()]), [chime]);
        assert_eq!(drain(vec![burnout, distant]), [chime]);
    }

    #[test]
    fn a_knockout_needs_the_viewers_enemy_kill_credit() {
        let cases: [(PendingEvent, &[Sound]); 4] = [
            (room_wreck(None, 8, Team::Red), &SILENT), // a previous occupant's mine
            (room_wreck(Some(6), 8, Team::Red), &SILENT),
            (room_wreck(Some(7), 7, Team::Blue), &[Sound::Explosion]),
            (room_wreck(Some(7), 6, Team::Blue), &SILENT),
        ];
        for (wreck, expected) in cases {
            assert_eq!(
                plan_at(&mut SoundPlanner::default(), 0.0, &[wreck]),
                expected
            );
        }
    }

    #[test]
    fn a_knockout_leaves_pickups_alone_and_defers_to_an_own_promotion() {
        let wreck = room_wreck(Some(7), 8, Team::Red);
        let mut pickup = event(SimEventType::Pickup, 0.0, 0.0);
        pickup.own = true;
        let normal = only(&pickup).unwrap();
        let mut promotion = event(SimEventType::Promotion, 0.0, 0.0);
        let mut sounds = SoundPlanner::default().plan(
            &[wreck.clone(), promotion.clone(), pickup],
            ORIGIN,
            RIGHT,
        );
        assert_eq!(sounds.len(), 3);
        assert_eq!(sounds[0].sound, Sound::Hit);
        assert_eq!(sounds[1], normal);
        assert_eq!(sounds[2].sound, Sound::Pickup);
        assert!(sounds[2].playback_rate > normal.playback_rate);
        promotion.own = true;
        sounds.clear();
        let mut planner = SoundPlanner::default();
        planner.plan_into(
            &[wreck.clone(), promotion.clone()],
            ORIGIN,
            RIGHT,
            &mut sounds,
        );
        assert_eq!(sounds.len(), 2);
        assert_eq!(sounds[1], only(&promotion).unwrap());
        planner.plan_into(&[wreck], ORIGIN, RIGHT, &mut sounds);
        assert_eq!(sounds.last().unwrap().sound, Sound::Pickup);
    }

    #[test]
    fn landing_is_distinct_from_the_break_and_does_not_stack_per_tile() {
        for (kind, sound) in [
            (CoverKind::House, Sound::RoofLand),
            (CoverKind::Tree, Sound::TreeLand),
        ] {
            let mut landed = destroy(kind);
            landed.event.kind = SimEventType::Landing;
            let mut planner = SoundPlanner::default();
            let cues = plan_at(
                &mut planner,
                0.0,
                &[destroy(kind), landed.clone(), landed.clone()],
            );
            assert_eq!(cues, [only(&destroy(kind)).unwrap().sound, sound]);
            assert!(plan_at(&mut planner, LANDING_INTERVAL_MS - 1.0, &[landed]).is_empty());
        }
        assert_eq!(
            only(&destroy(CoverKind::Tower)).unwrap().sound,
            Sound::TowerLand
        );
    }

    #[test]
    fn scenery_throttling_does_not_swallow_a_vehicle_explosion() {
        let mut planner = SoundPlanner::default();
        let tree_then_death = [
            destroy(CoverKind::Tree),
            event(SimEventType::Death, 0.0, 0.0),
        ];
        assert_eq!(
            plan_at(&mut planner, 0.0, &tree_then_death),
            [Sound::TreeFell, Sound::Explosion]
        );
        // A drum's shell is silent and spends no destruction interval; its blast plays.
        let mut planner = SoundPlanner::default();
        let mut drum_blast = event(SimEventType::Explosion, 0.0, 0.0);
        drum_blast.event.cover_kind = Some(CoverKind::Drum);
        assert_eq!(
            plan_at(
                &mut planner,
                0.0,
                &[
                    destroy(CoverKind::Drum),
                    drum_blast,
                    destroy(CoverKind::House)
                ]
            ),
            [Sound::Explosion, Sound::RubbleBreak]
        );
    }

    #[test]
    fn limits_hold_across_a_batch_heard_at_one_frame() {
        let mut planner = SoundPlanner::default();
        let mut events = vec![
            event(SimEventType::Shot, 0.0, 0.0),
            event(SimEventType::Shot, 1.0, 0.0),
            event(SimEventType::Laser, 0.0, 0.0),
            event(SimEventType::Laser, 0.0, 1.0),
            destroy(CoverKind::Rock),
            event(SimEventType::Shatter, 0.0, 0.0),
            event(SimEventType::Impact, 0.0, 0.0),
            event(SimEventType::Impact, 0.0, 0.0),
        ];
        events[1].own = true;
        assert_eq!(
            plan_at(&mut planner, 5.0, &events),
            [
                Sound::Shot,
                Sound::Shot,
                Sound::Laser,
                Sound::RubbleBreak,
                Sound::Impact,
                Sound::Impact
            ]
        );
        // The next frame, 17 ms on, still holds lasers and cover; shots wait 35 ms.
        assert_eq!(plan_at(&mut planner, 22.0, &events[..6]), [Sound::Shot]);
        assert_eq!(
            plan_at(&mut planner, 60.0, &events[..6]),
            [Sound::Shot, Sound::Shot, Sound::Laser]
        );
    }
}
