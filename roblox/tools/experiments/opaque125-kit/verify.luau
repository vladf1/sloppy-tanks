local fs = require("@lune/fs")
local roblox = require("@lune/roblox")
local luau = require("@lune/luau")
local serde = require("@lune/serde")
local path = "artifacts/performance/opaque125-build/"
local a = roblox.deserializePlace(fs.readFile(path .. "A.rbxl"))
local b = roblox.deserializePlace(fs.readFile(path .. "B.rbxl"))
local current = {}
for _, v in a:GetDescendants() do
	current[v:GetFullName()] = v
end
local count = 0
local pages = b:GetService("ServerStorage").LocalBenchPages
local cook = b:GetService("ServerStorage").MeshIndexes.LocalBenchSkinCook
local n = 0
for _, v in b:GetDescendants() do
	if v.Parent == pages then
		assert(
			v:IsA("ModuleScript")
				and #v.Source < 180000
				and v.Source == fs.readFile(path .. "LocalBenchPages/" .. v.Name .. ".luau"),
			v.Name
		)
		n += 1
	elseif v == cook then
		assert(v.Source == fs.readFile(path .. "LocalBenchSkinCook.luau"))
		assert(luau.load(v.Source))
	elseif v ~= pages then
		local name = v:GetFullName()
		local original = assert(current[name], name)
		assert(original.ClassName == v.ClassName)
		if v:IsA("LuaSourceContainer") then
			assert(v.Source == original.Source, name)
			count += 1
		end
		current[name] = nil
	end
end
assert(not next(current))
local manifest = serde.decode("json", fs.readFile(path .. "report.json"))
local catalog = luau.load(pages.Metadata.Source)()
local codes = {}
local chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
for i = 1, #chars do
	codes[chars:byte(i)] = i - 1
end
local function base64(encoded, size)
	local bytes = buffer.create(size)
	local j = 0
	for i = 1, #encoded, 4 do
		local a, b, c, d = encoded:byte(i, i + 3)
		local v = codes[a] * 262144 + codes[b] * 4096 + (codes[c] or 0) * 64 + (codes[d] or 0)
		buffer.writeu8(bytes, j, bit32.rshift(v, 16))
		if j + 1 < size then
			buffer.writeu8(bytes, j + 1, bit32.rshift(v, 8))
		end
		if j + 2 < size then
			buffer.writeu8(bytes, j + 2, v)
		end
		j += 3
	end
	return buffer.tostring(bytes)
end
local consumed, raw, compressed = 1, 0, 0
for _, row in manifest.report do
	local item = catalog.groups[row.group].parts[row.chunk]
	assert(item == catalog.byUri[row.uri] and item.owner == row.owner and item.joints == #row.bodies)
	assert(item.vertices == row.vertices and item.triangles == row.triangles and item.pages == row.pageCount)
	local encoded = {}
	for i = 1, item.pages do
		encoded[i] = luau.load(pages[item.prefix .. i].Source)()
		consumed += 1
	end
	local z = base64(table.concat(encoded), row.zstd)
	assert(#z == row.zstd)
	local bytes = serde.decompress("zstd", z)
	assert(#bytes == row.bytes and serde.hash("sha256", bytes) == row.rawSha256)
	raw += #bytes
	compressed += #z
end
assert(consumed == n and #manifest.report == 125 and raw == 22182318)
for _, arm in { "stock", "packed" } do
	local place = if arm == "stock" then b else roblox.deserializePlace(fs.readFile(path .. "B.rbxl"))
	local game = {
		PlaceId = 0,
		ServerScriptService = place:GetService("ServerScriptService"),
		StarterPlayer = place:GetService("StarterPlayer"),
		GetService = function(_, name)
			if name == "RunService" then
				return {
					IsEdit = function()
						return true
					end,
				}
			end
			return place:GetService(name)
		end,
	}
	local env = { game = game, workspace = place:GetService("Workspace") }
	local install = luau.load(fs.readFile(path .. arm .. ".studio.luau"), { environment = env })
	assert(install() == "cold join instrumentation installed")
	local server = game.ServerScriptService.SloppyTanks
	local client = game.StarterPlayer.StarterPlayerScripts.SloppyTanks
	for _, module in
		{ server.Main, server.Deployment, server.HouseCollapse, server.HouseFootings, client.OpeningAssets }
	do
		assert(luau.load(module.Source, { debugName = module.Name }))
	end
	assert(server.HouseCollapse.Source:find("local PACKED_ASSEMBLY_WAIT = 2", 1, true))
	assert(client.OpeningAssets.Source:find("BenchDamageInventory", 1, true))
	assert(server.Main.Source:find("Bots.calm = true", 1, true))
	local src = server.HouseFootings.Source
	if arm == "packed" then
		assert(src:find("activeCooks < 6", 1, true))
		assert(src:find("BenchDonorGroup", 1, true))
		assert(not src:find("ApplyMesh", 1, true))
		assert(server.Deployment.Source:find("then 1061", 1, true))
	else
		assert(src == a:GetService("ServerScriptService").SloppyTanks.HouseFootings.Source)
	end
end
print(
	"control scripts",
	count,
	"page scripts",
	n,
	"raw",
	raw,
	"Zstd",
	compressed,
	"stock and packed installers verified"
)
