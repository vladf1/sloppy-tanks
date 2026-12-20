-- Run only against the source kit's local, dry-run place. Simulated wait clock and MeshParts.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local root = "artifacts/performance/opaque125-build/"
local out = "artifacts/performance/opaque125-stage-build/"
local bytes = fs.readFile(root .. "B.rbxl")
local report = serde.decode("json", fs.readFile(root .. "report.json"))
assert(serde.hash("sha256", bytes) == report.B)
assert(report.sourceHash == "ec1d48784f5fdbc3" and #report.report == 125)
print("Local B.rbxl SHA-256", report.B)

for _, trial in { "control", "staged", "fault" } do
	local candidate = trial ~= "control"
	local fault = trial == "fault"
	local place = roblox.deserializePlace(bytes)
	local game = {
		PlaceId = 0,
		ReplicatedStorage = place:GetService("ReplicatedStorage"),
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
	local install = luau.load(fs.readFile(out .. trial .. ".studio.luau"), { environment = env })
	assert(install() == "cold join instrumentation installed")
	local server = game.ServerScriptService.SloppyTanks
	local client = game.StarterPlayer.StarterPlayerScripts.SloppyTanks
	local storage = game:GetService("ServerStorage")
	local index = storage.MeshIndexes
	local catalog = luau.load(storage.LocalBenchPages.Metadata.Source)()
	local bodies = luau.load(index.Bodies_Neighborhood.Source)()
	assert(bodies.hash == report.sourceHash)
	for _, mod in
		{
			server.Main,
			server.Deployment,
			server.Arena,
			server.HouseCollapse,
			server.HouseFootings,
			client.OpeningAssets,
			game.ReplicatedStorage.Shared.MeshData,
		}
	do
		assert(luau.load(mod.Source, { debugName = mod.Name }))
	end
	assert(server.HouseCollapse.Source:find("local PACKED_ASSEMBLY_WAIT = 2", 1, true))
	assert(server.HouseFootings.Source:find("local early=true", 1, true))
	assert(server.HouseFootings.Source:find("local fault=" .. tostring(fault), 1, true))
	assert(server.HouseFootings.Source:find("while activeCooks < 6", 1, true))
	assert(server.Arena.Source:find('folder:SetAttribute("BenchDamageCount",1061)', 1, true))
	assert(server.Arena.Source:find('folder:SetAttribute("BenchDamageCount",2021)', 1, true))
	assert(server.Deployment.Source:find("BenchOverlapAck", 1, true))
	assert(client.OpeningAssets.Source:find("BenchOverlapExpect", 1, true))
	assert(client.OpeningAssets.Source:find("BenchDamageInventory", 1, true))
	-- Load the actual injected assembly and stand-in functions. Replace only unrelated
	-- world state, sources and services with local values for deterministic scenarios.
	do
		local src = server.HouseCollapse.Source
		assert(src:find("local rawEnabled=" .. tostring(candidate), 1, true))
		assert(server.Arena.Source:find("end,rawService)", 1, true))
		assert(client.OpeningAssets.Source:find("if sample.keys[k] then return false end", 1, true))
		local function section(text, head, tail)
			local start = assert(text:find(head, 1, true), head)
			return text:sub(start, assert(text:find(tail, start, true), tail) - 1)
		end
		local raw = section(src, "local PACKED_ASSEMBLY_WAIT", "local function coverFrame(")
			.. section(src, "local function cloneBody(", "local function landOnWalls(")
			.. section(src, "local function stagePart(", "-- A blow at ")
			.. section(src, "function HouseCollapse.reset()", "-- A watchtower")
			.. "return standIn,rawStaging,stageRaw"
		local foot = section(server.HouseFootings.Source, "local function packsBody(", "local function templates(")
		local HouseFootings, HouseCollapse = {}, {}
		luau.load(foot, { environment = { HouseFootings = HouseFootings } })()
		local create = roblox.Instance.new
		local name = "Neighborhood"
		local ruins = luau.load(index.Ruins_Neighborhood.Source)()
		local packs = {}
		local totalBytes = 0
		for shard in catalog.groups do
			for owner, batches in luau.load(index[shard].Source)().models do
				local seen = {}
				for _, batch in batches do
					for i, id in batch.sources do
						seen[id] = batch.bodies[i]
					end
				end
				for body, info in ruins[owner].bodies do
					for _, id in info.chunks do
						assert(HouseFootings.benchRetain(info) == (seen[id] == nil))
						if not seen[id] then
							totalBytes += bodies.chunks[id][2]
						end
					end
				end
				packs[owner] = batches
			end
		end
		assert(totalBytes == 14585566)
		local function basePart(id)
			local p = create("MeshPart")
			p.Name = "c" .. id
			p.CastShadow = true
			p.Transparency = 0.25
			p.CanCollide = false
			p.CanQuery = false
			p.CanTouch = false
			p.Anchored = true
			return p
		end
		local ready, packed, remaining, now, stepMs, missing, created, report, abandon, overrun, clockTicks
		local counter = {}
		local mesh = {
			ready = function(group)
				return group == bodies and ready
			end,
			part = function(group, id)
				assert(group == bodies)
				if missing == id then
					return nil
				end
				created += 1
				if overrun then
					now += 0.0002
				end
				local p = basePart(id)
				table.insert(counter, p)
				return p, roblox.Vector3.new(id, 0, 0)
			end,
		}
		HouseFootings.clone = function(_, owner, _, moving)
			if not moving or not packed then
				return nil
			end
			local rig = { parts = {}, bones = {}, sources = {}, motion = {}, hybrid = true }
			for _, batch in packs[owner] do
				local skin = basePart(batch.chunk)
				skin:SetAttribute("PackedHouseSkin", true)
				table.insert(rig.parts, skin)
				for i, id in batch.sources do
					rig.sources[id] = true
					rig.bones[batch.bodies[i]] = {}
				end
			end
			return rig
		end
		HouseFootings.pending = function()
			return remaining > 0
		end
		HouseFootings.packedReady = function()
			return remaining <= 0 and packed
		end
		HouseFootings.abandonTrial = function()
			abandon += 1
		end
		local reportCount = 0
		local environment = {
			HouseCollapse = HouseCollapse,
			HouseFootings = HouseFootings,
			Instance = roblox.Instance,
			CFrame = roblox.CFrame,
			MeshData = mesh,
			standing = {},
			ruins = {},
			sills = {},
			movingBones = {},
			movingSkins = {},
			retiredSkins = {},
			houseData = function(_, id)
				return ruins[id]
			end,
			bodiesGroup = function()
				return bodies
			end,
			coverFrame = function()
				return roblox.CFrame.identity
			end,
			module = function()
				return {}
			end,
			require = function(m)
				return m
			end,
			os = {
				clock = function()
					return now
				end,
			},
			task = {
				wait = function()
					now += stepMs / 1000
					remaining -= 1
					clockTicks += 1
				end,
			},
			print = function(tag, value)
				if tag == "BenchRawStage" then
					report = value
					reportCount += 1
				end
			end,
			game = {
				GetService = function()
					return {
						JSONEncode = function(_, r)
							return r
						end,
					}
				end,
			},
		}
		local standIn, pending, stage = luau.load(raw, { environment = environment })()
		local function setup(toPack, waits)
			HouseCollapse.reset()
			ready, packed, remaining, now, stepMs, missing, created, report, abandon, overrun, clockTicks =
				true, toPack, waits, 0, 16, nil, 0, nil, 0, false, 0
			counter = {}
			local arena = create("Folder")
			arena.Parent = create("Folder")
			arena:SetAttribute("PackedMeshes", -1)
			local folder = create("Folder")
			folder.Parent = arena
			local houses = {}
			for id = 63, 99 do
				local model = create("Model")
				model.Parent = folder
				model:SetAttribute("Dressed", true)
				table.insert(houses, { alive = true, id = id, model = model })
			end
			return arena, houses
		end
		local function commit(toPack, waits, slow)
			local arena, houses = setup(toPack, waits)
			overrun = slow
			local serve = HouseCollapse.benchRawService(name, arena, houses)
			assert((serve ~= nil) == candidate)
			local decision = HouseCollapse.waitForPacked(name, function()
				return true
			end, serve)
			assert(decision == toPack and clockTicks == waits and abandon == (if toPack then 0 else 1))
			local staged = math.min(if candidate then waits else 0, 37)
			local stagedCount = created
			for i, house in houses do
				assert((house.model:FindFirstChild("Bodies") ~= nil) == (i <= staged))
				assert((pending[house] ~= nil) == (i <= staged))
				assert(not environment.standing[house])
			end
			if not decision then
				arena:SetAttribute("PackedMeshes", nil)
			end
			overrun = false
			local attached, skinCount, rawCount = 0, 0, 0
			for _, house in houses do
				local before = house.model:FindFirstChild("Bodies")
				local adopted = if before then before:GetChildren() else {}
				local state = assert(standIn(name, house, true, false))
				local final = assert(house.model.Bodies)
				for _, p in adopted do
					assert(p.Parent == final and p:GetAttribute("Shown") == 0.25)
				end
				assert(not before or before == final)
				assert(standIn(name, house, true, false) == state)
				for _, p in final:GetChildren() do
					attached += 1
					assert(p:GetAttribute("Shown") == 0.25 and p:GetAttribute("ShownShadow") == true)
					if p:GetAttribute("PackedHouseSkin") then
						skinCount += 1
					else
						rawCount += 1
					end
				end
			end
			assert(next(pending) == nil and created == 2021)
			assert(
				report.commits == 37
					and #report.rows == staged
					and report.adopted == stagedCount
					and report.made == stagedCount
			)
			assert(report.over == (if slow then staged else 0) and report.overlap == (if toPack then 3 else 0))
			if staged == 37 then
				assert(stagedCount == 936 and report.bytes == totalBytes)
			end
			assert(attached == (if toPack then 1061 else 2021) and skinCount == (if toPack then 125 else 0))
			assert(rawCount == (if toPack then 936 else 2021))
			arena:Destroy()
		end
		commit(true, 40, false)
		commit(false, 40, false)
		commit(true, 0, false)
		commit(false, 3, true)
		-- Already cancelled launches and the last two milliseconds permit no new work.
		local arena, houses = setup(true, 4)
		local service = HouseCollapse.benchRawService(name, arena, houses)
		if service then
			service(0.002)
			assert(not next(pending) and created == 0)
		end
		assert(not HouseCollapse.waitForPacked(name, function()
			return false
		end, service))
		assert(not next(pending) and created == 0 and clockTicks == 0 and abandon == 1)
		arena:Destroy()
		arena, houses = setup(true, 400)
		stepMs = 250
		local serve = HouseCollapse.benchRawService(name, arena, houses)
		assert(not HouseCollapse.waitForPacked(name, function()
			return true
		end, serve))
		assert(clockTicks == 8 and now == 2 and abandon == 1)
		assert(not houses[9].model:FindFirstChild("Bodies"))
		if candidate then
			assert(houses[8].model:FindFirstChild("Bodies"))
		end
		HouseCollapse.reset()
		assert(not next(pending))
		for _, h in houses do
			assert(not h.model:FindFirstChild("Bodies"))
		end
		arena:Destroy()
		arena, houses = setup(true, 3)
		local first = houses[1]
		ready = false
		assert(stage(name, first, arena) == 0 and not next(pending))
		ready = true
		missing = 4
		assert(stage(name, first, arena) == 0 and not next(pending) and not first.model:FindFirstChild("Bodies"))
		for _, p in counter do
			assert(not p.Parent)
		end
		missing = nil
		assert(stage(name, first, arena) > 0)
		local made = created
		assert(stage(name, first, arena) == 0 and created == made)
		local prior = first.model.Bodies
		local replaced = create("Model")
		replaced.Parent = first.model.Parent
		replaced:SetAttribute("Dressed", true)
		first.model = replaced
		assert(standIn(name, first, true, false))
		assert(not prior.Parent and replaced.Bodies ~= prior and not next(pending))
		local second = houses[2]
		assert(stage(name, second, arena) > 0)
		local doomed = second.model.Bodies
		HouseCollapse.clear(second)
		assert(not doomed.Parent and not next(pending))
		local third = houses[3]
		assert(stage(name, third, arena) > 0)
		missing = ruins[third.id].ruin[1]
		assert(missing and not standIn(name, third, true, false))
		assert(not next(pending) and not third.model:FindFirstChild("Bodies") and not environment.standing[third])
		missing = nil
		local fourth = houses[4]
		HouseCollapse.benchRawService(name, arena, houses)
		assert(stage(name, fourth, arena) > 0)
		local f = fourth.model.Bodies
		local dupe = f:GetChildren()[1]:Clone()
		dupe.Parent = f
		local success, reason = pcall(standIn, name, fourth, true, false)
		assert(not success and tostring(reason):find("duplicate chunk", 1, true), tostring(reason))
		local fifth = houses[5]
		assert(stage(name, fifth, arena) > 0)
		local extra = create("Folder")
		extra.Name = "Bodies"
		extra.Parent = fifth.model
		success, reason = pcall(standIn, name, fifth, true, false)
		assert(not success and tostring(reason):find("duplicate or missing Bodies", 1, true), tostring(reason))
		arena:Destroy()
		HouseCollapse.reset()
		assert(not next(pending) and reportCount == 4)
		print(
			trial,
			"verified 37 houses, packed and stock part identity, cached and partial staging, duplicate rejection, cleanup and deadline"
		)
	end

	place:Destroy()
end
