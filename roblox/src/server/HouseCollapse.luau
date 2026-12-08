--!strict
-- A destroyed house comes apart as the original's cottages do (structure_physics.rs):
-- its own model splits into the bodies its structure falls as, which slump out from
-- the middle, walls tipping out over their foot and pieces near the hit thrown from
-- it, under the original's gravity; each piece lies its structure's life, comes to rest
-- for good once still, and sinks out of sight in its last second, the pile clearing
-- from the top. What stays is the ruin: the plinth, the floor's boards and the yard.
--
-- The exporter (tools/export-levels, `ruins.rs`) orders each house's mesh in
-- Meshes/Cover_<map> by body and lists the runs in Meshes/Ruins_<map>; the server
-- builds a house's bodies from those runs the first time it is damaged (MeshData
-- `splitChunk`), so they are ready when it falls. The port destroys a cover all at once,
-- so everything above the plinth comes down; the ruin blocks nothing (it neither
-- collides nor stops shells, as a dead cover does not), and the fallen pieces, in the
-- Debris collision group, never block a tank.
--
-- Before it falls a house shows the blows it took (`strike`): at its first damage its
-- drawn mesh gives way to its bodies standing in place (the same look), and as its hit
-- points go the wall bodies nearest each blow shatter out of it, glass with them, so
-- that by the time it falls about as much of its walls is gone as the original's
-- cottage has lost when it counts as levelled. Its roof stays on until then, as the
-- original's does over a holed wall.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local MeshData = require(Shared.MeshData)
local Net = require(Shared.Net)

local M = Config.M
local Effect = Net.remote("Effect")

local HouseCollapse = {}

-- The original's numbers (metres, seconds, radians):
-- A part giving way slumps out from the structure's middle at this speed, and a wall
-- alone tips out over its foot at this rate (structure_physics.rs SLUMP_SPEED,
-- SLUMP_TIP).
local SLUMP_SPEED = 0.6
local SLUMP_TIP = 0.6
-- A blast throws what it tears loose this fast from it (BLAST_THROW), over an HE
-- shell's reach (HE_BLAST_RADIUS).
local BLAST_THROW = 2.5
local BLAST_REACH = 1.4
-- The fastest a loose piece moves up and across and turns (MAX_RISE, MAX_ACROSS,
-- MAX_TURN): the solver pushing apart pieces that came loose touching would fling them
-- over the roofs.
local MAX_RISE = 4.5
local MAX_ACROSS = 6
local MAX_TURN = 6
-- The original's gravity (simulation_rules.rs GRAVITY); Roblox's is stronger.
local GRAVITY = 22
-- A piece that over REST_WINDOW moved less than REST_DRIFT and turned less than
-- REST_TURN, no sooner than REST_AFTER after it fell, has come to rest for good.
local REST_AFTER = 1
local REST_WINDOW = 0.3
local REST_DRIFT = 0.06
local REST_TURN = 0.06
-- A cottage's fallen piece lies LIFE plus up to LIFE_SPREAD by its lowest part, and is
-- gone by DEADLINE (house_structure.rs COTTAGE_DEBRIS); its last second sinks and fades
-- (debris_cleanup.rs DEBRIS_CLEANUP_SECONDS); it clears CLEAR_TOP_FIRST seconds earlier
-- for every metre its middle lies up the pile.
local LIFE = 11
local LIFE_SPREAD = 6
local DEADLINE = 19.5
local CLEANUP_SECONDS = 1
local CLEAR_TOP_FIRST = 1.2
-- The most fallen bodies at once (simulation_rules.rs MAX_FRAGMENTS). A house falling
-- with too little room lands in its coarse bodies, and the oldest pieces clear first.
local MAX_FRAGMENTS = 80
-- Mass per volume of timber and of the chimney's brick (house_structure.rs
-- TIMBER_DENSITY, BRICK_DENSITY), and how they grip.
local TIMBER = PhysicalProperties.new(0.35, 0.7, 0.05, 1, 1)
local BRICK = PhysicalProperties.new(0.8, 0.8, 0.02, 1, 1)
-- How far a clearing piece sinks as it fades (m).
local SINK = 0.4
-- A blow breaks the wall bodies within an HE shell's burst of it (HE_BLAST_RADIUS, m),
-- the nearest first, and shatters the glass there.
local STRIKE_REACH = 1.4
-- The share of its parts a cottage has lost when it counts as levelled (house_structure.rs
-- LEVELLED: under 45% stand): a house down to no hit points has lost this share of its
-- wall bodies to the blows before it falls.
local LOST_WHEN_LEVELLED = 0.55
-- Blows landing while a house's bodies are still being built, kept to show once they are.
local MAX_WAITING = 24

