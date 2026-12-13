--!strict
-- Keep the exported whole model until a face actually comes away. Only
-- damaged crates need individual boards and open, queryable frames.
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Config = require(Shared.Config)
local Rules = require(Shared.CargoRules)
local Fallen = require(script.Parent.FallenPieces)
local M, C = Config.M, Config.Structure.cargo
local Cargo = {}
local V = Vector3.new
local CF = CFrame.new
-- crate_model.rs: wood shades, steel bands, diagonal and board seams.
local TONES = { 0.87, 0.93, 0.99, 1.05 }
local BATTEN = Color3.fromHex("d2b07c")
local SKID = Color3.fromHex("6e5139")
local STEEL = Color3.fromHex("3b4044")
local SEAM = 0.012
local FLOOR = 0.04
local GAP = 0.02
local cosmetic = Random.new()
local BRACE = 0.13
local STRAP = 0.07
local STRAP_HEIGHT = 0.012

type Parts = { BasePart }
type Section = { solid: Parts, trim: Parts }
export type Crate = {
	state: Rules.State,
	origin: CFrame,
	walls: { Section },
	panels: { Parts },
	lid: Section,
	base: Parts,
}
export type Context = { folder: Instance, budget: number?, retire: ((Parts, number) -> ())? }

local function section(): Section
	return { solid = {}, trim = {} }
end

