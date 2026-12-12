-- Client entry point: drives the player's own tank (its physics belong to this client),
-- aims the turret, sends input, and runs the camera (overhead or first person), HUD and
-- effects.

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Driving = require(Shared.Driving)
local Net = require(Shared.Net)
local PerfTier = require(Shared.PerfTier)
local TankModel = require(Shared.TankModel)

local Camera = require(script.Parent.Camera)
local Controls = require(script.Parent.Controls)
local Effects = require(script.Parent.Effects)
local FirstPerson = require(script.Parent.FirstPerson)
local Hud = require(script.Parent.Hud)
local HudNerds = require(script.Parent.HudNerds)
local SceneryClones = require(script.Parent.SceneryClones)
local WorldHud = require(script.Parent.WorldHud)

local player = Players.LocalPlayer
local Input = Net.remote("Input")
local Command = Net.remote("Command")

local INPUT_INTERVAL = 1 / 20
-- How fast other tanks' turrets close on their published aim (1/s): the aim arrives at
-- about 20 Hz, so they glide between updates rather than step.
local TURRET_FOLLOW_RATE = 18

local own: Model? = nil
local heading = 0
local inputClock = 0
local lastFiring = false
local lastAim = 0
local wasCovered = false
local focused = true
local inputSequence = 0

local function sendInput(firing: boolean, drive: number?)
	inputSequence += 1
	Input:FireServer(lastAim, firing, inputSequence, drive or 0)
end

local function findOwnTank(): Model?
	local folder = workspace:FindFirstChild("Tanks")
	if not folder then
		return nil
	end
	for _, model in folder:GetChildren() do
		if
			model:GetAttribute("OwnerUserId") == player.UserId and not model:GetAttribute("Wreck")
		then
			return model :: Model
		end
	end
	return nil
end

local function ownAlive(): boolean
	return own ~= nil
		and own.Parent ~= nil
		and not own:GetAttribute("Wreck")
		and own.PrimaryPart ~= nil
end

Controls.onCommand = function(command)
	-- One-shot inputs bypass the heartbeat. They must respect the same menu
	-- boundary, including keys pressed while the player is choosing a tank.
	if focused and not Hud.menuOpen() and not GuiService.MenuIsOpen and ownAlive() then
		Command:FireServer(command)
	end
end

-- V, the gamepad's Y or the toolbar's eye: enter or leave first person, only during a
-- battle with no menu over it (game.rs and net_game.rs `toggle_first_person`). Entering
-- looks where the turret aims.
local function toggleView()
	local match = ReplicatedStorage:FindFirstChild("Match")
	local playing = match == nil or match:GetAttribute("Phase") == "playing"
	if playing and not Hud.menuOpen() then
		FirstPerson.toggle(lastAim)
	end
end
Controls.onToggleView = toggleView
Hud.onToggleView = toggleView
Camera.menuOpen = Hud.menuOpen

-- No character, so none of the character's default UI either. The player list would
-- cover the kill feed and toolbar where the original keeps them (the round report
-- lists the teams instead), and the original has no chat window over the field.
local StarterGui = game:GetService("StarterGui")
for _, kind in
	{
		Enum.CoreGuiType.Backpack,
		Enum.CoreGuiType.Health,
		Enum.CoreGuiType.EmotesMenu,
		Enum.CoreGuiType.PlayerList,
		Enum.CoreGuiType.Chat,
	}
do
	pcall(StarterGui.SetCoreGuiEnabled, StarterGui, kind, false)
end

SceneryClones.init()
Hud.init()
HudNerds.init()
Effects.init()
Camera.init()
WorldHud.init()

