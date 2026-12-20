--!strict
-- The score already shows kills and time left. On one life, the streak card
-- can instead show the nearest survival target or a cleared map's KO chase.
local Career = require(script.Parent.Career)
local Config = require(script.Parent.Config)
local duration = require(script.Parent.BattleReport).duration
local SoloMilestone = {}
local CLEAR = Config.Solo.time
local BEST_NOTICE_SECONDS = 4

export type Target = {
	title: string,
	detail: string,
	compact: string,
	fraction: number,
	firstMinute: boolean?,
}

-- Map records are independent for each difficulty. Only Aurora uses the
-- longest run anywhere, which is unknown until the profile arrives.
function SoloMilestone.next(
	timeLeft: number,
	kills: number,
	bestTime: number?,
	bestKills: number?,
	careerTime: number?
): Target
	local elapsed = CLEAR - timeLeft
	local trail = Career.mastery.Trail
	if
		elapsed < Career.SOLO_MIN_SECONDS
		and (not careerTime or careerTime < Career.SOLO_MIN_SECONDS)
	then
		local left = duration(Career.SOLO_MIN_SECONDS - elapsed)
		-- The clock cannot confirm participation. Only the server qualifies
		-- an active run that ends normally (Career.reward).
		return {
			firstMinute = true,
			title = `SURVIVE {left}`,
			detail = "Drive or fire to qualify",
			compact = `Drive/fire · Survive {left}`,
			fraction = elapsed / Career.SOLO_MIN_SECONDS,
		}
	end
	if bestTime == CLEAR and bestKills then
		local target = bestKills + 1
		if kills >= target then
			local tally = if kills == 1 then "1 KO" else `{kills} KOs`
			return {
				title = "KO BEST!",
				detail = `{tally} · Go for the clear`,
				compact = `Past best · {tally}`,
				fraction = 1,
			}
		end
		local need = target - kills
		return {
			title = "KO RECORD",
			detail = if need == 1 then "1 KO to beat your best" else `{need} KOs to beat your best`,
			compact = `Record · {kills}/{target} KOs`,
			fraction = kills / target,
		}
	end
	-- Tying the record still leaves one full second to survive. Show the
	-- crossing on the match clock, without claiming the run has been saved.
	local beat = bestTime and bestTime + 1
	if beat and elapsed >= beat and elapsed < beat + BEST_NOTICE_SECONDS then
		return {
			title = "BEST TIME!",
			detail = `Past {duration(beat - 1)} · Keep going`,
			compact = `Past best {duration(beat - 1)}`,
			fraction = 1,
		}
	end
	local aurora = careerTime and careerTime < trail.target and elapsed < trail.target
	if beat and elapsed < beat and beat <= CLEAR and (not aurora or beat < trail.target) then
		local left = duration(beat - elapsed)
		return {
			title = `BEAT {duration(beat - 1)}`,
			detail = `Survive {left} more`,
			compact = `Beat best in {left}`,
			fraction = elapsed / beat,
		}
	end
	if aurora then
		local left = duration(trail.target - elapsed)
		return {
			title = "AURORA TRAIL",
			detail = `Survive {left} more`,
			compact = `Aurora in {left}`,
			fraction = elapsed / trail.target,
		}
	end
	local halfway = CLEAR / 2
	if elapsed < halfway then
		local left = duration(halfway - elapsed)
		return {
			title = "HALFWAY",
			detail = `Survive {left} more`,
			compact = `Halfway in {left}`,
			fraction = elapsed / halfway,
		}
	end
	return {
		title = "CLEAR MAP",
		detail = `Survive the full {duration(CLEAR)}`,
		compact = `Clear at {duration(CLEAR)}`,
		fraction = elapsed / CLEAR,
	}
end

return SoloMilestone
