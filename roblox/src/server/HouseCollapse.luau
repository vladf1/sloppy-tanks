--!strict
-- A house comes apart as the original's cottages do (structure_physics.rs), body by
-- body: the exporter (tools/export-levels, `ruins.rs`) draws each body the original's
-- structure breaks a cottage into as the original draws a fallen body, torn timber at
-- every broken edge, into Meshes/Bodies_<map> (uploaded as a Roblox model like the
-- rest), and lists them in Meshes/Ruins_<map> with the bodies holding each one up.
--
-- Each house's bodies stand hidden in it from when it is dressed (`prepare`), so that
-- at its first damage its drawn mesh gives way to them in the same frame: built then,
-- they took half a second to reach the clients, and the house vanished meanwhile.
-- Until then they wait outside the Workspace, in ReplicatedStorage.HouseBodies: clients
-- receive them there but fetch no mesh for them, so a join neither downloads nor waits
-- on every house's bodies (33 MB of meshes on Pine Village, 66 MB in the Neighborhood);
-- each client preloads them once its loading view is gone (Loading.client.luau).
-- Each blow then breaks out the wall nearest it, in splinters and chips (the client's
-- `shatter`), and more as its hit points go, so that by the time it falls about as much
-- of its walls is gone as the original's cottage has lost when it counts as levelled;
-- whatever a hole leaves without enough support (the original's FALL_BELOW, body by
-- body) comes down on its own. When it falls, everything above the walls' bottom course
-- slumps out from the middle as the original's falls do, walls tipping out over their
-- foot, under the original's gravity; each piece lies its structure's life and clears
-- (FallenPieces). What stays is the ruin: the plinth, steps, yard and floor, and the
-- stubs of wall the shells left, which block tanks and shells as the original's do.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local MeshData = require(Shared.MeshData)
local Net = require(Shared.Net)
local FallenPieces = require(script.Parent.FallenPieces)

local M = Config.M
local Effect = Net.remote("Effect")

local HouseCollapse = {}

