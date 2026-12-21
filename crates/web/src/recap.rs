//! The results screen's round recap, which `hud_json` carries once results show.

use serde::{Serialize, Serializer};
use sloppy_core::sim::Simulation;
use sloppy_core::sim::data::SOLO_TIME;
use sloppy_core::sim::render_state::RenderTank;
use sloppy_core::sim::round_recap::{
    Feat, Metric, RecapStats, RecordStorage, combat_feats, recap_stats, save_personal_bests,
};
use sloppy_core::sim::veterancy::RANKS;

use crate::Shell;
use crate::battle_report::{BattleReport, battle_report};
use crate::hud::{EffectTimers, simulation_hud};

/// The finished round as the results screen reports it: the human's statistics, the
/// personal bests for this mode, map and difficulty, the feats the engine chose, and the
/// battle report that words them. The page reads the feats and the report.
///
/// The page's recap was once a JSON value, whose object keys sort, so its fields
/// serialize in the order of their names.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RoundRecap {
    #[serde(skip)]
    pub best: RecapStats,
    #[serde(skip)]
    pub direct_hits: u32,
    #[serde(serialize_with = "feats")]
    pub feats: Vec<Feat>,
    /// Whether the player had a kill count to compare before this round.
    #[serde(skip)]
    pub had_kill_record: bool,
    /// The metrics this round improved, in `Metric::ALL` order.
    #[serde(skip)]
    pub improved: Vec<Metric>,
    /// Whether the new bests were saved.
    #[serde(skip)]
    pub persisted: bool,
    #[serde(skip)]
    pub rank_names: Vec<&'static str>,
    pub report: BattleReport,
    #[serde(skip)]
    pub shots: u32,
    #[serde(skip)]
    pub stats: RecapStats,
}

fn record_key(sim: &Simulation) -> String {
    format!(
        "sloppy-records-v1:{}:{}:{}",
        sim.game_mode.as_str(),
        sim.map_name(),
        sim.difficulty.as_str(),
    )
}

/// A Solo run first chases survival time, then kills once the player
/// has cleared this map at the selected difficulty.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SoloTarget {
    Survive(u32),
    Kills(u32),
}

impl SoloTarget {
    pub fn load(sim: &Simulation, storage: &impl RecordStorage) -> Option<Self> {
        let text = storage.get_item(&record_key(sim)).ok()??;
        Self::from_record(&text)
    }

    fn from_record(text: &str) -> Option<Self> {
        let record: serde_json::Value = serde_json::from_str(text).ok()?;
        let whole = |metric: Metric| {
            let value = record.get(metric.key())?.as_f64()?;
            (value.fract() == 0.0 && (0.0..f64::from(u32::MAX)).contains(&value))
                .then_some(value as u32)
        };
        let best = whole(Metric::LongestLife)?;
        if best == SOLO_TIME as u32 {
            Some(Self::Kills(whole(Metric::Kills)? + 1))
        } else if best > 0 && best < SOLO_TIME as u32 {
            Some(Self::Survive(best + 1))
        } else {
            None
        }
    }
}

/// The finished round's recap, saving personal bests for this mode, map and difficulty
/// in `storage`, and its report as `shell` words it.
pub fn round_recap(sim: &Simulation, storage: &mut impl RecordStorage, shell: Shell) -> RoundRecap {
    let stats = recap_stats(sim);
    let combat = &sim.combat_record;
    let key = record_key(sim);
    let records = save_personal_bests(storage, &key, &stats);
    let mut recap = RoundRecap {
        best: records.best,
        direct_hits: combat.direct_hits,
        feats: combat_feats(&stats, combat.shots, combat.direct_hits),
        had_kill_record: records.had_kill_record,
        improved: records.improved,
        persisted: records.persisted,
        rank_names: RANKS.iter().map(|rank| rank.name).collect(),
        report: BattleReport::default(),
        shots: combat.shots,
        stats,
    };
    // The report reads the match and the scoreboard, not how long effects have run.
    let hud = simulation_hud(
        sim,
        &mut RenderTank::default(),
        None,
        &mut EffectTimers::default(),
    );
    recap.report = battle_report(&hud, &recap, shell);
    recap
}

