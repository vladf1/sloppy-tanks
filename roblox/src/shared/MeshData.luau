--!strict
-- Turns the original's meshes, exported by roblox/tools/export-levels (`encode.rs`
-- documents the binary), into MeshParts. The server builds each chunk once as an
-- EditableMesh and converts it to data-model content, which replicates to clients and
-- costs them none of their small editable-mesh budget (about eight meshes); every
-- further use is a clone of that part.
--
-- The chunks' bytes live in ServerStorage.MeshBytes (binary models the exporter
-- writes and `studio.ts sync` loads), so they never replicate: a client joins with the
-- small index modules under Shared.Meshes and receives only the built meshes.
--
-- A chunk names the image it samples (`Meshes/Images`) or the Roblox material it
-- draws with (`NativeMaterials`), whose texture every client already has.
--
-- A group uploaded as a Roblox Model (`ModelAssets`, roblox/tools/upload-models.ts)
-- builds nothing: the server loads the model once and clones each chunk's MeshPart
-- (`c<id>`) from it, sized and placed from the chunk's bounds in the index. Uploaded
-- meshes reach players from Roblox's CDN and stay cached between visits, where built
-- content downloads from the server on every join.

local AssetService = game:GetService("AssetService")
local InsertService = game:GetService("InsertService")
local ServerStorage = game:GetService("ServerStorage")

local Config = require(script.Parent.Config)
local ImageAssets = require(script.Parent.ImageAssets) :: { [string]: { id: number, hash: string } }
local ModelAssets = require(script.Parent.ModelAssets) :: { [string]: number }
local NativeMaterials = require(script.Parent.NativeMaterials)

local M = Config.M
local MeshData = {}

export type Piece = {
	name: string,
	parent: number?,
	cframe: { number },
	chunks: { number },
	hidden: boolean?,
	-- How much the piece's meshes stretch along the piece's axes: covers that differ
	-- only in size share one mesh (the exporter's `meshes::covers`).
	scale: { number }?,
}
export type Model = { Piece }
-- A generated index module (`Meshes/*`): its models, and each chunk's byte offset and
-- size in the group's binary (ServerStorage.MeshBytes.<name>: Folders `P001`, ...
-- carrying `pageBytes` each as a binary string attribute `Bytes`), and the image it
-- samples or the Roblox material it draws with. `hash` names the binary the module
-- indexes.
export type Group = {
	script: ModuleScript,
	hash: string,
	pageBytes: number,
	chunks: {
		{ number } & {
			image: number?,
			material: string?,
			seeThrough: boolean?,
			-- The chunk's bounds in metres (port frame), for the uploaded-model path.
			center: { number }?,
			size: { number }?,
			-- Bytes that are no mesh (an image's pixels, a variant's placements).
			data: boolean?,
		}
	},
	models: any,
	instances: { Instances }?,
	labels: { Label }?,
}
-- Lettering the original paints from a browser-drawn sheet (the exporter's `labels.rs`):
-- its text and paint, its plane's centre, width along the reading direction and depth
-- toward the text's top (metres), its turn about +Y from reading along +X with its top
-- toward -Z, and the canvas text's em size and widest run in a 1024 x 256 sheet row.
export type Label = {
	text: string,
	color: number,
	center: { number },
	width: number,
	depth: number,
	yaw: number,
	fontPx: number,
	maxWidth: number,
}
-- A scenery group's shared variants (`instancing.rs`: the forests' trees, the meadows'
-- tufts and flowers), each exported once and cloned at every placement: its mesh
-- chunks, the data chunk of its placements (`MeshData.placements`) and their count.
export type Instances = { chunks: { number }, placements: number, count: number }
-- One clone of a variant: where it stands and how it turns (studs), its scale along its
-- own axes, and the colour each of the variant's chunks takes there, in chunk order.
export type Placement = { cframe: CFrame, scale: Vector3, colors: { Color3 } }
-- Meshes/Images: each image's name, size, channels and the hash of its pixels, and its
-- bytes (sRGB, rows from the top, RGB or RGBA) as a chunk unless it was uploaded.
type ImageEntry = {
	name: string,
	chunk: number?,
	width: number,
	height: number,
	channels: number,
	hash: string,
}