RunService.Heartbeat:Connect(function(dt: number)
	local updateStarted = os.clock()
	if not ownAlive() then
		if own then
			lastFiring = false
		end
		local found = findOwnTank()
		if found and found.PrimaryPart then
			own = found
			heading = Driving.headingOf(found.PrimaryPart.CFrame)
			lastAim = found:GetAttribute("Aim") or heading
			Camera.follow(found)
		else
			own = nil
		end
	end
	local model = own
	local hull = model and model.PrimaryPart
	local playing = ReplicatedStorage:FindFirstChild("Match") :: any
	-- Behind a menu (Battle Setup, the battle sheet, Settings, Roblox's own) the tank
	-- neither drives, fires nor turns its turret, and input held as the menu opened is
	-- dropped: its key-up may go to the menu, which would leave it held for good.
	-- Clear again on respawn so a button pressed during the wait
	-- cannot immediately fire or steer the next life (game.rs clear_input).
	local covered = not model
		or not focused
		or Hud.menuOpen()
		or GuiService.MenuIsOpen
		or (playing ~= nil and playing:GetAttribute("Phase") ~= "playing")
	if covered ~= wasCovered then
		Controls.release()
	end
	wasCovered = covered
	local live = not covered
	local controls = Controls.read(if live then model else nil, Camera.camera(), lastAim)
	if model and hull and ownAlive() then
		local stats = Config.Vehicles[model:GetAttribute("Vehicle") or ""]
		local boosted = (model:GetAttribute("Boost") or 0) > 0
		-- First person drives relative to the view and aims where it looks.
		local move = if live then FirstPerson.steer(controls.move) else Vector2.zero
		local drive = 0
		if stats then
			local result = Driving.step(heading, move, stats.speed, boosted, true, dt)
			heading = result.heading
			drive = result.velocity:Dot(Vector2.new(math.sin(heading), math.cos(heading)))
			Driving.apply(model, result)
		end
		if FirstPerson.enabled then
			lastAim = FirstPerson.yaw
		elseif controls.aim and not covered then
			lastAim = controls.aim
		end
		FirstPerson.aim = lastAim
		inputClock += dt
		local firing = controls.firing and live
		if inputClock >= INPUT_INTERVAL or firing ~= lastFiring then
			inputClock = 0
			lastFiring = firing
			sendInput(firing, drive)
		end
	end
	Hud.update(own, dt)
	HudNerds.recordUpdate(os.clock() - updateStarted)
end)

-- Turrets are drawn by each client: its own from local input, so aiming never waits
-- for the server, and everyone else's from the "Aim" the server publishes. The server
-- never turns a turret joint, so nothing it replicates fights these.
local shownAim: { [Model]: number } = {}
RunService.RenderStepped:Connect(function(dt: number)
	PerfTier.sample(dt, not Hud.menuOpen() and not GuiService.MenuIsOpen)
	local folder = workspace:FindFirstChild("Tanks")
	if not folder then
		return
	end
	local follow = 1 - math.exp(-TURRET_FOLLOW_RATE * dt)
	for _, model in folder:GetChildren() do
		if not model:IsA("Model") or model:GetAttribute("Wreck") or not model.PrimaryPart then
			continue
		end
		if model == own then
			-- Heading into the seat, the turret follows the look from the flight's start.
			TankModel.aim(model, if FirstPerson.seatWanted then FirstPerson.yaw else lastAim)
			continue
		end
		local target = model:GetAttribute("Aim")
		if type(target) ~= "number" then
			continue
		end
		local shown = shownAim[model]
		shown = if shown then shown + Driving.angleDelta(shown, target) * follow else target
		shownAim[model] = shown
		TankModel.aim(model, shown)
	end
	for model in shownAim do
		if model.Parent ~= folder then
			shownAim[model] = nil
		end
	end
end)

-- A blast's push on our hull: the server cannot move a hull this client simulates.
Net.remote("Knockback").OnClientEvent:Connect(function(velocityChange: Vector3)
	local hull = own and own.PrimaryPart
	if hull and ownAlive() and typeof(velocityChange) == "Vector3" then
		hull:ApplyImpulse(velocityChange * hull.AssemblyMass)
	end
end)

UserInputService.WindowFocused:Connect(function()
	focused = true
end)

UserInputService.WindowFocusReleased:Connect(function()
	-- The automatic touch trigger must stay released until focus returns.
	focused = false
	-- Losing focus clears held input.
	Controls.release()
	sendInput(false)
end)
