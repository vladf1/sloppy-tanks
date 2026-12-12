--!strict
-- A drawn chunk can contain several panels or just half a roof sheet. Solve
-- the original frame first, then map the result back to those drawable bodies.
-- See structure.rs stability_with, giving_way_with and tipping_with.
local HouseFrame = {}

type Brace = { any: { number }, all: { number }, via: { { any } } }
type Member = {
	mass: number,
	center: Vector3,
	ground: boolean?,
	footing: boolean?,
	anchor: boolean?,
	stub: boolean?,
	upright: boolean?,
	contacts: { Vector2 }?,
	joints: { number },
	holds: { number },
	seat: number,
	beam: number?,
	braces: { Brace }?,
}
export type Frame = {
	members: { Member },
	firm: number,
	fallBelow: number,
	rise: number,
	margin: number,
	landingSpeed: number,
}
type Set = { [number]: boolean }

local function anyStanding(list: { number }, gone: Set): boolean
	for _, i in list do
		if not gone[i] then
			return true
		end
	end
	return false
end

local function braced(brace: Brace, gone: Set): boolean
	if anyStanding(brace.any, gone) then
		return true
	end
	for _, pair in brace.via do
		if not gone[pair[1]] and anyStanding(pair[2], gone) then
			return true
		end
	end
	for _, i in brace.all do
		if gone[i] then
			return false
		end
	end
	return #brace.all > 0
end

-- Only the firmly seated length of each bearing transfers weight. A beam
-- spanning a gap takes its weaker end, never the stronger end alone.
local function stability(frame: Frame, gone: Set): { number }
	local members = frame.members
	local n = #members
	local firm = table.create(n, false)
	local value = table.create(n, 0)
	local seats = table.create(3 * n, 1)
	local full, left = { 0, 0, 0 }, { 0, 0, 0 }
	for i in members do
		firm[i] = not gone[i]
	end
	-- Losing a seat can only reduce support, bounding the fixed point by
	-- the number of members. Sweep from the ground until no offer improves.
	for _ = 1, n + 1 do
		for i, p in members do
			value[i] = if p.ground and not gone[i] then 1 else 0
			if gone[i] or p.ground then
				continue
			end
			for e = 1, 3 do
				full[e] = 0
				left[e] = 0
			end
			local h = p.holds
			for j = 1, #h, 4 do
				local e, seat = h[j + 2], h[j + 3]
				full[e] += seat
				if firm[h[j]] then
					left[e] += seat
				end
			end
			for e = 1, 3 do
				seats[3 * (i - 1) + e] = if full[e] > 0
					then math.min(1, left[e] / full[e] / p.seat) ^ 2
					else 1
			end
		end
		for _ = 1, n do
			local changed = false
			for i, p in members do
				if gone[i] or value[i] >= 1 then
					continue
				end
				local direct, a, b = 0, 0, 0
				local h = p.holds
				for j = 1, #h, 4 do
					local offer = value[h[j]] * h[j + 1]
					local e = h[j + 2]
					if h[j + 3] > 0 then
						offer *= seats[3 * (i - 1) + e]
					end
					if e == 1 then
						direct = math.max(direct, offer)
					elseif e == 2 then
						a = math.max(a, offer)
					else
						b = math.max(b, offer)
					end
				end
				local ends = math.min(a, b)
				if p.beam then
					ends = math.min(ends, a * b / p.beam)
				end
				local nextValue = math.max(direct, ends)
				if nextValue > value[i] then
					value[i] = nextValue
					changed = true
				end
			end
			if not changed then
				break
			end
		end
		local changed = false
		for i in members do
			if firm[i] and value[i] < frame.firm then
				firm[i] = false
				changed = true
			end
		end
		if not changed then
			break
		end
	end
	return value
end

