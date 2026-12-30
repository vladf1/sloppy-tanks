--!nocheck
-- Drive the houses' background fetch with a controlled clock and content provider.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test, root)
	local chased = {}
	local function mesh(house)
		return {
			house = house,
			IsA = function(_, class)
				return class == "MeshPart"
			end,
		}
	end
	local function warmup(positions)
		table.clear(chased)
		local time, playing = 0, false
		local worker, onRemoved
		local fetched, pending = {}, {}
		local houses = {}
		for name, x in positions do
			table.insert(houses, {
				Name = name,
				GetAttribute = function()
					return r.Vector3.new(x, 0, 0)
				end,
				GetDescendants = function()
					return { mesh(name) }
				end,
			})
		end
		local camera = { Focus = r.CFrame.new() }
		local holder = {
			GetChildren = function()
				return houses
			end,
			ChildRemoved = {
				Connect = function(_, fn)
					onRemoved = fn
				end,
			},
		}
		local storage = {
			WaitForChild = function(_, name)
				return if name == "Shared"
					then { Config = { ParkedHousesName = "HouseBodies" } }
					else holder
			end,
		}
		local provider = {
			PreloadAsync = function(_, batch)
				assert(#batch == 1, "fetched more than one house at a time")
				table.insert(fetched, batch[1].Name)
				pending[batch[1].Name] = coroutine.running()
				coroutine.yield()
			end,
		}
		luau.load(fs.readFile(root .. "/src/client/HouseWarmup.luau"), {
			environment = {
				Vector3 = r.Vector3,
				workspace = { CurrentCamera = camera },
				script = {
					Parent = {
						HungFiles = {
							chase = function(part)
								table.insert(chased, part.house)
							end,
						},
						OpeningAssets = {
							ready = function()
								return playing
							end,
						},
					},
				},
				game = {
					GetService = function(_, name)
						return if name == "ContentProvider" then provider else storage
					end,
				},
				require = function(module)
					return module
				end,
				os = {
					clock = function()
						return time
					end,
				},
				task = {
					spawn = function(fn)
						local thread = coroutine.create(fn)
						worker = worker or thread
						assert(coroutine.resume(thread))
					end,
					wait = coroutine.yield,
				},
			},
		})().init()
		return {
			fetched = fetched,
			camera = camera,
			play = function()
				playing = true
			end,
			step = function(seconds)
				time += seconds
				assert(coroutine.resume(worker))
			end,
			finish = function(name)
				assert(coroutine.resume(pending[name]))
			end,
			replace = function(name, x)
				local old = table.remove(houses, 1)
				onRemoved(old)
				table.insert(houses, {
					Name = name,
					GetAttribute = function()
						return r.Vector3.new(x, 0, 0)
					end,
					GetDescendants = function()
						return { mesh(name) }
					end,
				})
			end,
		}
	end
	local function order(run)
		return table.concat(run.fetched, " ")
	end

	test("house bodies wait for the game, then warm one at a time and nearest first", function()
		local run = warmup({ far = 90, near = 10, middle = 50 })
		run.step(1)
		assert(#run.fetched == 0, "competed with the opening field")
		run.play()
		run.step(1)
		assert(order(run) == "near")
		run.step(1)
		assert(order(run) == "near", "started a second house early")
		run.finish("near")
		-- The player has driven to the far side meanwhile.
		run.camera.Focus = r.CFrame.new(100, 0, 0)
		run.step(0.1)
		assert(order(run) == "near far")
		run.finish("far")
		run.step(0.1)
		run.finish("middle")
		for _ = 1, 5 do
			run.step(1)
		end
		assert(order(run) == "near far middle", "fetched a house twice")
	end)
	test("one hung request cannot stop the other houses, and a new round warms again", function()
		local run = warmup({ first = 10 })
		run.play()
		run.step(1)
		run.replace("second", 20)
		run.step(3.9)
		assert(order(run) == "first")
		run.step(0.2)
		assert(order(run) == "first second")
		assert(table.concat(chased, " ") == "first second", "left a hung piece behind for good")
	end)
end
