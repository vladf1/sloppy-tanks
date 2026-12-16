-- Server, fresh Harbor with bots held. Leave one crate of a touching pair intact.
local arena = workspace.Arena
local M = require(game.ReplicatedStorage.Shared.Config).M
local map = require(game.ReplicatedStorage.Shared.Layout).maps.Harbor
local hook = game.ServerStorage.SloppyDebug
hook:Invoke("calm", true)
local function crateAt(x, z)
	for _, model in arena.Cover:GetChildren() do
		local def = map.cover[model:GetAttribute("CoverId")]
		if def and def.kind == "Cargo" and def.x == x and def.z == z then
			return model
		end
	end
	error("missing cargo")
end
local function count(parent, name)
	local n = 0
	for _, part in parent:GetChildren() do
		if part.Name == name then
			n += 1
		end
	end
	return n
end

-- cargo_crates.rs: one shell per wall, then an open lane. A shot
-- through the middle of the decorative diagonal misses its frame.
local center = crateAt(-4, -20)
local function shoot(x)
	hook:Invoke("shoot", x, -11, x, -20, 1, 0.1, "Standard")
	task.wait(0.7)
end
shoot(-4)
assert(
	count(center, "CargoBoard") == 24 and count(center, "CargoFrame") == 16,
	"first blow did not strip one face"
)
assert(count(arena.Debris, "CargoBoard") == 8, "boards vanished")
shoot(-4)
assert(
	count(center, "CargoBoard") == 16 and count(center, "CargoLid") > 0,
	"second blow missed far wall"
)
shoot(-4)
assert(
	count(center, "CargoBoard") == 16 and count(center, "CargoFrame") == 16,
	"blocked by an invisible face"
)
shoot(-5.42)
assert(count(center, "CargoFrame") == 12, "batten survived a direct hit and burst")

local left, right = crateAt(-31.6, -22), crateAt(-28.4, -22)
local function breakCrate(crate, x)
	for _, offset in { { 1.49, 1.5 }, { 1.49, -1.5 }, { 1.55, 1.25 } } do
		local kind, id = hook:Invoke("strike", x, -22, 2, 0.05, offset[1], 1.2, offset[2])
		assert(kind == "Cargo" and id == crate:GetAttribute("CoverId"))
		task.wait(0.15)
	end
	assert(not crate.Parent, "unsupported crate still standing")
	for _, piece in arena.Debris:GetChildren() do
		assert(
			piece.Name ~= "Crate" and piece.Name ~= "Batten" and piece.Name ~= "CargoFloor",
			"intact crate part in debris"
		)
	end
end
breakCrate(left, -31.6)
assert(right.Parent == arena.Cover and not right:FindFirstChild("CargoFrame"), "neighbor damaged")
task.wait(1.25)
-- Once at rest Roblox anchors every plank individually. Count the pair
-- of long rims per section and the two end rims instead of physics roots.
assert(count(arena.Debris, "LidRim") == 8, "the lid did not split into three panels")
local torn = false
for _, p in arena.Debris:GetChildren() do
	if p.Name == "CargoBoard" and p.Size.X < 2.3 * M then
		torn = true
	end
end
assert(torn, "wall landed without splitting")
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
return "Harbor opened opposing faces, broke a batten, split the falling wall and lid, and cleared both crates and drum"
