-- The Scrap Yard's rules (superstress_level.rs): cover that rebuilds in place and debris
-- that lingers. Registers its hooks on the arena; Layout carries its cover and roster.
--
-- Both rules run on the level's own clock, which advances only while a round plays, as
-- the original's run on the simulation's elapsed time.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)

local Arena = require(script.Parent.Parent.Arena)
local Tanks = require(script.Parent.Parent.Tanks)

local M = Config.M

-- Destroyed cover rises again this long after it falls, once no tank stands in the way
-- (the level's `rebuildSeconds` rule overrides it).
local REBUILD_SECONDS = 6
-- Hull half-length plus margin, metres, that must be clear around a footprint before it
-- rebuilds.
local REBUILD_CLEARANCE = 2
-- How long rebuilt cover takes to climb out of the ground. It neither collides nor stops
-- shells until it stands whole on a clear footprint, so it never traps a tank.
local RISE_SECONDS = 0.8

-- Three times the normal debris budget, in fallen parts (the original counts fragments).
local DEBRIS_BUDGET = 240
-- Fallen pieces stay while the yard holds less than this share of its budget.
local DEBRIS_ROOM_FRACTION = 0.75
-- Remaining life held on lingering pieces: once the yard fills, they go this soon after.
local DEBRIS_HOLD_SECONDS = 2

type CoverState = Arena.CoverState

type Rise = {
	model: Model,
	base: CFrame, -- where the model stands once up
	height: number, -- how far below the ground it starts, studs
	startedAt: number,
	up: boolean, -- standing whole, waiting for tanks to clear its footprint
	-- Each part's own collision and query settings, off while it rises.
	parts: { { part: BasePart, canCollide: boolean, canQuery: boolean } },
}

type DebrisGroup = {
	pieces: { BasePart },
	expiresAt: number,
	live: number, -- pieces still lying about, counted each step
}

local Superstress = {}

local clock = 0
-- Keyed by cover record, weakly: a new round's build replaces every record, and stale
-- ones also fail the `Arena.covers[cover.id] == cover` check below.
local fallen: { [CoverState]: number } = setmetatable({}, { __mode = "k" }) :: any
local rising: { [CoverState]: Rise } = setmetatable({}, { __mode = "k" }) :: any
-- Fallen pieces in the order they fell, so the oldest retire first.
local debrisQueue: { DebrisGroup } = {}

local function current(cover: CoverState): boolean
	return Arena.covers[cover.id] == cover
end

-- The cover's box widened by the clearance, square to the world: its centre and half
-- extents in studs. A turned cover takes the box that bounds it.
local function clearance(cover: CoverState): (Vector3, number, number)
	local def = cover.def
	local cos, sin = math.abs(math.cos(def.turn)), math.abs(math.sin(def.turn))
	local halfX = (cos * def.w + sin * def.d) / 2 + REBUILD_CLEARANCE
	local halfZ = (sin * def.w + cos * def.d) / 2 + REBUILD_CLEARANCE
	return Vector3.new(def.x * M, 0, def.z * M), halfX * M, halfZ * M
end

local function within(position: Vector3, centre: Vector3, halfX: number, halfZ: number): boolean
	return math.abs(position.X - centre.X) < halfX and math.abs(position.Z - centre.Z) < halfZ
end

-- Whether a living tank's hull stands where the cover would rise (`footprint_occupied`).
local function footprintOccupied(cover: CoverState): boolean
	local centre, halfX, halfZ = clearance(cover)
	for _, tank in Tanks.list do
		local position = tank.alive and Tanks.position(tank)
		if position and within(position, centre, halfX, halfZ) then
			return true
		end
	end
	return false
end

-- Rebuilt cover clears the pieces lying where it stands: its new walls would otherwise
-- fling them out over the roof once they collide.
local function clearDebris(cover: CoverState)
	local folder = Arena.debrisFolder
	if not folder then
		return
	end
	local centre, halfX, halfZ = clearance(cover)
	for _, piece in folder:GetChildren() do
		if piece:IsA("BasePart") and within(piece.Position, centre, halfX, halfZ) then
			piece:Destroy()
		end
	end
end

-- A house may finish building damage pieces between any two pivots.
local function setDepth(cover: CoverState, base: CFrame, depth: number)
	local offset = Vector3.new(0, -depth, 0)
	cover.riseOffset = offset
	cover.model:PivotTo(base + offset)
end

-- Sink the freshly rebuilt model below the ground, out of the way of tanks and shells.
local function startRise(cover: CoverState)
	local model = cover.model
	local parts = {}
	for _, descendant in model:GetDescendants() do
		if descendant:IsA("BasePart") then
			table.insert(parts, {
				part = descendant,
				canCollide = descendant.CanCollide,
				canQuery = descendant.CanQuery,
			})
			descendant.CanCollide = false
			descendant.CanQuery = false
		end
	end
	local base = model:GetPivot()
	local height = cover.def.h * M
	setDepth(cover, base, height)
	rising[cover] = {
		model = model,
		base = base,
		height = height,
		startedAt = clock,
		up = false,
		parts = parts,
	}
end

-- Bring each destroyed cover back after its delay, waiting while a tank is in the way.
local function rebuildCover()
	local rebuildAfter = Arena.map.rules.rebuildSeconds or REBUILD_SECONDS
	for cover, fellAt in fallen do
		if cover.alive or not current(cover) then
			fallen[cover] = nil
		elseif clock - fellAt >= rebuildAfter and not footprintOccupied(cover) then
			fallen[cover] = nil
			clearDebris(cover)
			Arena.restore(cover)
			if cover.alive then
				startRise(cover)
			end
		end
	end
end

-- Climb each rising cover out of the ground, then make it solid once its footprint is
-- clear: a tank that drove in during the climb only has to drive out again.
local function raiseCover()
	for cover, rise in rising do
		if not current(cover) or not cover.alive or cover.model ~= rise.model then
			rising[cover] = nil
			cover.riseOffset = nil
			continue
		end
		local progress = math.min(1, (clock - rise.startedAt) / RISE_SECONDS)
		if progress < 1 then
			-- Eased out: quick from the ground, settling into place.
			local remaining = (1 - progress) ^ 2
			setDepth(cover, rise.base, rise.height * remaining)
			continue
		end
		if not rise.up then
			rise.up = true
			cover.riseOffset = nil
			rise.model:PivotTo(rise.base)
		end
		if not footprintOccupied(cover) then
			clearDebris(cover)
			for _, entry in rise.parts do
				entry.part.CanCollide = entry.canCollide
				entry.part.CanQuery = entry.canQuery
			end
			rising[cover] = nil
			-- Arena.restore opened this lane while the wall was rising. Bots
			-- may have cached it as empty while a tank held the wall up.
			if Arena.onFootprintChanged then
				Arena.onFootprintChanged(cover)
			end
		end
	end
end

-- A cover blown apart mid-climb: its pieces take back the collision they were built with
-- where the break left them without it (a felled tree's keeps its parts' own), so they
-- land on the ground rather than fall through it.
local function brokeWhileRising(cover: CoverState)
	local rise = rising[cover]
	if not rise then
		return
	end
	rising[cover] = nil
	cover.riseOffset = nil
	for _, entry in rise.parts do
		if entry.part.Parent and not entry.part.CanCollide then
			entry.part.CanCollide = entry.canCollide
		end
	end
	if current(cover) and cover.model == rise.model and Arena.onFootprintChanged then
		Arena.onFootprintChanged(cover)
	end
end

local function retire(group: DebrisGroup)
	for _, piece in group.pieces do
		if piece.Parent then
			piece:Destroy()
		end
	end
end

-- Take a broken cover's pieces from the arena's timer. Tanks drive through debris (its
-- collision group skips theirs), so bots may path through it too.
local function takeDebris(pieces: { BasePart }, lifetime: number)
	for _, piece in pieces do
		local modifier = Instance.new("PathfindingModifier")
		modifier.PassThrough = true
		modifier.Parent = piece
	end
	table.insert(debrisQueue, { pieces = pieces, expiresAt = clock + lifetime, live = #pieces })
end

-- Hold debris just before its end while the budget has room; once destruction fills it,
-- held pieces go within DEBRIS_HOLD_SECONDS, and past the whole budget the oldest go now.
local function lingerDebris()
	-- Count what still lies about: a rebuild, a new round or the world's floor takes
	-- pieces too.
	local count, kept = 0, 0
	for _, group in debrisQueue do
		local live = 0
		for _, piece in group.pieces do
			if piece.Parent then
				live += 1
			end
		end
		if live > 0 then
			group.live = live
			count += live
			kept += 1
			debrisQueue[kept] = group
		end
	end
	for i = #debrisQueue, kept + 1, -1 do
		debrisQueue[i] = nil
	end

	local roomy = count < DEBRIS_BUDGET * DEBRIS_ROOM_FRACTION
	local holdUntil = clock + DEBRIS_HOLD_SECONDS
	local excess = count - DEBRIS_BUDGET
	kept = 0
	for _, group in debrisQueue do
		if roomy and group.expiresAt < holdUntil then
			group.expiresAt = holdUntil
		end
		if excess > 0 or group.expiresAt <= clock then
			excess -= group.live
			retire(group)
		else
			kept += 1
			debrisQueue[kept] = group
		end
	end
	for i = #debrisQueue, kept + 1, -1 do
		debrisQueue[i] = nil
	end
end

Arena.themes.Superstress = {
	onDestroyed = function(cover: CoverState)
		brokeWhileRising(cover)
		fallen[cover] = clock
	end,
	retireDebris = takeDebris,
	step = function(dt: number)
		clock += dt
		rebuildCover()
		raiseCover()
		lingerDebris()
	end,
}

return Superstress
