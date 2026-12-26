--!strict
-- Drums, dragon's teeth and steel hedgehogs (simulation.rs cover_parts).
-- Keep resting assemblies anchored, wake them on contact and return them
-- to static cover when they settle. Drawn parts follow the same assembly.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Motion = require(Shared.CoverMotion)
local Relief = require(Shared.Relief)
local Arena = require(script.Parent.Arena)
local Tanks = require(script.Parent.Tanks)

local M = Config.M

local MovableCover = {}

-- The original's gravity (simulation_rules.rs GRAVITY, m/s²); Roblox's is stronger.
local GRAVITY = 22
-- Roblox mass per unit of the original's mass: the tanks' hulls (TankModel) weigh their
-- stats' mass times this, so the body weighs against them as in the original.
local MASS_UNITS = 600
local WEIGHT = 100
-- A shell's shove along its flight (debris_physics.rs `hit_movable_cover` and
-- `shell_impulse`), the original's mass times m/s: a standard round moves a concrete block
-- 0.86 m/s, which friction stops within 3 cm.
local SHELL_IMPULSE = { Rocket = 10, Piercing = 8.4 }
local DEFAULT_SHELL_IMPULSE = 6
-- The blast acts off-centre to pitch and roll the assembly.
local LEVER = 0.35
-- Height (m) above which a blast's distance counts vertically too.
local BLAST_HEIGHT = 0.75
-- A tank's hull this close (m) to a body's footprint is against it.
local CONTACT_MARGIN = 0.15
-- A body slower than REST_SPEED (m/s) and REST_TURN (rad/s) for REST_WINDOW seconds,
-- with no tank against it, lies still and is anchored again.
local REST_SPEED = 0.05
local REST_TURN = 0.05
local REST_WINDOW = 0.3
-- After the server shoves a body it keeps its physics this long before a player's
-- tank pushing it may take it over (only the owner's impulses act).
local SERVER_HOLD = 0.5
-- Bounds that keep a body on the field however the solver resolves a pile-up: its
-- speeds (m/s, with a higher cap for light drums) and how far
-- below the ground it may sink before it is set back where it stood.
local MAX_ACROSS = 12
local MAX_RISE = 6
local LOST_DEPTH = 2

type Body = {
	profile: Motion.Profile,
	cover: Arena.CoverState,
	model: Model,
	root: BasePart,
	hit: BasePart?, -- on rolling ground, its copy on the rules' level plane
	parts: { BasePart },
	lastPose: CFrame,
	home: CFrame, -- the root where the arena built it
	middle: Vector3, -- the centre of mass in the root's frame, studs
	size: Vector3, -- the footprint and height, studs
	anchored: boolean,
	owner: Player?,
	serverUntil: number,
	stillFor: number,
	connection: RBXScriptConnection?,
}

local bodies: { [Arena.CoverState]: Body } = {}
local builtFrom: { [number]: Arena.CoverState }? = nil
local clock = 0
local paused = false

local function setAnchored(body: Body, anchored: boolean)
	body.anchored = anchored
	for _, part in body.parts do
		if part.Parent then
			part.Anchored = anchored
		end
	end
end

local function setOwner(body: Body, owner: Player?)
	if body.anchored or body.owner == owner then
		return
	end
	body.owner = owner
	pcall(body.root.SetNetworkOwner, body.root, owner)
end

-- Joins a part drawn onto the body (the original's dressed mesh, possibly after it
-- moved) to its body, placed as it would sit on the body where it was built.
local function join(body: Body, part: BasePart)
	if part == body.root or part == body.hit or table.find(body.parts, part) then
		return
	end
	part.Anchored = body.anchored
	part.CFrame = body.root.CFrame * body.home:ToObjectSpace(part.CFrame)
	part.Massless = true
	local weld = Instance.new("WeldConstraint")
	weld.Name = "CoverWeld"
	weld.Part0 = body.root
	weld.Part1 = part
	weld.Parent = part
	table.insert(body.parts, part)
end

local function setup(cover: Arena.CoverState): Body?
	local model = cover.model
	local profile = Motion.profile(cover.def.kind)
	if not profile then
		return nil
	end
	-- Neighborhood bins share the drum rules and use a hidden collider.
	local root = (
		model:FindFirstChild("Tooth")
		or model:FindFirstChild("Drum")
		or model:FindFirstChild("Hitbox")
	) :: BasePart?
	if not root then
		return nil
	end
	local standIns: { BasePart } = {}
	local volume = 0
	local weighted = Vector3.zero
	for _, child in model:GetDescendants() do
		if child:IsA("BasePart") and (child == root or child.Name == "Tier") then
			table.insert(standIns, child)
			local size = child.Size.X * child.Size.Y * child.Size.Z
			if child:IsA("Part") and child.Shape == Enum.PartType.Cylinder then
				size *= math.pi / 4
			end
			volume += size
			weighted += child.Position * size
		end
	end
	-- The original's mass spread over the stepped stand-ins, which carry it.
	local density = profile.mass * MASS_UNITS / volume
	local body: Body = {
		profile = profile,
		cover = cover,
		model = model,
		root = root,
		hit = if Relief.active then model:FindFirstChild("Hit") :: BasePart? else nil,
		parts = { root },
		lastPose = root.CFrame,
		home = root.CFrame,
		-- Kept, not read from the assembly: an anchored one reports its root's place.
		middle = root.CFrame:PointToObjectSpace(weighted / volume),
		size = Vector3.new(cover.def.w * M, cover.def.h * M, cover.def.d * M),
		anchored = true,
		owner = nil,
		serverUntil = 0,
		stillFor = 0,
		connection = nil,
	}
	for _, part in standIns do
		part.CustomPhysicalProperties =
			PhysicalProperties.new(density, profile.friction, profile.bounce, WEIGHT, WEIGHT)
		if part ~= root then
			local weld = Instance.new("WeldConstraint")
			weld.Name = "CoverWeld"
			weld.Part0 = root
			weld.Part1 = part
			weld.Parent = part
			table.insert(body.parts, part)
		end
	end
	for _, child in model:GetDescendants() do
		if child:IsA("BasePart") then
			join(body, child)
		end
	end
	body.connection = model.DescendantAdded:Connect(function(child)
		if child:IsA("BasePart") then
			join(body, child)
		end
	end)
	-- Roblox's gravity, less the difference to the original's while it moves.
	local attachment = Instance.new("Attachment")
	attachment.Name = "Lift"
	attachment.Parent = root
	local lift = Instance.new("VectorForce")
	lift.Name = "Lift"
	lift.Attachment0 = attachment
	lift.RelativeTo = Enum.ActuatorRelativeTo.World
	lift.ApplyAtCenterOfMass = true
	lift.Force = Vector3.new(0, profile.mass * MASS_UNITS * (workspace.Gravity - GRAVITY * M), 0)
	lift.Parent = root
	return body
end

-- Once a drum breaks, detach its painted mesh and bands before Arena
-- turns them into independent debris. Retire the record before chain blasts.
Arena.beforeBreak = function(cover)
	local body = bodies[cover]
	if not body then
		return
	end
	bodies[cover] = nil
	if body.connection then
		body.connection:Disconnect()
	end
	cover.position = Relief.level(body.root.CFrame:PointToWorldSpace(body.middle))
	for _, part in body.parts do
		if part.Parent then
			for _, child in part:GetChildren() do
				if child.Name == "CoverWeld" or child.Name == "Lift" then
					child:Destroy()
				end
			end
			part.Anchored = true
			part.Massless = false
			part.CustomPhysicalProperties = nil
		end
	end
end

-- Finds the moving pieces of a newly built arena.
local function refresh()
	if builtFrom == Arena.covers then
		return
	end
	builtFrom = Arena.covers
	for _, body in bodies do
		if body.connection then
			body.connection:Disconnect()
		end
	end
	table.clear(bodies)
	for _, cover in Arena.covers do
		if cover.alive then
			local body = setup(cover)
			if body then
				bodies[cover] = body
			end
		end
	end
end

local function wake(body: Body)
	if body.anchored then
		setAnchored(body, false)
		body.owner = nil
		pcall(body.root.SetNetworkOwner, body.root, nil)
	end
	body.stillFor = 0
end

-- Wakes `body` in the server's hands and shoves it by `impulse` (the original's mass
-- times m/s) at `at` (studs).
local function shove(body: Body, impulse: Vector3, at: Vector3)
	-- A paused match or non-colliding body cannot move from a shove.
	if paused or not body.root.CanCollide then
		return
	end
	wake(body)
	setOwner(body, nil)
	body.serverUntil = clock + SERVER_HOLD
	body.root:ApplyImpulseAtPosition(impulse * MASS_UNITS * M, at)
