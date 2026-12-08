-- The arena floor's height under a point, for what lies on the ground (tread marks,
-- scorches, blast rings): a ray down onto the port's own ground volume (the Arena's
-- Ground folder), never cover, tanks, debris or the visual scenery, which does not
-- take queries.

local GroundHeight = {}

local params = RaycastParams.new()
params.FilterType = Enum.RaycastFilterType.Include
params.IgnoreWater = true
local ground: Instance? = nil

-- How far above `above` (studs) a ray starts, and how far below it reaches.
local RAY_ABOVE = 20
local RAY_BELOW = 60

local function current(): Instance?
	if ground and ground.Parent then
		return ground
	end
	local arena = workspace:FindFirstChild("Arena")
	local found = arena and arena:FindFirstChild("Ground")
	if found ~= ground then
		ground = found
		params.FilterDescendantsInstances = if found then { found } else {}
	end
	return found
end

-- The floor's height (studs) under (x, z) studs, looking down from a little above
-- `above`; nil off the arena's ground or before it is built.
function GroundHeight.at(x: number, z: number, above: number): number?
	if not current() then
		return nil
	end
	local result = workspace:Raycast(
		Vector3.new(x, above + RAY_ABOVE, z),
		Vector3.new(0, -(RAY_ABOVE + RAY_BELOW), 0),
		params
	)
	return if result then result.Position.Y else nil
end

return GroundHeight
