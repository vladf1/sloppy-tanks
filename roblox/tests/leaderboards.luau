--!nocheck
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local serde = require("@lune/serde")

return function(test, _, root)
	local function harness(studio)
		local env = { now = 0, reads = 0, writes = 0, failures = 0, scores = {}, snapshots = {} }
		local tasks = {}
		function env.run()
			while #tasks > 0 do
				table.remove(tasks, 1)()
			end
		end
		local services = {
			Players = {
				GetPlayerByUserId = function()
					return nil
				end,
				GetPlayers = function()
					return {
						{
							UserId = -1,
							DisplayName = "Tester",
							GetAttribute = function(_, field)
								assert(field == "BestKOs")
								return 6
							end,
						},
					}
				end,
			},
			RunService = {
				IsStudio = function()
					return studio
				end,
			},
			HttpService = {
				JSONEncode = function(_, v)
					return serde.encode("json", v)
				end,
			},
			ReplicatedStorage = {
				SetAttribute = function(_, name, value)
					env.snapshots[name] = serde.decode("json", value)
				end,
			},
			UserService = {
				GetUserInfosByUserIdsAsync = function(_, ids)
					if env.noNames then
						error("lookup offline")
					end
					local users = {}
					for _, id in ids do
						table.insert(users, 1, { Id = id, DisplayName = "P" .. id })
					end
					return users
				end,
			},
			DataStoreService = {
				GetOrderedDataStore = function(_, name)
					assert(not studio)
					local scores = {}
					env.scores[name] = scores
					return {
						UpdateAsync = function(_, id, callback)
							env.writes += 1
							scores[id] = callback(scores[id]) or scores[id]
							if env.failures > 0 then
								env.failures -= 1
								error("reply lost")
							end
						end,
						GetSortedAsync = function(_, ascending, limit, minimum)
							env.reads += 1
							assert(not ascending and limit == 10 and minimum == 1)
							if env.offline then
								error("read offline")
							end
							local entries = {}
							for id, score in scores do
								table.insert(entries, { key = id, value = score })
							end
							table.sort(entries, function(a, b)
								return a.value > b.value
							end)
							while #entries > limit do
								table.remove(entries)
							end
							return {
								GetCurrentPage = function()
									return entries
								end,
							}
						end,
					}
				end,
			},
		}
		local boards = luau.load(fs.readFile(root .. "/src/server/Leaderboards.luau"), {
			environment = {
				game = {
					GetService = function(_, name)
						return services[name]
					end,
				},
				os = {
					clock = function()
						return env.now
					end,
				},
				task = {
					wait = function() end,
					spawn = function(fn, ...)
						local args = { ... }
						table.insert(tasks, function()
							fn(unpack(args))
						end)
					end,
				},
			},
		})()
		return boards, env
	end

	test(
		"only increasing saved totals reach global indexes, even after retries and late saves",
		function()
			local boards, env = harness(false)
			local profile = {
				points = 45,
				bests = {
					Team = { kills = 8, bestLife = 4 },
					["Solo|Quarry|Easy"] = { kills = 55 },
				},
			}
			local indexed = {}
			env.failures = 1
			boards.index(99, profile, indexed)
			assert(boards.busy())
			boards.index(99, profile, indexed)
			boards.index(-1, profile, {})
			env.run()
			assert(env.writes == 4 and not boards.busy())
			boards.index(99, { points = 20, bests = {} }, {})
			env.run()
			assert(env.scores.SloppyTanksPoints_v1["99"] == 45)
			assert(
				env.scores.SloppyTanksKOs_v1["99"] == 8
					and env.scores.SloppyTanksStreak_v1["99"] == 4
			)
		end
	)
	test(
		"top ten coalesces reads, refreshes on save and survives name and store outages",
		function()
			local boards, env = harness(false)
			for i = 1, 12 do
				env.scores.SloppyTanksPoints_v1[tostring(i)] = i * 10
			end
			boards.request("bad")
			boards.request({})
			boards.request("Points")
			boards.request("Points")
			env.run()
			local rows = env.snapshots.TopPoints.rows
			assert(
				env.reads == 1 and #rows == 10 and rows[1].name == "P12" and rows[10].score == 30
			)
			boards.index(1, { points = 130, bests = {} }, {})
			boards.request("Points")
			env.run()
			assert(
				env.reads == 1
					and env.snapshots.TopPoints.rows[1].userId == 1
					and #env.snapshots.TopPoints.rows == 10
			)
			env.now, env.offline = 61, true
			boards.request("Points")
			env.run()
			assert(env.snapshots.TopPoints.failed and #env.snapshots.TopPoints.rows == 10)
			env.now, env.offline, env.noNames = 72, false, true
			boards.request("Points")
			env.run()
			assert(
				not env.snapshots.TopPoints.failed and env.snapshots.TopPoints.rows[1].score == 130
			)
		end
	)
	test("Studio ranks only local profiles without opening live stores", function()
		local boards, env = harness(true)
		boards.index(1, { points = 130, bests = {} }, {})
		boards.request("KOs")
		env.run()
		assert(env.snapshots.TopKOs.studio and env.snapshots.TopKOs.rows[1].score == 6)
		assert(env.reads == 0 and env.writes == 0)
	end)
end
