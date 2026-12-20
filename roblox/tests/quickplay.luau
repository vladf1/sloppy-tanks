--!nocheck
-- Run the hangar's actual Play callback, pausing on its local asset wait.
local fs = require("@lune/fs")
local luau = require("@lune/luau")

return function(test, shared, root)
	local Vote = shared("RoundVote")
	local function hangar()
		local ballot = Vote.new(1, { "Village", "Harbor" }, nil, 0)
		Vote.join(ballot, 1, 0)
		local run = { ballot = ballot, commands = {}, sounds = {}, ready = false }
		local loading = {
			show = function(name, _, back)
				assert(name == "PreparingField" and not run.visible)
				run.visible, run.back = true, back
				return {
					close = function()
						run.visible = false
					end,
				}
			end,
		}
		local command = {
			FireServer = function(_, payload)
				table.insert(run.commands, payload)
			end,
		}
		local store = {
			WaitForChild = function()
				return {
					RoundVote = Vote,
					Net = {
						remote = function()
							return command
						end,
					},
				}
			end,
			GetAttribute = function()
				return false
			end,
			FindFirstChild = function()
				return {
					GetAttribute = function()
						return run.ballot
					end,
				}
			end,
		}
		local services = {
			Players = { LocalPlayer = { UserId = 1 } },
			ReplicatedStorage = store,
			ReplicatedFirst = { SloppyTanks = { LoadingView = loading } },
			HttpService = {
				JSONDecode = function(_, raw)
					return raw
				end,
			},
		}
		local client = {
			HudKit = {},
			HudStart = {
				build = function(_, _, _, _, _, _, play)
					run.play = play
					return {}
				end,
			},
			Sounds = {
				play = function(id)
					table.insert(run.sounds, id)
				end,
			},
			OpeningAssets = {
				ready = function()
					return run.ready
				end,
				waitForField = function(_, cancelled)
					assert(not cancelled())
					coroutine.yield()
					return not cancelled()
				end,
			},
		}
		services.GetService = function(self, name)
			return self[name]
		end
		local hud = luau.load(fs.readFile(root .. "/src/client/HudVote.luau"), {
			environment = {
				script = { Parent = client },
				game = services,
				workspace = {
					GetServerTimeNow = function()
						return 5
					end,
				},
				require = function(module)
					return module
				end,
			},
		})()
		local draft = { map = "Village", camera = "Cockpit", teamTank = "Heavy" }
		hud.build({}, ballot, true, nil, "Balanced", 1, false, draft, {
			onTeam = function(id)
				run.chosen = id
			end,
		})
		run.hud, run.loading = hud, loading
		return run
	end

	test("back to hangar retains the draft and sends nothing until the next Play", function()
		local run = hangar()
		local launch = coroutine.wrap(run.play)
		launch()
		assert(run.visible and run.back, "Quick Play needs a way back")
		run.back()
		run.ready = true -- warmup finishes on the very same frame
		run.play()
		launch()
		assert(not run.visible and not run.loading.launching and not run.chosen)
		assert(#run.commands == 0 and #run.sounds == 0)
		run.play()
		assert(#run.commands == 1 and #run.sounds == 1 and run.sounds[1] == "deploy")
		local vote = run.commands[1]
		assert(vote.ready and vote.vehicle == "Heavy" and run.chosen == "Heavy")
		assert(vote.map == "Village" and vote.view == "Cockpit")
	end)
	test("a new voter during Play receives a silent vote without skipping the deadline", function()
		local run = hangar()
		local launch = coroutine.wrap(run.play)
		launch()
		Vote.join(run.ballot, 2, 1)
		launch()
		assert(not run.visible and not run.loading.launching and #run.sounds == 0)
		assert(#run.commands == 1 and not run.commands[1].ready)
		assert(run.commands[1].vehicle == "Heavy" and run.commands[1].view == "Cockpit")
	end)
	test("a ballot wait outside the hangar has no Back and ignores a lost ballot", function()
		local run = hangar()
		local launch = coroutine.wrap(run.hud.send)
		launch(run.ballot, "Village", "Classic", true)
		assert(run.visible and not run.back)
		run.ballot = nil
		assert(launch() == false and not run.visible)
		assert(#run.commands == 0 and #run.sounds == 0)
	end)
end
