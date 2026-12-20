--!strict
-- A timber wall broken member by member, as the original's is (crates/core's
-- timber_structure.rs on its structure engine, structure.rs and structure_physics.rs):
-- four beams stacked between two posts, each post planted on a stump.
--
-- Each member takes the damage that reaches it. A shell that breaks a beam (a standard
-- shell does, at 40 against its 34) knocks it out of its slots whole and flies on a metre
-- before it bursts; one that cannot (a post, at 60) bursts where it struck. A burst
-- hurts every member within its reach, less those another member shields, and knocks out
-- or tears loose what it breaks: a timber knocked out flies away from the blow end over
-- end, so the beams a burst behind the wall loosens come back out toward the shooter. A
-- post broken where the blow lands splinters; its stump stands on, and the beams it held
-- drop. The wall counts as destroyed (levelled) once its beams are all gone, or under a
-- third of it stands, and what is left keeps standing: its posts still stop tanks and
-- shells.
--
-- Fallen members lie as the other fallen pieces do (FallenPieces) and, as in the
-- original (data.rs `group::STRUCTURE_DEBRIS`), meet tanks: a tank shoves them aside
-- rather than driving through them.
--
-- The members' boxes come from the exporter (LevelData's `members`, timber_layout.rs
-- `timber_parts`), and each is drawn by its own piece of the wall's model in
-- Meshes/Cover_<map> (`m<index>`, a whole post `w<index>`, numbered from 0 as the
-- original's structure numbers them). Positions here are studs unless a name says
-- metres; the rules' distances are the original's metres.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local GameData = require(Shared.GameData)
local Layout = require(Shared.Layout)
local Net = require(Shared.Net)
local TimberMotion = require(Shared.TimberMotion)

local FallenPieces = require(script.Parent.FallenPieces)
local MapVisuals = require(script.Parent.MapVisuals)

local M = Config.M
local STRUCTURE = GameData.structure

local TimberWall = {}

-- timber_structure.rs BEAM and POST: the damage a member takes before it breaks. A beam
-- is knocked out whole by what would break it (Breaking::Dislodges); a post or a stump
-- splinters where a blow breaks it (Breaking::Splinters) and falls whole when it is torn
-- loose.
local BEAM_STRENGTH = 34
local POST_STRENGTH = 60
-- timber_structure.rs LEVELLED: a wall counts as destroyed under this share standing.
local LEVELLED = 0.34
-- timber_structure.rs WALL_DEBRIS: how long a fallen member lies (s), up to LIFE_SPREAD
-- more, and the latest it may.
local LIFE, LIFE_SPREAD, DEADLINE = 9.5, 2.0, 18
-- timber_structure.rs WALL_DUST: the dust a levelled wall raises (m).
local WALL_DUST = 2
-- structure_physics.rs SHIELDED: a member behind another standing one takes this share
-- of a burst.
local SHIELDED = 0.35
-- structure_physics.rs DISLODGED_DUST, DISLODGE_THROW, DISLODGE_LIFT, DISLODGE_SPIN,
-- DISLODGE_CLEAR: the splinters off a knocked-out timber's face (m); how it flies out
-- from the blow (m/s), up (m/s) and end over end (rad/s); and how long (s) it passes
-- through what stands round it.
local DISLODGED_DUST = 0.7
local DISLODGE_THROW = 6
local DISLODGE_LIFT = 1.2
local DISLODGE_SPIN = 2
local DISLODGE_CLEAR = 0.3
-- structure_physics.rs SLUMP_SPEED, SLUMP_TIP, BLAST_THROW: a member giving way slumps
-- out from the wall's middle (m/s), a post tips out over its foot (rad/s), and a blast
-- throws what it tears loose away from it (m/s).
local SLUMP_SPEED = 0.6
local SLUMP_TIP = 0.6
local SLIP_PER_COURSE = 1.7 -- m/s, transverse to the wall
local BLAST_THROW = 2.5
-- structure_physics.rs: how much further a blast reaches on fallen
-- members, the core where it breaks them, and the damage that throws
-- them as hard as a standard shell (more, up to LOOSE_THROW_MOST times).
local LOOSE_THROW_DAMAGE = 25
local LOOSE_THROW_MOST = 1.8
-- structure_physics.rs SHRINK: a falling member's box sits this far (m) inside its
-- faces, clear of the members it stood against.
local SHRINK = 0.03
-- A part this near (m) a blast counts as at it: no member can shield it.
local AT_BLAST = 0.05
-- timber_structure.rs TIMBER_DENSITY, as Roblox's density; friction and little bounce
-- as a watchtower's timber has (TowerFall).
local TIMBER = PhysicalProperties.new(0.35, 0.8, 0.05, 1, 1)
-- How often (s) a member passing through the wall checks it is clear of it, and the
-- longest it passes through.
local CLEAR_CHECK = 0.1
local CLEAR_LONGEST = 2
-- The post colour the original paints them (timber_layout.rs), for the stand-ins.
local POST_COLOR = Color3.fromRGB(0x80, 0x53, 0x36)

local UP = Vector3.new(0, 1, 0)

local Effect = Net.remote("Effect")

type Member = {
	-- 1-based, the structure's index plus one.
	index: number,
	kind: string,
	box: BasePart,
	strength: number,
	damage: number,
	standing: boolean,
	-- The other half of a post: its stump, or a stump's post.
	partner: number?,
}

export type Wall = {
	cover: any,
	model: Model,
	members: { Member },
	beams: { number },
	posts: { number },
	levelled: boolean,
}

-- What the arena hands a break: where fallen members go and how the level keeps them,
-- and what to do once the wall is levelled.
export type Context = {
	covers: { [number]: any },
	debris: Instance,
	retire: any,
	budget: number?,
	changed: ((cover: any) -> ())?,
	levelled: (cover: any) -> (),
}

local walls: { [Model]: Wall } = setmetatable({}, { __mode = "k" }) :: any
-- The members lying about, for blasts to throw.
type Lying =
	{ beam: boolean, piece: FallenPieces.Fallen, box: BasePart, motion: TimberMotion.Motion }
local lying: { Lying } = {}

-- Builds a wall's members (Arena's builder for Timber): one box per member, which tanks
-- and shells meet and which stands in for its drawn piece until the meshes are ready.
function TimberWall.build(def: Layout.Cover, model: Model, at: Vector3)
	for index, member in def.members or {} do
		local part = Instance.new("Part")
		part.Name = "Member"
		part.Anchored = true
		part.TopSurface = Enum.SurfaceType.Smooth
		part.BottomSurface = Enum.SurfaceType.Smooth
		part.Size = Vector3.new(member.w, member.h, member.d) * M
		part.CFrame = CFrame.new(at + Vector3.new(member.x, member.y, member.z) * M)
			* CFrame.Angles(0, member.yaw, 0)
		part.Color = if member.kind == "Beam" then def.color else POST_COLOR
		part.Material = if member.kind == "Beam"
			then Enum.Material.WoodPlanks
			else Enum.Material.Wood
		part:SetAttribute("Member", index)
		part.Parent = model
	end
