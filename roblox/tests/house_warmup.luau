--!nocheck
-- Drive the houses' background fetch with a controlled clock and content provider.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test, root)
	local function warmup(positions, lowMemory)
		local time, playing = 0, false
		local worker, onRemoved, onTier
		-- Files on their way: fifty for each house fetched and not yet finished.
		local late = 0
		local fetched, chased, copies, threads, delayed = {}, {}, {}, {}, {}
		local settled = {}
		local camera = { Focus = r.CFrame.new() }
		local field = { CurrentCamera = camera }
		local function mesh(house)
			return {
				house = house,
				MeshContent = { Uri = house },
				TextureContent = {},
				IsA = function(_, class)
					return class == "MeshPart"
				end,
				Clone = function()
					local copy
					copy = {
						house = house,
						MeshContent = { Uri = house },
						TextureContent = {},
						ClearAllChildren = function() end,
						Destroy = function()
							copy.Parent = nil
						end,
					}
					copies[house] = copy
					table.insert(fetched, house)
					late += 50
					return copy
				end,
			}
		end
		local houses = {}
		local function add(name, x)
			table.insert(houses, {
				GetAttribute = function()
					return r.Vector3.new(x, 0, 0)
				end,
				GetDescendants = function()
					return { mesh(name) }
				end,
			})
		end
		for name, x in positions do
			add(name, x)
		end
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
		local budget = { keepHousePieces = not lowMemory }
		local shared = {
			Config = { ParkedHousesName = "HouseBodies", M = 4 },
			PerfTier = {
				current = function()
					return budget
				end,
				onChange = function(fn)
					onTier = fn
				end,
			},
		}
		local storage = {
			Shared = shared,
			WaitForChild = function(_, name)
				return if name == "Shared" then shared else holder
			end,
		}
		luau.load(fs.readFile(root .. "/src/client/HouseWarmup.luau"), {
			environment = {
				Vector3 = r.Vector3,
				CFrame = r.CFrame,
				workspace = field,
				script = {
					Parent = {
						HungFiles = {
							chase = function(part)
								table.insert(chased, part.house)
							end,
							late = function()
								return late
							end,
							settled = function(uri)
								return uri == nil or settled[uri] == true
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
					GetService = function()
						return storage
					end,
				},
				require = function(module)
					return module
				end,
				task = {
					spawn = function(fn)
						local thread = coroutine.create(fn)
						if worker then
							table.insert(threads, thread)
						end
						worker = worker or thread
						assert(coroutine.resume(thread))
					end,
					delay = function(seconds, fn, ...)
						table.insert(delayed, { at = time + seconds, fn = fn, args = { ... } })
					end,
					wait = coroutine.yield,
				},
			},
		})().init()
		return {
			fetched = fetched,
			chased = chased,
			copies = copies,
			camera = camera,
			play = function()
				playing = true
			end,
			step = function(seconds)
				time += seconds
				assert(coroutine.resume(worker))
				for _, thread in threads do
					if coroutine.status(thread) == "suspended" then
						assert(coroutine.resume(thread))
					end
				end
				for i = #delayed, 1, -1 do
					if time >= delayed[i].at then
						local item = table.remove(delayed, i)
						item.fn(table.unpack(item.args))
					end
				end
			end,
			arrive = function(files)
				late -= files
			end,
			settle = function(name)
				settled[name] = true
			end,
			lowerTier = function()
				budget = { keepHousePieces = false }
				onTier(budget)
			end,
			remove = function()
				onRemoved(table.remove(houses, 1))
			end,
			add = add,
		}
	end
	local function order(run)
		return table.concat(run.fetched, " ")
	end

	test("house bodies wait for the game, then keep the connection busy, nearest first", function()
		local run = warmup({ far = 90, near = 10, middle = 50, last = 60 })
		run.step(1)
		assert(#run.fetched == 0, "competed with the opening field")
		run.play()
		run.step(1)
		for _ = 1, 5 do
			run.step(1)
		end
		assert(order(run) == "near middle", "waited for one house, or asked for them all")
		-- The player has driven to the far side meanwhile.
		run.camera.Focus = r.CFrame.new(100, 0, 0)
		run.arrive(50)
		run.step(0.1)
		run.step(0.1)
		assert(order(run) == "near middle far")
		run.arrive(100)
		for _ = 1, 5 do
			run.step(1)
		end
		assert(order(run) == "near middle far last", "fetched a house twice")
	end)
	test("a house just hit holds back the untouched ones", function()
		local run = warmup({ near = 10 })
		run.play()
		run.arrive(-60)
		run.step(1)
		run.step(1)
		assert(#run.fetched == 0, "queued ahead of the pieces on show")
		run.arrive(50)
		run.step(0.1)
		assert(order(run) == "near")
	end)
	test("a few hung files cannot stop the other houses, and a new round warms again", function()
		local run = warmup({ first = 10 })
		run.play()
		run.step(1)
		run.arrive(47)
		run.remove()
		run.add("second", 20)
		run.step(0.1)
		assert(order(run) == "first second")
		assert(table.concat(run.chased, " ") == "first second", "left a hung piece behind for good")
	end)
	test("a fetched house's pieces are drawn, then held hidden until its own take over", function()
		local run = warmup({ only = 10 })
		run.play()
		run.step(1)
		local copy = run.copies.only
		assert(copy.Parent and copy.Transparency == 0 and copy.CFrame.Position.Y < -100)
		assert(copy.Anchored and not copy.CanCollide and not copy.CanQuery and not copy.CanTouch)
		run.step(1)
		assert(copy.Transparency == 0, "hid a piece before it was drawn")
		run.settle("only")
		run.step(1)
		run.step(1)
		assert(copy.Parent and copy.Transparency == 1, "let a fetched piece go")
		run.remove()
		run.step(5)
		assert(copy.Parent, "let go before the house had its pieces")
		run.step(6)
		assert(not copy.Parent, "left the copies of a house that has gone")
	end)
	test("a phone keeps no pieces, and a slowed device lets go of them", function()
		for _, low in { true, false } do
			local run = warmup({ only = 10 }, low)
			run.play()
			run.settle("only")
			for _ = 1, 4 do
				run.step(1)
			end
			assert((run.copies.only.Parent == nil) == low)
			run.lowerTier()
			assert(not run.copies.only.Parent)
			run.step(1)
			assert(#run.fetched == 1, "fetched again after letting go")
		end
	end)
end
