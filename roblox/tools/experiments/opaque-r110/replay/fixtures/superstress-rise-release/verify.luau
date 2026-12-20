local fs = require("@lune/fs")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")

local before = roblox.deserializePlace(fs.readFile(
	"artifacts/performance/solo-damage-recovery-release/SloppyTanks.rbxl"
))
local after = roblox.deserializePlace(fs.readFile(
	"artifacts/performance/superstress-rise-release/SloppyTanks.rbxl"
))
local changes = {
	["ServerScriptService.SloppyTanks.Arena"] = true,
	["ServerScriptService.SloppyTanks.HouseCollapse"] = true,
	["ServerScriptService.SloppyTanks.Levels.Superstress"] = true,
}
local scripts, pages = {}, {}
for _, item in after:GetDescendants() do
	if item:IsA("LuaSourceContainer") then
		assert(not scripts[item:GetFullName()])
		scripts[item:GetFullName()] = item.Source
	elseif item:GetAttribute("Zstd") ~= nil then
		pages[item:GetFullName()] = item
	end
end
local scriptCount, pageCount, rawSize = 0, 0, 0
for _, item in before:GetDescendants() do
	local name = item:GetFullName()
	if item:IsA("LuaSourceContainer") then
		local source = assert(scripts[name], name)
		if item.Source ~= source then
			assert(changes[name], name)
			changes[name] = nil
			item.Source = source
		end
		scripts[name] = nil
		scriptCount += 1
	elseif item:GetAttribute("Zstd") ~= nil then
		local updated = assert(pages[name], name)
		local oldPage, newPage = item:GetAttribute("Zstd"), updated:GetAttribute("Zstd")
		local source = serde.decompress("zstd", oldPage)
		assert(#source == item:GetAttribute("Size") and source == serde.decompress("zstd", newPage), name)
		assert(item:GetAttribute("Size") == updated:GetAttribute("Size"), name)
		item:SetAttribute("Zstd", nil)
		updated:SetAttribute("Zstd", nil)
		rawSize += #source
		pageCount += 1
		pages[name] = nil
	end
end
assert(scriptCount == 271 and pageCount > 0 and not next(scripts) and not next(pages) and not next(changes))
assert(roblox.serializePlace(before) == roblox.serializePlace(after))
print(("Verified three changed sources, %d compact pages and %d identical uncompressed bytes"):format(pageCount, rawSize))
