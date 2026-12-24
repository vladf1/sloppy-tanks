--!strict
-- Server readiness says nothing about this client's content cache. Warm
-- the real MeshParts (including their textures) behind the opening hangar.
-- A raw mesh URL passed to PreloadAsync is treated as an image by Roblox.
local ContentProvider = game:GetService("ContentProvider")
local storage = game:GetService("ReplicatedStorage")
local Config = require(storage.Shared.Config)
local ImageAssets = require(storage.Shared.ImageAssets)
local SceneryClones = require(script.Parent.SceneryClones)

local OpeningAssets = {}
local OPENING_LIMIT = Config.OpeningSeconds
local LIVE_JOIN_LIMIT = 8
local REPLICATION_RETRY = 0.1
local DRAW_FETCH_LIMIT = 2
-- A texture can be requested again after a successful cold fetch.
-- Studio showed gaps of 19–35 ms between a success and a fresh request.
local TEXTURE_QUIET_SECONDS = 0.08
-- The ground and armor stayed blurry for up to 10 s after a cold mesh
-- batch in Studio. Keep this below the recovery clock. Joining an ongoing
-- match still shares the shorter LIVE_JOIN_LIMIT with the entire launch.
local TEXTURE_FETCH_LIMIT = Config.TextureFetchSeconds
-- Simultaneous armor and multiple terrain tiles indicate a full cold
-- field. In Studio the first full-resolution tiles then arrived at 40 s.
local FIELD_BACKLOG = 3
local PRELOAD_ATTEMPTS = 2
-- One file in thousands can stay Loading for a minute or more and hold its whole batch.
-- Once this few are left of a field that has otherwise come, and none has arrived for a
-- while, keep asking for them again (a stuck one came 0.3 s after that), then start
-- without them: they draw when they come. A larger backlog is a slow connection, which
-- has gone quiet for most of a minute and recovered.
local STRAGGLERS = 8
local ARRIVED_PER_STRAGGLER = 20
local STRAGGLER_RETRY_SECONDS = 2
local STRAGGLER_RELEASE_SECONDS = 8
local previews: { [Instance]: boolean } = {}
local missingPreviews = #Config.VehicleOrder * #Config.Teams
local previewLoaded = Instance.new("BindableEvent")
OpeningAssets.previewLoaded = previewLoaded.Event

-- PreloadAsync and the Garage viewport both report success before the world
-- renderer fetches these meshes. Keep one local copy per distinct draw asset
-- below the field until the first live tank takes over. No joints or queries.
local WARMUP_DEPTH = 60
local SPAWN_HANDOFF_SECONDS = 1
local staged: Folder? = nil
local stagedPairs: { [string]: boolean } = {}
local stagedAssets: { [string]: "mesh" | "texture" } = {}
local spawned = false

local EARLY_TEXTURE_WINDOW = 3
local OPENING_IMAGES = {
	"textures_tanks_armor_wear",
	"textures_trees_atlas",
	"textures_trees_atlas_opaque",
	"textures_pickups_atlas",
}

-- Fetch the shared draw textures before the hidden pieces have entered the
-- world. This is speculative. The real renderer assets still determine when
-- the field can appear, even if an early texture fetch returns success.
local function primeOpeningTextures()
	local match = storage:WaitForChild("Match", EARLY_TEXTURE_WINDOW)
	local map = (match and match:GetAttribute("MapId")) or workspace:GetAttribute("Level")
	local names = table.clone(OPENING_IMAGES)
	if map == "Neighborhood" then
		table.insert(names, "textures_houses_solar")
	elseif typeof(map) == "string" then
		for i = 0, 3 do
			table.insert(names, `ground_{map}_{i}`)
		end
	end
	local images = {}
	for _, name in names do
		local asset = ImageAssets[name]
		if asset then
			local uri = `rbxassetid://{asset.id}`
			if ContentProvider:GetAssetFetchStatus(uri) ~= Enum.AssetFetchStatus.Success then
				local image = Instance.new("Decal")
				image.Texture = uri
				table.insert(images, image)
			end
		end
	end
	if #images == 0 then
		return
	end
	local function release()
		for _, image in images do
			image:Destroy()
		end
		table.clear(images)
	end
	local started, count = os.clock(), #images
	task.delay(EARLY_TEXTURE_WINDOW, release)
	local ok = pcall(function()
		ContentProvider:PreloadAsync(images)
	end)
	release()
	print("EarlyTextures", count, math.round((os.clock() - started) * 1000), ok)
