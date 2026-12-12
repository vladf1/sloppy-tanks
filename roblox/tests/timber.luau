--!strict
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local Roblox = require("@lune/roblox")
	local v = Roblox.Vector3.new
	local zero, up = v(0, 0, 0), v(0, 1, 0)
	local M = shared("Config").M
	local motion = shared("TimberMotion")
	local splinters = shared("TimberChips")
	local dt = 1 / 60
	test("every Village corner holds exactly two perpendicular open beam ends", function()
		local layout = shared("Layout")
		local covers = layout.maps.Village.cover
		local count = 0
		for _, post in covers do
			if not post.join or not post.join.post then
				continue
			end
			count += 1
			local x, z = 0, 0
			for _, wall in covers do
				if layout.cornerSupports(post, wall) then
					if wall.w > wall.d then
						x += 1
					else
						z += 1
					end
					local closed = table.clone(wall)
					closed.join = { openMin = false, openMax = false, post = false }
					assert(not layout.cornerSupports(post, closed))
				end
			end
			assert(x == 1 and z == 1)
		end
		assert(count == 8)
	end)

	test(
		"timber landing ignores free fall, damps slide and starts fresh after another throw",
		function()
			local state = motion.start(zero)
			local falling = v(0, -3, 0) * M
			motion.step(state, 0.14, falling, zero, nil)
			assert(not state.landed, "gravity was mistaken for impact")
			local slide = v(1, 0, 0) * M
			local spin = up
			local velocity, turn = motion.step(state, dt, slide, spin, nil)
			assert(state.landed, "upward change marks contact")
			assert(velocity.X > slide.X * 0.99 and turn.Y > 0.99, "heavy drag at first contact")
			for _ = 1, 132 do
				velocity, turn = motion.step(state, dt, velocity, turn, nil)
			end
			assert(velocity.Magnitude < 0.015 * M and turn.Magnitude < 0.01, "piece still creeping")
			motion.wake(state, slide, 8)
			velocity, turn = motion.step(state, dt, slide, spin, nil)
			assert(
				velocity.X > slide.X * 0.99 and turn.Y > 0.99,
				"old damping swallowed a fresh hop"
			)
		end
	)

	test("only slow timbers balanced on an end are tipped until nearly flat", function()
		local state = motion.start(zero)
		assert(not motion.tipping(state, up, 0), "early tip")
		state.age = 1.1
		assert(not motion.tipping(state, up, M), "moving piece")
		assert(motion.tipping(state, up, 0), "upright post")
		local _, turn = motion.step(state, dt, zero, zero, up)
		assert(turn.Magnitude > 2.4 and turn:Cross(up).X > 0, "finite tip from vertical")
		assert(motion.tipping(state, v(0.8, 0.6, 0), 0), "stopped half-way")
		assert(not motion.tipping(state, v(1, 0, 0), 0), "flat beam keeps turning")
	end)

	test("fallen posts shatter only on direct hits, while beams always fly whole", function()
		local out = v(0, 0, -1)
		assert(motion.kick(false, true, out, 1) == nil, "pierced post still blocks the way")
		local thrown = motion.kick(true, true, out, 1)
		assert(thrown and thrown.Y > 0 and thrown.Z < 0, "beam broke instead of hopping")
		local post = motion.kick(false, false, out, 0.5)
		assert(post == thrown * 0.5, "a distant blast should toss the post")
	end)

	test("a later burst reaches landed panels and throws heavier groups less", function()
		local reach, core = motion.radii(2, 0.5)
		assert(reach == 3.6 and core == 1)
		local _, small = motion.radii(0.4, 0.5)
		assert(small == 0.5)
		local out = v(-1, 0, 0)
		local single = motion.throw(out, 1, 1)
		assert(single.X < 0 and single.Y > 0)
		assert(motion.throw(out, 1, 4) == single * 0.5)
	end)

	local function roll()
		return 0.5
	end
	test("a knocked beam and a fallen beam shed different cuts and sprays", function()
		local event = { position = up * M, from = v(0, 1, -1) * M, size = 0.7, face = false }
		assert(splinters.count(event, roll) == 8, "dislodged count")
		local piece = splinters.make(event, 1, roll)
		assert(piece.board and piece.velocity.Z > 0, "offcut follows blow")
		event.size = 2.52
		assert(splinters.count(event, roll) == 18, "broken post count")
		event.face = true
		assert(splinters.count(event, roll) == 13, "face count")
		for i = 1, 3 do
			local chip = splinters.make(event, i, roll)
			assert(chip.board == (i == 3) and chip.velocity.Z < 0, "slivers and offcut spray back")
			assert(chip.color.R > chip.color.G and chip.color.G > chip.color.B, "timber hue")
		end
	end)

	test("scattered wood bounces at most three times and settles broad face down", function()
		local seed = 7
		local function draw()
			seed = seed * 16807 % 2147483647
			return seed / 2147483647
		end
		local event = { position = up * 1.54 * M, size = 2.52 }
		for _, hz in { 30, 60, 120 } do
			for index = 1, 18 do
				local chip = splinters.make(event, index, draw)
				local stopped = false
				for _ = 1, hz * 3 do
					stopped = splinters.step(chip, 1 / hz, draw)
					if stopped then
						break
					end
				end
				assert(stopped and chip.contacts > 0 and chip.contacts <= 3, "bounces")
				assert(math.abs(chip.rotation.UpVector.Y) > 0.98, "stuck on edge")
				assert(
					chip.position.Y > 0.03 * M and chip.position.Y < 0.1 * M,
					"hovering or buried"
				)
			end
		end
	end)
end
