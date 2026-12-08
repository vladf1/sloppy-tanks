--!strict
-- Fills the map's water (the village creek, the harbor basin) with Roblox terrain
-- water and gives it the map's look (`WaterPlan`), in place of the flat-coloured
-- water the exporter used to bake into the scenery meshes. Terrain replicates to every
-- client by itself; Roblox draws its waves, reflections and refraction, so the water
-- costs no mesh bytes and moves like water.
--
-- The port uses terrain for nothing else, so each build clears all of it first.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local WaterPlan = require(Shared.WaterPlan)

local TerrainWater = {}

-- Clears the last map's water and writes `mapId`'s, if it has any. Synchronous: the
-- harbor's basin (about 0.7 million voxels) takes a moment, once per round.
function TerrainWater.apply(mapId: string)
	local terrain = workspace.Terrain
	terrain:Clear()
	local fills = WaterPlan.fills(mapId)
	if #fills == 0 then
		return
	end
	local look = WaterPlan.looks[mapId]
	if look then
		terrain.WaterColor = look.color
		terrain.WaterTransparency = look.transparency
		terrain.WaterReflectance = look.reflectance
		terrain.WaterWaveSize = look.waveSize
		terrain.WaterWaveSpeed = look.waveSpeed
	end
	for _, fill in fills do
		if fill.shape == "Block" then
			terrain:FillBlock(fill.cframe, fill.size :: Vector3, Enum.Material.Water)
		else
			terrain:FillCylinder(
				fill.cframe,
				fill.height :: number,
				fill.radius :: number,
				Enum.Material.Water
			)
		end
	end
end

return TerrainWater
