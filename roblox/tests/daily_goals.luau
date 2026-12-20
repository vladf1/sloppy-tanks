--!nocheck
return function(test, shared)
	local Daily = shared("DailyGoals")
	local Career = shared("Career")
	test("daily rotation uses midnight UTC and includes nine distinct pairs", function()
		assert(Daily.day(86400 - 0.01) == 0 and Daily.day(86400) == 1)
		local seen = {}
		for day = 0, 8 do
			local goals = Daily.goals(day)
			assert(#goals == 3 and goals[1].metric == "played")
			local pair = goals[2].metric .. "/" .. goals[3].metric
			assert(not seen[pair])
			seen[pair] = true
		end
	end)
	test("daily notices cross each rounded-up midpoint and target at most once", function()
		for day = 0, 8 do
			local goals = Daily.goals(day)
			for i = 2, 3 do
				local goal = goals[i]
				local target = goal.target
				local half = math.ceil(target / 2)
				local sent = 0
				for value = 0, target + 1 do
					local mark = Daily.milestone(goal, value, sent)
					if value == half or value == target then
						assert(mark == value)
						sent = mark
					else
						assert(not mark)
					end
					assert(not Daily.milestone(goal, value, sent))
				end
				assert(Daily.milestone(goal, target + 5, 0) == target)
				assert(not Daily.milestone(goal, half, target))
			end
		end
	end)
	test(
		"a completed board previews the next two challenges through the rotation boundary",
		function()
			for day = 0, 8 do
				local tomorrow = Daily.goals(day + 1)
				local heading, field, skill = Daily.boardText(day, true)
				assert(heading == "TOMORROW")
				assert(field == tomorrow[2].objective and skill == tomorrow[3].objective)
				local rules, _, solo = Daily.boardText(day, false)
				assert(rules:find("ends today") and solo:find("Ending early"))
			end
			local _, damage = Daily.boardText(1, true)
			assert(damage == "Deal 150 hull damage")
		end
	)
	test("daily result hints use the closest unfinished single-round goal", function()
		local goals = Daily.goals(0)
		assert(Daily.hint(goals, { 1, 1, 2 }) == "DAILY +5 · Score 3 KOs · Round best 2")
		assert(Daily.hint(goals, { 1, 1, 1 }) == "DAILY +5 · Collect 2 pickups · Round best 1")
		assert(Daily.hint(goals, { 1, 1, 3 }) == Daily.hint(goals, { 1, 1, 1 }))
		assert(not Daily.hint(goals, { 1, 2, 3 }))
		assert(not Daily.hint(goals, { 0, 0, 0 }))
		assert(
			Daily.hint(Daily.goals(1), { 1, 3, 89 })
				== "DAILY +5 · Survive 90 seconds in one life · Best 89s"
		)
		for day = 0, 8 do
			local pair = Daily.goals(day)
			local first = Daily.hint(pair, { 1, 0, 0 })
			assert(string.find(first, pair[2].objective, 1, true))
			local second = Daily.hint(pair, { 1, pair[2].target, 0 })
			assert(string.find(second, pair[3].objective, 1, true))
		end
	end)
	test("only halfway or closer unfinished daily goals can displace early mastery", function()
		for day = 0, 8 do
			local goals = Daily.goals(day)
			local values = { 1, goals[2].target, goals[3].target }
			for i = 2, 3 do
				local halfway = math.ceil(goals[i].target / 2)
				values[i] = halfway - 1
				local early, close = Daily.hint(goals, values)
				assert(early and close == false)
				values[i] = halfway
				local near, priority = Daily.hint(goals, values)
				assert(near and priority)
				values[i] = goals[i].target
				local done, completePriority = Daily.hint(goals, values)
				assert(not done and not completePriority)
			end
			local stale, priority = Daily.hint(goals, { 0, 1, goals[3].target - 1 })
			assert(not stale and not priority)
		end
	end)
	test("compact notices say what counts, including round and single-life limits", function()
		local expected = {
			pickups = "Daily · 1/2 pickups",
			coverDestroyed = "Daily · Destroy cover 2/4",
			damage = "Daily · 75/150 hull damage",
			kills = "Daily · 2/3 round KOs",
			longestLife = "Daily · 45/90s in one life",
			bestLife = "Daily · 1/2 KOs in one life",
		}
		for day = 0, 2 do
			local goals = Daily.goals(day)
			for index = 2, 3 do
				local goal = goals[index]
				local value = math.ceil(goal.target / 2)
				local title, compact = Daily.notice(goal, value)
				assert(compact == expected[goal.metric], compact)
				assert(title == `DAILY   {value}/{goal.target}`)
				local _, complete = Daily.notice(goal, goal.target)
				assert(complete:find(`{goal.target}/{goal.target}`, 1, true))
			end
		end
	end)
	test("daily progress keeps the best eligible round across both modes", function()
		local team = Daily.round(0, { kills = 1, pickups = 1 })
		local solo = Daily.round(0, { kills = 2, pickups = 1 })
		local saved, first = Daily.merge({}, team)
		local merged, second = Daily.merge(saved, solo)
		assert(first == 5 and second == 0)
		assert(merged["0"].kills == 2 and merged["0"].pickups == 1)
		assert(saved["0"].kills == 1)
		local done, last = Daily.merge(merged, Daily.round(0, { kills = 14, pickups = 2 }))
		assert(last == 10 and done["0"].kills == 3)
		local _, retry = Daily.merge(done, done)
		assert(retry == 0)
	end)
	test("daily credits survive cross-server retries and out-of-order midnight saves", function()
		local function save(profile, id, day)
			return Career.merge(profile, id, 25, "Stock", 0, nil, nil, nil, Daily.round(day, {}))
		end
		local data = save(nil, "B", 101)
		data = save(data, "A", 100)
		data = save(data, "B", 101)
		assert(data.points == 60 and data.daily["100"] and data.daily["101"])
		data = save(data, "C", 101)
		assert(data.points == 85)
		data = save(data, "D", 102)
		assert(data.points == 115 and not data.daily["100"])
		data = save(data, "A", 100)
		assert(data.points == 115 and Daily.latest(data.daily) == 102)
	end)
	test(
		"daily profiles tolerate legacy and malformed progress without awarding points on read",
		function()
			assert(not next(Career.read({ daily = "legacy" }).daily))
			local data = Career.read({
				points = 25,
				daily = {
					bad = 5,
					["0"] = { played = true, pickups = -5 },
					["1"] = { coverDestroyed = 3.8, bestLife = math.huge, kills = 2 },
				},
			})
			assert(data.points == 25 and not data.daily["0"])
			assert(
				data.daily["1"].coverDestroyed == 3
					and not data.daily["1"].bestLife
					and not data.daily["1"].kills
			)
		end
	)
end
