local run = game:GetService("RunService")
assert(game.PlaceId == 0 and run:IsStudio())
local provider = game:GetService("ContentProvider")
local function waitFor(test, seconds, label)
	local untilTime = os.clock() + seconds
	repeat
		if test() then
			return
		end
		run.RenderStepped:Wait()
	until os.clock() > untilTime
	error("RigSmokeClient " .. label)
end
local function check(a, b, what)
	local delta = a:ToObjectSpace(b)
	local _, angle = delta:ToAxisAngle()
	assert(delta.Position.Magnitude < 0.002 and math.abs(angle) < 0.001, what)
end
game:GetService("ReplicatedFirst"):RemoveDefaultLoadingScreen()
waitFor(function()
	return game:IsLoaded() and workspace.CurrentCamera
end, 40, "place")
pcall(function()
	game:GetService("StarterGui"):SetCoreGuiEnabled(Enum.CoreGuiType.All, false)
end)
local display = assert(workspace:WaitForChild("RigSmoke", 90), "server did not finish")
local delta = Vector3.new(270, 0, -195)
local specimens = {}
for n, level in { "Village", "StressTest", "Superstress" } do
	local group = assert(display:WaitForChild(level, 10))
	local a, b = assert(group:WaitForChild("Original", 10)), assert(group:WaitForChild("Opaque", 10))
	local chunk, joints, uri = group:GetAttribute("Chunk"), group:GetAttribute("Joints"), group:GetAttribute("Uri")
	local tag = "r" .. chunk
	waitFor(function()
		for _, part in { a, b } do
			local root = part:FindFirstChild(tag)
			if not root or #root:GetChildren() < joints then
				return false
			end
		end
		return true
	end, 15, "replication " .. level)
	local fetched = false
	task.spawn(function()
		local ok, err = pcall(function()
			provider:PreloadAsync({ a }, function(id, status)
				if tostring(id):find(uri:match("%d+"), 1, true) and status == Enum.AssetFetchStatus.Success then
					fetched = true
				end
			end)
		end)
		if not ok then
			warn("RigFetch", level, err)
		end
	end)
	waitFor(function()
		return a.MeshSize.Magnitude > 0
			and b.MeshSize.Magnitude > 0
			and (fetched or provider:GetAssetFetchStatus(uri) == Enum.AssetFetchStatus.Success)
	end, 20, "mesh bytes " .. level)
	assert(
		#group:GetChildren() == 2
			and a.MeshContent.Uri == uri
			and b.MeshContent.SourceType == Enum.ContentSourceType.Opaque
			and not b.MeshContent.Uri
	)
	assert(not a:GetAttribute("BenchDonorTemplate") and b:GetAttribute("BenchDonorTemplate") == uri)
	assert((a.Size - b.Size).Magnitude < 0.001 and (a.MeshSize - b.MeshSize).Magnitude < 0.001)
	check(a.CFrame + delta, b.CFrame, "spacing")
	check(a[tag].CFrame, b[tag].CFrame, "root")
	assert(#a[tag]:GetChildren() == joints and #b[tag]:GetChildren() == joints)
	local poses = {}
	for i = 1, joints do
		local name = "b" .. chunk .. "_" .. i
		local left, right = a[tag][name], b[tag][name]
		assert(left:IsA("Bone") and right:IsA("Bone"))
		local body = left:GetAttribute("PackedBody")
		assert(
			body ~= nil
				and body == right:GetAttribute("PackedBody")
				and left:GetAttribute("PackedSource") == right:GetAttribute("PackedSource")
		)
		check(left.CFrame, right.CFrame, name)
		local pivot = left.CFrame.Position
		local pose = if body == 0
			then CFrame.identity
			else CFrame.new(pivot.X * 0.16, 1 + (body % 3) * 1.3, pivot.Z * 0.16) * CFrame.Angles(
				0.1 * (body % 3 - 1),
				if body % 2 == 0 then 0.24 else -0.24,
				0.08 * (body % 5 - 2)
			)
		poses[i] = { left, right, left.WorldCFrame, pose }
	end
	specimens[n] = { level = level, a = a, b = b, poses = poses }
	print("RigSmokeClient", level, joints, uri, tostring(a.Size), tostring(b.MeshSize))
end
local light = game:GetService("Lighting")
light.GlobalShadows, light.Brightness, light.ClockTime = false, 2, 13
light.Ambient = Color3.fromRGB(144, 144, 144)
local floor = Instance.new("Part")
floor.Anchored, floor.CanCollide, floor.CastShadow = true, false, false
floor.Material, floor.Color = Enum.Material.SmoothPlastic, Color3.fromRGB(77, 100, 126)
floor.Size, floor.Position = Vector3.new(2000, 1, 2000), Vector3.new(675, 690, -487.5)
floor.Parent = workspace
local camera = workspace.CurrentCamera
local function frame(step)
	assert(type(step) == "number" and step % 1 == 0 and step >= 1 and step <= 12)
	local sample = specimens[1 + math.floor((step - 1) / 4)]
	local posed = (step - 1) % 4 >= 2
	local part = if step % 2 == 1 then sample.a else sample.b
	local target = part.Position + Vector3.new(0, 1.5, 0)
	local base = CFrame.lookAt(target + Vector3.new(26, 41, 36), target)
	camera.CameraType = Enum.CameraType.Scriptable
	camera.CFrame, camera.Focus, camera.FieldOfView = base, CFrame.new(target), 49
	for _, row in sample.poses do
		local pose = if posed then row[4] else CFrame.identity
		row[1].Transform, row[2].Transform = pose, pose
	end
	local viewport = camera.ViewportSize
	for _ = 1, 24 do
		run.RenderStepped:Wait()
	end
	assert(viewport == camera.ViewportSize and viewport.X >= viewport.Y and viewport.Y >= 240, "use stable landscape")
	check(base, camera.CFrame, "camera")
	for _, row in sample.poses do
		local pose = if posed then row[4] else CFrame.identity
		check(row[1].TransformedWorldCFrame, row[3] * pose, "uri pose")
		check(row[2].TransformedWorldCFrame, (row[3] * pose) + delta, "opaque pose")
	end
	assert(part.Transparency == 0 and part.LocalTransparencyModifier == 0)
	print("RigFrame", step, sample.level, part.Name, if posed then "pose" else "rest", tostring(viewport))
end
local busy = false
display:GetAttributeChangedSignal("Step"):Connect(function()
	if busy then
		warn("RigFrameBusy")
		return
	end
	busy = true
	local ok, err = pcall(frame, display:GetAttribute("Step"))
	busy = false
	if not ok then
		warn("RigFrameFailure", tostring(err))
	end
end)
frame(display:GetAttribute("Step") or 1)
