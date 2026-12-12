--!strict
-- One punchy caption and a small ring of hit numbers. No per-hit GUI creation,
-- connections or delayed tasks that could follow a player into the next round.
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Awards = require(Shared.RoundAwards)
local K = require(script.Parent.HudKit)
local UI = require(script.Parent.RoundUI)
local Sounds = require(script.Parent.Sounds)

local Impact = {}
local NUMBERS = 8
local FLOAT_SECONDS = 0.78
local CAPTION_SECONDS = 1.55
local COMBINE_SECONDS = 0.1
local STREAK_MIN = 3
local RISE = 44

type Hit =
	{ label: TextLabel, scale: UIScale, point: Vector3, born: number, target: number?, amount: number }
local hits: { Hit } = {}
local nextHit = 1
local caption: Frame
local captionScale: UIScale
local title: TextLabel
local detail: TextLabel
local started = -math.huge

function Impact.init(layer: Frame)
	for _ = 1, NUMBERS do
		local label = UI.text(layer, "", 0, 0, 96, 44, 25, K.GOLD_HOT, true, true)
		label.Name = "Damage"
		label.AnchorPoint = Vector2.new(0.5, 0.5)
		label.Visible = false
		K.create("UIStroke", { Color = K.INK_1, Thickness = 2, Parent = label })
		table.insert(
			hits,
			{
				label = label,
				scale = K.create("UIScale", { Parent = label }),
				point = Vector3.zero,
				born = -math.huge,
				amount = 0,
			}
		)
	end
	caption = K.create("Frame", {
		Name = "Callout",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.69),
		Size = UDim2.fromOffset(330, 78),
		Visible = false,
		BackgroundColor3 = K.WHITE,
		Parent = layer,
	}, { K.hgradient({ { 0, K.INK_0 } }, { { 0, 0 }, { 0.22, 0.88 }, { 0.78, 0.88 }, { 1, 0 } }) })
	captionScale = K.create("UIScale", { Parent = caption })
	title = UI.text(caption, "", 0, 0, 330, 48, 34, K.GOLD, true, true)
	detail = UI.text(caption, "", 0, 47, 330, 24, 16, K.WHITE, false, true)
end

function Impact.announce(text: string, subtext: string, color: Color3)
	started = os.clock()
	title.Text = text
	title.TextColor3 = color
	detail.Text = subtext
end

function Impact.elimination(multi: number, streak: number, victim: string)
	local text = if streak >= STREAK_MIN
		then string.format("%d ON A ROLL   /   %s", streak, victim)
		else victim
	Impact.announce(Awards.callout(multi), text, if multi >= 2 then K.GOLD else K.TEXT_LABEL)
	Sounds.play(if multi >= 2 then "promotion" else "pickup")
end

function Impact.damage(target: number, point: Vector3?, amount: number)
	if not point then
		return
	end
	local now = os.clock()
	for _, hit in hits do
		if hit.target == target and now - hit.born < COMBINE_SECONDS then
			hit.amount += amount
			hit.label.Text = "−" .. math.ceil(hit.amount)
			return
		end
	end
	local hit = hits[nextHit]
	nextHit = nextHit % NUMBERS + 1
	hit.born, hit.point, hit.target, hit.amount = now, point, target, amount
	hit.label.Text = "−" .. math.ceil(amount)
end

function Impact.update(now: number, shown: boolean, phone: boolean)
	local age = now - started
	caption.Visible = shown and age < CAPTION_SECONDS
	if caption.Visible then
		local t = math.min(1, age / 0.24)
		local settle = 0.64 + 0.36 * t + 0.36 * math.sin(math.pi * t)
		captionScale.Scale = (if phone then 0.7 else 1)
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
