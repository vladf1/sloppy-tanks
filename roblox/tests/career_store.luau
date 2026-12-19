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
			local attempts, ids, waits = 0, 0, 0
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
						return {
							Career = shared("Career"),
							DailyGoals = shared("DailyGoals"),
							Catalog = shared("Catalog"),
							Layout = shared("Layout"),
						}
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
							waits += 1
							assert(waits <= 2, "unbounded retry")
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
			assert(first.CareerPoints == 80 and first.FirstKO and not career.knockout(first))
			career.equip(first, "Arctic", "Paint")
			career.equip(first, "Wave", "Flag")
			assert(
				not career.award(first, 25, "Team", { kills = 7, damage = 900, bestLife = 3 }, 3)
			)
			assert(first.BestKOs == 7 and first.BestStreak == 3 and #indexed == 1)
			career.equip(first, "Mint")
			assert(first.CareerPoints == 110 and #pending == 1)
			removing(first)
			runDelayed()
			assert(attempts == 2 and data.points == 110 and data.finish == "Mint")
			local second = player()
			added(second)
			assert(second.FirstKO and not career.knockout(second))
			assert(second.CareerPoints == 110 and second.CareerFinish == "Mint")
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
			assert(table.concat(indexed, ",") == "75,110,110,150")
			assert(data.points == 150 and data.finish == "Stock" and attempts == 3)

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

			data = {
				points = 25,
				bests = {
					["Solo|Harbor|Hard"] = { kills = 12, longestLife = 185 },
					["Solo|Village|Easy"] = { kills = 18, longestLife = 117 },
				},
			}
			local solo = player()
			added(solo)
			assert(solo.SoloKOs == 18 and solo.SoloTime == 185)
			assert(solo.SoloTime_Harbor_Hard == 185 and solo.SoloKOs_Harbor_Hard == 12)
			assert(not solo.SoloTime_Harbor_Easy and not solo.SoloKOs_Harbor_Easy)
			local priorSolo, daily =
				career.award(solo, 10, "Solo|Harbor|Hard", { longestLife = 130, kills = 14 }, 3)
			assert(priorSolo.longestLife == 185 and daily == 10)
			assert(solo.SoloTime_Harbor_Hard == 185 and solo.SoloKOs_Harbor_Hard == 14)
			assert(solo.SoloTime_Village_Easy == 117 and solo.SoloKOs_Village_Easy == 18)
			assert(solo.CareerPoints == 45)
			removing(solo)
			runDelayed()
			assert(data.points == 45 and data.bests["Solo|Harbor|Hard"].kills == 14)

			data = { points = 730 }
			local expert = player()
			local priorWrites = attempts
			added(expert)
			career.equip(expert, "Honor", "Paint")
			career.equip(expert, "Dust", "Trail")
			career.equip(expert, "Stars", "Flag")
			career.equip(expert, "Ace", "Paint")
			career.equip(expert, "Ember", "Flag")
			career.equip(expert, "Aurora", "Trail")
			assert(
				expert.CareerPaint == "Stock"
					and expert.CareerFlag == "Stock"
					and expert.CareerFinish == "Stock"
					and #pending == 0
			)
			local _, _, rewards, postPoints =
				career.award(expert, 25, "Team", { bestLife = 5, kills = 12 }, 3)
			assert(
				postPoints == expert.CareerPoints
					and shared("Career").serviceProgress(postPoints) == 2
			)
			assert(table.concat(rewards, ",") == "Paint,Flag")
			-- The round and one-tap equip share the ordinary save. The star
			-- doesn't need a separate write or automatically change the paint.
			assert(expert.CareerPaint == "Stock")
			career.equip(expert, "Honor", "Paint")
			runDelayed()
			assert(attempts == priorWrites + 1 and data.gear.Paint.id == "Honor")
			local _, _, twice = career.award(expert, 25, "Team", { bestLife = 6, kills = 14 }, 3)
			assert(not twice)
			local _, _, early =
				career.award(expert, 0, "Solo|Village|Easy", { longestLife = 190 }, 3)
			assert(not early)
			local _, _, trail =
				career.award(expert, 15, "Solo|Village|Easy", { longestLife = 180 }, 3)
			assert(trail[1] == "Trail")
			local _, _, otherMap =
				career.award(expert, 15, "Solo|Harbor|Easy", { longestLife = 182 }, 3)
			assert(not otherMap)
			local points = expert.CareerPoints
			career.equip(expert, "Ace", "Paint")
			career.equip(expert, "Ember", "Flag")
			career.equip(expert, "Aurora", "Trail")
			removing(expert)
			runDelayed()
			assert(
				data.finish == "Aurora"
					and data.gear.Paint.id == "Ace"
					and data.gear.Flag.id == "Ember"
			)
			assert(data.points == points)
			-- Delay both responses. A round can end while a profile loads, then
			-- another award can arrive before that round's write returns.
			local slow = player()
			data = { points = 100, daily = { ["3"] = { played = 1 } } }
			local read, write = store.GetAsync, store.UpdateAsync
			store.GetAsync = function(...)
				local result = read(...)
				coroutine.yield("reading")
				return result
			end
			store.UpdateAsync = function(...)
				local result = write(...)
				coroutine.yield("writing")
				return result
			end
			local loadProfile = coroutine.wrap(added)
			assert(loadProfile(slow) == "reading")
			local _, unconfirmed, _, pendingTotal =
				career.award(slow, 10, "Team", { longestLife = 95 }, 3)
			assert(unconfirmed == 0 and slow.CareerPoints == 10 and pendingTotal == nil)
			runDelayed()
			assert(data.points == 100, "premature write before load")
			assert(loadProfile() == "writing")
			assert(slow.CareerPoints == 115 and data.points == 115, "repaid the saved goal")
			assert(career.knockout(slow) and slow.CareerPoints == 120)
			local _, bonus = career.award(slow, 20, "Team", { pickups = 2 }, 3)
			assert(bonus == 5 and slow.CareerPoints == 145 and #pending == 0)
			assert(loadProfile() == "writing")
			assert(slow.CareerPoints == 145, "first response erased a pending bonus")
			assert(data.points == 145 and data.daily["3"].pickups == 2)
			loadProfile()
			assert(slow.CareerStatus == "Saved" and slow.CareerPoints == 145)
			assert(slow.Daily1 == 1 and slow.Daily2 == 2 and slow.Daily3 == 90)
			removing(slow)
		end
	)
end
