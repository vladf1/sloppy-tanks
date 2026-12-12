-- Run on the opening vote in Studio, Client. Exercise the actual UI modules
-- inside isolated viewports without equipping items or changing a profile.
local player = game.Players.LocalPlayer
local scripts = player.PlayerScripts.SloppyTanks
local garage = require(scripts.HudGarage)
local style = require(scripts.TankStyle)
local stage = require(scripts.GarageStage)
local gui = player.PlayerGui.SloppyTanksHud
local models = game.ReplicatedStorage.GarageTanks
local viewport = Instance.new("Frame")
viewport.Name = "GarageTest"
viewport.Parent = gui

local ok, problem = pcall(function()
	for _, size in { Vector2.new(390, 844), Vector2.new(844, 390), Vector2.new(1440, 900) } do
		viewport.Size = UDim2.fromOffset(size.X, size.Y)
		local owner = Instance.new("Frame")
		owner.Parent = viewport
		owner:SetAttribute("Countdown", "0:09")
		garage.open(owner, "Heavy", 2)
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
		assert(root.Display.Turntable.WorldModel:FindFirstChild("Heavy2"), "wrong vehicle")
		for _, node in root:GetDescendants() do
			if node:IsA("TextLabel") and node.Visible then
				assert(node.TextFits, "truncated " .. node.Text .. " at " .. tostring(size))
			end
		end
		assert(not owner.Visible)
		owner:Destroy()
		task.wait()
		assert(not viewport:FindFirstChild("CustomGarage"), "garage survived its owner")
	end
	local show = stage.build(viewport, 1)
	for _, vehicle in { "Scout", "Balanced", "Heavy" } do
		show(vehicle, "Lava", "Royal", "Prism", true)
		local copy = viewport.Turntable.WorldModel[vehicle .. "1"]
		assert(copy.TrailPreview and copy.Customs and copy:GetAttribute("Finish") == "Prism")
		assert(copy.PrimaryPart:FindFirstChildOfClass("Trail"))
		show(vehicle, "Stock", "Stock", "Stock", false)
		assert(not copy:FindFirstChild("TrailPreview") and not copy:FindFirstChild("Customs"))
		assert(not copy.PrimaryPart:FindFirstChildOfClass("Trail"))
		assert(
			not models[vehicle .. "1"]:GetAttribute("Finish"),
			"preview changed a shared template"
		)
	end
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
		style.apply(tank, "Stock", "Stock", true)
		assert(not tank:FindFirstChild("Customs"))
		tank:Destroy()
	end
end)
viewport:Destroy()
assert(ok, problem)
return "garage fits three viewports, closes with its owner and resets all six vehicle previews"
