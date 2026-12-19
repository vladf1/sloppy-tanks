--!nocheck
-- Follow both real client flights. The engine services and the emitter's
-- Rate property are stand-ins so the test can also count redundant writes.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test, shared, root)
	test("live missile smoke adapts by tier and stops rewriting at cruise", function()
		local function noop() end
		local events = {}
		local function signal(name)
			return {
				Connect = function(_, callback)
					events[name] = callback
				end,
			}
		end
		local config = shared("Config")
		local tier = shared("PerfTier")
		local modules = {
			Config = config,
			ShotMotion = shared("ShotMotion"),
			Contacts = shared("Contacts"),
			ImageAssets = {},
			PerfTier = {
				current = function()
					return tier.budget("high")
				end,
				onChange = function(fn)
					events.quality = fn
				end,
			},
			Net = {
				remote = function(name)
					return { OnClientEvent = signal(name) }
				end,
			},
		}
		local services = {
			ReplicatedStorage = {
				WaitForChild = function()
					return modules
				end,
				FindFirstChild = noop,
			},
			RunService = { RenderStepped = signal("frame") },
			Debris = { AddItem = noop },
		}
		local emitters = {}
		local function instance(class)
			if class ~= "ParticleEmitter" then
				return { PivotOffset = r.CFrame.identity, PivotTo = noop }
			end
			local emitter = { writes = 0 }
			table.insert(emitters, emitter)
			return setmetatable(emitter, {
				__newindex = function(self, key, value)
					if key == "Rate" then
						self.writes += 1
						self.rate = value
					else
						rawset(self, key, value)
					end
				end,
			})
		end
		local unused = { init = noop }
		local env = table.clone(r)
		env.script = { Parent = { WreckFires = unused, Blasts = unused, Tracks = unused } }
		env.game = {
			GetService = function(_, name)
				return services[name]
			end,
		}
		env.workspace = { FindFirstChild = noop, ChildAdded = signal("child") }
		env.require = function(m)
			return m
		end
		env.Instance = { new = instance }
		env.TweenInfo = { new = noop }
		local client =
			luau.load(fs.readFile(root .. "/src/client/Effects.luau"), { environment = env })()
		client.init()
		for id, weapon in { "Rocket", "Tow" } do
			events.Shot({
				id = id,
				weapon = weapon,
				sidePellet = true, -- Skip the unrelated muzzle flash and sound.
				team = 1,
				position = r.Vector3.zero,
				muzzle = r.Vector3.yAxis,
				velocity = r.Vector3.zAxis * config.Weapons[weapon].speed,
			})
		end
		local rocket, tow = emitters[1], emitters[2]
		local rocketSpeed = config.Weapons.Rocket.speed * config.Combat.rocketTopSpeedMultiplier
		local dt = 1 / 60
		for _ = 1, math.ceil(config.Combat.rocketAccelerationSeconds / dt) + 1 do
			events.frame(dt)
		end
		for _, name in { "high", "medium", "low", "high" } do
			local budget = tier.budget(name)
			events.quality(budget)
			events.frame(dt)
			assert(
				math.abs(rocket.rate - rocketSpeed / (0.22 * config.M) * budget.particles) < 1e-4
			)
			assert(
				math.abs(tow.rate - config.Weapons.Tow.speed / (0.3 * config.M) * budget.particles)
					< 1e-4
			)
			local writes = rocket.writes + tow.writes
			for _ = 1, 12 do
				events.frame(dt)
			end
			assert(rocket.writes + tow.writes == writes)
		end
		for id = 1, 2 do
			events.ShotEnd({ id = id, how = "intercepted" })
		end
		events.quality(tier.budget("low"))
		events.frame(dt)
		assert(rocket.Enabled == false and tow.Enabled == false)
	end)
end
