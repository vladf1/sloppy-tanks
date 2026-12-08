--!strict
-- The original's look for each map: its scenery (ground, roads, valley, backdrops,
-- spawn pads) and its cover, baked from the Rust models into Meshes/Scenery_<map> and
-- Meshes/Cover_<map>. The server builds a map's meshes once (`prepare`, yielding) as
-- data-model content that replicates to clients; afterwards `placeScenery` and
-- `dressCover` clone them without yielding. The port's own ground and cover parts stay
-- for collision and hit tests, hidden once the original's stand in for them.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TextService = game:GetService("TextService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local MeshData = require(Shared.MeshData)

local M = Config.M

local MapVisuals = {}

local preparing: { [string]: boolean } = {}

local function group(kind: string, mapId: string): MeshData.Group?
	local module = Shared.Meshes:FindFirstChild(kind .. "_" .. mapId)
	return if module then require(module :: ModuleScript) :: any else nil
end

-- Builds `mapId`'s scenery and cover meshes; yields. Calls made while another
-- preparation of the same map runs return at once.
function MapVisuals.prepare(mapId: string)
	if preparing[mapId] then
		return
	end
	preparing[mapId] = true
	local started = os.clock()
	-- Both groups at once: each waits mostly on its model's download, so the map is
	-- ready when the slower one is rather than after the two in turn.
	local waiter = coroutine.running()
	local groups = {}
	for _, kind in { "Scenery", "Cover" } do
		local meshes = group(kind, mapId)
		if meshes then
			table.insert(groups, meshes)
		end
	end
	local pending = #groups
	for _, meshes in groups do
		task.spawn(function()
			MeshData.prepare(meshes)
			pending -= 1
			if pending == 0 then
				-- Deferred: it runs once this thread has yielded below, even when the
				-- last group finished without yielding.
				task.defer(waiter)
			end
		end)
	end
	if #groups > 0 then
		coroutine.yield()
	end
	print(string.format("MapVisuals: %s ready in %.1f s", mapId, os.clock() - started))
end

function MapVisuals.ready(mapId: string): boolean
	local scenery = group("Scenery", mapId)
	local cover = group("Cover", mapId)
	return (scenery == nil or MeshData.ready(scenery)) and (cover == nil or MeshData.ready(cover))
end

local function hide(container: Instance)
	for _, child in container:GetDescendants() do
		if child:IsA("BasePart") or child:IsA("Decal") then
			(child :: any).Transparency = 1
		end
	end
end

