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
	player:SetAttribute("CareerPoints", 30)
	player:SetAttribute("CareerStatus", "Loading")
	player:SetAttribute("BestStreak", 0)
	local result = Instance.new("Frame")
	result.Parent = view
	career.result(result, 0, 0, 540, 30, "25 PLAY", 5, nil, false, nil, true)
	task.wait()
	local equip = result.Career.EQUIP
	local caption = equip:FindFirstChildOfClass("TextLabel")
	assert(
		equip.Visible
			and not equip.Interactable
			and caption.Text == "LOADING…"
			and caption.TextFits,
		"provisional points enabled equip"
	)
	player:SetAttribute("CareerStatus", "Studio")
	task.wait()
	assert(equip.Interactable and caption.Text == "EQUIP\nTRAIL", "loaded career still disabled")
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
