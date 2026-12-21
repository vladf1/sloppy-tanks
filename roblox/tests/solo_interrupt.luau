--!nocheck
-- Stop the real Solo launch between replication, readySolo and the server reply.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test, root)
	local function run(interrupt)
		local function noop() end
		local function signal()
			return {
				Connect = function(self, fn)
					self.fire = fn
				end,
			}
		end
		local input = { WindowFocused = signal(), WindowFocusReleased = signal() }
		local gui = { MenuOpened = signal(), MenuIsOpen = interrupt == "menu" }
		local function get(self, key)
			return self[key]
		end
		local commands = {}
		local command = {
			FireServer = function(_, message)
				table.insert(
					commands,
					if message.kind == "readySolo"
						then "ready"
						elseif message.paused then "pause"
						else "resume"
				)
			end,
		}
		local shared = {
			Config = { OpeningSeconds = 60 },
			GameData = { feedback = {} },
			Net = {
				remote = function()
					return command
				end,
			},
		}
		local match = { Solo = false, Phase = "loading", GetAttribute = get }
		local services = {
			GetService = get,
			UserInputService = input,
			GuiService = gui,
			Players = {},
			ReplicatedStorage = {
				Match = match,
				WaitForChild = get,
				FindFirstChild = get,
				Shared = shared,
			},
			ReplicatedFirst = {
				WaitForChild = get,
				SloppyTanks = { WaitForChild = get, LoadingView = {} },
			},
		}
		local arena = { Parent = true, SoloRound = 2, Dressed = true, GetAttribute = get }
		local modules = {
			HudKit = {},
			HudFeed = {},
			HudCoach = { startSolo = noop },
			HudTransfer = {
				show = function()
					return { say = noop, advance = noop, close = noop, abandoning = noop }
				end,
			},
			OpeningAssets = {
				waitForSoloField = function(_, cancelled)
					coroutine.yield()
					return not cancelled()
				end,
			},
		}
		-- Supply only the sheet's pause/resume behavior in place of GUI drawing.
		local source = fs.readFile(root .. "/src/client/Hud.luau"):gsub(
			"return Hud%s*$",
			[[
			local visible = false
			garage = { close = noop, isOpen = noop }
			rounds = { Visible = false, ClearAllChildren = noop, FindFirstChild = noop }
			report = { frame = { Visible = false }, hide = noop }
			battle = {
				open = function()
					assert(ReplicatedStorage.Match.Solo and not visible)
					pauseSolo(true)
					visible = true
				end,
				isOpen = function() return visible end,
				close = function() visible = false; pauseSolo(false) end,
			}
			bindInterruptions()
			return Hud, deployment, finishSoloLaunch, battle
		]]
		)
		local retry
		local hud, deployment, finish, sheet = luau.load(source, {
			environment = {
				game = services,
				Enum = r.Enum,
				Vector2 = r.Vector2,
				noop = noop,
				script = { Parent = modules },
				workspace = { Arena = arena, FindFirstChild = get },
				require = function(module)
					return module
				end,
				task = {
					spawn = function(fn)
						fn()
					end,
					delay = function(_, fn)
						assert(not retry)
						retry = fn
					end,
				},
			},
		})()
		local plan = { solo = true, vehicle = "Heavy", mapId = "Harbor", difficulty = "Easy" }
		if interrupt == "background" then
			input.WindowFocusReleased.fire()
		end
		local prepare = coroutine.wrap(deployment)
		deployment("transferring", nil)
		prepare("preparing", 2, plan)
		deployment("transferring", "connecting")
		assert(hud.menuOpen() and not next(commands))
		if interrupt == "error" then
			gui.MenuOpened.fire()
			deployment("error", "Failed")
			prepare()
			assert(not hud.menuOpen() and not next(commands), "failed launch kept the input lock")
			prepare = coroutine.wrap(deployment)
			prepare("preparing", 2, plan)
			interrupt = nil
		elseif interrupt == "loading" or interrupt == "throttled" then
			gui.MenuOpened.fire()
			input.WindowFocusReleased.fire()
			input.WindowFocused.fire()
		end
		prepare()
		if interrupt == "ready" then
			input.WindowFocusReleased.fire()
			gui.MenuOpened.fire()
		end
		if interrupt == "menu" then
			match.Phase, match.Solo = "playing", true
			match.Paused = true
			finish(match)
			assert(not sheet.isOpen(), "opened over the pending server reply")
		end
		deployment("started", plan)
		if interrupt == "started" then
			input.WindowFocusReleased.fire()
		end
		assert(table.concat(commands, ",") == (if interrupt then "ready,pause" else "ready"))
		if interrupt == "menu" then
			assert(sheet.isOpen(), "early Solo replication lost the pause")
		elseif interrupt then
			assert(hud.menuOpen() and not sheet.isOpen(), "leaked input before Solo replicated")
		end
		match.Phase, match.Solo = "playing", true
		finish(match)
		if interrupt then
			assert(hud.menuOpen() and sheet.isOpen())
			hud.interrupt()
			if interrupt == "throttled" then
				retry()
				sheet.close()
				assert(table.concat(commands, ",") == "ready,pause,pause,resume")
			else
				if interrupt == "menu" then
					assert(not retry, "acknowledged pause queued a retry")
				elseif interrupt == "loading" then
					match.Paused = true
					retry()
				end
				sheet.close()
				if interrupt ~= "loading" and retry then
					retry()
				end
				assert(table.concat(commands, ",") == "ready,pause,resume")
			end
		else
			assert(#commands == 1 and not sheet.isOpen())
		end
		assert(not hud.menuOpen())
	end
	test(
		"Solo interruptions pause through loading, acknowledgement and late replication",
		function()
			for _, when in { "background", "menu", "loading", "ready", "started", "throttled" } do
				run(when)
			end
		end
	)
	test("normal and retried Solo launches do not inherit an interruption", function()
		run(nil)
		run("error")
	end)
end
