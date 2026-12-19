-- Client, opening hangar. Exercise locked, earned and complete cards without
-- sending a command. Restore locally simulated records after the check.
local player = game.Players.LocalPlayer
local scripts = player.PlayerScripts.SloppyTanks
local garage = require(scripts.HudGarage)
local career = require(game.ReplicatedStorage.Shared.Career)
local holder = Instance.new("Frame")
holder.Parent = player.PlayerGui.SloppyTanksHud
local attributes = player:GetAttributes()
local ok, problem = pcall(function()
	local result = require(scripts.HudCareer)
	player:SetAttribute("CareerPoints", 75)
	result.result(holder, 0, 0, 540, 55, "BATTLE", nil, { "Paint", "Flag" })
	task.wait()
	local hint = holder.Career.RewardHint
	assert(hint.Visible and hint.TextFits and string.find(hint.Text, "HIGH TIDE"), hint.Text)
	for _, size in { Vector2.new(320, 568), Vector2.new(568, 320), Vector2.new(1440, 900) } do
		holder.Size = UDim2.fromOffset(size.X, size.Y)
		for slot, goal in career.mastery do
			player:SetAttribute(goal.field, goal.target - 1)
			player:SetAttribute("CareerPoints", 500)
			local owner = Instance.new("Frame")
			owner.Parent = holder
			garage.open(owner, "Balanced", 1, { Slot = slot, Item = goal.item.id })
			task.wait()
			local root = holder.CustomGarage.Showroom
			assert(not root.NextUnlock.Interactable and not root.NextUnlock.Preview.Visible)
			assert(not root.EQUIP.Interactable and root.Mastery.UIStroke.Enabled)
			for _, label in root:GetDescendants() do
				if label:IsA("TextLabel") and label.Visible then
					assert(label.TextFits, "clipped " .. label.Text .. " at " .. tostring(size))
				end
			end
			player:SetAttribute(goal.field, goal.target)
			task.wait()
			assert(root.EQUIP.Interactable)
			owner:Destroy()
			task.wait()
		end
	end
end)
holder:Destroy()
player:SetAttribute("CareerPoints", attributes.CareerPoints)
for _, goal in career.mastery do
	player:SetAttribute(goal.field, attributes[goal.field])
end
assert(ok, tostring(problem))
return "All mastery cards fit, unlock on record updates and retire the completed points button"
