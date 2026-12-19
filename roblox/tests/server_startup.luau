--!nocheck
-- Run the server entry point with synchronous jobs. Record which vehicle
-- groups hold up WorldReady and which previews ship before each heartbeat.
local fs = require("@lune/fs")
local luau = require("@lune/luau")

return function(test, shared, root)
	local function boot(soloMap)
		local function noop() end
		local function empty()
			return {}
		end
		local function run(fn)
			fn()
		end
		local event = { Connect = noop }
		local prepared, previews, attributes = {}, {}, {}
		local frame = 0
		local modules = {
			Config = shared("Config"),
			Layout = shared("Layout"),
			Net = {
				remote = function()
					return { OnServerEvent = event }
				end,
			},
			MeshData = { meshesFolder = noop },
			TankVisuals = {
				prepare = function(id)
					prepared[id] = true
				end,
				botLiveries = empty,
				dress = noop,
			},
			TankModel = {
				build = function(id, team)
					previews[id .. team] = frame
					return { SetAttribute = noop, GetChildren = empty, GetDescendants = empty }
				end,
			},
		}
		local services = {
			Players = { PlayerRemoving = event },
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
			Deployment = {
				openingMap = function()
					return soloMap
				end,
			},
			Tanks = { init = noop },
			CareerStore = { init = noop },
			Match = {
				init = noop,
				finishOpening = noop,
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
					end,
				},
			},
		})()
		assert(attributes.WorldReady and attributes.MenuReady and prepared.Balanced)
		assert(attributes.BuildTotal == attributes.BuildFinished)
		return prepared, previews
	end

	test("only a reserved Solo opening skips Hunter preparation", function()
		local team = boot(nil)
		local solo = boot("Harbor")
		assert(team.Humvee and not solo.Humvee)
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
