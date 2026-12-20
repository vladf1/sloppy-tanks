-- No place or Studio required. Apply the Edit source to fresh in-memory script objects.
local fs, luau, roblox, process =
	require("@lune/fs"), require("@lune/luau"), require("@lune/roblox"), require("@lune/process")
local function add(parent, key, class)
	local obj = roblox.Instance.new(class or "Folder")
	obj.Name = key
	obj.Parent = parent
	return obj
end
local game = {
	PlaceId = 0,
	ServerStorage = add(nil, "ServerStorage"),
	ServerScriptService = add(nil, "ServerScriptService"),
	StarterPlayer = add(nil, "StarterPlayer"),
	ReplicatedFirst = add(nil, "ReplicatedFirst"),
	GetService = function(_, name)
		assert(name == "RunService")
		return {
			IsEdit = function()
				return true
			end,
		}
	end,
}
local index = add(game.ServerStorage, "MeshIndexes")
for _, level in { "Village", "StressTest", "Superstress" } do
	for _, name in { "HouseHybrid_" .. level .. "_01", "Bodies_" .. level } do
		add(index, name, "ModuleScript").Source = fs.readFile("roblox/src/meshes/" .. name .. ".luau")
	end
end
local server = add(game.ServerScriptService, "SloppyTanks")
add(server, "Main", "Script")
local source = fs.readFile("roblox/src/server/HouseFootings.luau")
add(server, "HouseFootings", "ModuleScript").Source = source
add(add(game.ReplicatedFirst, "SloppyTanks"), "Loading", "LocalScript")
add(add(add(game.StarterPlayer, "StarterPlayerScripts"), "SloppyTanks"), "Main", "LocalScript")
local edit = luau.load(fs.readFile(process.args[1]), { environment = { game = game, Instance = roblox.Instance } })
assert(edit() == "RigSmoke installed")
assert(source == server.HouseFootings.Source and not server.Main.Enabled)
local pages = game.ServerStorage.LocalBenchPages
for _, obj in pages:GetChildren() do
	assert(#obj.Source < 180000)
	assert(luau.load(obj.Source, { debugName = obj.Name }))
end
assert(luau.load(game.ServerScriptService.RigSmoke.Source))
assert(luau.load(game.ReplicatedFirst.RigSmoke.Source))
local mock = {
	GetService = function(_, name)
		assert(name == "HttpService")
		return {
			JSONDecode = function(_, raw)
				return require("@lune/serde").decode("json", raw)
			end,
		}
	end,
}
local meta = luau.load(pages.Metadata.Source, { environment = { game = mock } })()
assert(#meta.rows == 3)
for _, r in meta.rows do
	local group = luau.load(index[r.group].Source)()
	local bodies = luau.load(index["Bodies_" .. r.level].Source)()
	assert(group.hash == r.hash and group.sourceHash == bodies.hash and bodies.hash == r.sourceHash)
	local found = 0
	for _, b in group.models[r.owner] do
		if b.chunk == r.chunk then
			found += 1
			assert(#b.sources == r.joints)
			for i, src in b.sources do
				assert(src == r.sources[i] and b.bodies[i] == r.bodies[i])
			end
		end
	end
	assert(found == 1)
	for i = 1, r.pages do
		assert(#luau.load(pages[r.prefix .. i].Source)() > 0)
	end
end
print("Three cases, stock and donor binders, server and client compiled")
