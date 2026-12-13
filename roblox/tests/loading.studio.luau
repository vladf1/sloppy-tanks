-- Studio client after Quick Play. Simulate a replicated build failure in
-- a second instance of the real boot script, without changing the server.
local storage = game:GetService("ReplicatedStorage")
local player = game.Players.LocalPlayer
local gui = player.PlayerGui
assert(storage:GetAttribute("WorldReady") and not gui:FindFirstChild("Loading"))
local view = require(game.ReplicatedFirst.SloppyTanks.LoadingView).show("BackgroundCheck")
local overlay = gui.BackgroundCheck
view.showMenu(true)
assert(not overlay.Enabled, "loading view blocked early menu")
view.fail("The server couldn’t finish arena setup.")
view.showMenu(true)
assert(overlay.Enabled and overlay:FindFirstChild("Rejoin", true).Visible, "menu hid recovery")
view.close()
local boot = game.ReplicatedFirst.SloppyTanks:Clone()
local previous = storage:GetAttribute("BuildFailed")
local ok, reason = pcall(function()
	storage:SetAttribute("BuildFailed", "arena setup")
	boot.Parent = player.PlayerScripts
	local screen = assert(gui:WaitForChild("Loading", 3), "Missing loading screen")
	local card = assert(screen:FindFirstChild("Progress", true))
	local deadline = os.clock() + 1
	repeat
		task.wait()
	until card.Rejoin.Visible or os.clock() > deadline
	assert(card.Rejoin.Visible, "Build failure did not offer an immediate rejoin")
	assert(string.find(card.Status.Text, "arena setup", 1, true), "Missing failed stage")
	assert(card.Status.TextFits, "Clipped loading error")
end)
storage:SetAttribute("BuildFailed", previous)
boot:Destroy()
local screen = gui:FindFirstChild("Loading")
if screen then
	screen:Destroy()
end
assert(ok, tostring(reason))
return "Startup failure immediately names the failed stage and enables Rejoin"
