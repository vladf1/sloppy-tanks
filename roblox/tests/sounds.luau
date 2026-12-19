--!strict
-- Matched to crates/web/src/sounds.rs with the same frame times and distances.
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local Vector3 = require("@lune/roblox").Vector3
	local planner = shared("SoundPlanner")
	local M = shared("Config").M
	local right = Vector3.new(1, 0, 0)
	local origin = Vector3.zero

	test("tank-relative sound gain and screen pan ignore camera height", function()
		local plan = planner.plan
		local gain, pan = plan({}, 0, "explosion", Vector3.new(0, 100, 20 * M), right)
		assert(gain == 0.225 and pan == 0, "a blast 20 m ahead is centred at half gain")
		local _, left = plan({}, 0, "impact", Vector3.new(-12.5 * M, 0, 0), right)
		assert(left == -0.5, "half left")
		local _, turned = plan({}, 0, "impact", Vector3.new(0, 0, 30 * M), Vector3.new(0, 0, 1))
		assert(turned == 1, "looking east turns a southern impact fully right")
		local last = {}
		assert(plan(last, 0, "explosion", right * 39 * M, right) == nil)
		local edge = plan(last, 0, "explosion", right * 38 * M, right)
		assert(math.abs(edge - 0.45 * 0.05) < 1e-12, "a distant blast spends no interval")
	end)

	test("one muzzle sound family preserves the player's shot in a volley", function()
		local last = {}
		local function shot(now: number, weapon: string?, own: boolean?)
			return planner.plan(last, now, planner.shot(weapon), origin, right, own)
		end
		assert(shot(1000, nil) == 0.25)
		assert(shot(1020, "Rocket") == nil)
		assert(shot(1020, "Spread", true) == 0.25)
		assert(shot(1040, "Ricochet") == nil, "own shot restarted the interval")
		assert(shot(1055, "Piercing") == 0.25)
		local samples = shared("AudioAssets")
		for _, id in shared("Config").AmmoOrder do
			assert(samples[planner.shot(id)], id .. " has an uploaded sound")
		end
	end)

	test("ricochets ring independently of the launch, hit tick and shell stop", function()
		local last = {}
		local muzzle = planner.shot("Ricochet")
		assert(planner.plan(last, 0, muzzle, origin, right))
		local gain, pan = planner.plan(last, 10, "bounce", right * 20 * M, right)
		assert(planner.cues.bounce.sample == muzzle and planner.cues.bounce.pitch > 1)
		assert(gain == 0.07 and pan == 0.8)
		assert(planner.plan(last, 10, muzzle, origin, right) == nil)
		assert(planner.plan(last, 10, "hit", origin, right))
		assert(planner.plan(last, 10, "impact", origin, right))
		assert(planner.plan(last, 35, muzzle, origin, right), "bounce delayed the next shot")
	end)

	test("Spread impacts share one thump without suppressing other weapons", function()
		local last = {}
		local function pellet(ms: number)
			return planner.plan(last, ms, "spreadHit", origin, right)
		end
		assert(planner.plan(last, 0, "spreadHit", right * 39 * M, right) == nil)
		assert(pellet(0) == 0.21)
		assert(pellet(0) == nil and pellet(17) == nil)
		assert(planner.plan(last, 17, "pierce", origin, right))
		assert(planner.plan(last, 17, "impact", origin, right))
		assert(pellet(30), "a later impact still plays")
	end)

	test("menu and result cues share uploaded clips without stealing battle timers", function()
		local samples = shared("AudioAssets")
		for name, cue in planner.cues do
			assert(samples[cue.sample] and cue.pitch > 0 and cue.gain > 0, name)
		end
		local last = {}
		assert(planner.plan(last, 0, "deploy", origin, right))
		assert(planner.plan(last, 100, "deploy", origin, right) == nil, "double tap")
		assert(planner.plan(last, 100, "promotion", origin, right))
		assert(planner.cues.victory.pitch == 2 * planner.cues.victoryBass.pitch)
	end)

	test("hit, laser, blast and cover have independent limits while impacts stack", function()
		local last = {}
		local function play(ms: number, name: string)
			return planner.plan(last, ms, name, origin, right)
		end
		assert(planner.destruction("Drum") == nil)
		assert(play(0, planner.destruction("Cargo")) == 0.24)
		assert(play(0, planner.destruction("House")) == nil)
		assert(play(0, "explosion") == 0.45)
		assert(play(0, "laser") == 0.12)
		local gain, pan = play(0, "hit")
		assert(gain == 0.14 and pan == 0)
		assert(play(0, "hit") == nil)
		assert(play(0, "impact") == 0.18 and play(0, "impact") == 0.18)
		assert(play(49, "laser") == nil and play(50, "laser") == 0.12)
		assert(play(69, "explosion") == nil and play(70, "explosion") == 0.45)
		assert(play(79, "wood-break") == nil and play(80, "rubble-break") == 0.24)
		assert(play(79, "hit") == nil and play(80, "hit") == 0.14)
	end)
end