-- Clones every piece of `model` into `parent`, anchored, placed by `place` (the
-- model's frame in the world). Returns the parts.
local function clone(
	meshes: MeshData.Group,
	model: MeshData.Model,
	place: CFrame,
	parent: Instance
): { MeshPart }
	local parts = {}
	local frames = MeshData.restFrames(model)
	for index, piece in model do
		local scale = if piece.scale
			then Vector3.new(piece.scale[1], piece.scale[2], piece.scale[3])
			else Vector3.one
		for _, chunk in piece.chunks do
			local part, center = MeshData.part(meshes, chunk)
			if part then
				part.Anchored = true
				part.Size *= scale
				part.CFrame = place * frames[index] * CFrame.new(center * scale)
				-- Named by its piece, which a tree's fall moves or shows on its own; a
				-- hidden piece (a felled tree's cut) waits unseen.
				part.Name = piece.name
				if piece.hidden then
					part.Transparency = 1
				end
				part.Parent = parent
				table.insert(parts, part)
			end
		end
	end
	return parts
end

-- Clones `meshes`' shared variants (the forests' trees, the meadows' tufts and flowers)
-- into `parent` at each of their placements: turned, scaled along the variant's own
-- axes and tinted per chunk as the tree or tuft they stand in for.
local function placeClones(meshes: MeshData.Group, parent: Instance)
	for _, variant in meshes.instances or {} do
		for _, placement in MeshData.placements(meshes, variant.placements) do
			for k, chunk in variant.chunks do
				local part, center = MeshData.part(meshes, chunk)
				if part then
					part.Anchored = true
					part.Size *= placement.scale
					part.CFrame = placement.cframe * CFrame.new(center * placement.scale)
					part.Color = placement.colors[k]
					part.Parent = parent
				end
			end
		end
	end
end

-- A label's canvas row (pixels), stretched over its plane as the original's sheet row
-- is; the canvas's "900 <px> sans-serif" as Roblox's Arial-metric bold; and the
-- thickness of the invisible part that carries it (metres).
local LABEL_ROW = Vector2.new(1024, 256)
local LABEL_FONT = Enum.Font.ArimoBold
local LABEL_THICKNESS = 0.02
-- Roblox's largest TextSize; a bigger canvas font shrinks the whole canvas instead.
local MAX_TEXT_SIZE = 100
-- A Top-face SurfaceGui lays its canvas's X along the part's Z, reading the right
-- way up from above once the part is turned a quarter back.
local LABEL_TURN = CFrame.Angles(0, -math.pi / 2, 0)

-- Paints `labels` as text lying on the ground, each on an invisible part whose top
-- face is the label's plane. Text wider than the canvas's widest run is condensed, as
-- `fillText`'s maxWidth does, by widening the canvas the face shows.
local function paintLabels(labels: { MeshData.Label }, parent: Instance)
	for _, label in labels do
		local part = Instance.new("Part")
		part.Name = "Label"
		part.Anchored = true
		part.CanCollide = false
		part.CanQuery = false
		part.CanTouch = false
		part.CastShadow = false
		part.Transparency = 1
		part.Size = Vector3.new(label.depth * M, LABEL_THICKNESS * M, label.width * M)
		local center = label.center
		part.CFrame = CFrame.new(
			center[1] * M,
			(center[2] - LABEL_THICKNESS / 2) * M,
			center[3] * M
		) * CFrame.Angles(0, label.yaw, 0) * LABEL_TURN
		local shrink = math.min(1, MAX_TEXT_SIZE / label.fontPx)
		local fontSize = label.fontPx * shrink
		local run = TextService:GetTextSize(
			label.text,
			fontSize,
			LABEL_FONT,
			Vector2.new(math.huge, math.huge)
		).X
		local gui = Instance.new("SurfaceGui")
		gui.Face = Enum.NormalId.Top
		gui.SizingMode = Enum.SurfaceGuiSizingMode.FixedSize
		gui.CanvasSize = LABEL_ROW
			* shrink
			* Vector2.new(math.max(1, run / (label.maxWidth * shrink)), 1)
		gui.LightInfluence = 1
		local text = Instance.new("TextLabel")
		text.BackgroundTransparency = 1
		text.Size = UDim2.fromScale(1, 1)
		text.Font = LABEL_FONT
		text.TextSize = fontSize
		text.TextColor3 = Color3.fromRGB(
			bit32.extract(label.color, 16, 8),
			bit32.extract(label.color, 8, 8),
			bit32.extract(label.color, 0, 8)
		)
		text.Text = label.text
		text.Parent = gui
		gui.Parent = part
		part.Parent = parent
	end
end

-- Puts the map's scenery into `parent` and hides the port's own ground drawing in
-- `ground`. Returns false, changing nothing, until the meshes are ready.
function MapVisuals.placeScenery(mapId: string, parent: Instance, ground: Instance): boolean
	local meshes = group("Scenery", mapId)
	if not meshes or not MapVisuals.ready(mapId) or parent:FindFirstChild("Scenery") then
		return false
	end
	local folder = Instance.new("Folder")
	folder.Name = "Scenery"
	for _, model in meshes.models do
		clone(meshes, model, CFrame.identity, folder)
	end
	placeClones(meshes, folder)
	paintLabels(meshes.labels or {}, folder)
	folder.Parent = parent
	hide(ground)
	return true
end

-- Dresses cover `coverId` (its model built and placed) in the original's model and
-- hides its stand-in parts. Returns false, changing nothing, until the meshes are ready.
function MapVisuals.dressCover(mapId: string, coverId: number, model: Model): boolean
	local meshes = group("Cover", mapId)
	local coverModel = meshes and meshes.models[coverId]
	if
		not meshes
		or not coverModel
		or not MapVisuals.ready(mapId)
		or model:GetAttribute("Dressed")
	then
		return false
	end
	model:SetAttribute("Dressed", true)
	local standIns = {}
	for _, child in model:GetDescendants() do
		if child:IsA("BasePart") then
			table.insert(standIns, child)
		end
	end
	local parts = clone(meshes, coverModel, CFrame.identity, model)
	-- An empty model is a fixed cover, which the scenery draws (the exporter's
	-- `fixed_covers`).
	if #parts == 0 and #coverModel > 0 then
		return false
	end
	for _, part in standIns do
		part.Transparency = 1
	end
	for _, part in parts do
		part.CollisionGroup = "Cover"
	end
	return true
end

-- The pickups' drops (Meshes/Pickups): built once with the first map, small enough
-- to build alongside it.
local function pickups(): MeshData.Group?
	local module = Shared.Meshes:FindFirstChild("Pickups")
	return if module then require(module :: ModuleScript) :: any else nil
end

-- Builds the pickups' meshes; yields.
function MapVisuals.preparePickups()
	local meshes = pickups()
	if meshes then
		MeshData.prepare(meshes)
	end
end

-- Dresses a supply drop of `kind` (its stand-in model placed at `place`, standing on
-- the ground) in the original's pallet and load, hiding the stand-ins. Returns false,
-- changing nothing, until the meshes are ready.
function MapVisuals.dressPickup(kind: string, model: Model, place: CFrame): boolean
	local meshes = pickups()
	local drop = meshes and meshes.models[kind]
	if not meshes or not drop or not MeshData.ready(meshes) or model:GetAttribute("Dressed") then
		return false
	end
	local standIns = {}
	for _, child in model:GetDescendants() do
		if child:IsA("BasePart") then
			table.insert(standIns, child)
		end
	end
	if #clone(meshes, drop, place, model) == 0 then
		return false
	end
	model:SetAttribute("Dressed", true)
	for _, part in standIns do
		part.Transparency = 1
		part:SetAttribute("StandIn", true)
	end
	return true
end

return MapVisuals
