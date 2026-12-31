--!strict
-- How shells are drawn over rolling ground (presentation/shell_flight.rs). The rules fly
-- them level over a level plane; drawn at a fixed height over the hills they would dip
-- and climb with them, so here each flies straight from its gun to where it will land,
-- and the gun is laid on that line. Where the ground stands in the way the gun is laid
-- higher: at the top of what it hits, or, past a crest, lobbed just over it. Only the
-- picture changes: what a shell hits and when stays the server's.
--
-- Positions and heights are in studs; a line's start and heading lie in the level plane.
local Config = require(script.Parent.Config)
local Relief = require(script.Parent.Relief)

local M = Config.M
local ShellFlight = {}

-- How high over the ground a shell lands, and how much higher it may on a tank, on cover
-- (below its top by the margin) and where it leaves the arena.
local LANDING = 1 * M
ShellFlight.TANK_REACH = 0.5 * M
ShellFlight.OPEN_REACH = 40 * M
local COVER_REACH = 1 * M
local COVER_MARGIN = 0.3 * M
-- How far a shell clears the ground between its gun and its landing, looked at every so
-- far, but for this far from either end.
local CLEARANCE = 0.35 * M
local LOOK_STEP = 1 * M
local LOOK_FROM = 2 * M
-- The steepest (studs up a stud) a gun is raised over the straight line to clear a crest.
-- A shell that would need more dips behind it.
local MOST_LOB = 0.35
-- How fast (slope a stud flown) a guided missile's line bends.
local GUIDED_BEND = 0.03 / M
-- Headings (cosine) this near are one straight flight; a guided missile turns less than
-- the second between frames, a bounce more.
local STRAIGHT = 0.99999
local GUIDED = 0.95

ShellFlight.LANDING = LANDING

-- From `from` high at `start` along the unit `heading` to `to` high `length` on, risen
-- `lob` over the straight line at its middle (under it when negative, which only a guided
-- missile's is).
export type Line = {
	start: Vector3,
	heading: Vector3,
	length: number,
	from: number,
	to: number,
	lob: number,
}

-- How much higher than `LANDING` a shell may land on cover whose top is `top` high.
function ShellFlight.coverReach(top: number): number
	return math.clamp(top - COVER_MARGIN - LANDING, 0, COVER_REACH)
end

-- The line laid from `from` high at `start` to land `length` on, as low as `LANDING` over
-- the ground there and as much as `reach` higher to clear the ground.
function ShellFlight.laid(
	start: Vector3,
	heading: Vector3,
	from: number,
	length: number,
	reach: number
): Line
	length = math.max(length, LOOK_FROM)
	local low = Relief.height(start.X + heading.X * length, start.Z + heading.Z * length) + LANDING
	local clear: { number } = {}
	local to = low
	for s = LOOK_FROM, length - LOOK_FROM, LOOK_STEP do
		local over = Relief.height(start.X + heading.X * s, start.Z + heading.Z * s) + CLEARANCE
		table.insert(clear, over)
		local u = s / length
		to = math.max(to, (over - from * (1 - u)) / u)
	end
	to = math.min(to, low + reach)
	local lob = 0
	for i, over in clear do
		local u = (LOOK_FROM + (i - 1) * LOOK_STEP) / length
		lob = math.max(lob, (over - from - (to - from) * u) / (4 * u * (1 - u)))
	end
	return {
		start = start,
		heading = heading,
		length = length,
		from = from,
		to = to,
		lob = math.min(lob, MOST_LOB * length / 4),
	}
end

function ShellFlight.along(line: Line, at: Vector3): number
	return (at.X - line.start.X) * line.heading.X + (at.Z - line.start.Z) * line.heading.Z
end

-- Studs up a stud, `s` along.
function ShellFlight.slope(line: Line, s: number): number
	local u = math.min(s / line.length, 1)
	return (line.to - line.from + 4 * line.lob * (1 - 2 * u)) / line.length
end

-- The height `s` along; past its end, on along its last slope.
function ShellFlight.height(line: Line, s: number): number
	local u = math.min(s / line.length, 1)
	return line.from
		+ (line.to - line.from) * u
		+ 4 * line.lob * u * (1 - u)
		+ ShellFlight.slope(line, line.length) * math.max(s - line.length, 0)
end

-- What a flight meets first from a place along a velocity: how far on, and how much
-- higher than `LANDING` it may land there.
export type Meet = (at: Vector3, velocity: Vector3) -> (number, number)

-- The line of a shell on `line`, now at `at` with `velocity`: the same while it flies
-- straight on, bent a little toward its landing when `guided`, and a new one from where
-- the old has brought it once it bounced or passed what it was to land on.
function ShellFlight.follow(
	line: Line,
	at: Vector3,
	velocity: Vector3,
	guided: boolean,
	meet: Meet
): Line
	local flat = Vector3.new(velocity.X, 0, velocity.Z)
	if flat.Magnitude < 1e-3 then
		return line
	end
	local heading = flat.Unit
	local straight = heading:Dot(line.heading)
	local s = ShellFlight.along(line, at)
	if straight > STRAIGHT and s <= line.length + LOOK_STEP then
		return line
	end
	local length, reach = meet(at, velocity)
	if not (guided and straight > GUIDED) then
		local from = ShellFlight.height(line, math.clamp(s, 0, line.length))
		return ShellFlight.laid(at, heading, from, length, reach)
	end
	local from = math.max(ShellFlight.height(line, s), Relief.height(at.X, at.Z) + CLEARANCE)
	local wanted = ShellFlight.laid(at, heading, from, length, reach)
	local bend = GUIDED_BEND * math.max(s, 0)
	local old = ShellFlight.slope(line, s)
	local slope = old + math.clamp(ShellFlight.slope(wanted, 0) - old, -bend, bend)
	-- It leaves at that slope and curves evenly down to its landing, so a missile that
	-- turns no more still comes down on what it hits.
	wanted.lob = (slope * wanted.length - (wanted.to - wanted.from)) / 4
	return wanted
end

return ShellFlight
