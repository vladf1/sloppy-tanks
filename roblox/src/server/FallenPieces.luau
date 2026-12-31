--!strict
-- Fallen pieces of a structure, as the original's structure debris lies
-- (structure_physics.rs): each piece a body of welded parts under the original's
-- gravity, its rising, sliding and turning capped, at rest for good once still, then
-- sinking out of sight in its last second, the pile clearing from the top. The level's
-- budget of fallen bodies (simulation_rules.rs MAX_FRAGMENTS) clears the oldest first.
-- Houses (HouseCollapse), watchtowers (TowerFall) and trees (TreeFall) drop theirs here.

local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Relief = require(Shared.Relief)

local M = Config.M

local FallenPieces = {}

-- The fastest a loose piece moves up and across and turns (MAX_RISE, MAX_ACROSS,
-- MAX_TURN): the solver pushing apart pieces that came loose touching would fling them
-- over the roofs.
local MAX_RISE = 4.5
local MAX_ACROSS = 6
local MAX_TURN = 6
-- The original's gravity (simulation_rules.rs GRAVITY); Roblox's is stronger.
local GRAVITY = 22
-- A piece that over REST_WINDOW moved less than REST_DRIFT and turned less than
-- REST_TURN, no sooner than REST_AFTER after it fell, has come to rest for good.
local REST_AFTER = 1
local REST_WINDOW = 0.3
local REST_DRIFT = 0.06
local REST_TURN = 0.06
-- Its last second sinks and fades (debris_cleanup.rs DEBRIS_CLEANUP_SECONDS); the pile
-- clears CLEAR_TOP_FIRST seconds earlier for every metre a piece's middle lies up it.
FallenPieces.CLEANUP_SECONDS = 1
local CLEANUP_SECONDS = FallenPieces.CLEANUP_SECONDS
local CLEAR_TOP_FIRST = 1.2
-- The most fallen bodies at once (simulation_rules.rs MAX_FRAGMENTS).
FallenPieces.MAX_FRAGMENTS = 80
-- How far a clearing piece sinks as it fades (m).
local SINK = 0.4

