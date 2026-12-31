--!strict
-- Exercise both sights with the real render callback and the server's shot
-- and hit messages. Keep the clock and drawn properties local to this test.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test, shared, root)
	local function setup(configure)
		local function noop() end
		local time = 0
		local events = {}
		local match = { Phase = "playing", GetAttribute = rawget }
		local modules = {
			Config = shared("Config"),
			Relief = shared("Relief"),
			Layout = shared("Layout"),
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
			GetAttributeChangedSignal = function(self, name)
				assert(name == "Hunted", name)
				return {
					Connect = function(_, callback)
						self.huntChanged = callback
						return {
							Disconnect = function()
								self.huntChanged = nil
							end,
						}
					end,
				}
			end,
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
				Focus = r.CFrame.identity,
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
		if configure then
			configure(env, services)
		end
		client.WorldHud = load("WorldHud")
		local cockpit = load("HudCockpit")
		cockpit.init({}, {})
		client.WorldHud.init()
		local function worldFrame(at)
			time = at
			events.frame(1 / 60)
		end
		local function frame(at)
			worldFrame(at)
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
			worldFrame = worldFrame,
			events = events,
			match = match,
			tanks = tanks,
			env = env,
			scale = scale,
			cockpit = cockpit,
			reticle = reticle,
		}
	end

	test(
		"the overhead sight switches with input without repainting visibility each frame",
		function()
			local parts, writes = {}, 0
			local hud = setup(function(env, services)
				env.script.Parent.Controls = {
					phone = function()
						return false
					end,
				}
				env.script.Parent.AimLine.DEPTH = 0.25
				services.GuiService.GetGuiInset = function()
					return r.Vector2.zero
				end
				services.Players.LocalPlayer.WaitForChild = function()
					return {
						GetGuiObjectsAtPosition = function()
							return {}
						end,
					}
				end
				services.UserInputService = {
					GetLastInputType = function()
						return r.Enum.UserInputType.MouseMovement
					end,
					GetMouseLocation = function()
						return r.Vector2.zero
					end,
				}
				env.workspace.CurrentCamera.ViewportPointToRay = function()
					return { Origin = r.Vector3.zero, Direction = r.Vector3.xAxis }
				end
				local new = env.Instance.new
				env.Instance.new = function(kind)
					if kind ~= "BoxHandleAdornment" and kind ~= "CylinderHandleAdornment" then
						return new(kind)
					end
					local part = {}
					table.insert(parts, part)
					return setmetatable({}, {
						__index = part,
						__newindex = function(_, key, value)
							if key == "Visible" and part.Parent.Name == "Reticle" then
								writes += 1
							end
							part[key] = value
						end,
					})
				end
			end)
			local client = hud.env.script.Parent
			local function check(visible)
				hud.events.frame(1 / 60)
				for _, part in parts do
					if part.Parent.Name == "Reticle" then
						assert(part.Visible == visible)
					end
				end
				assert(writes > 0, "missing a sight transition")
				writes = 0
				hud.events.frame(1 / 60)
				assert(writes == 0, "steady sight rewrote visibility")
			end
			check(false)
			client.FirstPerson.enabled, client.FirstPerson.seatBlend = false, 0
			client.FirstPerson.inFirstPerson = false
			check(true)
			local radius = parts[1].Radius
			hud.events.Effect({ kind = "playerHit" })
			client.Controls.path = {}
			check(false)
			assert(parts[1].Radius > radius, "the path hides the sight")
			client.Controls.path = nil
			check(true)
			assert(parts[1].Radius == radius, "the visible sight already confirms hits")
		end
	)

	test("touch targeting builds one current sight filter only when a target needs it", function()
		local hud = setup()
		local env = hud.env
		local world = env.workspace
		local modules = env.game:GetService("ReplicatedStorage").Shared
		for _, name in { "Driving", "TouchAim", "Contacts" } do
			modules[name] = shared(name)
		end
		local viewer = hud.tanks[1]
		viewer.Vehicle = "Balanced"
		local target = table.clone(viewer)
		target.Team = 2
		target.PrimaryPart = {
			Position = r.Vector3.zAxis * 40,
			CFrame = r.CFrame.identity,
			AssemblyLinearVelocity = r.Vector3.zero,
		}
		local ally = table.clone(viewer)
		ally.PrimaryPart = { Position = r.Vector3.zAxis * 20, CFrame = r.CFrame.identity }
		hud.tanks[2], hud.tanks[3] = target, ally
		local cover = {
			IsA = function()
				return false
			end,
		}
		cover.IsDescendantOf = cover.IsA
		world.Arena = { Cover = cover, FindFirstChild = rawget }
		local writes = 0
		env.RaycastParams = {
			new = function()
				return setmetatable({}, {
					__newindex = function(self, key, value)
						if key == "FilterDescendantsInstances" then
							self.list = table.clone(value)
							writes += 1
						else
							rawset(self, key, value)
						end
					end,
				})
			end,
		}
		local seen
		world.Raycast = function(_, _, delta, params)
			if #params.list > 1 then
				seen = params.list
				if delta.X > 0 then
					return { Instance = cover }
				end
			else
				assert(params.list[1] == cover, "trace lost the cover folder")
			end
		end
		local guide =
			luau.load(fs.readFile(root .. "/src/client/AimGuide.luau"), { environment = env })()
		local camera = world.CurrentCamera
		camera.WorldToViewportPoint = function()
			return r.Vector3.zero
		end
		local _, path = guide.update(viewer, camera, nil, 0, 0)
		assert(path.hitTank and not path.hot, "a direct tap must still hit the ally")
		guide.update(viewer, camera, nil, 0)
		assert(writes == 1 and not seen, "only the cover filter is needed with no candidate rays")
		-- The first enemy is closer but behind cover. Its blocked ray and
		-- the next enemy's clear ray should use the same fresh filter.
		ally.Wreck = true
		local blocked = table.clone(target)
		blocked.PrimaryPart = { Position = r.Vector3.xAxis * 20, CFrame = r.CFrame.identity }
		table.insert(hud.tanks, 2, blocked)
		camera.WorldToViewportPoint = function()
			return r.Vector3.new(100, 100, 1)
		end
		_, path = guide.update(viewer, camera, nil, 0)
		assert(
			writes == 2
				and #seen == 3
				and seen[1] == cover
				and seen[2] == blocked
				and seen[3] == target
		)
		assert(path.hot and path.target == target, "a new sight line should ignore the wreck")
	end)

	test("a partial pull requires a hull hit but a full snap can lead a moving tank", function()
		local hud = setup()
		local env = hud.env
		local modules = env.game:GetService("ReplicatedStorage").Shared
		for _, name in { "Driving", "TouchAim", "Contacts" } do
			modules[name] = shared(name)
		end
		env.RaycastParams = {
			new = function()
				return {}
			end,
		}
		env.workspace.Raycast = function()
			return nil
		end
		local camera = env.workspace.CurrentCamera
		camera.WorldToViewportPoint = function()
			return r.Vector3.new(100, 100, 1)
		end
		local guide =
			luau.load(fs.readFile(root .. "/src/client/AimGuide.luau"), { environment = env })()
		local viewer = hud.tanks[1]
		viewer.Vehicle = "Balanced"
		local target = table.clone(viewer)
		target.Team = 2
		local stats = modules.Config.Vehicles.Balanced
		target.PrimaryPart = {
			CFrame = r.CFrame.identity,
			Size = r.Vector3.new(stats.width, stats.height, stats.length),
			AssemblyLinearVelocity = r.Vector3.zero,
		}
		hud.tanks[2] = target
		local function drag(x)
			target.PrimaryPart.Position = r.Vector3.new(x, 0, 20) * modules.Config.M
			return guide.update(viewer, camera, nil, 0, nil, 0)
		end
		local angle, path = drag(4.3)
		assert(angle > 0 and angle < math.atan2(4.3, 20), "lost partial steering")
		assert(not path.hitTank and not path.hot and not path.target, "miss triggered auto-fire")
		angle, path = drag(2)
		assert(angle > 0 and angle < math.atan2(2, 20), "expected partial steering")
		assert(path.hitTank and path.hot and path.target == target, "lost real hull hit")
		-- The lead lands inside snap reach while the current hull remains outside the lane.
		target.PrimaryPart.AssemblyLinearVelocity = -r.Vector3.xAxis
			* modules.Config.Weapons.Standard.speed
			/ 4
		local _, lead = drag(3)
		assert(not lead.hitTank and lead.hot and lead.target == target, "lost the snapped lead")
	end)

	test("touch aim reuses marching chevrons across stops, zoom and target changes", function()
		local env = setup().env
		local modules = env.game:GetService("ReplicatedStorage").Shared
		modules.Driving = shared("Driving")
		modules.TouchAim = shared("TouchAim")
		local boxes, writes = {}, 0
		env.Instance.new = function(kind)
			assert(kind == "BoxHandleAdornment")
			local box = {}
			table.insert(boxes, box)
			return setmetatable({}, {
				__newindex = function(_, key, value)
					if key ~= "CFrame" and key ~= "Transparency" then
						writes += 1
					end
					box[key] = value
				end,
			})
		end
		local line =
			luau.load(fs.readFile(root .. "/src/client/AimLine.luau"), { environment = env })()
		local anchor = {}
		local leg =
			{ start = r.Vector3.zero, direction = r.Vector3.zAxis, length = 12 * modules.Config.M }
		local path = { legs = { leg }, stopped = true, hot = false }
		local dt = 1 / 60
		line.update(anchor, path, 1, 1, dt)
		local pose, color, size = boxes[2].CFrame, boxes[2].Color3, boxes[2].Size
		writes = 0
		line.update(anchor, path, 1, 1, dt)
		assert(boxes[2].CFrame ~= pose, "chevrons stopped marching")
		assert(writes == 0, "rewrote the same sizes, colours or visibility")

		-- A stop inside the muzzle gap borrows the first pair for the end cap.
		leg.length = 0.4 * modules.Config.M
		line.update(anchor, path, 1, 1, dt)
		assert(boxes[2].Size.X > size.X and boxes[2].Visible)
		for i = 3, #boxes do
			assert(not boxes[i].Visible, "left a chevron beyond the stop")
		end
		-- AimGuide clips a blocker inside the barrel to a zero-length leg.
		leg.length = 0
		line.update(anchor, path, 1, 1, dt)
		for i = 1, 2 do
			assert(boxes[i].Visible and boxes[i].Transparency == 0, "point-blank stop disappeared")
		end
		line.update(anchor, path, 1, 0, dt)
		assert(
			boxes[2].Transparency > 0 and boxes[2].Transparency < 1,
			"the blocked muzzle should dim but stay visible during reload"
		)
		line.update(anchor, nil, 1, 1, dt)
		assert(not boxes[1].Visible and not boxes[2].Visible)
		path.hot = true
		leg.length = 12 * modules.Config.M
		line.update(anchor, path, 1, 0, dt)
		assert(boxes[2].Size == size and boxes[2].Color3 ~= color and boxes[6].Visible)
		local dimmed = boxes[6].Transparency
		line.update(anchor, path, 0.5, 1, dt)
		assert(boxes[2].Size.X == size.X / 2 and boxes[6].Transparency < dimmed)
	end)

	local function captureBars(hud)
		local frames, edges, labels = {}, {}, {}
		local new = hud.env.Instance.new
		hud.env.Instance.new = function(kind)
			local instance = new()
			if kind == "Frame" then
				table.insert(frames, instance)
			elseif kind == "UIStroke" then
				table.insert(edges, instance)
			elseif kind == "TextLabel" then
				instance.Visible = true
				table.insert(labels, instance)
			end
			return instance
		end
		return frames, edges, labels
	end

	test("Ace Hunt follows each live bar without polling or rebuilding a steady marker", function()
		local hud = setup()
		local camera = hud.env.workspace.CurrentCamera
		local depth = 80 * shared("Config").M
		camera.WorldToViewportPoint = function(_, anchor)
			return r.Vector3.new(100 + anchor.X, 100, depth), true
		end
		local _, _, labels = captureBars(hud)
		local viewer = hud.tanks[1]
		local reads = 0
		viewer.GetAttribute = function(self, name)
			if name == "Hunted" then
				reads += 1
			end
			return self[name]
		end
		for team = 1, 2 do
			local bot = table.clone(viewer)
			bot.OwnerUserId, bot.IsBot, bot.Team = nil, true, team
			bot.PrimaryPart = { Position = r.Vector3.new(team, 0, -depth) }
			bot.Hunted = team == 1
			table.insert(hud.tanks, bot)
		end
		hud.events.frame(1 / 60)
		assert(#labels == 1, "late join should mark only the hunted bot")
		local enemy = hud.tanks[3]
		for _, tank in { enemy, viewer } do
			tank.Hunted = true
			tank.huntChanged()
		end
		assert(#labels == 3 and not labels[3].Parent.Visible, "cockpit should hide our own bar")
		local fade = labels[1].TextTransparency
		assert(fade > 0 and fade < 1, "the bar should still be fading in")
		for i = 1, 2 do
			local ace = labels[i]
			assert(ace.Text == "ACE" and ace.Visible and ace.Parent.Visible, "missing ace tab")
			assert(
				ace.Parent.Name == "TankBar" and ace.Parent.Position.X.Offset == 100 + i,
				"wrong bar"
			)
			assert(
				ace.TextTransparency == fade and ace.BackgroundTransparency == fade,
				"hunt started mid-fade"
			)
		end
		local before = reads
		hud.env.Instance.new = function(kind)
			error("steady frame created " .. kind)
		end
		for _ = 1, 120 do
			hud.events.frame(1 / 60)
		end
		assert(reads == before and #labels == 3, "steady frames must not poll or rebuild")
		assert(labels[2].TextTransparency == 0, "new badge must finish fading in with the bar")
		enemy.Hunted = false
		enemy.huntChanged()
		assert(not labels[2].Visible and labels[1].Visible, "only the ended hunt should clear")
		enemy.Wreck = true
		hud.events.frame(1 / 60)
		assert(not enemy.huntChanged, "a wreck must not retain the bar's listener")
	end)

	test("distant bars mark opponents when joining either team", function()
		local hud = setup()
		local camera = hud.env.workspace.CurrentCamera
		camera.FieldOfView = shared("Config").FirstPerson.fieldOfView
		local depth = 80 * shared("Config").M
		camera.WorldToViewportPoint = function(_, anchor)
			return r.Vector3.new(100 + anchor.X, 100, depth), true
		end
		local frames, edges = captureBars(hud)
		-- Other models can replicate before our own, and survive our respawn.
		local viewer = table.remove(hud.tanks)
		for team = 1, 2 do
			local bot = table.clone(viewer)
			bot.OwnerUserId, bot.IsBot, bot.Team = nil, true, team
			bot.PrimaryPart = { Position = r.Vector3.new(team, 0, -depth) }
			table.insert(hud.tanks, bot)
		end
		hud.frame(0)
		for team = 1, 2 do
			local nextViewer = table.clone(viewer)
			viewer.Parent = nil
			viewer = nextViewer
			viewer.Team = team
			hud.tanks[3] = viewer
			hud.frame(team)
			local seen = 0
			for _, frame in frames do
				if frame.Name == "EnemyPointer" and frame.Parent.Visible then
					assert(frame.Parent.Size.Y.Offset >= 16, "distant notch should remain legible")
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

	test("tank bars respect cover edges, camera height and destroyed cover", function()
		local hud = setup()
		local world = hud.env.workspace
		local camera = world.CurrentCamera
		local metres = shared("Config").M
		camera.WorldToViewportPoint = function()
			return r.Vector3.new(100, 100, 20 * metres), true
		end
		local bot = table.clone(hud.tanks[1])
		bot.OwnerUserId, bot.IsBot, bot.Team = nil, true, 2
		bot.Hunted = true
		bot.PrimaryPart = {}
		hud.tanks[2] = bot
		local frames, _, labels = captureBars(hud)
		local cover = { GetAttribute = rawget, Parent = true }
		local signal = {
			Connect = function()
				return { Disconnect = function() end }
			end,
		}
		world.Arena = {
			FindFirstChild = rawget,
			Cover = {
				ChildAdded = signal,
				ChildRemoved = signal,
				GetChildren = function()
					return { cover }
				end,
			},
		}
		local function visible(x, y, z, tx, tz)
			camera.CFrame = r.CFrame.new(x * metres, y * metres, z * metres)
			bot.PrimaryPart.Position = r.Vector3.new(tx * metres, 0, tz * metres)
			hud.events.frame(1) -- Let the fade settle.
			for _, frame in frames do
				if frame.Name == "EnemyPointer" and frame.Visible then
					assert(labels[1].Parent == frame.Parent, "the ace must share cover occlusion")
					return frame.Parent.Visible
				end
			end
			error("enemy bar missing")
		end

		-- Preserve the original parallel-ray test on this post. Subtracting
		-- the padded half-width from the centre first rounds this near miss to a hit.
		hud.match.MapId, cover.CoverId = "Neighborhood", 499
		assert(visible(-28.8125, 1.6, -59, -28.8125, -50), "grazing a post")
		assert(not visible(-28.81, 1.6, -59, -28.81, -50), "inside the post")
		-- Village's timber at z = -33 has a 0.75 m half-depth including the margin.
		hud.match.MapId, cover.CoverId = "Village", 14
		assert(not visible(-40, 1.5, -32.25, -23, -32.25), "parallel on the edge")
		assert(visible(-40, 1.5, -32.24, -23, -32.24), "just clear of the edge")
		assert(not visible(-23, 1.5, -33, -40, -33), "crossing in reverse")
		assert(visible(-23, 32, -33, -40, -33), "high enough to see over the wall")
		-- A low camera needs the short concrete fence immediately. Returning
		-- overhead or switching maps must not retain its obstruction.
		hud.match.MapId, cover.CoverId = "Neighborhood", 100
		local fence = shared("Layout").maps.Neighborhood.cover[100]
		assert(visible(fence.x, 2, fence.z, fence.x, fence.z + 5), "above the fence")
		assert(not visible(fence.x, 1, fence.z, fence.x, fence.z + 5), "below the fence")
		assert(visible(fence.x, 2, fence.z, fence.x, fence.z + 5), "raised camera")
		assert(not visible(fence.x, 1, fence.z, fence.x, fence.z + 5), "second dip")
		cover.Parent = nil
		assert(visible(fence.x, 1, fence.z, fence.x, fence.z + 5), "removed low fence")
		cover.Parent = true
		hud.match.MapId = "Village"
		visible(0, 2, 0, 1, 0)
		-- The turned house's projected extent reaches farther than its unturned sides.
		hud.match.MapId, cover.CoverId = "Neighborhood", 63
		assert(not visible(-22.5, 1.5, -48, -22.5, -24), "turned house")
		cover.Parent = nil
		assert(visible(-22.5, 1.5, -48, -22.5, -24), "removed before ChildRemoved runs")
	end)

	test("phone hits widen only the live player's ring while the sight is hidden", function()
		local rings = {}
		local hud = setup(function(env)
			env.script.Parent.Controls = {
				phone = function()
					return true
				end,
			}
			local new = env.Instance.new
			env.Instance.new = function(kind)
				local object = new(kind)
				if kind == "CylinderHandleAdornment" then
					table.insert(rings, object)
				end
				return object
			end
		end)
		local seat = hud.env.script.Parent.FirstPerson
		seat.enabled, seat.inFirstPerson, seat.seatBlend = false, false, 0
		local frame, effect = hud.worldFrame, hud.events.Effect
		frame(0)
		local rim, paint, pulse = rings[1], rings[2], rings[3]
		assert(rim.Parent.Name == "PlayerRing" and paint.Visible)
		local radius, inner = rim.Radius, paint.InnerRadius
		local height = paint.CFrame
		effect({ kind = "explosion" })
		frame(0.1)
		assert(rim.Radius == radius and paint.InnerRadius == inner)
		effect({ kind = "playerHit" }) -- A mine needs no active touch or shot.
		frame(0.25)
		assert(rim.Radius > radius and paint.InnerRadius > inner, "missing silent hit cue")
		assert(paint.CFrame == height and pulse.Visible, "the spawn pulse stays independent")
		frame(0.27)
		assert(rim.Radius == radius and paint.InnerRadius == inner, "lingering confirmation")

		effect({ kind = "playerHit" })
		frame(0.28)
		assert(rim.Radius > radius)
		local tank = hud.tanks[1]
		hud.tanks[1] = table.clone(tank)
		tank.Parent = nil
		frame(0.29)
		assert(rim.Radius == radius, "confirmation crossed a respawn")
		seat.enabled, seat.inFirstPerson, seat.seatBlend = true, true, 1
		effect({ kind = "playerHit" })
		frame(0.3)
		assert(not rim.Visible and not paint.Visible)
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
