--!nocheck
-- Run the server hooks against the bots' real cell cache during cover damage.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local origin = roblox.Vector3.zero

return function(test, shared, root)
	local Navigation = shared("Navigation")
	local Config = shared("Config")
	local function server(name, modules, spawn)
		local assets = {
			Buildings = shared("Buildings"),
			Config = Config,
			Layout = shared("Layout"),
			Relief = shared("Relief"),
			Net = {
				remote = function()
					return { FireAllClients = function() end }
				end,
			},
		}
		return luau.load(fs.readFile(root .. "/src/server/" .. name .. ".luau"), {
			environment = {
				script = { Parent = modules },
				game = {
					GetService = function()
						return {
							WaitForChild = function()
								return assets
							end,
						}
					end,
				},
				require = function(item)
					return item
				end,
				Enum = roblox.Enum,
				CFrame = roblox.CFrame,
				Instance = roblox.Instance,
				Vector3 = roblox.Vector3,
				task = { spawn = spawn },
			},
		})()
	end
	local function watch(arena, blocked)
		local grid = Navigation.new(Config.Arena.half, blocked)
		arena.onFootprintChanged = function(cover)
			grid.invalidate(cover.position, Config.M)
		end
		return grid
	end
	test("levelling timber clears the HUD footprint but leaves posts in cover queries", function()
		local arena = server("Arena", {
			TimberWall = {
				strike = function(wall, _, _, _, _, _, context)
					context.levelled(wall.cover)
					return true
				end,
				build = function() end,
			},
			HouseCollapse = { clear = function() end },
			MapVisuals = { dressCover = function() end },
		})
		local folder = roblox.Instance.new("Folder")
		arena.coverFolder = folder
		local model = roblox.Instance.new("Model")
		model:SetAttribute("CoverId", 1)
		model.Parent = folder
		local post = roblox.Instance.new("Part")
		post.Parent = model
		local cover = {
			id = 1,
			def = { kind = "Timber", members = {}, x = 0, z = 0, turn = 0, hp = 80 },
			model = model,
			alive = true,
		}
		arena.covers[1] = cover
		arena.strikeTimber({ cover = cover }, 1, 80, true, origin, origin, nil)
		assert(not cover.alive and model.Parent ~= folder, "a levelled wall still hides tank bars")
		assert(post.Parent == model and post:IsDescendantOf(folder), "post left the raycast filter")
	end)
	test("a levelled house brings its entry down and leaves its neighbour's", function()
		local collapsed = {}
		local arena = server("Arena", {
			HouseCollapse = {
				has = function()
					return true
				end,
				collapse = function(options)
					table.insert(collapsed, options.cover.id)
					return true
				end,
			},
		}, function(run)
			run()
		end)
		arena.coverFolder = roblox.Instance.new("Folder")
		arena.debrisFolder = roblox.Instance.new("Folder")
		for id, def in
			{
				{ kind = "House", x = 0, z = 0, y = 0, hp = 600 },
				{ kind = "House", x = 20, z = 0, y = 0, hp = 600 },
				{ kind = "Concrete", x = 20, z = 5, y = 0, hp = 200, home = 2 },
				{ kind = "Concrete", x = 0, z = 5, y = 0, hp = 200, home = 1 },
			}
		do
			local model = roblox.Instance.new("Model")
			model.Parent = arena.coverFolder
			model:SetAttribute("Dressed", true)
			arena.covers[id] = {
				id = id,
				def = def,
				model = model,
				alive = true,
				hp = def.hp,
				position = roblox.Vector3.new(def.x, 1, def.z),
			}
		end
		local owner = { record = { stats = { coverDestroyed = 0, trees = 0 } } }
		assert(arena.damage(arena.covers[1], 600, origin, { owner = owner }))
		assert(not arena.covers[4].alive, "the entry hung in the air")
		assert(arena.covers[2].alive and arena.covers[3].alive, "the next lot came down too")
		assert(#collapsed == 2 and owner.record.stats.coverDestroyed == 2, "each falls once")
	end)
	local function collapse()
		local finish
		local standing = false
		local arena = server("Arena", {
			HouseCollapse = {
				has = function()
					return true
				end,
				collapse = function()
					coroutine.yield()
					standing = true
					return true
				end,
			},
		}, function(run)
			finish = coroutine.wrap(run)
			finish()
		end)
		arena.coverFolder = roblox.Instance.new("Folder")
		arena.debrisFolder = roblox.Instance.new("Folder")
		local model = roblox.Instance.new("Model")
		model.Parent = arena.coverFolder
		model:SetAttribute("Dressed", true)
		local cover = {
			id = 1,
			def = { kind = "House", x = 0, y = 0, z = 0 },
			model = model,
			alive = true,
			hp = 1,
			position = origin,
		}
		arena.covers[1] = cover
		local grid = watch(arena, function()
			return standing
		end)
		assert(arena.damage(cover, 1, origin, nil))
		assert(not grid.blocked(origin))
		return arena, grid, finish
	end
	test("sills added after a mesh wait close the previously open house cells", function()
		local _, grid, finish = collapse()
		finish()
		assert(grid.blocked(origin), "the delayed sills must be sampled")
	end)
	test("an old collapse cannot invalidate the rebuilt house or the next round", function()
		for _, rebuild in { true, false } do
			local arena, grid, finish = collapse()
			local version = grid.revision()
			if rebuild then
				arena.covers[1].model = roblox.Instance.new("Model")
			else
				arena.covers = {}
				arena.coverFolder = roblox.Instance.new("Folder")
			end
			finish()
			assert(grid.revision() == version)
		end
	end)
end
