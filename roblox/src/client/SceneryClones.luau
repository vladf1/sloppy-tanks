--!strict
-- Instantiates a map's shared scenery clones (forest trees, meadow tufts, flowers) on
-- the client from `ReplicatedStorage.SceneryClones`, keeping 12,000+ decorative
-- MeshParts off the server and out of join replication while scaling tuft density and
-- shadow casting to the active PerfTier.
--
-- Trees live in their own folder and are never torn down on quality-tier changes (only
-- their CastShadow toggles). Small tufts/flowers keep per-placement handles so tier
-- changes add or remove only the delta without blinking or regrowing trees. Late-arriving
-- variant folders or templates on slow joins are picked up via ChildAdded listeners.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local MeshData = require(Shared:WaitForChild("MeshData"))
local PerfTier = require(Shared:WaitForChild("PerfTier"))

local M = Config.M
local SceneryClones = {}

-- Trees within this distance of the arena centre cast shadows on High; distant forest
-- rings stay shadowless since their shadows never enter the playable field.
local TREE_SHADOW_REACH = 95 * M
-- Frame budget (seconds) spent cloning scenery per Heartbeat so map load and tier
-- changes stay responsive even on mobile CPUs.
local FRAME_BUDGET_SECONDS = 0.0025

type Template = { part: MeshPart, center: Vector3, size: Vector3, castsShadow: boolean }
type SmallRecord = {
	templates: { Template },
	placements: MeshData.Placements,
	baseIndex: number,
	-- Sparse array of spawned MeshPart tuples keyed by placement index (nil when thinned).
	parts: { [number]: { MeshPart } },
}

local container: Folder? = nil
local treesFolder: Folder? = nil
local tuftsFolder: Folder? = nil
local currentSource: Instance? = nil
local received, completed = 0, 0
local buildToken = 0
local densityToken = 0
local lastTuftDensity = -1
local lastShadows = true
local shadowTrees: { MeshPart } = {}
local smallRecords: { SmallRecord } = {}
local sourceConnections: { RBXScriptConnection } = {}
local nextPlacementIndex = 0

local function disconnectSource()
	for _, conn in sourceConnections do
		conn:Disconnect()
	end
	table.clear(sourceConnections)
end

local function clear()
	buildToken += 1
	densityToken += 1
	disconnectSource()
	table.clear(shadowTrees)
	table.clear(smallRecords)
	nextPlacementIndex = 0
	received, completed = 0, 0
	if container then
		container:Destroy()
		container = nil
		treesFolder = nil
		tuftsFolder = nil
	end
end

-- Reads a variant folder's templates and raw placement bytes once all ChunkCount template
-- MeshParts and PageCount byte slices have replicated. Returns nil if still incomplete.
local function tryReadVariant(holder: Instance): (boolean, { Template }?, buffer?)
	local chunkCount = holder:GetAttribute("ChunkCount") :: number? or 0
	local pageCount = holder:GetAttribute("PageCount") :: number? or 0
	local byteLength = holder:GetAttribute("ByteLength") :: number? or 0
	local small = holder:GetAttribute("Small")
	if chunkCount <= 0 or pageCount <= 0 or byteLength < 8 or type(small) ~= "boolean" then
		return false, nil, nil
	end
	local templates: { Template } = {}
	for k = 1, chunkCount do
		local template = holder:FindFirstChild("C" .. k)
		if not template or not template:IsA("MeshPart") then
			return false, nil, nil
		end
		local center = template:GetAttribute("Center")
		if typeof(center) ~= "Vector3" then
			return false, nil, nil
		end
		table.insert(templates, {
			part = template,
			center = center,
			size = template.Size,
			castsShadow = template.CastShadow,
		})
	end
	local raw = buffer.create(byteLength)
	local offset = 0
	for page = 1, pageCount do
		local slice = holder:GetAttribute("P" .. page)
		if type(slice) ~= "string" then
			return false, nil, nil
		end
		buffer.writestring(raw, offset, slice)
		offset += #slice
	end
	return small, templates, raw
end

