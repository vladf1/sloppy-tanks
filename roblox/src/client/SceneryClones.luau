--!strict
-- Instantiates a map's shared scenery clones (forest trees, meadow tufts, flowers) on
-- the client from `ReplicatedStorage.SceneryClones`, keeping 12,000+ decorative
-- MeshParts off the server and out of join replication while scaling tuft density and
-- shadow casting to the active PerfTier.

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

type Template = { part: MeshPart, center: Vector3, castsShadow: boolean }
type Variant = {
	order: number,
	small: boolean,
	templates: { Template },
	bytes: buffer,
}

local container: Folder? = nil
local currentVersion = -1
local buildToken = 0
local lastTuftDensity = -1
local lastShadows = true
local shadowTrees: { MeshPart } = {}

local function readVariant(holder: Instance, order: number): Variant?
	local chunkCount = holder:GetAttribute("ChunkCount") :: number? or 0
	local pageCount = holder:GetAttribute("PageCount") :: number? or 0
	local byteLength = holder:GetAttribute("ByteLength") :: number? or 0
	if chunkCount <= 0 or pageCount <= 0 or byteLength < 8 then
		return nil
	end
	local templates: { Template } = {}
	for k = 1, chunkCount do
		local template = holder:FindFirstChild("C" .. k) or holder:WaitForChild("C" .. k, 10)
		if template and template:IsA("MeshPart") then
			local center = template:GetAttribute("Center")
			table.insert(templates, {
				part = template,
				center = if typeof(center) == "Vector3" then center else Vector3.zero,
				castsShadow = template.CastShadow,
			})
		end
	end
	if #templates == 0 then
		return nil
	end
	local raw = buffer.create(byteLength)
	local offset = 0
	for page = 1, pageCount do
		local slice = holder:GetAttribute("P" .. page)
		if type(slice) ~= "string" then
			return nil
		end
		buffer.writestring(raw, offset, slice)
		offset += #slice
	end
	return {
		order = order,
		small = holder:GetAttribute("Small") == true,
		templates = templates,
		bytes = raw,
	}
end

local function clear()
	buildToken += 1
	table.clear(shadowTrees)
	if container then
		container:Destroy()
		container = nil
	end
end

local function rebuild(source: Instance?)
	clear()
	if not source then
		currentVersion = -1
		return
	end
	local budget = PerfTier.current()
	lastTuftDensity = budget.sceneryTuftDensity
	lastShadows = budget.sceneryShadows
	local token = buildToken
	local folder = Instance.new("Folder")
	folder.Name = "ClientScenery"
	folder.Parent = workspace
	container = folder

	task.spawn(function()
		-- ReplicatedStorage.ChildAdded fires before child folders finish replicating;
		-- wait until VariantCount children arrive (bounded so partial loads still proceed).
		local expected = source:GetAttribute("VariantCount") :: number? or 0
		if expected > 0 then
			local deadline = os.clock() + 10
			while #source:GetChildren() < expected and os.clock() < deadline do
				if token ~= buildToken or not source.Parent then
					return
				end
				task.wait(0.05)
			end
		end
		if token ~= buildToken or not source.Parent then
			return
		end

		-- Collect variants and sort trees before small tufts so silhouettes appear first.
		local variants: { Variant } = {}
		for order, child in source:GetChildren() do
			if token ~= buildToken then
				return
			end
			local parsed = readVariant(child, order)
			if parsed then
				table.insert(variants, parsed)
			end
		end
		table.sort(variants, function(a, b)
			if a.small ~= b.small then
				return not a.small
			end
			return a.order < b.order
		end)

		local sliceStart = os.clock()
		local globalIndex = 0
		for _, variant in variants do
			if token ~= buildToken then
				return
			end
			local placements = MeshData.decodePlacements(variant.bytes)
			local isSmall = variant.small
			local templates = variant.templates
			for _, placement in placements do
				globalIndex += 1
				local pos = placement.cframe.Position
				if
					not PerfTier.shouldKeepScenery(
						pos.X / M,
						pos.Z / M,
						globalIndex,
						isSmall,
						lastTuftDensity
					)
				then
					continue
				end
				local nearArena = not isSmall
					and math.abs(pos.X) <= TREE_SHADOW_REACH
					and math.abs(pos.Z) <= TREE_SHADOW_REACH
				for k, template in templates do
					local part = template.part:Clone()
					part.Size *= placement.scale
					part.CFrame = placement.cframe * CFrame.new(template.center * placement.scale)
					local color = placement.colors[k]
					if color then
						part.Color = color
					end
					if nearArena and template.castsShadow then
						part.CastShadow = lastShadows
						table.insert(shadowTrees, part)
					else
						part.CastShadow = false
					end
					part.Parent = folder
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
	end)
end

local function syncSource()
	local source = ReplicatedStorage:FindFirstChild("SceneryClones")
	if not source then
		if currentVersion ~= -1 then
			rebuild(nil)
		end
		return
	end
	local version = source:GetAttribute("Version") :: number? or 0
	if version ~= currentVersion then
		currentVersion = version
		rebuild(source)
	end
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
		if budget.sceneryTuftDensity ~= lastTuftDensity then
			local source = ReplicatedStorage:FindFirstChild("SceneryClones")
			if source then
				rebuild(source)
			end
		elseif budget.sceneryShadows ~= lastShadows then
			lastShadows = budget.sceneryShadows
			for _, part in shadowTrees do
				if part.Parent then
					part.CastShadow = lastShadows
				end
			end
		end
	end)
	syncSource()
end

return SceneryClones
