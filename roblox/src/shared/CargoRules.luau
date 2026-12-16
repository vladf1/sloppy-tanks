--!strict
-- crate_layout.rs and crate_structure.rs. Positions in the crate's unturned
-- frame, in metres. A face's sheathing is torn out together, independently
-- of its frame. The frame can still support the lid across an open face.
local C = require(script.Parent.GameData).structure.cargo
local Cargo = {}
-- Raycast hits on a batten can round a few micrometres outside its
-- surface in the rotated frame. A burst on contact does full damage.
local CONTACT_EPSILON = 1e-4
local GAP = 0.02
local THICKNESS = C.plank + C.batten
local YAWS = { 0, math.pi, math.pi / 2, -math.pi / 2 }

export type Size = { w: number, d: number, h: number }
export type State = { frames: { number }, boards: { number }, lid: number, base: number }
export type Blast = { pressure: number, reach: number, core: number? }

function Cargo.new(): State
	return {
		frames = table.create(4, C.frameStrength),
		boards = table.create(4, C.boardStrength),
		lid = C.boardStrength,
		base = C.baseStrength,
	}
end

-- The frame's origin is at the outside of the sheathing. +Z faces out.
function Cargo.face(def: Size, side: number): (CFrame, number, number)
	local height = def.h - C.lid - C.base - GAP
	local width = if side <= 2 then def.w else def.d - 2 * (THICKNESS + GAP)
	local radius = if side <= 2 then def.d / 2 else def.w / 2
	return CFrame.Angles(0, YAWS[side], 0) * CFrame.new(0, C.base + height / 2, radius - C.batten),
		width,
		height
end

-- Distance to the four battens, and to their inset panel. An empty
-- frame must not take a blast as if its middle were still solid.
local function distances(def: Size, side: number, at: Vector3): (number, number)
	local plane, w, h = Cargo.face(def, side)
	local p = plane:PointToObjectSpace(at)
	local dx, dy = math.abs(p.X) - w / 2, math.abs(p.Y) - h / 2
	local x, y = math.max(0, dx), math.max(0, dy)
	local inset = math.max(0, -math.max(dx, dy) - C.edge)
	local frameZ = math.max(0, -p.Z, p.Z - C.batten)
	local boardZ = math.max(0, p.Z, -p.Z - C.plank)
	return math.sqrt(x * x + y * y + inset * inset + frameZ * frameZ),
		math.sqrt(x * x + y * y + boardZ * boardZ)
end

-- A frame stands on the base, braced at a corner or by the lid.
-- One wall alone can support neither the lid nor itself.
local function settle(state: State)
	local standing = 0
	for _, hp in state.frames do
		if hp > 0 then
			standing += 1
		end
	end
	local corner = (state.frames[1] > 0 or state.frames[2] > 0)
		and (state.frames[3] > 0 or state.frames[4] > 0)
	if state.base <= 0 or standing < 2 or (state.lid <= 0 and not corner) then
		state.lid = 0
		state.base = 0
		for i = 1, 4 do
			state.frames[i] = 0
		end
	end
	for i = 1, 4 do
		if state.frames[i] <= 0 then
			state.boards[i] = 0
		end
	end
end

function Cargo.strike(
	state: State,
	def: Size,
	at: Vector3,
	damage: number,
	force: boolean,
	face: number?,
	frame: boolean?
): boolean
	local side = face or 0
	if not face then
		local nearest = math.huge
		for i = 1, 4 do
			local edge, panel = distances(def, i, at)
			if state.frames[i] > 0 and edge < nearest then
				side, frame, nearest = i, true, edge
			end
			if state.boards[i] > 0 and panel < nearest then
				side, frame, nearest = i, false, panel
			end
		end
	end
	if side == 0 then
		return false
	end
	local health = if frame then state.frames else state.boards
	health[side] = if force then 0 else health[side] - damage
	local broke = health[side] <= 0
	settle(state)
	return broke
end

function Cargo.blast(state: State, def: Size, at: Vector3, blast: Blast)
	local function pressure(gap: number)
		if gap >= blast.reach then
			return 0
		end
		if gap < CONTACT_EPSILON then
			return blast.pressure
		end
		local core = blast.core
		local share = if core then (core / math.max(gap, core)) ^ 2 else 1 - gap / blast.reach
		return blast.pressure * share
	end
	for side = 1, 4 do
		local edge, panel = distances(def, side, at)
		state.frames[side] -= pressure(edge)
		state.boards[side] -= pressure(panel)
	end
	local x, z = math.max(0, math.abs(at.X) - def.w / 2), math.max(0, math.abs(at.Z) - def.d / 2)
	state.lid -= pressure(
		Vector3.new(x, math.max(0, def.h - C.lid - at.Y, at.Y - def.h - C.batten), z).Magnitude
	)
	state.base -= pressure(Vector3.new(x, math.max(0, at.Y - C.base, -at.Y), z).Magnitude)
	settle(state)
end

return Cargo
