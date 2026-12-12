-- Server, fresh Harbor with bots held. Leave one crate of a touching pair intact.
local arena = workspace.Arena
local map = require(game.ReplicatedStorage.Shared.Layout).maps.Harbor
local function crateAt(x)
	for _, model in arena.Cover:GetChildren() do
		local def = map.cover[model:GetAttribute("CoverId")]
		if def and def.kind == "Cargo" and def.x == x and def.z == -22 then
			return model
		end
	end
	error("missing cargo")
end
local left, right = crateAt(-31.6), crateAt(-28.4)
local function breakCrate(crate, x)
	local kind, id = game.ServerStorage.SloppyDebug:Invoke("strike", x, -22, 3, 0.1)
	assert(kind == "Cargo" and id == crate:GetAttribute("CoverId"))
	task.wait(0.45)
	assert(not crate.Parent, "cargo still standing")
	for _, piece in arena.Debris:GetChildren() do
		assert(piece.Name ~= "Crate" and piece.Name ~= "Batten", "intact crate part in debris")
	end
end
breakCrate(left, -31.6)
assert(right.Parent == arena.Cover, "neighbor was removed")
breakCrate(right, -28.4)
local kind, drumId = game.ServerStorage.SloppyDebug:Invoke("strike", -24, -22, 1)
assert(kind == "Drum")
task.wait(0.2)
for _, model in arena.Cover:GetChildren() do
	assert(model:GetAttribute("CoverId") ~= drumId, "exploded drum still standing")
end
for _, piece in arena.Debris:GetChildren() do
	assert(piece.Name ~= "Drum" and piece.Name ~= "Hoop", "solid barrel in debris")
end
return "both crates cleared independently and no barrel or hoops survived"
