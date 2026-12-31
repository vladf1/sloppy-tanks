--!strict
-- A house comes apart as the original's cottages do (structure_physics.rs), body by
-- body: the exporter (tools/export-levels, `ruins.rs`) draws each body the original's
-- structure breaks a cottage into as the original draws a fallen body, torn timber at
-- every broken edge, into Meshes/Bodies_<map> (uploaded as a Roblox model like the
-- rest). Ruins_<map> lists the bodies and Frame_<map>_<id> their structural members.
--
-- The offices and entries before the Neighborhood's houses come apart the same way, by
-- their own frames (entry_structure.rs).
--
-- Stage the meshes before the first hit. Each opening then removes real
-- supports from the Rust house frame. Unsupported sections come down under
-- gravity and break apart at their landing cuts. Only the plinth and
-- surviving sill sections remain when the building has been levelled.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HouseFall = require(script.Parent.HouseFall)
local HouseFootings = require(script.Parent.HouseFootings)

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local HouseFrame = require(Shared.HouseFrame)
local Relief = require(Shared.Relief)
local TimberMotion = require(Shared.TimberMotion)
local GameData = require(Shared.GameData)
local MeshData = require(Shared.MeshData)
local ModelAssets = require(Shared.ModelAssets) :: { [string]: { hash: string? } }
local Net = require(Shared.Net)
local FallenPieces = require(script.Parent.FallenPieces)

local M = Config.M
local Effect = Net.remote("Effect")

-- Emit one cue per group of roof sheets that reach the rubble together.
local ROOF_INTERVAL = 0.26
local roofTimes: { [any]: number } = setmetatable({}, { __mode = "k" }) :: any
local function roofLanding(cover: any, at: Vector3)
	local now = FallenPieces.now()
	if now - (roofTimes[cover] or -math.huge) >= ROOF_INTERVAL then
		roofTimes[cover] = now
		Effect:FireAllClients({ kind = "roofLand", position = at })
	end
end

local HouseCollapse = {}

-- Where untouched houses' bodies wait for their first hit. Clients fetch the mesh of
-- every part in the Workspace, even an invisible one: in a cold join those thousands of
-- requests held back the field's own art. Here they replicate without being fetched, and
-- each client warms them behind the game (HouseWarmup.luau).
local parked = Instance.new("Folder")
parked.Name = Config.ParkedHousesName
parked.Parent = ReplicatedStorage

-- A reserved Solo arrival waits until the client has fetched every house's bodies
-- (OpeningAssets.waitForSoloDamage), so its houses keep theirs in the world.
local parking = true
function HouseCollapse.keepBodiesInWorld()
	parking = false
end

-- The share of a house's dust and litter its entry throws up (entry_structure.rs
-- ENTRY_DUST over house_structure.rs COTTAGE_DUST).
HouseCollapse.ENTRY_SHARE = 3 / 7

-- The original's numbers (metres, seconds, radians):
-- A part giving way slumps out from the structure's middle at this speed, and a wall
-- alone tips out over its foot at this rate (structure_physics.rs SLUMP_SPEED,
-- SLUMP_TIP).
local SLUMP_SPEED = 0.6
local SLUMP_TIP = 0.6
-- The unsupported end pitches down toward the opening. Keep the far
-- slope near the ridge while the nearer one slips out past the eaves.
local ROOF_SLIDE = 1.6
local ROOF_TIP = 1.2
-- A blast throws what it tears loose this fast from it (BLAST_THROW), over an HE
-- shell's reach (HE_BLAST_RADIUS).
local BLAST_THROW = 2.5
local BLAST_REACH = 1.4
-- A cottage's fallen piece lies LIFE plus up to LIFE_SPREAD by its lowest part, and is
-- gone by DEADLINE (house_structure.rs COTTAGE_DEBRIS).
local LIFE = 11
local LIFE_SPREAD = 6
local DEADLINE = 19.5
-- Timber density and friction (house_structure.rs).
local TIMBER = PhysicalProperties.new(0.35, 0.7, 0.05, 1, 1)
-- A fallen wall piece's tint over its painted colours: down in the dust, its fresh
-- cream siding read as new plywood, the brightest thing in the ruin, where the
-- original's rubble is weathered brown.
local DUSTED = Color3.fromRGB(196, 182, 162)
-- A blow breaks the wall body nearest it within an HE shell's burst (HE_BLAST_RADIUS,
-- m), and the glass there.
local STRIKE_REACH = 1.4
-- The share of its parts a cottage has lost when it counts as levelled (house_structure.rs
-- LEVELLED: under 45% stand): a house down to no hit points has lost this share of its
-- wall bodies to the blows before it falls. The share broken grows as the cube of the
-- hit points lost (BREAK_GROWTH): the original's first blows only hole the wall they
-- strike, and the house goes in its last ones; in proportion, a cottage's first rocket
-- (a third of its hit points) broke seven of its forty wall bodies, and everything they
-- held went with them: the whole front, both storeys, at once.
local LOST_WHEN_LEVELLED = 0.55
local BREAK_GROWTH = 3
-- An entry that has lost its roof is down once less than this share of it stands, the
-- original's share for any entry (entry_structure.rs LEVELLED).
local ENTRY_LEVELLED = 0.4
-- How often (s) the falling pieces are checked for clearing the walls left standing,
-- and for how long: each moves to the "Landing" group, which meets those walls, once
-- its box overlaps none of them. Falling as "Rubble", which meets no standing cover (it
-- starts out touching the walls it was cut from, which would fling it across the yard),
-- the roof went straight through the walls, where the web's slab comes to rest on them.
local LANDING_CHECK = 0.1
local LANDING_WINDOW = 4
-- Limit pending hits while hidden geometry is still loading.
local MAX_WAITING = 24

