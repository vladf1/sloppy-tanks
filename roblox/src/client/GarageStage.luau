--!strict
-- A single local turntable. No changes to Workspace, the player's character
-- or the battle camera. The avatar stays on its own mark as the vehicle spins.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Input = game:GetService("UserInputService")
local Career = require(ReplicatedStorage.Shared.Career)
local TankFinish = require(ReplicatedStorage.Shared.TankFinish)
local K = require(script.Parent.HudKit)
local Style = require(script.Parent.TankStyle)
local Parts = require(script.Parent.HudSetupParts)
local OpeningAssets = require(script.Parent.OpeningAssets)
local Stage = {}
local make, hex = K.create, K.hex
local SPIN = math.rad(13)
local REST = 2
local RETRY_SECONDS = 0.2
local CENTER = Vector3.new(1.05, 0, 0)
local CAM_YAW = math.rad(121)
-- Aim past the avatar on the left when previewing the track guards.
local PAINT_YAW = math.rad(146)
-- Big Rig's longer muzzle meets the avatar's boots at the usual angle.
local HEAVY_PAINT_YAW = math.rad(155)

local function solid(parent: Instance, size: Vector3, at: CFrame, color: Color3): Part
	local p = Instance.new("Part")
	p.Anchored = true
	p.CanCollide = false
	p.CanTouch = false
	p.CanQuery = false
	p.Material = Enum.Material.SmoothPlastic
	p.Color = color
	p.Size = size
	p.CFrame = at
	p.Parent = parent
	return p
end
local function stand(world: WorldModel)
	local function disk(radius: number, y: number, color: number)
		local disc = solid(
			world,
			Vector3.new(0.23, radius * 2, radius * 2),
			CFrame.new(CENTER + Vector3.yAxis * y) * CFrame.Angles(0, 0, math.pi / 2),
			hex(color)
		)
		disc.Shape = Enum.PartType.Cylinder
		return disc
	end
	disk(9.5, -0.62, 0x091326)
	disk(9.45, -0.42, 0x36c7ff).Material = Enum.Material.Neon
	disk(9.5, -0.25, 0x172c49)
	disk(9.1, -0.12, 0x294565)
	disk(8.46, -0.105, 0x0d2038)
	disk(8.38, -0.095, 0x243955)
	for i = 0, 39 do
		local cf = CFrame.new(CENTER) * CFrame.Angles(0, i * math.pi / 20, 0)
		solid(
			world,
			Vector3.new(if i % 5 == 0 then 0.69 else 0.2, 0.06, 0.36),
			cf * CFrame.new(0, 0, 8.78),
			hex(if i % 5 == 0 then 0xb68a47 else 0x63809c)
		)
	end
end

-- Cache only the local player's display copy. Loading an outfit can outlive
-- the screen that requested it or fail for a Studio test user.
local avatar: Model? = nil
local loading = false
-- A freshly assembled R15 avatar can have the dynamic head at the old
-- neck height until its first physics step. A viewport never takes that step.
local function fitHead(driver: Model)
	local torso = driver:FindFirstChild("UpperTorso")
	local head = driver:FindFirstChild("Head")
	local neck = torso and torso:FindFirstChild("NeckRigAttachment")
	local base = head and head:FindFirstChild("NeckRigAttachment")
	if
		not head
		or not head:IsA("BasePart")
		or not neck
		or not neck:IsA("Attachment")
		or not base
		or not base:IsA("Attachment")
	then
		return
	end
	head.CFrame = neck.WorldCFrame * base.CFrame:Inverse()
	for _, child in driver:GetDescendants() do
		if child:IsA("Weld") and child.Part1 == head and child.Part0 then
			child.Part0.CFrame = head.CFrame * child.C1 * child.C0:Inverse()
		end
	end
end

