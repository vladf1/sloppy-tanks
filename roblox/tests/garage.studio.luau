-- Run on the opening vote in Studio, Client. Exercise the actual UI modules
-- inside isolated viewports without equipping items or changing a profile.
local player = game.Players.LocalPlayer
local scripts = player.PlayerScripts.SloppyTanks
local garage = require(scripts.HudGarage)
local style = require(scripts.TankStyle)
local stage = require(scripts.GarageStage)
local gui = player.PlayerGui.SloppyTanksHud
local models = game.ReplicatedStorage.GarageTanks
local teams = require(game.ReplicatedStorage.Shared.Config).Teams
local viewport = Instance.new("Frame")
viewport.Name = "GarageTest"
viewport.Parent = gui

local ok, problem = pcall(function()
	for _, size in { Vector2.new(390, 844), Vector2.new(844, 390), Vector2.new(1440, 900) } do
		viewport.Size = UDim2.fromOffset(size.X, size.Y)
		for index, team in teams do
			local owner = Instance.new("Frame")
			owner.Parent = viewport
			owner:SetAttribute("Countdown", "0:09")
			garage.open(owner, "Heavy", index, { Slot = "Paint", Item = "Stock" })
			task.wait()
			local root = viewport.CustomGarage.Showroom
			local top = root.AbsolutePosition - viewport.AbsolutePosition
			assert(
				top.X >= -1
					and top.Y >= -1
					and top.X + root.AbsoluteSize.X <= size.X + 1
					and top.Y + root.AbsoluteSize.Y <= size.Y + 1,
				"clipped garage"
			)
			assert(
				root.Display.Turntable.WorldModel:FindFirstChild("Heavy" .. index),
				"wrong vehicle"
			)
			local swatch = root.Stock:FindFirstChildOfClass("Frame")
			assert(swatch.BackgroundColor3 == Color3.new(1, 1, 1), "tinted team paint")
			local colors = swatch.UIGradient.Color.Keypoints
			assert(colors[1].Value == team.color, "wrong swatch for " .. team.name)
			local named = false
			for _, node in root:GetDescendants() do
				if node:IsA("TextLabel") and node.Visible then
					assert(node.TextFits, "truncated " .. node.Text .. " at " .. tostring(size))
					if
						node.Parent == root.Stock
						and node.Text == "TEAM ISSUE  /  " .. team.name
					then
						named = true
					end
				end
			end
			assert(named, "team paint needs a text label for " .. team.name)
			assert(not owner.Visible)
			owner:Destroy()
			task.wait()
			assert(not viewport:FindFirstChild("CustomGarage"), "garage survived its owner")
		end
	end
	local show = stage.build(viewport, 1)
	for _, vehicle in { "Scout", "Balanced", "Heavy" } do
		show(vehicle, "Lava", "Royal", "Prism", "Trail")
		local copy = viewport.Turntable.WorldModel[vehicle .. "1"]
		assert(copy.TrailPreview and copy.Customs and copy:GetAttribute("Finish") == "Prism")
		assert(not copy.PrimaryPart:FindFirstChild("FinishTrail"), "viewport kept live trail parts")
		assert(#copy.TrailPreview:GetChildren() == 12)
		show(vehicle, "Ace", "Ember", "Aurora", "Flag")
		assert(copy.Customs:FindFirstChild("Diamond") and copy.Customs:FindFirstChild("Coal"))
		local coal = copy.Customs.Coal
		local camera = viewport.Turntable.CurrentCamera
		local towardsViewer = (camera.CFrame.Position - coal.Position).Unit
		assert(math.abs(towardsViewer:Dot(coal.CFrame.LookVector)) > 0.7, "edge-on flag preview")
		assert(copy:GetAttribute("Finish") == "Aurora")
		assert(#copy.TrailPreview:GetChildren() == 12)
		show(vehicle, "Stock", "Stock", "Stock")
		assert(not copy:FindFirstChild("TrailPreview") and not copy:FindFirstChild("Customs"))
		assert(not copy.PrimaryPart:FindFirstChildOfClass("Trail"))
		assert(
			not models[vehicle .. "1"]:GetAttribute("Finish"),
			"preview changed a shared template"
		)
	end
	-- Simulate a cold join where the hull arrives before one visible part.
	local delayed = models.Scout1:Clone()
	delayed.Name = "Delayed1"
	local missing = nil
	for _, part in delayed:GetDescendants() do
		if part:IsA("BasePart") and part ~= delayed.PrimaryPart and part.Transparency < 1 then
			missing = part
			break
		end
	end
	assert(missing, "missing visible test part")
	missing.Name = "LatePart"
	missing.Parent = nil
	delayed.Parent = models
	local world = viewport.Turntable.WorldModel
	show("Delayed", "Stock", "Stock", "Stock")
	local early = world:FindFirstChild("Delayed1")
	missing.Parent = delayed
	local finished = world:WaitForChild("Delayed1", 2)
	delayed:Destroy()
	assert(not early, "garage cloned a partially replicated vehicle")
	assert(finished and finished:FindFirstChild("LatePart", true), "late part never appeared")
	for _, source in models:GetChildren() do
		local tank = source:Clone()
		tank.Parent = viewport
		style.apply(tank, "Arctic", "Checkers", true)
		assert(tank.Customs:FindFirstChild("Camo") and tank.Customs:FindFirstChild("Flag"))
		for _, part in tank.Customs:GetChildren() do
			assert(
				not part.CanCollide and not part.CanQuery and not part.CanTouch and part.Massless
			)
		end
		for _, paint in { "Orchid", "Lava" } do
			style.apply(tank, paint, "Royal", false)
			for _, part in tank.Customs:GetChildren() do
				assert(part.Material ~= Enum.Material.Neon, "glow outside the garage")
			end
		end
		style.apply(tank, "Stock", "Stock", true)
		assert(not tank:FindFirstChild("Customs"))
		tank:Destroy()
	end
end)
viewport:Destroy()
assert(ok, problem)
return "garage shows both team paints at three sizes, closes with its owner, resets all six previews and waits for late parts"
