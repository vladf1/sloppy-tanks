--!strict
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local career = shared("Career")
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
		local slot, first, second = career.rewardPreview(50, 50)
		assert(slot == "Trail" and first.id == "Solar" and second.id == "Arctic")
		local category, item, extra = career.rewardPreview(90, 45)
		assert(category == "Paint" and item.id == "Arctic" and extra.id == "Wave")
		local final, goal, other = career.rewardPreview(110, 25)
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
