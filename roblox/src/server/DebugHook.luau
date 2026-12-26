--!strict
-- Studio checks' hold on the running match, as the web page's `?automation` hook
-- (crates/desktop/src/automation.rs) is for its browser checks: a BindableFunction
-- `ServerStorage.SloppyDebug` the Studio MCP's scripts invoke, since they run with
-- module caches of their own and cannot reach the match's modules. Studio only: a
-- published server never creates it.
--
-- `SloppyDebug:Invoke("strike", x, z, hits, seconds, ox, oy, oz, weapon)` lands `hits`
-- rounds of `weapon` (Standard by default), `seconds` apart, on the standing
-- destructible cover nearest (x, z) (metres), each at the cover's centre plus (ox, oy,
-- oz) metres, through `Arena.damage` and with the impact a shell's hit draws; it
-- returns the cover's kind and id at once and strikes in the background.
--
-- `SloppyDebug:Invoke("shoot", x, z, tx, tz, rounds, seconds, weapon)` parks a
-- driverless tank at (x, z) metres aimed at (tx, tz) and fires `rounds` real shells of
-- `weapon` (Rocket by default) from it, `seconds` apart, as a player's gun does; it
-- returns the tank's id and fires in the background.
--
-- `SloppyDebug:Invoke("place", x, z, degrees)` sets the player's tank down at (x, z)
-- metres, as the web page's `place` does.
--
-- `SloppyDebug:Invoke("calm", on)` holds the bots still, neither moving nor firing, as
-- the web page's `calm` does for its captures; the field's cover still takes damage.

local RunService = game:GetService("RunService")
local ServerStorage = game:GetService("ServerStorage")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Buildings = require(Shared.Buildings)
local Config = require(Shared.Config)
local Net = require(Shared.Net)
local Relief = require(Shared.Relief)

local Driving = require(Shared.Driving)

local Arena = require(script.Parent.Arena)
local Bots = require(script.Parent.Bots)
local Match = require(script.Parent.Match)
local Tanks = require(script.Parent.Tanks)
local Weapons = require(script.Parent.Weapons)

local M = Config.M
local ShotEnd = Net.remote("ShotEnd")

local DebugHook = {}

local function nearest(x: number, z: number): Arena.CoverState?
	local best, bestGap = nil, math.huge
	for _, cover in Arena.covers do
		if cover.alive and Arena.isDestructible(cover) then
			local gap = (cover.def.x - x) ^ 2 + (cover.def.z - z) ^ 2
			if gap < bestGap then
				best, bestGap = cover, gap
			end
		end
	end
	return best
end

local commands: { [string]: (...any) -> ...any } = {}

function commands.strike(
	x: number,
	z: number,
	hits: number?,
	seconds: number?,
	ox: number?,
	oy: number?,
	oz: number?,
	weapon: string?
): (string?, number?)
	local cover = nearest(x, z)
	if not cover then
		return nil
	end
	local round = weapon or "Standard"
	local stats = Config.Weapons[round]
	local amount = Buildings.hitDamage(cover.def, round, if stats then stats.damage else 40)
	local at =
		Vector3.new((cover.def.x + (ox or 0)) * M, (oy or 1.5) * M, (cover.def.z + (oz or 0)) * M)
	task.spawn(function()
		for hit = 1, hits or 1 do
			if not cover.alive then
				break
			end
			if hit > 1 then
				task.wait(seconds or 1)
			end
			-- The round's own impact, as a shell's end draws it (no shell flies, so no id).
			ShotEnd:FireAllClients({
				id = 0,
				position = Relief.lift(at),
				how = "hit",
				weapon = round,
			})
			Arena.damage(cover, amount, at, { weapon = round })
		end
	end)
	return cover.def.kind, cover.id
end

-- A driverless tank on team 1, parked at (x, z) metres with its gun on (tx, tz): created
-- once and kept (the server owns its physics, so it can be placed, where a player's
-- hull is the client's and the server's hull check puts it back).
local shooter: Tanks.Tank? = nil

