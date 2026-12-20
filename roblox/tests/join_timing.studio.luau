-- Studio only. Run as a temporary LocalScript directly in ReplicatedFirst
-- before starting a single-player Pine Village test. Never include in a place upload.
-- Exercise Play as soon as its button is interactive, including client preloading.
-- For a late join, deploy the server before client initialization. With no
-- ballot, the probe times joining the live field from the first playing frame.
-- Count a spawn when both a replicated hull and the dressed arena exist.

if not game:GetService("RunService"):IsStudio() then
	return
end
-- A real cold launch can exceed ten seconds. Outlast the 72-second
-- recovery window so a slow sample still reports its actual result.
local TIMEOUT_MS = 85000
local start = os.clock()
local player = game.Players.LocalPlayer
local storage = game.ReplicatedStorage
local gui = player:WaitForChild("PlayerGui", 5)
local world, menu, playing, garageFolder
local provider = game:GetService("ContentProvider")
-- A replicated hull can still be invisible. Sample the initial render frames
-- separately from the time to spawn, including the tank atlas.
local function firstDraw(tank)
	local peak, fewest = 0, math.huge
	local pendingMeshes, pendingTextures = {}, {}
	local other = {}
	local ground = {}
	local images = require(storage.Shared.ImageAssets)
	for i = 0, 3 do
		local tile = images[`ground_Village_{i}`]
		if tile then
			table.insert(ground, `rbxassetid://{tile.id}`)
		end
	end
	local function check(uri, seen)
		if not uri then
			return false
		end
		local status = provider:GetAssetFetchStatus(uri)
		if status == Enum.AssetFetchStatus.Loading then
			seen[uri] = true
			return true
		elseif status ~= Enum.AssetFetchStatus.Success then
			-- None can also mean the renderer kept a warm asset in memory.
			-- Keep it distinct from an explicit failure or timeout.
			other[status.Name] = other[status.Name] or {}
			other[status.Name][uri] = if seen == pendingMeshes
				then "tank mesh"
				else "tank or ground texture"
		end
		return false
	end
	for _ = 1, 20 do
		local visible, pending = 0, 0
		for _, part in tank:GetChildren() do
			if part:IsA("MeshPart") and part.Transparency < 1 then
				visible += 1
				local mesh = check(part.MeshContent.Uri, pendingMeshes)
				local texture = check(part.TextureContent.Uri, pendingTextures)
				if mesh or texture then
					pending += 1
				end
			end
		end
		for _, uri in ground do
			check(uri, pendingTextures)
		end
		fewest = math.min(fewest, visible)
		peak = math.max(peak, pending)
		game:GetService("RunService").RenderStepped:Wait()
	end
	for _, batch in
		{ { "tank mesh", pendingMeshes }, { "tank or ground texture", pendingTextures } }
	do
		for uri in batch[2] do
			print("DrawPending", batch[1], uri)
		end
	end
	for status, entries in other do
		for uri, kind in entries do
			print("FirstDraw status", status, kind, uri)
		end
	end
	print(string.format("FirstDraw fewest=%d peakLoading=%d", fewest, peak))
end
local function elapsedMs()
	return math.round((os.clock() - start) * 1000)
end
repeat
	local match = storage:FindFirstChild("Match")
	local intermission = gui:FindFirstChild("Intermission", true)
	local play = intermission and intermission:FindFirstChild("QuickPlay")
	local loading = gui:FindFirstChild("Loading")
	local button = play and play:FindFirstChild("PLAY")
	if not world and storage:GetAttribute("WorldReady") then
		world = elapsedMs()
	end
	if not garageFolder and storage:FindFirstChild("GarageTanks") then
		garageFolder = elapsedMs()
	end
	if
		not menu
		and button
		and button.Active
		and button.Visible
		and play.Visible
		and intermission.Visible
		and (not loading or not loading.Enabled)
	then
		menu = elapsedMs()
		local ballot = game.HttpService:JSONDecode(match:GetAttribute("Ballot"))
		assert(ballot.suggested == "Village", "timing probe expects Village")
		local scripts = player.PlayerScripts.SloppyTanks
		task.spawn(require(scripts.HudVote).send, ballot, ballot.suggested, "Classic", true)
	end
	if
		match
		and match:GetAttribute("Phase") == "playing"
		and intermission
		and workspace:FindFirstChild("Tanks")
	then
		playing = playing or elapsedMs()
		for _, tank in workspace.Tanks:GetChildren() do
			if
				tank:GetAttribute("OwnerUserId") == player.UserId
				and tank.PrimaryPart
				and not tank:GetAttribute("Wreck")
				and not intermission.Visible
				and (not loading or not loading.Enabled)
			then
				assert(workspace.Arena:GetAttribute("Dressed") and world, "premature spawn")
				assert(
					require(player.PlayerScripts.SloppyTanks.OpeningAssets).ready(),
					"missing launch assets"
				)
				local clones = require(player.PlayerScripts.SloppyTanks.SceneryClones)
				assert(
					clones.ready(workspace.Arena:GetAttribute("SceneryVersion")),
					"missing local scenery"
				)
				print(
					string.format(
						"JoinTiming menu=%d ready=%d playing=%d hull=%d garage=%d",
						menu or -1,
						world,
						playing,
						elapsedMs(),
						garageFolder or -1
					)
				)
				firstDraw(tank)
				return
			end
		end
	end
	task.wait()
until elapsedMs() > TIMEOUT_MS
warn("JoinTiming TIMEOUT " .. tostring(menu) .. " " .. tostring(world) .. " " .. tostring(playing))
