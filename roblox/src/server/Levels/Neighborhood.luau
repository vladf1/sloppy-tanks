-- The Neighborhood (senda_layout.rs, senda_yards.rs, senda_entries.rs, house_layout.rs and
-- the renderer's senda_scenery.rs): Senda Parkway, Neblina/Gaviota and Rumbo paved along
-- their traced centre lines with kerbs, parkways and sidewalks, the turning circles, the
-- driveways, lawns and patios, and the cover drawn as the tract builds it: detached
-- stucco houses with their garages on the street, their entries and rear loggias, block
-- walls, view fences and gates round the lots, the tract's perimeter wall, street lamps,
-- wheelie bins and broadleaf trees.
--
-- Layout carries the level's cover (LevelData); NeighborhoodData carries the scenery the
-- cover does not: the streets, the lots and each house's front and roof. Both are
-- generated from crates/core by roblox/tools/export-levels, in metres.
--
-- Every cover keeps its box as what tanks and shells meet: an invisible "Hitbox" of the
-- box's exact size, the drawing inside or on it neither colliding nor answering queries.
-- The rules' floor is flat; the ground that is seen climbs over it (Relief), and the
-- exported scenery and covers carry its shape. The paving built here is the flat stand-in
-- for that scenery, shown only while the exported meshes are missing.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Data = require(Shared.NeighborhoodData)

local Arena = require(script.Parent.Parent.Arena)

local M = Config.M

local Neighborhood = {}

local function hex(value: number): Color3
	return Color3.fromHex(string.format("%06x", value))
end

-- A cover's paint as the hex the Rust layout gives it, which picks its look.
local function colorKey(color: Color3): string
	return string.lower(color:ToHex())
end

local function darker(color: Color3, amount: number): Color3
	return color:Lerp(Color3.new(0, 0, 0), amount)
end

-- Paving and planting colours (senda_scenery.rs): weathered asphalt, sidewalk and kerb
-- concrete, the warmer broom-finished driveways, the median's bark mulch, the patios'
-- concrete and the greenbelt's gravel; the grasses are the port's own.
local ASPHALT = hex(0x707274)
local SIDEWALK = hex(0xc4bfb3)
local KERB = hex(0xd3cec2)
local DRIVEWAY = hex(0xbdb3a1)
local MULCH = hex(0x6e604e)
local PATIO = hex(0xd2cbbd)
local GRAVEL = hex(0x9d907a)
local GRANITE = hex(0xb4a68c)
local GROUNDCOVER = Color3.fromRGB(112, 124, 76)
local LAWN = Color3.fromRGB(98, 134, 66)
local PARKWAY_GRASS = Color3.fromRGB(106, 130, 70)
local PARK_LAWN = Color3.fromRGB(94, 140, 66)

-- The paint's top surfaces (studs over the floor), lowest first, so each layer covers
-- the one under it where they overlap: a street's asphalt over the sidewalk it crosses,
-- a driveway over the parkway and kerb it cuts.
local TOP = {
	lawn = 0.04,
	patio = 0.07,
	walk = 0.1,
	parkway = 0.13,
	kerb = 0.16,
	driveway = 0.19,
	asphalt = 0.22,
	median = 0.28,
	island = 0.31,
}
local PAINT = 0.1 -- a paint slab's thickness, studs
local KERB_WIDTH = 0.2 -- metres past the asphalt's edge (KERB_WIDTH 0.16 at the level's scale)
-- The longest a bend may stretch a band's segment past its joint (metres), and how far
-- past the arena's edge (metres) the streets are painted before the floor ends.
local LONGEST_JOINT = 4
local PAINTED_REACH = 38

-- Thin parts: drawn, never met.
local function part(props: { [string]: any }, class: string?): BasePart
	local p = Instance.new(class or "Part") :: BasePart
	p.Anchored = true
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Material = Enum.Material.SmoothPlastic
	for key, value in props do
		(p :: any)[key] = value
	end
	return p
end

local function decor(props: { [string]: any }, class: string?): BasePart
	props.CanCollide = false
	props.CanQuery = false
	return part(props, class)
end

local function vertical(): CFrame
	-- Roblox cylinders run along X; stand them up.
	return CFrame.Angles(0, 0, math.pi / 2)
end

-- Ground paint ------------------------------------------------------------------------

local function flat(x: number, z: number, top: number): Vector3
	return Vector3.new(x * M, top - PAINT / 2, z * M)
end

-- A paint slab `width` across and `length` along `along` (both metres), centred at
-- `centre` (studs).
local function slab(
	parent: Instance,
	name: string,
	centre: Vector3,
	along: Vector3,
	width: number,
	length: number,
	color: Color3,
	material: Enum.Material
)
	decor({
		Name = name,
		Size = Vector3.new(width * M, PAINT, length * M),
		CFrame = CFrame.lookAt(centre, centre + along),
		Color = color,
		Material = material,
		CastShadow = false,
		Parent = parent,
	})
end

-- A box of paint from the data, `turn` radians about +y (its own +z along the turn).
local function turnedSlab(
	parent: Instance,
	name: string,
	rect: { x: number, z: number, w: number, d: number, turn: number },
	top: number,
	color: Color3,
	material: Enum.Material
)
	decor({
		Name = name,
		Size = Vector3.new(rect.w * M, PAINT, rect.d * M),
		CFrame = CFrame.new(flat(rect.x, rect.z, top)) * CFrame.Angles(0, rect.turn, 0),
		Color = color,
		Material = material,
		CastShadow = false,
		Parent = parent,
	})
end

local function disc(
	parent: Instance,
	name: string,
	x: number,
	z: number,
	radius: number,
	top: number,
	color: Color3,
	material: Enum.Material
)
	decor({
		Name = name,
		Shape = Enum.PartType.Cylinder,
		Size = Vector3.new(PAINT, radius * 2 * M, radius * 2 * M),
		CFrame = CFrame.new(flat(x, z, top)) * vertical(),
		Color = color,
		Material = material,
		CastShadow = false,
		Parent = parent,
	})