local HEADER = 60
-- The colours' count's top bit marks a see-through chunk (`encode.rs`: the harbor's foam
-- band over the terrain water), whose colours carry an opacity byte.
local SEE_THROUGH = 0x80000000

-- A chunk's colour count and whether it is see-through.
function MeshData.colorCount(data: buffer): (number, boolean)
	local raw = buffer.readu32(data, 8)
	return bit32.band(raw, 0x7fffffff), bit32.band(raw, SEE_THROUGH) ~= 0
end

-- Each group's folder of pages, once found and checked against its module.
local pageFolders: { [Group]: Instance } = {}
-- The page a group read last, kept because a group's chunks are read in order and
-- several share a page.
local lastPage: { [Group]: { index: number, data: buffer } } = {}

local function pagesOf(group: Group): Instance
	local found = pageFolders[group]
	if found then
		return found
	end
	local store = ServerStorage:FindFirstChild("MeshBytes")
	local folder = store and store:FindFirstChild(group.script.Name)
	if not folder then
		error(
			`ServerStorage.MeshBytes.{group.script.Name} is missing: run \`bun roblox/tools/studio.ts sync\``
		)
	end
	if folder:GetAttribute("Hash") ~= group.hash then
		-- Offsets into other bytes would build garbage, so refuse rather than guess.
		error(
			`ServerStorage.MeshBytes.{group.script.Name} holds bytes {folder:GetAttribute("Hash")}, its module indexes {group.hash}: run \`bun roblox/tools/studio.ts sync\``
		)
	end
	pageFolders[group] = folder
	return folder
end

local function page(group: Group, index: number): buffer
	local last = lastPage[group]
	if last and last.index == index then
		return last.data
	end
	local holder = pagesOf(group):FindFirstChild(string.format("P%03d", index))
	local bytes = holder and holder:GetAttribute("Bytes")
	if type(bytes) ~= "string" then
		error(`{group.script.Name} has no page {index}`)
	end
	local data = buffer.fromstring(bytes)
	lastPage[group] = { index = index, data = data }
	return data
end

-- Chunk `id` of `group`'s bytes, copied out of the pages it spans.
function MeshData.chunkBytes(group: Group, id: number): buffer
	local entry = group.chunks[id]
	local at, size = entry[1], entry[2]
	local out = buffer.create(size)
	local written = 0
	while written < size do
		local offset = at + written
		local data = page(group, offset // group.pageBytes + 1)
		local inPage = offset % group.pageBytes
		local count = math.min(size - written, buffer.len(data) - inPage)
		buffer.copy(out, written, data, inPage, count)
		written += count
	end
	return out
end

-- The bytes a chunk's header says it holds (see `encode.rs`), so a test can check every
-- exported chunk against this decoder.
function MeshData.size(data: buffer): number
	local positions = buffer.readu32(data, 0)
	local normals = buffer.readu32(data, 4)
	local colors, seeThrough = MeshData.colorCount(data)
	local uvs = buffer.readu32(data, 12)
	local triangles = buffer.readu32(data, 16)
	local normalIndex = if normals > 256 then 2 else 1
	local colorIndex = if colors > 256 then 2 else 1
	local uvIndex = if uvs == 0 then 0 elseif uvs > 256 then 2 else 1
	return HEADER
		+ positions * 6
		+ normals * 3
		+ colors * (if seeThrough then 4 else 3)
		+ uvs * 4
		+ triangles * (6 + 3 * normalIndex + 3 * colorIndex + 3 * uvIndex)
end

-- An EditableMesh from one chunk, in studs about its bounds' centre, and where that
-- centre lies in the piece's frame. A MeshPart draws its mesh's vertices where they
-- are relative to the part, but sizes and culls the part by the mesh's bounds around
-- its origin, so the vertices are centred and the part goes to the centre.
local function editable(data: buffer): (EditableMesh, Vector3)
	local positionCount = buffer.readu32(data, 0)
	local normalCount = buffer.readu32(data, 4)
	local colorCount, seeThrough = MeshData.colorCount(data)
	local colorBytes = if seeThrough then 4 else 3
	local uvCount = buffer.readu32(data, 12)
	local triangles = buffer.readu32(data, 16)
	local minX, minY, minZ =
		buffer.readf32(data, 20), buffer.readf32(data, 24), buffer.readf32(data, 28)
	local stepX, stepY, stepZ =
		buffer.readf32(data, 32), buffer.readf32(data, 36), buffer.readf32(data, 40)
	local minU, minV = buffer.readf32(data, 44), buffer.readf32(data, 48)
	local stepU, stepV = buffer.readf32(data, 52), buffer.readf32(data, 56)
	local at = HEADER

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
			if seeThrough then buffer.readu8(data, at + 3) / 255 else 1
		)
		at += colorBytes
	end
	local uvs = table.create(uvCount)
	for i = 1, uvCount do
		uvs[i] = mesh:AddUV(
			Vector2.new(
				minU + buffer.readu16(data, at) * stepU,
				minV + buffer.readu16(data, at + 2) * stepV
			)
		)
		at += 4
	end
	local wideNormals = normalCount > 256
	local wideColors = colorCount > 256
	local wideUvs = uvCount > 256
	local readNormal = if wideNormals then buffer.readu16 else buffer.readu8
	local readColor = if wideColors then buffer.readu16 else buffer.readu8
	local readUv = if wideUvs then buffer.readu16 else buffer.readu8
	local normalSize = if wideNormals then 2 else 1
	local colorSize = if wideColors then 2 else 1
	local uvSize = if wideUvs then 2 else 1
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
		if uvCount > 0 then
			mesh:SetFaceUVs(face, {
				uvs[readUv(data, at) + 1],
				uvs[readUv(data, at + uvSize) + 1],
				uvs[readUv(data, at + uvSize * 2) + 1],
			})
			at += uvSize * 3
		end
	end
	return mesh, center
