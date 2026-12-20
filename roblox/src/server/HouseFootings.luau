--!strict
-- Exact draw meshes for packed house pieces. A partial rig must never replace
-- the ordinary body meshes, even when a strike races the model download.
local InsertService = game:GetService("InsertService")
local RunService = game:GetService("RunService")
local ServerStorage = game:GetService("ServerStorage")
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Config = require(Shared.Config)
local M = Config.M
local NativeMaterials = require(Shared.NativeMaterials)
local MeshData = require(Shared.MeshData)
local ModelAssets = require(Shared.ModelAssets) :: { [string]: { id: number, hash: string } }

local HouseFootings = {}
export type Rig = {
	parts: { MeshPart },
	bones: { [number]: { Bone } },
	sources: { [number]: boolean },
	motion: { [number]: { [number]: Bone } }?,
	hybrid: boolean,
}
type Batch = { chunk: number, bodies: { number }, sources: { number } }
type Chunk = { box: { number }, material: string?, image: number?, seeThrough: boolean? }
type Chunks = { Chunk }
type Index = {
	hash: string,
	sourceHash: string,
	chunks: Chunks,
	models: { [number]: { Batch } },
}
type Pack = "Footings" | "HouseSkins" | "HouseHybrid"
type House = { parts: { MeshPart }, sources: { [number]: boolean }, pack: Pack }
type Houses = { [number]: House }
local cache: { [string]: { waiting: { thread }?, houses: Houses? } } = {}
local packedByMap: { [string]: Houses } = {}
local loading: { [string]: number } = {}

