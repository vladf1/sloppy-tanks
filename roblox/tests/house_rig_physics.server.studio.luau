--!nocheck
-- Put this Script in the disposable file's ServerScriptService in Edit mode.
-- Run with the companion probe, then launch Village. This changes the test camera.
assert(game.PlaceId == 0 and game:GetService("RunService"):IsStudio())
local storage = game.ReplicatedStorage
local match = storage:WaitForChild("Match", 15)
local deadline = os.clock() + 85
repeat
	task.wait()
until match and match:GetAttribute("Phase") == "playing" or os.clock() > deadline
assert(match and match:GetAttribute("Phase") == "playing")
task.wait(1)
local shared = storage.Shared
local group = require(game.ServerStorage.MeshIndexes.Bodies_Village)
local meshData = require(shared.MeshData)
local fallen = require(game.ServerScriptService.SloppyTanks.FallenPieces)
-- A source chunk already in the Village export. Use its original cooked hull.
local part = assert(meshData.part(group, 94))
part.Name = "LocalPackedPhysicsProbe"
part.Anchored = true
part.Transparency = 1
part.CastShadow = false
local house
for _, model in workspace.Arena.Cover:GetChildren() do
	if model:GetAttribute("CoverId") == 7 then
		house = model
		break
	end
end
local bone = assert(
	house:WaitForChild("Bodies", 5):FindFirstChild("b1_57", true),
	"expected packed wood joint"
)
assert(bone:IsA("Bone"))
part.CFrame = bone.WorldCFrame + Vector3.new(-18, 10, 0)
part.Parent = workspace
task.wait(0.7)
local assembly = fallen.drop({
	parts = { part },
	folder = workspace,
	velocity = Vector3.new(0.2, 0, 3),
	spin = Vector3.new(0, 0, -1.2),
	life = 10,
	deadline = 10,
})
print(
	"RigMotionPhysical",
	part.CanCollide,
	part.Anchored,
	part.CollisionFidelity.Name,
	part.AssemblyMass,
	assembly.root == part
)
