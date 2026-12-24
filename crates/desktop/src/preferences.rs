//! The player's choices between launches (`src/game/player-preferences.ts`): one JSON
//! file in the platform's settings folder, beside the personal bests; in a page, the
//! same JSON in its `localStorage`, the first time carried over from the keys the old
//! page kept there (its personal bests, under the same keys, need no carrying).

#[cfg(not(target_arch = "wasm32"))]
use std::path::PathBuf;

use serde::de::DeserializeOwned;
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use serde_json::Value;
use sloppy_core::sim::difficulty::Difficulty;
use sloppy_core::sim::game_options::GameOptions;
use sloppy_core::sim::map_options::MapId;
use sloppy_core::sim::{GameMode, Team, VehicleKind};
use sloppy_render::quality::GraphicsSetting;

/// The folder of the settings and records files: `~/Library/Application Support/Sloppy
/// Tanks` on macOS, `%APPDATA%\Sloppy Tanks` on Windows.
#[cfg(not(target_arch = "wasm32"))]
pub fn data_directory() -> Option<PathBuf> {
    dirs::config_dir().map(|directory| directory.join("Sloppy Tanks"))
}

/// Battle Setup's choices are the engine's own ids. One the file names wrongly (an old
/// or edited file) takes its default rather than reaching the engine or losing the rest.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Preferences {
    /// A tank a player may drive.
    #[serde(deserialize_with = "playable_tank")]
    pub tank: VehicleKind,
    /// The format for the standard maps; an extra level plays its own team battle.
    #[serde(deserialize_with = "or_default")]
    pub game_mode: GameMode,
    #[serde(deserialize_with = "or_default")]
    pub map: MapId,
    #[serde(deserialize_with = "or_default")]
    pub difficulty: Difficulty,
    /// Single player's difficulty on a phone, apart from a larger screen's: phones
    /// played only Easy while their saves kept the shared default, Normal.
    #[serde(deserialize_with = "phone_difficulty")]
    pub phone_difficulty: Difficulty,
    pub first_person: bool,
    pub zoom: Option<f64>,
    pub volume: f64,
    pub music: f64,
    #[serde(
        serialize_with = "graphics_name",
        deserialize_with = "graphics_setting"
    )]
    pub graphics: GraphicsSetting,
    pub player_name: String,
    /// Debug tools: the extra levels and Stats for nerds (N in battle), as `?debug`
    /// gives the page and `--debug` the app.
    pub debug: bool,
    pub fullscreen: bool,
    /// A page's touch controls (`touch-mode.ts`); see [`crate::touch::screen`].
    #[serde(deserialize_with = "or_default")]
    pub touch: TouchSetting,
}

/// Settings' Touch controls: Auto shows them on a touch screen (the browser says so, or
/// a finger touches the page); On and Off hold whatever the screen is.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum TouchSetting {
    #[default]
    Auto,
    On,
    Off,
}

impl Default for Preferences {
    fn default() -> Self {
        Self {
            tank: VehicleKind::Balanced,
            game_mode: GameMode::Team,
            map: MapId::Village,
            difficulty: Difficulty::Normal,
            phone_difficulty: Difficulty::Easy,
            first_person: false,
            zoom: None,
            music: crate::audio::DEFAULT_MUSIC,
            volume: sloppy_web::catalog::DEFAULT_VOLUME,
            graphics: GraphicsSetting::Auto,
            player_name: String::new(),
            debug: false,
            fullscreen: false,
            touch: TouchSetting::Auto,
        }
    }
}

/// The saved settings' text.
#[cfg(not(target_arch = "wasm32"))]
fn settings_path() -> Option<PathBuf> {
    data_directory().map(|directory| directory.join("settings.json"))
}

#[cfg(not(target_arch = "wasm32"))]
fn read_settings() -> Option<String> {
    std::fs::read_to_string(settings_path()?).ok()
}

/// Keep the settings' text; a folder that cannot be written keeps them for this run.
#[cfg(not(target_arch = "wasm32"))]
fn write_settings(text: &str) {
    let Some(path) = settings_path() else { return };
    if let Some(directory) = path.parent() {
        let _ = std::fs::create_dir_all(directory);
    }
    let _ = std::fs::write(path, text);
}

