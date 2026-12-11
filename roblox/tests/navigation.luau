--!strict
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local Navigation = shared("Navigation")
	local Vector3 = require("@lune/roblox").Vector3
	local M = shared("Config").M
	local half = 60 * M
	test("Harbor bots reach the middle blue spawn around its concrete screen", function()
		local closed = true
		local function blocked(p: Vector3)
			return closed
				and math.abs(p.X + 43 * M) <= (0.6 + 1.35) * M
				and math.abs(p.Z) <= (5 + 1.35) * M
		end
		local grid = Navigation.new(half, blocked)
		local from, to = Vector3.new(-39 * M, 0, 0), Vector3.new(-53 * M, 0, 0)
		local path = {}
		assert(not grid.clear(from, to))
		assert(grid.find(from, to, path))
		assert(#path > 10, "path must detour")
		local previous = from
		for _, p in path do
			assert(not blocked(p) and grid.clear(previous, p))
			previous = p
		end
		assert(grid.clear(previous, to))
		local first = table.clone(path)
		assert(grid.find(from, to, path))
		for i, p in first do
			assert(path[i] == p, "stable discovery order")
		end
		-- The Hunter can physically fit down the east face. Its start cell
		-- still overlaps the screen, so planning must request a grid route.
		local corner = Vector3.new(-40.6 * M, 0, 0)
		local exit = Vector3.new(-39.75 * M, 0, 8.25 * M)
		assert(not blocked(corner) and not grid.clear(corner, exit))
		assert(grid.find(corner, exit, path) and #path > 0)
		closed = false
		grid.invalidate(Vector3.new(-43 * M, 0, 0), 5.6 * M)
		assert(grid.clear(from, to))
		closed = true
		grid.invalidate(Vector3.new(-43 * M, 0, 0), 5.6 * M)
		assert(not grid.clear(from, to))
	end)
	test("moving cover releases old cells, and a missing member frees just its opening", function()
		local old, new = Vector3.new(-8.25 * M, 0, 0), Vector3.new(8.25 * M, 0, 0)
		local tooth = old
		local post = true
		local grid = Navigation.new(half, function(p)
			local member = math.abs(p.X) < M and (post or p.Z > 2 * M)
			return member or math.abs(p.X - tooth.X) < M
		end)
		local function clear(at)
			return grid.clear(at, at)
		end
		local neighbour = Vector3.new(0, 0, 4 * M)
		assert(not clear(old) and clear(new))
		assert(not clear(Vector3.zero) and not clear(neighbour))
		grid.invalidate(tooth, M)
		tooth = new
		grid.invalidate(tooth, M)
		assert(clear(old) and not clear(new))
		post = false
		grid.invalidate(Vector3.zero, 5 * M)
		assert(clear(Vector3.zero) and not clear(neighbour))
	end)
	test(
		"a sealed lane clears an old route, and reopening it restores the shortest path",
		function()
			local shut = true
			local grid = Navigation.new(half, function(p: Vector3)
				return p.X < -53 * M and p.X > -55 * M and (shut or math.abs(p.Z) > M)
			end)
			local path = { Vector3.zero }
			local from, to = Vector3.new(-57 * M, 0, 0), Vector3.new(-48 * M, 0, 0)
			assert(not grid.find(from, to, path) and #path == 0)
			shut = false
			grid.invalidate(Vector3.new(-54 * M, 0, 0), M)
			assert(grid.find(from, to, path) and #path == 6)
		end
	)
end
