-- Client in the opening hangar. Simulate one multi-unlock and a podium
-- equip locally, then rebuild the result and Garage in both orientations.
local player = game.Players.LocalPlayer
local scripts = player.PlayerScripts.SloppyTanks
local garage = require(scripts.HudGarage)
local career = require(scripts.HudCareer)
local original = player:GetAttributes()
local holder = Instance.new("Frame")
holder.Parent = player.PlayerGui.SloppyTanksHud

local function show(slot, item)
	local owner = Instance.new("Frame")
	owner.Parent = holder
	garage.open(owner, "Balanced", 1, { Slot = slot, Item = item })
	task.wait()
	return holder.CustomGarage.Showroom, owner
end

local function checkText(parent, text)
	for _, label in parent:GetDescendants() do
		if label:IsA("TextLabel") and label.Text == text then
			assert(label.TextFits, "clipped " .. text)
			return
		end
	end
	error("missing " .. text .. " in " .. parent.Name)
end

local function checkTabs(root, paint, trail, flag)
	for slot, fresh in { Paint = paint, Trail = trail, Flag = flag } do
		local tab = root[slot]
		assert(tab.TextFits and (string.find(tab.Text, "NEW") ~= nil) == fresh, tab.Text)
	end
end

local function result(width)
	local report = Instance.new("Frame")
	report.Parent = holder
	career.result(report, 0, 0, width, 55, "BATTLE", nil, { "Paint", "Flag" }, false, 60)
	task.wait()
	local hint = report.Career.RewardHint
	assert(
		hint.Visible and hint.TextFits and string.find(hint.Text, "GARAGE.+ARCTIC CAMO"),
		hint.Text
	)
	return report
end

local ok, problem = pcall(function()
	holder.Size = UDim2.fromOffset(320, 568)
	-- An award without a confirmed profile may show live progress, but must
	-- never mark old items when the stored points and records arrive.
	local pending = Instance.new("Frame")
	pending.Parent = holder
	player:SetAttribute("CareerPoints", 75)
	career.result(pending, 0, 0, 360, 55, "BATTLE", nil, { "Trail" }, true)
	task.wait()
	checkText(pending, "GARAGE / ARCTIC CAMO + HIGH TIDE + AURORA")
	local root, owner = show("Paint", "Arctic")
	player:SetAttribute("CareerPoints", 500)
	player:SetAttribute("BestStreak", 5)
	player:SetAttribute("BestKOs", 12)
	task.wait()
	checkTabs(root, false, false, false)
	pending:Destroy()
	owner:Destroy()
	task.wait()

	-- Simulate delivery of the result before the updated points.
	player:SetAttribute("CareerPoints", 5)
	local report = result(540)
	player:SetAttribute("CareerPoints", 60)
	root, owner = show("Paint", "Stock")
	checkTabs(root, true, true, true)
	checkText(root.Arctic, "NEW")
	checkText(root.Mastery, "NEW · Tap to preview")
	owner:Destroy()
	player:SetAttribute("CareerFinish", "Solar")
	task.wait()
	report:Destroy()

	holder.Size = UDim2.fromOffset(568, 320)
	root, owner = show("Paint", "Arctic")
	checkTabs(root, true, false, true)
	checkText(root.Arctic, "OWNED")
	checkText(root.Mastery, "NEW · Tap to preview")
	owner:Destroy()
	task.wait()
	root, owner = show("Paint", "Ace")
	checkTabs(root, false, false, true)
	owner:Destroy()
	task.wait()

	result(970):Destroy()
	root, owner = show("Flag", "Stock")
	checkTabs(root, false, false, true)
	checkText(root.Mastery, "NEW · Tap to preview")
	player:SetAttribute("CareerFlag", "Ember")
	task.wait()
	checkTabs(root, false, false, false)
	checkText(root.Mastery, "Equipped")
end)
holder:Destroy()
for _, field in { "CareerPoints", "CareerFinish", "CareerFlag", "BestStreak", "BestKOs" } do
	player:SetAttribute(field, original[field])
end
assert(ok, tostring(problem))
return "Garage marked four new rewards, cleared previews and equips and ignored profile loads and repeats"