end

-- The wall that cover `cover` stands as, made the first time it is asked for.
local function wallOf(cover: any): Wall?
	local def: Layout.Cover = cover.def
	local model: Model = cover.model
	if def.kind ~= "Timber" or not def.members or not model then
		return nil
	end
	local found = walls[model]
	if found then
		return found
	end
	local boxes: { [number]: BasePart } = {}
	for _, child in model:GetChildren() do
		local index = child:GetAttribute("Member")
		if child:IsA("BasePart") and type(index) == "number" then
			boxes[index] = child
		end
	end
	local wall: Wall = {
		cover = cover,
		model = model,
		members = {},
		beams = {},
		posts = {},
		levelled = false,
	}
	for index, data in def.members do
		local box = boxes[index]
		if not box then
			return nil
		end
		table.insert(wall.members, {
			index = index,
			kind = data.kind,
			box = box,
			strength = if data.kind == "Beam" then BEAM_STRENGTH else POST_STRENGTH,
			damage = 0,
			standing = true,
			partner = nil,
		})
		if data.kind == "Beam" then
			table.insert(wall.beams, index)
		elseif data.kind == "Post" then
			table.insert(wall.posts, index)
		end
	end
	-- timber_layout.rs `post_partner`: a post and its stump share their place.
	for _, member in wall.members do
		if member.kind ~= "Beam" then
			local data = def.members[member.index]
			for _, other in wall.members do
				local otherData = def.members[other.index]
				if
					other.kind ~= "Beam"
					and other.kind ~= member.kind
					and otherData.x == data.x
					and otherData.z == data.z
				then
					member.partner = other.index
				end
			end
		end
	end
	walls[model] = wall
	model.Destroying:Once(function()
		walls[model] = nil
	end)
	return wall
