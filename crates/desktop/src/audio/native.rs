//! Battle sounds natively: kira decodes the MP3s and mixes the voices.

use std::io::Cursor;

use kira::sound::static_sound::{StaticSoundData, StaticSoundHandle};
use kira::sound::streaming::{StreamingSoundData, StreamingSoundHandle};
use kira::sound::{FromFileError, PlaybackState};
use kira::track::MainTrackBuilder;
use kira::{AudioManager, AudioManagerSettings, Decibels, DefaultBackend, Panning, Tween};

use sloppy_web::sounds::{PlannedSound, Sound};

use super::{Layer, Level, STEAL_FADE, Takes, pool};

/// Room for every sound's whole pool at once, with the stopping voices a steal leaves fading.
const SOUND_CAPACITY: usize = 256;

/// Linear gain as kira's decibels; zero is silence.
fn decibels(gain: f64) -> Decibels {
    if gain <= 0.0 {
        Decibels::SILENCE
    } else {
        Decibels(((20.0 * gain.log10()) as f32).max(Decibels::SILENCE.0))
    }
}

pub struct Audio {
    pub(super) mine_ready: Option<u32>,
    manager: AudioManager<DefaultBackend>,
    layers: [Option<StreamingSoundHandle<FromFileError>>; 3],
    levels: [Level; 3],
    /// Decoded once, in `Sound::ALL` order.
    sounds: Vec<Takes<Option<StaticSoundData>>>,
    /// Each sound's voices still playing, oldest first.
    voices: Vec<Vec<StaticSoundHandle>>,
}

impl Audio {
    /// The output device, or `None` where the machine has none.
    pub fn new() -> Option<Self> {
        let settings = AudioManagerSettings {
            main_track_builder: MainTrackBuilder::new().sound_capacity(SOUND_CAPACITY),
            ..Default::default()
        };
        let manager = AudioManager::<DefaultBackend>::new(settings)
            .map_err(|error| report!("No sound: {error}"))
            .ok()?;
        Some(Self {
            mine_ready: None,
            manager,
            layers: Default::default(),
            levels: Default::default(),
            sounds: Sound::ALL
                .iter()
                .map(|&sound| Takes::new(sound, decode))
                .collect(),
            voices: Sound::ALL.iter().map(|_| Vec::new()).collect(),
        })
    }

    /// Master volume, 0-1.
    pub fn set_volume(&mut self, volume: f64) {
        self.manager
            .main_track()
            .set_volume(decibels(volume.clamp(0.0, 1.0)), Tween::default());
    }

    pub(super) fn set_layers(&mut self, levels: [Level; 3]) {
        for layer in Layer::ALL {
            let i = layer as usize;
            let level = levels[i];
            if self.levels[i] == level {
                continue;
            }
            let changed = self.levels[i].path != level.path;
            self.levels[i] = level;
            let fade = Tween {
                duration: layer.fade(),
                ..Default::default()
            };
            if (changed || level.gain == 0.0)
                && let Some(mut handle) = self.layers[i].take()
            {
                handle.stop(fade);
            }
            if level.gain == 0.0 {
                continue;
            }
            if let Some(handle) = &mut self.layers[i] {
                handle.set_volume(decibels(level.gain), fade);
                handle.set_playback_rate(level.rate, fade);
            } else if let Some(data) = stream(level.path) {
                let data = data
                    .loop_region(..)
                    .volume(decibels(level.gain))
                    .playback_rate(level.rate)
                    .fade_in_tween(fade);
                self.layers[i] = self.manager.play(data).ok();
            }
        }
    }

    pub(super) fn result_playing(&mut self) -> bool {
        [Sound::Victory, Sound::Defeat].into_iter().any(|sound| {
            let voices = &mut self.voices[sound as usize];
            voices.retain(|voice| voice.state() != PlaybackState::Stopped);
            !voices.is_empty()
        })
    }

    pub(super) fn start(&mut self, mut planned: PlannedSound) {
        let index = planned.sound as usize;
        let Some(data) = self.sounds[index].select(&mut planned) else {
            return;
        };
        let data = voice(data, planned);
        let playing = &mut self.voices[index];
        playing.retain(|handle| handle.state() != PlaybackState::Stopped);
        while playing.len() >= pool(planned.sound) {
            let mut oldest = playing.remove(0);
            oldest.stop(Tween {
                duration: STEAL_FADE,
                ..Default::default()
            });
        }
        if let Ok(handle) = self.manager.play(data) {
            playing.push(handle);
        }
    }
}

// Keep the full score off the main thread and out of decoded sample memory.
fn stream(path: &str) -> Option<StreamingSoundData<FromFileError>> {
    let bytes = crate::assets::file(path)?;
    StreamingSoundData::from_cursor(Cursor::new(bytes))
        .map_err(|error| report!("Cannot stream {}: {error}", path))
        .ok()
}

fn voice(clip: &StaticSoundData, planned: PlannedSound) -> StaticSoundData {
    let mut data = clip.volume(decibels(planned.gain));
    data.settings.panning = Panning(planned.pan as f32).into();
    data.settings.playback_rate = f64::from(planned.playback_rate).into();
    data
}

fn decode(path: String) -> Option<StaticSoundData> {
    let bytes = crate::assets::file(&path)?;
    StaticSoundData::from_cursor(Cursor::new(bytes))
        .map_err(|error| report!("Cannot decode {path}: {error}"))
        .ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_sound_is_embedded_and_decodes() {
        for (layer, seconds) in Layer::ALL.into_iter().zip([40, 96, 4]) {
            for map in sloppy_core::sim::map_options::MapId::ALL {
                assert_eq!(
                    stream(layer.path(map)).unwrap().duration(),
                    std::time::Duration::from_secs(seconds)
                );
            }
        }
        for sound in Sound::ALL {
            let takes = Takes::new(sound, decode);
            for clip in takes.clips {
                let data = clip.unwrap();
                // Detect empty renders and excessive silence before the attack.
                let onset = data
                    .frames
                    .iter()
                    .position(|f| f.left.abs() > 0.01)
                    .unwrap();
                assert!(onset < data.sample_rate as usize / 25, "{sound:?}");
            }
            assert_eq!(Sound::ALL[sound as usize], sound);
        }
    }

    #[test]
    fn a_higher_impact_reuses_the_recording_and_leaves_the_next_voice_unchanged() {
        let Some(clip) = decode("audio/impact.mp3".into()) else {
            panic!("missing impact");
        };
        let mut planned = PlannedSound {
            sound: Sound::Impact,
            playback_rate: 1.75,
            gain: 0.18,
            pan: -0.5,
        };
        let bounce = voice(&clip, planned);
        planned.playback_rate = 1.0;
        let stop = voice(&clip, planned);
        assert!(std::sync::Arc::ptr_eq(&bounce.frames, &stop.frames));
        assert_eq!(bounce.settings.playback_rate, 1.75.into());
        assert_eq!(stop.settings.playback_rate, 1.0.into());
        assert_eq!(bounce.settings.panning, stop.settings.panning);
        assert_eq!(bounce.settings.volume, stop.settings.volume);
    }

    #[test]
    fn gain_converts_to_decibels_with_zero_silent() {
        assert_eq!(decibels(1.0), Decibels(0.0));
        assert!((decibels(0.5).0 + 6.0206).abs() < 1e-3);
        assert_eq!(decibels(0.0), Decibels::SILENCE);
    }
}
