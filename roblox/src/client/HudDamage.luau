--!strict
-- The one incoming-damage indicator (desktop/src/ui/hud.rs `damage_ring`).
-- Record the bearing at contact, then follow the viewer's projected position.
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Config = require(Shared.Config)
local DamageRing = require(Shared.DamageRing)
local Relief = require(Shared.Relief)
local Controls = require(script.Parent.Controls)
local FirstPerson = require(script.Parent.FirstPerson)
local HudArt = require(script.Parent.HudArt)
local HudKit = require(script.Parent.HudKit)

local HudDamage = {}

export type View = {
	hit: (Vector3, number) -> (),
	update: (number, BasePart?, boolean) -> (),
}

local function image(parent: Instance, name: string, position: UDim2, size: UDim2): ImageLabel
	return HudKit.create("ImageLabel", {
		Name = name,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = position,
		Size = size,
		BackgroundTransparency = 1,
		Parent = parent,
	})
end

function HudDamage.build(gui: ScreenGui, backdrop: ScreenGui): View
	local ring = HudKit.create("Frame", {
		Name = "DamageRing",
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Visible = false,
		Parent = gui,
	})
	local center = UDim2.fromScale(0.5, 0.15)
	local arcSize = UDim2.fromScale(0.75, 0.3)
	local arc = image(ring, "Arc", center, arcSize)
	local pulse = image(ring, "Pulse", center, arcSize)
	local pointer = image(ring, "Pointer", UDim2.new(0.5, 0, 0, -7), UDim2.fromOffset(24, 24))
	local glow = image(backdrop, "DamageGlow", UDim2.new(), UDim2.fromScale(0.68, 0.88))
	glow.Visible = false
	HudArt.paint(arc, "damage-arc", function()
		return DamageRing.arc(false)
	end)
	HudArt.paint(pulse, "damage-pulse", function()
		return DamageRing.arc(true)
	end)
	-- Where the client cannot allocate EditableImages, a red dot keeps the direction.
	local fallback = HudKit.rect(gui, 0, 0, 14, 14, HudKit.hex(0xff2a3a), 1, 7)
	fallback.AnchorPoint = Vector2.new(0.5, 0.5)
	fallback.Visible = false
	local hasPointer, hasGlow = false, false
	HudArt.paint(pointer, "damage-pointer", DamageRing.pointer, function(ready)
		hasPointer = ready
	end)
	HudArt.paint(glow, "damage-glow", DamageRing.glow, function(ready)
		hasGlow = ready
	end)

	local angle: number? = nil
	local started = 0
	local function hit(toSource: Vector3, now: number)
		local camera = workspace.CurrentCamera
		if camera then
			local bearing = DamageRing.angle(
				toSource,
				Controls.overheadView or camera.CFrame,
				if FirstPerson.inFirstPerson then FirstPerson.yaw else nil
			)
			if bearing then
				angle, started = bearing, now
			end
		end
	end

	local function update(now: number, hull: BasePart?, shown: boolean)
		local bearing = angle
		if not bearing then
			return
		end
		local alpha, size, boost = DamageRing.frame(now - started, gui.AbsoluteSize)
		local camera = workspace.CurrentCamera
		if not hull or alpha <= 0 or not camera or not shown then
			ring.Visible, glow.Visible, fallback.Visible = false, false, false
			if not hull or alpha <= 0 then
				angle = nil
			end
			return
		end
		-- view.rs viewer_ndc: one metre above the ground, without the HUD zoom.
		local at = hull.Position
		local point, visible =
			camera:WorldToViewportPoint(Relief.lift(Vector3.new(at.X, Config.M, at.Z)))
		local overhead = visible and FirstPerson.seatBlend == 0 and not FirstPerson.seatWanted
		ring.Visible = overhead
		glow.Visible = not overhead
		if overhead then
			-- WorldToViewportPoint and the device-safe HUD share an origin.
			-- AbsolutePosition also includes the Roblox top-bar inset.
			local pos = Vector2.new(point.X, point.Y)
			ring.Position = UDim2.fromOffset(pos.X, pos.Y)
			ring.Rotation = math.deg(bearing)
			ring.Size = UDim2.fromOffset(size, size)
			arc.ImageTransparency = 1 - alpha
			pulse.ImageTransparency = 1 - boost * alpha
			pointer.ImageTransparency = 1 - alpha
			fallback.Visible = not hasPointer
			if not hasPointer then
				local p = pos + Vector2.new(math.sin(bearing), -math.cos(bearing)) * (size / 2 + 7)
				fallback.Position = UDim2.fromOffset(p.X, p.Y)
			end
		else
			local edge = DamageRing.edge(bearing)
			glow.Position = UDim2.fromScale(edge.X, edge.Y)
			glow.ImageTransparency = 1 - alpha
			fallback.Visible = not hasGlow
			if not hasGlow then
				fallback.Position = UDim2.fromScale(edge.X, edge.Y)
			end
		end
		if fallback.Visible then
			fallback.BackgroundTransparency = 1 - alpha
		end
	end

	return { hit = hit, update = update }
end

return HudDamage