end

-- A flat or sloping triangle `thickness` studs thick through `a`, `b` and `c` (studs),
-- as two wedges split at the foot of the altitude onto its longest side (the usual
-- Roblox method: a wedge's right angle lies at its bottom back edge).
local function triangle(
	parent: Instance,
	name: string,
	a: Vector3,
	b: Vector3,
	c: Vector3,
	thickness: number,
	props: { [string]: any }
)
	local ab, ac, bc = b - a, c - a, c - b
	local abd, acd, bcd = ab:Dot(ab), ac:Dot(ac), bc:Dot(bc)
	if abd > acd and abd > bcd then
		c, a = a, c
	elseif acd > bcd and acd > abd then
		a, b = b, a
	end
	ab, ac, bc = b - a, c - a, c - b
	local normal = ac:Cross(ab)
	if normal.Magnitude < 1e-6 or bc.Magnitude < 1e-6 then
		return
	end
	local right = normal.Unit
	local up = bc:Cross(right).Unit
	local back = bc.Unit
	local height = math.abs(ab:Dot(up))
	for _, half in
		{
			{ depth = math.abs(ab:Dot(back)), at = (a + b) / 2, sign = 1 },
			{ depth = math.abs(ac:Dot(back)), at = (a + c) / 2, sign = -1 },
		}
	do
		if half.depth > 1e-3 and height > 1e-3 then
			local wedge = decor({
				Name = name,
				Size = Vector3.new(thickness, height, half.depth),
				CFrame = CFrame.fromMatrix(half.at, right * half.sign, up, back * half.sign),
			}, "WedgePart")
			for key, value in props do
				(wedge :: any)[key] = value
			end
			wedge.Parent = parent
		end
	end
end

-- A flat quad of paint through four corners in order (metres).
local function quad(
	parent: Instance,
	name: string,
	corners: { { number } },
	top: number,
	color: Color3,
	material: Enum.Material
)
	local p = {}
	for i, corner in corners do
		p[i] = flat(corner[1], corner[2], top)
	end
	local look = { Color = color, Material = material, CastShadow = false }
	triangle(parent, name, p[1], p[2], p[3], PAINT, look)
	triangle(parent, name, p[1], p[3], p[4], PAINT, look)
end

-- How far (metres) a band `reach` from its line must run on past joint `k` to close the
-- outside of the bend there.
local function jointReach(points: { { number } }, k: number, reach: number): number
	if k <= 1 or k >= #points then
		return 0
	end
	local before = Vector3.new(points[k][1] - points[k - 1][1], 0, points[k][2] - points[k - 1][2])
	local after = Vector3.new(points[k + 1][1] - points[k][1], 0, points[k + 1][2] - points[k][2])
	local cos = math.clamp(before.Unit:Dot(after.Unit), -1, 1)
	return math.min(reach * math.tan(math.acos(cos) / 2), LONGEST_JOINT)
end

-- A strip along a centre line between offsets `from` and `to` (metres, positive to the
-- line's left, senda_layout.rs `left`), one slab a segment, each run on past its joints
-- far enough to close the bends. Segments past `limit` (metres from the middle) are left
-- out, where the floor ends.
local function band(
	parent: Instance,
	name: string,
	points: { { number } },
	from: number,
	to: number,
	top: number,
	color: Color3,
	material: Enum.Material,
	limit: number
)
	local reach = math.max(math.abs(from), math.abs(to))
	for k = 1, #points - 1 do
		local a, b = points[k], points[k + 1]
		local span = Vector3.new(b[1] - a[1], 0, b[2] - a[2])
		local middle = Vector3.new((a[1] + b[1]) / 2, 0, (a[2] + b[2]) / 2)
		if span.Magnitude < 1e-3 or math.max(math.abs(middle.X), math.abs(middle.Z)) > limit then
			continue
		end
		local along = span.Unit
		local left = Vector3.new(along.Z, 0, -along.X)
		local before, after = jointReach(points, k, reach), jointReach(points, k + 1, reach)
		local centre = middle + along * ((after - before) / 2) + left * ((from + to) / 2)
		slab(
			parent,
			name,
			flat(centre.X, centre.Z, top),
			along,
			math.abs(to - from),
			span.Magnitude + before + after,
			color,
			material
		)
	end
end

-- Each street from the outside in: its sidewalks (on Senda Parkway's south side the wide
-- path), the parkway strips, the kerbs and the asphalt.
local function paintStreets(parent: Instance, limit: number)
	for _, street in Data.streets do
		local half = street.half
		local leftStrip = half + street.left.parkway
		local rightStrip = half + street.right.parkway
		local layers = {
			{
				"Sidewalk",
				leftStrip + street.left.walk,
				rightStrip + street.right.walk,
				TOP.walk,
				SIDEWALK,
				Enum.Material.Pavement,
			},
			{ "Parkway", leftStrip, rightStrip, TOP.parkway, PARKWAY_GRASS, Enum.Material.Grass },
			{
				"Kerb",
				half + KERB_WIDTH,
				half + KERB_WIDTH,
				TOP.kerb,
				KERB,
				Enum.Material.Concrete,
			},
			{ "Asphalt", half, half, TOP.asphalt, ASPHALT, Enum.Material.Asphalt },
		}
		for _, layer in layers do
			band(
				parent,
				layer[1],
				street.points,
				-layer[3],
				layer[2],
				layer[4],
				layer[5],
				layer[6],
				limit
			)
		end
	end
end

-- The turning circles: sidewalk, parkway, kerb and asphalt rings round a kerbed,
-- planted island.
local function paintCulDeSacs(parent: Instance)
	for _, circle in Data.culDeSacs do
		local x, z, r = circle.x, circle.z, circle.radius
		disc(parent, "Sidewalk", x, z, r + circle.walk, TOP.walk, SIDEWALK, Enum.Material.Pavement)
		disc(
			parent,
			"Parkway",
			x,
			z,
			r + circle.walk / 2,
			TOP.parkway,
			PARKWAY_GRASS,
			Enum.Material.Grass
		)
		disc(parent, "Kerb", x, z, r + KERB_WIDTH, TOP.kerb, KERB, Enum.Material.Concrete)
		disc(parent, "Asphalt", x, z, r, TOP.asphalt, ASPHALT, Enum.Material.Asphalt)
		disc(
			parent,
			"IslandKerb",
			x,
			z,
			circle.island + KERB_WIDTH,
			TOP.median,
			KERB,
			Enum.Material.Concrete
		)
		disc(parent, "Island", x, z, circle.island, TOP.island, MULCH, Enum.Material.Ground)
	end
end

-- Senda Parkway's kerbed, planted median, open across Neblina's mouth, and the splitter
-- island in that mouth.
local function paintMedian(parent: Instance, limit: number)
	local half = Data.median.half
	for _, run in Data.median.runs do
		band(
			parent,
			"MedianKerb",
			run,
			-half,
			half,
			TOP.median,
			KERB,
			Enum.Material.Concrete,
			limit
		)
		band(
			parent,
			"Median",
			run,
			-(half - KERB_WIDTH),
			half - KERB_WIDTH,
			TOP.island,
			MULCH,
			Enum.Material.Ground,
			limit
		)
	end
	local splitter = Data.splitter
	band(
		parent,
		"Splitter",
		{ splitter.from, splitter.to },
		-splitter.width / 2,
		splitter.width / 2,
		TOP.median,
		KERB,
		Enum.Material.Concrete,
		limit
	)
end

-- Each lot's lawn (under its house) and back-yard patio, and each house's driveway and
-- front walk.
local function paintLots(parent: Instance)
	for _, lot in Data.lots do
		quad(parent, "Lawn", lot.lawn, TOP.lawn, LAWN, Enum.Material.Grass)
		quad(parent, "Patio", lot.patio, TOP.patio, PATIO, Enum.Material.Pavement)
	end
	for _, house in Data.houses do
		turnedSlab(
			parent,
			"Driveway",
			house.driveway,
			TOP.driveway,
			DRIVEWAY,
			Enum.Material.Concrete
		)
		turnedSlab(parent, "FrontWalk", house.walk, TOP.driveway, SIDEWALK, Enum.Material.Pavement)
	end
end

-- The greenbelt's gravel swale between the back walls, the paseo's walk through
-- Neblina's west row and the little lawn park at Neblina's bend.
local GREENBELT_PATH = 1.5 -- metres across
local PASEO_WALK = 0.4 -- of the paseo's width between its walls
local PARK_RADIUS = 5 -- metres
local function paintOpenGround(parent: Instance, limit: number)
	band(
		parent,
		"Swale",
		Data.greenbelt,
		-GREENBELT_PATH / 2,
		GREENBELT_PATH / 2,
		TOP.patio,
		GRAVEL,
		Enum.Material.Pebble,
		limit
	)
	for _, paseo in Data.paseos do
		local walk = paseo.width * PASEO_WALK
		band(
			parent,
			"Paseo",
			{ paseo.from, paseo.to },
			-walk / 2,
			walk / 2,
			TOP.patio,
			GRANITE,
			Enum.Material.Pavement,
			limit
		)
	end
	local park = Data.park
	disc(parent, "Park", park[1], park[2], PARK_RADIUS, TOP.lawn, PARK_LAWN, Enum.Material.Grass)
	disc(
		parent,
		"ParkPlaza",
		park[1],
		park[2],
		PARK_RADIUS * 0.3,
		TOP.patio,
		GRANITE,
		Enum.Material.Pavement
	)
end

local function ground(parent: Instance, map: any): (Color3, Enum.Material)
	local folder = Instance.new("Folder")
	folder.Name = "Neighborhood"
	local limit = map.half + PAINTED_REACH
	paintLots(folder)
	paintStreets(folder, limit)
	paintCulDeSacs(folder)
	paintMedian(folder, limit)
	paintOpenGround(folder, limit)
	folder.Parent = parent
	return GROUNDCOVER, Enum.Material.Grass
end

-- Cover ------------------------------------------------------------------------------

-- The cover's box as what tanks and shells meet.
local function hitbox(def: any, model: Model, at: Vector3)
	part({
		Name = "Hitbox",
		Size = Vector3.new(def.w * M, def.h * M, def.d * M),
		CFrame = CFrame.new(at + Vector3.new(0, def.h * M / 2, 0)),
		Transparency = 1,
		CastShadow = false,
		Parent = model,
	})
end

-- A frame inside a cover box, square to it: `front` the box axis its street (or house)
-- side faces and `across` its front seen from there, with the box's half sizes along
-- them in studs.
type Frame = {
	at: Vector3,
	front: Vector3,
	across: Vector3,
	halfFront: number,
	halfAcross: number,
}

local function frameOf(def: any, at: Vector3, front: Vector3): Frame
	local alongX = math.abs(front.X) > 0.5
	return {
		at = at,
		front = front,
		across = Vector3.new(-front.Z, 0, front.X),
		halfFront = (if alongX then def.w else def.d) * M / 2,
		halfAcross = (if alongX then def.d else def.w) * M / 2,
	}
end

-- A point in the frame, studs: `a` across, `y` up, `f` toward the front.
local function spot(frame: Frame, a: number, y: number, f: number): Vector3
	return frame.at + frame.across * a + Vector3.new(0, y, 0) + frame.front * f
end

-- A size square to the frame, studs: `a` across, `y` tall, `f` toward the front.
local function sized(frame: Frame, a: number, y: number, f: number): Vector3
	if math.abs(frame.front.X) > 0.5 then
		return Vector3.new(f, y, a)
	end
	return Vector3.new(a, y, f)
end

local function block(
	model: Model,
	name: string,
	centre: Vector3,
	size: Vector3,
	color: Color3,
	material: Enum.Material
): BasePart
	return decor({
		Name = name,
		Size = size,
		CFrame = CFrame.new(centre),
		Color = color,
		Material = material,
		Parent = model,
	})
end

-- A flat panel on the front (`side` 1) or back (-1) wall, `a` across, its middle `y` up.
local function facePanel(
	model: Model,
	frame: Frame,
	name: string,
	side: number,
	a: number,
	y: number,
	width: number,
	height: number,
	color: Color3,
	material: Enum.Material
)
	block(
		model,
		name,
		spot(frame, a, y, side * (frame.halfFront + 0.05)),
		sized(frame, width, height, 0.1),
		color,
		material
	)
end

-- A panel on the side wall `side` across (1 or -1), `f` toward the front.
local function sidePanel(
	model: Model,
	frame: Frame,
	name: string,
	side: number,
	f: number,
	y: number,
	width: number,
	height: number,
	color: Color3,
	material: Enum.Material
)
	block(
		model,
		name,
		spot(frame, side * (frame.halfAcross + 0.05), y, f),
		sized(frame, 0.1, height, width),
		color,
		material
	)
end

-- A hip roof over the frame's middle: eaves `halfAcross` by `halfFront` (studs) at
-- `eaveY`, its ridge `ridgeHalf` either side of the middle at `ridgeY`, running toward
-- the front or across it. Four slopes, the long ones split in two triangles.
local ROOF_THICKNESS = 0.15 * M
local function hipRoof(
	model: Model,
	frame: Frame,
	halfAcross: number,
	halfFront: number,
	eaveY: number,
	ridgeY: number,
	ridgeHalf: number,
	ridgeAlongFront: boolean,
	look: { [string]: any }
)
	local along, span, long, short = frame.across, frame.front, halfAcross, halfFront
	if ridgeAlongFront then
		along, span, long, short = frame.front, frame.across, halfFront, halfAcross
	end
	local r = math.clamp(ridgeHalf, 0, long * 0.9)
	local base = frame.at + Vector3.new(0, eaveY, 0)
	local function eave(i: number, j: number): Vector3
		return base + along * (i * long) + span * (j * short)
	end
	local top = frame.at + Vector3.new(0, ridgeY, 0)
	local near, far = top - along * r, top + along * r
	for _, j in { -1, 1 } do
		triangle(model, "Roof", eave(-1, j), eave(1, j), far, ROOF_THICKNESS, look)
		if r > 1e-3 then
			triangle(model, "Roof", eave(-1, j), far, near, ROOF_THICKNESS, look)
		end
	end
	triangle(model, "Roof", eave(1, -1), eave(1, 1), far, ROOF_THICKNESS, look)
	triangle(model, "Roof", eave(-1, -1), eave(-1, 1), near, ROOF_THICKNESS, look)
end

-- A shed roof sloping from `high` to `low` (studs), `width` across.
local function shedRoof(
	model: Model,
	high: Vector3,
	low: Vector3,
	width: number,
	look: { [string]: any }
)
	local centre = (high + low) / 2
	local roof = decor({
		Name = "Roof",
		Size = Vector3.new(width, ROOF_THICKNESS, (high - low).Magnitude),
		CFrame = CFrame.lookAt(centre, low),
		Parent = model,
	})
	for key, value in look do
		(roof :: any)[key] = value
	end
end

-- House styles: a plan's style picks its paints (house_layout.rs SENDA_STYLES) and its
-- exterior (`style_design`: three plans, each in Spanish, Craftsman and Monterey).
type Style = { siding: number, trim: number, accent: number, roof: number, tile: boolean }

local function styleOf(def: any): Style
	local index = if def.plan then def.plan.style else 0
	return Data.styles[index] or Data.styles[0]
end

local function isCraftsman(def: any): boolean
	local index = if def.plan then def.plan.style else 0
	return (index // 3) % 3 == 1
end

local function roofLook(style: Style): { [string]: any }
	return {
		Color = hex(style.roof),
		-- Clay barrel tile, or the flat concrete tile of the rest of the tract.
		Material = if style.tile then Enum.Material.ClayRoofTiles else Enum.Material.RoofShingles,
	}
end

-- The house a cover stands for in NeighborhoodData: the one standing where it does.
local HOUSE_MATCH = 0.1 -- metres
local function houseRecord(def: any): any
	for _, house in Data.houses do
		if math.abs(house.x - def.x) < HOUSE_MATCH and math.abs(house.z - def.z) < HOUSE_MATCH then
			return house
		end
	end
	return nil
end

local GLASS = hex(0x3d4a55)
local STAINED_WOOD = hex(0x7a5a40)
-- Sizes in metres at the level's scale: a storey, the garage door's height, a front
-- door, an upper window and its board shutters (the tract's at the tank's scale).
local STOREY = 2
local GARAGE_DOOR_HEIGHT = 1.75
local DOOR = Vector2.new(0.9, 1.75)
local WINDOW = Vector2.new(0.95, 0.85)
local WIDE_WINDOW = 1.7
local SHUTTER = 0.4

-- A framed window on the front: trim round dark glass, board shutters either side.
local function frontWindow(
	model: Model,
	frame: Frame,
	a: number,
	y: number,
	width: number,
	style: Style
)
	local f = frame.halfFront
	block(
		model,
		"WindowTrim",
		spot(frame, a, y, f + 0.05),
		sized(frame, width + 0.15 * M, (WINDOW.Y + 0.15) * M, 0.1),
		hex(style.trim),
		Enum.Material.SmoothPlastic
	)
	block(
		model,
		"Window",
		spot(frame, a, y, f + 0.12),
		sized(frame, width, WINDOW.Y * M, 0.1),
		GLASS,
		Enum.Material.Glass
	)
	for _, side in { -1, 1 } do
		block(
			model,
			"Shutter",
			spot(frame, a + side * (width / 2 + (SHUTTER / 2 + 0.1) * M), y, f + 0.1),
			sized(frame, SHUTTER * M, WINDOW.Y * M, 0.1),
			hex(style.accent),
			Enum.Material.WoodPlanks
		)
	end
end

-- A detached two-storey stucco house drawn to its cover box: walls to the eaves in its
-- siding, a hip roof in its tile, the two-car garage door and the front door where its
-- plan puts them across the front, upper windows over them, and a few on the back and
-- sides.
local function buildHouse(def: any, model: Model, at: Vector3)
	hitbox(def, model, at)
	local record = houseRecord(def)
	local style = styleOf(def)
	local front = if record
		then Vector3.new(record.front[1], 0, record.front[2])
		else Vector3.new(0, 0, 1)
	local frame = frameOf(def, at, front)
	local hA, hF = frame.halfAcross, frame.halfFront
	local wall = (if record then record.wall else def.h * 0.7) * M
	local siding = def.color
	block(
		model,
		"Walls",
		spot(frame, 0, wall / 2, 0),
		sized(frame, hA * 2, wall, hF * 2),
		siding,
		Enum.Material.Plaster
	)
	-- A trim fascia round the wall top, under the eaves.
	block(
		model,
		"Fascia",
		spot(frame, 0, wall - 0.1 * M, 0),
		sized(frame, hA * 2 + 0.1, 0.2 * M, hF * 2 + 0.1),
		hex(style.trim),
		Enum.Material.SmoothPlastic
	)

	-- The garage door and front door across the front, kept inside the wall's ends.
	local garageWidth = math.min((if record then record.garageWidth else 3.25) * M, hA * 1.2)
	local garage = math.clamp(
		(if record then record.garage else hA / M * 0.45) * M,
		-hA + garageWidth / 2,
		hA - garageWidth / 2
	)
	local door = math.clamp(
		(if record then record.door else -hA / M * 0.45) * M,
		-hA + DOOR.X * M,
		hA - DOOR.X * M
	)
	local doorHeight = GARAGE_DOOR_HEIGHT * M
	local garageColor = if isCraftsman(def) then STAINED_WOOD else hex(style.trim)
	facePanel(
		model,
		frame,
		"GarageDoor",
		1,
		garage,
		doorHeight / 2,
		garageWidth,
		doorHeight,
		garageColor,
		Enum.Material.SmoothPlastic
	)
	-- The sectional door's panel joints.
	for _, share in { 1 / 3, 2 / 3 } do
		block(
			model,
			"GarageJoint",
			spot(frame, garage, doorHeight * share, hF + 0.12),
			sized(frame, garageWidth, 0.05 * M, 0.05),
			darker(garageColor, 0.25),
			Enum.Material.SmoothPlastic
		)
	end
	facePanel(
		model,
		frame,
		"Door",
		1,
		door,
		DOOR.Y * M / 2,
		DOOR.X * M,
		DOOR.Y * M,
		hex(style.accent),
		Enum.Material.Wood
	)

	-- Upper windows: a wide one over the garage, a shuttered one over the entry.
	local upper = (STOREY + (wall / M - STOREY) * 0.45) * M
	frontWindow(model, frame, garage, upper, math.min(WIDE_WINDOW * M, garageWidth * 0.8), style)
	frontWindow(model, frame, door, upper, WINDOW.X * M, style)
	-- The back: two upper windows and a slider onto the patio; one upper window a side.
	for _, a in { -0.5, 0.5 } do
		facePanel(
			model,
			frame,
			"Window",
			-1,
			a * hA,
			upper,
			WINDOW.X * M,
			WINDOW.Y * M,
			GLASS,
			Enum.Material.Glass
		)
	end
	facePanel(model, frame, "Slider", -1, 0, 1.0 * M, 1.6 * M, 1.6 * M, GLASS, Enum.Material.Glass)
	for _, side in { -1, 1 } do
		sidePanel(
			model,
			frame,
			"Window",
			side,
			0,
			upper,
			WINDOW.X * M,
			WINDOW.Y * M,
			GLASS,
			Enum.Material.Glass
		)
	end

	-- The hip roof from the eaves to the ridge, overhanging the walls.
	local overhang = (if record then record.overhang else 0.375) * M
	local eave = (if record then record.eave else def.h * 0.68) * M
	local ridgeAlongFront = if record then record.ridgeAlongFront else hF > hA
	local long = if ridgeAlongFront then hF else hA
	local short = if ridgeAlongFront then hA else hF
	local ridgeHalf = if record then record.ridgeHalf * M else math.max(long - short, 0)
	hipRoof(
		model,
		frame,
		hA + overhang,
		hF + overhang,
		eave,
		def.h * M,
		ridgeHalf,
		ridgeAlongFront,
		roofLook(style)
	)
end

-- Lots' walls (senda_yards.rs `WallLook`, picked by the cover's colour) and the tract's
-- perimeter (senda_layout.rs `boundary_cover`).
local YARD_WALL = hex(0x8f7762)
local PERIMETER_BLOCK = hex(0x5e4a3c)
local SENDA_WALL = hex(0xc8b28c)
local SENDA_FENCE = "2b2d2f" -- the view fence along the bank and the hillside
local VIEW_BASE = 0.35 -- of a view fence's height, the block base under its railing
local CAP = 0.08 -- metres: the block walls' cap course
local PIER = 0.35 -- metres: a gate's block piers

-- A wall's own frame along its longer side.
local function runOf(def: any): (Vector3, number, number)
	if def.w >= def.d then
		return Vector3.new(1, 0, 0), def.w * M, def.d * M
	end
	return Vector3.new(0, 0, 1), def.d * M, def.w * M
end

local function runSize(
	direction: Vector3,
	length: number,
	height: number,
	thickness: number
): Vector3
	if direction.X > 0.5 then
		return Vector3.new(length, height, thickness)
	end
	return Vector3.new(thickness, height, length)
end

-- A split-face block wall: the box itself, under a slightly proud cap.
local function blockWall(def: any, model: Model, at: Vector3, color: Color3)
	local direction, length, thickness = runOf(def)
	local h = def.h * M
	part({
		Name = "Wall",
		Size = runSize(direction, length, h, thickness),
		CFrame = CFrame.new(at + Vector3.new(0, h / 2, 0)),
		Color = color,
		Material = Enum.Material.Brick,
		Parent = model,
	})
	decor({
		Name = "Cap",
		Size = runSize(direction, length, CAP * M, thickness + 0.1 * M),
		CFrame = CFrame.new(at + Vector3.new(0, h + CAP * M / 2, 0)),
		Color = darker(color, 0.12),
		Material = Enum.Material.Concrete,
		Parent = model,
	})
end

-- A black tubular steel view fence on a low block base: the base, a top rail, end posts
-- and the pickets drawn as one dark see-through panel.
local function viewFence(
	model: Model,
	centre: Vector3,
	direction: Vector3,
	length: number,
	thickness: number,
	h: number,
	steel: Color3,
	base: Color3
)
	local baseHeight = h * VIEW_BASE
	decor({
		Name = "Base",
		Size = runSize(direction, length, baseHeight, thickness),
		CFrame = CFrame.new(centre + Vector3.new(0, baseHeight / 2, 0)),
		Color = base,
		Material = Enum.Material.Brick,
		Parent = model,
	})
	decor({
		Name = "Rail",
		Size = runSize(direction, length, 0.06 * M, 0.06 * M),
		CFrame = CFrame.new(centre + Vector3.new(0, h - 0.03 * M, 0)),
		Color = steel,
		Material = Enum.Material.Metal,
		Parent = model,
	})
	decor({
		Name = "Pickets",
		Size = runSize(direction, length, h - baseHeight, 0.03 * M),
		CFrame = CFrame.new(centre + Vector3.new(0, (h + baseHeight) / 2, 0)),
		Color = steel,
		Material = Enum.Material.Metal,
		Transparency = 0.55,
		CastShadow = false,
		Parent = model,
	})
	for _, side in { -1, 1 } do
		decor({
			Name = "Post",
			Size = Vector3.new(0.08 * M, h - baseHeight, 0.08 * M),
			CFrame = CFrame.new(
				centre
					+ direction * (side * (length / 2 - 0.04 * M))
					+ Vector3.new(0, (h + baseHeight) / 2, 0)
			),
			Color = steel,
			Material = Enum.Material.Metal,
			Parent = model,
		})
	end
end

-- A gate return: stained boards between two block piers.
local function gate(def: any, model: Model, at: Vector3)
	hitbox(def, model, at)
	local direction, length, thickness = runOf(def)
	local h = def.h * M
	local pier = math.min(PIER * M, length / 3)
	for _, side in { -1, 1 } do
		decor({
			Name = "Pier",
			Size = runSize(direction, pier, h + CAP * M, thickness + 0.05 * M),
			CFrame = CFrame.new(
				at + direction * (side * (length - pier) / 2) + Vector3.new(0, (h + CAP * M) / 2, 0)
			),
			Color = YARD_WALL,
			Material = Enum.Material.Brick,
			Parent = model,
		})
	end
	decor({
		Name = "Boards",
		Size = runSize(direction, length - pier * 2, h * 0.92, thickness * 0.5),
		CFrame = CFrame.new(at + Vector3.new(0, h * 0.46 + 0.05 * M, 0)),
		Color = def.color,
		Material = Enum.Material.WoodPlanks,
		Parent = model,
	})
end

local function yardView(def: any, model: Model, at: Vector3)
	hitbox(def, model, at)
	local direction, length, thickness = runOf(def)
	viewFence(model, at, direction, length, thickness, def.h * M, def.color, YARD_WALL)
end

-- The tract's perimeter: a run of its wall drawn on the inside face of its cover box
-- (senda_layout.rs `WallFace`, carried in the plan: its style holds how far the box runs
-- past each end of the run in 0.3 m design steps and whether it lies along x, its garage
-- side which side the level is on). The rest of the box is open ground a tank still
-- meets, so no tank squeezes past a joint.
local WALL_REACH_STEP = 0.3 * 1.25 -- metres at the level's scale
local WALL_THICKNESS = 0.2 * 1.25
local function perimeter(def: any, model: Model, at: Vector3)
	hitbox(def, model, at)
	local plan = def.plan or { style = if def.w >= def.d then 64 else 0, garage = "Right" }
	local alongX = bit32.band(plan.style, 64) ~= 0
	local inside = if plan.garage == "Right" then 1 else -1
	local reaches = {
		bit32.band(plan.style, 7) * WALL_REACH_STEP,
		bit32.band(bit32.rshift(plan.style, 3), 7) * WALL_REACH_STEP,
	}
	local direction = if alongX then Vector3.new(1, 0, 0) else Vector3.new(0, 0, 1)
	local across = if alongX then Vector3.new(0, 0, 1) else Vector3.new(1, 0, 0)
	local length = (if alongX then def.w else def.d) * M
	local thickness = (if alongX then def.d else def.w) * M
	-- From end to end of the run, closing an outer corner by the wall's own thickness.
	local function closed(reach: number): number
		return if reach > 0 then reach - WALL_THICKNESS else 0
	end
	local from = -length / 2 + closed(reaches[1]) * M
	local to = length / 2 - closed(reaches[2]) * M
	local wallThickness = WALL_THICKNESS * M
	local centre = at
		+ direction * ((from + to) / 2)
		+ across * (inside * (thickness - wallThickness) / 2)
	local h = def.h * M
	if colorKey(def.color) == SENDA_FENCE then
		viewFence(model, centre, direction, to - from, wallThickness, h, def.color, SENDA_WALL)
		return
	end
	decor({
		Name = "Wall",
		Size = runSize(direction, to - from, h, wallThickness),
		CFrame = CFrame.new(centre + Vector3.new(0, h / 2, 0)),
		Color = def.color,
		Material = Enum.Material.Brick,
		Parent = model,
	})
	decor({
		Name = "Cap",
		Size = runSize(direction, to - from, CAP * M, wallThickness + 0.1 * M),
		CFrame = CFrame.new(centre + Vector3.new(0, h + CAP * M / 2, 0)),
		Color = darker(def.color, 0.12),
		Material = Enum.Material.Concrete,
		Parent = model,
	})
end

-- The single-storey entry before a house (senda_entries.rs): a stucco room under a shed
-- roof of the house's tile, the door and a window on its street face. Its box's +z faces
-- the street.
local ENTRY_ROOM = 0.68 -- of its height, the room's walls under the roof
local function entry(def: any, model: Model, at: Vector3)
	hitbox(def, model, at)
	local style = styleOf(def)
	local frame = frameOf(def, at, Vector3.new(0, 0, 1))
	local h = def.h * M
	local room = h * ENTRY_ROOM
	block(
		model,
		"Room",
		spot(frame, 0, room / 2, 0),
		sized(frame, frame.halfAcross * 2, room, frame.halfFront * 2),
		hex(style.siding),
		Enum.Material.Plaster
	)
	local overhang = 0.25 * M
	shedRoof(
		model,
		spot(frame, 0, h, -frame.halfFront),
		spot(frame, 0, room, frame.halfFront + overhang),
		frame.halfAcross * 2 + overhang * 2,
		roofLook(style)
	)
	-- The door stays under the roof's low edge.
	local doorAt = frame.halfAcross * 0.45
	local doorHeight = math.min(DOOR.Y * M, room * 0.88)
	facePanel(
		model,
		frame,
		"Door",
		1,
		doorAt,
		doorHeight / 2,
		DOOR.X * M,
		doorHeight,
		hex(style.accent),
		Enum.Material.Wood
	)
	facePanel(
		model,
		frame,
		"Window",
		1,
		-frame.halfAcross * 0.35,
		room * 0.55,
		WINDOW.X * M,
		WINDOW.Y * M,
		GLASS,
		Enum.Material.Glass
	)
end

-- A rear loggia (senda_yards.rs): stucco columns along its outer edge carrying a beam and
-- a shed roof of the house's tile that rises to the house's back wall. Its box's +z
-- points at the house.
local LOGGIA_LOW = 1.75 / 2.3 -- the outer beam's height over the box's (PATIO_ROOF)
local COLUMN = 0.3 * 1.25
local function loggia(def: any, model: Model, at: Vector3)
	hitbox(def, model, at)
	local style = styleOf(def)
	local frame = frameOf(def, at, Vector3.new(0, 0, -1))
	local h = def.h * M
	local low = h * LOGGIA_LOW
	local column = COLUMN * M
	local f = frame.halfFront - column / 2
	local columns = if frame.halfAcross * 2 > 3 * M then { -1, 0, 1 } else { -1, 1 }
	for _, a in columns do
		block(
			model,
			"Column",
			spot(frame, a * (frame.halfAcross - column / 2), low / 2, f),
			sized(frame, column, low, column),
			hex(style.siding),
			Enum.Material.Plaster
		)
	end
	block(
		model,
		"Beam",
		spot(frame, 0, low - column / 2, f),
		sized(frame, frame.halfAcross * 2, column, column),
		hex(style.trim),
		Enum.Material.Plaster
	)
	shedRoof(
		model,
		spot(frame, 0, h, -frame.halfFront),
		spot(frame, 0, low, frame.halfFront + 0.2 * M),
		frame.halfAcross * 2 + 0.3 * M,
		roofLook(style)
	)
end

-- A slatted timber pergola over a patio: four posts, two beams and the slats across.
local PERGOLA_SLATS = 5
local function pergola(def: any, model: Model, at: Vector3)
	hitbox(def, model, at)
	local w, d, h = def.w * M, def.d * M, def.h * M
	local post = 0.15 * M
	local wood = { Color = def.color, Material = Enum.Material.Wood, Parent = model }
	local function timber(name: string, size: Vector3, centre: Vector3)
		local piece = decor({ Name = name, Size = size, CFrame = CFrame.new(centre) })
		for key, value in wood do
			(piece :: any)[key] = value
		end
	end
	-- The beams run across the box's x on the posts; the slats lie over them along z.
	for _, sz in { -1, 1 } do
		for _, sx in { -1, 1 } do
			timber(
				"Post",
				Vector3.new(post, h, post),
				at + Vector3.new(sx * (w / 2 - post), h / 2, sz * (d / 2 - post))
			)
		end
		timber(
			"Beam",
			Vector3.new(w, post, post),
			at + Vector3.new(0, h - post * 1.5, sz * (d / 2 - post))
		)
	end
	for k = 1, PERGOLA_SLATS do
		local x = -w / 2 + w * (k - 0.5) / PERGOLA_SLATS
		timber(
			"Slat",
			Vector3.new(0.08 * M, post * 0.7, d + 0.3 * M),
			at + Vector3.new(x, h - post * 0.35, 0)
		)
	end
end

-- A street lamp (senda_layout.rs): a dark green pole with a lantern in white glass; the
-- Parkway's tall ones carry theirs higher.
local LAMP_GLASS = hex(0xf2eee2)
local function lamp(def: any, model: Model, at: Vector3)
	hitbox(def, model, at)
	local h = def.h * M
	local lantern = 0.45 * M
	decor({
		Name = "Pole",
		Shape = Enum.PartType.Cylinder,
		Size = Vector3.new(h - lantern, 0.16 * M, 0.16 * M),
		CFrame = CFrame.new(at + Vector3.new(0, (h - lantern) / 2, 0)) * vertical(),
		Color = def.color,
		Material = Enum.Material.Metal,
		Parent = model,
	})
	decor({
		Name = "Lantern",
		Size = Vector3.new(lantern * 0.7, lantern * 0.8, lantern * 0.7),
		CFrame = CFrame.new(at + Vector3.new(0, h - lantern * 0.55, 0)),
		Color = LAMP_GLASS,
		Material = Enum.Material.Glass,
		Parent = model,
	})
	decor({
		Name = "Cap",
		Size = Vector3.new(lantern, lantern * 0.2, lantern),
		CFrame = CFrame.new(at + Vector3.new(0, h - lantern * 0.1, 0)),
		Color = def.color,
		Material = Enum.Material.Metal,
		Parent = model,
	})
end

-- Concrete cover by its colour: the lots' walls, the entries, loggias and pergola, and
-- the street lamps.
local concreteLooks: { [string]: (def: any, model: Model, at: Vector3) -> () } = {
	["8f7762"] = function(def, model, at)
		blockWall(def, model, at, YARD_WALL)
	end,
	["5e4a3c"] = function(def, model, at)
		blockWall(def, model, at, PERIMETER_BLOCK)
	end,
	["23262a"] = yardView,
	["6b5442"] = gate,
	["d3bf9d"] = entry,
	["d9c9a7"] = loggia,
	["8a6c50"] = pergola,
	["2a3a2e"] = lamp,
	["2a3a2f"] = lamp,
}

local function concrete(def: any, model: Model, at: Vector3)
	local look = concreteLooks[colorKey(def.color)]
	if look then
		look(def, model, at)
	else
		blockWall(def, model, at, def.color)
	end
end

-- A wheelie bin out for collection (senda_layout.rs `trash_bins`): its body, a darker
-- lid whose lip faces the street (+z) and two wheels at the back. A drum still: it blows.
local function bin(def: any, model: Model, at: Vector3)
	hitbox(def, model, at)
	local w, d, h = def.w * M, def.d * M, def.h * M
	local lid = h * 0.08
	decor({
		Name = "Bin",
		Size = Vector3.new(w * 0.94, h - lid, d * 0.94),
		CFrame = CFrame.new(at + Vector3.new(0, (h - lid) / 2, 0)),
		Color = def.color,
		Material = Enum.Material.Plastic,
		Parent = model,
	})
	decor({
		Name = "Lid",
		Size = Vector3.new(w, lid, d),
		CFrame = CFrame.new(at + Vector3.new(0, h - lid / 2, 0.02 * M)),
		Color = darker(def.color, 0.2),
		Material = Enum.Material.Plastic,
		Parent = model,
	})
	decor({
		Name = "Wheels",
		Shape = Enum.PartType.Cylinder,
		Size = Vector3.new(w, h * 0.18, h * 0.18),
		CFrame = CFrame.new(at + Vector3.new(0, h * 0.09, -d / 2 + h * 0.09)),
		Color = Color3.fromRGB(30, 30, 30),
		Material = Enum.Material.Rubber,
		Parent = model,
	})
end

-- A broadleaf tree (the tract's sycamores along the parkways in autumn leaf, oaks on the
-- greenbelt, the bank and the islands): a trunk tanks meet and a crown of rounded clumps
-- shells meet through the shared tree's hitbox. The trunk comes first: a felled tree
-- falls about it.
local function tree(def: any, model: Model, at: Vector3)
	local h = def.h * M
	local crown = math.max(def.w * 1.5, def.h * 0.55) * M
	local trunkHeight = h - crown * 0.6
	part({
		Name = "Trunk",
		Shape = Enum.PartType.Cylinder,
		Size = Vector3.new(trunkHeight, 0.4 * M, 0.4 * M),
		CFrame = CFrame.new(at + Vector3.new(0, trunkHeight / 2, 0)) * vertical(),
		Color = Color3.fromRGB(92, 74, 58),
		Material = Enum.Material.Wood,
		Parent = model,
	})
	local clumps = { { 0, 0, 0, 1 }, { 0.28, -0.18, 0.12, 0.7 }, { -0.25, -0.15, -0.2, 0.72 } }
	for index, clump in clumps do
		local size = crown * clump[4]
		decor({
			Name = "Crown",
			Shape = Enum.PartType.Ball,
			Size = Vector3.new(size, size, size),
			CFrame = CFrame.new(
				at
					+ Vector3.new(
						clump[1] * crown,
						h - crown / 2 + clump[2] * crown,
						clump[3] * crown
					)
			),
			Color = def.color:Lerp(Color3.fromRGB(40, 60, 34), 0.12 * (index - 1)),
			Material = Enum.Material.Grass,
			Parent = model,
		})
	end
	part({
		Name = "Hitbox",
		Size = Vector3.new(def.w * M * 0.7, h, def.d * M * 0.7),
		CFrame = CFrame.new(at + Vector3.new(0, h / 2, 0)),
		Transparency = 1,
		CanCollide = false,
		CastShadow = false,
		Parent = model,
	})
end

Arena.themes.Neighborhood = {
	ground = ground,
	builders = {
		House = buildHouse,
		Boundary = perimeter,
		Concrete = concrete,
		Drum = bin,
		Tree = tree,
	},
}

return Neighborhood
