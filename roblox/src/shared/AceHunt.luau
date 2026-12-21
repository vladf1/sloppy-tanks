--!strict
-- Roblox Team Battle's side objective lasts from Dominating to Unstoppable.
local AceHunt = {}
AceHunt.MARKED = 3
AceHunt.ESCAPE = 5
AceHunt.BONUS = 5

export type Role = "Hunt" | "Escape"

function AceHunt.marked(streak: number): boolean
	return streak >= AceHunt.MARKED and streak < AceHunt.ESCAPE
end

-- A fifth KO against another marked tank is a single escape.
function AceHunt.role(streak: number, victimStreak: number): Role?
	if streak == AceHunt.ESCAPE then
		return "Escape"
	elseif AceHunt.marked(victimStreak) then
		return "Hunt"
	end
	return nil
end

return AceHunt
