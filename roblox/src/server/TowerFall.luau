--!strict
-- A watchtower brought down as the original's is (crates/core's tower_structure.rs):
-- the leg the shells broke gives way, and the frame tips over whole toward it about
-- its footings' edge. When it strikes the ground it breaks into the bodies the
-- original's structure lands as, which lie with the other fallen pieces
-- (FallenPieces); its concrete footings stay where it stood.
--
-- What it is made of comes from the exporter (ruins.rs `split_tower`): its bodies'
-- meshes in Meshes/Bodies_<map>, and in Meshes/Ruins_<map> its footings (`ruin`),
-- their spread (`plinth`) and its parts' boxes (`hits`), which stood for it to shells
-- and tanks (Arena's `towerHits`) and here meet the ground as it falls.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Net = require(Shared.Net)

local FallenPieces = require(script.Parent.FallenPieces)
local HouseCollapse = require(script.Parent.HouseCollapse)

local M = Config.M

local TowerFall = {}

-- tower_structure.rs TOWER_DEBRIS: how long its pieces lie (s).
local LIFE, DEADLINE = 16, 24
-- The frame's first turn (rad/s) toward the broken leg: gravity tips it the rest.
local TIP_START = 0.4
-- It leaves its footings once leaned this far (rad), once the ground stops it, or at
-- the latest after LET_GO_AFTER s. It breaks up as it strikes the ground: when its
-- turn drops under STRUCK of the fastest it reached, once it lies flatter than
-- LIES_AT (rad) or at the latest BREAK_AFTER s after letting go.
local LET_GO_LEAN = math.rad(80)
local LET_GO_AFTER = 5
local STOPPED_TURNING = 0.15
local STRUCK = 0.5
local LIES_AT = math.rad(85)
local BREAK_AFTER = 1.2
-- How hard the bodies scatter as it breaks up (m/s) and tumble (rad/s).
local SCATTER = 1.2
local TUMBLE = 0.6
-- A lower leg's foot stands on its footing within this (m).
local LEG_FOOT = 0.05

local Effect = Net.remote("Effect")

-- Whether cover `cover` falls as a watchtower here (its fall was exported).
function TowerFall.has(mapId: string, cover: any): boolean
	return (HouseCollapse.tower(mapId, cover.id)) ~= nil
end

local function unweld(part: BasePart)
	for _, child in part:GetChildren() do
		if child:IsA("WeldConstraint") then
			child:Destroy()
		end
	end
end

-- Brings the tower down toward `from` (the blow that broke it). Its hit boxes stop
-- meeting shells and tanks at once; its drawn model stays until its bodies are built
-- to take its place. Yields while they build; returns false, changing nothing, if
-- the tower has no exported fall.
function TowerFall.fall(options: {
	mapId: string,
	cover: any,
	from: Vector3,
	debris: Instance,
	ruins: Instance,
	retire: any,
	budget: number?,
}): boolean
	local cover = options.cover
	local data, group, frame = HouseCollapse.tower(options.mapId, cover.id)
	if not (data and group and frame) then
		return false
	end
	local model = cover.model
	local boxes: { BasePart } = {}
	for _, child in model:GetChildren() do
		if child:IsA("BasePart") and child.Name == "Hit" then
			child.CanQuery = false
			child.CanCollide = false
			table.insert(boxes, child)
		end
	end
	local bodies: { { BasePart } } = {}
	for _, info in data.bodies do
		local parts = HouseCollapse.cloneBody(group, info.chunks, frame)
		if #parts > 0 then
			table.insert(bodies, parts)
		end
	end
	local ruin = HouseCollapse.cloneBody(group, data.ruin, frame)
	if not model.Parent then
		-- The round ended while it built.
		for _, parts in bodies do
			for _, part in parts do
				part:Destroy()
			end
		end
		for _, part in ruin do
			part:Destroy()
		end
		return true
	end
	for _, part in ruin do
		part.Parent = options.ruins
	end
	HouseCollapse.keepRuin(cover, ruin)

	-- The leg nearest the blow is shot out from under it, and the frame tips toward that
	-- corner about the line between the two legs beside the gap, as the original's does
	-- (tower_structure.rs STAND_MARGIN: its weight lies on that line). The hinge sits at
	-- those legs' feet on the side it falls, so they turn off their footings, not into them.
	local center = frame.Position
	local plinth = data.plinth
	local foot = plinth.h * M
	local up = Vector3.new(0, 1, 0)
	local flat = Vector3.new(1, 0, 1)
	local legs: { BasePart } = {}
	for _, box in boxes do
		if math.abs(box.Position.Y - box.Size.Y / 2 - foot) < LEG_FOOT * M then
			table.insert(legs, box)
		end
	end
	local toward: Vector3, pivot: Vector3
	if #legs == 4 then
		table.sort(legs, function(a, b)
			return ((a.Position - options.from) * flat).Magnitude
				< ((b.Position - options.from) * flat).Magnitude
		end)
		local shot = legs[1]
		-- The leg across the diagonal from the gap is the farthest from it.
		table.sort(legs, function(a, b)
			return ((a.Position - shot.Position) * flat).Magnitude
				< ((b.Position - shot.Position) * flat).Magnitude
		end)
		local a, b = legs[2], legs[3]
		local along = ((b.Position - a.Position) * flat).Unit
		local out = (shot.Position - a.Position) * flat
		toward = (out - along * out:Dot(along)).Unit
		local half = a.Size / 2
		local edge = math.abs(toward.X) * half.X + math.abs(toward.Z) * half.Z
		pivot = Vector3.new(a.Position.X, foot, a.Position.Z) + toward * edge
		table.remove(boxes, table.find(boxes, shot))
		shot:Destroy()
	else
		-- No four legs to stand on: over its footings' edge toward the blow.
		toward = (options.from - center) * flat
		toward = if toward.Magnitude > 1e-3 then toward.Unit else Vector3.new(1, 0, 0)
		local inFrame = CFrame.Angles(0, -plinth.turn, 0) * toward
		local reach = math.abs(inFrame.X) * plinth.w / 2 + math.abs(inFrame.Z) * plinth.d / 2
		pivot = center + toward * reach * M + Vector3.new(0, foot, 0)
	end
	local axis = up:Cross(toward).Unit
	-- Rotating about `axis` turns up toward `toward`: the tower falls toward the gap.

	-- It goes over whole: its drawn model rides the frame, and the bodies it lands as
	-- (broken already, as the original's pieces lie) ride hidden until it strikes.
	local carried: { BasePart } = {}
	local shown: { [BasePart]: number } = {}
	for _, parts in bodies do
		for _, part in parts do
			shown[part] = part.Transparency
			part.Transparency = 1
			table.insert(carried, part)
		end
	end
	local drawn: { BasePart } = {}
	for _, child in model:GetDescendants() do
		if child:IsA("BasePart") and child.Name ~= "Hit" and child.Transparency < 1 then
			child.CanCollide = false
			child.CanQuery = false
			table.insert(drawn, child)
			table.insert(carried, child)
		end
	end
	for _, box in boxes do
		-- The original's timber (tower_structure.rs), little bounce.
		box.CustomPhysicalProperties = PhysicalProperties.new(0.6, 0.8, 0.05, 1, 1)
	end
	FallenPieces.makeRoom(#bodies, options.budget)
	local anchor = Instance.new("Part")
	anchor.Name = "TowerHinge"
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.Transparency = 1
	anchor.Size = Vector3.new(0.2, 0.2, 0.2)
	anchor.CFrame = CFrame.new(pivot)
	anchor.Parent = options.debris

	local hinge: HingeConstraint? = nil
	local start: CFrame? = nil
	local releasedAt: number? = nil
	local fastest = 0
	local broken = false
	local fallen: FallenPieces.Fallen
	local function breakUp(age: number)
		broken = true
		local root = fallen.root
		local velocity = root.AssemblyLinearVelocity
		-- Each body goes on as its own point of the turning frame moved, still turning.
		local turn = root.AssemblyAngularVelocity
		local middleOfMass = root.AssemblyCenterOfMass
		FallenPieces.forget(fallen)
		anchor:Destroy()
		for _, box in boxes do
			box:Destroy()
		end
		for _, part in drawn do
			part:Destroy()
		end
		local where, count = Vector3.zero, 0
		for _, parts in bodies do
			for _, part in parts do
				unweld(part)
				part.Massless = false
				part.Transparency = shown[part] or 0
				where += part.Position
				count += 1
			end
		end
		where /= math.max(1, count)
		for _, parts in bodies do
			local middle = Vector3.zero
			for _, part in parts do
				middle += part.Position
			end
			middle /= math.max(1, #parts)
			local scatter = Vector3.new(math.random() - 0.5, 0, math.random() - 0.5) * 2 * SCATTER
			local tumble = Vector3.new(
				math.random() - 0.5,
				math.random() - 0.5,
				math.random() - 0.5
			) * 2 * TUMBLE
			FallenPieces.drop({
				parts = parts,
				folder = options.debris,
				velocity = velocity + turn:Cross(middle - middleOfMass) + scatter * M,
				spin = turn + tumble,
				life = LIFE - age,
				deadline = DEADLINE - age,
				retire = options.retire,
				group = "Rubble",
			})
		end
		Effect:FireAllClients({
			kind = "houseFall",
			position = Vector3.new(where.X, 0, where.Z),
		})
	end
	fallen = FallenPieces.drop({
		parts = boxes,
		carried = carried,
		folder = options.debris,
		velocity = Vector3.zero,
		spin = axis * TIP_START,
		life = LIFE,
		deadline = DEADLINE,
		retire = options.retire,
		group = "Toppling",
		watch = function(piece, age: number)
			if broken then
				return
			end
			local root = piece.root
			start = start or root.CFrame
			local lean =
				math.acos(math.clamp((start :: CFrame).UpVector:Dot(root.CFrame.UpVector), -1, 1))
			local turning = root.AssemblyAngularVelocity.Magnitude
			fastest = math.max(fastest, turning)
			if not releasedAt then
				if
					lean >= LET_GO_LEAN
					or age >= LET_GO_AFTER
					or (age > 0.8 and root.AssemblyAngularVelocity.Magnitude < STOPPED_TURNING)
				then
					releasedAt = age
					if hinge then
						hinge:Destroy()
					end
				end
			elseif
				lean >= LIES_AT
				or turning < fastest * STRUCK
				or age - (releasedAt :: number) >= BREAK_AFTER
			then
				breakUp(age)
			end
		end,
	})
	-- Bearing on its footings' edge: a hinge across the fall.
	local hingeFrame = CFrame.fromMatrix(pivot, axis, Vector3.new(0, 1, 0))
	local onGround = Instance.new("Attachment")
	onGround.Parent = anchor
	onGround.WorldCFrame = hingeFrame
	local onFrame = Instance.new("Attachment")
	onFrame.Parent = fallen.root
	onFrame.WorldCFrame = hingeFrame
	local joint = Instance.new("HingeConstraint")
	joint.Attachment0 = onGround
	joint.Attachment1 = onFrame
	joint.Parent = anchor
	hinge = joint
	-- It starts turning about the hinge, not about its middle: a spin about its centre of
	-- mass alone would mostly go into the hinge, and the frame would hang at the balance.
	local spin = axis * TIP_START
	fallen.root.AssemblyAngularVelocity = spin
	fallen.root.AssemblyLinearVelocity = spin:Cross(fallen.root.AssemblyCenterOfMass - pivot)
	-- Its hit boxes and drawn parts left it for the fall; what stood in for it goes.
	model:Destroy()
	Effect:FireAllClients({
		kind = "break",
		position = pivot,
		cover = "Tower",
		color = cover.def.color,
	})
	return true
end

return TowerFall
