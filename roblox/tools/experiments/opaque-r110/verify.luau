local fs, luau, serde, roblox =
	require("@lune/fs"), require("@lune/luau"), require("@lune/serde"), require("@lune/roblox")
local level = require("@lune/process").args[1]
assert(level == "Village" or level == "Superstress" or level == "StressTest")
local dir = "artifacts/performance/opaque-" .. level:lower() .. "/"
local plan = serde.decode("json", fs.readFile(dir .. "plan.json"))
local function hash(data)
	return serde.hash("sha256", data)
end
assert(plan.level == level)
local input = fs.readFile(plan.source)
assert(hash(input) == plan.stock)
local control = roblox.deserializePlace(input)
local place = roblox.deserializePlace(fs.readFile(dir .. "B.rbxl"))
local server = place:GetService("ServerScriptService").SloppyTanks
local ss = place:GetService("ServerStorage")
local index = ss.MeshIndexes
local pages = ss.LocalBenchPages
local cook = index.LocalBenchSkinCook.Source
assert(hash(cook) == plan.cook and luau.load(cook))
assert(hash(pages.Metadata.Source) == plan.metadata and #pages:GetChildren() == plan.skins + 1)
local catalog = luau.load(pages.Metadata.Source)()
local models = luau.load(place:GetService("ReplicatedStorage").Shared.ModelAssets.Source)()
local ruins = luau.load(index["Ruins_" .. level].Source)()
local village = level == "Village"
local sills = if village then luau.load(index.Footings_Village.Source)() else nil
if not village then
	assert(not models["Bodies_" .. level] and not models["Footings_" .. level])
end
local liveParts, liveSkins = 0, 0
local bodies = luau.load(index["Bodies_" .. level].Source)()
assert(catalog.sourceHash == bodies.hash and bodies.hash == plan.sourceHash)
local owners = {}
local totalRaw, totalStock, totalJoints, totalRawBytes = 0, 0, 0, 0
local allChunks = {}
-- Only these two fixed foundations are shared between StressTest houses.
local shared = if level == "StressTest"
	then { [264] = { [90] = true, [92] = true }, [691] = { [94] = true, [96] = true } }
	else {}
for name, group in catalog.groups do
	local source = index[name].Source
	for _, shard in plan.shards do
		if shard.group == name and shard.indexSha256 then
			assert(hash(source) == shard.indexSha256)
		end
	end
	assert(source == fs.readFile("roblox/src/meshes/" .. name .. ".luau"))
	local original = luau.load(source)()
	assert(
		models[name].id == group.asset
			and models[name].hash == group.hash
			and group.hash == original.hash
	)
	assert(#original.chunks == group.count and original.sourceHash == bodies.hash)
	for owner, batches in original.models do
		local key = tostring(owner)
		assert(not owners[key])
		local r = ruins[owner]
		local stock = #r.ruin
		for _, body in r.bodies do
			stock += #body.chunks
		end
		local joints = 0
		local seen = {}
		for _, batch in batches do
			local item = group.parts[batch.chunk]
			assert(
				item.chunk == batch.chunk
					and item.owner == owner
					and item.joints == #batch.bodies
					and item.joints == #batch.sources
			)
			for i, c in batch.sources do
				local body = batch.bodies[i]
				assert(
					not seen[c]
						and table.find(if body == 0 then r.ruin else r.bodies[body].chunks, c)
				)
				seen[c] = true
			end
			joints += item.joints
		end
		if sills then
			-- r110 Village already uses 41 sill skins. Count the actual stock
			-- carriers separately from the unsplit input placements.
			local live = 0
			for _, batch in sills.models[owner] do
				live += #batch.sources
			end
			local count = #sills.models[owner]
			local raw = stock - joints
			owners[key] = {
				stock = stock,
				liveRaw = stock - live,
				liveSkins = count,
				liveJoints = live,
				raw = raw,
				skins = #batches,
				joints = joints,
			}
			totalRaw += raw
			totalStock += stock
			totalJoints += joints
			liveParts += stock - live + count
			liveSkins += count
			continue
		end
		-- The stress maps use local Bodies meshes. Inventory every retained
		-- local source that must still use the original MeshData cooker.
		local retained = {}
		local function original(id, body)
			assert(not bodies.chunks[id].template)
			if shared[id] then
				assert(body == 0 and seen[id] and shared[id][owner], "unexpected reuse")
				shared[id][owner] = nil
			else
				assert(not allChunks[id], "unexpected repeated source")
			end
			allChunks[id] = true
			if seen[id] then
				return
			end
			table.insert(retained, { source = id, body = body, size = bodies.chunks[id][2] })
			totalRawBytes += bodies.chunks[id][2]
		end
		for _, id in r.ruin do
			original(id, 0)
		end
		for n, b in r.bodies do
			for _, id in b.chunks do
				original(id, n)
			end
		end
		local raw = #retained
		assert(stock == raw + joints)
		owners[key] = {
			stock = stock,
			liveRaw = stock,
			liveSkins = 0,
			liveJoints = 0,
			retained = retained,
			raw = raw,
			skins = #batches,
			joints = joints,
		}
		totalRaw += raw
		totalStock += stock
		totalJoints += joints
	end
end
assert(
	totalRaw == plan.rawPlacements
		and totalStock == plan.stockPlacements
		and totalJoints == plan.joints
)
if village then
	assert(liveParts == 1164 and liveSkins == 41)
elseif level == "StressTest" then
	for id = 89, 96 do
		assert(owners[tostring(id)])
	end
	local distinct = 0
	for _ in allChunks do
		distinct += 1
	end
	assert(distinct == 884 and not next(shared[264]) and not next(shared[691]))
	assert(totalRawBytes == 3259696)
else
	assert(totalRawBytes == 729668 and owners["71"] and owners["72"])
end
fs.writeFile(dir .. "counts.json", serde.encode("json", owners, true))
-- Exercise the actual decoder inside its original 256-face loop to catch a carry reset.
local begin = assert(cook:find("local previous = 1", 1, true))
local finish = assert(cook:find("local first = positionIds[a]", begin, true))
local decode = luau.load(
	"return function(bytes, entry, indexAt)\n local BATCH_FACES=256\n"
		.. cook:sub(begin, finish - 1)
		.. [[
 assert(math.min(a,b,c)>0 and math.max(a,b,c)<=entry.vertices)
 buffer.writeu16(bytes,at,a-1)
 buffer.writeu16(bytes,at+2,b-1)
 buffer.writeu16(bytes,at+4,c-1)
 end end end
]]
)()
local raw, packed = 0, 0
local seen = {}
for _, row in plan.report do
	local item = catalog.groups[row.group].parts[row.chunk]
	assert(item.owner == row.owner and item.joints == #row.bodies)
	assert(
		item.vertices == row.vertices
			and item.triangles == row.triangles
			and item.prefix == row.prefix
	)
	assert(item.uvs == row.uvs and not seen[item.prefix])
	seen[item.prefix] = true
	local holder = assert(pages:FindFirstChild(item.prefix))
	assert(holder:IsA("Folder") and #holder:GetChildren() == 0)
	local frame = holder:GetAttribute("Zstd")
	assert(type(frame) == "string" and #frame == row.deltaZstd and hash(frame) == row.deltaSHA)
	local bytes = buffer.fromstring(serde.decompress("zstd", frame))
	local indexAt = item.joints * 14 + item.vertices * (if item.uvs then 36 else 28)
	assert(buffer.len(bytes) == row.bytes and indexAt + item.triangles * 6 == row.bytes)
	decode(bytes, item, indexAt)
	assert(hash(buffer.tostring(bytes)) == row.rawSha256, row.prefix)
	raw += row.bytes
	packed += #frame
end
assert(raw == plan.rawBytes and packed == plan.packedBytes)
local original = server.HouseFootings.Source
local install = fs.readFile(dir .. "bake.studio.luau")
assert(hash(install) == plan.installer)
local game = { PlaceId = 0, ServerScriptService = place:GetService("ServerScriptService") }
function game:GetService(key)
	assert(key == "RunService")
	return {
		IsEdit = function()
			return true
		end,
	}
end
local workspace = {
	GetAttribute = function(_, key)
		return key == "TestHybridHouses" or key == "TestPackedHouses"
	end,
}
luau.load(install, { environment = { game = game, workspace = workspace } })()
local s = server.HouseFootings.Source
assert(luau.load(s))
assert(s:find("jobs <= 6", 1, true) and s:find("if finished == " .. plan.skins .. " then", 1, true))
assert(server.HouseCollapse.Source:find("local PACKED_ASSEMBLY_WAIT = 2", 1, true))
-- Exercise the real plan and dynamic URI matching with synthetic imports, keeping the native cook out of Lune.
local i = assert(s:find("local function start" .. level .. "(", 1, true))
local j = assert(s:find("local function bindMesh(", i, true))
local v = roblox.Vector3
local function center(box)
	return v.new(box[1], box[2], box[3])
end
local queue = {}
local start, finish =
	luau.load(s:sub(i, j - 1) .. "\nreturn start" .. level .. ",finish" .. level, {
		environment = {
			catalog = catalog,
			ModelAssets = models,
			Vector3 = v,
			center = center,
			TOLERANCE = 0.001,
			queue = queue,
			chosenSkins = {},
			activeCooks = 6,
		},
	})()
for name, group in catalog.groups do
	local model = luau.load(index[name].Source)()
	local bakes = {}
	local stats = start(name, model, bodies.hash, bakes)
	assert(#queue == group.count)
	local meshes = {}
	for id, job in queue do
		assert(id == job.chunk and job.name == name and job.key == group.parts[id].prefix)
		local box = model.chunks[id].box
		table.insert(meshes, 1, {
			Name = "c" .. id,
			MeshContent = { Uri = "rbxassetid://" .. group.asset .. id },
			Position = center(box),
			Size = v.new(box[4], box[5], box[6]),
			IsA = function(_, typeName)
				return typeName == "MeshPart"
			end,
		})
		bakes[job.key] = id
	end
	stats.remaining = 0
	finish({
		GetDescendants = function()
			return meshes
		end,
	}, stats, bakes, model)
	for _, part in meshes do
		assert(bakes[part.MeshContent.Uri] == tonumber(part.Name:sub(2)))
	end
	table.clear(queue)
end
server.HouseFootings.Source = original
pages:Destroy()
index.LocalBenchSkinCook:Destroy()
assert(roblox.serializePlace(place) == roblox.serializePlace(control), "non-test content changed")
print(
	"Verified r110, binary delta readback, reordered mock imports",
	level,
	plan.houses,
	plan.skins,
	plan.joints
)
