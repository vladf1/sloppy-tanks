--!nocheck
-- Run the actual launch coordinator against a staged replication and fetch clock.
local fs = require("@lune/fs")
local luau = require("@lune/luau")

return function(test, root)
	test(
		"Play waits for visible field parts, their textures and the last scenery placement",
		function()
			local frame, fetches, retries = 0, {}, 0
			local function part(mesh, texture, hidden)
				return {
					IsA = function(_, name)
						return name == "MeshPart"
					end,
					MeshContent = { Uri = mesh },
					TextureContent = { Uri = texture },
					Transparency = if hidden then 1 else 0,
				}
			end
			local function container(name, items, attrs)
				local function children()
					return items
				end
				return {
					Name = name,
					GetChildren = children,
					GetDescendants = children,
					GetAttribute = function(_, key)
						return attrs[key]
					end,
				}
			end
			local field = { part("wall"), part("wall"), part("debris", nil, true) }
			local arena =
				container("Arena", field, { OpeningMeshes = 3, SceneryVersion = 1, Dressed = true })
			local store = {
				GarageTanks = container("GarageTanks", {}, {}),
				BotLiveries = container("BotLiveries", { part("flag") }, { Pieces = 1 }),
				SceneryClones = container("SceneryClones", { part("tree", "leaves") }, {}),
				GetAttribute = function(_, key)
					return key == "WorldReady"
				end,
				FindFirstChild = function(self, key)
					return self[key]
				end,
			}
			local provider = {
				PreloadAsync = function(_, parts, callback)
					for _, p in parts do
						local name = p.MeshContent.Uri
						fetches[name] = (fetches[name] or 0) + 1
						if name == "flag" and retries == 0 then
							retries += 1
							callback(name, "failed")
						else
							callback(name, "ok")
						end
					end
				end,
				GetAssetFetchStatus = function(_, id)
					if id == "leaves" and frame < 7 then
						return "loading"
					end
					return "ok"
				end,
			}
			local clones = {
				templatesReady = function()
					return frame >= 2
				end,
				ready = function()
					return frame >= 5
				end,
			}
			local worker
			local assets = luau.load(fs.readFile(root .. "/src/client/OpeningAssets.luau"), {
				environment = {
					game = {
						GetService = function(_, name)
							return if name == "ContentProvider" then provider else store
						end,
					},
					workspace = {
						FindFirstChild = function()
							return arena
						end,
					},
					script = { Parent = { SceneryClones = clones } },
					require = function(m)
						return m
					end,
					Enum = { AssetFetchStatus = { Success = "ok", Loading = "loading" } },
					os = {
						clock = function()
							return frame * 0.1
						end,
					},
					print = function() end,
					task = {
						spawn = function(fn)
							local thread = coroutine.create(fn)
							assert(coroutine.resume(thread))
							if coroutine.status(thread) == "suspended" then
								worker = thread
							end
						end,
						wait = coroutine.yield,
					},
				},
			})()
			assets.init()
			assert(not assets.waitForField({}, function()
				return true
			end), "timed ballot must interrupt Play")
			for i = 1, 9 do
				assert(not assets.ready(), "released at frame " .. frame)
				frame = i
				if i == 3 then
					table.insert(field, part("ground", "soil"))
				end
				assert(coroutine.resume(worker))
				if assets.ready() then
					break
				end
			end
			assert(frame == 7 and assets.ready() and fetches.tree == 1)
			assert(fetches.wall == 1 and fetches.ground == 1 and not fetches.debris)
			assert(fetches.flag == 2)
		end
	)
end