-- Convex hull of actual ground contacts. A post's area is real, but
-- the required margin increases with the height of the weight above it.
local function edge(hull: { Vector2 }, p: Vector2, start: number)
	while #hull > start do
		local a, b = hull[#hull - 1], hull[#hull]
		if (b - a):Cross(p - a) > 0 then
			break
		end
		table.remove(hull)
	end
	table.insert(hull, p)
end

local function tips(points: { Vector2 }, center: Vector3, frame: Frame): boolean
	table.sort(points, function(a, b)
		return a.X < b.X or (a.X == b.X and a.Y < b.Y)
	end)
	local hull = {}
	for i, p in points do
		if p ~= points[i - 1] then
			edge(hull, p, 1)
		end
	end
	local start = #hull
	for i = #points - 1, 1, -1 do
		if points[i] ~= points[i + 1] then
			edge(hull, points[i], start)
		end
	end
	if #hull < 4 then
		return true
	end
	local margin = frame.margin + frame.rise * math.max(center.Y, 0)
	local load = Vector2.new(center.X, center.Z)
	for i = 1, #hull - 1 do
		local along = hull[i + 1] - hull[i]
		if along:Cross(load - hull[i]) < margin * along.Magnitude then
			return true
		end
	end
	return false
end

local function balance(frame: Frame, gone: Set, more: Set)
	local seen: Set = {}
	local group, contacts = {}, {}
	for start, member in frame.members do
		if seen[start] or gone[start] or member.footing then
			continue
		end
		table.clear(group)
		table.clear(contacts)
		group[1] = start
		seen[start] = true
		local mass, moment = 0, Vector3.zero
		local anchored, wall = false, true
		local cursor = 1
		while cursor <= #group do
			local p = frame.members[group[cursor]]
			cursor += 1
			moment += p.center * p.mass
			mass += p.mass
			if p.anchor then
				anchored = true
			end
			if not p.stub and not p.upright then
				wall = false
			end
			if p.contacts then
				table.move(p.contacts, 1, #p.contacts, #contacts + 1, contacts)
			end
			for _, j in p.joints do
				if not seen[j] and not gone[j] and not frame.members[j].footing then
					seen[j] = true
					table.insert(group, j)
				end
			end
		end
		if anchored or #contacts == 0 or mass == 0 or not tips(contacts, moment / mass, frame) then
			continue
		end
		for _, i in group do
			if not (wall and frame.members[i].stub) then
				more[i] = true
			end
		end
	end
end

function HouseFrame.unsupported(frame: Frame, gone: Set): Set
	local down = table.clone(gone)
	while true do
		local value = stability(frame, down)
		local more: Set = {}
		for i, p in frame.members do
			if down[i] or p.footing then
				continue
			end
			if value[i] < frame.fallBelow then
				more[i] = true
			end
			if p.braces then
				for _, brace in p.braces do
					if not braced(brace, down) then
						more[i] = true
						break
					end
				end
			end
		end
		-- Check balance only after the last disconnected joint gives way.
		if not next(more) then
			balance(frame, down, more)
		end
		if not next(more) then
			return down
		end
		for i in more do
			down[i] = true
		end
	end
end

-- Parts baked into a common mesh cannot separate. Release it when at
-- least half its mass falls, then propagate the loss of its other members.
function HouseFrame.falls(frame: Frame, bodies: { { members: { number } } }, gone: Set): Set
	local removed: Set = {}
	for i in gone do
		if gone[i] then
			for _, j in bodies[i].members do
				removed[j] = true
			end
		end
	end
	local falls: Set = {}
	while true do
		local down = HouseFrame.unsupported(frame, removed)
		local changed = false
		for i, body in bodies do
			if gone[i] or falls[i] then
				continue
			end
			local lost, retained = 0, 0
			for _, j in body.members do
				if down[j] then
					lost += frame.members[j].mass
				else
					retained += frame.members[j].mass
				end
			end
			if lost > 0 and lost >= retained then
				falls[i] = true
				for _, j in body.members do
					if not down[j] then
						changed = true
					end
					removed[j] = true
				end
			end
		end
		if not changed then
			return falls
		end
	end
end

return HouseFrame
