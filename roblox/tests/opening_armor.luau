--!nocheck
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")

return function(test, root)
	test("build the bundled armor atlas once and retain the matching upload on failure", function()
		for _, mode in { "embedded", "fallback", "uploaded" } do
			local created, destroyed = 0, 0
			local group = {
				script = { Name = "Images" },
				hash = "pages",
				pageBytes = 1024,
				chunks = { { 0, 3 } },
				models = {
					{
						name = "textures_tanks_armor_wear",
						chunk = if mode == "uploaded" then nil else 1,
						preferEmbedded = true,
						width = 1,
						height = 1,
						channels = 3,
						hash = "pixels",
					},
				},
			}
			local page = {
				GetAttribute = function(_, name)
					assert(name == "Bytes")
					return "\x10\x40\xa0"
				end,
			}
			local folder = {
				GetAttribute = function()
					return group.hash
				end,
				FindFirstChild = function(_, name)
					assert(name == "P001")
					return page
				end,
			}
			local services = {
				ServerStorage = {
					FindFirstChild = function(_, name)
						if name == "MeshIndexes" then
							return {
								WaitForChild = function()
									return group
								end,
							}
						end
						assert(name == "MeshBytes")
						return {
							FindFirstChild = function()
								return folder
							end,
						}
					end,
				},
				AssetService = {
					CreateEditableImage = function(_, options)
						assert(options.Size == roblox.Vector2.one)
						created += 1
						return {
							WritePixelsBuffer = function(_, at, size, pixels)
								assert(at == roblox.Vector2.zero and size == roblox.Vector2.one)
								assert(buffer.tostring(pixels) == "\x10\x40\xa0\xff")
							end,
							Destroy = function()
								destroyed += 1
							end,
						}
					end,
					CreateDataModelContentAsync = function()
						if mode == "fallback" then
							error("mock image conversion failure")
						end
						return "success", "opaque image"
					end,
				},
			}
			local mesh = luau.load(fs.readFile(root .. "/src/shared/MeshData.luau"), {
				environment = {
					game = {
						GetService = function(_, name)
							return services[name]
						end,
					},
					script = {
						Parent = {
							Config = { M = 3 },
							ImageAssets = {
								textures_tanks_armor_wear = { id = 123, hash = "pixels" },
							},
							ModelAssets = {},
							NativeMaterials = {},
						},
					},
					require = function(value)
						return value
					end,
					Content = {
						fromUri = function(uri)
							return uri
						end,
						fromObject = function(object)
							return object
						end,
					},
					Enum = {
						CreateContentResult = { Success = "success" },
						Material = { Fabric = "Fabric" },
					},
					Vector2 = roblox.Vector2,
					print = function() end,
					warn = function() end,
				},
			})()
			local expected = if mode == "embedded" then "opaque image" else "rbxassetid://123"
			assert(mesh.image(1) == expected and mesh.image(1) == expected)
			assert(created == (if mode == "uploaded" then 0 else 1) and destroyed == created)
		end
	end)
end
