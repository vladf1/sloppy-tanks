--!nocheck
-- Run the server entry point with synchronous jobs. Record which vehicle
-- groups hold up WorldReady and which previews ship before each heartbeat.
local fs = require("@lune/fs")
local luau = require("@lune/luau")

return function(test, shared, root)
	local function boot(soloMap, arrival)
		local polls = 0
		local function noop() end
		local function empty()
			return {}
		end
		local function run(fn, ...)
			fn(...)
		end
		local event = { Connect = noop }
		local prepared, previews, attributes = {}, {}, {}
		local frame = 0
		local callbacks = {}
		local effects = {}
		local tank = { alive = true, vehicle = "Balanced", inputSequence = 0, model = {} }
		local modules = {
			Driving = shared("Driving"),
			Config = shared("Config"),
			Layout = shared("Layout"),
			Net = {
				remote = function(name)
					return {
						FireClient = function(_, player, payload)
							assert(name == "Effect")
							table.insert(effects, { player = player, kind = payload.kind })
						end,
						OnServerEvent = {
							Connect = function(_, fn)
								callbacks[name] = fn
							end,
						},
					}
				end,
			},
			MeshData = {
				meshesFolder = noop,
				useReservedNeighborhoodAtlases = function()
					assert(soloMap == "Neighborhood" and not prepared.reservedAtlases)
					prepared.reservedAtlases = true
				end,
				namedImage = function(name)
					assert(name == "textures_tanks_armor_wear" or prepared.reservedAtlases)
					assert(not prepared[name], "duplicate opening atlas " .. name)
					prepared[name] = true
				end,
				part = function(_, id)
					assert(prepared.Humvee, "requested a Hunter before it was ready")
					return {
						AddTag = function(self, tag)
							assert(tag == "OpeningMesh" and self.Transparency == 1)
							assert(not prepared[id], "duplicate support mesh")
							prepared[id] = true
						end,
					}
				end,
			},
			TankVisuals = {
				prepare = function(id)
					prepared[id] = true
				end,
				botLiveries = empty,
				dress = noop,
			},
			TankModel = {
				meshes = function(id)
					assert(id == "Humvee")
					return { chunks = { {}, {}, {} } }
				end,
				build = function(id, team)
					previews[id .. team] = frame
					return { SetAttribute = noop, GetChildren = empty, GetDescendants = empty }
				end,
			},
		}
		local services = {
			Players = {
				PlayerRemoving = event,
				GetPlayers = function()
					assert(attributes.MenuReady and not attributes.WorldReady)
					polls += 1
					return if polls > (arrival or 0) then { {} } else {}
				end,
			},
			RunService = { PreSimulation = event, Heartbeat = event },
			ReplicatedStorage = {
				WaitForChild = function()
					return modules
				end,
				GetAttribute = function(_, key)
					return attributes[key]
				end,
				SetAttribute = function(_, key, value)
					attributes[key] = value
				end,
			},
		}
		local server = {
			HouseCollapse = {
				keepBodiesInWorld = function()
					assert(soloMap == "Neighborhood" and not prepared.bodiesInWorld)
					prepared.bodiesInWorld = true
				end,
			},
			Deployment = {
				openingMap = function()
					return soloMap
				end,
			},
			Tanks = {
				init = noop,
				publishAim = noop,
				ofPlayer = function()
					return tank
				end,
			},
			CareerStore = { init = noop },
			Weapons = {
				placeMine = function(owner)
					assert(owner == tank)
					if owner.mineCooldown then
						return false
					end
					owner.mineCooldown = true
					return true
				end,
			},
			Match = {
				init = noop,
				finishOpening = noop,
				phase = function()
					return "playing"
				end,
				paused = function()
					return false
				end,
				mapId = function()
					return soloMap or "Village"
				end,
			},
			Pickups = { prepare = noop },
			Arena = {
				prepare = noop,
				build = function(_, waitForAssets)
					assert(waitForAssets())
				end,
				folder = { GetDescendants = empty, SetAttribute = noop },
			},
			DebugHook = { init = noop },
			ServerStats = { start = noop },
			StartupFailure = { report = error },
		}
		luau.load(fs.readFile(root .. "/src/server/Main.server.luau"), {
			environment = {
				game = {
					GetService = function(_, name)
						return services[name]
					end,
				},
				script = { Parent = server },
				require = function(module)
					return module
				end,
				warn = noop,
				Instance = { new = empty },
				Vector3 = { zero = {} },
				task = {
					spawn = run,
					defer = run,
					wait = function()
						frame += 1
						return 0.125
					end,
				},
			},
		})()
		assert(attributes.WorldReady and attributes.MenuReady and prepared.Balanced)
		assert(prepared.textures_tanks_armor_wear)
		assert(attributes.BuildTotal == attributes.BuildFinished)
		return prepared, previews, callbacks, tank, { Parent = services.Players }, effects, polls
	end

	test("an empty Team server gives the first menu priority within a bounded window", function()
		local function checks(map, arrival)
			return select(7, boot(map, arrival))
		end
		assert(checks(nil, 0) == 1, "an existing player starts immediately")
		assert(checks(nil, 3) == 4, "publish as soon as a player arrives")
		assert(checks(nil, math.huge) == 8, "a server without a player must still finish")
		assert(checks("Village", math.huge) == 0, "reserved Solo has no hangar")
	end)

	test("reserved Neighborhood warms its embedded field atlases", function()
		local prepared = boot("Neighborhood")
		assert(prepared.reservedAtlases and prepared.bodiesInWorld)
		for _, name in
			{
				"textures_trees_atlas",
				"textures_trees_atlas_opaque",
				"textures_pickups_atlas",
				"textures_houses_solar",
			}
		do
			assert(prepared[name], "missing opening atlas " .. name)
		end
	end)

	test("only a successful mine drop confirms placement to its driver", function()
		local _, _, net, tank, player, effects = boot(nil)
		local mine = { kind = "mine", model = tank.model }
		net.Command(player, mine)
		assert(#effects == 1 and effects[1].player == player and effects[1].kind == "minePlaced")
		net.Command(player, mine)
		assert(#effects == 1, "cooldown")
		tank.mineCooldown = false
		tank.alive = false
		net.Command(player, mine)
		assert(#effects == 1 and not tank.mineCooldown, "wreck")
	end)

	test("late controls from a wreck cannot spend the new life’s protection or mine", function()
		local _, _, net, tank, player, effects = boot(nil)
		local wreck = tank.model
		tank.model = {}
		tank.inputSequence = 1000
		net.Trigger(player, 0, true, 10, 0)
		net.Trigger(player, 0, false, 11, 0)
		net.Input(player, 1, true, 12, 5)
		net.Command(player, { kind = "mine", model = wreck })
		net.Command(player, { kind = "mine" })
		assert(not tank.pressedAim and not tank.firing and not tank.drive)
		assert(not tank.mineCooldown and #effects == 0)
		net.Trigger(player, 0, true, 1001, 0)
		net.Command(player, { kind = "mine", model = tank.model })
		assert(tank.pressedAim == 0 and tank.firing and #effects == 1)
	end)

	test("a field tap keeps its bearing through release and reordered aim updates", function()
		local _, _, net, tank, player = boot(nil)
		net.Trigger(player, 0, true, 1, 0)
		assert(tank.firing and tank.pressedAim == 0)
		tank.pressedAim = nil
		-- Newer unreliable aim must not invalidate the two reliable edges.
		net.Input(player, 0, false, 4, 0, 3)
		assert(tank.inputSequence == 1 and tank.firing)
		net.Trigger(player, math.pi / 2, true, 2, 0)
		net.Trigger(player, 0, false, 3, 0)
		net.Input(player, 0, true, 2, 0)
		net.Input(player, -1, false, 5, 0, 3)
		assert(tank.inputSequence == 5 and not tank.firing and math.abs(tank.aim + 1) < 1e-6)
		assert(math.abs(tank.pressedAim - math.pi / 2) < 1e-6)
		tank.pressedAim = nil
		net.Trigger(player, 0, true, 2, 0)
		net.Trigger(player, 0 / 0, true, 6, 0)
		assert(not tank.firing and not tank.pressedAim and tank.inputSequence == 5)
	end)

	test("only a reserved Solo opening skips Hunter preparation", function()
		local team = boot(nil)
		local solo = boot("Harbor")
		assert(team.Humvee and not solo.Humvee)
		for id = 1, 3 do
			assert(team[id] and not solo[id], "missing or unwanted Hunter warmup")
		end
	end)

	test("the default Bruiser previews ship first and both teams get every chassis", function()
		local _, previews = boot(nil)
		assert(previews.Balanced1 == 0 and previews.Balanced2 == 0)
		for _, id in shared("Config").VehicleOrder do
			assert(previews[id .. 1] ~= nil and previews[id .. 1] == previews[id .. 2])
			assert(id == "Balanced" or previews[id .. 1] > 0)
		end
	end)
end
