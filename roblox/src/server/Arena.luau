-- Builds a map from the shared layout and owns its destructible cover: each cover keeps
-- its hit points, its parts (what shells and tanks meet) and what is left after it
-- breaks. Pathfinding reads the parts, so a broken cover opens its route.

local PhysicsService = game:GetService("PhysicsService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Buildings = require(Shared.Buildings)
local Config = require(Shared.Config)
local GameData = require(Shared.GameData)
local Layout = require(Shared.Layout)
local Look = require(Shared.Look)
local MeshData = require(Shared.MeshData)
local CargoCrate = require(script.Parent.CargoCrate)
local HouseCollapse = require(script.Parent.HouseCollapse)
local MapVisuals = require(script.Parent.MapVisuals)
local TimberWall = require(script.Parent.TimberWall)
local TowerFall = require(script.Parent.TowerFall)
local TreeFall = require(script.Parent.TreeFall)
local Net = require(Shared.Net)
local Relief = require(Shared.Relief)

local M = Config.M
local Effect = Net.remote("Effect")

local Arena = {}

export type CoverState = {
	id: number,
	def: Layout.Cover,
	model: Model,
	cargo: CargoCrate.Crate?,
	hp: number,
	alive: boolean,
	position: Vector3,
}

Arena.covers = {} :: { [number]: CoverState }
Arena.thin = {} :: { CoverState }
local cargoCovers = {} :: { CoverState }
Arena.map = Layout.maps.Village

-- A builder draws one cover into its model, its box centred on `at` and square to the
-- world; the arena turns the model by the cover's `turn` afterwards.
export type Builder = (def: Layout.Cover, model: Model, at: Vector3) -> ()

-- What a level module (src/server/Levels/) adds to the shared arena: its own ground,
-- builders that replace the shared ones for some kinds, and hooks for level rules.
export type Theme = {
	-- Paints the level's roads and scenery into `parent` and returns the floor's look.
	ground: ((parent: Instance, map: Layout.MapInfo) -> (Color3, Enum.Material))?,
	builders: { [string]: Builder }?,
	-- Called after a cover breaks, and every server step while the level is up.
	onDestroyed: ((cover: CoverState) -> ())?,
	step: ((dt: number) -> ())?,
	-- Takes charge of a broken cover's fallen pieces, which otherwise go `lifetime`
	-- seconds after the break (the Scrap Yard keeps them while it has room).
	retireDebris: ((pieces: { BasePart }, lifetime: number) -> ())?,
}

Arena.themes = {} :: { [string]: Theme }
Arena.folder = nil :: Folder?
Arena.coverFolder = nil :: Folder?
Arena.stumpFolder = nil :: Folder?
Arena.debrisFolder = nil :: Folder?
-- MovableCover owns the assembly only while its cover is intact.
Arena.beforeBreak = nil :: ((CoverState) -> ())?
-- The navigation grid drops cached cells when a lane opens or closes.
Arena.onFootprintChanged = nil :: ((CoverState) -> ())?
-- Called with (cover, position, cause) when a drum blows: Weapons resolves the blast.
Arena.onDrumExploded = nil :: ((CoverState, Vector3, any) -> ())?

local DEBRIS_LIFETIME = 7
-- Each felled tree's stump, until the tree is restored over it. Weak keys: a new build
-- replaces every cover record and destroys the stumps with the old arena.
local stumps: { [CoverState]: Instance } = setmetatable({}, { __mode = "k" }) :: any

local GROUPS = {
	"Tanks",
	"Debris",
	"Cover",
	"Rubble",
	"Landing",
	"RoofSheet",
	"FloorStrip",
	"Footing",
	"Stump",
	"Toppling",
	"Timber",
	"TimberThrough",
	"Level",
	"Field",
	"Wreck",
}

local function setupCollisionGroups()
	for _, name in GROUPS do
		if not PhysicsService:IsCollisionGroupRegistered(name) then
			PhysicsService:RegisterCollisionGroup(name)
		end
	end
	-- Broken pieces tumble on the ground and each other, never pinning a tank.
	PhysicsService:CollisionGroupSetCollidable("Debris", "Tanks", false)
	-- A building's bodies start out touching where they were cut apart: meeting each
	-- other or the stubs they stood on, Roblox would push them apart across the yard.
	-- They fall through one another onto the ground and the plinth, into the footprint.
	PhysicsService:CollisionGroupSetCollidable("Rubble", "Tanks", false)
	PhysicsService:CollisionGroupSetCollidable("Rubble", "Rubble", false)
	PhysicsService:CollisionGroupSetCollidable("Rubble", "Cover", false)
	-- A building's falling piece moves to "Landing" once clear of the walls still
	-- standing (HouseCollapse), so it comes to rest on them rather than through them,
	-- and still meets neither the rest of the rubble nor tanks.
	for _, other in { "Tanks", "Rubble", "Landing" } do
		PhysicsService:CollisionGroupSetCollidable("Landing", other, false)
	end
	-- A roof lands on the fallen floor. Keep neighbouring sheets and
	-- adjacent strips non-colliding where their cut edges overlap.
	for _, group in { "RoofSheet", "FloorStrip" } do
		for _, other in { group, "Tanks", "Rubble", "Landing", "Toppling", "Stump" } do
			PhysicsService:CollisionGroupSetCollidable(group, other, false)
		end
	end
	PhysicsService:CollisionGroupSetCollidable("FloorStrip", "Cover", false)
	-- A timber wall's fallen members meet tanks, the ground, standing cover and each
	-- other, as the original's structure debris does (data.rs `group::STRUCTURE_DEBRIS`);
	-- one just knocked out passes through what stands round it until clear of it
	-- (`STRUCTURE_DEBRIS_THROUGH`, TimberWall).
	PhysicsService:CollisionGroupSetCollidable("TimberThrough", "Cover", false)
	-- A ruin's plinth holds up its rubble alone.
	for _, other in
		{ "Default", "Tanks", "Debris", "Cover", "Footing", "Stump", "Timber", "TimberThrough" }
	do
		PhysicsService:CollisionGroupSetCollidable("Footing", other, false)
	end
	-- A watchtower going over meets the ground alone: it swings clear of its footings
	-- and through what stands round it, and breaks up where it lands (TowerFall).
	for _, other in
		{
			"Tanks",
			"Debris",
			"Cover",
			"Rubble",
			"Landing",
			"Footing",
			"Stump",
			"Toppling",
			"Timber",
			"TimberThrough",
		}
	do
		PhysicsService:CollisionGroupSetCollidable("Toppling", other, false)
	end
	-- A felled tree's stump stands in the way of tanks alone (tree_structure.rs).
	for _, other in
		{ "Default", "Debris", "Cover", "Rubble", "Landing", "Stump", "Timber", "TimberThrough" }
	do
		PhysicsService:CollisionGroupSetCollidable("Stump", other, false)
	end
	-- On rolling ground (Relief) the rules' level queries, all made as "Default", meet
	-- the cover's level copies alone, and what moves meets the cover as it stands.
	PhysicsService:CollisionGroupSetCollidable("Cover", "Default", not Relief.active)
	for _, other in GROUPS do
		PhysicsService:CollisionGroupSetCollidable("Level", other, false)
	end
	-- Rolling ground holds up loose things. Live tanks ride at its height (Driving), so
	-- the lips between its slabs never catch them; a wreck lies on it.
	for _, other in { "Default", "Tanks", "Level" } do
		PhysicsService:CollisionGroupSetCollidable("Field", other, false)
	end
	for _, other in
		{ "Debris", "Rubble", "Landing", "RoofSheet", "FloorStrip", "Footing", "Toppling" }
	do
		PhysicsService:CollisionGroupSetCollidable("Wreck", other, false)
	end
end

local function part(props: { [string]: any }): Part
	local p = Instance.new("Part")
	p.Anchored = true
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Material = Enum.Material.SmoothPlastic
	for key, value in props do
		(p :: any)[key] = value
	end
	return p
end

local function vertical(): CFrame
	-- Roblox cylinders run along X; stand them up.
	return CFrame.Angles(0, 0, math.pi / 2)
end

local function paint(
	parent: Instance,
	name: string,
	size: Vector3,
	at: Vector3,
	color: Color3,
	material: Enum.Material
)
	part({
		Name = name,
		Size = size,
		CFrame = CFrame.new(at),
		Color = color,
		Material = material,
		CanCollide = false,
		CanQuery = false,
		Parent = parent,
	})
end

-- Each theme paints its roads, lanes or haul tracks and returns its floor's look.
local grounds = {}

function grounds.Village(parent: Instance): (Color3, Enum.Material)
	local road = Color3.fromRGB(150, 128, 96)
	-- The outer roads behind the row houses and the lane through the middle.
	for _, x in { -40, 40 } do
		paint(
			parent,
			"Road",
			Vector3.new(5 * M, 0.2, 118 * M),
			Vector3.new(x * M, 0.05, 0),
			road,
			Enum.Material.Ground
		)
	end
	paint(
		parent,
		"Road",
		Vector3.new(80 * M, 0.2, 4 * M),
		Vector3.new(0, 0.05, 0),
		road,
		Enum.Material.Ground
	)
	return Color3.fromRGB(104, 134, 72), Enum.Material.Grass
end

function grounds.Harbor(parent: Instance): (Color3, Enum.Material)
	-- Yellow lane markings between the container rows, and the water past the quay.
	local marking = Color3.fromRGB(222, 184, 60)
	for _, x in { -21.5, 21.5 } do
		paint(
			parent,
			"Lane",
			Vector3.new(0.4 * M, 0.2, 100 * M),
			Vector3.new(x * M, 0.05, 0),
			marking,
			Enum.Material.SmoothPlastic
		)
	end
	paint(
		parent,
		"Lane",
		Vector3.new(60 * M, 0.2, 0.4 * M),
		Vector3.new(0, 0.05, 0),
		marking,
		Enum.Material.SmoothPlastic
	)
	local half = (Arena.map.half + 2) * M
	local water = Color3.fromRGB(46, 96, 120)
	for _, side in { -1, 1 } do
		paint(
			parent,
			"Water",
			Vector3.new(40 * M, 0.3, half * 2 + 80 * M),
			Vector3.new(side * (half + 20 * M), 0.1, 0),
			water,
			Enum.Material.Glass
		)
	end
	return Color3.fromRGB(128, 130, 128), Enum.Material.Concrete
end

function grounds.Quarry(parent: Instance): (Color3, Enum.Material)
	-- The broad east/west haul road, in tyre-packed dirt.
	paint(
		parent,
		"HaulRoad",
		Vector3.new(118 * M, 0.2, 10 * M),
		Vector3.new(0, 0.05, 0),
		Color3.fromRGB(164, 132, 96),
		Enum.Material.Ground
	)
	return Color3.fromRGB(196, 170, 128), Enum.Material.Sand
end

-- Rolling ground is slabs this thick (studs), keeping within this far (studs) of it, up
-- to this many of its grid's cells a side.
local FIELD_THICKNESS = 4
local FIELD_TOLERANCE = 0.12 * M
local FIELD_LARGEST = 32

local function buildGround(folder: Instance, map: Layout.MapInfo)
	-- Everything the port draws for the ground sits in one folder, which the original's
	-- scenery replaces once it is in place. Skip building hundreds of decorative
	-- stand-in parts when the real scenery meshes are already ready.
	local parent = Instance.new("Folder")
	parent.Name = "Ground"
	parent.Parent = folder
	local color, material = Color3.fromRGB(104, 134, 72), Enum.Material.Grass
	if not MapVisuals.ready(map.id) then
		local theme = Arena.themes[map.id]
		local paintGround = if theme and theme.ground then theme.ground else nil
		if paintGround then
			color, material = paintGround(parent, map)
		elseif grounds[map.id] then
			color, material = grounds[map.id](parent)
		end
	end
	if Relief.active then
		for _, slab in Relief.slabs(FIELD_TOLERANCE, FIELD_LARGEST) do
			part({
				Name = "Field",
				Size = Vector3.new(slab.width, FIELD_THICKNESS, slab.depth),
				CFrame = slab.top * CFrame.new(0, -FIELD_THICKNESS / 2, 0),
				Color = color,
				Material = material,
				CastShadow = false,
				CanTouch = false,
				CollisionGroup = "Field",
				Parent = parent,
			})
		end
		return
	end
	local size = (map.half * 2 + 80) * M
	part({
		Name = "Ground",
		Size = Vector3.new(size, 4, size),
		CFrame = CFrame.new(0, -2, 0),
		Color = color,
		Material = material,
		CastShadow = false,
		Parent = parent,
	})
end

-- Each builder returns the cover's model at its world position; parts named "Hitbox"
-- are invisible volumes shells meet, everything else is drawn.
local builders = {}

local BOUNDARY_MATERIAL = {
	Village = Enum.Material.Cobblestone,
	Harbor = Enum.Material.Concrete,
	Quarry = Enum.Material.Sandstone,
}

function builders.Boundary(def: Layout.Cover, model: Model, at: Vector3)
	part({
		Name = "Wall",
		Size = Vector3.new(def.w * M, def.h * M, def.d * M),
		CFrame = CFrame.new(at + Vector3.new(0, def.h * M / 2, 0)),
		Color = def.color,
		Material = BOUNDARY_MATERIAL[Arena.map.id] or Enum.Material.Cobblestone,
		Parent = model,
	})
end

function builders.Tree(def: Layout.Cover, model: Model, at: Vector3)
	local h = def.h * M
	part({
		Name = "Trunk",
		Shape = Enum.PartType.Cylinder,
		Size = Vector3.new(h * 0.45, 0.7 * M, 0.7 * M),
		CFrame = CFrame.new(at + Vector3.new(0, h * 0.225, 0)) * vertical(),
		Color = Color3.fromRGB(96, 66, 42),
		Material = Enum.Material.Wood,
		Parent = model,
	})
	-- Pine boughs: stacked tapering tiers. Tanks pass under them; shells meet them.
	local tiers = 4
	for i = 0, tiers - 1 do
		local t = i / tiers
		local diameter = def.w * M * (1.25 - t * 0.85)
		part({
			Name = "Bough",
			Shape = Enum.PartType.Cylinder,
			Size = Vector3.new(h * 0.24, diameter, diameter),
			CFrame = CFrame.new(at + Vector3.new(0, h * (0.34 + t * 0.2), 0)) * vertical(),
			Color = def.color:Lerp(Color3.fromRGB(30, 70, 40), t * 0.5),
			Material = Enum.Material.Grass,
			CanCollide = false,
			Parent = model,
		})
	end
	part({
		Name = "Hitbox",
		Size = Vector3.new(def.w * M * 0.7, h, def.d * M * 0.7),
		CFrame = CFrame.new(at + Vector3.new(0, h / 2, 0)),
		Transparency = 1,
		CanCollide = false,
		Parent = model,
	})
end

function builders.House(def: Layout.Cover, model: Model, at: Vector3)
	local w, d, h = def.w * M, def.d * M, def.h * M
	local wallHeight = h * 0.62
	part({
		Name = "Walls",
		Size = Vector3.new(w, wallHeight, d),
		CFrame = CFrame.new(at + Vector3.new(0, wallHeight / 2, 0)),
		Color = Color3.fromRGB(226, 214, 190),
		Material = Enum.Material.Plaster,
		Parent = model,
	})
	-- Timber framing at the corners in the cottage's own colour.
	for _, sx in { -1, 1 } do
		for _, sz in { -1, 1 } do
			part({
				Name = "Frame",
				Size = Vector3.new(0.35 * M, wallHeight, 0.35 * M),
				CFrame = CFrame.new(at + Vector3.new(sx * (w / 2), wallHeight / 2, sz * (d / 2))),
				Color = def.color:Lerp(Color3.new(0, 0, 0), 0.35),
				Material = Enum.Material.Wood,
				CanCollide = false,
				Parent = model,
			})
		end
	end
	-- A gabled roof of two wedges along the longer side.
	local roofHeight = h - wallHeight
	local alongX = w >= d
	local span = if alongX then d else w
	local length = (if alongX then w else d) + 0.6 * M
	for _, side in { -1, 1 } do
		local wedge = Instance.new("WedgePart")
		wedge.Anchored = true
		wedge.Size = Vector3.new(length, roofHeight, span / 2 + 0.3 * M)
		wedge.Color = Color3.fromRGB(150, 62, 48)
		wedge.Material = Enum.Material.Slate
		wedge.TopSurface = Enum.SurfaceType.Smooth
		wedge.BottomSurface = Enum.SurfaceType.Smooth
		local offset = side * (span / 4 + 0.15 * M)
		local base = CFrame.new(at + Vector3.new(0, wallHeight + roofHeight / 2, 0))
		local turn = if alongX then 0 else math.pi / 2
		-- A wedge slopes up toward its -Z; face each half toward the ridge.
		wedge.CFrame = base
			* CFrame.Angles(0, turn, 0)
			* CFrame.new(0, 0, offset)
			* CFrame.Angles(0, if side > 0 then 0 else math.pi, 0)
		wedge.Name = "Roof"
		wedge.Parent = model
	end
	-- Windows and a door: dark panes set into the plaster.
	for _, sz in { -1, 1 } do
		for _, sx in { -0.25, 0.25 } do
			part({
				Name = "Window",
				Size = Vector3.new(0.8 * M, 0.8 * M, 0.1),
				CFrame = CFrame.new(
					at + Vector3.new(sx * w, wallHeight * 0.6, sz * (d / 2 + 0.05))
				),
				Color = Color3.fromRGB(52, 66, 78),
				Material = Enum.Material.Glass,
				CanCollide = false,
				CanQuery = false,
				Parent = model,
			})
		end
	end
end

local function timberWall(def: Layout.Cover, model: Model, at: Vector3, material: Enum.Material)
	local w, d, h = def.w * M, def.d * M, def.h * M
	part({
		Name = "Timber",
		Size = Vector3.new(w, h, d),
		CFrame = CFrame.new(at + Vector3.new(0, h / 2, 0)),
		Color = def.color,
		Material = material,
		Parent = model,
	})
	-- A darker rail along the top so the bays read as a fence from above.
	part({
		Name = "Rail",
		Size = Vector3.new(w + 0.05, 0.2 * M, d + 0.05),
		CFrame = CFrame.new(at + Vector3.new(0, h - 0.1 * M, 0)),
		Color = def.color:Lerp(Color3.new(0, 0, 0), 0.3),
		Material = Enum.Material.Wood,
		CanCollide = false,
		CanQuery = false,
		Parent = model,
	})
end

-- A timber wall's beams, posts and stumps, which break one by one (TimberWall).
function builders.Timber(def: Layout.Cover, model: Model, at: Vector3)
	if def.members then
		TimberWall.build(def, model, at)
	else
		timberWall(def, model, at, Enum.Material.WoodPlanks)
	end
end

function builders.Post(def: Layout.Cover, model: Model, at: Vector3)
	timberWall(def, model, at, Enum.Material.Wood)
end

function builders.Drum(def: Layout.Cover, model: Model, at: Vector3)
	local h = def.h * M
	part({
		Name = "Drum",
		Shape = Enum.PartType.Cylinder,
		Size = Vector3.new(h, def.w * M, def.w * M),
		CFrame = CFrame.new(at + Vector3.new(0, h / 2, 0)) * vertical(),
		Color = def.color,
		Material = Enum.Material.Metal,
		Parent = model,
	})
	for _, y in { 0.3, 0.7 } do
		part({
			Name = "Hoop",
			Shape = Enum.PartType.Cylinder,
			Size = Vector3.new(0.12 * M, def.w * M + 0.1, def.w * M + 0.1),
			CFrame = CFrame.new(at + Vector3.new(0, h * y, 0)) * vertical(),
			Color = Color3.fromRGB(40, 36, 32),
			Material = Enum.Material.Metal,
			CanCollide = false,
			CanQuery = false,
			Parent = model,
		})
	end
end

function builders.Tower(def: Layout.Cover, model: Model, at: Vector3)
	local w, d, h = def.w * M, def.d * M, def.h * M
	local leg = 0.45 * M
	local deckY = h * 0.62
	for _, sx in { -1, 1 } do
		for _, sz in { -1, 1 } do
			part({
				Name = "Leg",
				Size = Vector3.new(leg, deckY, leg),
				CFrame = CFrame.new(
					at + Vector3.new(sx * (w / 2 - leg), deckY / 2, sz * (d / 2 - leg))
				),
				Color = def.color,
				Material = Enum.Material.Wood,
				Parent = model,
			})
		end
		-- Cross braces along each side at shell height.
		part({
			Name = "Brace",
			Size = Vector3.new(0.25 * M, 0.3 * M, d - leg * 2),
			CFrame = CFrame.new(at + Vector3.new(sx * (w / 2 - leg), deckY * 0.35, 0)),
			Color = def.color:Lerp(Color3.new(0, 0, 0), 0.2),
			Material = Enum.Material.Wood,
			Parent = model,
		})
	end
	part({
		Name = "Deck",
		Size = Vector3.new(w, 0.4 * M, d),
		CFrame = CFrame.new(at + Vector3.new(0, deckY, 0)),
		Color = def.color,
		Material = Enum.Material.WoodPlanks,
		Parent = model,
	})
	part({
		Name = "Hut",
		Size = Vector3.new(w * 0.8, h - deckY - 0.8 * M, d * 0.8),
		CFrame = CFrame.new(at + Vector3.new(0, deckY + (h - deckY - 0.8 * M) / 2, 0)),
		Color = def.color:Lerp(Color3.new(1, 1, 1), 0.1),
		Material = Enum.Material.WoodPlanks,
		Parent = model,
	})
	part({
		Name = "Roof",
		Size = Vector3.new(w * 1.05, 0.6 * M, d * 1.05),
		CFrame = CFrame.new(at + Vector3.new(0, h - 0.3 * M, 0)),
		Color = Color3.fromRGB(90, 70, 52),
		Material = Enum.Material.Slate,
		Parent = model,
	})
end

-- A shipping container: a ribbed steel box with darker door ends.
function builders.Container(def: Layout.Cover, model: Model, at: Vector3)
	local w, d, h = def.w * M, def.d * M, def.h * M
	part({
		Name = "Box",
		Size = Vector3.new(w, h, d),
		CFrame = CFrame.new(at + Vector3.new(0, h / 2, 0)),
		Color = def.color,
		Material = Enum.Material.CorrodedMetal,
		Parent = model,
	})
	local alongX = w >= d
	local length = if alongX then w else d
	local ribs = math.floor(length / (1.2 * M))
	local dark = def.color:Lerp(Color3.new(0, 0, 0), 0.25)
	for i = 1, ribs - 1 do
		local offset = -length / 2 + i * length / ribs
		part({
			Name = "Rib",
			Size = if alongX
				then Vector3.new(0.15 * M, h - 0.1, d + 0.1)
				else Vector3.new(w + 0.1, h - 0.1, 0.15 * M),
			CFrame = CFrame.new(
				at
					+ (
						if alongX
							then Vector3.new(offset, h / 2, 0)
							else Vector3.new(0, h / 2, offset)
					)
			),
			Color = dark,
			Material = Enum.Material.Metal,
			CanCollide = false,
			CanQuery = false,
			Parent = model,
		})
	end
	for _, side in { -1, 1 } do
		part({
			Name = "Doors",
			Size = if alongX
				then Vector3.new(0.12, h - 0.2, d - 0.2)
				else Vector3.new(w - 0.2, h - 0.2, 0.12),
			CFrame = CFrame.new(
				at
					+ (
						if alongX
							then Vector3.new(side * w / 2, h / 2, 0)
							else Vector3.new(0, h / 2, side * d / 2)
					)
			),
			Color = dark,
			Material = Enum.Material.DiamondPlate,
			CanCollide = false,
			CanQuery = false,
			Parent = model,
		})
	end
end

-- A wooden cargo crate with darker battens round it.
function builders.Cargo(def: Layout.Cover, model: Model, at: Vector3)
	local w, d, h = def.w * M, def.d * M, def.h * M
	part({
		Name = "Crate",
		Size = Vector3.new(w, h, d),
		CFrame = CFrame.new(at + Vector3.new(0, h / 2, 0)),
		Color = def.color,
		Material = Enum.Material.WoodPlanks,
		Parent = model,
	})
	local batten = def.color:Lerp(Color3.new(0, 0, 0), 0.35)
	for _, y in { 0.12, 0.88 } do
		part({
			Name = "Batten",
			Size = Vector3.new(w + 0.1, 0.25 * M, d + 0.1),
			CFrame = CFrame.new(at + Vector3.new(0, h * y, 0)),
			Color = batten,
			Material = Enum.Material.Wood,
			CanCollide = false,
			CanQuery = false,
			Parent = model,
		})
	end
end

-- A low concrete barrier: a slab with a narrower cap and a hazard stripe on top.
function builders.Concrete(def: Layout.Cover, model: Model, at: Vector3)
	local w, d, h = def.w * M, def.d * M, def.h * M
	local alongX = w > d
	part({
		Name = "Barrier",
		Size = Vector3.new(w, h * 0.75, d),
		CFrame = CFrame.new(at + Vector3.new(0, h * 0.375, 0)),
		Color = def.color,
		Material = Enum.Material.Concrete,
		Parent = model,
	})
	part({
		Name = "Cap",
		Size = Vector3.new(
			w * (if alongX then 1 else 0.6),
			h * 0.25,
			d * (if alongX then 0.6 else 1)
		),
		CFrame = CFrame.new(at + Vector3.new(0, h * 0.875, 0)),
		Color = def.color:Lerp(Color3.new(1, 1, 1), 0.08),
		Material = Enum.Material.Concrete,
		Parent = model,
	})
	part({
		Name = "Stripe",
		Size = Vector3.new(
			if alongX then w * 0.9 else 0.1 * M,
			0.05,
			if alongX then 0.1 * M else d * 0.9
		),
		CFrame = CFrame.new(at + Vector3.new(0, h + 0.03, 0)),
		Color = Color3.fromRGB(222, 184, 60),
		Material = Enum.Material.SmoothPlastic,
		CanCollide = false,
		CanQuery = false,
		Parent = model,
	})
end

-- A rock island: the box is what tanks and shells meet; chunks of the same stone stay
-- inside its footprint so it reads as rock without growing past its collider.
local ROCK_CHUNKS = { -- x, z offsets and width, depth, height fractions, yaw
	{ -0.22, -0.18, 0.5, 0.5, 0.3, 0.3 },
	{ 0.2, 0.15, 0.5, 0.55, 0.25, -0.4 },
	{ 0.02, -0.04, 0.4, 0.4, 0.35, 0.9 },
}

function builders.Rock(def: Layout.Cover, model: Model, at: Vector3)
	local w, d, h = def.w * M, def.d * M, def.h * M
	local body = h * 0.75
	part({
		Name = "Rock",
		Size = Vector3.new(w, body, d),
		CFrame = CFrame.new(at + Vector3.new(0, body / 2, 0)),
		Color = def.color,
		Material = Enum.Material.Rock,
		Parent = model,
	})
	for index, chunk in ROCK_CHUNKS do
		local size = Vector3.new(w * chunk[3], h * chunk[5], d * chunk[4])
		part({
			Name = "Chunk",
			Size = size,
			CFrame = CFrame.new(
				at + Vector3.new(w * chunk[1], body + size.Y / 2 - 0.2 * M, d * chunk[2])
			) * CFrame.Angles(0, chunk[6], 0),
			Color = def.color:Lerp(Color3.fromRGB(120, 104, 84), 0.15 * index),
			Material = Enum.Material.Rock,
			Parent = model,
		})
	end
end

-- A dragon's tooth: a stepped concrete block narrowing to the top.
function builders.Teeth(def: Layout.Cover, model: Model, at: Vector3)
	local w, d, h = def.w * M, def.d * M, def.h * M
	local tiers = 3
	local tierHeight = h / tiers
	for i = 0, tiers - 1 do
		local scale = 1 - i * 0.25
		part({
			Name = if i == 0 then "Tooth" else "Tier",
			Size = Vector3.new(w * scale, tierHeight, d * scale),
			CFrame = CFrame.new(at + Vector3.new(0, tierHeight * (i + 0.5), 0)),
			Color = def.color:Lerp(Color3.fromRGB(150, 150, 140), 0.4),
			Material = Enum.Material.Concrete,
			Parent = model,
		})
	end
end

-- A Czech hedgehog: three crossed steel beams. Its footprint box is the collider, so
-- tanks and shells meet the same shape as in the original.
function builders.Hedgehog(def: Layout.Cover, model: Model, at: Vector3)
	local w, d, h = def.w * M, def.d * M, def.h * M
	local beam = math.sqrt(w * w + h * h)
	local centre = CFrame.new(at + Vector3.new(0, h / 2, 0))
	for _, angles in
		{
			CFrame.Angles(0, 0, math.rad(45)),
			CFrame.Angles(0, 0, math.rad(-45)),
			CFrame.Angles(0, math.rad(90), math.rad(45)),
		}
	do
		part({
			Name = "Beam",
			Size = Vector3.new(beam * 0.95, 0.22 * M, 0.22 * M),
			CFrame = centre * angles,
			Color = Color3.fromRGB(70, 66, 60),
			Material = Enum.Material.CorrodedMetal,
			CanCollide = false,
			CanQuery = false,
			Parent = model,
		})
	end
	part({
		Name = "Hitbox",
		Size = Vector3.new(w, h, d),
		CFrame = centre,
		Transparency = 1,
		Parent = model,
	})
end

local function builderFor(kind: string): Builder
	local theme = Arena.themes[Arena.map.id]
	local own = theme and theme.builders and theme.builders[kind]
	return own or builders[kind]
end

-- A watchtower as the original's structure meets shells and tanks: each of its parts'
-- boxes (Meshes/Ruins_<map> `hits`, the exporter's ruins.rs `split_tower`) in its build
-- frame, turned by its yaw about the cover's centre. The stand-in's square posts stood
-- inside the drawn tower's splayed legs, so shells that struck a leg flew on.
local function towerHits(id: number, place: Vector3, model: Model): boolean
	local meshes = MeshData.meshesFolder()
	local found = meshes and meshes:FindFirstChild("Ruins_" .. Arena.map.id)
	if not (found and found:IsA("ModuleScript")) then
		return false
	end
	local entry = (require(found) :: any)[id]
	if not (entry and entry.tower and entry.hits) then
		return false
	end
	for _, child in model:GetDescendants() do
		if child:IsA("BasePart") then
			child.CanQuery = false
			child.CanCollide = false
		end
	end
	local frame = CFrame.new(place) * CFrame.Angles(0, entry.plinth.turn, 0)
	for _, hit in entry.hits do
		local box = part({
			Name = "Hit",
			Size = Vector3.new(hit[4], hit[5], hit[6]) * 2 * M,
			CFrame = frame
				* CFrame.new(hit[1] * M, hit[2] * M, hit[3] * M, hit[7], hit[8], hit[9], hit[10]),
			Transparency = 1,
			CanTouch = false,
			Parent = model,
		})
		box.CollisionGroup = "Cover"
	end
	return true
end

local function throwsStandIns(def: Layout.Cover): boolean
	return def.hp ~= math.huge
		and not Buildings.isHouse(def)
		and def.kind ~= "Tower"
		and def.kind ~= "Cargo"
		and def.kind ~= "Tree"
end

-- Stands a cover's parts `rise` studs up on rolling ground, leaving invisible copies of
-- those that answer queries on the level plane, where the rules' shots, sight and paths
-- look for them.
local function standOnGround(model: Model, rise: number)
	for _, child in model:GetDescendants() do
		if not child:IsA("BasePart") then
			continue
		end
		if child.CanQuery then
			if child.Transparency >= 1 and not child.CanCollide then
				child.CollisionGroup = "Level"
				continue
			end
			local hit = child:Clone()
			hit:ClearAllChildren()
			hit.Name = "Hit"
			hit.Transparency = 1
			hit.CastShadow = false
			hit.CanTouch = false
			hit.CollisionGroup = "Level"
			hit.Parent = model
			child.CanQuery = false
		end
		child.CFrame += Vector3.new(0, rise, 0)
		if child.CanCollide and child.Transparency >= 1 then
			-- A long wall's box stands at one height on ground that climbs along it:
			-- reach down to the lowest and up over the highest, so no tank drives under
			-- or over an end.
			local low, high = Relief.span(child.CFrame, child.Size)
			local under, over = math.max(0, rise - low), math.max(0, high - rise)
			child.Size += Vector3.new(0, under + over, 0)
			child.CFrame += Vector3.new(0, (over - under) / 2, 0)
		end
	end
end

-- Draw a cover's model at its place: built square at the origin and turned into place
-- when the layout turns it, so builders never deal with rotation.
local function coverModel(id: number, def: Layout.Cover): Model
	local model = Instance.new("Model")
	model.Name = def.kind
	local place = Vector3.new(def.x * M, 0, def.z * M)
	local turned = def.turn ~= 0
	builderFor(def.kind)(def, model, if turned then Vector3.zero else place)
	if turned then
		model.WorldPivot = CFrame.new()
		model:PivotTo(CFrame.new(place) * CFrame.Angles(0, def.turn, 0))
	end
	for _, child in model:GetDescendants() do
		if child:IsA("BasePart") then
			child.CollisionGroup = "Cover"
		end
	end
	if def.kind == "Tower" then
		towerHits(id, place, model)
	end
	if Relief.active then
		standOnGround(model, def.y * M)
	end
	model:SetAttribute("CoverId", id)
	model:SetAttribute("Kind", def.kind)
	MapVisuals.dressCover(Arena.map.id, id, model, throwsStandIns(def))
	return model
end

-- Loads the torn timber's meshes in the background once the map is up, if it has timber
-- walls: a wall tears only once the battle is on, so they wait off the load's path.
local function prepareTimber(covers: { CoverState })
	for _, cover in covers do
		if cover.def.kind == "Timber" then
			task.spawn(MapVisuals.prepareTimber)
			return
		end
	end
end

-- Even fully transparent fragments start client downloads. In Village,
-- warm the houses around the first team seats and middle lanes immediately.
-- The two far corners otherwise compete with ground and armor refinements.
-- A two-second shell flight is a priority radius, measured center to center.
local OPENING_RADIUS = 2 * Config.Weapons.Standard.speed / M
-- At seven seconds the last two homes were still fetching when a fast
-- cold client fired. Leave the first wave to the field, then start them
-- before the armor finishes its high-resolution pass.
local CORNER_DELAY = 4.5
-- The nearest homes to the opening team seats and Solo lane.
local SPAWN_HOUSES = 4
-- Release a whole house at a time without flooding the visible scene's
-- client download queue. In Studio a burst put over 1,700 requests in flight.
local FIELD_START = 0.82
local FIELD_SPACING = 0.34
-- Outside the Village's own schedule, how long the hidden pieces wait for the client's
-- visible field: the Neighborhood's 2,350 once shared the queue with the 740 parts the
-- player waits for, a cold start of half a minute.
local HIDDEN_HOLD = 15
local HIDDEN_POLL = 0.1

local function openingLanes(scale: number): { Vector2 }
	local blue, red = Layout.spawns(1, scale), Layout.spawns(2, scale)
	return { blue[1], red[1], blue[3], red[3] }
end

local function laneDistance(house: CoverState, lane: Vector2): number
	local x, z = house.def.x - lane.X, house.def.z - lane.Y
	return x * x + z * z
end

local function orderHouses(houses: { CoverState }, scale: number): number
	local lanes = openingLanes(scale)
	local distance = {}
	local near = 0
	for _, house in houses do
		local closest = math.huge
		for _, lane in lanes do
			closest = math.min(closest, laneDistance(house, lane))
		end
		distance[house] = closest
		if closest <= OPENING_RADIUS * OPENING_RADIUS then
			near += 1
		end
	end
	table.sort(houses, function(a, b)
		return if distance[a] == distance[b] then a.id < b.id else distance[a] < distance[b]
	end)
	return near
end

local HYBRID_OPENING_DRAW_GAP = 0.16
local HYBRID_LIVE_DRAW_GAP = 0.11
local HYBRID_LANE_DEPTH = { Village = 2, Neighborhood = 3 }
local HYBRID_OPENING_POLL = 0.1

local function prioritizeLanes(houses: { CoverState }, scale: number, depth: number): number
	orderHouses(houses, scale)
	local lanes = openingLanes(scale)
	local nextIndex = 1
	for _ = 1, depth do
		for _, lane in lanes do
			local best, distance = nil, math.huge
			for i = nextIndex, #houses do
				local candidate = laneDistance(houses[i], lane)
				if candidate < distance then
					best, distance = i, candidate
				end
			end
			if best then
				table.insert(houses, nextIndex, table.remove(houses, best))
				nextIndex += 1
			end
		end
	end
	return nextIndex - 1
end

local function releaseHybridDraws(
	folder: Folder,
	houses: { CoverState },
	openingCount: number,
	untimedOpening: (() -> boolean)?
)
	local nextDraw = os.clock() + HYBRID_OPENING_DRAW_GAP
	for i = SPAWN_HOUSES + 1, #houses do
		-- A slow terrain fetch should not have to share the opening with houses
		-- outside the first lanes. The first ready vote releases that tail.
		if i > openingCount and untimedOpening then
			while untimedOpening() and Arena.folder == folder and folder.Parent do
				task.wait(HYBRID_OPENING_POLL)
			end
		end
		local remaining = nextDraw - os.clock()
		if remaining > 0 then
			task.wait(remaining)
		end
		if Arena.folder ~= folder or not folder.Parent then
			return
		end
		if HouseCollapse.releasePrepared(houses[i]) then
			local gap = if untimedOpening and untimedOpening()
				then HYBRID_OPENING_DRAW_GAP
				else HYBRID_LIVE_DRAW_GAP
			nextDraw = os.clock() + gap
		end
	end
	folder:SetAttribute("PackedReleasePending", false)
end

-- Prepare spawn houses on consecutive frames. A timed ballot or deployment
-- releases the remaining queue. A first hit can always jump ahead.
-- The packed batches include distant homes that can be hit during the first volley.
-- Commit the count after the workers have built the actual rigs. Older and missing
-- shards keep using their ordinary body meshes.
local function preparePackedHouses(
	folder: Folder,
	mapId: string,
	houses: { CoverState },
	untimedOpening: (() -> boolean)?
)
	local depth = HYBRID_LANE_DEPTH[mapId]
	local paced = depth ~= nil
		and workspace:GetAttribute("TestHybridHouses") == true
		and workspace:GetAttribute("TestPacedHouseAssets") == true
	local openingCount = if paced then prioritizeLanes(houses, Arena.map.scale, depth) else 0
	if paced then
		folder:SetAttribute("PackedReleasePending", true)
	end
	local count = 0
	local pending = #houses
	for index, cover in houses do
		task.spawn(function()
			if Arena.folder == folder and folder.Parent and cover.alive then
				HouseCollapse.prepare(
					mapId,
					cover,
					Arena.debrisFolder,
					paced and index > SPAWN_HOUSES
				)
				local bodies = HouseCollapse.preparedMeshes(cover)
				if bodies then
					for _, mesh in bodies:GetChildren() do
						if mesh:GetAttribute("PackedHouseSkin") then
							count += 1
						end
					end
				end
			end
			pending -= 1
		end)
		task.wait()
	end
	while pending > 0 and Arena.folder == folder and folder.Parent do
		task.wait()
	end
	if Arena.folder == folder and folder.Parent then
		folder:SetAttribute("PackedMeshes", count)
		folder:SetAttribute("SpawnPieces", 0)
		if paced then
			task.spawn(releaseHybridDraws, folder, houses, openingCount, untimedOpening)
		end
	end
end

-- Whether a launching client still waits for the visible field (`Match` sets it).
Arena.fieldLoading = function(): boolean
	return false
end

local function prepareHouses(
	folder: Folder,
	mapId: string,
	covers: { CoverState },
	untimedOpening: (() -> boolean)?
)
	task.spawn(function()
		-- Charge the first delay to the upload, but space later houses
		-- from their actual release. A late upload or a long frame must
		-- never turn the whole remaining field into one download burst.
		local started = os.clock()
		HouseCollapse.prepareBodies(mapId)
		if Arena.folder ~= folder or not folder.Parent then
			return
		end
		-- The houses first: an entry's few bodies can wait for them.
		local houses, entries = {}, {}
		for _, cover in covers do
			if cover.alive and Buildings.isHouse(cover.def) then
				table.insert(if cover.def.home then entries else houses, cover)
			end
		end
		table.move(entries, 1, #entries, #houses + 1, houses)
		if folder:GetAttribute("PackedMeshes") ~= nil then
			local ready = HouseCollapse.waitForPacked(mapId, function()
				return Arena.folder == folder and folder.Parent ~= nil
			end)
			if ready then
				preparePackedHouses(folder, mapId, houses, untimedOpening)
				return
			end
			folder:SetAttribute("PackedMeshes", nil)
		end
		local village = untimedOpening ~= nil and mapId == "Village"
		local near = if village then orderHouses(houses, Arena.map.scale) else #houses
		local held = false
		if not village then
			while
				Arena.folder == folder
				and folder.Parent
				and Arena.fieldLoading()
				and os.clock() < started + HIDDEN_HOLD
			do
				held = true
				task.wait(HIDDEN_POLL)
			end
			if held then
				orderHouses(houses, Arena.map.scale)
			end
		end
		local spawnCount = 0
		local firstBatch = if village then math.min(SPAWN_HOUSES, near) else 0
		if village and firstBatch == 0 then
			folder:SetAttribute("SpawnPieces", 0)
		end
		local nextField = started + FIELD_START
		for i, cover in houses do
			if village and untimedOpening and i > firstBatch then
				local deadline = if i > near
					then math.max(nextField, started + CORNER_DELAY)
					else nextField
				while
					Arena.folder == folder
					and folder.Parent
					and untimedOpening()
					and os.clock() < deadline
				do
					task.wait()
				end
			end
			if Arena.folder ~= folder or not folder.Parent then
				return
			end
			if cover.alive then
				if i > firstBatch and i <= near then
					nextField = os.clock() + FIELD_SPACING
				end
				task.spawn(HouseCollapse.prepare, mapId, cover, Arena.debrisFolder)
				if i <= firstBatch then
					local pieces = cover.model:FindFirstChild("Bodies")
					if pieces then
						pieces:SetAttribute("NearSpawn", true)
						spawnCount += #pieces:GetChildren()
					end
				end
				-- Houses that waited for the field follow it one by one, nearest first.
				task.wait(if held then FIELD_SPACING else nil)
			end
			if i == firstBatch and folder.Parent then
				folder:SetAttribute("SpawnPieces", spawnCount)
			end
		end
	end)
end

local function buildCover(id: number, def: Layout.Cover, parent: Instance): CoverState
	local model = coverModel(id, def)
	model.Parent = parent
	local at = Vector3.new(def.x * M, 0, def.z * M)
	return {
		id = id,
		def = def,
		model = model,
		hp = def.hp,
		alive = true,
		position = at + Vector3.new(0, Config.Combat.shellHeight, 0),
	}
end

local SCENERY_RETRY_DELAY = 1

-- The opening arena can build its physical layout while assets arrive.
-- Keep it detached until the visuals are ready so clients never receive
-- the temporary scenery. Later rounds keep their normal streaming path.
function Arena.build(
	mapId: string,
	waitForAssets: (() -> boolean)?,
	untimedOpening: (() -> boolean)?
)
	local map = Layout.maps[mapId] or Layout.maps.Village
	Arena.map = map
	Relief.use(map.id)
	setupCollisionGroups()
	local old = workspace:FindFirstChild("Arena")
	if old then
		old:Destroy()
	end
	HouseCollapse.reset()
	for _, name in { "Baseplate", "SpawnLocation" } do
		local leftover = workspace:FindFirstChild(name)
		if leftover then
			leftover:Destroy()
		end
	end
	Look.apply(map.id)
	local folder = Instance.new("Folder")
	folder.Name = "Arena"
	local coverFolder = Instance.new("Folder")
	coverFolder.Name = "Cover"
	coverFolder.Parent = folder
	local stumpFolder = Instance.new("Folder")
	stumpFolder.Name = "Stumps"
	stumpFolder.Parent = folder
	Arena.stumpFolder = stumpFolder
	local debrisFolder = Instance.new("Folder")
	debrisFolder.Name = "Debris"
	debrisFolder.Parent = folder
	if not waitForAssets then
		buildGround(folder, map)
	end
	Arena.covers = {}
	table.clear(Arena.thin)
	table.clear(cargoCovers)
	for id, def in map.cover do
		local cover = buildCover(id, def, coverFolder)
		Arena.covers[id] = cover
		if def.kind == "Cargo" then
			table.insert(cargoCovers, cover)
		end
		if def.ramRadius then
			table.insert(Arena.thin, cover)
		end
	end
	if waitForAssets then
		if not waitForAssets() then
			folder:Destroy()
			return
		end
		buildGround(folder, map)
		for _, cover in Arena.covers do
			if not cover.model:GetAttribute("Dressed") then
				MapVisuals.dressCover(map.id, cover.id, cover.model, throwsStandIns(cover.def))
			end
		end
	end
	if untimedOpening and map.id == "Village" then
		folder:SetAttribute("SpawnPieces", -1)
	end
	if HouseCollapse.hasPacked(map.id) then
		folder:SetAttribute("PackedMeshes", -1)
	end
	folder.Parent = workspace
	Arena.folder = folder
	Arena.coverFolder = coverFolder
	Arena.debrisFolder = debrisFolder
	local ground = folder:FindFirstChild("Ground") :: Instance
	if not MapVisuals.placeScenery(map.id, folder, ground) then
		-- The first round on a map builds its meshes, then dresses what still stands.
		task.spawn(function()
			local function current(): boolean
				return Arena.folder == folder and folder.Parent ~= nil
			end
			while current() and not MapVisuals.ready(map.id) do
				local ok, failure = pcall(MapVisuals.prepare, map.id)
				if ok then
					break
				end
				if not current() then
					return
				end
				-- A timed-out download can still finish and warm both groups.
				warn(failure)
				task.wait(SCENERY_RETRY_DELAY)
			end
			if not current() then
				return
			end
			MapVisuals.placeScenery(map.id, folder, ground)
			for _, cover in Arena.covers do
				if cover.alive then
					MapVisuals.dressCover(map.id, cover.id, cover.model, throwsStandIns(cover.def))
				end
			end
			folder:SetAttribute("Dressed", true)
			prepareHouses(folder, map.id, Arena.covers, untimedOpening)
			prepareTimber(Arena.covers)
		end)
	else
		folder:SetAttribute("Dressed", true)
		prepareHouses(folder, map.id, Arena.covers, untimedOpening)
		prepareTimber(Arena.covers)
	end
end

-- Builds a map's meshes ahead of its round (the next map in the rotation); yields.
function Arena.prepare(mapId: string)
	-- Overlap the shared body upload with cover and scenery. The first
	-- strike and the background pass join this same in-flight request.
	if mapId == "Village" or HouseCollapse.hasPacked(mapId) then
		task.defer(HouseCollapse.prepareBodies, mapId)
	end
	MapVisuals.prepare(mapId)
end

-- The playable square's half size in studs for the map that is up.
function Arena.half(): number
	return Arena.map.half * M
end

-- Run the level's own rules for a step, if it has any.
function Arena.step(dt: number)
	local theme = Arena.themes[Arena.map.id]
	if theme and theme.step then
		theme.step(dt)
	end
end

-- The cover a part belongs to, if any.
function Arena.coverOf(instance: Instance): CoverState?
	local model = instance:FindFirstAncestorOfClass("Model")
	while model and model:GetAttribute("CoverId") == nil do
		model = model:FindFirstAncestorOfClass("Model")
	end
	if not model then
		return nil
	end
	local cover = Arena.covers[model:GetAttribute("CoverId")]
	if cover and cover.alive then
		return cover
	end
	return nil
end

local function toDebris(p: BasePart, push: Vector3)
	p.Anchored = false
	p.CanQuery = false
	p.CanCollide = true
	p.CollisionGroup = "Debris"
	p.Parent = Arena.debrisFolder
	p.AssemblyLinearVelocity = push + Vector3.new(0, math.random() * 6 * M, 0)
	p.AssemblyAngularVelocity = Vector3.new(
		math.random() - 0.5,
		math.random() - 0.5,
		math.random() - 0.5
	) * 8
end

-- How long a dressed cover's model takes to sink out of sight when it breaks.
local COLLAPSE_SECONDS = 1.2

-- Sinks a broken cover's model into the ground, then removes it.
local function collapse(mesh: BasePart)
	mesh.Parent = Arena.debrisFolder
	mesh.CanCollide = false
	mesh.CanQuery = false
	local sunk = mesh.CFrame - Vector3.new(0, mesh.Size.Y, 0)
	local tween = TweenService:Create(
		mesh,
		TweenInfo.new(COLLAPSE_SECONDS, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
		{ CFrame = sunk }
	)
	tween.Completed:Once(function()
		mesh:Destroy()
	end)
	tween:Play()
end

-- Remove a broken cover's pieces after DEBRIS_LIFETIME, unless the level keeps them.
local function retireDebris(pieces: { BasePart })
	local theme = Arena.themes[Arena.map.id]
	if theme and theme.retireDebris then
		theme.retireDebris(pieces, DEBRIS_LIFETIME)
		return
	end
	task.delay(DEBRIS_LIFETIME, function()
		for _, p in pieces do
			if p.Parent then
				p:Destroy()
			end
		end
	end)
end

-- Count the cover once, including timber walls, whose surviving posts can still
-- be hit after the wall has levelled (damage.rs, structure_physics.rs).
local function destroyed(cover: CoverState, cause: any)
	if Arena.onFootprintChanged then
		Arena.onFootprintChanged(cover)
	end
	if cause and cause.owner then
		cause.owner.record.stats.coverDestroyed += 1
		if cover.def.kind == "Tree" then
			cause.owner.record.stats.trees += 1
		end
	end
	local theme = Arena.themes[Arena.map.id]
	if theme and theme.onDestroyed then
		theme.onDestroyed(cover)
	end
end

-- Intact cover models are direct children. Ruins still take part in shell
-- and navigation queries, but no longer hide bars over an entire footprint.
local function ruinsFolder(coverFolder: Instance): Instance
	local ruins = coverFolder:FindFirstChild("Ruins")
	if not ruins then
		ruins = Instance.new("Folder")
		ruins.Name = "Ruins"
		ruins.Parent = coverFolder
	end
	return ruins
end

-- A dressed house comes apart as the original's cottages do (HouseCollapse). Its
-- stand-ins and hitbox go at once, so tanks, shells and paths pass where it stood the
-- moment it breaks; its drawn model stays until its pieces take its place.
local function fallHouse(cover: CoverState, from: Vector3)
	local model = cover.model
	local drawn = {}
	for _, child in model:GetDescendants() do
		if child:IsA("MeshPart") then
			-- A single lethal hit can arrive before reveal. Keep staged
			-- bodies in the model until collapse takes ownership of them.
			if child.Transparency < 1 then
				table.insert(drawn, child)
			end
		elseif child:IsA("BasePart") then
			child:Destroy()
		end
	end
	Effect:FireAllClients({
		kind = "houseFall",
		position = Relief.lift(Vector3.new(cover.def.x * M, 0, cover.def.z * M)),
		share = if cover.def.home then HouseCollapse.ENTRY_SHARE else nil,
	})
	-- The ruin lies among the cover, where shells meet its stubs of wall.
	local arena = Arena.coverFolder
	local ruins = arena and ruinsFolder(arena)
	local debris = Arena.debrisFolder
	local theme = Arena.themes[Arena.map.id]
	local mapId = Arena.map.id
	task.spawn(function()
		local fell = ruins ~= nil
			and debris ~= nil
			and model.Parent ~= nil
			and HouseCollapse.collapse({
				mapId = mapId,
				cover = cover,
				from = from + Vector3.new(0, cover.def.y * M, 0),
				model = model,
				debris = debris :: Instance,
				ruins = ruins,
				retire = theme and theme.retireDebris,
				budget = Arena.map.rules.debrisBudget,
			})
		-- Building the pieces can yield after destroyed() opens the cells.
		-- Recheck the sills once installed, only for this house in this round.
		if
			fell
			and Arena.coverFolder == arena
			and Arena.covers[cover.id] == cover
			and cover.model == model
			and Arena.onFootprintChanged
		then
			Arena.onFootprintChanged(cover)
		end
		if not fell and model.Parent then
			for _, mesh in drawn do
				if mesh.Parent then
					collapse(mesh)
				end
			end
			model:Destroy()
		end
	end)
end

-- Break a cover apart: its parts fall as debris thrown away from `from`, a tree topples
-- and leaves its stump, a drum blows up.
local function destroy(cover: CoverState, from: Vector3, cause: any): ()
	cover.alive = false
	if Arena.beforeBreak then
		Arena.beforeBreak(cover)
	end
	local kind = cover.def.kind
	if
		Buildings.isHouse(cover.def)
		and cover.model:GetAttribute("Dressed") == true
		and HouseCollapse.has(Arena.map.id, cover.id)
	then
		fallHouse(cover, from)
		destroyed(cover, cause)
		-- An entry's roof hangs from the house's front wall and comes down with it
		-- (structure_physics.rs `let_go_entry`). The original's walls may outlast their
		-- roof; here an entry that has lost its roof is down, as a house is.
		for _, entry in Arena.covers do
			if entry.alive and entry.def.home == cover.id then
				entry.hp = 0
				destroy(entry, cover.position, cause)
			end
		end
		return
	end
	if
		kind == "Tower"
		and Arena.coverFolder
		and Arena.debrisFolder
		and cover.model:GetAttribute("Dressed") == true
		and TowerFall.has(Arena.map.id, cover)
	then
		local theme = Arena.themes[Arena.map.id]
		local ruins = ruinsFolder(Arena.coverFolder)
		local mapId = Arena.map.id
		local debris = Arena.debrisFolder :: Instance
		task.spawn(TowerFall.fall, {
			mapId = mapId,
			cover = cover,
			from = from,
			debris = debris,
			ruins = ruins,
			retire = theme and theme.retireDebris,
			budget = Arena.map.rules.debrisBudget,
		})
		destroyed(cover, cause)
		return
	end
	if
		kind == "Tree"
		and Arena.folder
		and Arena.debrisFolder
		and TreeFall.has(Arena.map.id, cover)
	then
		local theme = Arena.themes[Arena.map.id]
		local stump = TreeFall.fell({
			way = cause and cause.fallDirection,
			mapId = Arena.map.id,
			cover = cover,
			from = from,
			debris = Arena.debrisFolder :: Instance,
			keep = Arena.stumpFolder :: Instance,
			retire = theme and theme.retireDebris,
			budget = Arena.map.rules.debrisBudget,
		})
		if stump then
			stumps[cover] = stump
		end
		destroyed(cover, cause)
		return
	end
	local center = cover.position
	local away = Vector3.new(center.X - from.X, 0, center.Z - from.Z)
	away = if away.Magnitude > 1e-3 then away.Unit else Vector3.new(1, 0, 0)
	Effect:FireAllClients({
		kind = "break",
		position = Relief.lift(center),
		cover = kind,
		color = cover.def.color,
		size = if kind == "Cargo" then math.max(cover.def.w, cover.def.d) else nil,
	})

	if kind == "Cargo" or kind == "Drum" then
		-- CargoCrate already released the remaining sections. Neither a
		-- solid floor slab nor the drum's cylinder should become a fragment.
		cover.cargo = nil
		cover.model:Destroy()
		destroyed(cover, cause)
		if kind == "Drum" and Arena.onDrumExploded then
			Arena.onDrumExploded(cover, center, cause)
		end
		return
	end

	if kind == "Tree" then
		-- A stump remains for tanks to steer round; the rest falls away from the hit.
		local stumpHeight = 0.6 * M
		local ground = cover.def.y * M
		local stump = part({
			Name = "Stump",
			Shape = Enum.PartType.Cylinder,
			Size = Vector3.new(stumpHeight, 0.75 * M, 0.75 * M),
			CFrame = CFrame.new(center.X, ground + stumpHeight / 2, center.Z) * vertical(),
			Color = Color3.fromRGB(96, 66, 42),
			Material = Enum.Material.Wood,
			CanQuery = false,
			Parent = Arena.stumpFolder,
		})
		stump.CollisionGroup = "Cover"
		stumps[cover] = stump
		local pieces = {}
		local dressed = cover.model:GetAttribute("Dressed") == true
		for _, child in cover.model:GetChildren() do
			if child:IsA("BasePart") and child.Name ~= "Hitbox" and child.Name ~= "Hit" then
				if dressed and child.Transparency >= 1 then
					child:Destroy()
				else
					table.insert(pieces, child)
				end
			end
		end
		local root = pieces[1]
		for i = 2, #pieces do
			local w = Instance.new("WeldConstraint")
			w.Part0 = root
			w.Part1 = pieces[i]
			w.Parent = pieces[i]
		end
		for _, p in pieces do
			p.Anchored = false
			p.CanQuery = false
			p.CollisionGroup = "Debris"
			p.Parent = Arena.debrisFolder
		end
		root.AssemblyAngularVelocity = Vector3.new(away.Z, 0, -away.X) * 1.6
		root.AssemblyLinearVelocity = away * 2 * M
		retireDebris(pieces)
		cover.model:Destroy()
		destroyed(cover, cause)
		return
	end

	local pieces = {}
	local dressed = cover.model:GetAttribute("Dressed") == true
	for _, child in cover.model:GetDescendants() do
		if child:IsA("BasePart") then
			if child.Name == "Hitbox" or child.Name == "Hit" then
				continue
			end
			if dressed and child:IsA("MeshPart") and child.Transparency < 1 then
				-- The original's model is one mesh: it collapses into the ground
				-- while its stand-in blocks fly off as the debris.
				collapse(child)
				continue
			end
			if dressed then
				child.Transparency = 0
				local shownShadow = child:GetAttribute("ShownShadow")
				if shownShadow ~= nil then
					child.CastShadow = shownShadow == true
				end
			end
			local outward = (child.Position - center) * Vector3.new(1, 0, 1)
			local push = away * 5 * M
				+ (if outward.Magnitude > 1e-3 then outward.Unit * 3 * M else Vector3.zero)
			toDebris(child, push)
			table.insert(pieces, child)
		end
	end
	retireDebris(pieces)
	cover.model:Destroy()
	destroyed(cover, cause)
end

-- How a timber wall's break reaches the arena: its fallen members lie with the other
-- debris, and a levelled wall counts as destroyed while what is left of it stands.
local function timberContext(cause: any): TimberWall.Context
	local theme = Arena.themes[Arena.map.id]
	return {
		covers = Arena.covers,
		debris = Arena.debrisFolder :: Instance,
		retire = theme and theme.retireDebris,
		budget = Arena.map.rules.debrisBudget,
		changed = Arena.onFootprintChanged,
		levelled = function(cover: CoverState)
			cover.alive = false
			-- Moving the model keeps its standing posts hittable and signals
			-- Cover.ChildRemoved to WorldHud.
			cover.model.Parent = ruinsFolder(Arena.coverFolder :: Instance)
			destroyed(cover, cause)
		end,
	}
end

-- The timber wall member `instance` stands for, standing, with its cover and wall;
-- a levelled wall's members still count (its posts stand on).
function Arena.timberMember(instance: Instance): (CoverState?, TimberWall.Wall?, number?)
	local model = instance.Parent
	if not (model and model:IsA("Model")) or not Arena.debrisFolder then
		return nil, nil, nil
	end
	local id = model:GetAttribute("CoverId")
	local cover = if type(id) == "number" then Arena.covers[id] else nil
	if not cover or cover.model ~= model then
		return nil, nil, nil
	end
	local wall, index = TimberWall.memberOf(cover, instance)
	return cover, wall, index
end

-- A round of `amount` striking member `index` of `wall` at `point`, flying `along`
-- (a flat unit vector); `force` breaks it whatever its strength. Returns whether it broke.
function Arena.strikeTimber(
	wall: TimberWall.Wall,
	index: number,
	amount: number,
	force: boolean,
	point: Vector3,
	along: Vector3,
	cause: any
): boolean
	return TimberWall.strike(wall, index, amount, force, point, along, timberContext(cause))
end

local function cargoContext(): CargoCrate.Context
	local theme = Arena.themes[Arena.map.id]
	return {
		folder = Arena.debrisFolder :: Instance,
		budget = Arena.map.rules.debrisBudget,
		retire = theme and theme.retireDebris,
	}
end

local function cargoChanged(cover: CoverState, at: Vector3, cause: any)
	if cover.cargo and cover.cargo.state.base <= 0 then
		cover.hp = 0
		destroy(cover, at, cause)
	elseif Arena.onFootprintChanged then
		Arena.onFootprintChanged(cover)
	end
end

function Arena.strikeCargo(
	cover: CoverState,
	at: Vector3,
	damage: number,
	force: boolean,
	cause: any,
	contact: Instance?
): boolean
	local broke, changed = CargoCrate.hit(cover, at, damage, force, contact, cargoContext())
	if changed then
		cargoChanged(cover, at, cause)
	end
	return broke
end

local function blastCargo(at: Vector3, blast: TimberWall.Blast, cause: any)
	for _, cover in cargoCovers do
		if not cover.alive or Buildings.gap(cover.def, at.X / M, at.Z / M) >= blast.reach then
			continue
		end
		-- A non-colliding crate cannot be hit by the blast.
		local box = cover.model:FindFirstChild("Crate")
		if box and box:IsA("BasePart") and not box.CanCollide then
			continue
		end
		if CargoCrate.blast(cover, at, blast, cargoContext()) then
			cargoChanged(cover, at, cause)
		end
	end
end

-- A shell of `damage` bursting at `point` among the structures (HE_BLAST_RADIUS).
function Arena.structureBurst(point: Vector3, damage: number, cause: any)
	if Arena.debrisFolder then
		local blast = TimberWall.shellBurst(damage)
		HouseCollapse.blast(Relief.lift(point), blast.reach, blast.throw)
		TimberWall.blast(Arena.covers, point, blast, timberContext(cause))
		blastCargo(point, blast, cause)
	end
end

-- Damage a cover; returns true if it broke. Boundaries never break.
function Arena.damage(cover: CoverState, amount: number, from: Vector3, cause: any): boolean
	if not cover.alive or cover.hp == math.huge then
		return false
	end
	if cover.def.kind == "Cargo" and Arena.debrisFolder then
		Arena.strikeCargo(cover, from, amount, false, cause, nil)
		return not cover.alive
	end
	if cover.def.kind == "Timber" and cover.def.members and Arena.debrisFolder then
		-- A blow that names no member strikes the one nearest it.
		local wall, index = TimberWall.nearest(cover, from)
		if wall and index then
			local along = (cover.position - from) * Vector3.new(1, 0, 1)
			along = if along.Magnitude > 1e-3 then along.Unit else Vector3.new(0, 0, -1)
			TimberWall.strike(wall, index, amount, false, from, along, timberContext(cause))
			return not cover.alive
		end
	end
	cover.hp -= amount
	if cover.hp <= 0 then
		destroy(cover, from, cause)
		return true
	end
	if Buildings.isHouse(cover.def) then
		-- The blow shows on it: the walls nearest it break out as its hit points go.
		-- Preserve the triggering hit's credit when mesh loading defers the collapse.
		local function level()
			cover.hp = 0
			destroy(cover, from, cause)
		end
		if
			HouseCollapse.strike(
				Arena.map.id,
				cover,
				from,
				1 - cover.hp / cover.def.hp,
				Arena.debrisFolder,
				level
			)
		then
			level()
		end
		return not cover.alive
	elseif
		cover.def.kind == "Tree"
		and Arena.debrisFolder
		and TreeFall.has(Arena.map.id, cover)
	then
		-- The crown shakes, and the boughs its damage stage has lost drop.
		local theme = Arena.themes[Arena.map.id]
		TreeFall.hit(
			Arena.map.id,
			cover,
			from,
			Arena.debrisFolder :: Instance,
			theme and theme.retireDebris
		)
	end
	return false
end

-- A shell leaves a tank-only stump. Running down a sapling also
-- removes that footprint, even if a shell felled it earlier.
function Arena.runDown(cover: CoverState, direction: Vector3, owner: any): boolean
	if not cover.def.ramRadius or (not cover.alive and not stumps[cover]) then
		return false
	end
	if cover.alive then
		local from = Vector3.new(cover.position.X, 0.4 * M, cover.position.Z) - direction * M
		Arena.damage(
			cover,
			cover.hp,
			from,
			{ owner = owner, ownerLife = owner.life, fallDirection = direction }
		)
	end
	local stump = stumps[cover]
	if stump then
		stump:Destroy()
		stumps[cover] = nil
		if Arena.onFootprintChanged then
			Arena.onFootprintChanged(cover)
		end
	end
	return true
end

function Arena.isDestructible(cover: CoverState): boolean
	return cover.hp ~= math.huge
end

-- A blast of `weapon` dealing `amount` at `position` (studs) on every standing building
-- in its reach, as the original's structure blast meets one (Buildings.blastDamage): a
-- rocket's, a mine's or a drum's, or a tank blowing up beside it ("Death", amount 1).
function Arena.blastBuildings(position: Vector3, weapon: string, amount: number, cause: any)
	-- Timber walls take the original's structure blast member by member: a rocket's and
	-- a mine's over STRUCTURE_BLAST_REACH of their radius, falling off evenly, a drum's
	-- and a dying tank's as their own (combat_rules.rs), a metre up (BLAST_HEIGHT).
	local structure = GameData.structure
	local radius = if weapon == "Rocket"
		then Config.Combat.rocketBlastRadius / M
		elseif weapon == "Mine" then Config.Mine.blastRadius / M
		else nil
	local big = if weapon == "Drum"
		then structure.drumBlast
		elseif weapon == "Death" then structure.deathBlast
		else nil
	local blast: TimberWall.Blast? = if radius
		then {
			pressure = amount,
			reach = radius * structure.blastReach,
			core = nil,
			shatter = structure.blastCore,
			throw = TimberWall.looseThrow(amount),
		}
		elseif big then {
			pressure = big.pressure,
			reach = big.reach,
			core = big.core,
			shatter = big.shatter,
			throw = big.throw,
		}
		else nil
	if blast and Arena.debrisFolder then
		local at = Vector3.new(position.X, structure.blastHeight * M, position.Z)
		HouseCollapse.blast(Relief.lift(at), blast.reach, blast.throw)
		TimberWall.blast(Arena.covers, at, blast, timberContext(cause))
		blastCargo(at, blast, cause)
	end
	for _, cover in Arena.covers do
		if cover.alive and Arena.isDestructible(cover) then
			local damage =
				Buildings.blastDamage(cover.def, weapon, amount, position.X / M, position.Z / M)
			if damage and damage > 0 then
				Arena.damage(cover, damage, position, cause)
			end
		end
	end
end

return Arena
