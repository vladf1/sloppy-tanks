--!nocheck
-- Headless tests for the shared modules, run with Lune outside Roblox:
--   lune run roblox/tests/run.luau
-- Each module loads with a stand-in `script` whose Parent resolves siblings by name,
-- the way `require(script.Parent.Config)` resolves in the Rojo tree. Lune's
-- @lune/roblox provides Vector2, Vector3, CFrame, Color3 and Enum with Roblox's maths.

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local roblox = require("@lune/roblox")

local ROOT = string.match(debug.info(1, "s"), "^@?(.*)/tests/run") or "roblox"

local GLOBALS = {
	Vector2 = roblox.Vector2,
	Vector3 = roblox.Vector3,
	CFrame = roblox.CFrame,
	Color3 = roblox.Color3,
	Enum = roblox.Enum,
}

-- One loaded module per path, as Roblox caches a ModuleScript's result.
local loaded: { [string]: any } = {}

local function folder(path: string)
	return setmetatable({}, {
		__index = function(_, name: string)
			return { __module = `{path}/{name}.luau` }
		end,
	})
end

local function load(path: string): any
	if loaded[path] ~= nil then
		return loaded[path]
	end
	local directory = string.match(path, "^(.*)/[^/]+$")
	local environment = table.clone(GLOBALS)
	environment.script = { Parent = folder(directory), Name = path }
	environment.require = function(target)
		return load(target.__module)
	end
	local chunk = luau.load(fs.readFile(path), { debugName = path, environment = environment })
	local result = chunk()
	loaded[path] = result
	return result
end

local function shared(name: string): any
	return load(`{ROOT}/src/shared/{name}.luau`)
end

-- A minimal runner: each test is a function that errors on failure.
local tests: { { name: string, run: () -> () } } = {}
local function test(name: string, run: () -> ())
	table.insert(tests, { name = name, run = run })
end

local function check(condition: any, message: string)
	if not condition then
		error(message, 2)
	end
end

local function near(actual: number, expected: number, tolerance: number, message: string)
	if math.abs(actual - expected) > tolerance then
		error(`{message}: expected {expected} ± {tolerance}, got {actual}`, 2)
	end
end

local Config = shared("Config")
local Driving = shared("Driving")
local Layout = shared("Layout")

local STEP = 1 / 60

-- Config ---------------------------------------------------------------------------

test("ranks rise at their xp thresholds", function()
	local cases =
		{ { 0, 1 }, { 299, 1 }, { 300, 2 }, { 749, 2 }, { 750, 3 }, { 1500, 4 }, { 99999, 4 } }
	for _, case in cases do
		local rank, index = Config.rankFor(case[1])
		check(index == case[2], `xp {case[1]} gave rank {index}, expected {case[2]}`)
		check(rank == Config.Ranks[case[2]], "rank table entry")
	end
end)

