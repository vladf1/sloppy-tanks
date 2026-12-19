--!nocheck
-- Run the server match against an in-memory clock and seats. Only the engine
-- objects and physical arena are stand-ins. Votes, teams and deadlines are real.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local serde = require("@lune/serde")

return function(test, shared, root)
	test("team rounds survive concurrent arrivals, late joins and an empty room", function()
		local now, built = 0, 0
		local function noop() end
		local attributes = {}
		local world = {
			GetServerTimeNow = function()
				return now
			end,
			GetAttribute = noop,
		}
		local state = {
			GetAttribute = function(_, key)
				return attributes[key]
			end,
			SetAttribute = function(_, key, value)
				attributes[key] = value
			end,
		}
		local leave
		local players = {
			PlayerAdded = { Connect = noop },
			PlayerRemoving = {
				Connect = function(_, f)
					leave = f
				end,
			},
			GetPlayers = function()
				return {}
			end,
		}
		local modules = { Net = { remote = noop } }
		for _, name in
			{
				"RoundAwards",
				"Career",
				"DailyGoals",
				"BattleReport",
				"BotRules",
				"RoundVote",
				"Config",
				"Layout",
			}
		do
			modules[name] = shared(name)
		end
		local services = {
			Players = players,
			Teams = {
				FindFirstChild = function(_, name)
					return name
				end,
			},
			ReplicatedStorage = {
				WaitForChild = function()
					return modules
				end,
			},
			HttpService = {
				JSONEncode = function(_, value)
					return serde.encode("json", value)
				end,
			},
		}
		local tanks = { list = {}, resetAll = noop }
		local serial = 0
		function tanks.create(tank)
			serial += 1
			tank.id = serial
			tank.kills, tank.deaths, tank.damageDealt, tank.longestLife = 0, 0, 0, 0
			tank.record = shared("CombatRecord").new()
			table.insert(tanks.list, tank)
			return tank
		end
		function tanks.ofPlayer(player)
			for _, tank in tanks.list do
				if tank.player == player then
					return tank
				end
			end
		end
		function tanks.remove(tank)
			table.remove(tanks.list, table.find(tanks.list, tank))
		end
		local dressed = false
		local openingMeshes, onDressed, teamLaunch
		local function mesh(transparency)
			return {
				Transparency = transparency,
				IsA = function(_, class)
					return class == "MeshPart"
				end,
			}
		end
		local server = {
			CareerStore = {
				award = function(player, amount, mode, stats, day)
					assert(day == modules.DailyGoals.day(now))
					player.mode, player.stats = mode, stats
					if amount > 0 then
						player.previous = { kills = 1, damage = 25 }
					end
					player.earned = (player.earned or 0) + amount
					return player.previous, if amount > 0 then 5 else 0
				end,
			},
			Tanks = tanks,
			Levels = {
				GetChildren = function()
					return {}
				end,
			},
			Bots = {
				soloSeat = function(slot)
					return { vehicle = "Balanced", slot = slot }
				end,
				seat = function(team, bots, humans)
					return modules.BotRules.teamSeat(team, humans[team] + #bots, humans)
				end,
				attach = function(tank, seat)
					tank.brain = seat
				end,
			},
			Arena = {
				build = function()
					built += 1
					openingMeshes, onDressed, teamLaunch = nil, nil, nil
				end,
				step = noop,
				folder = {
					SetAttribute = function(_, key, value)
						if key == "OpeningMeshes" then
							openingMeshes = value
						elseif key == "TeamLaunch" then
							teamLaunch = value
						end
					end,
					GetAttribute = function(_, key)
						if key == "Dressed" then
							return dressed
						end
						return openingMeshes
					end,
					GetAttributeChangedSignal = function(_, key)
						assert(key == "Dressed")
						return {
							Once = function(_, callback)
								onDressed = callback
							end,
						}
					end,
					GetDescendants = function()
						assert(dressed, "counting before the arena is dressed")
						return { mesh(0), mesh(0.02), mesh(1) }
					end,
				},
			},
			Weapons = { clear = noop, forget = noop },
			MovableCover = { setPaused = noop },
			FallenPieces = { reset = noop },
			Pickups = { build = noop },
		}
		local makeMatch = luau.load(fs.readFile(root .. "/src/server/Match.luau"), {
			environment = {
				game = {
					GetService = function(_, name)
						return services[name]
					end,
				},
				workspace = world,
				Instance = {
					new = function()
						return state
					end,
				},
				require = function(module)
					return module
				end,
				script = { Parent = server },
			},
		})
		local match = makeMatch()
		local function player(id)
			return { UserId = id, DisplayName = "Tester", FindFirstChild = noop }
		end
		local function ballot()
			return serde.decode("json", attributes.Ballot)
		end
		local a, b, c = player(10), player(20), player(30)
		match.init()
		match.join(a)
		match.join(a)
		now = 60
		match.step(1)
		assert(not ballot().deadline and #ballot().voters == 1)
		match.vote(
			a,
			{ id = ballot().id, map = "Village", view = "Classic", vehicle = "Heavy", ready = true }
		)
		assert(tanks.ofPlayer(a).vehicle == "Heavy")
		assert(match.phase() == "voting" and match.awaitingDeployment() and built == 0)
		match.join(b)
		server.Arena.build(match.mapId())
		match.finishOpening()
		assert(match.phase() == "voting" and ballot().deadline, "early Play skipped a second voter")
		assert(a.Team ~= b.Team and #tanks.list == 12)
		local start = { id = ballot().id, map = "Harbor", view = "Cockpit", ready = true }
		match.vote(a, start)
		match.vote(b, { id = start.id, map = start.map, view = start.view, vehicle = "Humvee" })
		match.vote(a, { id = start.id - 1, map = start.map, vehicle = "Scout" })
		assert(tanks.ofPlayer(b).vehicle == "Balanced", "bot-only vehicle accepted")
		match.vote(b, { id = start.id, vehicle = "Scout" })
		assert(tanks.ofPlayer(b).vehicle == "Scout" and tanks.ofPlayer(a).vehicle == "Heavy")
		assert(match.phase() == "voting" and built == 1)
		now = ballot().deadline
		match.vote(b, { id = start.id, vehicle = "Heavy" })
		assert(tanks.ofPlayer(b).vehicle == "Scout", "accepted a late tank")
		match.step(0)
		assert(match.phase() == "loading" and built == 2)
		assert(not onDressed and not openingMeshes, "timed rounds need no client wait")
		match.step(0)
		assert(match.awaitingDeployment())
		dressed = true
		match.step(0)
		match.step(8)
		assert(match.phase() == "playing" and attributes.MapId == "Harbor")
		assert(
			tanks.ofPlayer(a).vehicle == "Heavy",
			"opening tank lost when voting or rebuilding the arena"
		)
		local left = attributes.TimeLeft
		match.join(c)
		match.vote(c, { id = start.id, map = "Village", view = "Classic", ready = true })
		assert(#tanks.list == 12 and tanks.ofPlayer(c).vehicle == "Balanced")
		assert(attributes.Camera == "Cockpit" and attributes.TimeLeft == left and built == 2)
		leave(c)
		assert(#tanks.list == 12 and not tanks.ofPlayer(c))
		tanks.ofPlayer(a).alive = true
		tanks.ofPlayer(a).lifeStartedAt = os.clock()
		match.chooseVehicle(a, "Scout")
		assert(tanks.ofPlayer(a).wantsVehicle == "Scout")
		tanks.ofPlayer(a).participated = true
		tanks.ofPlayer(a).damageDealt = 35.6
		tanks.onKill(tanks.ofPlayer(b), tanks.ofPlayer(a))
		match.step(left)
		assert(match.phase() == "over" and serde.decode("json", attributes.Results).winner == 1)
		assert(a.mode == "Team" and a.stats.damage == 36)
		for _, row in serde.decode("json", attributes.Results).rows do
			if row.userId == a.UserId then
				assert(row.records.damage and not row.records.kills)
				assert(row.earned == 45 and row.daily == 5 and string.find(row.reason, "25 PLAY"))
			else
				assert(not row.records)
			end
		end
		assert(a.earned == 40 and b.earned == 0 and not c.earned, "active winner only")
		now += modules.RoundVote.RESULT_SECONDS
		match.step(0)
		assert(
			not attributes.Results
				and #ballot().maps == 3
				and not table.find(ballot().maps, "Harbor")
		)
		local beforeTankChoice = attributes.Ballot
		match.vote(a, { id = ballot().id, vehicle = "Balanced" })
		match.vote(a, { id = start.id, vehicle = "Heavy" })
		assert(attributes.Ballot == beforeTankChoice, "tank changed the public vote")
		assert(not tanks.ofPlayer(a).wantsVehicle, "old respawn choice would override the ballot")
		now = ballot().deadline
		match.step(0)
		match.step(0)
		assert(tanks.ofPlayer(a).vehicle == "Balanced" and tanks.ofPlayer(b).vehicle == "Scout")
		assert(
			match.phase() == "playing"
				and attributes.MapId == "Quarry"
				and attributes.Camera == "Classic"
		)
		leave(a)
		leave(b)
		assert(ballot().opening and not ballot().deadline and #ballot().voters == 0)
		match.join(c)
		local ready = ballot()
		local before = built
		assert(ready.suggested == "Quarry", "use the room’s current arena")
		match.vote(c, { id = ready.id, map = ready.suggested, view = "Classic", ready = true })
		assert(
			match.phase() == "playing" and attributes.Camera == "Classic" and built == before,
			"Play rebuilt the arena"
		)
		leave(c)
		match.join(c)
		match.vote(c, { id = ballot().id, map = "Quarry", view = "Cockpit", ready = true })
		assert(match.phase() == "playing" and attributes.Camera == "Cockpit")
		-- A one-player alternate map must still be complete on the client.
		local function switchMap(map)
			leave(c)
			match.join(c)
			local id = ballot().id
			match.vote(c, { id = id, map = map, view = "Classic", ready = true })
			match.step(0)
			assert(match.phase() == "loading" and openingMeshes == 2 and teamLaunch == id)
			return id
		end
		local id = switchMap("Village")
		match.readyTeam(c, id - 1)
		match.readyTeam(a, id)
		match.step(0)
		assert(match.phase() == "loading", "accepted stale or other player's launch")
		match.readyTeam(c, id)
		match.step(0)
		assert(match.phase() == "playing")
		switchMap("Quarry")
		match.join(b)
		match.step(0)
		assert(match.phase() == "playing", "another driver waited on the first client")
		leave(b)
		switchMap("Village")
		now += 46
		match.step(0)
		assert(match.phase() == "loading", "client still fetching within its launch deadline")
		now += 20
		match.step(0)
		assert(match.phase() == "playing", "lost acknowledgement stalled the server")
		-- Four seats alternate blue/red. Both red players leave before
		-- the opening deadline, with the current arena already built.
		leave(c)
		local d = player(40)
		for _, user in { a, b, c, d } do
			match.join(user)
		end
		leave(b)
		leave(d)
		assert(a.Team == c.Team)
		local opening = ballot()
		match.vote(a, { id = opening.id, map = opening.suggested })
		before = built
		now = opening.deadline
		match.step(0)
		assert(built == before and match.phase() == "playing")
		assert(a.Team ~= c.Team, "opening countdown left both humans on one team")
		local blue = 0
		for _, tank in tanks.list do
			if tank.team == 1 then
				blue += 1
			end
		end
		assert(blue == 6 and #tanks.list == 12, "reassign bot seats after moving a player")

		-- A sole player can press Play exactly once before the first build,
		-- but an abandoned request must never deploy the next occupant.
		tanks.list = {}
		match = makeMatch()
		match.init()
		match.join(a)
		match.vote(a, { id = ballot().id, map = "Village", view = "Classic", ready = true })
		leave(a)
		match.join(c)
		match.finishOpening()
		assert(match.phase() == "voting", "stale early launch survived a departure")
		tanks.list = {}
		match = makeMatch()
		match.init()
		match.join(c)
		match.vote(
			c,
			{ id = ballot().id, map = "Village", view = "Cockpit", vehicle = "Scout", ready = true }
		)
		before = built
		match.deploy()
		match.step(10)
		assert(match.awaitingDeployment() and match.phase() == "voting")
		server.Arena.build(match.mapId())
		match.finishOpening()
		assert(
			match.phase() == "playing"
				and attributes.Camera == "Cockpit"
				and built == before + 1
				and tanks.ofPlayer(c).vehicle == "Scout"
		)
		assert(attributes.TimeLeft == modules.Config.Match.roundTime, "preparation used match time")

		tanks.list = {}
		match = makeMatch()
		match.init("Harbor")
		assert(match.mapId() == "Harbor")
		before = built
		server.Arena.build(match.mapId())
		match.finishOpening()
		match.startSolo(a, "Balanced", "Harbor", "Normal", "Cockpit")
		assert(
			built == before + 1 and attributes.Camera == "Cockpit",
			"Solo rebuilt the fresh arena"
		)
		assert(openingMeshes == 2)
		match.startSolo(a, "Balanced", "Harbor", "Normal", "Classic")
		assert(openingMeshes == 2, "a warm replay still replicates fresh meshes")
		assert(built == before + 2, "Solo replay must reset the map")
		dressed = false
		match.startSolo(a, "Balanced", "Quarry", "Normal", "Classic")
		assert(not openingMeshes and onDressed, "a new Solo map waits for scenery")
		dressed = true
		onDressed()
		assert(openingMeshes == 2, "count visible meshes after dressing a new Solo map")
		modules.Config.SoloActive = false
	end)
end
