--!strict
-- Deliver touch and controller events to the real client between two input samples.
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
				return {
					Disconnect = function()
						self.fire = nil
					end,
				}
			end,
		}
	end
	local function noop() end
	local preferredChanged = signal()
	local input = {
		PreferredInput = enum.PreferredInput.Gamepad,
		GetPropertyChangedSignal = function(_, name)
			assert(name == "PreferredInput", "unexpected property subscription")
			return preferredChanged
		end,
		GetMouseLocation = function()
			return layout.size / 2 + v(110, 0)
		end,
		GamepadDisconnected = signal(),
		InputBegan = signal(),
		InputChanged = signal(),
		InputEnded = signal(),
		WindowFocused = signal(),
		WindowFocusReleased = signal(),
	}
	local modules: { [string]: any } = {
		Config = shared("Config"),
		Relief = shared("Relief"),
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
	local now = 0
	local guide = {
		clear = noop,
		project = function(camera, _, at)
			return modules.TouchAim.project(camera.CFrame, camera.ViewportSize, at)
		end,
		update = function(_, _, _, _, pointer, manual)
			if assisted then
				return pointer or manual or 0, { hot = true }
			end
			return pointer or manual, nil
		end,
	}
	local function loadClient(name: string, parent: any, world: any?): any
		return luau.load(fs.readFile(root .. "/src/client/" .. name .. ".luau"), {
			environment = {
				os = {
					clock = function()
						return now
					end,
				},
				UDim2 = r.UDim2,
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
	local function coachFixture()
		services.Players = {
			LocalPlayer = {
				CareerStatus = "Studio",
				GetAttribute = rawget,
				GetAttributeChangedSignal = signal,
			},
		}
		for _, name in { "AceHunt", "Arcade", "Career", "SoloMilestone" } do
			modules[name] = shared(name)
		end
		local function widget()
			return {}
		end
		local instruction
		local prompt = {}
		local coach = loadClient("HudCoach", {
			HudArt = { icon = noop },
			HudKit = {
				hex = noop,
				label = function()
					return prompt
				end,
				setTextSize = noop,
				rect = widget,
				stroke = widget,
				create = widget,
				corner = widget,
				hgradient = widget,
			},
			RoundUI = {
				rays = noop,
				text = function()
					instruction = {}
					return instruction
				end,
			},
		})
		coach.init({})
		return coach, instruction, prompt
	end
	test("Solo shows the right controls without waiting for the next clock tick", function()
		local coach, instruction, prompt = coachFixture()
		local tank = { GetAttribute = rawget }
		coach.startSolo(
			{ GetAttribute = rawget, GetAttributeChangedSignal = signal },
			"Village",
			"Hard"
		)
		local function hint(device, touch, expected)
			input.PreferredInput = device
			coach.update(1, tank, false, touch, touch, true)
			assert(instruction.Text == expected, `Solo {device} hint: {instruction.Text}`)
		end
		hint(enum.PreferredInput.KeyboardAndMouse, false, "WASD or click to qualify")
		hint(enum.PreferredInput.Gamepad, true, "Left stick or R2 to qualify")
		hint(enum.PreferredInput.Touch, true, "Drive or fire to qualify")
		coach.layout(v(320, 320), true)
		hint(enum.PreferredInput.Touch, true, "Drive or fire to qualify")
		assert(prompt.Visible and prompt.Text == "Drive/fire · Survive 1:00", "compact Solo hint")
		coach.roundOver()
	end)
	local function soloFixture(points: number)
		local coach, instruction, prompt = coachFixture()
		services.Players.LocalPlayer.CareerPoints = points
		services.Players.LocalPlayer.SoloTime = 0
		local clockChanged = signal()
		local match = {
			TimeLeft = shared("Config").Solo.time,
			GetAttribute = rawget,
			GetAttributeChangedSignal = function(_, field)
				return if field == "TimeLeft" then clockChanged else signal()
			end,
		}
		coach.startSolo(match, "Village", "Hard")
		local function advance(seconds: number)
			match.TimeLeft -= seconds
			clockChanged.fire()
		end
		return coach, instruction, prompt, match, advance
	end
	test("Solo keeps its clock and teaches only the missing control after activity", function()
		local coach, instruction, prompt, match, advance = soloFixture(0)
		local tank = { Team = 1, GetAttribute = rawget }
		local function show(device, cockpit)
			input.PreferredInput = device
			local touch = device ~= enum.PreferredInput.KeyboardAndMouse
			coach.update(1, tank, false, touch, touch, cockpit)
			return instruction.Text
		end
		local touch, pad = enum.PreferredInput.Touch, enum.PreferredInput.Gamepad
		local keyboard = enum.PreferredInput.KeyboardAndMouse
		coach.layout(v(320, 320), true)
		coach.input(false, false, false)
		assert(show(touch, false) == "Drive or fire to qualify")
		coach.input(false, false, true)
		assert(show(touch, false):find("left stick"), "assisted shot still asks to qualify")
		assert(prompt.Text:find("1:00"))
		coach.input(true, false, true)
		assert(show(touch, false) == "Tap fire or tap an enemy", "assist taught manual fire")
		assert(prompt.Text:find("Tap FIRE"))
		assert(show(touch, true) == "Drag FIRE to turn and shoot")
		assert(prompt.Text:find("Drag FIRE"))
		assert(show(pad, true):find("R2") and prompt.Text:find("R2"))
		assert(show(keyboard, false):find("mouse"))
		advance(1)
		assert(show(touch, false):find("Tap fire") and prompt.Text:find("0:59"))
		coach.input(false, true, true)
		assert(show(touch, false) == "One life · Dodge shots")
		assert(prompt.Text == "SURVIVE 0:59")
		coach.roundOver()
		coach.startSolo(match, "Village", "Hard")
		assert(show(touch, false) == "Drive or fire to qualify", "replay inherited input")
		coach.input(true, false)
		assert(show(touch, false) == "One life · Dodge shots", "repeated learned controls")
		advance(59)
		show(touch, false)
		assert(prompt.Text == "Aurora in 2:00", "hints outlasted the first minute")
		coach.roundOver()
	end)
	test(
		"Solo fire before movement briefly teaches driving and skips experienced players",
		function()
			local keyboard = enum.PreferredInput.KeyboardAndMouse
			for _, points in { 0, 100 } do
				local coach, instruction, _, _, advance = soloFixture(points)
				local function show()
					input.PreferredInput = keyboard
					coach.update(1, { GetAttribute = rawget, Team = 1 }, false, false, false, true)
					return instruction.Text
				end
				coach.input(false, true, true)
				assert(
					show()
						== if points == 0
							then "Hold W to move forward"
							else "One life · Dodge shots"
				)
				advance(10)
				assert(show() == "One life · Dodge shots", "extended control lesson")
				coach.roundOver()
			end
		end
	)
	test(
		"the first battle teaches the preferred controller even with touch controls visible",
		function()
			local coach, instruction = coachFixture()
			local tank = { Team = 1, GetAttribute = rawget }
			local function hint(t, device, touch)
				input.PreferredInput = device
				coach.update(t, tank, true, true, touch, false)
				return instruction.Text
			end
			local pad = enum.PreferredInput.Gamepad
			assert(hint(1, pad, true) == "Push the left stick")
			coach.input(true, false)
			assert(hint(2, pad, true):find("R2"))
			assert(hint(3, enum.PreferredInput.Touch, true):find("Tap fire"))
			assert(hint(4, enum.PreferredInput.KeyboardAndMouse, false):find("mouse"))
			assert(hint(10, pad, true) == "Hold R2 to keep firing")
			coach.input(true, true)
			assert(hint(11, pad, true) == "Aim at tanks under arrows")
		end
	)
	test("respawn keeps the first KO but drops the old hull's pickup tip", function()
		local coach, _, prompt = coachFixture()
		coach.layout(v(390, 320), true)
		local function update(t, model)
			coach.update(t, model, true, true, true, false)
			return if prompt.Visible then prompt.Text else ""
		end
		local tank = { Team = 1, GetAttribute = rawget }
		coach.firstKO(12)
		coach.pickup("Speed", 12.1)
		assert(update(12.1, tank):find("FIRST KO"), "pickup hid the award")
		coach.clearPickup()
		update(12.2, nil)
		local fresh = { Team = 1, GetAttribute = rawget }
		assert(update(15.2, fresh):find("FIRST KO"), "lost the award during respawn")
		assert(not update(18.6, fresh):find("speed"), "advertised a lost boost")
		coach.pickup("Speed", 19)
		assert(update(19, fresh):find("speed"), "the hidden tip counted as seen")
		update(19.1, nil)
		assert(update(19.2, fresh):find("speed"), "a menu cancelled a live boost")
		coach.clearPickup()
		update(19.3, nil)
		coach.pickup("Speed", 22.3)
		assert(not update(22.3, table.clone(tank)):find("speed"), "repeated a seen tip on respawn")
	end)
	test("gamepad focus follows visible menus and releases the stick to the tank", function()
		local pad = loadClient("HudGamepad", {})
		local gui = r.Instance.new("ScreenGui")
		local function make(parent, name, class)
			local item = r.Instance.new(class or "Frame")
			item.Name = name
			item.Parent = parent
			return item
		end
		local layer = make(gui, "Layer")
		local garage = make(gui, "Garage")
		local rounds = make(gui, "Intermission")
		local settings = make(layer, "Settings")
		local sheet = make(layer, "BattleSheet")
		local report = make(layer, "Report")
		local respawn = make(layer, "Respawn")
		for _, frame in { garage, settings, report, sheet, respawn } do
			frame.Visible = false
		end
		local service = services.GuiService
		local function focus()
			pad.focus(gui, "Heavy", "Village", false)
			return service.SelectedObject
		end
		local page = make(rounds, "QuickPlay")
		local play = make(page, "PLAY", "TextButton")
		for _, device in { enum.PreferredInput.KeyboardAndMouse, enum.PreferredInput.Touch } do
			input.PreferredInput = device
			assert(focus() == nil, "auto-selected without a controller")
		end
		input.PreferredInput = enum.PreferredInput.Gamepad
		assert(focus() == play, "opening controller selection")
		service.SelectedObject = nil
		page:Destroy()
		local ballot = make(rounds, "RoundVote")
		local map = make(ballot, "Village", "TextButton")
		assert(focus() == map, "second player opened the ballot")
		local view = make(ballot, "Classic", "TextButton")
		service.SelectedObject = view
		assert(focus() == view, "vote update moved the selection")
		rounds.Visible = false
		assert(focus() == nil, "left the HUD selected in battle")
		local resume = make(sheet, "BackToBattle", "TextButton")
		sheet.Visible = true
		assert(focus() == resume and sheet.SelectionGroup, "battle menu")
		sheet.Visible = false
		local choice = make(make(respawn, "Heavy"), "TextButton", "TextButton")
		respawn.Visible = true
		assert(focus() == choice, "respawn missed the queued tank")
		input.PreferredInput = enum.PreferredInput.KeyboardAndMouse
		assert(focus() == nil, "selection survived switching to mouse")
		service.SelectedObject = r.Instance.new("TextButton")
		assert(focus() ~= nil, "cleared another GUI's focus")
		service.SelectedObject = nil
		input.PreferredInput = enum.PreferredInput.Gamepad
		gui:Destroy()
	end)
	local camera = {
		ViewportSize = layout.size,
		CFrame = r.CFrame.lookAt(v3(0, 100, 75), v3(0, shared("Config").Camera.aimPlaneHeight, 0)),
	}
	local function read(protected: boolean?)
		return controls.read({
			PrimaryPart = { Position = v3(0, 0, 0) },
			GetAttribute = rawget,
			Protected = protected,
		}, camera, 0)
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
	local function pad(key: any, position: any?)
		return { UserInputType = enum.UserInputType.Gamepad1, KeyCode = key, Position = position }
	end
	test("a controller keeps the spawn bearing until aimed, including after a respawn", function()
		local trigger = pad(enum.KeyCode.ButtonR2)
		input.InputBegan.fire(trigger, false)
		local shot = read()
		assert(shot.firing and shot.aim == nil, "invisible cursor steered the first shot")
		input.InputChanged.fire(pad(enum.KeyCode.Thumbstick2, v(0, 1)))
		assert(math.abs(read().aim - math.pi) < 0.001, "stick did not take over aiming")
		controls.release()
		local spawn = read()
		assert(not spawn.firing and spawn.aim == nil, "respawn inherited trigger or aim")
		input.PreferredInput = enum.PreferredInput.KeyboardAndMouse
		preferredChanged.fire()
		assert(math.abs(read().aim - math.pi / 2) < 0.001, "mouse aim did not return")
		input.PreferredInput = enum.PreferredInput.Gamepad
		preferredChanged.fire()
		assert(read().aim == nil, "switching to the pad kept following the mouse")
	end)
	test("disconnect releases both sticks and R2 without releasing other controls", function()
		seat.enabled = true
		input.InputChanged.fire(pad(enum.KeyCode.Thumbstick1, v(0, 1)))
		input.InputChanged.fire(pad(enum.KeyCode.Thumbstick2, v(1, 0)))
		input.InputBegan.fire(pad(enum.KeyCode.ButtonR2), false)
		local held = read()
		local _, turn = controls.takeLook()
		assert(held.move.Y == -1 and turn == 1 and held.firing, "expected drive, turn and fire")
		local key = { UserInputType = enum.UserInputType.Keyboard, KeyCode = enum.KeyCode.A }
		input.InputBegan.fire(key, false)
		input.GamepadDisconnected.fire(enum.UserInputType.Gamepad1)
		local released = read()
		local _, still = controls.takeLook()
		assert(released.move == v(-1, 0), "only the keyboard should keep driving")
		assert(still == 0 and not released.firing, "kept turning or firing after disconnect")
		assert(released.aim == nil, "kept aiming after disconnect")
		controls.release()
		seat.enabled = false
		input.PreferredInput = enum.PreferredInput.Touch
		preferredChanged.fire()
	end)
	test("an arena tap between heartbeats keeps its bearing for exactly one reading", function()
		seat.enabled = false
		controls.setLayout(layout)
		local target = layout.size / 2 + v(90, 0)
		finish(begin(target))
		local tap = read()
		assert(tap.aimPressed and tap.manualFire and math.abs(tap.aim - math.pi / 2) < 0.001)
		assert(not read().firing)
		finish(begin(target, true))
		assert(not read().firing)
		finish(begin(target), true)
		local cancelled = read()
		assert(not cancelled.firing and not cancelled.aimPressed)
		finish(begin(target))
		controls.release()
		assert(not read().firing)
		local hold = begin(target)
		local first, second = read(), read()
		assert(first.firing and first.aimPressed and second.firing and not second.aimPressed)
		finish(hold)
		assert(not read().firing)
		-- On hybrid devices, stick movement after a tap can arrive before that same sample.
		finish(begin(target))
		input.InputChanged.fire({ KeyCode = enum.KeyCode.Thumbstick2, Position = v(-1, 0) })
		assert(math.abs(read().aim - math.pi / 2) < 0.001)
		assert(math.abs(read().aim + math.pi / 2) < 0.001, "did not return aim to gamepad")
		controls.release()
	end)
	test("spawn protection only holds back automatic Classic shots", function()
		seat.enabled = false
		assisted = true
		controls.setLayout(layout)
		finish(begin(layout.fire))
		controls.release()
		local idle = read(true)
		assert(idle.aim == 0 and not idle.firing, "assist fired on a protected spawn")
		finish(begin(layout.size / 2))
		local tap = read(true)
		assert(tap.firing and tap.manualFire and tap.aimPressed, "blocked a field tap")
		assert(not read(true).firing, "kept firing after the tap")
		finish(begin(layout.fire))
		local shot = read(true)
		assert(shot.firing and shot.manualFire, "blocked FIRE")
		controls.release()
		local drag = begin(layout.fire)
		drag.Position = layout.fire + v(50, 0) - inset
		input.InputChanged.fire(drag)
		assert(not read(true).firing, "fired before release")
		finish(drag)
		local aimed = read(true)
		assert(aimed.firing and aimed.manualFire and aimed.aimPressed, "blocked an aimed shot")
		controls.release()
		local resumed = read(false)
		assert(resumed.firing and not resumed.manualFire, "assist did not resume")
		assisted = false
		controls.release()
	end)
	test("CANCEL suppresses only assisted fire until the thumb moves out or lifts", function()
		seat.enabled = false
		assisted = true
		controls.setLayout(layout)
		local fire = begin(layout.fire)
		local function move(x: number)
			fire.Position = layout.fire + v(x, 0) - inset
			input.InputChanged.fire(fire)
			return read().firing
		end
		local aiming, cancelled = move(50), move(0)
		now += 1
		local waiting = read()
		local field = begin(layout.size / 2)
		local tapped = read()
		finish(field)
		local after = read()
		local resumed, returned = move(-50), move(0)
		finish(fire)
		local released = read()
		assisted = false
		controls.release()
		assert(aiming and resumed, "the hot line should fire while aiming")
		assert(not cancelled and not returned, "CANCEL fired at a tracked enemy")
		assert(not waiting.firing, "holding CANCEL fired after reloading")
		assert(tapped.firing and not after.firing, "CANCEL should allow the field shot alone")
		assert(released.firing and not released.manualFire, "only assist should resume")
	end)
	test("the FIRE rim taps and holds without aiming, then drags from the thumb", function()
		seat.enabled = false
		local touch = shared("TouchInput")
		for _, screen in { layout.size, v(390, 844), v(1180, 820) } do
			local area = touch.layout(screen)
			controls.setLayout(area)
			local rim = area.fire + v(50, 0)
			finish(begin(rim))
			local tap = read()
			assert(tap.manualFire and tap.aim == nil, "a stationary rim tap aimed sideways")
			controls.release()
			local fire = begin(rim)
			now += 0.25
			local hold = read()
			assert(hold.manualFire and hold.aim == nil, "a stationary rim hold must track and fire")
			finish(fire)
			assert(not read().manualFire, "releasing a held rim fired again")

			fire = begin(rim)
			fire.Position -= v(0, 50)
			input.InputChanged.fire(fire)
			assert(touch.knob(controls.fire, true) == v(0, -50), "a vertical drag drifted sideways")
			local drag = read()
			assert(
				not drag.manualFire and math.abs(math.abs(drag.aim) - math.pi) < 0.001,
				"expected aim straight up"
			)
			fire.Position += v(0, 50)
			input.InputChanged.fire(fire)
			finish(fire)
			assert(not read().manualFire, "returning to the rim cancels the drag")
		end
		controls.release()
	end)
	test("the FIRE label taps and holds without aiming down, then drags from the thumb", function()
		seat.enabled = false
		local touch = shared("TouchInput")
		for _, screen in { layout.size, v(390, 844), v(1180, 820) } do
			local area = touch.layout(screen)
			controls.setLayout(area)
			local label = area.fire + area.labelOffset
			finish(begin(label))
			local tap = read()
			assert(tap.manualFire and tap.aim == nil and not tap.aimPressed)
			controls.release()
			local fire = begin(label + v(30, 8))
			assert(not read().manualFire)
			now += 0.25
			local hold = read()
			assert(hold.manualFire and hold.aim == nil)
			finish(fire)
			assert(not read().manualFire)

			fire = begin(label)
			fire.Position += v(50, 0)
			input.InputChanged.fire(fire)
			local drag = read()
			assert(not drag.manualFire and math.abs(drag.aim - math.pi / 2) < 0.001)
			fire.Position -= v(50, 0)
			input.InputChanged.fire(fire)
			finish(fire)
			assert(not read().manualFire, "returning to the label cancels the drag")
		end
		controls.release()
	end)
	test("a FIRE release survives another press between heartbeats while driving", function()
		seat.enabled = false
		controls.setLayout(layout)
		local drive = begin(layout.drive + v(0, -70))
		local fire = begin(layout.fire)
		fire.Position += v(70, 0)
		input.InputChanged.fire(fire)
		finish(fire)
		local nextFire = begin(layout.fire)
		local shot = read()
		assert(shot.move.Y < 0 and shot.aimPressed and shot.manualFire)
		assert(math.abs(shot.aim - math.pi / 2) < 0.001)
		assert(not read().firing, "the next press must take over")
		finish(nextFire)
		finish(begin(layout.fire), true)
		assert(read().manualFire, "cancelling another finger erased a tap")
		finish(drive)
		controls.release()
		finish(begin(layout.fire))
		controls.setLayout(modules.TouchInput.layout(v(390, 844)))
		assert(not read().firing, "a release survived rotation")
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
		finish(begin(layout.fire))
		local nextFire = begin(layout.fire)
		assert(read().manualFire)
		finish(nextFire)
		assert(not read().manualFire, "lifting a sampled Cockpit press must stop firing")
		controls.release()
	end)
	test("a Cockpit field swipe turns and fires until lifted", function()
		seat.enabled = true
		controls.setLayout(layout)
		local finger = begin(layout.size / 2)
		finger.Position += v(45, -10)
		input.InputChanged.fire(finger)
		local swipe = read()
		assert(swipe.manualFire and not swipe.aimPressed)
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
				return if name == "OwnerUserId" then 1 elseif name == "InputBase" then 1000 else nil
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
			Sounds = { update = noop },
			SceneryClones = stub,
			WorldHud = stub,
			OpeningAssets = { init = noop, spawned = noop },
			HouseSkinHandoff = { init = noop },
			HouseSkinMotion = { init = noop },
			HouseWarmup = { init = noop },
		}, {
			FindFirstChild = function()
				return folder
			end,
		})
		heartbeat.fire(1 / 60)
		assert(#sent == 1 and sent[1].firing and sent[1].aim == 0)
		assert(sent[1].sequence == 1001, "first control must start in this life")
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
		local fire = begin(layout.fire)
		fire.Position += v(-60, 0)
		input.InputChanged.fire(fire)
		finish(fire)
		heartbeat.fire(1 / 60)
		assert(#sent == 4 and sent[4].remote == "Trigger" and sent[4].firing)
		assert(math.abs(sent[4].aim + math.pi / 2) < 0.001, "FIRE release lost to assist")
		heartbeat.fire(1 / 60)
		assert(#sent == 4, "repeated the release")
		assisted = false
		now += 0.1
		local buffered = read()
		assert(
			buffered.firing
				and not buffered.aimPressed
				and math.abs(buffered.aim + math.pi / 2) < 0.001
		)
		now += 0.11
		heartbeat.fire(1 / 60)
		assert(#sent == 5 and sent[5].remote == "Trigger" and not sent[5].firing)
		controls.command({ kind = "mine" })
		assert(sent[6].remote == "Command" and sent[6].aim.model == tank)
		local previous = tank
		previous.Parent = nil
		tank = {
			Parent = {},
			PrimaryPart = previous.PrimaryPart,
			GetAttribute = function(_, name)
				return if name == "OwnerUserId" then 1 elseif name == "InputBase" then 2000 else nil
			end,
		}
		finish(begin(layout.fire))
		heartbeat.fire(1 / 20)
		assert(sent[7].sequence == 2001 and not sent[7].firing and not sent[7].afterTrigger)
		controls.command({ kind = "cycle", direction = 1 })
		assert(sent[8].remote == "Command" and sent[8].aim.model == tank)

		-- input.rs an_arena_tap_between_frames_fires_once_where_the_finger_aimed.
		-- Finish a short aim correction between samples, while steering with the other thumb.
		local drive = begin(layout.drive + v(0, -70))
		local start = layout.size / 2 + v(90, -16) - inset
		local swipe =
			{ UserInputType = enum.UserInputType.Touch, Position = v3(start.X, start.Y, 0) }
		input.InputBegan.fire(swipe, false)
		swipe.Position += v3(0, 16, 0)
		input.InputChanged.fire(swipe)
		finish(swipe)
		-- A second field touch can be cancelled before this same heartbeat.
		finish(begin(layout.size / 2 - v(90, 0)), true)
		heartbeat.fire(1 / 60)
		assert(
			#sent == 9 and sent[9].remote == "Trigger" and sent[9].firing,
			"cancelling a later touch erased a completed field shot"
		)
		assert(
			math.abs(sent[9].aim - math.pi / 2) < 0.001,
			`wrong bearing after swipe: {sent[9].aim}`
		)
		heartbeat.fire(1 / 60)
		assert(#sent == 10 and not sent[10].firing, "repeated the field shot")
		finish(begin(layout.size / 2 - v(90, 0)))
		local held = begin(layout.size / 2 + v(90, 0))
		heartbeat.fire(1 / 60)
		assert(#sent == 11 and math.abs(sent[11].aim - math.pi / 2) < 0.001)
		finish(held, true)
		heartbeat.fire(1 / 60)
		assert(#sent == 12 and not sent[12].firing, "cancel revived an already sampled tap")
		finish(drive)
		controls.release()
	end)
end