test("every ammo kind has a pickup and the order lists them all", function()
	check(#Config.AmmoOrder == 5, "five ammo kinds")
	for _, id in Config.AmmoOrder do
		check(Config.Weapons[id], `weapon {id}`)
		if id ~= "Standard" then
			check(Config.Pickups[id] and Config.Pickups[id].ammo == id, `pickup refills {id}`)
		end
	end
end)

test("lighter tanks are faster and frailer", function()
	local scout, balanced, heavy =
		Config.Vehicles.Scout, Config.Vehicles.Balanced, Config.Vehicles.Heavy
	check(scout.speed > balanced.speed and balanced.speed > heavy.speed, "speed order")
	check(scout.health < balanced.health and balanced.health < heavy.health, "health order")
	-- A tank must not outrun the standard shell, or it could dodge its own fire.
	check(
		scout.speed * Config.Driving.speedBoost < Config.Weapons.Standard.speed * 1.5,
		"shell outruns a boosted scout"
	)
end)

-- Driving --------------------------------------------------------------------------

local function drive(heading: number, move, seconds: number, reverseGear: boolean?)
	local result = { heading = heading, velocity = roblox.Vector2.zero }
	for _ = 1, math.round(seconds / STEP) do
		result = Driving.step(result.heading, move, 30, false, reverseGear == true, STEP)
	end
	return result
end

test("a held stick along the hull drives at top speed", function()
	local result = drive(0, roblox.Vector2.new(0, 1), 0.5)
	near(result.heading, 0, 1e-9, "heading")
	near(result.velocity.Y, 30, 1e-6, "forward speed")
	near(result.velocity.X, 0, 1e-6, "sideways speed")
end)

test("forward matches the velocity direction and the orientation's look vector", function()
	for _, heading in { 0, 0.7, -2.1, math.pi / 2 } do
		local forward = Driving.forward(heading)
		local look = Driving.orientation(heading).LookVector
		near(forward.X, look.X, 1e-5, "look X")
		near(forward.Z, look.Z, 1e-5, "look Z")
		near(Driving.headingOf(Driving.orientation(heading)), heading, 1e-5, "heading round trip")
	end
end)

test("a quarter turn takes about 0.45 s and sheds speed while turning", function()
	local move = roblox.Vector2.new(1, 0) -- +X is a quarter turn from heading 0
	local early = drive(0, move, 0.1)
	check(early.velocity.Magnitude < 30 * 0.9, "still slowed mid-turn")
	local turned = drive(0, move, 0.5)
	near(turned.heading, math.pi / 2, 1e-6, "turned onto +X")
	near(turned.velocity.X, 30, 1e-6, "full speed once aligned")
end)

test("reverse gear backs toward a target behind instead of turning around", function()
	local result = drive(0, roblox.Vector2.new(0, -1), 0.3, true)
	near(result.heading, 0, 1e-9, "kept its heading")
	near(result.velocity.Y, -30 * Config.Driving.reverseSpeed, 1e-6, "reverse speed")
	local turned = drive(0, roblox.Vector2.new(0, -1), 1.2, false)
	near(math.abs(turned.heading), math.pi, 1e-6, "without reverse gear it turns around")
end)

test("the deadzone holds the tank still", function()
	local result = Driving.step(1, roblox.Vector2.new(0.03, 0.02), 30, false, false, STEP)
	near(result.heading, 1, 1e-9, "heading")
	check(result.velocity.Magnitude == 0, "no drive")
end)

-- Layout ---------------------------------------------------------------------------

local largest = Config.Vehicles.Heavy
local HULL_RADIUS = math.sqrt(largest.width ^ 2 + largest.length ^ 2) / 2 / Config.M

-- Whether a point lies within `margin` of a cover's box, turned as the arena turns it:
-- CFrame.Angles(0, turn, 0) takes the box's local X to (cos, 0, -sin) in the world.
local function inside(cover, x: number, z: number, margin: number): boolean
	local dx, dz = x - cover.x, z - cover.z
	local c, s = math.cos(cover.turn), math.sin(cover.turn)
	local localX = dx * c - dz * s
	local localZ = dx * s + dz * c
	return math.abs(localX) < cover.w / 2 + margin and math.abs(localZ) < cover.d / 2 + margin
end

-- Every cover blocks, Boundary too: the Neighborhood's yard walls are Boundary cover
-- inside the playable square, and the arena's own walls stand outside it.
local function solid(_cover): boolean
	return true
end

-- Runs a check on every map in the rotation, naming the map that fails.
local function eachMap(run: (map: any) -> ())
	local ids = table.clone(Layout.order)
	for _, id in Layout.extraOrder do
		table.insert(ids, id)
	end
	for _, id in ids do
		local map = Layout.maps[id]
		check(map and map.id == id, `map {id} is defined`)
		local ok, message = pcall(run, map)
		if not ok then
			error(`{map.name}: {message}`, 2)
		end
	end
end

test("every spawn lane clears cover by a hull's reach", function()
	eachMap(function(map)
		for team = 1, 2 do
			for _, spawn in Layout.spawns(team, map.scale) do
				check(
					math.abs(spawn.X) + HULL_RADIUS < map.half
						and math.abs(spawn.Y) + HULL_RADIUS < map.half,
					"inside the walls"
				)
				for _, cover in map.cover do
					if solid(cover) then
						check(
							not inside(cover, spawn.X, spawn.Y, HULL_RADIUS),
							`spawn {spawn} overlaps {cover.kind} at {cover.x},{cover.z}`
						)
					end
				end
			end
		end
	end)
end)

test("every pickup sits in the open where a tank can reach it", function()
	eachMap(function(map)
		local reach = Config.PickupRadius / Config.M
		for _, pickup in map.pickups do
			check(Config.Pickups[pickup.kind], `known kind {pickup.kind}`)
			check(
				math.abs(pickup.x) < map.half - 1 and math.abs(pickup.z) < map.half - 1,
				`{pickup.kind} inside the walls`
			)
			for _, cover in map.cover do
				if solid(cover) then
					check(
						not inside(cover, pickup.x, pickup.z, 0.5),
						`{pickup.kind} at {pickup.x},{pickup.z} inside {cover.kind}`
					)
				end
			end
			check(reach > 0, "pickup radius")
		end
	end)
end)

test("cover and pickups are mirrored by 180 degrees for equal team access", function()
	eachMap(function(map)
		-- The Neighborhood is traced from a real street plan and the Stress Grid's obstacle
		-- pattern is not point-symmetric in the original either.
		if map.id == "Neighborhood" or map.id == "StressTest" then
			return
		end
		local function has(list, kind: string, x: number, z: number): boolean
			for _, item in list do
				if
					item.kind == kind
					and math.abs(item.x - x) < 1e-6
					and math.abs(item.z - z) < 1e-6
				then
					return true
				end
			end
			return false
		end
		for _, cover in map.cover do
			check(
				has(map.cover, cover.kind, -cover.x, -cover.z),
				`{cover.kind} at {cover.x},{cover.z} has no mirror`
			)
		end
		for _, pickup in map.pickups do
			check(
				has(map.pickups, pickup.kind, -pickup.x, -pickup.z),
				`{pickup.kind} at {pickup.x},{pickup.z} has no mirror`
			)
		end
		local blue, red = Layout.spawns(1, map.scale), Layout.spawns(2, map.scale)
		for i, spawn in blue do
			check(spawn == -red[i], `spawn lane {i} mirrors`)
		end
	end)
end)

test("cover stays inside the arena and destructibles have health", function()
	eachMap(function(map)
		for _, cover in map.cover do
			if cover.kind == "Boundary" then
				check(cover.hp == math.huge, "boundary walls never break")
			else
				check(
					math.abs(cover.x) + cover.w / 2 <= map.half
						and math.abs(cover.z) + cover.d / 2 <= map.half,
					`{cover.kind} at {cover.x},{cover.z} inside`
				)
				check(cover.hp > 0, `{cover.kind} health`)
			end
		end
	end)
end)

test("the arena has a builder and a ground for every map's cover", function()
	local arena = fs.readFile(`{ROOT}/src/server/Arena.luau`)
	eachMap(function(map)
		local levelFile = `{ROOT}/src/server/Levels/{map.id}.luau`
		local themed = fs.isFile(levelFile)
			and string.find(fs.readFile(levelFile), "ground =", 1, true)
		check(
			string.find(arena, `function grounds.{map.id}(`, 1, true) or themed,
			`ground for {map.id}`
		)
		for _, cover in map.cover do
			check(
				string.find(arena, `function builders.{cover.kind}(`, 1, true),
				`builder for {cover.kind}`
			)
		end
	end)
end)

-- A coarse reachability check: flood the open cells a hull can occupy from one spawn
-- and require every other spawn and every pickup to be reachable.
test("every spawn and pickup is reachable by the largest hull", function()
	eachMap(function(map)
		local CELL = 1
		local cells = math.floor(map.half * 2 / CELL)
		local function blocked(i: number, j: number): boolean
			local x = -map.half + (i + 0.5) * CELL
			local z = -map.half + (j + 0.5) * CELL
			local clearance = largest.width / 2 / Config.M
			if math.abs(x) > map.half - clearance or math.abs(z) > map.half - clearance then
				return true
			end
			for _, cover in map.cover do
				if solid(cover) and inside(cover, x, z, clearance) then
					return true
				end
			end
			return false
		end
		local function cellOf(x: number, z: number): (number, number)
			return math.floor((x + map.half) / CELL), math.floor((z + map.half) / CELL)
		end
		local seen = {}
		local start = Layout.spawns(1, map.scale)[1]
		local si, sj = cellOf(start.X, start.Y)
		local queue = { { si, sj } }
		seen[si * cells + sj] = true
		local head = 1
		while head <= #queue do
			local i, j = queue[head][1], queue[head][2]
			head += 1
			for _, step in { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } } do
				local ni, nj = i + step[1], j + step[2]
				local key = ni * cells + nj
				if
					ni >= 0
					and nj >= 0
					and ni < cells
					and nj < cells
					and not seen[key]
					and not blocked(ni, nj)
				then
					seen[key] = true
					table.insert(queue, { ni, nj })
				end
			end
		end
		local function reachable(x: number, z: number): boolean
			local i, j = cellOf(x, z)
			return seen[i * cells + j] == true
		end
		for team = 1, 2 do
			for _, spawn in Layout.spawns(team, map.scale) do
				check(reachable(spawn.X, spawn.Y), `spawn {spawn} reachable`)
			end
		end
		for _, pickup in map.pickups do
			check(reachable(pickup.x, pickup.z), `{pickup.kind} at {pickup.x},{pickup.z} reachable`)
		end
	end)
end)