end

-- A round meeting `cover` at `at` (studs) while flying at `velocity` (studs/s).
function MovableCover.hit(cover: Arena.CoverState, weapon: string, velocity: Vector3, at: Vector3)
	refresh()
	local body = bodies[cover]
	local flat = Vector3.new(velocity.X, 0, velocity.Z)
	if not body or cover.def.kind == "Drum" or flat.Magnitude == 0 then
		return
	end
	local strength = SHELL_IMPULSE[weapon] or DEFAULT_SHELL_IMPULSE
	shove(body, flat.Unit * strength, Relief.lift(at))
end

-- A blast of `power` (its damage) and `radius` (studs) at `position` (studs).
function MovableCover.blast(position: Vector3, radius: number, power: number)
	refresh()
	if radius <= 0 or power <= 0 then
		return
	end
	local reach = radius / M
	for _, body in bodies do
		if not body.cover.alive then
			continue
		end
		local middle = Relief.level(body.root.CFrame:PointToWorldSpace(body.middle)) / M
		local dx = middle.X - position.X / M
		local dz = middle.Z - position.Z / M
		local dy = math.max(0, middle.Y - BLAST_HEIGHT)
		local distance = math.sqrt(dx * dx + dy * dy + dz * dz)
		if distance >= reach then
			continue
		end
		local across = math.sqrt(dx * dx + dz * dz)
		-- At the epicentre the pressure has no preferred direction across.
		local nx, nz = 0, 0
		if across > 0.001 then
			nx, nz = dx / across, dz / across
		end
		local impulse, rise = Motion.blast(body.profile, power, distance, reach)
		-- The pressure catches a facing edge above the middle, pitching and rolling it.
		local point = Vector3.new(
			middle.X - nx * LEVER + nz * LEVER * 0.5,
			middle.Y + LEVER * 0.5,
			middle.Z - nz * LEVER - nx * LEVER * 0.5
		)
		shove(body, Vector3.new(nx * impulse, rise, nz * impulse), Relief.lift(point * M))
	end
