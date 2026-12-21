-- Emit page boundaries and the exact bytes for the publisher's Zstd encoder.
local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local stdio = require("@lune/stdio")
local group = roblox.deserializeModel(fs.readFile(process.args[1]))[1]
local pages, bytes = {}, {}
for _, page in group:GetChildren() do
	local content = page:GetAttribute("Bytes")
	table.insert(pages, { page.Name, #content })
	table.insert(bytes, content)
end
stdio.write(serde.encode("json", { hash = group:GetAttribute("Hash"), pages = pages }) .. "\n")
for _, data in bytes do
	stdio.write(data)
end
