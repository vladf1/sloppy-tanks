-- Lune only. Execute injected source through the actual queue/load/cache against
-- yielding native-call doubles. This checks ownership, not the Studio renderer.
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
return function(server, storage, catalog, models, bodies, candidate, fault)
	local index = storage.MeshIndexes
	local source = server.HouseFootings.Source
	local function slice(a, b)
		local start = assert(source:find(a, 1, true), a)
		return source:sub(start, assert(source:find(b, start, true)) - 1)
	end
	local module = slice("local chosenSkins = catalog.byUri", "local function bindMesh(")
		.. slice("local function load(name: string", "function HouseFootings.prepare(mapId")
		.. "return HouseFootings"
	local shards = {}
	for name in catalog.groups do
		shards[models[name].id] = name
	end
	for _, scenario in { "normal", "load-error", "cook-error", "late", "unexpected-uri", "wrong-center" } do
		local queue, cooks, imports = {}, 0, 0
		local busy, peak, live, invalid = 0, 0, 0, 0
		local function defer(fn)
			table.insert(queue, coroutine.create(fn))
		end
		local function pause()
			coroutine.yield()
		end
		local function cook(name, id)
			cooks += 1
			busy += 1
			peak = math.max(peak, busy)
			pause()
			busy -= 1
			if scenario == "cook-error" and name:sub(-2) == "01" and id == 2 then
				error("missing local mesh")
			end
			return {}
		end
		local service = {
			CreateMeshPartAsync = function()
				pause()
				live += 1
				local alive = true
				return {
					MeshContent = { SourceType = "opaque" },
					HasSkinnedMesh = true,
					Destroy = function()
						if not alive then
							invalid += 1
						end
						alive = false
						live -= 1
					end,
				}
			end,
		}
		local function asset(_, assetId)
			local name = assert(shards[assetId])
			for i = 1, 5 do
				pause()
			end
			imports += 1
			if scenario == "load-error" and name:sub(-2) == "01" then
				error("no asset")
			end
			local list = {}
			local chunks = luau.load(index[name].Source)().chunks
			for id, entry in catalog.groups[name].parts do
				local box = chunks[id].box
				list[id] = {
					Name = "c" .. id,
					Position = roblox.Vector3.new(box[1], box[2], box[3]),
					MeshContent = { Uri = entry.uri },
					IsA = function(_, kind)
						return kind == "MeshPart"
					end,
				}
			end
			if scenario == "unexpected-uri" and name:sub(-2) == "01" then
				list[1].MeshContent.Uri = "wrong"
			end
			if scenario == "wrong-center" and name:sub(-2) == "01" then
				list[1].Position = roblox.Vector3.new(12, 34, 56)
			end
			return {
				GetDescendants = function()
					return list
				end,
				FindFirstChild = function(_, key)
					assert(key == "c1")
					return list[1]
				end,
				Destroy = function() end,
			}
		end
		local function templates(_, shard, _, _, _, bakes, stats)
			assert(stats.remaining == 0)
			local houses = {}
			for owner, batches in shard.models do
				local parts = {}
				for _, batch in batches do
					local entry = assert(catalog.groups[stats.group]).parts[batch.chunk]
					table.insert(parts, assert(bakes[entry.uri]))
				end
				houses[owner] = { parts = parts }
			end
			return houses
		end
		local function serviceFor(_, key)
			if key == "AssetService" then
				return service
			end
			if key == "RunService" then
				return {
					Heartbeat = {
						Connect = function()
							return { Disconnect = function() end }
						end,
					},
				}
			end
			if key == "HttpService" then
				return {
					JSONEncode = function()
						return "{}"
					end,
				}
			end
			error(key)
		end
		local warning = {}
		local house = luau.load(module, {
			environment = {
				print = function() end,
				warn = function(...)
					table.insert(warning, table.concat({ ... }, " "))
				end,
				task = { spawn = defer, defer = defer, wait = pause },
				ModelAssets = models,
				catalog = catalog,
				HouseFootings = {},
				loading = {},
				packedByMap = {},
				experimentalPack = function()
					return "HouseHybrid"
				end,
				forMap = function(name, prefix)
					return name:sub(1, #prefix) == prefix
				end,
				center = function(box)
					return roblox.Vector3.new(box[1], box[2], box[3])
				end,
				TOLERANCE = 0.001,
				Enum = { CollisionFidelity = { Box = 1 }, ContentSourceType = { Opaque = "opaque" } },
				InsertService = { LoadAsset = asset },
				ServerStorage = storage,
				game = { GetService = serviceFor, ServerStorage = storage },
				require = function(mod)
					if mod.Name == "LocalBenchSkinCook" then
						return cook
					end
					if mod.Name == "Bodies_Neighborhood" then
						return bodies
					end
					return luau.load(mod.Source)()
				end,
				templates = templates,
			},
		})()
		local id = "Neighborhood"
		house.preparePacked(id, bodies.hash)
		for tick = 1, 150 do
			if #queue == 0 then
				break
			end
			local active = queue
			queue = {}
			for _, thread in active do
				local ok, err = coroutine.resume(thread)
				assert(ok, err)
				if coroutine.status(thread) ~= "dead" then
					table.insert(queue, thread)
				end
			end
			if tick == 3 then
				assert(
					imports == 0 and cooks == (if candidate then 6 else 0),
					scenario .. " wrong lead " .. tostring(cooks) .. " " .. table.concat(warning)
				)
			end
			if tick == 10 and scenario == "late" then
				house.abandonTrial()
			end
		end
		local success = scenario == "normal" and not fault
		assert(
			imports == 3 and peak == 6 and #queue == 0 and not house.pending(id),
			scenario .. " incomplete " .. table.concat(warning)
		)
		assert(house.packedReady(id) == success, scenario .. " wrong commit " .. table.concat(warning))
		assert(live == (if success then 125 else 0) and invalid == 0, scenario .. " stale donor")
		if scenario == "normal" and fault then
			assert(table.concat(warning):find("wrong shard or chunk", 1, true))
		end
	end
end
