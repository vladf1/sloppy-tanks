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
assert(not overlay:FindFirstChild("BackToHangar", true), "initial join offered Back")
view.showMenu(true)
assert(not overlay.Enabled, "loading view blocked early menu")
local card = overlay.Backdrop.Content.Progress
local function stall(seconds)
	clock.changed = os.clock() - (seconds or 61)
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
assert(card.RecoveryTitle.Text == "LOADING ERROR")
view.advance(0.2)
view.showMenu(true)
assert(not overlay.Enabled and not card.Rejoin.Visible, "late progress blocked the hangar")
stall()
view.advance(0.2)
assert(card.Rejoin.Visible, "repeated progress hid the stall")
view.say("Placing scenery", "ARENA")
assert(not card.Reason.Visible and card.Status.Visible)
view.say("Preparing the battlefield", "BUILDING ARENA", true)
stall(21)
assert(card.RecoveryTitle.Text == "STILL LOADING" and card.Rejoin.Visible)
assert(card.Reason.Text:find("public server", 1, true) and card.Reason.TextFits)
view.fail("The server couldn’t finish arena setup.")
view.advance(1)
view.showMenu(true)
assert(card.RecoveryTitle.Text == "LOADING ERROR", "field wait hid a build failure")
assert(overlay.Enabled and overlay:FindFirstChild("Rejoin", true).Visible, "menu hid recovery")
view.close()
clock = require(game.ReplicatedFirst.SloppyTanks.LoadingClock).new(os.clock())
view = loading.show("TransferCheck", function() end)
card = gui.TransferCheck.Backdrop.Content.Progress
assert(not gui.TransferCheck:FindFirstChild("BackToHangar", true), "transfer offered Back")
stall()
assert(not card.Rejoin.Visible, "a second teleport can race the active one")
view.advance(0.5)
assert(not card.Reason.Visible and card.Track.Visible, "late arena progress hidden")
gui.TransferCheck.Backdrop.Size = UDim2.fromOffset(320, 568)
view.say("Preparing the battlefield", "FINISHING TEXTURES", true)
view.advance(0.95)
stall(21)
assert(card.RecoveryTitle.Text == "STILL LOADING" and card.Rejoin.Visible)
assert(card.Reason.TextFits and card.RecoveryTitle.TextFits, "clipped phone recovery")
view.say("Preparing the battlefield", "FINISHING TEXTURES", true)
assert(card.Reason.Visible, "a repeated field update hid the delay")
view.say("Preparing the battlefield", "MODELS AND TEXTURES    /    2 LEFT", true, 10)
assert(not card.Reason.Visible)
stall(11)
assert(card.RecoveryTitle.Text == "STILL LOADING" and card.Rejoin.Visible and card.Reason.TextFits)
view.say("Preparing the battlefield", "MODELS AND TEXTURES    /    2 LEFT", true, 10)
assert(card.Rejoin.Visible, "polling hid damage recovery")
view.say("Preparing the battlefield", "MODELS AND TEXTURES    /    1 LEFT", true, 10)
assert(not card.Reason.Visible and card.Track.Visible, "late damage progress hidden")
view.say("Joining battle", "ARENA READY")
view.advance(0.9)
assert(not card.Reason.Visible and card.Track.Visible, "late field completion hidden")
stall(21)
assert(card.RecoveryTitle.Text == "LOADING ERROR", "server silence treated as warmup")
view.close()
clock = require(game.ReplicatedFirst.SloppyTanks.LoadingClock).new(os.clock())
view = loading.show("QuickPlayCheck", nil, function()
	error("unexpected automatic return to hangar")
end)
local sky = gui.QuickPlayCheck.Backdrop
local back = sky.BackToHangar
card = sky.Content.Progress
view.say("Preparing the battlefield", "BUILDING ARENA", true)
view.advance(0.5)
task.wait()
local function firstButton(point)
	for _, hit in gui:GetGuiObjectsAtPosition(point.X, point.Y) do
		if hit:IsA("GuiButton") and hit.Active then
			return hit
		end
	end
end
assert(firstButton(back.AbsolutePosition + back.AbsoluteSize / 2) == back, "Back covered")
assert(firstButton(sky.AbsolutePosition + sky.AbsoluteSize / 2) == sky.Blocker, "tap through")
stall(21)
for _, size in { Vector2.new(320, 568), Vector2.new(568, 320), Vector2.new(844, 390) } do
	sky.Size = UDim2.fromOffset(size.X, size.Y)
	task.wait()
	task.wait()
	local offset = back.AbsolutePosition - sky.AbsolutePosition
	assert(back.Visible and back.TextFits and back.AbsoluteSize.Y >= 44, `Back too small at {size}`)
	assert(offset.X >= 0 and offset.X + back.AbsoluteSize.X <= size.X)
	assert(offset.Y + back.AbsoluteSize.Y <= size.Y - 20, `Back too low at {size}`)
	assert(back.AbsolutePosition.Y >= card.AbsolutePosition.Y + card.AbsoluteSize.Y + 10)
	assert(card.Rejoin.Visible and card.Rejoin.AbsoluteSize.Y >= 43.5, "small retry")
end
view.advance(0.6)
assert(back.Visible and not card.Rejoin.Visible)
view.fail("Couldn’t join the match.")
assert(not back.Visible and card.Rejoin.Visible, "Back offered after failure")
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
