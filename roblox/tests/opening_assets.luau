--!nocheck
-- Run the actual launch coordinator against a staged replication and fetch clock.
local fs = require("@lune/fs")
local luau = require("@lune/luau")

local Clock = require("../src/first/LoadingClock")

return function(test, root)
	local function launch(
		network,
		replay,
		treeReady,
		live,
		armorReady,
		houseReady,
		failure,
		soilReady,
		hullReady,
		tileReady,
		packedField
	)
		local frame, fetches, retries = 0, {}, 0
		local wallChecks = 0
		local previewSignals = {}
		local garageRetry = failure == "garageRetry" or failure == "garageExhausted"
		local staged, folder, cleanup = {}, nil, nil
		local puff, puffDownload, puffStarted
		local function part(mesh, texture, hidden)
			return {
				IsA = function(_, name)
					return name == "MeshPart"
				end,
				GetAttribute = function(_, name)
					return packedField and name == "PackedHouseSkin"
				end,
				Clone = function()
					local copy = { ClearAllChildren = function() end }
					assert(not staged[mesh], "staged a mesh twice")
					staged[mesh] = copy
					return copy
				end,
				MeshContent = { Uri = mesh },
				TextureContent = { Uri = texture },
				Transparency = if hidden then 1 else 0,
			}
		end
		local function container(name, items, attrs)
			local function children()
				return items
			end
			return {
				Name = name,
				GetChildren = children,
				GetDescendants = children,
				GetAttribute = function(_, key)
					return attrs[key]
				end,
			}
		end
		local field = {
			part("wall", if tileReady then "soil2" else nil),
			part("wall", if tileReady then "soil2" else nil),
			part("debris", nil, true),
		}
		local attributes = { SceneryVersion = 1, Dressed = true }
		local arena = container("Arena", field, attributes)
		if houseReady then
			attributes.SpawnPieces = -1
			if packedField then
				attributes.PackedMeshes = -1
			end
			local function home(near, name)
				local bodies = container("Bodies", { part(name, nil, true) }, { NearSpawn = near })
				return {
					FindFirstChild = function()
						return bodies
					end,
				}
			end
			local homes = { home(true, "roof"), home(false, "distant") }
			local covers = container("Cover", homes, {})
			arena.FindFirstChild = function()
				return covers
			end
			arena.replicate = function()
				attributes.SpawnPieces = 2
			end
			arena.complete = function()
				table.insert(homes, home(true, "wallpiece"))
				if packedField then
					attributes.PackedMeshes = 3
				end
			end
		end
		local pieces = { part("hull", if armorReady then "armor" else nil) }
		local heavy = container("Heavy1", pieces, { PreviewDescendants = 2 })
		local garage = { heavy }
		local otherHeavy
		local previewRetry
		local liveries = { part("flag", "paint") }
		if failure and not garageRetry then
			for i = 1, 100 do
				table.insert(liveries, part("trim" .. i, "paint"))
			end
		end
		local store = {
			Shared = {
				Config = {
					OpeningSeconds = 60,
					TextureFetchSeconds = 12,
					OpeningMeshTag = "OpeningMesh",
					VehicleOrder = { "Scout", "Balanced", "Heavy" },
					Teams = { 1, 2 },
				},
				ImageAssets = { effects_puff = { id = 123 } },
			},
			GarageTanks = container("GarageTanks", garage, {}),
			BotLiveries = container("BotLiveries", liveries, { Pieces = #liveries }),
			SceneryClones = container("SceneryClones", { part("tree", "leaves") }, {}),
			GetAttribute = function(_, key)
				return key == "WorldReady"
			end,
			FindFirstChild = function(self, key)
				return self[key]
			end,
		}
		local phase = { Phase = if live then "playing" else "voting" }
		local match = container("Match", {}, phase)
		local delayed = live == "late" or live == "missing" or live == "vote"
		if delayed then
			phase.Phase = nil
		else
			store.Match = match
		end
		local download, retrySpawn, retryWall
		local provider = {
			PreloadAsync = function(_, parts, callback)
				if puff and parts[1] == puff then
					puffStarted = frame
					puffDownload = coroutine.running()
					coroutine.yield()
					error("mock atlas fetch failure")
				end
				if parts[1].MeshContent.Uri == "wallpiece" then
					assert(#parts == 1 and not retryWall, "duplicate wall retry")
					retryWall = coroutine.running()
					coroutine.yield()
					return
				end
				if not packedField and parts[1].MeshContent.Uri == "roof" then
					assert(#parts == 1 and not retrySpawn, "only retry a failed spawn mesh once")
					retrySpawn = coroutine.running()
					coroutine.yield()
					return
				end
				for _, p in parts do
					local name = p.MeshContent.Uri
					fetches[name] = (fetches[name] or 0) + 1
					if name == "ground" and network then
						download = coroutine.running()
						for i = 1, (if network == "resuming" then 60 elseif network == "trickle" then 90 else 30) do
							if
								network == "slow"
								or ((network == "resuming" or network == "trickle") and i >= 52)
							then
								callback("tile" .. i, "ok")
							end
							coroutine.yield()
						end
					elseif garageRetry and name == "hull" and fetches.hull <= 2 then
						if fetches.hull == 2 then
							assert(#parts == 1, "retried an already loaded preview part")
							previewRetry = coroutine.running()
							coroutine.yield()
						end
						callback(
							name,
							if fetches.hull == 1 or failure == "garageExhausted"
								then "failed"
								else "ok"
						)
					elseif name == "flag" and retries == 0 then
						retries += 1
						callback(name, "failed")
						if failure == "texture" then
							callback("paint", "failed")
						elseif failure == "unknown" then
							callback("alternateURL", "failed")
						elseif failure == "throw" then
							error("interrupted batch")
						end
					else
						callback(name, "ok")
					end
				end
			end,
			GetAssetFetchStatus = function(_, id)
				-- A texture can finish, then resume while another part is loading.
				if id == "soil2" and tileReady and frame < tileReady then
					return "loading"
				end
				if id == "hull" and hullReady and frame >= 9 and frame < hullReady then
					return "loading"
				end
				if id == "soil" and soilReady and frame < soilReady then
					return "loading"
				end
				if id == "armor" and frame ~= 10 and frame < armorReady then
					return "loading"
				end
				if
					id == "later"
					and (failure == "secondPass" or failure == "lateTag")
					and frame >= 15
					and frame < 20
				then
					return "loading"
				end
				if id == "later" and failure == "afterDraw" and frame >= 17 and frame < 22 then
					return "loading"
				end
				if id == "last" and frame < 25 then
					return "loading"
				end
				if id == "roof" and failure then
					return if failure == "staggered" then "failed" else failure
				end
				if id == "wallpiece" and frame < houseReady then
					return "loading"
				end
				if id == "wallpiece" and failure == "staggered" then
					return "timedout"
				end
				assert(id ~= "distant", "waited for distant debris")
				if id == "wall" then
					wallChecks += 1
				end
				-- The cached preload succeeds at frame 2. A first draw can
				-- request the same tree again after its placement.
				if id == "tree" and treeReady and frame >= 3 and frame < treeReady then
					return "loading"
				end
				if id == "turret" and frame >= 7 and frame < 10 then
					return "loading"
				end
				if id == "flag" and frame >= 3 and frame < 8 then
					return "loading"
				end
				if
					(id == "leaves" and frame < 7)
					or (id == "soil2" and frame >= 9 and frame < 11)
				then
					return "loading"
				end
				return "ok"
			end,
		}
		local function checkPuff()
			assert(puffDownload, "cold puff atlas never warmed")
			assert(puffStarted == frame, "puff competed with arena or tank renderer fetches")
			assert(puff.Texture == "rbxassetid://123" and not puff.Parent and not puff.destroyed)
			assert(coroutine.resume(puffDownload))
			assert(puff.destroyed, "a failed atlas fetch leaked its carrier")
		end
		local clones = {
			templatesReady = function()
				return frame >= 2
			end,
			ready = function(version)
				return frame >= (if version == 2 then 9 else 5)
			end,
		}
		local tagged, onTagged, warmed, release = {}, nil, {}, {}
		local function footing(uri, transparency)
			local mesh = part(uri)
			mesh.Transparency = transparency
			mesh.GetAttribute = function(_, name)
				return packedField
					and name == "PackedHouseSkin"
					and (uri == "arrived" or uri == "later")
			end
			mesh.Clone = function()
				local marked, bones = true, true
				local copy = {
					MeshContent = mesh.MeshContent,
					RemoveTag = function(_, tag)
						assert(tag == "OpeningMesh")
						marked = false
					end,
					ClearAllChildren = function()
						bones = false
					end,
					Destroy = function(self)
						self.destroyed = true
					end,
				}
				return setmetatable(copy, {
					__newindex = function(self, key, value)
						if key == "Parent" then
							assert(not marked and not bones, "warm copy should strip its rig")
							assert(not warmed[uri], "staged a footing twice")
							self.drawn = frame
							warmed[uri] = self
						end
						rawset(self, key, value)
					end,
				})
			end
			return mesh
		end
		if houseReady then
			tagged = { footing("arrived", 1), footing("already hit", 0) }
		end
		local collection = {
			GetTagged = function(_, tag)
				assert(tag == "OpeningMesh")
				return tagged
			end,
			GetInstanceAddedSignal = function(_, tag)
				assert(tag == "OpeningMesh")
				return {
					Connect = function(_, callback)
						onTagged = callback
					end,
				}
			end,
		}
		local worker
		local function now()
			return frame * (if network then 1 else 0.1)
		end
		local assets = luau.load(fs.readFile(root .. "/src/client/OpeningAssets.luau"), {
			environment = {
				Instance = {
					new = function(class)
						if class == "ParticleEmitter" then
							assert(not puff, "puff warmed twice")
							puff = {
								Destroy = function(self)
									self.destroyed = true
								end,
							}
							return puff
						end
						if class == "BindableEvent" then
							return {
								Event = {},
								Fire = function(_, name)
									assert(
										(name == "Heavy1" or (garageRetry and name == "Heavy2"))
											and not previewSignals[name],
										"unexpected preview notification"
									)
									previewSignals[name] = true
								end,
							}
						end
						assert(class == "Folder" and not folder)
						folder = {
							Destroy = function(self)
								self.destroyed = true
							end,
						}
						return folder
					end,
				},
				CFrame = {
					new = function(_, y)
						return { Y = y }
					end,
				},
				game = {
					IsLoaded = function()
						return frame >= 3
					end,
					GetService = function(_, name)
						return if name == "ContentProvider"
							then provider
							elseif name == "CollectionService" then collection
							else store
					end,
				},
				workspace = {
					FindFirstChild = function()
						return arena
					end,
				},
				script = { Parent = { SceneryClones = clones } },
				require = function(m)
					return m
				end,
				Enum = {
					AssetFetchStatus = {
						Success = "ok",
						Loading = "loading",
						Failure = "failed",
						TimedOut = "timedout",
					},
				},
				os = {
					clock = now,
				},
				print = function() end,
				warn = function() end,
				task = {
					spawn = function(fn)
						local thread = coroutine.create(fn)
						assert(coroutine.resume(thread))
						if coroutine.status(thread) == "suspended" then
							worker = worker or thread
						end
					end,
					wait = coroutine.yield,
					delay = function(seconds, callback)
						if seconds == 2 then
							table.insert(release, callback)
							return
						end
						assert(not cleanup)
						cleanup = callback
					end,
				},
			},
		})()
		assets.init()
		if houseReady then
			assert(onTagged, "no listener for late footing renderer requests")
			onTagged(footing("later", 1))
			-- The support vehicle uses opaque data model content without a URI.
			local support = footing("support", 1)
			support.MeshContent.Uri = nil
			onTagged(support)
			assert(warmed.support and warmed.support.CanCollide == false)
			assert(warmed.support.CanTouch == false and warmed.support.CanQuery == false)
			assert(not warmed["already hit"])
			assert(not warmed.arrived and not warmed.later)
			assert(#release == 0, "abandoned warm copies before launch finished")
		end
		local function checkCleanup()
			if not houseReady then
				return
			end
			if packedField then
				assert(not warmed.arrived and not warmed.later, "drew a duplicate packed rig")
			elseif not live then
				assert(warmed.arrived and warmed.later and not warmed["already hit"])
				assert(
					warmed.later.drawn >= math.min(houseReady, 33),
					"drew before the initial fetch"
				)
			end
			assert(#release == 1, "footings should release together on handoff")
			onTagged(footing("after", 1))
			assert(#release == 2, "unbounded warmup")
			for _, callback in release do
				callback()
			end
			for _, copy in warmed do
				assert(copy.Transparency == 0 and not copy.CastShadow and copy.CFrame.Y < 0)
				assert(copy.destroyed)
			end
		end
		if live then
			local arrival = coroutine.create(assets.waitForArrival)
			assert(coroutine.resume(arrival))
			assert(not assets.ready() and coroutine.status(arrival) == "suspended")
			for i = 1, 15 do
				frame = i
				if delayed and i == 1 then
					store.Match = match
				elseif delayed and i == 4 and live ~= "missing" then
					phase.Phase = if live == "vote" then "voting" else "playing"
				end
				if i == 2 and live ~= "absent" then
					-- The intact map had more cover than the live one.
					attributes.OpeningMeshes = 100
				elseif i == 3 then
					table.insert(field, part("ground", "soil"))
				elseif i == 4 and live == "end" then
					phase.Phase = "over"
				elseif i == 6 and live == "change" then
					arena = container("Arena", {}, {})
				end
				assert(coroutine.resume(worker))
				assert(coroutine.resume(arrival))
				if coroutine.status(arrival) == "dead" then
					break
				end
			end
			assert(coroutine.status(arrival) == "dead")
			if live == "vote" or live == "missing" then
				assert(not assets.ready(), "a possible ballot keeps the opening warmup")
				return frame
			end
			assert(assets.ready())
			checkCleanup()
			assert(fetches.wall == 1 and fetches.ground == 1 and fetches.tree == 1)
			if frame == (if houseReady then 13 else 11) then
				checkPuff()
			else
				assert(not puff, "cancelled live launch warmed the atlas")
			end
			return frame
		end
		assets.waitForArrival()
		assert(not assets.waitForField({}, function()
			return true
		end), "timed ballot must interrupt Play")
		local clock = Clock.new(0)
		local lastDetail, stalled
		local finishing = 0
		local launchButton = coroutine.create(function()
			assets.waitForField({
				say = function(_, detail)
					if detail == "FINISHING TEXTURES" then
						finishing += 1
					end
					if detail ~= lastDetail then
						lastDetail = detail
						clock.changed = now()
					end
				end,
				advance = function(progress)
					clock.advance(progress, now())
				end,
			}, function()
				return false
			end)
		end)
		for i = 1, 601 do
			frame = i
			if i == 18 and failure == "lateTag" then
				onTagged(footing("last", 1))
			end
			if i == 24 and retryWall then
				assert(coroutine.resume(retryWall))
			end
			if i == 21 and retrySpawn and coroutine.status(retrySpawn) == "suspended" then
				assert(coroutine.resume(retrySpawn))
			end
			if houseReady and i == 11 then
				arena.replicate()
			end
			if houseReady and i == 13 then
				arena.complete()
			end
			if i == 2 then
				-- Dressed and WorldReady arrived before the visible count.
				attributes.OpeningMeshes = 3
			elseif i == 3 then
				table.insert(field, part("ground", "soil"))
			elseif i == 6 then
				-- The last preview arrives during the renderer's final fetch.
				assert(not assets.previewReady(heavy) and not fetches.hull)
				table.insert(pieces, part("turret"))
				if garageRetry then
					local other = { part("hull"), part("turret") }
					if failure == "garageRetry" then
						table.insert(other, part("badge"))
					end
					otherHeavy = container("Heavy2", other, { PreviewDescendants = #other })
					table.insert(garage, if failure == "garageExhausted" then 1 else 2, otherHeavy)
				end
			end
			if download and network ~= "stuck" and coroutine.status(download) == "suspended" then
				assert(coroutine.resume(download))
			end
			assert(coroutine.resume(worker))
			if garageRetry and i == 7 then
				assert(previewRetry and fetches.hull == 2 and fetches.turret == 1)
				assert(not assets.previewReady(heavy) and not assets.previewReady(otherHeavy))
				assert(next(previewSignals) == nil, "unique parts cannot complete a shared preview")
				if failure == "garageRetry" then
					assert(fetches.badge == 1)
				end
				assert(coroutine.resume(previewRetry))
			end
			assert(coroutine.resume(launchButton))
			if assets.ready() then
				break
			end
			if clock.stalled(now()) then
				stalled = stalled or now()
			end
		end
		assert(assets.ready() and fetches.tree == 1)
		checkCleanup()
		assert(
			finishing == (if armorReady then 1 else 0),
			"texture progress must be a real, one-time change"
		)
		assert(fetches.wall == 1 and fetches.ground == 1 and not fetches.debris)
		if not network then
			assert(wallChecks == 1, "a finished mesh should never be polled again")
		end
		assert(fetches.flag == 2)
		if packedField then
			assert(not fetches.roof and not fetches.distant and not fetches.wallpiece)
			assert(
				frame >= 13 and frame < houseReady,
				"wait for collision bodies, not packed downloads"
			)
		end
		if failure and not houseReady and not garageRetry then
			local calls = 0
			for i = 1, 100 do
				calls += fetches["trim" .. i]
			end
			-- A throw interrupts the first pass before the 100 remaining pieces.
			assert(
				calls == (if failure == "unknown" then 200 else 100),
				"wrong retry set: " .. calls
			)
		end
		local hullFetches = if failure == "garageExhausted" then 3 elseif garageRetry then 2 else 1
		assert(assets.previewReady(heavy) and fetches.hull == hullFetches and fetches.turret == 1)
		assert(previewSignals.Heavy1, "missing preview notification")
		if garageRetry then
			assert(assets.previewReady(otherHeavy) and previewSignals.Heavy2)
		end
		if
			network ~= "stuck"
			and network ~= "trickle"
			and (not treeReady or treeReady <= frame)
			and (not armorReady or armorReady <= frame)
			and (not soilReady or soilReady <= frame)
			and (not hullReady or hullReady <= frame)
			and (not tileReady or tileReady <= frame)
			and (packedField or not houseReady or houseReady <= frame)
		then
			checkPuff()
		else
			assert(not puff, "warmup started during stalled critical fetches")
		end
		if replay then
			local quiet = { say = function() end, advance = function() end }
			local function running()
				return false
			end
			assert(assets.waitForField(quiet, running, arena), "a warmed field is reusable")
			worker = nil
			frame = 0
			network = nil
			field = { part("wall") }
			attributes = { SceneryVersion = 2, Dressed = true }
			arena = container("Arena", field, attributes)
			local ready = false
			local again = coroutine.create(function()
				ready = assets.waitForField(quiet, running, arena)
			end)
			assert(coroutine.resume(again))
			assert(not ready, "an old field cannot satisfy a new launch")
			for i = 1, 12 do
				frame = i
				if i == 1 and download then
					-- Finish a timed-out batch while the replay is loading.
					for _ = 1, 30 do
						assert(coroutine.resume(download))
					end
				elseif i == 4 then
					attributes.OpeningMeshes = 2
				elseif i == 8 then
					table.insert(field, part("quarry", "soil2"))
				end
				assert(coroutine.resume(worker))
				assert(coroutine.resume(again))
				assert(ready == (i == 12), "wait for fresh scenery and a steady texture")
			end
			assert(fetches.tree == 2 and fetches.wall == 2 and fetches.quarry == 1)
		end
		assert(staged.hull and staged.turret and staged.flag and not staged.tree)
		for _, copy in staged do
			assert(copy.Parent == folder and copy.CFrame.Y < 0 and copy.Anchored)
			assert(not (copy.CanTouch or copy.CanCollide or copy.CanQuery or copy.CastShadow))
		end
		assets.spawned()
		assets.spawned()
		assert(not folder.destroyed)
		cleanup()
		assert(folder.destroyed)
		return frame, stalled
	end

	test("retry just the failed mesh and shared texture unless the batch is ambiguous", function()
		for _, reason in { "mesh", "texture", "unknown", "throw" } do
			launch(nil, false, nil, nil, nil, nil, reason)
		end
	end)
	test("both Garage previews wait for shared art and retry an exhausted leader", function()
		launch(nil, false, nil, nil, nil, nil, "garageRetry")
		launch(nil, false, nil, nil, nil, nil, "garageExhausted")
	end)
	test("only explicit spawn mesh failures get a bounded retry before handoff", function()
		for _, status in { "failed", "timedout" } do
			assert(launch(nil, false, nil, nil, nil, 16, status) == 23, "unrecovered " .. status)
		end
		assert(launch(nil, false, nil, nil, nil, 16, "none") == 18)
	end)
	test("the final renderer check includes a footing that started a second fetch", function()
		assert(
			launch(nil, false, nil, nil, nil, 16, "secondPass") == 20,
			"spawned during the second fetch"
		)
	end)
	test("a cold skin can start fetching one frame after its first draw", function()
		assert(launch(nil, false, nil, nil, nil, 16, "afterDraw") == 22)
	end)
	test("a footing arriving during renderer handoff waits for its own fetch", function()
		assert(launch(nil, false, nil, nil, nil, 16, "lateTag") == 25, "released a late footing")
	end)
	test("a later timeout gets its own retry while an earlier one is still in flight", function()
		assert(
			launch(nil, false, nil, nil, nil, 16, "staggered") == 26,
			"released before wall retry"
		)
	end)
	test("wait for late spawn houses and their first hit meshes only on a fresh field", function()
		assert(launch(nil, false, nil, nil, nil, 18) == 20)
		assert(
			launch(nil, false, nil, nil, nil, 29) == 31,
			"lost the draw window to server replication"
		)
		local timeout = launch(nil, false, nil, nil, nil, 55)
		assert(timeout >= 35 and timeout <= 37, "stalled rubble held the player: " .. timeout)
		assert(launch(nil, false, 11, "stale", nil, 55) == 13)
	end)
	test("a packed field waits for colliders without preloading its skins", function()
		launch(nil, false, nil, nil, nil, 22, nil, nil, nil, nil, true)
	end)
	test("joining a live battle waits for scenery and assets despite destroyed cover", function()
		assert(launch(nil, false, 11, "stale") == 11)
		assert(launch(nil, false, 11, "absent") == 11)
	end)
	test("a late match folder and phase share the live join deadline", function()
		assert(launch(nil, false, 11, "late") == 11)
		assert(launch(nil, false, 11, "vote") == 4)
		assert(launch("stuck", false, nil, "late") == 8)
		assert(launch("stuck", false, nil, "missing") == 8)
	end)
	test("a live arrival releases on round end, map change or a stuck download", function()
		assert(launch(nil, false, 11, "end") == 4)
		assert(launch(nil, false, 11, "change") == 6)
		assert(launch("stuck", false, nil, "stale") == 8)
	end)
	test("Play warms the field and a late tank without waiting for absent previews", function()
		assert(launch() == 10, "wait for a late renderer request after preload")
	end)
	test("a late scenery fetch waits for its first draw up to the renderer deadline", function()
		assert(launch(nil, false, 15) == 15, "a late tree fetch outlasted the tank")
		assert(launch(nil, false, 50) == 25, "stop two seconds after the field was ready")
	end)
	test("a brief success cannot hide the renderer fetching the armor texture again", function()
		local frame = launch(nil, false, nil, nil, 95)
		assert(frame == 96, "armor still loading at " .. frame)
		assert(launch(nil, false, nil, nil, 140) == 125, "renderer retry must remain bounded")
	end)
	test("a cold backlog protects both ground and armor through the renderer retry", function()
		local frame = launch(nil, false, nil, nil, 175, nil, nil, 170)
		assert(frame == 176, "deployed into an unfinished field at " .. frame)
		local bounded = launch(nil, false, nil, nil, 500, nil, nil, 500)
		assert(bounded == 245, "a renderer backlog must still have a fixed limit")
		assert(
			launch(nil, false, nil, nil, 180, nil, nil, 8) == 125,
			"ordinary delay gained extra time"
		)
	end)
	test("a fresh hull request after preload protects the tank at handoff", function()
		assert(launch(nil, false, nil, nil, nil, nil, nil, nil, 18) == 18)
		local late = launch(nil, false, nil, nil, 274, nil, nil, 268, 259)
		assert(late == 275, "released the tank or ground while both were downloading")
		local stuck = launch(nil, false, nil, nil, 500, nil, nil, 500, 500)
		assert(stuck == 365, "a completely stalled renderer must remain bounded")
	end)
	test("a saturated field waits for multiple ground tiles and the armor", function()
		local late, stalled = launch(nil, false, nil, nil, 482, nil, nil, 503, nil, 497)
		assert(stalled and late == 504, "missed the last high resolution draw at " .. late)
		local stuck = launch(nil, false, nil, nil, 700, nil, nil, 700, nil, 700)
		assert(stuck == 600, "a stuck field must release at the global deadline")
	end)
	test("Solo waits for the rebuilt field even after a previous download timed out", function()
		launch(nil, true)
		launch("stuck", true)
	end)
	test("a slow batch with ongoing downloads keeps the recovery clock alive", function()
		local frame, stalled = launch("slow")
		assert(frame == 33 and not stalled)
	end)
	test("a late recovery finishes the actual armor draw without unbounded retries", function()
		local frame, stalled = launch("resuming", false, nil, nil, 66)
		assert(frame == 67 and stalled, "went live before the recovered tank texture at " .. frame)
		assert(launch("trickle") == 72, "continuing callbacks must not hold launch forever")
	end)
	test("a stuck download exposes recovery and cannot block Play forever", function()
		local frame, stalled = launch("stuck")
		assert(frame == 60 and stalled and stalled < frame)
	end)
end
