--!strict
-- The menu needs a server seat, not an empty global content queue. The HUD
-- requests arrival once the server accepts seats. Keep the watchdog active
-- behind the menu until startup finishes, even if Play has not been pressed.
local ReplicatedFirst = game:GetService("ReplicatedFirst")
local storage = game:GetService("ReplicatedStorage")
local started = os.clock()
local LoadingView = require(script.Parent:WaitForChild("LoadingView"))
local view = LoadingView.show("Loading")
ReplicatedFirst:RemoveDefaultLoadingScreen()

local loaded, ready = false, false
while true do
	local failure = storage:GetAttribute("BuildFailed")
	if failure then
		view.fail(`The server couldn’t finish {failure}.`)
		break
	end
	if game:IsLoaded() then
		if not loaded then
			loaded = true
			print(string.format("Loading: game replicated in %.2f s", os.clock() - started))
		end
		if LoadingView.arrival == "error" then
			view.fail("Couldn’t join the match. Please rejoin.")
			break
		end
		view.showMenu(LoadingView.menuReady and not LoadingView.launching)
		if storage:GetAttribute("WorldReady") then
			if not ready then
				ready = true
				print(string.format("Loading: world ready in %.2f s", os.clock() - started))
			end
			if LoadingView.arrival then
				view.close()
				print(string.format("Loading: joined in %.2f s", os.clock() - started))
				break
			end
			view.say("Joining match", "FINDING YOUR SEAT")
			view.advance(0.95)
		else
			local map = storage:GetAttribute("BuildMap") or "the battlefield"
			local finished = storage:GetAttribute("BuildFinished") or 0
			local total = storage:GetAttribute("BuildTotal")
			local fraction = storage:GetAttribute("BuildProgress") or 0
			if total and finished == total then
				view.say(`Setting up {map}`, "PLACING SCENERY")
				view.advance(0.85)
			elseif total then
				local last = storage:GetAttribute("BuildLast")
				local stage = if last then "PREPARING " .. string.upper(last) else "PREPARING ARENA"
				view.say(`Building {map}`, `{stage}    /    {finished} OF {total} READY`)
				view.advance(0.15 + 0.45 * fraction + 0.2 * finished / total)
			else
				view.say("Starting server", "CONNECTING")
				view.advance(0.1)
			end
		end
	end
	task.wait()
end
