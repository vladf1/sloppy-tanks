--!strict
-- Server readiness says nothing about this client's content cache. Warm
-- the real MeshParts (including their textures) behind the opening hangar.
-- A raw mesh URL passed to PreloadAsync is treated as an image by Roblox.
local ContentProvider = game:GetService("ContentProvider")
local storage = game:GetService("ReplicatedStorage")
local Config = require(storage.Shared.Config)
local SceneryClones = require(script.Parent.SceneryClones)

local OpeningAssets = {}
local OPENING_LIMIT = 60
local REPLICATION_RETRY = 0.1
local DRAW_FETCH_LIMIT = 2
local PRELOAD_ATTEMPTS = 2
local active = false
local complete = false
local loaded, queued = 0, 0
local pending = 0
local requested: { [string]: boolean } = {}
local failed = 0
local previews: { [Instance]: boolean } = {}
local missingPreviews = #Config.VehicleOrder * #Config.Teams
local downloaded: { [string]: boolean } = {}
local downloads = 0

local function finish()
	active = false
	table.clear(requested)
	table.clear(downloaded)
end

-- The same geometry can carry different textures. Deduplicate the pair.
local function visibleParts(
	parent: Instance,
	previous: { [string]: boolean }?
): ({ MeshPart }, number)
	local seen = previous or {}
	local parts = {}
	local visible = 0
	for _, part in parent:GetDescendants() do
		if part:IsA("MeshPart") and part.Transparency < 1 then
			visible += 1
			local mesh, texture = part.MeshContent.Uri, part.TextureContent.Uri
			if mesh or texture then
				local key = (mesh or "") .. "|" .. (texture or "")
				if not seen[key] then
					seen[key] = true
					table.insert(parts, part)
				end
			end
		end
	end
	return parts, visible
end

local function preload(parent: Instance, parts: { MeshPart })
	queued += #parts
	pending += 1
	task.spawn(function()
		local ok = false
		for _ = 1, PRELOAD_ATTEMPTS do
			local errors = 0
			local fetched = pcall(function()
				ContentProvider:PreloadAsync(parts, function(id, status)
					if status ~= Enum.AssetFetchStatus.Success then
						errors += 1
					elseif active and not downloaded[id] then
						downloaded[id] = true
						downloads += 1
					end
				end)
			end)
			if fetched and errors == 0 then
				ok = true
				break
			end
		end
		if not ok then
			failed += 1
			warn("OpeningAssets: could not preload " .. parent.Name)
		end
		-- Check each batch when its preload finishes. The renderer can ask
		-- again later for an asset already fetched for the first draw.
		if active then
			for _, part in parts do
				for _, uri in { part.MeshContent.Uri, part.TextureContent.Uri } do
					if
						uri
						and ContentProvider:GetAssetFetchStatus(uri)
							== Enum.AssetFetchStatus.Loading
					then
						requested[uri] = true
					end
				end
			end
		end
		if previews[parent] ~= nil then
			previews[parent] = true
		end
		loaded += #parts
		pending -= 1
	end)
end

-- A preview can finish replicating after the field. Include late arrivals
-- while waiting for downloads, but never hold Play for an absent template.
local function preloadGarage()
	if missingPreviews == 0 then
		return
	end
	local garage = storage:FindFirstChild("GarageTanks")
	if garage then
		for _, model in garage:GetChildren() do
			if
				previews[model] == nil
				and #model:GetDescendants() == model:GetAttribute("PreviewDescendants")
			then
				previews[model] = false
				missingPreviews -= 1
				preload(model, visibleParts(model))
			end
		end
	end
end

function OpeningAssets.previewReady(model: Model): boolean
	return not active or previews[model] == true
end

function OpeningAssets.ready(): boolean
	return not active
end

-- Wait only on a launch whose start is under this client's control.
function OpeningAssets.waitForField(view, cancelled: () -> boolean): boolean
	local shown = -1
	while active do
		if cancelled() or storage:GetAttribute("BuildFailed") then
			return false
		end
		if storage:GetAttribute("WorldReady") then
			-- A single batch can take longer than the recovery clock. Report
			-- new successes while it runs, never polling or retries as progress.
			if shown ~= downloads then
				shown = downloads
				view.say("Preparing the battlefield", `MODELS AND TEXTURES    /    {shown} READY`)
			end
			view.advance(if complete then 0.65 + 0.3 * loaded / math.max(1, queued) else 0.6)
		else
			view.say("Preparing the battlefield", "BUILDING ARENA")
			view.advance(0.5)
		end
		task.wait()
	end
	return not cancelled()
end

-- Only the first untimed field is ours to hold. A live team match, another
-- player's ballot deadline or a different map must never wait on this join.
function OpeningAssets.init()
	active = true
	local began = os.clock()
	task.spawn(function()
		local arena: Instance? = nil
		local liveries = false
		local checkAt = 0
		local arenaParts = {}
		local field, trees = false, false
		while not complete do
			local match = storage:FindFirstChild("Match")
			if
				(match and match:GetAttribute("Phase") == "playing")
				or storage:GetAttribute("BuildFailed")
			then
				finish()
				return
			end
			preloadGarage()
			local bots = storage:FindFirstChild("BotLiveries")
			if not liveries and bots and #bots:GetChildren() == bots:GetAttribute("Pieces") then
				liveries = true
				preload(bots, visibleParts(bots))
			end
			local current = workspace:FindFirstChild("Arena")
			if current then
				if arena and arena ~= current then
					finish()
					return
				end
				arena = current
				local expected = current:GetAttribute("OpeningMeshes")
				-- Start fetching in parallel with replication, remembering which
				-- mesh/texture pairs have already been requested. A rebuilt room
				-- has Dressed but no initial server count.
				if not field and os.clock() >= checkAt then
					checkAt = os.clock() + REPLICATION_RETRY
					local parts, count = visibleParts(current, arenaParts)
					if #parts > 0 then
						preload(current, parts)
					end
					field = if expected
						then count >= expected
						else storage:GetAttribute("WorldReady") == true and current:GetAttribute(
							"Dressed"
						) == true
				end
				local version = current:GetAttribute("SceneryVersion")
				if not trees and SceneryClones.templatesReady(version) then
					trees = true
					local source = storage:FindFirstChild("SceneryClones")
					if version ~= 0 and source then
						preload(source, visibleParts(source))
					end
				end
			end
			complete = field
				and trees
				and liveries
				and arena ~= nil
				and SceneryClones.ready(arena:GetAttribute("SceneryVersion"))
			if os.clock() - began >= OPENING_LIMIT then
				finish()
				warn("OpeningAssets: timed out waiting for replicated parts")
				return
			end
			if not complete then
				task.wait()
			end
		end
		-- A cached request can complete while the renderer is still
		-- fetching a mesh for its first draw. Only follow in-flight work.
		local drawDeadline: number? = nil
		while os.clock() - began < OPENING_LIMIT do
			if pending == 0 then
				drawDeadline = drawDeadline or os.clock() + DRAW_FETCH_LIMIT
				if os.clock() >= drawDeadline then
					break
				end
				for id in requested do
					if ContentProvider:GetAssetFetchStatus(id) ~= Enum.AssetFetchStatus.Loading then
						requested[id] = nil
					end
				end
				if not next(requested) then
					break
				end
			end
			task.wait()
			preloadGarage()
		end
		finish()
		if pending > 0 then
			warn("OpeningAssets: timed out waiting for the content provider")
		end
		print(
			string.format(
				"OpeningAssets: %d parts in %.2f s, %d failures",
				loaded,
				os.clock() - began,
				failed
			)
		)
	end)
end

return OpeningAssets
