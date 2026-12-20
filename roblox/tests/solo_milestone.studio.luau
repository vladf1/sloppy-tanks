-- Client probe on the opening hangar. Drive an isolated copy of the real
-- coach with a local match clock, without starting a ten-minute run.
local player = game.Players.LocalPlayer
local scripts = player.PlayerScripts.SloppyTanks
local module = scripts.HudCoach:Clone()
module.Parent = scripts
local coach = require(module)
local shared = game.ReplicatedStorage.Shared
local daily = require(shared.DailyGoals)
local timeField, koField = require(shared.Career).soloFields("Harbor", "Hard")
local original = player:GetAttributes()
local match = Instance.new("Folder")
local tank = Instance.new("Model")
local view = Instance.new("Frame")
view.BackgroundTransparency = 1
view.Parent = player.PlayerGui.SloppyTanksHud
local ok, reason = pcall(function()
	coach.init(view)
	local phone = false
	local function layout(w, h)
		phone = math.min(w, h) < 600
		view.Size = UDim2.fromOffset(w, h)
		coach.layout(Vector2.new(w, h), phone)
	end
	local function expect(now, text, cockpit)
		-- Attribute signals may be deferred until the next frame.
		task.wait()
		coach.update(now, tank, false, phone, phone, cockpit == true)
		task.wait()
		local shown = view.CompactMission.Visible and view.CompactMission or view.Mission
		assert(
			shown.Visible and shown.AbsoluteSize.X <= view.AbsoluteSize.X,
			"hidden or oversized coach"
		)
		local words = {}
		local function check(label)
			assert(label.TextFits, "clipped " .. label.Text)
			table.insert(words, label.Text)
		end
		if shown:IsA("TextLabel") then
			check(shown)
		else
			for _, label in shown:GetChildren() do
				if label:IsA("TextLabel") then
					check(label)
				end
			end
		end
		local visible = table.concat(words, " ")
		assert(visible:find(text, 1, true), `expected {text}, saw {visible}`)
	end

	local day = daily.day(workspace:GetServerTimeNow())
	tank:SetAttribute("Team", 1)
	tank:SetAttribute("Streak", 5)
	player:SetAttribute("CareerPoints", 0)
	player:SetAttribute("CareerStatus", "Loading")
	player:SetAttribute(timeField, 85)
	player:SetAttribute(koField, 105)
	player:SetAttribute("SoloTime", 85)
	match:SetAttribute("TimeLeft", 515)
	layout(1440, 900)
	coach.startSolo(match, "Harbor", "Hard")
	expect(1, "HALFWAY")
	player:SetAttribute("CareerStatus", "Studio")
	expect(2, "BEAT 1:25")
	coach.update(3, nil, false, false, false, false)
	assert(not view.Mission.Visible and not view.CompactMission.Visible, "coach visible on pause")
	expect(100, "Survive 0:01 more")
	match:SetAttribute("TimeLeft", 514)
	expect(101, "BEST TIME!")
	layout(320, 568)
	match:SetAttribute("TimeLeft", 510)
	expect(105, "AURORA TRAIL")
	coach.pickup("Shield", 106)
	coach.daily(day, 2, 1)
	expect(107, "Absorbs")
	expect(111, "DAILY")
	expect(115, "AURORA TRAIL")
	player:SetAttribute("SoloTime", 600)
	expect(116, "HALFWAY")
	player:SetAttribute(timeField, 600)
	expect(117, "106 KOs to beat your best")
	layout(320, 320)
	match:SetAttribute("Kills", 105)
	expect(118, "105/106")
	match:SetAttribute("Kills", 106)
	expect(119, "Past best")
	layout(568, 320)
	expect(120, "KO BEST!")
	coach.roundOver()
	match:SetAttribute("TimeLeft", 600)
	player:SetAttribute("SoloTime", 0)
	player:SetAttribute(timeField, nil)
	player:SetAttribute(koField, nil)
	coach.startSolo(match, "Harbor", "Hard")
	local pad = game:GetService("UserInputService").PreferredInput == Enum.PreferredInput.Gamepad
	layout(1440, 900)
	expect(121, "SURVIVE 1:00")
	expect(121, if pad then "Left stick or R2 to qualify" else "WASD or click to qualify")
	layout(320, 568)
	expect(121, if pad then "Left stick or R2 to qualify" else "Drive or fire to qualify")
	layout(320, 320)
	expect(122, "Drive/fire · Survive 1:00")
	coach.input(false, false, true)
	expect(122, "SURVIVE 1:00 · Left stick")
	coach.input(true, false, true)
	expect(122, if pad then "SURVIVE 1:00 · R2" else "SURVIVE 1:00 · Tap FIRE")
	expect(122, if pad then "SURVIVE 1:00 · R2" else "SURVIVE 1:00 · Drag FIRE", true)
	layout(320, 568)
	expect(122, if pad then "Right stick · R2 to fire" else "Drag FIRE to turn and shoot", true)
	coach.input(true, true, true)
	match:SetAttribute("TimeLeft", 599)
	expect(123, "SURVIVE 0:59")
	expect(123, "One life · Dodge shots")
	coach.roundOver()
	match:SetAttribute("TimeLeft", 500)
	expect(123, "KO STREAK")
end)
coach.roundOver()
for _, field in { timeField, koField, "SoloTime", "CareerPoints", "CareerStatus" } do
	player:SetAttribute(field, original[field])
end
view:Destroy()
tank:Destroy()
match:Destroy()
module:Destroy()
assert(ok, tostring(reason))
return "Solo milestones, pause, daily and pickup priorities, profile, mobile, replay and cleanup passed"
