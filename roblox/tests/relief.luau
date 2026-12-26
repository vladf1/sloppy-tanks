--!nocheck
-- The Neighborhood's ground as the port reads it: senda_terrain.rs's heights, lifts and
-- lean, and the squares its solid ground is built of.
return function(test, shared)
	local Relief = shared("Relief")
	local M = shared("Config").M
	local V = require("@lune/roblox").Vector3
	local function near(a, b, off)
		assert(math.abs(a - b) < off, `expected {b}, got {a}`)
	end

	test("other maps are level", function()
		Relief.use("Village")
		assert(Relief.height(30, -40) == 0)
		assert(Relief.lift(V.new(1, 2, 3)) == V.new(1, 2, 3))
		assert(#Relief.slabs(0.1, 8) == 0)
	end)

	test("covers stand at the ground's height", function()
		Relief.use("Neighborhood")
		local checked = 0
		for _, def in shared("LevelData").Neighborhood.cover do
			-- Entries keep their house's level, and walls sink a little.
			if def.kind == "House" or def.kind == "Tree" or def.kind == "Drum" then
				near(Relief.height(def.x * M, def.z * M) / M, def.y or 0, 0.01)
				checked += 1
			end
		end
		assert(checked > 80)
		Relief.use(nil)
	end)

	test("lifting undoes levelling, and the lean faces up the slope", function()
		Relief.use("Neighborhood")
		local at = V.new(-20 * M, 1.4, -52 * M)
		local there = Relief.level(Relief.lift(at))
		near(there.Y, at.Y, 1e-4)
		local sx, sz = Relief.slope(at.X, at.Z)
		local up = Relief.lean(at.X, at.Z).UpVector
		near(-up.X / up.Y, sx, 1e-4)
		near(-up.Z / up.Y, sz, 1e-4)
		Relief.use(nil)
	end)

	test("a pick finds the level point drawn under the ray", function()
		local eye = V.new(4 * M, 45 * M, 30 * M)
		for _, map in { "Village", "Neighborhood" } do
			Relief.use(map)
			for _, at in { { -20, -30 }, { 12, 5 }, { 35, -48 } } do
				local wanted = V.new(at[1] * M, M, at[2] * M)
				local found = Relief.pick(eye, Relief.lift(wanted) - eye, M)
				assert(
					found and (found - wanted).Magnitude < 0.02 * M,
					`{map}: {found} for {wanted}`
				)
			end
			assert(Relief.pick(eye, V.new(0, 1, 0), M) == nil, "a ray at the sky")
		end
		Relief.use(nil)
	end)

	test("a flat mark clears the ground it lies on", function()
		Relief.use("Neighborhood")
		for _, at in { { -20, -52 }, { 0, -48 }, { 30, 10 }, { 40, -45 } } do
			local x, z, reach = at[1] * M, at[2] * M, 2 * M
			local lie = Relief.lay(x, z, reach)
			for turn = 0, 7 do
				local angle = turn * math.pi / 4
				local edge = lie
					* V.new(math.cos(angle) * reach * 0.9, 0, math.sin(angle) * reach * 0.9)
				local over = (edge.Y - Relief.height(edge.X, edge.Z)) / M
				assert(over > -0.05 and over < 0.7, `{over} m over the ground at {at[1]}, {at[2]}`)
			end
		end
		Relief.use(nil)
		assert(Relief.lay(3, 4, 5).Position == V.new(3, 0, 4))
	end)

	test("the solid ground's slabs lie just under the ground", function()
		Relief.use("Neighborhood")
		local slabs = Relief.slabs(0.1 * M, 16)
		local area = 0
		for _, slab in slabs do
			for _, corner in { { 0, 0 }, { -1, -1 }, { 1, -1 }, { -1, 1 }, { 1, 1 } } do
				local at = slab.top
					* V.new(corner[1] * slab.width / 2, 0, corner[2] * slab.depth / 2)
				local under = (Relief.height(at.X, at.Z) - at.Y) / M
				-- The banks past the arena's edge are steeper than anything lies on.
				if math.max(math.abs(at.X), math.abs(at.Z)) < 75 * M then
					assert(
						under > -0.06 and under < 0.5,
						`{under} m under the ground at {at / M}, slab {slab.width / M} x {slab.depth / M}`
					)
				end
			end
			area += slab.width * slab.depth * slab.top.UpVector.Y
		end
		near(math.sqrt(area) / M, 210, 0.5)
		assert(#slabs < 2000, `{#slabs} slabs`)
		Relief.use(nil)
	end)
end
