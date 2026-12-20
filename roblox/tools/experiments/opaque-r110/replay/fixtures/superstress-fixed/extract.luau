-- Never run candidate code here. Read only the source stored in the exact
-- stock binary, so no intervening worktree edit can change the B injection.
local fs,rbx,serde=require("@lune/fs"),require("@lune/roblox"),require("@lune/serde")
local path=assert(require("@lune/process").args[1])
local game=rbx.deserializePlace(fs.readFile(path))
local storage=game:GetService("ServerStorage")
assert(not storage:FindFirstChild("LocalBenchPages") and not storage:FindFirstChild("LocalBenchSkinCook"))
assert(not storage.MeshIndexes:FindFirstChild("LocalBenchSkinCook"))
local scripts=game:GetService("ServerScriptService")
assert(not scripts:FindFirstChild("PackedBench"))
local server=scripts.SloppyTanks
local result={}
for name,code in {Arena=server.Arena, HouseCollapse=server.HouseCollapse, ["Levels.Superstress"]=server.Levels.Superstress} do
 assert(code:IsA("ModuleScript") and code.Source:find("riseOffset",1,true),"missing fixed source "..name)
 assert(not code.Source:find("BenchRisen",1,true) and not code.Source:find("BenchRaw",1,true))
 result[name]=code.Source
end
game:Destroy()
print(serde.encode("json",result))
