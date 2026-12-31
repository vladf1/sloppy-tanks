--!strict
-- The rolling ground of the Neighborhood (crates/core's `senda_terrain`, exported as
-- ReliefData). The game's rules stay on a level plane at y = 0 on every map, as in the
-- original: shots, blasts, sight and paths are planar. What stands or is drawn on the
-- ground rises by its height here: tanks, cover, wrecks, effects, cameras. Shells are
-- drawn on straight lines over it instead (ShellFlight). Every other map is level, and
-- everything here then changes nothing.
--
-- Positions and heights are in studs. A "level" position is one the rules use, over the
-- plane; a "standing" one is where the world shows it.
local Config = require(script.Parent.Config)
local ReliefData = require(script.Parent.ReliefData)

local M = Config.M
local Relief = {}

-- Whether the map that is up has rolling ground.
Relief.active = false

local BASE = 90
local nodes: number = ReliefData.nodes
local step = ReliefData.step * M
local reach = ReliefData.reach * M
local heights: { number }? = nil

-- A digit's value from its character (tools/export-levels relief.rs `digit`).
local function digit(code: number): number
	return code - (if code > 92 then 36 else 35)
end

local function read(): { number }
	local grid = table.create(nodes * nodes)
	for _, row in ReliefData.rows do
		for column = 1, #row, 2 do
			local high, low = string.byte(row, column, column + 1)
			local count = digit(high) * BASE + digit(low)
			table.insert(grid, (ReliefData.low + count * ReliefData.unit) * M)
		end
	end
	return grid
end

-- Takes up the ground of map `mapId`.
function Relief.use(mapId: string?)
	Relief.active = mapId == ReliefData.map
	if Relief.active and not heights then
		heights = read()
	end
end

-- The ground's height over the level plane at (x, z).
function Relief.height(x: number, z: number): number
	local grid = heights
	if not Relief.active or not grid then
		return 0
	end
	local last = nodes - 1
	local gx = math.clamp((x + reach) / step, 0, last)
	local gz = math.clamp((z + reach) / step, 0, last)
	local column = math.min(math.floor(gx), last - 1)
	local row = math.min(math.floor(gz), last - 1)
	local u, v = gx - column, gz - row
	local at = row * nodes + column + 1
	local b, d = grid[at + nodes], grid[at + 1]
	-- Each cell splits from its (x0, z1) corner to its (x1, z0) one.
	if u + v <= 1 then
		local a = grid[at]
		return a + (d - a) * u + (b - a) * v
	end
	local c = grid[at + nodes + 1]
	return c + (b - c) * (1 - u) + (d - c) * (1 - v)
end

-- `at` of the rules, standing on the ground.
function Relief.lift(at: Vector3): Vector3
	if not Relief.active then
		return at
	end
	return at + Vector3.new(0, Relief.height(at.X, at.Z), 0)
end

-- `at` in the world, brought down to the rules' plane.
function Relief.level(at: Vector3): Vector3
	if not Relief.active then
		return at
	end
	return at - Vector3.new(0, Relief.height(at.X, at.Z), 0)
end

-- The lowest and highest the ground stands under an upright box.
function Relief.span(frame: CFrame, size: Vector3): (number, number)
	local low, high = math.huge, -math.huge
	local across = math.max(1, math.ceil(size.X / step))
	local down = math.max(1, math.ceil(size.Z / step))
	for i = 0, across do
		for j = 0, down do
			local at = frame
				* Vector3.new((i / across - 0.5) * size.X, 0, (j / down - 0.5) * size.Z)
			local ground = Relief.height(at.X, at.Z)
			low, high = math.min(low, ground), math.max(high, ground)
		end
	end
	return low, high
end

-- How far (studs) either side of a point the slope under a tank or a mark is measured.
local SLOPE_REACH = 1.2 * M

-- How the ground climbs at (x, z): its rise per stud toward +X and +Z.
function Relief.slope(x: number, z: number, over: number?): (number, number)
	if not Relief.active then
		return 0, 0
	end
	local near = over or SLOPE_REACH
	return (Relief.height(x + near, z) - Relief.height(x - near, z)) / (2 * near),
		(Relief.height(x, z + near) - Relief.height(x, z - near)) / (2 * near)
end

-- The turn that leans something upright at (x, z) to stand square on the ground.
function Relief.lean(x: number, z: number, over: number?): CFrame
	local sx, sz = Relief.slope(x, z, over)
	if sx == 0 and sz == 0 then
		return CFrame.identity
	end
	local climb = math.sqrt(sx * sx + sz * sz)
	-- About the level line across the slope, from upright to the ground's normal.
	return CFrame.fromAxisAngle(Vector3.new(-sz, 0, sx) / climb, math.atan(climb))
end

-- How far a flat mark is probed for ground showing through it (shares of its reach),
-- and the most it may stand off to clear that (studs).
local LAID_PROBES = { 0.45, 0.9 }
local LAID_CLEAR = 0.35 * M

