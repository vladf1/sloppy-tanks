--!strict
-- Server-owned ballot. Only players who have finished loading have a seat.
-- The client reads a snapshot, so a late join sees the same choices and deadline.
local Config = require(script.Parent.Config)
local RoundVote = {}

RoundVote.RESULT_SECONDS = 6
RoundVote.VOTE_SECONDS = 12
RoundVote.VIEWS = { "Classic", "Cockpit" }
local MAP_COUNT = 3

export type Choice = { userId: number, map: string?, view: string? }
export type Ballot = {
	id: number,
	opening: boolean,
	maps: { string },
	suggested: string,
	voters: { Choice },
	deadline: number?,
}

function RoundVote.new(
	id: number,
	rotation: { string },
	previous: string?,
	now: number,
	builtMap: string?
): Ballot
	-- With no votes, keep the opening arena or advance the rotation between rounds.
	local last = table.find(rotation, previous or "") or 0
	local count = if previous
		then math.min(MAP_COUNT, math.max(1, #rotation - (if last > 0 then 1 else 0)))
		else #rotation
	local maps = {}
	for offset = 0, count - 1 do
		table.insert(maps, rotation[(last + offset) % #rotation + 1])
	end
	return {
		id = id,
		opening = previous == nil,
		maps = maps,
		-- Play can deploy immediately on the arena waiting behind the opening menu.
		suggested = if not previous
				and builtMap
				and table.find(maps, builtMap)
			then builtMap
			else maps[1],
		voters = {},
		deadline = if previous then now + RoundVote.VOTE_SECONDS else nil,
	}
end

-- A second arrival makes the ballot timed, even if they immediately leave.
function RoundVote.canQuickPlay(ballot: Ballot, userId: number): boolean
	local seat = ballot.voters[1]
	return ballot.opening
		and not ballot.deadline
		and #ballot.voters == 1
		and seat.userId == userId
		and not seat.map
		and not seat.view
end

local function find(ballot: Ballot, userId: number): (Choice?, number?)
	for index, voter in ballot.voters do
		if voter.userId == userId then
			return voter, index
		end
	end
	return nil, nil
end

function RoundVote.join(ballot: Ballot, userId: number, now: number)
	if find(ballot, userId) then
		return
	end
	table.insert(ballot.voters, { userId = userId })
	-- The first player can take their time. Nobody can reset a running timer.
	if not ballot.deadline and #ballot.voters > 1 then
		ballot.deadline = now + RoundVote.VOTE_SECONDS
	end
end

function RoundVote.leave(ballot: Ballot, userId: number)
	local _, index = find(ballot, userId)
	if index then
		table.remove(ballot.voters, index)
	end
end

function RoundVote.expired(ballot: Ballot, now: number): boolean
	return ballot.deadline ~= nil and now >= ballot.deadline
end

-- A ready click includes both selections. If someone else just joined, the
-- selections still count, but the click can no longer skip the new voter's turn.
function RoundVote.cast(
	ballot: Ballot,
	userId: number,
	command: any,
	now: number
): (boolean, boolean, string?)
	local voter = find(ballot, userId)
	if not voter or command.id ~= ballot.id or RoundVote.expired(ballot, now) then
		return false, false, nil
	end
	local map, view = command.map, command.view
	-- A personal tank choice follows the same seat and deadline checks but
	-- never enters the shared vote totals or obliges the driver to vote.
	local vehicle = if type(command.vehicle) == "string"
			and table.find(Config.VehicleOrder, command.vehicle)
		then command.vehicle
		else nil
	if
		(map == nil and view == nil and not vehicle)
		or (map ~= nil and (type(map) ~= "string" or not table.find(ballot.maps, map)))
		or (view ~= nil and (type(view) ~= "string" or not table.find(RoundVote.VIEWS, view)))
	then
		return false, false, nil
	end
	voter.map = map or voter.map
	voter.view = view or voter.view
	return true,
		command.ready == true and #ballot.voters == 1 and map ~= nil and view ~= nil,
		vehicle
end

local function winner(
	ballot: Ballot,
	field: "map" | "view",
	options: { string },
	fallback: string
): string
	local best = 0
	local tied = {}
	for _, option in options do
		local count = 0
		for _, voter in ballot.voters do
			if voter[field] == option then
				count += 1
			end
		end
		if count > best then
			best = count
			table.clear(tied)
		end
		if count == best then
			table.insert(tied, option)
		end
	end
	return if best == 0 then fallback else tied[math.random(#tied)]
end

function RoundVote.resolve(ballot: Ballot): (string, string)
	return winner(ballot, "map", ballot.maps, ballot.suggested),
		winner(ballot, "view", RoundVote.VIEWS, "Classic")
end

return RoundVote
