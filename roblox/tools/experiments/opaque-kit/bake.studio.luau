--!nocheck
-- Studio only. Bake the seven selected meshes concurrently before binding.
do
	assert(game.PlaceId == 0 and game:GetService("RunService"):IsEdit())
	local footings = game.ServerScriptService.SloppyTanks.HouseFootings
	local function patch(needle, replacement)
		local source = footings.Source
		local first, last = string.find(source, needle, 1, true)
		assert(first and not string.find(source, needle, last + 1, true), needle)
		footings.Source = string.sub(source, 1, first - 1) .. replacement .. string.sub(source, last + 1)
	end
	patch("local function bindMesh(", [==[local activeCooks = 0
local chosenSkins = {
	["rbxassetid://86197418818941"] = {group = "HouseHybrid_Neighborhood_01", chunk = 28},
	["rbxassetid://72066970292913"] = {group = "HouseHybrid_Neighborhood_01", chunk = 29},
	["rbxassetid://125656994775435"] = {group = "HouseHybrid_Neighborhood_01", chunk = 30},
	["rbxassetid://71624036527514"] = {group = "HouseHybrid_Neighborhood_01", chunk = 31},
	["rbxassetid://72211133844261"] = {group = "HouseHybrid_Neighborhood_02", chunk = 22},
	["rbxassetid://113503032253566"] = {group = "HouseHybrid_Neighborhood_02", chunk = 23},
	["rbxassetid://117725039516840"] = {group = "HouseHybrid_Neighborhood_02", chunk = 24},
}
-- The unparented cooked MeshParts stay strongly owned by this load until
-- validation commits the whole group. On any exception load destroys them.
type Bakes = { [string]: MeshPart }
local function bakeVariantSkins(loaded, name, bakes: Bakes)
	local assets = game:GetService("AssetService")
	local count = 0
	for _, skin in loaded:GetDescendants() do
		if not skin:IsA("MeshPart") or not chosenSkins[skin.MeshContent.Uri] then
			continue
		end
		count += 1
		task.spawn(function()
			local uri = skin.MeshContent.Uri
			local began = os.clock()
			while activeCooks >= 2 do task.wait() end
			activeCooks += 1
			local started = os.clock()
			local concurrency = activeCooks
			local cooked
			local ok, err = pcall(function()
				local cook = require(game.ServerStorage.MeshIndexes.LocalBenchSkinCook)
				local id = assert(tonumber(string.match(skin.Name, "^c(%d+)$")))
				local expected = chosenSkins[uri]
				assert(expected.group == name and expected.chunk == id, "wrong group or mesh")
				local content = cook(id, skin.Position)
				cooked = assert(assets:CreateMeshPartAsync(content, { CollisionFidelity = Enum.CollisionFidelity.Box }))
				assert(cooked.HasSkinnedMesh and cooked.MeshContent.SourceType == Enum.ContentSourceType.Opaque)
				assert(not bakes[uri], "duplicate cook " .. uri)
				bakes[uri] = cooked
				cooked = nil
			end)
			activeCooks -= 1
			print("BenchCookBudget", name, skin.Name, concurrency, math.round(1000 * (started - began)), math.round(1000 * (os.clock() - started)))
			if cooked then cooked:Destroy() end
			print("BenchLocalSkin", uri, if ok then "ready" else tostring(err), math.round(1000 * (os.clock() - began)))
			count -= 1
		end)
	end
	while count > 0 do
		task.wait()
	end
	for uri, expected in chosenSkins do
		if expected.group == name then
			assert(bakes[uri], "missing cooked template " .. uri)
		end
	end
end

local function bindMesh(]==])
	patch("moving: boolean\n)", [==[moving: boolean,
	bakes: Bakes
): MeshPart]==])
	patch("pack: Pack\n): Houses", [==[pack: Pack,
	bakes: Bakes
): Houses]==])
	patch("bindMesh(part, root, batch, index.chunks[id], chunks, house.sources, moving)",
		[==[part = bindMesh(part, root, batch, index.chunks[id], chunks, house.sources, moving, bakes)]==])
	patch("part:AddTag(Config.OpeningMeshTag)", [==[part:AddTag(Config.OpeningMeshTag)
	return part]==])
	patch("local model: Model?", [==[local model: Model?
	-- Only this group owns its temporary parts. URI strings survive wrapper collection.
	local bakes: Bakes = {}]==])
	patch("model = loaded\n\t\treturn templates(loaded, index, bodies.chunks, require(ruins) :: Ruins, pack)", [==[model = loaded
		bakeVariantSkins(loaded, name, bakes)
		return templates(loaded, index, bodies.chunks, require(ruins) :: Ruins, pack, bakes)]==])
	patch("part:ClearAllChildren()\n\troot.CFrame", [==[local selected = chosenSkins[uri]
	if selected then
		assert(selected.chunk == id, "wrong target for " .. uri)
		local baked = assert(bakes[uri], "missing bake for " .. uri)
		-- Keep the donor itself. Its decoded content must still be owned
		-- when the cached template is cloned for a joining client.
		assert(baked ~= part and baked.Parent == nil and baked.Archivable, "invalid donor " .. uri)
		assert((baked.MeshSize - size).Magnitude < TOLERANCE, "wrong donor bounds " .. uri)
		baked.Name, baked.Size, baked.CFrame = part.Name, part.Size, part.CFrame
		baked:SetAttribute("BenchDonorTemplate", uri)
		-- The uploaded MeshPart stays in the disposable imported model.
		-- The unchanged remainder of bindMesh moves the original root onto the donor.
		part = baked
		local source = part.MeshContent.SourceType
		print("BenchSkinApplied", selected.group, part.Name, uri, source.Name, part.HasSkinnedMesh)
		assert(source == Enum.ContentSourceType.Opaque and part.HasSkinnedMesh, "bad applied mesh " .. uri)
	end
	part:ClearAllChildren()
	root.CFrame]==])
	patch("assert(not next(parts) and not next(roots), \"unmapped rig\")", [==[assert(not next(parts) and not next(roots), "unmapped rig")
	-- Verify the builder retained each actual cooked object exactly once.
	-- Do not transfer ownership to the cache if any rig is incomplete.
	local seen = {}
	for _, house in houses do
		for _, template in house.parts do
			local uri = template:GetAttribute("BenchDonorTemplate")
			if uri then
				local expected = assert(chosenSkins[uri])
				local same = bakes[uri] == template
				assert(same and not seen[uri] and template.Parent == nil, "wrong donor identity " .. uri)
				assert(template.Name == "c" .. expected.chunk and template:GetAttribute("PackedHouseSkin"))
				assert(template:FindFirstChild("r" .. expected.chunk), "missing donor root " .. uri)
				seen[uri] = true
				print("BenchDonorTemplate", expected.group, template.Name, uri, same)
			end
		end
	end
	for uri in bakes do
		assert(seen[uri], "unused donor template " .. uri)
	end]==])
	patch("if model then\n\t\tmodel:Destroy()", [==[if not ok or not result then
		for _, unused in bakes do
			unused:Destroy()
		end
	end
	table.clear(bakes)
	if model then
		model:Destroy()]==])
end