end

local overlap = OverlapParams.new()
overlap.FilterType = Enum.RaycastFilterType.Include
local overlapFolder: Instance? = nil
-- Broad-phase horizontal reach (studs): largest hull half-diagonal + body half-diagonal.
local MAX_TANK_REACH = 4.5 * M

-- The tank whose hull is against `body`, if any: a player's first.
local function pusher(body: Body): (boolean, Player?)
	local folder = Tanks.folder
	if not folder then
		return false, nil
	end
	local root = body.root
	local rx, rz = root.Position.X, root.Position.Z
	local reach = MAX_TANK_REACH + body.size.Magnitude * 0.5 + CONTACT_MARGIN * M
	local reachSq = reach * reach
	local nearby = false
	for _, tank in Tanks.list do
		local at = tank.alive and Tanks.position(tank)
		if at then
			local dx, dz = at.X - rx, at.Z - rz
			if dx * dx + dz * dz <= reachSq then
				nearby = true
				break
			end
		end
	end
	if not nearby then
		return false, nil
	end
	if overlapFolder ~= folder then
		overlapFolder = folder
		overlap.FilterDescendantsInstances = { folder }
	end
	-- Drums can come to rest on their sides. Follow the actual collider
	-- so the longer axis and both ends turn with the drum.
	local margin = 2 * CONTACT_MARGIN * M
	local box, size = root.CFrame, root.Size + Vector3.one * margin
	if body.cover.def.kind == "Teeth" then
		-- The root is just the lowest of three concrete tiers.
		box = root.CFrame * CFrame.new(0, (body.size.Y - root.Size.Y) / 2, 0)
		size = body.size + Vector3.one * margin
	end
	local found, player = false, nil
	for _, part in workspace:GetPartBoundsInBox(box, size, overlap) do
		local tank = Tanks.ofPart(part)
		local model = tank and tank.alive and tank.model
		if tank and model and part == model.PrimaryPart then
			found = true
			player = player or tank.player
		end
	end
	return found, player
end

-- A private pause freezes active assemblies and stops the wake checks.
local frozen: { [Body]: { linear: Vector3, angular: Vector3 } } = {}
function MovableCover.setPaused(value: boolean)
	if value == paused then
		return
	end
	paused = value
	if value then
		for _, body in bodies do
			if not body.anchored and body.root.Parent then
				frozen[body] = {
					linear = body.root.AssemblyLinearVelocity,
					angular = body.root.AssemblyAngularVelocity,
				}
				setAnchored(body, true)
			end
		end
	else
		for body, velocity in frozen do
			if body.root.Parent then
				wake(body)
				body.root.AssemblyLinearVelocity = velocity.linear
				body.root.AssemblyAngularVelocity = velocity.angular
			end
		end
		table.clear(frozen)
	end
end

