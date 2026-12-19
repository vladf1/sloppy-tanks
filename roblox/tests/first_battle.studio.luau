-- Client, during the first Team Battle of a fresh Studio playtest. Use a
-- separate module instance and simulated clock so this leaves live HUD state alone.
local player = game.Players.LocalPlayer
local gui = player.PlayerGui.SloppyTanksHud
local scripts = player.PlayerScripts.SloppyTanks
local module = scripts.HudCoach:Clone()
module.Parent = scripts
local Coach = require(module)
local frame = Instance.new("Frame")
frame.Size = UDim2.fromOffset(320, 568)
frame.BackgroundTransparency = 1
frame.Parent = gui
local tank = Instance.new("Model")
local ok, message = pcall(function()
	Coach.init(frame)
	Coach.layout(Vector2.new(320, 568), true)
	local function update(t, cockpit)
		Coach.update(t, tank, true, true, true, cockpit == true)
		game:GetService("RunService").RenderStepped:Wait()
		local shown = if frame.FirstKO.Visible then frame.FirstKO else frame.Mission
		assert(shown.Visible and shown.AbsoluteSize.X <= frame.AbsoluteSize.X, "phone card width")
		local labels = {}
		for _, child in shown:GetChildren() do
			if child:IsA("TextLabel") then
				assert(child.TextFits, "truncated: " .. child.Text)
				table.insert(labels, child.Text)
			end
		end
		return table.concat(labels, " ")
	end
	tank:SetAttribute("Team", 1)
	assert(update(1):find("Drag"), "initial touch hint")
	assert(update(9):find("stick right"), "Blue opening direction")
	tank:SetAttribute("Team", 2)
	assert(update(9):find("stick left"), "Red opening direction")
	assert(update(9, true):find("stick up"), "cockpit direction")
	Coach.input(true, false)
	assert(update(10):find("Tap fire"), "next step")
	assert(update(10, true):find("Drag FIRE"), "cockpit teaches turning while firing")
	Coach.input(true, true)
	assert(update(11):find("blue tank"), "aim at the other team")
	assert(update(18):find("0 KOs"), "finish reward before a knockout")
	assert(update(22):find("FIRST KO"), "return to knockout goal")
	Coach.firstKO(24)
	Coach.pickup("Shield", 24.2)
	assert(update(24.2):find("CAREER POINTS"), "bonus priority")
	assert(update(28):find("Absorbs"), "shield hint")
	Coach.pickup("Shield", 31)
	assert(not update(32):find("Absorbs"), "repeat pickup")
	local hints = require(game.ReplicatedStorage.Shared.Arcade).pickupHints
	for id, hint in hints do
		if id ~= "Shield" then
			Coach.pickup(id, 33)
			assert(update(34):find(hint, 1, true), "missing " .. id)
		end
	end
	Coach.update(34, nil, true, true, true, false)
	assert(not frame.Mission.Visible and not frame.FirstKO.Visible, "hidden during menu")
end)
tank:Destroy()
frame:Destroy()
module:Destroy()
assert(ok, tostring(message))
return "first battle phone, bonus and pickups passed"