/// The page's `localStorage` key, apart from the old page's own choices.
#[cfg(any(target_arch = "wasm32", test))]
const SETTINGS_KEY: &str = "sloppy-shell-settings";

#[cfg(target_arch = "wasm32")]
fn local_storage() -> Option<web_sys::Storage> {
    web_sys::window()?.local_storage().ok().flatten()
}

/// The settings' text, written once when it carries the old page's choices over.
#[cfg(target_arch = "wasm32")]
fn read_settings() -> Option<String> {
    let storage = local_storage()?;
    let (text, carried) = page_settings(|key| storage.get_item(key).ok().flatten())?;
    if carried {
        write_settings(&text);
    }
    Some(text)
}

/// The settings' text from a page's `localStorage` as `saved` reads it, and whether it
/// is new: the record when there is one, which always wins, else the old page's choices
/// carried over into one. The old keys stay as they are.
#[cfg(any(target_arch = "wasm32", test))]
fn page_settings(saved: impl Fn(&str) -> Option<String>) -> Option<(String, bool)> {
    if let Some(text) = saved(SETTINGS_KEY) {
        return Some((text, false));
    }
    let carried = Preferences::from_page_keys(saved)?;
    Some((serde_json::to_string_pretty(&carried).ok()?, true))
}

/// The old page's choices, each under `sloppy-` and its name
/// (`src/game/player-preferences.ts`).
#[cfg(any(target_arch = "wasm32", test))]
const PAGE_KEYS: [&str; 11] = [
    "tank",
    "game-mode",
    "map",
    "difficulty",
    "camera",
    "zoom",
    "volume",
    "graphics",
    "player-name",
    "debug",
    "touch",
];

/// Keep the settings' text; private browsing or a full quota keeps them for this run.
#[cfg(target_arch = "wasm32")]
fn write_settings(text: &str) {
    if let Some(storage) = local_storage() {
        let _ = storage.set_item(SETTINGS_KEY, text);
    }
}

impl Preferences {
    /// These made equal to `other`, its player name written into this one's text: a
    /// screen's working copy refreshed every frame without allocating.
    pub fn copy_from(&mut self, other: &Preferences) {
        let Preferences {
            tank,
            game_mode,
            map,
            difficulty,
            phone_difficulty,
            first_person,
            zoom,
            volume,
            music,
            graphics,
            player_name,
            debug,
            fullscreen,
            touch,
        } = other;
        *self = Preferences {
            tank: *tank,
            game_mode: *game_mode,
            map: *map,
            difficulty: *difficulty,
            phone_difficulty: *phone_difficulty,
            first_person: *first_person,
            zoom: *zoom,
            volume: *volume,
            music: *music,
            graphics: *graphics,
            player_name: std::mem::take(&mut self.player_name),
            debug: *debug,
            fullscreen: *fullscreen,
            touch: *touch,
        };
        self.player_name.clone_from(player_name);
    }

    /// The saved choices; malformed or missing ones take their defaults. The touch
    /// setting applies from here on.
    pub fn load() -> Self {
        let prefs = read_settings().map_or_else(Self::default, |text| Self::read(&text));
        crate::touch::set_setting(prefs.touch);
        prefs
    }

    fn read(text: &str) -> Self {
        serde_json::from_str(text).unwrap_or_default()
    }

