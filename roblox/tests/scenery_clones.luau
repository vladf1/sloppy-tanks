--!strict
-- Deliver templates and attributes separately, as on a slow join.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

local function signal()
	local listeners = {}
	return {
		Connect = function(_, fn)
			listeners[fn] = true
			return {
				Disconnect = function()
					listeners[fn] = nil
				end,
			}
		end,
		fire = function(child)
			for fn in listeners do
				fn(child)
			end
		end,
	}
end

local function node(name: string, attributes)
	return {
		Name = name,
		children = {},
		ChildAdded = signal(),
		ChildRemoved = signal(),
		AttributeChanged = signal(),
		GetAttribute = function(_, key)
			return attributes[key]
		end,
		GetChildren = function(self)
			return self.children
		end,
		FindFirstChild = function(self, key)
			return self.children[key]
		end,
	}
end

return function(test: (string, () -> ()) -> (), root: string)
	test("late scenery metadata positions trees once and releases the right round", function()
		local store = node("ReplicatedStorage", {})
		local world = r.Instance.new("Workspace")
		local modules = {
			Config = { M = 3 },
			PerfTier = {
				onChange = function() end,
				current = function()
					return { sceneryShadows = true, sceneryTuftDensity = 1 }
				end,
			},
			MeshData = {
				decodePlacements = function()
					return { { colors = {}, cframe = r.CFrame.identity, scale = 2 } }
				end,
			},
		}
		function store:WaitForChild(name)
			return if name == "Shared" then self else modules[name]
		end
		local clones = luau.load(fs.readFile(root .. "/src/client/SceneryClones.luau"), {
			environment = {
				game = {
					GetService = function()
						return store
					end,
				},
				require = function(module)
					return module
				end,
				Instance = r.Instance,
				Vector3 = r.Vector3,
				CFrame = r.CFrame,
				workspace = world,
				os = {
					clock = function()
						return 0
					end,
				},
				task = {
					spawn = function(fn)
						fn()
					end,
				},
			},
		})()
		clones.init()
		assert(clones.ready(0))
		local attributes = { VariantCount = 1 }
		local source = node("SceneryClones", attributes)
		local pages = { PageCount = 1, ByteLength = 8, ChunkCount = 1, P1 = "12345678" }
		local holder = node("V001", pages)
		holder.Parent = source
		source.children.V001 = holder
		store.children.SceneryClones = source
		store.ChildAdded.fire(source)
		local trees = world.ClientScenery.Trees
		local data = {}
		local template = node("C1", data)
		template.CastShadow = true
		function template:IsA(class)
			return class == "MeshPart"
		end
		function template:Clone()
			return r.Instance.new("MeshPart")
		end
		function template:GetAttributeChangedSignal(name)
			assert(name == "Center")
			return self.AttributeChanged
		end
		holder.children.C1 = template
		holder.ChildAdded.fire(template)
		pages.Small = false
		holder.AttributeChanged.fire("Small")
		assert(#trees:GetChildren() == 0, "a missing center must not place a tree at the origin")
		data.Center = r.Vector3.new(1, 2, 3)
		template.AttributeChanged.fire("Center")
		local tree = trees:GetChildren()[1]
		assert(tree and tree.CFrame.Position == data.Center * 2)
		assert(not clones.ready(nil) and not clones.ready(1))
		attributes.Version = 1
		assert(clones.ready(1) and not clones.ready(2), "late version did not release the field")
		assert(trees:GetChildren()[1] == tree and #trees:GetChildren() == 1)

		local replacement = node("SceneryClones", { VariantCount = 1, Version = 2 })
		pages.Small = nil
		holder.Parent = replacement
		replacement.children.V001 = holder
		store.children.SceneryClones = replacement
		assert(not clones.ready(2), "a matching count cannot reuse the old map's trees")
		store.ChildAdded.fire(replacement)
		assert(not clones.ready(2), "wait for the density category before placing trees")
		pages.Small = false
		holder.AttributeChanged.fire("Small")
		assert(clones.ready(2))
		store.children.SceneryClones = nil
		assert(not clones.ready(0), "old trees are still visible")
		store.ChildRemoved.fire(replacement)
		assert(clones.ready(0) and not world:FindFirstChild("ClientScenery"))
	end)
end
