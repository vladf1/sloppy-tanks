-- Run on the server in a fresh Village playtest. Like destruction_physics.rs,
-- put each landed piece in a clear lane and drive a Scout into it for two seconds.
local shared = game.ReplicatedStorage.Shared
local Config = require(shared.Config)
local Driving = require(shared.Driving)
local TankModel = require(shared.TankModel)
local M = Config.M
local kill = game.ServerStorage.SloppyExplosionDebug
local driver = assert(game.Players:GetPlayers()[1], "need a Studio client")
local lanes = {}
local wrecks = {}

for _, style in { "burnout", "breakup" } do
	for _, model in workspace.Tanks:GetChildren() do
		if
			model:GetAttribute("IsBot")
			and not model:GetAttribute("Wreck")
			and model:GetAttribute("Vehicle") ~= "Humvee"
		then
			local at = model.PrimaryPart.Position / M
			assert(kill:Invoke("kill", at.X, at.Z, style))
			assert(model:GetAttribute("Wreck"), "expected a wreck")
			table.insert(wrecks, model)
			table.insert(lanes, { label = style, piece = model.PrimaryPart })
			if style == "breakup" then
				table.insert(lanes, { label = "turret", piece = model.Turret })
			end
			break
		end
	end
end
assert(#lanes == 3, "need two tracked bots")
task.wait(3.3) -- past even the highest throw and the old anchoring delay

-- Isolate the contacts from scenery and passing bots on the same ground material.
local floor = Instance.new("Part")
floor.Anchored = true
floor.Material = workspace.Arena.Ground.Ground.Material
floor.Size = Vector3.new(60, 1, 40) * M
floor.Position = Vector3.new(0, 100, 0) * M
floor.Parent = workspace
game.Debris:AddItem(floor, 15)
for i, lane in lanes do
	local start = floor.Position + Vector3.new(-15, 0.5, (i - 2) * 10) * M
	local piece = lane.piece
	piece.CFrame = CFrame.new(start + Vector3.yAxis * (piece.Size.Y / 2))
	piece.AssemblyLinearVelocity = Vector3.zero
	piece.AssemblyAngularVelocity = Vector3.zero
	local scout = TankModel.build("Scout", 1, start - Vector3.xAxis * 4 * M, math.pi / 2)
	scout.PrimaryPart.CollisionGroup = "Tanks"
	scout.Parent = workspace.Tanks
	game.Debris:AddItem(scout, 5)
	-- One solver on the server masks the blocked pushes seen by a real client.
	scout.PrimaryPart:SetNetworkOwner(driver)
	lane.scout = scout
	lane.start = start.X
end
task.wait(0.5)
for _, lane in lanes do
	assert(lane.piece:GetNetworkOwner() == driver, lane.label .. " did not follow the driver")
	Driving.apply(
		lane.scout,
		Driving.step(math.pi / 2, Vector2.xAxis, Config.Vehicles.Scout.speed, false, false, 1 / 60)
	)
end
task.wait(2)
local results = {}
local passed = true
for _, lane in lanes do
	local piece = lane.piece
	local dx = (piece.Position.X - lane.start) / M
	local scoutX = (lane.scout.PrimaryPart.Position.X - lane.start) / M
	table.insert(
		results,
		string.format(
			"%s anchored=%s group=%s moved=%.2fm scoutX=%.2fm",
			lane.label,
			tostring(piece.Anchored),
			piece.CollisionGroup,
			dx,
			scoutX
		)
	)
	passed = passed and not piece.Anchored and dx > 2 and scoutX > 0
end
for _, lane in lanes do
	lane.scout:Destroy()
end
local report = table.concat(results, " | ")
assert(passed, report)
task.wait(0.5)
for _, lane in lanes do
	assert(lane.piece:GetNetworkOwner() == nil, "server should reclaim the wreck")
end
for _, model in wrecks do
	local deadline = model:GetAttribute("WreckEnds") + 0.5
	while model.Parent and workspace:GetServerTimeNow() < deadline do
		task.wait(0.1)
	end
	assert(not model.Parent, "wreck survived cleanup")
end
floor:Destroy()
return report
