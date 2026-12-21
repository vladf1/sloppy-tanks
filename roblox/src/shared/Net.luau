--!strict
-- The remotes between the server and the clients. The server creates them on start;
-- clients wait for them. Keep payloads coarse: one event per shot or effect, never a
-- per-frame event per entity.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local RELIABLE = {
	"Trigger", -- client → server: fire edges and field taps, sequenced with Input
	"Deployment", -- server → player: transfer progress, arrival or transfer error
	"Command", -- client → server: { kind = "leaders" | "finish" | "ammo" | "mine" | "vehicle" | "cycle" | "vote" | "arrival" | "deploy" | "readySolo" | "pauseSolo" | "endSolo", ... }
	"Shot", -- server → all: a round left a muzzle
	"ShotUpdate", -- server → all: a round bounced or pierced and flies on
	"ShotEnd", -- server → all: a round stopped (hit, blast, intercepted, expired)
	"Effect", -- server → all: explosions, cover breaking, mines
	"Feed", -- server → all: kill feed entries
	"Notice", -- server → one player: short toasts (pickups, empty ammo)
	"Hurt", -- server → one player: their tank took damage or died (camera shake)
	"Knockback", -- server → one player: a blast's push (velocity change) on the hull they own
	"RoundOver", -- server → private player: Solo results
}

local UNRELIABLE = {
	"Input", -- client → server: aim yaw, fire button and sequence, ~20 times a second
}

local Net = {}

local folder: Folder
if RunService:IsServer() then
	local existing = ReplicatedStorage:FindFirstChild("Remotes")
	if existing then
		existing:Destroy()
	end
	folder = Instance.new("Folder")
	folder.Name = "Remotes"
	for _, name in RELIABLE do
		local remote = Instance.new("RemoteEvent")
		remote.Name = name
		remote.Parent = folder
	end
	for _, name in UNRELIABLE do
		local remote = Instance.new("UnreliableRemoteEvent")
		remote.Name = name
		remote.Parent = folder
	end
	folder.Parent = ReplicatedStorage
else
	folder = ReplicatedStorage:WaitForChild("Remotes") :: Folder
end

function Net.remote(name: string): any
	return folder:WaitForChild(name)
end

return Net