end

-- The standing member `instance` is, with its wall, if it is one.
function TimberWall.memberOf(cover: any, instance: Instance): (Wall?, number?)
	local index = instance:GetAttribute("Member")
	if type(index) ~= "number" then
		return nil, nil
	end
	local wall = wallOf(cover)
	if not wall or not wall.members[index] or not wall.members[index].standing then
		return nil, nil
	end
	return wall, index
end

-- The wall's drawn pieces named `name` (one per mesh chunk).
local function drawn(wall: Wall, name: string): { BasePart }
	local parts = {}
	for _, child in wall.model:GetChildren() do
		if child:IsA("BasePart") and child.Name == name then
			table.insert(parts, child)
		end
	end
	return parts
end

local function destroyAll(parts: { BasePart })
	for _, part in parts do
		part:Destroy()
	end
end

local function dressed(wall: Wall): boolean
	return wall.model:GetAttribute("Dressed") == true
end

-- How far (m) `point` (studs) lies from `box`.
local function gap(box: BasePart, point: Vector3): number
	local here = box.CFrame:PointToObjectSpace(point)
	local half = box.Size / 2
	local out = Vector3.new(
		math.max(0, math.abs(here.X) - half.X),
		math.max(0, math.abs(here.Y) - half.Y),
		math.max(0, math.abs(here.Z) - half.Z)
	)
	return out.Magnitude / M
end

-- The point of `box` nearest `point` (studs).
local function nearestOn(box: BasePart, point: Vector3): Vector3
	local here = box.CFrame:PointToObjectSpace(point)
	local half = box.Size / 2
	return box.CFrame:PointToWorldSpace(
		Vector3.new(
			math.clamp(here.X, -half.X, half.X),
			math.clamp(here.Y, -half.Y, half.Y),
			math.clamp(here.Z, -half.Z, half.Z)
		)
	)
end

local shieldParams = RaycastParams.new()
shieldParams.FilterType = Enum.RaycastFilterType.Include

-- Whether another standing part lies between a blast at `point` and `box`, `away` m off
-- (structure_physics.rs `shielded`).
local function shielded(box: BasePart, point: Vector3, away: number, cover: Instance): boolean
	local target = nearestOn(box, point)
	local offset = target - point
	if offset.Magnitude < 1e-3 then
		return false
	end
	shieldParams.FilterDescendantsInstances = { cover }
	local reach = math.max(0, away - AT_BLAST) * M
	local hit = workspace:Raycast(point, offset.Unit * reach, shieldParams)
	return hit ~= nil and hit.Instance ~= box and hit.Instance.CanCollide
end

