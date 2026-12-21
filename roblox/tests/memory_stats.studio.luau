-- Run as a temporary LocalScript in StarterPlayerScripts in an isolated Studio place.
-- The total remains readable on clients without per-category memory tracking.
local player = game.Players.LocalPlayer
local gui = assert(player:WaitForChild("PlayerGui", 10):WaitForChild("SloppyTanksNerds", 30))
local panel = require(player.PlayerScripts.SloppyTanks.HudNerds)
local stats = game:GetService("Stats")
local warnings = 0
local watch = game:GetService("LogService").MessageOut:Connect(function(message)
	if message:find("Memory tracking is currently disabled", 1, true) then
		warnings += 1
	end
end)

local function value(label)
	for _, child in gui:GetDescendants() do
		if child:IsA("TextLabel") and child.Text == label then
			for _, cell in child.Parent:GetChildren() do
				if cell:IsA("TextLabel") and cell ~= child then
					return cell.Text
				end
			end
		end
	end
	return nil
end

panel.setVisible(true)
local deadline = os.clock() + 10
repeat
	task.wait()
	local total = value("Memory")
until (total and total:match(" MB$")) or os.clock() > deadline
local total, heap = value("Memory"), value("Lua heap")
panel.setVisible(false)
watch:Disconnect()
assert(warnings == 0, `Got {warnings} disabled memory tracking warnings`)
assert(total and total:match(" MB$"), "Missing memory total")
if stats.MemoryTrackingEnabled then
	assert(heap and heap:match(" MB$"), "Missing tracked Lua heap")
else
	assert(heap == "—", "Unavailable tag should be a dash")
end
print(
	`Stats for nerds checked memory {total}, Lua heap {heap}, tracking {stats.MemoryTrackingEnabled}`
)
