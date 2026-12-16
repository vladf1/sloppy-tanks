--!nocheck
-- A terminal failure can be reported by several parallel preparation jobs.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
return function(test, root)
	test("only failed live servers drain existing and future arrivals", function()
		local studio = true
		local attributes = { MenuReady = true }
		local drain, join
		local players = {
			PlayerAdded = {
				Connect = function(_, callback)
					join = callback
				end,
			},
		}
		local function player()
			return {
				Parent = players,
				Kick = function(self, message)
					self.message = message
				end,
			}
		end
		local first, left = player(), player()
		function players:GetPlayers()
			return { first, left }
		end
		local services = {
			Players = players,
			RunService = {
				IsStudio = function()
					return studio
				end,
			},
			ReplicatedStorage = {
				GetAttribute = function(_, key)
					return attributes[key]
				end,
				SetAttribute = function(_, key, value)
					attributes[key] = value
				end,
			},
		}
		local report = luau.load(fs.readFile(root .. "/src/server/StartupFailure.luau"), {
			environment = {
				game = {
					GetService = function(_, name)
						return services[name]
					end,
				},
				task = {
					delay = function(seconds, callback)
						assert(not drain and seconds > 0)
						drain = callback
					end,
				},
			},
		})().report
		report("studio")
		assert(not drain and attributes.BuildFailed == "studio")
		studio = false
		attributes = { MenuReady = true }
		report("supplies")
		report("scenery")
		assert(attributes.BuildFailed == "supplies" and not attributes.MenuReady)
		assert(not first.message and not join)
		left.Parent = nil
		drain()
		assert(first.message:find("supplies") and not left.message)
		local late = player()
		join(late)
		assert(late.message == first.message)
	end)
end
