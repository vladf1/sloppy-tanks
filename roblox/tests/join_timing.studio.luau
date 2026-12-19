-- Studio only. Run as a temporary LocalScript directly in ReplicatedFirst
-- before starting a single-player Pine Village test. Never include in a place upload.
-- Exercise Play as soon as its button is interactive, including client preloading.
-- For a late join, deploy the server before client initialization. With no
-- ballot, the probe times joining the live field from the first playing frame.
-- Count a spawn when both a replicated hull and the dressed arena exist.

if not game:GetService("RunService"):IsStudio() then
	return
end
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
	for _ = 1, 20 do
		local visible, pending = 0, 0
		for _, part in tank:GetChildren() do
			if part:IsA("MeshPart") and part.Transparency < 1 then
				visible += 1
				for _, uri in { part.MeshContent.Uri, part.TextureContent.Uri } do
					if
						uri
						and provider:GetAssetFetchStatus(uri) == Enum.AssetFetchStatus.Loading
					then
						pending += 1
						break
					end
				end
			end
		end
		fewest = math.min(fewest, visible)
		peak = math.max(peak, pending)
		game:GetService("RunService").RenderStepped:Wait()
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
		assert(ballot.suggested == "Village")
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
until elapsedMs() > 10000
warn("JoinTiming TIMEOUT " .. tostring(menu) .. " " .. tostring(world) .. " " .. tostring(playing))
