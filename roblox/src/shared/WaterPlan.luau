--!strict
-- Where each map's water goes as Roblox terrain, and how it looks. The original draws
-- the village creek and the harbor basin with its own water pass (water.wgsl,
-- `WaterSettings::creek` and `::harbor`: a mirrored sky over a depth-tinted scatter
-- colour, ripples, a sun glint and foam); the port fills the same regions
-- (`WaterData`, exported from the original's water surfaces) with terrain water,
-- which waves, reflects and refracts by itself, and `TerrainWater` writes them.
--
-- Terrain voxels are 4 studs (1.33 m). The creek's ribbon is about 13 m wide, so
-- its fill reaches `CREEK_BANK_MARGIN` further under each bank, where the baked
-- valley rises above the water and hides the voxels' steps: the water's edge is
-- then where the bank meets it, as in the original. The harbor's rectangles lie on
-- the voxel grid already (20 m tiles from -180 m). The fills reach below the
-- surface by a depth that keeps the creek's baked bed and the quay walls' feet in
-- the water. Nothing in the game queries water: shells, line of sight and spawns
-- raycast with Include filters (or `IgnoreWater`), and no tank can reach either body.

local Config = require(script.Parent.Config)
local WaterData = require(script.Parent.WaterData)

local M = Config.M

local WaterPlan = {}

-- Metres the creek's fill reaches past its ribbon under each bank. The baked valley
-- (village_landscape.rs `valley_height_at`) crosses the creek's height about 6.9 m from
-- its centreline and stands about 0.8 m above it at 7.5 m, so the margin stays hidden.
local CREEK_BANK_MARGIN = 1
-- Metres of water below each surface: under the creek's bed (-4.2 m, 1.55 m down) and
-- the quay walls' footing.
local CREEK_DEPTH = 2.5
local HARBOR_DEPTH = 4

export type Fill = {
	-- "Block": a box at `cframe` of `size`; "Cylinder": an upright cylinder at
	-- `cframe` of `height` and `radius`. Studs.
	shape: "Block" | "Cylinder",
	cframe: CFrame,
	size: Vector3?,
	height: number?,
	radius: number?,
}

-- How a map's water looks: Terrain's water properties, set when its water is written.
-- Roblox keeps one set for the whole place, which suits a game that shows one map at a
-- time. Calibrated from the original's settings (water.wgsl, `WaterSettings`) and the
-- web captures on the gameplay camera (roblox-critic round 4): the creek's open water
-- reads #1c5b88 mid-stream and #285675 by the banks (the sky's blue over its deep
-- green), the basin #14597a in open water and #064163 in the quays' lee. Terrain water
-- draws far lighter and more saturated than `color`, and adds its own sky reflection on
-- top, so the colours sit well darker and greyer than the captures and the
-- reflectance stays low; each map's pair is measured below. The harbor's foam is a baked
-- see-through band `harbor_water.rs` lifts 0.12 m above the surface; its waves stay
-- well under that so the swell never covers the foam.
export type Look = {
	color: Color3,
	transparency: number,
	reflectance: number,
	waveSize: number,
	waveSpeed: number,
}

WaterPlan.looks = {
	Village = {
		-- At 0x1f5274 and reflectance 0.35 the creek read #1e85ba from the overview
		-- against the original's #26638c; deeper blues came out more saturated still
		-- (0x0a2e4a read #013a73), so the creek takes a greyer colour: this pair reads
		-- #236994 (roblox-critic round 4).
		color = Color3.fromRGB(0x28, 0x48, 0x60),
		-- Mostly opaque: the original's scatter colour hides the bed but for the
		-- shallows, where the baked bank shows through.
		transparency = 0.25,
		reflectance = 0.15,
		-- `WaterSettings::creek`: a gentle 7 m ripple on a slower clock (0.65).
		waveSize = 0.05,
		waveSpeed = 6,
	},
	Harbor = {
		-- Terrain water draws far lighter and more saturated than its colour: at 0x105070
		-- and reflectance 0.35 the basin read #286e92 (and #0683ab on the gameplay
		-- camera) against the original's #145271. Under the port's current lighting
		-- 0x0a2e4a read #00345c on the gameplay camera against the web's #174f73 (open
		-- water west of the spawn quay); this colour reads #155170 there.
		color = Color3.fromRGB(0x1e, 0x40, 0x5c),
		-- Deep water: the original shows no bed through the basin.
		transparency = 0.05,
		reflectance = 0.15,
		-- `WaterSettings::harbor`: stronger normals and a shorter 4 m ripple; Roblox's
		-- swell at 0.1 studs stays under the foam band.
		waveSize = 0.1,
		waveSpeed = 8,
	},
} :: { [string]: Look }

-- The creek's fills: a box along each stretch between two samples, its width the
-- wider sample's ribbon plus the bank margin, and an upright cylinder at each sample
-- to close the wedges a bend leaves between neighbouring boxes.
local function creekFills(height: number, samples: { { number } }): { Fill }
	local fills: { Fill } = {}
	local top = height * M
	local depth = CREEK_DEPTH * M
	local middle = top - depth / 2
	for i, sample in samples do
		local x, z, half = sample[1] * M, sample[2] * M, (sample[3] + CREEK_BANK_MARGIN) * M
		table.insert(fills, {
			shape = "Cylinder",
			cframe = CFrame.new(x, middle, z),
			height = depth,
			radius = half,
		})
		local nextSample = samples[i + 1]
		if nextSample then
			local nx, nz = nextSample[1] * M, nextSample[2] * M
			local along = Vector3.new(nx - x, 0, nz - z)
			local length = along.Magnitude
			if length > 1e-6 then
				local nextHalf = (nextSample[3] + CREEK_BANK_MARGIN) * M
				local centre = Vector3.new((x + nx) / 2, middle, (z + nz) / 2)
				table.insert(fills, {
					shape = "Block",
					cframe = CFrame.lookAt(centre, centre + along),
					size = Vector3.new(2 * math.max(half, nextHalf), depth, length),
				})
			end
		end
	end
	return fills
end

local function harborFills(height: number, rects: { { number } }): { Fill }
	local fills: { Fill } = {}
	local top = height * M
	local depth = HARBOR_DEPTH * M
	for _, rect in rects do
		local x0, z0, x1, z1 = rect[1] * M, rect[2] * M, rect[3] * M, rect[4] * M
		table.insert(fills, {
			shape = "Block",
			cframe = CFrame.new((x0 + x1) / 2, top - depth / 2, (z0 + z1) / 2),
			size = Vector3.new(x1 - x0, depth, z1 - z0),
		})
	end
	return fills
end

-- The terrain fills for `mapId`'s water, in studs; empty for a map without water.
function WaterPlan.fills(mapId: string): { Fill }
	local data = (WaterData :: any)[mapId]
	if not data then
		return {}
	end
	if data.creek then
		return creekFills(data.height, data.creek)
	end
	return harborFills(data.height, data.rects)
end

-- The surface height of `mapId`'s water in studs, or nil.
function WaterPlan.surface(mapId: string): number?
	local data = (WaterData :: any)[mapId]
	return if data then data.height * M else nil
end

return WaterPlan
