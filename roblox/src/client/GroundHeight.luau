-- The arena floor's height under a point, for what lies on the ground (tread marks,
-- scorches, blast rings): uses the flat Ground slab directly in O(1) when `(x, z)` lies
-- within its horizontal footprint, falling back to a ray down onto `Arena.Ground` if a
-- map ever adds uneven ground volumes.

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Relief = require(Shared.Relief)

local GroundHeight = {}

local params = RaycastParams.new()
params.FilterType = Enum.RaycastFilterType.Include
params.IgnoreWater = true
local ground: Instance? = nil
local flatSlab: BasePart? = nil
local flatY = 0
local flatMinX, flatMaxX = 0, 0
local flatMinZ, flatMaxZ = 0, 0

-- How far above `above` (studs) a ray starts, and how far below it reaches.
local RAY_ABOVE = 20
local RAY_BELOW = 60

local function refreshFlat(folder: Instance?)
	flatSlab = nil
	if not folder then
		return
	end
	local single: BasePart? = nil
	for _, child in folder:GetChildren() do
		if child:IsA("BasePart") and child.CanQuery then
			if single ~= nil then
				-- Multiple queryable ground volumes: fall back to raycasts.
				return
			end
			single = child
		end
	end
	if single and single.CFrame.UpVector.Y > 0.999 then
		flatSlab = single
		local pos = single.Position
		local half = single.Size * 0.5
		flatY = pos.Y + half.Y
		flatMinX, flatMaxX = pos.X - half.X, pos.X + half.X
		flatMinZ, flatMaxZ = pos.Z - half.Z, pos.Z + half.Z
	end
end

local function current(): Instance?
	if ground and ground.Parent then
		return ground
	end
	local arena = workspace:FindFirstChild("Arena")
	local found = arena and arena:FindFirstChild("Ground")
	if found ~= ground then
		ground = found
		params.FilterDescendantsInstances = if found then { found } else {}
		refreshFlat(found)
	end
	return found
end

-- The floor's height (studs) under (x, z) studs, looking down from a little above
-- `above`; nil off the arena's ground or before it is built.
function GroundHeight.at(x: number, z: number, above: number): number?
	if not current() then
		return nil
	end
	-- The Neighborhood's solid ground is slabs near the ground that is seen, which marks
	-- lie on.
	if Relief.active then
		return Relief.height(x, z)
	end
	if flatSlab and flatSlab.Parent then
		if x >= flatMinX and x <= flatMaxX and z >= flatMinZ and z <= flatMaxZ then
			if above + RAY_ABOVE >= flatY and above - RAY_BELOW <= flatY then
				return flatY
			end
		end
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
