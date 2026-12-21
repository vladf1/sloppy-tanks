-- Client in the opening hangar. A separate copy keeps the simulated first
-- rewards out of the live Garage and makes the checks repeatable.
local player = game.Players.LocalPlayer
local scripts = player.PlayerScripts.SloppyTanks
local copy = scripts.HudGarage:Clone()
copy.Parent = scripts
local garage = require(copy)
local career = require(scripts.HudCareer)
local original = player:GetAttributes()
local view = Instance.new("Frame")
view.Size = UDim2.fromOffset(320, 568)
view.Parent = player.PlayerGui.SloppyTanksHud
local owner = Instance.new("Frame")
owner.Parent = view
local button = Instance.new("TextButton")
button.Size = UDim2.fromOffset(68, 68)
button.Parent = owner
local refresh = garage.markEntry(owner, button)
local function expectBadge(shown)
	refresh()
	task.wait()
	assert(button.NewReward.Visible == shown, "wrong Garage badge")
	assert(not shown or button.NewReward.TextFits, "badge clipped on compact hangar")
end
local function checkPreview(slot, id, saved)
	garage.open(owner, "Balanced", 1, saved)
	task.wait()
	local preview = view.CustomGarage
	assert(preview:GetAttribute("Slot") == slot and preview:GetAttribute("Item") == id, id)
	assert(preview.Showroom.EQUIP.Interactable, "cannot equip " .. id)
	local selection = preview:GetAttributes()
	preview:Destroy()
	owner.Visible = true
	task.wait()
	return selection
end
local ok, problem = pcall(function()
	player:SetAttribute("CareerFinish", "Stock")
	player:SetAttribute("CareerPaint", "Stock")
	player:SetAttribute("CareerFlag", "Stock")
	player:SetAttribute("CareerPoints", 25)
	player:SetAttribute("CareerStatus", "Loading")
	player:SetAttribute("BestStreak", 0)
	local result = Instance.new("Frame")
	result.Parent = view
	career.result(result, 0, 0, 540, 25, "25 PLAY", nil, nil, false, nil, true)
	task.wait()
	local equip = result.Career.EQUIP
	local caption = equip:FindFirstChildOfClass("TextLabel")
	local function shows(text)
		for _, label in result.Career:GetChildren() do
			if label:IsA("TextLabel") and label.Visible and label.Text == text then
				assert(label.TextFits, text)
				return true
			end
		end
		return false
	end
	assert(not equip.Visible and not equip.Interactable, "provisional points offered equip")
	assert(
		not result.Career.TrailReveal.Visible and not result.Career.RewardHint.Visible,
		"premature reward reveal"
	)
	assert(
		shows("+25") and shows("LOADING CAREER…") and not shows("SOLAR FLARE UNLOCKED!"),
		"unconfirmed career headline"
	)
	player:SetAttribute("CareerPoints", 975)
	player:SetAttribute("CareerStatus", "Saved")
	task.wait()
	assert(not equip.Visible and shows("2 SERVICE STARS"), "a returning player saw a false unlock")
	-- A local Studio profile without a result snapshot still earns a real unlock.
	player:SetAttribute("CareerStatus", "Loading")
	player:SetAttribute("CareerPoints", 25)
	task.wait()
	player:SetAttribute("CareerStatus", "Studio")
	task.wait()
	assert(
		equip.Visible and equip.Interactable and caption.Text == "EQUIP\nTRAIL",
		"loaded career still disabled"
	)
	assert(
		shows("SOLAR FLARE UNLOCKED!") and result.Career.TrailReveal.Visible,
		"missing Studio unlock"
	)
	result:Destroy()

	-- The result can beat replication. Neither points nor mastery is
	-- available until the matching profile fields arrive.
	player:SetAttribute("CareerPoints", 5)
	garage.noteRewards(5, 60, { "Paint" })
	expectBadge(false)
	player:SetAttribute("CareerPoints", 60)
	expectBadge(true)
	local first = checkPreview("Trail", "Solar")
	assert(player:GetAttribute("CareerFinish") == "Stock", "preview auto-equipped")
	view.Size = UDim2.fromOffset(568, 320)
	task.wait()
	checkPreview("Trail", "Solar", first)
	checkPreview("Paint", "Rally", { Slot = "Paint", Item = "Rally" })
	expectBadge(true)
	checkPreview("Paint", "Arctic")
	assert(not button.NewReward.Visible, "returning from last preview left badge on")
	garage.noteRewards(5, 60, { "Paint" })
	expectBadge(false)
	player:SetAttribute("BestStreak", 5)
	expectBadge(true)
	checkPreview("Paint", "Ace")
	expectBadge(false)
	-- A confirmed equip on the podium needs no further reminder.
	player:SetAttribute("CareerPoints", 75)
	garage.noteRewards(60, 75)
	player:SetAttribute("CareerFlag", "Wave")
	expectBadge(false)

	-- A newly earned service reward comes before the next locked service tab.
	player:SetAttribute("CareerPoints", 780)
	garage.noteRewards(742, 780)
	expectBadge(true)
	checkPreview("Paint", "Honor")
	expectBadge(false)
	-- A late career read can choose the initial tab, but never replace
	-- a tab restored on rotation.
	for _, saved in { false, { Slot = "Paint", Item = "Rally" } } do
		player:SetAttribute("CareerStatus", "Loading")
		player:SetAttribute("CareerPoints", 0)
		garage.open(owner, "Balanced", 1, saved or nil)
		player:SetAttribute("CareerPoints", 999)
		player:SetAttribute("CareerStatus", "Studio")
		task.wait()
		local preview = view.CustomGarage
		assert(
			preview:GetAttribute("Slot") == (if saved then "Paint" else "Trail"),
			"wrong late profile tab"
		)
		assert(
			preview:GetAttribute("Item") == (if saved then "Rally" else "Stock"),
			"wrong late profile preview"
		)
		preview:Destroy()
		owner.Visible = true
	end
end)
view:Destroy()
copy:Destroy()
for _, field in
	{ "CareerFinish", "CareerPaint", "CareerFlag", "CareerPoints", "CareerStatus", "BestStreak" }
do
	player:SetAttribute(field, original[field])
end
assert(ok, tostring(problem))
return "New reward preview, late profile, manual choice, rotation and podium equip passed"
