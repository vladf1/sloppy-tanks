--!strict
-- A cover tree hurt and felled as the original's is (crates/core's tree_structure.rs,
-- crates/render's view.rs tree views). Each hit shakes the crown and its leaves
-- (clients draw that: Effects' treeHit), and the boughs it has lost by its damage stage
-- drop off. Felled, its butt snaps at the stump in splinters, and the trunk and crown,
-- fastened together and bearing on the stump at the cut, tip under the weight of
-- the crown. Low boughs snap off as they hit the ground. The trunk lies with the other
-- fallen pieces and its splintered stump stays, met by tanks alone.
--
-- The tree's pieces are its exported model's (MapVisuals names each part by its piece):
-- `rooted-stump`, `exposed-wood` (hidden until felled), `trunk-and-crown` and
-- `shedding-branch-1` and `-2`. Each tree's proportions and direction of fall come
-- from Meshes/Ruins_<map> (the exporter's ruins.rs `tree_entry`).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local MeshData = require(Shared.MeshData)
local Net = require(Shared.Net)
local Relief = require(Shared.Relief)
local TreeMotion = require(Shared.TreeMotion)

local FallenPieces = require(script.Parent.FallenPieces)

local M = Config.M

local TreeFall = {}

export type Tree = {
	conifer: boolean,
	foliage: number,
	-- The crown's bottom, top and radius, and the stump's height and radius (m).
	bottom: number,
	top: number,
	radius: number,
	stump: number,
	stumpRadius: number,
	height: number,
	trunkRadius: number,
	tipX: number,
	tipZ: number,
}

-- tree_models.rs `tree_branch_stage`: a hurt tree has shed its first bough, one under
-- this share of its hit points its second too.
local SECOND_BOUGH_BELOW = 0.35
-- A shed bough (view.rs `shed_branch`): thrown out from the trunk at 1.2 to 2.2 m/s,
-- sinking at 0.5 m/s, tumbling at up to BOUGH_TUMBLE / 2 rad/s, lying BOUGH_LIFE s.
local BOUGH_SPEED = { 1.2, 2.2 }
local BOUGH_SINK = 0.5
local BOUGH_TUMBLE = 1.8
local BOUGH_LIFE = 9
local BOUGH_GRAVITY = 9.8
local BOUGH_DRAG = 1.6
local WOOD = PhysicalProperties.new(0.6, 0.8, 0.05, 1, 1)
-- tree_structure.rs TREE_DEBRIS: how long the felled tree lies (s).
local LIFE, LIFE_SPREAD, DEADLINE = 9.5, 2.0, 18.0
-- tree_structure.rs STUMP_HEIGHT: how tall the stump stands to tanks (m).
local STUMP_BLOCK = 1.6
-- It leaves the stump once leaned 70 degrees, once the ground stops it, or at
-- the latest after LET_GO_AFTER s.
local LET_GO_UPRIGHT = math.cos(math.rad(70))
local LET_GO_AFTER = 5
local STOPPED_TURNING = 0.15

local Effect = Net.remote("Effect")

local function treeData(mapId: string, coverId: number): Tree?
	local meshes = MeshData.meshesFolder()
	local found = meshes and meshes:FindFirstChild("Ruins_" .. mapId)
	if not (found and found:IsA("ModuleScript")) then
		return nil
	end
	local entry = (require(found) :: any)[coverId]
	return if entry then entry.tree else nil
end

local function named(model: Instance, name: string): { BasePart }
	local found = {}
	for _, child in model:GetChildren() do
		if child:IsA("BasePart") and child.Name == name then
			table.insert(found, child)
		end
	end
	return found
end

-- Whether cover `cover` falls as a tree here: dressed in the original's pieces, with
-- what its fall needs exported.
function TreeFall.has(mapId: string, cover: any): boolean
	return cover.model:GetAttribute("Dressed") == true
		and #named(cover.model, "rooted-stump") > 0
		and treeData(mapId, cover.id) ~= nil
end

-- Where the cover stands on the ground, at shell height over it.
local function standing(cover: any): Vector3
	return cover.position + Vector3.new(0, cover.def.y * M, 0)
end

local function away(from: Vector3, at: Vector3): Vector3
	local push = (at - from) * Vector3.new(1, 0, 1)
	return if push.Magnitude > 1e-3 then push.Unit else Vector3.new(1, 0, 0)
end

-- What clients draw of a hit or a fall: the crown's leaves and the cut.
local function event(kind: string, cover: any, tree: Tree, from: Vector3, pivot: Vector3)
	Effect:FireAllClients({
		kind = kind,
		model = cover.model,
		from = from,
		pivot = pivot,
		conifer = tree.conifer,
		color = Color3.fromHex(string.format("%06x", tree.foliage)),
		bottom = pivot.Y - tree.stump * M + tree.bottom * M,
		top = pivot.Y - tree.stump * M + tree.top * M,
		radius = tree.radius * M,
	})
end

local function random(span: { number }): number
	return span[1] + math.random() * (span[2] - span[1])
end

type Bough = { wood: BasePart, leaves: { BasePart } }

local function findBough(model: Instance, stage: number): Bough?
	local parts = named(model, "shedding-branch-" .. stage)
	-- MeshData.dress gives leaf cards a little transparency. Only the wood
	-- should carry the branch or collide, even when a spray fills a large box.
	for index, part in parts do
		if part.Transparency == 0 then
			table.remove(parts, index)
			return { wood = part, leaves = parts }
		end
	end
	return nil
end

-- A bough shed from a standing tree floats down (view.rs update_branches).
-- One broken off a falling tree is structure debris under the full pull.
local function float(piece: FallenPieces.Fallen)
	local root = piece.root
	if piece.force then
		local gravity = Vector3.yAxis * (workspace.Gravity - BOUGH_GRAVITY * M)
		piece.force.Force = (gravity - root.AssemblyLinearVelocity * BOUGH_DRAG) * root.AssemblyMass
	end
end

local function dropBough(
	branch: Bough,
	debris: Instance,
	retire: any,
	velocity: Vector3,
	spin: Vector3,
	remaining: number?
)
	branch.wood.Massless = false
	branch.wood.CustomPhysicalProperties = WOOD
	local piece = FallenPieces.drop({
		parts = { branch.wood },
		carried = branch.leaves,
		group = "Toppling",
		folder = debris,
		velocity = velocity,
		spin = spin,
		life = remaining or BOUGH_LIFE,
		deadline = if remaining then remaining + FallenPieces.CLEANUP_SECONDS else BOUGH_LIFE,
		retire = retire,
		watch = if remaining then nil else float,
	})
	if not remaining then
		float(piece)
	end
end

local function shed(cover: any, stage: number, debris: Instance, retire: any)
	local branch = findBough(cover.model, stage)
	if not branch then
		return
	end
	local outward = away(cover.position, branch.wood.Position)
	local velocity = (outward * random(BOUGH_SPEED) - Vector3.yAxis * BOUGH_SINK) * M
	local spin = Vector3.new(math.random() - 0.5, math.random() - 0.5, math.random() - 0.5)
		* BOUGH_TUMBLE
	FallenPieces.makeRoom(1)
	dropBough(branch, debris, retire, velocity, spin, nil)
end

-- Transfer the limb, including its cleanup, out of the log's assembly.
local function detach(piece: FallenPieces.Fallen, part: BasePart)
	local weld = part:FindFirstChildOfClass("WeldConstraint")
	if weld and weld.Part0 == piece.root then
		weld:Destroy()
	end
	local index = table.find(piece.parts, part)
	if index then
		table.remove(piece.parts, index)
	end
end

-- A shell's hit on a standing tree that did not fell it: the crown shakes, and the
-- boughs its damage stage has lost drop.
function TreeFall.hit(mapId: string, cover: any, from: Vector3, debris: Instance, retire: any)
	local tree = treeData(mapId, cover.id)
	if not tree then
		return
	end
	local ratio = cover.hp / cover.def.hp
	local stage = if ratio >= 1 then 0 elseif ratio > SECOND_BOUGH_BELOW then 1 else 2
	for bough = 1, stage do
		shed(cover, bough, debris, retire)
	end
	local _, pivot = TreeMotion.cut(standing(cover), tree.stump)
	event("treeHit", cover, tree, from, pivot)
end

-- The trunk and crown tip about the cut. The stump stays in `keep` with
-- its cut showing and a block only tanks meet.
-- Returns the stump's model for the arena's collision and ramming queries.
function TreeFall.fell(options: {
	way: Vector3?,
	mapId: string,
	cover: any,
	from: Vector3,
	debris: Instance,
	keep: Instance,
	retire: any,
	budget: number?,
}): Model?
	local cover = options.cover
	local tree = treeData(options.mapId, cover.id)
	if not tree then
		return nil
	end
	local model = cover.model
	local ground, pivot = TreeMotion.cut(standing(cover), tree.stump)
	local stump = Instance.new("Model")
	stump.Name = "Stump"
	for _, name in { "rooted-stump", "exposed-wood" } do
		for _, part in named(model, name) do
			part.Transparency = 0
			part.CanCollide = false
			part.CanQuery = false
			part.Parent = stump
		end
	end
	local block = Instance.new("Part")
	block.Name = "StumpBlock"
	block.Shape = Enum.PartType.Cylinder
	block.Size = Vector3.new(STUMP_BLOCK * M, 2 * tree.stumpRadius * M, 2 * tree.stumpRadius * M)
	block.CFrame = CFrame.new(pivot.X, ground + STUMP_BLOCK * M / 2, pivot.Z)
		* CFrame.Angles(0, 0, math.pi / 2)
	block.Anchored = true
	block.Transparency = 1
	block.CanQuery = false
	block.CanTouch = false
	block.CollisionGroup = "Stump"
	block.Parent = stump
	if Relief.active then
		local level = block:Clone()
		level.CollisionGroup = "Level"
		level.CFrame -= Vector3.new(0, cover.def.y * M, 0)
		level.Parent = stump
	end
	stump.Parent = options.keep

	-- What falls: the trunk and crown and the boughs it still has, carried by a log.
	local drawn = named(model, "trunk-and-crown")
	local boughs = {}
	for stage = 1, 2 do
		local branch = findBough(model, stage)
		if branch then
			table.insert(boughs, branch)
			table.insert(drawn, branch.wood)
			for _, part in branch.leaves do
				table.insert(drawn, part)
			end
		end
	end
	local height = (tree.height - tree.stump) * M
	local thickness = 2 * tree.trunkRadius * M
	local log = Instance.new("Part")
	log.Name = "Log"
	log.Shape = Enum.PartType.Cylinder
	log.Size = Vector3.new(height, thickness, thickness)
	log.CFrame = CFrame.new(pivot + Vector3.new(0, height / 2, 0))
		* CFrame.Angles(0, 0, math.pi / 2)
	log.Transparency = 1
	log.Material = Enum.Material.Wood
	-- The original's wood (tree_structure.rs WOOD: 0.6), little bounce.
	log.CustomPhysicalProperties = WOOD

	local way = if options.way then options.way.Unit else Vector3.new(tree.tipX, 0, tree.tipZ)
	local spin, velocity = TreeMotion.tip(way, pivot, log.Position)
	local previous = velocity
	local landed = false
	local life = LIFE + LIFE_SPREAD * math.random()
	local joint = Instance.new("HingeConstraint")
	FallenPieces.makeRoom(1, options.budget)
	FallenPieces.drop({
		parts = { log },
		carried = drawn,
		folder = options.debris,
		velocity = velocity,
		spin = spin,
		life = life,
		deadline = DEADLINE,
		retire = options.retire,
		watch = function(piece, age: number)
			local frame = log.CFrame
			if
				joint.Parent
				and (
					frame.RightVector.Y <= LET_GO_UPRIGHT
					or age >= LET_GO_AFTER
					or (age > 0.8 and log.AssemblyAngularVelocity.Magnitude < STOPPED_TURNING)
				)
			then
				local onStump, onLog = joint.Attachment0, joint.Attachment1
				joint:Destroy()
				if onStump then
					onStump:Destroy()
				end
				if onLog then
					onLog:Destroy()
				end
			end
			-- structure_physics.rs ground_snaps: even a gently grounding limb
			-- breaks, provided the fragment budget can hold it.
			for index = #boughs, 1, -1 do
				local branch = boughs[index]
				local wood = branch.wood
				if
					age < life
					and TreeMotion.touching(wood.CFrame, wood.Size, ground)
					and FallenPieces.live() < (options.budget or FallenPieces.MAX_FRAGMENTS)
				then
					local movement = log:GetVelocityAtPosition(wood.Position)
					local turn = log.AssemblyAngularVelocity
					detach(piece, wood)
					for _, part in branch.leaves do
						detach(piece, part)
					end
					table.remove(boughs, index)
					dropBough(branch, options.debris, options.retire, movement, turn, life - age)
				end
			end
			local now = log.AssemblyLinearVelocity
			if not landed and TreeMotion.landed(frame, log.Size, ground, now - previous) then
				landed = true
				local position, along, length =
					TreeMotion.crown(frame, height, ground, tree.stump, tree.bottom, tree.top)
				Effect:FireAllClients({
					kind = "treeLand",
					position = position,
					along = along,
					length = length,
					radius = tree.radius * M,
				})
			end
			previous = now
			if landed and #boughs == 0 and not joint.Parent then
				piece.watch = nil
			end
		end,
	})
	-- Bearing on the stump at the cut: a hinge across the fall.
	local frame = CFrame.fromMatrix(pivot, spin.Unit, Vector3.yAxis)
	local onStump = Instance.new("Attachment")
	onStump.Parent = block
	onStump.WorldCFrame = frame
	local onLog = Instance.new("Attachment")
	onLog.Parent = log
	onLog.WorldCFrame = frame
	joint.Attachment0 = onStump
	joint.Attachment1 = onLog
	joint.Parent = log
	log.AssemblyLinearVelocity = velocity
	log.AssemblyAngularVelocity = spin
	event("treeFell", cover, tree, options.from, pivot)
	-- Its pieces left it for the stump and the fall; the stand-ins go with it.
	model:Destroy()
	return stump
end

return TreeFall
