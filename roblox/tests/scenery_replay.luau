--!strict
-- Rebuild each arena from scratch, as Match does on Play Again.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test: (string, () -> ()) -> (), root: string)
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
