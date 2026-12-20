assert(game.PlaceId == 0 and game:GetService("RunService"):IsEdit())
do
	local function patch(module, needle, replacement)
		local source = module.Source
		local first, last = string.find(source, needle, 1, true)
		assert(first and not string.find(source, needle, last + 1, true), needle)
		module.Source = string.sub(source, 1, first - 1) .. replacement .. string.sub(source, last + 1)
	end
	local server = game.ServerScriptService.SloppyTanks
	installTeamWave(patch, server)
	patch(server.HouseCollapse, "stagePart(mesh, folder)", [==[mesh:SetAttribute("BenchPackedOwner", cover.id)
			stagePart(mesh, folder)]==])
	patch(
		server.HouseFootings,
		"local function experimentalPack(): Pack?\n\tif",
		'local function experimentalPack(mapId: string): Pack?\n\tif mapId ~= "Neighborhood" or'
	)
	do
		local changed, count = string.gsub(server.HouseFootings.Source, "local pack = experimentalPack%(%)", "local pack = experimentalPack(mapId)")
		assert(count == 2)
		server.HouseFootings.Source = changed
	end
	patch(
		server.Arena,
		"local openingCount = if paced then prioritizeLanes(houses, Arena.map.scale, depth) else 0",
		[==[
local openingCount = 0
	if paced then
	local scale = Arena.map.scale
		local blue, red = Layout.spawns(1, scale), Layout.spawns(2, scale)
		local lanes = {}
		for slot = 1, #blue do
			table.insert(lanes, blue[slot])
			table.insert(lanes, red[slot])
		end
		table.insert(lanes, blue[1])
		table.insert(lanes, red[1])
		openingCount = #lanes
		for i, lane in lanes do
			local chosen, closest = i, math.huge
			for j = i, #houses do
				local distance = laneDistance(houses[j], lane)
				if distance < closest or (distance == closest and houses[j].id < houses[chosen].id) then
					chosen, closest = j, distance
				end
			end
			table.insert(houses, i, table.remove(houses, chosen))
		end
	end]==]
	)
end
FIELD_FIRST_CLIENT = string.gsub(FIELD_FIRST_CLIENT, 'match:GetAttribute%("Phase"%) ~= "voting"', '(match:GetAttribute("Phase") ~= "loading" or arena:GetAttribute("TeamLaunch") == nil)')
FIELD_FIRST_CLIENT = string.gsub(FIELD_FIRST_CLIENT, 'match:GetAttribute%("Phase"%) == "voting"', 'match:GetAttribute("Phase") == "loading" and arena:GetAttribute("TeamLaunch") ~= nil')
FIELD_FIRST_CLIENT = string.gsub(FIELD_FIRST_CLIENT, "warmFolder.Parent = workspace", "")
FIELD_FIRST_CLIENT = string.gsub(FIELD_FIRST_CLIENT, "for _, part in raw do", [==[
warmFolder.Parent = workspace
				local spent, maxSlice = 0, 0
				local sliceStart = os.clock()
				for _, part in raw do]==])
FIELD_FIRST_CLIENT = string.gsub(FIELD_FIRST_CLIENT, "copy.Parent = warmFolder", [==[
copy.Parent = warmFolder
					local slice = os.clock() - sliceStart
					if slice >= 0.0025 then
						spent += slice
						maxSlice = math.max(maxSlice, slice)
						task.wait()
						if not run.active or not arena.Parent or os.clock() >= untilTime
							or match:GetAttribute("Phase") ~= "loading" then
							warmFolder:Destroy()
							warn("PriorityWaveIncomplete", #warmFolder:GetChildren())
							return true
						end
						sliceStart = os.clock()
					end]==])
FIELD_FIRST_CLIENT = string.gsub(FIELD_FIRST_CLIENT, 'print%("PriorityWaveWarmDraw", #warmFolder:GetChildren%(%)%)', [==[
local lastSlice = os.clock() - sliceStart
				print("PriorityWaveWarmDraw", #warmFolder:GetChildren())
				print("PriorityWaveWarmCost", math.round(1000000 * math.max(maxSlice, lastSlice)) / 1000,
					math.round(1000000 * (spent + lastSlice)) / 1000)]==])

do
	local client = game.StarterPlayer.StarterPlayerScripts.SloppyTanks.OpeningAssets
	local source = client.Source
	local needle = "if run.justStaged then"
	local first, last = string.find(source, needle, 1, true)
	assert(first and not string.find(source, needle, last + 1, true))
	client.Source = string.sub(source, 1, first - 1) .. [==[
if not arenaReleaseHint and run.pending <= 3 and ContentProvider.RequestQueueSize <= 64 then
				local arena = run.arena
				local match = storage:FindFirstChild("Match")
				if arena and match and match:GetAttribute("Phase") == "loading"
					and arena:GetAttribute("TeamLaunch") ~= nil
					and arena:GetAttribute("PackedReleasePending") == true
					and (arena:GetAttribute("PackedMeshes") or 0) > 0 then
					arenaReleaseHint = true
					storage.PackedFieldReady:FireServer(arena)
					print("PriorityWaveEarlyHint", run.pending, ContentProvider.RequestQueueSize)
				end
			end
			if run.justStaged then]==] .. string.sub(source,last + 1)
	source = client.Source
	local point = assert(string.find(source, "local drawStarted: number? = nil", 1, true))
	client.Source = string.sub(source, 1, point - 1) .. "local arenaReleaseHint = false\n\t\t" .. string.sub(source, point)
end
