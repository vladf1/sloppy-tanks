-- Client in a paused Solo run after tapping End Battle. Run again after
-- Resume and reopening the pause menu to check the prompt cleared.
local gui = game.Players.LocalPlayer.PlayerGui.SloppyTanksHud
local match = game.ReplicatedStorage.Match
local sheet = gui.Layer.BattleSheet
assert(match:GetAttribute("Solo") and match:GetAttribute("Paused"), "run resumed or ended")
assert(sheet.Visible, "pause sheet closed")
local resume = assert(sheet:FindFirstChild("Resume", true), "no safe action")
local prompt = sheet:FindFirstChild("EndPrompt")
if not prompt then
	assert(sheet:FindFirstChild("EndBattle", true), "missing first step")
	assert(not sheet:FindFirstChild("ConfirmEnd", true), "confirmation survived close")
	return "Solo paused with End Battle available"
end
local stop = assert(prompt:FindFirstChild("ConfirmEnd", true), "missing confirmation")
assert(not sheet:FindFirstChild("EndBattle", true), "old actions still present")
assert(resume:IsDescendantOf(prompt) and resume.Selectable, "Resume outside confirmation")
if game.UserInputService.PreferredInput == Enum.PreferredInput.Gamepad then
	assert(game.GuiService.SelectedObject == resume, "confirmation must focus Resume")
end
local warning = prompt.Forfeit
for _, phrase in { "round points", "daily goals", "personal bests" } do
	assert(warning.Text:find(phrase, 1, true), "missing warning about " .. phrase)
end
assert(warning.TextFits, "reward warning clipped")
assert(
	resume.AbsolutePosition.X + resume.AbsoluteSize.X < stop.AbsolutePosition.X,
	"confirm overlaps Resume"
)
for _, button in { resume, stop } do
	assert(button.AbsoluteSize.Y >= 43.5, "small " .. button.Name)
	assert(
		button.AbsolutePosition.Y > warning.AbsolutePosition.Y + warning.AbsoluteSize.Y,
		"button covers warning"
	)
end
return "Solo remains paused with reward warning, Resume and separate End Run"