end

-- Blasts, wrecks and falling cover share this atlas. The first puff is a
-- one-shot, so request it after the field's last fetch without holding Play.
local puffQueued = false
local function warmPuff()
	local image = ImageAssets.effects_puff
	if puffQueued or not image then
		return
	end
	puffQueued = true
	task.spawn(function()
		local carrier = Instance.new("ParticleEmitter")
		carrier.Texture = `rbxassetid://{image.id}`
		pcall(function()
			ContentProvider:PreloadAsync({ carrier })
		end)
		carrier:Destroy()
	end)
end

-- A replay can start while a timed-out preload is still returning.
-- Its callbacks must only affect the arena that requested it.
local function newLaunch(arena: Instance?)
	return {
		arena = arena,
		active = false,
		arriving = false,
		complete = false,
		loaded = 0,
		justStaged = false,
		warmCopies = {} :: { MeshPart },
		finishingTextures = false,
		queued = 0,
		pending = 0,
		-- A map change can replace a launch while its vehicles are warming.
		requested = table.clone(stagedAssets) :: { [string]: "mesh" | "texture" | MeshPart },
		-- A part drawing each asset, for asking again.
		carriers = {} :: { [string]: MeshPart },
		failed = 0,
		downloaded = {} :: { [string]: boolean },
		downloads = 0,
		lastDownload = -math.huge,
	}
end

type Launch = typeof(newLaunch(nil))
local launch = newLaunch(nil)

-- A hidden skin can report Success and then start a second renderer
-- request on impact. The support vehicle has no URI at all. Submit one
-- local copy of each mesh without joints before the camera reaches it.
-- Remove the tag first so a copy cannot trigger its own warmup.
local WARM_COPY_SECONDS = 2
-- Inside the overview frustum but entirely below the field.
local WARM_POSITION = CFrame.new(0, -WARMUP_DEPTH, 0)
local function warmHiddenMesh(part: Instance)
	if
		not part:IsA("MeshPart")
		or part.Transparency < 1
		or part:GetAttribute("PackedHouseSkin")
	then
		return
	end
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
	if not launch.active or not copy.MeshContent.Uri then
		copy.Parent = workspace
	end
	if launch.active then
		table.insert(launch.warmCopies, copy)
		launch.justStaged = true
	else
		task.delay(WARM_COPY_SECONDS, function()
			copy:Destroy()
		end)
	end
end

local function drawHiddenSkins(run: Launch): boolean
	local submitted = false
	for _, copy in run.warmCopies do
		if not copy.Parent then
			copy.Parent = workspace
			submitted = true
		end
	end
	return submitted
end

local function finish(run: Launch)
	if #run.warmCopies > 0 then
		-- A two-second timer from replication could expire before the
		-- initial download even began. Release the batch after handoff.
		local copies = run.warmCopies
		run.warmCopies = {}
		task.delay(WARM_COPY_SECONDS, function()
			for _, copy in copies do
				copy:Destroy()
			end
		end)
	end
	run.active = false
	table.clear(run.requested)
	table.clear(run.carriers)
	table.clear(run.downloaded)
end

-- The last few requested assets still loading, none if there are more than a few.
local function stragglers(assets: { [string]: any }): { string }
	local left = {}
	for uri in assets do
		if ContentProvider:GetAssetFetchStatus(uri) == Enum.AssetFetchStatus.Loading then
			table.insert(left, uri)
			if #left > STRAGGLERS then
				return {}
			end
		end
	end
	return left
end

