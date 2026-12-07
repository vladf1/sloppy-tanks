--!strict
-- Each map's light, sky and atmosphere. (Placeholder until it is ported from the
-- original's crates/render/src/presentation/theme.rs.)

local Look = {}

function Look.apply(_mapId: string)
	local Lighting = game:GetService("Lighting")
	Lighting.ClockTime = 14.5
	Lighting.Brightness = 2.5
	Lighting.GlobalShadows = true
	Lighting.EnvironmentDiffuseScale = 0.6
	Lighting.EnvironmentSpecularScale = 0.4
	Lighting.Ambient = Color3.fromRGB(90, 90, 96)
	Lighting.OutdoorAmbient = Color3.fromRGB(128, 128, 132)
	local atmosphere = Lighting:FindFirstChildOfClass("Atmosphere") or Instance.new("Atmosphere")
	atmosphere.Density = 0.22
	atmosphere.Haze = 0.6
	atmosphere.Color = Color3.fromRGB(200, 210, 220)
	atmosphere.Decay = Color3.fromRGB(110, 120, 130)
	atmosphere.Parent = Lighting
end

return Look
