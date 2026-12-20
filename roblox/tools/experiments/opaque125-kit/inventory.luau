-- Scratch-only, run via the AB driver. Independent of any live server counts.
local fs, luau, serde = require("@lune/fs"), require("@lune/luau"), require("@lune/serde")
local function load(name)
	local source = fs.readFile("roblox/src/meshes/" .. name .. ".luau")
	return luau.load(source, { debugName = name })()
end
local bodies = load("Bodies_Neighborhood")
local ruins = load("Ruins_Neighborhood")
local modelAssets = luau.load(fs.readFile("roblox/src/shared/ModelAssets.luau"))()
local raw, all, pack, seenSources, shards = {}, {}, {}, {}, {}
local function count(seen)
	local n = 0
	for _ in seen do
		n += 1
	end
	return n
end
for _, part in bodies.chunks do
	assert(not part.template, "Include aliases in the expected URI calculation")
end
for i = 1, 3 do
	local name = string.format("HouseHybrid_Neighborhood_%02d", i)
	local index = load(name)
	assert(index.sourceHash == bodies.hash and modelAssets[name].hash == index.hash, name)
	shards[name] = index.hash
	local seenChunks = {}
	for cover, batches in index.models do
		assert(not pack[cover])
		local p = { joints = 0, skins = #batches, raw = 0, stock = 0 }
		local sources = {}
		for _, batch in batches do
			assert(#batch.sources == #batch.bodies and index.chunks[batch.chunk] and not seenChunks[batch.chunk])
			seenChunks[batch.chunk] = true
			for n, source in batch.sources do
				assert(not sources[source] and bodies.chunks[source])
				sources[source] = batch.bodies[n]
				p.joints += 1
			end
		end
		local function original(id, body, packed)
			assert(bodies.chunks[id])
			all[id] = true
			p.stock += 1
			if packed then
				assert(sources[id] == body)
				sources[id] = nil
				seenSources[id] = true
			else
				assert(sources[id] == nil)
				raw[id] = true
				p.raw += 1
			end
		end
		local r = ruins[cover]
		for _, id in r.ruin do
			original(id, 0, true)
		end
		for n, b in r.bodies do
			local packed = b.stub or b.glass or b.brick or (b.roof and (b.sheet or b.floor))
			for _, id in b.chunks do
				original(id, n, packed)
			end
		end
		assert(p.stock == p.joints + p.raw and not next(sources))
		pack[cover] = p
	end
	assert(count(seenChunks) == #index.chunks)
end
for id, r in ruins do
	if r.bodies and not r.tower then
		assert(pack[id])
	end
end
local stats = {
	source = bodies.hash,
	houses = count(pack),
	stock = 0,
	raw = 0,
	skins = 0,
	joints = 0,
	rawIds = count(raw),
	stockIds = count(all),
	perHouse = {},
	shards = shards,
}
for id, p in pack do
	for key, value in p do
		stats[key] += value
	end
	stats.perHouse[tostring(id)] = p
end
stats.hybrid = stats.raw + stats.skins
stats.hybridIds = stats.rawIds + stats.skins
assert(
	stats.houses == 37
		and stats.stock == 2021
		and stats.stockIds == 2017
		and stats.skins == 125
		and stats.joints == 1085
)
print(serde.encode("json", stats))
