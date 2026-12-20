local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local verifyQueue = require("./queue")
local out = "artifacts/performance/opaque125-build/"
local bytes = fs.readFile(out .. "B.rbxl")
assert(serde.hash("sha256", bytes) == serde.decode("json", fs.readFile(out .. "report.json")).B)
for _, trial in { "late", "early", "fault" } do
	local candidate = trial ~= "late"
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
	local folder = storage.LocalBenchPages
	for _, module in
		{
			server.Main,
			server.Deployment,
			server.Arena,
			server.HouseCollapse,
			server.HouseFootings,
			game.ReplicatedStorage.Shared.MeshData,
			client.OpeningAssets,
		}
	do
		assert(luau.load(module.Source, { debugName = module.Name }))
	end
	assert(server.HouseCollapse.Source:find("local PACKED_ASSEMBLY_WAIT = 2", 1, true))
	assert(client.OpeningAssets.Source:find("BenchDamageInventory", 1, true))
	assert(server.Main.Source:find("Bots.calm = true", 1, true))
	-- Execute the exact embedded plan against modules deserialized from this place.
	local s = server.HouseFootings.Source
	local start = assert(s:find("local function sourceJobs(", 1, true))
	local finish = assert(s:find("local function runQueue()", start, true))
	local index = storage.MeshIndexes
	local models = luau.load(fs.readFile("roblox/src/shared/ModelAssets.luau"))()
	local catalog = luau.load(folder.Metadata.Source)()
	local sourceJobs = luau.load(s:sub(start, finish - 1) .. "\nreturn sourceJobs", {
		environment = {
			ModelAssets = models,
			catalog = catalog,
			center = function(b)
				return roblox.Vector3.new(b[1], b[2], b[3])
			end,
		},
	})()
	local bodies = luau.load(index.Bodies_Neighborhood.Source)()
	local count, joints = 0, 0
	for name, group in catalog.groups do
		local shard = luau.load(index[name].Source)()
		local jobs = sourceJobs(name, shard, bodies, {})
		for i, job in jobs do
			local entry = assert(group.parts[i])
			assert(job.uri == entry.uri and job.chunk == i)
			for page = 1, entry.pages do
				assert(folder:FindFirstChild(entry.prefix .. page))
			end
			count += 1
			joints += entry.joints
		end
		local part = group.parts[1]
		local owner = part.owner
		part.owner = -1
		assert(not pcall(sourceJobs, name, shard, bodies, {}))
		part.owner = owner
		shard.sourceHash = "stale"
		assert(not pcall(sourceJobs, name, shard, bodies, {}))
	end
	assert(count == 125 and joints == 1085)
	assert(s:find("local early=" .. tostring(candidate) .. "\n", 1, true))
	assert(s:find("local fault=" .. tostring(fault) .. "\n", 1, true))
	local pre = assert(s:find("local pending=sourceJobs", 1, true))
	local submit = assert(s:find("if early then submitted=submit", 1, true))
	local load = assert(s:find("local loaded = InsertService:LoadAsset", 1, true))
	local verify = assert(s:find("verify(loaded,name,pending)", load, true))
	local post = assert(s:find("if not early then submitted=submit", 1, true))
	assert(pre < submit and submit < load and load < verify and verify < post)
	assert(server.Deployment.Source:find("then -1", 1, true))
	assert(server.Deployment.Source:find("BenchOverlapAck", 1, true))
	assert(server.Arena.Source:find('folder:SetAttribute("BenchDamageCount",1061)', 1, true))
	assert(server.Arena.Source:find('folder:SetAttribute("BenchDamageCount",2021)', 1, true))
	assert(game.ReplicatedStorage.Shared.MeshData.Source:find("MeshData.benchLaunchReturned", 1, true))
	assert(client.OpeningAssets.Source:find("BenchOverlapExpect", 1, true))
	-- Validate the exact two-phase expectation gate without running a game.
	local o = client.OpeningAssets.Source
	local e = assert(o:find("if expected==-1 then", 1, true))
	local f = assert(o:find("local parts: { MeshPart } = table.create(expected)", e, true))
	local count, marker, waits, timeout, stop, calls
	local gate = luau.load("return function(expected)\n" .. o:sub(e, f - 1) .. "\nreturn expected end", {
		environment = {
			arena = {
				GetAttribute = function(_, key)
					if key == "BenchDamageCount" then
						return count
					elseif key == "PackedMeshes" then
						return marker
					end
					return 1
				end,
			},
			cancelled = function()
				return stop
			end,
			os = {
				clock = function()
					return waits
				end,
			},
			deadline = 2,
			task = {
				wait = function()
					waits += 1
					if not timeout then
						marker = if count == 1061 then 125 else nil
					end
				end,
			},
			view = {
				say = function() end,
				fail = function()
					calls += 1
				end,
			},
			print = function() end,
		},
	})()
	for _, n in { 1061, 2021 } do
		count, marker, waits, timeout, stop, calls = n, -1, 0, false, false, 0
		assert(gate(-1) == n and waits == 1 and calls == 0)
		assert(gate(n) == n and waits == 1)
		stop = true
		assert(gate(-1) == false and calls == 0)
		marker, waits, timeout, stop = -1, 0, true, false
		assert(gate(-1) == false and waits == 2 and calls == 1)
	end
	verifyQueue(server, storage, catalog, models, bodies, candidate, fault)
	do
		local source = server.HouseFootings.Source
		local a = assert(source:find("local jobs, peak, finished = 0, 0, 0", 1, true))
		local b = assert(source:find("local queue = {}", a, true))
		local callback, observed, disconnected
		local now = 2
		local fake = {
			Heartbeat = {
				Connect = function(_, fn)
					callback = fn
					return {
						Disconnect = function()
							disconnected = true
						end,
					}
				end,
			},
			JSONEncode = function(_, row)
				assert(not row.tail)
				return row
			end,
		}
		local meshes = {}
		local code = source:sub(a, b - 1) .. "\nreturn beginLaunch,endLaunch,function(n) finished=n end"
		local begin, finish, done = luau.load(code, {
			environment = {
				os = {
					clock = function()
						return now
					end,
				},
				MeshData = meshes,
				game = {
					GetService = function()
						return fake
					end,
				},
				task = {
					defer = function(fn)
						fn()
					end,
				},
				print = function(name, row)
					assert(name == "BenchLaunchClock" and not observed)
					observed = row
				end,
			},
		})()
		begin()
		now = 2.004
		begin()
		now = 2.010
		callback(0.3)
		meshes.benchLaunchReturned("Bodies", 1.95, 2.12)
		for i, dt in { 10, 320, 80, 13, 16, 23, 27, 35, 15 } do
			now += dt / 1000
			done(i)
			callback(dt / 1000)
		end
		now += 0.001
		finish("finished")
		finish("aborted")
		assert(disconnected and not meshes.benchLaunchReturned and observed.samples == 10)
		assert(observed.firstRawMs == 300 and observed.firstWaitMs == 10 and observed.tailMs == 1)
		assert(observed.over25 == 4 and observed.over50 == 2 and observed.done == 9 and observed.reason == "finished")
		for i, v in { 320, 80, 35, 27, 23, 16 } do
			assert(observed.top[i][1] == v)
		end
		assert(observed.top[1][2] == 20 and observed.top[1][3] == 1 and observed.top[1][4] == 2)
		assert(observed.loads.Bodies[1] == -50 and observed.loads.Bodies[2] == 120)
	end
	print(trial, "ready: 125 plans, 1085 joints, queue cleanup, round expectation and launch clock")
	place:Destroy()
end