-- Meshes ---------------------------------------------------------------------------

-- MeshData reaches for AssetService only when it builds a mesh.
GLOBALS.game = {
	GetService = function()
		return {}
	end,
}
GLOBALS.buffer = buffer

-- A group's index module and its bytes, read back from the binary model the exporter
-- wrote (build/meshes/<name>.rbxm: a Folder of pages, each a binary string attribute).
local MESHES = `{ROOT}/src/shared/Meshes`
local MESH_BYTES = `{ROOT}/build/meshes`

local function meshGroup(name: string): (any, string)
	local group = load(`{MESHES}/{name}.luau`)
	local folder = roblox.deserializeModel(fs.readFile(`{MESH_BYTES}/{name}.rbxm`))[1]
	check(folder.Name == name, `{name}.rbxm holds {folder.Name}`)
	check(
		folder:GetAttribute("Hash") == group.hash,
		`{name}.rbxm holds bytes {folder:GetAttribute("Hash")}, its module indexes {group.hash}`
	)
	local pages = {}
	for index = 1, #folder:GetChildren() do
		local page = folder:FindFirstChild(string.format("P%03d", index))
		check(page ~= nil, `{name} page {index}`)
		local bytes = page:GetAttribute("Bytes")
		check(type(bytes) == "string", `{name} page {index} carries its bytes`)
		check(
			index == #folder:GetChildren() or #bytes == group.pageBytes,
			`{name} page {index} is full`
		)
		table.insert(pages, bytes)
	end
	return group, table.concat(pages)
