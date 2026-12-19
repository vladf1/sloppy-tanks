-- Run on a ready Play screen. Test the whole sweep, including the wide
-- silhouette just past broadside, without advancing the live round.
local player = game.Players.LocalPlayer
local scripts = player.PlayerScripts.SloppyTanks
local start = require(scripts.HudStart)
local stage = require(scripts.GarageStage)
local config = require(game.ReplicatedStorage.Shared.Config)
local parent = Instance.new("Frame")
parent.Size = UDim2.fromOffset(1440, 900)
parent.Parent = player.PlayerGui.SloppyTanksHud
local function extent(view, id)
	local camera = view.CurrentCamera
	local model = assert(view.WorldModel:FindFirstChild(id .. "1"), id)
	local pivot = model:GetPivot().Position
	local limit = math.tan(math.rad(camera.FieldOfView / 2))
	local aspect = view.AbsoluteSize.X / view.AbsoluteSize.Y
	local worst = 0
	for _, part in model:GetDescendants() do
		if not part:IsA("BasePart") or part.Transparency == 1 then
			continue
		end
		for _, x in { -1, 1 } do
			for _, y in { -1, 1 } do
				for _, z in { -1, 1 } do
					local point =
						part.CFrame:PointToWorldSpace(part.Size * Vector3.new(x, y, z) / 2)
					for angle = 0, 355, 5 do
						local rotated = pivot
							+ CFrame.Angles(0, math.rad(angle), 0) * (point - pivot)
						local eye = camera.CFrame:PointToObjectSpace(rotated)
						worst = math.max(
							worst,
							math.max(math.abs(eye.X) / aspect, math.abs(eye.Y)) / (-eye.Z * limit)
						)
					end
				end
			end
		end
	end
	assert(worst < 1, `{view.Parent.Name} {id} clipped at {worst}`)
	return 100 * worst
end
local ok, result = pcall(function()
	local checks = {}
	-- The landscape garage gives the turntable its narrowest aspect.
	local garage = Instance.new("Frame")
	garage.Name = "Garage"
	garage.Size = UDim2.fromOffset(579, 408)
	garage.Parent = parent
	local show = stage.build(garage, 1)
	for _, id in config.VehicleOrder do
		local draft = start.draft("Village", id, false)
		local root = start.build(
			parent,
			false,
			{ "Village" },
			draft,
			1,
			{ settings = function() end },
			function() end
		)
		show(id, "Ace", "Ember", "Aurora", "Flag")
		task.wait()
		local view = root.Display.Turntable
		local deadline = os.clock() + 3
		while view.ImageTransparency == 1 and os.clock() < deadline do
			assert(root.Display.TankPicture.Visible, "empty turntable during first draw")
			task.wait()
		end
		assert(
			view.ImageTransparency == 0 and not root.Display.TankPicture.Visible,
			"missing 3D preview"
		)
		local forward = view.WorldModel[id .. "1"]:GetPivot().LookVector
		assert(forward.X < -0.5 and forward.Z > 0.3, "hangar needs a front three-quarter view")
		local preview = garage.Turntable.WorldModel[id .. "1"]
		assert(
			preview.Customs:FindFirstChild("Flag") and preview:FindFirstChild("TrailPreview"),
			`{id} missing flag or trail`
		)
		local hangarExtent = extent(view, id)
		local garageExtent = extent(garage.Turntable, id)
		table.insert(checks, string.format("%s %.1f%% / %.1f%%", id, hangarExtent, garageExtent))
		root:Destroy()
	end
	return table.concat(checks, ", ")
end)
parent:Destroy()
assert(ok, result)
return "Maximum extent from center to edge (hangar / garage) · " .. result
