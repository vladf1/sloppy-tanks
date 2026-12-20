local fs, luau, serde = require("@lune/fs"), require("@lune/luau"), require("@lune/serde")
local function read(name)
	return luau.load(fs.readFile("roblox/src/" .. name .. ".luau"))()
end
local images = read("meshes/Images")
local uploads = read("shared/ImageAssets")
local out = { parts = {}, groups = {} }
for i = 1, 3 do
	local group = string.format("HouseHybrid_Neighborhood_%02d", i)
	local source = read("meshes/" .. group)
	local summary = { parts = 0, joints = 0 }
	out.groups[group] = summary
	for owner, batches in source.models do
		for _, batch in batches do
			local name = owner .. "/c" .. batch.chunk
			assert(not out.parts[name])
			local entry = source.chunks[batch.chunk]
			local texture
			if entry.image then
				local image = images.models[entry.image]
				local upload = assert(uploads[image.name])
				assert(
					image.hash == upload.hash
						and image.preferReservedNeighborhood
						and image.name == "textures_houses_solar"
				)
				texture = "rbxassetid://" .. tostring(upload.id)
			end
			local size = {}
			for k = 4, 6 do
				size[k - 3] = entry.box[k]
			end
			out.parts[name] = {
				group = group,
				hash = source.hash,
				sources = batch.sources,
				bodies = batch.bodies,
				chunk = batch.chunk,
				texture = texture,
				size = size,
			}
			summary.parts += 1
			summary.joints += #batch.sources
		end
	end
end
print(serde.encode("json", out))
