-- Run in a fresh Studio client, with both immediate and deferred signals.
-- In a local test place this can also run directly under StarterPlayerScripts
-- as a LocalScript to share the active game's PerfTier and HudSettings.
local player = game.Players.LocalPlayer
assert(player:WaitForChild("PlayerGui", 10):WaitForChild("SloppyTanksHud", 30), "HUD did not load")
local scripts = player.PlayerScripts.SloppyTanks
local tier = require(game.ReplicatedStorage.Shared.PerfTier)
require(scripts.HudSettings)
local original = tier.setting()
local function emitter(rate)
	local effect = Instance.new("ParticleEmitter")
	effect.Enabled = false
	effect.Rate = rate
	effect.Parent = workspace
	return effect
end

tier.setSetting("high")
local smoke = emitter(80)
local fire = emitter(12.5)
local changes = 0
smoke:GetPropertyChangedSignal("Rate"):Connect(function()
	changes += 1
end)

local function expect(smokeRate, fireRate)
	-- Drain deferred change notifications, including any caused by scaling.
	task.wait()
	task.wait()
	assert(smoke.Rate == smokeRate, `smoke expected {smokeRate}, got {smoke.Rate}`)
	assert(fire.Rate == fireRate, `fire expected {fireRate}, got {fire.Rate}`)
end

local ok, problem = pcall(function()
	tier.setSetting("medium")
	expect(40, 6.25)
	-- A trail or supply signal updates its own rate while quality is reduced.
	changes = 0
	smoke.Rate = 60
	expect(30, 6.25)
	assert(changes == 2, `expected one effect update and one scaling write, got {changes}`)
	tier.setSetting("low")
	expect(15, 3.125)
	fire.Parent = nil
	fire.Parent = workspace
	expect(15, 3.125)
	tier.setSetting("medium")
	tier.setSetting("high")
	expect(60, 12.5)
end)
smoke:Destroy()
fire:Destroy()
tier.setSetting(original)
assert(ok, problem)
return "particle rates scaled once and restored"