type BodyInfo = {
	first: number,
	coarse: number,
	upright: boolean?,
	brick: boolean?,
	glass: boolean?,
}
type HouseData = {
	bodies: { BodyInfo },
	runs: { { number } },
	plinth: { turn: number, w: number, d: number, h: number },
}
-- A house's bodies, built: each body's parts and their frames in the world.
type Templates = { [number]: { { part: MeshPart, cframe: CFrame } } }

type Fallen = {
	root: BasePart,
	parts: { BasePart },
	force: VectorForce?,
	fellAt: number,
	life: number,
	-- Handed to the level (the Scrap Yard keeps its debris while it has room).
	kept: boolean,
	rested: boolean,
	window: { at: number, position: Vector3, look: CFrame }?,
	clearing: boolean,
}

-- A house's bodies standing in place of its drawn mesh once it took damage (`strike`),
-- for the model they stand in: the parts of each body by index, the bodies its blows
-- broke out, and the blows that landed while they were being built.
type Standing = {
	model: Instance,
	pieces: { [number]: { BasePart } }?,
	broken: { [number]: boolean },
	waiting: { { at: Vector3, lost: number } },
	splitting: boolean,
}

local building: { [string]: { done: boolean, templates: Templates?, waiting: { thread } } } = {}
local fallen: { Fallen } = {}
local ruins: { [any]: { BasePart } } = setmetatable({}, { __mode = "k" }) :: any
local standing: { [any]: Standing } = setmetatable({}, { __mode = "k" }) :: any
local clock = 0

local function houseData(mapId: string, coverId: number): HouseData?
	local meshes = Shared:FindFirstChild("Meshes")
	local module = meshes and meshes:FindFirstChild("Ruins_" .. mapId)
	if not module then
		return nil
	end
	return (require(module :: ModuleScript) :: any)[coverId]
end

local function coverGroup(mapId: string): MeshData.Group?
	local meshes = Shared:FindFirstChild("Meshes")
	local module = meshes and meshes:FindFirstChild("Cover_" .. mapId)
	return if module then require(module :: ModuleScript) :: any else nil
end

-- Whether the house cover `coverId` on `mapId` comes apart (its meshes were exported
-- split).
function HouseCollapse.has(mapId: string, coverId: number): boolean
	local group = coverGroup(mapId)
	return houseData(mapId, coverId) ~= nil and group ~= nil and group.models[coverId] ~= nil
end

local function build(mapId: string, coverId: number): Templates?
	local data = houseData(mapId, coverId)
	local group = coverGroup(mapId)
	if not data or not group then
		return nil
	end
	local model: MeshData.Model = group.models[coverId]
	local frames = MeshData.restFrames(model)
	local templates: Templates = {}
	local root = model[1]
	for k, chunk in root.chunks do
		local runs = data.runs[k]
		if runs then
			for _, run in MeshData.splitChunk(group, chunk, runs) do
				local list = templates[run.body]
				if not list then
					list = {}
					templates[run.body] = list
				end
				table.insert(list, { part = run.part, cframe = frames[1] * CFrame.new(run.center) })
			end
		end
	end
	return templates
end

