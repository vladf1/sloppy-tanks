--!strict
-- The server's readings for Stats for nerds (NerdRows.luau): how often its game loop runs
-- and what a step costs, Roblox's frame and physics timings, its memory and its physics
-- world's counts. Published every refresh as attributes of `ReplicatedStorage.ServerStats`,
-- which replicate to every client; a client reads them only while its panel is open. Each
-- publish is a handful of numbers, rounded so an unchanged reading sends nothing.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Stats = game:GetService("Stats")

local NerdRows = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("NerdRows"))

local ServerStats = {}

local MILLISECONDS = 1000
-- Readings keep this many decimals: finer changes are noise and would replicate.
local DECIMALS = 2

local SERVER = NerdRows.SERVER

local folder: Configuration? = nil
local heartbeats = 0
local stepSeconds = 0
local steps = 0
local windowStarted = 0

local function rounded(value: number): number
	local scale = 10 ^ DECIMALS
	return math.floor(value * scale + 0.5) / scale
end

-- A Stats property, or nil where Roblox refuses it to scripts.
local function stat(name: string): number?
	local ok, value = pcall(function()
		return (Stats :: any)[name]
	end)
	return if ok and type(value) == "number" then value else nil
end

-- Roblox's newer timings are in seconds; the deprecated `...Ms` twins in milliseconds.
local function millisecondsOf(seconds: string, milliseconds: string): number?
	local value = stat(seconds)
	if value then
		return value * MILLISECONDS
	end
	return stat(milliseconds)
end

local function set(name: string, value: number?)
	if folder and value then
		folder:SetAttribute(name, rounded(value))
	end
end

local function publish(now: number)
	local elapsed = now - windowStarted
	if elapsed > 0 then
		set(SERVER.heartbeatRate, heartbeats / elapsed)
	end
	if steps > 0 then
		set(SERVER.stepMs, stepSeconds / steps * MILLISECONDS)
	end
	heartbeats, steps, stepSeconds = 0, 0, 0
	windowStarted = now
	set(SERVER.frameMs, millisecondsOf("HeartbeatTime", "HeartbeatTimeMs"))
	set(SERVER.physicsMs, millisecondsOf("PhysicsStepTime", "PhysicsStepTimeMs"))
	local ok, memory = pcall(function()
		return Stats:GetTotalMemoryUsageMb()
	end)
	set(SERVER.memoryMb, if ok then memory else nil)
	set(SERVER.primitives, stat("PrimitivesCount"))
	set(SERVER.moving, stat("MovingPrimitivesCount"))
	set(SERVER.contacts, stat("ContactsCount"))
end

-- Main.server's game loop reports each step's time here (os.clock() seconds).
function ServerStats.recordStep(seconds: number)
	stepSeconds += seconds
	steps += 1
end

function ServerStats.start()
	if folder then
		return
	end
	local old = ReplicatedStorage:FindFirstChild(NerdRows.SERVER_FOLDER)
	if old then
		old:Destroy()
	end
	local created = Instance.new("Configuration")
	created.Name = NerdRows.SERVER_FOLDER
	created.Parent = ReplicatedStorage
	folder = created
	windowStarted = os.clock()
	RunService.Heartbeat:Connect(function()
		heartbeats += 1
		local now = os.clock()
		if now - windowStarted >= NerdRows.REFRESH_SECONDS then
			publish(now)
		end
	end)
end

return ServerStats
