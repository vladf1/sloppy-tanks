--!strict
-- The preview and the arena wear the same painted track guards and pennant.
-- Only the client builds these. Never add a collider or change the team turret.
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local Shared = game:GetService("ReplicatedStorage").Shared
local Career = require(Shared.Career)
local TankGeometry = require(Shared.TankGeometry)
local Style = {}
local function hex(n: number): Color3
	return Color3.fromHex(string.format("%06x", n))
end
local PULSE = TweenInfo.new(1.15, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true)
local function clear(model: Model)
	local old = model:FindFirstChild("Customs")
	if old then
		old:Destroy()
	end
end

function Style.apply(model: Model, paintId: string, flagId: string, preview: boolean)
	clear(model)
	local hull = model.PrimaryPart
	if not hull or model:GetAttribute("Wreck") or (paintId == "Stock" and flagId == "Stock") then
		return
	end
	local folder = Instance.new("Folder")
	folder.Name = "Customs"
	local w, h, d = hull.Size.X, hull.Size.Y, hull.Size.Z
	local function panel(
		name: string,
		size: Vector3,
		offset: CFrame,
		color: number,
		glow: boolean?
	): Part
		local p = Instance.new("Part")
		p.Name = name
		p.Size = size
		p.Color = hex(color)
		p.Material = if preview and glow then Enum.Material.Neon else Enum.Material.SmoothPlastic
		p.CastShadow = false
		p.CanCollide = false
		p.CanQuery = false
		p.CanTouch = false
		p.Massless = true
		p.Anchored = preview
		p.CFrame = hull.CFrame * offset
		if not preview then
			local joint = Instance.new("WeldConstraint")
			joint.Part0 = hull
			joint.Part1 = p
			joint.Parent = p
		end
		p.Parent = folder
		return p
	end
	local paint = Career.item("Paint", paintId, math.huge)
	if paint and paint.id ~= "Stock" then
		local lava = paint.id == "Lava"
		local arctic = paint.id == "Arctic"
		local rally = paint.id == "Rally"
		local y, width = TankGeometry.fender(model:GetAttribute("Vehicle") or "Balanced", h)
		-- Wrap just the lip, leaving the original bolted plates, armour blocks
		-- and team insignia visible from the side. Sink the paint into the plate.
		local lip = 0.055
		for _, side in { -1, 1 } do
			local x = side * (w - width) / 2
			local base = if lava then 0x341d2a else paint.to
			panel("Guard", Vector3.new(width, 0.10, d * 0.84), CFrame.new(x, y + 0.02, 0), base)
			panel(
				"Piping",
				Vector3.new(lip, if paint.id == "Honor" then 0.18 else 0.16, d * 0.76),
				CFrame.new(side * (w / 2 + lip / 3), y - 0.025, 0),
				paint.from,
				lava
			)
			if paint.id == "Honor" then
				-- Two forward-facing chevrons on each guard, clear of the turret.
				for _, z in { -0.26, 0.26 } do
					for _, arm in { -1, 1 } do
						panel(
							"Chevron",
							Vector3.new(width * 0.50, 0.06, width * 0.30),
							CFrame.new(x + arm * width * 0.18, y + 0.09, d * z)
								* CFrame.Angles(0, -arm * 0.65, 0),
							paint.from
						)
					end
				end
				continue
			elseif paint.id == "Ace" then
				-- Mirror the gold service diamond between two pairs of swept
				-- turquoise flashes. The turret remains entirely team-painted.
				local edge = width * 0.60
				panel(
					"Diamond",
					Vector3.new(edge, 0.06, edge),
					CFrame.new(x, y + 0.09, 0) * CFrame.Angles(0, math.pi / 4, 0),
					0xffcf54
				)
				for _, i in { -2, -1, 1, 2 } do
					local outer = math.abs(i) == 2
					panel(
						"Wing",
						Vector3.new(width * 0.84, 0.06, d * (if outer then 0.025 else 0.042)),
						CFrame.new(x, y + 0.09, d * (if outer then 0.28 else 0.17) * math.sign(i))
							* CFrame.Angles(0, -side * math.sign(i) * 0.5, 0),
						paint.from,
						not outer
					)
				end
				continue
			end
			for i = -2, 2 do
				local z = d * i * 0.16
				local color = if arctic and i % 2 == 0 then 0x7aaad6 else paint.from
				local tilt = if arctic
					then 0
					elseif rally then 0.42
					else (if i % 2 == 0 then 0.67 else -0.56)
				local span = if arctic then 0.127 elseif rally then 0.045 else 0.04
				local mark = panel(
					"Stripe",
					Vector3.new(width * (if arctic then 0.90 else 0.80), 0.06, d * span),
					CFrame.new(x, y + 0.09, z) * CFrame.Angles(0, side * tilt, 0),
					color,
					lava or paint.id == "Orchid"
				)
				if lava then
					if i % 2 == 0 then
						mark.Color = hex(paint.to)
					end
					if preview then
						TweenService:Create(
							mark,
							PULSE,
							{ Color = hex(if i % 2 == 0 then paint.from else paint.to) }
						):Play()
					end
				elseif arctic then
					panel(
						"Camo",
						Vector3.new(width * 0.37, 0.045, d * 0.069),
						CFrame.new(x + side * width * 0.19, y + 0.13, z + d * 0.044),
						if i % 2 == 0 then paint.from else 0x233754
					)
				end
			end
		end
	end
	local flag = Career.item("Flag", flagId, math.huge)
	if flag and flag.id ~= "Stock" then
		local x, z = w * 0.365, d * 0.405
		-- The pennant follows a raked aerial. Give the cloth a permanent
		-- wind fold with rigid sections, avoiding per-frame joints or cloth.
		local top = h * 0.5 + w * 0.93
		local mast = CFrame.new(x, 0, z) * CFrame.Angles(math.rad(7), 0, 0)
		panel("Mast", Vector3.new(0.12, top, 0.12), mast * CFrame.new(0, top / 2, 0), 0x232937)
		panel("Finial", Vector3.one * 0.23, mast * CFrame.new(0, top, 0), flag.from, true).Shape =
			Enum.PartType.Ball
		local root = mast * CFrame.new(0, top - 0.16, 0) * CFrame.Angles(0, math.rad(-45), 0)
		local unit = w * 0.089
		local function cloth(
			frame: CFrame,
			cols: number,
			rows: number,
			color: number,
			printed: boolean?
		)
			panel(
				"Flag",
				Vector3.new(unit * cols, unit * rows, if printed then 0.095 else 0.055),
				frame,
				color
			)
		end
		local function at(col: number, row: number): CFrame
			return root * CFrame.new(col * unit, -row * unit, 0)
		end
		if flag.id == "Checkers" then
			for _ = 1, 2 do
				cloth(at(1, 1.5), 2, 3, flag.to)
				for row = 0, 2 do
					cloth(at(row % 2 + 0.5, row + 0.5), 1, 1, flag.from, true)
				end
				root = at(2, 0) * CFrame.Angles(0, math.rad(30), 0)
			end
		elseif flag.id == "Stars" then
			cloth(at(2.5, 1.5), 5, 3, flag.to)
			for _, col in { 1.65, 3.35 } do
				for _, row in { 0.85, 2.15 } do
					cloth(
						at(col, row) * CFrame.Angles(0, 0, math.pi / 4),
						0.76,
						0.76,
						flag.from,
						true
					)
				end
			end
		elseif flag.id == "Royal" then
			cloth(at(2.5, 1.5), 5, 3, flag.to)
			cloth(at(2.5, 1.95), 3, 0.9, flag.from, true)
			for col = 1, 3 do
				local height = if col == 2 then 1.1 else 0.75
				cloth(at(col + 0.5, 1.5 - height / 2), 0.64, height, flag.from, true)
			end
		elseif flag.id == "Ember" then
			cloth(at(2.5, 1.5), 5, 3, flag.to)
			-- A three-point flame with a darker coal at its foot.
			for i = -1, 1 do
				local height = if i == 0 then 1.98 else 1.32
				cloth(
					at(2.5 + i * 0.72, 2.46 - height / 2)
						* CFrame.Angles(0, 0, math.rad(i * 14 - 17)),
					0.78,
					height,
					flag.from,
					true
				)
			end
			panel(
				"Coal",
				Vector3.new(unit * 0.77, unit * 0.77, 0.13),
				at(2.23, 2.08) * CFrame.Angles(0, 0, math.pi / 4),
				0xff6a23
			)
		elseif flag.id == "Comet" then
			cloth(at(2.5, 1.5), 5, 3, flag.to)
			cloth(at(1.22, 1.5), 2.44, 0.42, flag.from, true)
			cloth(at(3.08, 1.5) * CFrame.Angles(0, 0, math.pi / 4), 1.52, 1.52, flag.from, true)
		else
			cloth(at(1.15, 1.5), 2.3, 3, flag.to)
			root = at(2.3, 0) * CFrame.Angles(0, math.rad(15), 0)
			cloth(at(0.26, 1.5), 0.52, 3, 0xffffff)
			root = at(0.52, 0) * CFrame.Angles(0, math.rad(15), 0)
			cloth(at(1.1, 1.5), 2.2, 3, flag.from)
		end
	end
	folder.Parent = model
