--!strict
-- Only these display choices cross between places. A run always starts from
-- fresh server state. A transfer must never carry scores or permissions.
local Config = require(script.Parent.Config)
local Catalog = require(script.Parent.Catalog)
local Layout = require(script.Parent.Layout)

local Vote = require(script.Parent.RoundVote)

local DeploymentPlan = {}
export type Plan = {
	vehicle: string,
	solo: boolean,
	mapId: string?,
	difficulty: string?,
	camera: string?,
}

-- preferences.rs difficulty_on: a phone starts Solo on Easy, larger
-- devices on Normal. Only a previous Solo choice can override the default.
-- Solo settings never change the public team's bot difficulty.
function DeploymentPlan.soloDraft(
	mapId: string,
	phone: boolean,
	previous: string?
): { mapId: string, difficulty: string, camera: string }
	return {
		camera = "Classic",
		mapId = if table.find(Layout.order, mapId) then mapId else Layout.order[1],
		difficulty = if previous and Catalog.difficulty(previous)
			then previous
			elseif phone then "Easy"
			else "Normal",
	}
end

function DeploymentPlan.read(value: any): Plan?
	if
		type(value) ~= "table"
		or type(value.vehicle) ~= "string"
		or not table.find(Config.VehicleOrder, value.vehicle)
	then
		return nil
	end
	if value.solo == false then
		return { vehicle = value.vehicle, solo = false }
	end
	if
		value.solo ~= true
		or type(value.mapId) ~= "string"
		or not table.find(Layout.order, value.mapId)
		or type(value.difficulty) ~= "string"
		or not Catalog.difficulty(value.difficulty)
		or (value.camera ~= nil and not table.find(Vote.VIEWS, value.camera))
	then
		return nil
	end
	return {
		vehicle = value.vehicle,
		solo = true,
		mapId = value.mapId,
		difficulty = value.difficulty,
		-- A transfer from a server running the previous version omits the camera.
		camera = value.camera or "Classic",
	}
end

-- A Studio file has no published destination. Only that file can switch
-- an ordinary server in place, and only while its tester is alone.
function DeploymentPlan.route(
	solo: boolean,
	reserved: boolean,
	localFile: boolean,
	players: number
): string
	if solo then
		if reserved or localFile then
			return if players == 1 then "solo" else "busy"
		end
		return "reserve"
	end
	return if reserved then "public" else "team"
end

return DeploymentPlan
