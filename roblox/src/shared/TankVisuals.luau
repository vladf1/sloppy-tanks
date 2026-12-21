--!strict
-- Dresses a tank in the original's model (Tanks or Hunters). The server builds the meshes
-- once (`prepare`), as data-model content that replicates to every client, and each
-- new tank gets clones welded on: the turret and everything above it to the turret
-- part, which each client turns to the aim, the rest to the hull. The tank's own parts
-- keep the physics, hit boxes and joint and are hidden. Bots wear the first liveries
-- by tank id and players the crew livery, as the original shows them.

local MeshData = require(script.Parent.MeshData)
local TankModel = require(script.Parent.TankModel)

local TankVisuals = {}

-- Stand-in parts that keep physics, hitboxes, the turret joint or the muzzle attachment.
-- Purely decorative stand-ins (e.g. the tracks, wheels, cab and deck)
-- are destroyed once the tank is dressed so they never stay in the moving assembly.
local KEEP_STANDINS: { [string]: boolean } = {
	Hull = true,
	Hitbox = true,
	Turret = true,
	Barrel = true,
}

local BOT_LIVERIES = { "livery-0", "livery-1", "livery-2" }
local CREW_LIVERY = "livery-crew"

-- Startup schedules the player and bot groups independently. No vehicle
-- spawns until both preparations complete.
function TankVisuals.prepare(vehicle: string)
	local group = TankModel.meshes(vehicle)
	if group then
		MeshData.prepare(group)
	else
		warn(`TankVisuals: missing mesh index for {vehicle}`)
	end
end

-- Garage tanks already include the crews. Share only the bot insignia
-- missing from those models so their first appearance needn't fetch a mesh.
function TankVisuals.botLiveries(): Folder
	local folder = Instance.new("Folder")
	folder.Name = "BotLiveries"
	local group = TankModel.meshes("Balanced")
	if group then
		local seen = {}
		for _, teams in group.models do
			for _, model in teams do
				for _, piece in model do
					if table.find(BOT_LIVERIES, piece.name) then
						for _, id in piece.chunks do
							if not seen[id] then
								seen[id] = true
								local part = MeshData.part(group, id)
								if part then
									part.Parent = folder
								end
							end
						end
					end
				end
			end
		end
	end
	folder:SetAttribute("Pieces", #folder:GetChildren())
	return folder
end

local function underTurret(meshModel: MeshData.Model, index: number): boolean
	local i: number? = index
	while i do
		if meshModel[i].name == "turret" then
			return true
		end
		i = meshModel[i].parent
	end
	return false
end

-- Shown unless it is, or sits on, a livery other than the chosen one.
local function hidden(meshModel: MeshData.Model, index: number, chosen: string): boolean
	local i: number? = index
	while i do
		local name = meshModel[i].name
		if string.sub(name, 1, 7) == "livery-" and name ~= chosen then
			return true
		end
		i = meshModel[i].parent
	end
	return false
end

local function livery(model: Model): string
	if (model:GetAttribute("OwnerUserId") or 0) ~= 0 then
		return CREW_LIVERY
	end
	local id = model:GetAttribute("TankId")
	return BOT_LIVERIES[(if type(id) == "number" then id else 0) % #BOT_LIVERIES + 1]
end

-- Welds the original's pieces onto a tank (its Vehicle, Team, TankId and OwnerUserId
-- attributes set), turret straight ahead. Returns false, changing nothing, while the
-- meshes are still being prepared or once it is dressed.
function TankVisuals.dress(model: Model): boolean
	if model:GetAttribute("Dressed") then
		return false
	end
	local vehicleId = model:GetAttribute("Vehicle") or ""
	local teamIndex = model:GetAttribute("Team") or 1
	local liveryName = livery(model)
	local hull = model.PrimaryPart
	local gun = model:FindFirstChild("Barrel") :: BasePart?
	local turret = model:FindFirstChild("Turret") :: BasePart?
	local joint = hull and hull:FindFirstChild("TurretJoint") :: Motor6D?
	local meshes = TankModel.meshes(vehicleId)
	if not meshes or not MeshData.ready(meshes) then
		return false
	end
	local kinds = meshes.models[vehicleId]
	local meshModel = kinds and kinds[teamIndex] :: MeshData.Model?
	if not hull or not turret or not joint or not meshModel then
		return false
	end
	local standIns = {}
	for _, child in model:GetDescendants() do
		if child:IsA("BasePart") then
			table.insert(standIns, child)
		end
	end
	local attached: { MeshPart } = {}
	local origin = TankModel.modelOrigin(hull)
	local frames = MeshData.restFrames(meshModel)
	-- The turret part's frame with the turret straight ahead, and where the turret
	-- part is now (a tank dressed late may have turned it).
	local turretRest = CFrame.new(joint.C0.Position)
	local turretNow = hull.CFrame * turretRest
	for index, piece in meshModel do
		if hidden(meshModel, index, liveryName) then
			continue
		end
		local onTurret = underTurret(meshModel, index)
		local onGun = piece.name == "barrel" or piece.name == "muzzle"
		local anchor = if onGun and gun then gun elseif onTurret then turret else hull
		for _, chunk in piece.chunks do
			local part, center = MeshData.part(meshes, chunk)
			if not part then
				-- A local build can fail, e.g. when mesh APIs are unavailable. Keep
				-- the entire vehicle visible in its stand-ins in that case.
				for _, clone in attached do
					clone:Destroy()
				end
				return false
			end
			table.insert(attached, part)
			local inHull = origin * frames[index] * CFrame.new(center)
			local offset = if onTurret then turretRest:Inverse() * inHull else inHull
			part.Name = piece.name
			part.CFrame = (if onTurret then turretNow else hull.CFrame) * offset
			part.Parent = model
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = anchor
			weld.Part1 = part
			weld.Parent = part
		end
	end
	model:SetAttribute("Dressed", true)
	for _, part in standIns do
		if KEEP_STANDINS[part.Name] then
			part.Transparency = 1
			part.CastShadow = false
		else
			part:Destroy()
		end
	end
	return true
end

return TankVisuals
