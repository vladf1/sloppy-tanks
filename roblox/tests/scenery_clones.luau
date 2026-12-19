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

local function placementBytes(count)
	local bytes = buffer.create(8 + count * 43)
	buffer.writeu32(bytes, 0, count)
	buffer.writeu32(bytes, 4, 1)
	for i = 1, count do
		local at = 8 + (i - 1) * 43
		local values = if count == 1
			then { 0, 0, 0, 0, 0, 0, 1, 2, 2, 2 }
			else { i, 2, -i, 0, 1, 0, 0, 2, 3, 4 }
		for j, value in values do
			buffer.writef32(bytes, at + 4 * (j - 1), value)
		end
		buffer.writestring(bytes, at + 40, string.char(i, 51, 204))
	end
	return buffer.tostring(bytes)
end

return function(test: (string, () -> ()) -> (), root: string, shared)
	test("late scenery metadata positions trees once and releases the right round", function()
		local store = node("ReplicatedStorage", {})
		local world = r.Instance.new("Workspace")
		local densityChanged
		local mesh = shared("MeshData")
		local frames = 0
		local modules = {
			Config = { M = 3 },
			PerfTier = {
				onChange = function(callback)
					densityChanged = callback
				end,
				shouldKeepScenery = function(x, z, index, small, density)
					assert(
						x == index - 1 and z == -x and small,
						"lost global placement index or metres"
					)
					return x == 1 or density == 1
				end,
				current = function()
					return { sceneryShadows = false, sceneryTuftDensity = 0.15 }
				end,
			},
			MeshData = {
				decodePlacements = mesh.decodePlacements,
				placementXZ = mesh.placementXZ,
				placementColor = mesh.placementColor,
				placementFrame = function(block, index)
					frames += 1
					return mesh.placementFrame(block, index)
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
		local treeBytes = placementBytes(1)
		local pages = { PageCount = 1, ByteLength = #treeBytes, ChunkCount = 1, P1 = treeBytes }
		local holder = node("V001", pages)
		holder.Parent = source
		source.children.V001 = holder
		store.children.SceneryClones = source
		store.ChildAdded.fire(source)
		local trees = world.ClientScenery.Trees
		local data = {}
		local template = node("C1", data)
		template.CastShadow = true
		template.Size = r.Vector3.new(3, 2, 1)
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

		-- An upgrade must draw only the additional placements, even if the
		-- initial tier skipped most of a variant. A downgrade keeps the first.
		local raw = placementBytes(3)
		local tufts = node(
			"V002",
			{ PageCount = 1, ByteLength = #raw, ChunkCount = 1, P1 = raw, Small = true }
		)
		tufts.children.C1 = template
		tufts.Parent = source
		attributes.VariantCount = 2
		source.ChildAdded.fire(tufts)
		local grass = world.ClientScenery.Tufts
		local first = grass:GetChildren()[1]
		assert(first and #grass:GetChildren() == 1 and frames == 2, "decoded discarded tufts")
		assert(not tree.CastShadow and not first.CastShadow, "low shadows")
		densityChanged({ sceneryShadows = true, sceneryTuftDensity = 1 })
		assert(#grass:GetChildren() == 3 and frames == 4, "redrew existing tufts")
		assert(tree.CastShadow and tree.Parent == trees, "tree did not survive upgrade")
		for _, part in grass:GetChildren() do
			local index = math.round(part.Color.R * 255)
			local frame = r.CFrame.new(index * 3, 6, -index * 3, 0, 1, 0, 0)
			local scale = r.Vector3.new(2, 3, 4)
			assert(part.CFrame == frame * r.CFrame.new(data.Center * scale), "wrong rotated offset")
			assert(
				part.Size == template.Size * scale and not part.CastShadow,
				"wrong scale or shadow"
			)
			assert(part.Color == r.Color3.fromRGB(index, 51, 204), "wrong tuft color")
		end
		densityChanged({ sceneryShadows = false, sceneryTuftDensity = 0.15 })
		assert(
			#grass:GetChildren() == 1 and first.Parent == grass and frames == 4,
			"downgrade changed retained tuft"
		)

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
