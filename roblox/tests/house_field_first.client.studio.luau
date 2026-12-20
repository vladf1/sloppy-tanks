-- Injected only for the field-first Studio comparison. These helpers run
-- in OpeningAssets, with its normal pending asset and draw checks.
local function observeArenaAssets(run: Launch, parent: Instance, parts: { MeshPart })
	local explicit = {}
	local observed: { [string]: MeshPart } = {}
	local ready, loading, unrequested = 0, 0, 0
	local function known(status: Enum.AssetFetchStatus?): boolean
		return status == nil
			or status == Enum.AssetFetchStatus.Success
			or status == Enum.AssetFetchStatus.Loading
	end
	for _, part in parts do
		local mesh, texture = part.MeshContent.Uri, part.TextureContent.Uri
		local meshStatus = if mesh then ContentProvider:GetAssetFetchStatus(mesh) else nil
		local texStatus = if texture then ContentProvider:GetAssetFetchStatus(texture) else nil
		if not known(meshStatus) or not known(texStatus) then
			unrequested += 1
			table.insert(explicit, part)
		elseif
			meshStatus == Enum.AssetFetchStatus.Loading
			or texStatus == Enum.AssetFetchStatus.Loading
		then
			loading += 1
			if mesh and meshStatus == Enum.AssetFetchStatus.Loading then
				observed[mesh] = part
			end
			if texture and texStatus == Enum.AssetFetchStatus.Loading then
				observed[texture] = part
			end
		else
			ready += 1
		end
	end
	print("ArenaRequestStatus", #parts, ready, loading, unrequested)
	run.justStaged = true
	run.queued += ready + loading
	run.loaded += ready
	if #explicit > 0 then
		preload(run, parent, explicit)
	end
	if next(observed) == nil then
		return
	end
	run.pending += 1
	task.spawn(function()
		while run.active and next(observed) do
			local fallback: { [MeshPart]: boolean } = {}
			for id, part in observed do
				local status = ContentProvider:GetAssetFetchStatus(id)
				if status == Enum.AssetFetchStatus.Success then
					observed[id] = nil
					if not run.downloaded[id] then
						run.downloaded[id] = true
						run.downloads += 1
						run.lastDownload = os.clock()
					end
				elseif status ~= Enum.AssetFetchStatus.Loading then
					observed[id] = nil
					fallback[part] = true
				end
			end
			if next(fallback) then
				local retry = {}
				for part in fallback do
					table.insert(retry, part)
				end
				preload(run, parent, retry)
			end
			if next(observed) then
				task.wait(REPLICATION_RETRY)
			end
		end
		run.loaded += loading
		run.pending -= 1
	end)
end

local function waitForOpeningHouses(run: Launch, deadline: number): boolean
	local arena = run.arena
	local event = storage:FindFirstChild("PackedFieldReady")
	local match = storage:FindFirstChild("Match")
	if
		not arena
		or not match
		or not event
		or not event:IsA("RemoteEvent")
		or arena:GetAttribute("PackedReleasePending") ~= true
		or (arena:GetAttribute("PackedMeshes") or 0) <= 0
		or match:GetAttribute("Phase") ~= "voting"
	then
		return false
	end
	local began = os.clock()
	local untilTime = math.min(began + 4, deadline)
	event:FireServer(arena)
	local cover = arena:FindFirstChild("Cover")
	local uris: { string }? = nil
	local quietSince: number? = nil
	local warmFolder = Instance.new("Folder")
	warmFolder.Name = "OpeningDamageWarmup"
	while
		run.active
		and arena.Parent
		and match:GetAttribute("Phase") == "voting"
		and os.clock() < untilTime
	do
		local expected = arena:GetAttribute("OpeningWaveMeshes")
		if expected == 0 then
			break
		end
		if not uris and cover and typeof(expected) == "number" and expected > 0 then
			local ids, count, raw = {}, 0, {}
			for _, model in cover:GetChildren() do
				local bodies = model:FindFirstChild("Bodies")
				if bodies and bodies:GetAttribute("OpeningWave") then
					for _, part in bodies:GetChildren() do
						if part:IsA("MeshPart") then
							count += 1
							if
								part.MeshContent.Uri and not part:GetAttribute("PackedHouseSkin")
							then
								local key = part.MeshContent.Uri
									.. "|"
									.. (part.TextureContent.Uri or "")
								raw[key] = part
							end
							for _, uri in { part.MeshContent.Uri, part.TextureContent.Uri } do
								if uri then
									ids[uri] = true
								end
							end
						end
					end
				end
			end
			if count == expected then
				for _, part in raw do
					local copy = part:Clone()
					copy:RemoveTag(Config.OpeningMeshTag)
					copy:ClearAllChildren()
					copy.Anchored = true
					copy.CanCollide = false
					copy.CanQuery = false
					copy.CanTouch = false
					copy.CastShadow = false
					copy.Transparency = 0
					copy.CFrame = WARM_POSITION
					copy.Parent = warmFolder
				end
				print("PriorityWaveWarmDraw", #warmFolder:GetChildren())
				warmFolder.Parent = workspace
				uris = {}
				for uri in ids do
					table.insert(uris, uri)
				end
			end
		end
		if uris then
			local ready = true
			for _, uri in uris do
				if ContentProvider:GetAssetFetchStatus(uri) ~= Enum.AssetFetchStatus.Success then
					ready = false
					break
				end
			end
			if ready then
				quietSince = quietSince or os.clock()
				if os.clock() - quietSince >= TEXTURE_QUIET_SECONDS then
					print("PriorityWaveReady", #uris, math.round((os.clock() - began) * 1000))
					warmFolder:Destroy()
					return true
				end
			else
				quietSince = nil
			end
		end
		task.wait(REPLICATION_RETRY)
	end
	warmFolder:Destroy()
	warn("PriorityWaveIncomplete", uris and #uris or -1)
	return true
end
