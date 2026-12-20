--!nocheck
-- Studio-only experiment. The runner supplies the shared field readiness probe.
assert(game.PlaceId == 0 and game:GetService("RunService"):IsEdit())
local event = Instance.new("RemoteEvent")
event.Name = "PackedFieldReady"
event.Parent = game.ReplicatedStorage
local function patch(module, needle, replacement)
	local source = module.Source
	local first, last = string.find(source, needle, 1, true)
	assert(first and not string.find(source, needle, last + 1, true), needle)
	module.Source = string.sub(source, 1, first - 1) .. replacement .. string.sub(source, last + 1)
end
local server = game.ServerScriptService.SloppyTanks
if TEAM_OPENING_WAVE then
	installTeamWave(patch, server)
elseif SOLO_OPENING_WAVE then
	patch(
		server.Main,
		"Arena.build(Match.mapId(), waitForAssets, Match.untimedOpening)",
		"Arena.build(Match.mapId(), waitForAssets, Match.awaitingDeployment)"
	)
end
patch(
	server.HouseCollapse,
	"if deferDraw and current.hybrid then",
	'if deferDraw and (current.hybrid or mapId == "Neighborhood") then'
)
patch(
	server.Arena,
	"local function prepareHouses(",
	[==[
local stockFieldReady = setmetatable({}, { __mode = "k" })
game.ReplicatedStorage.PackedFieldReady.OnServerEvent:Connect(function(player, arena)
	local players = game.Players:GetPlayers()
	if #players == 1 and players[1] == player and arena == Arena.folder and arena then
		stockFieldReady[arena] = true
	end
end)

local function prepareStockOpening(folder, mapId, houses, untimedOpening)
	local near = prioritizeLanes(houses, Arena.map.scale, 3)
	local function valid()
		return folder.Parent ~= nil and Arena.folder == folder
	end
	for i = 1, near do
		if not valid() then
			return
		end
		HouseCollapse.prepare(mapId, houses[i], Arena.debrisFolder, true)
	end
	local expires = os.clock() + Config.OpeningSeconds
	while valid() and untimedOpening and untimedOpening() and not stockFieldReady[folder] and os.clock() < expires do
		task.wait(HYBRID_OPENING_POLL)
	end
	if not valid() then
		return
	end
	local count = 0
	for i = 1, near do
		local cover = houses[i]
		local bodies = HouseCollapse.preparedMeshes(cover)
		if bodies then
			bodies:SetAttribute("OpeningWave", true)
			for _, part in bodies:GetChildren() do
				if part:IsA("MeshPart") then
					count += 1
				end
			end
			HouseCollapse.releasePrepared(cover)
		end
	end
	folder:SetAttribute("OpeningWaveMeshes", count)
	while valid() and untimedOpening and untimedOpening() and os.clock() < expires do
		task.wait(HYBRID_OPENING_POLL)
	end
	for i = near + 1, #houses do
		if not valid() then
			return
		end
		if houses[i].alive then
			task.spawn(HouseCollapse.prepare, mapId, houses[i], Arena.debrisFolder)
			task.wait(HYBRID_LIVE_DRAW_GAP)
		end
	end
	folder:SetAttribute("StockOpeningWave", nil)
end

local function prepareHouses(]==]
)
if TEAM_OPENING_WAVE or SOLO_OPENING_WAVE then
	patch(
		server.Arena,
		"local near = prioritizeLanes(houses, Arena.map.scale, 3)",
		[==[
local scale = Arena.map.scale
	local blue, red = Layout.spawns(1, scale), Layout.spawns(2, scale)
	local lanes = {}
	for slot = 1, #blue do
		table.insert(lanes, blue[slot])
		table.insert(lanes, red[slot])
	end
	table.insert(lanes, blue[1])
	table.insert(lanes, red[1])
	local near = #lanes
	for i, lane in lanes do
		local chosen, closest = i, math.huge
		for j = i, #houses do
			local distance = laneDistance(houses[j], lane)
			if distance < closest or (distance == closest and houses[j].id < houses[chosen].id) then
				chosen, closest = j, distance
			end
		end
		table.insert(houses, i, table.remove(houses, chosen))
	end]==]
	)
end
patch(
	server.Arena,
	'local village = untimedOpening ~= nil and mapId == "Village"',
	[==[
if folder:GetAttribute("StockOpeningWave") then
			prepareStockOpening(folder, mapId, houses, untimedOpening)
			return
		end
		local village = untimedOpening ~= nil and mapId == "Village"]==]
)
patch(
	server.Arena,
	"folder.Parent = workspace\n\tArena.folder = folder",
	[==[
if mapId == "Neighborhood" and untimedOpening then
		folder:SetAttribute("StockOpeningWave", true)
	end
	folder.Parent = workspace
	Arena.folder = folder]==]
)
local client = game.StarterPlayer.StarterPlayerScripts.SloppyTanks.OpeningAssets
local guarded = string.gsub(
	FIELD_FIRST_CLIENT,
	'or arena:GetAttribute%("PackedReleasePending"%) ~= true%s+or %(arena:GetAttribute%("PackedMeshes"%) or 0%) <= 0',
	'or arena:GetAttribute("StockOpeningWave") ~= true'
)
local guardedPhase = if SOLO_OPENING_WAVE
	then '(match:GetAttribute("Phase") == "voting" or (match:GetAttribute("Phase") == "loading" and arena:GetAttribute("SoloRound") ~= nil))'
	else '(match:GetAttribute("Phase") == "loading" and arena:GetAttribute("TeamLaunch") ~= nil)'
if TEAM_OPENING_WAVE or SOLO_OPENING_WAVE then
	guarded =
		string.gsub(guarded, 'match:GetAttribute%("Phase"%) ~= "voting"', "not " .. guardedPhase)
	guarded = string.gsub(guarded, 'match:GetAttribute%("Phase"%) == "voting"', guardedPhase)
	guarded = string.gsub(guarded, "warmFolder.Parent = workspace", "")
	guarded = string.gsub(
		guarded,
		"for _, part in raw do",
		[==[
warmFolder.Parent = workspace
				local spent, maxSlice = 0, 0
				local sliceStart = os.clock()
				for _, part in raw do]==]
	)
	guarded = string.gsub(guarded, "copy.Parent = warmFolder", [==[
copy.Parent = warmFolder
					local slice = os.clock() - sliceStart
					if slice >= 0.0025 then
						spent += slice
						maxSlice = math.max(maxSlice, slice)
						task.wait()
						if not run.active or not arena.Parent or os.clock() >= untilTime
							or not ]==] .. guardedPhase .. [==[ then
							warmFolder:Destroy()
							warn("PriorityWaveIncomplete")
							return true
						end
						sliceStart = os.clock()
					end]==])
	guarded = string.gsub(
		guarded,
		'print%("PriorityWaveWarmDraw", #warmFolder:GetChildren%(%)%)',
		[==[
local lastSlice = os.clock() - sliceStart
				print("PriorityWaveWarmDraw", #warmFolder:GetChildren())
				print("PriorityWaveWarmCost", math.round(1000000 * math.max(maxSlice, lastSlice)) / 1000,
					math.round(1000000 * (spent + lastSlice)) / 1000)]==]
	)
	patch(
		server.Arena,
		"local bodies = HouseCollapse.preparedMeshes(cover)\n\t\tif bodies then",
		'local bodies = assert(HouseCollapse.preparedMeshes(cover), "missing opening house " .. cover.id)\n\t\tif bodies then'
	)
end
local prepare = "local function prepare(run: Launch)"
patch(client, prepare, guarded .. "\n" .. prepare)
patch(
	client,
	"local drawStarted: number? = nil",
	"local openingWaveFinished = false\n\t\tlocal earlyWaveHint = false\n\t\tlocal drawStarted: number? = nil"
)
patch(
	client,
	"warmPuff()\n\t\t\t\t\tbreak",
	[==[
if not openingWaveFinished then
						openingWaveFinished = true
						if waitForOpeningHouses(run, deadline) then
							drawStarted = os.clock()
							run.justStaged = true
							drawChecked = false
							sawTextureFetch = true
							steadySince = nil
							task.wait()
							continue
						end
					end
					warmPuff()
					break]==]
)

local earlyHint = [==[
if not earlyWaveHint and run.pending <= 3 and ContentProvider.RequestQueueSize <= 64 then
	local arena = run.arena
	local match = storage:FindFirstChild("Match")
	if arena and match and match:GetAttribute("Phase") == "voting"
		and arena:GetAttribute("StockOpeningWave") == true then
		earlyWaveHint = true
		storage.PackedFieldReady:FireServer(arena)
		print("PriorityWaveEarlyHint", run.pending, ContentProvider.RequestQueueSize)
	end
end
if run.justStaged then]==]
if TEAM_OPENING_WAVE or SOLO_OPENING_WAVE then
	earlyHint = string.gsub(earlyHint, 'match:GetAttribute%("Phase"%) == "voting"', guardedPhase)
end
patch(client, "if run.justStaged then", earlyHint)
