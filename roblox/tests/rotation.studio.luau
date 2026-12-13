-- Studio client on the opening screen or after Solo results. Rebuild the hangar in
-- both orientations without changing any saved selection.
local player = game.Players.LocalPlayer
local gui = player.PlayerGui.SloppyTanksHud
local rounds = gui:FindFirstChild("SoloHangar") or gui.Intermission
local garage = require(player.PlayerScripts.SloppyTanks.HudGarage)
local leaders = require(player.PlayerScripts.SloppyTanks.HudLeaders)
local size = rounds.Size
local function resize(width, height)
	rounds.Size = UDim2.fromOffset(width, height)
	task.wait(0.15)
end
local function close(name)
	rounds[name]:Destroy()
	rounds.QuickPlay.Visible = true
end
local ok, reason = pcall(function()
	resize(844, 390)
	garage.open(rounds.QuickPlay, "Heavy", 1, { Slot = "Paint", Item = "Lava" })
	local previous = rounds.CustomGarage
	resize(390, 844)
	local current = rounds.CustomGarage
	assert(current ~= previous and not rounds.QuickPlay.Visible)
	assert(current:GetAttribute("Item") == "Lava" and current:GetAttribute("Vehicle") == "Heavy")
	assert(current.Showroom.Display.Turntable.WorldModel:FindFirstChild("Heavy1"))
	close("CustomGarage")
	leaders.open(rounds.QuickPlay, 3)
	local original = rounds.Leaderboards
	resize(844, 390)
	assert(rounds.Leaderboards ~= original and rounds.Leaderboards:GetAttribute("Tab") == 3)
	close("Leaderboards")
end)
rounds.Size = size
assert(ok, tostring(reason))
return "Garage preview and selected leaderboard survived rotation"
