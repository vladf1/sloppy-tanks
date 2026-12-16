--!strict
-- Presentation only. Knockouts, multikill windows and per-life stats belong to
-- the server's existing combat record.
local Awards = require(script.Parent.RoundAwards)
local Arcade = {}
local LONG_SHOT_METRES = 40
local DOMINATING = 3
local UNSTOPPABLE = 5

function Arcade.feats(revenge: boolean, bounced: boolean, metres: number?): string
	local tags = {}
	if revenge then
		table.insert(tags, "REVENGE")
	end
	if bounced then
		table.insert(tags, "RICOCHET")
	end
	if metres and metres >= LONG_SHOT_METRES then
		table.insert(tags, "LONG SHOT " .. math.round(metres) .. "m")
	end
	return table.concat(tags, " + ")
end

function Arcade.tier(streak: number): number
	return if streak >= UNSTOPPABLE then 3 elseif streak >= DOMINATING then 2 else 1
end

function Arcade.headline(multi: number, streak: number, first: boolean): string
	if first then
		return "FIRST KO!"
	elseif streak == UNSTOPPABLE then
		return "UNSTOPPABLE!"
	elseif streak == DOMINATING and multi == 1 then
		return "DOMINATING!"
	elseif multi >= 4 then
		return "MULTIKILL  ×" .. multi
	end
	return Awards.callout(multi)
end

-- The names and icon already confirm an ordinary knockout.
function Arcade.feedNote(multi: number, streak: number, first: boolean, feats: string?): string?
	local milestone = first or multi >= 2 or streak == DOMINATING or streak == UNSTOPPABLE
	if not milestone then
		return if feats and feats ~= "" then feats else nil
	end
	local title = Arcade.headline(multi, streak, first)
	return if feats and feats ~= "" then title .. " · " .. feats else title
end

Arcade.pickupHints = {
	Rapid = "Hold fire for faster shots",
	Speed = "Use your speed to dodge",
	Shield = "Absorbs incoming hits",
	Repair = "Back to full health",
	Laser = "Can zap incoming shots",
	Ricochet = "Shots bounce off walls",
	Spread = "Fires a fan of shots",
	Piercing = "Shots pierce buildings",
	Rocket = "Blasts a whole area",
} :: { [string]: string }

-- A first-time driver may shoot before moving. Never ask them to repeat it.
function Arcade.lesson(drove: boolean, fired: boolean, needsKO: boolean, starter: boolean): string?
	if starter and not drove then
		return "Drive"
	elseif starter and not fired then
		return "Fire"
	elseif needsKO then
		return "Knockout"
	elseif starter then
		return "Finish"
	end
	return nil
end

return Arcade
