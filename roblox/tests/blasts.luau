--!nocheck
-- Exercise the real blast pool and tier listener with no place or asset downloads.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test, shared, root)
	test("moving puffs follow the positions sampled for their emitter sequences", function()
		local look = shared("BlastLook")
		local groups = {
			fireball = { look.FIRE_PUFFS, look.lobe },
			column = { look.SMOKE_PUFFS, look.column },
			skirt = { look.SKIRT_PUFFS, look.skirt },
			jet = { look.JET_PUFFS, look.jet },
			billow = { look.BILLOW_PUFFS, look.billow },
			exhaust = { look.EXHAUST_PUFFS, look.exhaust },
		}
		for shape = 1, #look.SHAPES do
			for group, sampler in groups do
				local kind = if group == "billow" or group == "exhaust" then "Burnout" else "Tank"
				local b = look.new(kind, 1.2, shape + 0.7, shape, 2, 1, look.linear(look.LANE_DUST))
				for j = 1, sampler[1] do
					local born, life = look.span(b, group, j)
					for _, share in { 0.01, 0.3, 0.8, 0.99 } do
						local t = born + share * life
						local p = sampler[2](b, j, t)
						local x, y, z = look.motion[group](b, j, t - born)
						assert(p.x == x and p.y == y and p.z == z, `{group} {j} drifted`)
					end
				end
			end
		end
	end)

	test("a live blast and its lasting scorch follow a graphics change", function()
		local tier = luau.load(fs.readFile(root .. "/src/shared/PerfTier.luau"))()
		tier.setSetting("medium")
		local modules = {
			BlastLook = shared("BlastLook"),
			PerfTier = tier,
			ImageAssets = { effects_puff = { id = 0 } },
			Config = { M = 3 },
			Relief = shared("Relief"),
		}
		local step, light
		local moved = 0
		local decals = {}
		local function noop() end
		local function emit(emitter)
			assert(emitter.Lifetime, "emitted a core that was never shaped")
		end
		local function instance(kind)
			local object = { Emit = emit, Clear = noop, Position = r.Vector3.zero }
			if kind == "PointLight" then
				light = object
			elseif kind == "Decal" then
				table.insert(decals, object)
			end
			return object
		end
		local function visible()
			local count = 0
			for _, decal in decals do
				if decal.Parent.Name == "Scorch" and decal.Transparency < 1 then
					count += 1
				end
			end
			return count
		end
		local services = {
			ReplicatedStorage = {
				WaitForChild = function()
					return modules
				end,
				FindFirstChild = noop,
			},
			RunService = {
				RenderStepped = {
					Connect = function(_, callback)
						step = callback
					end,
				},
			},
		}
		local environment = {
			game = {
				GetService = function(_, name)
					return services[name]
				end,
			},
			workspace = {
				BulkMoveTo = function(_, parts)
					moved = #parts
				end,
			},
			script = {
				Parent = {
					BlastDebris = { init = noop, clear = noop, throw = noop },
					GroundHeight = { at = noop },
				},
			},
			require = function(module)
				return module
			end,
			Random = {
				new = function()
					return {
						NextNumber = function()
							return 0.5
						end,
					}
				end,
			},
			Instance = { new = instance },
		}
		for name, value in r do
			if not environment[name] then
				environment[name] = value
			end
		end
		local blasts = luau.load(fs.readFile(root .. "/src/client/Blasts.luau"), {
			environment = environment,
		})()
		blasts.init({})
		blasts.explosion({ position = r.Vector3.zero })
		step(0.3)
		assert(light.Enabled and visible() == 2)
		tier.setSetting("low")
		step(0.1)
		assert(visible() == 1, "a full-strength mark kept the previous tier's layers")
		assert(not light.Enabled, "a live blast kept its light on Low")
		assert(moved == 24, "an ordinary blast has no jets or burnout billows")
		step(3)
		tier.setSetting("medium")
		step(0.1)
		assert(visible() == 2 and not light.Enabled, "a retired light came back")
		local pooled = light
		-- Raise quality after shaping the emitters, before the puffs are born.
		blasts.tankDeath({ position = r.Vector3.zero, burnout = true })
		tier.setSetting("high")
		step(0.4)
		assert(light == pooled and light.Enabled, "the next blast reuses the rig")
		assert(
			moved == 26,
			"a burnout replaces the column puffs with three exhaust and four billows"
		)
		step(4)
		blasts.tankDeath({ position = r.Vector3.zero })
		step(0.4)
		assert(moved == 27, "a cook-off restores all columns and uses jets instead of billows")
		blasts.clear()
		step(0.1)
		assert(visible() == 0)
	end)
end
