-- Run on the server during a playtest on each map after scenery is ready.
local match = game.ReplicatedStorage.Match
local map = match:GetAttribute("MapId")
local images = require(game.ReplicatedStorage.Shared.ImageAssets)
local soil = {}
for name, image in images do
	if name:match("^ground_Quarry_") then
		soil[`rbxassetid://{image.id}`] = true
	end
end
local count = 0
for _, part in workspace.Arena.Scenery:GetChildren() do
	local detail = part:FindFirstChild("QuarryGrit")
	local expected = map == "Quarry" and part:IsA("MeshPart") and soil[part.TextureID] == true
	assert((detail ~= nil) == expected, `Unexpected detail coverage on {map} {part.Name}`)
	if detail then
		assert(
			detail:IsA("Texture") and detail.Face == Enum.NormalId.Top,
			"Expected top projection"
		)
		assert(detail.Texture == `rbxassetid://{images.quarry_grit.id}`, "Wrong detail asset")
		count += 1
	end
end
assert((count > 0) == (map == "Quarry"), "Unexpected ground coverage")
return `{map}: {count} grit tiles`