end

type Built = { part: MeshPart?, center: Vector3, waiting: { thread }? }
local built: { [Group]: { [number]: Built } } = {}
local prepared: { [Group]: boolean } = {}
-- What has been built, for the failure warning.
local totals = { meshes = 0, vertices = 0, triangles = 0 }

-- The images' group, once its module exists (the exporter always writes it).
local imageGroup: Group? = nil
local images: { [number]: { content: Content?, waiting: { thread }? } } = {}

local function imagesGroup(): Group
	if not imageGroup then
		imageGroup = require(script.Parent:WaitForChild("Meshes"):WaitForChild("Images")) :: any
	end
	return imageGroup :: Group
end

-- Image `id` as content: its uploaded Image asset (`ImageAssets`,
-- roblox/tools/upload-images.ts) when one was uploaded from the same pixels, which
-- players fetch from Roblox's CDN and keep cached; otherwise built once from the place's
-- bytes on first use (yields) as data-model content. Nil if it has neither.
local function image(id: number): Content?
	local group = imagesGroup()
	local entry: ImageEntry = group.models[id]
	local uploaded = ImageAssets[entry.name]
	if uploaded and uploaded.hash == entry.hash then
		return Content.fromUri(`rbxassetid://{uploaded.id}`)
	end
	local found = images[id]
	if found and found.waiting then
		table.insert(found.waiting, coroutine.running())
		coroutine.yield()
		return images[id].content
	elseif found then
		return found.content
	end
	found = { content = nil, waiting = {} }
	images[id] = found
	local started = os.clock()
	local converted = started
	local made, content = pcall(function()
		if not entry.chunk then
			error(`{entry.name} is neither in the place nor uploaded from these pixels`)
		end
		local bytes = MeshData.chunkBytes(group, entry.chunk)
		local count = entry.width * entry.height
		local rgba = bytes
		if entry.channels == 3 then
			rgba = buffer.create(count * 4)
			for i = 0, count - 1 do
				buffer.writeu8(rgba, i * 4, buffer.readu8(bytes, i * 3))
				buffer.writeu8(rgba, i * 4 + 1, buffer.readu8(bytes, i * 3 + 1))
				buffer.writeu8(rgba, i * 4 + 2, buffer.readu8(bytes, i * 3 + 2))
				buffer.writeu8(rgba, i * 4 + 3, 255)
			end
		end
		converted = os.clock()
		local size = Vector2.new(entry.width, entry.height)
		local editableImage = AssetService:CreateEditableImage({ Size = size })
		editableImage:WritePixelsBuffer(Vector2.zero, size, rgba)
		local result, built =
			AssetService:CreateDataModelContentAsync(Content.fromObject(editableImage))
		editableImage:Destroy()
		if result ~= Enum.CreateContentResult.Success then
			error(tostring(result))
		end
		return built
	end)
	if made then
		print(
			string.format(
				"MeshData: image %s (%dx%d) built in %.3f s (%.3f s reading)",
				entry.name,
				entry.width,
				entry.height,
				os.clock() - started,
				converted - started
			)
		)
	else
		warn(string.format("MeshData: image %s failed: %s", entry.name, tostring(content)))
	end
	local waiting = found.waiting :: { thread }
	found.content, found.waiting = if made then content else nil, nil
	for _, thread in waiting do
		task.spawn(thread)
	end
	return found.content
