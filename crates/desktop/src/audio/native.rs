//! Battle sounds natively: kira decodes the MP3s and mixes the voices.

use std::io::Cursor;

use kira::sound::PlaybackState;
use kira::sound::static_sound::{StaticSoundData, StaticSoundHandle};
use kira::track::MainTrackBuilder;
use kira::{AudioManager, AudioManagerSettings, Decibels, DefaultBackend, Panning, Tween};

use sloppy_web::events::EventBatch;
use sloppy_web::sounds::{PlannedSound, Sound};

use super::{STEAL_FADE, pool};
use crate::assets::Asset;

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

/// A sound's decoded file.
enum Clip {
    Ready(Box<StaticSoundData>),
    /// A page is still downloading the file: looked for again at each play.
    Loading,
    /// Missing, or it failed to decode.
    Silent,
}

pub struct Audio {
    manager: AudioManager<DefaultBackend>,
    /// Decoded once, in `Sound::ALL` order.
    sounds: Vec<Clip>,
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
            manager,
            sounds: Sound::ALL.iter().map(|&sound| decode(sound)).collect(),
            voices: Sound::ALL.iter().map(|_| Vec::new()).collect(),
        })
    }

    /// Master volume, 0-1.
    pub fn set_volume(&mut self, volume: f64) {
        self.manager
            .main_track()
            .set_volume(decibels(volume.clamp(0.0, 1.0)), Tween::default());
    }

    /// Start an event batch's planned sounds.
    pub fn play(&mut self, batch: &EventBatch) {
        for &planned in &batch.sounds {
            self.start(planned);
        }
    }

    fn start(&mut self, planned: PlannedSound) {
        let index = planned.sound as usize;
        if matches!(self.sounds[index], Clip::Loading) {
            self.sounds[index] = decode(planned.sound);
        }
        let Clip::Ready(data) = &self.sounds[index] else {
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

fn voice(clip: &StaticSoundData, planned: PlannedSound) -> StaticSoundData {
    let mut data = clip.volume(decibels(planned.gain));
    data.settings.panning = Panning(planned.pan as f32).into();
    data.settings.playback_rate = f64::from(planned.playback_rate).into();
    data
}

fn decode(sound: Sound) -> Clip {
    let path = format!("audio/{}.mp3", sound.name());
    let bytes = match crate::assets::load(&path) {
        Asset::Ready(bytes) => bytes,
        Asset::Loading => return Clip::Loading,
        Asset::Missing => return Clip::Silent,
    };
    StaticSoundData::from_cursor(Cursor::new(bytes))
        .map_err(|error| report!("Cannot decode {path}: {error}"))
        .map_or(Clip::Silent, |data| Clip::Ready(Box::new(data)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_sound_is_embedded_and_decodes() {
        for sound in Sound::ALL {
            assert!(matches!(decode(sound), Clip::Ready(_)), "{}", sound.name());
            assert_eq!(Sound::ALL[sound as usize], sound);
        }
    }

    #[test]
    fn a_higher_impact_reuses_the_recording_and_leaves_the_next_voice_unchanged() {
        let Clip::Ready(clip) = decode(Sound::Impact) else {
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