-- The original's numbers (metres, seconds, radians):
-- A part giving way slumps out from the structure's middle at this speed, and a wall
-- alone tips out over its foot at this rate (structure_physics.rs SLUMP_SPEED,
-- SLUMP_TIP).
local SLUMP_SPEED = 0.6
local SLUMP_TIP = 0.6
-- A levelled cottage's roof slopes slide off down their pitch this fast (m/s), so they
-- come to rest beside the walls left standing, as the web's do, not inside them, and
-- lean on them: at 3.2 they slid clear and lay flat on the ground like floors.
local ROOF_SLIDE = 1.6
-- A slope falling whole turns its ridge edge down at this rate (rad/s) as it slides,
-- so it comes to rest tilted low on the wreck as the web's does: turned outward over its
-- eave like a wall, it landed rafters up, and unturned, its foot caught the ground past
-- the wall while its ridge edge stayed on the wall top, and it stood up on edge. At 0.7,
-- once the falling roof met the walls left (LANDING_CHECK), its eave reached the ground
-- still pitched and it came to rest leaning on a wall stub at 50 degrees; at 1.2, with
-- no gable left to stop them, both slopes turned past flat and landed rafters up.
local ROOF_SETTLE = 0.9
-- A blast throws what it tears loose this fast from it (BLAST_THROW), over an HE
-- shell's reach (HE_BLAST_RADIUS).
local BLAST_THROW = 2.5
local BLAST_REACH = 1.4
-- A wall body of the struck face is thinner than this across it and broader along it
-- (m), and lies within FACE_DEPTH (m) of the face's outermost wall.
local FACE_THICKNESS = 0.5
local FACE_DEPTH = 0.4
-- A cottage's fallen piece lies LIFE plus up to LIFE_SPREAD by its lowest part, and is
-- gone by DEADLINE (house_structure.rs COTTAGE_DEBRIS).
local LIFE = 11
local LIFE_SPREAD = 6
local DEADLINE = 19.5
-- Mass per volume of timber and of the chimney's brick (house_structure.rs
-- TIMBER_DENSITY, BRICK_DENSITY), and how they grip.
local TIMBER = PhysicalProperties.new(0.35, 0.7, 0.05, 1, 1)
local BRICK = PhysicalProperties.new(0.8, 0.8, 0.02, 1, 1)
-- A fallen wall piece's tint over its painted colours: down in the dust, its fresh
-- cream siding read as new plywood, the brightest thing in the ruin, where the
-- original's rubble is weathered brown.
local DUSTED = Color3.fromRGB(196, 182, 162)
-- A blow breaks the wall body nearest it within an HE shell's burst (HE_BLAST_RADIUS,
-- m), and the glass there.
local STRIKE_REACH = 1.4
-- The share of its parts a cottage has lost when it counts as levelled (house_structure.rs
-- LEVELLED: under 45% stand): a house down to no hit points has lost this share of its
-- wall bodies to the blows before it falls. The share broken grows as the square of the
-- hit points lost (BREAK_GROWTH): the original's first blows only hole the wall they
-- strike, and the house goes in its last ones; in proportion, a cottage's first rocket
-- (a third of its hit points) broke seven of its forty wall bodies, and everything they
-- held went with them: the whole front, both storeys, at once.
local LOST_WHEN_LEVELLED = 0.55
local BREAK_GROWTH = 2
-- The roof holds until the house falls, whatever the blows take from under it: given
-- way body by body as the blows went, it vanished a strip at a time. When it falls,
-- each slope of the main roof comes down welded whole, as the web's does in a
-- full-rate video (a big sheet sliding off and lying tilted on the wreck), less the
-- ROOF_SHATTERED of its bodies that break up in the fall; the porch's awning falls body
-- by body. Body by body with nearly half of them shattering, the roof came down as
-- strips and lattice. (Judged from stills, a whole slope once read as a raft.)
local ROOF_SHATTERED = 0.15
-- Group keys for the two slopes, apart from bodies' (positive) and coarse groups'.
local SLOPE_KEY = -1e6
-- How often (s) the falling pieces are checked for clearing the walls left standing,
-- and for how long: each moves to the "Landing" group, which meets those walls, once
-- its box overlaps none of them. Falling as "Rubble", which meets no standing cover (it
-- starts out touching the walls it was cut from, which would fling it across the yard),
-- the roof went straight through the walls, where the web's slab comes to rest on them.
local LANDING_CHECK = 0.1
local LANDING_WINDOW = 4
-- FLOOR_SHATTERED of the upper floor (a flat body, neither wall nor roof, centred
-- higher than UPPER_FLOOR_ABOVE m over the ground) breaks up in the fall too: whole,
-- it landed as a deck that stuck out past the walls on both sides.
local FLOOR_SHATTERED = 0.5
local UPPER_FLOOR_ABOVE = 1.5
-- From ROOF_LOOSENS_FROM of its hit points lost, each blow knocks loose the roof panel
-- nearest it, up to ROOF_LOOSE_MAX of them: they slide off askew over the struck side,
-- so the roof gets worse under the shells, as the original's does, without vanishing.
-- In the last blows only: from 0.65, a rocket's second hit holed the roof, where the
-- web's stays whole until the hit that brings it down.
local ROOF_LOOSENS_FROM = 0.9
local ROOF_LOOSE_MAX = 2
-- Only the main roof loosens: a roof body centred lower than this (m) over the ground
-- is the porch's awning, which hid the loosening under the eaves.
local ROOF_LOOSE_ABOVE = 3.2
-- From ROOF_SAGS_FROM of its hit points lost, the roof's slopes sag in on their eaves
-- by ROOF_SAG (rad) over ROOF_SAG_TIME (s), opening the ridge: the original's roof
-- splits and its halves tilt apart in the last blows before the house goes, where
-- this one stood whole until it dropped all at once.
local ROOF_SAGS_FROM = 0.7
local ROOF_SAG = math.rad(22)
-- Each slope sags in ROOF_PANELS panels along the ridge, each turned between
-- ROOF_SAG_LEAST and ROOF_SAG_MOST times ROOF_SAG at random: sagging as one sheet, a
-- slope only tilted, where the original's halves break into panels at odd angles.
local ROOF_PANELS = 3
local ROOF_SAG_LEAST, ROOF_SAG_MOST = 0.55, 1.35
local ROOF_SAG_TIME = 0.45
-- A fallen roof piece lies ROOF_LIFE plus up to ROOF_LIFE_SPREAD (s), then breaks up:
-- in a full-rate video beside the web, the web's roof lay as a big slab beside its
-- ruin seven seconds after the fall and more; kept as long as the rubble, they lay
-- round it like an unfolded box, and gone within 5 s it looked swept.
local ROOF_LIFE = 8
-- A roof panel still inside the walls (within ROOF_INSIDE of the plinth's half-extents)
-- ROOF_LANDED s after the fall lies ROOF_INSIDE_LIES s more and breaks up there: whole,
-- clean-edged teal sheets lay flat over the ruin's floor for seconds, where the
-- original's roof breaks up on the floor and leaves only boards inside the walls; and
-- broken up as it landed, the roof was gone a moment after the fall, where the
-- original's panels lie tilted on the wreck a second or two.
local ROOF_INSIDE = 0.9
local ROOF_LANDED = 0.9
local ROOF_INSIDE_LIES = 2.2
local ROOF_LIFE_SPREAD = 3
-- A part whose support falls under this gives way (structure.rs FALL_BELOW).
local FALL_BELOW = 0.33
-- The falling roof and upper floor tear the walls' top courses: a wall body standing
-- higher than TOP_COURSE (m) above the ground comes down with them, all of every face's
-- but the one farthest from the blows, which keeps KEPT_TOPS of its own (at least one
-- falls), chosen at random, so it stands ragged: keeping 0.6, both storeys of the back
-- stood, a gutted shell where the web keeps about one. The web's levelled cottage keeps one
-- corner standing high, its chimney and a wall with a window, and low stubs elsewhere;
-- keeping three quarters of every face's tops, the port's ruin stood as a full-height
-- timber box. They topple outward over their feet, as the web's walls splay out.
local TOP_COURSE = 2.0
local KEPT_TOPS = 0.35
-- But never its gable (a wall body reaching more than GABLE_MARGIN m above the roof's
-- eaves): kept, both slopes came to rest leaning on it in an A, a roof standing lower.
local GABLE_MARGIN = 0.3
-- LOW_FALLS of the ground course of the faces beside the kept one goes too, so their
-- walls stand low and ragged: whole, they stood 3.5 m tall either side of the kept
-- face, the box the ruin still made with only the tops gone; and keeping 0.4, once the
-- falling roof met the walls left, each slope came to rest standing nearly on edge
-- against a side wall, where the web's lies tilted low on the wreck.
local LOW_FALLS = 0.9
-- A wall standing farther inside the outer walls than this share of the plinth's half
-- width is a partition, which the roof falling into the house takes down.
local PARTITION_INSIDE = 0.75
-- A partition falls tipping over at this rate (rad/s) about a random level axis: it
-- stands near the house's middle, so it slumped out hardly at all, dropped straight
-- down and stood on end in the rubble like a stuck bundle of boards.
local PARTITION_TIP = 2.5
-- Blows landing while a house's bodies are still being built, kept to show once they are.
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
	held: { number },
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
	frame: CFrame,
	pieces: { [number]: { BasePart } }?,
	gone: { [number]: boolean },
	waiting: { { at: Vector3, lost: number } },
	building: boolean,
	-- Standing hidden behind the drawn mesh, untouched yet (`prepare`).
	hidden: boolean,
	-- The folder of its bodies: in HOLDER while hidden, in the house once shown.
	folder: Folder?,
	-- Its roof's sag at the ridge, once it began: the tweens turning its parts, which
	-- the fall stops (a tween still running would hold a falling part in place).
	sagging: { Tween }?,
	-- Threads waiting for the bodies to stand.
	ready: { thread },
}