end

-- The exported image named `name` (an image of its own, not a mesh's, such as
-- `effects_track_print`) as content, the way meshes get theirs; nil if the export has
-- none by that name or it cannot be built. May yield.
function MeshData.namedImage(name: string): Content?
	for id, entry: ImageEntry in imagesGroup().models do
		if entry.name == name then
			return image(id)
		end
	end
	return nil
end

-- The least transparency that makes Roblox draw a part as transparent.
local CUTOUT_TRANSPARENCY = 0.02

-- Whether cut-out cards (the trees' leaves and needles) cast shadows. Roblox's shadow map
-- ignores a texture's alpha, so every card shadows as a solid quad: a broadleaf crown
-- then shades itself almost whole (about 13% of its leaf texels see the sun against the
-- original's 35%, which casts its cards' shadows cut out), and its leaves, left to the
-- blue sky fill alone, draw dark navy and teal. Their trunks and limbs are opaque parts
-- (the exporter gives them the atlas's opaque copy) and cast theirs. Roblox has no
-- shadow-only part to stand in for the cards either: a part casts a full shadow up to
-- Transparency 0.9 and none from 0.92, and casters drawn at 0.9 (each card shrunk to its
-- leaves' share) still showed as a pale veil over the crowns; LocalTransparencyModifier
-- hides a part's shadow with it.
local CUTOUTS_CAST_SHADOWS = false

-- The cut-out cards' surface. Roblox's environment specular puts its blue sky on every
-- SmoothPlastic face whatever its colour, and on the cards' backs, which the sun misses,
-- it outweighed the leaves' own green: a close-up's broadleaf crown drew teal (median hue
-- 164; the original's foliage sits at 56 to 90). Fabric, rough, takes little of it, and
-- the crown draws green. (The environment specular stays on: it carries much of the
-- light in shade, Look.luau.)
local CUTOUT_MATERIAL = Enum.Material.Fabric

-- Whether image `id` carries alpha (the exporter ships RGBA only for images that cut
-- out, export-levels bake.rs `Baker::image`).
local function cutsOut(id: number): boolean
	-- Read here too: an uploaded part brings its own texture, so nothing else may have
	-- loaded the group, and its cards then filled their cut-out texels black.
	local entry: ImageEntry? = imagesGroup().models[id]
	return entry ~= nil and entry.channels == 4
end

-- Groups whose bytes could not be read, warned about once: their chunks build nothing,
-- so the port's stand-in parts stay rather than the map never finishing.
local unreadable: { [Group]: boolean } = {}

-- Defined below `build`, which they serve.
local dress: (group: Group, id: number, part: MeshPart, seeThrough: boolean) -> ()
local uploadedParts: (group: Group) -> { [string]: MeshPart }?
local fromUpload: (group: Group, id: number, parts: { [string]: MeshPart }) -> (MeshPart?, Vector3)

local function build(group: Group, id: number): (MeshPart?, Vector3)
	local parts = uploadedParts(group)
	if parts then
		local part, center = fromUpload(group, id, parts)
		if part then
			return part, center
		end
	end
	if unreadable[group] then
		return nil, Vector3.zero
	end
	local read, data = pcall(MeshData.chunkBytes, group, id)
	if not read then
		unreadable[group] = true
		warn(`MeshData: {data}`)
		return nil, Vector3.zero
	end
	local made, part, partCenter = pcall(function()
		local mesh, center = editable(data)
		NativeMaterials.scaleUVs(mesh, group.chunks[id].material)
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
	totals.triangles += buffer.readu32(data, 16)
	local _, seeThrough = MeshData.colorCount(data)
	dress(group, id, part, seeThrough)
	return part, partCenter
end

-- Gives a chunk's part its texture, surface, shadow and physics settings, whichever way
-- its mesh came. Its texture is the image `image` gives: uploaded models carry none, so
-- one image serves both a built and an uploaded part.
function dress(group: Group, id: number, part: MeshPart, seeThrough: boolean)
	local imageId = group.chunks[id].image
	if imageId then
		local content = image(imageId)
		if content then
			part.TextureContent = content
			if cutsOut(imageId) then
				-- Alpha-tested cards (the trees' leaf sprigs and needle sprays): an opaque
				-- MeshPart fills transparent texels with its colour; one drawn as
				-- transparent, however slightly, lets them show through. (A
				-- SurfaceAppearance would cut out without blending, but scripts cannot set
				-- its colour map.)
				part.Transparency = CUTOUT_TRANSPARENCY
			end
		end
	end
	part.Anchored = false
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Massless = true
	part.Color = Color3.new(1, 1, 1)
	local cutout = imageId ~= nil and cutsOut(imageId)
	part.Material = if cutout
		then CUTOUT_MATERIAL
		else NativeMaterials.material(group.chunks[id].material)
	part.CastShadow = not cutout or CUTOUTS_CAST_SHADOWS
	if seeThrough then
		-- The harbor's foam over the terrain water: its vertices' opacity blends only on
		-- a part Roblox draws as transparent, and foam casts no shadow.
		part.Transparency = CUTOUT_TRANSPARENCY
		part.CastShadow = false
	end
end

-- Each uploaded group's loaded model: its chunks' parts by name (`c<id>`), or false if
-- the load failed (the group then builds from its bytes, as before).
type Loaded = { parts: { [string]: MeshPart } | false, waiting: { thread }? }
local loadedModels: { [Group]: Loaded } = {}

-- The parts of `group`'s uploaded model, loading it on first use (yields), or nil when
-- the group has no upload or it could not be loaded.
function uploadedParts(group: Group): { [string]: MeshPart }?
	local assetId = ModelAssets[group.script.Name]
	if not assetId then
		return nil
	end
	local found = loadedModels[group]
	if found and found.waiting then
		table.insert(found.waiting, coroutine.running())
		coroutine.yield()
		found = loadedModels[group]
	elseif not found then
		found = { parts = false, waiting = {} }
		loadedModels[group] = found
		local started = os.clock()
		local ok, model = pcall(InsertService.LoadAsset, InsertService, assetId)
		local parts: { [string]: MeshPart } | false = false
		if ok then
			local byName = {}
			for _, descendant in model:GetDescendants() do
				if descendant:IsA("MeshPart") then
					byName[descendant.Name] = descendant
				end
			end
			parts = byName
			print(
				string.format(
					"MeshData: %s loaded from asset %d in %.2f s",
					group.script.Name,
					assetId,
					os.clock() - started
				)
			)
		else
			warn(
				`MeshData: {group.script.Name}'s asset {assetId} did not load ({model}); building it`
			)
		end
		local waiting = found.waiting :: { thread }
		found.parts, found.waiting = parts, nil
		for _, thread in waiting do
			task.spawn(thread)
		end
	end
	local parts = (found :: Loaded).parts
	return if parts then parts else nil
end

-- Chunk `id` cloned from its group's uploaded model, sized and placed from the chunk's
-- bounds, and its centre in its piece's frame; nil if the model lacks it.
function fromUpload(group: Group, id: number, parts: { [string]: MeshPart }): (MeshPart?, Vector3)
	local template = parts["c" .. id]
	if not template then
		return nil, Vector3.zero
	end
	local entry = group.chunks[id]
	local part = template:Clone()
	-- The importer keeps the file's units, metres, as studs.
	local center = if entry.center
		then Vector3.new(entry.center[1], entry.center[2], entry.center[3]) * M
		else template.Position * M
	part.Size = if entry.size
		then Vector3.new(entry.size[1], entry.size[2], entry.size[3]) * M
		else template.Size * M
	part.CFrame = CFrame.new(center)
	dress(group, id, part, entry.seeThrough == true)
	return part, center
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

-- How many chunks build at once. A chunk's build is mostly waiting on Roblox's two
-- asynchronous calls (about 16 ms each in Studio, against 1.5 ms of decoding), so one at
-- a time left the server idle: Pine Village's 60 first scenery chunks took 2.05 s in
-- turn and 0.08 s together. The cap bounds the editable meshes alive at once.
local BUILDS_IN_FLIGHT = 48

-- Chunks queued to build by `prepare` and how many of them are built, over every group,
-- for the loading view's progress.
local buildCounts = { queued = 0, built = 0 }

function MeshData.buildProgress(): (number, number)
	return buildCounts.built, buildCounts.queued
end

-- Builds every chunk of `group`, `BUILDS_IN_FLIGHT` at a time; yields. Afterwards `part`
-- returns without yielding.
function MeshData.prepare(group: Group)
	local ids = {}
	for id, entry in group.chunks do
		if not entry.data then
			table.insert(ids, id)
		end
	end
	buildCounts.queued += #ids
	local nextIndex = 1
	local running = 0
	local waiter = coroutine.running()
	local function worker()
		while nextIndex <= #ids do
			local id = ids[nextIndex]
			nextIndex += 1
			local part = MeshData.part(group, id)
			if part then
				part:Destroy()
			end
			buildCounts.built += 1
		end
		running -= 1
		if running == 0 then
			-- Deferred: the last worker may finish before `prepare` has yielded.
			task.defer(waiter)
		end
	end
	local workers = math.min(BUILDS_IN_FLIGHT, #ids)
	if workers > 0 then
		running = workers
		for _ = 1, workers do
			task.spawn(worker)
		end
		coroutine.yield()
	end
	prepared[group] = true
end

-- A variant's placements from their data chunk's bytes (`instancing.rs`
-- `placement_bytes`): a count and colours per clone, then per clone its position
-- (metres), rotation quaternion (x, y, z, w) and scale as f32s and an sRGB byte triple
-- per colour.
function MeshData.decodePlacements(data: buffer): { Placement }
	local count = buffer.readu32(data, 0)
	local colorCount = buffer.readu32(data, 4)
	local out = table.create(count)
	local at = 8
	for i = 1, count do
		local function float(k: number): number
			return buffer.readf32(data, at + 4 * k)
		end
		local cframe = CFrame.new(
			float(0) * M,
			float(1) * M,
			float(2) * M,
			float(3),
			float(4),
			float(5),
			float(6)
		)
		local scale = Vector3.new(float(7), float(8), float(9))
		at += 40
		local colors = table.create(colorCount)
		for k = 1, colorCount do
			colors[k] = Color3.fromRGB(
				buffer.readu8(data, at),
				buffer.readu8(data, at + 1),
				buffer.readu8(data, at + 2)
			)
			at += 3
		end
		out[i] = { cframe = cframe, scale = scale, colors = colors }
	end
	return out
end

function MeshData.placements(group: Group, id: number): { Placement }
	return MeshData.decodePlacements(MeshData.chunkBytes(group, id))
end

function MeshData.ready(group: Group): boolean
	return prepared[group] == true
end

-- A chunk's tables as `encode.rs` writes them: positions in studs (piece frame), unit
-- normals, colours and UVs, and each triangle's corner indices into them (1-based).
type Decoded = {
	positions: { Vector3 },
	normals: { Vector3 },
	colors: { Color3 },
	uvs: { Vector2 },
	corners: { { number } }, -- per triangle: 3 positions, 3 normals, 3 colours, 3 UVs
}

local function decodeTables(data: buffer): Decoded
	local positionCount = buffer.readu32(data, 0)
	local normalCount = buffer.readu32(data, 4)
	local colorCount, seeThrough = MeshData.colorCount(data)
	local colorBytes = if seeThrough then 4 else 3
	local uvCount = buffer.readu32(data, 12)
	local triangles = buffer.readu32(data, 16)
	local minX, minY, minZ =
		buffer.readf32(data, 20), buffer.readf32(data, 24), buffer.readf32(data, 28)
	local stepX, stepY, stepZ =
		buffer.readf32(data, 32), buffer.readf32(data, 36), buffer.readf32(data, 40)
	local minU, minV = buffer.readf32(data, 44), buffer.readf32(data, 48)
	local stepU, stepV = buffer.readf32(data, 52), buffer.readf32(data, 56)
	local at = HEADER
	local out: Decoded = {
		positions = table.create(positionCount),
		normals = table.create(normalCount),
		colors = table.create(colorCount),
		uvs = table.create(uvCount),
		corners = table.create(triangles),
	}
	for i = 1, positionCount do
		out.positions[i] = Vector3.new(
			(minX + buffer.readu16(data, at) * stepX) * M,
			(minY + buffer.readu16(data, at + 2) * stepY) * M,
			(minZ + buffer.readu16(data, at + 4) * stepZ) * M
		)
		at += 6
	end
	for i = 1, normalCount do
		local normal = Vector3.new(
			buffer.readi8(data, at),
			buffer.readi8(data, at + 1),
			buffer.readi8(data, at + 2)
		)
		at += 3
		out.normals[i] = if normal.Magnitude > 0 then normal.Unit else Vector3.yAxis
	end
	for i = 1, colorCount do
		out.colors[i] = Color3.fromRGB(
			buffer.readu8(data, at),
			buffer.readu8(data, at + 1),
			buffer.readu8(data, at + 2)
		)
		-- A see-through chunk's opacity byte goes unread: houses are never see-through.
		at += colorBytes
	end
	for i = 1, uvCount do
		out.uvs[i] = Vector2.new(
			minU + buffer.readu16(data, at) * stepU,
			minV + buffer.readu16(data, at + 2) * stepV
		)
		at += 4
	end
	local readNormal = if normalCount > 256 then buffer.readu16 else buffer.readu8
	local readColor = if colorCount > 256 then buffer.readu16 else buffer.readu8
	local readUv = if uvCount > 256 then buffer.readu16 else buffer.readu8
	local normalSize = if normalCount > 256 then 2 else 1
	local colorSize = if colorCount > 256 then 2 else 1
	local uvSize = if uvCount > 256 then 2 else 1
	for t = 1, triangles do
		local c = table.create(12, 0)
		for k = 0, 2 do
			c[k + 1] = buffer.readu16(data, at + k * 2) + 1
		end
		at += 6
		for k = 0, 2 do
			c[k + 4] = readNormal(data, at + k * normalSize) + 1
		end
		at += normalSize * 3
		for k = 0, 2 do
			c[k + 7] = readColor(data, at + k * colorSize) + 1
		end
		at += colorSize * 3
		if uvCount > 0 then
			for k = 0, 2 do
				c[k + 10] = readUv(data, at + k * uvSize) + 1
			end
			at += uvSize * 3
		end
		out.corners[t] = c
	end
	return out
end

-- An EditableMesh of triangles `first` to `last` of a decoded chunk, about their bounds'
-- centre, and that centre in the piece's frame. Each triangle is added a second time
-- facing the other way: a fallen piece shows its back (Roblox culls back faces, and a
-- standing house's mesh draws only the faces seen from outside).
local function editableRun(decoded: Decoded, first: number, last: number): (EditableMesh, Vector3)
	local low = Vector3.new(math.huge, math.huge, math.huge)
	local high = -low
	for t = first, last do
		local c = decoded.corners[t]
		for k = 1, 3 do
			local p = decoded.positions[c[k]]
			low = low:Min(p)
			high = high:Max(p)
		end
	end
	local center = (low + high) / 2
	local mesh = AssetService:CreateEditableMesh({ FixedSize = true })
	local positions, normals, flipped, colors, uvs = {}, {}, {}, {}, {}
	local function position(i: number): number
		local id = positions[i]
		if not id then
			id = mesh:AddVertex(decoded.positions[i] - center)
			positions[i] = id
		end
		return id
	end
	local function normal(i: number, back: boolean): number
		local store = if back then flipped else normals
		local id = store[i]
		if not id then
			id = mesh:AddNormal(if back then -decoded.normals[i] else decoded.normals[i])
			store[i] = id
		end
		return id
	end
	local function color(i: number): number
		local id = colors[i]
		if not id then
			id = mesh:AddColor(decoded.colors[i], 1)
			colors[i] = id
		end
		return id
	end
	local function uv(i: number): number
		local id = uvs[i]
		if not id then
			id = mesh:AddUV(decoded.uvs[i])
			uvs[i] = id
		end
		return id
	end
	local textured = #decoded.uvs > 0
	for t = first, last do
		local c = decoded.corners[t]
		for _, back in { false, true } do
			-- The back face winds the other way round.
			local order = if back then { 1, 3, 2 } else { 1, 2, 3 }
			local a, b, d = order[1], order[2], order[3]
			local face = mesh:AddTriangle(position(c[a]), position(c[b]), position(c[d]))
			mesh:SetFaceNormals(
				face,
				{ normal(c[a + 3], back), normal(c[b + 3], back), normal(c[d + 3], back) }
			)
			mesh:SetFaceColors(face, { color(c[a + 6]), color(c[b + 6]), color(c[d + 6]) })
			if textured then
				mesh:SetFaceUVs(face, { uv(c[a + 9]), uv(c[b + 9]), uv(c[d + 9]) })
			end
		end
	end
	return mesh, center
end

export type RunPart = { body: number, part: MeshPart, center: Vector3 }

-- Chunk `id` of `group` split into its runs (`runs`: body, count pairs, in triangle
-- order; see the exporter's `ruins.rs`): a MeshPart per run, double-sided, its
-- collision the hull of its triangles, and its centre in the piece's frame. Built once
-- (yields) and cloned on every call; nil entries for runs that failed to build.
local splits: { [Group]: { [number]: { RunPart } } } = {}
local splitting: { [Group]: { [number]: { thread } } } = {}

function MeshData.splitChunk(group: Group, id: number, runs: { number }): { RunPart }
	local cache = splits[group]
	if not cache then
		cache = {}
		splits[group] = cache
		splitting[group] = {}
	end
	local waiting = splitting[group][id]
	if waiting then
		table.insert(waiting, coroutine.running())
		coroutine.yield()
	elseif not cache[id] then
		local threads = {}
		splitting[group][id] = threads
		local pieces: { RunPart } = {}
		local made, problem = pcall(function()
			local decoded = decodeTables(MeshData.chunkBytes(group, id))
			local imageId = group.chunks[id].image
			local content = if imageId then image(imageId) else nil
			local material = group.chunks[id].material
			local first = 1
			for i = 1, #runs, 2 do
				local body, count = runs[i], runs[i + 1]
				local last = first + count - 1
				local mesh, center = editableRun(decoded, first, last)
				NativeMaterials.scaleUVs(mesh, material)
				first = last + 1
				local result, meshContent =
					AssetService:CreateDataModelContentAsync(Content.fromObject(mesh))
				mesh:Destroy()
				if result == Enum.CreateContentResult.Success then
					-- A sliver of a run can be too thin for a hull; a box still lets the
					-- piece fall and land, where failing would drop the chunk's every run.
					local fidelity = if body == 0
						then Enum.CollisionFidelity.Box
						else Enum.CollisionFidelity.Hull
					local madePart, part = pcall(
						AssetService.CreateMeshPartAsync,
						AssetService,
						meshContent,
						{ CollisionFidelity = fidelity }
					)
					if not madePart and fidelity ~= Enum.CollisionFidelity.Box then
						madePart, part = pcall(
							AssetService.CreateMeshPartAsync,
							AssetService,
							meshContent,
							{ CollisionFidelity = Enum.CollisionFidelity.Box }
						)
					end
					if not madePart then
						error(part)
					end
					if content then
						part.TextureContent = content
					end
					part.Anchored = true
					part.CanCollide = false
					part.CanQuery = false
					part.CanTouch = false
					part.Color = Color3.new(1, 1, 1)
					part.Material = NativeMaterials.material(material)
					part.CastShadow = true
					table.insert(pieces, { body = body, part = part, center = center })
				end
			end
		end)
		if not made then
			warn(
				string.format(
					"MeshData: splitting chunk %d of %s failed: %s",
					id,
					group.script.Name,
					tostring(problem)
				)
			)
		end
		cache[id] = pieces
		splitting[group][id] = nil
		for _, thread in threads do
			task.spawn(thread)
		end
	end
	local out = {}
	for _, entry in cache[id] or {} do
		table.insert(out, { body = entry.body, part = entry.part:Clone(), center = entry.center })
	end
	return out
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
