--!strict
-- A roof, floor or wall initially falls as a section, then cracks at the
-- original's landing cuts on contact (structure_physics.rs split_debris).
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Config = require(ReplicatedStorage.Shared.Config)
local FallenPieces = require(script.Parent.FallenPieces)
local M = Config.M
local HouseFall = {}
-- The bounded FallenPieces list owns these. Register only on landing,
-- so the blast that opens the wall never kicks its falling roof twice.
HouseFall.landed = setmetatable({}, { __mode = "k" }) :: { [FallenPieces.Fallen]: boolean }

-- Match the web solver's angular inheritance, opening crease and safety
-- release for a section hung up on the remains (structure_physics.rs).
local LANDING_SPIN = 0.5
local CREASE_SPIN = 1.2
local WEDGE_AFTER = 0.4
local WEDGE_SPEED = 1.5
local WEDGE_HEIGHT = 1
local WEDGE_FOOT = 0.3
local WEDGE_PUSH = 1.2
local WEDGE_GIVE_UP = 1
local STILL = 0.3
local REST_HOLD = 0.2
local REST_SPIN = 0.6
-- structure_physics.rs lay_down_on_edge
local LAY_AFTER = 1
local LAY_SLOWER = 0.5
local ON_END = 0.7
local LAY_RATE = 2.5
local THIN_RATIO = 0.35

local function clearWelds(parts: { BasePart })
	for _, p in parts do
		for _, c in p:GetChildren() do
			if c:IsA("WeldConstraint") then
				c:Destroy()
			end
		end
	end
end

-- The clock belongs to this panel, even when it is a child of a
-- section that split on landing. A fresh jam gets a full second to slide.
local function settleFrom(center: Vector3)
	local wedgedSince: number? = nil
	return function(piece: FallenPieces.Fallen, age: number)
		wedgedSince = HouseFall.settle(piece, age, center, wedgedSince)
	end
end

-- The physics list compacts during a step. Defer new bodies until the
-- traversal finishes. Under pressure keep the section whole as in Rust.
local function split(
	piece: FallenPieces.Fallen,
	age: number,
	runs: { { BasePart } },
	axis: Vector3,
	structureCenter: Vector3,
	budget: number
)
	local root = piece.root
	if
		not root.Parent
		or piece.clearing
		or piece.rested
		or FallenPieces.live() + #runs - 1 > budget
	then
		return
	end
	local folder = root.Parent
	local center = root.AssemblyCenterOfMass
	local v = root.AssemblyLinearVelocity
	local w = root.AssemblyAngularVelocity
	local group = root.CollisionGroup
	HouseFall.landed[piece] = nil
	FallenPieces.forget(piece)
	for i, parts in runs do
		clearWelds(parts)
		local spin = w * LANDING_SPIN + axis * (if i % 2 == 0 then CREASE_SPIN else -CREASE_SPIN)
		local at = parts[1].Position
		local loose = FallenPieces.drop({
			parts = parts,
			folder = folder,
			group = group,
			velocity = v + w:Cross(at - center),
			spin = spin,
			life = math.max(0, piece.life - age - FallenPieces.CLEANUP_SECONDS),
			deadline = piece.deadline - age,
			breakUp = piece.breakUp,
			watch = settleFrom(structureCenter),
		})
		HouseFall.landed[loose] = true
	end
end

-- An interior wall can be off-centre along its *length*. Use its
-- thin dimension to choose the hinge, even when the hit comes edge on.
function HouseFall.normal(part: BasePart, outward: Vector3): Vector3
	local size, cf = part.Size, part.CFrame
	if math.min(size.X, size.Z) > size.Y * THIN_RATIO then
		return outward
	end
	local face = if size.X < size.Z then cf.XVector else cf.ZVector
	return if face:Dot(outward) < 0 then -face else face
end

