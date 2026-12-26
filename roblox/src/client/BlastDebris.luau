--!strict
-- What a fiery blast throws besides its fire, ported from crates/render's
-- effects/particles.rs (`clods`, `scrap`): clods of the ground flung up and out of the
-- fire, a few still glowing, and a kill's torn hull plate, hot for a moment, that fall
-- back, bounce, slide to a stop and lie round the scorch, shrinking away at the end of
-- their lives. A burnout's hull holds together and throws none. BlastLook.luau holds the
-- numbers.
--
-- A clod is a corner wedge, faceted and pointed like the original's jagged shard
-- (particles.rs `shard_mesh`), where a box read as square confetti on the grass; a
-- torn plate stays a thin box.
--
-- Each piece is a small anchored part this client moves along the original's path
-- (its own gravity, bounce and slide, not Roblox physics), all of them in one
-- BulkMoveTo a frame; a piece lying still is not moved again. The pool holds at most
-- MAX_PIECES, the oldest making room; a new round clears it.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local BlastLook = require(Shared.BlastLook)
local Config = require(Shared.Config)
local Relief = require(Shared.Relief)

local M = Config.M
local BlastDebris = {}

-- Pieces alive at once: about four kills' clods and scrap.
local MAX_PIECES = 96
-- A piece counts as lying still below this slide speed (m/s), as the original's records.
local LYING_SPEED = 0.05
-- A fall faster than this (m/s) bounces; a slower one stops.
local BOUNCE_SPEED = 1.5
-- Clods start this high over the ground (m), scrap from the hull's middle.
local CLOD_HEIGHT = 0.6
local SCRAP_HEIGHT = 1.0
-- A size change smaller than this share is not written.
local SIZE_STEP = 0.03
-- A hot piece shows as glowing neon while it is at least this hot.
local NEON_HEAT = 0.12

type Piece = {
	-- The shape it shows: `box` for a plate, `shard` for a clod.
	part: BasePart,
	box: Part,
	shard: CornerWedgePart,
	active: boolean,
	-- Position (m, world; y over `ground`), velocity (m/s).
	x: number,
	y: number,
	z: number,
	vx: number,
	vy: number,
	vz: number,
	ground: number,
	life: number,
	max: number,
	size: number,
	color: { number },
	hot: number,
	plate: boolean,
	-- Its own turn (rad), fixed for its life.
	turn: number,
	lying: boolean,
	shownSize: number,
	shownHeat: number,
}

local folder: Instance
local pieces: { Piece } = {}
local cursor = 1
local clock = 0
local random = Random.new()
local moveParts: { BasePart } = {}
local moveFrames: { CFrame } = {}

local function color3(linear: { number }): Color3
	local r, g, b = BlastLook.toSrgb(linear)
	return Color3.new(r, g, b)
end

local function hidden(part: BasePart): BasePart
	part.Name = "BlastPiece"
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Transparency = 1
	part.Size = Vector3.one * 0.2
	part.Parent = folder
	return part
end

local function makePiece(): Piece
	local box = hidden(Instance.new("Part")) :: Part
	local shard = hidden(Instance.new("CornerWedgePart")) :: CornerWedgePart
	return {
		part = shard,
		box = box,
		shard = shard,
		active = false,
		x = 0,
		y = 0,
		z = 0,
		vx = 0,
		vy = 0,
		vz = 0,
		ground = 0,
		life = 0,
		max = 1,
		size = 0.1,
		color = { 0, 0, 0 },
		hot = 0,
		plate = false,
		turn = 0,
		lying = false,
		shownSize = -1,
		shownHeat = -1,
	}
end

-- The next slot: a free one, a new one while the pool has room, else the oldest.
local function take(): Piece
	if #pieces < MAX_PIECES then
		local piece = makePiece()
		table.insert(pieces, piece)
		return piece
	end
	local piece = pieces[cursor]
	cursor = cursor % MAX_PIECES + 1
	return piece
