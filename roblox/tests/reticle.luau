--!strict
-- Exercise both sights with the real render callback and the server's shot
-- and hit messages. Keep the clock and drawn properties local to this test.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test, shared, root)
	local function setup()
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
		local tanks = { model }
		local reticle, scale, stroke, dot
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
					events.charge = value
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
					return tanks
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

		return {
			frame = frame,
			events = events,
			match = match,
			tanks = tanks,
			env = env,
			scale = scale,
			cockpit = cockpit,
			reticle = reticle,
		}
	end

	test("distant bars mark opponents when joining either team", function()
		local hud = setup()
		local camera = hud.env.workspace.CurrentCamera
		camera.FieldOfView = 58
		local depth = 80 * shared("Config").M
		camera.WorldToViewportPoint = function(_, anchor)
			return r.Vector3.new(100 + anchor.X, 100, depth), true
		end
		local frames, edges = {}, {}
		local new = hud.env.Instance.new
		hud.env.Instance.new = function(kind)
			local instance = new()
			if kind == "Frame" then
				table.insert(frames, instance)
			elseif kind == "UIStroke" then
				table.insert(edges, instance)
			end
			return instance
		end
		-- Other models can replicate before our own, and survive our respawn.
		local viewer = table.remove(hud.tanks)
		for team = 1, 2 do
			local bot = table.clone(viewer)
			bot.OwnerUserId, bot.IsBot, bot.Team = nil, true, team
			bot.PrimaryPart = { Position = r.Vector3.new(team, 0, -depth) }
			table.insert(hud.tanks, bot)
		end
		hud.frame(0)
		table.insert(hud.tanks, viewer)
		for team = 1, 2 do
			viewer.Team = team
			hud.frame(team)
			local seen = 0
			for _, frame in frames do
				if frame.Name == "EnemyPointer" and frame.Parent.Visible then
					local other = frame.Parent.Position.X.Offset - 100
					assert(frame.Visible == (team ~= other), "only an enemy should have a pointer")
					seen += 1
				end
			end
			assert(seen == 2, "both distant tanks should be visible")
			for _, edge in edges do
				if edge.Parent.Parent.Visible then
					assert(edge.Thickness >= 1, "distant team colour needs a full pixel")
				end
			end
		end
	end)

	test("cockpit and overhead share the player's reload and confirmed hull hits", function()
		local hud = setup()
		local frame, events, match = hud.frame, hud.events, hud.match
		local model = hud.tanks[1]
		local ready = frame(0)
		assert(
			ready.opacity == 1 and hud.scale.Scale == 0.1 and events.charge == 1,
			"fresh tank should be ready"
		)
		events.Shot({ shooter = 4, weapon = "Rocket" })
		events.Effect({ kind = "explosion" })
		assert(frame(0) == ready, "other shots should leave the sight alone")
		model.Rapid = 0.1
		events.Shot({ shooter = 3, weapon = "Standard" })
		local reloading = frame(0)
		assert(reloading.opacity == 0.3 and events.charge == 0, "own shot should dim the sight")
		events.Effect({ kind = "playerHit" })
		assert(
			frame(0.15).center == r.Color3.new(1, 1, 1) and hud.scale.Scale == 0.12,
			"confirmed hits should briefly enlarge and whiten the sight"
		)
		assert(frame(0.17) == reloading and hud.scale.Scale == 0.1, "hit should return to reload")
		match.Paused = true
		frame(0.2)
		local beforePause = events.charge
		assert(
			frame(10) == reloading and events.charge == beforePause,
			"reload should freeze during pause"
		)
		match.Paused = false
		assert(frame(10) == reloading, "resume should preserve the remaining reload")
		assert(frame(10.25) == reloading, "stale Rapid must not shorten this shot")
		model.Rapid = 0
		assert(frame(11) == ready and events.charge == 1, "gun should finish loading after resume")
		events.Effect({ kind = "playerHit" })
		assert(frame(11).scale == 1.2, "mine damage needs no shell contact")
		model.Parent = nil
		model = table.clone(model)
		model.Parent = true
		hud.tanks[1] = model
		assert(frame(11.01) == ready, "a new life starts loaded and clear")
		events.Shot({ shooter = 3, weapon = "Standard" })
		frame(11.11)
		local atPromotion = events.charge
		model.RankIndex = 2
		frame(11.11)
		assert(math.abs(events.charge - atPromotion) < 1e-6, "promotion should preserve progress")
		assert(frame(11.68) == ready, "promotion should shorten the rest of the reload")
		events.Shot({ shooter = 3, weapon = "Standard", rapid = true })
		assert(frame(11.7) == reloading and frame(12.08) == ready, "Rapid must apply immediately")
		hud.cockpit.update(false, 1 / 60)
		assert(not hud.reticle.Visible, "sight should hide under the menu")
	end)
end
