--!strict
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local Arcade = shared("Arcade")
	test("every supply has a short first encounter hint", function()
		for kind in shared("Config").Pickups do
			local hint = Arcade.pickupHints[kind]
			assert(hint and #hint <= 28, kind)
		end
	end)
	test("first knockout, rapid kills and life streaks have distinct moments", function()
		assert(Arcade.headline(1, 1, true) == "FIRST KO!")
		assert(Arcade.headline(1, 0, false) == "KNOCKOUT!")
		assert(Arcade.headline(2, 2, false) == "DOUBLE KILL!")
		assert(Arcade.headline(3, 3, false) == "TRIPLE KILL!")
		assert(Arcade.headline(4, 4, false) == "MULTIKILL  ×4")
		assert(Arcade.headline(1, 3, false) == "DOMINATING!")
		assert(Arcade.headline(5, 5, false) == "UNSTOPPABLE!")
		assert(Arcade.tier(2) == 1 and Arcade.tier(3) == 2 and Arcade.tier(9) == 3)
	end)
	test("only feats and milestones add a note to the knockout feed", function()
		assert(Arcade.feedNote(1, 1, false, "") == nil, "ordinary knockout")
		assert(Arcade.feedNote(1, 6, false, nil) == nil, "do not repeat a streak milestone")
		assert(Arcade.feedNote(1, 1, true, "") == "FIRST KO!", "first knockout")
		assert(Arcade.feedNote(1, 2, false, "REVENGE") == "REVENGE", "solo feat")
		assert(Arcade.feedNote(1, 3, false, nil) == "DOMINATING!", "streak milestone")
		assert(
			Arcade.feedNote(2, 5, false, "RICOCHET") == "UNSTOPPABLE! · RICOCHET",
			"stacked feats"
		)
		assert(Arcade.feedNote(2, 2, false, nil) == "DOUBLE KILL!", "multi")
	end)
	test("only actual bounces and long hits qualify and revenge stacks", function()
		assert(Arcade.feats(false, false, 39.99) == "")
		assert(Arcade.feats(true, false, nil) == "REVENGE")
		assert(Arcade.feats(false, true, nil) == "RICOCHET")
		assert(Arcade.feats(true, true, 40) == "REVENGE + RICOCHET + LONG SHOT 40m")
	end)
	test("stalled drivers steer infield from either side in top-down view", function()
		local layout, spawn = shared("Layout"), shared("Spawn")
		for _, map in layout.maps do
			for team = 1, 2 do
				for slot = 0, map.rules.teamSize - 1 do
					local at = spawn.opening(team, slot, map.scale)
					local key = if at.X < 0 then "D" else "A"
					local side = if at.X < 0 then "right" else "left"
					assert(Arcade.driveHint(team, false, false) == `Press {key} to steer {side}`)
					assert(Arcade.driveHint(team, false, true) == `Push the left stick {side}`)
				end
				assert(Arcade.driveHint(team, true, false) == "Hold W to move forward")
				assert(Arcade.driveHint(team, true, true) == "Push the left stick up")
			end
		end
	end)
	test(
		"starter guidance skips actions already demonstrated and ends after the first match",
		function()
			assert(Arcade.lesson(false, false, true, true) == "Drive")
			assert(Arcade.lesson(false, true, true, true) == "Drive")
			assert(Arcade.lesson(true, false, true, true) == "Fire")
			assert(Arcade.lesson(true, true, true, true) == "Knockout")
			assert(Arcade.lesson(true, true, false, true) == "Finish")
			assert(Arcade.lesson(true, false, false, true) == "Finish", "touch auto-fire KO")
			assert(Arcade.lesson(false, false, true, false) == "Knockout")
			assert(Arcade.lesson(false, false, false, false) == nil)
		end
	)
	test("another visit cannot erase or double-credit the first knockout", function()
		local career = shared("Career")
		local a = career.merge(nil, "one", 0, "Stock", 0, true)
		local b = career.merge(a, "two", 25, "Solar", 33, false)
		local retry = career.merge(b, "one", 0, "Stock", 0, true)
		assert(a.points == 5 and b.points == 30)
		assert(retry.firstKO and retry.points == 30 and retry.finish == "Solar")
		assert(not career.read({ points = 0 }).firstKO)
		local overlap = career.merge(retry, "three", 0, "Stock", 0, true)
		assert(overlap.points == 30)
		local earned = career.reward(true, false, 0, nil, false)
		for _, prior in { 0, career.FIRST_KO_BONUS } do
			local slot, trail = career.resultRewards(prior + earned, earned)
			assert(slot == "Trail" and trail.id == "Solar" and trail.cost <= earned)
		end
	end)
end