-- Builds house `coverId`'s bodies in the background, once (its first damage calls it).
function HouseCollapse.prepare(mapId: string, coverId: number)
	local key = mapId .. "#" .. coverId
	if building[key] or not HouseCollapse.has(mapId, coverId) then
		return
	end
	local entry = { done = false, templates = nil, waiting = {} }
	building[key] = entry
	task.spawn(function()
		local started = os.clock()
		local made, result = pcall(build, mapId, coverId)
		if made then
			entry.templates = result
		else
			warn(
				string.format(
					"HouseCollapse: %s house %d failed: %s",
					mapId,
					coverId,
					tostring(result)
				)
			)
		end
		entry.done = true
		print(
			string.format(
				"HouseCollapse: %s house %d ready in %.2f s",
				mapId,
				coverId,
				os.clock() - started
			)
		)
		for _, thread in entry.waiting do
			task.spawn(thread)
		end
		entry.waiting = {}
	end)
end

-- House `coverId`'s bodies (yields until they are built), as fresh clones.
local function templates(mapId: string, coverId: number): Templates?
	HouseCollapse.prepare(mapId, coverId)
	local entry = building[mapId .. "#" .. coverId]
	if not entry then
		return nil
	end
	if not entry.done then
		table.insert(entry.waiting, coroutine.running())
		coroutine.yield()
	end
	local built = entry.templates
	if not built then
		return nil
	end
	local out: Templates = {}
	for body, list in built do
		local copies = {}
		for _, item in list do
			table.insert(copies, { part = item.part:Clone(), cframe = item.cframe })
		end
		out[body] = copies
	end
	return out
end

-- The bodies house `cover`'s blows broke out of it before it fell.
local function brokenBodies(cover: any): { [number]: boolean }
	local state = standing[cover]
	return if state and state.model == cover.model then state.broken else {}
end

-- How far `point` lies from `part`'s box (studs).
local function gapTo(part: BasePart, point: Vector3): number
	local relative = part.CFrame:PointToObjectSpace(point)
	local half = part.Size / 2
	local outside = Vector3.new(
		math.max(0, math.abs(relative.X) - half.X),
		math.max(0, math.abs(relative.Y) - half.Y),
		math.max(0, math.abs(relative.Z) - half.Z)
	)
	return outside.Magnitude
end

-- Stands house `model`'s bodies where its drawn mesh was, in its place: the same look,
-- each body now its own parts.
local function split(state: Standing, made: Templates)
	local model = state.model
	for _, child in model:GetDescendants() do
		if child:IsA("MeshPart") and child.Transparency < 1 then
			child:Destroy()
		end
	end
	local folder = Instance.new("Folder")
	folder.Name = "Bodies"
	local pieces: { [number]: { BasePart } } = {}
	for body, items in made do
		local parts = {}
		for _, item in items do
			item.part.CFrame = item.cframe
			item.part.CollisionGroup = "Cover"
			item.part.Parent = folder
			table.insert(parts, item.part)
		end
		pieces[body] = parts
	end
	folder.Parent = model
	state.pieces = pieces
end

-- Shatters body `body` out of the standing house.
local function shatter(state: Standing, body: number, color: Color3)
	local parts = (state.pieces :: { [number]: { BasePart } })[body]
	state.broken[body] = true
	if not parts or #parts == 0 then
		return
	end
	local center = Vector3.zero
	for _, part in parts do
		center += part.Position
		part:Destroy()
	end
	Effect:FireAllClients({
		kind = "break",
		position = center / #parts,
		cover = "House",
		color = color,
	})
end

-- A blow at `at` on a standing house that has lost `lost` of its hit points: the wall
-- bodies nearest it shatter until the share broken keeps up with what it lost, and the
-- glass in reach goes with them.
local function breakNear(cover: any, state: Standing, data: HouseData, at: Vector3, lost: number)
	local pieces = state.pieces :: { [number]: { BasePart } }
	local walls, broken = 0, 0
	local near: { { body: number, gap: number } } = {}
	for body, info in data.bodies do
		local parts = pieces[body]
		if not parts or not (info.upright or info.glass) then
			continue
		end
		if not info.glass then
			walls += 1
			if state.broken[body] then
				broken += 1
			end
		end
		if state.broken[body] then
			continue
		end
		local gap = math.huge
		for _, part in parts do
			gap = math.min(gap, gapTo(part, at))
		end
		if gap < STRIKE_REACH * M then
			table.insert(near, { body = body, gap = gap })
		end
	end
	table.sort(near, function(a, b)
		return a.gap < b.gap
	end)
	local due = math.floor(walls * math.clamp(lost, 0, 1) * LOST_WHEN_LEVELLED) - broken
	local shattered = false
	for _, candidate in near do
		local glass = data.bodies[candidate.body].glass
		if glass then
			if shattered or due > 0 then
				shatter(state, candidate.body, cover.def.color)
			end
		elseif due > 0 then
			shatter(state, candidate.body, cover.def.color)
			due -= 1
			shattered = true
		end
	end
