--!nocheck
-- Put this LocalScript in the disposable file's StarterPlayerScripts in Edit mode.
-- Run with the companion probe, then launch Village. This changes the test camera.
assert(game.PlaceId == 0 and game:GetService("RunService"):IsStudio())
local run = game:GetService("RunService")
local part = assert(workspace:WaitForChild("LocalPackedPhysicsProbe", 90))
local house
for _, model in workspace.Arena.Cover:GetChildren() do
	if model:GetAttribute("CoverId") == 7 then
		house = model
		break
	end
end
local joint = assert(house.Bodies:FindFirstChild("b1_57", true))
local source = assert(joint:FindFirstAncestorWhichIsA("MeshPart"))
local body = source:Clone()
body.Name = "LocalPackedPhysicsDisplay"
body.Anchored, body.CanCollide = true, false
body.CanQuery, body.CanTouch = false, false
body.Transparency, body.CastShadow = 0, true
body.CFrame += Vector3.new(-18, 10, 0)
local bone = assert(body:FindFirstChild("b1_57", true))
for _, item in body:GetDescendants() do
	if item:IsA("Bone") and item ~= bone and item.Parent:IsA("Bone") then
		item.Transform = CFrame.new(0, -150, 0)
	end
end
local inverse = bone.WorldCFrame:Inverse()
local startingPosition = part.Position
local camera = workspace.CurrentCamera
local maxDrop, maxError, maxStep = 0, 0, 0
local checks, frames = 0, 0
local lastPosition
local pending = 0
local provider = game:GetService("ContentProvider")
local endAt = os.clock() + 4
local started = false
local uri = assert(body.MeshContent.Uri)
local phantomUri = assert(part.MeshContent.Uri)
assert(uri ~= phantomUri)
body.Parent = workspace
run:BindToRenderStep("LocalPackedPhysicsPose", Enum.RenderPriority.Last.Value, function()
	frames += 1
	-- The same rendered physics pose is used for both routes.
	local pose = part:GetRenderCFrame()
	bone.Transform = inverse * pose
	local pos = bone.TransformedWorldCFrame.Position
	local aim = startingPosition - Vector3.new(0, 4.5, 0)
	camera.CFrame = CFrame.lookAt(aim + Vector3.new(2, 15, 12), aim)
	maxDrop = math.max(maxDrop, startingPosition.Y - pose.Position.Y)
	maxError = math.max(maxError, (pos - pose.Position).Magnitude)
	if lastPosition then
		maxStep = math.max(maxStep, (pos - lastPosition).Magnitude)
	end
	lastPosition = pos
	if part.CanCollide and not part.Anchored then
		checks += 1
	end
	local skin = provider:GetAssetFetchStatus(uri).Name
	local original = provider:GetAssetFetchStatus(phantomUri).Name
	if skin == "Loading" then
		pending += 1
	end
	if not started and not part.Anchored then
		started = true
		print("RigMotionDropFirstDraw", frames, skin, original, part.Transparency)
	end
end)
repeat
	task.wait()
until os.clock() >= endAt
run:UnbindFromRenderStep("LocalPackedPhysicsPose")
assert(maxDrop > 5 and checks > 30 and maxError < 0.002 and pending == 0)
print("RigMotionDone true-hull", frames, checks, maxDrop, maxError, maxStep, pending)
body:Destroy()
