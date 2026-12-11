--!strict
-- Studio checks' hold on tank deaths: a BindableFunction `ServerStorage.SloppyExplosionDebug`
-- that the Studio MCP's scripts invoke to set a tank down and destroy it where a camera
-- waits, as the web page's `?automation` hook's `place` and `killHuman` do for its
-- captures. A Script of its own, so it shares the match's modules (one module cache per
-- context) without Main requiring it. Studio only: a published server returns at once.
--
-- `SloppyExplosionDebug:Invoke("kill", x, z, style)` moves the living bot nearest (x, z)
-- (metres) there, at rest, and destroys it at once through `Tanks.kill`; `style` "burnout"
-- or "breakup" forces that death. Returns the tank's name and where it died (studs).

local RunService = game:GetService("RunService")
local ServerStorage = game:GetService("ServerStorage")

if not RunService:IsStudio() then
	return
end

local Config = require(game:GetService("ReplicatedStorage"):WaitForChild("Shared").Config)
local Tanks = require(script.Parent:WaitForChild("Tanks"))

local Match = require(script.Parent:WaitForChild("Match"))
local M = Config.M
local SPAWN_WAIT_SECONDS = 3

local commands: { [string]: (...any) -> ...any } = {}

function commands.kill(x: number, z: number, style: string?): (string?, Vector3?)
	-- A fresh room waits for GO. The probe may be its first action, before
	-- the first heartbeat has spawned the bots.
	if Match.awaitingDeployment() then
		Match.deploy()
		local deadline = os.clock() + SPAWN_WAIT_SECONDS
		repeat
			task.wait()
		until (Tanks.list[1] and Tanks.list[1].alive) or os.clock() >= deadline
	end
	local best, bestGap = nil, math.huge
	for _, tank in Tanks.list do
		local at = tank.alive and tank.isBot and Tanks.position(tank)
		if at then
			local gap = (at.X / M - x) ^ 2 + (at.Z / M - z) ^ 2
			if gap < bestGap then
				best, bestGap = tank, gap
			end
		end
	end
	if not best then
		return nil
	end
	local hull = best.model and best.model.PrimaryPart
	if hull then
		hull.AssemblyLinearVelocity = Vector3.zero
		hull.AssemblyAngularVelocity = Vector3.zero
		hull:PivotTo(CFrame.new(x * M, hull.Position.Y, z * M) * hull.CFrame.Rotation)
	end
	Tanks.forcedDeath = style
	Tanks.kill(best)
	Tanks.forcedDeath = nil
	return best.name, Vector3.new(x * M, 0, z * M)
end

local hook = Instance.new("BindableFunction")
hook.Name = "SloppyExplosionDebug"
hook.OnInvoke = function(command: string, ...: any): ...any
	local run = commands[command]
	if not run then
		error("SloppyExplosionDebug: no command " .. tostring(command))
	end
	return run(...)
end
hook.Parent = ServerStorage
