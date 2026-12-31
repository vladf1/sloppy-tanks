--!nocheck
-- Drive the real server Heartbeat callback, controlling physics and tweens by hand.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local Vector3 = roblox.Vector3

return function(test, shared, root)
	test("Solo holds falling bodies, late drops and cleanup through pause and reset", function()
		local step
		local services = {
			WaitForChild = function()
				return { Config = shared("Config"), Relief = shared("Relief") }
			end,
			IsServer = function()
				return true
			end,
			Heartbeat = {
				Connect = function(_, callback)
					step = callback
				end,
			},
			Create = function(_, part)
				return {
					Play = function()
						part.fading = true
					end,
					Pause = function()
						part.fading = false
					end,
					Destroy = function()
						part.cancelled = true
					end,
					Completed = {
						Once = function(_, callback)
							part.complete = callback
						end,
					},
				}
			end,
		}
		local fallen = luau.load(fs.readFile(root .. "/src/server/FallenPieces.luau"), {
			environment = {
				game = {
					GetService = function()
						return services
					end,
				},
				require = function(item)
					return item
				end,
				Instance = {
					new = function()
						return { Destroy = function() end }
					end,
				},
				TweenInfo = { new = function() end },
				Vector3 = Vector3,
				Enum = roblox.Enum,
				workspace = { Gravity = 196.2 },
			},
		})()
		local velocity = Vector3.new(1, -2, 3)
		local spin = Vector3.new(-2, 0, 1)
		local function drop()
			local part = {
				Size = Vector3.one,
				Position = Vector3.zero,
				CFrame = roblox.CFrame.new(),
				AssemblyMass = 1,
				Transparency = 1,
				SetNetworkOwner = function(self)
					assert(not self.Anchored, "owner changed while anchored")
				end,
				Destroy = function(self)
					self.Parent = nil
				end,
			}
			return fallen.drop({
				parts = { part },
				folder = {},
				velocity = velocity,
				spin = spin,
				life = 10,
				deadline = 20,
			})
		end

		local body = drop()
		local fading = drop()
		fallen.clear(fading)
		step(0.1)
		assert(fading.root.fading, "fade never started")
		fallen.setPaused(true)
		local late = drop()
		assert(
			body.root.Anchored and late.root.Anchored and not fading.root.fading,
			"pause missed active or late debris"
		)
		body.root.AssemblyLinearVelocity = Vector3.zero
		body.root.AssemblyAngularVelocity = Vector3.zero
		fallen.setPaused(true)
		step(60)
		assert(fallen.now() == 0.1 and fallen.live() == 2, "pause advanced simulation")
		fallen.setPaused(false)
		assert(not body.root.Anchored and not late.root.Anchored, "body stayed frozen")
		assert(
			body.root.AssemblyLinearVelocity == velocity
				and body.root.AssemblyAngularVelocity == spin,
			"lost momentum"
		)
		assert(fading.root.Anchored and fading.root.fading, "fading part woke or failed to fade")
		fading.root.complete(roblox.Enum.PlaybackState.Completed)
		assert(not fading.root.Parent, "completed fade left debris")

		step(1)
		step(0.4)
		assert(body.rested and body.root.Anchored, "rest failed")
		fallen.setPaused(true)
		fallen.clear(late)
		assert(not late.root.fading, "fade began while paused")
		fallen.setPaused(false)
		assert(
			body.root.Anchored and late.root.fading,
			"resuming woke settled debris or missed fade"
		)
		fallen.setPaused(true)
		fallen.reset()
		assert(
			late.root.cancelled and fallen.live() == 0 and not drop().root.Anchored,
			"reset left a tween or body frozen"
		)
	end)
end
