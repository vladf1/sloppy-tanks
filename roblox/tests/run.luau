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

test("every exported mesh chunk decodes to the size its header gives", function()
	local MeshData = shared("MeshData")
	local meshes = `{ROOT}/src/shared/Meshes`
	if not fs.isDir(meshes) then
		print("      (no Meshes/: run `bun roblox/tools/export-levels.ts`)")
		return
	end
	local checked = 0
	local imageCount = #load(`{meshes}/Images/init.luau`).models
	local function chunkBytes(name: string, refs: { number }): buffer
		local segments = {}
		for i = 1, #refs, 2 do
			local data = load(string.format("%s/%s/Data_%03d.luau", meshes, name, refs[i]))
			table.insert(segments, data[refs[i + 1]])
		end
		return MeshData.decode(table.concat(segments))
	end
	for _, name in fs.readDir(meshes) do
		local group = load(`{meshes}/{name}/init.luau`)
		if name == "Images" then
			for id, image in group.models do
				local bytes = chunkBytes(name, group.chunks[image.chunk])
				check(
					buffer.len(bytes) == image.width * image.height * image.channels,
					`image {id}: {buffer.len(bytes)} bytes for {image.width}×{image.height}×{image.channels}`
				)
			end
			continue
		end
		for id, refs in group.chunks do
			local bytes = chunkBytes(name, refs)
			check(
				MeshData.size(bytes) == buffer.len(bytes),
				`{name} chunk {id}: header says {MeshData.size(bytes)} bytes, has {buffer.len(bytes)}`
			)
			check(
				refs.image == nil or (refs.image >= 1 and refs.image <= imageCount),
				`{name} chunk {id} samples image {refs.image} of {imageCount}`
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
