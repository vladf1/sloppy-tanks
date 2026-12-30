--!strict
-- A house's first hit swaps its intact art for its pieces, which this client may not
-- have fetched yet, and the renderer can ask for a skin again the first time it appears
-- in play. Keep the intact art up here until every piece can draw: only this client
-- knows when that is, so the server sets no time for it.
local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")
local Config = require(game:GetService("ReplicatedStorage"):WaitForChild("Shared").Config)
local HungFiles = require(script.Parent.HungFiles)

local HouseSkinHandoff = {}
local DRAW_QUIET_SECONDS = 0.1
local BACKING_DEPTH = 0.16 * Config.M
local MIN_CAMERA_DISTANCE = 8
-- A gap shows in a standing house but not in a heap. A house that has come down gives
-- way to its rubble once this share of it can draw.
local RUBBLE_SHARE = 0.9

local function settled(part: MeshPart, uri: string?): boolean
	if HungFiles.settled(uri) then
		return true
	end
	HungFiles.chase(part)
	return false
end

-- The house a hit has opened: its cover's model and, by file, the pieces whose files
-- the server listed.
type Opened = { cover: Instance?, pieces: { [string]: MeshPart } }

local function findPieces(backing: Instance, uris: string): Opened
	local listed: { [string]: boolean } = {}
	for _, uri in string.split(uris, " ") do
		listed[uri] = true
	end
	local opened: Opened = { cover = nil, pieces = {} }
	local arena = backing.Parent
	if uris == "" or not arena then
		return opened
	end
	local id = backing:GetAttribute("CoverId")
	-- A broken piece may already have moved from its house into the debris.
	for _, child in arena:GetDescendants() do
		if child == backing or child:IsDescendantOf(backing) then
			continue
		end
		if child:IsA("MeshPart") then
			local wanted = false
			for _, uri in { child.MeshContent.Uri or "", child.TextureContent.Uri or "" } do
				if listed[uri] and not opened.pieces[uri] then
					opened.pieces[uri] = child
					wanted = true
				end
			end
			if wanted then
				HungFiles.chase(child)
			end
		elseif child:IsA("Model") and id ~= nil and child:GetAttribute("CoverId") == id then
			opened.cover = child
		end
	end
	return opened
end

local function piecesReady(opened: Opened): boolean
	local ready, count = 0, 0
	for uri, piece in opened.pieces do
		-- A piece that has left the field leaves nothing to wait for.
		if piece.Parent then
			count += 1
			if settled(piece, uri) then
				ready += 1
			end
		end
	end
	local standing = opened.cover ~= nil and opened.cover.Parent ~= nil
	return ready >= (if standing then count else count * RUBBLE_SHARE)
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

local function drawn(parts: { MeshPart }, opened: Opened): boolean
	if not piecesReady(opened) then
		return false
	end
	-- A house without packed skins has only its bodies to wait for.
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
			if
				not settled(part, part.MeshContent.Uri)
				or not settled(part, part.TextureContent.Uri)
			then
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
		local opened: Opened? = nil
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
					opened = opened or findPieces(instance, uris)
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
			if parts and opened and drawn(parts, opened) then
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
