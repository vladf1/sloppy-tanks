--!strict
-- Optional skins for stationary house pieces. A partial rig must never replace
-- the ordinary body meshes, even when a strike races the model download.
local InsertService = game:GetService("InsertService")
local ServerStorage = game:GetService("ServerStorage")
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Config = require(Shared.Config)
local M = Config.M
local NativeMaterials = require(Shared.NativeMaterials)
local ModelAssets = require(Shared.ModelAssets) :: { [string]: { id: number, hash: string } }

local HouseFootings = {}
export type Rig = {
	parts: { MeshPart },
	bones: { [number]: { Bone } },
	sources: { [number]: boolean },
}
type Batch = { chunk: number, bodies: { number }, sources: { number } }
type Chunk = { box: { number }, material: string? }
type Chunks = { Chunk }
type Index = {
	hash: string,
	sourceHash: string,
	chunks: Chunks,
	models: { [number]: { Batch } },
}
type House = { parts: { MeshPart }, sources: { [number]: boolean } }
type Houses = { [number]: House }
local cache: { [string]: { waiting: { thread }?, houses: Houses? } } = {}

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
	sources: { [number]: boolean }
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
	local expected: { [string]: Vector3 } = {}
	for i, body in batch.bodies do
		local source = batch.sources[i]
		local chunk = chunks[source]
		assert(
			body >= 0 and body % 1 == 0 and not sources[source] and chunk.material == entry.material,
			`wrong source {source}`
		)
		sources[source] = true
		expected[`b{id}_{body}`] = if body == 0 then Vector3.zero else center(chunk.box)
	end
	for _, joint in joints do
		local pivot = expected[joint.Name]
		assert(
			pivot and joint:IsA("Bone") and joint.Archivable and #joint:GetChildren() == 0,
			`invalid joint {joint.Name}`
		)
		expected[joint.Name] = nil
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
	part.MaterialVariant = ""
	part.Material = NativeMaterials.material(entry.material)
	part.Transparency = 0
	part.Color = Color3.new(1, 1, 1)
	part.CastShadow = true
	part:AddTag(Config.OpeningMeshTag)
end

type Ruins = {
	[number]: {
		ruin: { number },
		bodies: { { chunks: { number }, stub: boolean?, brick: boolean?, glass: boolean? } },
	},
}

local function templates(model: Model, index: Index, chunks: Chunks, ruins: Ruins): Houses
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
		local house: House = { parts = {}, sources = {} }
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
					assert(info and (info.stub or info.brick or info.glass), `moving body {body}`)
					assert(table.find(info.chunks, source), `unrelated source {source}`)
					packed[body] = true
				end
			end
			bindMesh(part, root, batch, index.chunks[id], chunks, house.sources)
			table.insert(house.parts, part)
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

function HouseFootings.prepare(mapId: string, sourceHash: string?)
	local name = "Footings_" .. mapId
	local upload = ModelAssets[name]
	if not upload or not sourceHash then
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
		return templates(loaded, index, bodies.chunks, require(ruins) :: Ruins)
	end)
	if model then
		model:Destroy()
	end
	cache[mapId] = { houses = if ok then result else nil }
	for _, thread in waiting do
		task.spawn(thread)
	end
	if not ok then
		warn(`HouseFootings: skipping {name}: {result}`)
	end
end

function HouseFootings.clone(mapId: string, coverId: number, frame: CFrame): Rig?
	local found = cache[mapId]
	local house = found and found.houses and found.houses[coverId]
	if not house then
		return nil
	end
	local rig: Rig = { parts = {}, bones = {}, sources = table.clone(house.sources) }
	for _, template in house.parts do
		local part = template:Clone()
		part.CFrame = frame * template.CFrame
		table.insert(rig.parts, part)
		local root = part:GetChildren()[1]
		for _, joint in root:GetChildren() do
			local body = tonumber(joint.Name:match("_(%d+)$")) :: number
			local bones = rig.bones[body] or {}
			table.insert(bones, joint :: Bone)
			rig.bones[body] = bones
		end
	end
	return rig
end

return HouseFootings