-- The frame of a flat mark reaching `reach` studs about (x, z): it lies along the
-- ground there, just far enough off it that no rise shows through.
function Relief.lay(x: number, z: number, reach: number): CFrame
	local lean = Relief.lean(x, z, math.max(reach, 0.1))
	local ground = Relief.height(x, z)
	local clear = 0
	if Relief.active then
		local up = lean.UpVector
		for _, share in LAID_PROBES do
			for turn = 0, 7 do
				local angle = turn * math.pi / 4
				local dx, dz = math.cos(angle) * reach * share, math.sin(angle) * reach * share
				local plane = ground - (up.X * dx + up.Z * dz) / up.Y
				clear = math.max(clear, Relief.height(x + dx, z + dz) - plane)
			end
		end
	end
	return CFrame.new(x, ground + math.min(clear, LAID_CLEAR), z) * lean
end

-- How far along its ray a pick looks for the ground, in what steps, and how often it
-- halves the last one (studs).
local PICK_REACH, PICK_STEP, PICK_HALVINGS = 400 * M, 1.5 * M, 10

-- The point of the rules' plane at `height` that shows under a view ray: where the ray
-- first comes within `height` of the ground. Nil for a ray that never does.
function Relief.pick(origin: Vector3, direction: Vector3, height: number): Vector3?
	if not Relief.active then
		if math.abs(direction.Y) < 1e-4 then
			return nil
		end
		local t = (height - origin.Y) / direction.Y
		return if t >= 0 then origin + direction * t else nil
	end
	local along = direction.Unit
	local function over(t: number): number
		local at = origin + along * t
		return at.Y - Relief.height(at.X, at.Z) - height
	end
	for step = 1, PICK_REACH / PICK_STEP do
		local below = step * PICK_STEP
		if over(below) <= 0 then
			local above = below - PICK_STEP
			for _ = 1, PICK_HALVINGS do
				local middle = (above + below) / 2
				if over(middle) > 0 then
					above = middle
				else
					below = middle
				end
			end
			local at = origin + along * below
			return Vector3.new(at.X, height, at.Z)
		end
	end
	return nil
end

-- A slab of the solid ground: the frame of its top's middle and its top's size.
export type Slab = { top: CFrame, width: number, depth: number }

-- The frame of something turned by `turn` that stands square on the ground at (x, z),
-- its middle `height` over it.
function Relief.frame(x: number, z: number, turn: CFrame, height: number): CFrame
	local lean = Relief.lean(x, z)
	return CFrame.new(x, Relief.height(x, z) + height / lean.UpVector.Y, z) * lean * turn
end

-- The ground as flat, leaning slabs for loose things to land and lie on: each covers
-- the largest rectangle of the grid (up to `largest` cells a side) no point of which
-- lies further than `tolerance` (studs) from one plane, laid as low as the ground's
-- lowest point under that plane. So a slab never shows over the ground, and the tanks,
-- which ride at the ground's own height, never meet the lips between slabs.
function Relief.slabs(tolerance: number, largest: number): { Slab }
	local slabs: { Slab } = {}
	local grid = heights
	if not Relief.active or not grid then
		return slabs
	end
	local cells = nodes - 1
	local function height(column: number, row: number): number
		return grid[row * nodes + column + 1]
	end
	-- The plane over a rectangle of cells, sunk to the lowest the ground dips under it
	-- (its middle's height and rises a cell), and whether the ground keeps within the
	-- tolerance of it.
	local function plane(
		column: number,
		row: number,
		across: number,
		down: number
	): (number, number, number, boolean)
		local a, d = height(column, row), height(column + across, row)
		local b, c = height(column, row + down), height(column + across, row + down)
		local middle = (a + b + c + d) / 4
		local du = (d - a + c - b) / (2 * across)
		local dv = (b - a + c - d) / (2 * down)
		local dip, fits = 0, true
		for j = 0, down do
			for i = 0, across do
				local off = height(column + i, row + j)
					- (middle + du * (i - across / 2) + dv * (j - down / 2))
				fits = fits and math.abs(off) <= tolerance
				dip = math.min(dip, off)
			end
		end
		return middle + dip, du, dv, fits
	end
	local taken: { boolean } = {}
	local function free(column: number, row: number, across: number, down: number): boolean
		if column + across > cells or row + down > cells then
			return false
		end
		for j = row, row + down - 1 do
			for i = column, column + across - 1 do
				if taken[j * cells + i] then
					return false
				end
			end
		end
		local _, _, _, fits = plane(column, row, across, down)
		return fits
	end
	for row = 0, cells - 1 do
		for column = 0, cells - 1 do
			if taken[row * cells + column] then
				continue
			end
			local across, down = 1, 1
			local wider, deeper = true, true
			while wider or deeper do
				wider = wider and across < largest and free(column, row, across + 1, down)
				if wider then
					across += 1
				end
				deeper = deeper and down < largest and free(column, row, across, down + 1)
				if deeper then
					down += 1
				end
			end
			for j = row, row + down - 1 do
				for i = column, column + across - 1 do
					taken[j * cells + i] = true
				end
			end
			local middle, du, dv = plane(column, row, across, down)
			local right = Vector3.new(step, du, 0)
			local back = Vector3.new(0, dv, step)
			table.insert(slabs, {
				top = CFrame.fromMatrix(
					Vector3.new(
						(column + across / 2) * step - reach,
						middle,
						(row + down / 2) * step - reach
					),
					right.Unit,
					back:Cross(right).Unit
				),
				width = across * right.Magnitude,
				depth = down * back.Magnitude,
			})
		end
	end
	return slabs
end

return Relief
