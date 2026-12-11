--!strict
-- The loading view (index.html `#boot`): Battle Setup's dusk sky, the logo and a
-- status card, shown from the first frame and kept over the game until everything the
-- first round shows is in place, so no one sees the port's grey stand-ins while the
-- server builds the original's meshes. The server marks ReplicatedStorage's
-- `WorldReady` once the map, tank and pickup meshes are built and the round is set up
-- (Main.server.luau); the client then fetches every mesh and texture the arena and
-- the tanks use before the view fades.

local ReplicatedFirst = game:GetService("ReplicatedFirst")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
ReplicatedFirst:RemoveDefaultLoadingScreen()
local started = os.clock()
local view = require(script.Parent:WaitForChild("LoadingView")).show("Loading")

local SCENERY_WAIT_SECONDS = 3
-- The share of the bar the server's build fills; the downloads fill the rest.
local BUILD_SHARE = 0.6

if not game:IsLoaded() then
	game.Loaded:Wait()
end
-- Join time is the initial replication of everything that replicates: keep it small.
print(string.format("Loading: the game loaded after %.1f s", os.clock() - started))

view.say("Building the battlefield…")
local function showBuild()
	local built = ReplicatedStorage:GetAttribute("BuildProgress")
	if type(built) == "number" then
		view.advance(built * BUILD_SHARE)
	end
end
showBuild()
local buildChanged = ReplicatedStorage:GetAttributeChangedSignal("BuildProgress"):Connect(showBuild)
while ReplicatedStorage:GetAttribute("WorldReady") ~= true do
	ReplicatedStorage:GetAttributeChangedSignal("WorldReady"):Wait()
end
buildChanged:Disconnect()
view.advance(BUILD_SHARE)
print(string.format("Loading: the server's world was ready after %.1f s", os.clock() - started))

-- Wait for the arena's scenery container to replicate before starting the download
-- grace so cold joins on slow links never fade in before mesh requests join the queue.
view.say("Loading the battlefield…")
local sceneryDeadline = os.clock() + SCENERY_WAIT_SECONDS
while os.clock() < sceneryDeadline do
	local arena = workspace:FindFirstChild("Arena")
	if arena and arena:FindFirstChild("Scenery") then
		break
	end
	task.wait(0.05)
end
view.downloads(BUILD_SHARE)
view.close()
