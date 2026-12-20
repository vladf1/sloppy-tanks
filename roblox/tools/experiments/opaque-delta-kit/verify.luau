local fs = require("@lune/fs")
local serde = require("@lune/serde")
local roblox = require("@lune/roblox")
local luau = require("@lune/luau")
local base = "artifacts/performance/opaque125-build/"
local out = "artifacts/performance/opaque-delta-build/"
local plan = serde.decode("json", fs.readFile(out .. "plan.json"))
local old = roblox.deserializePlace(fs.readFile(base .. "B.rbxl"))
local new = roblox.deserializePlace(fs.readFile(out .. "B.rbxl"))
local function hash(bytes)
	return serde.hash("sha256", bytes)
end
local function scripts(place)
	local storage = place:GetService("ServerStorage")
	local pages = storage.LocalBenchPages
	local cook = storage.MeshIndexes.LocalBenchSkinCook
	local unchanged = {}
	for _, instance in place:GetDescendants() do
		if instance.Parent ~= pages and instance ~= cook then
			local key = instance:GetFullName()
			assert(not unchanged[key], key)
			unchanged[key] = {
				kind = instance.ClassName,
				source = if instance:IsA("LuaSourceContainer") then instance.Source else nil,
			}
		end
	end
	return unchanged, pages, cook.Source
end
local original, control, oldCook = scripts(old)
local changed, pages, cook = scripts(new)
local scriptsChecked = 0
for name, item in original do
	local found = assert(changed[name], name)
	assert(found.kind == item.kind and found.source == item.source, name)
	if item.source then
		scriptsChecked += 1
	end
	changed[name] = nil
end
assert(not next(changed))
assert(oldCook == fs.readFile(base .. "LocalBenchSkinCook.luau"))
assert(cook == fs.readFile(out .. "LocalBenchSkinCook.luau") and hash(cook) == plan.cook)
assert(luau.load(cook))
assert(pages.Metadata.Source == control.Metadata.Source and hash(pages.Metadata.Source) == plan.metadata)
assert(#pages:GetChildren() == 126 and #plan.report == 125)
local catalog = luau.load(pages.Metadata.Source)()
-- Exercise the actual decoder inside its original 256-face loop to catch a carry reset.
local begin = assert(cook:find("local previous = 1", 1, true))
local finish = assert(cook:find("local first = positionIds[a]", begin, true))
local decode =
	luau.load("return function(bytes, entry, indexAt)\n local BATCH_FACES=256\n" .. cook:sub(begin, finish - 1) .. [[
 assert(math.min(a,b,c)>0 and math.max(a,b,c)<=entry.vertices)
 buffer.writeu16(bytes,at,a-1)
 buffer.writeu16(bytes,at+2,b-1)
 buffer.writeu16(bytes,at+4,c-1)
 end end end
]])()
local raw, packed = 0, 0
local seen = {}
for _, row in plan.report do
	local item = catalog.groups[row.group].parts[row.chunk]
	assert(item == catalog.byUri[row.uri] and item.owner == row.owner and item.joints == #row.bodies)
	assert(item.vertices == row.vertices and item.triangles == row.triangles and item.prefix == row.prefix)
	assert(item.uvs == row.uvs and item.pages == row.pageCount and not seen[item.prefix])
	seen[item.prefix] = true
	local holder = assert(pages:FindFirstChild(item.prefix))
	assert(holder:IsA("Folder") and #holder:GetChildren() == 0)
	local frame = holder:GetAttribute("Zstd")
	assert(type(frame) == "string" and #frame == row.deltaZstd and hash(frame) == row.deltaSHA)
	local bytes = buffer.fromstring(serde.decompress("zstd", frame))
	local indexAt = item.joints * 14 + item.vertices * (if item.uvs then 36 else 28)
	assert(buffer.len(bytes) == row.bytes and indexAt + item.triangles * 6 == row.bytes)
	decode(bytes, item, indexAt)
	assert(hash(buffer.tostring(bytes)) == row.rawSha256, row.prefix)
	raw += row.bytes
	packed += #frame
end
assert(raw == 22182318 and packed == plan.packedBytes)
-- One unmodified packed installer for both files. Compare every patched script.
local install = fs.readFile(base .. "packed.studio.luau")
assert(hash(install) == plan.installer)
local patched = {}
for i, place in { old, new } do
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
	assert(luau.load(install, { environment = env })() == "cold join instrumentation installed")
	local server = game.ServerScriptService.SloppyTanks
	local client = game.StarterPlayer.StarterPlayerScripts.SloppyTanks
	for _, obj in { server.Main, server.Deployment, server.HouseCollapse, server.HouseFootings, client.OpeningAssets } do
		assert(luau.load(obj.Source))
		if i == 1 then
			patched[obj.Name] = obj.Source
		else
			assert(patched[obj.Name] == obj.Source)
		end
	end
	assert(server.HouseCollapse.Source:find("local PACKED_ASSEMBLY_WAIT = 2", 1, true))
	assert(server.HouseFootings.Source:find("activeCooks < 6", 1, true))
	assert(server.Deployment.Source:find("then 1061", 1, true))
	assert(client.OpeningAssets.Source:find("BenchDamageInventory", 1, true))
end
print(
	"Verified all",
	scriptsChecked,
	"unchanged scripts, both installers, 125 frames",
	packed,
	"Zstd bytes",
	raw,
	"original bytes"
)
