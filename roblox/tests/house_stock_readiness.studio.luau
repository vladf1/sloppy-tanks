--!nocheck
-- Studio-only Solo check. Keep the stock server release schedule and validate every house before play.
assert(game.PlaceId == 0 and game:GetService("RunService"):IsEdit())
local function patch(module, needle, replacement)
	local source = module.Source
	local first, last = string.find(source, needle, 1, true)
	assert(first and not string.find(source, needle, last + 1, true), needle)
	module.Source = string.sub(source, 1, first - 1) .. replacement .. string.sub(source, last + 1)
end
local server = game.ServerScriptService.SloppyTanks
patch(
	server.Arena,
	"task.spawn(HouseCollapse.prepare, mapId, cover, Arena.debrisFolder)\n\t\t\t\ttask.wait()\n\t\t\tend\n\t\tend",
	[==[
task.spawn(HouseCollapse.prepare, mapId, cover, Arena.debrisFolder)
				task.wait()
			end
		end
		if folder:GetAttribute("StockOpeningWave") then
			local expires = os.clock() + Config.OpeningSeconds
			while Arena.folder == folder and folder.Parent and os.clock() < expires do
				local count, prepared = 0, 0
				for _, cover in houses do
					local bodies = HouseCollapse.preparedMeshes(cover)
					if not bodies or bodies.Parent ~= cover.model then
						break
					end
					prepared += 1
					bodies:SetAttribute("OpeningWave", true)
					for _, part in bodies:GetChildren() do
						if part:IsA("MeshPart") then
							count += 1
						end
					end
				end
				if prepared == #houses then
					folder:SetAttribute("OpeningWaveMeshes", count)
					break
				end
				task.wait(HYBRID_OPENING_POLL)
			end
		end]==]
)
patch(
	server.Arena,
	"folder.Parent = workspace\n\tArena.folder = folder",
	[==[
if mapId == "Neighborhood" and untimedOpening then
		folder:SetAttribute("StockOpeningWave", true)
	end
	folder.Parent = workspace
	Arena.folder = folder]==]
)
local client = game.StarterPlayer.StarterPlayerScripts.SloppyTanks.OpeningAssets
local guarded = string.gsub(
	FIELD_FIRST_CLIENT,
	'or arena:GetAttribute%("PackedReleasePending"%) ~= true%s+or %(arena:GetAttribute%("PackedMeshes"%) or 0%) <= 0',
	'or arena:GetAttribute("StockOpeningWave") ~= true'
)
local guardedPhase =
	'(match:GetAttribute("Phase") == "voting" or (match:GetAttribute("Phase") == "loading" and arena:GetAttribute("SoloRound") ~= nil))'
guarded = string.gsub(guarded, 'match:GetAttribute%("Phase"%) ~= "voting"', "not " .. guardedPhase)
guarded = string.gsub(guarded, 'match:GetAttribute%("Phase"%) == "voting"', guardedPhase)
guarded = string.gsub(guarded, "warmFolder.Parent = workspace", "")
guarded = string.gsub(
	guarded,
	"for _, part in raw do",
	[==[
warmFolder.Parent = workspace
			for key, part in raw do
				local mesh, texture = part.MeshContent.Uri, part.TextureContent.Uri
				if ContentProvider:GetAssetFetchStatus(mesh) == Enum.AssetFetchStatus.Success
					and (not texture or ContentProvider:GetAssetFetchStatus(texture) == Enum.AssetFetchStatus.Success) then
					raw[key] = nil
				end
			end
			local spent, maxSlice = 0, 0
			local sliceStart = os.clock()
			for _, part in raw do]==]
)
guarded = string.gsub(guarded, "copy.Parent = warmFolder", [==[
copy.Parent = warmFolder
				local slice = os.clock() - sliceStart
				if slice >= 0.0025 then
					spent += slice
					maxSlice = math.max(maxSlice, slice)
					task.wait()
					if not run.active or not arena.Parent or os.clock() >= untilTime
						or not ]==] .. guardedPhase .. [==[ then
						warmFolder:Destroy()
						warn("PriorityWaveIncomplete")
						return true
					end
					sliceStart = os.clock()
				end]==])
guarded = string.gsub(
	guarded,
	'print%("PriorityWaveWarmDraw", #warmFolder:GetChildren%(%)%)',
	[==[
local lastSlice = os.clock() - sliceStart
			print("PriorityWaveWarmDraw", #warmFolder:GetChildren())
			print("PriorityWaveWarmCost", math.round(1000000 * math.max(maxSlice, lastSlice)) / 1000,
				math.round(1000000 * (spent + lastSlice)) / 1000)]==]
)
guarded = string.gsub(guarded, 'local event = storage:FindFirstChild%("PackedFieldReady"%)', "")
guarded = string.gsub(guarded, 'or not event%s+or not event:IsA%("RemoteEvent"%)', "")
guarded = string.gsub(guarded, "event:FireServer%(arena%)", "")
guarded = string.gsub(
	guarded,
	'warn%("PriorityWaveIncomplete", uris and #uris or %-1%)',
	[==[
local pending = 0
	local examples = {}
	for _, uri in uris or {} do
		local status = ContentProvider:GetAssetFetchStatus(uri)
		if status ~= Enum.AssetFetchStatus.Success then
			pending += 1
			if #examples < 5 then
				table.insert(examples, uri .. "=" .. status.Name)
			end
		end
	end
	warn("PriorityWaveIncomplete", uris and #uris or -1, pending,
		ContentProvider.RequestQueueSize, table.concat(examples, ","))]==]
)
local prepare = "local function prepare(run: Launch)"
patch(client, prepare, guarded .. "\n" .. prepare)
patch(
	client,
	"local drawStarted: number? = nil",
	"local openingWaveFinished = false\n\t\tlocal drawStarted: number? = nil"
)
patch(
	client,
	"warmPuff()\n\t\t\t\t\tbreak",
	[==[
if not openingWaveFinished then
						openingWaveFinished = true
						if waitForOpeningHouses(run, deadline) then
							drawStarted = os.clock()
							run.justStaged = true
							drawChecked = false
							sawTextureFetch = true
							steadySince = nil
							task.wait()
							continue
						end
					end
					warmPuff()
					break]==]
)
