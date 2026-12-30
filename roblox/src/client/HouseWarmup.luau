--!strict
-- Untouched houses' bodies wait outside the Workspace, where nothing fetches their
-- meshes (HouseCollapse). Fetch them behind the game once the field has loaded, one
-- house at a time and the nearest first, so that a hit finds its pieces ready and its
-- own requests never queue behind a whole map of them.
local ContentProvider = game:GetService("ContentProvider")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Config = require(ReplicatedStorage:WaitForChild("Shared").Config)
local HungFiles = require(script.Parent.HungFiles)
local OpeningAssets = require(script.Parent.OpeningAssets)

local HouseWarmup = {}

local POLL_SECONDS = 0.25
-- One request can hang long after the rest of its house arrived (45 s in Studio). Go on
-- to the next house while HungFiles asks for it again.
local HOUSE_LIMIT = 4

-- Kept until its house goes: a weak table forgets instances only it refers to.
local warmed: { [Instance]: boolean } = {}

local function nearest(houses: Instance): Instance?
	local camera = workspace.CurrentCamera
	local eye = if camera then camera.Focus.Position else Vector3.zero
	local best: Instance?, distance = nil, math.huge
	for _, bodies in houses:GetChildren() do
		local at = bodies:GetAttribute("At")
		if not warmed[bodies] and typeof(at) == "Vector3" then
			local away = (at - eye).Magnitude
			if away < distance then
				best, distance = bodies, away
			end
		end
	end
	return best
end

local function warm(bodies: Instance)
	warmed[bodies] = true
	for _, part in bodies:GetDescendants() do
		if part:IsA("MeshPart") then
			HungFiles.chase(part)
		end
	end
	local done = false
	task.spawn(function()
		pcall(function()
			ContentProvider:PreloadAsync({ bodies })
		end)
		done = true
	end)
	local deadline = os.clock() + HOUSE_LIMIT
	while not done and os.clock() < deadline do
		task.wait()
	end
end

function HouseWarmup.init()
	task.spawn(function()
		local houses = ReplicatedStorage:WaitForChild(Config.ParkedHousesName)
		houses.ChildRemoved:Connect(function(bodies)
			warmed[bodies] = nil
		end)
		while true do
			local bodies = if OpeningAssets.ready() then nearest(houses) else nil
			if bodies then
				warm(bodies)
			else
				task.wait(POLL_SECONDS)
			end
		end
	end)
end

return HouseWarmup
