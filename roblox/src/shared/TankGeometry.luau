--!strict
-- Where the original draws a tank and its wreck's fire relative to its physics hull:
-- crates/render's presentation/view.rs (`TANK_MODEL_DROP`, the instance's world
-- matrix) and crates/core's models (wreck_model.rs `wreck_vents`). The original builds a
-- vehicle in model units and scales its root by the vehicle's scale (sim/model_data.rs
-- `vehicle_scale`). The exporter bakes that scale into the meshes and their frames, so
-- Meshes.Tanks is in metres and only the model-unit constants here take the scale.

local Config = require(script.Parent.Config)

local M = Config.M
local TankGeometry = {}

-- The original's live body rests with its centre this high (m): its collider is a box
-- 0.6 m half-high on the ground (sim/hitboxes.rs `tank_contact_collider`), and the
-- drawn model rides TANK_MODEL_DROP below the body. So the model's origin sits this far
-- above the ground under the hull, and its tracks' ground-run pads (`TRACK_GROUND`, the
-- hull's lowest point, -0.197 model units) come down to a few centimetres above it.
local BODY_REST_HEIGHT = 0.6
local TANK_MODEL_DROP = 0.4
TankGeometry.MODEL_RISE = (BODY_REST_HEIGHT - TANK_MODEL_DROP) * M
TankGeometry.TRACK_GROUND = -0.197

-- The original's model units times this are metres, for constants measured in the
-- unscaled model (`TRACK_GROUND`, the wreck rings). The exported meshes already carry it.
function TankGeometry.modelScale(vehicleId: string): number
	return Config.VehicleScale[vehicleId] or Config.VehicleScale.Balanced
end

-- The original model's origin (+Z ahead, `MODEL_RISE` above the ground under the hull's
-- centre) in the frame of a hull part `hullHeight` studs high resting on the ground,
-- whose -Z is ahead.
function TankGeometry.modelOrigin(hullHeight: number): CFrame
	return CFrame.new(0, -hullHeight / 2 + TankGeometry.MODEL_RISE, 0)
		* CFrame.Angles(0, math.pi, 0)
end

-- Top of each track guard, in the hull frame. These are private to chassis
-- (tank_model.rs) and fender (tank_running_gear.rs). The collision box includes
-- fittings above this plate, so its top is not the painted surface.
local DECK = { Scout = 0.58, Balanced = 0.65, Heavy = 0.67 }
local FENDER_WIDTH = 0.46
local FENDER_RISE = 0.035

function TankGeometry.fender(vehicleId: string, hullHeight: number): (number, number)
	local unit = TankGeometry.modelScale(vehicleId) * M
	local deck = DECK[vehicleId] or DECK.Balanced
	return TankGeometry.MODEL_RISE - hullHeight / 2 + (deck + FENDER_RISE) * unit,
		FENDER_WIDTH * unit
end

-- The open turret ring a hull that lost its turret burns out of (`wreck_vents` for
-- `WreckPart::Hull`, moved from the hull's centred frame back to the model's): the
-- middle of its top in model units, its radius and its well's depth (model units).
local RINGS = {
	Scout = { top = Vector3.new(0, 0.625, -0.12), radius = 0.5, depth = 0.23 },
	Balanced = { top = Vector3.new(0, 0.695, -0.12), radius = 0.65, depth = 0.3 },
	Heavy = { top = Vector3.new(0, 0.715, -0.12), radius = 0.65, depth = 0.32 },
}

export type Ring = {
	-- The ring's top in the model's frame (studs, at the vehicle's scale).
	top: Vector3,
	-- Its radius and its well's depth (m).
	radius: number,
	depth: number,
}

function TankGeometry.wreckRing(vehicleId: string): Ring
	local ring = RINGS[vehicleId] or RINGS.Balanced
	local scale = TankGeometry.modelScale(vehicleId)
	return {
		top = ring.top * scale * M,
		radius = ring.radius * scale,
		depth = ring.depth * scale,
	}
end

return TankGeometry