end

local function launch(
	foot: Vector3,
	height: number,
	velocity: Vector3,
	life: number,
	size: number,
	color: number,
	hot: number,
	plate: boolean
)
	local p = take()
	p.active = true
	p.x, p.z = foot.X / M, foot.Z / M
	p.ground = foot.Y / M
	p.y = height
	p.vx, p.vy, p.vz = velocity.X, velocity.Y, velocity.Z
	p.life, p.max = life, life
	p.size = size
	p.color = BlastLook.linear(color)
	p.hot = hot
	p.plate = plate
	p.turn = random:NextNumber() * 2 * math.pi
	p.lying = false
	p.shownSize = -1
	p.shownHeat = -1
	local part: BasePart = if plate then p.box else p.shard
	if p.part ~= part then
		p.part.Transparency = 1
		p.part = part
	end
	part.Material = if plate then Enum.Material.Metal else Enum.Material.Slate
	part.Transparency = 0
end

-- A blast of `kind` at `foot` (studs, on the ground) of `size` (m) on ground throwing
-- `dust` (sRGB hex): its clods, and a kill's scrap.
function BlastDebris.throw(kind: string, foot: Vector3, size: number, dust: number)
	if kind == "Burnout" then
		return
	end
	local clods = BlastLook.clodColors(dust)
	local speed = 2 * math.min(size, 7)
	for i = 0, BlastLook.CLODS - 1 do
		local life = BlastLook.CLOD_LIFE[1] + random:NextNumber() * BlastLook.CLOD_LIFE[2]
		local velocity = Vector3.new(
			(random:NextNumber() - 0.5) * speed,
			3.5 + random:NextNumber() * 5,
			(random:NextNumber() - 0.5) * speed
		)
		local clodSize = BlastLook.CLOD_SIZE[1] + random:NextNumber() * BlastLook.CLOD_SIZE[2]
		-- A few embers among dark clods, so they read as earth flung out of the fire.
		local hot = if i % 4 == 0 then BlastLook.CLOD_HOT else 0
		launch(foot, CLOD_HEIGHT, velocity, life, clodSize, clods[i % #clods + 1], hot, false)
	end
	if kind ~= "Tank" then
		return
	end
	for i = 0, BlastLook.SCRAP - 1 do
		local life = BlastLook.SCRAP_LIFE[1] + random:NextNumber() * BlastLook.SCRAP_LIFE[2]
		local angle = (i + random:NextNumber() * 0.8) * 2 * math.pi / BlastLook.SCRAP
		local out = 2.5 + random:NextNumber() * 3.5
		local velocity =
			Vector3.new(math.cos(angle) * out, 2 + random:NextNumber() * 3, math.sin(angle) * out)
		local scrapSize = BlastLook.SCRAP_SIZE[1] + random:NextNumber() * BlastLook.SCRAP_SIZE[2]
		local colors = BlastLook.SCRAP_COLORS
		launch(
			foot,
			SCRAP_HEIGHT,
			velocity,
			life,
			scrapSize,
			colors[i % #colors + 1],
			BlastLook.SCRAP_HOT,
			i % 2 == 0
		)
	end
end

local function park(p: Piece)
	p.active = false
	p.part.Transparency = 1
end

-- Clear every piece (a new round).
function BlastDebris.clear()
	for _, p in pieces do
		if p.active then
			park(p)
		end
	end
end

-- Pieces flying or lying, for checks.
function BlastDebris.count(): number
	local count = 0
	for _, p in pieces do
		if p.active then
			count += 1
		end
	end
	return count
end

-- The piece's look: its size (shrinking away at the end), and its glow while hot.
local function dress(p: Piece)
	local size = p.size * math.min(p.life / p.max / BlastLook.CLOD_SHRINK, 1)
	if math.abs(size - p.shownSize) > p.size * SIZE_STEP then
		p.shownSize = size
		local stretch = if p.plate then BlastLook.PLATE_STRETCH else BlastLook.CHIP_STRETCH
		p.part.Size = Vector3.new(stretch[1], stretch[2], stretch[3]) * (size * M)
	end
	local heat = 0
	if p.hot > 0 then
		local glow = math.clamp(1 - (p.max - p.life) / p.hot, 0, 1)
		heat = glow * glow
	end
	if heat ~= p.shownHeat then
		p.shownHeat = heat
		if heat >= NEON_HEAT then
			-- A hot piece shines through its own colour and cools to it.
			local c, g = p.color, BlastLook.CLOD_GLOW
			p.part.Material = Enum.Material.Neon
			p.part.Color = color3(BlastLook.toneMap({
				c[1] * (1 - 0.8 * heat) + g[1] * heat,
				c[2] * (1 - 0.8 * heat) + g[2] * heat,
				c[3] * (1 - 0.8 * heat) + g[3] * heat,
			}))
		else
			p.part.Material = if p.plate then Enum.Material.Metal else Enum.Material.Slate
			p.part.Color = color3(p.color)
		end
	end
end

local function step(dt: number)
	clock += dt
	local keep = math.exp(-BlastLook.SLIDE_DRAG * dt)
	for _, p in pieces do
		if not p.active then
			continue
		end
		p.life -= dt
		if p.life <= 0 then
			park(p)
			continue
		end
		local rest = p.size * (if p.plate then BlastLook.PLATE_REST * 2 else BlastLook.CHIP_REST)
		p.x += p.vx * dt
		p.z += p.vz * dt
		if Relief.active then
			-- Its floor follows the slope it is thrown over: a flying piece keeps its place
			-- in the air, a sliding one keeps to the ground.
			local ground = Relief.height(p.x * M, p.z * M) / M
			if p.vy ~= 0 then
				p.y += p.ground - ground
			end
			p.ground = ground
		end
		if p.vy == 0 and p.y <= rest then
			-- On the ground: it slides to a stop.
			p.vx *= keep
			p.vz *= keep
		else
			p.y += p.vy * dt
			p.vy -= BlastLook.PIECE_GRAVITY * dt
			if p.y < rest and p.vy < 0 then
				p.y = rest
				p.vy = if p.vy < -BOUNCE_SPEED then -p.vy * BlastLook.CLOD_BOUNCE else 0
				p.vx *= BlastLook.CLOD_SLIDE
				p.vz *= BlastLook.CLOD_SLIDE
			end
		end
		dress(p)
		local lying = p.vy == 0 and math.abs(p.vx) + math.abs(p.vz) < LYING_SPEED
		if lying and p.lying then
			continue
		end
		p.lying = lying
		local spin = p.turn * 1.7
		local turn: CFrame
		if lying then
			-- It lies flat where it came to rest, never balanced on an edge.
			local tilt = 0.12 * math.sin(spin)
			turn = CFrame.fromEulerAnglesXYZ(tilt, spin, tilt * 0.7)
		else
			local tumble = math.min(math.abs(p.vx) + math.abs(p.vz) + math.abs(p.vy), 6)
			local angle = clock * tumble * 0.8
			turn = CFrame.fromEulerAnglesXYZ(angle + spin, angle * 0.7 + spin * 0.5, spin)
		end
		table.insert(moveParts, p.part)
		table.insert(moveFrames, CFrame.new(p.x * M, (p.ground + p.y) * M, p.z * M) * turn)
	end
	if #moveParts > 0 then
		workspace:BulkMoveTo(moveParts, moveFrames, Enum.BulkMoveMode.FireCFrameChanged)
		table.clear(moveParts)
		table.clear(moveFrames)
	end
end

function BlastDebris.init(effects: Instance)
	folder = effects
	RunService.RenderStepped:Connect(step)
end

return BlastDebris