type BodyInfo = {
	first: number,
	coarse: number,
	upright: boolean?,
	brick: boolean?,
	glass: boolean?,
	stub: boolean?,
	roof: boolean?,
	-- Holds a roof sheet (`roof` also marks bodies of gable or attic floor alone).
	sheet: boolean?,
	chunks: { number },
	members: { number },
	floor: boolean?,
	box: { number }?,
}
type HouseData = {
	tower: boolean?,
	bodies: { BodyInfo },
	ruin: { number },
	plinth: { turn: number, w: number, d: number, h: number },
}

-- A house standing in its bodies once it took damage: each body's parts by index (body
-- 0 the ruin), and the bodies gone (broken out or fallen).
type Standing = {
	model: Instance,
	data: HouseData,
	structure: HouseFrame.Frame,
	frame: CFrame,
	pieces: { [number]: { BasePart } }?,
	bones: { [number]: { Bone } }?,
	motion: { [number]: { [number]: Bone } }?,
	hybrid: boolean,
	staged: Folder?,
	gone: { [number]: boolean },
	waiting: { { at: Vector3, lost: number, level: () -> () } },
	building: boolean,
	-- Standing hidden behind the drawn mesh, untouched yet (`prepare`).
	hidden: boolean,
	-- Threads waiting for the bodies to stand.
	ready: { thread },
}

local standing: { [any]: Standing } = setmetatable({}, { __mode = "k" }) :: any

-- Keyed by the block rounds meet: on rolling ground its level copy, `standing` in the ruin.
type Sill = { cover: any, parts: { BasePart }, bones: { Bone }?, standing: BasePart }
local sills: { [BasePart]: Sill } = setmetatable({}, { __mode = "k" }) :: any

-- The unweighted root is at ground level. Every intact joint is above
-- ground or at the origin (the permanent floor). Leave a spent skin in
-- the ruin for cleanup, but stop drawing and casting shadows with it.
local BURIAL_MARGIN = Config.HouseSkinBurialMargin
local function hideIfSpent(root: Bone)
	for _, child in root:GetChildren() do
		if (child :: Bone).CFrame.Position.Y > -BURIAL_MARGIN then
			return
		end
	end
	local mesh = root.Parent :: MeshPart
	-- A late join only needs warm copies of pieces that can still appear.
	mesh:RemoveTag(Config.OpeningMeshTag)
	mesh.Transparency = 1
	mesh.CastShadow = false
end

local function bury(bone: Bone, height: number)
	if not bone.Parent then
		return
	end
	local cf = bone.CFrame
	bone.CFrame = CFrame.new(cf.X, -height / 2 - BURIAL_MARGIN, cf.Z) * cf.Rotation
	hideIfSpent(bone.Parent :: Bone)
end

local function removeSection(parts: { BasePart }, bones: { Bone }?)
	if bones then
		-- Keep the skin bounds tight for culling without relying on material order.
		local height = 0
		for _, part in parts do
			height = math.max(height, part.Size.Y)
		end
		for _, bone in bones do
			bury(bone, height)
		end
	end
	for _, part in parts do
		part:Destroy()
	end
end

-- Only the original body collides. Its initial render pose drives the corresponding
-- rigid section on each client. When the body retires, persist the erased pose for
-- clients joining later, even if nobody saw the fall.
local movingBones: { [Bone]: boolean } = {}
local function attachMotion(part: BasePart, bone: Bone)
	local root = bone.Parent :: Bone
	local mesh = root.Parent :: MeshPart
	movingBones[bone] = true
	local height = part.Size.Y
	local link = Instance.new("ObjectValue")
	link.Name = "DrawBone"
	link.Value = bone
	link:SetAttribute("Offset", part.CFrame:ToObjectSpace(bone.WorldCFrame))
	link:AddTag(Config.PackedHouseMotionTag)
	link.Parent = part
	part.Transparency = 1
	part.CastShadow = false
	part.Destroying:Once(function()
		if not movingBones[bone] then
			return
		end
		movingBones[bone] = nil
		if bone.Parent and mesh.Parent then
			bury(bone, height)
		end
	end)
end

-- A sill still stops a round at hull height. Once struck, both its painted
-- pieces and its box must leave the route, without scoring a second house.
function HouseCollapse.breakSill(block: BasePart, from: Vector3): any
	local sill = sills[block]
	if not sill then
		return nil
	end
	sills[block] = nil
	Effect:FireAllClients({
		kind = "shatter",
		cover = "House",
		position = sill.standing.Position,
		from = from,
		size = block.Size.Magnitude / M,
		color = sill.cover.def.color,
	})
	removeSection(sill.parts, sill.bones)
	sill.standing:Destroy()
	block:Destroy()
	return sill.cover
end

local function module(prefix: string, mapId: string): ModuleScript?
	local meshes = MeshData.meshesFolder()
	local found = meshes and meshes:FindFirstChild(prefix .. "_" .. mapId)
	return if found and found:IsA("ModuleScript") then found else nil
end

local function houseData(mapId: string, coverId: number): HouseData?
	local found = module("Ruins", mapId)
	if not found then
		return nil
	end
	local data = (require(found) :: any)[coverId]
	return if data and data.bodies and not data.tower then data else nil
end

function HouseCollapse.damagePartCount(mapId: string): number
	local found = module("Ruins", mapId)
	if not found then
		return 0
	end
	local count = 0
	for _, house in require(found) :: { [number]: HouseData } do
		if house.bodies and not house.tower then
			count += #house.ruin
			for _, body in house.bodies do
				count += #body.chunks
			end
		end
	end
	return count
end

local function bodiesGroup(mapId: string): MeshData.Group?
	local found = module("Bodies", mapId)
	return if found then require(found) :: any else nil
