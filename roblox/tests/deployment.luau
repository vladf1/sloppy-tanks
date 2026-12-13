--!strict
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local plan = shared("DeploymentPlan")
	test("Solo defaults ignore the public room and respect replay choices", function()
		local phone = plan.soloDraft("Village", true)
		assert(phone.difficulty == "Easy" and phone.camera == "Classic")
		assert(plan.soloDraft("Harbor", false).difficulty == "Normal")
		assert(plan.soloDraft("Village", true, "Unknown").difficulty == "Easy")
		assert(plan.soloDraft("Village", true, "Hard").difficulty == "Hard")
		assert(plan.soloDraft("Harbor", false, phone.difficulty).difficulty == "Easy")
		assert(plan.soloDraft("StressTest", true).mapId == "Village")
	end)
	test("a public room never becomes a solo run, even when one player is present", function()
		for _, count in { 1, 2, 12 } do
			assert(plan.route(true, false, false, count) == "reserve")
			assert(plan.route(false, false, false, count) == "team")
		end
		assert(plan.route(true, true, false, 1) == "solo")
		assert(plan.route(true, true, false, 2) == "busy")
		assert(plan.route(false, true, false, 1) == "public")
		assert(plan.route(true, false, true, 1) == "solo")
		assert(plan.route(true, false, true, 2) == "busy")
	end)
	test("arrival keeps only selectable Solo choices and discards player-supplied state", function()
		local input: any = {
			vehicle = "Balanced",
			solo = true,
			mapId = "Village",
			difficulty = "Easy",
			kills = 100,
		}
		local accepted = plan.read(input)
		assert(accepted.vehicle == "Balanced" and accepted.solo and accepted.kills == nil)
		assert(accepted.camera == "Classic", "legacy plan")
		input.camera = "Unknown"
		assert(not plan.read(input))
		input.camera = "Cockpit"
		assert(plan.read(input).camera == "Cockpit")
		input.mapId = "StressTest"
		assert(not plan.read(input))
		input.mapId = "Harbor"
		input.difficulty = "Unknown"
		assert(not plan.read(input))
		input.solo = false
		assert(plan.read(input).difficulty == nil and plan.read(input).camera == nil)
		input.vehicle = "Humvee"
		assert(not plan.read(input), "hunter is a bot-only seat")
		input.vehicle = "Unknown"
		assert(not plan.read(input))
		assert(not plan.read(false))
	end)
end