export type Fallen = {
	root: BasePart,
	parts: { BasePart },
	force: VectorForce?,
	fellAt: number,
	-- How long it lies (s), and the latest it may (its kind's deadline).
	life: number,
	deadline: number,
	-- Handed to the level (the Scrap Yard keeps its debris while it has room).
	kept: boolean,
	rested: boolean,
	window: { at: number, position: Vector3, look: CFrame }?,
	clearing: boolean,
	fades: { [BasePart]: Tween }?,
	frozen: { linear: Vector3, angular: Vector3 }?,
	-- Called each step while it falls (a watchtower watches its frame land).
	watch: ((Fallen, number) -> ())?,
	breakUp: (({ BasePart }) -> ())?,
	-- Still free to move once at rest: tanks shove it (a timber wall's members).
	pushable: boolean,
}

export type Drop = {
	parts: { BasePart },
	folder: Instance,
	velocity: Vector3,
	spin: Vector3,
	life: number,
	deadline: number,
	-- The level's keeper for fallen pieces, if it has one (Arena.Theme.retireDebris).
	retire: ((pieces: { BasePart }, lifetime: number) -> ())?,
	watch: ((Fallen, number) -> ())?,
	-- Called with its parts at the end of its life in place of its sinking away (a
	-- roof sheet breaks up in splinters: faded, it lay a second like a pane of glass).
	breakUp: (({ BasePart }) -> ())?,
	-- Parts that ride on the body without meeting anything or weighing anything (a
	-- felled tree's drawn trunk and crown on the log that stands in for them).
	carried: { BasePart }?,
	-- Its collision group: "Debris" unless given (a building's "Rubble" meets
	-- neither itself nor standing cover).
	group: string?,
	-- Left unanchored at rest, for tanks to shove (structure debris meets tanks in the
	-- original: data.rs `group::STRUCTURE_DEBRIS`).
	pushable: boolean?,
}

local fallen: { Fallen } = {}
local clock = 0
local paused = false

-- Only the root needs anchoring to hold the whole welded assembly. Do not wake
-- permanently rested debris when Solo resumes.
local function freeze(piece: Fallen)
	local root = piece.root
	if root.Parent and not root.Anchored and not piece.clearing then
		piece.frozen = {
			linear = root.AssemblyLinearVelocity,
			angular = root.AssemblyAngularVelocity,
		}
		root.Anchored = true
	end
end

function FallenPieces.setPaused(value: boolean)
	if paused == value then
		return
	end
	paused = value
	for _, piece in fallen do
		if piece.fades then
			for part, fade in piece.fades do
				if part.Parent then
					if paused then
						fade:Pause()
					else
						fade:Play()
					end
				end
			end
		elseif paused then
			freeze(piece)
		elseif piece.frozen then
			local motion = piece.frozen
			piece.frozen = nil
			local root = piece.root
			if root.Parent then
				root.Anchored = false
				root:SetNetworkOwner(nil)
				root.AssemblyLinearVelocity = motion.linear
				root.AssemblyAngularVelocity = motion.angular
			end
		end
	end
end

-- Arena.build destroys the old folder. Release paused tweens as well as bodies.
function FallenPieces.reset()
	for _, piece in fallen do
		if piece.fades then
			for _, fade in piece.fades do
				fade:Destroy()
			end
		end
	end
	table.clear(fallen)
	paused = false
end

function FallenPieces.now(): number
	return clock
end

-- How many fallen bodies lie in the arena, not counting those clearing.
function FallenPieces.live(): number
	local count = 0
	for _, piece in fallen do
		if not piece.clearing and piece.root.Parent then
			count += 1
		end
	end
	return count
end

-- Sinks and fades a fallen piece over its last second, then removes it.
function FallenPieces.clear(piece: Fallen)
	if piece.clearing then
		return
	end
	piece.clearing = true
	piece.frozen = nil
	if piece.force then
		piece.force:Destroy()
		piece.force = nil
	end
	if piece.breakUp then
		piece.breakUp(piece.parts)
		for _, part in piece.parts do
			part:Destroy()
		end
		return
	end
	local fades: { [BasePart]: Tween } = {}
	piece.fades = fades
	for _, part in piece.parts do
		if part.Parent then
			part.Anchored = true
			part.CanCollide = false
			local fade = TweenService:Create(
				part,
				TweenInfo.new(CLEANUP_SECONDS, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
				{ Transparency = 1, CFrame = part.CFrame - Vector3.new(0, SINK * M, 0) }
			)
			fades[part] = fade
			fade.Completed:Once(function(state)
				fades[part] = nil
				if state == Enum.PlaybackState.Completed then
					part:Destroy()
				end
			end)
			if not paused then
				fade:Play()
			end
		end
	end
end

-- Makes room for `count` more bodies under `budget`: the oldest clear first.
function FallenPieces.makeRoom(count: number, budget: number?)
	local excess = FallenPieces.live() + count - (budget or FallenPieces.MAX_FRAGMENTS)
	for _, piece in fallen do
		if excess <= 0 then
			break
		end
		if not piece.clearing and not piece.kept and piece.root.Parent then
			FallenPieces.clear(piece)
			excess -= 1
		end
	end
end

-- The original's gravity on `root`'s assembly: Roblox's own pull, less the difference.
local function lighten(root: BasePart): VectorForce
	local attachment = Instance.new("Attachment")
	attachment.Parent = root
	local force = Instance.new("VectorForce")
	force.Attachment0 = attachment
	force.RelativeTo = Enum.ActuatorRelativeTo.World
	force.ApplyAtCenterOfMass = true
	force.Force = Vector3.new(0, root.AssemblyMass * (workspace.Gravity - GRAVITY * M), 0)
	force.Parent = root
	return force
end

-- Welds `parts` to the largest of them, which carries the body; returns it.
function FallenPieces.weld(parts: { BasePart }): BasePart
	local root = parts[1]
	for _, part in parts do
		if part.Size.Magnitude > root.Size.Magnitude then
			root = part
		end
	end
	for _, part in parts do
		if part ~= root then
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = root
			weld.Part1 = part
			weld.Parent = part
		end
	end
	return root
end

-- Lets `drop.parts` fall as one body under the original's gravity, moving at
-- `drop.velocity` (studs/s) and turning at `drop.spin` (rad/s) about its middle.
function FallenPieces.drop(drop: Drop): Fallen
	local parts = drop.parts
	local group = drop.group or "Debris"
	local root = FallenPieces.weld(parts)
	for _, part in parts do
		part.Anchored = false
		part.CanCollide = true
		part.CanQuery = false
		part.CanTouch = false
		part.CollisionGroup = group
		part.Parent = drop.folder
		if not drop.retire then
			-- Tanks drive through debris, so bots may path through it too (a level
			-- that keeps debris marks it itself).
			local modifier = Instance.new("PathfindingModifier")
			modifier.PassThrough = true
			modifier.Parent = part
		end
	end
	local all = parts
	if drop.carried then
		all = table.clone(parts)
		for _, part in drop.carried do
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = root
			weld.Part1 = part
			weld.Parent = part
			part.Anchored = false
			part.CanCollide = false
			part.CanQuery = false
			part.CanTouch = false
			part.Massless = true
			part.CollisionGroup = group
			part.Parent = drop.folder
			table.insert(all, part)
		end
	end
	root:SetNetworkOwner(nil)
	local force = lighten(root)
	root.AssemblyLinearVelocity = drop.velocity
	root.AssemblyAngularVelocity = drop.spin
	local piece: Fallen = {
		root = root,
		parts = all,
		force = force,
		fellAt = clock,
		life = drop.life + CLEANUP_SECONDS,
		deadline = drop.deadline,
		kept = drop.retire ~= nil,
		rested = false,
		window = nil,
		clearing = false,
		watch = drop.watch,
		breakUp = drop.breakUp,
		pushable = drop.pushable == true,
	}
	table.insert(fallen, piece)
	if drop.retire then
		drop.retire(all, piece.life)
	end
	if paused then
		freeze(piece)
	end
	return piece
end

-- Takes `piece`'s parts out of the arena's fallen bodies without clearing them (a
-- watchtower's frame breaking up into the bodies it lands as).
function FallenPieces.forget(piece: Fallen)
	piece.frozen = nil
	if piece.force then
		piece.force:Destroy()
		piece.force = nil
	end
	piece.root = Instance.new("Part") -- an orphan: never stepped again
	piece.parts = {}
end

-- Sets a fallen piece moving again at `velocity` (studs/s), as a blast throws it: under
-- the original's gravity, its rest watched for afresh.
function FallenPieces.wake(piece: Fallen, velocity: Vector3)
	if piece.clearing or not piece.root.Parent then
		return
	end
	local frozen = piece.frozen
	for _, part in piece.parts do
		part.Anchored = false
	end
	if piece.rested and not piece.force then
		piece.force = lighten(piece.root)
	end
	piece.rested = false
	piece.window = nil
	piece.root.AssemblyLinearVelocity = velocity
	if paused then
		if frozen then
			piece.root.AssemblyAngularVelocity = frozen.angular
		end
		freeze(piece)
	end
end

local function rest(piece: Fallen)
	piece.rested = true
	if piece.force then
		piece.force:Destroy()
		piece.force = nil
	end
	if piece.pushable then
		return
	end
	for _, part in piece.parts do
		if part.Parent then
			part.Anchored = true
		end
	end
end

local function step(dt: number)
	if paused then
		return
	end
	clock += dt
	local kept = 0
	for _, piece in fallen do
		local root = piece.root
		if not root.Parent then
			continue
		end
		kept += 1
		fallen[kept] = piece
		if piece.clearing then
			continue
		end
		local age = clock - piece.fellAt
		if not piece.rested then
			if piece.watch then
				piece.watch(piece, age)
				if not piece.root.Parent then
					continue
				end
			end
			-- Falling is left to gravity; rising, sliding and turning are capped.
			local v = root.AssemblyLinearVelocity
			local across = Vector3.new(v.X, 0, v.Z)
			local most = MAX_ACROSS * M
			if across.Magnitude > most then
				across = across.Unit * most
			end
			local rise = math.min(v.Y, MAX_RISE * M)
			if across.X ~= v.X or across.Z ~= v.Z or rise ~= v.Y then
				root.AssemblyLinearVelocity = Vector3.new(across.X, rise, across.Z)
			end
			local spin = root.AssemblyAngularVelocity
			if spin.Magnitude > MAX_TURN then
				root.AssemblyAngularVelocity = spin.Unit * MAX_TURN
			end
			-- Still over a whole window: at rest for good.
			local window = piece.window
			if age >= REST_AFTER then
				if not window then
					piece.window = { at = clock, position = root.Position, look = root.CFrame }
				elseif clock - window.at >= REST_WINDOW then
					local drift = (root.Position - window.position).Magnitude
					local _, turned = (window.look:ToObjectSpace(root.CFrame)):ToAxisAngle()
					if drift < REST_DRIFT * M and math.abs(turned) < REST_TURN then
						rest(piece)
					else
						piece.window = { at = clock, position = root.Position, look = root.CFrame }
					end
				end
			end
		end
		-- The pile clears from the top: a piece lying higher goes sooner.
		if not piece.kept then
			local height = math.max(0, Relief.level(root.Position).Y / M)
			local lies =
				math.max(piece.life - height * CLEAR_TOP_FIRST, CLEANUP_SECONDS + CLEAR_TOP_FIRST)
			if age >= math.min(lies, piece.deadline) - CLEANUP_SECONDS then
				FallenPieces.clear(piece)
			end
		end
	end
	for i = #fallen, kept + 1, -1 do
		fallen[i] = nil
	end
end

if RunService:IsServer() then
	RunService.Heartbeat:Connect(step)
end

return FallenPieces
