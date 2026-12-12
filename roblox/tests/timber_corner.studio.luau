-- Run on a fresh Pine Village round with bots held via SloppyDebug "calm".
local debugHook = game.ServerStorage.SloppyDebug
local layout = require(game.ReplicatedStorage.Shared.Layout)
local map = layout.maps.Village
local function wallAt(x, z)
	for _, wall in workspace.Arena.Cover:GetChildren() do
		local def = map.cover[wall:GetAttribute("CoverId")]
		if def and def.kind == "Timber" and def.x == x and def.z == z then
			return wall
		end
	end
	error("missing Village wall")
end
local function members(wall)
	local found = {}
	for _, part in wall:GetChildren() do
		local id = part:GetAttribute("Member")
		if id then
			found[id] = part
		end
	end
	return found
end
local corner = wallAt(-33.2, -33)
local front = wallAt(-30.6575, -33)
local side = wallAt(-33.2, -31.00667)
local nextBay = wallAt(-26.5525, -33)
local fronts, sides = members(front), members(side)
local function strike()
	local kind, id = debugHook:Invoke("strike", -33.2, -33, 1, 0, 0, 1.54, 0, "Standard")
	assert(kind == "Timber" and id == corner:GetAttribute("CoverId"))
	task.wait(0.15)
end
strike()
assert(members(corner)[1] and #members(front) == 6 and #members(side) == 6)
strike()
assert(not members(corner)[1] and members(corner)[2], "stump remains")
for _, parts in { fronts, sides } do
	for i = 2, 4 do
		assert(not parts[i].Anchored and parts[i].CanCollide, "unsupported beam still fixed")
	end
	assert(parts[1].Anchored and parts[5].Anchored and parts[6].Anchored)
end
assert(#members(nextBay) == 8, "closed bay disturbed")
task.wait(1.5)
assert(fronts[4].Position.Y < 4 and sides[4].Position.Y < 4, "released beams still stacked")
return string.format(
	"both bays released, top beam heights %.2f / %.2f studs",
	fronts[4].Position.Y,
	sides[4].Position.Y
)