/// A feat with its keys in alphabetical order.
#[derive(Serialize)]
struct SortedFeat<'a> {
    detail: &'a str,
    title: &'a str,
}

fn feats<S: Serializer>(feats: &[Feat], serializer: S) -> Result<S::Ok, S::Error> {
    serializer.collect_seq(feats.iter().map(|feat| SortedFeat {
        detail: &feat.detail,
        title: &feat.title,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use sloppy_core::sim::round_recap::StorageUnavailable;

    struct Records(Option<String>, bool);
    impl RecordStorage for Records {
        fn get_item(&self, _: &str) -> Result<Option<String>, StorageUnavailable> {
            Ok(self.0.clone())
        }
        fn set_item(&mut self, _: &str, value: &str) -> Result<(), StorageUnavailable> {
            if !self.1 {
                return Err(StorageUnavailable);
            }
            self.0 = Some(value.into());
            Ok(())
        }
    }

    #[test]
    fn clearing_solo_saves_the_whole_survival_target_and_unlocks_kill_goals() {
        use sloppy_core::sim::data::STEP;
        use sloppy_core::sim::{GameMode, MatchPhase, SimulationSetup, VehicleCommand};

        let mut sim = Simulation::new(
            123.0,
            SimulationSetup {
                game_mode: Some(GameMode::Solo),
                ..SimulationSetup::default()
            },
        );
        let player = sim.human_index().unwrap();
        sim.tanks[player].kills = 23;
        sim.start();
        // Fast-forward to the last tick, with the elapsed clock a fraction behind
        // the countdown as it can be after thousands of floating-point steps.
        sim.match_state.time = STEP;
        sim.elapsed = SOLO_TIME - STEP - 1e-9;
        sim.step(VehicleCommand::default(), false);
        assert_eq!(sim.match_state.phase, MatchPhase::Results);
        assert_eq!(sim.match_state.winner, Some(sim.human().team));
        assert!(sim.elapsed < SOLO_TIME);

        let mut store = Records(None, true);
        let recap = round_recap(&sim, &mut store, Shell::Page);
        assert_eq!(recap.stats.get(Metric::LongestLife), SOLO_TIME);
        assert_eq!(SoloTarget::load(&sim, &store), Some(SoloTarget::Kills(24)));
    }

    #[test]
    fn only_a_saved_kill_count_can_be_tied() {
        let mut sim = Simulation::with_seed(123.0);
        let player = sim.human_index().unwrap();
        sim.tanks[player].kills = 3;
        let report = |store: &mut Records| round_recap(&sim, store, Shell::Page).report;
        for old in [
            None,
            Some(r#"{"damage":600}"#),
            Some(r#"{"kills":"bad","rank":2}"#),
        ] {
            let mut store = Records(old.map(String::from), true);
            let first = report(&mut store).progress;
            assert_eq!(first.text, "Next goal · 4 kills");
            assert!(!first.record);
            let tie = report(&mut store).progress;
            assert_eq!(tie.text, "Ties your personal best");
            assert!(tie.record);
        }
        let unsaved = report(&mut Records(None, false));
        assert_eq!(unsaved.progress.text, "Round total");
        assert!(!unsaved.progress.record);
        assert!(unsaved.note.unwrap().text.contains("couldn't be saved"));
    }

    #[test]
    fn solo_targets_take_the_next_whole_second_or_kill_from_an_existing_record() {
        let parse = SoloTarget::from_record;
        assert_eq!(
            parse(r#"{"longestLife":84}"#),
            Some(SoloTarget::Survive(85))
        );
        assert_eq!(
            parse(r#"{"longestLife":600.0,"kills":23}"#),
            Some(SoloTarget::Kills(24))
        );
        for broken in [
            "",
            "{}",
            r#"{"longestLife":-1}"#,
            r#"{"longestLife":600}"#,
            r#"{"longestLife":10000}"#,
            r#"{"longestLife":600,"kills":-1}"#,
        ] {
            assert_eq!(parse(broken), None);
        }
    }
}