-- Only the tufts need a per-placement list for later thinning. Trees
-- survive every tier change, with just the nearby casters tracked.
local function clonePlacement(
	templates: { Template },
	placements: MeshData.Placements,
	index: number,
	parent: Instance,
	small: boolean
): { MeshPart }?
	local frame, scale = MeshData.placementFrame(placements, index)
	local made = if small then table.create(#templates) else nil
	local nearArena = not small
		and math.abs(frame.Position.X) <= TREE_SHADOW_REACH
		and math.abs(frame.Position.Z) <= TREE_SHADOW_REACH
	for k, template in templates do
		local part = template.part:Clone()
		part.Size = template.size * scale
		part.CFrame = frame * CFrame.new(template.center * scale)
		local color = MeshData.placementColor(placements, index, k)
		if color then
			part.Color = color
		end
		if template.castsShadow and not (nearArena and lastShadows) then
			part.CastShadow = false
		end
		part.Parent = parent
		if made then
			made[k] = part
		elseif nearArena and template.castsShadow then
			table.insert(shadowTrees, part)
		end
	end
	return made
end

local function refreshTuft(record: SmallRecord, index: number, parent: Instance, density: number)
	local x, z = MeshData.placementXZ(record.placements, index)
	local want = PerfTier.shouldKeepScenery(x, z, record.baseIndex + index, true, density)
	local existing = record.parts[index]
	if want and not existing then
		record.parts[index] =
			clonePlacement(record.templates, record.placements, index, parent, true)
	elseif not want and existing then
		for _, part in existing do
			part:Destroy()
		end
		record.parts[index] = nil
	end
end

local function spawnVariant(token: number, isSmall: boolean, templates: { Template }, raw: buffer)
	if token ~= buildToken or not treesFolder or not tuftsFolder then
		return
	end
	local placements = MeshData.decodePlacements(raw)
	local baseIndex = nextPlacementIndex
	nextPlacementIndex += placements.count
	local record: SmallRecord? = nil
	if isSmall then
		record = {
			templates = templates,
			placements = placements,
			baseIndex = baseIndex,
			parts = {},
		}
		table.insert(smallRecords, record)
	end
	local parent = if isSmall then tuftsFolder else treesFolder
	local sliceStart = os.clock()
	for i = 1, placements.count do
		if record then
			-- A tier change may have walked this placement while we yielded.
			refreshTuft(record, i, parent, lastTuftDensity)
		else
			clonePlacement(templates, placements, i, parent, false)
		end
		if os.clock() - sliceStart >= FRAME_BUDGET_SECONDS then
			task.wait()
			if token ~= buildToken then
				return
			end
			sliceStart = os.clock()
		end
	end
end

-- Incrementally adjusts only small tufts/flowers when PerfTier changes tuftDensity,
-- leaving all trees untouched so there is zero blink or tree re-cloning mid-match.
local function updateTuftDensity(nextDensity: number)
	lastTuftDensity = nextDensity
	densityToken += 1
	local myDensityToken = densityToken
	local myBuildToken = buildToken
	local targetParent = tuftsFolder
	if not targetParent then
		return
	end
	task.spawn(function()
		local sliceStart = os.clock()
		for _, record in smallRecords do
			for i = 1, record.placements.count do
				if myDensityToken ~= densityToken or myBuildToken ~= buildToken then
					return
				end
				refreshTuft(record, i, targetParent, nextDensity)
				if os.clock() - sliceStart >= FRAME_BUDGET_SECONDS then
					task.wait()
					if myDensityToken ~= densityToken or myBuildToken ~= buildToken then
						return
					end
					sliceStart = os.clock()
				end
			end
		end
	end)
end

local function rebuild(source: Instance?)
	clear()
	if not source then
		return
	end
	local budget = PerfTier.current()
	lastTuftDensity = budget.sceneryTuftDensity
	lastShadows = budget.sceneryShadows
	local token = buildToken
	local folder = Instance.new("Folder")
	folder.Name = "ClientScenery"
	local trees = Instance.new("Folder")
	trees.Name = "Trees"
	trees.Parent = folder
	local tufts = Instance.new("Folder")
	tufts.Name = "Tufts"
	tufts.Parent = folder
	folder.Parent = workspace
	container = folder
	treesFolder = trees
	tuftsFolder = tufts

	local handled: { [Instance]: boolean } = {}
	local queue: { { isSmall: boolean, templates: { Template }, raw: buffer } } = {}
	local draining = false

	local function drain()
		if draining then
			return
		end
		draining = true
		task.spawn(function()
			while #queue > 0 and token == buildToken do
				-- Trees ahead of small tufts so silhouettes appear first.
				local pick = 1
				for i, item in queue do
					if not item.isSmall then
						pick = i
						break
					end
				end
				local item = table.remove(queue, pick) :: any
				spawnVariant(token, item.isSmall, item.templates, item.raw)
				if token == buildToken then
					completed += 1
				end
			end
			draining = false
		end)
	end

	local function watchVariant(holder: Instance)
		if handled[holder] or token ~= buildToken then
			return
		end
		local conns: { RBXScriptConnection } = {}
		local function cleanupConns()
			for _, c in conns do
				c:Disconnect()
			end
			table.clear(conns)
		end
		local function attempt()
			if handled[holder] or token ~= buildToken or not holder.Parent then
				cleanupConns()
				return
			end
			local isSmall, templates, raw = tryReadVariant(holder)
			if templates and raw then
				handled[holder] = true
				received += 1
				cleanupConns()
				table.insert(queue, { isSmall = isSmall, templates = templates, raw = raw })
				drain()
			end
		end
		attempt()
		if not handled[holder] and token == buildToken then
			-- Slow join: retry automatically whenever a template MeshPart or page attribute
			-- finishes replicating, with no hard timeout that permanently drops scenery.
			local function track(connection: RBXScriptConnection)
				table.insert(conns, connection)
				table.insert(sourceConnections, connection)
			end
			-- Center belongs to the MeshPart, so a late value won't notify the holder.
			local function watchCenter(child: Instance)
				if child:IsA("MeshPart") and child:GetAttribute("Center") == nil then
					track(child:GetAttributeChangedSignal("Center"):Connect(attempt))
				end
			end
			for _, child in holder:GetChildren() do
				watchCenter(child)
			end
			track(holder.ChildAdded:Connect(function(child)
				watchCenter(child)
				attempt()
			end))
			track(holder.AttributeChanged:Connect(attempt))
		end
	end

	for _, child in source:GetChildren() do
		watchVariant(child)
	end
	table.insert(sourceConnections, source.ChildAdded:Connect(watchVariant))
end

local function syncSource()
	local source = ReplicatedStorage:FindFirstChild("SceneryClones")
	-- Each new set of templates gets a new folder. Version may arrive after
	-- ChildAdded, so read it at the readiness check without rebuilding trees.
	if source ~= currentSource then
		currentSource = source
		rebuild(source)
	end
end

function SceneryClones.templatesReady(version: number?): boolean
	local source = ReplicatedStorage:FindFirstChild("SceneryClones")
	if version == 0 then
		return not source and not currentSource
	end
	return source ~= nil
		and source == currentSource
		and version ~= nil
		and version == source:GetAttribute("Version")
		and received == source:GetAttribute("VariantCount")
end

function SceneryClones.ready(version: number?): boolean
	return received == completed and SceneryClones.templatesReady(version)
end

function SceneryClones.init()
	ReplicatedStorage.ChildAdded:Connect(function(child)
		if child.Name == "SceneryClones" then
			syncSource()
		end
	end)
	ReplicatedStorage.ChildRemoved:Connect(function(child)
		if child.Name == "SceneryClones" then
			syncSource()
		end
	end)
	PerfTier.onChange(function(budget)
		if budget.sceneryShadows ~= lastShadows then
			lastShadows = budget.sceneryShadows
			for _, part in shadowTrees do
				if part.Parent then
					part.CastShadow = lastShadows
				end
			end
		end
		if budget.sceneryTuftDensity ~= lastTuftDensity then
			updateTuftDensity(budget.sceneryTuftDensity)
		end
	end)
	syncSource()
end

return SceneryClones
