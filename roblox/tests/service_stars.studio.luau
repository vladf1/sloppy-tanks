-- Client in the untimed hangar. Simulate a late profile and a veteran's
-- results without claiming a reward or changing anything on the server.
local player = game.Players.LocalPlayer
local scripts = player.PlayerScripts.SloppyTanks
local garage = require(scripts.HudGarage)
local career = require(scripts.HudCareer)
local rewards = require(game.ReplicatedStorage.Shared.Career)
local original = player:GetAttributes()
local holder = Instance.new("Frame")
holder.Parent = player.PlayerGui.SloppyTanksHud

local function hasText(parent, text)
	for _, node in parent:GetDescendants() do
		if node:IsA("TextLabel") and node.Text == text then
			assert(node.TextFits, "clipped " .. text)
			return true
		end
	end
	error("missing " .. text)
end

local ok, problem = pcall(function()
	player:SetAttribute("CareerPoints", 749)
	player:SetAttribute("BestStreak", 5)
	player:SetAttribute("BestKOs", 12)
	player:SetAttribute("SoloTime", 110)
	player:SetAttribute("CareerPaint", "Stock")
	holder.Size = UDim2.fromOffset(320, 568)
	task.wait()
	local owner = Instance.new("Frame")
	owner.Parent = holder
	garage.open(owner, "Balanced", 1)
	player:SetAttribute("CareerPaint", "Arctic")
	task.wait()
	local shade = holder.CustomGarage
	assert(shade:GetAttribute("Item") == "Arctic", "missed late paint")
	hasText(shade, "1 SERVICE STAR")
	hasText(shade, "1 pt to next star")
	hasText(shade, "HONOR GUARD / STAR 2")
	local restore = career.restorePanel(holder)
	owner:Destroy()
	task.wait()
	owner = Instance.new("Frame")
	owner.Parent = holder
	holder.Size = UDim2.fromOffset(568, 320)
	task.wait()
	restore(owner, 1)
	player:SetAttribute("CareerPaint", "Lava")
	task.wait()
	assert(holder.CustomGarage:GetAttribute("Item") == "Lava", "rotation stopped following paint")
	owner:Destroy()
	task.wait()
	owner = Instance.new("Frame")
	owner.Parent = holder
	garage.open(owner, "Balanced", 1, { Slot = "Paint", Item = "Rally" })
	player:SetAttribute("CareerPaint", "Stock")
	task.wait()
	assert(holder.CustomGarage:GetAttribute("Item") == "Rally", "manual preview changed")
	owner:Destroy()
	task.wait()
	local ballot = Instance.new("Frame")
	ballot.Parent = holder
	career.collection(ballot, 0, 486, function()
		return "Balanced"
	end, 1)
	for _, case in
		{
			{ 499, "1 TO PRISM", "Paint" },
			{ 500, "250 TO HONOR GUARD", "Paint" },
			{ 749, "1 TO HONOR GUARD", "Paint" },
			{ 999, "1 TO GOLD DUST", "Trail" },
			{ 1249, "1 TO FOUR STARS", "Flag" },
			{ 1250, "250 TO STAR 5", "Paint" },
		}
	do
		player:SetAttribute("CareerPoints", case[1])
		owner = Instance.new("Frame")
		owner.Parent = holder
		garage.open(owner, "Balanced", 1)
		task.wait()
		hasText(ballot, case[2])
		local slot = case[3]
		local field = rewards.fields[slot]
		local current = player:GetAttribute(field) or "Stock"
		assert(holder.CustomGarage:GetAttribute("Slot") == slot, case[2])
		assert(holder.CustomGarage:GetAttribute("Item") == current, "preview changed equipped item")
		owner:Destroy()
		task.wait()
	end
	ballot:Destroy()
	for slot, item in rewards.service do
		player:SetAttribute("CareerPoints", item.cost - 1)
		owner = Instance.new("Frame")
		owner.Parent = holder
		garage.open(owner, "Balanced", 1, { Slot = slot, Item = item.id })
		task.wait()
		local root = holder.CustomGarage.Showroom
		assert(root.NextUnlock.Interactable and not root.EQUIP.Interactable, "locked " .. item.name)
		assert(root.NextUnlock.UIStroke.Enabled, "service preview lost its selection")
		hasText(root, "LOCKED   /   1 MORE PT")
		player:SetAttribute("CareerPoints", item.cost)
		task.wait()
		assert(root.EQUIP.Interactable, "cannot equip " .. item.name)
		hasText(root.NextUnlock, string.upper(item.name) .. " / OWNED")
		owner:Destroy()
		task.wait()
	end
	for _, w in { 360, 540, 790 } do
		holder.Size = UDim2.fromOffset(w, 190)
		player:SetAttribute("CareerPoints", 500)
		local result = Instance.new("Frame")
		result.Parent = holder
		career.result(result, 0, 0, w, 25, "BATTLE")
		local panel = result.Career
		task.wait()
		assert(panel.EQUIP.Visible and panel.RewardHint.Visible, "missing Prism unlock")
		hasText(panel, "SERVICE STAR 1 EARNED")
		hasText(panel, if w < 660 then "EQUIP\nTRAIL" else "EQUIP TRAIL")
		player:SetAttribute("CareerPoints", 750)
		task.wait()
		assert(panel.EQUIP.Visible, "missing Honor Guard equip")
		hasText(panel, "SERVICE STAR 2 EARNED")
		hasText(panel, if w < 450 then "HONOR GUARD!" else "HONOR GUARD UNLOCKED!")
		hasText(panel, if w < 660 then "EQUIP\nPAINT" else "EQUIP PAINT")
		player:SetAttribute("CareerPoints", 799)
		task.wait()
		assert(not panel.EQUIP.Visible, "stale Honor Guard equip")
		hasText(panel, "2 SERVICE STARS")
		hasText(panel, "201 TO GO")
		hasText(panel, "SOLO   /   AURORA   ·   BEST 1:50 / 3:00 SURVIVED")
		player:SetAttribute("CareerPoints", 1500)
		task.wait()
		assert(not panel.EQUIP.Visible, "no cosmetic at Star 5")
		hasText(panel, "SERVICE STAR 5!")
		hasText(panel, "250 TO GO")
		result:Destroy()
		task.wait()
	end
end)
holder:Destroy()
for _, key in { "CareerPoints", "CareerPaint", "BestStreak", "BestKOs", "SoloTime" } do
	player:SetAttribute(key, original[key])
end
assert(ok, tostring(problem))
return "Late equipment, manual preview, rotation, Prism and veteran milestones passed"
