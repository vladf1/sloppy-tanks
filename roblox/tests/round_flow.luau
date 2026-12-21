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
		local worldAttributes = { Level = "StressTest", ExtraLevels = true }
		local world = {
			GetServerTimeNow = function()
				return now
			end,
			GetAttribute = function(_, key)
				return worldAttributes[key]
			end,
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
		local notices = {}
		local notice = {}
		function notice:FireClient(recipient, message)
			assert(recipient and message.daily and message.day and message.value)
			table.insert(notices, { recipient, message.day, message.daily, message.value })
		end
		local function expectNotice(recipient, day, goal, value)
			local event =
				assert(table.remove(notices, 1), `missing daily notice {goal} on day {day}`)
			assert(
				event[1] == recipient and event[2] == day and event[3] == goal and event[4] == value
			)
		end
		local modules = {
			Net = {
				remote = function(name)
					return if name == "Notice" then notice else nil
				end,
			},
		}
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
			tank.bestLifeKills, tank.lifeStartedAt = 0, now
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
				os = { clock = world.GetServerTimeNow },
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
			return {
				UserId = id,
				DisplayName = "Tester",
				FindFirstChild = noop,
				GetAttribute = function(self, key)
					return self[key]
				end,
			}
		end
		local function ballot()
			return serde.decode("json", attributes.Ballot)
		end
		local a, b, c = player(10), player(20), player(30)
		match.init("Superstress")
		assert(match.mapId() == "Village", "retired map selected during bootstrap")
		assert(
			table.concat(ballot().maps, ",") == "Village,Harbor,Quarry,Neighborhood",
			"stale extra levels enabled"
		)
		table.clear(worldAttributes)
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
		assert(match.untimedOpening())
		match.join(b)
		assert(not match.untimedOpening(), "held back the outer houses during team voting")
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
		tanks.ofPlayer(a).lifeStartedAt = now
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
		assert(match.untimedOpening())
		local before = built
		assert(ready.suggested == "Quarry", "use the room’s current arena")
		match.vote(c, { id = ready.id, map = ready.suggested, view = "Classic", ready = true })
		assert(not match.untimedOpening())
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
		now += 26
		match.step(0)
		assert(match.phase() == "loading", "server cut off a recovering texture fetch")
		now += 6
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

		-- Progress is private and sampled on the clock, never on every kill.
		local driver, other = tanks.ofPlayer(a), tanks.ofPlayer(c)
		driver.participated = true
		driver.record.stats.pickups = 1
		other.record.stats.pickups = 2
		c.CareerStatus = "Saved"
		tanks.list[#tanks.list].kills = 5
		match.step(0.5)
		a.CareerStatus = "Loading"
		match.step(0.5)
		assert(#notices == 0, "unloaded, idle and bot seats must stay quiet")
		a.CareerStatus = "Saved"
		driver.kills = 1
		match.step(0.25)
		assert(#notices == 0)
		match.step(0.25)
		expectNotice(a, 0, 2, 1)
		driver.kills = 2
		match.step(0.5)
		expectNotice(a, 0, 3, 2)
		driver.record.stats.pickups, driver.kills = 4, 5
		match.step(0.5)
		expectNotice(a, 0, 2, 2)
		expectNotice(a, 0, 3, 3)
		c.DailyDay, c.Daily2, c.Daily3 = 0, 2, 2
		other.kills = 3
		match.step(0.5)
		expectNotice(c, 0, 3, 3)
		assert(#notices == 0, "already paid pickup goal or repeated progress")
		leave(a)
		a = player(10)
		a.CareerStatus = "Saved"
		match.join(a)
		driver = tanks.ofPlayer(a)
		driver.record.stats.pickups, driver.kills = 2, 3
		for _ = 1, 12 do
			match.step(0.5)
		end
		assert(#notices == 0, "reconnect repeated a notice in the same round")

		-- After midnight use the whole round against the new pair, including
		-- the current life and an earlier one that ended before sampling.
		local secondsPerDay = modules.DailyGoals.SECONDS
		now = secondsPerDay
		a.DailyDay, a.Daily2, a.Daily3 = 0, 5, 100
		driver.record.stats.coverDestroyed = 3
		driver.alive, driver.lifeStartedAt = true, now - 45.8
		match.step(0.5)
		expectNotice(a, 1, 2, 3)
		expectNotice(a, 1, 3, 45)
		driver.alive, driver.longestLife = false, 95
		driver.record.stats.coverDestroyed = 4
		match.step(0.5)
		expectNotice(a, 1, 2, 4)
		expectNotice(a, 1, 3, 90)
		now = 2 * secondsPerDay
		driver.damageDealt, driver.bestLifeKills = 74.49, 1
		match.step(0.5)
		expectNotice(a, 2, 3, 1)
		driver.damageDealt = 74.5
		match.step(0.5)
		expectNotice(a, 2, 2, 75)
		driver.damageDealt, driver.bestLifeKills = 149.5, 2
		match.step(0.5)
		expectNotice(a, 2, 2, 150)
		expectNotice(a, 2, 3, 2)
		assert(a.DailyDay == 0 and not a.earned, "notices must not award progress")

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
		local hunter = tanks.ofPlayer(c)
		hunter.record.ace = "Hunt"
		hunter.participated = true
		tanks.onKill(tanks.list[#tanks.list], hunter)
		match.step(modules.Config.Match.roundTime)
		local result = serde.decode("json", attributes.Results)
		assert(result.scores[1] == 1, "the hunt adds no team score")
		local row = result.rows[1]
		assert(row.userId == c.UserId and row.ace == "Hunt")
		assert(row.earned == 50 and row.daily == 5 and c.earned == 45, "ace and daily stack once")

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
		-- An interruption can send pauseSolo directly after readySolo, before
		-- the first Heartbeat could spawn anyone. Freeze the real lineup.
		do
			local spawned = 0
			for _, tank in tanks.list do
				tank.respawnAt = now
			end
			function tanks.spawn(tank)
				assert(tank.openingSlot ~= nil and tank.respawnAt and not tank.alive)
				tank.alive, tank.openingSlot, tank.respawnAt = true, nil, nil
				spawned += 1
			end
			function tanks.setPaused()
				assert(spawned == #tanks.list, "Solo froze before its opening tanks spawned")
			end
			server.FallenPieces.setPaused = noop
			match.controlSolo(a, "pauseSolo", true)
			match.deploy()
			match.controlSolo(b, "pauseSolo", true)
			assert(spawned == 0 and not match.paused(), "ordinary deployment spawned early")
			match.controlSolo(a, "pauseSolo", true)
			assert(match.paused() and tanks.ofPlayer(a).alive)
			assert(attributes.Enemies == modules.Config.Solo.activeEnemies)
			assert(attributes.TimeLeft == modules.Config.Solo.time)
			match.controlSolo(a, "pauseSolo", true)
			match.controlSolo(a, "pauseSolo", false)
			assert(not match.paused() and attributes.TimeLeft == modules.Config.Solo.time)
			-- Defeated bots must still wait for the normal reinforcement path.
			local bot = tanks.list[#tanks.list]
			bot.alive = false
			match.controlSolo(a, "pauseSolo", true)
			assert(not bot.alive and attributes.Enemies == modules.Config.Solo.activeEnemies - 1)
			match.controlSolo(a, "pauseSolo", false)
		end
		match.startSolo(a, "Balanced", "Harbor", "Normal", "Classic")
		assert(openingMeshes == 2, "a warm replay still replicates fresh meshes")
		assert(built == before + 2, "Solo replay must reset the map")
		dressed = false
		match.startSolo(a, "Balanced", "Quarry", "Normal", "Classic")
		assert(not openingMeshes and onDressed, "a new Solo map waits for scenery")
		dressed = true
		onDressed()
		assert(openingMeshes == 2, "count visible meshes after dressing a new Solo map")
		now = 3 * secondsPerDay
		match.deploy()
		driver = tanks.ofPlayer(a)
		driver.participated, driver.longestLife = true, 500
		match.step(44.5)
		assert(#notices == 0, "Solo must use elapsed simulation time")
		match.step(0.5)
		expectNotice(a, 3, 3, 45)
		match.step(45)
		expectNotice(a, 3, 3, 90)
		match.startSolo(a, "Balanced", "Quarry", "Normal", "Classic")
		match.deploy()
		tanks.ofPlayer(a).participated = true
		match.step(45)
		expectNotice(a, 3, 3, 45)
		assert(#notices == 0, "unexpected notice after replay")

		-- A second crate can land long before the Solo minimum. A green
		-- completion should wait, while halfway progress still appears.
		now = 6 * secondsPerDay
		match.startSolo(a, "Balanced", "Quarry", "Normal", "Classic")
		match.deploy()
		driver = tanks.ofPlayer(a)
		driver.participated, driver.record.stats.pickups = true, 1
		match.step(5)
		expectNotice(a, 6, 2, 1)
		driver.record.stats.pickups = 2
		match.step(0.5)
		match.controlSolo(a, "pauseSolo", true)
		assert(match.paused())
		-- Main suppresses Match.step while paused. Only wall time advances.
		now += 70
		match.controlSolo(a, "pauseSolo", false)
		match.step(54)
		assert(#notices == 0, "completed before the Solo minimum")
		match.step(0.5)
		expectNotice(a, 6, 2, 2)
		match.step(1)
		assert(#notices == 0, "duplicate completion")
		modules.Config.SoloActive = false
	end)
end
