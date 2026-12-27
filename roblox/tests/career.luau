--!strict
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local career = shared("Career")
	test("music mute survives old profiles and delayed saves", function()
		assert(career.read(nil).music.volume == 50)
		local muted = career.merge(
			nil,
			"new",
			0,
			"Stock",
			0,
			false,
			nil,
			nil,
			nil,
			{ volume = 0, changed = 2 }
		)
		local stale = career.merge(
			muted,
			"old",
			0,
			"Stock",
			0,
			false,
			nil,
			nil,
			nil,
			{ volume = 90, changed = 1 }
		)
		assert(career.read(stale).music.volume == 0)
	end)
	test("service stars start with Prism and advance on lifetime points", function()
		for _, row in
			{
				{ 0, 0, 500, 0 },
				{ 499, 0, 1, 499 / 500 },
				{ 500, 1, 250, 0 },
				{ 749, 1, 1, 249 / 250 },
				{ 750, 2, 250, 0 },
				{ 1125, 3, 125, 0.5 },
			}
		do
			local stars, needed, fill = career.serviceProgress(row[1])
			assert(stars == row[2] and needed == row[3] and fill == row[4])
		end
		assert(career.serviceLabel(1) == "1 SERVICE STAR")
		assert(career.serviceLabel(2) == "2 SERVICE STARS")
	end)
	test("service gear follows existing star thresholds and unlocks just once", function()
		assert(not career.nextService(499))
		for index, slot in career.slots do
			local points = 500 + 250 * index
			local category, service = career.nextService(points - 1)
			assert(category == slot and service == career.service[slot])
			assert(not career.item(slot, service.id, points - 1))
			assert(career.item(slot, service.id, points) == service)
			assert(career.serviceProgress(service.cost) == index + 1)
			local reward, item, extra = career.resultRewards(points + 5, 25, { "Flag" })
			assert(reward == slot and item == service and extra == "Ember")
			assert(not career.resultRewards(points - 1, 25))
			assert(not career.resultRewards(points + 25, 25))
		end
		assert(not career.nextService(1250))
		local gear = { Paint = { id = "Honor", changed = 1 }, Flag = { id = "Stars", changed = 1 } }
		local locked = career.read({ points = 749, gear = gear, finish = "Dust" })
		assert(
			locked.finish == "Stock"
				and locked.gear.Paint.id == "Stock"
				and locked.gear.Flag.id == "Stock"
		)
		local profile =
			career.read(career.merge({ points = 1250 }, "veteran", 0, "Dust", 1, false, gear))
		assert(
			profile.finish == "Dust"
				and profile.gear.Paint.id == "Honor"
				and profile.gear.Flag.id == "Stars"
		)
		assert(profile.points == 1250)
	end)
	test("one-tap rewards give priority to points and list all the new mastery items", function()
		local slot, item, extra = career.resultRewards(55, 50, { "Paint", "Flag" })
		assert(slot == "Trail" and item.id == "Solar" and extra == "Arctic Camo + Sky Ace + Ember")
		slot, item, extra = career.resultRewards(75, 55, { "Paint", "Flag" })
		assert(
			slot == "Trail"
				and item.id == "Solar"
				and extra == "Arctic Camo + High Tide + Sky Ace + Ember"
		)
		slot, item, extra = career.resultRewards(560, 40, { "Paint", "Flag" })
		assert(slot == "Paint" and item.id == "Ace" and extra == "Ember")
		slot, item, extra = career.resultRewards(140, 15, { "Trail" })
		assert(slot == "Trail" and item.id == "Aurora" and extra == nil)
	end)
	test("the first KO can unlock a cosmetic before round points arrive", function()
		local slot, item, extra, before = career.resultRewards(25, 0, nil, true)
		assert(slot == "Trail" and item.id == "Solar" and not extra and before == 20)
		slot, item, extra, before = career.resultRewards(75, 25, nil, true)
		assert(slot == "Paint" and item.id == "Arctic" and extra == "High Tide" and before == 45)
		slot, item, extra, before = career.resultRewards(75, 0)
		assert(slot == "Trail" and item.id == "Mint" and not extra and before == 75)
	end)
	test("results hint the closest unfinished mastery in the current mode", function()
		local streak, paint = career.masteryHint(false, 4, 9, 185)
		assert(paint.id == "Ace" and streak == "4 / 5 KOs IN ONE LIFE")
		local round, flag = career.masteryHint(false, 3, 10, 185)
		assert(flag.id == "Ember" and round == "10 / 12 KOs IN ONE ROUND")
		local solo, trail = career.masteryHint(true, 4, 11, 125)
		assert(trail.id == "Aurora" and solo == "2:05 / 3:00 SURVIVED")
		assert(not career.masteryHint(true, 0, 0, 180))
		assert(not career.masteryHint(false, 5, 12, 0))
	end)
	test(
		"mastery checks records rather than point totals and survives overlapping saves",
		function()
			local near = {
				Team = { kills = 11, bestLife = 4, longestLife = 400 },
				["Solo|Village|Easy"] = { kills = 25, bestLife = 25, longestLife = 179 },
			}
			local gear =
				{ Paint = { id = "Ace", changed = 1 }, Flag = { id = "Ember", changed = 1 } }
			local forged =
				career.read({ points = 100000, finish = "Aurora", gear = gear, bests = near })
			assert(
				forged.finish == "Stock"
					and forged.gear.Paint.id == "Stock"
					and forged.gear.Flag.id == "Stock"
			)
			for slot, goal in career.mastery do
				assert(career.item(slot, goal.item.id, math.huge) == goal.item)
				assert(not career.item(slot, goal.item.id, 100000, near))
			end
			local earned = career.merge(nil, "new", 25, "Aurora", 1, false, gear, {
				Team = { kills = 12, bestLife = 5 },
				["Solo|Quarry|Hard"] = { longestLife = 180 },
			})
			local loaded =
				career.read(career.merge(earned, "old", 10, "Stock", 0, false, nil, near))
			assert(
				loaded.finish == "Aurora"
					and loaded.gear.Paint.id == "Ace"
					and loaded.gear.Flag.id == "Ember"
			)
			assert(loaded.points == 35 and not career.item("Flag", "Ace", 35, loaded.bests))
		end
	)
	test("records merge per metric across visits without mixing team and solo", function()
		local first = career.merge({ points = 100 }, "a", 25, "Stock", 0, nil, nil, {
			Team = { kills = 8, bestLife = 3, damage = 480 },
			["Solo|Village|Easy"] = { kills = 60, longestLife = 170 },
		})
		local second = career.merge(first, "b", 40, "Stock", 0, nil, nil, {
			Team = { kills = 4, bestLife = 4, damage = 550 },
			["Solo|Village|Hard"] = { kills = 15, longestLife = 81 },
		})
		local retry = career.merge(second, "a", 25, "Stock", 0, nil, nil, first.bests)
		local records = retry.bests
		assert(
			retry.points == 165
				and records.Team.kills == 8
				and records.Team.bestLife == 4
				and records.Team.damage == 550
		)
		assert(
			records["Solo|Village|Hard"].kills == 15
				and records["Solo|Village|Easy"].longestLife == 170
		)
		assert(first.bests.Team.bestLife == 3)
		assert(not career.read({ bests = { Team = { kills = "bad" } } }).bests.Team.kills)
	end)
	test("garage previews progress across independent slots and reject invalid equips", function()
		for _, slot in career.slots do
			for _, item in career.catalog[slot] do
				assert(career.item(slot, item.id, item.cost) == item)
				assert(not career.item(slot, item.id, item.cost - 1))
			end
		end
		for _, points in { 0, 25, 50, 75, 100, 175, 200, 250, 350, 400 } do
			local slot, item = career.nextUnlock(points)
			assert(item.cost > points and career.item(slot, item.id, item.cost) == item)
			for _, category in career.slots do
				for _, other in career.catalog[category] do
					assert(other.cost <= points or other.cost >= item.cost)
				end
			end
		end
		assert(not career.nextUnlock(500))
		assert(not career.item("Paint", "Solar", 500))
		assert(not career.item("bad", "Stock", 500))
		local slot, first, second = career.resultRewards(50, 50)
		assert(slot == "Trail" and first.id == "Solar" and second == "Arctic Camo")
		local category, item, extra = career.resultRewards(90, 45)
		assert(category == "Paint" and item.id == "Arctic" and extra == "High Tide")
		local final, goal, other = career.resultRewards(110, 25)
		assert(final == "Trail" and goal.id == "Mint" and other == nil)
	end)
	test("concurrent visits merge each cosmetic independently and validate old saves", function()
		local a = career.merge(
			nil,
			"one",
			75,
			"Solar",
			2,
			false,
			{ Paint = { id = "Arctic", changed = 5 } }
		)
		local b = career.merge(
			a,
			"two",
			0,
			"Stock",
			1,
			false,
			{ Flag = { id = "Wave", changed = 3 }, Paint = { id = "Rally", changed = 4 } }
		)
		assert(b.finish == "Solar" and b.gear.Paint.id == "Arctic" and b.gear.Flag.id == "Wave")
		local c = career.merge(
			b,
			"three",
			0,
			"Stock",
			0,
			false,
			{ Paint = { id = "Lava", changed = 9 }, Flag = { id = "Royal", changed = 9 } }
		)
		assert(c.gear.Paint.id == "Arctic" and c.gear.Flag.id == "Wave")
		assert(career.read({ gear = { Paint = { id = "Lava" } } }).gear.Paint.id == "Stock")
	end)
	test("one active game unlocks Solar, wins and medals accelerate the next finish", function()
		assert(career.reward(false, true, 2, nil, false) == 0)
		assert(career.reward(true, false, 0, nil, false) == 25)
		assert(career.reward(true, true, 2, nil, false) == 50)
		assert(career.reward(true, true, 0, 120, true) == 0)
		assert(career.reward(true, false, 0, 59, false) == 0)
		assert(career.reward(true, false, 0, 60, false) == 5)
		local points, label = career.reward(true, false, 0, 61, false)
		assert(points == 5 and label == "5 PLAY")
		assert(career.reward(true, false, 0, 180, false) == 15)
		assert(career.reward(true, false, 0, 599, false) == 25)
		assert(career.reward(true, true, 0, 600, false) == 40)
		for _, item in career.finishes do
			assert(career.find(item.id, item.cost) == item)
			assert(not career.find(item.id, item.cost - 1))
			if item.cost > 0 then
				local category, nextItem = career.nextUnlock(item.cost - 1)
				assert(category == "Trail" and nextItem == item)
			end
		end
		assert(not career.nextUnlock(500) and not career.find("forged", 1e6))
	end)
	test(
		"career writes survive retries and overlapping rooms without rolling back an equip",
		function()
			local a = career.merge(nil, "a", 25, "Solar", 100)
			local b = career.merge(a, "b", 75, "Mint", 200)
			local retried = career.merge(b, "a", 25, "Solar", 100)
			assert(
				a.points == 25
					and b.points == 100
					and retried.points == 100
					and retried.finish == "Mint"
			)
			local more = career.merge(retried, "a", 50, "Prism", 300)
			assert(more.points == 125 and more.finish == "Mint")
			local stock = career.merge(more, "a", 50, "Stock", 400)
			assert(stock.points == 125 and stock.finish == "Stock")
			for i = 1, 40 do
				stock = career.merge(stock, tostring(i), 25, "Stock", 0)
			end
			assert(stock.points == 1125 and #stock.receipts == 16)
			assert(career.read({ points = 2, finish = "Prism" }).finish == "Stock")
		end
	)
end
