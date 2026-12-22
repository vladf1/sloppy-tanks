--!nocheck
-- Rust counterparts: integration/hit_registration.rs, ammunition.rs,
-- laser_defense.rs and ramming.rs. Run the actual server sweep on a clear
-- field, replacing only the engine services and effects.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local V = roblox.Vector3
local v = V.new

return function(test, shared, root)
	local Config = shared("Config")
	local Contacts = shared("Contacts")
	local M = Config.M
	local function near(a, b)
		assert(math.abs(a - b) < 1e-4, `expected {b}, got {a}`)
	end
	local function at(x, z)
		return v(x * M, 0, z * M)
	end
	local function field(timber)
		local events = {}
		local function send(_, e)
			table.insert(events, e)
		end
		local server = {
			Arena = {
				half = function()
					return 60 * M
				end,
				map = { scale = 1 },
				covers = {},
				blastBuildings = function() end,
			},
			Tanks = {
				list = {},
				visible = function()
					return true
				end,
				position = function(t)
					return t.model.PrimaryPart.Position
				end,
				damage = function(t, d, owner, kind, _, life, launch, bounced)
					t.hp -= d
					t.credit = owner
					t.life = life
					t.cause = kind
					t.launch, t.bounced = launch, bounced
				end,
				push = function() end,
			},
			TimberWall = { lyingFilter = function() end },
			MovableCover = { blast = function() end },
			HouseCollapse = {},
		}
		local modules = {
			Contacts = Contacts,
			Config = Config,
			GameData = shared("GameData"),
			Net = {
				remote = function()
					return { FireAllClients = send }
				end,
			},
			Relief = shared("Relief"),
			TankModel = {},
			Tow = {},
			Buildings = {},
		}
		local options = {
			environment = {
				script = { Parent = server },
				game = {
					GetService = function()
						return {
							WaitForChild = function()
								return modules
							end,
						}
					end,
				},
				require = function(m)
					return m
				end,
				RaycastParams = {
					new = function()
						return {}
					end,
				},
				Enum = roblox.Enum,
				Vector3 = V,
				CFrame = roblox.CFrame,
				Color3 = roblox.Color3,
				Instance = roblox.Instance,
				workspace = { Raycast = function() end },
				Random = {
					new = function()
						return {}
					end,
				},
			},
		}
		if timber then
			-- Exercise the server's actual query, seeding the private fallen pieces
			-- directly so the test needs neither the wall builder nor a physics solver.
			local env = options.environment
			env.PhysicalProperties = { new = function() end }
			env.OverlapParams = {
				new = function()
					return {}
				end,
			}
			env.workspace.Blockcast = timber.cast
			env.RaycastParams.new = timber.params
			local source = fs.readFile(root .. "/src/server/TimberWall.luau")
			source = source:gsub("return TimberWall%s*$", "return TimberWall, lying")
			server.TimberWall, timber.lying = luau.load(source, options)()
		end
		local weapons = luau.load(fs.readFile(root .. "/src/server/Weapons.luau"), options)()
		local function shot(team, x, speed, weapon)
			local s = {
				id = #weapons.shots + 1,
				owner = { team = team },
				ownerLife = 7,
				team = team,
				position = at(x, 0),
				velocity = at(speed, 0),
				age = 0,
				weapon = weapon or "Standard",
				launch = at(x, 0),
				bounces = Config.Weapons[weapon or "Standard"].bounces,
				pierce = if weapon == "Piercing" then 1 else 0,
				damage = 40,
				ignoreOwner = true,
				laserChecked = {},
			}
			table.insert(weapons.shots, s)
			return s
		end
		local function tank(team, x, z)
			local t = {
				team = team,
				alive = true,
				hp = 100,
				vehicle = "Balanced",
				laser = 0,
				protection = 0,
				model = { PrimaryPart = { Position = at(x, z), CFrame = roblox.CFrame.identity } },
			}
			table.insert(server.Tanks.list, t)
			return t
		end
		local function mine(x, owner)
			table.insert(weapons.mines, {
				position = at(x, 0),
				damage = 10,
				owner = owner,
				team = owner.team,
				ownerLife = 2,
				arm = 1,
				life = 10,
				part = { Destroy = function() end },
			})
		end
		return weapons, shot, tank, mine, server, events
	end
	test(
		"mine bodies clear spawn decks while team caps and flat trigger positions stay aligned",
		function()
			local w, _, tank, _, server = field()
			local layout = shared("Layout")
			server.Tanks.publish = function() end
			server.Arena.folder = roblox.Instance.new("Folder")
			local owner = tank(1, 0, 0)
			owner.xp, owner.life = 0, 3
			local function place(x, z, top)
				owner.model.PrimaryPart.Position = at(x, z) + v(0, 2, 0)
				owner.mineCooldown = 0
				assert(w.placeMine(owner))
				local mine = w.mines[1]
				local body = mine.part
				local cap = body.Light
				assert(mine.position == at(x, z) and mine.team == owner.team)
				assert(mine.ownerLife == owner.life and mine.arm == Config.Mine.armSeconds)
				assert(#body:GetDescendants() == 1 and not body.CanCollide and not cap.CanCollide)
				assert(body.Shape == roblox.Enum.PartType.Cylinder)
				near(body.CFrame.Position.X, mine.position.X)
				near(body.CFrame.Position.Z, mine.position.Z)
				near(body.CFrame.Position.Y / M, top + 0.12)
				near(body.CFrame.RightVector.Y, 1)
				near(body.Size.X / M, 0.17)
				near(body.Size.Y, Config.Mine.radius * 2)
				near(body.Size.Z, body.Size.Y)
				near(cap.CFrame.Position.Y / M, top + 0.24)
				near(cap.CFrame.Position.X, mine.position.X)
				near(cap.CFrame.Position.Z, mine.position.Z)
				assert(cap.Color == Config.Teams[owner.team].color)
				if owner.team == 1 then
					assert(cap.Shape == roblox.Enum.PartType.Cylinder)
					near(cap.CFrame.RightVector.Y, 1)
					near(cap.Size.X / M, 0.07)
					near(cap.Size.Y / M, 0.34)
				else
					assert(cap.Shape == roblox.Enum.PartType.Block)
					near(cap.CFrame.UpVector.Y, 1)
					near(cap.CFrame.RightVector.X, math.sqrt(0.5))
					near(cap.Size.Y / M, 0.07)
					near(cap.Size.X / M, 0.34)
				end
				near(cap.Size.Z / M, 0.34)
				w.clear()
			end
			for id, map in layout.maps do
				server.Arena.map = map
				for team = 1, 2 do
					owner.team = team
					local lane = layout.spawns(team, map.scale)[1]
					local inward = if team == 1 then 1 else -1
					if id == "Harbor" then
						place(lane.X, lane.Y, 0.1)
						place(lane.X, lane.Y + 2.75, 0.11)
					elseif id == "Quarry" then
						place(lane.X, lane.Y, 0.145)
						place(lane.X, lane.Y + 3, 0.13)
					else
						place(lane.X, lane.Y, 0.2325)
						place(lane.X, lane.Y + 1.25, 0.228)
						place(lane.X, lane.Y + 3.2, 0.13)
						place(lane.X + 4.4 * inward, lane.Y, 0.09)
						place(lane.X - 4.4 * inward, lane.Y, 0)
					end
					place(0, 0, 0)
				end
			end
			server.Arena.folder:Destroy()
		end
	)
	test("shells share a timber filter until an impact changes the fallen pieces", function()
		local function fallen()
			return { box = { Parent = true }, piece = { clearing = false } }
		end
		local beam, post, fresh = fallen(), fallen(), fallen()
		local writes, casts = 0, 0
		local timber = {}
		function timber.params()
			return setmetatable({}, {
				__newindex = function(params, key, value)
					if key == "FilterDescendantsInstances" then
						writes += 1
						params.boxes = table.clone(value)
					else
						rawset(params, key, value)
					end
				end,
			})
		end
		function timber.cast(_, from, size, travel, params)
			casts += 1
			local radius = Config.Combat.shellHitRadius
			near(size.X, 2 * radius)
			near(size.Z, 2 * radius)
			near(from.Position.Y + size.Y / 2, radius)
			near(from.Position.Y - size.Y / 2, -0.7 * M)
			local boxes = params.boxes
			if casts <= 3 then
				assert(#boxes == 2 and boxes[1] == beam.box and boxes[2] == post.box)
			else
				assert(#boxes == 1 and boxes[1] == fresh.box)
			end
			-- The second shell's hit is sooner, so its burst changes the next query.
			if casts <= 2 then
				local part = if casts == 1 then post.box else beam.box
				local fraction = if casts == 1 then 0.8 else 0.5
				return {
					Instance = part,
					Position = from.Position + travel * fraction,
					Distance = travel.Magnitude * fraction,
				}
			end
		end
		local w, shot, _, _, server = field(timber)
		local fallenPieces = timber.lying
		table.insert(fallenPieces, beam)
		table.insert(fallenPieces, post)
		function server.Arena.structureBurst()
			beam.piece.clearing = true
			post.box.Parent = nil
			table.insert(fallenPieces, fresh)
		end
		w.step(1 / 60, true)
		assert(writes == 0, "no query without shots")
		local first = shot(1, -2, 10)
		shot(1, -1, 10)
		local last = shot(1, 0, 10)
		w.step(1 / 60, true)
		assert(#w.shots == 2 and w.shots[1] == first and w.shots[2] == last)
		assert(casts == 5 and writes == 2, `{casts} casts over {writes} timber filters`)
		fresh.piece.clearing = true
		w.step(1 / 60, true)
		table.clear(fallenPieces)
		w.step(1 / 60, true)
		assert(casts == 5, "no stale casts once all pieces are gone")
	end)
	test("a bot checks the nearest live hull along the same lane as its shot", function()
		local w, _, tank = field()
		local shooter = tank(1, 0, 0)
		local edge = (Config.Vehicles.Balanced.width + Config.Combat.shellHitRadius) / (2 * M)
		local ally = tank(1, edge, 10)
		local enemy = tank(2, 0, 5)
		local function first(distance)
			local _, hit = w.firstHull(shooter, V.zero, v(0, 0, 1), distance * M)
			return hit
		end
		assert(first(15) == enemy, "a nearer enemy stops the shot")
		enemy.alive = false
		assert(first(15) == ally, "a grazing hit on the ally blocks the lane")
		assert(first(5) == nil, "allies beyond the target do not block")
	end)
	test("only a spent bounce marks a ricochet hit and the launch stays fixed", function()
		for _, bounced in { false, true } do
			local w, shot, tank = field()
			local target = tank(2, 0, 0)
			local round = shot(1, -3, 50, "Ricochet")
			if bounced then
				round.bounces -= 1
			end
			w.step(0.075, true)
			assert(target.bounced == bounced and target.launch == at(-3, 0))
		end
	end)
	test("a new shot cannot hit a tank that crossed its lane before launch", function()
		local w, shot, tank = field()
		local target = tank(2, 0, 2.5)
		target.previousPosition = at(0, 2.2)
		local round = shot(1, -1, 50)
		round.fresh = true
		w.step(0.05, true)
		assert(target.hp == 100 and not round.fresh)
	end)
	test("opposing shots cross between frames, allies and shots separated by cover pass", function()
		for _, blocked in { false, true } do
			local w, shot, _, _, server = field()
			server.Tanks.visible = function()
				return not blocked
			end
			shot(1, -1, 50)
			shot(2, 1, -50)
			w.step(0.05, true)
			assert(#w.shots == (if blocked then 2 else 0))
		end
		local w, shot = field()
		shot(1, -1, 50)
		shot(1, 1, -50)
		w.step(0.05, true)
		assert(#w.shots == 2)
	end)
	test("earliest pair wins in either insertion order and expiry wins before crossing", function()
		for _, reverse in { true, false } do
			local w, shot = field()
			local far
			if reverse then
				far = shot(1, 4, 0)
			end
			shot(2, 0, 100)
			shot(1, 2, 0)
			if not reverse then
				far = shot(1, 4, 0)
			end
			w.step(0.05, true)
			assert(#w.shots == 1 and w.shots[1] == far)
		end
		local w, shot = field()
		shot(1, -1, 50).age = Config.Combat.projectileLifetime - 0.001
		local survivor = shot(2, 1, -50)
		w.step(0.05, true)
		assert(#w.shots == 1 and w.shots[1] == survivor)
	end)
	test(
		"interception gives each side one opposing standard hit and leaves nearby mines alone",
		function()
			local w, shot, tank, mine = field()
			local a, b = shot(1, -1, 50), shot(2, 1, -50)
			local x, y = tank(1, 0, 2.8), tank(2, 0, -2.8)
			mine(1.8, a.owner)
			w.step(0.05, true)
			assert(#w.shots == 0 and x.credit == b.owner and y.credit == a.owner)
			assert(x.hp == 60 and y.hp == 60 and x.cause == "Interception" and #w.mines == 1)
		end
	)
	test("a piercing pair survives separation but a hull stops a piercing shot", function()
		local w, shot, tank = field()
		local a = shot(1, -0.5, 10, "Piercing")
		shot(2, 0.5, -10, "Piercing")
		w.step(0.05, true)
		w.step(0.016, true)
		assert(#w.shots == 2 and a.pierce == 0)
		w.clear()
		local t = tank(2, 0, 0)
		shot(1, -2, 40, "Piercing")
		w.step(0.05, true)
		assert(t.hp == 60 and #w.shots == 0)
	end)
	test("a returning ricochet stops harmlessly on the shooter", function()
		local w, shot, tank = field()
		local t = tank(1, 0, 0)
		local s = shot(1, -2, 40, "Ricochet")
		s.owner = t
		s.ignoreOwner = false
		w.step(0.05, true)
		assert(t.hp == 100 and #w.shots == 0)
	end)
	test("an unarmed mine and its neighbor chain once for the shooter and original life", function()
		local w, shot, tank, mine = field()
		local t = tank(2, 0, 3)
		local s = shot(1, -1, 50)
		mine(0, t)
		mine(4, t)
		w.step(0.05, true)
		assert(#w.mines == 0 and #w.shots == 0 and t.credit == s.owner and t.life == 7)
		near(t.hp, 100 - 10 * (1 - 3 / 5.7) - 2.5)
	end)
	test(
		"moving hull enters a lane mid-frame and the shell allowance applies on both sides",
		function()
			local stats = Config.Vehicles.Balanced
			local h = at(0, 1).Unit
			near(Contacts.hull(at(-3, 0), at(100, 0), h, stats, 0.05), (3 - 1.155) / 100)
			assert(not Contacts.hull(at(1.16, 0), at(0, 1), h, stats, 0.05))
			assert(Contacts.hull(at(-1.15, 0), at(0, 1), h, stats, 0.05) == 0)
			local w, shot, tank = field()
			local target = tank(2, 0, 3)
			target.previousPosition = at(0, -3)
			shot(1, -2, 80)
			w.step(0.05, true)
			assert(target.hp == 60)
		end
	)
	test("laser checks are inbound only and honor the remaining recharge", function()
		near(Contacts.laser(at(2, 0), at(-10, 0), 0.02, 0.05), 0.02)
		assert(not Contacts.laser(at(2, 0), at(10, 0), 0, 0.05))
		assert(not Contacts.laser(at(2, 0), at(-10, 0), 0.06, 0.05))
	end)
	test("blast impulse respects chassis mass, direction and zero separation", function()
		near(Contacts.push(at(1, 0), 0.5, Config.Vehicles.Heavy.mass).X / M, 1.8)
		near(Contacts.push(at(0.05, 0), 1, Config.Vehicles.Scout.mass).X / M, 4.5)
		near(Contacts.push(V.zero, 1, 1).Magnitude, 0)
	end)
	test("thrust reaches the speed cap even when the frame straddles the last tick", function()
		local base = Config.Weapons.Rocket.speed
		local velocity = v(0, 0, base)
		for _ = 1, 34 do
			velocity = Contacts.accelerate(velocity, 0.03)
		end
		near(velocity.Z, base * Config.Combat.rocketTopSpeedMultiplier)
	end)
	test(
		"the hull knocks down thin cover only when driving into it, with mass-dependent drag",
		function()
			local ram = shared("Ramming")
			local stats = Config.Vehicles.Balanced
			local fwd = v(0, 0, 1)
			assert(ram.meets(at(0, 2.5), 0.2 * M, fwd, at(0, 5), stats))
			assert(not ram.meets(at(0, 2.5), 0.2 * M, fwd, at(0, -5), stats))
			assert(not ram.meets(at(0, 2.2), 0.2 * M, fwd, V.zero, stats))
			assert(not ram.meets(at(2, 2.2), 0.2 * M, fwd, at(0, 5), stats))
			assert(ram.meets(at(0, 2.2), 0.2 * M, fwd, V.zero, stats, 5 * M))
			assert(not ram.meets(at(0, 2.2), 0.2 * M, fwd, V.zero, stats, -5 * M))
			assert(not ram.meets(at(0, 2.5), 0.2 * M, fwd, V.zero, stats, 5 * M))
			near(ram.kept(1, 2), 0.64)
			near(ram.kept(2.5, 1), 0.92)
			local maps = shared("Layout").maps
			local trees, posts = 0, 0
			for _, c in maps.Neighborhood.cover do
				if c.ramRadius and c.kind == "Tree" then
					trees += 1
				end
				if c.ramRadius and c.kind == "Concrete" then
					posts += 1
				end
			end
			assert(trees > 0 and posts > 0)
			for _, c in maps.Village.cover do
				assert(not c.ramRadius)
			end
		end
	)
end