end

function Style.init()
	local tanks = workspace:WaitForChild("Tanks")
	local function dress(model: Model, player: Player)
		-- A mast behind the driver's seat would cross the reticle when looking back.
		local match = game.ReplicatedStorage:FindFirstChild("Match")
		local hideFlag = player == Players.LocalPlayer
			and match
			and match:GetAttribute("Camera") == "Cockpit"
		Style.apply(
			model,
			player:GetAttribute("CareerPaint") or "Stock",
			if hideFlag then "Stock" else player:GetAttribute("CareerFlag") or "Stock",
			false
		)
	end
	local function watch(player: Player)
		local function refresh()
			for _, model in tanks:GetChildren() do
				if model:IsA("Model") and model:GetAttribute("OwnerUserId") == player.UserId then
					dress(model, player)
				end
			end
		end
		player:GetAttributeChangedSignal("CareerPaint"):Connect(refresh)
		player:GetAttributeChangedSignal("CareerFlag"):Connect(refresh)
		refresh()
	end
	local function spawnTank(model: Instance)
		if not model:IsA("Model") or model:GetAttribute("IsBot") then
			return
		end
		local function refresh()
			local id = model:GetAttribute("OwnerUserId")
			local player = id and Players:GetPlayerByUserId(id)
			if player then
				dress(model, player)
			end
		end
		model:GetAttributeChangedSignal("Wreck"):Connect(function()
			clear(model)
		end)
		model:GetPropertyChangedSignal("PrimaryPart"):Connect(refresh)
		refresh()
	end
	Players.PlayerAdded:Connect(watch)
	tanks.ChildAdded:Connect(spawnTank)
	for _, player in Players:GetPlayers() do
		watch(player)
	end
	for _, model in tanks:GetChildren() do
		spawnTank(model)
	end
end
return Style
