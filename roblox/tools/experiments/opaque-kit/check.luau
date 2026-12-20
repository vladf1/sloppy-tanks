-- Appended to the offline compiler by run.ts. Only the source editors run.
local fs = require("@lune/fs")
local roblox = require("@lune/roblox")
local build = "artifacts/performance/opaque-kit-build/"
local expected = {
	LocalBenchSkinData = build,
	LocalBench84Main = build,
	LocalBench84Trim = build,
	LocalBenchSkinCook = "roblox/tools/experiments/opaque-kit/",
}
for _, arm in { "A", "B" } do
	local place = roblox.deserializePlace(fs.readFile(build .. arm .. ".rbxl"))
	local indexes = place:GetService("ServerStorage").MeshIndexes
	local n = 0
	for _, child in indexes:GetChildren() do
		if child.Name:find("^LocalBench") then
			n += 1
			local dir = assert(expected[child.Name], child.Name)
			assert(child.Source == fs.readFile(dir .. child.Name .. ".luau"), child.Name)
		end
	end
	assert(n == (if arm == "A" then 0 else 4), "unexpected local cook modules in " .. arm)
end

local function module(path)
	return { Source = fs.readFile("roblox/src/" .. path .. ".luau") }
end
local server = {
	Main = module("server/Main.server"),
	Match = module("server/Match"),
	HouseCollapse = module("server/HouseCollapse"),
	HouseFootings = module("server/HouseFootings"),
	Arena = module("server/Arena"),
}
local client = { OpeningAssets = module("client/OpeningAssets") }
local Instance = { new = function() return {} end }
local game = {
	PlaceId = 0,
	ServerScriptService = { SloppyTanks = server },
	StarterPlayer = { StarterPlayerScripts = { SloppyTanks = client } },
	ReplicatedStorage = {},
	GetService = function()
		return { IsEdit = function() return true end }
	end,
}