    /// The old page's choices as `saved` reads them by key ([`PAGE_KEYS`]), or `None`
    /// when it kept none. A value the page could not have written takes its default, as
    /// the page read it; the app has no fullscreen choice there.
    #[cfg(any(target_arch = "wasm32", test))]
    fn from_page_keys(saved: impl Fn(&str) -> Option<String>) -> Option<Self> {
        use sloppy_core::net::protocol::{DIFFICULTIES, PLAYER_KINDS};

        /// The choice `text` names in `table`.
        fn named<T: Copy>(text: Option<String>, table: &[(&str, T)]) -> Option<T> {
            let text = text?;
            table
                .iter()
                .find(|(id, _)| *id == text)
                .map(|(_, choice)| *choice)
        }

        let value = |name: &str| saved(&format!("sloppy-{name}"));
        if PAGE_KEYS.iter().all(|name| value(name).is_none()) {
            return None;
        }
        let is = |name: &str, text: &str| value(name).as_deref() == Some(text);
        let number = |name: &str| {
            value(name)
                .and_then(|text| text.trim().parse::<f64>().ok())
                .filter(|number| number.is_finite())
        };
        let defaults = Self::default();
        Some(Self {
            tank: named(value("tank"), &PLAYER_KINDS).unwrap_or(defaults.tank),
            game_mode: if is("game-mode", "solo") {
                GameMode::Solo
            } else {
                GameMode::Team
            },
            map: value("map")
                .and_then(|id| MapId::parse(&id))
                .unwrap_or(defaults.map),
            difficulty: named(value("difficulty"), &DIFFICULTIES).unwrap_or(defaults.difficulty),
            phone_difficulty: defaults.phone_difficulty,
            first_person: is("camera", "first-person"),
            zoom: number("zoom"),
            music: defaults.music,
            volume: number("volume").map_or(defaults.volume, |volume| volume.clamp(0.0, 1.0)),
            graphics: GraphicsSetting::parse(&value("graphics").unwrap_or_default()),
            player_name: value("player-name").unwrap_or_default(),
            debug: is("debug", "on"),
            fullscreen: false,
            touch: match value("touch").as_deref() {
                Some("on") => TouchSetting::On,
                Some("off") => TouchSetting::Off,
                _ => TouchSetting::Auto,
            },
        })
    }

    /// Save the choices; a changed touch setting applies once kept, as the rest of
    /// Settings does.
    pub fn save(&self) {
        crate::touch::set_setting(self.touch);
        if let Ok(text) = serde_json::to_string_pretty(self) {
            write_settings(&text);
        }
    }

    /// Keep the view the player chose (`savedCameraPreferences`).
    pub fn save_camera(&mut self, camera: sloppy_web::CameraPreferences) {
        self.first_person = camera.first_person;
        self.zoom = Some(camera.zoom);
        self.save();
    }

    /// The choices as single player plays them, on `human_team`: an extra level only
    /// where extra levels are offered, and as its own team battle, at this device's
    /// difficulty ([`Preferences::difficulty_on`]).
    pub fn game_options(&self, human_team: Team, extra_levels: bool) -> GameOptions {
        GameOptions {
            human_kind: self.tank,
            human_team,
            game_mode: self.game_mode,
            map_mode: self.map,
            difficulty: self.difficulty_on(crate::touch::phone()),
        }
        .offered(extra_levels)
    }

    /// Single player's difficulty on a `phone` or a larger screen: each keeps its own,
    /// so a phone starts on Easy whatever a larger screen chose.
    pub fn difficulty_on(&self, phone: bool) -> Difficulty {
        if phone {
            self.phone_difficulty
        } else {
            self.difficulty
        }
    }

    /// Choose single player's difficulty on a `phone` or a larger screen.
    pub fn set_difficulty_on(&mut self, phone: bool, difficulty: Difficulty) {
        if phone {
            self.phone_difficulty = difficulty;
        } else {
            self.difficulty = difficulty;
        }
    }
}

/// A saved choice, or its default when the file names one this build does not know.
fn or_default<'de, D, T>(deserializer: D) -> Result<T, D::Error>
where
    D: Deserializer<'de>,
    T: DeserializeOwned + Default,
{
    let value = Value::deserialize(deserializer)?;
    Ok(T::deserialize(value).unwrap_or_default())
}

/// A phone's difficulty; one the file names wrongly is a phone's default, Easy.
fn phone_difficulty<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Difficulty, D::Error> {
    let value = Value::deserialize(deserializer)?;
    Ok(Difficulty::deserialize(value).unwrap_or(Difficulty::Easy))
}

fn playable_tank<'de, D: Deserializer<'de>>(deserializer: D) -> Result<VehicleKind, D::Error> {
    let kind: VehicleKind = or_default(deserializer)?;
    Ok(if VehicleKind::PLAYABLE.contains(&kind) {
        kind
    } else {
        VehicleKind::default()
    })
}

fn graphics_name<S: Serializer>(
    setting: &GraphicsSetting,
    serializer: S,
) -> Result<S::Ok, S::Error> {
    serializer.serialize_str(setting.name())
}

