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
print("BenchOpeningClock", math.round(traceStarted * 1000))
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
	-- Older comparisons may have no full damage gate. Log from the existing
	-- scans when it is present, without checking or requesting extra assets.
	if source:find("function OpeningAssets.waitForSoloDamage(", 1, true) then
		after(
			"local parts: { MeshPart } = table.create(expected)",
			'openingTrace("damageWatch", expected)\nlocal nextPartTrace = 0'
		)
		after(
			"while #parts < expected and not cancelled() and os.clock() < deadline do",
			[=[
			if os.clock() >= nextPartTrace then
				openingTrace("damageReplicated", #parts, expected)
				nextPartTrace = os.clock() + 0.5
			end
]=]
		)
		after(
			"local pending = table.clone(assets)",
			'openingTrace("damageParts", #parts)\nlocal nextDamageTrace = 0'
		)
		after(
			"local batch, remaining, checked = {}, 0, 0",
			"local examples = if os.clock() >= nextDamageTrace then {} else nil"
		)
		after(
			"remaining += 1",
			[=[
				if examples and remaining <= 4 then
					local parent = part.Parent
					local cover = parent and parent.Parent
					local owner = not fieldOnly[uri] and cover and cover:GetAttribute("CoverId")
					examples[remaining] = `{if fieldOnly[uri] then "field" else "body"}:{uri}={status.Name}@{owner or "?"}`
				end
]=]
		)
		after(
			"retryActive = false\n\t\t\tend)\n\t\tend",
			[=[
		if examples or remaining == 0 then
			openingTrace("damagePending", remaining, checked, if examples then table.concat(examples, ",") else "")
			nextDamageTrace = os.clock() + 0.5
		end
]=]
		)
		after('print("OpeningDamageReady", expected)', 'openingTrace("damageReady", expected)')
		after("fieldReady = true", 'openingTrace("fieldReady")')
	end
	module.Source = source
end
