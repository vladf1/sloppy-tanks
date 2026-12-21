--!strict
-- Keep one hangar open through replication, a cold switch and rapid taps.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

local function signal()
	local listeners = {}
	local function connect(_, fn)
		listeners[fn] = true
		return {
			Disconnect = function()
				listeners[fn] = nil
			end,
		}
	end
	return {
		Connect = connect,
		Once = connect,
		listeners = listeners,
		fire = function(value)
			for fn in listeners do
				fn(value)
			end
		end,
	}
end

return function(test, shared, root)
	test("a hangar hands off only complete tank previews to the latest selection", function()
		local now, tasks = 0, {}
		local function resume(thread)
			local ok, delay = coroutine.resume(thread)
			assert(ok, delay)
			if coroutine.status(thread) ~= "dead" then
				tasks[thread] = now + (delay or 0.01)
			end
		end
		local function step(time)
			now = time
			for thread, due in table.clone(tasks) do
				if now >= due and tasks[thread] then
					tasks[thread] = nil
					resume(thread)
				end
			end
		end
		local function noop() end
		local function blank()
			return {}
		end
		local env = table.clone(r)
		env.task = {
			spawn = function(fn)
				resume(coroutine.create(fn))
			end,
			wait = coroutine.yield,
			defer = function(fn)
				fn()
			end,
			delay = function(delay, fn)
				local thread = coroutine.create(fn)
				tasks[thread] = now + delay
				return thread
			end,
			cancel = function(thread)
				tasks[thread] = nil
			end,
		}
		env.os = {
			clock = function()
				return now
			end,
		}
		local view, fallback
		local world =
			{ ChildAdded = signal(), ChildRemoved = signal(), FindFirstChildOfClass = rawget }
		local loaded = signal()
		local ready, fetching = {}, {}
		local templates = { FindFirstChild = rawget }
		local config = shared("Config")
		local cards = {}
		for _, id in config.VehicleOrder do
			local name = id .. "1"
			cards[id] = { class = id }
			local hull = { Size = r.Vector3.one, CFrame = r.CFrame.identity }
			local source = {
				Name = name,
				IsA = function()
					return true
				end,
				PrimaryPart = hull,
				PreviewDescendants = 1,
				GetAttribute = rawget,
				GetDescendants = function()
					return { hull }
				end,
			}
			templates[name] = source
			function source.Clone()
				local part = {
					IsA = source.IsA,
					MeshContent = { Uri = name },
					TextureContent = { Uri = name .. "-paint" },
				}
				local copy = {
					Name = name,
					PrimaryPart = hull,
					PivotTo = noop,
					GetChildren = function()
						return { part }
					end,
					FindFirstChild = rawget,
				}
				function copy:Destroy()
					self.Parent, world.Model = nil, nil
					world.ChildRemoved.fire(self)
				end
				return setmetatable(copy, {
					__newindex = function(self, k, v)
						rawset(self, k, v)
						if k == "Parent" then
							world.Model = self
							world.ChildAdded.fire(self)
						end
					end,
				})
			end
		end
		local services = {
			UserInputService = { InputChanged = signal(), InputEnded = signal() },
			ContentProvider = {
				GetAssetFetchStatus = function(_, uri)
					return if fetching[uri]
						then r.Enum.AssetFetchStatus.Loading
						else r.Enum.AssetFetchStatus.Success
				end,
			},
			Players = {
				LocalPlayer = {
					GetAttribute = rawget,
					GetAttributeChangedSignal = signal,
					AttributeChanged = signal(),
				},
			},
			ReplicatedStorage = {
				WaitForChild = rawget,
				FindFirstChild = rawget,
				GetAttribute = rawget,
				GetAttributeChangedSignal = signal,
				GarageTanks = templates,
				Shared = {
					Config = config,
					Catalog = { DIFFICULTY_OPTIONS = {} },
					Career = { mastery = {}, find = noop },
					TankFinish = { apply = noop },
				},
			},
		}
		local arrows = {}
		local client = {
			TankStyle = { apply = noop },
			OpeningAssets = {
				previewLoaded = loaded,
				previewReady = function(model)
					return ready[model.Name]
				end,
			},
			HudArt = { icon = noop },
			HudDaily = { button = noop },
			Sounds = { play = noop },
			HudMenus = { TANK_CARDS = cards },
			HudGarage = {
				markEntry = function()
					return noop
				end,
			},
			HangarArt = {
				backdrop = noop,
				arrow = noop,
				choice = function()
					return noop
				end,
				mode = function()
					return noop
				end,
				rules = blank,
				button = function(_, name, _, _, _, _, fn)
					arrows[name] = fn
					return {}
				end,
			},
			RoundUI = {
				canvas = function()
					return {
						Parent = true,
						Destroying = signal(),
						GetPropertyChangedSignal = signal,
					}
				end,
				text = blank,
				action = function()
					return { FindFirstChildOfClass = blank }
				end,
			},
			HudKit = {
				line = noop,
				hex = noop,
				setTextSize = noop,
				rect = function()
					return { Size = r.UDim2.fromOffset(608, 422), FindFirstChild = rawget }
				end,
				create = function(class, props)
					if class == "WorldModel" then
						world.Parent = view
						view.WorldModel = world
						return world
					elseif class == "ViewportFrame" then
						view = props
						props.Parent.Turntable = props
						props.InputBegan, props.Destroying, props.FindFirstChildOfClass =
							signal(), signal(), rawget
					end
					return props
				end,
			},
			HudSetupParts = {
				radial = function()
					return { FindFirstChildOfClass = blank }
				end,
				tankPicture = function()
					fallback = { Parent = true, Visible = true }
					return fallback
				end,
				fillPreview = function(_, id)
					fallback.id = id
				end,
			},
		}
		env.game = {
			GetService = function(_, name)
				return services[name]
			end,
		}
		env.script = { Parent = client }
		env.require = function(module)
			return module
		end
		local function load(name)
			return luau.load(
				fs.readFile(root .. "/src/client/" .. name .. ".luau"),
				{ environment = env, debugName = name }
			)()
		end
		client.GarageStage = load("GarageStage")
		local start = load("HudStart")
		start.build(
			{ AbsoluteSize = r.Vector2.new(1280, 800) },
			false,
			{},
			{ teamTank = "Balanced" },
			1,
			{},
			noop
		)
		assert(fallback.Visible and fallback.id == "Balanced", "missing initial roster picture")
		step(0.200)
		step(0.201)
		ready.Balanced1 = true
		loaded.fire("Balanced1")
		assert(world.Model, "ready preview still waiting for the next timer")
		assert(view.ImageTransparency == 1 and fallback.Visible, "skipped first draw")
		step(0.22)
		step(0.24)
		assert(view.ImageTransparency == 0 and not fallback.Visible, "first preview stayed hidden")
		arrows.NextTank()
		ready.Heavy1 = true
		loaded.fire("Heavy1")
		-- The viewport starts fetching the texture a frame after preload success.
		step(0.26)
		fetching["Heavy1-paint"] = true
		assert(
			world.Model.Name == "Heavy1"
				and fallback.id == "Heavy"
				and fallback.Visible
				and view.ImageTransparency == 1,
			"revealed second tank before its viewport draw"
		)
		step(0.28)
		assert(fallback.Visible, "showed the second tank without paint")
		arrows.NextTank()
		arrows.NextTank()
		assert(
			world.Model.Name == "Balanced1" and not fallback.Visible and view.ImageTransparency == 0,
			"warm switch blinked"
		)
		ready.Scout1 = true
		loaded.fire("Scout1")
		step(0.30)
		assert(
			world.Model.Name == "Balanced1" and not next(loaded.listeners) and not next(tasks),
			"stale preview waiter"
		)
		arrows.NextTank()
		assert(
			fallback.Visible and view.ImageTransparency == 1,
			"revealed a loading texture on an immediate switch"
		)
		fetching["Heavy1-paint"] = nil
		step(0.32)
		step(0.34)
		assert(
			not fallback.Visible and view.ImageTransparency == 0,
			"kept the roster picture after paint loaded"
		)
		arrows.PreviousTank()
		ready.Heavy1 = nil
		arrows.NextTank()
		ready.Heavy1 = true
		step(0.55)
		assert(
			world.Model.Name == "Heavy1",
			"late replication without a preload notification was missed"
		)
		arrows.PreviousTank()
		step(0.57)
		step(0.59)
		ready.Heavy1 = nil
		arrows.NextTank()
		world.Parent = nil
		view.Destroying.fire()
		loaded.fire("Heavy1")
		assert(
			not world.Model and not next(loaded.listeners) and not next(tasks),
			"destroyed viewport retained a waiter"
		)
	end)
end