end

-- A blow at `at` (studs) on house `cover`, standing with `lost` of its hit points gone,
-- shows on it: its first stands its bodies in place of its drawn mesh (once they are
-- built; the blows before then show as they are), and each breaks out the wall nearest it
-- as the house's hit points go.
function HouseCollapse.strike(mapId: string, cover: any, at: Vector3, lost: number)
	local data = houseData(mapId, cover.id)
	local model = cover.model
	if not data or not cover.alive or model:GetAttribute("Dressed") ~= true then
		return
	end
	-- Blows land at shell height or on the ground; the walls are met at shell height.
	at = Vector3.new(at.X, math.max(at.Y, Config.Combat.shellHeight), at.Z)
	local state = standing[cover]
	if not state or state.model ~= model then
		state = { model = model, pieces = nil, broken = {}, waiting = {}, splitting = false }
		standing[cover] = state
	end
	local current = state :: Standing
	if current.pieces then
		breakNear(cover, current, data, at, lost)
		return
	end
	if #current.waiting < MAX_WAITING then
		table.insert(current.waiting, { at = at, lost = lost })
	end
	if current.splitting then
		return
	end
	current.splitting = true
	task.spawn(function()
		local made = templates(mapId, cover.id)
		if not made or standing[cover] ~= current or not cover.alive or not model.Parent then
			return
		end
		split(current, made)
		for _, blow in current.waiting do
			breakNear(cover, current, data, blow.at, blow.lost)
		end
		current.waiting = {}
	end)
end

local function live(): number
	local count = 0
	for _, piece in fallen do
		if not piece.clearing and piece.root.Parent then
			count += 1
		end
	end
	return count
end

-- Sinks and fades a fallen piece over its last second, then removes it.
local function clear(piece: Fallen)
	if piece.clearing then
		return
	end
	piece.clearing = true
	if piece.force then
		piece.force:Destroy()
		piece.force = nil
	end
	for _, part in piece.parts do
		if part.Parent then
			part.Anchored = true
			part.CanCollide = false
			TweenService:Create(
				part,
				TweenInfo.new(CLEANUP_SECONDS, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
				{ Transparency = 1, CFrame = part.CFrame - Vector3.new(0, SINK * M, 0) }
			):Play()
		end
	end
	task.delay(CLEANUP_SECONDS, function()
		for _, part in piece.parts do
			if part.Parent then
				part:Destroy()
			end
		end
	end)
end

-- Makes room for `count` more bodies under `budget`: the oldest clear first.
local function makeRoom(count: number, budget: number)
	local excess = live() + count - budget
	for _, piece in fallen do
		if excess <= 0 then
			break
		end
		if not piece.clearing and not piece.kept and piece.root.Parent then
			clear(piece)
			excess -= 1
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
	-- Scrap Yard's is three times it).
	budget: number?,
}

