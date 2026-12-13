--!strict
-- Solo Assault has one life, private map choices and a real pause. One fresh
-- reserved server per player keeps all of that out of live team matches.
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TeleportService = game:GetService("TeleportService")
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Config = require(Shared.Config)
local Plan = require(Shared.DeploymentPlan)
local Net = require(Shared.Net)
local Match = require(script.Parent.Match)
local Tanks = require(script.Parent.Tanks)

local Deployment = {}
local status = Net.remote("Deployment")
local reserved = game.PrivateServerId ~= "" and game.PrivateServerOwnerId == 0
local localFile = RunService:IsStudio() and game.PlaceId == 0
local transferring: { [Player]: TeleportOptions } = {}
local arrived: { [Player]: boolean } = {}
local lastRequest: { [Player]: number } = {}
local preparing: { [Player]: { plan: Plan.Plan, round: number } } = {}
local MIN_TRANSFER_GAP = 3
local FAILED = "Couldn’t join. Try again."

local function fail(player: Player, message: string)
	if player.Parent == Players then
		status:FireClient(player, "error", message)
	end
end

local function transfer(player: Player, plan: Plan.Plan, reserve: boolean)
	local now = os.clock()
	if now - (lastRequest[player] or -math.huge) < MIN_TRANSFER_GAP then
		fail(player, "Wait a moment and try again.")
		return
	end
	lastRequest[player] = now
	local options = Instance.new("TeleportOptions")
	options:SetTeleportData({ sloppyTanks = plan })
	transferring[player] = options
	local ok = pcall(function()
		-- A new ID starts a private run. Replays stay in that instance and
		-- returning to Team Battle uses normal matchmaking with no ID set.
		if reserve then
			options.ReservedServerId = HttpService:GenerateGUID(false)
		end
		TeleportService:TeleportAsync(game.PlaceId, { player }, options)
	end)
	if not ok and transferring[player] == options then
		transferring[player] = nil
		fail(player, FAILED)
	end
end

TeleportService.TeleportInitFailed:Connect(function(player, _, _, placeId)
	if placeId == game.PlaceId and transferring[player] then
		transferring[player] = nil
		fail(player, FAILED)
	end
end)

Players.PlayerRemoving:Connect(function(player)
	transferring[player], arrived[player], lastRequest[player], preparing[player] =
		nil, nil, nil, nil
end)

local function deploy(player: Player, plan: Plan.Plan)
	local route = Plan.route(plan.solo, reserved, localFile, #Players:GetPlayers())
	if route == "busy" or (Config.SoloActive and Match.phase() == "playing") then
		fail(player, "Solo needs a private room.")
	elseif route == "reserve" or route == "public" then
		transfer(player, plan, route == "reserve")
	else
		if route == "solo" then
			local round = Match.startSolo(
				player,
				plan.vehicle,
				plan.mapId :: string,
				plan.difficulty :: string,
				plan.camera :: string
			)
			preparing[player] = { plan = plan, round = round }
			status:FireClient(player, "preparing", round)
			return
		else
			if Config.SoloActive then
				Match.restoreTeam()
			end
			Match.join(player)
			plan.vehicle = "Balanced"
		end
		status:FireClient(player, "started", plan)
	end
end

function Deployment.request(player: Player, command: any)
	if transferring[player] then
		return
	end
	local pending = preparing[player]
	if pending then
		-- A late acknowledgement from an earlier visit must not start a replay.
		if command.kind == "readySolo" and command.round == pending.round then
			preparing[player] = nil
			Match.deploy()
			status:FireClient(player, "started", pending.plan)
		end
		return
	elseif command.kind == "readySolo" then
		return
	end
	if command.kind == "arrival" then
		if arrived[player] or Tanks.ofPlayer(player) then
			return
		end
		arrived[player] = true
		if reserved then
			local join = player:GetJoinData()
			local data = join.TeleportData
			local plan = if join.SourcePlaceId == game.PlaceId and type(data) == "table"
				then Plan.read(data.sloppyTanks)
				else nil
			if plan and plan.solo then
				deploy(player, plan)
				return
			end
		end
		deploy(player, { solo = false, vehicle = "Balanced" })
		return
	end
	local plan = Plan.read(command)
	if not plan or not arrived[player] or (not plan.solo and not Config.SoloActive) then
		fail(player, FAILED)
		return
	end
	deploy(player, plan)
end

return Deployment
