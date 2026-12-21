-- Client. Reuse the same state and scores array across changes, as in battle.
local player = game.Players.LocalPlayer
local score = require(player.PlayerScripts.SloppyTanks.HudScore)
local holder = Instance.new("Frame")
holder.Size = UDim2.fromOffset(600, 200)
holder.Parent = player.PlayerGui.SloppyTanksHud
local desktop, updateDesktop = score.build(holder)
local phone, updatePhone = score.phone(holder)
phone.Visible = true
phone.Position = UDim2.fromScale(0.5, 0.5)
local state = {
	scores = { 4, 3 },
	limit = 100,
	clock = "4:35",
	overtime = false,
	yourTeam = 1,
	solo = false,
	kills = 9,
}
local function check(parent, text, width)
	for _, node in parent:GetDescendants() do
		if node:IsA("TextLabel") and node.Text == text and node.Visible then
			assert(node.TextFits and (not width or node.TextBounds.X <= width), "clipped " .. text)
			return node
		end
	end
	error("missing " .. text)
end
local function refresh()
	updateDesktop(state)
	updatePhone(state)
	task.wait()
end
local ok, problem = pcall(function()
	refresh()
	check(desktop.Clock, "FIRST TO 100 KOs")
	check(phone, "100 KOs", 72)
	local blue = check(phone, "YOU").Parent
	state.scores[2] = 4
	state.yourTeam = 2
	refresh()
	assert(check(phone, "YOU").Parent ~= blue)
	check(desktop.Red, "4")
	assert(desktop.Red.YourTeam.Visible and not desktop.Blue.YourTeam.Visible)
	state.overtime = true
	refresh()
	check(desktop.Clock, "OVERTIME")
	check(phone, "NEXT KO", 72)
	check(phone, "OT")
	state.overtime = false
	state.solo = true
	refresh()
	check(desktop.Clock, "SURVIVE · ONE LIFE")
	check(phone, "SURVIVE", 72)
	check(blue, "9")
	assert(not desktop.Red.Visible)
	state.solo = false
	state.limit = 50
	refresh()
	check(desktop.Clock, "FIRST TO 50 KOs")
	check(phone, "50 KOs", 72)
	check(blue, "4")
	assert(desktop.Red.Visible)
end)
holder:Destroy()
assert(ok, problem)
return "Team, overtime, Solo and rematch score labels fit"
