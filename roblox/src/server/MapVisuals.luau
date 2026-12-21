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
local ImageAssets = require(Shared.ImageAssets) :: { [string]: { id: number } }

local M = Config.M

local MapVisuals = {}

-- A completed map stays warm. During preparation every arena requesting
-- that map waits on the same two downloads, even if the first arena is gone.
local preparing: { [string]: { thread } | true } = {}

local function group(kind: string, mapId: string): MeshData.Group?
	local meshes = MeshData.meshesFolder()
	local module = meshes and meshes:FindFirstChild(kind .. "_" .. mapId)
	return if module then require(module :: ModuleScript) :: any else nil
end

local function prepareGroups(mapId: string, waiters: { thread })
	local started = os.clock()
	local function finish(failure: string?)
		if preparing[mapId] ~= waiters then
			return
		end
		preparing[mapId] = if failure then nil else true
		if not failure then
			print(string.format("MapVisuals: %s ready in %.1f s", mapId, os.clock() - started))
		end
		for _, waiter in waiters do
			if coroutine.status(waiter) == "suspended" then
				task.spawn(waiter, failure)
			end
		end
		-- A timed-out download can still hold this table.
		table.clear(waiters)
	end
	local timeout = task.delay(Config.OpeningSeconds, function()
		finish(`Timed out preparing {mapId}`)
	end)
	local kinds = { "Scenery", "Cover" }
	local pending = #kinds
	for _, kind in kinds do
		task.spawn(function()
			local ok, reason = xpcall(function()
				local meshes = group(kind, mapId)
				if meshes then
					MeshData.prepare(meshes)
				end
			end, debug.traceback)
			-- A delayed download must not complete a later retry.
			if preparing[mapId] ~= waiters or pending == 0 then
				return
			end
			pending -= 1
			if not ok or pending == 0 then
				pending = 0
				task.cancel(timeout)
				-- Even a cached group can finish before the first caller yields.
				task.defer(finish, if ok then nil else tostring(reason))
			end
		end)
	end
end

function MapVisuals.prepare(mapId: string)
	local active = preparing[mapId]
	if active == true then
		return
	elseif active then
		table.insert(active, coroutine.running())
	else
		local waiters = { coroutine.running() }
		preparing[mapId] = waiters
		prepareGroups(mapId, waiters)
	end
	local failure = coroutine.yield()
	if failure then
		error(failure, 0)
	end
end

function MapVisuals.ready(mapId: string): boolean
	local scenery = group("Scenery", mapId)
	local cover = group("Cover", mapId)
	return (scenery == nil or MeshData.ready(scenery)) and (cover == nil or MeshData.ready(cover))
end

-- Removes purely decorative stand-ins once the real meshes replace them, and keeps
-- collision/query volumes invisible with shadows disabled.
local function hide(container: Instance)
	for _, child in container:GetDescendants() do
		if child:IsA("BasePart") then
			if not child.CanCollide and not child.CanQuery then
				child:Destroy()
			else
				child.Transparency = 1
				child.CastShadow = false
			end
		elseif child:IsA("Decal") then
			child:Destroy()
		end
	end
end

-- Flat ground slabs and backdrop cells completely outside this reach from the arena
-- centre (metres) never cast shadows visible in gameplay.
local SCENERY_SHADOW_REACH = 110
local FLAT_SCENERY_HEIGHT = 1.0

local function sceneryCastsShadow(meshes: MeshData.Group, chunkId: number): boolean
	local box = meshes.chunks[chunkId].box
	if not box then
		return true
	end
	if box[5] <= FLAT_SCENERY_HEIGHT then
		return false
	end
	if math.abs(box[1]) - box[4] * 0.5 > SCENERY_SHADOW_REACH then
		return false
	end
	if math.abs(box[3]) - box[6] * 0.5 > SCENERY_SHADOW_REACH then
		return false
	end
	return true
end

