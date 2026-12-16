-- Inspect the actual Rojo output. Studio sync uses the model's internal name,
-- whereas Rojo can rename it from the file (e.g. Scenery_Village.data).
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local roblox = require("@lune/roblox")

local place = roblox.deserializePlace(fs.readFile(process.args[1]))
local storage = place:GetService("ServerStorage")
local uploads = luau.load(place:GetService("ReplicatedStorage").Shared.ModelAssets.Source)()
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
