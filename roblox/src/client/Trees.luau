--!strict
-- What a client draws of a cover tree being shot and felled (the original's crates/render
-- view.rs tree views and effects/leaves.rs): the crown shudders about the cut away from
-- each hit, and leaves or needle sprigs shaken loose swing down under air drag, lie a
-- while and shrink away. The server moves only what falls (TreeFall); all of this is
-- the client's own, metres and seconds as in the original.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local PerfTier = require(Shared.PerfTier)
local Relief = require(Shared.Relief)
local GroundHeight = require(script.Parent.GroundHeight)

local M = Config.M

local Trees = {}

-- view.rs TREE_SHUDDER: the lean (rad) it starts at, how fast that decays (s), how fast
-- it sways (rad/s) and when it has settled (s).
local LEAN, DECAY, RATE, SETTLED = 0.04, 0.5, 9.0, 2.5
-- The pieces that shudder: the crown and the boughs it still has.
local SWAYING =
	{ ["trunk-and-crown"] = true, ["shedding-branch-1"] = true, ["shedding-branch-2"] = true }

-- leaves.rs: base leaf budget (scaled by PerfTier.current().maxLeaves), their fall under
-- drag, how long they lie and shrink, how many a hit or a fall sheds and how many have turned.
local BASE_MAX_LEAVES = 320
local GRAVITY = 9.8
local DRAG = 7.5
local REST_HEIGHT = 0.025
local REST, REST_SPAN = 3.0, 4.0
local SHRINK = 1.2
local HIT_LEAVES = 26
local FELL_LEAVES = 64
local YELLOWED, WITHERED = 0.12, 0.05
local LEAF_LIGHT = { 0.5, 0.85 }
-- How much smaller a leaf is drawn than the original's: a flat part at its full size
-- reads as a card from the gameplay camera.
local LEAF_SCALE = 0.7
local YELLOW = Color3.fromRGB(0xb8, 0xa5, 0x48)
local BROWN = Color3.fromRGB(0x7a, 0x5b, 0x34)

type Shudder = { axis: Vector3, start: number, pivot: Vector3, rest: { [BasePart]: CFrame } }
local shudders: { [Instance]: Shudder } = {}

type Leaf = {
	part: BasePart,
	position: Vector3,
	velocity: Vector3,
	swingDirection: Vector3,
	swing: number,
	rate: number,
	phase: number,
	yaw: number,
	spin: number,
	age: number,
	ground: number,
	-- Seconds left lying once landed (negative while shrinking).
	rest: number?,
	size: Vector3,
}
local leaves: { Leaf } = {}
local leafPool: { Part } = {}
local folder: Folder? = nil
local clock = 0

local function holder(): Folder
	if folder and folder.Parent then
		return folder
	end
	table.clear(leafPool)
	local made = Instance.new("Folder")
	made.Name = "Leaves"
	made.Parent = workspace
	folder = made
	return made
end

local function acquireLeaf(parent: Folder): Part
	local count = #leafPool
	if count > 0 then
		local reused = leafPool[count]
		leafPool[count] = nil
		if reused.Parent == parent then
			reused.Transparency = 0
			return reused
		end
	end
	local part = Instance.new("Part")
	part.Material = Enum.Material.SmoothPlastic
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Parent = parent
	return part
end

local function releaseLeaf(part: BasePart)
	local cap = PerfTier.current().maxLeaves
	if part:IsA("Part") and part.Parent == folder and #leafPool < cap then
		part.Transparency = 1
		table.insert(leafPool, part)
	else
		part:Destroy()
	end
end

export type TreeEvent = {
	model: Instance?,
	from: Vector3,
	pivot: Vector3,
	conifer: boolean,
	color: Color3,
	-- The crown's bottom and top (studs, world) and radius (studs).
	bottom: number,
	top: number,
	radius: number,
}

-- Starts the crown of `event.model` shuddering away from the hit.
function Trees.shudder(event: TreeEvent)
	local model = event.model
	if not model or not model.Parent then
		return
	end
	local push = (event.pivot - event.from) * Vector3.new(1, 0, 1)
	push = if push.Magnitude > 1e-3 then push.Unit else Vector3.xAxis
	local shudder = shudders[model]
	if not shudder then
		shudder = { axis = Vector3.xAxis, start = 0, pivot = event.pivot, rest = {} }
		shudders[model] = shudder
	end
	for _, child in model:GetChildren() do
		if child:IsA("BasePart") and SWAYING[child.Name] and not shudder.rest[child] then
			shudder.rest[child] = child.CFrame
		end
	end
	shudder.axis = Vector3.new(0, 1, 0):Cross(push).Unit
	shudder.start = clock
	shudder.pivot = event.pivot
end

