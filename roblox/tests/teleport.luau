--!nocheck
-- Exercise Deployment with published place IDs, without sending anyone to Roblox.
local fs = require("@lune/fs")
local luau = require("@lune/luau")

return function(test, shared, root)
	test(
		"Solo creates distinct reservations, replays locally and leaves without a private ID",
		function()
			local transfers, round, ids = {}, 0, 0
			local function noop() end
			local event = { Connect = noop }
			local users = {
				PlayerRemoving = event,
				GetPlayers = function()
					return { 1 }
				end,
			}
			local services = {
				Players = users,
				RunService = {
					IsStudio = function()
						return false
					end,
				},
				TeleportService = {
					TeleportInitFailed = event,
					TeleportAsync = function(_, place, players, options)
						table.insert(
							transfers,
							{ place = place, player = players[1], options = options }
						)
					end,
				},
				HttpService = {
					GenerateGUID = function(_, braces)
						assert(not braces)
						ids += 1
						return "reservation-" .. ids
					end,
				},
			}
			local settings = { SoloActive = false }
			local modules = {
				Config = settings,
				DeploymentPlan = shared("DeploymentPlan"),
				Net = {
					remote = function()
						return { FireClient = noop }
					end,
				},
			}
			services.ReplicatedStorage = {
				WaitForChild = function()
					return modules
				end,
			}
			local match = {
				join = noop,
				deploy = noop,
				phase = function()
					return "over"
				end,
				startSolo = function(_, _, _, _, camera)
					assert(camera == "Cockpit", "lost Solo camera during transfer or replay")
					settings.SoloActive = true
					round += 1
					return round
				end,
			}
			local function room(id)
				return luau.load(fs.readFile(root .. "/src/server/Deployment.luau"), {
					environment = {
						game = {
							PlaceId = 42,
							PrivateServerId = id,
							PrivateServerOwnerId = 0,
							GetService = function(_, name)
								return services[name]
							end,
						},
						script = { Parent = { Match = match, Tanks = { ofPlayer = noop } } },
						require = function(value)
							return value
						end,
						Instance = {
							new = function(name)
								assert(name == "TeleportOptions")
								return {
									SetTeleportData = function(self, data)
										self.data = data
									end,
								}
							end,
						},
					},
				})()
			end
			local team = room("")
			assert(team.openingMap() == nil)
			local plan = {
				kind = "deploy",
				solo = true,
				mapId = "Harbor",
				difficulty = "Normal",
				camera = "Cockpit",
				vehicle = "Balanced",
			}
			for i = 1, 2 do
				local player = { Parent = users }
				team.request(player, { kind = "arrival" })
				team.request(player, plan)
				local trip = transfers[i]
				assert(
					trip.place == 42
						and trip.player == player
						and trip.options.ReservedServerId == "reservation-" .. i
				)
			end
			local first = transfers[1]
			local solo = room(first.options.ReservedServerId)
			local player = first.player
			player.GetJoinData = function()
				return { SourcePlaceId = 42, TeleportData = first.options.data }
			end
			users.GetPlayers = function()
				return { player }
			end
			assert(solo.openingMap() == "Harbor")
			local incoming = player.GetJoinData
			player.GetJoinData = function()
				return { SourcePlaceId = 99, TeleportData = first.options.data }
			end
			assert(solo.openingMap() == nil, "accepted another place's hint")
			player.GetJoinData = incoming
			solo.request(player, { kind = "arrival" })
			solo.request(player, { kind = "readySolo", round = 1 })
			solo.request(player, plan)
			solo.request(player, { kind = "readySolo", round = 2 })
			assert(round == 2 and #transfers == 2)
			solo.request(player, { kind = "deploy", solo = false, vehicle = "Balanced" })
			assert(#transfers == 3 and ids == 2 and transfers[3].options.ReservedServerId == nil)
		end
	)
end
