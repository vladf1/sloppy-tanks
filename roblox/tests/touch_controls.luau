--!strict
-- Deliver touch events to the real client between two input samples.
-- Lune supplies the projection math. A scripted target simulates aim assist.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test: (string, () -> ()) -> (), shared: (string) -> any, root: string)
	local v = r.Vector2.new
	local v3 = r.Vector3.new
	local enum = r.Enum
	local layout = shared("TouchInput").layout(v(844, 390))
	local inset = v(0, 54)
	local function signal(): any
		return {
			Connect = function(self: any, handler: any)
				self.fire = handler
			end,
		}
	end
	local function noop() end
	local input = {
		InputBegan = signal(),
		InputChanged = signal(),
		InputEnded = signal(),
		WindowFocused = signal(),
		WindowFocusReleased = signal(),
	}
	local modules: { [string]: any } = {
		Config = shared("Config"),
		Driving = shared("Driving"),
		TouchInput = shared("TouchInput"),
		TouchAim = shared("TouchAim"),
		PlayerInput = shared("PlayerInput"),
	}
	local services: { [string]: any } = {
		UserInputService = input,
		ContextActionService = { BindActionAtPriority = noop },
		GuiService = {
			GetGuiInset = function()
				return inset
			end,
		},
		ReplicatedStorage = {
			WaitForChild = function()
				return modules
			end,
			FindFirstChild = noop,
		},
	}
	local seat = {
		enabled = false,
		steer = function(move)
			return move
		end,
	}
	local assisted = false
	local guide = {
		clear = noop,
		update = function(_, _, _, _, pointer)
			if assisted then
				return pointer or 0, { hot = true }
			end
			return pointer, nil
		end,
	}
	local function loadClient(name: string, parent: any, world: any?): any
		return luau.load(fs.readFile(root .. "/src/client/" .. name .. ".luau"), {
			environment = {
				Vector2 = r.Vector2,
				Vector3 = r.Vector3,
				Enum = enum,
				script = { Parent = parent },
				workspace = world,
				game = {
					GetService = function(_, key)
						return services[key]
					end,
				},
				require = function(mod)
					return mod
				end,
			},
		})()
	end
	local controls = loadClient("Controls", { FirstPerson = seat, AimGuide = guide })
	local camera = {
		ViewportSize = layout.size,
		CFrame = r.CFrame.lookAt(v3(0, 100, 75), v3(0, shared("Config").Camera.aimPlaneHeight, 0)),
	}
	local function read()
		return controls.read({ PrimaryPart = { Position = v3(0, 0, 0) } }, camera, 0)
	end
	local function begin(at: any, processed: boolean?): any
		local finger = {
			UserInputType = enum.UserInputType.Touch,
			Position = at - inset,
		}
		input.InputBegan.fire(finger, processed)
		return finger
	end
	local function finish(finger: any, cancel: boolean?)
		finger.UserInputState = if cancel
			then enum.UserInputState.Cancel
			else enum.UserInputState.End
		input.InputEnded.fire(finger)
	end
	test("an arena tap between heartbeats keeps its bearing for exactly one reading", function()
		seat.enabled = false
		controls.setLayout(layout)
		local target = layout.size / 2 + v(90, 0)
		finish(begin(target))
		local tap = read()
		assert(tap.arenaPressed and tap.manualFire and math.abs(tap.aim - math.pi / 2) < 0.001)
		assert(not read().firing)
		finish(begin(target, true))
		assert(not read().firing)
		finish(begin(target), true)
		local cancelled = read()
		assert(not cancelled.firing and not cancelled.arenaPressed)
		finish(begin(target))
		controls.release()
		assert(not read().firing)
		local hold = begin(target)
		local first, second = read(), read()
		assert(first.firing and first.arenaPressed and second.firing and not second.arenaPressed)
		finish(hold)
		assert(not read().firing)
		-- On hybrid devices, stick movement after a tap can arrive before that same sample.
		finish(begin(target))
		input.InputChanged.fire({ KeyCode = enum.KeyCode.Thumbstick2, Position = v(-1, 0) })
		assert(math.abs(read().aim - math.pi / 2) < 0.001)
		assert(math.abs(read().aim + math.pi / 2) < 0.001, "did not return aim to gamepad")
		controls.release()
	end)
	test("a Cockpit fire drag turns while driving and stops shooting on release", function()
		seat.enabled = true
		controls.setLayout(layout)
		local drive = begin(layout.drive + v(0, -70))
		local fire = begin(layout.fire + v(-50, 0))
		local _, still = controls.takeLook()
		assert(read().manualFire and still == 0, "off-centre tap turns the camera")
		fire.Position += v(70, 0)
		input.InputChanged.fire(fire)
		local _, right = controls.takeLook()
		assert(right == 1 and read().move.Y < 0, "drive and aim together")
		finish(fire)
		assert(not read().firing, "a sampled trigger must stop when lifted")
		finish(drive)
		finish(begin(layout.fire))
		assert(read().manualFire, "missed a tap between heartbeats")
		controls.release()
	end)
	test("a Cockpit field swipe turns and fires until lifted", function()
		seat.enabled = true
		controls.setLayout(layout)
		local finger = begin(layout.size / 2)
		finger.Position += v(45, -10)
		input.InputChanged.fire(finger)
		local swipe = read()
		assert(swipe.manualFire and not swipe.arenaPressed)
		assert(swipe.aim == nil and controls.takeLook() == 45)
		assert(controls.takeLook() == 0 and read().firing)
		finish(finger)
		assert(not read().firing)
	end)
	test("a Classic field tap sends its bearing immediately while assist fires", function()
		-- Exercise the client's actual 20 Hz send decision with a single local tank.
		local heartbeat = signal()
		local sent = {}
		modules.Net = {
			remote = function(name)
				return {
					OnClientEvent = signal(),
					FireServer = function(_, aim, firing, sequence, _, afterTrigger)
						table.insert(sent, {
							remote = name,
							aim = aim,
							firing = firing,
							sequence = sequence,
							afterTrigger = afterTrigger,
						})
					end,
				}
			end,
		}
		services.RunService = { Heartbeat = heartbeat, RenderStepped = signal() }
		services.StarterGui = { SetCoreGuiEnabled = noop }
		services.Players = { LocalPlayer = { UserId = 1 } }
		local tank = {
			Parent = {},
			PrimaryPart = { Position = v3(0, 0, 0), CFrame = r.CFrame.identity },
			GetAttribute = function(_, name)
				return if name == "OwnerUserId" then 1 else nil
			end,
		}
		local folder = {
			GetChildren = function()
				return { tank }
			end,
		}
		local stub = { init = noop }
		seat.enabled = false
		assisted = true
		controls.setLayout(layout)
		loadClient("Main.client", {
			Controls = controls,
			FirstPerson = seat,
			Camera = {
				init = noop,
				follow = noop,
				camera = function()
					return camera
				end,
			},
			Hud = { init = noop, update = noop, menuOpen = noop },
			HudNerds = { init = noop, recordUpdate = noop },
			TankStyle = stub,
			Effects = stub,
			SceneryClones = stub,
			WorldHud = stub,
			OpeningAssets = stub,
		}, {
			FindFirstChild = function()
				return folder
			end,
		})
		heartbeat.fire(1 / 60)
		assert(#sent == 1 and sent[1].firing and sent[1].aim == 0)
		finish(begin(layout.size / 2 + v(90, 0)))
		heartbeat.fire(1 / 60)
		assert(#sent == 2 and sent[2].firing, "tap lost while assist held the trigger")
		assert(sent[2].remote == "Trigger" and sent[2].sequence > sent[1].sequence)
		assert(math.abs(sent[2].aim - math.pi / 2) < 0.001, "sent the assisted bearing")
		heartbeat.fire(1 / 60)
		assert(#sent == 2, "repeated the tap")
		heartbeat.fire(1 / 20)
		assert(sent[3].afterTrigger == sent[2].sequence)
		assert(#sent == 3 and sent[3].aim == 0, "assist did not resume")
		assert(sent[3].remote == "Input" and sent[3].sequence > sent[2].sequence)
		assisted = false
		heartbeat.fire(1 / 60)
		assert(#sent == 4 and sent[4].remote == "Trigger" and not sent[4].firing)
		controls.release()
	end)
end
