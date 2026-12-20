--!strict
return function(test, shared)
	local milestone = shared("SoloMilestone").next
	local duration = shared("Config").Solo.time
	local function expect(actual, wanted)
		assert(actual == wanted, `expected {wanted}, got {actual}`)
	end
	local function run(elapsed, bestTime, bestKills, careerTime, kills)
		return milestone(duration - elapsed, kills or 0, bestTime, bestKills, careerTime)
	end

	test("Solo guides new drivers from qualifying through Aurora to a clear", function()
		expect(run(0, nil, nil, 0).title, "SURVIVE 1:00")
		expect(run(59, nil, nil, 0).title, "SURVIVE 0:01")
		expect(run(59, nil, nil, 0).detail, "Drive or fire to qualify")
		expect(run(59, nil, nil, 0).compact, "Drive/fire · Survive 0:01")
		expect(run(60, nil, nil, 0).compact, "Aurora in 2:00")
		expect(run(179, nil, nil, 0).detail, "Survive 0:01 more")
		expect(run(180, nil, nil, 0).compact, "Halfway in 2:00")
		expect(run(300, nil, nil, 0).compact, "Clear at 10:00")
		-- A missing profile cannot establish that a reward is locked. A best
		-- on another map grants the trail, but is never the current record.
		expect(run(120, nil, nil, nil).title, "HALFWAY")
		expect(run(120, nil, nil, 500).title, "HALFWAY")
		expect(run(120, nil, nil, 120).title, "AURORA TRAIL")
	end)

	test("Solo counts the second beyond a tie and returns to the next target", function()
		local tie = run(85, 85, 9, 85)
		expect(tie.title, "BEAT 1:25")
		expect(tie.detail, "Survive 0:01 more")
		assert(tie.fraction < 1, "the last pip should remain empty until the record falls")
		expect(run(86, 85, 9, 85).compact, "Past best 1:25")
		expect(run(90, 85, 9, 85).compact, "Aurora in 1:30")
		expect(run(599, 599, 14, 599).compact, "Beat best in 0:01")
	end)

	test("Only a cleared map chases one more KO, including after a zero-KO clear", function()
		expect(run(60, 599, 0, 600, 0).title, "BEAT 9:59")
		expect(run(60, 600, nil, 600, 3).title, "HALFWAY")
		expect(run(60, 600, 0, 600, 0).detail, "1 KO to beat your best")
		expect(run(60, 600, 0, 600, 1).compact, "Past best · 1 KO")
		expect(run(60, 600, 10, 600, 3).detail, "8 KOs to beat your best")
		expect(run(60, 600, 10, 600, 10).compact, "Record · 10/11 KOs")
		expect(run(60, 600, 10, 600, 11).title, "KO BEST!")
	end)
end
