--!strict
-- One punchy caption and a small ring of hit numbers. No per-hit GUI creation,
-- connections or delayed tasks that could follow a player into the next round.
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Arcade = require(Shared.Arcade)
local K = require(script.Parent.HudKit)
local UI = require(script.Parent.RoundUI)
local Sounds = require(script.Parent.Sounds)

local Impact = {}
local NUMBERS = 8
local FLOAT_SECONDS = 0.78
local CAPTION_SECONDS = 1.55
local COMBINE_SECONDS = 0.1
local HEAVY_HIT = 35
local RISE = 56

type Hit = {
	label: TextLabel,
	scale: UIScale,
	point: Vector3,
	born: number,
	target: number?,
	amount: number,
}
local hits: { Hit } = {}
local nextHit = 1
local caption: Frame
local captionScale: UIScale
local title: TextLabel
local detail: TextLabel
local shine: (Color3) -> ()
local rim: Frame
local started = -math.huge

function Impact.init(layer: Frame)
	for _ = 1, NUMBERS do
		local label = UI.text(layer, "", 0, 0, 96, 44, 25, K.GOLD_HOT, true, true)
		label.Name = "Damage"
		label.AnchorPoint = Vector2.new(0.5, 0.5)
		label.Visible = false
		K.create("UIStroke", { Color = K.INK_1, Thickness = 2, Parent = label })
		table.insert(hits, {
			label = label,
			scale = K.create("UIScale", { Parent = label }),
			point = Vector3.zero,
			born = -math.huge,
			amount = 0,
		})
	end
	caption = K.create("Frame", {
		Name = "Callout",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.69),
		Size = UDim2.fromOffset(412, 84),
		Visible = false,
		BackgroundColor3 = K.WHITE,
		Parent = layer,
	}, { K.hgradient({ { 0, K.INK_0 } }, { { 0, 0 }, { 0.18, 0.91 }, { 0.82, 0.91 }, { 1, 0 } }) })
	captionScale = K.create("UIScale", { Parent = caption })
	shine = UI.rays(caption, 148)
	rim = K.rect(caption, 76, 81, 260, 3, K.GOLD)
	K.hgradient({ { 0, K.WHITE } }, { { 0, 0 }, { 0.3, 1 }, { 0.7, 1 }, { 1, 0 } }).Parent = rim
	title = UI.text(caption, "", 0, -3, 412, 57, 41, K.GOLD, true, true)
	K.create("UIStroke", { Color = K.INK_1, Thickness = 2.5, Parent = title })
	detail = UI.text(caption, "", 12, 51, 388, 24, 15, K.WHITE, false, true)
end

function Impact.announce(text: string, subtext: string, color: Color3)
	started = os.clock()
	title.Text = text
	title.TextColor3 = color
	detail.Text = subtext
	rim.BackgroundColor3 = color
	shine(color)
end

function Impact.elimination(line: any)
	local tier = Arcade.tier(line.streak)
	local special = line.firstKO or line.multi >= 2 or tier > 1
	local color = if tier == 3 then K.hex(0xff8758) elseif special then K.GOLD else K.TEXT_LABEL
	local feats = line.feats or ""
	Impact.announce(
		Arcade.headline(line.multi, line.streak, line.firstKO == true),
		if feats ~= "" then feats else line.victim or "",
		color
	)
	Sounds.play(
		if special then "promotion" else "pickup",
		nil,
		nil,
		1 + 0.07 * math.min(4, line.multi - 1) + 0.06 * (tier - 1)
	)
end

local function showAmount(hit: Hit)
	local heavy = hit.amount >= HEAVY_HIT
	hit.label.Text = "−" .. math.ceil(hit.amount)
	hit.label.TextColor3 = if heavy then K.hex(0xff9658) else K.GOLD_HOT
	K.setTextSize(hit.label, if heavy then 32 else 25)
end

function Impact.damage(target: number, point: Vector3?, amount: number)
	if not point then
		return
	end
	local now = os.clock()
	for _, hit in hits do
		if hit.target == target and now - hit.born < COMBINE_SECONDS then
			hit.amount += amount
			showAmount(hit)
			return
		end
	end
	local hit = hits[nextHit]
	nextHit = nextHit % NUMBERS + 1
	hit.born, hit.point, hit.target, hit.amount = now, point, target, amount
	showAmount(hit)
end

function Impact.update(now: number, shown: boolean, phone: boolean)
	local age = now - started
	caption.Visible = shown and age < CAPTION_SECONDS
	if caption.Visible then
		local t = math.min(1, age / 0.24)
		local settle = 0.64 + 0.36 * t + 0.36 * math.sin(math.pi * t)
		caption.Rotation = -5 * (1 - t)
		captionScale.Scale = (if phone then 0.64 else 1)
			* settle
			* math.min(1, (CAPTION_SECONDS - age) / 0.15)
	end
	if not shown then
		started = -math.huge
	end
	local camera = workspace.CurrentCamera
	for index, hit in hits do
		if not shown then
			hit.born = -math.huge
		end
		local t = (now - hit.born) / FLOAT_SECONDS
		if t < 1 then
			local point, visible = camera:WorldToViewportPoint(hit.point)
			hit.label.Visible = visible
			if visible then
				local size = camera.ViewportSize
				hit.label.Position = UDim2.new(
					point.X / size.X,
					if index % 2 == 0 then 13 else -13,
					point.Y / size.Y,
					-32 - RISE * t
				)
				hit.label.TextTransparency = math.max(0, (t - 0.55) / 0.45)
				hit.scale.Scale = (if phone then 0.75 else 1)
					* (1 + 0.32 * math.sin(math.pi * math.min(1, t * 4)))
					* (1 - hit.label.TextTransparency)
			end
		elseif hit.label.Visible then
			hit.label.Visible = false
		end
	end
end

return Impact
