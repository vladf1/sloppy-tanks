-- Inspect the actual Rojo output. Studio sync uses the model's internal name,
-- whereas Rojo can rename it from the file (e.g. Scenery_Village.data).
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local roblox = require("@lune/roblox")

local place = roblox.deserializePlace(fs.readFile(process.args[1]))
local storage = place:GetService("ServerStorage")
local uploads = luau.load(place:GetService("ReplicatedStorage").Shared.ModelAssets.Source)()
local serde = require("@lune/serde")
local root = debug.info(1, "s"):match("^@?(.*)/tools/check%-place") or "."
local shared = place:GetService("ReplicatedStorage").Shared
local gameData = luau.load(shared.GameData.Source)()
local levelData = luau.load(shared.LevelData.Source)()
assert(
	table.concat(gameData.mapOrder, ",") == "Village,Harbor,Quarry,Neighborhood",
	"Expected four standard maps in the published place"
)
for _, id in { "StressTest", "Superstress" } do
	assert(not gameData.maps[id] and not levelData[id], `Retired Roblox map {id} found`)
	for _, folder in { storage.MeshBytes, storage.MeshIndexes } do
		for _, child in folder:GetChildren() do
			assert(
				not child.Name:find("_" .. id, 1, true),
				`Retired Roblox mesh group {child.Name} found`
			)
		end
	end
end
local checked = 0
for _, index in storage.MeshIndexes:GetChildren() do
	if not index.Source:find("pageBytes = ", 1, true) then
		continue
	end
	local group = luau.load(index.Source)()
	local uploaded = uploads[index.Name] and uploads[index.Name].hash == group.hash
	local needed = 0
	for _, chunk in group.chunks do
		if not uploaded or chunk.data then
			needed = math.max(needed, chunk[1] + chunk[2])
		end
	end
	if needed > 0 then
		local folder = storage.MeshBytes:FindFirstChild(index.Name)
		assert(folder, "Missing ServerStorage.MeshBytes." .. index.Name)
		assert(folder:GetAttribute("Hash") == group.hash, "Stale bytes for " .. index.Name)
		for page = 1, math.ceil(needed / group.pageBytes) do
			local holder = folder:FindFirstChild(string.format("P%03d", page))
			local bytes = holder and holder:GetAttribute("Bytes")
			local size = math.min(group.pageBytes, needed - (page - 1) * group.pageBytes)
			assert(
				type(bytes) == "string" and #bytes >= size,
				`Missing data for {index.Name} page {page}`
			)
		end
		checked += 1
	end
end
assert(checked > 0, "No packaged data checked")
print(`Checked {checked} local data groups in the built place`)

local scoutHull = storage:FindFirstChild("OpeningScoutHull")
if scoutHull then
	local index = luau.load(storage.MeshIndexes.Tanks.Source)()
	local id = scoutHull:GetAttribute("Chunk")
	assert(id == 2 and scoutHull:GetAttribute("Hash") == index.hash, "Stale Scout hull")
	local chunk = index.chunks[id]
	local reference = roblox.deserializeModel(fs.readFile(root .. "/build/meshes/Tanks.rbxm"))[1]
	local page = reference.P001:GetAttribute("Bytes")
	assert(
		reference:GetAttribute("Hash") == index.hash
			and scoutHull:GetAttribute("Bytes")
				== string.sub(page, chunk[1] + 1, chunk[1] + chunk[2]),
		"Wrong Scout hull bytes"
	)
	print("Checked the bundled Scout hull against the exact source bytes")
end
local opening = storage:FindFirstChild("OpeningModels")
if not table.find(process.args, "--opening-models") then
	assert(not opening, "Unexpected ServerStorage.OpeningModels in an ordinary build")
	return
end

local groups = serde.decode("json", fs.readFile(root .. "/assets/models.json")).groups
local names = serde.decode("json", fs.readFile(root .. "/tools/opening-models.json"))
assert(opening and opening:IsA("Folder"), "Missing ServerStorage.OpeningModels")
assert(#opening:GetChildren() == #names, "Unexpected opening model count")

-- The importer gives flat meshes 0.001 thickness. The generated box dimensions
-- are rounded to four decimal places, with the file's metres imported as studs.
local MIN_THICKNESS = 0.001
local SIZE_TOLERANCE = 0.0001
local meshes = 0
for _, name in names do
	local folder = opening:FindFirstChild(name)
	assert(folder and folder:IsA("Folder"), "Missing opening model " .. name)
	local entry = assert(groups[name], "Missing manifest entry for " .. name)
	local upload = assert(uploads[name], "Missing upload for " .. name)
	local index = luau.load(storage.MeshIndexes[name].Source)()
	assert(
		index.hash == entry.module
			and upload.hash == entry.module
			and upload.id == tonumber(entry.assetId)
			and folder:GetAttribute("Hash") == entry.module
			and folder:GetAttribute("AssetId") == upload.id
			and folder:GetAttribute("Version") == entry.version
			and folder:GetAttribute("SourceHash") == entry.hash,
		"Stale opening model " .. name
	)
	local expected = {}
	for id, chunk in index.chunks do
		if not chunk.data then
			expected["c" .. id] = assert(chunk.box, "Missing bounds in " .. name)
		end
	end
	for _, part in folder:GetChildren() do
		local path = `{name}.{part.Name}`
		local box = assert(expected[part.Name], "Unexpected or duplicate opening mesh " .. path)
		expected[part.Name] = nil
		assert(part:IsA("MeshPart") and #part:GetChildren() == 0, "Invalid opening mesh " .. path)
		local uri = part.MeshContent.Uri
		assert(uri and uri:match("^rbxassetid://[1-9]%d*$"), "Invalid mesh asset for " .. path)
		local size = roblox.Vector3.new(
			math.max(MIN_THICKNESS, box[4]),
			math.max(MIN_THICKNESS, box[5]),
			math.max(MIN_THICKNESS, box[6])
		)
		assert((part.Size - size).Magnitude <= SIZE_TOLERANCE, "Stale mesh bounds for " .. path)
		meshes += 1
	end
	local absent = next(expected)
	assert(not absent, `Missing opening mesh {name}.{absent}`)
end
print(`Checked {meshes} meshes in {#names} opening models`)