-- Clones every piece of `model` into `parent`, anchored, placed by `place` (the
-- model's frame in the world). Returns the parts.
local function clone(
	meshes: MeshData.Group,
	model: MeshData.Model,
	place: CFrame,
	parent: Instance,
	cullSceneryShadows: boolean?,
	grains: { [number]: number }?
): { MeshPart }
	local parts = {}
	local frames = MeshData.restFrames(model)
	for index, piece in model do
		local scale = if piece.scale
			then Vector3.new(piece.scale[1], piece.scale[2], piece.scale[3])
			else Vector3.one
		for _, chunk in piece.chunks do
			local grain = grains and grains[chunk]
			local part, center = MeshData.part(meshes, grain or chunk)
			if grain and not part then
				part, center = MeshData.part(meshes, chunk)
			end
			if part then
				part.Anchored = true
				part.Size *= scale
				part.CFrame = place * frames[index] * CFrame.new(center * scale)
				if
					cullSceneryShadows
					and part.CastShadow
					and not sceneryCastsShadow(meshes, chunk)
				then
					part.CastShadow = false
				end
				-- Named by its piece, which a tree's fall moves or shows on its own; a
				-- hidden piece (a felled tree's cut) waits unseen.
				part.Name = piece.name
				if piece.hidden then
					part.Transparency = 1
					part.CastShadow = false
				end
				part.Parent = parent
				table.insert(parts, part)
			end
		end
	end
	return parts
end

-- Publishes `meshes`' shared scenery variants (trees, meadow tufts, flowers) as templates
-- plus raw placement bytes under ReplicatedStorage.SceneryClones so clients instantiate
-- them locally, avoiding replicating 12,000+ MeshParts per join and letting slower
-- devices thin decorative tufts and drop distant shadows.
local CLONE_PAGE_BYTES = 196608
local SMALL_VARIANT_HEIGHT = 2.0
local cloneVersion = 0

local function publishClones(mapId: string, meshes: MeshData.Group)
	local existing = ReplicatedStorage:FindFirstChild("SceneryClones")
	if existing then
		-- ClientScenery lives beside Arena. Its trees and tufts depend only on
		-- the map and the client's quality tier, which it tracks across rounds.
		if
			existing:GetAttribute("MapId") == mapId
			and existing:GetAttribute("Version") == cloneVersion
		then
			return
		end
		existing:Destroy()
	end
	local instances = meshes.instances
	if not instances or #instances == 0 then
		return
	end
	cloneVersion += 1
	local root = Instance.new("Folder")
	root.Name = "SceneryClones"
	root:SetAttribute("MapId", mapId)
	root:SetAttribute("Version", cloneVersion)
	root:SetAttribute("VariantCount", #instances)
	for index, variant in instances do
		local holder = Instance.new("Folder")
		holder.Name = string.format("V%03d", index)
		local maxHeight = 0
		for k, chunkId in variant.chunks do
			local entry = meshes.chunks[chunkId]
			if entry and entry.box then
				maxHeight = math.max(maxHeight, entry.box[5])
			end
			local part, center = MeshData.part(meshes, chunkId)
			if part then
				part.Name = "C" .. k
				part.Anchored = true
				part:SetAttribute("Center", center)
				part.Parent = holder
			end
		end
		holder:SetAttribute("ChunkCount", #variant.chunks)
		holder:SetAttribute("Small", maxHeight > 0 and maxHeight < SMALL_VARIANT_HEIGHT)
		local raw = MeshData.chunkBytes(meshes, variant.placements)
		local total = buffer.len(raw)
		local pages = math.max(1, math.ceil(total / CLONE_PAGE_BYTES))
		holder:SetAttribute("PageCount", pages)
		holder:SetAttribute("ByteLength", total)
		for page = 1, pages do
			local offset = (page - 1) * CLONE_PAGE_BYTES
			local count = math.min(CLONE_PAGE_BYTES, total - offset)
			holder:SetAttribute("P" .. page, buffer.readstring(raw, offset, count))
		end
		holder.Parent = root
	end
	root.Parent = ReplicatedStorage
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

-- The web ground shader mirrors its packed dirt every 3.3 metres. One shared
-- detail tile restores that scale on the soil alone. Align the top projections
-- in world space since each terrain cell has a different bounding box.
local function quarryGrit(folder: Folder)
	local soil = {}
	for name, image in ImageAssets do
		if string.match(name, "^ground_Quarry_%d+$") then
			soil[`rbxassetid://{image.id}`] = true
		end
	end
	local period = 6.6 * M
	for _, part in folder:GetChildren() do
		if part:IsA("MeshPart") and soil[part.TextureID] then
			local corner = part.Position - part.Size / 2
			local grit = Instance.new("Texture")
			grit.Name = "QuarryGrit"
			grit.Face = Enum.NormalId.Top
			grit.Texture = `rbxassetid://{ImageAssets.quarry_grit.id}`
			grit.StudsPerTileU = period
			grit.StudsPerTileV = period
			grit.OffsetStudsU = corner.X % period
			grit.OffsetStudsV = corner.Z % period
			grit.Transparency = 0.63
			grit.Parent = part
		end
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
		clone(meshes, model, CFrame.identity, folder, true)
	end
	publishClones(mapId, meshes)
	parent:SetAttribute(
		"SceneryVersion",
		if meshes.instances and #meshes.instances > 0 then cloneVersion else 0
	)
	if mapId == "Quarry" then
		quarryGrit(folder)
	end
	paintLabels(meshes.labels or {}, folder)
	folder.Parent = parent
	hide(ground)
	return true
end

-- Cover_Village.glb: each repeated timber shape has six authored grains.
-- Keys are representative c<id> chunks, values the members using that grain.
-- Group only WoodPlanks with identical bounds, positions, normals and indices.
-- Match vertex RGB and mean shade, keeping boards and wall patterns distinct.
-- A fresh export uses its own chunks until the palette is verified again.
local VILLAGE_COVER_HASH = "2ec60958a931ecce"
local villageGrains: { [number]: number } = {}
do
	local variants = {
		-- Posts, 0.32 × 2.8 × 0.9 m
		[85] = { 109, 253, 276, 299 },
		[149] = { 65, 97, 115, 121, 126, 144, 161, 167, 219, 237, 242, 305 },
		[168] = { 79, 84, 138, 231, 236 },
		[225] = { 72, 96, 114, 127, 139, 162, 208, 213, 247, 260, 282, 287, 293 },
		[277] = { 156, 259, 294, 300 },
		[306] = { 71, 91, 102, 133, 150, 155, 207, 220, 248, 265, 271, 288 },
		-- Posts, 0.9 × 2.8 × 0.9 m
		[254] = { 86 },
		[266] = { 128 },
		-- Beams, 2.3467 × 0.645 × 0.66 m
		[95] = { 137 },
		[136] = { 235, 275 },
		[232] = { 134, 272 },
		[273] = { 93, 135, 233 },
		[274] = { 94, 234 },
		-- Beams, 2.7577 × 0.645 × 0.66 m
		[98] = { 140 },
		[101] = { 90, 132, 143, 241, 281 },
		[229] = { 88, 99, 131, 142, 240, 269, 280 },
		[230] = { 100, 270 },
		[238] = { 87, 129, 227, 267, 278 },
		[239] = { 89, 130, 141, 228, 268, 279 },
		-- Beams, 3.04 × 0.645 × 0.66 m
		[151] = { 145, 157, 163, 283, 289, 295, 301 },
		[152] = { 146, 158, 164, 284, 296, 302 },
		[154] = { 148, 160, 286, 292, 298 },
		[165] = { 147, 285, 291 },
		[166] = { 304 },
		[303] = { 153, 159, 290, 297 },
		-- Beams, 3.445 × 0.645 × 0.66 m
		[69] = { 112, 124, 206, 217, 246, 257 },
		[125] = { 83, 258 },
		[203] = { 67, 80, 110, 122, 215, 243, 255 },
		[204] = { 68, 82, 244, 256 },
		[205] = { 70, 113, 218, 245 },
		[216] = { 81, 111, 123 },
		-- Beams, 3.856 × 0.645 × 0.66 m
		[107] = { 78, 211, 263 },
		[118] = { 61, 76, 106, 222, 250 },
		[221] = { 105, 117, 209, 249, 261 },
		[251] = { 63, 77, 212, 223, 264 },
		[252] = { 64, 108, 120, 224 },
		[262] = { 62, 75, 119, 210 },
	}
	for grain, members in variants do
		for _, member in members do
			villageGrains[member] = grain
		end
	end
end

-- Dresses cover `coverId` (its model built and placed) in the original's model and
-- hides its stand-in parts. When `keepStandIns` is true (destructible non-structure
-- covers whose stand-in blocks fly off as debris on destruction), decorative stand-ins
-- stay hidden with their original CastShadow saved in `ShownShadow` rather than being
-- destroyed. Returns false, changing nothing, until the meshes are ready.
function MapVisuals.dressCover(
	mapId: string,
	coverId: number,
	model: Model,
	keepStandIns: boolean?
): boolean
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
	local grains = if mapId == "Village" and meshes.hash == VILLAGE_COVER_HASH
		then villageGrains
		else nil
	local parts = clone(meshes, coverModel, CFrame.identity, model, nil, grains)
	-- An empty model is a fixed cover, which the scenery draws (the exporter's
	-- `fixed_covers`).
	if #parts == 0 and #coverModel > 0 then
		return false
	end
	for _, part in standIns do
		if not keepStandIns and not part.CanCollide and not part.CanQuery then
			part:Destroy()
		else
			if keepStandIns then
				part:SetAttribute("ShownShadow", part.CastShadow)
			end
			part.Transparency = 1
			part.CastShadow = false
		end
	end
	for _, part in parts do
		part.CollisionGroup = "Cover"
	end
	return true
end

-- Timber posts and stumps torn apart (Meshes/Timber), shared by every wall of their size:
-- loaded once a map with timber walls is ready, as a wall tears only once the battle is
-- on.
local function timber(): MeshData.Group?
	local meshes = MeshData.meshesFolder()
	local module = meshes and meshes:FindFirstChild("Timber")
	return if module then require(module :: ModuleScript) :: any else nil
end

-- Builds the torn timber's meshes; yields.
function MapVisuals.prepareTimber()
	local meshes = timber()
	if meshes then
		MeshData.prepare(meshes)
	end
end

-- The torn timber model `name` placed at `place` (its member's middle) in `parent`, its
-- parts named `partName`; nil, placing nothing, until the meshes are ready.
function MapVisuals.placeTorn(
	name: string,
	place: CFrame,
	parent: Instance,
	partName: string
): { MeshPart }?
	local meshes = timber()
	local model = meshes and meshes.models[name]
	if not meshes or not model or not MeshData.ready(meshes) then
		return nil
	end
	local parts = clone(meshes, model, place, parent)
	for _, part in parts do
		part.Name = partName
		part.CollisionGroup = "Cover"
	end
	return parts
end

-- The pickups' drops (Meshes/Pickups): built once with the first map, small enough
-- to build alongside it.
local function pickups(): MeshData.Group?
	local meshes = MeshData.meshesFolder()
	local module = meshes and meshes:FindFirstChild("Pickups")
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
		part.CastShadow = false
		part:SetAttribute("StandIn", true)
	end
	return true
end

return MapVisuals
