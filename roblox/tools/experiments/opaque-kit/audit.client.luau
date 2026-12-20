-- Snapshot only on transitions. Defer JSON encoding until the measured stages finish.
local observations = {}
local function snapshot(checkpoint, part)
	local content = part.MeshContent
	local size = part.MeshSize
	local pt, inView = workspace.CurrentCamera:WorldToViewportPoint(part.Position)
	local texture = part.TextureContent
	local row = {
		donor = part:GetAttribute("BenchDonorTemplate"),
		pos = {part.Position.X, part.Position.Y, part.Position.Z},
		screen = {math.round(pt.X), math.round(pt.Y)}, inView = inView,
		visible = part.Transparency < 1 and part.LocalTransparencyModifier < 1 and part:IsDescendantOf(workspace),
		texSource = texture.SourceType.Name, texUri = texture.Uri, texStatus = if texture.Uri then status(texture.Uri) else nil,
		material = part.Material.Name, shadow = part.CastShadow,
		at = ms(), checkpoint = checkpoint, chunk = part.Name, container = part.Parent.Name,
		sourceType = content.SourceType.Name, uri = content.Uri, owner = part:GetAttribute("BenchPackedOwner"),
		meshSize = {size.X, size.Y, size.Z}, size = {part.Size.X, part.Size.Y, part.Size.Z},
		hidden = part.Transparency == 1, joints = {}, invalid = {},
	}
	table.insert(observations, row)
	local root = part:FindFirstChildWhichIsA("Bone")
	if not root then
		table.insert(row.invalid, "missing root")
		return
	end
	row.root = root.Name
	for _, child in part:GetChildren() do
		if child:IsA("Bone") and child ~= root then
			table.insert(row.invalid, "extra root " .. child.Name)
		end
	end
	for _, bone in root:GetChildren() do
		local key = bone.Name
		if not bone:IsA("Bone") or row.joints[key] or #bone:GetChildren() ~= 0 then
			table.insert(row.invalid, "invalid joint " .. key)
		end
		row.joints[key] = {bone:GetAttribute("PackedBody") or -1, bone:GetAttribute("PackedSource") or -1}
	end
end

local post84 = false
local function checkParts(checkpoint, parts)
	for _, part in parts or {} do
		if part.Parent and part:GetAttribute("PackedHouseSkin") then
			snapshot(checkpoint,part)
		end
	end
end
local function inspect84()
	local target = targets[later]
	local folder = target and target:FindFirstChild("Bodies")
	checkParts("release", folder and folder:GetChildren())
	memory("release")
end