-- Shakes `count` leaves from all over the crown, flung out at `burst` m/s.
local function shed(event: TreeEvent, count: number, burst: { number })
	local maxLeaves = PerfTier.current().maxLeaves
	if event.conifer then
		count = count * 5 // 4
	end
	count = math.max(2, math.round(count * (maxLeaves / BASE_MAX_LEAVES)))
	local parent = holder()
	-- Sample ground height once at the tree's pivot rather than per leaf.
	local ground = GroundHeight.at(event.pivot.X, event.pivot.Z, event.pivot.Y)
		or (event.pivot.Y - 0.5 * M)
	for _ = 1, count do
		if #leaves >= maxLeaves then
			local oldest = table.remove(leaves, 1) :: Leaf
			releaseLeaf(oldest.part)
		end
		local angle = math.random() * 2 * math.pi
		local distance = math.sqrt(math.random()) * event.radius
		local out = Vector3.new(math.cos(angle), 0, math.sin(angle))
		local speed = burst[1] + math.random() * (burst[2] - burst[1])
		-- Darker than the original's 0.72 to 1.22: its lighting dims a leaf in the
		-- crown's shade, while a Roblox part in plain colour reads as bright confetti.
		local light = LEAF_LIGHT[1] + math.random() * (LEAF_LIGHT[2] - LEAF_LIGHT[1])
		local base = event.color
		local color = Color3.new(
			math.min(base.R * light, 1),
			math.min(base.G * light, 1),
			math.min(base.B * light, 1)
		)
		local turn = math.random()
		if turn < WITHERED then
			color = BROWN
		elseif turn < WITHERED + YELLOWED then
			color = color:Lerp(YELLOW, 0.3 + math.random() * 0.3)
		end
		local length = if event.conifer
			then 0.1 + math.random() * 0.07
			else 0.15 + math.random() * 0.09
		local width = length * (if event.conifer then 0.15 else 0.5)
		local position = Vector3.new(event.pivot.X, 0, event.pivot.Z)
			+ out * distance
			+ Vector3.new(0, event.bottom + math.random() * (event.top - event.bottom), 0)
		local size = Vector3.new(length, 0.012, width) * LEAF_SCALE * M
		local part = acquireLeaf(parent)
		part.Size = size
		part.Color = color
		part.CFrame = CFrame.new(position)
		local swingAngle = math.random() * 2 * math.pi
		table.insert(leaves, {
			part = part,
			position = position,
			velocity = (out * speed + Vector3.new(0, -0.3 + math.random() * 1.2, 0)) * M,
			swingDirection = Vector3.new(math.cos(swingAngle), 0, math.sin(swingAngle)),
			swing = 0.18 + math.random() * 0.22,
			rate = 3.0 + math.random() * 2.5,
			phase = math.random() * 2 * math.pi,
			yaw = math.random() * 2 * math.pi,
			spin = (math.random() - 0.5) * 2.4,
			age = 0,
			ground = ground + REST_HEIGHT * M,
			rest = nil,
			size = size,
		})
	end
end

-- A shell's hit on a standing tree: its crown shudders and sheds leaves.
function Trees.hit(event: TreeEvent)
	Trees.shudder(event)
	shed(event, HIT_LEAVES, { 0.4, 1.4 })
end

-- A felled crown sheds leaves as it goes over.
function Trees.fell(event: TreeEvent)
	shed(event, FELL_LEAVES, { 0.2, 0.7 })
end

local function leafFrame(leaf: Leaf): CFrame
	-- A swinging leaf banks into its swing and rocks along its midrib.
	local tilt, roll = 0, 0
	if not leaf.rest then
		tilt = 0.75 * math.sin(leaf.age * leaf.rate + leaf.phase)
		roll = 0.35 * math.cos(leaf.age * leaf.rate * 0.5 + leaf.phase)
	end
	local across = Vector3.new(-leaf.swingDirection.Z, 0, leaf.swingDirection.X)
	return CFrame.new(leaf.position)
		* CFrame.fromAxisAngle(across, tilt)
		* CFrame.Angles(0, leaf.yaw, 0)
		* CFrame.Angles(roll, 0, 0)
end

local moved: { BasePart } = {}
local frames: { CFrame } = {}

local function step(dt: number)
	clock += dt
	for model, shudder in shudders do
		local age = clock - shudder.start
		local done = age >= SETTLED or not model.Parent
		local pose = CFrame.identity
		if not done then
			local angle = LEAN * math.exp(-age / DECAY) * math.sin(age * RATE)
			pose = CFrame.new(shudder.pivot)
				* CFrame.fromAxisAngle(shudder.axis, angle)
				* CFrame.new(-shudder.pivot)
		end
		for part, rest in shudder.rest do
			-- A bough shed or a crown felled is the server's to move from then on.
			if part.Parent == model and part.Anchored then
				part.CFrame = pose * rest
			end
		end
		if done then
			shudders[model] = nil
		end
	end

	table.clear(moved)
	table.clear(frames)
	local drag = math.exp(-DRAG * dt)
	local terminal = -GRAVITY / DRAG * M
	local kept = 0
	for _, leaf in leaves do
		leaf.age += dt
		local rest = leaf.rest
		if rest then
			rest -= dt
			leaf.rest = rest
			if rest <= -SHRINK then
				releaseLeaf(leaf.part)
				continue
			elseif rest < 0 then
				leaf.part.Size = leaf.size * (1 + rest / SHRINK)
			end
		else
			-- The exact linear-drag step toward the fall's terminal speed.
			local v = leaf.velocity
			local vy = terminal + (v.Y - terminal) * drag
			leaf.velocity = Vector3.new(v.X * drag, vy, v.Z * drag)
			local swing = leaf.swing * leaf.rate * math.cos(leaf.age * leaf.rate + leaf.phase) * M
			leaf.position += (leaf.velocity + leaf.swingDirection * swing) * dt
			leaf.yaw += leaf.spin * dt
			-- On a slope the ground under a leaf is not the ground under its tree.
			local ground = if Relief.active
				then Relief.height(leaf.position.X, leaf.position.Z) + REST_HEIGHT * M
				else leaf.ground
			if leaf.position.Y <= ground then
				leaf.position = Vector3.new(leaf.position.X, ground, leaf.position.Z)
				leaf.rest = REST + math.random() * REST_SPAN
			end
			table.insert(moved, leaf.part)
			table.insert(frames, leafFrame(leaf))
		end
		kept += 1
		leaves[kept] = leaf
	end
	for i = #leaves, kept + 1, -1 do
		leaves[i] = nil
	end
	if #moved > 0 then
		workspace:BulkMoveTo(moved, frames, Enum.BulkMoveMode.FireCFrameChanged)
	end
end

RunService.RenderStepped:Connect(step)

return Trees
