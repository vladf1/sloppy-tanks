--!strict
-- Exercise both sights with the real render callback and the server's shot
-- and hit messages. Keep the clock and drawn properties local to this test.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test, shared, root)
	test("cockpit and overhead share the player's reload and confirmed hull hits", function()
		local function noop() end
		local time = 0
		local events = {}
		local match = { Phase = "playing", GetAttribute = rawget }
		local modules = {
			Config = shared("Config"),
			WaitForChild = rawget,
			Net = {
				remote = function(name)
					return {
						OnClientEvent = {
							Connect = function(_, fn)
								events[name] = fn
							end,
						},
					}
				end,
			},
		}
		local services = {
			Players = { LocalPlayer = { UserId = 7, WaitForChild = noop } },
			GuiService = {},
			ReplicatedStorage = {
				Shared = modules,
				Match = match,
				WaitForChild = rawget,
				FindFirstChild = rawget,
			},
			RunService = {
				BindToRenderStep = function(_, _, _, update)
					events.frame = update
				end,
			},
		}
		local model = {
			OwnerUserId = 7,
			Team = 1,
			TankId = 3,
			Parent = true,
			PrimaryPart = { Position = r.Vector3.zero },
			GetAttribute = rawget,
			IsA = function(_, kind)
				return kind == "Model"
			end,
		}
		local charge, reticle, scale, stroke, dot
		local seat = {
			enabled = true,
			inFirstPerson = true,
			seatBlend = 1,
			reticle = { position = r.Vector2.zero, unit = 10 },
		}
		local client = {
			FirstPerson = seat,
			Camera = {},
			AimLine = {
				update = function(_, _, _, value)
					charge = value
				end,
			},
			HudArt = { paint = noop },
			HudKit = {
				round = noop,
				stroke = function(color)
					stroke = { Color = color }
					return stroke
				end,
				hex = function(value)
					return r.Color3.fromHex(string.format("%06x", value))
				end,
				create = function(kind, props)
					if props.Name == "Reticle" then
						reticle = props
					elseif kind == "UIScale" then
						scale = props
					elseif kind == "Frame" and props.Parent == reticle then
						dot = props
					end
					return props
				end,
			},
		}
		local env = table.clone(r)
		env.os = {
			clock = function()
				return time
			end,
		}
		env.game = {
			GetService = function(_, name)
				return services[name]
			end,
		}
		env.Instance = {
			new = function()
				return { Destroy = noop }
			end,
		}
		env.workspace = {
			CurrentCamera = {
				CFrame = r.CFrame.identity,
				ViewportSize = r.Vector2.new(844, 390),
				FieldOfView = 43,
				WorldToViewportPoint = noop,
			},
			Tanks = {
				GetChildren = function()
					return { model }
				end,
			},
			FindFirstChild = rawget,
		}
		env.script = { Parent = client }
		env.require = function(m)
			return m
		end
		local function load(name)
			return luau.load(
				fs.readFile(root .. "/src/client/" .. name .. ".luau"),
				{ environment = env }
			)()
		end
		client.WorldHud = load("WorldHud")
		local cockpit = load("HudCockpit")
		cockpit.init({}, {})
		client.WorldHud.init()
		local function frame(at)
			time = at
			events.frame(1 / 60)
			cockpit.update(true, 1 / 60)
			local look = client.WorldHud.reticleLook()
			assert(
				dot.BackgroundColor3 == look.center
					and dot.BackgroundTransparency == 1 - look.opacity,
				"cockpit dot differs from the overhead sight"
			)
			assert(
				stroke.Color == look.ink and stroke.Transparency == 1 - look.opacity,
				"cockpit ring differs from the overhead sight"
			)
			return look
		end

		local ready = frame(0)
		assert(
			ready.opacity == 1 and scale.Scale == 0.1 and charge == 1,
			"fresh tank should be ready"
		)
		events.Shot({ shooter = 4, weapon = "Rocket" })
		events.Effect({ kind = "explosion" })
		assert(frame(0) == ready, "other shots should leave the sight alone")
		model.Rapid = 0.1
		events.Shot({ shooter = 3, weapon = "Standard" })
		local reloading = frame(0)
		assert(reloading.opacity == 0.3 and charge == 0, "own shot should dim the sight")
		events.Effect({ kind = "playerHit" })
		assert(
			frame(0.15).center == r.Color3.new(1, 1, 1) and scale.Scale == 0.12,
			"confirmed hits should briefly enlarge and whiten the sight"
		)
		assert(frame(0.17) == reloading and scale.Scale == 0.1, "hit should return to reload")
		match.Paused = true
		frame(0.2)
		local beforePause = charge
		assert(
			frame(10) == reloading and charge == beforePause,
			"reload should freeze during pause"
		)
		match.Paused = false
		assert(frame(10) == reloading, "resume should preserve the remaining reload")
		assert(frame(10.25) == reloading, "stale Rapid must not shorten this shot")
		model.Rapid = 0
		assert(frame(11) == ready and charge == 1, "gun should finish loading after resume")
		events.Effect({ kind = "playerHit" })
		assert(frame(11).scale == 1.2, "mine damage needs no shell contact")
		model.Parent = nil
		model = table.clone(model)
		model.Parent = true
		assert(frame(11.01) == ready, "a new life starts loaded and clear")
		events.Shot({ shooter = 3, weapon = "Standard" })
		frame(11.11)
		local atPromotion = charge
		model.RankIndex = 2
		frame(11.11)
		assert(math.abs(charge - atPromotion) < 1e-6, "promotion should preserve progress")
		assert(frame(11.68) == ready, "promotion should shorten the rest of the reload")
		events.Shot({ shooter = 3, weapon = "Standard", rapid = true })
		assert(frame(11.7) == reloading and frame(12.08) == ready, "Rapid must apply immediately")
		cockpit.update(false, 1 / 60)
		assert(not reticle.Visible, "sight should hide under the menu")
	end)
end