end

-- Wait for the shared upload before staggering houses. Otherwise every body
-- waits on the same download and all the hidden parts replicate in one burst.
-- Local builds keep their existing per-house workers. A strike can still go
-- straight to standIn while the rest of the group is being prepared.
local preparing: { [MeshData.Group]: { thread } } = {}
HouseCollapse.hasPacked = HouseFootings.hasPacked

function HouseCollapse.prepareBodies(mapId: string)
	local upload = ModelAssets["Bodies_" .. mapId]
	local group = bodiesGroup(mapId)
	if not group then
		return
	end
	task.spawn(HouseFootings.prepare, mapId, group.hash)
	if not upload or group.hash ~= upload.hash or MeshData.ready(group) then
		return
	end
	local waiting = preparing[group]
	if waiting then
		-- A replay can replace the arena while the first download is in flight.
		table.insert(waiting, coroutine.running())
		coroutine.yield()
		return
	end
	waiting = {}
	preparing[group] = waiting
	local ok, reason = pcall(MeshData.prepare, group)
	preparing[group] = nil
	for _, thread in waiting do
		task.spawn(thread)
	end
	if not ok then
		warn(`HouseCollapse: preparing {mapId} bodies individually: {reason}`)
	end
end

local PACKED_ASSEMBLY_WAIT = 2
function HouseCollapse.waitForPacked(mapId: string, valid: () -> boolean): boolean
	local deadline = os.clock() + PACKED_ASSEMBLY_WAIT
	while HouseFootings.pending(mapId) and os.clock() < deadline and valid() do
		task.wait()
	end
	return HouseFootings.packedReady(mapId) and valid()
end

local function coverFrame(mapId: string, coverId: number): CFrame?
	local found = module("Cover", mapId)
	local group: MeshData.Group? = if found then require(found) :: any else nil
	local model = group and group.models[coverId]
	return if model then MeshData.restFrames(model)[1] else nil
end

-- Whether the house cover `coverId` on `mapId` comes apart (its bodies were exported).
function HouseCollapse.has(mapId: string, coverId: number): boolean
	return houseData(mapId, coverId) ~= nil
		and bodiesGroup(mapId) ~= nil
		and coverFrame(mapId, coverId) ~= nil
end

