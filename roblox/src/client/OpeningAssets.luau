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
local previews: { [Instance]: boolean } = {}
local missingPreviews = #Config.VehicleOrder * #Config.Teams

-- A replay can start while a timed-out preload is still returning.
-- Its callbacks must only affect the arena that requested it.
local function newLaunch(arena: Instance?)
	return {
		arena = arena,
		active = false,
		complete = false,
		loaded = 0,
		queued = 0,
		pending = 0,
		requested = {} :: { [string]: boolean },
		failed = 0,
		downloaded = {} :: { [string]: boolean },
		downloads = 0,
	}
end

type Launch = typeof(newLaunch(nil))
local launch = newLaunch(nil)

local function finish(run: Launch)
	run.active = false
	table.clear(run.requested)
	table.clear(run.downloaded)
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

local function preload(run: Launch, parent: Instance, parts: { MeshPart })
	run.queued += #parts
	run.pending += 1
	task.spawn(function()
		local ok = false
		for _ = 1, PRELOAD_ATTEMPTS do
			local errors = 0
			local fetched = pcall(function()
				ContentProvider:PreloadAsync(parts, function(id, status)
					if status ~= Enum.AssetFetchStatus.Success then
						errors += 1
					elseif run.active and not run.downloaded[id] then
						run.downloaded[id] = true
						run.downloads += 1
					end
				end)
			end)
			if not run.active or (fetched and errors == 0) then
				ok = true
				break
			end
		end
		if not ok then
			run.failed += 1
			warn("OpeningAssets: could not preload " .. parent.Name)
		end
		-- Check each batch when its preload finishes. The renderer can ask
		-- again later for an asset already fetched for the first draw.
		if run.active then
			for _, part in parts do
				for _, uri in { part.MeshContent.Uri, part.TextureContent.Uri } do
					if
						uri
						and ContentProvider:GetAssetFetchStatus(uri)
							== Enum.AssetFetchStatus.Loading
					then
						run.requested[uri] = true
					end
				end
			end
		end
		if previews[parent] ~= nil then
			previews[parent] = true
		end
		run.loaded += #parts
		run.pending -= 1
	end)
end

-- A preview can finish replicating after the field. Include late arrivals
-- while waiting for downloads, but never hold Play for an absent template.
local function preloadGarage(run: Launch)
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
				preload(run, model, visibleParts(model))
			end
		end
	end
end

function OpeningAssets.previewReady(model: Model): boolean
	return not launch.active or previews[model] == true
end

function OpeningAssets.ready(): boolean
	return not launch.active
end

-- Warm the opening arena while the player browses. Only a private Solo
-- deployment can request a new wait after this first arena goes away.
local function prepare(run: Launch)
	run.active = true
	local began = os.clock()
	task.spawn(function()
		local liveries = false
		local checkAt = 0
		local arenaParts = {}
		local field, trees = false, false
		while run.active and not run.complete do
			local match = storage:FindFirstChild("Match")
			if
				(match and match:GetAttribute("Phase") == "playing")
				or storage:GetAttribute("BuildFailed")
			then
				finish(run)
				return
			end
			preloadGarage(run)
			local bots = storage:FindFirstChild("BotLiveries")
			if not liveries and bots and #bots:GetChildren() == bots:GetAttribute("Pieces") then
				liveries = true
				preload(run, bots, visibleParts(bots))
			end
			local current = workspace:FindFirstChild("Arena")
			if current then
				if run.arena and run.arena ~= current then
					finish(run)
					return
				end
				run.arena = current
				local expected = current:GetAttribute("OpeningMeshes")
				-- Start fetching in parallel with replication, remembering which
				-- mesh/texture pairs have already been requested. Dressed and
				-- WorldReady can both arrive before the expected count.
				if not field and os.clock() >= checkAt then
					checkAt = os.clock() + REPLICATION_RETRY
					local parts, count = visibleParts(current, arenaParts)
					if #parts > 0 then
						preload(run, current, parts)
					end
					field = expected ~= nil and count >= expected
				end
				local version = current:GetAttribute("SceneryVersion")
				if not trees and SceneryClones.templatesReady(version) then
					trees = true
					local source = storage:FindFirstChild("SceneryClones")
					if version ~= 0 and source then
						preload(run, source, visibleParts(source))
					end
				end
			end
			run.complete = field
				and trees
				and liveries
				and current ~= nil
				and SceneryClones.ready(current:GetAttribute("SceneryVersion"))
			if os.clock() - began >= OPENING_LIMIT then
				finish(run)
				warn("OpeningAssets: timed out waiting for replicated parts")
				return
			end
			if not run.complete then
				task.wait()
			end
		end
		-- A cached request can complete while the renderer is still
		-- fetching a mesh for its first draw. Only follow in-flight work.
		local drawDeadline: number? = nil
		while run.active and os.clock() - began < OPENING_LIMIT do
			if run.pending == 0 then
				drawDeadline = drawDeadline or os.clock() + DRAW_FETCH_LIMIT
				if os.clock() >= drawDeadline then
					break
				end
				for id in run.requested do
					if ContentProvider:GetAssetFetchStatus(id) ~= Enum.AssetFetchStatus.Loading then
						run.requested[id] = nil
					end
				end
				if not next(run.requested) then
					break
				end
			end
			task.wait()
			preloadGarage(run)
		end
		if not run.active then
			return
		end
		finish(run)
		if run.pending > 0 then
			warn("OpeningAssets: timed out waiting for the content provider")
		end
		print(
			string.format(
				"OpeningAssets: %d parts in %.2f s, %d failures",
				run.loaded,
				os.clock() - began,
				run.failed
			)
		)
	end)
end

function OpeningAssets.init()
	prepare(launch)
end

-- Wait only on a launch whose start is under this client's control.
function OpeningAssets.waitForField(view, cancelled: () -> boolean, arena: Instance?): boolean
	if arena and launch.arena ~= arena then
		finish(launch)
		launch = newLaunch(arena)
		prepare(launch)
	end
	local run = launch
	local shown = -1
	while run.active do
		if cancelled() or storage:GetAttribute("BuildFailed") then
			return false
		end
		if storage:GetAttribute("WorldReady") then
			-- A single batch can take longer than the recovery clock. Report
			-- new successes while it runs, never polling or retries as progress.
			if shown ~= run.downloads then
				shown = run.downloads
				view.say("Preparing the battlefield", `MODELS AND TEXTURES    /    {shown} READY`)
			end
			view.advance(
				if run.complete then 0.65 + 0.3 * run.loaded / math.max(1, run.queued) else 0.6
			)
		else
			view.say("Preparing the battlefield", "BUILDING ARENA")
			view.advance(0.5)
		end
		task.wait()
	end
	return run == launch and not cancelled()
end

return OpeningAssets
