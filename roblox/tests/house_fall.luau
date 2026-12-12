--!nocheck
-- Exercise the real section watcher, supplying just the physical poses.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local V = roblox.Vector3
return function(test, shared, root)
	local config = shared("Config")
	local M = config.M
	local fall = luau.load(fs.readFile(root .. "/src/server/HouseFall.luau"), {
		environment = {
			script = { Parent = {} },
			game = {
				GetService = function()
					return { Shared = { Config = config } }
				end,
			},
			require = function(m)
				return m
			end,
			Vector3 = V,
		},
	})()
	local center = V.new(10, 0, 10) * M
	local function panel()
		local at = center + V.new(3, 3, -4) * M
		local part = {
			Position = at,
			AssemblyCenterOfMass = at,
			CFrame = roblox.CFrame.new(at),
			Size = V.one,
			AssemblyLinearVelocity = V.zero,
			AssemblyAngularVelocity = V.zero,
			CollisionGroup = "Landing",
		}
		local piece = { root = part, parts = { part } }
		piece.watch = fall.watch({ piece.parts }, V.xAxis, 10, 100, center)
		return piece, part
	end
	test("an older panel gets a full second to slide outward on each new wedge", function()
		local piece, part = panel()
		piece.watch(piece, 2)
		assert(part.CollisionGroup == "Landing")
		assert((part.AssemblyLinearVelocity - V.new(0.72, -0.6, -0.96) * M).Magnitude < 1e-4)
		part.AssemblyLinearVelocity = V.yAxis * -3 * M
		piece.watch(piece, 2.8)
		part.AssemblyLinearVelocity = V.zero
		piece.watch(piece, 3.1)
		piece.watch(piece, 4.05)
		assert(part.CollisionGroup == "Landing")
		piece.watch(piece, 4.12)
		assert(part.CollisionGroup == "Rubble")
	end)
	test("a slow tipping section cannot count its initial wobble as a landing", function()
		local piece, part = panel()
		part.AssemblyAngularVelocity = V.xAxis * 0.35
		for i = 1, 21 do
			piece.watch(piece, i / 60)
		end
		assert(not fall.landed[piece])
		part.AssemblyLinearVelocity = -V.yAxis * 12 * M
		piece.watch(piece, 0.36)
		part.AssemblyLinearVelocity = V.zero
		piece.watch(piece, 0.38)
		assert(fall.landed[piece])
	end)
end
