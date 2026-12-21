--!nocheck
-- Studio-only edit fixture. The runner supplies FIELD_FIRST_CLIENT.
do
	assert(game.PlaceId == 0 and game:GetService("RunService"):IsEdit())
	local event = Instance.new("RemoteEvent")
	event.Name = "PackedFieldReady"
	event.Parent = game.ReplicatedStorage

	local function patch(module, needle, replacement)
		local source = module.Source
		local first, last = string.find(source, needle, 1, true)
		assert(first and not string.find(source, needle, last + 1, true), needle)
		module.Source = string.sub(source, 1, first - 1)
			.. replacement
			.. string.sub(source, last + 1)
	end
	local server = game.ServerScriptService.SloppyTanks.Arena
	patch(
		server,
		"local function releaseHybridDraws(",
		[=[
local fieldReady = setmetatable({}, { __mode = "k" })
game.ReplicatedStorage.PackedFieldReady.OnServerEvent:Connect(function(player, arena)
	local players = game.Players:GetPlayers()
	if #players == 1 and players[1] == player and arena == workspace:FindFirstChild("Arena") and arena then
		fieldReady[arena] = true
	end
end)

local function releaseHybridDraws(
]=]
	)
	patch(server, "paced and index > SPAWN_HOUSES", "paced")
	patch(
		server,
		"local nextDraw = os.clock() + HYBRID_OPENING_DRAW_GAP",
		[=[
	local expires = os.clock() + Config.OpeningSeconds
	while
		not fieldReady[folder]
		and untimedOpening and untimedOpening()
		and Arena.folder == folder and folder.Parent
		and os.clock() < expires
	do
		task.wait(HYBRID_OPENING_POLL)
	end
	if Arena.folder ~= folder or not folder.Parent then
		return
	end
	local count = 0
	for i = 1, openingCount do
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
	local nextDraw = os.clock() + HYBRID_OPENING_DRAW_GAP
]=]
	)
	patch(server, "for i = SPAWN_HOUSES + 1, #houses do", "for i = openingCount + 1, #houses do")

	local client = game.StarterPlayer.StarterPlayerScripts.SloppyTanks.OpeningAssets
	local prepare = "local function prepare(run: Launch)"
	patch(client, prepare, FIELD_FIRST_CLIENT .. "\n" .. prepare)
	patch(client, "preload(run, current, parts)", "observeArenaAssets(run, current, parts)")
	patch(
		client,
		"local drawStarted: number? = nil",
		"local openingWaveFinished = false\nlocal drawStarted: number? = nil"
	)
	patch(
		client,
		"warmPuff()\n\t\t\t\t\tbreak",
		[=[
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
					break
]=]
	)
end
