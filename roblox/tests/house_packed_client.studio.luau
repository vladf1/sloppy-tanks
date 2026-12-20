--!nocheck
-- Inserted in join_timing after elapsedMs() and before the menu poll.
assert(game.PlaceId == 0 and game:GetService("RunService"):IsStudio())

-- Optional observer. Handoffs can move all skins back to Loading together.
local function trace(scripts, match)
	local rs = game:GetService("RunService")
	local opening = require(scripts.OpeningAssets)
	local collection = game:GetService("CollectionService")
	local first = script:GetAttribute("First")
	if first == 0 then
		return
	end
	local tag = require(storage.Shared.Config).OpeningMeshTag
	local list, seen = {}, {}
	local initialCamera
	local function add(p)
		if not p:IsA("MeshPart") or not p:GetAttribute("PackedHouseSkin") then
			return
		end
		local id = p.MeshContent.Uri
		if id and not seen[id] then
			seen[id] = true
			table.insert(list, id)
		end
	end
	local connection = collection:GetInstanceAddedSignal(tag):Connect(add)
	for _, p in collection:GetTagged(tag) do
		add(p)
	end
	local last, remaining, readyTime = "", 50, nil
	local function emit(kind, counts, pos)
		print(
			"BenchTrace",
			elapsedMs(),
			kind,
			"ready",
			opening.ready(),
			"phase",
			match:GetAttribute("Phase"),
			"camera",
			math.round(pos.X),
			math.round(pos.Y),
			math.round(pos.Z),
			"queue",
			provider.RequestQueueSize,
			"sampled",
			counts
		)
	end

	repeat
		local cf = workspace.CurrentCamera.CFrame
		local pos = cf.Position
		local ready = opening.ready()
		local phase = match:GetAttribute("Phase")
		if ready and not readyTime then
			readyTime = os.clock()
		end
		initialCamera = initialCamera or pos
		local moved = (pos - initialCamera).Magnitude > 10
		local sample = {}
		for i = 1, math.min(#list, 5) do
			local status = provider:GetAssetFetchStatus(list[i]).Name
			sample[i] = status
		end
		local counts = table.concat(sample, ",")
		local key = tostring(ready) .. tostring(phase) .. tostring(moved) .. counts
		if key ~= last and remaining > 0 then
			emit("change", counts, pos)
			remaining -= 1
			last = key
		end
		rs.RenderStepped:Wait()

	until (readyTime and os.clock() - readyTime > 2.5) or elapsedMs() > 85000
	connection:Disconnect()
end

local function bench(tank)
	local arena = workspace.Arena
	local run = game:GetService("RunService")
	local stats = game:GetService("Stats")
	local http = game:GetService("HttpService")
	local collections = game:GetService("CollectionService")
	local pulse = storage.PackedBenchPulse
	local level = script:GetAttribute("BenchMap") or workspace:GetAttribute("Level")
	local first, later = script:GetAttribute("First"), script:GetAttribute("Later")
	local expected = http:JSONDecode(script:GetAttribute("Expected"))
	local t0 = os.clock()
	local function ms()
		return math.round((os.clock() - t0) * 1000)
	end
	local function log(key, data)
		data.at = ms()
		print("Bench" .. key .. " " .. http:JSONEncode(data))
	end
	local function memory(stage)
		local result = { stage = stage, queue = provider.RequestQueueSize }
		for _, tag in
			{ "GraphicsMeshParts", "GraphicsTexture", "Instances", "PhysicsParts", "Animation" }
		do
			local ok, value = pcall(function()
				return stats:GetMemoryUsageMbForTag(Enum.DeveloperMemoryTag[tag])
			end)
			if ok then
				result[tag] = math.round(value * 100) / 100
			end
		end
		log("Memory", result)
	end
	local function status(uri)
		if not uri or uri == "" then
			return "Opaque"
		end
		return provider:GetAssetFetchStatus(uri).Name
	end
	local function add(t, k)
		t[k] = (t[k] or 0) + 1
	end
	local targets, originalParts = {}, {}
	local function coverage(stage)
		local ids, miss, states, skins, shownSkins = {}, {}, {}, {}, {}
		local totals = {
			stage = stage,
			map = level,
			phase = storage.Match:GetAttribute("Phase"),
			guarded = player.PlayerScripts.SloppyTanks:FindFirstChild("HouseSkinHandoff") ~= nil,
			expected = arena:GetAttribute("PackedMeshes"),
			releasePending = arena:GetAttribute("PackedReleasePending") == true,
			houses = 0,
			prepared = 0,
			packedHouses = 0,
			completeHouses = 0,
			parts = 0,
			rigs = 0,
			packed = 0,
			joints = 0,
			meshIds = 0,
			opaque = 0,
		}
		for _, cover in arena.Cover:GetChildren() do
			if cover:GetAttribute("Kind") ~= "House" then
				continue
			end
			local id = cover:GetAttribute("CoverId")
			if id == first or id == later then
				targets[id] = cover
			end
			local bodies = cover:FindFirstChild("Bodies")
			if targets[id] and bodies then
				originalParts[id] = bodies:GetChildren()
			end
			totals.houses += 1
			local count, joints = 0, 0
			if bodies then
				totals.prepared += 1
				for _, part in bodies:GetChildren() do
					if not part:IsA("MeshPart") then
						continue
					end
					totals.parts += 1
					local uri = part.MeshContent.Uri
					if not uri then
						totals.opaque += 1
					elseif not ids[uri] then
						ids[uri] = true
						totals.meshIds += 1
						add(states, status(uri))
					end
					local root = part:FindFirstChildWhichIsA("Bone")
					if root then
						totals.rigs += 1
					end
					if part:GetAttribute("PackedHouseSkin") then
						count += 1
						local fetch = status(uri)
						add(skins, fetch)
						if part.Transparency < 1 then
							add(shownSkins, fetch)
						end
						if root then
							joints += #root:GetChildren()
						end
					end
				end
			end
			totals.packed += count
			totals.joints += joints
			if count > 0 then
				totals.packedHouses += 1
			end
			local wanted = expected[tostring(id)]
			if wanted and wanted[1] == count and wanted[2] == joints then
				totals.completeHouses += 1
			elseif count > 0 or totals.expected then
				table.insert(miss, string.format("%d=%d/%d", id, count, joints))
			end
		end
		totals.status, totals.skinStatus, totals.visibleSkinStatus = states, skins, shownSkins
		totals.incomplete = table.concat(miss, ",")
		log("Coverage", totals)
	end
	-- Collect disjoint frame intervals for the driver, the two strikes and the joint collapse.
	local stage = "drive"
	local struck = {}
	local lethal = {}
	local lethalAt, lethalFrames = {}, {}
	local done = false
	local windows = {}
	local function window(label)
		local item = { stage = label, frames = {}, sums = {}, sampled = 0, queue = 0 }
		table.insert(windows, item)
		return item
	end
	local current = window(stage)
	local function sample()
		local ok, cpu, gpu, tri, calls, shadows, shadowCalls = pcall(function()
			return stats.RenderCPUFrameTime,
				stats.RenderGPUFrameTime,
				stats.SceneTriangleCount,
				stats.SceneDrawcallCount,
				stats.ShadowsTriangleCount,
				stats.ShadowsDrawcallCount
		end)
		if ok then
			current.sampled += 1
			for name, value in
				{
					cpu = cpu,
					gpu = gpu,
					tri = tri,
					calls = calls,
					shadows = shadows,
					shadowCalls = shadowCalls,
				}
			do
				current.sums[name] = (current.sums[name] or 0) + value
			end
		end
	end
	local changed = pulse.OnClientEvent:Connect(function(name, id)
		if name == "lethal" then
			lethal[id] = true
			return
		end
		if name == "done" then
			done = true
			return
		end
		stage = name
		if name == "first" or name == "later" then
			struck[if name == "first" then first else later] = ms()
		end
		current = window(name)
		log("ClientStage", { stage = stage })
	end)
	local states = {}
	local late = {}
	local visibleLate = {}
	local totals = {
		seenLinks = 0,
		unbound = 0,
		visibleCollider = 0,
		hiddenLoading = 0,
		visibleLoading = 0,
		visibleFailed = 0,
		backedLoading = 0,
		backedHits = 0,
		maxBackingMs = 0,
		visibleNone = 0,
		maxLinks = 0,
	}
	local links = {}
	local backedParts = {}
	local backingModels = {}
	local function watch(part, kind)
		local uri = part.MeshContent.Uri
		if not uri then
			return
		end
		local s = status(uri)
		if s == "Success" then
			return
		end
		local key = kind .. s .. uri
		if states[key] then
			return
		end
		states[key] = true
		if s == "Loading" then
			add(totals, kind .. "Loading")
		elseif s == "None" then
			add(totals, kind .. "None")
		else
			add(totals, kind .. "Failed")
		end
		if #late < 8 then
			table.insert(late, kind .. " " .. s .. " " .. uri .. " @" .. ms())
		end
		if kind == "visible" and #visibleLate < 12 then
			table.insert(visibleLate, {
				at = ms(),
				part = part:GetFullName(),
				packed = part:GetAttribute("PackedHouseSkin") == true,
				status = s,
				uri = uri,
			})
		end
	end
	local function debris(stageName, quiet)
		local data = {
			stage = stageName,
			shown = 0,
			hidden = 0,
			ruin = 0,
			unbound = 0,
			links = 0,
			visibleCollision = 0,
		}
		for _, part in arena.Debris:GetChildren() do
			if part:IsA("MeshPart") then
				local visible = part.Transparency < 1
				add(data, if visible then "shown" else "hidden")
				watch(part, if visible then "visible" else "hidden")
			end
		end
		local ruins = arena.Cover:FindFirstChild("Ruins")
		if ruins then
			for _, part in ruins:GetChildren() do
				if part:IsA("MeshPart") and part.Transparency < 1 then
					data.ruin += 1
					watch(part, if backedParts[part] then "backed" else "visible")
				end
			end
		end
		for _, link in collections:GetTagged("PackedHouseMotion") do
			data.links += 1
			if not links[link] then
				links[link] = true
				totals.seenLinks += 1
			end
			if not link.Value or not link.Value:IsDescendantOf(workspace) then
				data.unbound += 1
			end
			if link.Parent and link.Parent.Transparency < 1 then
				data.visibleCollision += 1
			end
		end
		totals.maxLinks = math.max(data.links, totals.maxLinks)
		totals.visibleCollider = math.max(totals.visibleCollider, data.visibleCollision)
		totals.unbound = math.max(totals.unbound, data.unbound)
		if not quiet then
			log("Debris", data)
		end
	end
	local impacts = {}
	local backings = {}
	local function updateBackings()
		table.clear(backings)
		table.clear(backedParts)
		table.clear(backingModels)
		for _, model in collections:GetTagged("PackedHouseHandoff") do
			local id = model:GetAttribute("CoverId")
			local count = model:GetAttribute("DrawCount")
			if id and count and count > 0 and #model:GetChildren() == count + 1 then
				backings[id] = true
				backingModels[id] = model
				local skins = model:FindFirstChild("Skins")
				if skins then
					for _, link in skins:GetChildren() do
						if link.Value then
							backedParts[link.Value] = true
						end
					end
				end
			end
		end
	end
	-- Continue watching after the first visible frame. A skin can report Success,
	-- re-enter Loading a frame later, and disappear until the second fetch completes.
	local function hit(id)
		local house = targets[id]
		local bodies = house and house:FindFirstChild("Bodies")
		-- A collapse can reparent the meshes to Ruins on the very first strike.
		local parts = bodies and bodies:GetChildren()
		if parts and #parts > 0 then
			originalParts[id] = parts
		else
			parts = originalParts[id]
			local model = backingModels[id]
			local skins = model and model:FindFirstChild("Skins")
			if not parts and skins then
				parts = {}
				for _, link in skins:GetChildren() do
					if link.Value then
						table.insert(parts, link.Value)
					end
				end
				if #parts == expected[tostring(id)][1] then
					originalParts[id] = parts
				end
			end
		end
		if not parts then
			return
		end
		local shown, packed, pending, failed, unknown = 0, 0, 0, 0, 0
		local backed = backings[id] == true
		for _, p in parts do
			if not p:IsA("MeshPart") or p.Transparency >= 1 or not p:IsDescendantOf(arena) then
				continue
			end
			shown += 1
			if p:GetAttribute("PackedHouseSkin") then
				packed += 1
			end
			local s = status(p.MeshContent.Uri)
			if s == "Loading" then
				pending += 1
			elseif s == "None" or s == "Opaque" then
				unknown += 1
			elseif s ~= "Success" then
				failed += 1
			end
			if s ~= "Success" then
				watch(p, if backed then "backed" else "visible")
			end
		end
		if shown ~= 0 then
			local seen = impacts[id]
			if backed then
				if not seen or not seen.hadBacking then
					add(totals, "backedHits")
				end
				totals.maxBackingMs = math.max(totals.maxBackingMs, ms() - struck[id])
			end
			if
				not seen
				or pending ~= seen.pending
				or failed ~= seen.failed
				or backed ~= seen.backed
			then
				log("Impact", {
					id = id,
					sinceStrike = ms() - struck[id],
					stage = stage,
					shown = shown,
					packed = packed,
					pending = pending,
					failed = failed,
					unknown = unknown,
					backed = backed,
				})
				impacts[id] = {
					pending = pending,
					failed = failed,
					backed = backed,
					hadBacking = backed or (seen and seen.hadBacking),
					firstAt = if seen then seen.firstAt else ms(),
				}
			end
		end
	end
	local function released()
		local complete, meshes, joints = 0, 0, 0
		local all = table.clone(originalParts)
		for _, cover in arena.Cover:GetChildren() do
			local id = cover:GetAttribute("CoverId")
			local bodies = cover:FindFirstChild("Bodies")
			if id and bodies then
				all[id] = bodies:GetChildren()
			end
		end
		for id, counts in expected do
			local parts = all[tonumber(id)] or {}
			local count, bones = 0, 0
			for _, part in parts do
				if part:IsA("MeshPart") and part:GetAttribute("PackedHouseSkin") then
					count += 1
					local root = part:FindFirstChildWhichIsA("Bone")
					bones += if root then #root:GetChildren() else 0
				end
			end
			meshes += count
			joints += bones
			if count == counts[1] and bones == counts[2] then
				complete += 1
			end
		end
		log("Released", { completeHouses = complete, packed = meshes, joints = joints })
	end
	local paced = arena:GetAttribute("PackedReleasePending") == true
	coverage("hull")
	memory("hull")
	task.spawn(firstDraw, tank)
	pulse:FireServer()
	-- Keep the driver's first view. Then inspect the second house and its collapse.
	local fixed = false
	local nextCheck = 1
	local laterSeconds = script:GetAttribute("LaterSeconds")
	-- Keep collision traffic separate from visible art. Sample the debris pile only at fixed times.
	local checks = {
		0.32,
		0.7,
		laterSeconds + 0.30,
		laterSeconds + 0.85,
		laterSeconds + 1.99,
		laterSeconds + 2.30,
		laterSeconds + 2.80,
		laterSeconds + 3.65,
		laterSeconds + 4.45,
	}
	local settleSeconds = script:GetAttribute("SettleSeconds") or 4.75
	while not done and os.clock() - t0 < laterSeconds + settleSeconds + 5 do
		local dt = run.RenderStepped:Wait()
		local elapsed = os.clock() - t0
		table.insert(current.frames, math.round(dt * 1000 * 100) / 100)
		if #current.frames % 5 == 1 then
			sample()
			current.queue = math.max(current.queue, provider.RequestQueueSize)
		end
		if first ~= 0 then
			if elapsed > 1.12 and not fixed then
				fixed = true
				local def = require(storage.Shared.Layout).maps[level].cover[later]
				local M = require(storage.Shared.Config).M
				local at = Vector3.new(def.x, def.h * 0.35, def.z) * M
				local eye = at + Vector3.new(7, 14, 15) * M
				local cf = CFrame.lookAt(eye, at)
				run:BindToRenderStep(
					"PackedBenchView",
					Enum.RenderPriority.Last.Value + 10,
					function()
						workspace.CurrentCamera.CFrame = cf
						workspace.CurrentCamera.FieldOfView = 46
					end
				)
			end
			updateBackings()
			for id in struck do
				local target = targets[id]
				if lethal[id] and target and not target.Parent and not impacts[id] then
					if not lethalAt[id] then
						lethalAt[id] = ms()
						log("LethalImpact", { id = id, sinceStrike = lethalAt[id] - struck[id] })
					end
					-- The client may replicate the ruined house before it sees Bodies in
					-- its standing model. Watch the new geometry through the first draw.
					if (lethalFrames[id] or 0) < 5 then
						add(lethalFrames, id)
						debris(stage, true)
					end
				elseif
					not impacts[id]
					or impacts[id].pending > 0
					or impacts[id].backed
					or ms() - impacts[id].firstAt < 650
				then
					hit(id)
				end
			end
			if paced and arena:GetAttribute("PackedReleasePending") == false then
				paced = false
				released()
			end
			if checks[nextCheck] and elapsed >= checks[nextCheck] then
				debris(stage)
				nextCheck += 1
			end
		end
	end
	changed:Disconnect()
	if fixed then
		run:UnbindFromRenderStep("PackedBenchView")
	end
	assert(done, "missing server completion")
	if settleSeconds > 14 then
		debris("retired")
	end
	memory("settled")
	totals.samples = late
	totals.visibleSamples = visibleLate
	local firstAt = if impacts[first] then impacts[first].firstAt else lethalAt[first]
	local laterAt = if impacts[later] then impacts[later].firstAt else lethalAt[later]
	if firstAt then
		totals.firstDelay = firstAt - struck[first]
	end
	if laterAt then
		totals.laterDelay = laterAt - struck[later]
	end
	totals.firstSeen = firstAt ~= nil
	totals.laterSeen = laterAt ~= nil
	log("Traffic", totals)
	for _, w in windows do
		local frames = w.frames
		local n = #frames
		if n == 0 then
			print("BenchMissingWindow", w.stage)
			continue
		end
		-- Keep individual samples off the console. The runner reads this in Play.
		script:SetAttribute("Frames_" .. w.stage, http:JSONEncode(frames))
		table.sort(frames)
		local sum, worst = 0, 0
		for _, dt in frames do
			sum += dt
			if dt > 25 then
				worst += 1
			end
		end
		for k, v in w.sums do
			w.sums[k] = v / math.max(1, w.sampled)
		end
		w.frames = nil
		w.mean, w.p95, w.max, w.over25, w.n =
			sum / n, frames[math.ceil(n * 0.95)], frames[n], worst, n
		log("Frames", w)
	end
	print("BenchComplete", level)
end