local function loadDriver(world: WorldModel, fallback: ImageLabel)
	local user = Players.LocalPlayer.UserId
	if user <= 0 then
		return
	end
	if not avatar and not loading then
		loading = true
		local ok, driver = pcall(function()
			return Players:CreateHumanoidModelFromUserIdAsync(user)
		end)
		if ok and driver then
			for _, child in driver:GetDescendants() do
				if child:IsA("BasePart") then
					child.Anchored = true
				elseif child:IsA("LuaSourceContainer") or child:IsA("Tool") then
					child:Destroy()
				end
			end
			fitHead(driver)
			local height = driver:GetExtentsSize().Y
			driver:ScaleTo(driver:GetScale() * 5.4 / math.max(1, height))
			driver:PivotTo(CFrame.Angles(0, math.rad(160), 0))
			fitHead(driver)
			local frame, size = driver:GetBoundingBox()
			driver:PivotTo(
				driver:GetPivot() + Vector3.new(-7.25, size.Y / 2 + 0.04, 3.3) - frame.Position
			)
			avatar = driver
		end
		loading = false
	elseif loading then
		for _ = 1, 80 do
			if not loading or not world.Parent then
				break
			end
			task.wait(0.1)
		end
	end
	if avatar and world.Parent then
		local driver = avatar:Clone()
		driver.Name = "Driver"
		driver.Parent = world
		fallback.Visible = false
	end
end

-- Trails need movement to emit in a battle. Show their colours on the static
-- preview as two tapered streaks behind the tracks.
local function paintTrail(model: Model, id: string)
	TankFinish.apply(model, id, true)
	local previous = model:FindFirstChild("TrailPreview")
	if previous then
		previous:Destroy()
	end
	local item = Career.find(id, math.huge)
	local hull = model.PrimaryPart
	if not item or id == "Stock" or not hull then
		return
	end
	local folder = make("Folder", { Name = "TrailPreview", Parent = model })
	local start, finish = hex(item.from), hex(item.to)
	local middle = TankFinish.midpoint(item.id, start, finish)
	for _, side in { -1, 1 } do
		for i = 0, 5 do
			local p = solid(
				folder,
				Vector3.new(hull.Size.X * (0.19 - i * 0.023), 0.08, 0.63),
				hull.CFrame
					* CFrame.new(
						side * hull.Size.X * 0.39,
						-hull.Size.Y * 0.48,
						hull.Size.Z * 0.48 + i * 0.63
					),
				if i < 3 then start:Lerp(middle, i / 2) else middle:Lerp(finish, (i - 3) / 2)
			)
			p.Material = Enum.Material.Neon
			p.Transparency = i / 8
		end
	end
end