local function wood(paint: Color3, row: number): Color3
	local tone = TONES[(row - 1) % #TONES + 1]
	return Color3.new(paint.R * tone, paint.G * tone, paint.B * tone)
end

local function board(
	parts: Parts,
	name: string,
	cf: CFrame,
	size: Vector3,
	color: Color3,
	trim: boolean?
): BasePart
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.CanTouch = false
	p.CanCollide = not trim
	p.CanQuery = not trim
	p.CollisionGroup = "Cover"
	p.Material = if color == STEEL then Enum.Material.Metal else Enum.Material.Wood
	p.Color = color
	p.Size = size * M
	p.CFrame = cf
	table.insert(parts, p)
	return p
end

-- crate_layout.rs uses metres. Keep the rotations and scale only translations.
local function studs(cf: CFrame): CFrame
	return cf.Rotation + cf.Position * M
end

local function lidPanel(
	cf: CFrame,
	w: number,
	d: number,
	color: Color3,
	front: boolean,
	back: boolean
): Section
	local panel = section()
	local rows = math.max(1, math.round(d / C.pitch))
	local pitch = d / rows
	for row = 1, rows do
		board(
			panel.solid,
			"CargoLid",
			cf * CF(0, 0, ((row - 0.5) * pitch - d / 2) * M),
			V(w, C.lid, pitch - SEAM),
			wood(color, row)
		)
	end
	local height = (C.lid + C.batten) / 2
	for _, sign in { -1, 1 } do
		board(
			panel.trim,
			"LidRim",
			cf * CF(sign * (w - C.edge) * M / 2, height * M, 0),
			V(C.edge, C.batten, d),
			BATTEN,
			true
		)
		if (sign < 0 and back) or (sign > 0 and front) then
			board(
				panel.trim,
				"LidRim",
				cf * CF(0, height * M, sign * (d - C.edge) * M / 2),
				V(w - 2 * C.edge, C.batten, C.edge),
				BATTEN,
				true
			)
		end
		board(
			panel.trim,
			"Band",
			cf * CF(sign * w * 0.3 * M, (height + (C.batten + STRAP_HEIGHT) / 2) * M, 0),
			V(STRAP, STRAP_HEIGHT, d),
			STEEL,
			true
		)
	end
	return panel
end

local function wallPanel(
	cf: CFrame,
	def,
	w: number,
	h: number,
	strapped: boolean,
	outer: number?
): (Section, Parts)
	local frame = section()
	local boards: Parts = {}

	local edge = C.edge
	for _, sign in { -1, 1 } do
		board(
			frame.solid,
			"CargoFrame",
			cf * CF(0, sign * (h - edge) * M / 2, C.batten * M / 2),
			V(w, edge, C.batten),
			BATTEN
		)
		if outer and sign ~= outer then
			continue
		end
		board(
			frame.solid,
			"CargoFrame",
			cf * CF(sign * (w - edge) * M / 2, 0, C.batten * M / 2),
			V(edge, h - 2 * edge, C.batten),
			BATTEN
		)
		if strapped then
			board(
				frame.trim,
				"Band",
				cf * CF(sign * w * 0.3 * M, 0, (C.batten + STRAP_HEIGHT / 2) * M),
				V(STRAP, h, STRAP_HEIGHT),
				STEEL,
				true
			)
		end
	end
	if not outer then
		local dx, dy = w - 2 * edge, h - 2 * edge
		board(
			frame.trim,
			"Brace",
			cf * CF(0, 0, C.batten * M / 2) * CFrame.Angles(0, 0, math.atan2(dy, dx)),
			V(math.sqrt(dx * dx + dy * dy), BRACE, C.batten),
			BATTEN,
			true
		)
	end
	local rows = math.clamp(math.round((def.h - C.base - C.lid) / C.pitch), 3, 10)
	local pitch = h / rows
	for row = 1, rows do
		board(
			boards,
			"CargoBoard",
			cf * CF(0, ((row - 0.5) * pitch - h / 2) * M, -C.plank * M / 2),
			V(w, pitch - SEAM, C.plank),
			wood(def.color, row)
		)
	end
	return frame, boards
end

local function build(cover, crate: Crate)
	local model, def, origin = cover.model, cover.def, crate.origin
	-- A late scenery load must not put the unbroken model back on top.
	model:SetAttribute("Dressed", true)
	model:ClearAllChildren()
	for side = 1, 4 do
		local plane, w, h = Rules.face(def, side)
		local cf = origin * studs(plane)
		local frame, boards = wallPanel(cf, def, w, h, side <= 2, nil)
		crate.walls[side], crate.panels[side] = frame, boards
		for _, parts in { boards, frame.solid, frame.trim } do
			for _, p in parts do
				p:SetAttribute("Face", side)
				p.Parent = model
			end
		end
	end
	crate.lid =
		lidPanel(origin * CF(0, (def.h - C.lid / 2) * M, 0), def.w, def.d, def.color, true, true)
	local offsets = if def.w >= C.wide then { -0.36, 0, 0.36 } else { -0.34, 0.34 }
	for _, offset in offsets do
		board(
			crate.base,
			"CargoSkid",
			origin * CF(def.w * offset * M, (C.base - FLOOR) * M / 2, 0),
			V(C.skid, C.base - FLOOR, def.d),
			SKID
		)
	end
	board(
		crate.base,
		"CargoFloor",
		origin * CF(0, (C.base - FLOOR / 2) * M, 0),
		V(def.w, FLOOR, def.d),
		SKID
	)
	for _, parts in { crate.base, crate.lid.solid, crate.lid.trim } do
		for _, p in parts do
			p.Parent = model
		end
	end
end

local function release(
	piece: Section,
	context: Context,
	velocity: Vector3,
	spin: Vector3,
	watch: ((Fallen.Fallen, number) -> ())?
)
	Fallen.makeRoom(1, context.budget)
	Fallen.drop({
		parts = piece.solid,
		carried = piece.trim,
		folder = context.folder,
		velocity = velocity * M,
		spin = spin,
		watch = watch,
		life = C.life + cosmetic:NextNumber() * C.spread,
		deadline = C.deadline,
		retire = context.retire,
	})
end

-- LANDING in crate_structure.rs: keep each section together in flight.
-- Only split it when contact takes away enough downward speed.
local function onLanding(piece: Section, center: CFrame, split: (CFrame) -> ())
	local offset = piece.solid[1].CFrame:ToObjectSpace(center)
	local previous = 0
	return function(fallen: Fallen.Fallen)
		local speed = fallen.root.AssemblyLinearVelocity.Y / M
		if previous < -C.landingSpeed and speed - previous > C.landingSpeed then
			local cf = piece.solid[1].CFrame * offset
			local parts = fallen.parts
			Fallen.forget(fallen)
			for _, p in parts do
				p:Destroy()
			end
			split(cf)
		end
		previous = speed
	end
end

local function fallLid(crate: Crate, def, context: Context)
	local center = crate.origin * CF(0, (def.h - C.lid / 2) * M, 0)
	local split = onLanding(crate.lid, center, function(cf)
		for i = -1, 1 do
			local panel = lidPanel(
				cf * CF(0, 0, i * def.d * M / 3),
				def.w,
				def.d / 3 - GAP,
				def.color,
				i == 1,
				i == -1
			)
			release(panel, context, cf.ZVector * i * 1.1 + V(0, 0.9, 0), cf.XVector * i * 1.6, nil)
		end
	end)
	release(crate.lid, context, Vector3.zero, V(0.7, 0.3, -0.4), split)
	crate.lid = section()
end

local function fallWall(
	frame: Section,
	boards: Parts,
	def,
	side: number,
	cf: CFrame,
	context: Context
)
	local split = nil
	if side <= 2 and #boards > 0 then
		-- Front and back tear at opposite thirds. End walls stay whole.
		local _, width, height = Rules.face(def, side)
		split = onLanding(frame, cf, function(landed)
			for _, sign in { -1, 1 } do
				local shortSide = if side == 1 then -1 else 1
				local span = if sign == shortSide then width / 3 else 2 * width / 3
				local center = landed * CF(sign * (width - span) * M / 2, 0, 0)
				local part, slats = wallPanel(center, def, span - GAP, height, true, sign)
				for _, p in slats do
					table.insert(part.solid, p)
				end
				release(
					part,
					context,
					landed.XVector * sign + V(0, 0.6, 0),
					landed.ZVector * sign,
					nil
				)
			end
		end)
	end
	for _, p in boards do
		table.insert(frame.solid, p)
	end
	release(frame, context, cf.ZVector * 2.1 + V(0, 0.8, 0), cf.XVector * 2.8, split)
end

local function get(cover): Crate
	if not cover.cargo then
		local def = cover.def
		cover.cargo = {
			state = Rules.new(),
			origin = CF(def.x * M, 0, def.z * M) * CFrame.Angles(0, def.turn, 0),
			walls = {},
			panels = {},
			base = {},
			lid = section(),
		}
	end
	return cover.cargo
end

-- Detached boards tumble separately. When the battens fail first, the
-- remaining boards travel with their frame as a full wall.
local function detach(cover, crate: Crate, context: Context): boolean
	local state = crate.state
	local changed = false
	for side = 1, 4 do
		if state.boards[side] > 0 then
			continue
		end
		if not crate.walls[side] then
			build(cover, crate)
		end
		local frame, boards = crate.walls[side], crate.panels[side]
		local plane = Rules.face(cover.def, side)
		local cf = crate.origin * studs(plane)
		if state.frames[side] <= 0 and #frame.solid > 0 then
			fallWall(frame, boards, cover.def, side, cf, context)
			crate.walls[side] = section()
			changed = true
		elseif #boards > 0 then
			for row, p in boards do
				-- Blow the sheathing into the hold, clear of the edge battens.
				local kick = 1.6 + (row % 4) * 0.45
				release(
					{ solid = { p }, trim = {} },
					context,
					-cf.ZVector * kick + V(0, 0.35 * row, 0),
					cf.XVector * (row % 3 - 1) * 4 + Vector3.yAxis * (row % 2 - 0.5) * 2,
					nil
				)
			end
			changed = true
		end
		crate.panels[side] = {}
	end
	if state.lid <= 0 then
		if not crate.walls[1] then
			build(cover, crate)
		end
		if #crate.lid.solid > 0 then
			fallLid(crate, cover.def, context)
			changed = true
		end
	end
	if state.base <= 0 then
		-- Leave the skids, never a floating full-size floor slab.
		for _, p in crate.base do
			if p.Name == "CargoSkid" then
				release({ solid = { p }, trim = {} }, context, Vector3.zero, Vector3.zero, nil)
			end
		end
	end
	return changed
end

function Cargo.hit(
	cover,
	at: Vector3,
	damage: number,
	force: boolean,
	part: Instance?,
	context: Context
): (boolean, boolean)
	local crate = get(cover)
	local face = part and part:GetAttribute("Face")
	local broke = Rules.strike(
		crate.state,
		cover.def,
		crate.origin:PointToObjectSpace(at) / M,
		damage,
		force,
		face,
		part and part.Name == "CargoFrame"
	)
	return broke, detach(cover, crate, context)
end

function Cargo.blast(cover, at: Vector3, blast: Rules.Blast, context: Context): boolean
	local crate = get(cover)
	Rules.blast(crate.state, cover.def, crate.origin:PointToObjectSpace(at) / M, blast)
	return detach(cover, crate, context)
end

return Cargo
