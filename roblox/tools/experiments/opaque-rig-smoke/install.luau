-- Scratch local Edit copy only. Start from the unmodified compact-stress dry-run.
assert(game.PlaceId == 0 and game:GetService("RunService"):IsEdit())
local storage = game.ServerStorage
local server = game.ServerScriptService
local footings = server.SloppyTanks.HouseFootings
assert(not storage:FindFirstChild("LocalBenchPages") and not server:FindFirstChild("RigSmoke"))
assert(not game.ReplicatedFirst:FindFirstChild("RigSmoke"))
for _, level in {"Village","StressTest","Superstress"} do
 assert(storage.MeshIndexes["HouseHybrid_"..level.."_01"])
 assert(storage.MeshIndexes["Bodies_"..level])
end
local function add(parent,class,name,source)
 local obj=Instance.new(class)
 obj.Name,obj.Source=name,source
 obj.Parent=parent
end
local pages=Instance.new("Folder")
pages.Name="LocalBenchPages"
__PAGES__
local original = footings.Source
local boundary=assert(original:find("type Body = {",1,true))
add(pages,"ModuleScript","Original",original:sub(1,boundary-1).."return bindMesh")
-- Use the exact injector on a private copy of the source. The actual game module stays untouched.
local scratch={Source=original}
do
 local game={PlaceId=game.PlaceId,GetService=function(_,key) return game:GetService(key) end,
 ServerScriptService={SloppyTanks={HouseFootings=scratch}}}
__BAKE__
end
local suffix=assert(scratch.Source:find("\nreturn HouseFootings\n",1,true))
add(pages,"ModuleScript","Candidate",scratch.Source:sub(1,suffix)..[==[
HouseFootings.bind=bindMesh
HouseFootings.cache=packedByMap
return HouseFootings
]==])
local disabled=0
for _, folder in {server.SloppyTanks,game.ReplicatedFirst.SloppyTanks,game.StarterPlayer.StarterPlayerScripts.SloppyTanks} do
 for _,obj in folder:GetDescendants() do
  if obj:IsA("Script") or obj:IsA("LocalScript") then obj.Enabled=false disabled+=1 end
 end
end
assert(disabled>=3)
pages.Parent=storage
add(server,"Script","RigSmoke",[====[__SERVER__]====])
add(game.ReplicatedFirst,"LocalScript","RigSmoke",[====[__CLIENT__]====])
return "RigSmoke installed"
