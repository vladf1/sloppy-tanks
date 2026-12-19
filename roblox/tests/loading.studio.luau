-- Studio client after Quick Play. Simulate a replicated build failure in
-- a second instance of the real boot script, without changing the server.
local storage = game:GetService("ReplicatedStorage")
local player = game.Players.LocalPlayer
local gui = player.PlayerGui
assert(storage:GetAttribute("WorldReady") and not gui:FindFirstChild("Loading"))
-- Use isolated copies so a simulated late reply never touches the real clock.
local first = game.ReplicatedFirst.SloppyTanks:Clone()
local clockModule = require(first.LoadingClock)
local clock = clockModule.new(os.clock())
clockModule.new = function()
	return clock
end
local loading = require(first.LoadingView)
local view = loading.show("BackgroundCheck")
local overlay = gui.BackgroundCheck
view.showMenu(true)
assert(not overlay.Enabled, "loading view blocked early menu")
local card = overlay.Backdrop.Content.Progress
local function stall()
	clock.changed = os.clock() - 61
	task.wait()
	task.wait()
	assert(card.Reason.Visible, "no recovery on a silent connection")
end
stall()
local blue = overlay.Backdrop.Content.Scene:FindFirstChildWhichIsA("ImageLabel")
local images = require(storage.Shared.ImageAssets)
assert(blue and blue.Image == "rbxassetid://" .. images.previews_tanks_blue.id)
assert(blue.ImageRectOffset.X == 560 and blue.ImageRectSize.X == -560, "blue tank faces away")
assert(overlay.Enabled and card.Rejoin.Visible)
view.advance(0.2)
view.showMenu(true)
assert(not overlay.Enabled and not card.Rejoin.Visible, "late progress blocked the hangar")
stall()
view.advance(0.2)
assert(card.Rejoin.Visible, "repeated progress hid the stall")
view.say("Placing scenery", "ARENA")
assert(not card.Reason.Visible and card.Status.Visible)
view.fail("The server couldn’t finish arena setup.")
view.advance(1)
view.showMenu(true)
assert(overlay.Enabled and overlay:FindFirstChild("Rejoin", true).Visible, "menu hid recovery")
view.close()
clock = require(game.ReplicatedFirst.SloppyTanks.LoadingClock).new(os.clock())
view = loading.show("TransferCheck", function() end)
card = gui.TransferCheck.Backdrop.Content.Progress
stall()
assert(not card.Rejoin.Visible, "a second teleport can race the active one")
view.advance(0.5)
assert(not card.Reason.Visible and card.Track.Visible, "late arena progress hidden")
view.close()
first:Destroy()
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
	assert(string.find(card.Reason.Text, "arena setup", 1, true), "Missing failed stage")
	assert(card.Reason.TextFits, "Clipped loading error")
end)
storage:SetAttribute("BuildFailed", previous)
boot:Destroy()
local screen = gui:FindFirstChild("Loading")
if screen then
	screen:Destroy()
end
assert(ok, tostring(reason))
return "Startup failure immediately names the failed stage and enables Rejoin"
