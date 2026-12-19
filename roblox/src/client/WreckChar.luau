--!strict
-- Chars a wreck's paint as it burns (WreckPaint: the original's scorch and its aging
-- charring). The tanks take their paint from their meshes' vertex colours, which a
-- part's colour only darkens, so each wreck piece's mesh is opened as an EditableMesh,
-- its vertex colours charred, and the result worn in its place, in a few steps over the
-- original's aging rather than every frame. A mesh is charred once for every step, and
-- every wreck of the same model shares the result. Each step is turned into data-model
-- content and the editable freed at once, so wrecks spend none of the client's small
-- editable-mesh budget.
--
-- The tanks on the field are charred ahead, one mesh at a time in the background, so a
-- model's first death already wears its char.

local AssetService = game:GetService("AssetService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local PerfTier = require(Shared.PerfTier)
local WreckPaint = require(Shared.WreckPaint)

local M = Config.M
local WreckChar = {}

-- The ages (s after the death) a wreck's char steps to: at the death, partway and
-- once the original's aging ends.
local STEPS = { 0, 1.2, WreckPaint.AGING_SECONDS }
-- Charred meshes kept while no wreck wears them, the least recently worn going first.
local MAX_IDLE = 80
-- The uploaded tank meshes have many faces sharing a colour. Counting only
-- new colours let an entire hull run in a frame. Share one CPU allowance
-- across background preparation and every simultaneous wreck.
local FRAME_SECONDS = 0.0006
local FACE_BATCH = 32
local COLOR_BATCH = 128
local frame = -1
local spent = 0

local function checkpoint(started: number): number
	local now = os.clock()
	if frame ~= time() then
		frame = time()
		spent = 0
	end
	spent += now - started
	while spent >= FRAME_SECONDS and frame == time() do
		task.wait()
	end
	return os.clock()
end
-- How long a wreck waits (s) for a mesh another wreck or the warm-up is charring.
local SHARED_WAIT = 10
-- A tank is charred ahead this long (s) after it appears, once the round has settled.
local PREPARE_DELAY = 3

type Charred = { part: MeshPart, users: number, idleSince: number }
type Piece = {
	part: MeshPart,
	-- The uploaded mesh it was built with.
	mesh: string,
	-- The part in the wreck's own frame: on the ground under the hull's centre.
	frame: CFrame,
	size: Vector3,
	worn: string?,
}

local charred: { [string]: Charred } = {}
local building: { [string]: boolean } = {}
local failed: { [string]: boolean } = {}
local warned = false

local function warnOnce(message: string)
	if not warned then
		warned = true
		warn(`WreckChar: {message}`)
	end
end

local function keyOf(mesh: string, step: number): string
	return `{mesh}#{step}`
end

-- `piece`'s mesh charred at every step, as MeshParts to apply, or nil.
local function build(piece: Piece): { MeshPart }?
	local opened, editable =
		pcall(AssetService.CreateEditableMeshAsync, AssetService, Content.fromUri(piece.mesh))
	if not opened or not editable then
		warnOnce(tostring(editable))
		return nil
	end
	local mesh = editable :: EditableMesh
	-- An uploaded mesh is stored at its own scale; the part stretches its bounds to
	-- its size.
	local center = mesh:GetCenter()
	local extent = mesh:GetSize():Max(Vector3.one * 1e-6)
	local started = os.clock()
	local scale = piece.size / extent
	-- Every colour's scorched paint and the char it ages toward, once.
	local ids: { number } = {}
	local starts: { Vector3 } = {}
	local chars: { Vector3 } = {}
	local done: { [number]: boolean } = {}
	for index, face in mesh:GetFaces() do
		if index % FACE_BATCH == 0 then
			started = checkpoint(started)
		end
		local colors = mesh:GetFaceColors(face)
		if done[colors[1]] and done[colors[2]] and done[colors[3]] then
			continue
		end
		local vertices = mesh:GetFaceVertices(face)
		local normals = mesh:GetFaceNormals(face)
		for i = 1, 3 do
			local color = colors[i]
			if color and not done[color] then
				done[color] = true
				local at = piece.frame * ((mesh:GetPosition(vertices[i]) - center) * scale) / M
				local normal = if normals[i] then mesh:GetNormal(normals[i]) else nil
				local up = 1
				if normal then
					local turned = piece.frame:VectorToWorldSpace(normal / scale)
					up = if turned.Magnitude > 0 then turned.Unit.Y else 1
				end
				local live = mesh:GetColor(color)
				local paint = if WreckPaint.isPaint(live)
					then WreckPaint.burnPaint(WreckPaint.toLinear(live), at, up)
					else WreckPaint.scorch(WreckPaint.toLinear(live), at, up)
				local start, char = WreckPaint.charring(paint, at, up)
				table.insert(ids, color)
				table.insert(starts, start)
				table.insert(chars, char)
			end
		end
	end
	local made, parts = pcall(function(): { MeshPart }
		local result = {}
		for _, age in STEPS do
			local brightness = WreckPaint.brightness(age)
			for i, color in ids do
				mesh:SetColor(
					color,
					WreckPaint.toColor3(WreckPaint.aged(starts[i], chars[i], brightness))
				)
				if i % COLOR_BATCH == 0 then
					started = checkpoint(started)
				end
			end
			checkpoint(started)
			local outcome, content =
				AssetService:CreateDataModelContentAsync(Content.fromObject(mesh))
			if outcome ~= Enum.CreateContentResult.Success then
				error(tostring(outcome))
			end
			table.insert(
				result,
				AssetService:CreateMeshPartAsync(
					content,
					{ CollisionFidelity = Enum.CollisionFidelity.Box }
				)
			)
			started = os.clock()
		end
		return result
	end)
	mesh:Destroy()
	if not made then
		warnOnce(tostring(parts))
		return nil
	end
	return parts
end

-- Free the least recently worn charred meshes past MAX_IDLE.
local function trim()
	local idle = {}
	for key, entry in charred do
		if entry.users == 0 then
			table.insert(idle, key)
		end
	end
	if #idle <= MAX_IDLE then
		return
	end
	table.sort(idle, function(a, b)
		return charred[a].idleSince < charred[b].idleSince
	end)
	for i = 1, #idle - MAX_IDLE do
		charred[idle[i]].part:Destroy()
		charred[idle[i]] = nil
	end
end

local function takeOff(piece: Piece)
	local entry = piece.worn and charred[piece.worn]
	if entry then
		entry.users -= 1
		if entry.users == 0 then
			entry.idleSince = os.clock()
			trim()
		end
	end
	piece.worn = nil
end

-- Char `piece`'s mesh at every step unless it is charred, being charred or failed.
local function charMesh(piece: Piece)
	local deadline = os.clock() + SHARED_WAIT
	while building[piece.mesh] and os.clock() < deadline do
		task.wait()
	end
	if charred[keyOf(piece.mesh, 1)] or failed[piece.mesh] or building[piece.mesh] then
		return
	end
	building[piece.mesh] = true
	local parts = build(piece)
	building[piece.mesh] = nil
	if not parts then
		failed[piece.mesh] = true
		return
	end
	for step, part in parts do
		charred[keyOf(piece.mesh, step)] = { part = part, users = 0, idleSince = os.clock() }
	end
	trim()
end

local function wear(piece: Piece, step: number)
	local key = keyOf(piece.mesh, step)
	local entry = charred[key]
	if not entry or piece.worn == key then
		return
	end
	takeOff(piece)
	entry.users += 1
	piece.worn = key
	local size = piece.part.Size
	piece.part:ApplyMesh(entry.part)
	piece.part.Size = size
	-- The char is in the vertex colours; the server's darkened colour would char twice.
	piece.part.Color = Color3.new(1, 1, 1)
end

-- The pieces of `model` whose paint chars: its visible uploaded meshes, placed in the
-- frame of the ground under its hull.
local function piecesOf(model: Model): { Piece }
	local pieces: { Piece } = {}
	local hull = model.PrimaryPart
	if not hull then
		return pieces
	end
	local ground = hull.CFrame * CFrame.new(0, -hull.Size.Y / 2, 0)
	for _, part in model:GetDescendants() do
		if part:IsA("MeshPart") and part.Transparency < 1 then
			local mesh = part.MeshContent.Uri
			if mesh and mesh ~= "" and string.sub(mesh, 1, 13) == "rbxassetid://" then
				table.insert(pieces, {
					part = part,
					mesh = mesh,
					frame = ground:ToObjectSpace(part.CFrame),
					size = part.Size,
				})
			end
		end
	end
	return pieces
end

-- Char `model`, a wreck the server just made, through its aging. Skipped on Medium/Low
-- tiers (slower devices already receive the server's darkened scorch paint without
-- EditableMesh CPU/VRAM overhead).
function WreckChar.start(model: Model)
	if not PerfTier.current().wreckChar then
		return
	end
	local pieces = piecesOf(model)
	for _, piece in pieces do
		piece.part.AncestryChanged:Connect(function()
			if not piece.part:IsDescendantOf(game) then
				takeOff(piece)
			end
		end)
	end
	local born = os.clock()
	task.spawn(function()
		for step, age in STEPS do
			local wait = born + age - os.clock()
			if wait > 0 then
				task.wait(wait)
			end
			for _, piece in pieces do
				if piece.part:IsDescendantOf(workspace) then
					charMesh(piece)
					if piece.part:IsDescendantOf(workspace) then
						wear(piece, step)
					end
				end
			end
		end
	end)
end

-- Char the live tanks' meshes ahead, one at a time, as they come onto the field.
function WreckChar.init(tanks: Instance)
	local queue: { Model } = {}
	local working = false
	local function work()
		if not PerfTier.current().wreckChar then
			table.clear(queue)
			return
		end
		if working then
			return
		end
		working = true
		while #queue > 0 and PerfTier.current().wreckChar do
			local model = table.remove(queue, 1) :: Model
			if model:IsDescendantOf(workspace) and not model:GetAttribute("Wreck") then
				for _, piece in piecesOf(model) do
					if not PerfTier.current().wreckChar then
						break
					end
					charMesh(piece)
				end
			end
		end
		working = false
	end
	local function prepare(model: Instance)
		if model:IsA("Model") and PerfTier.current().wreckChar then
			task.delay(PREPARE_DELAY, function()
				if PerfTier.current().wreckChar then
					table.insert(queue, model)
					work()
				end
			end)
		end
	end
	tanks.ChildAdded:Connect(prepare)
	for _, model in tanks:GetChildren() do
		prepare(model)
	end
end

return WreckChar
