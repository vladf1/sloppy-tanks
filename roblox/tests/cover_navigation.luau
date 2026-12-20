--!nocheck
-- Run the server hooks against the bots' real cell cache. Hold a mesh build
-- or a tank over a rising wall to query the gap before it becomes solid.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local origin = roblox.Vector3.zero

return function(test, shared, root)
	local Navigation = shared("Navigation")
	local Config = shared("Config")
	local function server(name, modules, spawn)
		local assets = {
			Config = Config,
			Layout = shared("Layout"),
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
	local function rise()
		local part = {
			CanCollide = true,
			CanQuery = true,
			Parent = true,
			IsA = function()
				return true
			end,
		}
		local model = {
			GetDescendants = function()
				return { part }
			end,
			GetPivot = function()
				return roblox.CFrame.new()
			end,
			PivotTo = function() end,
		}
		local cover = {
			id = 1,
			position = origin,
			def = { x = 0, z = 0, w = 2, d = 2, h = 2, turn = 0 },
			model = model,
			alive = false,
		}
		local arena = {
			themes = {},
			covers = { cover },
			map = { rules = { rebuildSeconds = 1 } },
			restore = function(c)
				c.alive = true
			end,
		}
		local tanks = {
			list = {},
			position = function()
				return origin
			end,
		}
		local grid = watch(arena, function()
			return part.CanCollide
		end)
		server("Levels/Superstress", { Parent = { Arena = arena, Tanks = tanks } })
		local yard = arena.themes.Superstress
		yard.onDestroyed(cover)
		yard.step(1)
		assert(cover.alive and not part.CanCollide and not grid.blocked(origin))
		return yard, grid, cover, tanks
	end
	test("the rebuilding displacement follows the model until the climb ends", function()
		local yard, _, cover = rise()
		local sink = -roblox.Vector3.yAxis * cover.def.h * Config.M
		assert(cover.riseOffset == sink, "new cover should start below ground")
		yard.step(0.4)
		assert(cover.riseOffset == sink / 4, "offset should follow the eased climb")
		yard.step(0.5)
		assert(cover.riseOffset == nil, "finished climb retained an offset")
		local nextYard, _, replaced = rise()
		replaced.model = {}
		nextYard.step(1 / 60)
		assert(replaced.riseOffset == nil, "replacement retained an offset")
	end)
	test("rebuilding cover closes a cached route only after the last tank clears it", function()
		local yard, grid, cover, tanks = rise()
		tanks.list = { { alive = true } }
		yard.step(1)
		assert(cover.riseOffset == nil, "waiting for tank clearance must not move late pieces")
		assert(not grid.blocked(origin))
		tanks.list = {}
		yard.step(1 / 60)
		assert(grid.blocked(origin), "the raised wall is solid again")
	end)
	test("breaking a climbing wall refreshes its remaining colliders", function()
		local yard, grid, cover = rise()
		cover.alive = false
		yard.onDestroyed(cover)
		assert(cover.riseOffset == nil, "broken wall retained an offset")
		assert(grid.blocked(origin), "the remaining members regained collision")
	end)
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
		arena.restore(cover)
		assert(cover.alive and cover.model.Parent == folder, "rebuilt wall should hide bars again")
		assert(cover.model:GetAttribute("CoverId") == 1)
		assert(#folder.Ruins:GetChildren() == 0, "old posts should leave when the wall returns")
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
			def = { kind = "House", x = 0, z = 0 },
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