-- Body `body`'s parts, cloned from its meshes and placed as it stands.
local function cloneBody(group: MeshData.Group, chunks: { number }, frame: CFrame): { BasePart }
	local parts = table.create(#chunks)
	for _, id in chunks do
		local part, center = MeshData.part(group, id)
		if part then
			part.Anchored = true
			part.CanCollide = false
			part.CanQuery = false
			part.CanTouch = false
			part.CollisionGroup = "Cover"
			part.CFrame = frame * CFrame.new(center)
			table.insert(parts, part)
		end
	end
	return parts
end

-- Moves each of `falling` to the "Landing" group once its box is clear of the walls in
-- `ruin` that stand in the way (see LANDING_CHECK), for LANDING_WINDOW seconds.
local function landOnWalls(ruin: { BasePart }, falling: { BasePart })
	local walls = {}
	for _, part in ruin do
		if part.CanCollide and part.CollisionGroup == "Cover" then
			table.insert(walls, part)
		end
	end
	if #walls == 0 then
		return
	end
	local overlap = OverlapParams.new()
	overlap.FilterType = Enum.RaycastFilterType.Include
	overlap.FilterDescendantsInstances = walls
	overlap.RespectCanCollide = false
	overlap.CollisionGroup = "Landing"
	task.spawn(function()
		local waiting = table.clone(falling)
		local started = FallenPieces.now()
		while #waiting > 0 and FallenPieces.now() - started < LANDING_WINDOW do
			for index = #waiting, 1, -1 do
				local part = waiting[index]
				if not part.Parent or part.CollisionGroup ~= "Rubble" then
					table.remove(waiting, index)
				elseif #workspace:GetPartBoundsInBox(part.CFrame, part.Size, overlap) == 0 then
					part.CollisionGroup = "Landing"
					table.remove(waiting, index)
				end
			end
			task.wait(LANDING_CHECK)
		end
	end)
end

-- Whether the bodies a cottage's walls are made of: what a blow breaks out.
local function isWall(info: BodyInfo): boolean
	return info.stub == true or info.upright == true or info.glass == true
end

-- How far `point` lies from `part`'s box (studs).
local function gapTo(part: BasePart, point: Vector3): number
	local relative = part.CFrame:PointToObjectSpace(point)
	local half = part.Size / 2
	return Vector3.new(
		math.max(0, math.abs(relative.X) - half.X),
		math.max(0, math.abs(relative.Y) - half.Y),
		math.max(0, math.abs(relative.Z) - half.Z)
	).Magnitude
end

local function middleOf(parts: { BasePart }): Vector3
	local sum = Vector3.zero
	for _, part in parts do
		sum += part.Position
	end
	return sum / math.max(1, #parts)
end

local function extentOf(parts: { BasePart }): number
	local most = 0
	for _, part in parts do
		most = math.max(most, part.Size.Magnitude)
	end
	return most / M
end

-- Shatters body `body` out of the standing house in splinters and chips thrown from
-- `from`.
local function shatter(cover: any, state: Standing, body: number, from: Vector3)
	local parts = (state.pieces :: { [number]: { BasePart } })[body]
	state.gone[body] = true
	if not parts or #parts == 0 then
		return
	end
	local center = middleOf(parts)
	local size = extentOf(parts)
	removeSection(parts, state.bones and state.bones[body])
	local info = state.data.bodies[body]
	Effect:FireAllClients({
		kind = "shatter",
		position = center,
		from = from,
		size = size,
		cover = "House",
		color = cover.def.color,
		glass = info.glass,
		brick = info.brick,
	})
end

-- A fallen roof sheet's end: it breaks up in splinters of its own paint, scattered
-- every way from where it lies.
local function breakUpRoof(parts: { BasePart })
	local alive = {}
	for _, part in parts do
		if part.Parent then
			table.insert(alive, part)
		end
	end
	if #alive == 0 then
		return
	end
	local center = middleOf(alive)
	local angle = math.random() * 2 * math.pi
	Effect:FireAllClients({
		kind = "shatter",
		position = center,
		from = center - Vector3.new(math.cos(angle), 0, math.sin(angle)) * M,
		size = extentOf(alive),
		cover = "House",
		color = alive[1].Color,
		lay = true,
	})
end

-- A later burst breaks a panel at its core and throws the surrounding
-- pieces. Keep the original cleanup clock and the level's own debris cap.
function HouseCollapse.blast(point: Vector3, reach: number, strength: number)
	if reach <= 0 or strength <= 0 then
		return
	end
	local far, core = TimberMotion.radii(reach, GameData.structure.blastCore)
	for piece in HouseFall.landed do
		local root = piece.root
		if piece.clearing or not root.Parent then
			HouseFall.landed[piece] = nil
			continue
		end
		local gap = far
		for _, part in piece.parts do
			gap = math.min(gap, gapTo(part, point) / M)
		end
		if gap < core and piece.breakUp and not piece.kept then
			FallenPieces.clear(piece)
			HouseFall.landed[piece] = nil
		elseif gap < far then
			local out = (root.AssemblyCenterOfMass - point) * Vector3.new(1, 0, 1)
			local push = TimberMotion.throw(
				if out.Magnitude > 1e-5 then out.Unit else Vector3.zero,
				strength * (1 - gap / far),
				#piece.parts
			)
			FallenPieces.wake(piece, root.AssemblyLinearVelocity + push)
		end
	end
end

export type Options = {
	mapId: string,
	cover: any, -- Arena.CoverState
	-- Where the blow that brought it down landed.
	from: Vector3,
	-- The standing model, removed once the bodies stand in for it.
	model: Instance,
	debris: Instance,
	ruins: Instance,
	-- The level's keeper for fallen pieces, if it has one (Arena.Theme.retireDebris).
	retire: ((pieces: { BasePart }, lifetime: number) -> ())?,
	-- The level's debris budget in fallen bodies, if not the standard MAX_FRAGMENTS (the
	-- level supplies its own).
	budget: number?,
}

-- A section of roof or wall keeps its framing while falling. Its original
-- landing runs separate at the first hard impact, within the debris budget.
local function release(
	cover: any,
	state: Standing,
	falls: { [number]: boolean },
	debris: Instance,
	hit: Vector3,
	options: Options?
)
	local pieces = state.pieces :: { [number]: { BasePart } }
	local budget = if options and options.budget then options.budget else FallenPieces.MAX_FRAGMENTS
	local groups: { [number]: { number } } = {}
	local order = {}
	local loose = 0
	for body, info in state.data.bodies do
		if not falls[body] or state.gone[body] then
			continue
		end
		local parts = pieces[body]
		if not parts or #parts == 0 then
			continue
		end
		if info.glass or info.brick or info.stub then
			shatter(cover, state, body, hit)
			continue
		end
		state.gone[body] = true
		local key = if info.coarse > 0 then info.coarse else -body
		if not groups[key] then
			groups[key] = {}
			table.insert(order, key)
		end
		table.insert(groups[key], body)
		loose += 1
	end
	FallenPieces.makeRoom(#order, budget)
	local coarse = FallenPieces.live() + loose > budget
	local plinth = state.data.plinth
	local turned = state.frame * CFrame.Angles(0, plinth.turn, 0)
	local falling = {}
	for _, key in order do
		local runs, parts = {}, {}
		local first = math.huge
		local wall, slope, floor = true, false, false
		for _, body in groups[key] do
			local info = state.data.bodies[body]
			first = math.min(first, info.first)
			wall = wall and info.upright == true
			slope = slope or info.sheet == true
			floor = floor or info.floor == true
			table.insert(runs, pieces[body])
			local motion = state.motion and state.motion[body]
			for index, part in pieces[body] do
				local bone = motion and motion[info.chunks[index]]
				if bone then
					attachMotion(part, bone)
				end
				part.CustomPhysicalProperties = TIMBER
				if not info.roof then
					part.Color = DUSTED
				end
				table.insert(parts, part)
				table.insert(falling, part)
			end
		end
		local center = middleOf(parts)
		local relative = turned:PointToObjectSpace(center)
		local acrossX = if slope
			then plinth.w <= plinth.d
			else math.abs(relative.X) / plinth.w >= math.abs(relative.Z) / plinth.d
		local axis = if acrossX then Vector3.xAxis else Vector3.zAxis
		-- An entry's roof swings down off the house behind it, out to the street.
		local entry = cover.def.home ~= nil and axis == Vector3.zAxis
		local side = if relative:Dot(axis) < 0 and not entry then -1 else 1
		local out = turned:VectorToWorldSpace(axis * side)
		if wall then
			out = HouseFall.normal(parts[1], out)
		end
		local hinge = -out:Cross(Vector3.yAxis)
		local opening = (hit - center) * Vector3.new(1, 0, 1)
		local speed = if floor then 0 else SLUMP_SPEED
		local velocity = (out * speed - Vector3.yAxis * SLUMP_SPEED) * M
		local spin = Vector3.zero
		if slope then
			if opening.Magnitude > 0.01 then
				local toward = opening.Unit
				local near = math.clamp(1 + toward:Dot(out), 0, 1)
				velocity += out * (near * ROOF_SLIDE * M)
				spin = -toward:Cross(Vector3.yAxis) * ROOF_TIP
			end
		elseif wall then
			-- Tip around the foot instead of sliding the entire wall out
			-- like a card. The high edge leads, the foot stays near its sill.
			local height = 0
			for _, part in parts do
				height = math.max(height, part.Size.Y)
			end
			spin = hinge * SLUMP_TIP
			velocity += spin:Cross(Vector3.yAxis * (height / 2))
		elseif floor then
			-- The exposed end of a joist drops toward the opening.
			if opening.Magnitude > 0.01 then
				spin = -opening.Unit:Cross(Vector3.yAxis) * SLUMP_TIP
			end
		end
		local away = -opening
		if
			not slope
			and away.Magnitude > 0.01
			and away.Magnitude < (BLAST_REACH + extentOf(parts) / 2) * M
		then
			velocity += away.Unit * BLAST_THROW * M
		end
		local retire = if options then options.retire else nil
		FallenPieces.drop({
			parts = parts,
			folder = debris,
			velocity = velocity,
			spin = spin,
			life = LIFE + LIFE_SPREAD * (first * 7 % 13) / 12,
			deadline = DEADLINE,
			retire = retire,
			-- A standing cottage still owns its full cover collider. A roof
			-- peeling off early must clear it before it can meet cover again.
			group = if slope and options
				then "RoofSheet"
				elseif floor then "FloorStrip"
				else "Rubble",
			breakUp = if slope or floor then breakUpRoof else nil,
			watch = HouseFall.watch(
				if coarse then { parts } else runs,
				hinge,
				state.structure.landingSpeed,
				budget,
				turned.Position,
				if slope
					then function(at)
						roofLanding(cover, at)
					end
					else nil
			),
		})
	end
	return falling
end

-- The share of a house's bodies that stand once those in `falls` are down.
local function standingShare(state: Standing, falls: { [number]: boolean }): number
	local stands = 0
	for body in state.data.bodies do
		if not state.gone[body] and not falls[body] then
			stands += 1
		end
	end
	return stands / #state.data.bodies
end

-- A blow at `at` on a standing house that has lost `lost` of its hit points: the wall
-- body nearest it shatters, and more until the share broken keeps up with what it
-- lost; the glass in reach goes with them; then whatever no longer stands falls.
local function breakNear(
	cover: any,
	state: Standing,
	at: Vector3,
	lost: number,
	debris: Instance?
): boolean
	local pieces = state.pieces :: { [number]: { BasePart } }
	local walls, broken = 0, 0
	local sill, distance = nil, STRIKE_REACH * M
	local near: { { body: number, gap: number } } = {}
	for body, info in state.data.bodies do
		local parts = pieces[body]
		if not parts or not isWall(info) then
			continue
		end
		-- A direct hit can blow a hole in a sill. Never consume the
		-- entire bottom course as part of the wall damage quota.
		if info.stub then
			if not state.gone[body] then
				for _, part in parts do
					local gap = gapTo(part, at)
					if gap < distance then
						sill, distance = body, gap
					end
				end
			end
			continue
		end
		if not info.glass then
			walls += 1
			if state.gone[body] then
				broken += 1
			end
		end
		if state.gone[body] then
			continue
		end
		local gap = math.huge
		for _, part in parts do
			gap = math.min(gap, gapTo(part, at))
		end
		table.insert(near, { body = body, gap = gap })
	end
	table.sort(near, function(a, b)
		return a.gap < b.gap or (a.gap == b.gap and a.body < b.body)
	end)
	-- Each blow breaks the panel it strikes (a standard shell breaks a clapboard panel,
	-- house_structure.rs), and more as the house's hit points go: the damage spreads
	-- from the blow to the walls nearest it, whatever their height, so the hole climbs
	-- and widens until what it held gives way. Broken only within the shell's reach,
	-- blows at shell height took out the porch and the ground floor's front and left
	-- the house whole above it until it fell.
	local due = math.max(
		1,
		math.floor(walls * math.clamp(lost, 0, 1) ^ BREAK_GROWTH * LOST_WHEN_LEVELLED) - broken
	)
	-- A sill mesh can span several wall bays. Taking every mesh in
	-- blast range tears out the entire foundation on the opening hit.
	if sill and due > 1 then
		shatter(cover, state, sill, at)
		due -= 1
	end
	for _, candidate in near do
		local reached = candidate.gap < STRIKE_REACH * M
		if state.data.bodies[candidate.body].glass then
			if reached then
				shatter(cover, state, candidate.body, at)
			end
		elseif due > 0 then
			shatter(cover, state, candidate.body, at)
			due -= 1
		end
	end
	if not debris then
		return false
	end
	local falls = HouseFrame.falls(state.structure, state.data.bodies, state.gone)
	local anySheet = false
	for i, body in state.data.bodies do
		if body.sheet and not state.gone[i] and not falls[i] then
			anySheet = true
			break
		end
	end
	-- The roof is a levelling key in house_structure.rs. Let Arena
	-- own the final drop so its collision, score and navigation agree.
	-- An entry's roof is two halves here, where the original's four sheets fall one by
	-- one: levelled with its roof, it went in two shells, where the original's takes
	-- five or six. Its walls stand on until most are down.
	if not anySheet and not (cover.def.home and standingShare(state, falls) >= ENTRY_LEVELLED) then
		return true
	end
	release(cover, state, falls, debris, at, nil)
	return false
end

-- Let each client retire its original draw after the footing renderer fetch.
-- These are the existing, non-physical draw parts. The arena owns the brief
-- overlap so a first-hit collapse can still destroy its cover model at once.
-- Each client takes the original down itself, once it can draw the pieces
-- (HouseSkinHandoff). This only clears the server's copy, after the last of them has.
local BACKING_CLEANUP_SECONDS = 60
local function handoff(state: Standing, waitForRaw: boolean): Model?
	local model = state.model
	local covers = model.Parent
	local arena = covers and covers.Parent
	if not (state.bones or waitForRaw) or not arena then
		return nil
	end
	local original = Instance.new("Model")
	original.Name = "HouseSkinHandoff"
	original:SetAttribute("CoverId", model:GetAttribute("CoverId"))
	if not waitForRaw then
		original:SetAttribute("RawAssets", "")
	end
	original.WorldPivot = state.frame
	local links = Instance.new("Folder")
	links.Name = "Skins"
	links.Parent = original
	for _, part in (state.pieces :: { [number]: { BasePart } })[0] do
		if part:HasTag(Config.OpeningMeshTag) then
			local link = Instance.new("ObjectValue")
			link.Value = part
			link.Parent = links
		end
	end
	original:SetAttribute("SkinCount", #links:GetChildren())
	original.Parent = arena
	task.delay(BACKING_CLEANUP_SECONDS, function()
		original:Destroy()
	end)
	return original
end

-- Resolve the usual draw assets after this hit has removed its broken
-- pieces. A mesh can already have moved into Debris by then.
local function rawAssets(state: Standing): string
	local seen: { [string]: boolean } = {}
	for _, parts in state.pieces or {} do
		for _, part in parts do
			if
				part.Parent
				and part:IsA("MeshPart")
				and part.Transparency < 1
				and not part:GetAttribute("PackedHouseSkin")
			then
				local mesh, texture = part.MeshContent.Uri, part.TextureContent.Uri
				if mesh then
					seen[mesh] = true
				end
				if texture then
					seen[texture] = true
				end
			end
		end
	end
	local uris = {}
	for uri in seen do
		table.insert(uris, uri)
	end
	return table.concat(uris, " ")
end

local function releasePrepared(state: Standing): boolean
	local staged = state.staged
	if not staged then
		return false
	end
	state.staged = nil
	if not state.model.Parent then
		staged:Destroy()
		return false
	end
	staged.Parent = state.model
	return true
end

function HouseCollapse.releasePrepared(cover: any): boolean
	local state = standing[cover]
	return state ~= nil and releasePrepared(state)
end

function HouseCollapse.preparedMeshes(cover: any): Instance?
	local state = standing[cover]
	return (state and state.staged) or cover.model:FindFirstChild("Bodies")
end

local function showBodies(state: Standing)
	releasePrepared(state)
	for _, parts in state.pieces or {} do
		for _, part in parts do
			part.Transparency = part:GetAttribute("Shown") :: number? or 0
			local shownShadow = part:GetAttribute("ShownShadow")
			if shownShadow ~= nil then
				part.CastShadow = shownShadow == true
			end
		end
	end
end

-- Expose the damaged bodies when damage lands. Footing skins can require another
-- renderer fetch at that instant, and parked bodies may not have been fetched at all,
-- so let their clients retire the art.
local function reveal(state: Standing)
	if not state.hidden then
		return
	end
	state.hidden = false
	local waitForRaw = state.hybrid or (parking and not state.motion)
	local original = handoff(state, waitForRaw)
	if not original then
		showBodies(state)
	end
	local draws = 0
	for _, child in state.model:GetDescendants() do
		if
			child:IsA("MeshPart")
			and child.Transparency < 1
			and child:GetAttribute("Shown") == nil
		then
			if original then
				child.Parent = original
				draws += 1
			else
				child:Destroy()
			end
		end
	end
	if not original then
		return
	end
	-- Keep the original art in the world before submitting a promoted rig.
	original:SetAttribute("DrawCount", draws)
	original:AddTag(Config.PackedHouseHandoffTag)
	showBodies(state)
	if waitForRaw then
		task.defer(function()
			if original.Parent then
				original:SetAttribute("RawAssets", rawAssets(state))
			end
		end)
	end
end

local function stagePart(part: BasePart, folder: Folder)
	-- Invisible assets can still start loading without shadow cost.
	part:SetAttribute("Shown", part.Transparency)
	part:SetAttribute("ShownShadow", part.CastShadow)
	part.Transparency = 1
	part.CastShadow = false
	part.Parent = folder
end

-- Stands house `cover`'s bodies in its model (yields while they build), shown in place
-- of its drawn mesh, or `hidden` behind it until `reveal`.
local function standIn(mapId: string, cover: any, hidden: boolean?, deferDraw: boolean?): Standing?
	local model = cover.model
	local state = standing[cover]
	if state and state.model == model then
		if not state.pieces then
			table.insert(state.ready, coroutine.running())
			coroutine.yield()
			if
				not state.pieces
				or standing[cover] ~= state
				or cover.model ~= model
				or not model.Parent
			then
				return nil
			end
		end
		if not hidden then
			reveal(state)
		end
		return state
	end
	local data = houseData(mapId, cover.id)
	local group = bodiesGroup(mapId)
	local frame = coverFrame(mapId, cover.id)
	local graph = module("Frame", mapId .. "_" .. tostring(cover.id))
	if not data or not group or not frame or not graph then
		return nil
	end
	local current: Standing = {
		model = model,
		data = data,
		structure = require(graph) :: any,
		frame = frame,
		pieces = nil,
		bones = nil,
		motion = nil,
		hybrid = false,
		staged = nil,
		gone = {},
		waiting = {},
		building = true,
		hidden = true,
		ready = {},
	}
	standing[cover] = current
	local started = os.clock()
	local covers = model.Parent
	local arena = covers and covers.Parent
	local allowMoving = arena ~= nil and arena:GetAttribute("PackedMeshes") ~= nil
	local rig = if allowMoving then HouseFootings.clone(mapId, cover.id, frame, true) else nil
	local staging: Folder?
	if rig and rig.motion then
		local folder = Instance.new("Folder")
		folder.Name = "Bodies"
		for _, mesh in rig.parts do
			stagePart(mesh, folder)
		end
		if not deferDraw or not rig.hybrid then
			folder.Parent = model
		end
		staging = folder
	end
	local pieces: { [number]: { BasePart } } = {}
	if MeshData.ready(group) then
		pieces[0] = cloneBody(group, data.ruin, frame)
		for body, info in data.bodies do
			pieces[body] = cloneBody(group, info.chunks, frame)
		end
	else
		-- Every body at once: a body building from the place's bytes mostly waits on Roblox.
		local pending = #data.bodies + 1
		local me = coroutine.running()
		local function built()
			pending -= 1
			if pending == 0 then
				task.defer(me)
			end
		end
		task.spawn(function()
			pieces[0] = cloneBody(group, data.ruin, frame)
			built()
		end)
		for body, info in data.bodies do
			task.spawn(function()
				pieces[body] = cloneBody(group, info.chunks, frame)
				built()
			end)
		end
		coroutine.yield()
	end
	-- Never take the intact mesh away for an incomplete or obsolete replacement.
	local complete = #pieces[0] == #data.ruin
	for body, info in data.bodies do
		if #pieces[body] ~= #info.chunks then
			complete = false
			break
		end
	end
	if not complete or standing[cover] ~= current or cover.model ~= model or not model.Parent then
		if standing[cover] == current then
			standing[cover] = nil
		end
		if staging then
			staging:Destroy()
		elseif rig then
			for _, mesh in rig.parts do
				mesh:Destroy()
			end
		end
		for _, parts in pieces do
			for _, part in parts do
				part:Destroy()
			end
		end
		for _, thread in current.ready do
			task.spawn(thread)
		end
		return nil
	end
	-- Original hit bounds stay on the server until their body needs to move.
	rig = rig or HouseFootings.clone(mapId, cover.id, frame, false)
	if rig then
		current.bones = rig.bones
		current.motion = rig.motion
		current.hybrid = rig.hybrid
		for i = #data.ruin, 1, -1 do
			if rig.sources[data.ruin[i]] then
				table.remove(pieces[0], i):Destroy()
			end
		end
		for _, part in rig.parts do
			table.insert(pieces[0], part)
		end
	end
	local folder = staging or Instance.new("Folder")
	folder.Name = "Bodies"
	for body, parts in pieces do
		if body ~= 0 and rig and rig.bones[body] then
			continue
		end
		for _, part in parts do
			if part.Parent ~= folder then
				stagePart(part, folder)
			end
		end
	end
	if deferDraw and current.hybrid then
		current.staged = folder
	elseif hidden and parking and not staging then
		current.staged = folder
		folder:SetAttribute("At", frame.Position)
		folder.Parent = parked
	else
		folder.Parent = model
	end
	current.pieces = pieces
	current.building = false
	if not hidden then
		reveal(current)
	end
	if os.clock() - started > 0.05 then
		print(
			string.format(
				"HouseCollapse: %s house %d stood in its bodies in %.2f s",
				mapId,
				cover.id,
				os.clock() - started
			)
		)
	end
	for _, thread in current.ready do
		task.spawn(thread)
	end
	current.ready = {}
	return current
end

-- A blow at `at` (studs) on house `cover`, standing with `lost` of its hit points gone,
-- shows on it: its first stands its bodies in place of its drawn mesh, and each breaks
-- out the wall nearest it as the house's hit points go. `debris` takes what falls.
function HouseCollapse.strike(
	mapId: string,
	cover: any,
	at: Vector3,
	lost: number,
	debris: Instance?,
	level: () -> ()
): boolean
	if not cover.alive or cover.model:GetAttribute("Dressed") ~= true then
		return false
	end
	-- Blows land at shell height or on the ground; the walls are met at shell height.
	-- On rolling ground the house stands on its lot's pad.
	at = Vector3.new(at.X, math.max(at.Y, Config.Combat.shellHeight) + cover.def.y * M, at.Z)
	local state = standing[cover]
	if state and state.model == cover.model and state.pieces then
		reveal(state)
		return breakNear(cover, state, at, lost, debris)
	end
	if state and state.model == cover.model then
		if #state.waiting < MAX_WAITING then
			table.insert(state.waiting, { at = at, lost = lost, level = level })
		end
		return false
	end
	task.spawn(function()
		local made = standIn(mapId, cover)
		if made then
			table.insert(made.waiting, 1, { at = at, lost = lost, level = level })
			HouseCollapse.settle(cover, made, debris)
		end
	end)
	return false
end

-- Shows the blows that landed on house `cover` while its bodies were building.
function HouseCollapse.settle(cover: any, state: Standing, debris: Instance?)
	local blows = state.waiting
	state.waiting = {}
	if #blows == 0 or not cover.alive then
		return
	end
	reveal(state)
	for _, blow in blows do
		if breakNear(cover, state, blow.at, blow.lost, debris) then
			blow.level()
			break
		end
	end
end

-- Stands house `cover`'s bodies hidden in it, so that its first blow shows them at
-- once; yields while they build. `debris` takes what the blows landing meanwhile break.
function HouseCollapse.prepare(mapId: string, cover: any, debris: Instance?, deferDraw: boolean?)
	if not cover.alive or not cover.model.Parent or cover.model:GetAttribute("Dressed") ~= true then
		return
	end
	-- The first hit may have started this house ahead of the background pass.
	local state = standing[cover]
	if state and state.model == cover.model then
		return
	end
	if not HouseCollapse.has(mapId, cover.id) then
		return
	end
	local made = standIn(mapId, cover, true, deferDraw)
	if made then
		HouseCollapse.settle(cover, made, debris)
	end
end

-- A stub's invisible block in the ruin: tanks and shells meet it (Weapons stops a shell
-- on a part marked `Ruin`), and paths go round it.
local function stubBlock(state: Standing, info: BodyInfo, folder: Instance): BasePart?
	local box = info.box
	if not box then
		return nil
	end
	local block = Instance.new("Part")
	block.Name = "Stub"
	block.Anchored = true
	block.Transparency = 1
	block.CanTouch = false
	block.CollisionGroup = "Cover"
	block.Size = Vector3.new(box[4], box[5], box[6]) * M
	block.CFrame = state.frame
		* CFrame.Angles(0, state.data.plinth.turn, 0)
		* CFrame.new(box[1] * M, box[2] * M, box[3] * M)
	block:SetAttribute("Ruin", true)
	block.Parent = folder
	return block
end

function HouseCollapse.collapse(options: Options): boolean
	local cover = options.cover
	local state = standIn(options.mapId, cover)
	-- While it built, the round may have ended or the house been raised again.
	if not state or cover.alive or not options.model.Parent or not options.debris.Parent then
		return false
	end
	local data = state.data
	local pieces = state.pieces :: { [number]: { BasePart } }
	local turned = state.frame * CFrame.Angles(0, data.plinth.turn, 0)
	local falls: { [number]: boolean } = {}
	for body, info in data.bodies do
		if state.gone[body] then
			continue
		end
		if not info.stub then
			falls[body] = true
		else
			for _, part in pieces[body] or {} do
				if gapTo(part, options.from) < BLAST_REACH * M then
					falls[body] = true
					break
				end
			end
		end
	end
	local falling = release(cover, state, falls, options.debris, options.from, options)
	standing[cover] = nil
	-- Low sills still stop a tank until another hit tears them out.
	local ruin = {}
	for _, part in pieces[0] or {} do
		part.Parent = options.ruins
		table.insert(ruin, part)
	end
	for body, info in data.bodies do
		if state.gone[body] then
			continue
		end
		state.gone[body] = true
		local bones = state.bones and state.bones[body]
		if not bones then
			for _, part in pieces[body] or {} do
				part.Parent = options.ruins
				table.insert(ruin, part)
			end
		end
		local block = stubBlock(state, info, options.ruins)
		if block then
			local met = block
			if Relief.active then
				met = block:Clone()
				met.CollisionGroup = "Level"
				met.CFrame -= Vector3.new(0, cover.def.y * M, 0)
				met.Parent = options.ruins
				table.insert(ruin, met)
			end
			sills[met] = { cover = cover, parts = pieces[body], bones = bones, standing = block }
			table.insert(ruin, block)
		end
	end
	-- The pieces land on the plinth, not through it to the ground: a box only debris
	-- meets (tanks drive over the ruin's floor as over any broken cover).
	local plinth = Instance.new("Part")
	plinth.Name = "Plinth"
	plinth.Anchored = true
	plinth.CanQuery = false
	plinth.CanTouch = false
	plinth.Transparency = 1
	plinth.CollisionGroup = "Footing"
	plinth.Size = Vector3.new(data.plinth.w, data.plinth.h, data.plinth.d) * M
	plinth.CFrame = state.frame
		* CFrame.Angles(0, data.plinth.turn, 0)
		* CFrame.new(0, data.plinth.h * M / 2, 0)
	local passable = Instance.new("PathfindingModifier")
	passable.PassThrough = true
	passable.Parent = plinth
	plinth.Parent = options.ruins
	table.insert(ruin, plinth)

	landOnWalls(ruin, falling)
	-- The roof and the upper floor landing on it break up over the floor: the original's
	-- ruin lies strewn with boards and plaster inside the walls left, where the bodies
	-- alone left it swept, a few big panels in a heap.
	Effect:FireAllClients({
		kind = "litter",
		frame = turned * CFrame.new(0, data.plinth.h * M, 0),
		width = data.plinth.w * M,
		depth = data.plinth.d * M,
		color = cover.def.color,
		from = options.from,
		share = if cover.def.home then HouseCollapse.ENTRY_SHARE else nil,
	})
	-- Whatever is left of the model (its stand-in boxes, the emptied bodies folder).
	options.model:Destroy()
	return true
end

-- Arena.build has destroyed the old folder. Keep shared downloads for the
-- new arena; old standIn workers discard their clones and avoid resuming
-- waiters twice when they see their state is gone.
function HouseCollapse.reset()
	for _, state in standing do
		if state.staged then
			state.staged:Destroy()
		end
		for _, thread in state.ready do
			task.defer(thread)
		end
		table.clear(state.ready)
		table.clear(state.waiting)
	end
	table.clear(standing)
	table.clear(sills)
	table.clear(movingBones)
end

-- A watchtower's exported fall (TowerFall): its Ruins entry (bodies, ruin, plinth and
-- hit boxes), its map's Bodies group and its cover's frame; nil if it has none.
function HouseCollapse.tower(mapId: string, coverId: number): (any, MeshData.Group?, CFrame?)
	local found = module("Ruins", mapId)
	local data = if found then (require(found) :: any)[coverId] else nil
	if not (data and data.tower and data.bodies) then
		return nil, nil, nil
	end
	local group = bodiesGroup(mapId)
	local frame = coverFrame(mapId, coverId)
	if not (group and frame) then
		return nil, nil, nil
	end
	return data, group, frame
end

HouseCollapse.cloneBody = cloneBody

return HouseCollapse
