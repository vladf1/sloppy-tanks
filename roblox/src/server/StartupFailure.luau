--!strict
-- A failed arena cannot accept another round. Give connected players time
-- to read the replicated error, then let the empty instance shut down.
local GRACE_SECONDS = 15
local StartupFailure = {}

function StartupFailure.report(stage: string)
	local storage = game:GetService("ReplicatedStorage")
	if storage:GetAttribute("BuildFailed") then
		return
	end
	storage:SetAttribute("MenuReady", false)
	storage:SetAttribute("BuildFailed", stage)
	if game:GetService("RunService"):IsStudio() then
		return
	end
	local players = game:GetService("Players")
	local function disconnect(player: Player)
		if player.Parent == players then
			player:Kick(`The server couldn’t finish {stage}. Please join a new server.`)
		end
	end
	task.delay(GRACE_SECONDS, function()
		players.PlayerAdded:Connect(disconnect)
		for _, player in players:GetPlayers() do
			disconnect(player)
		end
	end)
end

return StartupFailure
