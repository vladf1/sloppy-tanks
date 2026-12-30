--!nocheck
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test, root)
	test("a packed reveal waits for every surviving batched mesh to settle", function()
		local time = 0
		local uriStatus =
			{ mesh = "Success", solar = "Success", roof = "Success", rawWall = "Loading" }
		local driver, onTagged
		local chased = {}
		local rawAssets = nil
		local eye = r.Vector3.new(0, 20, 30)
		local function skin(name, texture)
			return {
				Parent = {},
				MeshContent = { Uri = name },
				TextureContent = { Uri = texture },
				Transparency = 1,
				IsA = function(_, class)
					return class == "MeshPart"
				end,
				HasTag = function()
					return true
				end,
			}
		end
		local wall = skin("mesh", "solar")
		local roof = skin("roof")
		local references = { { Value = wall }, { Value = roof } }
		local children = {}
		-- The arena holds the house the hit opened, with one raw piece.
		local house, field = { Parent = {} }, {}
		local function model(self)
			self.IsA = function(_, class)
				return class == "Model"
			end
			self.IsDescendantOf = function()
				return false
			end
			self.GetAttribute = self.GetAttribute
				or function(_, key)
					return if key == "CoverId" then 7 else nil
				end
			return self
		end
		model(house)
		local function piece(uri)
			local part = skin(uri)
			part.Transparency = 0
			part.IsDescendantOf = function()
				return false
			end
			return part
		end
		local arena = {
			GetDescendants = function()
				return field
			end,
		}
		local original = {
			Parent = arena,
			IsA = function(_, class)
				return class == "Model"
			end,
			GetAttribute = function(_, key)
				return ({
					CoverId = 7,
					SkinCount = 2,
					DrawCount = 1,
					RawAssets = rawAssets,
				})[key]
			end,
			GetChildren = function()
				return children
			end,
			FindFirstChild = function()
				return {
					GetChildren = function()
						return references
					end,
				}
			end,
			GetPivot = function()
				return r.CFrame.new()
			end,
			PivotTo = function(self, pivot)
				self.WorldPivot = pivot
			end,
			ScaleTo = function(self, scale)
				assert(scale < 1 and not self.inset and self.WorldPivot.Position == eye)
				self.inset = 1 - scale
			end,
			Destroy = function(self)
				self.Parent = nil
			end,
		}
		local services = {
			CollectionService = {
				GetTagged = function()
					return { original }
				end,
				GetInstanceAddedSignal = function()
					return {
						Connect = function(_, callback)
							onTagged = callback
						end,
					}
				end,
			},
			ReplicatedStorage = {
				WaitForChild = function()
					return {
						Config = {
							M = 3,
							PackedHouseHandoffTag = "PackedHouseHandoff",
							OpeningMeshTag = "OpeningMesh",
						},
					}
				end,
			},
			RunService = { PreRender = { Wait = coroutine.yield } },
		}
		local handoff = luau.load(fs.readFile(root .. "/src/client/HouseSkinHandoff.luau"), {
			environment = {
				script = {
					Parent = {
						HungFiles = {
							settled = function(uri)
								return uri == nil
									or uriStatus[uri] == "Success"
									or uriStatus[uri] == "Lost"
							end,
							chase = function(part)
								chased[part] = true
							end,
						},
					},
				},
				CFrame = r.CFrame,
				workspace = {
					CurrentCamera = {
						GetRenderCFrame = function()
							return r.CFrame.new(eye)
						end,
					},
				},
				game = {
					GetService = function(_, name)
						return services[name]
					end,
				},
				require = function(value)
					return value
				end,
				os = {
					clock = function()
						return time
					end,
				},
				task = {
					spawn = function(fn)
						driver = coroutine.create(fn)
						assert(coroutine.resume(driver))
					end,
				},
			},
		})()
		field = { original, house, piece("rawWall") }
		handoff.init()
		local function draw(seconds)
			time += seconds
			assert(coroutine.resume(driver))
		end
		draw(0.1)
		assert(not original.inset)
		children = { {}, {} }
		wall.Transparency = 0
		draw(0.1)
		assert(not original.inset, "the ordinary art has not finished replicating its URI list")
		rawAssets = "rawWall"
		draw(0.1)
		draw(0.2)
		assert(
			original.inset and original.Parent,
			"the roof has not replicated its new opacity yet"
		)
		local origin = eye
		eye += r.Vector3.xAxis * 6
		draw(0.01)
		assert(
			(original.WorldPivot.Position - origin - (eye - origin) * original.inset).Magnitude
				< 1e-6
		)
		roof.Transparency = 0
		draw(0.02)
		uriStatus.mesh = "Loading"
		draw(0.02)
		uriStatus.solar = "Loading"
		uriStatus.mesh = "Success"
		draw(0.2)
		assert(original.Parent, "removing the backing before the texture arrives")
		uriStatus.solar = "Success"
		draw(0.01)
		draw(0.09)
		assert(original.Parent, "first success is not a settled draw")
		draw(0.04)
		assert(original.Parent, "removing the backing before the original wall fetch")
		uriStatus.rawWall = "Success"
		draw(0.01)
		draw(0.11)
		assert(not original.Parent, "the backed draw has completed")

		-- A house without packed skins waits for its raw bodies alone, however long.
		local function bareHouse(uris)
			references, children = {}, { {} }
			rawAssets = table.concat(uris, " ")
			house.Parent = {}
			local bare = table.clone(original)
			bare.Parent, bare.inset, bare.WorldPivot = arena, nil, nil
			bare.GetAttribute = function(_, key)
				return ({ CoverId = 7, SkinCount = 0, DrawCount = 0, RawAssets = rawAssets })[key]
			end
			local pieces = {}
			field = { bare, house }
			for _, uri in uris do
				pieces[uri] = piece(uri)
				table.insert(field, pieces[uri])
			end
			onTagged(bare)
			draw(0.1)
			draw(0.2)
			assert(bare.inset and bare.Parent, "dropped the art before its bodies were fetched")
			return bare, pieces
		end
		uriStatus.rawWall = "Loading"
		local bare, pieces = bareHouse({ "rawWall" })
		assert(chased[pieces.rawWall], "nobody asks for the missing piece again")
		draw(8)
		draw(0.2)
		assert(bare.Parent, "a clock opened the house on a missing piece")
		uriStatus.rawWall = "Success"
		draw(0.01)
		draw(0.11)
		assert(not bare.Parent, "a house without skins never retired its art")

		-- A file lost for good, or a piece that has left the field, holds nothing up.
		uriStatus.rawWall = "Loading"
		bare = bareHouse({ "rawWall" })
		uriStatus.rawWall = "Lost"
		draw(0.01)
		draw(0.11)
		assert(not bare.Parent, "waited for a file that cannot come")
		uriStatus.rawWall = "Loading"
		bare, pieces = bareHouse({ "rawWall" })
		pieces.rawWall.Parent = nil
		draw(0.01)
		draw(0.11)
		assert(not bare.Parent, "waited for a piece that is gone")

		-- A standing house needs every piece. One that came down gives way to its rubble.
		local uris = {}
		for i = 1, 20 do
			uris[i] = "body" .. i
			uriStatus[uris[i]] = "Loading"
		end
		bare = bareHouse(uris)
		for i = 1, 19 do
			uriStatus[uris[i]] = "Success"
		end
		draw(0.01)
		draw(0.2)
		assert(bare.Parent, "opened a standing house with a hole in it")
		house.Parent = nil
		draw(0.01)
		draw(0.11)
		assert(not bare.Parent, "a fallen house stood on whole for one missing piece")
	end)
end
