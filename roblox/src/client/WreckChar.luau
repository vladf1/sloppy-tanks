--!strict
-- Chars a wreck's paint as it burns (WreckPaint: the original's scorch and its aging
-- charring). The tanks take their paint from their meshes' vertex colours, which a
-- part's colour only darkens, so each wreck piece's mesh is opened as an EditableMesh,
-- its vertex colours charred, and the result worn in its place, in a few steps over the
-- original's aging rather than every frame. A charred mesh is kept per mesh and step, so
-- every wreck of the same model shares it. Each is turned into data-model content and
-- its editable freed at once, so wrecks spend none of the client's small editable-mesh
-- budget.

local AssetService = game:GetService("AssetService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local WreckPaint = require(Shared.WreckPaint)

local M = Config.M
local WreckChar = {}

-- The ages (s after the death) a wreck's char steps to: at the death, partway and
-- once the original's aging ends.
local STEPS = { 0, 1.2, WreckPaint.AGING_SECONDS }
-- Charred meshes kept while no wreck wears them, the least recently worn going first.
local MAX_IDLE = 48
-- Colours charred between yields, so a new model's char spreads over frames.
local COLORS_PER_FRAME = 2500
-- How long a wreck waits (s) for another wreck's char of the same mesh and step.
local SHARED_WAIT = 10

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

-- A charred copy of `piece`'s mesh at `brightness`, as a MeshPart to apply.
local function build(piece: Piece, brightness: number): MeshPart?
	local opened, editable =
		pcall(AssetService.CreateEditableMeshAsync, AssetService, Content.fromUri(piece.mesh))
	if not opened then
		warnOnce(tostring(editable))
		return nil
	end
	local mesh = editable :: EditableMesh
	-- An uploaded mesh is stored at its own scale; the part stretches its bounds to
	-- its size.
	local low = Vector3.one * math.huge
	local high = -low
	for _, vertex in mesh:GetVertices() do
		local position = mesh:GetPosition(vertex)
		low = low:Min(position)
		high = high:Max(position)
	end
	local center = (low + high) / 2
	local extent = (high - low):Max(Vector3.one * 1e-6)
	local scale = piece.size / extent
	local done: { [number]: boolean } = {}
	local count = 0
	for _, face in mesh:GetFaces() do
		local vertices = mesh:GetFaceVertices(face)
		local colors = mesh:GetFaceColors(face)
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
				local paint = WreckPaint.scorch(WreckPaint.toLinear(mesh:GetColor(color)), at, up)
				local start, char = WreckPaint.charring(paint, at, up)
				mesh:SetColor(color, WreckPaint.toColor3(WreckPaint.aged(start, char, brightness)))
				count += 1
				if count % COLORS_PER_FRAME == 0 then
					task.wait()
				end
			end
		end
	end
	local made, part = pcall(function(): MeshPart
		local result, content = AssetService:CreateDataModelContentAsync(Content.fromObject(mesh))
		if result ~= Enum.CreateContentResult.Success then
			error(tostring(result))
		end
		return AssetService:CreateMeshPartAsync(
			content,
			{ CollisionFidelity = Enum.CollisionFidelity.Box }
		)
	end)
	mesh:Destroy()
	if not made then
		warnOnce(tostring(part))
		return nil
	end
	return part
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

-- The charred mesh for `piece` at step `step`, built by this wreck or another.
local function obtain(piece: Piece, step: number): (string, Charred?)
	local key = `{piece.mesh}#{step}`
	local deadline = os.clock() + SHARED_WAIT
	while building[key] and os.clock() < deadline do
		task.wait()
	end
	if charred[key] or failed[key] or building[key] then
		return key, charred[key]
	end
	building[key] = true
	local part = build(piece, WreckPaint.brightness(STEPS[step]))
	building[key] = nil
	if not part then
		failed[key] = true
		return key, nil
	end
	local entry = { part = part, users = 0, idleSince = os.clock() }
	charred[key] = entry
	return key, entry
end

local function wear(piece: Piece, key: string, entry: Charred)
	if piece.worn == key then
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

-- Char `model`, a wreck the server just made, through its aging.
function WreckChar.start(model: Model)
	local hull = model.PrimaryPart
	if not hull then
		return
	end
	local ground = hull.CFrame * CFrame.new(0, -hull.Size.Y / 2, 0)
	local pieces: { Piece } = {}
	for _, part in model:GetDescendants() do
		if part:IsA("MeshPart") and part.Transparency < 1 then
			local mesh = part.MeshContent.Uri
			if mesh and mesh ~= "" then
				table.insert(pieces, {
					part = part,
					mesh = mesh,
					frame = ground:ToObjectSpace(part.CFrame),
					size = part.Size,
				})
			end
		end
	end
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
					local key, entry = obtain(piece, step)
					if entry and piece.part:IsDescendantOf(workspace) then
						wear(piece, key, entry)
					end
				end
			end
		end
	end)
end

return WreckChar