-- A plank can balance perfectly on the flat collision box along its
-- bottom edge. Tip it about that edge in the direction it already leans.
local function tip(root: BasePart, age: number): boolean
	if
		age < LAY_AFTER
		or age > LAY_AFTER + REST_HOLD
		or root.AssemblyLinearVelocity.Magnitude > LAY_SLOWER * M
		or root.AssemblyAngularVelocity.Magnitude > LAY_SLOWER
		or math.abs(root.CFrame.YVector.Y) < ON_END
	then
		return false
	end
	local face = HouseFall.normal(root, Vector3.zero)
	local across = Vector3.new(face.X, 0, face.Z)
	if across.Magnitude < ON_END then
		return false
	end
	local out = if face.Y > 0 then -across.Unit else across.Unit
	local spin = -out:Cross(Vector3.yAxis) * LAY_RATE
	root.AssemblyAngularVelocity = spin
	root.AssemblyLinearVelocity = spin:Cross(Vector3.yAxis * (root.Size.Y / 2))
	return true
end

-- Free a jammed panel before the rest detector can pin it up on a
-- surviving sill. A panel reaching the ground can lean naturally.
function HouseFall.settle(
	piece: FallenPieces.Fallen,
	age: number,
	center: Vector3,
	wedgedSince: number?
): number?
	if age < WEDGE_AFTER then
		return nil
	end
	local root = piece.root
	if
		tip(root, age)
		or root.AssemblyCenterOfMass.Y - center.Y < WEDGE_HEIGHT * M
		or root.AssemblyLinearVelocity.Magnitude > WEDGE_SPEED * M
	then
		return nil
	end
	for _, part in piece.parts do
		local cf = part.CFrame
		local extent = Vector3.new(
			math.abs(cf.XVector.Y),
			math.abs(cf.YVector.Y),
			math.abs(cf.ZVector.Y)
		)
			:Dot(part.Size) / 2
		if part.Position.Y - center.Y - extent <= WEDGE_FOOT * M then
			return nil
		end
	end
	local since = wedgedSince or age
	-- Do not let the rest detector anchor the panel while it tries to slide.
	piece.window = nil
	if age - since > WEDGE_GIVE_UP then
		for _, part in piece.parts do
			part.CollisionGroup = "Rubble"
		end
	end
	local out = (root.AssemblyCenterOfMass - center) * Vector3.new(1, 0, 1)
	root.AssemblyLinearVelocity = (out / math.max(out.Magnitude, 1e-6 * M) - Vector3.yAxis * 0.5)
		* (WEDGE_PUSH * M)
	return since
end

function HouseFall.watch(
	runs: { { BasePart } },
	axis: Vector3,
	landingSpeed: number,
	budget: number,
	structureCenter: Vector3,
	onImpact: ((Vector3) -> ())?
)
	local settle = settleFrom(structureCenter)
	local previous: Vector3? = nil
	local stillSince: number? = nil
	return function(piece: FallenPieces.Fallen, age: number)
		local velocity = piece.root.AssemblyLinearVelocity / M
		-- Measure change of speed over a step, removing the free fall
		-- contribution: a slow server frame is not an impact.
		local landed = previous ~= nil and velocity.Y - previous.Y > landingSpeed
		previous = velocity
		if
			age >= WEDGE_AFTER
			and velocity.Magnitude < STILL
			and piece.root.AssemblyAngularVelocity.Magnitude < REST_SPIN
		then
			stillSince = stillSince or age
		else
			stillSince = nil
		end
		if landed or (stillSince and age - stillSince >= REST_HOLD) then
			piece.watch = settle
			-- An arrested panel wedged between walls can settle silently.
			if landed and onImpact then
				onImpact(piece.root.AssemblyCenterOfMass)
			end
			HouseFall.landed[piece] = true
			if #runs > 1 and not piece.kept then
				task.defer(split, piece, age, runs, axis, structureCenter, budget)
			end
		else
			settle(piece, age)
		end
	end
end

return HouseFall