local function step(dt: number)
	if paused then
		return
	end
	clock += dt
	refresh()
	for cover, body in bodies do
		if not cover.alive or not body.model.Parent or not body.root.CanCollide then
			continue
		end
		local touched, player = pusher(body)
		if body.anchored then
			if touched then
				wake(body)
			else
				continue
			end
		end
		local root = body.root
		-- A player's tank against it simulates it with the tank, so the push feels as
		-- solid as the original's; otherwise (and right after a shove) the server does.
		-- A drum's eventual explosion uses its live position. Keep authority
		-- on the server even while a player is pushing it.
		setOwner(
			body,
			if cover.def.kind ~= "Drum" and clock >= body.serverUntil then player else nil
		)
		if body.owner == nil then
			local drum = cover.def.kind == "Drum"
			local maxAcross = if drum
				then math.max(MAX_ACROSS, body.profile.blastSpeed)
				else MAX_ACROSS
			local maxRise = if drum then body.profile.blastSpeed * body.profile.rise else MAX_RISE
			local v = root.AssemblyLinearVelocity / M
			local across = Vector3.new(v.X, 0, v.Z)
			if across.Magnitude > maxAcross then
				across = across.Unit * maxAcross
			end
			-- Same damping rates as simulation.rs cover_parts. Apply only
			-- to awake, server-simulated assemblies.
			local linearDrag = if drum then 0.6 else 0.2
			local angularDrag = if drum then 0.3 else 0.4
			root.AssemblyLinearVelocity = (across + Vector3.new(0, math.min(v.Y, maxRise), 0))
				* (M / (1 + linearDrag * dt))
			root.AssemblyAngularVelocity /= 1 + angularDrag * dt
			if Relief.level(root.Position).Y < -LOST_DEPTH * M then
				-- Fallen through the world: it stands where the arena built it.
				root.AssemblyLinearVelocity = Vector3.zero
				root.AssemblyAngularVelocity = Vector3.zero
				root.CFrame = body.home
			end
		end
		if root.CFrame ~= body.lastPose then
			-- Invalidate the vacated cells and the new footprint, including
			-- rotations in place. Only awake bodies reach this step.
			local changed = Arena.onFootprintChanged
			if changed then
				changed(cover)
			end
			body.lastPose = root.CFrame
			cover.position = Relief.level(root.CFrame:PointToWorldSpace(body.middle))
			if body.hit then
				body.hit.CFrame = root.CFrame + (Relief.level(root.Position) - root.Position)
			end
			if changed then
				changed(cover)
			end
		end
		local still = root.AssemblyLinearVelocity.Magnitude < REST_SPEED * M
			and root.AssemblyAngularVelocity.Magnitude < REST_TURN
		body.stillFor = if still and not touched then body.stillFor + dt else 0
		if body.stillFor >= REST_WINDOW then
			setOwner(body, nil)
			root.AssemblyLinearVelocity = Vector3.zero
			root.AssemblyAngularVelocity = Vector3.zero
			setAnchored(body, true)
		end
	end
end

-- Studio checks' hold on the bodies, as DebugHook's on the match (Studio's scripts have
-- module caches of their own): `SloppyTeeth:Invoke("hit", id, weapon, dx, dz, height)`
-- shoves cover `id` as a round of `weapon` flying along (dx, dz) at `height` metres
-- would; `("blast", x, z, radius, power)` (metres) blasts; `("watch", id, seconds)`
-- yields for `seconds` and reports how far the body went, its highest rise and tilt,
-- and whether it lies anchored again.
local function studioHook()
	local hook = Instance.new("BindableFunction")
	hook.Name = "SloppyTeeth"
	hook.OnInvoke = function(command: string, ...: any): any
		refresh()
		local args = { ... }
		if command == "blast" then
			MovableCover.blast(Vector3.new(args[1] * M, 0, args[2] * M), args[3] * M, args[4])
			return "blasted"
		end
		local cover = Arena.covers[args[1]]
		local body = cover and bodies[cover]
		if not body then
			return "no tooth"
		end
		local root = body.root
		if command == "hit" then
			local dir = Vector3.new(args[3], 0, args[4]).Unit
			local middle = root.Position
			local at = Vector3.new(middle.X, args[5] * M, middle.Z) - dir * body.size.X / 2
			MovableCover.hit(cover, args[2], dir * 100, at)
			return "hit"
		elseif command == "watch" then
			local start = root.Position
			local rise, tilt, elapsed = 0, 0, 0
			while elapsed < args[2] do
				elapsed += RunService.Heartbeat:Wait()
				rise = math.max(rise, root.Position.Y - start.Y)
				tilt =
					math.max(tilt, math.deg(math.acos(math.clamp(root.CFrame.UpVector.Y, -1, 1))))
			end
			local moved = (root.Position - start) / M
			return string.format(
				"moved x %.3f z %.3f m, rise %.3f m, peak tilt %.1f deg, anchored %s, owner %s",
				moved.X,
				moved.Z,
				rise / M,
				tilt,
				tostring(body.anchored),
				tostring(body.owner)
			)
		end
		return "unknown command"
	end
	hook.Parent = game:GetService("ServerStorage")
end

if RunService:IsServer() then
	RunService.Heartbeat:Connect(step)
	Players.PlayerRemoving:Connect(function(player)
		for _, body in bodies do
			if body.owner == player then
				setOwner(body, nil)
			end
		end
	end)
	if RunService:IsStudio() then
		studioHook()
	end
end

return MovableCover
