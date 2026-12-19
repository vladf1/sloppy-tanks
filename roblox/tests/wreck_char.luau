--!nocheck
-- Exercise warm-up and aging with the real WreckChar and a counted mesh service.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test, shared, root)
	local function fixture(faces, initial)
		local counts = {
			visited = 0,
			normals = 0,
			stages = 0,
			releases = 0,
			destroyed = 0,
			waits = 0,
			frames = 0,
		}
		local now = 0
		local mesh = {
			GetSize = function()
				return r.Vector3.one * 2
			end,
			GetCenter = function()
				return r.Vector3.one * 2
			end,
			GetPosition = function(_, i)
				return r.Vector3.one * i
			end,
			GetFaces = function()
				return table.create(faces, 1)
			end,
			GetFaceColors = function()
				counts.visited += 1
				now += 0.00002
				return { 1, 1, 1 }
			end,
			GetFaceVertices = function()
				return { 1, 2, 3 }
			end,
			GetFaceNormals = function()
				counts.normals += 1
				return {}
			end,
			GetColor = function()
				return r.Color3.new(1, 0, 0)
			end,
			SetColor = function(_, id, color)
				assert(id == 1 and color.R > 0)
			end,
			Destroy = function()
				counts.releases += 1
			end,
		}
		local services = {
			ReplicatedStorage = {
				WaitForChild = function()
					return {
						Config = shared("Config"),
						WreckPaint = shared("WreckPaint"),
						PerfTier = {
							current = function()
								return { wreckChar = true }
							end,
						},
					}
				end,
			},
			AssetService = {
				CreateEditableMeshAsync = function()
					return mesh
				end,
				CreateDataModelContentAsync = function()
					return "success", mesh
				end,
				CreateMeshPartAsync = function()
					counts.stages += 1
					return {
						id = counts.stages,
						Destroy = function(self)
							assert(not self.destroyed)
							self.destroyed = true
							counts.destroyed += 1
						end,
					}
				end,
			},
		}
		local function identity(v)
			return v
		end
		local function tank(id)
			local hull = {
				Size = r.Vector3.one,
				CFrame = r.CFrame.identity,
				Transparency = 0,
				MeshContent = { Uri = `rbxassetid://{id}` },
				IsA = function()
					return true
				end,
				IsDescendantOf = function(self)
					return not self.removed
				end,
				AncestryChanged = {
					Connect = function(self, callback)
						self.changed = callback
					end,
				},
				worn = {},
				ApplyMesh = function(self, part)
					assert(not part.destroyed)
					table.insert(self.worn, part.id)
				end,
			}
			return {
				PrimaryPart = hull,
				IsA = hull.IsA,
				IsDescendantOf = hull.IsDescendantOf,
				GetDescendants = function()
					return { hull }
				end,
				GetAttribute = function()
					return nil
				end,
				remove = function()
					hull.removed = true
					hull.AncestryChanged.changed()
				end,
			}
		end
		local char = luau.load(fs.readFile(root .. "/src/client/WreckChar.luau"), {
			environment = {
				game = {
					GetService = function(_, name)
						return services[name]
					end,
				},
				require = identity,
				CFrame = r.CFrame,
				Color3 = r.Color3,
				Vector3 = r.Vector3,
				Content = { fromUri = identity, fromObject = identity },
				Enum = {
					CollisionFidelity = { Box = "box" },
					CreateContentResult = {
						Success = "success",
					},
				},
				time = function()
					return counts.frames / 60
				end,
				os = {
					clock = function()
						now += 1e-7
						return now
					end,
				},
				task = {
					delay = function(_, fn)
						fn()
					end,
					spawn = function(fn)
						fn()
					end,
					wait = function(seconds)
						if seconds then
							now += seconds
							counts.waits += 1
							if counts.onAge then
								counts.onAge()
							end
						end
						counts.frames += 1
						assert(counts.frames < 512, "budget never resumed")
					end,
				},
			},
		})()
		local prepare
		char.init({
			ChildAdded = {
				Connect = function(_, callback)
					prepare = callback
				end,
			},
			GetChildren = function()
				local models = {}
				for _, id in initial do
					table.insert(models, tank(id))
				end
				return models
			end,
		})
		return tank, prepare, char.start, counts
	end

	test("a low-colour hull yields while visiting faces and keeps all three burn stages", function()
		local _, _, _, counts = fixture(512, { 1, 1 })
		assert(counts.frames > 1 and counts.visited == 512)
		assert(counts.normals == 1 and counts.stages == 3 and counts.releases == 1)
	end)

	test("wrecks share every burn stage under pressure until the last wearer leaves", function()
		local tank, prepare, start, counts = fixture(0, { 1 })
		local older, younger = tank(1), tank(1)
		start(older)
		counts.onAge = function()
			counts.onAge = nil
			older.remove()
			-- Warm more than the idle budget while the younger wreck still wears stage one.
			for id = 2, 28 do
				prepare(tank(id))
			end
		end
		start(younger)
		assert(table.concat(older.PrimaryPart.worn, ",") == "1,2,3")
		assert(table.concat(younger.PrimaryPart.worn, ",") == "1,2,3", "aging lost a stage")
		assert(counts.releases == 28 and counts.stages == 84)
		assert(counts.waits == 4 and counts.frames == 4)
		assert(counts.stages - counts.destroyed == 81, "one active set plus 26 idle sets")
		younger.remove()
		assert(counts.stages - counts.destroyed == 78, "only 26 complete idle sets fit")
		prepare(tank(1))
		assert(counts.releases == 28, "most recently released set was evicted")
		for id = 29, 54 do
			prepare(tank(id))
		end
		prepare(tank(1))
		assert(counts.releases == 55, "released set stayed pinned")
		assert(counts.stages - counts.destroyed == 78)
	end)
end