-- Whether member `index` can no longer stand with the members still standing
-- (timber_structure.rs's supports): a post stands on its stump; a beam off the ground
-- sits in a slot of each post at its ends, so it drops when any of them goes.
local function unsupported(wall: Wall, index: number): boolean
	local member = wall.members[index]
	if member.kind == "Post" then
		local stump = member.partner
		return stump ~= nil and not wall.members[stump].standing
	elseif member.kind == "Beam" then
		if index == wall.beams[1] then
			-- The bottom beam lies on the ground.
			return false
		end
		for _, post in wall.posts do
			if not wall.members[post].standing then
				return true
			end
		end
	end
	return false
end

-- The share of the wall still standing (structure_physics.rs `standing_share`).
local function standingShare(wall: Wall): number
	local standing = 0
	for _, member in wall.members do
		if member.standing then
			standing += 1
		end
	end
	return standing / math.max(1, #wall.members)
end

local function levels(wall: Wall): boolean
	if #wall.beams > 0 then
		local gone = true
		for _, beam in wall.beams do
			if wall.members[beam].standing then
				gone = false
			end
		end
		if gone then
			return true
		end
	end
	return standingShare(wall) < LEVELLED
end

local function flat(v: Vector3): Vector3
	local f = Vector3.new(v.X, 0, v.Z)
	return if f.Magnitude > 1e-6 then f.Unit else Vector3.zero
end

-- Puts a falling member's box into "Timber", where it meets the wall, once it is clear
-- of the members still standing; until then it passes through them.
local overlap = OverlapParams.new()
overlap.FilterType = Enum.RaycastFilterType.Include
local function settleThrough(box: BasePart, cover: Instance, age: number)
	if cover.Parent and age < CLEAR_LONGEST then
		overlap.FilterDescendantsInstances = { cover }
		for _, part in workspace:GetPartsInPart(box, overlap) do
			if part.CanCollide and part ~= box then
				return
			end
		end
	end
	box.CollisionGroup = "Timber"
end

-- Draws member `index` (a post or stump) as it looks torn apart, at its standing place;
-- returns the parts, or nil until the wall and the torn timber's meshes are ready.
local function tear(wall: Wall, index: number): { BasePart }?
	local member = wall.members[index]
	local data = (wall.cover.def :: Layout.Cover).members
	local name = data and data[index].torn
	if not name or not dressed(wall) then
		return nil
	end
	return MapVisuals.placeTorn(name, member.box.CFrame, wall.model, "m" .. (index - 1)) :: any
end

-- A stump left standing shows its torn top, or its box stands in for it.
local function tearStump(wall: Wall, index: number)
	if not tear(wall, index) and dressed(wall) then
		wall.members[index].box.Transparency = 0
	end
end

-- A board leaning on a post can stay there. Test that only once the
-- long axis is near upright and the solver is about to let the piece rest.
local function propped(box: BasePart, model: Model): boolean
	if not model.Parent then
		return false
	end
	overlap.FilterDescendantsInstances = { model }
	local size = box.Size + Vector3.one * 2 * SHRINK * M
	for _, part in workspace:GetPartBoundsInBox(box.CFrame, size, overlap) do
		if part.CanCollide then
			return true
		end
	end
	return false
end

local function watch(model: Model, beam: boolean, motion: TimberMotion.Motion)
	local nextCheck = DISLODGE_CLEAR
	return function(piece: FallenPieces.Fallen, age: number)
		local dt = age - motion.previousAge
		motion.previousAge = age
		local box = piece.root
		if box.Anchored then
			return
		end
		-- Check clearance in play time, even if the wall falls just before pause.
		if box.CollisionGroup == "TimberThrough" then
			piece.window = nil
			if age >= nextCheck then
				settleThrough(box, model, age)
				nextCheck = age + CLEAR_CHECK
			end
		end
		local velocity = box.AssemblyLinearVelocity
		local spin = box.AssemblyAngularVelocity
		local axis = if beam then box.CFrame.RightVector else box.CFrame.UpVector
		local tip = if TimberMotion.tipping(motion, axis, velocity.Magnitude)
				and not propped(box, model)
			then axis
			else nil
		local move, turn = TimberMotion.step(motion, dt, velocity, spin, tip)
		if tip then
			piece.window = nil
		end
		if move ~= velocity then
			box.AssemblyLinearVelocity = move
		end
		if turn ~= spin then
			box.AssemblyAngularVelocity = turn
		end
	end
end

local function wake(entry: Lying, velocity: Vector3)
	local piece = entry.piece
	TimberMotion.wake(entry.motion, velocity, FallenPieces.now() - piece.fellAt)
	FallenPieces.wake(piece, velocity)
end

-- Member `index` comes down whole: knocked out from a blow at `from` (a beam), torn
-- loose by a blast there, or giving way with nothing to stand on.
local function fall(wall: Wall, index: number, from: Vector3?, loose: boolean, context: Context)
	local member = wall.members[index]
	local box = member.box
	local center = box.Position
	local middle = Vector3.new(wall.cover.def.x, 0, wall.cover.def.z) * M
	local carried = drawn(wall, "m" .. (index - 1))
	if member.kind == "Post" then
		-- The whole post standing on its stump goes; the post as it snapped falls, and
		-- the stump stands on with its torn top.
		local whole = drawn(wall, "w" .. (index - 1))
		local torn = tear(wall, index)
		if torn then
			destroyAll(whole)
			carried = torn
		else
			carried = whole
		end
		local stump = member.partner and wall.members[member.partner]
		if stump and stump.standing then
			tearStump(wall, stump.index)
		end
	end
	if #carried == 0 then
		box.Transparency = 0
	end
	-- Its collider sits inside its faces, clear of what it stood against.
	box.Size -= Vector3.one * 2 * SHRINK * M
	box.CustomPhysicalProperties = TIMBER
	local dislodged = loose and from ~= nil and member.kind == "Beam"
	local velocity: Vector3, spin: Vector3
	if dislodged then
		local away = flat(center - (from :: Vector3))
		velocity = away * DISLODGE_THROW + Vector3.new(0, DISLODGE_LIFT, 0)
		spin = UP:Cross(away) * DISLODGE_SPIN
	elseif member.kind == "Beam" then
		-- With perfectly flat faces, a released stack just settles back in its
		-- slots. Tip it sideways, the higher courses moving further out.
		local normal = box.CFrame.LookVector
		local course = table.find(wall.beams, index) :: number
		velocity = normal * (course - 1) * SLIP_PER_COURSE
		spin = UP:Cross(normal) * SLUMP_TIP
	else
		local out = flat(center - middle)
		velocity = out * SLUMP_SPEED - Vector3.new(0, SLUMP_SPEED, 0)
		if loose and from then
			velocity += flat(center - from) * BLAST_THROW
		end
		spin = if member.kind == "Post" then UP:Cross(out) * SLUMP_TIP else Vector3.zero
	end
	FallenPieces.makeRoom(1, context.budget)
	local motion = TimberMotion.start(velocity * M)
	local piece = FallenPieces.drop({
		watch = watch(wall.model, member.kind == "Beam", motion),
		parts = { box },
		carried = carried,
		folder = context.debris,
		velocity = velocity * M,
		spin = spin,
		life = LIFE + LIFE_SPREAD * math.random(),
		deadline = DEADLINE,
		retire = context.retire,
		group = if dislodged then "TimberThrough" else "Timber",
		pushable = true,
	})
	local entry = { beam = member.kind == "Beam", piece = piece, box = box, motion = motion }
	table.insert(lying, entry)
	box.Destroying:Once(function()
		local found = table.find(lying, entry)
		if found then
			table.remove(lying, found)
		end
	end)
end

local function splinters(box: BasePart, from: Vector3?)
	Effect:FireAllClients({
		kind = "shatter",
		position = box.Position,
		from = from,
		size = math.max(box.Size.X, box.Size.Y, box.Size.Z) / M,
		cover = "Timber",
		color = box.Color,
	})
end

-- A member broken where it stands: it splinters away from `from`, and what it was drawn
-- as goes (a stump left standing shows its torn top).
local function splinter(wall: Wall, index: number, from: Vector3?)
	local member = wall.members[index]
	local box = member.box
	splinters(box, from)
	destroyAll(drawn(wall, "m" .. (index - 1)))
	destroyAll(drawn(wall, "w" .. (index - 1)))
	local partner = member.partner and wall.members[member.partner]
	if partner and partner.standing then
		-- The post's other half, standing on, shows where it broke; a post whose
		-- stump went falls with its own torn foot (`fall`).
		if partner.kind == "Stump" then
			destroyAll(drawn(wall, "w" .. (partner.index - 1)))
			tearStump(wall, partner.index)
		end
	end
	box:Destroy()
end

-- Breaks `broken` out of the wall and tears `loose` free whole, from a blow or blast
-- at `from`, then brings down whatever can no longer stand (structure_physics.rs
-- `break_structure`). A beam never splinters: what would break it knocks it out.
local function breakMembers(
	wall: Wall,
	broken: { number },
	loose: { number },
	from: Vector3?,
	context: Context
)
	local splintered, freed = {}, {}
	for _, index in broken do
		if wall.members[index].standing then
			if wall.members[index].kind == "Beam" then
				freed[index] = true
			else
				splintered[index] = true
			end
		end
	end
	for _, index in loose do
		if wall.members[index].standing and not splintered[index] then
			freed[index] = true
		end
	end
	if next(splintered) == nil and next(freed) == nil then
		return
	end
	for index in splintered do
		wall.members[index].standing = false
	end
	for index in freed do
		wall.members[index].standing = false
	end
	-- Splinters and dust off a knocked-out timber's struck face.
	for _, index in broken do
		local member = wall.members[index]
		if freed[index] and member.kind == "Beam" then
			Effect:FireAllClients({
				kind = "shatter",
				position = member.box.Position,
				from = from,
				size = DISLODGED_DUST,
				cover = "Timber",
				color = member.box.Color,
			})
		end
	end
	for index in splintered do
		splinter(wall, index, from)
	end
	-- What stood on what went comes down, as long as more do.
	local falling: { [number]: boolean } = {}
	local changed = true
	while changed do
		changed = false
		for _, member in wall.members do
			if member.standing and unsupported(wall, member.index) then
				member.standing = false
				falling[member.index] = true
				changed = true
			end
		end
	end
	for index in freed do
		fall(wall, index, from, true, context)
	end
	for index in falling do
		fall(wall, index, from, false, context)
	end
	local cover = wall.cover
	cover.hp = cover.def.hp * standingShare(wall)
	if not wall.levelled and levels(wall) then
		wall.levelled = true
		Effect:FireAllClients({
			kind = "break",
			position = Vector3.new(cover.def.x * M, WALL_DUST / 2 * M, cover.def.z * M),
			cover = "Timber",
			color = cover.def.color,
		})
		context.levelled(cover)
	elseif context.changed then
		-- A gap may open before the wall falls, or a last post may go later.
		context.changed(cover)
	end
	-- The shared corner owns the post, but the two wall models own its beams.
	-- Only propagate the transition once, including when the stump gave way.
	local join = cover.def.join
	local post = wall.posts[1]
	if join and join.post and post and (falling[post] or freed[post] or splintered[post]) then
		for _, neighbor in context.covers do
			if Layout.cornerSupports(cover.def, neighbor.def) then
				local attached = wallOf(neighbor)
				if attached then
					-- Leave the ground course in place. A nil origin lets gravity
					-- release the rest without a second impact or damage credit.
					breakMembers(attached, {}, { table.unpack(attached.beams, 2) }, nil, context)
				end
			end
		end
	end
end

-- Member `index` struck by a round of `amount` at `point`, flying `along` (a flat unit
-- vector); `force` breaks it whatever its strength (a rocket, an armour-piercing round).
-- Returns whether it broke (structure_physics.rs `strike_structure`).
function TimberWall.strike(
	wall: Wall,
	index: number,
	amount: number,
	force: boolean,
	point: Vector3,
	along: Vector3,
	context: Context
): boolean
	local member = wall.members[index]
	if not member.standing then
		return false
	end
	member.damage += amount
	if not force and member.damage < member.strength then
		return false
	end
	breakMembers(wall, { index }, {}, point - along * M, context)
	return true
end

export type Blast = {
	shell: boolean?,
	-- Its pressure, how far (m) it reaches over standing members, `core` (m) when it
	-- spreads (whole out to there, then as the inverse square) rather than falling off
	-- evenly, the reach (m) inside which it splinters what it breaks, and how hard it
	-- throws the members lying about.
	pressure: number,
	reach: number,
	core: number?,
	shatter: number,
	throw: number,
}

-- How hard a blast of `damage` throws the members lying about (`loose_throw`).
function TimberWall.looseThrow(damage: number): number
	return math.min(damage / LOOSE_THROW_DAMAGE, LOOSE_THROW_MOST)
end

-- A burst of a shell (HE_BLAST_RADIUS, its damage, falling off evenly).
function TimberWall.shellBurst(damage: number): Blast
	return {
		shell = true,
		pressure = damage,
		reach = STRUCTURE.heBlastRadius,
		core = nil,
		shatter = STRUCTURE.blastCore,
		throw = TimberWall.looseThrow(damage),
	}
end

-- Returns true if the member splintered, clearing this path.
local function strikeLoose(entry: Lying, point: Vector3, direct: boolean, strength: number): boolean
	local push = TimberMotion.kick(entry.beam, direct, flat(entry.box.Position - point), strength)
	if push then
		wake(entry, entry.box.AssemblyLinearVelocity + push)
		return false
	end
	splinters(entry.box, point)
	destroyAll(entry.piece.parts)
	return true
end

-- The members lying about within the blast's wider reach thrown up and out from it
-- (structure_physics.rs `throw_structure_debris`).
local function throwLying(point: Vector3, reach: number, strength: number)
	if reach <= 0 or strength <= 0 then
		return
	end
	local far, core = TimberMotion.radii(reach, STRUCTURE.blastCore)
	-- Destroying a post can remove its entry during this pass.
	for i = #lying, 1, -1 do
		local entry = lying[i]
		local piece = entry.piece
		if piece.clearing or not entry.box.Parent then
			table.remove(lying, i)
		elseif piece.rested or entry.motion.landed ~= nil then
			local away = gap(entry.box, point)
			if away < far then
				local share = if away < core then 1 else 1 - away / far
				strikeLoose(entry, point, away < core, strength * share)
			end
		end
	end
end

-- projectiles.rs LOW_DEBRIS_REACH: a shell meets a fallen member lying under its path
-- when the member's top reaches within this far (m) below the shell's flight height, as
-- a slightly plunging shot would.
local LOW_DEBRIS_REACH = 0.7
local SHELL_RADIUS = STRUCTURE.shellHitRadius
local LOW_CAST_HEIGHT = LOW_DEBRIS_REACH + SHELL_RADIUS
local LOW_CAST_SIZE = Vector3.new(2 * SHELL_RADIUS, LOW_CAST_HEIGHT, 2 * SHELL_RADIUS) * M
local LOW_CAST_DROP = Vector3.new(0, (LOW_CAST_HEIGHT / 2 - SHELL_RADIUS) * M, 0)
-- projectiles.rs PIERCING_THROW: how hard an armour-piercing round throws a lying member
-- it strikes, as a share of a burst's.
local PIERCING_THROW = 0.4

local lyingParams = RaycastParams.new()
lyingParams.FilterType = Enum.RaycastFilterType.Include

-- The lying entry `instance` is the box of, if any.
local function lyingEntry(instance: Instance)
	for _, entry in lying do
		if entry.box == instance and not entry.piece.clearing then
			return entry
		end
	end
	return nil
end

-- One contact search sees the same debris for every shell. A resolved hit can
-- release or splinter members, so the next search needs a fresh filter.
local lyingBoxes: { Instance } = {}
function TimberWall.lyingFilter(): RaycastParams?
	if #lying == 0 then
		return nil
	end
	for _, entry in lying do
		if entry.box.Parent and not entry.piece.clearing then
			table.insert(lyingBoxes, entry.box)
		end
	end
	if #lyingBoxes == 0 then
		return nil
	end
	lyingParams.FilterDescendantsInstances = lyingBoxes
	table.clear(lyingBoxes)
	return lyingParams
end

-- The first member lying under a shell's path from `from` over `travel` (studs) within
-- the shell's low reach (projectiles.rs: its ball, and a capsule from it down to
-- LOW_DEBRIS_REACH under it), or nil when none lies there.
function TimberWall.lyingInPath(
	from: Vector3,
	travel: Vector3,
	filter: RaycastParams
): RaycastResult?
	if travel.Magnitude < 1e-6 then
		return nil
	end
	local middle = from - LOW_CAST_DROP
	local facing = CFrame.lookAt(middle, middle + Vector3.new(travel.X, 0, travel.Z))
	return workspace:Blockcast(facing, LOW_CAST_SIZE, travel, filter)
end

-- projectiles.rs Contact::Debris sends a timber impact even if the
-- member survives whole. Only the actual contact throws face splinters.
function TimberWall.impact(instance: Instance, point: Vector3)
	local entry = lyingEntry(instance)
	if entry then
		Effect:FireAllClients({
			kind = "shatter",
			cover = "Timber",
			position = point,
			color = entry.box.Color,
			face = true,
			size = DISLODGED_DUST,
		})
	end
end

-- A piercing round flies on through a shattered post, but a fallen
-- beam stops it and takes a shove (projectiles.rs Contact::Debris).
function TimberWall.pierceLying(instance: Instance, damage: number, point: Vector3): boolean
	local entry = lyingEntry(instance)
	if not entry then
		return false
	end
	return strikeLoose(entry, point, true, TimberWall.looseThrow(damage) * PIERCING_THROW)
end

-- A blast at `point` (studs) on the timber walls among `covers` and the members lying
-- about (structure_physics.rs `structure_blast_with`).
function TimberWall.blast(covers: { any }, point: Vector3, blast: Blast, context: Context)
	-- projectiles.rs burst_at: the burst is visible at the end of the
	-- fuse, or on the fallen timber. Other blasts already have a visual.
	if blast.shell then
		Effect:FireAllClients({
			kind = "explosion",
			position = point,
			radius = blast.reach * M,
			cover = "Timber",
		})
	end
	throwLying(point, blast.reach, blast.throw)
	for _, cover in covers do
		local def = cover.def
		if def.kind ~= "Timber" then
			continue
		end
		local flatGap = Vector2.new(
			math.max(0, math.abs(point.X / M - def.x) - def.w / 2),
			math.max(0, math.abs(point.Z / M - def.z) - def.d / 2)
		).Magnitude
		if flatGap >= blast.reach then
			continue
		end
		local wall = wallOf(cover)
		if not wall then
			continue
		end
		local hits = {}
		for _, member in wall.members do
			if not member.standing then
				continue
			end
			local away = gap(member.box, point)
			if away >= blast.reach then
				continue
			end
			local core = blast.core
			local share = if core then (core / math.max(away, core)) ^ 2 else 1 - away / blast.reach
			if away > AT_BLAST and shielded(member.box, point, away, wall.model) then
				share *= SHIELDED
			end
			table.insert(hits, { member = member, amount = blast.pressure * share, away = away })
		end
		local broken, loose = {}, {}
		for _, hit in hits do
			hit.member.damage += hit.amount
			if hit.member.damage >= hit.member.strength then
				table.insert(if hit.away < blast.shatter then broken else loose, hit.member.index)
			end
		end
		if #broken > 0 or #loose > 0 then
			breakMembers(wall, broken, loose, point, context)
		end
	end
end

-- The standing member of cover `cover` nearest `point` (studs), for a blow that names
-- no member (Studio's strike).
function TimberWall.nearest(cover: any, point: Vector3): (Wall?, number?)
	local wall = wallOf(cover)
	if not wall then
		return nil, nil
	end
	local best, bestGap = nil, math.huge
	for _, member in wall.members do
		if member.standing then
			local away = gap(member.box, point)
			if away < bestGap then
				best, bestGap = member.index, away
			end
		end
	end
	return wall, best
end

return TimberWall
