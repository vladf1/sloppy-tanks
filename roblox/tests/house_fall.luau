--!nocheck
-- Exercise the section watcher and house preparation with controlled poses and downloads.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local V = roblox.Vector3
return function(test, shared, root)
	local config = shared("Config")
	local M = config.M
	local fall = luau.load(fs.readFile(root .. "/src/server/HouseFall.luau"), {
		environment = {
			script = { Parent = {} },
			game = {
				GetService = function()
					return { Shared = { Config = config } }
				end,
			},
			require = function(m)
				return m
			end,
			Vector3 = V,
		},
	})()
	local center = V.new(10, 0, 10) * M
	local function panel()
		local at = center + V.new(3, 3, -4) * M
		local part = {
			Position = at,
			AssemblyCenterOfMass = at,
			CFrame = roblox.CFrame.new(at),
			Size = V.one,
			AssemblyLinearVelocity = V.zero,
			AssemblyAngularVelocity = V.zero,
			CollisionGroup = "Landing",
		}
		local piece = { root = part, parts = { part } }
		piece.watch = fall.watch({ piece.parts }, V.xAxis, 10, 100, center)
		return piece, part
	end
	test("an older panel gets a full second to slide outward on each new wedge", function()
		local piece, part = panel()
		piece.watch(piece, 2)
		assert(part.CollisionGroup == "Landing")
		assert((part.AssemblyLinearVelocity - V.new(0.72, -0.6, -0.96) * M).Magnitude < 1e-4)
		part.AssemblyLinearVelocity = V.yAxis * -3 * M
		piece.watch(piece, 2.8)
		part.AssemblyLinearVelocity = V.zero
		piece.watch(piece, 3.1)
		piece.watch(piece, 4.05)
		assert(part.CollisionGroup == "Landing")
		piece.watch(piece, 4.12)
		assert(part.CollisionGroup == "Rubble")
	end)
	test("a slow tipping section cannot count its initial wobble as a landing", function()
		local piece, part = panel()
		part.AssemblyAngularVelocity = V.xAxis * 0.35
		for i = 1, 21 do
			piece.watch(piece, i / 60)
		end
		assert(not fall.landed[piece])
		part.AssemblyLinearVelocity = -V.yAxis * 12 * M
		piece.watch(piece, 0.36)
		part.AssemblyLinearVelocity = V.zero
		piece.watch(piece, 0.38)
		assert(fall.landed[piece])
	end)

	-- Stands in for ReplicatedStorage: a real instance, so parts can be parented to it.
	local sharedModules
	roblox.implementMethod("Configuration", "WaitForChild", function()
		return sharedModules
	end)

	-- Hold the shared model load until every house has had time to request it.
	-- Arena.build must return immediately; the renderable ground is already dressed.
	local function opening(mapId, houses, uploaded, missing, hangar, footings, scenario)
		scenario = scenario or {}
		local waiting, deferred, nextFrame = {}, {}, {}
		local requests, prepared, downloaded = 0, false, not uploaded
		local function spawn(fn, ...)
			local thread = if type(fn) == "thread" then fn else coroutine.create(fn)
			assert(coroutine.resume(thread, ...))
		end
		local function suspend(queue)
			table.insert(queue, coroutine.running())
			coroutine.yield()
		end
		local function run(queue)
			for _, thread in queue do
				spawn(thread)
			end
		end
		local function step()
			local ready = nextFrame
			nextFrame = {}
			run(ready)
			run(deferred)
			table.clear(deferred)
		end
		local function fetch()
			if not downloaded then
				suspend(waiting)
			end
		end
		local modules = { FindFirstChild = rawget }
		local function index(name, data)
			data.IsA = function()
				return true
			end
			modules[name] = data
			return data
		end
		local name = "Bodies_" .. mapId
		local group = index(name, { script = { Name = name }, hash = "current" })
		local ruins = index("Ruins_" .. mapId, {})
		local models = index("Cover_" .. mapId, { models = {} }).models
		local covers = {}
		for i, house in houses do
			index("Frame_" .. mapId .. "_" .. i, {})
			ruins[i] = house
			models[i] = {}
			covers[i] = if scenario.covers
				then scenario.covers[i]
				else { kind = "House", x = i, y = 0, z = 0, turn = 0, hp = 100 }
		end
		local function noop() end
		local function yes()
			return true
		end
		local layout = {
			maps = {
				[mapId] = { id = mapId, cover = covers, half = 40, scale = 1, rules = {} },
			},
		}
		if hangar then
			local source = shared("Layout")
			layout.spawns = source.spawns
			for i, id in hangar.ids do
				covers[i].x = source.maps[mapId].cover[id].x
				covers[i].z = source.maps[mapId].cover[id].z
			end
		end
		local assets = {
			Buildings = shared("Buildings"),
			Config = config,
			Layout = layout,
			Relief = shared("Relief"),
			Look = { apply = noop },
			Net = {
				remote = function()
					return { FireAllClients = noop }
				end,
			},
			ModelAssets = { [name] = { hash = if uploaded then "current" else "old" } },
			MeshData = {
				meshesFolder = function()
					return modules
				end,
				restFrames = function()
					return { roblox.CFrame.identity }
				end,
				ready = function()
					return prepared
				end,
				prepare = function(g)
					assert(g == group)
					requests += 1
					fetch()
					prepared = true
				end,
				part = function(_, id)
					fetch()
					if id == missing then
						return nil
					end
					local part = roblox.Instance.new("MeshPart")
					part.Transparency = 0
					part.CastShadow = true
					if footings then
						part.Size = V.new(6, if id == 3 then 8 else 6, 6)
						part.Position = V.zero
						part.CFrame = roblox.CFrame.identity
					end
					part:SetAttribute("Chunk", id)
					return part, V.zero
				end,
			},
		}
		local function zero()
			return 0
		end
		local skinLoader = footings or { prepare = noop, clone = noop }
		skinLoader.hasPacked = skinLoader.hasPacked or function()
			return false
		end
		local server = {
			FallenPieces = {
				MAX_FRAGMENTS = 1,
				makeRoom = noop,
				live = zero,
				now = zero,
				drop = scenario.drop,
			},
			HouseFootings = skinLoader,
			MapVisuals = scenario.visuals or {
				ready = yes,
				placeScenery = yes,
				dressCover = function(_, _, model)
					model:SetAttribute("Dressed", true)
				end,
			},
		}
		local env = table.clone(roblox)
		env.OverlapParams = {
			new = function()
				return {}
			end,
		}
		if hangar then
			env.os = {
				clock = function()
					return hangar.time
				end,
			}
		end
		-- The untouched houses' bodies wait in here, beside the shared modules.
		local storage = roblox.Instance.new("Configuration")
		sharedModules = assets
		env.script = { Parent = server }
		env.workspace = roblox.Instance.new("Folder")
		if hangar and hangar.paced then
			env.workspace:SetAttribute("TestHybridHouses", true)
			env.workspace:SetAttribute("TestPacedHouseAssets", true)
		end
		env.require = function(item)
			return item
		end
		env.game = {
			GetService = function(_, name)
				if name == "ReplicatedStorage" then
					return storage
				end
				return {
					IsCollisionGroupRegistered = yes,
					CollisionGroupSetCollidable = noop,
				}
			end,
		}
		env.task = {
			spawn = spawn,
			defer = function(thread)
				table.insert(deferred, thread)
			end,
			wait = function()
				suspend(nextFrame)
			end,
			delay = noop,
		}
		for _, id in { "HouseCollapse", "TowerFall", "Arena" } do
			server[id] = luau.load(fs.readFile(root .. "/src/server/" .. id .. ".luau"), {
				environment = env,
				debugName = id,
			})()
		end
		local arena = server.Arena
		arena.themes[mapId] = { builders = { House = noop, Tower = noop } }
		arena.build(
			mapId,
			nil,
			if hangar
				then function()
					return not hangar.playing
				end
				else nil
		)
		if not scenario.visuals then
			assert(arena.folder:GetAttribute("Dressed"))
		end
		return arena,
			server.HouseCollapse,
			step,
			function()
				downloaded = true
				run(waiting)
				run(deferred)
				table.clear(deferred)
				return #waiting, requests
			end,
			assets.MeshData
	end
	local houses =
		table.create(3, { ruin = { 1 }, bodies = { { chunks = { 2, 3 }, sheet = true } } })
	test(
		"a voted arena retries after a scenery timeout and dresses only the active arena",
		function()
			for _, replace in { false, true } do
				local attempts, dressed = 0, 0
				local ready = false
				local arena, _, step = opening("Neighborhood", houses, false, nil, nil, nil, {
					visuals = {
						ready = function()
							return ready
						end,
						placeScenery = function(_, folder)
							if not ready then
								return false
							end
							assert(folder.Parent, "tried to dress a discarded arena")
							dressed += 1
							return true
						end,
						dressCover = function(_, _, model)
							if ready then
								model:SetAttribute("Dressed", true)
							end
						end,
						prepare = function()
							attempts += 1
							if attempts == 1 then
								error("Timed out preparing Neighborhood", 0)
							end
							ready = true
						end,
					},
				})
				local first = arena.folder
				assert(attempts == 1 and not first:GetAttribute("Dressed"))
				if replace then
					arena.build("Neighborhood")
				end
				step()
				assert(attempts == 2 and dressed == 1, "retry should dress only the current arena")
				assert(arena.folder:GetAttribute("Dressed"), "late assets never reached the arena")
				for _, cover in arena.covers do
					assert(
						cover.model:GetAttribute("Dressed"),
						"late assets never dressed the cover"
					)
				end
			end
		end
	)
	test("both Village towers lose their hit boxes and leave footings when destroyed", function()
		local covers, exports = {}, {}
		for _, cover in shared("Layout").maps.Village.cover do
			if cover.kind == "Tower" then
				table.insert(covers, cover)
				table.insert(exports, {
					tower = true,
					plinth = { turn = 0, w = 2, d = 2, h = 0 },
					hits = { { 0, 2, 0, 0.5, 2, 0.5, 0, 0, 0, 1 } },
					bodies = { { chunks = { 2 } } },
					ruin = { 1 },
				})
			end
		end
		assert(#covers == 2, "expected the two authored Village towers")
		local falls = 0
		local arena = opening("Village", exports, false, nil, nil, nil, {
			covers = covers,
			drop = function(options)
				falls += 1
				assert(options.group == "Toppling" and #options.parts == 1)
				local rootPart = options.parts[1]
				assert(not rootPart.CanQuery and not rootPart.CanCollide)
				rootPart.Parent = options.folder
				rootPart.AssemblyCenterOfMass = rootPart.Position
				for _, part in options.carried do
					part.Parent = options.folder
				end
				return { root = rootPart }
			end,
		})
		local invalidated = {}
		arena.onFootprintChanged = function(cover)
			assert(not cover.alive)
			invalidated[cover.id] = true
		end
		for _, tower in arena.covers do
			local model = tower.model
			assert(model.Hit.CanQuery and model.Hit.CanCollide)
			model.Hit.Position = model.Hit.CFrame.Position
			assert(arena.damage(tower, tower.hp, tower.position + V.xAxis, nil))
			assert(
				not model.Parent and invalidated[tower.id],
				"tower footprint stayed in the arena"
			)
		end
		assert(falls == 2 and #arena.coverFolder.Ruins:GetChildren() == 2)
	end)
	test("a cold house upload resumes one complete hidden house per frame", function()
		for _, map in { "Village", "Neighborhood" } do
			local arena, collapse, step, finish = opening(map, houses, true)
			for _ = 1, #houses do
				step()
			end
			local waiting, requests = finish()
			assert(waiting == 1 and requests == 1, "parked a worker per body")
			for i, cover in arena.covers do
				local folder = assert(collapse.preparedMeshes(cover))
				assert(#folder:GetChildren() == 3)
				assert(folder.Parent.Name == "HouseBodies" and folder:GetAttribute("At"))
				assert(not cover.model:FindFirstChild("Bodies"), "clients would fetch it now")
				for _, part in folder:GetChildren() do
					assert(part.Transparency == 1 and not part.CastShadow)
				end
				local nextCover = arena.covers[i + 1]
				assert(not nextCover or not collapse.preparedMeshes(nextCover))
				step()
			end
		end
	end)
	test("Village keeps every spawn lane and both direct shots ahead of the far corners", function()
		local hangar = { time = 0, ids = { 12, 53, 11, 54, 42, 84, 52, 8, 9, 7, 10, 49, 50, 51 } }
		local arena, collapse, step, finish =
			opening("Village", table.create(#hangar.ids, houses[1]), true, nil, hangar)
		finish()
		local function prepared(i)
			return collapse.preparedMeshes(arena.covers[i]) ~= nil
		end
		assert(prepared(7) and not prepared(10))
		step()
		assert(prepared(10), "a warm visit waited for the next spawn house")
		hangar.time = 0.4
		for _ = 1, 5 do
			step()
		end
		assert(prepared(8) and prepared(9) and not prepared(3))
		for tenth = 5, 40 do
			hangar.time = tenth / 10
			step()
		end
		for i, id in hangar.ids do
			assert(prepared(i) == (i > 2), `unexpected opening state for house {id}`)
		end
		collapse.strike("Village", arena.covers[2], V.zero, 0.1, nil, function() end)
		assert(prepared(2), "a hit waited behind the warmup")
		hangar.playing = true
		step()
		assert(prepared(1), "deploy left the queue throttled")
	end)
	test("corner houses can finish before the tank and terrain are ready", function()
		local hangar = { time = 0, ids = { 12, 53, 52, 8, 9, 7 } }
		local arena, collapse, step, finish =
			opening("Village", table.create(#hangar.ids, houses[1]), true, nil, hangar)
		finish()
		for tenth = 1, 40 do
			hangar.time = tenth / 10
			step()
		end
		assert(not collapse.preparedMeshes(arena.covers[1]), "competed with early textures")
		for tenth = 41, 50 do
			hangar.time = tenth / 10
			step()
		end
		assert(
			collapse.preparedMeshes(arena.covers[1]) and collapse.preparedMeshes(arena.covers[2]),
			"missed early armor handoff"
		)
	end)
	test("the hangar warms the whole field even when no player deploys", function()
		local hangar = { time = 0, ids = { 12, 52, 8, 9, 7 } }
		local arena, collapse, step, finish =
			opening("Village", table.create(#hangar.ids, houses[1]), true, nil, hangar)
		finish()
		for _ = 1, 8 do
			hangar.time += 1
			step()
		end
		for _, cover in arena.covers do
			assert(collapse.preparedMeshes(cover))
		end
	end)
	test("a late upload cannot release the entire field at once", function()
		local hangar = { time = 0, ids = { 12, 53, 11, 54, 42, 84, 52, 8, 9, 7, 10, 49, 50, 51 } }
		local arena, collapse, step, finish =
			opening("Village", table.create(#hangar.ids, houses[1]), true, nil, hangar)
		hangar.time = 28
		finish()
		local function count()
			local total = 0
			for _, cover in arena.covers do
				if collapse.preparedMeshes(cover) then
					total += 1
				end
			end
			return total
		end
		for _ = 1, #hangar.ids do
			step()
		end
		assert(count() == 5, "only the spawn group and first field house should be ready")
		hangar.time += 0.35
		step()
		assert(count() == 6)
		hangar.playing = true
		for _ = 1, #hangar.ids do
			step()
		end
		assert(count() == #hangar.ids)
	end)
	test("a slow shared upload consumes the outer houses' delay", function()
		local hangar = { time = 0, ids = { 12, 53 } }
		local arena, collapse, step, finish =
			opening("Village", table.create(2, houses[1]), true, nil, hangar)
		hangar.time = 10
		finish()
		assert(collapse.preparedMeshes(arena.covers[1]))
		step()
		assert(collapse.preparedMeshes(arena.covers[2]))
	end)
	test("a hit before or after the upload bypasses the hidden house queue", function()
		local arena, collapse, step, finish = opening("Village", houses, true)
		local function hit(i)
			collapse.strike("Village", arena.covers[i], V.zero, 0.1, nil, function() end)
		end
		hit(3)
		finish()
		hit(2)
		for _, i in { 2, 3 } do
			local model = arena.covers[i].model
			assert(#model.Bodies:GetChildren() == 3)
			for _, part in model.Bodies:GetChildren() do
				assert(part.Transparency == 0 and part.CastShadow)
			end
		end
		for _ = 1, #houses do
			step()
		end
		assert(#arena.covers[3].model:GetChildren() == 1, "duplicated a hit house")
	end)
	test(
		"replacement arenas share a pending download and stale indexes keep the local path",
		function()
			local arena, collapse, _, finish = opening("Village", houses, true)
			arena.build("Village")
			local waiting, requests = finish()
			assert(waiting == 1 and requests == 1)
			assert(#collapse.preparedMeshes(arena.covers[1]):GetChildren() == 3)
			local localArena, localCollapse, tick, done = opening("Village", houses, false)
			tick()
			local _, downloads = done()
			local bodies = localCollapse.preparedMeshes(localArena.covers[1])
			assert(downloads == 0 and #bodies:GetChildren() == 3)
		end
	)
	test("a removed house releases an early hit and its waiting collapse", function()
		local arena, collapse, step, finish = opening("Village", houses, true)
		local house = arena.covers[2]
		collapse.strike("Village", house, V.zero, 0.1, nil, function() end)
		local waiting = coroutine.create(function()
			assert(not collapse.collapse({ mapId = "Village", cover = house, model = house.model }))
		end)
		assert(coroutine.resume(waiting))
		assert(coroutine.status(waiting) == "suspended")
		arena.build("Village")
		step()
		assert(coroutine.status(waiting) == "dead", "old collapse still waiting on the download")
		local _, requests = finish()
		assert(requests == 1 and collapse.preparedMeshes(arena.covers[1]))
		assert(not collapse.preparedMeshes(arena.covers[2]))
	end)
	test("a parked house keeps its intact art up until its clients drew its bodies", function()
		local arena, collapse, _, finish = opening("Neighborhood", { houses[1] }, true)
		finish()
		local cover = arena.covers[1]
		local folder = collapse.preparedMeshes(cover)
		local intact = roblox.Instance.new("MeshPart")
		intact.Transparency = 0
		intact.Parent = cover.model
		collapse.strike("Neighborhood", cover, V.one * 500, 0, nil, function() end)
		assert(folder.Parent == cover.model, "the hit left its bodies out of the world")
		for _, part in folder:GetChildren() do
			assert(part.Transparency == 0 and part.CastShadow)
		end
		local backing = assert(arena.folder:FindFirstChild("HouseSkinHandoff"))
		assert(intact.Parent == backing and backing:GetAttribute("DrawCount") == 1)
		assert(backing:GetAttribute("SkinCount") == 0)
		-- The list of what to wait for follows once the hit has broken its pieces out.
		assert(backing:GetAttribute("RawAssets") == nil)
	end)
	test("a new arena takes its untouched houses' bodies with it", function()
		local arena, collapse, _, finish = opening("Village", houses, true)
		finish()
		local folder = collapse.preparedMeshes(arena.covers[1])
		arena.build("Village")
		assert(not pcall(function()
			return folder:GetChildren()
		end), "the old round's bodies stayed in ReplicatedStorage")
	end)
	test("a reserved Solo arena keeps its bodies where the client waits for them", function()
		local arena, collapse, step, finish = opening("Neighborhood", houses, true)
		collapse.keepBodiesInWorld()
		finish()
		for _ = 1, #houses do
			step()
		end
		for _, cover in arena.covers do
			local folder = assert(cover.model:FindFirstChild("Bodies"))
			assert(#folder:GetChildren() == 3 and folder:GetChildren()[1].Transparency == 1)
		end
		collapse.strike("Neighborhood", arena.covers[1], V.one * 500, 0, nil, function() end)
		assert(not arena.folder:FindFirstChild("HouseSkinHandoff"), "backed ready bodies")
	end)
	local function skin(bones, ids)
		local mesh = roblox.Instance.new("MeshPart")
		mesh.Transparency = 0
		mesh.CastShadow = true
		mesh:AddTag(config.OpeningMeshTag)
		local skeleton = roblox.Instance.new("Bone")
		skeleton.Parent = mesh
		for _, id in ids do
			local joint = roblox.Instance.new("Bone")
			joint.CFrame = if id == 0 then roblox.CFrame.identity else roblox.CFrame.new(1, 7, -2)
			joint.Parent = skeleton
			bones[id] = bones[id] or {}
			table.insert(bones[id], joint)
		end
		return mesh
	end
	test("a hit backs the stock footing rig and opens only the struck section", function()
		local bones = {}
		local rig = skin(bones, { 0, 1 })
		local panel, floor = bones[1][1], bones[0][1]
		local house = { ruin = { 1 }, bodies = { { chunks = { 2, 3 }, glass = true } } }
		local requested = false
		local arena, collapse, _, finish = opening("Village", { house }, true, nil, nil, {
			prepare = function(map, sourceHash)
				assert(map == "Village" and sourceHash == "current")
				requested = true
			end,
			clone = function(map, id)
				assert(requested and map == "Village" and id == 1)
				return {
					parts = { rig },
					sources = { true, true, true },
					bones = bones,
				}
			end,
		})
		finish()
		local cover = arena.covers[1]
		local folder = assert(collapse.preparedMeshes(cover))
		assert(folder.Parent.Name == "HouseBodies")
		assert(#folder:GetChildren() == 1 and rig.Parent == folder and rig.Transparency == 1)
		local intact = roblox.Instance.new("MeshPart")
		intact.Parent = cover.model
		collapse.strike("Village", cover, V.zero, 0.1, nil, function() end)
		assert(rig.Transparency == 0 and rig.CastShadow and folder.Parent == cover.model)
		local backing = assert(arena.folder:FindFirstChild("HouseSkinHandoff"))
		assert(intact.Parent == backing and backing:GetAttribute("DrawCount") == 1)
		assert(backing:GetAttribute("RawAssets") == nil and backing:GetAttribute("SkinCount") == 1)
		assert(backing.Skins:GetChildren()[1].Value == rig)
		-- Both sources move with this body. Use the taller (8 studs) for clearance.
		assert((panel.CFrame.Position - V.new(1, -4 - 0.3 * M, -2)).Magnitude < 1e-4)
		assert(floor.CFrame == roblox.CFrame.identity)
		local gone = panel.CFrame
		collapse.strike("Village", cover, V.zero, 0.1, nil, function() end)
		assert(panel.CFrame == gone and #folder:GetChildren() == 1)
		assert(arena.folder:FindFirstChild("HouseSkinHandoff") == backing)
	end)
	test(
		"paced skins stay off-world until their turn or a hit, and reset discards the rest",
		function()
			local hangar = { time = 0, ids = { 63, 66, 86, 90, 92, 99 }, paced = true }
			local function yes()
				return true
			end
			local arena, collapse, step, finish =
				opening("Neighborhood", table.create(#hangar.ids, houses[1]), true, nil, hangar, {
					hasPacked = yes,
					packedReady = yes,
					pending = function()
						return false
					end,
					prepare = function() end,
					clone = function()
						local bones = {}
						local base = skin(bones, { 0 })
						base:SetAttribute("PackedHouseSkin", true)
						return {
							parts = { base },
							sources = { true },
							bones = bones,
							motion = {},
							hybrid = true,
						}
					end,
				})
			finish()
			for _ = 1, #hangar.ids + 2 do
				if arena.folder:GetAttribute("PackedMeshes") == 6 then
					break
				end
				step()
			end
			local held = {}
			for _, cover in arena.covers do
				if not cover.model:FindFirstChild("Bodies") then
					local folder = assert(collapse.preparedMeshes(cover))
					assert(not folder.Parent and #folder:GetChildren() == 3)
					table.insert(held, { cover = cover, folder = folder })
				end
			end
			assert(
				#held == 2 and arena.folder:GetAttribute("PackedMeshes") == 6,
				`held={#held} packed={tostring(arena.folder:GetAttribute("PackedMeshes"))}`
			)
			local struck = held[1]
			collapse.strike("Neighborhood", struck.cover, V.one * 500, 0, nil, function() end)
			assert(
				struck.folder.Parent == struck.cover.model
					and not collapse.releasePrepared(struck.cover)
			)
			arena.build("Neighborhood")
			local retained = pcall(function()
				return held[2].folder:GetChildren()
			end)
			assert(not retained, "the reset did not destroy an off-world folder")
		end
	)
	test("the last section hides its skin but never a shared floor", function()
		local house = {
			ruin = { 1 },
			plinth = { w = 4, h = 1, d = 4, turn = 0 },
			bodies = {
				{ chunks = { 2, 3 }, brick = true },
				{ chunks = { 4, 5 }, stub = true, box = { 0, 1, 0, 1, 1, 1 } },
				{ chunks = { 6, 7 }, stub = true, box = { 2, 1, 0, 1, 1, 1 } },
			},
		}
		local bones = {}
		local base = skin(bones, { 0, 1, 2, 3 })
		local chimney = skin(bones, { 1 })
		local sills = skin(bones, { 2, 3 })
		local arena, collapse, _, finish = opening("Village", { house }, true, nil, nil, {
			prepare = function() end,
			clone = function()
				return {
					parts = { base, chimney, sills },
					sources = table.create(7, true),
					bones = bones,
				}
			end,
		})
		finish()
		local cover = arena.covers[1]
		cover.alive = false
		local ruins = arena.coverFolder
		assert(collapse.collapse({
			mapId = "Village",
			cover = cover,
			model = cover.model,
			from = V.one * 100,
			debris = arena.debrisFolder,
			ruins = ruins,
		}))
		assert(not chimney:HasTag(config.OpeningMeshTag), "late join warmed a broken chimney")
		assert(chimney.Parent == ruins and chimney.Transparency == 1 and not chimney.CastShadow)
		assert(
			sills.Transparency == 0
				and sills.CastShadow
				and base.Transparency == 0
				and base.CastShadow
		)
		for _, bone in bones[1] do
			assert(math.abs(bone.CFrame.Position.Y + 4 + 0.3 * M) < 1e-4)
		end
		-- Lune does not derive a Part's Position from its CFrame.
		local function nextStub()
			local stub = assert(ruins:FindFirstChild("Stub"), "missing surviving sill")
			stub.Position = stub.CFrame.Position
			return stub
		end
		local first = nextStub()
		assert(collapse.breakSill(first, V.zero) == cover)
		assert(not collapse.breakSill(first, V.zero))
		assert(sills.Transparency == 0 and sills.CastShadow)
		local last = nextStub()
		assert(collapse.breakSill(last, V.zero) == cover)
		assert(not sills:HasTag(config.OpeningMeshTag), "late join warmed a cleared sill")
		assert(sills.Parent == ruins and sills.Transparency == 1 and not sills.CastShadow)
		assert(base.Parent == ruins and base.Transparency == 0 and base.CastShadow)
		assert(bones[0][1].CFrame == roblox.CFrame.identity)
	end)
	test("replaying forgets an unbroken packed sill when its arena is destroyed", function()
		local house = {
			ruin = { 1 },
			plinth = { w = 4, h = 1, d = 4, turn = 0 },
			bodies = { { chunks = { 2 }, stub = true, box = { 0, 1, 0, 1, 1, 1 } } },
		}
		local arena, collapse, _, finish = opening("Village", { house }, true, nil, nil, {
			prepare = function() end,
			clone = function()
				local part = roblox.Instance.new("MeshPart")
				local bone = roblox.Instance.new("Bone")
				bone.CFrame = roblox.CFrame.identity
				bone.Parent = part
				return { parts = { part }, sources = { true, true }, bones = { [1] = { bone } } }
			end,
		})
		finish()
		local cover = arena.covers[1]
		cover.alive = false
		assert(collapse.collapse({
			mapId = "Village",
			cover = cover,
			model = cover.model,
			from = V.one * 100,
			debris = arena.debrisFolder,
			ruins = arena.coverFolder,
		}))
		local block = assert(arena.coverFolder:FindFirstChild("Stub"))
		arena.build("Village")
		assert(collapse.breakSill(block, V.zero) == nil, "destroyed sill still has a house")
	end)
	test("a missing chunk never replaces a whole house with a partial set of bodies", function()
		local arena, collapse, _, finish = opening("Village", houses, true, 3)
		local house = arena.covers[1]
		local intact = roblox.Instance.new("MeshPart")
		intact.Transparency = 0
		intact.Parent = house.model
		finish()
		collapse.strike("Village", house, V.zero, 0.1, nil, function() end)
		assert(not house.model:FindFirstChild("Bodies") and intact.Parent == house.model)
	end)
end
