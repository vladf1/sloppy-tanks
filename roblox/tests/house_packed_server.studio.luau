--!nocheck
-- Injected in the local copy only. One player requests the timeline after JoinTiming.
assert(game.PlaceId == 0 and game:GetService("RunService"):IsStudio())
local storage = game:GetService("ReplicatedStorage")
local pulse = storage:WaitForChild("PackedBenchPulse")
local level = script:GetAttribute("BenchMap") or workspace:GetAttribute("Level")
local laterSeconds = script:GetAttribute("LaterSeconds")
local fired = false
pulse.OnServerEvent:Connect(function(player)
	if fired then
		return
	end
	fired = true
	assert(storage.Match:GetAttribute("Phase") == "playing" and #game.Players:GetPlayers() == 1)
	local arena = require(game.ServerScriptService.SloppyTanks.Arena)
	assert(arena.map.id == level, "wrong arena")
	local hook = assert(game.ServerStorage:FindFirstChild("SloppyDebug"))
	local anchor = os.clock()
	local first, later = script:GetAttribute("First"), script:GetAttribute("Later")
	local function stage(seconds, name)
		if os.clock() - anchor < seconds then
			task.wait(seconds - (os.clock() - anchor))
		end
		print("BenchStage", name, math.round((os.clock() - anchor) * 1000))
		pulse:FireClient(player, name)
	end
	local function hit(id, count, weapon)
		local house = arena.covers[id]
		-- Some Neighborhood roof layouts can lose every support to the first hit.
		if count > 1 and house and not house.alive then
			print("BenchAlreadyCollapsed", id)
			return
		end
		assert(
			house and house.alive and house.id == id and house.def.kind == "House",
			"invalid house " .. id
		)
		local k, n =
			hook:Invoke("strike", house.def.x, house.def.z, count, 0.085, 0, 1.4, 0, weapon)
		assert(
			k == "House" and n == id,
			"hit a different cover " .. tostring(k) .. " " .. tostring(n)
		)
		print("BenchStrike", id, weapon, count)
		if count == 1 and not house.alive then
			pulse:FireClient(player, "lethal", id)
		end
	end
	print(
		"BenchArena",
		level,
		arena.folder:GetAttribute("PackedMeshes"),
		arena.folder:GetAttribute("OpeningMeshes")
	)
	if first == 0 then
		stage(0.14, "first")
		stage(laterSeconds, "later")
		stage(laterSeconds + 1.75, "collapse")
	else
		stage(0.14, "first")
		hit(first, 1, "Standard")
		stage(laterSeconds, "later")
		hit(later, 1, "Standard")
		stage(laterSeconds + 1.75, "collapse")
		hit(first, 7, "Rocket")
		hit(later, 7, "Rocket")
		task.wait(0.95)
		assert(not arena.covers[first].alive and not arena.covers[later].alive, "collapse missed")
		print("BenchCollapsed", first, later)
	end
	local settleSeconds = script:GetAttribute("SettleSeconds") or 4.75
	if first ~= 0 and settleSeconds > 14 then
		stage(laterSeconds + 13, "retirement")
	end
	stage(laterSeconds + settleSeconds, "done")
end)
