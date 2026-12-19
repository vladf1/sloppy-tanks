--!strict
-- Keep the hull pose fixed while the real render callback sees motion and hits.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test, shared, root)
	local config = shared("Config")
	local function setup(view, reduced)
		local function noop() end
		local events = {}
		local gui = {
			ReducedMotionEnabled = reduced,
			GetPropertyChangedSignal = function(_, name)
				assert(name == "ReducedMotionEnabled")
				return {
					Connect = function(_, fn)
						events.changed = fn
					end,
				}
			end,
		}
		local controls = {
			phone = noop,
			touchEnabled = function()
				return true
			end,
			takeLook = function()
				return events.look or 0, 0
			end,
		}
		local modules = {
			Config = config,
			Driving = shared("Driving"),
			Look = { seatAtmosphere = noop },
			TankModel = {
				modelOrigin = function()
					return r.CFrame.identity
				end,
				aim = function(_, yaw)
					events.aim = yaw
				end,
			},
		}
		local services = {
			GuiService = gui,
			ReplicatedStorage = {
				Shared = modules,
				Match = { Phase = "playing", Camera = view, GetAttribute = rawget },
				WaitForChild = rawget,
				FindFirstChild = rawget,
			},
			RunService = {
				BindToRenderStep = function(_, _, _, fn)
					events.frame = fn
				end,
			},
		}
		local camera = { ViewportSize = r.Vector2.new(1280, 720), WorldToViewportPoint = noop }
		local client = { Controls = controls }
		local env = table.clone(r)
		env.game = {
			GetService = function(_, name)
				return services[name]
			end,
		}
		env.workspace = { CurrentCamera = camera }
		env.script = { Parent = client }
		env.require = function(module)
			return module
		end
		local function load(name)
			return luau.load(
				fs.readFile(root .. "/src/client/" .. name .. ".luau"),
				{ environment = env }
			)()
		end
		client.FirstPerson = load("FirstPerson")
		local rig = load("Camera")
		local hull = {
			Position = r.Vector3.zero,
			CFrame = r.CFrame.identity,
			AssemblyLinearVelocity = r.Vector3.zero,
		}
		rig.init()
		rig.follow({
			Parent = true,
			PrimaryPart = hull,
			Aim = 0.75,
			Vehicle = "Balanced",
			GetAttribute = rawget,
		})
		events.frame(1 / 60)
		local function setReduced(enabled)
			gui.ReducedMotionEnabled = enabled
			events.changed()
		end
		return rig, camera, hull, events, setReduced, controls
	end

	test("reduced motion clears hits immediately and never replays a suppressed kick", function()
		local rig, camera, _, events, setReduced, controls = setup("Classic", false)
		local steady = camera.CFrame
		local aim = controls.overheadView
		rig.hurt(50, r.Vector3.xAxis)
		events.frame(1 / 60)
		assert(
			camera.CFrame.Position ~= steady.Position and camera.CFrame.Rotation ~= steady.Rotation
		)
		assert(controls.overheadView == aim)
		setReduced(true)
		events.frame(1 / 60)
		assert(camera.CFrame == steady)
		rig.hurt(50, r.Vector3.xAxis)
		rig.destroyed()
		events.frame(1 / 60)
		assert(camera.CFrame == steady)
		setReduced(false)
		events.frame(1 / 60)
		assert(camera.CFrame == steady)
	end)

	test(
		"Cockpit starts with reduced motion and keeps the same turret aim while driving",
		function()
			local _, camera, hull, events, setReduced = setup("Cockpit", true)
			local seated = camera.CFrame
			hull.AssemblyLinearVelocity = r.Vector3.zAxis * config.FirstPerson.fullSpeed * config.M
			for _ = 1, 60 do
				events.frame(1 / 60)
				assert(camera.FieldOfView == config.FirstPerson.fieldOfView)
				assert(camera.CFrame == seated and events.aim == 0.75)
			end
			setReduced(false)
			events.frame(1 / 60)
			assert(camera.FieldOfView > config.FirstPerson.fieldOfView and camera.CFrame ~= seated)
			setReduced(true)
			events.frame(1 / 60)
			assert(camera.CFrame == seated and camera.FieldOfView == config.FirstPerson.fieldOfView)
			events.look = 40
			events.frame(1 / 60)
			local yaw = 0.75 - events.look * config.FirstPerson.mouseRadiansPerPixel
			assert(math.abs(events.aim - yaw) < 1e-6 and camera.CFrame.Rotation ~= seated.Rotation)
		end
	)
end
