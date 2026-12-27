--!strict
-- Reference timings from crates/web/src/sounds.rs plus Roblox volley and menu cues.
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local Vector3 = require("@lune/roblox").Vector3
	local planner = shared("SoundPlanner")
	local M = shared("Config").M
	local right = Vector3.new(1, 0, 0)
	local origin = Vector3.zero

	test("every arena has its own uploaded score, quieter on pause", function()
		local sources = shared("AudioAssets")
		local seen = {}
		for _, map in shared("Layout").order do
			local score, gain = planner.score(map, true, false)
			local paused, quiet = planner.score(map, true, true)
			assert(score and sources[score] and not seen[sources[score]])
			seen[sources[score]] = true
			assert(paused == score and quiet > 0 and quiet < gain)
		end
		assert(planner.score("Village", false, false) == "garage")
	end)
	test("heavy landings have their own clock, separate from destruction", function()
		for _, cue in { "tree-land", "roof-land", "tower-land" } do
			local last = {}
			assert(shared("AudioAssets")[cue])
			assert(planner.plan(last, 0, "tree-fell", origin, right))
			assert(planner.plan(last, 0, cue, origin, right))
			assert(not planner.plan(last, 200, cue, origin, right))
			assert(planner.plan(last, 260, cue, origin, right))
		end
	end)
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
		assert(
			planner.plan(last, 10, "bounce", right * 20 * M, right) == nil,
			"same-frame corner echo"
		)
		assert(planner.plan(last, 10, muzzle, origin, right) == nil)
		assert(planner.plan(last, 10, "hit", origin, right))
		assert(planner.plan(last, 10, "impact", origin, right))
		assert(planner.plan(last, 35, "bounce", origin, right), "later bounce")
		assert(planner.plan(last, 35, muzzle, origin, right), "bounce delayed the next shot")
	end)

	test("a distant battle sound cannot mute one at the tank", function()
		for name, interval in
			{
				explosion = 70,
				bounce = 25,
				spreadHit = 30,
				shot = 35,
				["wood-break"] = 80,
				laser = 50,
			}
		do
			local last = {}
			local function play(ms: number, metres: number)
				return planner.plan(last, ms, name, right * metres * M, right)
			end
			local distant = play(0, 38)
			assert(distant and not play(0, 20), name .. " repeated in the distance")
			local close = play(0, 0)
			assert(close and close > distant, name .. " lost to a distant effect")
			assert(not play(0, 1) and not play(0, 38), name .. " exceeded the batch limit")
			assert(not play(interval - 1, 0) and play(interval, 0), name .. " close interval")
			assert(not play(interval, 38), name .. " echoed after a close effect")
			assert(
				play(2 * interval, 13) and play(2 * interval + 1, 12),
				name .. " lost a close effect at the boundary"
			)
			assert(
				not play(3 * interval, 38) and play(3 * interval + 1, 38),
				name .. " far interval"
			)
		end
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
		assert(planner.cues.victory.sample == "victory" and planner.cues.defeat.sample == "defeat")
	end)

	test(
		"a burst on either flank leaves room for both near impacts and personal feedback",
		function()
			local last = {}
			local function impact(ms: number, x: number)
				return planner.plan(last, ms, "impact", right * x * M, right)
			end
			for _, x in { -20, 20 } do
				local gain, pan = impact(0, x)
				assert(gain == 0.09 and pan == x / 25)
				assert(impact(0, x) == nil)
			end
			assert(impact(1, 1) and impact(2, 2))
			assert(impact(25, 3) == nil)
			assert(planner.plan(last, 25, "hit", origin, right))
			assert(planner.plan(last, 25, "shot", origin, right, true))
			assert(impact(25, -20) and impact(25, 20))
			assert(impact(26, 1) and impact(27, 2), "each lane recovers independently")
		end
	)

	test("mine confirmation and empty ammo clicks leave impacts and hit ticks alone", function()
		local last = {}
		local function play(ms: number, name: string)
			return planner.plan(last, ms, name, origin, right)
		end
		assert(planner.cues.ammoEmpty.pitch > 1 and planner.cues.minePlaced.sample == "mine-set")
		assert(play(0, "ammoEmpty") < planner.cues.minePlaced.gain)
		assert(play(0, "minePlaced"))
		assert(play(0, "impact") and play(0, "impact") and play(0, "hit"))
		assert(play(0, "ammoEmpty") == nil and play(349, "ammoEmpty") == nil)
		assert(play(350, "ammoEmpty"))
	end)

	test("ordinary KOs sound different from crates, even between streak milestones", function()
		local last = {}
		local cue = planner.knockout(1, 1, false)
		assert(cue == "knockout" and planner.cues[cue].pitch > 1)
		assert(planner.plan(last, 0, "pickup", origin, right))
		assert(planner.plan(last, 0, cue, origin, right))
		assert(planner.plan(last, 0, "hit", origin, right))
		for _, streak in { 0, 2, 4, 6 } do
			assert(planner.knockout(1, streak, false) == cue)
		end
		assert(planner.knockout(1, 1, true) == "promotion")
		assert(planner.knockout(2, 2, false) == "promotion")
		assert(planner.knockout(1, 5, false) == "promotion")
	end)

	test("a special knockout and the rank it earns share one chime", function()
		local last = {}
		local cue, pitch = planner.knockout(1, 3, false)
		assert(cue == "promotion" and pitch > 1)
		assert(planner.plan(last, 0, cue, origin, right))
		assert(planner.plan(last, 16, "promotion", origin, right) == nil)

		assert(planner.plan(last, 16, "victory", origin, right), "round win still plays")
		assert(planner.plan(last, 100, "promotion", origin, right))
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