local function askAgain(uris: { string }, carriers: { [string]: MeshPart })
	local parts = {}
	for _, uri in uris do
		if carriers[uri] then
			table.insert(parts, carriers[uri])
		end
	end
	if #parts > 0 then
		task.spawn(function()
			pcall(function()
				ContentProvider:PreloadAsync(parts)
			end)
		end)
	end
end

-- The same geometry can carry different textures. Deduplicate the pair.
local function visibleParts(
	run: Launch,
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
					if mesh then
						run.requested[mesh] = "mesh"
						run.carriers[mesh] = part
					end
					if texture then
						run.requested[texture] = "texture"
						run.carriers[texture] = part
					end
					table.insert(parts, part)
				end
			end
		end
	end
	return parts, visible
end

-- Roblox can throttle just one URL in a large batch. Retry one real
-- carrier per failed URI, including shared textures. If a callback names
-- an unrecognizable URL, retain the full retry rather than skip an asset.
local function retryParts(parts: { MeshPart }, failed: { [string]: boolean }): { MeshPart }
	local retry = {}
	for _, part in parts do
		local mesh, texture = part.MeshContent.Uri, part.TextureContent.Uri
		if (mesh and failed[mesh]) or (texture and failed[texture]) then
			table.insert(retry, part)
			if mesh then
				failed[mesh] = nil
			end
			if texture then
				failed[texture] = nil
			end
		end
	end
	return if next(failed) then parts else retry
end

local function preload(run: Launch, parent: Instance, parts: { MeshPart })
	if #parts > 0 then
		run.justStaged = true
	end
	run.queued += #parts
	run.pending += 1
	task.spawn(function()
		local ok = false
		local batch = parts
		for attempt = 1, PRELOAD_ATTEMPTS do
			local failed: { [string]: boolean }? = nil
			local fetched = pcall(function()
				ContentProvider:PreloadAsync(batch, function(id, status)
					if status ~= Enum.AssetFetchStatus.Success then
						local failures = failed or {}
						failures[id] = true
						failed = failures
					elseif run.active and not run.downloaded[id] then
						run.downloaded[id] = true
						run.downloads += 1
						run.lastDownload = os.clock()
					end
				end)
			end)
			if not run.active or (fetched and not failed) then
				ok = true
				break
			end
			if fetched and failed and attempt < PRELOAD_ATTEMPTS then
				batch = retryParts(batch, failed)
			end
		end
		if not ok then
			run.failed += 1
			warn("OpeningAssets: could not preload " .. parent.Name)
		end
		run.loaded += #parts
		run.pending -= 1
		if previews[parent] ~= nil then
			previews[parent] = true
			previewLoaded:Fire(parent.Name)
		end
	end)
end

local function preloadVehicle(run: Launch, source: Instance)
	-- Preview readiness is per model. Each team's copy must wait for shared
	-- tracks and turret pieces even if another preview requested them first.
	local parts = visibleParts(run, source)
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
			for _, uri in { mesh, texture } do
				if uri then
					stagedAssets[uri] = if uri == texture then "texture" else "mesh"
				end
			end
			local copy = part:Clone()
			copy:ClearAllChildren()
			copy.Anchored = true
			copy.CanCollide = false
			copy.CanTouch = false
			copy.CanQuery = false
			copy.CastShadow = false
			copy.CFrame = WARM_POSITION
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

-- Invisible fragments already start their own fetches. Track only the
-- spawn houses and only after the count has replicated. Keep a real
-- carrier per URI for a failed fetch, without preloading distant rubble.
local function trackSpawnPieces(run: Launch): boolean
	local arena = run.arena
	local expected = arena and arena:GetAttribute("SpawnPieces")
	local packed = arena and arena:GetAttribute("PackedMeshes")
	local match = storage:FindFirstChild("Match")
	if match and match:GetAttribute("Phase") == "playing" then
		return true
	end
	if typeof(packed) == "number" then
		-- A full-map typed preload can stall the whole opening and the
		-- renderer can request the skins again on reveal. Wait for the
		-- original collision bodies. Each house guards its own visual swap.
		return packed >= 0
	end
	if not arena or not expected or expected == 0 then
		return true
	end
	if expected < 0 then
		return false
	end
	local covers = arena:FindFirstChild("Cover")
	if not covers then
		return false
	end
	local count = 0
	for _, cover in covers:GetChildren() do
		local pieces = cover:FindFirstChild("Bodies")
		if pieces and pieces:GetAttribute("NearSpawn") then
			for _, part in pieces:GetChildren() do
				if part:IsA("MeshPart") then
					count += 1
					local id = part.MeshContent.Uri
					if id then
						run.requested[id] = part
					end
				end
			end
		end
	end
	return count >= expected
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
			local phase = match and match:GetAttribute("Phase")
			local live = phase == "playing"
			if (live and not run.arriving) or storage:GetAttribute("BuildFailed") then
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
				-- A live round may have destroyed half the cover, or never
				-- published an opening count. Take a final snapshot once the
				-- client has the replicated world and its local scenery.
				local version = current:GetAttribute("SceneryVersion")
				local liveReady = live
					and game:IsLoaded()
					and current:GetAttribute("Dressed")
					and SceneryClones.ready(version)
				-- Start fetching in parallel with replication, remembering which
				-- mesh/texture pairs have already been requested. Dressed and
				-- WorldReady can both arrive before the expected count.
				if not field and (liveReady or os.clock() >= checkAt) then
					checkAt = os.clock() + REPLICATION_RETRY
					local parts, count = visibleParts(run, current, arenaParts)
					if #parts > 0 then
						preload(run, current, parts)
					end
					if live then
						if count > 0 and game:IsLoaded() then
							-- No full scene walks while the local forest builds.
							checkAt = math.huge
							field = liveReady == true
						end
					elseif phase or not run.arriving then
						local expected = current:GetAttribute("OpeningMeshes")
						field = expected ~= nil and count >= expected
					end
				end
				if not trees and SceneryClones.templatesReady(version) then
					trees = true
					local source = storage:FindFirstChild("SceneryClones")
					if version ~= 0 and source then
						preload(run, source, visibleParts(run, source))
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
		-- A renderer fetch can start after a cached preload completes.
		-- Retire completed meshes immediately. Recheck the handful of shared
		-- textures until handoff, including those that briefly said Success.
		local drawStarted: number? = nil
		local steadySince: number? = nil
		local sawTextureFetch = false
		local spawnTracked = false
		local retriedSpawn: { [string]: boolean } = {}
		local spawnRetries = 0
		local nextSpawnCheck = 0
		local meshLimit = DRAW_FETCH_LIMIT
		local textureLimit = TEXTURE_FETCH_LIMIT
		local drawChecked = false
		-- A throttled cold join resumed at 54 s, then the armor and field
		-- finished at 61–63 s. Give real new downloads their draw window
		-- across the cutoff, never extending a silent or duplicate retry.
		local deadline = began + OPENING_LIMIT
		local gaveUp = false
		local nextStragglerCheck = os.clock() + STRAGGLER_RETRY_SECONDS
		while run.active do
			local now = os.clock()
			if run.pending > 0 and now >= nextStragglerCheck then
				local arrived = math.max(began, run.lastDownload)
				local left = if now - arrived >= STRAGGLER_RETRY_SECONDS
					then stragglers(run.requested)
					else {}
				if #left == 0 or run.downloads < #left * ARRIVED_PER_STRAGGLER then
					nextStragglerCheck = now + 0.5
				elseif now - arrived >= STRAGGLER_RELEASE_SECONDS then
					warn(`OpeningAssets: starting without {#left} stuck`)
					gaveUp = true
					break
				else
					nextStragglerCheck = now + STRAGGLER_RETRY_SECONDS
					warn(`OpeningAssets: asking again for {#left} stuck: {table.concat(left, " ")}`)
					askAgain(left, run.carriers)
				end
			end
			if
				now >= deadline
				and now >= math.min(deadline, run.lastDownload) + TEXTURE_FETCH_LIMIT
			then
				break
			end
			if run.justStaged then
				-- Give the last replicated parts a chance to draw.
				run.justStaged = false
				drawChecked = false
			elseif run.pending == 0 then
				drawStarted = drawStarted or now
				local elapsed = now - drawStarted
				if not spawnTracked and now >= nextSpawnCheck then
					spawnTracked = trackSpawnPieces(run)
					-- A late server upload can consume almost the entire draw
					-- window before the client sees its first fragment. Allow
					-- those meshes one fetch window from arrival, at most once.
					if spawnTracked and nextSpawnCheck > 0 then
						meshLimit = math.min(elapsed, DRAW_FETCH_LIMIT) + DRAW_FETCH_LIMIT
					end
					nextSpawnCheck = now + REPLICATION_RETRY
				end
				if run.pending > 0 or run.justStaged then
					task.wait()
					continue
				end
				local meshLoading, activeTextures = not spawnTracked, 0
				local vehicleTexture = false
				local retry: { MeshPart }? = nil
				for id, kind in run.requested do
					local status = ContentProvider:GetAssetFetchStatus(id)
					local loading = status == Enum.AssetFetchStatus.Loading
					if kind == "texture" then
						if loading then
							activeTextures += 1
							vehicleTexture = vehicleTexture or stagedAssets[id] == "texture"
						end
					elseif loading then
						meshLoading = true
					else
						run.requested[id] = nil
						if
							not retriedSpawn[id]
							and kind ~= "mesh"
							and (
								status == Enum.AssetFetchStatus.Failure
								or status == Enum.AssetFetchStatus.TimedOut
							)
						then
							retriedSpawn[id] = true
							local batch = retry or {}
							table.insert(batch, kind)
							retry = batch
						end
					end
				end
				if retry then
					-- Replicated houses can fail on different frames. Give each
					-- URI one retry within the original mesh deadline.
					-- None is common on warm runs and never requests a retry.
					spawnRetries += 1
					task.spawn(function()
						pcall(function()
							ContentProvider:PreloadAsync(retry)
						end)
						spawnRetries -= 1
					end)
				end
				meshLoading = meshLoading or spawnRetries > 0
				-- A lone stalled texture keeps its normal limit. Give two
				-- competing downloads one retry window. Only a field still
				-- backed up behind the vehicle then uses the remaining opening
				-- budget. The shorter live join always interrupts this loop.
				if elapsed >= textureLimit then
					if textureLimit == TEXTURE_FETCH_LIMIT and activeTextures > 1 then
						textureLimit = 2 * TEXTURE_FETCH_LIMIT
					elseif vehicleTexture and activeTextures >= FIELD_BACKLOG then
						textureLimit = OPENING_LIMIT
					end
				end
				local textureLoading = activeTextures > 0
				if textureLoading then
					sawTextureFetch = true
					steadySince = nil
				elseif sawTextureFetch and not steadySince then
					steadySince = now
				end
				local waiting = textureLoading
					or (steadySince and now - steadySince < TEXTURE_QUIET_SECONDS)
				-- Like textures, staged meshes can re-enter Loading after their
				-- first success. Check the small staged set once at handoff,
				-- retaining only active fetches. A simultaneous terrain and
				-- vehicle backlog gets one final window within the global cap.
				local atLimit = elapsed >= (if waiting then textureLimit else meshLimit)
				if not drawChecked and (atLimit or (not meshLoading and not waiting)) then
					if drawHiddenSkins(run) then
						-- The renderer can signal Loading one frame after submission.
						-- Yield through the next draw before sampling the new batch.
						run.justStaged = true
						task.wait()
						continue
					end
					drawChecked = true
					local vehicleLoading = false
					for id, kind in stagedAssets do
						if
							kind == "mesh"
							and ContentProvider:GetAssetFetchStatus(id)
								== Enum.AssetFetchStatus.Loading
						then
							run.requested[id] = "mesh"
							vehicleLoading = true
						end
					end
					local footingLoading = false
					for _, copy in run.warmCopies do
						local id = copy.MeshContent.Uri
						if
							id
							and ContentProvider:GetAssetFetchStatus(id)
								== Enum.AssetFetchStatus.Loading
						then
							run.requested[id] = copy
							footingLoading = true
						end
					end
					if vehicleLoading or footingLoading then
						meshLoading = true
						meshLimit = math.max(meshLimit, elapsed + DRAW_FETCH_LIMIT)
						if vehicleLoading and activeTextures > 1 then
							textureLimit += TEXTURE_FETCH_LIMIT
						end
					end
				end
				if not meshLoading and not waiting then
					warmPuff()
					break
				end
				if waiting and elapsed >= DRAW_FETCH_LIMIT then
					run.finishingTextures = true
				end
				if elapsed >= (if waiting then textureLimit else meshLimit) then
					if meshLoading or textureLoading then
						warn("OpeningAssets: renderer still fetching at handoff")
					end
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
		if run.pending > 0 and not gaveUp then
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
	if game.PlaceId == 0 and workspace:GetAttribute("TestEarlyTextures") == true then
		task.spawn(primeOpeningTextures)
	end
	launch.arriving = true
	prepare(launch)
	local collection = game:GetService("CollectionService")
	collection:GetInstanceAddedSignal(Config.OpeningMeshTag):Connect(warmHiddenMesh)
	for _, part in collection:GetTagged(Config.OpeningMeshTag) do
		warmHiddenMesh(part)
	end
end

-- Only an initial arrival can defer its seat. The round keeps running
-- with the bot in place, so the player's spawn protection starts after warmup.
function OpeningAssets.waitForArrival()
	local run = launch
	local deadline = os.clock() + LIVE_JOIN_LIMIT
	-- MenuReady can arrive before Match or Phase. Keep warming the same
	-- assets meanwhile, charging the wait against the live join limit.
	local match = storage:FindFirstChild("Match")
	while run.active and (not match or not match:GetAttribute("Phase")) do
		if os.clock() >= deadline then
			break
		end
		task.wait()
		match = storage:FindFirstChild("Match")
	end
	if not match or match:GetAttribute("Phase") ~= "playing" then
		run.arriving = false
		return
	end
	while run.active do
		if
			match:GetAttribute("Phase") ~= "playing"
			or (run.arena and run.arena ~= workspace:FindFirstChild("Arena"))
			or os.clock() >= deadline
		then
			finish(run)
			break
		end
		task.wait()
	end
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
	local finishing = false
	while run.active do
		if cancelled() or storage:GetAttribute("BuildFailed") then
			return false
		end
		if storage:GetAttribute("WorldReady") then
			-- A single batch can take longer than the recovery clock. Report
			-- new successes while it runs, never polling or retries as progress.
			if run.finishingTextures then
				if not finishing then
					finishing = true
					view.say("Preparing the battlefield", "FINISHING TEXTURES", true)
				end
			elseif shown ~= run.downloads then
				shown = run.downloads
				view.say(
					"Preparing the battlefield",
					`MODELS AND TEXTURES    /    {shown} READY`,
					true
				)
			end
			view.advance(
				if run.complete then 0.65 + 0.3 * run.loaded / math.max(1, run.queued) else 0.6
			)
		else
			view.say("Preparing the battlefield", "BUILDING ARENA", true)
			view.advance(0.5)
		end
		task.wait()
	end
	return run == launch and not cancelled()
end

-- Offer Rejoin sooner for a stuck fetch after replication and field warmup.
-- The asset deadline and the quiet check before control stay unchanged.
local DAMAGE_STALL_SECONDS = 10
local DAMAGE_CHECK_BUDGET = 0.0025
local DAMAGE_CHECK_INTERVAL = 128
local DAMAGE_RETRY_BATCH = 24
local DAMAGE_LOAD_FAILED = "Battlefield assets could not finish loading.\nRejoin a public server."

local function collectDamageParts(arena: Instance, parts: { MeshPart })
	table.clear(parts)
	local covers = arena:FindFirstChild("Cover")
	if covers then
		for _, cover in covers:GetChildren() do
			local bodies = cover:FindFirstChild("Bodies")
			if bodies then
				for _, part in bodies:GetChildren() do
					if part:IsA("MeshPart") then
						table.insert(parts, part)
					end
				end
			end
		end
	end
end

local function registerAssets(part: MeshPart, assets: { [string]: MeshPart })
	local mesh, texture = part.MeshContent.Uri, part.TextureContent.Uri
	if mesh then
		assets[mesh] = part
	end
	if texture then
		assets[texture] = part
	end
end

local function soloFieldAssets(arena: Instance, vehicle: string): { [string]: MeshPart }
	local assets = {}
	local function collect(parent: Instance?)
		if not parent then
			return
		end
		for _, part in parent:GetDescendants() do
			if part:IsA("MeshPart") and part.Transparency < 1 then
				registerAssets(part, assets)
			end
		end
	end
	collect(arena)
	collect(storage:FindFirstChild("SceneryClones"))
	collect(storage:FindFirstChild("BotLiveries"))
	local garage = storage:FindFirstChild("GarageTanks")
	if garage then
		collect(garage:FindFirstChild(vehicle .. "1"))
		for _, family in Config.VehicleOrder do
			collect(garage:FindFirstChild(family .. "2"))
		end
	end
	return assets
end

function OpeningAssets.waitForSoloDamage(
	view,
	cancelled: () -> boolean,
	arena: Instance,
	expected: number,
	deadline: number,
	canRequest: () -> boolean,
	fieldAssets: (() -> { [string]: MeshPart })?
): boolean
	if expected <= 0 then
		view.fail(DAMAGE_LOAD_FAILED)
		return false
	end
	local parts: { MeshPart } = table.create(expected)
	collectDamageParts(arena, parts)
	while #parts < expected and not cancelled() and os.clock() < deadline do
		view.say("Preparing the battlefield", "WAITING FOR HOUSE MODELS", true)
		task.wait(REPLICATION_RETRY)
		collectDamageParts(arena, parts)
	end
	local function recover()
		if not cancelled() then
			view.fail(DAMAGE_LOAD_FAILED)
		end
		return false
	end
	if #parts ~= expected or cancelled() or os.clock() >= deadline then
		return recover()
	end
	local assets: { [string]: MeshPart } = {}
	for _, part in parts do
		registerAssets(part, assets)
	end
	local pending = table.clone(assets)
	local retried: { [MeshPart]: boolean } = {}
	local retryActive = false
	local lastRemaining = math.huge
	local lastArrival = os.clock()
	local nextAsk = 0
	local quiet: number? = nil
	local fieldOnly: { [string]: boolean } = {}
	while not cancelled() and os.clock() < deadline do
		local batch, remaining, checked = {}, 0, 0
		local requestMissing = canRequest() and not retryActive
		if fieldAssets and canRequest() then
			for uri, part in fieldAssets() do
				if not assets[uri] then
					fieldOnly[uri] = true
					assets[uri], pending[uri] = part, part
				end
			end
			fieldAssets = nil
			quiet = nil
			lastRemaining = math.huge
		end
		local slice = os.clock()
		for uri, part in pending do
			local status = ContentProvider:GetAssetFetchStatus(uri)
			-- None is also returned for warm renderer resources on the field.
			-- Hidden destruction art still needs a known successful fetch.
			if
				status == Enum.AssetFetchStatus.Success
				or (fieldOnly[uri] and status == Enum.AssetFetchStatus.None)
			then
				pending[uri] = nil
			else
				remaining += 1
				if
					status ~= Enum.AssetFetchStatus.Loading
					and requestMissing
					and #batch < DAMAGE_RETRY_BATCH
					and not retried[part]
				then
					retried[part] = true
					table.insert(batch, part)
				end
			end
			checked += 1
			if
				checked % DAMAGE_CHECK_INTERVAL == 0
				and os.clock() - slice >= DAMAGE_CHECK_BUDGET
			then
				task.wait()
				if cancelled() or os.clock() >= deadline then
					return recover()
				end
				slice = os.clock()
			end
		end
		if #batch > 0 then
			retryActive = true
			task.spawn(function()
				pcall(function()
					ContentProvider:PreloadAsync(batch)
				end)
				retryActive = false
			end)
		end
		if remaining == 0 then
			if not canRequest() then
				while not canRequest() and not cancelled() and os.clock() < deadline do
					task.wait(REPLICATION_RETRY)
				end
				quiet = nil
			elseif quiet then
				print("OpeningDamageReady", expected)
				return not cancelled()
			else
				quiet = os.clock()
			end
			-- Recheck the whole set after the last success has had a frame
			-- to enter the renderer again. Active requests are never restarted.
			pending = table.clone(assets)
		else
			quiet = nil
		end
		if remaining < lastRemaining then
			lastRemaining = remaining
			lastArrival = os.clock()
			nextAsk = lastArrival + STRAGGLER_RETRY_SECONDS
			local detail = if remaining == 0
				then "CHECKING ART"
				else `MODELS AND TEXTURES    /    {remaining} LEFT`
			view.say("Preparing the battlefield", detail, true, DAMAGE_STALL_SECONDS)
		end
		if remaining > 0 and canRequest() and os.clock() >= nextAsk then
			nextAsk = os.clock() + STRAGGLER_RETRY_SECONDS
			local left = stragglers(pending)
			if #left < remaining then
				-- Some are only waiting for a request of their own.
				left = {}
			elseif os.clock() - lastArrival >= STRAGGLER_RELEASE_SECONDS then
				warn(`OpeningAssets: starting without {remaining} stuck damage assets`)
				return not cancelled()
			end
			askAgain(left, pending)
		end
		task.wait(REPLICATION_RETRY)
	end
	return recover()
end

-- Watch the hidden stock bodies while the normal field still warms. Their
-- fallback requests can start after the visible field has finished.
function OpeningAssets.waitForSoloField(
	view,
	cancelled: () -> boolean,
	arena: Instance,
	vehicle: string,
	expectedDamage: number?
): boolean
	if expectedDamage == nil then
		return OpeningAssets.waitForField(view, cancelled, arena)
	end
	-- A late ordinary field can already use a full extra texture window.
	-- Keep the damage watch alive through that window and its quiet check.
	local deadline = os.clock() + OPENING_LIMIT + TEXTURE_FETCH_LIMIT + 2 * REPLICATION_RETRY
	local damageReady: boolean? = nil
	local fieldReady = false
	local ended = false
	local damageMessage: { status: string, detail: string, stall: number? }? = nil
	local failure: string? = nil
	task.spawn(function()
		damageReady = OpeningAssets.waitForSoloDamage(
			{
				say = function(status: string, detail: string, _: boolean, stall: number?)
					damageMessage = { status = status, detail = detail, stall = stall }
				end,
				fail = function(message: string)
					failure = message
				end,
			},
			function()
				return ended or cancelled()
			end,
			arena,
			expectedDamage,
			deadline,
			function()
				return fieldReady
			end,
			function()
				return soloFieldAssets(arena, vehicle)
			end
		)
	end)
	if not OpeningAssets.waitForField(view, cancelled, arena) then
		ended = true
		return false
	end
	if not launch.complete then
		ended = true
		view.fail(DAMAGE_LOAD_FAILED)
		return false
	end
	fieldReady = true
	while damageReady == nil and not cancelled() and os.clock() < deadline do
		if damageMessage then
			view.say(damageMessage.status, damageMessage.detail, true, damageMessage.stall)
			damageMessage = nil
		end
		task.wait()
	end
	ended = true
	if cancelled() then
		return false
	end
	if damageReady ~= true then
		view.fail(failure or DAMAGE_LOAD_FAILED)
	end
	return damageReady == true
end

return OpeningAssets
