--!nocheck
-- Studio only. Bake Superstress meshes in six bounded workers before binding.
do
	assert(game.PlaceId == 0 and game:GetService("RunService"):IsEdit())
	assert(workspace:GetAttribute("TestHybridHouses")==true and workspace:GetAttribute("TestPackedHouses")==true)
	local footings = game.ServerScriptService.SloppyTanks.HouseFootings
	local function patch(needle, replacement)
		local source = footings.Source
		local first, last = string.find(source, needle, 1, true)
		assert(first and not string.find(source, needle, last + 1, true), needle)
		footings.Source = string.sub(source, 1, first - 1) .. replacement .. string.sub(source, last + 1)
	end
	-- Never turn this benchmark on for a different map in the same match.
	local function restrictMap(signature, earlyReturn)
		patch(signature, signature .. "\n\tif mapId ~= \"Superstress\" then return" .. earlyReturn .. " end")
	end
	restrictMap("function HouseFootings.hasPacked(mapId: string): boolean", " false")
	restrictMap("function HouseFootings.preparePacked(mapId: string, sourceHash: string)", "")
	patch("local function bindMesh(", [==[local catalog = require(game.ServerStorage.LocalBenchPages.Metadata)
local chosenSkins = {}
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
			if stats.closed then return end
			local cook = require(game.ServerStorage.MeshIndexes.LocalBenchSkinCook)
			local content = cook(job.name, job.chunk, job.center, job.key, stats)
			local partStart = os.clock()
			cooked = assert(game:GetService("AssetService"):CreateMeshPartAsync(content, { CollisionFidelity = Enum.CollisionFidelity.Box }))
			stats.part += os.clock() - partStart
			assert(cooked.HasSkinnedMesh and cooked.MeshContent.SourceType == Enum.ContentSourceType.Opaque)
			if stats.closed then return end
			assert(not job.bakes[job.key], "duplicate bake " .. job.key)
			job.bakes[job.key] = cooked
			cooked = nil
		end)
		if cooked then cooked:Destroy() end
		if not ok then
			warn("BenchDonorError",job.name,job.chunk,job.key,err)
			stats.failed = true
		end
		stats.maxCook = math.max(stats.maxCook,os.clock()-started)
		stats.remaining -= 1
		jobs -= 1
		finished += 1
		if finished == 10 then
			assert(jobs == 0)
			print("BenchCookPeak", "cap6", peak, finished)
		end
	end
	activeCooks -= 1
end
local function startSuperstress(name, index, sourceHash, bakes)
 local group=catalog.groups[name]
 if not group then
  assert(not name:match("^HouseHybrid_Superstress_"),"unknown Superstress shard")
  return nil
 end
 assert(index.hash==group.hash and index.sourceHash==sourceHash and sourceHash==catalog.sourceHash)
 assert(ModelAssets[name].id==group.asset and #index.chunks==group.count)
 local stats={decode=0,skin=0,faces=0,content=0,part=0,started=os.clock(),maxCook=0,waited=0,peak=0,remaining=group.count,failed=false,group=name,closed=false}
 local pending={}
 for owner,batches in index.models do
  for _,batch in batches do
   local id=batch.chunk
   local entry=assert(group.parts[id])
   assert(entry.chunk==id and entry.owner==owner and not pending[id])
   assert(entry.joints==#batch.sources and entry.joints==#batch.bodies)
   pending[id]={name=name,chunk=id,center=center(index.chunks[id].box),key=entry.prefix,stats=stats,bakes=bakes}
  end
 end
 assert(#pending==group.count)
 for _,job in pending do table.insert(queue,job) end
 print("BenchOverlapPlan", name,"pre",#pending)
 while activeCooks<6 do
  activeCooks+=1
  task.defer(runQueue)
 end
 return stats
end
local function finishSuperstress(loaded,stats,bakes,index)
 if not stats then return end
 local name=stats.group
 local group=catalog.groups[name]
 print("BenchOverlapImport",name,math.round((os.clock()-stats.started)*1000),stats.remaining)
 local seen={}
 local count,err=0,0
 for _,skin in loaded:GetDescendants() do
  if not skin:IsA("MeshPart") then continue end
  local id=assert(tonumber(skin.Name:match("^c([1-9]%d*)$")))
  local entry=assert(group.parts[id])
  local uri=skin.MeshContent.Uri
  assert(uri and uri:match("^rbxassetid://[1-9]%d*$") and not chosenSkins[uri] and not seen[id])
  local box=index.chunks[id].box
  err=math.max(err,(skin.Position-center(box)).Magnitude)
  assert(err<TOLERANCE and (skin.Size-Vector3.new(box[4],box[5],box[6])).Magnitude<TOLERANCE)
  seen[id]=uri
  count+=1
  chosenSkins[uri]=entry
 end
 assert(count==group.count)
 print("BenchOverlapCenter",name,err)
 while stats.remaining>0 do task.wait() end
 assert(not stats.failed,"at least one Superstress cook failed")
 -- Re-key the group-local products only after validating the imported subassets.
 for id,uri in seen do
  local key=group.parts[id].prefix
  bakes[uri]=assert(bakes[key],"missing Superstress donor")
  bakes[key]=nil
 end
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
	local bakes: Bakes = {}
 local stats]==])
 patch("local loaded = InsertService:LoadAsset(upload.id)",[==[stats=startSuperstress(name,index,sourceHash,bakes)
  local loaded = InsertService:LoadAsset(upload.id)]==])
	patch("model = loaded\n\t\treturn templates(loaded, index, bodies.chunks, require(ruins) :: Ruins, pack)", [==[model = loaded
		finishSuperstress(loaded,stats,bakes,index)
		return templates(loaded, index, bodies.chunks, require(ruins) :: Ruins, pack, bakes, stats)]==])
	patch("part:ClearAllChildren()\n\troot.CFrame", [==[local selected = if moving then chosenSkins[uri] else nil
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
	patch("if model then\n\t\tmodel:Destroy()", [==[if stats then stats.closed=true end
	if not ok or not result then
		for _, unused in bakes do
			unused:Destroy()
		end
	end
	table.clear(bakes)
	if model then
		model:Destroy()]==])
end
