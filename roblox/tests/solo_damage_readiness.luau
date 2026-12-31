--!nocheck
local Clock = require("../src/first/LoadingClock")
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
return function(test, _, root)
	local source = fs.readFile(root .. "/src/client/OpeningAssets.luau")
	local function run(mode)
		local now, requests, failures, waits = 0, 0, 0, 0
		local statusA = if mode == "field"
				or mode == "late"
				or mode == "reenter"
			then "Success"
			elseif mode == "failed" then "Failure"
			else "Loading"
		local statusB = "Success"
		local fieldStatus = "Loading"
		local Fetch = { Success = "Success", Loading = "Loading", Failure = "Failure" }
		local a = {
			IsA = function(_, kind)
				return kind == "MeshPart"
			end,
			MeshContent = { Uri = "meshA" },
			TextureContent = {},
		}
		local b = {
			IsA = a.IsA,
			MeshContent = { Uri = "meshB" },
			TextureContent = { Uri = "paint" },
		}
		local bodies = {
			GetChildren = function()
				return { a, b }
			end,
		}
		local house = {
			FindFirstChild = function(_, n)
				return if n == "Bodies" then bodies else nil
			end,
		}
		local cover = {
			GetChildren = function()
				return { house }
			end,
		}
		local arena = {
			FindFirstChild = function(_, n)
				return if n == "Cover" then cover else nil
			end,
		}
		local provider = {
			GetAssetFetchStatus = function(_, id)
				return if id == "meshA"
					then statusA
					elseif id == "fieldMesh" then fieldStatus
					else statusB
			end,
			PreloadAsync = function(_, parts)
				requests += 1
				assert(#parts <= 2 and table.find(parts, a), "unexpected typed retry")
				assert(mode == "failed" or mode == "stalled" or mode == "abandon")
				if mode == "failed" then
					statusA = "Success"
				end
			end,
		}
		local config =
			{ OpeningSeconds = 60, TextureFetchSeconds = 12, VehicleOrder = {}, Teams = {} }
		local storage = { Shared = { Config = config, ImageAssets = {} } }
		local context = {
			game = {
				GetService = function(_, name)
					return if name == "ContentProvider" then provider else storage
				end,
			},
			script = { Parent = { SceneryClones = {} } },
			require = function(x)
				return x
			end,
			Enum = { AssetFetchStatus = Fetch },
			Instance = {
				new = function()
					return { Event = {} }
				end,
			},
			CFrame = roblox.CFrame,
			os = {
				clock = function()
					return now
				end,
			},
			task = {
				wait = function(dt)
					now += dt or 0.016
					waits += 1
					if mode == "active" or (mode == "field" and waits >= 3) then
						statusA = "Success"
					end
					if mode == "field" and waits == 2 then
						statusA = "Loading"
					end
					if mode == "reenter" and waits >= 3 then
						fieldStatus = "Success"
					end
				end,
				spawn = function(fn)
					fn()
				end,
			},
			print = function() end,
		}
		local view = {
			say = function() end,
			fail = function()
				failures += 1
			end,
		}
		if mode == "handoff" or mode == "stalled" or mode == "abandon" then
			local worker
			context.task.spawn = function(fn)
				if worker then
					-- A retry beside the watcher.
					fn()
					return
				end
				worker = coroutine.create(fn)
				assert(coroutine.resume(worker), "could not start the damage watcher")
			end
			context.task.wait = function()
				now += 0.1
				if worker and coroutine.status(worker) == "suspended" then
					assert(coroutine.resume(worker), "could not finish the damage watcher")
				end
			end
			local withLaunch =
				source:gsub("return OpeningAssets%s*$", "return OpeningAssets, launch")
			local assets, launch = luau.load(withLaunch, { environment = context })()
			if mode ~= "handoff" then
				local clock = Clock.new(0)
				clock.advance(0.95, 0)
				local previous
				view.say = function(_, detail, ...)
					assert(launch.complete, "damage wait interrupted ordinary art")
					if previous ~= detail then
						previous = detail
						clock.stage(now, ...)
					end
				end
				storage.FindFirstChild = function()
					return nil
				end
				arena.GetDescendants = function()
					return {}
				end
				bodies.GetChildren = function()
					return if now < 23 then { a } else { a, b }
				end
				statusB = "Loading"
				assets.waitForField = function()
					now = 11
					launch.complete = true
					return true
				end
				context.task.wait = function()
					if coroutine.running() == worker then
						coroutine.yield()
						return
					end
					now += 1
					if now == 30 then
						statusB = "Success"
					end
					if now == 22 then
						assert(not clock.stalled(now), "shortened house replication")
					end
					assert(now > 25 or requests == 0, "asked again for a fresh request")
					assert(coroutine.resume(worker))
				end
				local ready = assets.waitForSoloField(view, function()
					return mode == "abandon" and now >= 36
				end, arena, "Balanced", 2)
				assert(
					requests >= 3
						and requests <= 7
						and failures == 0
						and coroutine.status(worker) == "dead"
				)
				if mode == "abandon" then
					assert(not ready and now == 36, "abandoned wait still deployed")
				else
					assert(
						ready and now >= 38 and now <= 39 and not clock.stalled(now),
						"one stuck damage file held the launch until " .. now
					)
				end
				return
			end
			assets.waitForSoloDamage = function(_, _, _, _, deadline, fieldReady)
				assert(deadline >= 72 and not fieldReady(), "damage check preceded the field")
				coroutine.yield()
				return fieldReady() and now >= 67 and now < deadline
			end
			assets.waitForField = function()
				now = 67
				launch.complete = true
				return true
			end
			assert(assets.waitForSoloField(view, function()
				return false
			end, arena, "Balanced", 2) and failures == 0, "the recovered field could not deploy")
			return
		end
		local assets = luau.load(source, { environment = context })()
		local ready = assets.waitForSoloDamage(
			view,
			function()
				return mode == "cancel" and waits >= 1
			end,
			arena,
			2,
			if mode == "late" then 72.2 else 0.6,
			function()
				if mode == "late" then
					return now >= 67
				end
				return mode ~= "field" or waits >= 2
			end,
			if mode == "reenter"
				then function()
					return { fieldMesh = b }
				end
				else nil
		)
		if mode == "active" then
			assert(
				ready and requests == 0 and waits >= 2 and failures == 0,
				"requeued the active request"
			)
		end
		if mode == "failed" then
			assert(ready and requests == 1 and failures == 0, "did not recover the failed asset")
		end
		if mode == "cancel" then
			assert(not ready and requests == 0 and failures == 0, "continued after cancellation")
		end
		if mode == "timeout" then
			assert(not ready and requests == 0 and failures == 1, "did not show recovery")
		end
		if mode == "field" then
			assert(
				ready and requests == 0 and waits >= 4 and failures == 0,
				"skipped the final recheck"
			)
		end
		if mode == "late" then
			assert(
				ready and now >= 67 and requests == 0 and failures == 0,
				"rejected a late field recovery"
			)
		end
		if mode == "reenter" then
			assert(
				ready and waits >= 4 and requests == 0 and failures == 0,
				"ignored a remaining field fetch"
			)
		end
	end
	test("reserved Solo observes active house requests without resubmitting them", function()
		run("active")
	end)
	test("reserved Solo retries a failed damage mesh through its carrier", function()
		run("failed")
	end)
	test("reserved Solo rechecks house assets when its normal field is ready", function()
		run("field")
	end)
	test("reserved Solo stops checking damage when its launch is cancelled", function()
		run("cancel")
	end)
	test("reserved Solo shows recovery when its damage assets time out", function()
		run("timeout")
	end)
	test("reserved Solo permits the ordinary late recovery window", function()
		run("late")
	end)
	test("reserved Solo rechecks field art during its damage handoff", function()
		run("reenter")
	end)
	test("Solo asks again for a stuck damage file, then starts without it", function()
		run("stalled")
	end)
	test("Solo abandons the stalled damage wait when the player rejoins", function()
		run("abandon")
	end)
	test("reserved Solo acknowledges a field that recovers late", function()
		run("handoff")
	end)
end
