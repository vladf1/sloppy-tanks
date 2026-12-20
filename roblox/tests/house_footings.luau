--!nocheck
-- Model the Studio import: flat MeshParts and a separate Part holding all skeletons.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")
local V, CF = r.Vector3, r.CFrame

return function(test, shared, root)
	local scale = shared("Config").M
	local function child(kind, parent, name)
		local item = r.Instance.new(kind)
		item.Name, item.Parent = name, parent
		return item
	end
	local function fixture(moving, unopened, hybrid)
		local index = {
			hash = "rig",
			sourceHash = "bodies",
			chunks = {
				{ box = { 1, 2, 3, 4, 5, 6 }, material = "WoodPlanks" },
				{ box = { 2, 3, 4, 5, 6, 7 } },
			},
			models = {
				[7] = {
					{ chunk = 1, bodies = { 6 }, sources = { 11 } },
					{ chunk = 2, bodies = { 6, 0 }, sources = { 12, 124 } },
				},
			},
		}
		local bodies = {
			hash = "bodies",
			chunks = {
				[11] = { box = { 1, 2, 3, 4, 5, 6 }, material = "WoodPlanks" },
				[12] = { box = { 3, 4, 5, 1, 1, 1 } },
				[124] = { box = { 1, 1, 1, 2, 1, 1 } },
			},
		}
		local model = r.Instance.new("Model")
		local rig = child("Part", model, "Skeleton")
		for i, batch in index.models[7] do
			local part = child("MeshPart", model, "c" .. i)
			part.MeshContent = r.Content.fromUri("rbxassetid://" .. i)
			part.Size = V.new(i + 3, i + 4, i + 5)
			part.CFrame = CF.new(i, i + 1, i + 2)
			child("Script", part, "Unwanted")
			local base = child("Bone", rig, "r" .. i)
			base.WorldCFrame = CF.identity
			for j, id in batch.bodies do
				local b = child("Bone", base, "b" .. i .. "_" .. (if moving then j else id))
				local box = bodies.chunks[batch.sources[j]].box
				b.CFrame = if id == 0 then CF.identity else CF.new(box[1], box[2], box[3])
			end
		end
		local storage = r.Instance.new("ServerStorage")
		local folder = child("Folder", storage, "MeshIndexes")
		local house =
			{ ruin = { 124 }, bodies = { [6] = { chunks = { 11, 12 }, brick = not moving } } }
		local name = if hybrid
			then "HouseHybrid_Village_01"
			elseif moving then "HouseSkins_Village_01"
			else "Footings_Village"
		if hybrid then
			house.bodies[6].roof = true
			house.bodies[6].sheet = true
		end
		local values = {
			[child("ModuleScript", folder, "Ruins_Village")] = { [7] = house },
			[child("ModuleScript", folder, name)] = index,
			[child("ModuleScript", folder, "Bodies_Village")] = bodies,
		}
		local state = { house = house, loads = 0, model = model, index = index, bodies = bodies }
		local modules = {
			Config = shared("Config"),
			NativeMaterials = shared("NativeMaterials"),
			ModelAssets = { [name] = { hash = "rig", id = 42 } },
			MeshData = {
				image = function(id)
					assert(id == 8)
					return r.Content.fromUri("rbxassetid://456")
				end,
			},
		}
		local services = {
			RunService = {
				IsStudio = function()
					return true
				end,
			},
			ServerStorage = storage,
			ReplicatedStorage = { Shared = modules, WaitForChild = rawget },
			InsertService = {
				LoadAsset = function(_, id)
					assert(id == 42, "wrong upload")
					state.loads += 1
					if state.hold then
						coroutine.yield()
					end
					if state.fail then
						error("unavailable")
					end
					return model
				end,
			},
		}
		state.api = luau.load(fs.readFile(root .. "/src/server/HouseFootings.luau"), {
			environment = {
				workspace = {
					GetAttribute = function(_, key)
						return not unopened
							and (
								key == "TestPackedHouses" or (key == "TestHybridHouses" and hybrid)
							)
					end,
				},
				game = {
					PlaceId = 0,
					GetService = function(_, key)
						return services[key]
					end,
				},
				require = function(module)
					return values[module] or module
				end,
				Vector3 = V,
				CFrame = CF,
				Color3 = r.Color3,
				Enum = r.Enum,
				task = {
					spawn = function(thread)
						assert(
							coroutine.resume(
								if type(thread) == "function"
									then coroutine.create(thread)
									else thread
							)
						)
					end,
				},
				warn = function() end,
			},
		})()
		return state
	end

	test("house skins load once, scale joints, and clone independent anchored parts", function()
		local s = fixture()
		local api = s.api
		s.hold = true
		local function prepare()
			api.prepare("Village", "bodies")
		end
		local first, second = coroutine.create(prepare), coroutine.create(prepare)
		assert(coroutine.resume(first))
		assert(coroutine.resume(second))
		local frame = CF.new(30, 0, 10) * CF.Angles(0, math.pi / 2, 0)
		assert(s.loads == 1 and not api.clone("Village", 7, frame), "published an incomplete rig")
		assert(coroutine.resume(first))
		assert(coroutine.status(second) == "dead", "preparation waiter stranded")
		prepare()
		local a = assert(api.clone("Village", 7, frame), "missing valid rig")
		local b = assert(api.clone("Village", 7, frame), "second clone failed")
		assert(
			s.loads == 1 and not api.clone("Village", 8, frame) and not api.clone("Other", 7, frame),
			"wrong cache"
		)
		assert(#a.parts == 2 and #a.bones[6] == 2 and #a.bones[0] == 1, "body mapping")
		assert(
			a.sources[11] and a.sources[12] and a.sources[124] and not a.sources[13],
			"source mapping"
		)
		local p = a.parts[1]
		assert(
			p.Size == V.new(4, 5, 6) * scale
				and (p.CFrame.Position - frame * (V.new(1, 2, 3) * scale)).Magnitude < 1e-4,
			"mesh transform"
		)
		assert(p:HasTag("OpeningMesh"), "missing renderer warmup tag")
		local rootBone = p.r1
		assert(
			rootBone.CFrame.Position == -V.new(1, 2, 3) * scale
				and rootBone.b1_6.CFrame.Position == V.new(1, 2, 3) * scale,
			"joint frames"
		)
		assert(
			p.Material == r.Enum.Material.WoodPlanks
				and a.parts[2].Material == r.Enum.Material.SmoothPlastic,
			"native material"
		)
		assert(
			p.Parent == nil
				and p.Anchored
				and not p.CanTouch
				and not p.CanQuery
				and not p.CanCollide,
			"rig physics"
		)
		assert(
			p.CastShadow and p.CollisionGroup == "Cover" and p.Color == r.Color3.new(1, 1, 1),
			"rig appearance"
		)
		assert(
			#p:GetDescendants() == 2 and not p:FindFirstChild("Unwanted"),
			"imported non-bone child"
		)
		a.bones[6][1].CFrame = CF.identity
		assert(b.parts[1] ~= p and b.bones[6][1].CFrame ~= CF.identity, "shared joint state")
	end)
	test(
		"full skins bind each physical source to its own moving joint and reuse textures",
		function()
			local s = fixture(true)
			s.index.chunks[1].image = 8
			s.bodies.chunks[11].image = 8
			assert(s.api.hasPacked("Village") and not s.api.hasPacked("Harbor"))
			s.api.prepare("Village", "bodies")
			assert(not s.api.pending("Village") and s.loads == 1)
			local a = assert(s.api.clone("Village", 7, CF.identity))
			assert(#a.bones[6] == 2 and a.motion[6][11] == a.parts[1].r1.b1_1)
			assert(a.motion[6][12] == a.parts[2].r2.b2_1 and not a.motion[0])
			assert(a.parts[1].TextureContent.Uri == "rbxassetid://456")
			for _, p in a.parts do
				assert(p:GetAttribute("PackedHouseSkin") and p:HasTag("OpeningMesh"))
			end
			local clone = assert(s.api.clone("Village", 7, CF.identity))
			assert(clone.motion[6][11] ~= a.motion[6][11])
		end
	)

	test("hybrid house skins leave the falling wall on its original mesh", function()
		local s = fixture(true, nil, true)
		s.house.bodies[7] = { chunks = { 13 } }
		assert(s.api.hasPacked("Village"))
		s.api.prepare("Village", "bodies")
		local rig = assert(s.api.clone("Village", 7, CF.identity))
		assert(rig.hybrid and rig.motion[6][11] and not rig.motion[7] and not rig.sources[13])

		local gable = fixture(true, nil, true)
		gable.house.bodies[6].sheet = false
		gable.api.prepare("Village", "bodies")
		assert(not gable.api.clone("Village", 7, CF.identity), "a fading gable cannot be packed")
	end)

	test("full skins stay disabled outside the local benchmark", function()
		local s = fixture(true, true)
		s.api.prepare("Village", "bodies")
		assert(not s.api.hasPacked("Village") and s.loads == 0)
	end)

	test("a moving rig must contain every body and permanent floor piece", function()
		local s = fixture(true)
		s.house.bodies[7] = { chunks = { 13 } }
		s.api.prepare("Village", "bodies")
		assert(not s.api.clone("Village", 7, CF.identity))

		local missingFloor = fixture(true)
		table.insert(missingFloor.house.ruin, 13)
		missingFloor.api.prepare("Village", "bodies")
		assert(not missingFloor.api.clone("Village", 7, CF.identity))
	end)

	test("stale or malformed house rigs never suppress original parts", function()
		for _, errorKind in
			{
				"source",
				"hash",
				"bounds",
				"pivot",
				"missing",
				"duplicate",
				"house",
				"partial",
				"floor",
				"falling",
				"nested",
				"script",
				"load",
			}
		do
			local s = fixture()
			local base = s.model.Skeleton.r2
			if errorKind == "source" then
				s.index.sourceHash = "stale"
			elseif errorKind == "hash" then
				s.index.hash = "stale"
			elseif errorKind == "bounds" then
				s.model.c2.Size = V.one
			elseif errorKind == "pivot" then
				base.b2_6.CFrame = CF.identity
			elseif errorKind == "house" then
				s.index.models[8], s.index.models[7] = s.index.models[7], nil
			elseif errorKind == "partial" then
				table.insert(s.house.bodies[6].chunks, 13)
			elseif errorKind == "floor" then
				s.house.ruin = { 125 }
			elseif errorKind == "falling" then
				s.house.bodies[6].brick = nil
			elseif errorKind == "missing" then
				base.b2_0:Destroy()
			elseif errorKind == "duplicate" then
				base.b2_0.Name = "b2_6"
			elseif errorKind == "nested" then
				base.b2_0.Parent = base.b2_6
			elseif errorKind == "script" then
				child("Script", base.b2_0, "Unsafe")
			else
				s.fail = true
			end
			s.api.prepare("Village", "bodies")
			s.api.prepare("Village", "bodies")
			assert(
				not s.api.clone("Village", 7, CF.identity)
					and not s.api.clone("Village", 8, CF.identity),
				errorKind
			)
			assert(
				s.loads == (if errorKind == "hash" or errorKind == "source" then 0 else 1),
				errorKind
			)
		end
	end)
end