function Stage.build(parent: Frame, team: number, hangar: boolean?)
	local inset = if hangar then 0 else 49
	local center = if hangar then Vector3.zero else CENTER
	-- Viewports do not cast shadows. Layer three overlapping soft spots
	-- along the track footprint and project them through the preview camera.
	local spots: { Frame } = {}
	if hangar then
		for _ = 1, 3 do
			local spot = Parts.radial(parent, Vector2.zero, Vector2.new(1, 1), hex(0x020c21), 0.94)
			spot.Visible = false
			table.insert(spots, spot)
		end
	end
	local view = make("ViewportFrame", {
		Name = "Turntable",
		Size = UDim2.new(1, 0, 1, -inset),
		Position = UDim2.fromOffset(0, inset),
		BackgroundTransparency = 1,
		-- The warm doorway washes the blue armour towards grey. Keep its
		-- shadows cooler without tinting the red team or its white insignia.
		Ambient = hex(if team == 1 then 0x7098e2 elseif hangar then 0x98bcf0 else 0x88abda),
		LightColor = hex(if team == 1 then 0xfff8ee else 0xfff2dc),
		LightDirection = if not hangar
			then Vector3.new(0.85, -1, -0.48)
			elseif team == 1 then Vector3.new(0.7, -1, -0.65)
			else Vector3.new(0.22, -1, -1.04),
		Active = true,
		Parent = parent,
	})
	local world = make("WorldModel", { Parent = view })
	-- The shallower hangar angle also keeps the garage's flag and trail
	-- inside the frame as they pass the far and near edges of the stand.
	local camera = make("Camera", {
		CFrame = CFrame.lookAt(Vector3.new(0, 15, 31), Vector3.new(0, 2, 0)),
		Parent = view,
	})
	view.CurrentCamera = camera
	if not hangar then
		stand(world)
		local pad = solid(
			world,
			Vector3.new(0.22, 3.7, 3.7),
			CFrame.new(-7.25, -0.08, 3.3) * CFrame.Angles(0, 0, math.pi / 2),
			hex(0x0a1626)
		)
		pad.Shape = Enum.PartType.Cylinder
		local fallback = make("ImageLabel", {
			Name = "Portrait",
			Size = UDim2.fromScale(0.19, 0.38),
			Position = UDim2.fromScale(0.07, 0.32),
			ScaleType = Enum.ScaleType.Fit,
			BackgroundTransparency = 1,
			Image = "rbxthumb://type=Avatar&id=" .. Players.LocalPlayer.UserId .. "&w=420&h=420",
			Parent = parent,
		})
		task.spawn(loadDriver, world, fallback)
	end
	local tank: Model? = nil
	local yaw = if hangar then CAM_YAW else PAINT_YAW
	local held: InputObject? = nil
	local last = 0
	local pause = REST
	local focal = 0
	local function pose()
		if tank and tank.PrimaryPart then
			tank:PivotTo(
				CFrame.new(center + Vector3.yAxis * (tank.PrimaryPart.Size.Y / 2 + 0.1))
					* CFrame.Angles(0, yaw, 0)
			)
			local hull = tank.PrimaryPart
			for i, spot in spots do
				local ground = hull.CFrame:PointToWorldSpace(
					Vector3.new(0, -hull.Size.Y / 2, (i - 2) * hull.Size.Z * 0.3)
				)
				local point = camera.CFrame:PointToObjectSpace(ground)
				local scale = focal / -point.Z
				spot.Position = UDim2.new(0.5, point.X * scale, 0.5, -point.Y * scale)
				spot.Visible = true
				local radius = hull.Size.X * scale
				local image = spot:FindFirstChildOfClass("ImageLabel") :: ImageLabel
				image.Size = UDim2.fromOffset(radius * 1.85, radius * 0.76)
			end
		end
	end
	view.InputBegan:Connect(function(event: InputObject)
		if
			event.UserInputType == Enum.UserInputType.MouseButton1
			or event.UserInputType == Enum.UserInputType.Touch
		then
			held = event
			last = event.Position.X
		end
	end)
	local drag = Input.InputChanged:Connect(function(event)
		if
			held
			and (
				event == held
				or (
					held.UserInputType == Enum.UserInputType.MouseButton1
					and event.UserInputType == Enum.UserInputType.MouseMovement
				)
			)
		then
			yaw += (event.Position.X - last) * math.pi * 2 / math.max(1, view.AbsoluteSize.X)
			last = event.Position.X
			pose()
		end
	end)
	local release = Input.InputEnded:Connect(function(event)
		if held and (event == held or event.UserInputType == Enum.UserInputType.MouseButton1) then
			held = nil
			pause = REST
		end
	end)
	-- In the hangar, keep the cannon in profile until a drag and let the
	-- player compare vehicles from the same angle. Only the garage spins.
	local spin: RBXScriptConnection? = nil
	if not hangar then
		spin = RunService.RenderStepped:Connect(function(dt)
			if held or not parent.Visible then
				return
			end
			if pause > 0 then
				pause -= dt
				return
			end
			yaw = (yaw + dt * SPIN) % (2 * math.pi)
			pose()
		end)
	end
	local retry: thread? = nil
	local loaded: RBXScriptConnection? = nil
	local function stopWaiting()
		if loaded then
			loaded:Disconnect()
			loaded = nil
		end
		if retry then
			task.cancel(retry)
			retry = nil
		end
	end
	view.Destroying:Once(function()
		stopWaiting()
		drag:Disconnect()
		release:Disconnect()
		if spin then
			spin:Disconnect()
		end
	end)
	local lastVehicle, lastPaint, lastFlag, lastTrail
	local function draw(id: string, paint: string, flag: string, trail: string): boolean
		if not tank or id ~= lastVehicle then
			-- Big Rig sweeps a wider circle as it turns. Allow room
			-- for its full silhouette even when passing broadside.
			camera.FieldOfView = if id == "Heavy" then 31 else 26
			if hangar then
				focal = parent.Size.Y.Offset / (2 * math.tan(math.rad(camera.FieldOfView / 2)))
			end
			local templates = ReplicatedStorage:FindFirstChild("GarageTanks")
			local source = templates and templates:FindFirstChild(id .. team)
			-- The invisible hull can arrive first. A clone never receives the
			-- remaining parts, so wait for the entire static template.
			if
				not source
				or not source:IsA("Model")
				or not source.PrimaryPart
				or not OpeningAssets.previewReady(source)
				or #source:GetDescendants() ~= source:GetAttribute("PreviewDescendants")
			then
				if tank then
					tank:Destroy()
					tank = nil
					lastVehicle = nil
					for _, spot in spots do
						spot.Visible = false
					end
				end
				return false
			end
			local copy = source:Clone()
			local hull = copy.PrimaryPart :: BasePart
			if not hangar then
				local shadow = solid(
					copy,
					Vector3.new(hull.Size.X * 0.91, 0.035, hull.Size.Z * 0.74),
					hull.CFrame * CFrame.new(0, -hull.Size.Y / 2 - 0.04, 0),
					hex(0x061020)
				)
				shadow.Transparency = 0.42
			end
			if tank then
				tank:Destroy()
			end
			tank = copy
			pose()
			copy.Parent = world
		end
		local shown = tank :: Model
		if id ~= lastVehicle or paint ~= lastPaint or flag ~= lastFlag then
			Style.apply(shown, paint, flag, true)
		end
		if id ~= lastVehicle or trail ~= lastTrail then
			paintTrail(shown, trail)
		end
		lastVehicle, lastPaint, lastFlag, lastTrail = id, paint, flag, trail
		return true
	end
	local lastSlot: string? = nil
	return function(id: string, paint: string, flag: string, trail: string, slot: string?)
		-- The front three-quarter view hides the trails and puts the pennant
		-- almost edge-on. Face a new selection toward the viewer, but preserve
		-- a manual rotation across status updates and vehicle changes.
		local angle
		if slot == "Paint" and (slot ~= lastSlot or (id == "Heavy" and yaw == PAINT_YAW)) then
			angle = if id == "Heavy" then HEAVY_PAINT_YAW else PAINT_YAW
		elseif slot == "Paint" and paint ~= lastPaint then
			-- Give each swatch the same viewing time at the driver's chosen angle.
			pause = REST
		elseif
			slot == "Trail"
			and trail ~= "Stock"
			and (slot ~= lastSlot or trail ~= lastTrail)
		then
			angle = math.rad(56)
		elseif slot == "Flag" and flag ~= "Stock" and (slot ~= lastSlot or flag ~= lastFlag) then
			angle = math.rad(35)
		end
		lastSlot = slot
		if angle then
			yaw, pause = angle, REST
			pose()
		end
		stopWaiting()
		if draw(id, paint, flag, trail) then
			return
		end
		-- Wake on the selected preload. A template can also replicate after
		-- the opening pass has finished, without a preload notification.
		local function complete()
			if world.Parent and not draw(id, paint, flag, trail) then
				return false
			end
			stopWaiting()
			return true
		end
		local function poll()
			retry = nil
			if not complete() then
				retry = task.delay(RETRY_SECONDS, poll)
			end
		end
		loaded = OpeningAssets.previewLoaded:Connect(function(name)
			if name == id .. team then
				complete()
			end
		end)
		retry = task.delay(RETRY_SECONDS, poll)
	end
end
return Stage
