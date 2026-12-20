--!strict
-- sim/combat_record.rs, sim/round_recap.rs and web/battle_report.rs.
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local CombatRecord = shared("CombatRecord")
	local Report = shared("BattleReport")

	test("a solo run survives the clock, falls or ends early, regardless of the score", function()
		local function run(winner: number?, early: boolean, cause: any?)
			return Report.outcome({
				solo = true,
				scores = { 0, 12 },
				winner = winner,
				endedEarly = early,
				cause = cause,
			}, 1, { "BLUE", "RED" })
		end
		local result, title, line = run(1, false)
		assert(
			result == "won"
				and title == "SURVIVED"
				and line == "Ten minutes. One tank. Still standing.",
			"surviving the clock wins even when behind on kills"
		)
		result, title, line = run(nil, true)
		assert(
			result == "ended" and title == "BATTLE ENDED" and line == "Run ended early.",
			"early exit uses the neutral heading"
		)
		assert(not Report.lost(result) and not Report.won(result), "an early exit has no winner")
		result, title, line = run(2, false, { killer = "Bob", weapon = "Rocket" })
		assert(result == "lost" and title == "TANK DESTROYED", "a destroyed tank loses")
		assert(
			line == "Bob destroyed you with a rocket blast. One more run?",
			"names the killer and weapon"
		)
		line = select(3, run(2, false, { killer = "Me", weapon = "Mine", ownGoal = true }))
		assert(
			line == "You destroyed yourself with a mine explosion. One more run?",
			"a self kill overrides the name"
		)
		line = select(3, run(2, false, { weapon = "Drum" }))
		assert(
			line == "You were destroyed by an exploding barrel. One more run?",
			"an unowned explosion uses the correct article"
		)
		line = select(3, run(2, false))
		assert(line == "One more run?", "missing cause leaves the prompt intact")
	end)

	test("a phone names the weapon before the attacker on a Solo loss", function()
		local enemy = { killer = "DUST DEVIL", weapon = "Rocket" }
		assert(Report.phoneCause("lost", enemy) == "Rocket blast  ·  DUST DEVIL")
		assert(
			Report.phoneCause("lost", { killer = "Me", weapon = "Mine", ownGoal = true })
				== "Mine explosion  ·  Self-inflicted"
		)
		assert(Report.phoneCause("lost", { weapon = "Drum" }) == "Exploding barrel")
		assert(Report.phoneCause("lost", { killer = "NITRO" }) == "Destroyed by NITRO")
		assert(Report.phoneCause("lost", { weapon = "None", killer = "" }) == nil)
		assert(Report.phoneCause("lost", nil) == nil)
		assert(Report.phoneCause("won", enemy) == nil and Report.phoneCause("ended", enemy) == nil)
	end)

	test("a multikill and busiest minute use rolling, half-open windows", function()
		local record = CombatRecord.new()
		for _, time in { 0, 5, 9, 60 } do
			CombatRecord.kill(record, time, 1, true, 100, 100, "Standard")
		end
		assert(record.stats.multikill == 2, "a kill exactly five seconds old drops out")
		assert(record.stats.busiestMinute == 3, "a kill exactly sixty seconds old drops out")
		assert(
			#record.recentKills == 3 and record.recentKills[1] == 5,
			"only the last minute stays in memory"
		)
		for _, time in { 60, 64.99 } do
			CombatRecord.kill(record, time, 1, true, 100, 100, "Standard")
		end
		assert(record.stats.multikill == 3, "simultaneous kills count individually")
		assert(record.stats.busiestMinute == 5, "the minute crosses the clock mark")
		CombatRecord.kill(record, 130, 1, true, 100, 100, "Standard")
		assert(
			#record.recentKills == 1 and record.stats.busiestMinute == 5,
			"stale times drop without erasing the peak"
		)
	end)

	test("old-life credit counts for the round and can settle a score only once", function()
		local record = CombatRecord.new()
		record.revengeTarget = 7
		assert(not CombatRecord.currentLife(false, 1, 1), "a wreck cannot earn experience")
		local current = CombatRecord.currentLife(true, 2, 1)
		assert(not current, "a replacement cannot earn old-life experience")
		CombatRecord.kill(record, 1, 7, current, 1, 100, "Mine")
		assert(
			record.stats.clutchKills == 0 and record.stats.posthumousKills == 1,
			"a grave kill never counts as clutch"
		)
		assert(
			record.stats.mineKills == 1 and record.stats.revengeKills == 1,
			"the same kill can be a mine and revenge"
		)
		assert(record.revengeTarget == nil, "revenge spends the target")
		assert(CombatRecord.currentLife(true, 2, 2), "the living shooter earns experience")
		CombatRecord.kill(record, 2, 7, true, 25, 100, "Drum")
		CombatRecord.kill(record, 3, 7, true, 25.01, 100, "Standard")
		assert(
			record.stats.clutchKills == 1 and record.stats.revengeKills == 1,
			"the quarter-hull boundary is inclusive"
		)
		assert(
			record.stats.mineKills == 1 and record.stats.multikill == 3,
			"a drum is not a mine and the window spans lives"
		)
		local fresh = CombatRecord.new()
		assert(
			#fresh.recentKills == 0 and fresh.stats.multikill == 0,
			"the next round starts empty"
		)
	end)

	test("a first or incomplete kill record sets a target without claiming a tie", function()
		local previous = { pickups = 1 }
		local goal = Report.progress(3, previous.kills, false, true)
		assert(goal.text == "Next goal · 4 KOs" and not goal.record and not goal.meter)
		assert(Report.progress(0, nil, false, true).text == "Next goal · 1 KO")
		assert(Report.progress(3, nil, false, false).text == "UNRANKED RUN")
		assert(Report.progress(3, 3, false, true).record)
	end)

	test("Solo phone KOs compare with an earlier eligible run, never with this run", function()
		assert(Report.phoneKillLabel(6, { kills = 8 }) == "KOs · BEST 8")
		assert(Report.phoneKillLabel(0, { kills = 8 }) == "KOs · BEST 8")
		assert(Report.phoneKillLabel(6, { kills = 6 }) == "KOs · TIED BEST")
		assert(Report.phoneKillLabel(0, { kills = 0 }) == "KOs")
		assert(Report.phoneKillLabel(6, { kills = 2 }) == "KOs", "keep the new-best star")
		assert(Report.phoneKillLabel(6, { longestLife = 180 }) == "KOs", "partial best")
		assert(Report.phoneKillLabel(6, nil) == "KOs", "first or unranked run")
	end)

	test("the report leads with records and only prints three notable highlights", function()
		local quiet = { pickups = 3, multikill = 2, busiestMinute = 2 }
		assert(#Report.details(quiet, {}) == 0, "routine tallies stay off the strip")
		local busy = { rank = 2, clutchKills = 1, revengeKills = 1, pickups = 4 }
		local best, improved, count = Report.compareBests(quiet, busy)
		assert(count == 1 and improved.pickups, "a pickup record counts")
		assert(best.pickups == 4 and best.multikill == 2, "the higher values survive")
		local details = Report.details(busy, improved)
		assert(
			#details == 3 and details[1].label == "Pickups" and details[1].record,
			"a new best leads the three highlights"
		)
		assert(
			details[2].label == "Top rank" and details[2].value == "Elite",
			"rank zero is Rookie"
		)
		assert(details[3].label == "Clutch kills", "clutch precedes revenge")
		local triple = Report.details({ multikill = 3 }, {})
		assert(#triple == 1 and triple[1].label == "Best multikill", "a triple qualifies")
	end)

	test("the ten web feats keep their thresholds, wording and priority", function()
		local stats = {
			multikill = 3,
			clutchKills = 2,
			posthumousKills = 1,
			mineKills = 2,
			revengeKills = 1,
			coverDestroyed = 10,
			longestLife = 180,
			busiestMinute = 5,
			rank = 3,
		}
		local feats = Report.feats(stats, 20, 13)
		assert(
			#feats == 3 and feats[1].title == "ONE-TANK ARMY",
			"three feats with multikill first"
		)
		assert(feats[2].title == "TOO ANGRY TO DIE", "clutch second")
		assert(feats[3].detail == "1 kill from a previous life's ordnance", "singular grave kill")
		stats.multikill, stats.clutchKills, stats.posthumousKills = 2, 1, 0
		feats = Report.feats(stats, 20, 13)
		assert(
			feats[1].title == "MIND YOUR STEP" and feats[2].detail == "1 score settled",
			"mine and singular revenge"
		)
		assert(feats[3].title == "URBAN REDEVELOPMENT", "cover threshold")
		stats.mineKills, stats.revengeKills, stats.coverDestroyed = 1, 0, 9
		feats = Report.feats(stats, 20, 13)
		assert(feats[1].detail == "65% direct hit rate across 20 projectiles", "accuracy threshold")
		assert(
			feats[2].detail == "3:00 without getting wrecked" and feats[3].title == "RUSH HOUR",
			"clock and busiest minute"
		)
		assert(
			Report.feats(stats, 19, 19)[3].title == "LOCAL LEGEND",
			"accuracy needs twenty shots"
		)
		stats.longestLife, stats.busiestMinute, stats.rank = 179, 4, 2
		assert(#Report.feats(stats, 20, 12) == 0, "no consolation feats")
	end)
end
