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
		closed = false
		grid.invalidate(Vector3.new(-43 * M, 0, 0), 5.6 * M)
		assert(grid.clear(from, to))
		closed = true
		grid.invalidate(Vector3.new(-43 * M, 0, 0), 5.6 * M)
		assert(not grid.clear(from, to))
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
