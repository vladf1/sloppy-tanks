--!strict
-- The preview and the arena wear the same painted track guards and pennant.
-- Only the client builds these. Never add a collider or change the team turret.
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local Career = require(game:GetService("ReplicatedStorage").Shared.Career)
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
		for _, side in { -1, 1 } do
			local x = side * w * 0.414
			local y = h * 0.54
			local base = if lava then 0x341d2a else paint.to
			panel("Guard", Vector3.new(w * 0.21, 0.18, d * 0.84), CFrame.new(x, y, 0), base)
			panel(
				"Skirt",
				Vector3.new(0.12, h * 0.41, d * 0.77),
				CFrame.new(side * w * 0.512, y - h * 0.20, 0),
				base
			)
			-- Carry the accent around the outside edge so it also reads from the side.
			panel(
				"Piping",
				Vector3.new(0.07, 0.14, d * 0.76),
				CFrame.new(side * w * 0.526, y - h * 0.31, 0),
				paint.from,
				lava
			)
			for i = -2, 2 do
				local z = d * i * 0.16
				local color = if arctic and i % 2 == 0 then 0x7aaad6 else paint.from
				local tilt = if arctic
					then 0
					elseif rally then 0.42
					else (if i % 2 == 0 then 0.67 else -0.56)
				local span = if arctic then 0.127 elseif rally then 0.064 else 0.055
				local mark = panel(
					"Stripe",
					Vector3.new(w * 0.18, 0.06, d * span),
					CFrame.new(x, y + 0.102, z) * CFrame.Angles(0, side * tilt, 0),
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
						Vector3.new(w * 0.073, 0.045, d * 0.069),
						CFrame.new(x + side * w * 0.029, y + 0.14, z + d * 0.044),
						if i % 2 == 0 then paint.from else 0x233754
					)
				end
			end
		end
	end
	local flag = Career.item("Flag", flagId, math.huge)
	if flag and flag.id ~= "Stock" then
		local x, z = w * 0.365, d * 0.405
		local top = h * 0.5 + w * 0.93
		panel("Mast", Vector3.new(0.12, top, 0.12), CFrame.new(x, top / 2, z), 0x232937)
		panel("Finial", Vector3.one * 0.23, CFrame.new(x, top, z), flag.from, true).Shape =
			Enum.PartType.Ball
		local origin = CFrame.new(x, top - 0.16, z) * CFrame.Angles(0, math.rad(-32), 0)
		local unit = w * 0.089
		local function cloth(
			col: number,
			row: number,
			cols: number,
			rows: number,
			color: number,
			depth: number
		)
			panel(
				"Flag",
				Vector3.new(unit * cols, unit * rows, depth),
				origin * CFrame.new((col + cols / 2) * unit, -(row + rows / 2) * unit, 0),
				color
			)
		end
		cloth(0, 0, 5, 3, flag.to, 0.07)
		if flag.id == "Checkers" then
			for row = 0, 2 do
				for col = row % 2, 4, 2 do
					cloth(col, row, 1, 1, flag.from, 0.09)
				end
			end
		elseif flag.id == "Royal" then
			cloth(1, 1, 3, 1.5, flag.from, 0.09)
			for col = 1, 3 do
				cloth(col, 0.5, 0.55, 0.5, flag.from, 0.09)
			end
		elseif flag.id == "Comet" then
			cloth(0, 1.25, 2, 0.5, flag.from, 0.09)
			cloth(2, 0.75, 1.5, 1.5, flag.from, 0.09)
		else
			cloth(0, 0, 5, 1, flag.from, 0.09)
			cloth(0, 1, 5, 1, 0xffffff, 0.09)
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
