--!nocheck
-- Edit-mode probe. The runner supplies NO_HOUSES and only invokes this in a disposable local file.
assert(game.PlaceId == 0 and game:GetService("RunService"):IsEdit())
local server = game.ServerScriptService.SloppyTanks
local function insertBefore(module, needle, code)
	local source = module.Source
	local at = assert(source:find(needle, 1, true), needle)
	assert(not source:find(needle, at + 1, true), "ambiguous insertion point")
	module.Source = source:sub(1, at - 1) .. code .. "\n" .. source:sub(at)
end

local main = server:FindFirstChild("Main")
assert(main and main:IsA("Script"), "missing Main server script")
insertBefore(
	main,
	"local DebugHook = ",
	[[
assert(game.PlaceId == 0 and game:GetService("RunService"):IsStudio())
Bots.calm = true
]]
)

if NO_HOUSES then
	insertBefore(
		server.Arena,
		"local SPAWN_HOUSES = 4",
		[[
local function skipVillageHousePreparation(mapId: string): boolean
	return mapId == "Village" and game.PlaceId == 0 and game:GetService("RunService"):IsStudio()
end
]]
	)
	insertBefore(
		server.Arena,
		"local started = os.clock()\n\t\tHouseCollapse.prepareBodies(mapId)",
		[[
		if skipVillageHousePreparation(mapId) then
			folder:SetAttribute("SpawnPieces", 0)
			return
		end
		]]
	)
	insertBefore(
		server.Arena,
		'if mapId == "Village" then\n\t\ttask.defer(HouseCollapse.prepareBodies, mapId)',
		[[
	if skipVillageHousePreparation(mapId) then
		MapVisuals.prepare(mapId)
		return
	end
	]]
	)
	insertBefore(
		server.Arena,
		"if not cover.alive or cover.hp == math.huge then\n\t\treturn false\n\tend",
		[[
	if cover.def.kind == "House" and skipVillageHousePreparation(Arena.map.id) then return false end
	]]
	)
end
return "cold join instrumentation installed"
