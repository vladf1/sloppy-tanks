--!strict
-- One mesh request in hundreds hangs for several seconds after the rest of its house
-- arrived, and asking again usually frees it. Keep asking for each file handed over
-- here until it comes. Only a file that ignores every ask counts as lost.
local ContentProvider = game:GetService("ContentProvider")

local HungFiles = {}

local POLL_SECONDS = 0.25
-- 99 of 100 house pieces arrived within 1.4 s of their first request.
local ASK_SECONDS = 1.5
local ASKS = 6
-- More late files than this at once are a slow connection, not hung requests: a cold
-- join has taken 10 s over each house. Its files are coming, so just wait for them.
-- A failed one is not, and a connection that drops can fail dozens at once.
local HUNG_AT_ONCE = 8

type Wait = { part: MeshPart, asked: number, asks: number }
local waiting: { [string]: Wait } = {}
local lost: { [string]: boolean } = {}
local running = false

local function arrived(uri: string): boolean
	return ContentProvider:GetAssetFetchStatus(uri) == Enum.AssetFetchStatus.Success
end

-- Whether there is nothing more to wait for: the file is here, or lost.
function HungFiles.settled(uri: string?): boolean
	return uri == nil or lost[uri] == true or arrived(uri)
end

local function failed(uri: string): boolean
	local status = ContentProvider:GetAssetFetchStatus(uri)
	return status == Enum.AssetFetchStatus.Failure or status == Enum.AssetFetchStatus.TimedOut
end

-- How many files handed over here are still on their way. Failed ones are not: waiting
-- for them once held back every other house.
function HungFiles.late(): number
	local count = 0
	for uri in waiting do
		if not arrived(uri) and not failed(uri) then
			count += 1
		end
	end
	return count
end

local function askAgain(now: number)
	local late: { string }, again: { string } = {}, {}
	for uri, wait in waiting do
		if arrived(uri) then
			waiting[uri] = nil
		elseif now - wait.asked >= ASK_SECONDS then
			table.insert(if failed(uri) then again else late, uri)
		end
	end
	if #late <= HUNG_AT_ONCE then
		table.move(late, 1, #late, #again + 1, again)
	end
	local parts: { MeshPart } = {}
	local listed: { [MeshPart]: boolean } = {}
	for _, uri in again do
		local wait = waiting[uri]
		if wait.asks >= ASKS then
			waiting[uri] = nil
			lost[uri] = true
			warn(`HungFiles: {uri} never came`)
			continue
		end
		wait.asked = now
		wait.asks += 1
		if not listed[wait.part] then
			listed[wait.part] = true
			table.insert(parts, wait.part)
		end
	end
	if #parts > 0 then
		task.spawn(function()
			pcall(function()
				ContentProvider:PreloadAsync(parts)
			end)
		end)
	end
end

local function run()
	while next(waiting) do
		askAgain(os.clock())
		task.wait(POLL_SECONDS)
	end
	running = false
end

-- Sees `part`'s files in. Its first request is the caller's or the renderer's. A file
-- given up for lost gets a new set of asks.
function HungFiles.chase(part: MeshPart)
	local now = os.clock()
	for _, uri in { part.MeshContent.Uri or "", part.TextureContent.Uri or "" } do
		if uri ~= "" and not waiting[uri] and not arrived(uri) then
			lost[uri] = nil
			waiting[uri] = { part = part, asked = now, asks = 0 }
		end
	end
	if not running and next(waiting) then
		running = true
		task.spawn(run)
	end
end

return HungFiles
