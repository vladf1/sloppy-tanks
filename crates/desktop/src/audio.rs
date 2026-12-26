//! One-shot battle cues come from the engine. The shell mixes the continuous
//! sounds from the same HUD and match state in solo games and rooms.

use std::time::Duration;

use sloppy_core::sim::MatchPhase;
use sloppy_core::sim::map_options::MapId;
use sloppy_web::hud::Hud;
use sloppy_web::sounds::{PlannedSound, Sound};

use crate::preferences::Preferences;

#[cfg(not(target_arch = "wasm32"))]
mod native;
#[cfg(target_arch = "wasm32")]
mod web;

#[cfg(not(target_arch = "wasm32"))]
pub use native::Audio;
#[cfg(target_arch = "wasm32")]
pub use web::Audio;

pub const DEFAULT_MUSIC: f64 = 0.5;
const ENGINE_PATH: &str = "audio/engine.mp3";
const MENU_GAIN: f64 = 0.60;
const BATTLE_GAIN: f64 = 0.34;
const PAUSED_GAIN: f64 = 0.075;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Layer {
    Garage,
    Battle,
    Engine,
}

impl Layer {
    const ALL: [Self; 3] = [Self::Garage, Self::Battle, Self::Engine];

    fn path(self, map: MapId) -> &'static str {
        match self {
            Self::Garage => "audio/garage.mp3",
            Self::Battle => match map {
                MapId::Village => "audio/battle-village.mp3",
                MapId::Harbor => "audio/battle-harbor.mp3",
                MapId::Quarry => "audio/battle-quarry.mp3",
                MapId::Neighborhood => "audio/battle-neighborhood.mp3",
                MapId::StressTest => "audio/battle.mp3",
                MapId::Superstress => "audio/battle-superstress.mp3",
            },
            Self::Engine => ENGINE_PATH,
        }
    }

    fn fade(self) -> Duration {
        Duration::from_millis(if self == Self::Engine { 130 } else { 550 })
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
struct Level {
    path: &'static str,
    gain: f64,
    rate: f64,
}

fn mix(map: MapId, phase: MatchPhase, music: f64, drive: Option<f64>) -> [Level; 3] {
    let mut levels = [Level::default(); 3];
    let (theme, gain) = match phase {
        MatchPhase::Ready | MatchPhase::Results => (Layer::Garage, MENU_GAIN),
        MatchPhase::Playing => (Layer::Battle, BATTLE_GAIN),
        MatchPhase::Paused => (Layer::Battle, PAUSED_GAIN),
    };
    levels[theme as usize] = Level {
        path: theme.path(map),
        gain: gain * music.clamp(0.0, 1.0),
        rate: 1.0,
    };
    if phase == MatchPhase::Playing
        && let Some(speed) = drive
    {
        // Smooth between HUD updates. Ignore tiny movements of a resting hull.
        let load = (speed.clamp(0.0, 1.25) * 32.0).round() / 32.0;
        levels[Layer::Engine as usize] = Level {
            path: Layer::Engine.path(map),
            gain: 0.054 + 0.088 * load,
            rate: 0.74 + 0.48 * load,
        };
    }
    levels
}

// Rotate recordings independently per cue. A different cycle of small pitch
// changes keeps repeated volleys distinct without consuming simulation RNG.
struct Takes<T> {
    clips: Vec<T>,
    next: usize,
}

impl<T> Takes<T> {
    fn new(sound: Sound, mut decode: impl FnMut(String) -> T) -> Self {
        let extras: &[&str] = match sound {
            Sound::Shot => &["audio/shot-heavy.mp3", "audio/shot-crack.mp3"],
            Sound::Impact => &["audio/impact-dull.mp3"],
            _ => &[],
        };
        let mut clips = Vec::with_capacity(1 + extras.len());
        clips.push(decode(format!("audio/{}.mp3", sound.name())));
        clips.extend(extras.iter().map(|path| decode((*path).into())));
        Self { clips, next: 0 }
    }

    fn select(&mut self, planned: &mut PlannedSound) -> &T {
        const RATES: [f32; 7] = [1.0, 0.94, 1.035, 0.975, 1.06, 0.925, 1.015];
        // Preserve pickup and rank intervals, result stings, and the pitches
        // that distinguish guided rockets and ricochets.
        if planned.playback_rate != 1.0
            || matches!(
                planned.sound,
                Sound::Hit | Sound::Pickup | Sound::Promotion | Sound::Victory | Sound::Defeat
            )
        {
            return &self.clips[0];
        }
        let i = self.next;
        self.next = i.wrapping_add(1);
        planned.playback_rate *= RATES[i % RATES.len()];
        &self.clips[i % self.clips.len()]
    }
}

impl Audio {
    pub fn update(&mut self, prefs: &Preferences, phase: MatchPhase, hud: Option<&Hud<'_>>) {
        if prefs.volume <= 0.0 {
            self.quiet();
            return;
        }
        // Let a result finish before bringing the next theme up. Use the
        // playing voices, so a failed download never leaves the menu silent.
        let music = if self.result_playing() {
            0.0
        } else {
            prefs.music
        };
        // Only a successful placement starts a cooldown. Do not replay one
        // already in progress on joining a room, resuming or changing seats.
        let tank = hud.filter(|hud| phase == MatchPhase::Playing && hud.human.alive);
        if let Some(hud) = tank
            && self.mine_ready == Some(hud.human.id)
            && hud.human.mine_cooldown > 0.0
        {
            self.start(PlannedSound {
                sound: Sound::MineSet,
                playback_rate: 1.0,
                gain: 0.18,
                pan: 0.0,
            });
        }
        self.mine_ready = tank
            .filter(|hud| hud.human.mine_cooldown <= 0.0)
            .map(|hud| hud.human.id);
        let drive = tank.map(|hud| hud.human.drive_fraction);
        let map = hud.map_or(prefs.map, |hud| hud.map_mode);
        self.set_layers(mix(map, phase, music, drive));
    }

    pub fn quiet(&mut self) {
        self.mine_ready = None;
        self.set_layers([Level::default(); 3]);
    }

    pub fn result(&mut self, music: f64, cues: &[PlannedSound]) {
        if music > 0.0 {
            for &cue in cues {
                self.start(PlannedSound {
                    gain: cue.gain * music.min(1.0),
                    ..cue
                });
            }
        }
    }

    pub fn play(&mut self, sounds: &[PlannedSound]) {
        for &planned in sounds {
            self.start(planned);
        }
    }
}

/// How long a stolen voice takes to fade out, short enough not to be heard as a fade.
const STEAL_FADE: Duration = Duration::from_millis(15);

/// The page's Howler pools (`pool` in `src/game/audio.ts`) as a cap on each sound's
/// voices: a new one past the cap stops that sound's oldest.
fn pool(sound: Sound) -> usize {
    match sound {
        Sound::Shot
        | Sound::ShotSpread
        | Sound::ShotRocket
        | Sound::ShotRicochet
        | Sound::ShotPiercing => 16,
        Sound::Promotion
        | Sound::RoofLand
        | Sound::TreeLand
        | Sound::TowerLand
        | Sound::TreeFell
        | Sound::MineSet => 3,
        Sound::Victory | Sound::Defeat => 1,
        _ => 12,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn successive_contacts_vary_but_a_bounce_keeps_its_warning_pitch() {
        let mut takes = Takes::new(Sound::Impact, |path| path);
        let impact = PlannedSound {
            sound: Sound::Impact,
            gain: 0.12,
            pan: 0.2,
            playback_rate: 1.0,
        };
        let mut first = impact;
        let mut second = impact;
        assert_ne!(takes.select(&mut first).clone(), *takes.select(&mut second));
        assert_ne!(first.playback_rate, second.playback_rate);
        let mut bounce = PlannedSound {
            playback_rate: 1.75,
            ..impact
        };
        assert_eq!(takes.select(&mut bounce), "audio/impact.mp3");
        assert_eq!(bounce.playback_rate, 1.75);
    }

    #[test]
    fn each_arena_has_its_own_score_and_keeps_it_through_pause() {
        let mut paths = std::collections::HashSet::new();
        for map in MapId::ALL {
            let battle = mix(map, MatchPhase::Playing, DEFAULT_MUSIC, None)[1];
            assert!(paths.insert(battle.path));
            assert_eq!(
                battle.path,
                mix(map, MatchPhase::Paused, DEFAULT_MUSIC, None)[1].path
            );
        }
    }

    #[test]
    fn the_score_follows_play_and_only_a_live_tank_drives_the_engine() {
        let [menu, battle, engine] = mix(MapId::Village, MatchPhase::Ready, DEFAULT_MUSIC, None);
        assert!(menu.gain > 0.0 && battle.gain == 0.0 && engine.gain == 0.0);
        let [menu, battle, idle] = mix(
            MapId::Village,
            MatchPhase::Playing,
            DEFAULT_MUSIC,
            Some(0.0),
        );
        assert!(menu.gain == 0.0 && battle.gain > 0.0 && idle.gain > 0.0);
        let [_, muted, moving] = mix(MapId::Village, MatchPhase::Playing, 0.0, Some(1.0));
        assert_eq!(muted.gain, 0.0);
        assert!(moving.rate > idle.rate && moving.gain > idle.gain);
        assert_eq!(
            mix(MapId::Village, MatchPhase::Playing, DEFAULT_MUSIC, None)[2].gain,
            0.0
        );
        let [_, paused, stopped] =
            mix(MapId::Village, MatchPhase::Paused, DEFAULT_MUSIC, Some(1.0));
        assert!(paused.gain > 0.0 && paused.gain < battle.gain);
        assert_eq!(stopped.gain, 0.0);
        assert_eq!(
            mix(
                MapId::Village,
                MatchPhase::Results,
                DEFAULT_MUSIC,
                Some(1.0)
            ),
            mix(MapId::Village, MatchPhase::Ready, DEFAULT_MUSIC, None)
        );
    }
}
