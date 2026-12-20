--!strict
-- Rebuild each arena from scratch, as Match does on Play Again.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test: (string, () -> ()) -> (), root: string)
	test(
		"Village timber shares six grains per shape without changing member frames or trim",
		function()
			local path = root .. "/src/meshes/Cover_Village.luau"
			if not fs.isFile(path) then
				return -- The mesh exporter also supplies the other mesh tests' fixtures.
			end
			local cover = luau.load(fs.readFile(path))()
			local mesh = {
				ready = function()
					return true
				end,
				meshesFolder = function()
					return {
						FindFirstChild = function(_, name)
							return if name == "Cover_Village" or name == "Cover_Harbor"
								then cover
								else nil
						end,
					}
				end,
				restFrames = function(model)
					local frames = {}
					for i, piece in model do
						local frame = r.CFrame.new(table.unpack(piece.cframe))
						frames[i] = if piece.parent then frames[piece.parent] * frame else frame
					end
					return frames
				end,
				part = function(_, id)
					local part = r.Instance.new("MeshPart")
					part:SetAttribute("Chunk", id)
					local b = cover.chunks[id].box
					part.Size = r.Vector3.new(b[4], b[5], b[6])
					return part, r.Vector3.new(b[1], b[2], b[3])
				end,
			}
			local modules = { MeshData = mesh, Config = { M = 1 }, ImageAssets = {} }
			local visuals = luau.load(fs.readFile(root .. "/src/server/MapVisuals.luau"), {
				environment = {
					game = {
						GetService = function()
							return {
								WaitForChild = function()
									return modules
								end,
							}
						end,
					},
					require = function(m)
						return m
					end,
					CFrame = r.CFrame,
					Enum = r.Enum,
					Vector2 = r.Vector2,
					Vector3 = r.Vector3,
				},
			})()
			local function draw(map, share)
				local used, patterns = {}, {}
				local unique = 0
				for id, model in cover.models do
					if not model[2] or not model[2].name:match("^[mw]%d+$") then
						continue
					end
					local wall = r.Instance.new("Model")
					assert(visuals.dressCover(map, id, wall))
					local frames = mesh.restFrames(model)
					local parts, index, pattern = wall:GetChildren(), 0, {}
					for i, piece in model do
						for _, original in piece.chunks do
							index += 1
							local part = parts[index]
							local actual = part:GetAttribute("Chunk")
							local entry = cover.chunks[original]
							local b = entry.box
							assert(part.Name == piece.name and part.CollisionGroup == "Cover")
							local expected = frames[i] * r.CFrame.new(b[1], b[2], b[3])
							assert((part.CFrame.Position - expected.Position).Magnitude < 1e-4)
							assert(part.CFrame.Rotation == expected.Rotation)
							assert((part.Size - r.Vector3.new(b[4], b[5], b[6])).Magnitude < 1e-4)
							if not share or entry.material ~= "WoodPlanks" then
								assert(
									actual == original,
									"changed an unverified mesh or post trim"
								)
							else
								assert(cover.chunks[actual].material == entry.material)
								assert(not table.find(pattern, actual), "duplicate grain on a wall")
								table.insert(pattern, actual)
							end
							if not used[actual] then
								used[actual] = true
								unique += 1
							end
						end
					end
					assert(#parts == index)
					if #pattern > 1 then
						local key = table.concat(pattern, ",")
						assert(not patterns[key], "two whole walls reused the same pattern")
						patterns[key] = true
					end
					wall:Destroy()
				end
				return unique
			end
			assert(draw("Village", true) == 7 * 6 + 2, "expected 42 grains and two post trims")
			assert(draw("Harbor", false) == 210)
			cover.hash = "changed"
			assert(draw("Village", false) == 210)
		end
	)
	test("only consecutive rounds on the same map keep their shared scenery", function()
		local storage = r.Instance.new("ReplicatedStorage")
		r.implementMethod("ReplicatedStorage", "WaitForChild", function(self, name)
			return self:FindFirstChild(name)
		end)
		local function child(name, parent)
			local folder = r.Instance.new("Folder")
			folder.Name = name
			folder.Parent = parent
			return folder
		end
		local variant = { chunks = { 1 }, placements = 2 }
		local trees = { models = {}, chunks = {}, instances = { variant } }
		local shared = child("Shared", storage)
		local modules = {
			Scenery_Village = trees,
			Scenery_Neighborhood = trees,
			Scenery_Harbor = { models = {} },
			Config = { M = 3 },
			ImageAssets = {},
			MeshData = {
				meshesFolder = function()
					return shared
				end,
				ready = function()
					return true
				end,
				part = function()
					return r.Instance.new("MeshPart"), r.Vector3.zero
				end,
				chunkBytes = function()
					return buffer.create(8)
				end,
			},
		}
		for name in modules do
			child(name, shared)
		end
		local visuals = luau.load(fs.readFile(root .. "/src/server/MapVisuals.luau"), {
			environment = {
				game = {
					GetService = function()
						return storage
					end,
				},
				require = function(module)
					return modules[module.Name]
				end,
				Instance = r.Instance,
				CFrame = r.CFrame,
				Vector2 = r.Vector2,
				Enum = r.Enum,
			},
		})()
		local function build(map)
			local arena = r.Instance.new("Folder")
			assert(visuals.placeScenery(map, arena, child("Ground", arena)), "missing scenery")
			local version = arena:GetAttribute("SceneryVersion")
			arena:Destroy()
			local source = storage:FindFirstChild("SceneryClones")
			if source then
				assert(
					source:GetAttribute("MapId") == map
						and source:GetAttribute("Version") == version,
					"arena refers to the wrong source"
				)
			else
				assert(version == 0, "arena waits for absent templates")
			end
			return source, version
		end
		local village, first = build("Village")
		assert(village and build("Village") == village, "replay recreated the trees")
		local suburb, second = build("Neighborhood")
		assert(suburb and suburb ~= village and second > first, "new map kept the village")
		suburb:Destroy()
		local renewed, third = build("Neighborhood")
		assert(renewed and third > second, "missing source was not restored")
		assert(not build("Harbor"), "treeless map kept old trees")
		local back, fourth = build("Village")
		assert(back and fourth > third, "map change reused an old version")
	end)
end
