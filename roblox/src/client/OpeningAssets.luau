--!strict
-- Server readiness says nothing about this client's content cache. Warm
-- the real MeshParts (including their textures) behind the opening hangar.
-- A raw mesh URL passed to PreloadAsync is treated as an image by Roblox.
local ContentProvider = game:GetService("ContentProvider")
local storage = game:GetService("ReplicatedStorage")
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
				ContentProvider:PreloadAsync(parts, function(_, status)
					if status ~= Enum.AssetFetchStatus.Success then
						errors += 1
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

function OpeningAssets.previewReady(model: Model): boolean
	return not active or previews[model] == true or (complete and previews[model] == nil)
end

function OpeningAssets.ready(): boolean
	return not active
end

-- Wait only on a launch whose start is under this client's control.
function OpeningAssets.waitForField(view, cancelled: () -> boolean): boolean
	while active do
		if cancelled() or storage:GetAttribute("BuildFailed") then
			return false
		end
		if storage:GetAttribute("WorldReady") then
			view.say("Preparing the battlefield", "LOADING MODELS AND TEXTURES")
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
				active = false
				table.clear(requested)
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
						preload(model, visibleParts(model))
					end
				end
			end
			local bots = storage:FindFirstChild("BotLiveries")
			if not liveries and bots and #bots:GetChildren() == bots:GetAttribute("Pieces") then
				liveries = true
				preload(bots, visibleParts(bots))
			end
			local current = workspace:FindFirstChild("Arena")
			if current then
				if arena and arena ~= current then
					active = false
					table.clear(requested)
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
				active = false
				table.clear(requested)
				warn("OpeningAssets: timed out waiting for replicated parts")
				return
			end
			if not complete or pending > 0 then
				task.wait()
			end
		end
		while pending > 0 and os.clock() - began < OPENING_LIMIT do
			task.wait()
		end
		-- A cached request can complete while the renderer is still
		-- fetching a mesh for its first draw. Only follow in-flight work.
		local untilTime = math.min(began + OPENING_LIMIT, os.clock() + DRAW_FETCH_LIMIT)
		while next(requested) and os.clock() < untilTime do
			for id in requested do
				if ContentProvider:GetAssetFetchStatus(id) ~= Enum.AssetFetchStatus.Loading then
					requested[id] = nil
				end
			end
			if next(requested) then
				task.wait()
			end
		end
		table.clear(requested)
		active = false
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
