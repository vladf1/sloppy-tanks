--!nocheck
-- Drive the client's real effect handlers. Stand-in emitters count bursts
-- and redundant Rate writes without running a render loop.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test, shared, root)
	local config = shared("Config")
	local tier = shared("PerfTier")
	local function loadClient()
		local function noop() end
		local events = {}
		local function signal(name)
			return {
				Connect = function(_, callback)
					events[name] = callback
				end,
			}
		end
		local modules = {
			Config = config,
			Relief = shared("Relief"),
			ShotMotion = shared("ShotMotion"),
			ShellFlight = shared("ShellFlight"),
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
		local emitters, sounds, images, beams = {}, {}, {}, {}
		local function instance(class)
			if class ~= "ParticleEmitter" then
				local item = { PivotOffset = r.CFrame.identity, PivotTo = noop }
				if class == "ImageLabel" then
					table.insert(images, item)
				elseif class == "Beam" then
					table.insert(beams, item)
				elseif class == "Part" then
					function item:Destroy()
						self.destroyed = true
					end
				end
				return item
			end
			local emitter = { writes = 0, emitted = 0 }
			function emitter:Emit(count)
				self.emitted += count
			end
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
		local guns = {
			-- Nothing stands in a shell's way for 30 m.
			meet = function()
				return 30 * config.M, 0
			end,
		}
		function guns.fired(_, at, velocity)
			local from = shared("Relief").height(at.X, at.Z) + at.Y
			return shared("ShellFlight").laid(at, velocity.Unit, from, guns.meet())
		end
		local unused = { init = noop, start = noop, tankDeath = noop, explosion = noop }
		local env = table.clone(r)
		env.script =
			{ Parent = { WreckFires = unused, Blasts = unused, Tracks = unused, Guns = guns } }
		env.script.Parent.Sounds = {
			play = function(name)
				table.insert(sounds, name)
			end,
		}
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
		return events, emitters, sounds, images, beams
	end

	test("a roof landing plays at the contact event", function()
		local events, _, sounds = loadClient()
		events.Effect({ kind = "roofLand", position = r.Vector3.zero })
		assert(#sounds == 1 and sounds[1] == "roof-land")
	end)
	test("pickup broadcasts show every burst and leave the chime to the private notice", function()
		local events, emitters, sounds = loadClient()
		for id = 1, 12 do
			events.Effect({
				kind = "pickup",
				tankId = id,
				position = r.Vector3.zero,
				color = r.Color3.fromRGB(240, 200, 10),
			})
		end
		assert(#emitters == 12)
		for _, emitter in emitters do
			assert(emitter.emitted == 10)
		end
		assert(#sounds == 0, `pickup broadcasts played {#sounds} sounds`)
	end)

	test("a burnout leaves the hit tick and the explosive's own blast intact", function()
		local events, _, sounds = loadClient()
		events.Effect({ kind = "explosion", position = r.Vector3.xAxis })
		events.Effect({ kind = "playerHit" })
		events.Effect({ kind = "tankDeath", position = r.Vector3.zero, burnout = true })
		assert(table.concat(sounds, ",") == "explosion,hit", "burnout added a second blast")
		events.Effect({ kind = "tankDeath", position = r.Vector3.zero, burnout = false })
		assert(sounds[3] == "explosion", "a normal breakup still explodes")
	end)

	test("tracer halos share the beam head through offscreen launches, spin and bounces", function()
		local events, emitters, _, images, beams = loadClient()
		for id, weapon in { "Standard", "Ricochet", "Spread", "Piercing" } do
			local start = r.Vector3.new(-61, 40, 0)
			local velocity = r.Vector3.xAxis * config.Weapons[weapon].speed
			events.Shot({
				id = id,
				weapon = weapon,
				sidePellet = true,
				team = 1 + id % 2,
				position = start,
				velocity = velocity,
			})
			assert(#images == id and #emitters == 0, "halo must not have a particle's own position")
			local head = beams[id].Attachment0
			local halo = images[id].Parent
			assert(halo.Adornee == head and halo.Parent == head and not halo.AlwaysOnTop)
			assert(halo.Size.X.Scale > 0 and halo.Size.X.Offset == 0 and halo.Size.X == halo.Size.Y)
			events.frame(0.75)
			events.ShotUpdate({ id = id, position = start + velocity, velocity = -velocity })
			events.frame(0.25)
			assert(halo.Adornee == beams[id].Attachment0 and #images == id)
			events.ShotEnd({ id = id, how = "intercepted" })
			assert(head.Parent.destroyed, "tracer outlived its projectile")
		end
	end)

	test("live missile smoke adapts by tier and stops rewriting at cruise", function()
		local events, emitters = loadClient()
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
