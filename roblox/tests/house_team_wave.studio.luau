--!nocheck
-- Studio-only changes for a lone Team player choosing Neighborhood at startup.
local function installTeamWave(patch, server)
	patch(
		server.Match,
		"function Match.finishOpening()",
		[==[
function Match.willUseAlternateOpening(): boolean
	local active = ballot
	if openingReady or not startRequested or not active or not active.opening
		or active.deadline ~= nil or #active.voters ~= 1 then
		return false
	end
	local choice = active.voters[1].map
	return choice ~= nil and choice ~= currentId
end

function Match.finishOpening(skipDefault: boolean?)
	if skipDefault and Match.willUseAlternateOpening() then
		local active = assert(ballot)
		startRequested = false
		openingReady = true
		print("BenchSkippedDefault", currentId, active.voters[1].map)
		resolveVote(active)
		return
	elseif skipDefault then
		Arena.build(currentId)
	end]==]
	)
	patch(
		server.Main,
		"local function waitForAssets(): boolean",
		"local skippedDefault = false\n\tlocal function waitForAssets(): boolean"
	)
	patch(
		server.Main,
		'ReplicatedStorage:SetAttribute("BuildProgress", 1)\n\t\treturn true',
		[==[
ReplicatedStorage:SetAttribute("BuildProgress", 1)
		skippedDefault = not soloMap and Match.willUseAlternateOpening()
		print("BenchOpeningCutoff", skippedDefault)
		return not skippedDefault]==]
	)
	patch(server.Main, "Match.finishOpening()", "Match.finishOpening(skippedDefault)")
	patch(
		server.Match,
		"local function buildRound(mapId: string, reuseOpening: boolean?)",
		"local function buildRound(mapId: string, reuseOpening: boolean?, coldTeam: boolean?)"
	)
	patch(
		server.Match,
		"Arena.build(currentMap().id)",
		[==[
Arena.build(currentMap().id, nil, if coldTeam then function()
			return not deployed and phase == "loading"
		end else nil)]==]
	)
	patch(
		server.Match,
		"buildRound(map)\n\t\tif active.opening and not active.deadline and #active.voters == 1 then",
		[==[local coldTeam = active.opening and not active.deadline and #active.voters == 1
		buildRound(map, nil, coldTeam)
		if coldTeam then]==]
	)
end
