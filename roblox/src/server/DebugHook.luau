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

local RunService = game:GetService("RunService")
local ServerStorage = game:GetService("ServerStorage")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Buildings = require(Shared.Buildings)
local Config = require(Shared.Config)
local Net = require(Shared.Net)

local Arena = require(script.Parent.Arena)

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
			ShotEnd:FireAllClients({ id = 0, position = at, how = "hit", weapon = round })
			Arena.damage(cover, amount, at, { weapon = round })
		end
	end)
	return cover.def.kind, cover.id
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
		return command(...)
	end
	hook.Parent = ServerStorage
end

return DebugHook