function commands.shoot(
	x: number,
	z: number,
	tx: number,
	tz: number,
	rounds: number?,
	seconds: number?,
	weapon: string?
): number?
	local tank = shooter
	if not tank or not table.find(Tanks.list, tank) then
		tank = Tanks.create({ name = "Shooter", team = 1, vehicle = "Balanced", isBot = false })
		shooter = tank
	end
	assert(tank, "no shooter")
	if not tank.alive then
		Tanks.spawn(tank)
	end
	local model = tank.model
	if not model then
		return nil
	end
	local aim = math.atan2(tx - x, tz - z)
	local pivot = model:GetPivot()
	local over = Relief.level(pivot.Position).Y
	model:PivotTo(Relief.frame(x * M, z * M, Driving.orientation(aim), over))
	-- Its tracks hold it there, facing the target: the hull's AlignOrientation kept the
	-- spawn heading and turned it back.
	Driving.apply(model, { heading = aim, velocity = Vector2.zero })
	local hull = model.PrimaryPart :: BasePart
	hull.AssemblyLinearVelocity = Vector3.zero
	hull.AssemblyAngularVelocity = Vector3.zero
	tank.heading = aim
	tank.aim = aim
	Tanks.publishAim(tank)
	local round = weapon or "Rocket"
	local count = rounds or 1
	if round ~= "Standard" then
		tank.ammo[round] = (tank.ammo[round] or 0) + count
	end
	Tanks.select(tank, round)
	Tanks.publish(tank)
	task.spawn(function()
		for shot = 1, count do
			if shot > 1 then
				task.wait(seconds or 1)
			end
			if not tank.alive then
				break
			end
			tank.aim = aim
			tank.cooldown = 0
			Weapons.fire(tank)
		end
	end)
	return tank.id
end

-- Inspect the support seats during a live Studio match without replicating
-- the server's navigation state or registering a remote on public servers.
function commands.hunters()
	local rows = {}
	for _, tank in Tanks.list do
		local brain = tank.brain
		if tank.vehicle == "Humvee" and brain then
			local hunter = brain.hunter
			table.insert(rows, {
				team = tank.team,
				alive = tank.alive,
				shots = tank.shots,
				hits = tank.directHits,
				deaths = tank.deaths,
				phase = hunter and hunter.phase,
				aim = hunter and hunter.aimSeconds,
				mode = brain.mode,
				seen = brain.targetVisible,
			})
		end
	end
	return rows
end

-- Exercise the real first-knockout feed before advancing to the recap.
function commands.knockout()
	if Match.phase() ~= "playing" or Config.SoloActive then
		return false
	end
	for _, tank in Tanks.list do
		if tank.player and tank.alive then
			for _, other in Tanks.list do
				if other.team ~= tank.team and other.alive then
					Tanks.kill(other, tank, "Standard")
					return true
				end
			end
			break
		end
	end
	return false
end

-- End a Studio round through the real score and clock paths.
function commands.finish()
	if Match.phase() ~= "playing" or Config.SoloActive then
		return false
	end
	commands.knockout()
	Match.step(Config.Match.roundTime)
	return Match.phase() == "over"
end

function commands.place(x: number, z: number, degrees: number?): boolean
	for _, tank in Tanks.list do
		if tank.player and tank.alive then
			Tanks.place(tank, x * M, z * M, math.rad(degrees or 0))
			return true
		end
	end
	return false
end

function commands.calm(on: boolean?)
	Bots.calm = on ~= false
	return Bots.calm
end

function DebugHook.init()
	if not RunService:IsStudio() then
		return
	end
	local hook = Instance.new("BindableFunction")
	hook.Name = "SloppyDebug"
	hook.OnInvoke = function(name: string, ...: any)
		local command = commands[name]
		if not command then
			error("no debug command " .. tostring(name))
		end
		-- Capture tools drive the field without opening a player seat.
		if Match.awaitingDeployment() and name ~= "finish" and name ~= "calm" then
			Match.deploy()
		end
		return command(...)
	end
	hook.Parent = ServerStorage
end

return DebugHook
