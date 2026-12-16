--!strict
-- Roblox can add requests during loading. A fluctuating queue must neither
-- move the bar backwards nor keep pushing the recovery deadline out.
-- Replication and server handoff have no intermediate milestones. Once the
-- first progress arrives, a silent arena build still gets the short deadline.
local CONNECTION_SECONDS = 60
local STALL_SECONDS = 20
local LoadingClock = {}

function LoadingClock.new(started: number)
	local clock = { changed = started, progress = 0 }

	function clock.advance(share: number, now: number): boolean
		local progress = math.clamp(share, 0, 1)
		if progress <= clock.progress then
			return false
		end
		clock.progress = progress
		clock.changed = now
		return true
	end

	function clock.stalled(now: number): boolean
		return now - clock.changed
			>= (if clock.progress == 0 then CONNECTION_SECONDS else STALL_SECONDS)
	end

	return clock
end

return LoadingClock
