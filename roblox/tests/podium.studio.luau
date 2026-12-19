-- Client in the hangar. Exercise the scaled podium and simulate confirmation
-- of the featured trail without sending a command or finishing a live match.
local player = game.Players.LocalPlayer
local podium = require(player.PlayerScripts.SloppyTanks.HudPodium)
local original = player:GetAttribute("CareerFinish")
local view = Instance.new("Frame")
view.Parent = player.PlayerGui.SloppyTanksHud
local v = Vector2.new

local function label(root, text)
	for _, node in root:GetDescendants() do
		if node:IsA("TextLabel") and node.Visible and node.Text == text then
			assert(node.TextFits, "truncated " .. text)
			return node
		end
	end
	error("missing " .. text)
end

local function show(size, result)
	view:ClearAllChildren()
	view.Size = UDim2.fromOffset(size.X, size.Y)
	task.wait()
	podium.show(view, result, size.Y > size.X, false)
	task.wait()
	local root = view.Results
	local top = root.AbsolutePosition - view.AbsolutePosition
	local bottom = top + root.AbsoluteSize
	assert(
		top.X >= 0
			and top.Y >= game.GuiService:GetGuiInset().Y
			and bottom.X <= size.X
			and bottom.Y <= size.Y,
		"podium clipped at " .. tostring(size)
	)
	label(root, "UP NEXT    /    MAP & CAMERA VOTE")
	return root
end

local ok, problem = pcall(function()
	local mine = {
		id = 1,
		userId = player.UserId,
		name = "Driver",
		team = 1,
		kills = 19,
		bestSpree = 12,
		deaths = 2,
		damage = 2250,
		records = { kills = true, bestLife = true, damage = true },
		highlights = { trees = 3 },
		earned = 60,
		ace = "Escape",
		daily = 10,
		reason = "25 PLAY   +   15 WIN   +   5 AWARD",
		postPoints = 65,
		mastery = { "Paint", "Flag" },
	}
	local result = {
		winner = 1,
		scores = { 100, 93 },
		rows = {
			mine,
			{
				id = 2,
				userId = 42,
				name = "Rival",
				team = 2,
				kills = 16,
				deaths = 3,
				stars = 24,
				highlights = { pickups = 7 },
			},
			{ id = 3, userId = 0, name = "Bot", team = 1, kills = 8, deaths = 1, bot = true },
		},
	}
	for _, size in { v(568, 320), v(320, 568), v(844, 390), v(390, 844), v(1440, 900) } do
		player:SetAttribute("CareerFinish", "Stock")
		local root = show(size, result)
		label(root, "VICTORY!")
		label(root, "BLUE   100")
		label(root, "93   RED")
		label(root, "MVP")
		label(root, "Rival")
		label(root, "Bot")
		label(root, "YOU  19 KOs  /  2 WRECKS  /  2250 DAMAGE")
		label(root.PersonalBest, "NEW BEST  /  19 KOs  +  12 STREAK  +  2250 DAMAGE")
		local panel = root.Career
		label(panel, "5 ACE ESCAPE + 45 BATTLE + 10 DAILY")
		for _, award in { "LUMBERJACK", "CRATE GOBLIN" } do
			local tile = label(root, award).Parent
			assert(
				tile.AbsolutePosition.Y + tile.AbsoluteSize.Y < panel.AbsolutePosition.Y,
				"award overlaps rewards"
			)
		end
		label(panel, "SOLAR FLARE UNLOCKED!")
		local button = panel.EQUIP
		local hint = panel.RewardHint
		assert(
			panel.TrailReveal.Visible
				and hint.Visible
				and hint.TextFits
				and hint.Text:find("ARCTIC CAMO"),
			"missing trail or extra rewards"
		)
		assert(
			button.Visible and button.Interactable and button.Selectable,
			"trail cannot be equipped"
		)
		assert(
			button.AbsoluteSize.Y >= 44 and button.AbsoluteSize.X >= 44,
			"small EQUIP at " .. tostring(size)
		)
		assert(
			button.AbsolutePosition.Y + button.AbsoluteSize.Y < hint.AbsolutePosition.Y,
			"EQUIP overlaps hint"
		)
		label(button, if size.Y > size.X then "EQUIP\nTRAIL" else "EQUIP TRAIL")
		player:SetAttribute("CareerFinish", "Solar")
		task.wait()
		label(button, "EQUIPPED")
		assert(not button.Interactable, "confirmed equip still active")
	end

	-- A first match with no KOs or medals still offers Solar Flare.
	player:SetAttribute("CareerFinish", "Stock")
	local quiet = {
		id = 1,
		userId = player.UserId,
		name = "Driver",
		team = 1,
		kills = 0,
		deaths = 0,
		damage = 0,
		earned = 30,
		postPoints = 30,
		daily = 5,
		reason = "25 PLAY",
	}
	local root = show(v(568, 320), { winner = 2, scores = { 0, 1 }, rows = { quiet } })
	label(root, "DEFEAT")
	assert(
		root.Career.EQUIP.AbsoluteSize.Y >= 44 and root.Career.EQUIP.Visible,
		"missing first reward"
	)
	label(root.Career, "NEXT   /   ARCTIC CAMO   ·   20 PTS TO GO")
end)
view:Destroy()
player:SetAttribute("CareerFinish", original)
assert(ok, tostring(problem))
return "Team podium, records, medals and 44-point reward actions fit five layouts"
