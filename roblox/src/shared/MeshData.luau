--!strict
-- Turns the original's meshes, exported by roblox/tools/export-levels (`encode.rs`
-- documents the binary), into MeshParts. The server builds each chunk once as an
-- EditableMesh and converts it to data-model content, which replicates to clients and
-- costs them none of their small editable-mesh budget (about eight meshes); every
-- further use is a clone of that part.

local AssetService = game:GetService("AssetService")

local Config = require(script.Parent.Config)

local M = Config.M
local MeshData = {}

export type Piece = {
	name: string,
	parent: number?,
	cframe: { number },
	chunks: { number },
	hidden: boolean?,
}
export type Model = { Piece }
-- A generated module folder (`Meshes/*`): its models, and each chunk's base64 segments
-- as (data module, segment) pairs in the `Data_NNN` modules beside it.
export type Group = {
	script: ModuleScript,
	chunks: { { number } },
	models: any,
}

local DECODE = table.create(256, -1)
do
	local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	for i = 1, #alphabet do
		DECODE[string.byte(alphabet, i) + 1] = i - 1
	end
end

function MeshData.decode(text: string): buffer
	local length = #text
	local padding = 0
	if string.sub(text, -2) == "==" then
		padding = 2
	elseif string.sub(text, -1) == "=" then
		padding = 1
	end
	local out = buffer.create(length // 4 * 3 - padding)
	local size = buffer.len(out)
	local o = 0
	for i = 1, length, 4 do
		local a, b, c, d = string.byte(text, i, i + 3)
		local n = DECODE[a + 1] * 262144
			+ DECODE[b + 1] * 4096
			+ math.max(DECODE[c + 1], 0) * 64
			+ math.max(DECODE[d + 1], 0)
		buffer.writeu8(out, o, n // 65536)
		if o + 1 < size then
			buffer.writeu8(out, o + 1, n // 256 % 256)
		end
		if o + 2 < size then
			buffer.writeu8(out, o + 2, n % 256)
		end
		o += 3
	end
	return out
end

-- The bytes a chunk's header says it holds (see `encode.rs`), so a test can check every
-- exported chunk against this decoder.
function MeshData.size(data: buffer): number
	local positions = buffer.readu32(data, 0)
	local normals = buffer.readu32(data, 4)
	local colors = buffer.readu32(data, 8)
	local triangles = buffer.readu32(data, 12)
	local normalIndex = if normals > 256 then 2 else 1
	local colorIndex = if colors > 256 then 2 else 1
	return 40
		+ positions * 6
		+ normals * 3
		+ colors * 3
		+ triangles * (6 + 3 * normalIndex + 3 * colorIndex)
end

-- An EditableMesh from one chunk, in studs about its bounds' centre, and where that
-- centre lies in the piece's frame. A MeshPart draws its mesh's vertices where they
-- are relative to the part, but sizes and culls the part by the mesh's bounds around
-- its origin, so the vertices are centred and the part goes to the centre.
local function editable(data: buffer): (EditableMesh, Vector3)
	local positionCount = buffer.readu32(data, 0)
	local normalCount = buffer.readu32(data, 4)
	local colorCount = buffer.readu32(data, 8)
	local triangles = buffer.readu32(data, 12)
	local minX, minY, minZ =
		buffer.readf32(data, 16), buffer.readf32(data, 20), buffer.readf32(data, 24)
	local stepX, stepY, stepZ =
		buffer.readf32(data, 28), buffer.readf32(data, 32), buffer.readf32(data, 36)
	local at = 40

	local mesh = AssetService:CreateEditableMesh({ FixedSize = true })
	local positions = table.create(positionCount)
	local low = Vector3.new(math.huge, math.huge, math.huge)
	local high = -low
	local decoded = table.create(positionCount)
	for i = 1, positionCount do
		local position = Vector3.new(
			(minX + buffer.readu16(data, at) * stepX) * M,
			(minY + buffer.readu16(data, at + 2) * stepY) * M,
			(minZ + buffer.readu16(data, at + 4) * stepZ) * M
		)
		at += 6
		low = low:Min(position)
		high = high:Max(position)
		decoded[i] = position
	end
	local center = (low + high) / 2
	for i, position in decoded do
		positions[i] = mesh:AddVertex(position - center)
	end
	local normals = table.create(normalCount)
	for i = 1, normalCount do
		local normal = Vector3.new(
			buffer.readi8(data, at),
			buffer.readi8(data, at + 1),
			buffer.readi8(data, at + 2)
		)
		at += 3
		normals[i] = mesh:AddNormal(if normal.Magnitude > 0 then normal.Unit else Vector3.yAxis)
	end
	local colors = table.create(colorCount)
	for i = 1, colorCount do
		colors[i] = mesh:AddColor(
			Color3.fromRGB(
				buffer.readu8(data, at),
				buffer.readu8(data, at + 1),
				buffer.readu8(data, at + 2)
			),
			1
		)
		at += 3
	end
	local wideNormals = normalCount > 256
	local wideColors = colorCount > 256
	local readNormal = if wideNormals then buffer.readu16 else buffer.readu8
	local readColor = if wideColors then buffer.readu16 else buffer.readu8
	local normalSize = if wideNormals then 2 else 1
	local colorSize = if wideColors then 2 else 1
	for _ = 1, triangles do
		local a = buffer.readu16(data, at) + 1
		local b = buffer.readu16(data, at + 2) + 1
		local c = buffer.readu16(data, at + 4) + 1
		at += 6
		local face = mesh:AddTriangle(positions[a], positions[b], positions[c])
		mesh:SetFaceNormals(face, {
			normals[readNormal(data, at) + 1],
			normals[readNormal(data, at + normalSize) + 1],
			normals[readNormal(data, at + normalSize * 2) + 1],
		})
		at += normalSize * 3
		mesh:SetFaceColors(face, {
			colors[readColor(data, at) + 1],
			colors[readColor(data, at + colorSize) + 1],
			colors[readColor(data, at + colorSize * 2) + 1],
		})
		at += colorSize * 3
	end
	return mesh, center
end

type Built = { part: MeshPart?, center: Vector3, waiting: { thread }? }
local built: { [Group]: { [number]: Built } } = {}
local prepared: { [Group]: boolean } = {}
-- What has been built, for the failure warning.
local totals = { meshes = 0, vertices = 0, triangles = 0 }

local function chunkText(group: Group, id: number): string
	local refs = group.chunks[id]
	local segments = table.create(#refs // 2)
	for i = 1, #refs, 2 do
		local module =
			group.script:FindFirstChild(string.format("Data_%03d", refs[i])) :: ModuleScript
		segments[#segments + 1] = (require(module) :: any)[refs[i + 1]]
	end
	return table.concat(segments)
end

local function build(group: Group, id: number): (MeshPart?, Vector3)
	local data = MeshData.decode(chunkText(group, id))
	local made, part, partCenter = pcall(function()
		local mesh, center = editable(data)
		local result, content = AssetService:CreateDataModelContentAsync(Content.fromObject(mesh))
		mesh:Destroy()
		if result ~= Enum.CreateContentResult.Success then
			error(tostring(result))
		end
		return AssetService:CreateMeshPartAsync(
			content,
			{ CollisionFidelity = Enum.CollisionFidelity.Box }
		),
			center
	end)
	if not made then
		warn(
			string.format(
				"MeshData: chunk %d of %s failed after %d meshes, %d vertices, %d triangles: %s",
				id,
				group.script.Name,
				totals.meshes,
				totals.vertices,
				totals.triangles,
				tostring(part)
			)
		)
		return nil, Vector3.zero
	end
	totals.meshes += 1
	totals.vertices += buffer.readu32(data, 0)
	totals.triangles += buffer.readu32(data, 12)
	part.Anchored = false
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Massless = true
	part.Color = Color3.new(1, 1, 1)
	part.Material = Enum.Material.SmoothPlastic
	part.CastShadow = true
	return part, partCenter
end

-- A MeshPart of chunk `id` of `group` (a fresh clone each call) and its centre in its
-- piece's frame, or nil if it could not be built. The first call builds it and yields;
-- callers that ask meanwhile wait for it.
function MeshData.part(group: Group, id: number): (MeshPart?, Vector3)
	local cache = built[group]
	if not cache then
		cache = {}
		built[group] = cache
	end
	local found = cache[id]
	if found and found.waiting then
		table.insert(found.waiting, coroutine.running())
		coroutine.yield()
	elseif not found then
		found = { part = nil, center = Vector3.zero, waiting = {} }
		cache[id] = found
		local part, center = build(group, id)
		local waiting = found.waiting :: { thread }
		found.part, found.center, found.waiting = part, center, nil
		for _, thread in waiting do
			task.spawn(thread)
		end
	end
	local entry = cache[id]
	return if entry.part then entry.part:Clone() else nil, entry.center
end

-- Builds every chunk of `group`; yields. Afterwards `part` returns without yielding.
function MeshData.prepare(group: Group)
	for id in group.chunks do
		local part = MeshData.part(group, id)
		if part then
			part:Destroy()
		end
	end
	prepared[group] = true
end

function MeshData.ready(group: Group): boolean
	return prepared[group] == true
end

function MeshData.cframe(components: { number }): CFrame
	local c = components
	return CFrame.new(
		c[1] * M,
		c[2] * M,
		c[3] * M,
		c[4],
		c[5],
		c[6],
		c[7],
		c[8],
		c[9],
		c[10],
		c[11],
		c[12]
	)
end

-- Every piece's rest frame in the model's frame (studs).
function MeshData.restFrames(model: Model): { CFrame }
	local frames = table.create(#model)
	for i, piece in model do
		local localFrame = MeshData.cframe(piece.cframe)
		frames[i] = if piece.parent then frames[piece.parent] * localFrame else localFrame
	end
	return frames
end

-- The index of the piece named `name`, if the model has one.
function MeshData.find(model: Model, name: string): number?
	for i, piece in model do
		if piece.name == name then
			return i
		end
	end
	return nil
end

return MeshData
