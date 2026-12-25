//! Web Audio owns the decoded samples, mixing and fade clocks. Keep the MP3s
//! and the much larger decoded scores out of Wasm memory.

use std::cell::RefCell;
use std::rc::Rc;

use wasm_bindgen::JsCast;
use wasm_bindgen_futures::JsFuture;
use web_sys::{
    AudioBuffer, AudioBufferSourceNode, AudioContext, AudioScheduledSourceNode, GainNode,
};

use sloppy_web::sounds::{PlannedSound, Sound};

use super::{Layer, Level, STEAL_FADE, Takes, pool};

#[wasm_bindgen::prelude::wasm_bindgen(inline_js = "
export async function decodeSound(context, path) {
  const url = globalThis.sloppyAssets[path];
  if (!url) throw new Error(path);
  const response = await fetch(url, {priority: 'low'});
  if (!response.ok) throw new Error(response.statusText);
  return context.decodeAudioData(await response.arrayBuffer());
}
")]
extern "C" {
    #[wasm_bindgen::prelude::wasm_bindgen(js_name = decodeSound)]
    fn decode_sound(context: &AudioContext, path: &str) -> js_sys::Promise;
}

type Clip = Rc<RefCell<Option<AudioBuffer>>>;

fn decode(context: &AudioContext, path: String) -> Clip {
    let clip = Clip::default();
    let slot = Rc::clone(&clip);
    let promise = decode_sound(context, &path);
    wasm_bindgen_futures::spawn_local(async move {
        match JsFuture::from(promise).await {
            Ok(buffer) => *slot.borrow_mut() = buffer.dyn_into().ok(),
            Err(error) => report!("Cannot decode {path}: {error:?}"),
        }
    });
    clip
}

#[derive(Default)]
struct Loop {
    clip: Option<(&'static str, Clip)>,
    playing: Option<(AudioBufferSourceNode, GainNode)>,
    level: Level,
}

fn ramp(param: web_sys::AudioParam, value: f64, now: f64, duration: f64) {
    let start = param.value();
    let _ = param.cancel_scheduled_values(now);
    let _ = param.set_value_at_time(start, now);
    let _ = param.linear_ramp_to_value_at_time(value as f32, now + duration);
}

/// A playing voice: its source, its gain (which a steal fades) and when it ends, on
/// the context's clock.
struct Voice {
    source: AudioBufferSourceNode,
    gain: GainNode,
    ends: f64,
}

pub struct Audio {
    pub(super) mine_ready: Option<u32>,
    context: AudioContext,
    master: GainNode,
    /// In `Sound::ALL` order; a decode fills its slot when the browser has it.
    sounds: Vec<Takes<Clip>>,
    layers: [Loop; 3],
    /// Each sound's voices still playing, oldest first.
    voices: Vec<Vec<Voice>>,
}

impl Audio {
    /// The page's audio, or `None` where the browser has none.
    pub fn new() -> Option<Self> {
        let context = AudioContext::new()
            .map_err(|error| report!("No sound: {error:?}"))
            .ok()?;
        let master = context.create_gain().ok()?;
        master
            .connect_with_audio_node(&context.destination())
            .ok()?;
        let sounds = Sound::ALL
            .iter()
            .map(|&sound| Takes::new(sound, |path| decode(&context, path)))
            .collect();
        Some(Self {
            mine_ready: None,
            context,
            master,
            sounds,
            layers: Default::default(),
            voices: Sound::ALL.iter().map(|_| Vec::new()).collect(),
        })
    }

    // Browsers can require a fresh gesture after interrupting playback.
    pub fn activate(slot: &mut Option<Self>, volume: f64, event: &winit::event::WindowEvent) {
        use winit::event::{ElementState, TouchPhase, WindowEvent};
        if !matches!(
            event,
            WindowEvent::MouseInput {
                state: ElementState::Pressed,
                ..
            } | WindowEvent::KeyboardInput { .. }
                | WindowEvent::Touch(winit::event::Touch {
                    phase: TouchPhase::Started | TouchPhase::Ended,
                    ..
                })
        ) {
            return;
        }
        if slot.is_none() {
            *slot = Self::new();
            if let Some(audio) = slot {
                audio.set_volume(volume);
            }
        }
        if let Some(audio) = slot
            && audio.context.state() == web_sys::AudioContextState::Suspended
        {
            let _ = audio.context.resume();
        }
    }

