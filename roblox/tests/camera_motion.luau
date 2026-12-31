--!strict
-- Keep the hull pose fixed while the real render callback sees motion and hits.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test, shared, root)
	local config = shared("Config")
	local function setup(view, reduced, hybrid)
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
			Relief = shared("Relief"),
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
		local client = { Controls = controls, Guns = { lay = noop, lineHeight = noop } }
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
		if hybrid then
			local function signal(name)
				return {
					Connect = function(_, fn)
						events[name] = fn
					end,
				}
			end
			events.now = 0
			events.clockReads = 0
			env.os = {
				clock = function()
					events.clockReads += 1
					return events.now
				end,
			}
			services.ContextActionService = { BindActionAtPriority = noop }
			services.UserInputService = {
				TouchEnabled = true,
				KeyboardEnabled = true,
				PreferredInput = r.Enum.PreferredInput.KeyboardAndMouse,
				InputBegan = signal("begin"),
				InputChanged = signal("move"),
				InputEnded = signal("finish"),
				GamepadDisconnected = signal("disconnect"),
				GetPropertyChangedSignal = function()
					return signal("preferred")
				end,
				GetMouseDelta = function()
					return r.Vector2.new(30, 0)
				end,
			}
			events.input = services.UserInputService
			gui.GetGuiInset = function()
				return r.Vector2.zero
			end
			client.AimGuide = { clear = noop }
			modules.TouchInput = shared("TouchInput")
			modules.PlayerInput = shared("PlayerInput")
			client.Controls = load("Controls")
			controls = client.Controls
		end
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

	test(
		"Cockpit restores mouse look after hybrid touch without switching on touch echoes",
		function()
			local _, camera, _, events, _, controls = setup("Cockpit", true, true)
			local input = events.input
			local kind = r.Enum.UserInputType
			local move = { UserInputType = kind.MouseMovement, Delta = r.Vector3.xAxis }
			local click = { UserInputType = kind.MouseButton1 }
			local finger = { UserInputType = kind.Touch, Position = r.Vector2.zero }
			local function prefer(device)
				input.PreferredInput = device
				events.preferred()
			end
			local function frame(touch)
				events.frame(1 / 60)
				assert(controls.touchEnabled() == touch, "unexpected layout")
				assert(input.MouseIconEnabled == touch, "mouse lock did not follow input")
			end
			prefer(r.Enum.PreferredInput.Touch)
			events.begin(finger, true) -- tap PLAY
			events.finish(finger)
			controls.release()
			frame(true)
			prefer(r.Enum.PreferredInput.KeyboardAndMouse)
			events.move(move)
			events.begin(click, false)
			events.finish(click)
			frame(true)
			events.now += 1
			prefer(r.Enum.PreferredInput.Touch)
			events.move(move)
			frame(true)
			prefer(r.Enum.PreferredInput.KeyboardAndMouse)
			events.move({ UserInputType = kind.MouseMovement, Delta = r.Vector3.zero })
			frame(true)
			local before = events.aim
			events.move(move)
			frame(false)
			assert(events.aim == before, "camera jumped on lock")
			frame(false)
			assert(
				math.abs(events.aim - before + 30 * config.FirstPerson.mouseRadiansPerPixel) < 1e-6
			)
			local reads = events.clockReads
			for _ = 1, 1000 do
				events.move(move)
			end
			assert(events.clockReads == reads, "steady mouse movement still checking touch time")

			local layout = shared("TouchInput").layout(camera.ViewportSize)
			controls.setLayout(layout)
			finger.Position = layout.drive
			events.begin(finger, false)
			events.now += 1
			events.move(move)
			frame(true)
			assert(controls.drive, "mouse stole the active stick")
			events.finish(finger)
			events.move(move)
			frame(true)
			events.now += 1
			events.begin(click, false)
			events.finish(click)
			frame(false)
			controls.setTouchMode("on")
			events.move(move)
			frame(true)
			controls.setTouchMode("auto")
			camera.ViewportSize = r.Vector2.new(844, 390)
			events.move(move)
			frame(true)
			controls.setTouchMode("off")
			events.begin(finger, true)
			frame(false)
			input.KeyboardEnabled = false
			frame(true)
		end
	)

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
