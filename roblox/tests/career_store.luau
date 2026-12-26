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
			assert(first.MusicVolume == 50, "new profile needs the default")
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
			assert(not career.knockout(transfer))
			local _, _, _, pendingPoints, pendingKO =
				career.award(transfer, 5, "Team", { kills = 2 }, 3)
			assert(not pendingPoints and not pendingKO, "unconfirmed bonus during transfer")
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
			-- On a Staying Power day, two minutes without a KO earns 20.
			-- The first KO on replay unlocks Solar even if the run is too short
			-- for round points, records or daily goals.
			local rules = shared("Career")
			local mode = rules.soloMode("Village", "Normal")
			data = {}
			local rookie = player()
			added(rookie)
			local play = rules.reward(true, false, 0, 121, false)
			career.award(rookie, play, mode, { longestLife = 121, kills = 0 }, 1)
			runDelayed()
			assert(rookie.CareerPoints == 20 and career.knockout(rookie))
			runDelayed()
			local short = rules.reward(true, false, 0, 30, false)
			local priorRun, extra, mastery, total, firstKO =
				career.award(rookie, short, mode, { longestLife = 30, kills = 1 }, 1)
			assert(not priorRun and extra == 0 and not mastery and short == 0)
			assert(firstKO and total == 25, "short replay lost the first-KO unlock")
			assert(data.points == 25 and data.bests[mode].kills == 0 and #pending == 0)
			assert(not select(5, career.award(rookie, 0, mode, nil, 1)), "repeated the unlock")
			removing(rookie)
			local returning = player()
			added(returning)
			assert(returning.FirstKO and not career.knockout(returning))
			assert(not select(5, career.award(returning, 0, mode, nil, 1)), "rejoined with a bonus")
			removing(returning)

			data = { points = 45, daily = { ["1"] = { played = 1 } } }
			local teammate = player()
			added(teammate)
			assert(career.knockout(teammate))
			local _, dailyPay, _, after, scored =
				career.award(teammate, 25, "Team", { kills = 1 }, 1)
			assert(scored and after == 75 and dailyPay == 0, "lost one of two milestones")
			removing(teammate)
			runDelayed()
			assert(data.points == 75)

			-- Delay both responses. A round can end while a profile loads, then
			-- another award can arrive before that round's write returns.
			local slow = player()
			data = {
				points = 100,
				daily = { ["3"] = { played = 1 } },
				music = { volume = 0, changed = 3 },
			}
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
			assert(slow.MusicVolume == nil, "default music before reading a saved mute")
			local _, unconfirmed, _, pendingTotal =
				career.award(slow, 10, "Team", { longestLife = 95 }, 3)
			assert(unconfirmed == 0 and slow.CareerPoints == 10 and pendingTotal == nil)
			runDelayed()
			assert(data.points == 100, "premature write before load")
			assert(slow.MusicVolume == nil, "an award exposed default music during load")
			assert(loadProfile() == "writing")
			assert(slow.MusicVolume == 0, "saved mute was lost")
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
			store.UpdateAsync = write
			local editing = player()
			local loadMusic = coroutine.wrap(added)
			assert(loadMusic(editing) == "reading")
			career.setMusic(editing, 50)
			assert(editing.MusicVolume == 50, "explicit default during load was ignored")
			loadMusic()
			assert(editing.MusicVolume == 50 and data.music.volume == 50)
			removing(editing)
			runDelayed()
			for _, known in { true, false } do
				data = { points = if known then 25 else 20, firstKO = known }
				local late = player()
				local load = coroutine.wrap(added)
				assert(load(late) == "reading" and not career.knockout(late))
				load()
				local _, _, _, post, fresh = career.award(late, 0, mode, nil, 1)
				assert(late.CareerPoints == 25 and (fresh == true) == not known)
				assert(post == (if known then nil else 25), "misattributed a late first KO")
				removing(late)
				runDelayed()
			end
			data = { points = 20 }
			local loading = player()
			local load = coroutine.wrap(added)
			assert(load(loading) == "reading" and not career.knockout(loading))
			local _, _, _, unknown, announced = career.award(loading, 0, mode, nil, 1)
			assert(not unknown and not announced, "announced an unverified first KO")
			load()
			assert(loading.CareerPoints == 25)
			assert(not select(5, career.award(loading, 0, mode, nil, 1)), "stale replay bonus")
			removing(loading)
		end
	)
end
