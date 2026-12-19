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

-- PreloadAsync and the Garage viewport both report success before the world
-- renderer fetches these meshes. Keep one local copy per distinct draw asset
-- below the field until the first live tank takes over. No joints or queries.
local WARMUP_DEPTH = 60
local SPAWN_HANDOFF_SECONDS = 1
local staged: Folder? = nil
local stagedPairs: { [string]: boolean } = {}
local stagedAssets: { [string]: boolean } = {}
local spawned = false

-- A replay can start while a timed-out preload is still returning.
-- Its callbacks must only affect the arena that requested it.
local function newLaunch(arena: Instance?)
	return {
		arena = arena,
		active = false,
		complete = false,
		loaded = 0,
		justStaged = false,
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

local function preloadVehicle(run: Launch, source: Instance)
	-- Preview readiness is per model. Each team's copy must wait for shared
	-- tracks and turret pieces even if another preview requested them first.
	local parts = visibleParts(source)
	if not spawned and #parts > 0 then
		local folder = staged or Instance.new("Folder")
		if not staged then
			folder.Name = "VehicleWarmup"
			folder.Parent = workspace
			staged = folder
		end
		for _, part in parts do
			local mesh, texture = part.MeshContent.Uri, part.TextureContent.Uri
			local key = (mesh or "") .. "|" .. (texture or "")
			if stagedPairs[key] then
				continue
			end
			stagedPairs[key] = true
			run.justStaged = true
			for _, uri in { mesh, texture } do
				if uri then
					stagedAssets[uri] = true
					run.requested[uri] = true
				end
			end
			local copy = part:Clone()
			copy:ClearAllChildren()
			copy.Anchored = true
			copy.CanCollide = false
			copy.CanTouch = false
			copy.CanQuery = false
			copy.CastShadow = false
			copy.CFrame = CFrame.new(0, -WARMUP_DEPTH, 0)
			copy.Parent = folder
		end
	end
	preload(run, source, parts)
end

function OpeningAssets.spawned()
	if spawned then
		return
	end
	spawned = true
	local folder = staged
	staged = nil
	table.clear(stagedPairs)
	table.clear(stagedAssets)
	if folder then
		-- PrimaryPart can beat its last welded pieces over replication.
		task.delay(SPAWN_HANDOFF_SECONDS, function()
			folder:Destroy()
		end)
	end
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
				preloadVehicle(run, model)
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

-- Warm the arena while the player browses. Solo and untimed Team
-- selections can request a fresh wait when the arena changes.
local function prepare(run: Launch)
	run.active = true
	local began = os.clock()
	task.spawn(function()
		local liveries = false
		local checkAt = 0
		local arenaParts = {}
		local field, trees = false, false
		while run.active and not run.complete do
			run.justStaged = false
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
				preloadVehicle(run, bots)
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
			if run.justStaged then
				-- Even a cached preview needs a render opportunity after parenting.
				run.justStaged = false
			elseif run.pending == 0 then
				if not drawDeadline then
					drawDeadline = os.clock() + DRAW_FETCH_LIMIT
					-- A renderer request can start after the content callback, or
					-- during an earlier launch that this map selection replaced.
					for uri in stagedAssets do
						run.requested[uri] = true
					end
				end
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
			if run.active then
				preloadGarage(run)
			end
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
