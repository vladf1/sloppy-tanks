--!strict
-- Presentation only. Knockouts, multikill windows and per-life stats belong to
-- the server's existing combat record.
local AceHunt = require(script.Parent.AceHunt)
local Awards = require(script.Parent.RoundAwards)
local Arcade = {}
local LONG_SHOT_METRES = 40
local DOMINATING = AceHunt.MARKED
local UNSTOPPABLE = AceHunt.ESCAPE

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

-- Classic is north-up, with Blue on the west edge and Red on the east.
-- Cockpit turns the drive axes with the view.
function Arcade.driveHint(team: number?, cockpit: boolean, stick: boolean): string
	if cockpit then
		return if stick then "Push the left stick up" else "Hold W to move forward"
	elseif team == 1 then
		return if stick then "Push the left stick right" else "Press D to steer right"
	elseif team == 2 then
		return if stick then "Push the left stick left" else "Press A to steer left"
	end
	return if stick then "Push the left stick" else "Use WASD to drive"
end

-- A driver can fire before moving or score with touch auto-fire alone.
function Arcade.lesson(drove: boolean, fired: boolean, needsKO: boolean, starter: boolean): string?
	if starter and not drove then
		return "Drive"
	elseif starter and needsKO and not fired then
		return "Fire"
	elseif needsKO then
		return "Knockout"
	elseif starter then
		return "Finish"
	end
	return nil
end

return Arcade
