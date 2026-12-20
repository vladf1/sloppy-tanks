--!nocheck
-- Studio only. Supply the metadata a reserved Solo server gets from a teleport.
local function installSoloArrival(level)
	local server = game.ServerScriptService.SloppyTanks
	local deployment = server.Deployment
	local function patch(needle, replacement)
		local source = deployment.Source
		local first, last = string.find(source, needle, 1, true)
		assert(first and not string.find(source, needle, last + 1, true), needle)
		deployment.Source = string.sub(source, 1, first - 1)
			.. replacement
			.. string.sub(source, last + 1)
	end
	patch(
		'local reserved = game.PrivateServerId ~= "" and game.PrivateServerOwnerId == 0',
		"local reserved = true"
	)
	patch("local join = player:GetJoinData()", [==[local join = {
		SourcePlaceId = game.PlaceId,
		TeleportData = { sloppyTanks = {
			solo = true, vehicle = "Balanced", mapId = "]==] .. level .. [==[",
			difficulty = "Normal", camera = "Classic",
		} },
	}]==])
	patch(
		"local now = os.clock()",
		'if game.PlaceId == 0 then error("reserved arrival must not teleport") end\n	local now = os.clock()'
	)
	patch(
		'status:FireClient(player, "preparing", round, plan)',
		'print("BenchSoloPreparing", round, plan.mapId)\n			status:FireClient(player, "preparing", round, plan)'
	)
	patch("Match.deploy()", 'print("BenchSoloReady", pending.round)\n			Match.deploy()')
end