end

local function chunkBytes(group: any, bytes: string, id: number): buffer
	local entry = group.chunks[id]
	check(entry[1] + entry[2] <= #bytes, `chunk {id} lies within the group's bytes`)
	return buffer.fromstring(string.sub(bytes, entry[1] + 1, entry[1] + entry[2]))
end

local function meshGroups(): { string }
	local names = {}
	if fs.isDir(MESHES) and fs.isDir(MESH_BYTES) then
		for _, file in fs.readDir(MESHES) do
			local name = string.match(file, "^(.+)%.luau$")
			if name and not string.match(name, "^Ruins_") then
				table.insert(names, name)
			end
		end
	end
	if #names == 0 then
		print("      (no Meshes/ or build/meshes/: run `bun roblox/tools/export-levels.ts`)")
	end
	return names
end

test("every exported mesh chunk decodes to the size its header gives", function()
	local MeshData = shared("MeshData")
	local names = meshGroups()
	if #names == 0 then
		return
	end
	local checked = 0
	local imageCount = #load(`{MESHES}/Images.luau`).models
	for _, name in names do
		local group, bytes = meshGroup(name)
		if name == "Images" then
			for id, image in group.models do
				local pixels = chunkBytes(group, bytes, image.chunk)
				check(
					buffer.len(pixels) == image.width * image.height * image.channels,
					`image {id}: {buffer.len(pixels)} bytes for {image.width}×{image.height}×{image.channels}`
				)
			end
			continue
		end
		for id, entry in group.chunks do
			local data = chunkBytes(group, bytes, id)
			check(
				MeshData.size(data) == buffer.len(data),
				`{name} chunk {id}: header says {MeshData.size(data)} bytes, has {buffer.len(data)}`
			)
			check(
				entry.image == nil or (entry.image >= 1 and entry.image <= imageCount),
				`{name} chunk {id} samples image {entry.image} of {imageCount}`
			)
			checked += 1
		end
		for _, model in (if name == "Tanks" then {} else group.models) do
			for _, piece in model do
				for _, chunk in piece.chunks do
					check(
						group.chunks[chunk] ~= nil,
						`{name}: piece {piece.name} names chunk {chunk}`
					)
				end
			end
		end
	end
	check(checked > 0, "some chunks")
end)

test("every house's collapse runs cover its mesh chunks", function()
	if #meshGroups() == 0 then
		return
	end
	local houses = 0
	for _, file in fs.readDir(MESHES) do
		local mapId = string.match(file, "^Ruins_(.+)%.luau$")
		if not mapId then
			continue
		end
		local ruins = load(`{MESHES}/{file}`)
		local group, bytes = meshGroup(`Cover_{mapId}`)
		for coverId, house in ruins do
			houses += 1
			local model = group.models[coverId]
			check(model ~= nil and #model == 1, `{mapId} house {coverId} is one exported piece`)
			local chunks = model[1].chunks
			check(
				#house.runs == #chunks,
				`{mapId} house {coverId}: runs for {#house.runs} of {#chunks} chunks`
			)
			for k, runs in house.runs do
				local triangles = buffer.readu32(chunkBytes(group, bytes, chunks[k]), 16)
				local total = 0
				for i = 1, #runs, 2 do
					local body, count = runs[i], runs[i + 1]
					check(
						body == 0 or house.bodies[body] ~= nil,
						`{mapId} house {coverId} names body {body}`
					)
					check(count > 0, `{mapId} house {coverId}: an empty run`)
					total += count
				end
				check(
					total == triangles,
					`{mapId} house {coverId} chunk {k}: runs cover {total} of {triangles} triangles`
				)
			end
		end
	end
	check(houses > 0, "some houses")
end)

-- Battle Setup ---------------------------------------------------------------------

test("battle setup has a card for every map and every bot difficulty", function()
	local Catalog = shared("Catalog")
	for _, list in { Layout.order, Layout.extraOrder } do
		for _, id in list do
			local card = Catalog.MAP_CARDS[id]
			check(card and card.description ~= "", `map card for {id}`)
		end
	end
	local offered = 0
	for _, option in Catalog.DIFFICULTY_OPTIONS do
		check(Config.Difficulty[option.id], `{option.id} is a bot difficulty`)
		check(Catalog.difficulty(option.id) == option, `{option.id} looks itself up`)
		offered += 1
	end
	local known = 0
	for _ in Config.Difficulty do
		known += 1
	end
	check(offered == known, "every bot difficulty is offered")
	check(Config.Difficulty[Config.BotDifficulty], "the default difficulty is offered")
end)

-- The battle report -----------------------------------------------------------------

test("the report titles the round from the viewer's side", function()
	local Report = shared("BattleReport")
	local names = { "BLUE", "RED" }
	local outcome, title, lede = Report.outcome({ scores = { 5, 1 }, endedEarly = true }, 1, names)
	check(outcome == "endedAhead" and title == "LEAD HELD", `early lead: {title}`)
	check(lede == "Your team led by 4 kills when you ended the battle.", lede)
	check(Report.won(outcome), "a lead held is crowned")
	outcome, title, lede = Report.outcome({ scores = { 5, 1 }, endedEarly = true }, 2, names)
	check(
		title == "CUT SHORT" and lede == "Blue team led by 4 kills when you ended the battle.",
		lede
	)
	_, title, lede = Report.outcome({ scores = { 3, 3 }, endedEarly = true }, 1, names)
	check(title == "STALEMATE" and lede == "The teams were level when you ended the battle.", lede)
	outcome, title, lede = Report.outcome({ scores = { 100, 97 }, winner = 1 }, 1, names)
	check(
		outcome == "won" and title == "VICTORY" and lede == "Your team took the round by 3.",
		lede
	)
	outcome, title, lede =
		Report.outcome({ scores = { 41, 42 }, winner = 2, overtime = true }, 1, names)
	check(outcome == "lost" and title == "DEFEAT", title)
	check(lede == "Red team took the round in overtime.", lede)
	check(Report.lost(outcome), "a defeat is a loss")
end)

test("the report's tiles, standout and measure follow the original's rules", function()
	local Report = shared("BattleReport")
	local stats = { kills = 0, damage = 0, bestLife = 0, longestLife = 16 }
	local best, improved, count = Report.compareBests(nil, stats)
	check(count == 0 and next(improved) == nil, "a first round improves nothing")
	local tiles = Report.tiles(stats, best, improved, 0, 0)
	check(#tiles == 5 and tiles[1].label == "Kills", "kills then four tiles")
	check(tiles[2].label == "Damage dealt" and tiles[3].label == "Best spree", "tile order")
	check(tiles[4].value == "0:16" and tiles[5].value == "—", "longest life and no shots")
	check(tiles[5].footer == "0 / 0 HITS", tiles[5].footer)
	local progress = Report.progress(0, best.kills, false)
	check(progress.text == "No kills this round" and progress.meter == 0, progress.text)

	-- A second round: damage beats the best, accuracy is sharp, kills fall short.
	local second = { kills = 2, damage = 1234.4, bestLife = 3, longestLife = 75 }
	local saved = { kills = 5, damage = 900, bestLife = 4, longestLife = 200 }
	best, improved, count = Report.compareBests(saved, second)
	check(count == 1 and improved.damage, "damage improved")
	check(best.kills == 5 and best.damage == 1234.4, "bests keep the higher")
	tiles = Report.tiles(second, best, improved, 10, 7)
	check(tiles[2].value == "1,234" and tiles[2].footer == "NEW BEST", tiles[2].footer)
	check(tiles[2].record and tiles[2].standout, "a new best is the standout")
	check(tiles[3].footer == "BEST 4" and not tiles[3].standout, tiles[3].footer)
	check(tiles[4].footer == "BEST 3:20", tiles[4].footer)
	check(tiles[5].value == "70%" and tiles[5].footer == "7 / 10 HITS", tiles[5].value)
	check(Report.standout(second, {}, 10, 7) == "accuracy", "sharp shooting next")
	check(Report.standout(second, {}, 4, 4) == "bestLife", "too few shots: the spree")
	check(Report.standout({ bestLife = 2 }, {}, 4, 4) == nil, "nothing stands out")
	progress = Report.progress(2, 5, false)
	check(progress.text == "3 short of your best · 5" and progress.meter == 0.4, progress.text)
	check(Report.progress(5, 5, false).record, "a tie is named in gold")
	check(Report.progress(6, 6, true).text == "NEW PERSONAL BEST", "a record")
	local record, text = Report.note(2, "Pine Village", "Hard")
	check(record == "2 NEW PERSONAL BESTS" and text == "on Pine Village · Hard", record)
	check(Report.note(0, "Pine Village", "Hard") == nil, "no note without a best")
	check(Report.thousands(1234567) == "1,234,567" and Report.thousands(999) == "999", "thousands")
	check(Report.longestLife(40, 100, 160, true) == 60, "the current life counts while it lasts")
	check(Report.longestLife(40, 100, 160, false) == 40, "a wreck counts only finished lives")
end)

test("the boards rank by kills then wrecks and crown one MVP", function()
	local Report = shared("BattleReport")
	local rows = {
		{ id = 1, name = "rivet", team = 1, kills = 3, deaths = 1 },
		{ id = 2, name = "RUMBLE", team = 1, kills = 3, deaths = 0 },
		{ id = 3, name = "Flint", team = 2, kills = 1, deaths = 2 },
		{ id = 4, name = "anvil", team = 1, kills = 0, deaths = 0 },
	}
	local blue = Report.ranked(rows, 1)
	check(blue[1].id == 2 and blue[2].id == 1 and blue[3].id == 4, "kills, then fewer wrecks")
	check(#Report.ranked(rows, 2) == 1, "each team its own")
	check(Report.mostValuable(rows) == 2, "the MVP")
	check(
		Report.mostValuable({ { id = 9, name = "A", team = 1, kills = 0, deaths = 0 } }) == nil,
		"no MVP before a kill"
	)
end)

test("the logo and the report's marks rasterize from their paths", function()
	local VectorArt = shared("VectorArt")
	local logo = VectorArt.rasterize(VectorArt.SOURCES.logo)
	check(logo.width == 456 and logo.height == 312, `logo size {logo.width}×{logo.height}`)
	-- The texel at a point of the logo's layout box, before its tilt.
	local function alphaAt(image, x: number, y: number): number
		local column = math.floor((x - VectorArt.LOGO_VIEW[1]) * 3)
		local row = math.floor((y - VectorArt.LOGO_VIEW[2]) * 3)
		return buffer.readu8(image.pixels, (row * image.width + column) * 4 + 3)
	end
	local function colorAt(image, x: number, y: number): (number, number, number)
		local column = math.floor((x - VectorArt.LOGO_VIEW[1]) * 3)
		local row = math.floor((y - VectorArt.LOGO_VIEW[2]) * 3)
		local at = (row * image.width + column) * 4
		return buffer.readu8(image.pixels, at),
			buffer.readu8(image.pixels, at + 1),
			buffer.readu8(image.pixels, at + 2)
	end
	-- TANKS's T stem is gold; the O of SLOPPY has a hole (darker than the white letter).
	local r, g, b = colorAt(logo, 9, 45)
	check(r > 240 and g > 190 and b < 90, `T is gold: {r},{g},{b}`)
	check(alphaAt(logo, 9, 45) == 255, "T is opaque")
	local holeR = colorAt(logo, 31.6, 11)
	local letterR, letterG, letterB = colorAt(logo, 27, 11)
	check(letterR > 240 and letterG > 240 and letterB > 240, "the O's ring is white")
	check(holeR < 200, "the O's counter is not filled")
	for _, name in { "star", "again", "setup" } do
		local image = VectorArt.rasterize(VectorArt.SOURCES[name])
		local covered = 0
		for index = 0, image.width * image.height - 1 do
			if buffer.readu8(image.pixels, index * 4 + 3) > 128 then
				covered += 1
			end
		end
		check(covered > 400, `{name} covers {covered} texels`)
	end
	local setup = VectorArt.rasterize(VectorArt.SOURCES.setup)
	check(buffer.readu8(setup.pixels, (36 * 72 + 36) * 4 + 3) == 0, "the setup mark's gap is clear")
	local rays = VectorArt.rays(312, 0.5)
	check(rays.width == 312, "the rays' image")
end)

-- Tank geometry --------------------------------------------------------------------

local Vector3, CFrame = GLOBALS.Vector3, GLOBALS.CFrame

-- Measured in the original (sloppy-core): the live body's resting height (m) and each
-- tracked hull's width (m) at its vehicle's scale.
local ORIGINAL_BODY_REST = 0.6
local ORIGINAL_HULL_WIDTH = { Scout = 1.9127, Balanced = 1.95, Heavy = 2.1445 }

test("tanks stand and seat their eye where the original draws them", function()
	local TankGeometry = shared("TankGeometry")
	local M = Config.M
	local seat = Config.FirstPerson
	for _, id in Config.VehicleOrder do
		local scale = TankGeometry.modelScale(id)
		-- A hull part resting on the ground: the model's origin rides 0.2 m above it.
		local h = Config.Vehicles[id].height
		local hullCentre = h / 2
		local origin = hullCentre + TankGeometry.modelOrigin(h).Y
		near(origin / M, ORIGINAL_BODY_REST - 0.4, 1e-6, `{id} model origin`)
		-- Its tracks just clear the ground, as the original's do.
		local tracks = origin / M + TankGeometry.TRACK_GROUND * scale
		check(tracks > 0.02 and tracks < 0.05, `{id} tracks {tracks} m over the ground`)
		-- The seat: the original's eye over the ground (`place_eye` on the instance).
		local eye = seat.eyes[id]
		local expected = ORIGINAL_BODY_REST - 0.4 + (eye.height - seat.eyeDrop) * scale
		local turret = CFrame.new(0, hullCentre, 0) * TankGeometry.modelOrigin(h)
		local offset =
			Vector3.new(seat.eyeSide, eye.height - seat.eyeDrop, eye.forward + seat.eyeAhead)
		local placed = turret * (offset * eye.scale * M)
		near(placed.Y / M, expected, 1e-6, `{id} eye height`)
		near(eye.scale, scale, 1e-12, `{id} eye scale`)
	end
	near(
		ORIGINAL_BODY_REST - 0.4 + (2.32 - 0.05) * TankGeometry.modelScale("Balanced"),
		2.029,
		0.001,
		"the Bruiser's eye height"
	)
end)

test("the exported tank meshes carry their vehicle's scale", function()
	if not fs.isFile(`{MESH_BYTES}/Tanks.rbxm`) then
		return
	end
	local group, bytes = meshGroup("Tanks")
	for _, id in Config.VehicleOrder do
		local model = group.models[id][1]
		local hull
		for _, piece in model do
			if piece.name == "hull" then
				hull = piece
			end
		end
		check(hull ~= nil, `{id} has a hull piece`)
		-- The widest of the hull's chunks (its x extent from the header's quantisation),
		-- already in metres: the port draws the meshes as they are.
		local width = 0
		for _, chunk in hull.chunks do
			local data = chunkBytes(group, bytes, chunk)
			width = math.max(width, -2 * buffer.readf32(data, 20))
		end
		near(width, ORIGINAL_HULL_WIDTH[id], 0.01, `{id} hull width (m)`)
	end
end)

-- Burning wrecks -------------------------------------------------------------------

local function burnFor(WreckFire, burn, seconds: number, velocity, standing: boolean, left)
	local alive = true
	for _ = 1, math.floor(seconds / STEP + 0.5) do
		alive = WreckFire.step(burn, STEP, velocity, standing, left and left(burn.age))
		if not alive then
			break
		end
	end
	return alive
end

test("a wreck catches fire once it rests, burns 12 s and smoulders to 24 s", function()
	local WreckFire = shared("WreckFire")
	local burn = WreckFire.newBurn()
	-- Thrown: it only trails smoke.
	burnFor(WreckFire, burn, 0.5, Vector3.new(0, 4, 3), true)
	check(WreckFire.fire(burn, false) == 0, "no fire while the hull flies")
	check(WreckFire.smoke(burn) == 0, "no column while the hull flies")
	-- At rest it catches within a third of a second.
	burnFor(WreckFire, burn, 0.4, Vector3.zero, true)
	check(burn.caught, "the fire took hold")
	near(WreckFire.fire(burn, false), 1, 1e-9, "full fire")
	check(WreckFire.fire(burn, true) == 0, "an upturned hull vents no flame")
	-- Shoved along the ground it burns on; thrown again it is blown out.
	burnFor(WreckFire, burn, 0.2, Vector3.new(3, 0, 0), true)
	check(burn.caught, "a shove leaves the fire burning")
	burnFor(WreckFire, burn, 0.3, Vector3.new(0, 5, 0), true)
	check(not burn.caught, "a throw blows it out")
	burnFor(WreckFire, burn, 0.4, Vector3.zero, true)
	-- The flames die down from 55% of BURN_SECONDS and are out at it.
	burnFor(WreckFire, burn, 12 - burn.age, Vector3.zero, true)
	check(WreckFire.fire(burn, false) < 1e-6, "the flames are out at 12 s")
	check(WreckFire.smoke(burn) > 0.2, "the column still rises after the flames")
	check(not burnFor(WreckFire, burn, 12.1, Vector3.zero, true), "the burn ends at 24 s")
	near(burn.age, WreckFire.SMOULDER_SECONDS, STEP * 1.5, "it ends at SMOULDER_SECONDS")
end)

test("a wreck's fire dies down before it sinks and goes with it", function()
	local WreckFire = shared("WreckFire")
	-- The port's wreck lies WRECK_REST + CLEANUP_SECONDS (10 s) after its death.
	local lies = WreckFire.WRECK_REST + WreckFire.CLEANUP_SECONDS
	local function left(age: number): number
		return lies - age
	end
	local burn = WreckFire.newBurn()
	burnFor(
		WreckFire,
		burn,
		lies - WreckFire.CLEANUP_SECONDS - WreckFire.DIE_DOWN_SECONDS,
		nil,
		true,
		left
	)
	-- Unfound hulls catch after UNFOUND_CATCH_SECONDS; this one is long caught.
	near(burn.fuel, 1, 1e-9, "full fuel until the die-down")
	burnFor(WreckFire, burn, WreckFire.DIE_DOWN_SECONDS, nil, true, left)
	check(burn.fuel < 0.01, `fuel {burn.fuel} spent as the sink begins`)
	check(WreckFire.fire(burn, false) < 0.01, "the flames are out before the hull sinks")
	check(WreckFire.smoke(burn) > 0, "smoke lingers while the hull sinks")
	-- Gone, its smoke clears within 1 / CLEAR_RATE seconds.
	check(burnFor(WreckFire, burn, 1, nil, false, left), "still clearing")
	check(not burnFor(WreckFire, burn, 0.2, nil, false, left), "cleared")
end)

test("the wreck's flame and column keep the original's sizes", function()
	local WreckFire = shared("WreckFire")
	local TankGeometry = shared("TankGeometry")
	local ring = TankGeometry.wreckRing("Balanced")
	near(ring.radius, 0.65 * TankGeometry.modelScale("Balanced"), 1e-9, "ring radius")
	-- The ring's top over the model's origin (m), from `wreck_vents`.
	near(ring.top.Y / Config.M, 0.695 * TankGeometry.modelScale("Balanced"), 1e-6, "ring height")
	-- √(2 r) × 3.8 m at full fire and vigour 1; 18% of it as the fire catches.
	local full = WreckFire.flameHeight(ring.radius, 1, 1)
	near(full, math.sqrt(2 * ring.radius) * 3.8, 1e-9, "full flame")
	near(WreckFire.flameHeight(ring.radius, 1, 0), full * 0.18, 1e-9, "a catching flame")
	local rise, radius, opacity = WreckFire.puff(1)
	near(rise, WreckFire.COLUMN_HEIGHT, 1e-9, "the column's height")
	near(radius, 3.9, 1e-9, "the top puff's radius")
	near(opacity, 0, 1e-9, "the top puff has faded")
	local _, _, low = WreckFire.puff(0.2)
	near(low, 0.85, 1e-9, "the low column's opacity")
end)

-- Atmosphere -----------------------------------------------------------------------

test("first person takes the calibrated level haze, overhead the thinned share", function()
	local Look = shared("Look")
	local overhead = Look.atmosphere("Village", 0)
	local seated = Look.atmosphere("Village", 1)
	-- Pine Village's haze over 200 m: near layer 0.207, far layer 0.237, together 0.395,
	-- of which Roblox's Atmosphere takes the calibrated 0.3.
	near(seated.density, 0.395 * 0.3, 0.001, "seated density")
	near(overhead.density, seated.density * 0.3, 1e-9, "overhead density")
	near(seated.haze, 0.6, 1e-9, "seated haze (mist 0.2)")
	near(overhead.haze, 0.18, 1e-9, "overhead haze")
	local half = Look.atmosphere("Village", 0.5)
	near(half.density, (overhead.density + seated.density) / 2, 1e-9, "the flight lerps")
	check(seated.color == overhead.color and seated.decay == overhead.decay, "same tints")
end)

-- Run ------------------------------------------------------------------------------

local failed = 0
for _, entry in tests do
	local ok, message = pcall(entry.run)
	if ok then
		print(`ok    {entry.name}`)
	else
		failed += 1
		print(`FAIL  {entry.name}\n      {message}`)
	end
end
print(`{#tests - failed} passed, {failed} failed`)
process.exit(if failed > 0 then 1 else 0)