local function forMap(name: string, prefix: string): boolean
	return name:sub(1, #prefix) == prefix and name:sub(#prefix + 1):match("^%d%d$") ~= nil
end

-- The experiment can only replace house art in a disposable local place.
local function experimentalPack(): Pack?
	if
		game.PlaceId ~= 0
		or not RunService:IsStudio()
		or workspace:GetAttribute("TestPackedHouses") ~= true
	then
		return nil
	end
	return if workspace:GetAttribute("TestHybridHouses") == true
		then "HouseHybrid"
		else "HouseSkins"
end

function HouseFootings.hasPacked(mapId: string): boolean
	local pack = experimentalPack()
	if not pack then
		return false
	end
	local prefix = pack .. "_" .. mapId .. "_"
	for name in ModelAssets do
		if forMap(name, prefix) then
			return true
		end
	end
	return false
end

-- Body bounds are rounded to four decimals in metres. Imported skin bounds
-- and pivots are single precision.
local TOLERANCE = 0.001
local function center(box: { number }): Vector3
	return Vector3.new(box[1], box[2], box[3])
end

local function scaled(cf: CFrame): CFrame
	return cf.Rotation + cf.Position * M
end

local function bindMesh(
	part: MeshPart,
	root: Bone,
	batch: Batch,
	entry: Chunk,
	chunks: Chunks,
	sources: { [number]: boolean },
	moving: boolean
)
	local id, box = batch.chunk, entry.box
	local uri = part.MeshContent.Uri
	assert(uri and uri:match("^rbxassetid://[1-9]%d*$"), `invalid mesh {id}`)
	local size = Vector3.new(box[4], box[5], box[6])
	assert(
		(part.Size - size).Magnitude < TOLERANCE
			and (part.CFrame.Position - center(box)).Magnitude < TOLERANCE,
		`wrong bounds {id}`
	)
	-- The importer hangs every unweighted root on a shared Part.
	-- Keep its bind frame relative to this mesh before separating it.
	local bind = root.WorldCFrame
	assert(bind.Position.Magnitude < TOLERANCE, `wrong root {id}`)
	local joints = root:GetChildren()
	assert(
		#joints == #batch.bodies and #joints == #batch.sources and #joints > 0,
		`wrong joint count {id}`
	)
	local slots: { [string]: number } = {}
	for i, body in batch.bodies do
		local source = batch.sources[i]
		local chunk = chunks[source]
		assert(
			body >= 0
				and body % 1 == 0
				and chunk
				and not sources[source]
				and chunk.material == entry.material
				and chunk.image == entry.image
				and (chunk.seeThrough == true) == (entry.seeThrough == true),
			`wrong source {source}`
		)
		sources[source] = true
		slots[`b{id}_{if moving then i else body}`] = i
	end
	for _, joint in joints do
		local slot = slots[joint.Name]
		assert(
			slot and joint:IsA("Bone") and joint.Archivable and #joint:GetChildren() == 0,
			`invalid joint {joint.Name}`
		)
		slots[joint.Name] = nil
		local body, source = batch.bodies[slot], batch.sources[slot]
		local pivot = if body == 0 then Vector3.zero else center(chunks[source].box)
		joint:SetAttribute("PackedBody", body)
		joint:SetAttribute("PackedSource", source)
		assert(
			((bind * joint.CFrame).Position - pivot).Magnitude < TOLERANCE,
			`wrong pivot {joint.Name}`
		)
		joint.CFrame = scaled(joint.CFrame)
	end
	part:ClearAllChildren()
	root.CFrame = scaled(part.CFrame:ToObjectSpace(bind))
	part.Size *= M
	root.Parent = part
	part.CFrame = CFrame.new(part.CFrame.Position * M)
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CollisionGroup = "Cover"
	part.TextureID = ""
	if entry.image then
		part.TextureContent = assert(MeshData.image(entry.image), "missing house texture")
	end
	part.MaterialVariant = ""
	part.Material = NativeMaterials.material(entry.material)
	part.Transparency = if entry.seeThrough then Config.MeshCutoutTransparency else 0
	part.Color = Color3.new(1, 1, 1)
	part.CastShadow = not entry.seeThrough
	if moving then
		part:SetAttribute("PackedHouseSkin", true)
	end
	part:AddTag(Config.OpeningMeshTag)
end

type Body = {
	chunks: { number },
	stub: boolean?,
	brick: boolean?,
	glass: boolean?,
	roof: boolean?,
	sheet: boolean?,
	floor: boolean?,
}
type Ruins = { [number]: { ruin: { number }, bodies: { Body } } }

local function packsBody(pack: Pack, info: Body): boolean
	-- The remaining movers still use their original individual materials
	-- and transparency during release and retirement.
	return pack == "HouseSkins"
		or info.stub == true
		or info.brick == true
		or info.glass == true
		or (
			pack == "HouseHybrid"
			and info.roof == true
			and (info.sheet == true or info.floor == true)
		)
end

local function templates(
	model: Model,
	index: Index,
	chunks: Chunks,
	ruins: Ruins,
	pack: Pack
): Houses
	local moving = pack ~= "Footings"
	local parts: { [string]: MeshPart } = {}
	local roots: { [string]: Bone } = {}
	local count = 0
	for _, object in model:GetDescendants() do
		if object:IsA("MeshPart") then
			assert(not parts[object.Name], "duplicate mesh")
			parts[object.Name] = object
			count += 1
		elseif object:IsA("Bone") and object.Parent and object.Parent:IsA("Part") then
			assert(not roots[object.Name], "duplicate skeleton")
			roots[object.Name] = object
		end
	end
	assert(count == #index.chunks, "wrong mesh count")
	local houses: Houses = {}
	for cover, batches in index.models do
		assert(#batches > 0, "empty house rig")
		local house: House = { parts = {}, sources = {}, pack = pack }
		local ruin = assert(ruins[cover], `wrong cover {cover}`)
		local packed = {}
		for _, batch in batches do
			local id = batch.chunk
			local part, root = parts["c" .. id], roots["r" .. id]
			assert(part and root and part.Archivable and root.Archivable, `missing rig {id}`)
			parts["c" .. id], roots["r" .. id] = nil, nil
			-- A stale partial sync must never replace just part of a body.
			for i, body in batch.bodies do
				local source = batch.sources[i]
				if body == 0 then
					assert(table.find(ruin.ruin, source), `unrelated floor {source}`)
				else
					local info = ruin.bodies[body]
					assert(info and packsBody(pack, info), `moving body {body}`)
					assert(table.find(info.chunks, source), `unrelated source {source}`)
					packed[body] = true
				end
			end
			bindMesh(part, root, batch, index.chunks[id], chunks, house.sources, moving)
			table.insert(house.parts, part)
		end
		if moving then
			for body, info in ruin.bodies do
				if packsBody(pack, info) then
					assert(packed[body], `missing packed body {body}`)
				end
			end
			for _, source in ruin.ruin do
				assert(house.sources[source], `missing packed floor {source}`)
			end
		end
		for body in packed do
			for _, source in ruin.bodies[body].chunks do
				assert(house.sources[source], `incomplete body {body}`)
			end
		end
		houses[cover] = house
	end
	assert(not next(parts) and not next(roots), "unmapped rig")
	-- Leave all templates in the disposable model until every rig checks out.
	for _, house in houses do
		for _, part in house.parts do
			part.Parent = nil
		end
	end
	return houses
end

local function load(name: string, mapId: string, sourceHash: string, pack: Pack): Houses?
	local upload = assert(ModelAssets[name], "missing house upload")
	local model: Model?
	local ok, result = pcall(function()
		local indexes = ServerStorage:FindFirstChild("MeshIndexes")
		local module = indexes and indexes:FindFirstChild(name)
		local source = indexes and indexes:FindFirstChild("Bodies_" .. mapId)
		if
			not (module and module:IsA("ModuleScript") and source and source:IsA("ModuleScript"))
		then
			return nil
		end
		local index: Index = require(module)
		local bodies: { hash: string, chunks: Chunks } = require(source)
		if
			upload.hash ~= index.hash
			or index.sourceHash ~= sourceHash
			or bodies.hash ~= sourceHash
		then
			return nil
		end
		local ruins = indexes and indexes:FindFirstChild("Ruins_" .. mapId)
		if not ruins or not ruins:IsA("ModuleScript") then
			return nil
		end
		local loaded = InsertService:LoadAsset(upload.id)
		model = loaded
		return templates(loaded, index, bodies.chunks, require(ruins) :: Ruins, pack)
	end)
	if model then
		model:Destroy()
	end
	if not ok then
		warn(`HouseFootings: skipping {name}: {result}`)
		return nil
	end
	return result
end

function HouseFootings.preparePacked(mapId: string, sourceHash: string)
	local pack = experimentalPack()
	if not pack or packedByMap[mapId] then
		return
	end
	packedByMap[mapId] = {}
	local prefix = pack .. "_" .. mapId .. "_"
	local names = {}
	for name in ModelAssets do
		if forMap(name, prefix) then
			table.insert(names, name)
		end
	end
	local staged: Houses = {}
	local failed = false
	loading[mapId] = #names
	for _, name in names do
		task.spawn(function()
			local started = os.clock()
			local imported = load(name, mapId, sourceHash, pack)
			if imported then
				local count = 0
				for coverId, house in imported do
					if staged[coverId] then
						failed = true
						for _, part in house.parts do
							part:Destroy()
						end
					else
						staged[coverId] = house
						count += 1
					end
				end
				print(
					string.format(
						"HouseFootings: %s ready, %d houses in %.2f s",
						name,
						count,
						os.clock() - started
					)
				)
			else
				failed = true
			end
			loading[mapId] -= 1
			if loading[mapId] == 0 then
				-- A late or stale shard cannot leave an arena half packed.
				if failed then
					for _, house in staged do
						for _, part in house.parts do
							part:Destroy()
						end
					end
				else
					packedByMap[mapId] = staged
				end
			end
		end)
	end
end

function HouseFootings.packedReady(mapId: string): boolean
	local houses = packedByMap[mapId]
	return houses ~= nil and next(houses) ~= nil
end

function HouseFootings.pending(mapId: string): boolean
	return (loading[mapId] or 0) > 0
end

function HouseFootings.prepare(mapId: string, sourceHash: string?)
	local name = "Footings_" .. mapId
	if not sourceHash then
		return
	end
	HouseFootings.preparePacked(mapId, sourceHash)
	if not ModelAssets[name] then
		return
	end
	local found = cache[mapId]
	if found then
		if found.waiting then
			table.insert(found.waiting, coroutine.running())
			coroutine.yield()
		end
		return
	end
	local waiting: { thread } = {}
	cache[mapId] = { waiting = waiting }
	cache[mapId] = { houses = load(name, mapId, sourceHash, "Footings") }
	for _, thread in waiting do
		task.spawn(thread)
	end
end

function HouseFootings.clone(
	mapId: string,
	coverId: number,
	frame: CFrame,
	allowMoving: boolean?
): Rig?
	local found = cache[mapId]
	local packed = if allowMoving ~= false then packedByMap[mapId] else nil
	local house = (packed and packed[coverId]) or (found and found.houses and found.houses[coverId])
	if not house then
		return nil
	end
	local motion: { [number]: { [number]: Bone } }? = if house.pack ~= "Footings" then {} else nil
	local rig: Rig = {
		parts = {},
		bones = {},
		sources = table.clone(house.sources),
		motion = motion,
		hybrid = house.pack == "HouseHybrid",
	}
	for _, template in house.parts do
		local part = template:Clone()
		part.CFrame = frame * template.CFrame
		table.insert(rig.parts, part)
		local root = part:GetChildren()[1]
		for _, joint in root:GetChildren() do
			local bone = joint :: Bone
			local body = bone:GetAttribute("PackedBody") :: number
			local bones = rig.bones[body] or {}
			table.insert(bones, bone)
			rig.bones[body] = bones
			if motion and body > 0 then
				local sources = motion[body] or {}
				sources[bone:GetAttribute("PackedSource") :: number] = bone
				motion[body] = sources
			end
		end
	end
	return rig
end

return HouseFootings