-- Brings house `options.cover` down (yields until its bodies are built). Returns false,
-- changing nothing, if it has no bodies.
function HouseCollapse.collapse(options: Options): boolean
	local cover = options.cover
	local made = templates(options.mapId, cover.id)
	local data = houseData(options.mapId, cover.id)
	-- While it built, the round may have ended or the house been raised again.
	if
		not made
		or not data
		or cover.alive
		or not options.model.Parent
		or not options.debris.Parent
	then
		return false
	end
	-- The ruin stays where it stood.
	local ruin = {}
	for _, item in made[0] or {} do
		item.part.CFrame = item.cframe
		item.part.Parent = options.ruins
		table.insert(ruin, item.part)
	end
	-- The pieces land on the plinth, not through it to the ground: a box only debris
	-- meets (tanks drive through the ruin as through any broken cover).
	local group = coverGroup(options.mapId) :: MeshData.Group
	local frame = MeshData.restFrames(group.models[cover.id])[1]
	local plinth = Instance.new("Part")
	plinth.Name = "Plinth"
	plinth.Anchored = true
	plinth.CanQuery = false
	plinth.CanTouch = false
	plinth.Transparency = 1
	plinth.CollisionGroup = "Debris"
	plinth.Size = Vector3.new(data.plinth.w, data.plinth.h, data.plinth.d) * M
	plinth.CFrame = frame
		* CFrame.Angles(0, data.plinth.turn, 0)
		* CFrame.new(0, data.plinth.h * M / 2, 0)
	local passable = Instance.new("PathfindingModifier")
	passable.PassThrough = true
	passable.Parent = plinth
	plinth.Parent = options.ruins
	table.insert(ruin, plinth)
	ruins[cover] = ruin

	-- With too little room left, a house lands in its coarse bodies. What its blows broke
	-- out before it fell is gone already.
	local broken = brokenBodies(cover)
	local budget = options.budget or MAX_FRAGMENTS
	local count = 0
	for body, info in data.bodies do
		if made[body] and not info.glass and not broken[body] then
			count += 1
		end
	end
	local coarse = live() + count > budget
	local groups: { [number]: { BasePart } } = {}
	local order: { number } = {}
	for body, info in data.bodies do
		local items = made[body]
		if not items then
			continue
		end
		if info.glass or broken[body] then
			-- Glass does not come down whole: it shatters as it loses its seat.
			for _, item in items do
				item.part:Destroy()
			end
			continue
		end
		local key = if coarse then -info.coarse else body
		local list = groups[key]
		if not list then
			list = {}
			groups[key] = list
			table.insert(order, key)
		end
		for _, item in items do
			local part = item.part
			part.CFrame = item.cframe
			part.CustomPhysicalProperties = if info.brick then BRICK else TIMBER
			table.insert(list, part)
		end
	end
	makeRoom(#order, budget)
	standing[cover] = nil
	options.model:Destroy()

	local middle = Vector3.new(cover.def.x * M, 0, cover.def.z * M)
	local hit = options.from
	local lift = (workspace.Gravity - GRAVITY * M)
	for _, key in order do
		local parts = groups[key]
		-- The largest part carries the body; the rest are welded to it.
		table.sort(parts, function(a, b)
			return a.Size.Magnitude > b.Size.Magnitude
		end)
		local root = parts[1]
		for i = 2, #parts do
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = root
			weld.Part1 = parts[i]
			weld.Parent = parts[i]
		end
		local first = math.huge
		local upright = true
		for body, info in data.bodies do
			if (if coarse then -info.coarse else body) == key then
				first = math.min(first, info.first)
				upright = upright and info.upright == true
			end
		end
		for _, part in parts do
			part.Anchored = false
			part.CanCollide = true
			part.CanQuery = false
			part.CollisionGroup = "Debris"
			part.Parent = options.debris
			if not options.retire then
				-- Tanks drive through debris, so bots may path through it too (a level
				-- that keeps debris marks it itself).
				local modifier = Instance.new("PathfindingModifier")
				modifier.PassThrough = true
				modifier.Parent = part
			end
		end
		root:SetNetworkOwner(nil)
		-- Under the original's gravity: Roblox's own pull, less the difference.
		local attachment = Instance.new("Attachment")
		attachment.Parent = root
		local force = Instance.new("VectorForce")
		force.Attachment0 = attachment
		force.RelativeTo = Enum.ActuatorRelativeTo.World
		force.ApplyAtCenterOfMass = true
		force.Force = Vector3.new(0, root.AssemblyMass * lift, 0)
		force.Parent = root
		-- Slump out from the house's middle (drop_fall), a wall alone tipping out over
		-- its foot, and what the blow tore loose thrown from it.
		local center = root.AssemblyCenterOfMass
		local out = (center - middle) * Vector3.new(1, 0, 1)
		out = if out.Magnitude > 1e-3 then out.Unit else Vector3.zero
		local velocity = Vector3.new(out.X * SLUMP_SPEED, -SLUMP_SPEED, out.Z * SLUMP_SPEED) * M
		local away = (center - hit) * Vector3.new(1, 0, 1)
		if away.Magnitude - root.Size.Magnitude / 2 < BLAST_REACH * M and away.Magnitude > 1e-3 then
			velocity += away.Unit * BLAST_THROW * M
		end
		root.AssemblyLinearVelocity = velocity
		root.AssemblyAngularVelocity = if upright
			then Vector3.new(out.Z, 0, -out.X) * SLUMP_TIP
			else Vector3.zero
		-- Its life, staggered by its lowest part (structure_physics.rs `add_debris`).
		local stagger = (first * 7 % 13) / 12
		local piece: Fallen = {
			root = root,
			parts = parts,
			force = force,
			fellAt = clock,
			life = LIFE + LIFE_SPREAD * stagger + CLEANUP_SECONDS,
			kept = options.retire ~= nil,
			rested = false,
			window = nil,
			clearing = false,
		}
		table.insert(fallen, piece)
		if options.retire then
			options.retire(parts, piece.life)
		end
	end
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

local function rest(piece: Fallen)
	piece.rested = true
	if piece.force then
		piece.force:Destroy()
		piece.force = nil
	end
	for _, part in piece.parts do
		if part.Parent then
			part.Anchored = true
		end
	end
end

local function step(dt: number)
	clock += dt
	local kept = 0
	for _, piece in fallen do
		local root = piece.root
		if not root.Parent or (piece.clearing and root.Transparency >= 1) then
			continue
		end
		kept += 1
		fallen[kept] = piece
		if piece.clearing then
			continue
		end
		local age = clock - piece.fellAt
		if not piece.rested then
			-- Falling is left to gravity; rising, sliding and turning are capped.
			local v = root.AssemblyLinearVelocity
			local across = Vector3.new(v.X, 0, v.Z)
			local most = MAX_ACROSS * M
			if across.Magnitude > most then
				across = across.Unit * most
			end
			local rise = math.min(v.Y, MAX_RISE * M)
			if across.X ~= v.X or across.Z ~= v.Z or rise ~= v.Y then
				root.AssemblyLinearVelocity = Vector3.new(across.X, rise, across.Z)
			end
			local spin = root.AssemblyAngularVelocity
			if spin.Magnitude > MAX_TURN then
				root.AssemblyAngularVelocity = spin.Unit * MAX_TURN
			end
			-- Still over a whole window: at rest for good.
			local window = piece.window
			if age >= REST_AFTER then
				if not window then
					piece.window = { at = clock, position = root.Position, look = root.CFrame }
				elseif clock - window.at >= REST_WINDOW then
					local drift = (root.Position - window.position).Magnitude
					local _, turned = (window.look:ToObjectSpace(root.CFrame)):ToAxisAngle()
					if drift < REST_DRIFT * M and math.abs(turned) < REST_TURN then
						rest(piece)
					else
						piece.window = { at = clock, position = root.Position, look = root.CFrame }
					end
				end
			end
		end
		-- The pile clears from the top: a piece lying higher goes sooner.
		if not piece.kept then
			local height = math.max(0, root.Position.Y / M)
			local lies =
				math.max(piece.life - height * CLEAR_TOP_FIRST, CLEANUP_SECONDS + CLEAR_TOP_FIRST)
			if age >= math.min(lies, DEADLINE) - CLEANUP_SECONDS then
				clear(piece)
			end
		end
	end
	for i = #fallen, kept + 1, -1 do
		fallen[i] = nil
	end
end

if RunService:IsServer() then
	RunService.Heartbeat:Connect(step)
end

return HouseCollapse
