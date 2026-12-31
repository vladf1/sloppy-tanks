--!strict
-- Untouched houses' bodies wait outside the Workspace, where nothing fetches their
-- meshes (HouseCollapse). Fetch them behind the game once the field has loaded, the
-- nearest house first, so that a hit finds its pieces ready and its own requests never
-- queue behind a whole map of them.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Config = require(ReplicatedStorage:WaitForChild("Shared").Config)
local PerfTier = require(ReplicatedStorage.Shared.PerfTier)
local HungFiles = require(script.Parent.HungFiles)
local OpeningAssets = require(script.Parent.OpeningAssets)

local HouseWarmup = {}

local POLL_SECONDS = 0.1
-- Keep about this many files on their way, a house being about fifty. At 10 Mbit/s that
-- fetched the Neighborhood in 22 s, one house at a time in 38 s. The files of a house just
-- hit count too, so they hold back the houses nobody has touched.
local FILES_AT_ONCE = 60

-- Preloading a mesh is not enough: the renderer asks for its own version of the file the
-- first time it draws the mesh, which kept a preloaded house whole for most of a second
-- after its first hit. Draw a copy of each piece once, under the ground.
local DEPTH = Vector3.new(0, 60 * Config.M, 0)
local DRAW_SECONDS = 0.5
-- The copies of a house just hit stay while its pieces take over their meshes.
local HANDOVER_SECONDS = 10

-- Kept until its house goes: a weak table forgets instances only it refers to.
local warmed: { [Instance]: boolean } = {}
-- Copies drawn and now hidden, holding their meshes in memory.
local kept: { [Instance]: { MeshPart } } = {}

local function drop(copies: { MeshPart })
	for _, copy in copies do
		copy:Destroy()
	end
end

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

local function drawCopy(part: MeshPart, at: CFrame): MeshPart
	local copy = part:Clone()
	copy:ClearAllChildren()
	copy.Anchored = true
	copy.CanCollide = false
	copy.CanQuery = false
	copy.CanTouch = false
	copy.CastShadow = false
	copy.Transparency = 0
	copy.CFrame = at
	copy.Parent = workspace
	return copy
end

local function warm(bodies: Instance)
	warmed[bodies] = true
	local camera = workspace.CurrentCamera
	local at = CFrame.new((if camera then camera.Focus.Position else Vector3.zero) - DEPTH)
	local copies: { MeshPart } = {}
	for _, part in bodies:GetDescendants() do
		if part:IsA("MeshPart") then
			table.insert(copies, drawCopy(part, at))
			HungFiles.chase(part)
		end
	end
	task.spawn(function()
		for _, copy in copies do
			while
				not HungFiles.settled(copy.MeshContent.Uri)
				or not HungFiles.settled(copy.TextureContent.Uri)
			do
				task.wait(POLL_SECONDS)
			end
		end
		task.wait(DRAW_SECONDS)
		if warmed[bodies] and PerfTier.current().keepHousePieces then
			for _, copy in copies do
				copy.Transparency = 1
			end
			kept[bodies] = copies
		else
			drop(copies)
		end
	end)
end

function HouseWarmup.init()
	task.spawn(function()
		local houses = ReplicatedStorage:WaitForChild(Config.ParkedHousesName)
		houses.ChildRemoved:Connect(function(bodies)
			warmed[bodies] = nil
			local copies = kept[bodies]
			if copies then
				kept[bodies] = nil
				task.delay(HANDOVER_SECONDS, drop, copies)
			end
		end)
		PerfTier.onChange(function(budget)
			if not budget.keepHousePieces then
				for _, copies in kept do
					drop(copies)
				end
				table.clear(kept)
			end
		end)
		while true do
			local free = OpeningAssets.ready() and HungFiles.late() < FILES_AT_ONCE
			local bodies = if free then nearest(houses) else nil
			if bodies then
				warm(bodies)
			else
				task.wait(POLL_SECONDS)
			end
		end
	end)
end

return HouseWarmup
