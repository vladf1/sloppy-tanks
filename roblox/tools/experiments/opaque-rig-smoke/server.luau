assert(game.PlaceId == 0 and game:GetService("RunService"):IsStudio())
local service = game:GetService("AssetService")
local physics = game:GetService("PhysicsService")
if not physics:IsCollisionGroupRegistered("Cover") then
	physics:RegisterCollisionGroup("Cover")
end
game.Players.CharacterAutoLoads = false
local pages = game.ServerStorage.LocalBenchPages
local index = game.ServerStorage.MeshIndexes
local catalog = require(pages.Metadata)
local cook = require(pages.Cook)
local original = require(pages.Original)
local candidate = require(pages.Candidate)
local models = require(game.ReplicatedStorage.Shared.ModelAssets)
local M = require(game.ReplicatedStorage.Shared.Config).M
assert(M == 3)
local function close(a, b)
	assert((a - b).Magnitude < 0.001, tostring(a) .. " vs " .. tostring(b))
end
local function inspect(content)
	local mesh = assert(service:CreateEditableMeshAsync(content, { FixedSize = true }))
	local ok, result = pcall(function()
		local joints, byId = {}, {}
		for _, id in mesh:GetBones() do
			local name = mesh:GetBoneName(id)
			local p = mesh:GetBoneParent(id)
			assert(not joints[name])
			joints[name] =
				{ bind = mesh:GetBoneCFrame(id), vertices = 0, parent = if p and p ~= 0
					then mesh:GetBoneName(p)
					else nil }
			byId[id] = joints[name]
		end
		local vertices = mesh:GetVertices()
		for i, v in vertices do
			local influences = 0
			local weights = mesh:GetVertexBoneWeights(v)
			for j, id in mesh:GetVertexBones(v) do
				local weight = weights[j]
				if weight and weight > 0 then
					assert(math.abs(weight - 1) < 0.0001)
					byId[id].vertices += 1
					influences += 1
				end
			end
			assert(influences == 1)
			if i % 2048 == 0 then
				task.wait()
			end
		end
		return { joints = joints, vertices = #vertices, faces = #mesh:GetFaces() }
	end)
	mesh:Destroy()
	assert(ok, tostring(result))
	return result
end
local function compare(row, a, b)
	local uri, opaque = inspect(a.MeshContent), inspect(b.MeshContent)
	local root = "r" .. row.chunk
	local count, different, extra, maxPos, maxAngle = 0, 0, 0, 0, 0
	for name, one in uri.joints do
		count += 1
		local other = assert(opaque.joints[name], name)
		local delta = one.bind:ToObjectSpace(other.bind)
		local _, angle = delta:ToAxisAngle()
		maxPos = math.max(maxPos, delta.Position.Magnitude)
		maxAngle = math.max(maxAngle, math.abs(angle))
		if
			one.vertices ~= other.vertices
			or one.parent ~= other.parent
			or (name == root) ~= (one.vertices == 0)
			or (name ~= root and one.parent ~= root)
		then
			different += 1
		end
	end
	for name in opaque.joints do
		if not uri.joints[name] then
			extra += 1
		end
	end
	local same = count == row.joints + 1
		and different == 0
		and extra == 0
		and maxPos < 0.001
		and maxAngle < 0.001
		and uri.vertices == opaque.vertices
		and uri.faces == opaque.faces
	print(
		"RigNative",
		row.level,
		if same then "MATCH" else "DIFFERENT",
		count,
		different,
		extra,
		maxPos,
		maxAngle,
		uri.vertices,
		opaque.vertices,
		uri.faces,
		opaque.faces
	)
	return same
end
local display = Instance.new("Folder")
display.Name = "RigSmoke"
local model, donor
local function make(n, row)
	local group = require(index[row.group])
	local bodies = require(index["Bodies_" .. row.level])
	local upload = models[row.group]
	assert(
		upload.id == tonumber(row.asset)
			and upload.hash == row.hash
			and group.hash == row.hash
			and group.sourceHash == row.sourceHash
			and bodies.hash == row.sourceHash
	)
	local batch
	for _, b in group.models[row.owner] do
		if b.chunk == row.chunk then
			assert(not batch)
			batch = b
		end
	end
	assert(batch and #batch.sources == row.joints)
	for i, source in batch.sources do
		assert(source == row.sources[i] and batch.bodies[i] == row.bodies[i])
	end
	local entry = group.chunks[row.chunk]
	assert(not entry.image and not entry.seeThrough)
	local box = entry.box
	local center = Vector3.new(box[1], box[2], box[3])
	local size = Vector3.new(box[4], box[5], box[6])
	model = game:GetService("InsertService"):LoadAsset(upload.id)
	local name = "c" .. row.chunk
	local source = assert(model:FindFirstChild(name, true))
	local rig = assert(model:FindFirstChild("r" .. row.chunk, true))
	assert(source:IsA("MeshPart") and source.HasSkinnedMesh and rig:IsA("Bone") and #rig:GetChildren() == row.joints)
	close(source.Position, center)
	close(source.Size, size)
	local uri = source.MeshContent.Uri
	assert(uri and uri:match("^rbxassetid://[1-9]%d*$") and not catalog.byUri[uri])
	row.uri = uri
	catalog.byUri[uri] = row
	local content = cook(row.group, row.chunk, center, uri, { decode = 0, skin = 0, faces = 0, content = 0 })
	donor = assert(service:CreateMeshPartAsync(content, { CollisionFidelity = Enum.CollisionFidelity.Box }))
	assert(donor.HasSkinnedMesh and donor.MeshContent.SourceType == Enum.ContentSourceType.Opaque)
	close(donor.MeshSize, source.MeshSize)
	local baseline, root = source:Clone(), rig:Clone()
	root.Parent = rig.Parent
	original(baseline, root, batch, entry, bodies.chunks, {}, true)
	local sources = {}
	local template = candidate.bind(source, rig, batch, entry, bodies.chunks, sources, true, { [uri] = donor })
	assert(template == donor and template.Parent == nil and template:GetAttribute("BenchDonorTemplate") == uri)
	local house = { parts = { template }, sources = sources, pack = "HouseHybrid" }
	candidate.cache[row.level] = { [row.owner] = house }
	donor = nil
	model:Destroy()
	model = nil
	-- Drop imported wrappers before cloning the actual cached donor.
	task.wait()
	local delta = Vector3.new(270, 0, -195)
	local offset = delta * ((n - 1) * 2)
	local frame = CFrame.new(Vector3.new(0, 700, 0) + offset)
	baseline.CFrame = frame * baseline.CFrame
	local clone = candidate.clone(row.level, row.owner, frame + delta, true)
	assert(clone and clone.hybrid and #clone.parts == 1)
	local opaque = clone.parts[1]
	assert(
		opaque ~= template
			and opaque.MeshContent.SourceType == Enum.ContentSourceType.Opaque
			and opaque:GetAttribute("BenchDonorTemplate") == uri
	)
	close(opaque.Size, baseline.Size)
	close(opaque.MeshSize, baseline.MeshSize)
	close(opaque.Position, baseline.Position + delta)
	local holder = Instance.new("Folder")
	holder.Name = row.level
	holder:SetAttribute("Chunk", row.chunk)
	holder:SetAttribute("Joints", row.joints)
	holder:SetAttribute("Uri", uri)
	holder:SetAttribute("Owner", row.owner)
	baseline.Name, opaque.Name = "Original", "Opaque"
	baseline.Parent, opaque.Parent = holder, holder
	holder.Parent = display
	print("RigDonor", row.level, row.owner, row.chunk, row.joints, uri, tostring(opaque.MeshSize))
end
local ok, err = pcall(function()
	for n, row in catalog.rows do
		make(n, row)
	end
	display.Parent = workspace
	for _, row in catalog.rows do
		local pair = display[row.level]
		local read, same = pcall(compare, row, pair.Original, pair.Opaque)
		if not read then
			warn("RigNative", row.level, "UNAVAILABLE", tostring(same))
		end
	end
	print("RigSmokeServerDone")
end)
if model then
	model:Destroy()
end
if donor then
	donor:Destroy()
end
if not ok then
	display:Destroy()
	for _, houses in candidate.cache do
		for _, house in houses do
			house.parts[1]:Destroy()
		end
	end
	table.clear(candidate.cache)
	error("RigSmokeFailure " .. tostring(err))
end
