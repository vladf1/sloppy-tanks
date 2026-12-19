--!strict
-- Deliver touch events to the real client between two input samples. Lune
-- supplies the projection math, while the scene has no assisted target.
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
	local input = { InputBegan = signal(), InputChanged = signal(), InputEnded = signal() }
	local services = {
		UserInputService = input,
		ContextActionService = { BindActionAtPriority = function() end },
		GuiService = {
			GetGuiInset = function()
				return inset
			end,
		},
		ReplicatedStorage = {
			WaitForChild = function()
				return {
					Config = shared("Config"),
					TouchInput = shared("TouchInput"),
					TouchAim = shared("TouchAim"),
					PlayerInput = shared("PlayerInput"),
				}
			end,
		},
	}
	local seat = { enabled = false }
	local guide = {
		clear = function() end,
		update = function(_, _, _, _, pointer)
			return pointer, nil
		end,
	}
	local controls = luau.load(fs.readFile(root .. "/src/client/Controls.luau"), {
		environment = {
			Vector2 = r.Vector2,
			Vector3 = r.Vector3,
			Enum = enum,
			script = { Parent = { FirstPerson = seat, AimGuide = guide } },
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
		assert(tap.manualFire and math.abs(tap.aim - math.pi / 2) < 0.001)
		assert(not read().firing)
		finish(begin(target, true))
		assert(not read().firing)
		finish(begin(target), true)
		assert(not read().firing)
		finish(begin(target))
		controls.release()
		assert(not read().firing)
		local hold = begin(target)
		assert(read().firing and read().firing)
		finish(hold)
		assert(not read().firing)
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
end
