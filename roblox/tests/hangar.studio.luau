-- Run on a ready Play screen. Test the whole sweep, including the wide
-- silhouette just past broadside, without advancing the live round.
local player = game.Players.LocalPlayer
local scripts = player.PlayerScripts.SloppyTanks
local start = require(scripts.HudStart)
local config = require(game.ReplicatedStorage.Shared.Config)
local parent = Instance.new("Frame")
parent.Size = UDim2.fromOffset(1440, 900)
parent.Parent = player.PlayerGui.SloppyTanksHud
local function check(id)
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
	task.wait()
	local view = root.Display.Turntable
	local camera = view.CurrentCamera
	local model = view.WorldModel:FindFirstChildOfClass("Model")
	assert(model and model.Name == id .. "1", id)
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
						local rotated = CFrame.Angles(0, math.rad(angle), 0) * point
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
	assert(worst < 1, `{id} clipped at {worst}`)
	root:Destroy()
	return string.format("%s %.1f%%", id, 100 * worst)
end
local ok, result = pcall(function()
	local checks = {}
	for _, id in config.VehicleOrder do
		table.insert(checks, check(id))
	end
	return table.concat(checks, ", ")
end)
parent:Destroy()
assert(ok, result)
return "Maximum extent from center to edge · " .. result
