--!strict
-- A cover tree hurt and felled as the original's is (crates/core's tree_structure.rs,
-- crates/render's view.rs tree views). Each hit shakes the crown and its leaves
-- (clients draw that: Effects' treeHit), and the boughs it has lost by its damage stage
-- drop off. Felled, its butt snaps at the stump in splinters, and the trunk and crown,
-- fastened together and bearing on the stump at the cut, tip over away from the blow
-- and come down as one body. It lies with the other fallen pieces (FallenPieces), and
-- its stump stays, with its splintered top showing, met by tanks alone.
--
-- The tree's pieces are its exported model's (MapVisuals names each part by its piece):
-- `rooted-stump`, `exposed-wood` (hidden until felled), `trunk-and-crown` and
-- `shedding-branch-1` and `-2`. What a fall needs of each tree (its foliage and stump)
-- comes from Meshes/Ruins_<map> (the exporter's ruins.rs `tree_entry`).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local MeshData = require(Shared.MeshData)
local Net = require(Shared.Net)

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
}

-- tree_models.rs `tree_branch_stage`: a hurt tree has shed its first bough, one under
-- this share of its hit points its second too.
local SECOND_BOUGH_BELOW = 0.35
-- A shed bough (view.rs `shed_branch`): thrown out from the trunk at 1.2 to 2.2 m/s,
-- sinking at 0.5 m/s, tumbling at up to BOUGH_TUMBLE / 2 rad/s, lying BOUGH_LIFE s.
local BOUGH_SPEED = { 1.2, 2.2 }
local BOUGH_SINK = 0.5
local BOUGH_TUMBLE = 1.8
-- How fast (rad/s) a shed bough tips outward as it drops.
local BOUGH_TIP = 2.2
local BOUGH_LIFE = 9
-- tree_structure.rs TREE_DEBRIS: how long the felled tree lies (s).
local LIFE, LIFE_SPREAD, DEADLINE = 9.5, 2.0, 18.0
-- tree_structure.rs STUMP_HEIGHT: how tall the stump stands to tanks (m).
local STUMP_BLOCK = 1.6
-- The cut tree's first turn (rad/s) away from the blow: gravity tips it the rest.
local TIP_START = 0.45
-- It leaves the stump once leaned this far (rad), once the ground stops it, or at
-- the latest after LET_GO_AFTER s.
local LET_GO_LEAN = math.rad(70)
local LET_GO_AFTER = 5
local STOPPED_TURNING = 0.15
-- The log that meets the ground for the trunk and crown: this share of the crown's
-- width thick (the crown's limbs hold the trunk up off the ground as they strike it).
local LOG_THICKNESS = 0.5
-- How fast (m/s) the trunk slides on along its fall as it leaves the stump.
local BUTT_KICK = 1.2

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

-- The ground under the tree and the point at its cut, where it snaps and shudders
-- about (studs).
local function cutPoint(cover: any, tree: Tree): (number, Vector3)
	local ground = cover.position.Y
	for _, part in named(cover.model, "rooted-stump") do
		ground = math.min(ground, part.Position.Y - part.Size.Y / 2)
	end
	-- The stump's mesh reaches below the ground with its roots; the tree stands on it.
	ground = math.max(ground, cover.position.Y - 0.5 * M)
	local at = cover.position
	return ground, Vector3.new(at.X, ground + tree.stump * M, at.Z)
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

-- Drops bough `stage` (shedding-branch-<stage>) off the standing tree, if it still has it.
local function shed(cover: any, stage: number, debris: Instance, retire: any)
	local parts = named(cover.model, "shedding-branch-" .. stage)
	if #parts == 0 then
		return
	end
	local middle = Vector3.zero
	for _, part in parts do
		middle += part.Position
	end
	middle /= #parts
	local outward = away(cover.position, middle)
	FallenPieces.makeRoom(1)
	FallenPieces.drop({
		parts = parts,
		folder = debris,
		velocity = (outward * random(BOUGH_SPEED) - Vector3.new(0, BOUGH_SINK, 0)) * M,
		-- Tipped outward as it goes, so it lies on its side rather than landing on its
		-- base and standing like a sapling, and tumbling a little besides.
		spin = Vector3.new(0, 1, 0):Cross(outward) * BOUGH_TIP
			+ Vector3.new(math.random() - 0.5, math.random() - 0.5, math.random() - 0.5)
				* BOUGH_TUMBLE,
		life = BOUGH_LIFE,
		deadline = BOUGH_LIFE,
		retire = retire,
	})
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
	local _, pivot = cutPoint(cover, tree)
	event("treeHit", cover, tree, from, pivot)
end

-- Fells the tree: the trunk and crown tip over away from `from` about the cut and
-- fall; the stump stays in `keep` with its cut showing and a block only tanks meet.
-- Returns the stump's model, which the tree regrows over (Arena.restore).
function TreeFall.fell(options: {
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
	local ground, pivot = cutPoint(cover, tree)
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
	stump.Parent = options.keep

	-- What falls: the trunk and crown and the boughs it still has, carried by a log.
	local drawn = {}
	for _, name in { "trunk-and-crown", "shedding-branch-1", "shedding-branch-2" } do
		for _, part in named(model, name) do
			table.insert(drawn, part)
		end
	end
	local height = math.max(cover.def.h - tree.stump, 1) * M
	local thickness = math.max(2 * tree.stumpRadius, LOG_THICKNESS * 2 * tree.radius) * M
	local log = Instance.new("Part")
	log.Name = "Log"
	log.Shape = Enum.PartType.Cylinder
	log.Size = Vector3.new(height, thickness, thickness)
	log.CFrame = CFrame.new(pivot + Vector3.new(0, height / 2, 0))
		* CFrame.Angles(0, 0, math.pi / 2)
	log.Transparency = 1
	log.Material = Enum.Material.Wood
	-- The original's wood (tree_structure.rs WOOD: 0.6), little bounce.
	log.CustomPhysicalProperties = PhysicalProperties.new(0.6, 0.8, 0.05, 1, 1)

	local push = away(options.from, pivot)
	local axis = Vector3.new(0, 1, 0):Cross(push).Unit
	FallenPieces.makeRoom(1, options.budget)
	local hinge: HingeConstraint? = nil
	local landed = false
	local fallen = FallenPieces.drop({
		parts = { log },
		carried = drawn,
		folder = options.debris,
		velocity = Vector3.zero,
		spin = axis * TIP_START,
		life = LIFE + LIFE_SPREAD * math.random(),
		deadline = DEADLINE,
		retire = options.retire,
		watch = function(_, age: number)
			if landed then
				return
			end
			local lean = math.acos(math.clamp(log.CFrame.RightVector.Y, -1, 1))
			local turning = log.AssemblyAngularVelocity.Magnitude
			if
				lean >= LET_GO_LEAN
				or age >= LET_GO_AFTER
				or (age > 0.8 and turning < STOPPED_TURNING)
			then
				landed = true
				if hinge then
					hinge:Destroy()
				end
				-- Its butt kicks off the stump along the fall, so the stump stands clear.
				log.AssemblyLinearVelocity += push * BUTT_KICK * M
				-- Where the crown strikes the ground.
				local crown = pivot + push * (tree.bottom + tree.top) / 2 * M
				Effect:FireAllClients({
					kind = "treeLand",
					position = Vector3.new(crown.X, ground, crown.Z),
					along = push,
					length = (tree.top - tree.bottom) * M,
					radius = tree.radius * M,
				})
			end
		end,
	})
	-- Bearing on the stump at the cut: a hinge across the fall.
	local frame = CFrame.fromMatrix(pivot, axis, Vector3.yAxis)
	local onStump = Instance.new("Attachment")
	onStump.Parent = block
	onStump.WorldCFrame = frame
	local onLog = Instance.new("Attachment")
	onLog.Parent = log
	onLog.WorldCFrame = frame
	local joint = Instance.new("HingeConstraint")
	joint.Attachment0 = onStump
	joint.Attachment1 = onLog
	joint.Parent = log
	hinge = joint
	log.AssemblyAngularVelocity = axis * TIP_START
	event("treeFell", cover, tree, options.from, pivot)
	-- Its pieces left it for the stump and the fall; the stand-ins go with it.
	model:Destroy()
	local _ = fallen
	return stump
end

return TreeFall
