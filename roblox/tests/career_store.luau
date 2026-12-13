--!nocheck
-- Drive the real server adapter with queued callbacks instead of a clock or live data.
local fs = require("@lune/fs")
local luau = require("@lune/luau")

return function(test, shared, root)
	test(
		"career loading, lost save responses, reconnects and shutdown preserve the player's rewards",
		function()
			local added, removing, shutdown
			local players = {
				GetPlayers = function()
					return {}
				end,
				PlayerAdded = {
					Connect = function(_, fn)
						added = fn
					end,
				},
				PlayerRemoving = {
					Connect = function(_, fn)
						removing = fn
					end,
				},
			}
			local function player()
				return {
					UserId = 77,
					GetJoinData = function()
						return {}
					end,
					SetAttribute = function(self, key, value)
						self[key] = value
					end,
					GetAttributeChangedSignal = function()
						return { Connect = function() end }
					end,
				}
			end
			local data = { points = 75, finish = "Solar", changed = 1 }
			local indexed = {}
			local attempts, ids = 0, 0
			local store = {
				GetAsync = function(_, key)
					assert(key == "player-77")
					return data
				end,
				UpdateAsync = function(_, key, fn)
					assert(key == "player-77")
					attempts += 1
					data = fn(data)
					if attempts == 1 then
						error("saved but response lost")
					end
					return data
				end,
			}
			local services = {
				Players = players,
				HttpService = {
					GenerateGUID = function()
						ids += 1
						return "visit-" .. ids
					end,
				},
				DataStoreService = {
					GetDataStore = function()
						return store
					end,
				},
				RunService = {
					IsStudio = function()
						return false
					end,
				},
				ReplicatedStorage = {
					WaitForChild = function()
						return { Career = shared("Career"), DailyGoals = shared("DailyGoals") }
					end,
				},
			}
			local pending = {}
			local function runDelayed()
				local delayed = pending
				pending = {}
				for _, fn in delayed do
					fn()
				end
			end
			local career = luau.load(fs.readFile(root .. "/src/server/CareerStore.luau"), {
				environment = {
					script = {
						Parent = {
							Leaderboards = {
								index = function(id, profile)
									assert(id == 77)
									table.insert(indexed, profile.points)
								end,
								busy = function()
									return false
								end,
							},
						},
					},
					game = {
						PlaceId = 42,
						GetService = function(_, name)
							return services[name]
						end,
						BindToClose = function(_, fn)
							shutdown = fn
						end,
					},
					require = function(item)
						return item
					end,
					DateTime = {
						now = function()
							return { UnixTimestampMillis = 10 }
						end,
					},
					task = {
						spawn = function(fn, ...)
							fn(...)
						end,
						delay = function(_, fn, ...)
							local args = { ... }
							table.insert(pending, function()
								fn(unpack(args))
							end)
						end,
						wait = function()
							assert(attempts < 5, "unbounded retry")
						end,
					},
				},
			})()
			career.init(function() end)
			local first = player()
			added(first)
			assert(first.CareerPoints == 75 and first.CareerFinish == "Solar")
			assert(first.CareerPaint == "Stock" and first.CareerFlag == "Stock")
			career.equip(first, "Mint", "Paint")
			career.equip(first, "Lava", "Paint")
			career.equip(first, "Wave", {})
			career.equip(first, "Mint")
			assert(first.CareerFinish == "Solar" and #pending == 0)
			assert(not first.FirstKO and career.knockout(first))
			assert(first.FirstKO and not career.knockout(first))
			career.equip(first, "Arctic", "Paint")
			career.equip(first, "Wave", "Flag")
			assert(
				not career.award(first, 25, "Team", { kills = 7, damage = 900, bestLife = 3 }, 3)
			)
			assert(first.BestKOs == 7 and first.BestStreak == 3 and #indexed == 1)
			career.equip(first, "Mint")
			assert(first.CareerPoints == 105 and #pending == 1)
			removing(first)
			runDelayed()
			assert(attempts == 2 and data.points == 105 and data.finish == "Mint")
			local second = player()
			added(second)
			assert(second.FirstKO and not career.knockout(second))
			assert(second.CareerPoints == 105 and second.CareerFinish == "Mint")
			assert(second.CareerPaint == "Arctic" and second.CareerFlag == "Wave")
			career.equip(second, "Stock", "Paint")
			assert(second.BestKOs == 7 and second.BestDamage == 900)
			local prior =
				career.award(second, 40, "Team", { kills = 5, damage = 950, bestLife = 4 }, 3)
			assert(prior.kills == 7 and prior.bestLife == 3)
			assert(second.BestKOs == 7 and second.BestStreak == 4)
			assert(not career.award(second, 0, "Team", { kills = 100 }, 4))
			assert(second.DailyDay == 3 and second.Daily1 == 1 and second.Daily2 == 0)
			assert(second.BestKOs == 7)
			career.equip(second, "Stock")
			shutdown()
			runDelayed()
			assert(data.gear.Paint.id == "Stock" and data.gear.Flag.id == "Wave")
			assert(data.bests.Team.kills == 7 and data.bests.Team.damage == 950)
			assert(table.concat(indexed, ",") == "75,105,105,145")
			assert(data.points == 145 and data.finish == "Stock" and attempts == 3)

			local transfer = player()
			transfer.GetJoinData = function()
				return { SourcePlaceId = 42 }
			end
			data = { points = 75 }
			added(transfer)
			assert(transfer.CareerPoints == 75 and #pending == 1)
			-- The prior server finishes saving after the initial load.
			data = {
				points = 100,
				finish = "Mint",
				changed = 8,
				firstKO = true,
				daily = { ["3"] = { played = 1 } },
			}
			career.equip(transfer, "Arctic", "Paint")
			career.award(transfer, 5, "Team", { kills = 2 }, 3)
			runDelayed()
			assert(transfer.CareerPoints == 105 and transfer.FirstKO)
			assert(transfer.CareerFinish == "Mint" and transfer.CareerPaint == "Arctic")
			assert(data.points == 105 and attempts == 4)
			removing(transfer)
			local gone = player()
			gone.GetJoinData = transfer.GetJoinData
			added(gone)
			removing(gone)
			runDelayed()
			assert(attempts == 4, "refresh after leaving")
		end
	)
end