/// "auto", "high", "medium" or "low"; anything else is Auto.
fn graphics_setting<'de, D: Deserializer<'de>>(
    deserializer: D,
) -> Result<GraphicsSetting, D::Error> {
    let value = Value::deserialize(deserializer)?;
    Ok(GraphicsSetting::parse(value.as_str().unwrap_or_default()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn saved_choices_read_back_and_a_bad_one_takes_its_default_alone() {
        let prefs = Preferences {
            tank: VehicleKind::Scout,
            game_mode: GameMode::Solo,
            map: MapId::Quarry,
            difficulty: Difficulty::Hard,
            graphics: GraphicsSetting::parse("low"),
            volume: 0.25,
            music: 0.0,
            touch: TouchSetting::Off,
            ..Preferences::default()
        };
        let text = serde_json::to_string(&prefs).unwrap();
        assert!(text.contains(r#""map":"quarry""#) && text.contains(r#""graphics":"low""#));
        assert!(text.contains(r#""touch":"off""#));
        assert_eq!(Preferences::read(&text), prefs);

        let edited = Preferences::read(
            r#"{"tank": "humvee", "gameMode": "duel", "map": "atlantis", "difficulty": 3,
                "graphics": "ultra", "volume": 0.25, "playerName": "Vlad", "touch": "always"}"#,
        );
        assert_eq!(
            edited,
            Preferences {
                volume: 0.25,
                player_name: "Vlad".into(),
                ..Preferences::default()
            }
        );
        assert_eq!(Preferences::read("not json"), Preferences::default());
    }

    /// A phone keeps its own single-player difficulty, Easy until chosen, saved beside
    /// a larger screen's: a save from before phones could choose (the shared field at
    /// Normal) still plays Easy there.
    #[test]
    fn a_phone_keeps_its_own_difficulty_starting_on_easy() {
        let old_save = Preferences::read(r#"{"difficulty": "normal", "map": "harbor"}"#);
        assert_eq!(old_save.difficulty_on(true), Difficulty::Easy);
        assert_eq!(old_save.difficulty_on(false), Difficulty::Normal);

        let mut prefs = Preferences::default();
        prefs.set_difficulty_on(true, Difficulty::Hard);
        assert_eq!(prefs.difficulty_on(true), Difficulty::Hard);
        assert_eq!(
            prefs.difficulty_on(false),
            Difficulty::Normal,
            "the larger screen's stays"
        );
        let text = serde_json::to_string(&prefs).unwrap();
        assert!(text.contains(r#""phoneDifficulty":"hard""#));
        assert_eq!(Preferences::read(&text), prefs);
        let edited = Preferences::read(r#"{"phoneDifficulty": "insane"}"#);
        assert_eq!(edited.difficulty_on(true), Difficulty::Easy);
    }

    #[test]
    fn a_copy_matches_its_source_and_keeps_its_own_name_text() {
        let source = Preferences {
            tank: VehicleKind::Heavy,
            map: MapId::Harbor,
            first_person: true,
            zoom: Some(28.0),
            volume: 0.25,
            music: 0.2,
            player_name: "Ace".into(),
            fullscreen: true,
            ..Preferences::default()
        };
        let mut copy = Preferences {
            player_name: "A longer name than the source's".into(),
            ..Preferences::default()
        };
        let text = copy.player_name.as_ptr();
        copy.copy_from(&source);
        assert_eq!(copy, source);
        assert_eq!(copy.player_name.as_ptr(), text);
    }

    /// A page's `localStorage`, as `page_settings` reads it.
    fn storage(pairs: &[(&str, &str)]) -> std::collections::HashMap<String, String> {
        pairs
            .iter()
            .map(|(key, value)| ((*key).to_owned(), (*value).to_owned()))
            .collect()
    }

    fn settings(storage: &std::collections::HashMap<String, String>) -> Option<(String, bool)> {
        page_settings(|key| storage.get(key).cloned())
    }

    #[test]
    fn the_old_pages_choices_carry_over_once_and_stay_behind() {
        let mut saved = storage(&[
            ("sloppy-tank", "heavy"),
            ("sloppy-game-mode", "solo"),
            ("sloppy-map", "stress-test"),
            ("sloppy-difficulty", "hard"),
            ("sloppy-camera", "first-person"),
            ("sloppy-zoom", "41.5"),
            ("sloppy-volume", "0.25"),
            ("sloppy-graphics", "medium"),
            ("sloppy-player-name", "Iron Jack"),
            ("sloppy-debug", "on"),
            ("sloppy-touch", "off"),
            ("sloppy-records-v1:team:Pine Village:normal", "{}"),
        ]);
        let (text, carried) = settings(&saved).expect("the old choices");
        assert!(carried);
        assert_eq!(
            Preferences::read(&text),
            Preferences {
                tank: VehicleKind::Heavy,
                game_mode: GameMode::Solo,
                map: MapId::StressTest,
                difficulty: Difficulty::Hard,
                phone_difficulty: Difficulty::Easy,
                first_person: true,
                zoom: Some(41.5),
                music: crate::audio::DEFAULT_MUSIC,
                volume: 0.25,
                graphics: GraphicsSetting::parse("medium"),
                player_name: "Iron Jack".into(),
                debug: true,
                fullscreen: false,
                touch: TouchSetting::Off,
            }
        );
        // Written once, the record is what every later visit reads, whatever the old
        // keys still say.
        saved.insert(SETTINGS_KEY.into(), text.clone());
        saved.insert("sloppy-tank".into(), "scout".into());
        assert_eq!(settings(&saved), Some((text, false)));
        assert!(saved.contains_key("sloppy-camera"));
    }

    #[test]
    fn a_newer_record_wins_even_over_old_keys_and_when_unreadable() {
        let saved = storage(&[(SETTINGS_KEY, "not json"), ("sloppy-tank", "scout")]);
        assert_eq!(settings(&saved), Some(("not json".into(), false)));
        assert_eq!(Preferences::read("not json"), Preferences::default());
    }

    #[test]
    fn a_page_that_kept_nothing_has_nothing_to_carry_over() {
        assert_eq!(settings(&storage(&[])), None);
        // Only the old page's choices count, not its records or seats.
        let unrelated = storage(&[("sloppy-records-v1:solo:Harbor Havoc:easy", "{}")]);
        assert_eq!(settings(&unrelated), None);
    }

    /// Some old choices, some the page could not have written: those take their
    /// defaults alone, as the page read them.
    #[test]
    fn partial_or_malformed_old_choices_take_their_defaults_alone() {
        let saved = storage(&[
            ("sloppy-tank", "humvee"),
            ("sloppy-game-mode", "duel"),
            ("sloppy-map", "atlantis"),
            ("sloppy-difficulty", "insane"),
            ("sloppy-camera", "overhead"),
            ("sloppy-zoom", " "),
            ("sloppy-volume", "loud"),
            ("sloppy-graphics", "ultra"),
            ("sloppy-debug", "yes"),
            ("sloppy-touch", "maybe"),
        ]);
        let (text, _) = settings(&saved).expect("the old choices");
        assert_eq!(Preferences::read(&text), Preferences::default());
        let only_zoom = storage(&[("sloppy-zoom", "52")]);
        let (text, _) = settings(&only_zoom).expect("the old zoom");
        assert_eq!(
            Preferences::read(&text),
            Preferences {
                zoom: Some(52.0),
                ..Preferences::default()
            }
        );
    }

    /// Each saved choice lands in its own field and the debug tools decide what is
    /// offered; what `offered` makes of an extra level is core's rule, tested there.
    #[test]
    fn saved_choices_reach_the_battle_with_the_debug_tools_deciding_what_is_offered() {
        let prefs = Preferences {
            tank: VehicleKind::Scout,
            game_mode: GameMode::Solo,
            map: MapId::StressTest,
            difficulty: Difficulty::Hard,
            ..Preferences::default()
        };
        let saved = GameOptions {
            human_kind: VehicleKind::Scout,
            human_team: Team::Red,
            game_mode: GameMode::Solo,
            map_mode: MapId::StressTest,
            difficulty: Difficulty::Hard,
        };
        for extra_levels in [false, true] {
            assert_eq!(
                prefs.game_options(Team::Red, extra_levels),
                saved.offered(extra_levels),
                "extra levels offered: {extra_levels}"
            );
        }
    }
}
