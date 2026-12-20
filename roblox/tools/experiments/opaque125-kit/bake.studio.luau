--!nocheck
-- Studio only. Bake Neighborhood meshes in six bounded workers before binding.
do
	assert(game.PlaceId == 0 and game:GetService("RunService"):IsEdit())
	local footings = game.ServerScriptService.SloppyTanks.HouseFootings
	local function patch(needle, replacement)
		local source = footings.Source
		local first, last = string.find(source, needle, 1, true)
		assert(first and not string.find(source, needle, last + 1, true), needle)
		footings.Source = string.sub(source, 1, first - 1) .. replacement .. string.sub(source, last + 1)
	end
	patch("local function bindMesh(", [==[local catalog = require(game.ServerStorage.LocalBenchPages.Metadata)
local chosenSkins = catalog.byUri
local activeCooks = 0
local jobs, peak, finished = 0, 0, 0
local queue = {}
type Bakes = { [string]: MeshPart }
-- Six workers across all shards, including the yielding native calls. A group
-- owns its cooked objects until every template has passed the original checks.
local function runQueue()
	while #queue > 0 do
		local job = table.remove(queue,1)
		local stats = job.stats
		jobs += 1
		peak = math.max(peak, jobs)
		assert(jobs <= 6, "cook limit exceeded")
		local started = os.clock()
		stats.peak = math.max(stats.peak, activeCooks)
		stats.waited = math.max(stats.waited, started - stats.started)
		local cooked
		local ok, err = pcall(function()
			local cook = require(game.ServerStorage.MeshIndexes.LocalBenchSkinCook)
			local content = cook(job.name, job.chunk, job.center, job.uri, stats)
			local partStart = os.clock()
			cooked = assert(game:GetService("AssetService"):CreateMeshPartAsync(content, { CollisionFidelity = Enum.CollisionFidelity.Box }))
			stats.part += os.clock() - partStart
			assert(cooked.HasSkinnedMesh and cooked.MeshContent.SourceType == Enum.ContentSourceType.Opaque)
			assert(not job.bakes[job.uri], "duplicate bake " .. job.uri)
			job.bakes[job.uri] = cooked
			cooked = nil
		end)
		if cooked then cooked:Destroy() end
		if not ok then
			warn("BenchDonorError",job.name,job.chunk,job.uri,err)
			stats.failed = true
		end
		stats.maxCook = math.max(stats.maxCook,os.clock()-started)
		stats.remaining -= 1
		jobs -= 1
		finished += 1
		if finished == 125 then
			assert(jobs == 0)
			print("BenchCookPeak", "cap6", peak, finished)
		end
	end
	activeCooks -= 1
end
local function bakeVariantSkins(loaded, name, bakes: Bakes, hash)
	local group = catalog.groups[name]
	if not group then return nil end
	assert(hash == group.hash, "stale local group")
	local stats = {decode=0, skin=0, faces=0, content=0, part=0, started = os.clock(), maxCook = 0, waited = 0, peak = 0, remaining = 0, failed = false, group = name}
	local pending = {}
	local visited = {}
	for _, skin in loaded:GetDescendants() do
		if skin:IsA("MeshPart") then
			local uri = skin.MeshContent.Uri
			local expected = assert(chosenSkins[uri], "unknown URI " .. tostring(uri))
			local id = expected.chunk
			assert(expected.group == name and group.parts[id] == expected and skin.Name == "c" .. id, "wrong shard or chunk")
			assert(not visited[uri], "duplicate asset")
			visited[uri] = true
			table.insert(pending, {stats=stats, bakes=bakes, name=name, chunk=id, center=skin.Position, uri=uri})
		end
	end
	assert(#pending == group.count, "incomplete shard")
	stats.remaining = #pending
	for _, job in pending do table.insert(queue,job) end
	while activeCooks < 6 and #queue > 0 do
		activeCooks += 1
		task.spawn(runQueue)
	end
	while stats.remaining > 0 do task.wait() end
	assert(not stats.failed,"at least one local cook failed")
	return stats
end

local function bindMesh(]==])
	patch("moving: boolean\n)", [==[moving: boolean,
	bakes: Bakes
): MeshPart]==])
	patch("pack: Pack\n): Houses", [==[pack: Pack,
	bakes: Bakes, stats
): Houses]==])
	patch("bindMesh(part, root, batch, index.chunks[id], chunks, house.sources, moving)",
		[==[part = bindMesh(part, root, batch, index.chunks[id], chunks, house.sources, moving, bakes)]==])
	patch("part:AddTag(Config.OpeningMeshTag)", [==[part:AddTag(Config.OpeningMeshTag)
	return part]==])
	patch("local model: Model?", [==[local model: Model?
	-- Only this group owns its temporary parts. URI strings survive wrapper collection.
	local bakes: Bakes = {}]==])
	patch("model = loaded\n\t\treturn templates(loaded, index, bodies.chunks, require(ruins) :: Ruins, pack)", [==[model = loaded
		local stats = bakeVariantSkins(loaded, name, bakes, index.hash)
		return templates(loaded, index, bodies.chunks, require(ruins) :: Ruins, pack, bakes, stats)]==])
	patch("part:ClearAllChildren()\n\troot.CFrame", [==[local selected = chosenSkins[uri]
	if selected then
		assert(selected.chunk == id, "wrong target for " .. uri)
		local baked = assert(bakes[uri], "missing bake for " .. uri)
		-- Keep the donor itself. Its decoded content must still be owned
		-- when the cached template is cloned for a joining client.
		assert(baked ~= part and baked.Parent == nil and baked.Archivable, "invalid donor " .. uri)
		assert((baked.MeshSize - size).Magnitude < TOLERANCE, "wrong donor bounds " .. uri)
		baked.Name, baked.Size, baked.CFrame = part.Name, part.Size, part.CFrame
		baked:SetAttribute("BenchDonorTemplate", uri)
		-- The uploaded MeshPart stays in the disposable imported model.
		-- The unchanged remainder of bindMesh moves the original root onto the donor.
		part = baked
		local source = part.MeshContent.SourceType
		assert(source == Enum.ContentSourceType.Opaque and part.HasSkinnedMesh, "bad applied mesh " .. uri)
	end
	part:ClearAllChildren()
	root.CFrame]==])
	patch("assert(not next(parts) and not next(roots), \"unmapped rig\")", [==[assert(not next(parts) and not next(roots), "unmapped rig")
	-- Verify the builder retained each actual cooked object exactly once.
	-- Do not transfer ownership to the cache if any rig is incomplete.
	local seen = {}
	local donors, joints = 0, 0
	for owner, house in houses do
		for _, template in house.parts do
			local uri = template:GetAttribute("BenchDonorTemplate")
			if uri then
				local expected = assert(chosenSkins[uri])
				local same = bakes[uri] == template
				assert(same and not seen[uri] and template.Parent == nil, "wrong donor identity " .. uri)
				assert(template.Name == "c" .. expected.chunk and template:GetAttribute("PackedHouseSkin"))
				local root = assert(template:FindFirstChild("r" .. expected.chunk), "missing donor root " .. uri)
				assert(stats and stats.group == expected.group and expected.owner == owner, "wrong donor target")
				assert(#root:GetChildren() == expected.joints, "wrong donor joint count")
				joints += expected.joints
				donors += 1
				seen[uri] = true
			end
		end
	end
	for uri in bakes do
		assert(seen[uri], "unused donor template " .. uri)
	end
	if stats then
		local group = catalog.groups[stats.group]
		assert(group.count == donors and group.joints == joints and stats.peak > 0 and stats.peak <= 6)
		print("BenchCookStages", stats.group, math.round(stats.decode*1000), math.round(stats.skin*1000),
			math.round(stats.faces*1000), math.round(stats.content*1000), math.round(stats.part*1000))
		print("BenchDonorGroup", stats.group, donors, joints, stats.peak, math.round(1000*stats.waited),
			math.round(1000*stats.maxCook), math.round(1000*(os.clock()-stats.started)))
	end]==])
	patch("if model then\n\t\tmodel:Destroy()", [==[if not ok or not result then
		for _, unused in bakes do
			unused:Destroy()
		end
	end
	table.clear(bakes)
	if model then
		model:Destroy()]==])
end
