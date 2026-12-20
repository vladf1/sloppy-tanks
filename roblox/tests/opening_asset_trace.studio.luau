--!nocheck
-- Run in the disposable place before Play. Trace ordinary assets separately
-- from the packed damage skins, including calls that never return.
do
	assert(game.PlaceId == 0 and game:GetService("RunService"):IsEdit())
	local module = game.StarterPlayer.StarterPlayerScripts.SloppyTanks.OpeningAssets
	local source = module.Source
	local function after(needle, code)
		local first, last = string.find(source, needle, 1, true)
		assert(first and not string.find(source, needle, last + 1, true), needle)
		source = string.sub(source, 1, last) .. "\n" .. code .. string.sub(source, last + 1)
	end

	after(
		"local OpeningAssets = {}",
		[=[
local traceStarted = os.clock()
local function openingTrace(stage, ...)
	print("OpeningPhase", math.round((os.clock() - traceStarted) * 1000), stage, ContentProvider.RequestQueueSize, ...)
end
]=]
	)
	after(
		"run.pending += 1",
		[=[
	local traceKnown, traceCallbacks = {}, {}
	local traceSettled = false
	for _, part in parts do
		for _, uri in { part.MeshContent.Uri, part.TextureContent.Uri } do
			if uri then
				traceKnown[uri] = true
			end
		end
	end
	openingTrace("batch", parent.Name, #parts, run.pending)
	task.spawn(function()
		local began = os.clock()
		for _, afterSeconds in { 2, 4, 8, 16, 32 } do
			task.wait(math.max(0, afterSeconds - (os.clock() - began)))
			if traceSettled or not run.active then
				return
			end
			local missing, examples = 0, {}
			for uri in traceKnown do
				if not traceCallbacks[uri] then
					missing += 1
					if #examples < 8 then
						table.insert(examples, uri .. "=" .. ContentProvider:GetAssetFetchStatus(uri).Name)
					end
				end
			end
			openingTrace("pending", parent.Name, #parts, missing, table.concat(examples, ","))
		end
	end)
]=]
	)
	after("function(id, status)", "traceCallbacks[id] = true")
	after(
		"run.pending -= 1",
		[=[
		traceSettled = true
		openingTrace("batchDone", parent.Name, #parts, run.pending)
]=]
	)
	after(
		"local drawStarted: number? = nil",
		'openingTrace("replication", run.pending)\nlocal textureTrace = ""'
	)
	after("local vehicleTexture = false", "local fetchingTextures = {}")
	after("activeTextures += 1", "table.insert(fetchingTextures, id)")
	after(
		"meshLoading = meshLoading or spawnRetries > 0",
		[=[
				table.sort(fetchingTextures)
				local loading = table.concat(fetchingTextures, ",")
				local key = loading .. "|" .. tostring(meshLoading)
				if key ~= textureTrace then
					textureTrace = key
					openingTrace("renderer", meshLoading, loading)
				end
]=]
	)
	module.Source = source
end
