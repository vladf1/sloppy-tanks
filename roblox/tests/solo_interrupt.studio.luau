-- LocalScript in StarterPlayerScripts in a local Solo playtest. Exercise the live HUD and
-- leave the run paused for inspection and manual Resume.
local player = game.Players.LocalPlayer
local scripts = player:WaitForChild("PlayerScripts", 10):WaitForChild("SloppyTanks", 10)
local hud = require(scripts.Hud)
local match = game.ReplicatedStorage:WaitForChild("Match", 10)
local started = os.clock()
repeat
	task.wait()
until (
		match:GetAttribute("Solo")
		and match:GetAttribute("Phase") == "playing"
		and not hud.menuOpen()
	) or os.clock() - started > 40
task.wait(0.5)
local sheet = player.PlayerGui.SloppyTanksHud:FindFirstChild("BattleSheet", true)
assert(
	game.PlaceId == 0 and match:GetAttribute("Solo") and match:GetAttribute("Phase") == "playing"
)
assert(not hud.menuOpen() and not match:GetAttribute("Paused"))
hud.interrupt()
hud.interrupt()
local deadline = os.clock() + 4
while not match:GetAttribute("Paused") and os.clock() < deadline do
	task.wait()
end
assert(match:GetAttribute("Paused") and sheet.Visible and sheet:FindFirstChild("Resume", true))
local timeLeft = match:GetAttribute("TimeLeft")
hud.interrupt()
task.wait(1.2)
assert(hud.menuOpen() and sheet.Visible and match:GetAttribute("Paused"))
assert(timeLeft == match:GetAttribute("TimeLeft"), "the Solo clock advanced while paused")
print("Repeated interruptions left Solo paused at " .. timeLeft .. " seconds with Resume visible")
