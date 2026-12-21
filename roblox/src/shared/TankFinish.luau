--!strict
-- Cosmetic only. Keep the team hull and every physical part intact. Ribbons
-- follow the rear corners, and the barrel accent is visible from the seat.
local Career = require(game:GetService("ReplicatedStorage").Shared.Career)
local TankFinish = {}
local LIFETIME = 0.48

-- Shared by the standing garage swatches and the moving ribbons.
function TankFinish.midpoint(id: string, start: Color3, stop: Color3): Color3
	if id == "Aurora" then
		return Color3.fromRGB(36, 198, 255)
	elseif id == "Prism" then
		return Color3.fromRGB(255, 235, 70)
	elseif id == "Dust" then
		return Color3.fromRGB(255, 207, 84)
	end
	return start:Lerp(stop, 0.65)
end

function TankFinish.apply(model: Model, id: string?, preview: boolean?)
	local hull = model.PrimaryPart
	if not hull or model:GetAttribute("Wreck") then
		return
	end
	local item = Career.find(id, math.huge)
	if model:GetAttribute("Finish") == id then
		return
	end
	model:SetAttribute("Finish", id)
	for _, child in hull:GetChildren() do
		if child.Name == "FinishTrail" then
			child:Destroy()
		end
	end
	local stock = not item or item.id == "Stock"
	-- The blue mesh multiplies the bright yellow swatch toward green.
	local accent = if id == "Solar" then 0xffac42 elseif item then item.from else 0
	-- The crew mesh carries the white team emblem, command band and unit number.
	for _, part in model:GetChildren() do
		if part:IsA("MeshPart") and part.Name == "barrel" then
			if not stock then
				if not part:GetAttribute("OriginalColor") then
					part:SetAttribute("OriginalColor", part.Color)
					part:SetAttribute("OriginalMaterial", part.Material.Name)
				end
				part.Color = Color3.fromHex(string.format("%06x", accent))
				part.Material = if preview then Enum.Material.Neon else Enum.Material.SmoothPlastic
			elseif part:GetAttribute("OriginalColor") then
				part.Color = part:GetAttribute("OriginalColor")
				part.Material = Enum.Material[part:GetAttribute("OriginalMaterial")]
			end
		end
	end
	-- ViewportFrames use GarageStage's static swatches. Skip building live
	-- emitters and their attachments on the turntable.
	if stock or not item or preview then
		return
	end
	local start = Color3.fromHex(string.format("%06x", item.from))
	local stop = Color3.fromHex(string.format("%06x", item.to))
	local colors = ColorSequence.new({
		ColorSequenceKeypoint.new(0, start),
		ColorSequenceKeypoint.new(0.45, TankFinish.midpoint(item.id, start, stop)),
		ColorSequenceKeypoint.new(1, stop),
	})
	for _, side in { -1, 1 } do
		local function point(fraction: number)
			local a = Instance.new("Attachment")
			a.Name = "FinishTrail"
			a.Position =
				Vector3.new(side * hull.Size.X * fraction, -hull.Size.Y * 0.31, hull.Size.Z * 0.46)
			a.Parent = hull
			return a
		end
		local ribbon = Instance.new("Trail")
		ribbon.Name = "FinishTrail"
		ribbon.Attachment0 = point(0.28)
		ribbon.Attachment1 = point(0.49)
		ribbon.Color = colors
		ribbon.Lifetime = LIFETIME
		ribbon.LightEmission = 0
		ribbon.LightInfluence = 0
		ribbon.WidthScale = NumberSequence.new(1, 0.12)
		ribbon.Transparency = NumberSequence.new(0.08, 1)
		ribbon.Parent = hull
	end
end
return TankFinish
