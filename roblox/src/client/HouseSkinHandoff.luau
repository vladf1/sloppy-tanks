--!strict
-- The renderer can ask for a skin again the first time it appears in play, and a house
-- hit just after its pieces were sent has yet to download them.
-- Keep the intact art over it until the client has completed the reveal.
local CollectionService = game:GetService("CollectionService")
local ContentProvider = game:GetService("ContentProvider")
local RunService = game:GetService("RunService")
local Config = require(game:GetService("ReplicatedStorage"):WaitForChild("Shared").Config)

local HouseSkinHandoff = {}
local DRAW_QUIET_SECONDS = 0.1
local BACKING_DEPTH = 0.16 * Config.M
local MIN_CAMERA_DISTANCE = 8

local function fetched(uri: string?): boolean
	return uri == nil or ContentProvider:GetAssetFetchStatus(uri) == Enum.AssetFetchStatus.Success
end

local function findSkins(model: Model): { MeshPart }?
	local folder = model:FindFirstChild("Skins")
	local links = folder and folder:GetChildren()
	if not links or #links ~= model:GetAttribute("SkinCount") then
		return nil
	end
	local parts = {}
	for _, link in links do
		local part = (link :: ObjectValue).Value
		if not part or not part:IsA("MeshPart") or not part.Parent then
			return nil
		end
		table.insert(parts, part)
	end
	return parts
end

local function drawn(parts: { MeshPart }, other: { string }): boolean
	for _, uri in other do
		if not fetched(uri) then
			return false
		end
	end
	local visible = #parts == 0
	for _, part in parts do
		if not part.Parent then
			continue
		end
		if part.Transparency >= 1 then
			if part:HasTag(Config.OpeningMeshTag) then
				return false
			end
		else
			visible = true
			if not fetched(part.MeshContent.Uri) or not fetched(part.TextureContent.Uri) then
				return false
			end
		end
	end
	return visible
end

local function eyePosition(): Vector3?
	local camera = workspace.CurrentCamera
	return camera and camera:GetRenderCFrame().Position
end

local function keepBacking(instance: Instance)
	if not instance:IsA("Model") then
		return
	end
	task.spawn(function()
		local readySince: number? = nil
		local parts: { MeshPart }? = nil
		local other = {} :: { string }
		local origin: Vector3? = nil
		local lastEye: Vector3? = nil
		local inset = 0
		while instance.Parent do
			RunService.PreRender:Wait()
			if not instance.Parent then
				break
			end
			local eye = eyePosition()
			if not parts then
				local count = instance:GetAttribute("DrawCount")
				local uris = instance:GetAttribute("RawAssets")
				if
					eye
					and typeof(count) == "number"
					and #instance:GetChildren() == count + 1
					and typeof(uris) == "string"
				then
					parts = findSkins(instance)
					if uris ~= "" then
						other = string.split(uris, " ")
					end
					if parts then
						-- Scaling around the eye preserves the backing's projection
						-- and puts it ahead of the overlapping replacement surfaces.
						local distance = (instance:GetPivot().Position - eye).Magnitude
						inset = BACKING_DEPTH / math.max(MIN_CAMERA_DISTANCE, distance)
						origin, lastEye = eye, eye
						instance.WorldPivot = CFrame.new(eye)
						instance:ScaleTo(1 - inset)
					end
				end
			elseif eye and origin and eye ~= lastEye then
				instance:PivotTo(CFrame.new(origin + (eye - origin) * inset))
				lastEye = eye
			end
			if parts and drawn(parts, other) then
				local now = os.clock()
				readySince = readySince or now
				if now - readySince >= DRAW_QUIET_SECONDS then
					instance:Destroy()
					return
				end
			else
				readySince = nil
			end
		end
	end)
end

function HouseSkinHandoff.init()
	local tag = Config.PackedHouseHandoffTag
	CollectionService:GetInstanceAddedSignal(tag):Connect(keepBacking)
	for _, model in CollectionService:GetTagged(tag) do
		keepBacking(model)
	end
end

return HouseSkinHandoff