    pub(super) fn set_layers(&mut self, levels: [Level; 3]) {
        for layer in Layer::ALL {
            let track = &mut self.layers[layer as usize];
            let level = levels[layer as usize];
            if track.level == level {
                continue;
            }
            let now = self.context.current_time();
            let fade = layer.fade().as_secs_f64();
            if (level.gain == 0.0 || track.level.path != level.path)
                && let Some((source, gain)) = track.playing.take()
            {
                ramp(gain.gain(), 0.0, now, fade);
                let _ = AudioScheduledSourceNode::stop_with_when(&source, now + fade);
                track.level = Level::default();
            }
            if level.gain == 0.0 {
                track.level = level;
                continue;
            }
            if let Some((source, gain)) = &track.playing {
                ramp(gain.gain(), level.gain, now, fade);
                ramp(source.playback_rate(), level.rate, now, fade);
            } else {
                // Retain only one arena buffer, including while its replacement loads.
                if track
                    .clip
                    .as_ref()
                    .is_none_or(|(path, _)| *path != level.path)
                {
                    track.clip = Some((level.path, decode(&self.context, level.path.into())));
                }
                let (_, clip) = track.clip.as_ref().unwrap();
                // Only the current mix can start a loop. A late download cannot
                // bring back music from a screen the player already left.
                let Some(buffer) = &*clip.borrow() else {
                    continue;
                };
                track.playing = start_loop(&self.context, &self.master, buffer, level, fade);
            }
            track.level = level;
        }
    }

    /// Master volume, 0-1.
    pub fn set_volume(&mut self, volume: f64) {
        self.master.gain().set_value(volume.clamp(0.0, 1.0) as f32);
    }

    pub(super) fn result_playing(&mut self) -> bool {
        [Sound::Victory, Sound::Defeat].into_iter().any(|sound| {
            let voices = &mut self.voices[sound as usize];
            voices.retain(|voice| voice.ends > self.context.current_time());
            !voices.is_empty()
        })
    }

    pub(super) fn start(&mut self, mut planned: PlannedSound) {
        // A suspended context freezes the clock. Never queue a backlog of
        // shots to all go off together at the next gesture.
        if self.context.state() != web_sys::AudioContextState::Running {
            return;
        }
        let index = planned.sound as usize;
        let Some(buffer) = &*self.sounds[index].select(&mut planned).borrow() else {
            return;
        };
        let now = self.context.current_time();
        let playing = &mut self.voices[index];
        playing.retain(|voice| voice.ends > now);
        while playing.len() >= pool(planned.sound) {
            let oldest = playing.remove(0);
            let fade = STEAL_FADE.as_secs_f64();
            let gain = oldest.gain.gain();
            let _ = gain.set_value_at_time(gain.value(), now);
            let _ = gain.linear_ramp_to_value_at_time(0.0, now + fade);
            let _ = AudioScheduledSourceNode::stop_with_when(&oldest.source, now + fade);
        }
        if let Some(voice) = voice(&self.context, &self.master, buffer, planned) {
            self.voices[index].push(voice);
        }
    }
}

fn start_loop(
    context: &AudioContext,
    master: &GainNode,
    buffer: &AudioBuffer,
    level: Level,
    fade: f64,
) -> Option<(AudioBufferSourceNode, GainNode)> {
    let source = context.create_buffer_source().ok()?;
    source.set_buffer(Some(buffer));
    source.set_loop(true);
    source.playback_rate().set_value(level.rate as f32);
    let gain = context.create_gain().ok()?;
    gain.gain().set_value(0.0);
    source.connect_with_audio_node(&gain).ok()?;
    gain.connect_with_audio_node(master).ok()?;
    ramp(gain.gain(), level.gain, context.current_time(), fade);
    AudioScheduledSourceNode::start(&source).ok()?;
    Some((source, gain))
}

/// `buffer` playing on `context` at `planned`'s gain and pan, into `master`.
fn voice(
    context: &AudioContext,
    master: &GainNode,
    buffer: &AudioBuffer,
    planned: PlannedSound,
) -> Option<Voice> {
    let source = context.create_buffer_source().ok()?;
    source.set_buffer(Some(buffer));
    if planned.playback_rate != 1.0 {
        source.playback_rate().set_value(planned.playback_rate);
    }
    let gain = context.create_gain().ok()?;
    gain.gain().set_value(planned.gain.max(0.0) as f32);
    let panner = context.create_stereo_panner().ok()?;
    panner.pan().set_value(planned.pan as f32);
    source
        .connect_with_audio_node(&gain)
        .and_then(|node| node.connect_with_audio_node(&panner))
        .and_then(|node| node.connect_with_audio_node(master))
        .ok()?;
    AudioScheduledSourceNode::start(&source).ok()?;
    let ends = context.current_time() + buffer.duration() / f64::from(planned.playback_rate);
    Some(Voice { source, gain, ends })
}
