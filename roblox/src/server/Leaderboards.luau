--!strict
-- Ordered stores are disposable indexes. Only a loaded or committed career can
-- advance them, even if an old server finishes saving after a teleport.
local Players = game:GetService("Players")
local Storage = game:GetService("ReplicatedStorage")
local Http = game:GetService("HttpService")
local studio = game:GetService("RunService"):IsStudio()
local Leaderboards = {}
local LIMIT = 10
local CACHE_SECONDS = 60
local RETRY_SECONDS = 10
local WRITE_TRIES = 3
local fields =
	{ Points = "CareerPoints", KOs = "BestKOs", Streak = "BestStreak" } :: { [string]: string }
local stores: { [string]: OrderedDataStore } = {}
if not studio then
	for name in fields do
		stores[name] = game:GetService("DataStoreService")
			:GetOrderedDataStore("SloppyTanks" .. name .. "_v1")
	end
end

type Row = { userId: number, score: number, name: string }
type Board = { rows: { Row }?, expires: number, loading: boolean, failed: boolean }
local boards: { [string]: Board } = {}
local writing = 0

local function publish(name: string, board: Board)
	Storage:SetAttribute(
		"Top" .. name,
		Http:JSONEncode({
			rows = board.rows or {},
			failed = board.failed,
			studio = studio,
		})
	)
end

local function rank(rows: { Row })
	table.sort(rows, function(a, b)
		if a.score == b.score then
			return a.userId < b.userId
		end
		return a.score > b.score
	end)
	while #rows > LIMIT do
		table.remove(rows)
	end
end

-- A recent result can be visible on this server while a sorted read is
-- still catching up. Reconcile by user id, never duplicating a player.
local function include(rows: { Row }, entry: Row)
	for _, row in rows do
		if row.userId == entry.userId then
			row.score = math.max(row.score, entry.score)
			if row.name == "" then
				row.name = entry.name
			end
			return
		end
	end
	table.insert(rows, entry)
end

local function write(name: string, userId: number, score: number, indexed: { [string]: number })
	local ok = false
	for attempt = 1, WRITE_TRIES do
		if attempt > 1 then
			task.wait(attempt)
		end
		ok = pcall(function()
			stores[name]:UpdateAsync(tostring(userId), function(old)
				if old and old >= score then
					return nil
				end
				return score
			end)
		end)
		if ok then
			break
		end
	end
	writing -= 1
	if not ok then
		if indexed[name] == score then
			indexed[name] = nil
		end
		warn("Failed to index " .. name .. " for " .. userId)
		return
	end
	local board = boards[name]
	if board then
		board.rows = board.rows or {}
		local player = Players:GetPlayerByUserId(userId)
		include(
			board.rows,
			{ userId = userId, score = score, name = if player then player.DisplayName else "" }
		)
		rank(board.rows)
		publish(name, board)
	end
end

function Leaderboards.busy(): boolean
	return writing > 0
end

function Leaderboards.index(userId: number, profile: any, indexed: { [string]: number })
	if studio or userId <= 0 then
		return
	end
	local team = profile.bests.Team or {}
	for name, score in
		{ Points = profile.points, KOs = team.kills or 0, Streak = team.bestLife or 0 }
	do
		if score > (indexed[name] or 0) then
			indexed[name] = score
			writing += 1
			task.spawn(write, name, userId, score, indexed)
		end
	end
end

local function read(name: string): { Row }
	local rows: { Row } = {}
	if studio then
		for _, player in Players:GetPlayers() do
			local score = player:GetAttribute(fields[name]) or 0
			if score > 0 then
				table.insert(
					rows,
					{ userId = player.UserId, name = player.DisplayName, score = score }
				)
			end
		end
	else
		local page = stores[name]:GetSortedAsync(false, LIMIT, 1):GetCurrentPage()
		local ids = {}
		for _, entry in page do
			local id = tonumber(entry.key)
			if id and id > 0 then
				table.insert(ids, id)
				table.insert(rows, { userId = id, score = entry.value, name = "" })
			end
		end
		if #ids > 0 then
			local ok, users = pcall(function()
				return game:GetService("UserService"):GetUserInfosByUserIdsAsync(ids)
			end)
			if ok then
				for _, user in users do
					for _, row in rows do
						if row.userId == user.Id then
							row.name = user.DisplayName
						end
					end
				end
			end
		end
	end
	return rows
end

-- Opening a tab never starts more than one read per server per cache window.
function Leaderboards.request(name: any)
	if type(name) ~= "string" or not fields[name] then
		return
	end
	local board = boards[name]
	if not board then
		board = { rows = nil, expires = 0, loading = false, failed = false }
		boards[name] = board
	end
	if board.loading or os.clock() < board.expires then
		return
	end
	board.loading = true
	task.spawn(function()
		local ok, rows = pcall(read, name)
		if ok then
			if not studio and board.rows then
				for _, entry in board.rows do
					include(rows, entry)
				end
			end
			rank(rows)
			board.rows = rows
		end
		board.failed = not ok
		board.loading = false
		board.expires = os.clock()
			+ (if studio then 0 elseif ok then CACHE_SECONDS else RETRY_SECONDS)
		publish(name, board)
	end)
end

return Leaderboards
