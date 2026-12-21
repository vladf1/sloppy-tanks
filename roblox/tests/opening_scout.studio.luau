--!nocheck
-- Sample from the first controllable frame, before assets can silently fill in.
local function scoutFirstFrames(tank)
	assert(tank:GetAttribute("Vehicle") == "Scout", "expected live Scout")
	local localHull = script:GetAttribute("LocalScoutHull")
	local function inspect(model)
		local visible = 0
		local found = false
		for _, part in model:GetChildren() do
			if
				part:IsA("MeshPart")
				and part.Transparency == 0
				and part.MeshContent.SourceType ~= Enum.ContentSourceType.None
			then
				visible += 1
				local mesh = part.MeshContent
				local texture = part.TextureContent
				if
					math.abs(part.Size.Z - 3.6895 * 3) < 0.001
					and (texture.Uri == "rbxassetid://71305573042882" or texture.SourceType == Enum.ContentSourceType.Opaque or texture.SourceType == Enum.ContentSourceType.Object)
					and (
						(localHull and mesh.SourceType ~= Enum.ContentSourceType.Uri)
						or (not localHull and mesh.Uri == "rbxassetid://84927875735095")
					)
				then
					found = true
				end
			end
		end
		return found and visible == 8
	end
	local function describe(model)
		local parts = {}
		for _, part in model:GetChildren() do
			if part:IsA("MeshPart") then
				table.insert(parts, {
					part.Name,
					tostring(part.Size),
					part.MeshContent.Uri or part.MeshContent.SourceType.Name,
					part.TextureContent.Uri or "",
					part.Transparency,
				})
			end
		end
		return game.HttpService:JSONEncode(parts)
	end
	task.spawn(function()
		local runService = game:GetService("RunService")
		local misses = 0
		for frame = 1, 20 do
			if not inspect(tank) then
				misses += 1
				if misses == 1 then
					print("ScoutFrameMissing", frame, tank:GetAttribute("Dressed"), describe(tank))
				end
			end
			runService.PreRender:Wait()
		end
		local garage = storage:FindFirstChild("GarageTanks")
		local blue = garage and garage:FindFirstChild("Scout1")
		local red = garage and garage:FindFirstChild("Scout2")
		print(
			"ScoutFrameResult",
			misses,
			blue ~= nil and inspect(blue),
			red ~= nil and inspect(red)
		)
	end)
end
