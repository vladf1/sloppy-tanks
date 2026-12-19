--!nocheck
-- Exercise the real warm-up loop with many triangles sharing a single colour.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test, shared, root)
	test("a low-colour hull yields while visiting faces and keeps all three burn stages", function()
		local frame = 0
		local now, visited, normals, stages, releases = 0, 0, 0, 0, 0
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
				return table.create(512, 1)
			end,
			GetFaceColors = function()
				visited += 1
				now += 0.00002
				return { 1, 1, 1 }
			end,
			GetFaceVertices = function()
				return { 1, 2, 3 }
			end,
			GetFaceNormals = function()
				normals += 1
				return {}
			end,
			GetColor = function()
				return r.Color3.new(1, 0, 0)
			end,
			SetColor = function(_, id, color)
				assert(id == 1 and color.R > 0)
			end,
			Destroy = function()
				releases += 1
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
					stages += 1
					return {}
				end,
			},
		}
		local function identity(v)
			return v
		end
		local hull = {
			Size = r.Vector3.one,
			CFrame = r.CFrame.identity,
			Transparency = 0,
			MeshContent = { Uri = "rbxassetid://1" },
			IsA = function()
				return true
			end,
		}
		local tank = {
			PrimaryPart = hull,
			IsA = function()
				return true
			end,
			GetDescendants = function()
				return { hull }
			end,
			IsDescendantOf = function()
				return true
			end,
			GetAttribute = function()
				return nil
			end,
		}
		local char = luau.load(fs.readFile(root .. "/src/client/WreckChar.luau"), {
			environment = {
				game = {
					GetService = function(_, name)
						return services[name]
					end,
				},
				require = identity,
				CFrame = r.CFrame,
				Vector3 = r.Vector3,
				Content = { fromUri = identity, fromObject = identity },
				Enum = {
					CollisionFidelity = { Box = "box" },
					CreateContentResult = {
						Success = "success",
					},
				},
				time = function()
					return frame / 60
				end,
				os = {
					clock = function()
						return now
					end,
				},
				task = {
					delay = function(_, fn)
						fn()
					end,
					wait = function()
						frame += 1
						assert(frame < 512, "budget never resumed")
					end,
				},
			},
		})()
		char.init({
			ChildAdded = { Connect = function() end },
			GetChildren = function()
				return { tank, tank }
			end,
		})
		assert(frame > 1 and visited == 512)
		assert(normals == 1 and stages == 3 and releases == 1)
	end)
end