-- Where hidden houses' bodies wait (see the top): replicated, so a reveal only moves
-- them, but out of the Workspace, so no client fetches their meshes on joining.
local HOLDER = Instance.new("Folder")
HOLDER.Name = "HouseBodies"
HOLDER.Parent = ReplicatedStorage

local standing: { [any]: Standing } = setmetatable({}, { __mode = "k" }) :: any
local ruins: { [any]: { BasePart } } = setmetatable({}, { __mode = "k" }) :: any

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

local function bodiesGroup(mapId: string): MeshData.Group?
	local found = module("Bodies", mapId)
	return if found then require(found) :: any else nil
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
	task.spawn(function()
		local waiting = table.clone(falling)
		local started = os.clock()
		while #waiting > 0 and os.clock() - started < LANDING_WINDOW do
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

-- Whether a body is the chimney's stack standing on the ground: brick exported with
-- the roof, but held by the ground (body 0), not by the roof. The web's ruin keeps it
-- standing; falling with the roof, it left the port's ruin without its one tall mark.
local function standsOnGround(info: BodyInfo): boolean
	if not info.brick then
		return false
	end
	for k = 1, #info.held, 2 do
		if info.held[k] == 0 then
			return true
		end
	end
	return false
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

-- The support each standing body has (the original's share rule, body by body): the
-- ground passes all of it, each body holding another passes on its support times the
-- best share between their parts. Gone bodies pass nothing.
local function supports(state: Standing): { [number]: number }
	local bodies = state.data.bodies
	local support: { [number]: number } = { [0] = 1 }
	local changed = true
	local rounds = 0
	while changed and rounds <= #bodies do
		changed = false
		rounds += 1
		for b, info in bodies do
			if state.gone[b] then
				continue
			end
			local best = support[b] or 0
			local held = info.held
			for k = 1, #held, 2 do
				local by, share = held[k], held[k + 1]
				local from = support[by]
				if from and (by == 0 or not state.gone[by]) and from * share > best then
					best = from * share
				end
			end
			if best > (support[b] or 0) then
				support[b] = best
				changed = true
			end
		end
	end
	return support
end

-- Lets body `body` of a standing house fall on its own (a hole left it hanging),
-- slumping out from the house's middle, a wall tipping out over its foot.
local function dropBody(cover: any, state: Standing, body: number, debris: Instance, from: Vector3?)
	local parts = (state.pieces :: { [number]: { BasePart } })[body]
	state.gone[body] = true
	if not parts or #parts == 0 then
		return
	end
	local info = state.data.bodies[body]
	for _, part in parts do
		part.CustomPhysicalProperties = if info.brick then BRICK else TIMBER
		if not info.roof then
			part.Color = DUSTED
		end
	end
	FallenPieces.makeRoom(1)
	local middle = Vector3.new(cover.def.x * M, 0, cover.def.z * M)
	local center = middleOf(parts)
	local out = (center - middle) * Vector3.new(1, 0, 1)
	out = if out.Magnitude > 1e-3 then out.Unit else Vector3.zero
	local velocity = Vector3.new(out.X * SLUMP_SPEED, -SLUMP_SPEED, out.Z * SLUMP_SPEED) * M
	if from then
		local away = (center - from) * Vector3.new(1, 0, 1)
		if
			away.Magnitude < (BLAST_REACH * M + extentOf(parts) * M / 2)
			and away.Magnitude > 1e-3
		then
			velocity += away.Unit * BLAST_THROW * M
		end
	end
	local stagger = (info.first * 7 % 13) / 12
	FallenPieces.drop({
		parts = parts,
		folder = debris,
		velocity = velocity,
		spin = if info.upright then Vector3.new(out.Z, 0, -out.X) * SLUMP_TIP else Vector3.zero,
		life = LIFE + LIFE_SPREAD * stagger,
		deadline = DEADLINE,
		group = "Rubble",
	})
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
	for _, part in parts do
		part:Destroy()
	end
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

-- How far `part`'s box reaches from its centre along `direction` (a unit vector).
local function reachAlong(part: BasePart, direction: Vector3): number
	local frame, half = part.CFrame, part.Size / 2
	return math.abs(frame.RightVector:Dot(direction)) * half.X
		+ math.abs(frame.UpVector:Dot(direction)) * half.Y
		+ math.abs(frame.LookVector:Dot(direction)) * half.Z
end

-- Sags the standing house's main roof in on its eaves: each slope turns whole about
-- its eave, along the ridge, so the ridge drops and opens. Returns the tweens turning
-- its parts.
local function sagRoof(state: Standing): { Tween }
	local tweens = {}
	local pieces = state.pieces :: { [number]: { BasePart } }
	local data = state.data
	local turned = state.frame * CFrame.Angles(0, data.plinth.turn, 0)
	-- The ridge runs along the plinth's longer side; the slopes fall away across it.
	local acrossX = data.plinth.w <= data.plinth.d
	local across =
		turned:VectorToWorldSpace(if acrossX then Vector3.new(1, 0, 0) else Vector3.new(0, 0, 1))
	local along =
		turned:VectorToWorldSpace(if acrossX then Vector3.new(0, 0, 1) else Vector3.new(1, 0, 0))
	local ground = state.frame.Position.Y
	local middle = state.frame.Position
	-- Each slope's parts, and its eave: the outermost, lowest reach of them.
	local slopes = {
		[1] = { parts = {}, outer = -math.huge, low = math.huge },
		[-1] = { parts = {}, outer = -math.huge, low = math.huge },
	}
	for body, info in data.bodies do
		local parts = pieces[body]
		if not info.roof or state.gone[body] or not parts or #parts == 0 then
			continue
		end
		local center = middleOf(parts)
		if center.Y - ground < ROOF_LOOSE_ABOVE * M then
			continue
		end
		local side = if (center - middle):Dot(across) >= 0 then 1 else -1
		local slope = slopes[side]
		for _, part in parts do
			local reach = (part.Position - middle):Dot(across) * side + reachAlong(part, across)
			slope.outer = math.max(slope.outer, reach)
			slope.low = math.min(slope.low, part.Position.Y - reachAlong(part, Vector3.yAxis))
			table.insert(slope.parts, part)
		end
	end
	for side, slope in slopes do
		if #slope.parts == 0 then
			continue
		end
		local eave = middle + across * side * slope.outer
		local hinge = Vector3.new(eave.X, slope.low, eave.Z)
		-- Turned the way that lowers its inner (ridge) side.
		local inner = -across * side + Vector3.yAxis
		local sign = if (CFrame.fromAxisAngle(along, ROOF_SAG) * inner).Y > inner.Y then -1 else 1
		-- Its panels: the slope's run along the ridge in ROOF_PANELS equal lengths.
		local first, last = math.huge, -math.huge
		for _, part in slope.parts do
			local at = (part.Position - middle):Dot(along)
			first, last = math.min(first, at), math.max(last, at)
		end
		local turns = {}
		for panel = 1, ROOF_PANELS do
			local share = ROOF_SAG_LEAST + (ROOF_SAG_MOST - ROOF_SAG_LEAST) * math.random()
			turns[panel] = CFrame.fromAxisAngle(along, sign * ROOF_SAG * share)
		end
		local pivot = CFrame.new(hinge)
		for _, part in slope.parts do
			local at = ((part.Position - middle):Dot(along) - first) / math.max(last - first, 1e-3)
			local turn = turns[math.clamp(math.floor(at * ROOF_PANELS) + 1, 1, ROOF_PANELS)]
			local goal = pivot * turn * pivot:Inverse() * part.CFrame
			local tween = TweenService:Create(
				part,
				TweenInfo.new(ROOF_SAG_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
				{ CFrame = goal }
			)
			tween:Play()
			table.insert(tweens, tween)
		end
	end
	return tweens
end

-- What a hole leaves hanging comes down.
local function giveWay(cover: any, state: Standing, debris: Instance?, from: Vector3?)
	if not debris then
		return
	end
	local support = supports(state)
	for b, info in state.data.bodies do
		if not state.gone[b] and not info.roof and (support[b] or 0) < FALL_BELOW then
			-- Under the shells what hangs loose breaks up into planks, where whole panels
			-- dropped flat round the house, gables like paper triangles.
			if info.glass or not info.brick then
				shatter(cover, state, b, from or middleOf((state.pieces :: any)[b] or {}))
			else
				dropBody(cover, state, b, debris, from)
			end
		end
	end
end

-- A blow at `at` on a standing house that has lost `lost` of its hit points: the wall
-- body nearest it shatters, and more until the share broken keeps up with what it
-- lost; the glass in reach goes with them; then whatever no longer stands falls.
local function breakNear(cover: any, state: Standing, at: Vector3, lost: number, debris: Instance?)
	local pieces = state.pieces :: { [number]: { BasePart } }
	local walls, broken = 0, 0
	local near: { { body: number, gap: number } } = {}
	for body, info in state.data.bodies do
		local parts = pieces[body]
		-- The stubs are what the ruin keeps of its walls: broken by the shells, the
		-- struck front left nothing standing over a bare floor.
		if not parts or not isWall(info) or info.stub then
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
		return a.gap < b.gap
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
	if debris and lost >= ROOF_LOOSENS_FROM then
		local loose, nearest, nearestGap = 0, nil, math.huge
		for body, info in state.data.bodies do
			local parts = pieces[body]
			if not info.roof or not parts or #parts == 0 then
				continue
			elseif middleOf(parts).Y - state.frame.Position.Y < ROOF_LOOSE_ABOVE * M then
				continue
			elseif state.gone[body] then
				loose += 1
				continue
			end
			local gap = math.huge
			for _, part in parts do
				gap = math.min(gap, gapTo(part, at))
			end
			if gap < nearestGap then
				nearest, nearestGap = body, gap
			end
		end
		if nearest and loose < ROOF_LOOSE_MAX then
			dropBody(cover, state, nearest, debris, at)
		end
	end
	if lost >= ROOF_SAGS_FROM and not state.sagging then
		state.sagging = sagRoof(state)
	end
	giveWay(cover, state, debris, at)
end

-- Shows a house's hidden bodies and takes its drawn mesh away, in one frame.
local function reveal(state: Standing)
	if not state.hidden then
		return
	end
	state.hidden = false
	local folder = state.folder
	if folder and folder.Parent ~= state.model then
		folder.Parent = state.model
	end
	for _, parts in state.pieces or {} do
		for _, part in parts do
			part.Transparency = part:GetAttribute("Shown") :: number? or 0
			local shownShadow = part:GetAttribute("ShownShadow")
			if shownShadow ~= nil then
				part.CastShadow = shownShadow == true
			end
		end
	end
	for _, child in state.model:GetDescendants() do
		if
			child:IsA("MeshPart")
			and child.Transparency < 1
			and child:GetAttribute("Shown") == nil
		then
			child:Destroy()
		end
	end
end

-- Stands house `cover`'s bodies in its model (yields while they build), shown in place
-- of its drawn mesh, or `hidden` behind it until `reveal`.
local function standIn(mapId: string, cover: any, hidden: boolean?): Standing?
	local model = cover.model
	local state = standing[cover]
	if state and state.model == model then
		if not state.pieces then
			table.insert(state.ready, coroutine.running())
			coroutine.yield()
		end
		if not hidden then
			reveal(state)
		end
		return state
	end
	local data = houseData(mapId, cover.id)
	local group = bodiesGroup(mapId)
	local frame = coverFrame(mapId, cover.id)
	if not data or not group or not frame then
		return nil
	end
	local current: Standing = {
		model = model,
		data = data,
		frame = frame,
		pieces = nil,
		gone = {},
		waiting = {},
		building = true,
		hidden = true,
		ready = {},
	}
	standing[cover] = current
	local started = os.clock()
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
	if standing[cover] ~= current or not model.Parent then
		for _, parts in pieces do
			for _, part in parts do
				part:Destroy()
			end
		end
		return nil
	end
	local folder = Instance.new("Folder")
	folder.Name = "Bodies"
	for _, parts in pieces do
		for _, part in parts do
			-- Hidden until `reveal` restores what it shows, and casting no shadow.
			part:SetAttribute("Shown", part.Transparency)
			part:SetAttribute("ShownShadow", part.CastShadow)
			part.Transparency = 1
			part.CastShadow = false
			part.Parent = folder
		end
	end
	if hidden then
		-- Out in HOLDER, the bodies no longer go with the house: they go when it does.
		model.Destroying:Once(function()
			folder:Destroy()
		end)
		folder.Parent = HOLDER
	else
		folder.Parent = model
	end
	current.folder = folder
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
	debris: Instance?
)
	if not cover.alive or cover.model:GetAttribute("Dressed") ~= true then
		return
	end
	-- Blows land at shell height or on the ground; the walls are met at shell height.
	at = Vector3.new(at.X, math.max(at.Y, Config.Combat.shellHeight), at.Z)
	local state = standing[cover]
	if state and state.model == cover.model and state.pieces then
		reveal(state)
		breakNear(cover, state, at, lost, debris)
		return
	end
	if state and state.model == cover.model then
		if #state.waiting < MAX_WAITING then
			table.insert(state.waiting, { at = at, lost = lost })
		end
		return
	end
	task.spawn(function()
		local made = standIn(mapId, cover)
		if made then
			table.insert(made.waiting, 1, { at = at, lost = lost })
			HouseCollapse.settle(cover, made, debris)
		end
	end)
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
		breakNear(cover, state, blow.at, blow.lost, debris)
	end
end

-- Stands house `cover`'s bodies hidden in it, so that its first blow shows them at
-- once; yields while they build. `debris` takes what the blows landing meanwhile break.
function HouseCollapse.prepare(mapId: string, cover: any, debris: Instance?)
	if not cover.alive or cover.model:GetAttribute("Dressed") ~= true then
		return
	end
	if not HouseCollapse.has(mapId, cover.id) then
		return
	end
	local made = standIn(mapId, cover, true)
	if made then
		HouseCollapse.settle(cover, made, debris)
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
	-- Scrap Yard's is three times it).
	budget: number?,
}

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

-- The wall bodies on the face of house `state` that `from` lies off: those thinner
-- than FACE_THICKNESS across that face and broader than it along it, within FACE_DEPTH
-- of the face's outermost wall. Stubs and bodies already gone are left out.
local function struckFace(state: Standing, from: Vector3): { [number]: boolean }
	local data = state.data
	local pieces = state.pieces :: { [number]: { BasePart } }
	local turned = state.frame * CFrame.Angles(0, data.plinth.turn, 0)
	local at = turned:PointToObjectSpace(from) / M
	local acrossX = math.abs(at.X) / data.plinth.w >= math.abs(at.Z) / data.plinth.d
	local side = if acrossX then math.sign(at.X) else math.sign(at.Z)
	local outward: { [number]: number } = {}
	local outermost = -math.huge
	for body, info in data.bodies do
		local parts = pieces[body]
		if state.gone[body] or info.stub or not isWall(info) or not parts or #parts == 0 then
			continue
		end
		local low = Vector3.one * math.huge
		local high = -Vector3.one * math.huge
		for _, part in parts do
			local frame = turned:ToObjectSpace(part.CFrame)
			local half = part.Size / 2
			local r = frame - frame.Position
			local reach = Vector3.new(
				math.abs(r.XVector.X) * half.X
					+ math.abs(r.YVector.X) * half.Y
					+ math.abs(r.ZVector.X) * half.Z,
				0,
				math.abs(r.XVector.Z) * half.X
					+ math.abs(r.YVector.Z) * half.Y
					+ math.abs(r.ZVector.Z) * half.Z
			)
			low = low:Min(frame.Position - reach)
			high = high:Max(frame.Position + reach)
		end
		local size = (high - low) / M
		local thick, broad = if acrossX then size.X else size.Z, if acrossX then size.Z else size.X
		if thick < FACE_THICKNESS and broad > FACE_THICKNESS then
			local middle = (low + high) / 2 / M
			local out = (if acrossX then middle.X else middle.Z) * side
			outward[body] = out
			outermost = math.max(outermost, out)
		end
	end
	local face: { [number]: boolean } = {}
	for body, out in outward do
		if out > outermost - FACE_DEPTH then
			face[body] = true
		end
	end
	return face
end

-- Brings house `options.cover` down (yields until its bodies stand). Returns false,
-- changing nothing, if it has no bodies.
function HouseCollapse.collapse(options: Options): boolean
	local cover = options.cover
	local state = standIn(options.mapId, cover)
	-- While it built, the round may have ended or the house been raised again.
	if not state or cover.alive or not options.model.Parent or not options.debris.Parent then
		return false
	end
	local data = state.data
	local pieces = state.pieces :: { [number]: { BasePart } }
	for _, tween in state.sagging or {} do
		tween:Cancel()
	end
	-- What falls: the roof (the original levels a cottage once its roof is down,
	-- house_structure.rs LEVELLED), its glass, the walls the last blow tore out, and
	-- whatever that leaves without support. Walls still held up stand on, roofless.
	local falls: { [number]: boolean } = {}
	for body, info in data.bodies do
		local parts = pieces[body]
		if state.gone[body] or not parts or info.stub then
			continue
		end
		if (info.roof and not standsOnGround(info)) or info.glass then
			falls[body] = true
		elseif isWall(info) then
			local gap = math.huge
			for _, part in parts do
				gap = math.min(gap, gapTo(part, options.from))
			end
			if gap < BLAST_REACH * M then
				falls[body] = true
			end
		end
	end
	-- The face the blows came through comes down to its stubs, its gable with it, as
	-- the original's struck front does under the shells that level it.
	for body in struckFace(state, options.from) do
		falls[body] = true
	end
	local ground = state.frame.Position.Y
	local turned = state.frame * CFrame.Angles(0, data.plinth.turn, 0)
	local tops: { [string]: { number } } = {}
	local lows: { [string]: { number } } = {}
	local partitions: { [number]: boolean } = {}
	local floors: { [number]: boolean } = {}
	-- The eaves: the main roof's lowest edge. A wall reaching above them is a gable.
	local eaves = math.huge
	for body, info in data.bodies do
		local parts = if info.roof and not info.brick then pieces[body] else nil
		if parts and middleOf(parts).Y - ground > ROOF_LOOSE_ABOVE * M then
			for _, part in parts do
				eaves = math.min(eaves, part.Position.Y - part.Size.Y / 2)
			end
		end
	end
	local gables: { [number]: boolean } = {}
	for body, info in data.bodies do
		local parts = pieces[body]
		if falls[body] or state.gone[body] or not parts or not info.upright or info.stub then
			continue
		end
		local bottom, top = math.huge, -math.huge
		for _, part in parts do
			bottom = math.min(bottom, part.Position.Y - part.Size.Y / 2)
			top = math.max(top, part.Position.Y + part.Size.Y / 2)
		end
		if top > eaves + GABLE_MARGIN * M then
			gables[body] = true
		end
		local at = turned:PointToObjectSpace(middleOf(parts)) / M
		if
			math.abs(at.X) < data.plinth.w / 2 * PARTITION_INSIDE
			and math.abs(at.Z) < data.plinth.d / 2 * PARTITION_INSIDE
		then
			falls[body] = true
			partitions[body] = true
			continue
		end
		-- Its face: the side of the plinth it stands nearest.
		local acrossX = math.abs(at.X) / data.plinth.w >= math.abs(at.Z) / data.plinth.d
		local face = if acrossX
			then (if at.X > 0 then "+x" else "-x")
			else (if at.Z > 0 then "+z" else "-z")
		local courses = if bottom - ground > TOP_COURSE * M then tops else lows
		courses[face] = courses[face] or {}
		table.insert(courses[face], body)
	end
	-- The face farthest from the blows keeps some of its height.
	local from = turned:PointToObjectSpace(options.from) / M
	local kept = if math.abs(from.X) / data.plinth.w >= math.abs(from.Z) / data.plinth.d
		then (if from.X > 0 then "-x" else "+x")
		else (if from.Z > 0 then "-z" else "+z")
	for face, courses in tops do
		for k = #courses, 2, -1 do
			local j = math.random(k)
			courses[k], courses[j] = courses[j], courses[k]
		end
		local count = if face == kept
			then math.max(1, math.round(#courses * (1 - KEPT_TOPS)))
			else #courses
		for k = 1, count do
			falls[courses[k]] = true
		end
		for _, body in courses do
			if gables[body] then
				falls[body] = true
			end
		end
	end
	for face, courses in lows do
		if face ~= kept then
			for _, body in courses do
				if math.random() < LOW_FALLS then
					falls[body] = true
				end
			end
		end
	end
	for body in falls do
		state.gone[body] = true
	end
	local support = supports(state)
	for body in data.bodies do
		if not state.gone[body] and pieces[body] and (support[body] or 0) < FALL_BELOW then
			falls[body] = true
		end
	end
	-- The ruin stays where it stood: the plinth, yard and floor, the stubs of wall the
	-- shells left and the walls still standing, which tanks and shells meet.
	local ruin = {}
	for _, part in pieces[0] or {} do
		part.Parent = options.ruins
		table.insert(ruin, part)
	end
	for body, info in data.bodies do
		if falls[body] or state.gone[body] then
			continue
		end
		state.gone[body] = true
		for _, part in pieces[body] or {} do
			part.Parent = options.ruins
			if not info.stub then
				part.CanCollide = true
				part.CanQuery = true
				part:SetAttribute("Ruin", true)
			end
			table.insert(ruin, part)
		end
		local block = stubBlock(state, info, options.ruins)
		if block then
			table.insert(ruin, block)
		end
	end
	for body in falls do
		state.gone[body] = false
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
	ruins[cover] = ruin

	-- With too little room left, a house lands in its coarse bodies.
	local budget = options.budget or FallenPieces.MAX_FRAGMENTS
	local count = 0
	for body, info in data.bodies do
		if not info.glass and not state.gone[body] then
			count += 1
		end
	end
	local coarse = FallenPieces.live() + count > budget
	local groups: { [number]: { BasePart } } = {}
	local order: { number } = {}
	local firsts: { [number]: number } = {}
	local uprights: { [number]: boolean } = {}
	local roofs: { [number]: boolean } = {}
	for body, info in data.bodies do
		local parts = pieces[body]
		if state.gone[body] or not parts then
			continue
		end
		local upperFloor = not info.roof
			and not info.upright
			and not info.brick
			and not info.stub
			and middleOf(parts).Y - ground > UPPER_FLOOR_ABOVE * M
		if
			info.glass
			or info.brick
			or (info.roof and math.random() < ROOF_SHATTERED)
			or (upperFloor and math.random() < FLOOR_SHATTERED)
		then
			-- Glass does not come down whole: it shatters as it loses its seat; and part
			-- of the roof and the upper floor break up in the fall, and the chimney
			-- (whole, it lay on the fallen roof like a toy).
			shatter(cover, state, body, options.from)
			continue
		end
		state.gone[body] = true
		local key = if coarse then -info.coarse else body
		local center = middleOf(parts)
		if info.sheet and center.Y - ground > ROOF_LOOSE_ABOVE * M then
			-- A main-roof slope falls as one sheet: keyed by its side of the ridge. Only
			-- its sheets: welded in, the gables and the attic floor (roof bodies too)
			-- turned the slab over and stood up from it.
			local at = turned:PointToObjectSpace(center)
			local side = if data.plinth.w <= data.plinth.d then at.X else at.Z
			key = if side >= 0 then SLOPE_KEY else SLOPE_KEY - 1
		end
		local list = groups[key]
		if not list then
			list = {}
			groups[key] = list
			table.insert(order, key)
			firsts[key] = info.first
			uprights[key] = info.upright == true
			floors[key] = upperFloor
		end
		floors[key] = floors[key] and upperFloor
		roofs[key] = roofs[key] or info.roof == true
		firsts[key] = math.min(firsts[key], info.first)
		uprights[key] = uprights[key] and info.upright == true
		for _, part in parts do
			part.CustomPhysicalProperties = if info.brick then BRICK else TIMBER
			if not info.roof then
				part.Color = DUSTED
			end
			table.insert(list, part)
		end
	end
	FallenPieces.makeRoom(#order, budget)
	standing[cover] = nil

	local middle = Vector3.new(cover.def.x * M, 0, cover.def.z * M)
	local hit = options.from
	local shortened: { [FallenPieces.Fallen]: boolean } = {}
	local function landedInside(piece: FallenPieces.Fallen, age: number)
		if age < ROOF_LANDED or shortened[piece] then
			return
		end
		local at = turned:PointToObjectSpace(piece.root.Position) / M
		if
			math.abs(at.X) < data.plinth.w / 2 * ROOF_INSIDE
			and math.abs(at.Z) < data.plinth.d / 2 * ROOF_INSIDE
		then
			shortened[piece] = true
			piece.life = math.min(piece.life, age + ROOF_INSIDE_LIES + FallenPieces.CLEANUP_SECONDS)
		end
	end
	local slopes: { [number]: boolean } = { [SLOPE_KEY] = true, [SLOPE_KEY - 1] = true }
	local falling: { BasePart } = {}
	for _, key in order do
		local parts = groups[key]
		table.move(parts, 1, #parts, #falling + 1, falling)
		local center = middleOf(parts)
		-- Slump out from the house's middle (drop_fall), a wall alone tipping out over
		-- its foot, and what the blow tore loose thrown from it.
		local out = (center - middle) * Vector3.new(1, 0, 1)
		out = if out.Magnitude > 1e-3 then out.Unit else Vector3.zero
		local velocity = Vector3.new(out.X * SLUMP_SPEED, -SLUMP_SPEED, out.Z * SLUMP_SPEED) * M
		if floors[key] then
			-- The upper floor drops straight down between the walls: slumping out, it lay
			-- through the side walls and stuck out past them like shelves.
			velocity = Vector3.new(0, -SLUMP_SPEED, 0) * M
		end
		if roofs[key] then
			-- A roof slope slides off down its pitch, past the walls left standing: across
			-- the ridge (which runs along the plinth's longer side), toward the side it
			-- lies on. Pushed straight out from the middle, the slopes over the gutted
			-- front slid forward and lay flat over the floor.
			local local_ = turned:PointToObjectSpace(center)
			local across = if data.plinth.w <= data.plinth.d
				then turned:VectorToWorldSpace(Vector3.new(if local_.X >= 0 then 1 else -1, 0, 0))
				else turned:VectorToWorldSpace(
					Vector3.new(0, 0, if local_.Z >= 0 then 1 else -1)
				)
			out = (across * Vector3.new(1, 0, 1)).Unit
			velocity = Vector3.new(out.X * SLUMP_SPEED, -SLUMP_SPEED, out.Z * SLUMP_SPEED) * M
				+ out * ROOF_SLIDE * M
		end
		local away = (center - hit) * Vector3.new(1, 0, 1)
		-- The roof comes down on the house, not thrown off it by the last blow: thrown, its
		-- panels landed a house's width out in front, on the path.
		if
			not roofs[key]
			and away.Magnitude < (BLAST_REACH + extentOf(parts) / 2) * M
			and away.Magnitude > 1e-3
		then
			velocity += away.Unit * BLAST_THROW * M
		end
		-- Its life, staggered by its lowest part (structure_physics.rs `add_debris`).
		local stagger = (firsts[key] * 7 % 13) / 12
		local tip = math.random() * 2 * math.pi
		FallenPieces.drop({
			parts = parts,
			folder = options.debris,
			velocity = velocity,
			spin = if partitions[key]
				then Vector3.new(math.cos(tip), 0, math.sin(tip)) * PARTITION_TIP
				elseif roofs[key] then Vector3.new(-out.Z, 0, out.X) * ROOF_SETTLE
				elseif uprights[key] then Vector3.new(out.Z, 0, -out.X) * SLUMP_TIP
				else Vector3.zero,
			-- A whole slope lies as long as the rubble, as the web's slab does; the rest of
			-- the roof breaks up sooner.
			life = if slopes[key]
				then LIFE + LIFE_SPREAD * stagger
				elseif roofs[key] then ROOF_LIFE + ROOF_LIFE_SPREAD * stagger
				else LIFE + LIFE_SPREAD * stagger,
			deadline = DEADLINE,
			retire = options.retire,
			group = "Rubble",
			-- A roof slope or the upper floor breaks up as it goes, rather than vanishing to
			-- leave the boards on it hanging or bare dirt under them.
			breakUp = if roofs[key] or floors[key] then breakUpRoof else nil,
			-- A whole slope lies where it lands, inside the walls too, as the web's slab does.
			watch = if roofs[key] and not slopes[key] then landedInside else nil,
		})
	end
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
	})
	-- Whatever is left of the model (its stand-in boxes, the emptied bodies folder).
	options.model:Destroy()
	return true
end

-- Removes a house's ruin (its cover is raised again, the Scrap Yard's rebuilding).
function HouseCollapse.clear(cover: any)
	standing[cover] = nil
	local ruin = ruins[cover]
	if ruin then
		ruins[cover] = nil
		for _, part in ruin do
			part:Destroy()
		end
	end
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

-- Keeps `parts` as cover `cover`'s ruin, which `clear` removes when it is rebuilt.
function HouseCollapse.keepRuin(cover: any, parts: { BasePart })
	ruins[cover] = parts
end

return HouseCollapse
