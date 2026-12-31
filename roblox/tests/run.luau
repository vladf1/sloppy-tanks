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

local Vector3 = roblox.Vector3
local Config = shared("Config")
local Driving = shared("Driving")
local Layout = shared("Layout")

local STEP = 1 / 60

require("./loading")(test)
require("./opening_assets")(test, ROOT)
require("./opening_armor")(test, ROOT)
require("./quickplay")(test, shared, ROOT)
require("./preview_handoff")(test, shared, ROOT)
require("./camera_motion")(test, shared, ROOT)
require("./scenery_clones")(test, ROOT, shared)
require("./scenery_replay")(test, ROOT)
require("./startup_failure")(test, ROOT)
require("./server_startup")(test, shared, ROOT)
require("./solo_damage_readiness")(test, shared, ROOT)
require("./sounds")(test, shared)
require("./touch")(test, shared)
require("./touch_controls")(test, shared, ROOT)
require("./phone_feedback")(test, shared, ROOT)
require("./roster")(test, shared, ROOT)
require("./reticle")(test, shared, ROOT)
require("./tank_style")(test, shared, ROOT)
require("./wreck_char")(test, shared, ROOT)
require("./solo")(test, shared)
require("./solo_interrupt")(test, ROOT)
require("./solo_milestone")(test, shared)
require("./hunter")(test, shared)
require("./navigation")(test, shared)
require("./bot_navigation")(test, shared)
require("./player_input")(test, shared)
require("./pickups")(test, shared)
require("./cover_motion")(test, shared, ROOT)
require("./tree_fall")(test, shared)
require("./timber")(test, shared)
require("./house_frame")(test, shared)
require("./tow")(test, shared)
require("./shot_motion")(test, shared)
require("./client_effects")(test, shared, ROOT)
require("./contacts")(test, shared, ROOT)
require("./relief")(test, shared)
require("./shell_flight")(test, shared, ROOT)
require("./cover_navigation")(test, shared, ROOT)
require("./house_footings")(test, shared, ROOT)
require("./house_skin_handoff")(test, ROOT)
require("./house_warmup")(test, ROOT)
require("./hung_files")(test, ROOT)
require("./house_fall")(test, shared, ROOT)
require("./fallen_pause")(test, shared, ROOT)
require("./deployment")(test, shared)
require("./career")(test, shared)
require("./daily_goals")(test, shared)
require("./arcade")(test, shared)
require("./ace_hunt")(test, shared, ROOT)
require("./career_store")(test, shared, ROOT)
require("./leaderboards")(test, shared, ROOT)
require("./teleport")(test, shared, ROOT)
require("./round_flow")(test, shared, ROOT)

test("quick play needs an untouched opening seat and uses the built arena", function()
	local Vote = shared("RoundVote")
	local ballot = Vote.new(1, Layout.order, nil, 0, "Harbor")
	check(ballot.suggested == "Harbor" and not Vote.canQuickPlay(ballot, 1), "wait for a seat")
	Vote.join(ballot, 1, 1)
	check(Vote.canQuickPlay(ballot, 1) and not Vote.canQuickPlay(ballot, 2), "own seat only")
	Vote.join(ballot, 2, 2)
	check(Vote.resolve(ballot) == "Harbor", "empty ballot must keep the ready arena")
	Vote.leave(ballot, 2)
	check(not Vote.canQuickPlay(ballot, 1), "keep timed vote visible")
	local pinned = Vote.new(2, { "Village" }, nil, 0, "Harbor")
	Vote.join(pinned, 1, 1)
	check(pinned.suggested == "Village", "pinned arena wins")
	Vote.cast(pinned, 1, { id = 2, view = "Cockpit" }, 2)
	check(not Vote.canQuickPlay(pinned, 1), "keep custom choice on rotation")
	local nextVote = Vote.new(3, Layout.order, "Village", 10, "Village")
	Vote.join(nextVote, 1, 10)
	check(not Vote.canQuickPlay(nextVote, 1), "keep the next round vote")
end)

test("first player starts immediately until a second player arrives", function()
	local Vote = shared("RoundVote")
	local ballot = Vote.new(1, Layout.order, nil, 10)
	check(#ballot.maps == 4 and table.find(ballot.maps, ballot.suggested), "all opening maps")
	Vote.join(ballot, 7, 12)
	Vote.join(ballot, 7, 13)
	local start = { id = 1, map = "Harbor", view = "Cockpit", ready = true }
	local accepted, skip = Vote.cast(ballot, 7, start, 60)
	check(accepted and skip and not ballot.deadline, "no solo countdown")
	Vote.join(ballot, 8, 61)
	Vote.join(ballot, 9, 62)
	accepted, skip = Vote.cast(ballot, 7, start, 62)
	check(accepted and not skip and ballot.deadline == 73, "cannot start over others")
	Vote.leave(ballot, 7)
	local map, view = Vote.resolve(ballot)
	check(map == Layout.order[1] and view == "Classic", "leaving withdraws both votes")
end)

test("a personal tank choice casts no votes and respects the ballot deadline", function()
	local Vote = shared("RoundVote")
	for _, opening in { true, false } do
		local ballot = Vote.new(4, Layout.order, if opening then nil else "Village", 30)
		Vote.join(ballot, 1, 30)
		local pick = { id = 4, vehicle = "Heavy", ready = true }
		local accepted, skip, vehicle = Vote.cast(ballot, 1, pick, 31)
		check(accepted and not skip and vehicle == "Heavy", "tank alone cannot launch")
		Vote.join(ballot, 2, 31)
		local first = ballot.voters[1]
		check(not first.map and not first.view, "tank cast a default vote")
		Vote.cast(ballot, 2, { id = 4, view = "Cockpit" }, 32)
		local _, _, changed = Vote.cast(ballot, 2, { id = 4, vehicle = "Scout" }, 33)
		check(changed == "Scout" and ballot.voters[2].view == "Cockpit", "vote overwritten")
		local map, view = Vote.resolve(ballot)
		check(map == ballot.suggested and view == "Cockpit", "tank affected the result")
		for _, invalid in { "Humvee", "unknown", {} } do
			check(not Vote.cast(ballot, 2, { id = 4, vehicle = invalid }, 33), "invalid tank")
		end
		check(not Vote.cast(ballot, 3, pick, 33), "unseated player")
		check(not Vote.cast(ballot, 1, pick, ballot.deadline), "late tank")
	end
end)

test("map and perspective votes are independent, replaceable and scoped to one round", function()
	local Vote = shared("RoundVote")
	local ballot = Vote.new(4, Layout.order, Layout.order[4], 30)
	check(#ballot.maps == 3 and not table.find(ballot.maps, Layout.order[4]), "exclude last map")
	local a, b = ballot.maps[1], ballot.maps[2]
	for id = 1, 3 do
		Vote.join(ballot, id, 31)
	end
	for _, bad in
		{
			{ id = 3, map = b },
			{ id = 4, view = "Other" },
			{ id = 4, map = {} },
			{ id = 4, map = Layout.order[4] },
			{ id = 4 },
		}
	do
		check(not Vote.cast(ballot, 1, bad, 31), "reject stale or malformed vote")
	end
	local both = { id = 4, map = b, view = "Cockpit" }
	check(not Vote.cast(ballot, 10, both, 31), "no unseated votes")
	check(Vote.cast(ballot, 1, both, 31), "both")
	Vote.cast(ballot, 2, both, 31)
	Vote.cast(ballot, 2, { id = 4, map = a }, 33)
	Vote.cast(ballot, 3, { id = 4, map = a, view = "Classic" }, 34)
	check(not Vote.cast(ballot, 2, both, 42), "deadline enforced")
	local map, view = Vote.resolve(ballot)
	check(map == a and view == "Cockpit", "independent majorities")
	Vote.leave(ballot, 2)
	map, view = Vote.resolve(ballot)
	check((map == a or map == b) and table.find(Vote.VIEWS, view), "ties only among leaders")
	local pinned = Vote.new(5, { a }, a, 45)
	check(#pinned.maps == 1 and Vote.resolve(pinned) == a, "pinned map")
end)

test(
	"side awards credit human achievements even without kills and disappear on quiet rounds",
	function()
		local Awards = shared("RoundAwards")
		local function row(id, kills, bot, stats)
			return {
				id = id,
				name = "Player" .. id,
				team = 1,
				kills = kills,
				deaths = 0,
				bot = bot,
				highlights = stats,
			}
		end
		local rows = {
			row(1, 0, false, { pickups = 6, trees = 2 }),
			row(2, 3, false, { coverDestroyed = 7 }),
			row(3, 8, true, { trees = 12 }),
		}
		local ranked, medals = Awards.results(rows)
		check(
			ranked[1].id == 3 and rows[1].id == 1,
			"podium keeps original scores and order intact"
		)
		check(
			#medals == 2 and medals[1].row.id == 1 and medals[2].row.id == 2,
			"spread awards over players"
		)
		check(
			medals[1].title == "LUMBERJACK" and medals[2].title == "WRECKING CREW",
			"real category winners"
		)
		local _, quiet = Awards.results({ row(4, 0, false, {}) })
		check(#quiet == 0, "no invented achievements")
	end
)

test("combat callouts follow the current combo instead of the round high", function()
	local Awards = shared("RoundAwards")
	local Record = shared("CombatRecord")
	local record = Record.new()
	for i, expected in { "KNOCKOUT!", "DOUBLE KILL!", "TRIPLE KILL!", "RAMPAGE!", "KNOCKOUT!" } do
		local count = Record.kill(record, if i == 5 then 10 else i, i, true, 100, 100, "Standard")
		check(Awards.callout(count) == expected, "combo " .. i)
	end
	check(record.stats.multikill == 4, "best survives a gap")
end)

-- Config ---------------------------------------------------------------------------

test("every level has its layout and its rules generated from the Rust game", function()
	local GameData = shared("GameData")
	local LevelData = shared("LevelData")
	for _, id in GameData.mapOrder do
		check(LevelData[id] ~= nil, `{id} has a layout in LevelData`)
		check(Layout.maps[id] ~= nil, `{id} is in Layout`)
	end
	for id in LevelData do
		check(id == "sharedPickups" or GameData.maps[id] ~= nil, `{id} has rules in GameData`)
	end
	check(
		table.concat(Layout.order, ",") == "Village,Harbor,Quarry,Neighborhood",
		"Roblox map rotation"
	)
	check(
		not Layout.maps.StressTest and not Layout.maps.Superstress,
		"stress maps excluded from Roblox"
	)
end)

test("the first view gives narrow phones more of the arena", function()
	near(Config.startingZoom(true, GLOBALS.Vector2.new(393, 852)), 52, 0, "portrait")
	near(Config.startingZoom(true, GLOBALS.Vector2.new(852, 393)), 40, 0, "landscape")
	near(Config.startingZoom(false, GLOBALS.Vector2.new(820, 1180)), 34, 0, "tablet")
end)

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
	for _, id in Layout.order do
		local map = Layout.maps[id]
		check(map and map.id == id, `map {id} is defined`)
		local ok, message = pcall(run, map)
		if not ok then
			error(`{map.name}: {message}`, 2)
		end
	end
end

test("opening slots keep both teams in the web formation, including the second row", function()
	local Spawn = shared("Spawn")
	local m = Config.M
	for i, z in { -46, -23, 0, 23, 46 } do
		local blue = Vector3.new(-53, 0, z) * m
		check(Spawn.opening(1, i - 1, 1) == blue, "Blue lane")
		check(Spawn.opening(2, i - 1, 1) == -blue, "Red lane")
		check(
			Spawn.opening(1, i + 4, 0.5) == blue * 0.5 + Vector3.new(3 * m, 0, 0),
			"unscaled row offset"
		)
	end
end)

test("respawn scoring considers sight to every enemy and nearby allies", function()
	local Spawn = shared("Spawn")
	local function at(x)
		return Vector3.new(x * Config.M, 10, 0)
	end
	local enemies = { at(25), at(32) }
	local function exposed(_, enemy)
		return enemy == enemies[2]
	end
	near(
		Spawn.score(Vector3.zero, enemies, {}, exposed),
		20,
		1e-6,
		"farther enemy has a clear shot"
	)
	near(Spawn.score(Vector3.zero, enemies, { at(4) }, exposed), 12, 1e-6, "crowded lane")
	near(Spawn.score(Vector3.zero, { at(80) }, {}, exposed), 50, 1e-6, "maximum distance")
end)

test("a detached wreck piece blocks a respawn until it stops colliding", function()
	local CFrame = roblox.CFrame
	local folder = roblox.Instance.new("Folder")
	local wreck = roblox.Instance.new("Model")
	wreck:SetAttribute("Wreck", true)
	wreck.Parent = folder
	local hull = roblox.Instance.new("Part")
	hull.Size = Vector3.new(6, 2, 10)
	hull.CFrame = CFrame.new(-14, 1, 0)
	hull.Parent = wreck
	wreck.PrimaryPart = hull
	local turret = roblox.Instance.new("Part")
	turret.Size = Vector3.new(3, 1, 4)
	turret.CanCollide = true
	turret.CFrame = CFrame.new(10, 0.5, 0)
	turret.Parent = wreck

	local source = fs.readFile(ROOT .. "/src/server/Tanks.luau")
	local first = assert(source:find("local spawnQuery = ", 1, true))
	local last = assert(source:find("-- Keep the authored opening", first, true))
	local environment = table.clone(GLOBALS)
	environment.OverlapParams = {
		new = function()
			return {}
		end,
	}
	environment.Tanks = { folder = folder }
	environment.Arena = {
		half = function()
			return 100
		end,
	}
	local spawnBlocked = luau.load(
		source:sub(first, last - 1) .. "\nreturn spawnBlocked",
		{ environment = environment }
	)()
	local contact = CFrame.new(10, 0, 0)
	assert(spawnBlocked(contact, hull.Size, 0), "detached turret overlaps the new hull")
	turret.CanCollide = false
	assert(not spawnBlocked(contact, hull.Size, 0), "sinking turret no longer blocks a spawn")
end)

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
		-- The Neighborhood is traced from a real street plan.
		if map.id == "Neighborhood" then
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
local MESHES = if fs.isDir(`{ROOT}/src/meshes`)
	then `{ROOT}/src/meshes`
	else `{ROOT}/src/shared/Meshes`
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
			if
				name
				and not string.match(name, "^Footings_")
				and not string.match(name, "^HouseSkins_")
				and not string.match(name, "^HouseHybrid_")
				and not string.match(name, "^Ruins_")
				and not string.match(name, "^Frame_")
			then
				table.insert(names, name)
			end
		end
	end
	if #names == 0 then
		print("      (no Meshes/ or build/meshes/: run `bun roblox/tools/export-levels.ts`)")
	end
	return names
end

test(
	"packed mesh pages reuse the current decode during a burst and release it afterward",
	function()
		local serde = require("@lune/serde")
		local function attribute(self, key)
			return self[key]
		end
		local pages = { Hash = "current", GetAttribute = attribute, FindFirstChild = attribute }
		local storage = {
			FindFirstChild = attribute,
			MeshBytes = { FindFirstChild = attribute, Sample = pages },
		}
		local calls = 0
		local release
		local encoding = {
			DecompressBuffer = function(_, frame, algorithm)
				calls += 1
				return buffer.fromstring(serde.decompress(algorithm, buffer.tostring(frame)))
			end,
		}
		local env = table.clone(GLOBALS)
		env.game = {
			GetService = function(_, name)
				return if name == "EncodingService" then encoding else storage
			end,
		}
		env.Enum = { Material = roblox.Enum.Material, CompressionAlgorithm = { Zstd = "zstd" } }
		env.task = {
			defer = function(callback)
				assert(not release, "scheduled duplicate page cleanup")
				release = callback
			end,
		}
		env.script = { Parent = folder(ROOT .. "/src/shared") }
		env.require = function(target)
			return load(target.__module)
		end
		local mesh =
			luau.load(fs.readFile(ROOT .. "/src/shared/MeshData.luau"), { environment = env })()
		local group = {
			script = { Name = "Sample" },
			hash = "current",
			pageBytes = 4,
			chunks = { { 2, 4 }, { 4, 2 } },
		}
		pages.P001 = { GetAttribute = attribute, Bytes = "ab\0d" }
		pages.P002 = { GetAttribute = attribute, Bytes = "ef" }
		local raw = buffer.tostring(mesh.chunkBytes(group, 1))
		check(raw == "\0def" and calls == 0, "raw data uses no decoder")
		for _, page in { pages.P001, pages.P002 } do
			page.Zstd = serde.compress("zstd", page.Bytes)
			page.Size = #page.Bytes
			page.Bytes = nil
		end
		local packed = table.clone(group)
		check(buffer.tostring(mesh.chunkBytes(packed, 1)) == raw and calls == 2, "decoded bytes")
		check(buffer.tostring(mesh.chunkBytes(packed, 2)) == "ef" and calls == 2, "reuse page")
		check(release ~= nil, "scheduled packed page cleanup")
		local cleanup = release
		release = nil
		cleanup()
		pages.P002.Size += 1
		local ok, err = pcall(mesh.chunkBytes, packed, 2)
		check(not ok and string.find(err, "Corrupt packed mesh page"), "recheck the last page size")
	end
)

local function uploadedMeshData(upload, loadAsset, cached)
	local storage = roblox.Instance.new("ServerStorage")
	if cached then
		local folder = roblox.Instance.new("Folder")
		folder.Name = "OpeningModels"
		folder.Parent = storage
		cached.Parent = folder
	end
	local env = table.clone(GLOBALS)
	env.game = {
		GetService = function(_, service)
			return if service == "ServerStorage" then storage else { LoadAsset = loadAsset }
		end,
	}
	env.script = {
		Parent = {
			Config = { M = 3 },
			NativeMaterials = shared("NativeMaterials"),
			ImageAssets = {},
			ModelAssets = { Bodies_Village = upload },
		},
	}
	env.require = function(module)
		return module
	end
	return luau.load(fs.readFile(`{ROOT}/src/shared/MeshData.luau`), { environment = env })()
end

test("opening models skip insertion only for a complete current group", function()
	local hash = string.rep("a", 64)
	local function model(source)
		local folder = roblox.Instance.new("Folder")
		folder.Name = "Bodies_Village"
		folder:SetAttribute("AssetId", 42)
		folder:SetAttribute("Hash", "current")
		folder:SetAttribute("Version", "2")
		folder:SetAttribute("SourceHash", hash)
		for id = 2, 3 do
			local part = roblox.Instance.new("MeshPart")
			part.Name = "c" .. id
			part.MeshId = "rbxassetid://" .. id
			part:SetAttribute("From", source)
			part.Parent = folder
		end
		return folder
	end
	local function checkCache(cached, expected, legacy)
		local group = {
			script = { Name = "Bodies_Village" },
			hash = "current",
			chunks = {
				{ data = true },
				{ box = { 1, 2, 3, 1, 2, 1 }, material = "WoodPlanks" },
				{ box = { 2, 2, 3, 1, 2, 1 }, material = "WoodPlanks", template = 2 },
			},
		}
		local calls = 0
		local upload = { id = 42, hash = "current" }
		if not legacy then
			upload.version, upload.sourceHash = "2", hash
		end
		local mesh = uploadedMeshData(upload, function(_, id)
			assert(id == 42)
			calls += 1
			return model("insert")
		end, cached)
		local first, center = mesh.part(group, 2)
		assert(first:GetAttribute("From") == expected)
		assert(center == roblox.Vector3.new(3, 6, 9) and first.Size == roblox.Vector3.new(3, 6, 3))
		mesh.prepare(group)
		mesh.prepare(group)
		local second, other = mesh.part(group, 3)
		assert(other == roblox.Vector3.new(6, 6, 9) and first ~= second)
		assert(second:GetAttribute("From") == expected and second.Material == first.Material)
		assert(calls == (if expected == "insert" then 1 else 0))
	end
	checkCache(model("place"), "place")
	checkCache(model("place"), "place", true)
	checkCache(nil, "insert")
	for key, value in
		{ AssetId = 13, Hash = "old", Version = "1", SourceHash = string.rep("b", 64) }
	do
		local stale = model("place")
		stale:SetAttribute(key, value)
		checkCache(stale, "insert")
	end
	for _, key in { "Version", "SourceHash" } do
		local absent = model("place")
		absent:SetAttribute(key, nil)
		checkCache(absent, "insert", true)
	end
	local partial = model("place")
	partial.c3:Destroy()
	checkCache(partial, "insert")
	local duplicate = model("place")
	duplicate.c3.Name = "c2"
	checkCache(duplicate, "insert")
	local extra = model("place")
	extra.c3:Clone().Parent = extra
	checkCache(extra, "insert")
	local unexpected = model("place")
	roblox.Instance.new("Folder").Parent = unexpected.c2
	checkCache(unexpected, "insert")
	local broken = model("place")
	broken.c2.MeshId = ""
	checkCache(broken, "insert")
end)

test(
	"translated house chunks share an uploaded mesh but fall separately at their own centers",
	function()
		local function loadAsset()
			local model = roblox.Instance.new("Model")
			for i = 1, 2 do
				local part = roblox.Instance.new("MeshPart")
				part.Name = "c" .. i
				part:SetAttribute("Source", i)
				part.Parent = model
			end
			return model
		end
		local mesh = uploadedMeshData({ id = 42, hash = "current" }, loadAsset)
		local group = {
			script = { Name = "Bodies_Village" },
			hash = "current",
			chunks = {
				{ box = { 1, 2, 3, 1, 2, 1 }, material = "WoodPlanks" },
				{ box = { -4, 5, 6, 1, 2, 1 }, material = "WoodPlanks", template = 1 },
			},
		}
		mesh.prepare(group)
		local first, a = mesh.part(group, 1)
		local second, b = mesh.part(group, 2)
		assert(first ~= second and first:GetAttribute("Source") == second:GetAttribute("Source"))
		assert(a == roblox.Vector3.new(3, 6, 9) and b == roblox.Vector3.new(-12, 15, 18))
		assert(first.Size == second.Size and first.Material == second.Material)
		first:Destroy()
		assert(second.Size == roblox.Vector3.new(3, 6, 3))
		local early, center = mesh.part(table.clone(group), 2)
		assert(early and center == b, "an early first hit lost the original mesh")
	end
)

-- Footings ship only as a skinned upload. Their fallback is the original
-- Bodies group, so check each named source instead of expecting byte pages.
test("packed Village sections replace complete shatter bodies and fixed bases only", function()
	if #meshGroups() == 0 then
		return
	end
	local rigs = load(`{MESHES}/Footings_Village.luau`)
	local ruins = load(`{MESHES}/Ruins_Village.luau`)
	local source = load(`{MESHES}/Bodies_Village.luau`)
	check(source.hash == rigs.sourceHash, "footings match the current house geometry")
	local count = 0
	for cover, batches in rigs.models do
		local house = ruins[cover]
		check(house and not house.tower, `footings for house {cover}`)
		local seen, packed = {}, {}
		for _, batch in batches do
			count += 1
			local mesh = rigs.chunks[batch.chunk]
			for i, body in batch.bodies do
				local id = batch.sources[i]
				local info = house.bodies[body]
				local chunks = if body == 0 then house.ruin else info.chunks
				check(
					body == 0 or info.glass or info.brick or info.stub,
					`moving body {cover}:{body}`
				)
				check(
					table.find(chunks, id) and not seen[id],
					`wrong or duplicate source {cover}:{id}`
				)
				check(source.chunks[id].material == mesh.material, `material on {id}`)
				seen[id], packed[body] = true, true
			end
		end
		for body in packed do
			if body == 0 then
				continue
			end
			for _, id in house.bodies[body].chunks do
				check(seen[id], `unpacked source {cover}:{body}:{id}`)
			end
		end
	end
	check(count > 0 and count == #rigs.chunks, "all footings have a house")
end)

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
			-- Every image is in the place or uploaded from the same pixels.
			local uploads = load(`{ROOT}/src/shared/ImageAssets.luau`)
			for id, image in group.models do
				if image.chunk == nil then
					local upload = uploads[image.name]
					check(
						upload ~= nil and upload.hash == image.hash,
						`image {id} ({image.name}) has neither bytes nor an upload of its pixels`
					)
					continue
				end
				local pixels = chunkBytes(group, bytes, image.chunk)
				check(
					buffer.len(pixels) == image.width * image.height * image.channels,
					`image {id}: {buffer.len(pixels)} bytes for {image.width}×{image.height}×{image.channels}`
				)
			end
			continue
		end
		for id, entry in group.chunks do
			if entry.data then
				continue
			end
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
		local function checkModel(model)
			for _, piece in model do
				for _, chunk in piece.chunks do
					check(
						group.chunks[chunk] ~= nil,
						`{name}: piece {piece.name} names chunk {chunk}`
					)
				end
			end
		end
		for _, model in group.models do
			if name == "Tanks" or name == "Hunters" then
				for _, paint in model do
					checkModel(paint)
				end
			else
				checkModel(model)
			end
		end
	end
	check(checked > 0, "some chunks")
end)

test("each round has one drawable mesh per team at its authored pivot", function()
	local groups = meshGroups()
	if #groups == 0 then
		return
	end
	check(table.find(groups, "Projectiles") ~= nil, "regenerate missing Projectiles group")
	local group = meshGroup("Projectiles")
	local config = shared("Config")
	for kind, stats in config.Weapons do
		check(stats.modelScale > 0, kind)
		for team in config.Teams do
			local name = `{kind}{team}`
			local model = group.models[name]
			check(model ~= nil and #model == 1 and #model[1].chunks == 1, name)
			local chunk = group.chunks[model[1].chunks[1]]
			check(not chunk.data and chunk.box ~= nil, name)
			for axis = 1, 3 do
				check(math.abs(chunk.box[axis]) < chunk.box[axis + 3] / 2, name)
			end
		end
	end
end)

test("every scenery variant's placements decode, one colour per chunk", function()
	local MeshData = shared("MeshData")
	local clones = 0
	for _, name in meshGroups() do
		local group, bytes = meshGroup(name)
		for v, variant in group.instances or {} do
			local entry = group.chunks[variant.placements]
			check(entry ~= nil and entry.data == true, `{name} variant {v}'s placements are data`)
			for _, chunk in variant.chunks do
				local mesh = group.chunks[chunk]
				check(mesh ~= nil and not mesh.data, `{name} variant {v} draws mesh chunk {chunk}`)
			end
			local data = chunkBytes(group, bytes, variant.placements)
			local placements = MeshData.decodePlacements(data)
			check(
				placements.count == variant.count,
				`{name} variant {v}: {placements.count} placements`
			)
			check(
				buffer.len(data) == 8 + variant.count * (40 + 3 * #variant.chunks),
				`{name} variant {v}: {buffer.len(data)} bytes of placements`
			)
			check(
				placements.colorCount == #variant.chunks,
				`{name} variant {v}: a colour per chunk`
			)
			for i = 1, placements.count do
				local frame, scale = MeshData.placementFrame(placements, i)
				local x, z = MeshData.placementXZ(placements, i)
				local pos = frame.Position
				near(x * Config.M, pos.X, 0.0001, "scenery thinning X")
				near(z * Config.M, pos.Z, 0.0001, "scenery thinning Z")
				for k = 1, #variant.chunks do
					check(MeshData.placementColor(placements, i, k), "missing scenery colour")
				end
				check(
					scale.X > 0 and scale.Y > 0 and scale.Z > 0 and scale.Magnitude < 10,
					`{name} variant {v}: scale {scale}`
				)
				check(
					math.abs(frame.UpVector.Magnitude - 1) < 1e-4,
					`{name} variant {v}: a turn, not a skew`
				)
			end
			clones += placements.count
		end
	end
	if #meshGroups() > 0 then
		check(clones > 0, "some scenery clones")
	end
end)

-- Identical covers share their meshes, so a chunk is unique only within one cover.
test("every timber wall has its members and pieces to break into", function()
	local walls = 0
	-- The meshes are checked too where an export has written them.
	local exported = #meshGroups() > 0
	local timber = if exported then meshGroup("Timber") else nil
	for id, map in Layout.maps do
		local models = if exported then meshGroup(`Cover_{id}`).models else nil
		for index, def in map.cover do
			if def.kind ~= "Timber" then
				continue
			end
			walls += 1
			local members = def.members
			check(members ~= nil and #members > 0, `{id} timber wall {index} has members`)
			local names: { [string]: boolean } = {}
			for _, piece in if models then models[index] else {} do
				names[piece.name] = true
			end
			for number, member in members or {} do
				local what = `{id} timber wall {index} member {number}`
				check(member.w > 0 and member.h > 0 and member.d > 0, `{what} has a box`)
				-- A beam has its own piece; a post is drawn whole with its stump, and
				-- both tear apart into a model of the shared Timber group.
				if member.kind == "Beam" then
					check(member.torn == nil, `{what}: a beam never tears`)
					check(models == nil or names[`m{number - 1}`], `{what} is drawn`)
				else
					check(member.torn ~= nil, `{what} names its torn model`)
					check(
						timber == nil or timber.models[member.torn] ~= nil,
						`{what}'s torn model {member.torn} is in Timber`
					)
					if member.kind == "Post" then
						check(models == nil or names[`w{number - 1}`], `{what} is drawn whole`)
					end
				end
			end
		end
	end
	check(walls > 0, "some map has timber walls")
end)

test("every house's bodies and ruin name their own mesh chunks once", function()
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
		local group, bytes = meshGroup(`Bodies_{mapId}`)
		local used: { [number]: string } = {}
		local function claim(chunk: number, what: string)
			check(group.chunks[chunk] ~= nil, `{what}: chunk {chunk} is in Bodies_{mapId}`)
			check(used[chunk] == nil, `{what}: chunk {chunk} also belongs to {used[chunk]}`)
			used[chunk] = what
			check(
				buffer.readu32(chunkBytes(group, bytes, chunk), 16) > 0,
				`{what}: chunk {chunk} has triangles`
			)
		end
		for coverId, house in ruins do
			-- A tree's entry is how it falls, not a split of its mesh.
			if house.tree then
				continue
			end
			houses += 1
			if not house.tower then
				local frame = load(`{MESHES}/Frame_{mapId}_{coverId}.luau`)
				local solver = shared("HouseFrame")
				local fallen = solver.falls(frame, house.bodies, {})
				check(not next(fallen), `{mapId} {coverId}: intact house stands`)
				local roof = {}
				for i, body in house.bodies do
					if body.sheet then
						roof[i] = true
					end
				end
				local loose = solver.falls(frame, house.bodies, roof)
				for i, body in house.bodies do
					if body.brick then
						check(loose[i] == true, `{mapId} {coverId}: unbraced masonry releases`)
					end
				end
			end
			table.clear(used)
			for b, body in house.bodies do
				check(#body.chunks > 0, `{mapId} cover {coverId} body {b} has chunks`)
				for _, chunk in body.chunks do
					claim(chunk, `{mapId} cover {coverId} body {b}`)
				end
			end
			for _, chunk in house.ruin do
				claim(chunk, `{mapId} cover {coverId} ruin`)
			end
		end
	end
	check(houses > 0, "some houses")
end)

-- Buildings ------------------------------------------------------------------------

-- Rounds of `damage` until a pool of `hp` runs out, each taking `each`.
local function blowsToLevel(hp: number, each: number): number
	local blows = 0
	while hp > 1e-9 and blows < 1000 do
		hp -= each
		blows += 1
	end
	return blows
end

test("each round and blast levels a building in as many as the original takes", function()
	local Buildings = shared("Buildings")
	local cottage = { kind = "House", hp = 600, x = 0, z = 0, w = 5, d = 6, turn = 0 }
	local house =
		{ kind = "House", hp = 600, x = 0, z = 0, w = 7.75, d = 9.25, turn = 0, plan = {} }
	local tower = { kind = "Tower", hp = 180, x = 0, z = 0, w = 6, d = 5, turn = 0 }
	for def, counts in
		{
			[cottage] = Buildings.LEVELLING.Cottage,
			[house] = Buildings.LEVELLING.House,
			[tower] = Buildings.LEVELLING.Tower,
		}
	do
		check(Buildings.levelling(def) == counts, `{def.kind} picks its counts`)
		for _, weapon in { "Standard", "Spread", "Ricochet", "Piercing" } do
			local base = Config.Weapons[weapon].damage
			local each = Buildings.hitDamage(def, weapon, base)
			check(
				blowsToLevel(def.hp, each) == counts[weapon],
				`{def.kind} {weapon}: {blowsToLevel(def.hp, each)} of {counts[weapon]}`
			)
			-- A veteran's stronger round takes more.
			near(Buildings.hitDamage(def, weapon, base * 1.2), each * 1.2, 1e-9, `{weapon} scales`)
		end
		-- A rocket bursting on the wall; a mine, a drum and a dying tank a metre off it.
		local face = def.w / 2
		for weapon, damage in
			{
				Rocket = Config.Weapons.Rocket.damage,
				Mine = Config.Mine.damage,
				Drum = Config.Combat.drumDamage,
				Death = 1,
			}
		do
			local at = if weapon == "Rocket" then face else face + 1
			local each = Buildings.blastDamage(def, weapon, damage, at, 0) :: number
			check(
				blowsToLevel(def.hp, each) == counts[weapon],
				`{def.kind} {weapon}: {blowsToLevel(def.hp, each)} of {counts[weapon]}`
			)
		end
	end
	-- Rounds glance off what is not built of parts, and other cover keeps its own damage.
	local drum = { kind = "Drum", hp = 30, x = 0, z = 0, w = 1, d = 1, turn = 0 }
	check(Buildings.hitDamage(drum, "Standard", 40) == 40, "a drum takes a round's damage")
	check(
		Buildings.blastDamage(drum, "Mine", 100, 1, 0) == nil,
		"a drum's blast falloff is its own"
	)
	for kind, built in
		{
			House = true,
			Tower = true,
			Timber = true,
			Cargo = true,
			Tree = true,
			Drum = false,
			Concrete = false,
			Container = false,
		}
	do
		check(Buildings.isStructure({ kind = kind }) == built, `{kind} built of parts: {built}`)
	end
	check(Buildings.isStructure({ kind = "Concrete", home = 1 }), "an entry is built of parts")
end)

test("a blast reaches a building by its gap to the turned walls", function()
	local Buildings = shared("Buildings")
	local def = { kind = "House", hp = 600, x = 10, z = -4, w = 6, d = 2, turn = math.pi / 2 }
	-- Turned a quarter, its 6 m width runs along the world's Z.
	near(Buildings.gap(def, 10, -4), 0, 1e-9, "inside")
	near(Buildings.gap(def, 10, -4 + 3.5), 0.5, 1e-9, "past the turned width")
	near(Buildings.gap(def, 10 + 1.5, -4), 0.5, 1e-9, "past the turned depth")
	near(Buildings.gap(def, 10 + 4, -4 + 7), 5, 1e-9, "off a corner")
	-- A mine reaches half its blast radius over the walls, falling off evenly; nothing past.
	local mine = Config.Mine.damage
	local touching = Buildings.blastDamage(def, "Mine", mine, 11, -4) :: number
	local far = Buildings.blastDamage(def, "Mine", mine, 11 + 2.84, -4) :: number
	check(touching > 0 and far > 0 and far < touching * 0.01, `falls off: {touching} to {far}`)
	check(Buildings.blastDamage(def, "Mine", mine, 11 + 2.86, -4) == 0, "nothing past its reach")
	-- A drum's blast wave: whole out to a metre, then the inverse square.
	local drum = Config.Combat.drumDamage
	local core = Buildings.blastDamage(def, "Drum", drum, 11 + 1, -4) :: number
	near(Buildings.blastDamage(def, "Drum", drum, 11 + 0.5, -4) :: number, core, 1e-9, "core")
	near(Buildings.blastDamage(def, "Drum", drum, 11 + 2, -4) :: number, core / 4, 1e-9, "square")
	check(Buildings.blastDamage(def, "Drum", drum, 11 + 6.01, -4) == 0, "past the drum's reach")
	-- A dying tank reaches 3 m.
	check((Buildings.blastDamage(def, "Death", 1, 11 + 2.9, -4) :: number) > 0, "a death 2.9 m off")
	check(Buildings.blastDamage(def, "Death", 1, 11 + 3.1, -4) == 0, "a death 3.1 m off")
end)

test("every map's houses and watchtowers fall to rounds as the original's do", function()
	local Buildings = shared("Buildings")
	local seen = 0
	for id, map in Layout.maps do
		for _, def in map.cover do
			if def.kind == "House" or def.kind == "Tower" then
				seen += 1
				local counts = Buildings.levelling(def)
				check(counts ~= nil, `{id} {def.kind} has levelling counts`)
				check(def.hp > 0 and def.hp < math.huge, `{id} {def.kind} is destructible`)
				if def.kind == "House" then
					local expected = if id == "Neighborhood"
						then Buildings.LEVELLING.House
						else Buildings.LEVELLING.Cottage
					check(counts == expected, `{id} house at ({def.x}, {def.z}) counts as its kind`)
				end
			end
		end
	end
	check(seen > 0, "some buildings")
	check(Layout.maps.Village.rules.debrisBudget == 80, "the standard debris budget")
end)

test("every house has wall bodies for its blows to break out", function()
	if #meshGroups() == 0 then
		return
	end
	for _, file in fs.readDir(MESHES) do
		local mapId = string.match(file, "^Ruins_(.+)%.luau$")
		if not mapId then
			continue
		end
		for coverId, house in load(`{MESHES}/{file}`) do
			-- Trees fall whole and a watchtower's blows break its legs, not walls.
			if house.tree or house.tower then
				continue
			end
			local walls = 0
			for _, body in house.bodies do
				if body.upright and not body.glass then
					walls += 1
				end
			end
			-- At least a few, so a house shows its blows before it falls.
			check(walls >= 4, `{mapId} house {coverId}: {walls} wall bodies`)
		end
	end
end)

test("an entry stands before its house and breaks a wall at a time", function()
	local cover = Layout.maps.Neighborhood.cover
	local HouseFrame = shared("HouseFrame")
	local entries = 0
	for id, def in cover do
		if not def.home then
			continue
		end
		entries += 1
		local house = cover[def.home]
		check(house and house.kind == "House", `entry {id} has a house`)
		local dx, dz = house.x - def.x, house.z - def.z
		check(math.sqrt(dx * dx + dz * dz) < 8, `entry {id} stands before its house`)
		check(cover[id].plan.style == house.plan.style, `entry {id} is of its house's design`)
		if #meshGroups() == 0 then
			continue
		end
		local bodies = load(`{MESHES}/Ruins_Neighborhood.luau`)[id].bodies
		local frame = load(`{MESHES}/Frame_Neighborhood_{id}.luau`)
		check(next(HouseFrame.falls(frame, bodies, {})) == nil, `entry {id} stands whole`)
		local gone, sheets = {}, 0
		for body, info in bodies do
			if info.sheet then
				sheets += 1
			elseif not info.stub then
				-- One piece of wall out never brings the whole entry down.
				local falls = HouseFrame.falls(frame, bodies, { [body] = true })
				local standing = 0
				for other in bodies do
					if other ~= body and not falls[other] then
						standing += 1
					end
				end
				check(standing >= 3, `entry {id} without {body}: {standing} bodies stand`)
				gone[body] = true
			end
		end
		check(sheets >= 1, `entry {id} has a roof`)
		local falls = HouseFrame.falls(frame, bodies, gone)
		for body, info in bodies do
			check(not info.sheet or falls[body], `entry {id}: roof {body} needs its walls`)
		end
	end
	check(entries == 37, `{entries} entries`)
end)

-- Battle Setup ---------------------------------------------------------------------

test("battle setup has a card for every map and every bot difficulty", function()
	local Catalog = shared("Catalog")
	for _, id in Layout.order do
		local card = Catalog.MAP_CARDS[id]
		check(card and card.description ~= "", `map card for {id}`)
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

require("./round_recap")(test, shared)
require("./damage_ring")(test, shared)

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

test("the Hunter keeps both team paints, its wheeled hull and the roof pivot", function()
	if not fs.isFile(`{MESH_BYTES}/Tanks.rbxm`) then
		return
	end
	local MeshData = shared("MeshData")
	local group = meshGroup("Hunters")
	local paints = group.models.Humvee
	check(#paints == 2, "both Hunter teams")
	local blue, red = paints[1], paints[2]
	local function hull(model)
		return model[MeshData.find(model, "hull")]
	end
	check(hull(blue).chunks[1] ~= hull(red).chunks[1], "distinct team paint")
	for _, model in paints do
		local width = 0
		for _, chunk in hull(model).chunks do
			width = math.max(width, group.chunks[chunk].box[4])
		end
		near(width * Config.M, Config.Vehicles.Humvee.width, 1e-3, "hub to hub")
		local turret = MeshData.find(model, "turret")
		local barrel = MeshData.find(model, "barrel")
		local muzzle = MeshData.find(model, "muzzle")
		check(model[barrel].parent == turret and model[muzzle].parent == barrel, "roof hierarchy")
		local tip = MeshData.restFrames(model)[muzzle].Position / Config.M
		near(tip.Y, 2.13 * Config.VehicleScale.Humvee, 1e-5, "roof height")
		near(tip.Z, 1.7 * Config.VehicleScale.Humvee, 1e-5, "visual reach")
	end
end)

-- Burning wrecks -------------------------------------------------------------------

-- crates/core/tests/integration/cargo_crates.rs, with the same 3 m crate
-- and hits both at mid-panel and up against a batten.
test("cargo opens face by face while the lid and corner battens stand", function()
	local Cargo = shared("CargoRules")
	local size = { w = 3, d = 3, h = 2.6 }
	for _, y in { 0.96, 1.09, 1.4 } do
		for _, x in { -1.1, 0.4, 1.1 } do
			local crate = Cargo.new()
			check(Cargo.strike(crate, size, Vector3.new(x, y, -1.5), 40, false), "near wall opened")
			Cargo.blast(crate, size, Vector3.new(x, y, -0.5), { pressure = 40, reach = 1.4 })
			check(crate.boards[2] <= 0 and crate.frames[2] > 0, "empty frame must remain")
			check(
				crate.lid > 0 and crate.base > 0 and crate.boards[1] > 0,
				"far wall and lid must remain"
			)
		end
	end
	local crate = Cargo.new()
	Cargo.strike(crate, size, Vector3.new(0, 1.05, -1.5), 40, false)
	Cargo.strike(crate, size, Vector3.new(0, 1.05, 1.5), 40, false)
	check(crate.boards[1] <= 0 and crate.boards[2] <= 0 and crate.lid > 0, "opposite openings")
	local edge = Vector3.new(-1.42, 1, -1.5)
	check(not Cargo.strike(crate, size, edge, 40, false), "frame takes the first hit")
	Cargo.blast(crate, size, edge, { pressure = 40, reach = 1.4 })
	check(crate.frames[2] <= 0 and crate.frames[1] > 0, "burst breaks the struck batten")
end)

test("unsupported cargo falls, a fresh crate keeps all faces and a distant blast misses", function()
	local Cargo = shared("CargoRules")
	local size = { w = 3.1, d = 3, h = 2.6 }
	local crate = Cargo.new()
	for side = 1, 3 do
		Cargo.strike(crate, size, Vector3.zero, 40, true, side, true)
		if side < 3 then
			check(crate.lid > 0, "two frames still support the lid")
		end
	end
	check(crate.base <= 0 and crate.frames[4] <= 0 and crate.lid <= 0, "last wall and lid fall")
	local restored = Cargo.new()
	Cargo.blast(restored, size, Vector3.new(10, 1, 0), { pressure = 160, reach = 6, core = 1 })
	check(restored.frames[4] == 80 and restored.boards[4] == 30, "an intact rebuild")
	Cargo.blast(restored, size, Vector3.new(0, 1, 0), { pressure = 160, reach = 6, core = 1 })
	check(restored.base <= 0 and restored.lid <= 0, "a blast inside the hold breaks the skids")
end)

test("wreck hulls mix ordinary hops, twisting jumps and rolls on either side", function()
	local fire = shared("WreckFire")
	local rolls, twists, ordinary = 0, 0, 0
	local left, right = false, false
	for id = 1, 600 do
		if fire.burnout(7, id, 1) then
			continue
		end
		local height, spin = fire.hullTumble(7, id, 1)
		if not height then
			ordinary += 1
		elseif math.abs(spin.Z) > 5 then
			rolls += 1
			left = left or spin.Z < 0
			right = right or spin.Z > 0
			check(height >= 2 and height <= 3, "a roll should clear the ground")
		else
			check(math.abs(spin.Y) > 4 and height > 1.2, "a twist should jump and yaw")
			twists += 1
		end
	end
	check(
		left and right and rolls > 30 and twists > 30 and ordinary > rolls + twists,
		"occasional stunts in both directions"
	)
end)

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

-- Blasts ---------------------------------------------------------------------------
require("./blasts")(test, shared, ROOT)

-- Every puff of `b`, by group, with its start and end (blast seconds).
local function blastPuffs(BlastLook, b)
	local groups = {
		fireball = BlastLook.FIRE_PUFFS,
		column = BlastLook.SMOKE_PUFFS,
		skirt = BlastLook.SKIRT_PUFFS,
	}
	if b.kind == "Tank" then
		groups.jet = BlastLook.JET_PUFFS
	end
	local puffs = {}
	for group, count in groups do
		for j = 1, count do
			local born, life = BlastLook.span(b, group, j)
			table.insert(puffs, { group = group, index = j, born = born, ends = born + life })
		end
	end
	return puffs
end

test("a blast's puffs fit the original's budget and are gone by its lifetime", function()
	local BlastLook = shared("BlastLook")
	local dust = BlastLook.linear(BlastLook.LANE_DUST)
	local functions = {
		fireball = BlastLook.lobe,
		column = BlastLook.column,
		skirt = BlastLook.skirt,
		jet = BlastLook.jet,
	}
	for _, case in { { "Blast", 1, 1 }, { "Tank", 1.2, 2 }, { "Barrel", 0.8, 3 } } do
		for shape = 1, #BlastLook.SHAPES do
			local b = BlastLook.new(case[1], case[2], 1.7 + shape, shape, case[3], 1, dust)
			local puffs = blastPuffs(BlastLook, b)
			check(#puffs <= BlastLook.PUFFS_PER_BLAST, `{case[1]}: {#puffs} puffs`)
			for _, puff in puffs do
				check(
					puff.ends <= b.look.lifetime + 1e-9,
					`{case[1]} {puff.group} {puff.index} outlives the blast`
				)
				local f = functions[puff.group]
				check(f(b, puff.index, puff.born) == nil, "not yet born")
				local mid = f(b, puff.index, (puff.born + puff.ends) / 2)
				check(mid ~= nil and mid.size > 0, `{puff.group} {puff.index} shows`)
				check(f(b, puff.index, puff.ends + 1e-9) == nil, "spent")
			end
		end
	end
	near(#blastPuffs(BlastLook, BlastLook.new("Blast", 1, 0.3, 1, 1, 1, dust)), 24, 0, "a blast")
	near(#blastPuffs(BlastLook, BlastLook.new("Tank", 1, 0.3, 1, 1, 1, dust)), 27, 0, "a death")
end)

test("a blast's fire is white-hot at first and cools into soot that climbs away", function()
	local BlastLook = shared("BlastLook")
	local b = BlastLook.new("Blast", 1, 2.2, 1, 1, 1, BlastLook.linear(BlastLook.MEADOW_DUST))
	local first = BlastLook.lobe(b, 1, 0.02) :: any
	check(first.heat > 1.4, `heat {first.heat} at the flash`)
	near(BlastLook.fireCover(first.heat), 1, 1e-9, "the fire covers its soot")
	local later = BlastLook.lobe(b, 1, 0.9) :: any
	check(later.heat < 0.1, `heat {later.heat} once the fire life is past`)
	near(BlastLook.fireCover(later.heat), 0, 1e-9, "soot only")
	check(later.y > first.y, "the soot climbs")
	-- The white flash core outshines the orange fire, both in display range.
	local flash = BlastLook.toneMap(BlastLook.FLASH_COLOR)
	local fire = BlastLook.toneMap(BlastLook.fireRamp(0.5))
	check(flash[3] > fire[3] and fire[1] > fire[3] * 3, "white flash, orange fire")
	for _, c in flash do
		check(c >= 0 and c <= 1, "display range")
	end
end)

test("rings spread and vanish on time and a scorch lasts 45 s in a pool of 40", function()
	local BlastLook = shared("BlastLook")
	local b = BlastLook.new("Blast", 1, 0.5, 2, 1, 1, BlastLook.linear(BlastLook.SAND_DUST))
	local early = BlastLook.ring(b, 0.05)
	local late = BlastLook.ring(b, 0.7)
	check(early and late and late > early, "the ring spreads")
	check(BlastLook.ring(b, BlastLook.RING_SECONDS) == nil, "the ring is gone at 0.75 s")
	local shock, strength = BlastLook.shock(b, 0)
	near(shock :: number, BlastLook.SHOCK_START, 1e-9, "the shock starts at 0.6 m")
	near(strength, 1, 1e-9, "at full strength")
	check(BlastLook.shock(b, BlastLook.SHOCK_SECONDS) == nil, "the shock is gone at 0.42 s")
	near(BlastLook.SCORCH_LIFETIME, 45, 0, "SCORCH_LIFETIME")
	near(BlastLook.MAX_SCORCHES, 40, 0, "MAX_SCORCHES")
	near(BlastLook.scorch(1), 1, 1e-9, "a fresh scorch")
	near(BlastLook.scorch(45 * 0.55), 1, 1e-9, "full until its fade")
	check(BlastLook.scorch(40) < 0.2, "nearly faded at 40 s")
	near(BlastLook.scorch(45), 0, 0, "gone at 45 s")
	local _, hot = BlastLook.scorch(0.1)
	local _, cold = BlastLook.scorch(20)
	check(hot > 0.9 and cold < 1e-3, "the embers cool")
	near(BlastLook.blastScale(5.3), 5.3 / 5.2, 1e-9, "a rocket's scale")
	near(BlastLook.blastScale(1), 0.55, 1e-9, "the smallest pop")
	near(BlastLook.blastScale(9), 1.1, 1e-9, "the largest")
end)

test("blasts throw each map's own dust", function()
	local BlastLook = shared("BlastLook")
	near(BlastLook.groundDust("Village", 0, 20), BlastLook.LANE_DUST, 0, "the middle road")
	near(BlastLook.groundDust("Village", 20, 20), BlastLook.MEADOW_DUST, 0, "a village meadow")
	near(BlastLook.groundDust("Harbor", 20, 20), BlastLook.CONCRETE_DUST, 0, "the harbor")
	near(BlastLook.groundDust("Quarry", 20, 20), BlastLook.SAND_DUST, 0, "the quarry")
	local senda = shared("NeighborhoodData")
	local street = senda.streets[1].points[3]
	near(
		BlastLook.groundDust("Neighborhood", street[1], street[2], senda),
		BlastLook.CONCRETE_DUST,
		0,
		"a Senda street"
	)
	near(BlastLook.groundDust("Neighborhood", 0, 0, senda), BlastLook.MEADOW_DUST, 0, "a lawn")
end)

-- Tread marks and track dust --------------------------------------------------------

-- Drives a tank along +X at `speed` m/s for `seconds` at `fps`, laying marks.
local function driveTrail(
	TrackLook,
	fps: number,
	speed: number,
	seconds: number,
	scale: number,
	vehicle: string?
)
	local pose = TrackLook.newPose(0, 0, math.pi / 2)
	local laid = {}
	for i = 1, math.floor(seconds * fps) do
		TrackLook.stamp(pose, speed * i / fps, 0, math.pi / 2, scale, false, function(x, z, angle)
			table.insert(laid, { x = x, z = z, angle = angle })
		end, TrackLook.imprint(vehicle))
	end
	return laid
end

test("tread marks are laid in pairs, evenly spaced at any frame rate", function()
	local TrackLook = shared("TrackLook")
	local scale = Config.VehicleScale.Balanced
	local slow = driveTrail(TrackLook, 30, 6, 2, scale)
	local fast = driveTrail(TrackLook, 120, 6, 2, scale)
	local expected = 2 * math.floor(12 / (TrackLook.SPACING * scale))
	near(#slow, expected, 2, "marks at 30 fps")
	near(#fast, #slow, 2, "the same marks at 120 fps")
	-- Each pair straddles the hull's line a track either side, behind its middle.
	for i = 1, #fast - 3, 2 do
		local a, b = fast[i], fast[i + 1]
		near(math.abs(a.z - b.z), 2 * TrackLook.TRACK_SIDE * scale, 1e-9, "the tracks' gap")
		near(fast[i + 2].x - a.x, TrackLook.SPACING * scale, 1e-6, "the spacing")
	end
	near(fast[1].x, (TrackLook.SPACING - TrackLook.MARK_BEHIND) * scale, 1e-6, "behind")
	near(TrackLook.markStrength(TrackLook.FULL_SECONDS), 1, 1e-9, "full for 4 s")
	near(TrackLook.markStrength(TrackLook.TRACK_LIFETIME), 0, 1e-9, "gone at 24 s")
end)

test("the Hunter leaves overlapping narrow tire marks at the web game's strength", function()
	local TrackLook = shared("TrackLook")
	local scale = Config.VehicleScale.Humvee
	local tire = TrackLook.imprint("Humvee")
	local tread = TrackLook.imprint("Scout")
	near(tire.strength, 0.18, 1e-6, "fainter wheel prints")
	near(tire.width, 0.18, 1e-6, "tire width")
	check(tire.spacing < tire.length and tread.spacing > tread.length, "only tires overlap")
	local slow = driveTrail(TrackLook, 30, 6, 2, scale, "Humvee")
	local fast = driveTrail(TrackLook, 120, 6, 2, scale, "Humvee")
	near(#slow, 2 * math.floor(12 / (0.16 * scale)), 0, "paired tire marks")
	near(#fast, #slow, 0, "same count at 120 fps")
	near(fast[3].x - fast[1].x, 0.16 * scale, 1e-6, "wheel spacing")
end)

test("a still, teleported or airborne tank lays no marks", function()
	local TrackLook = shared("TrackLook")
	local laid = 0
	local function lay()
		laid += 1
	end
	local pose = TrackLook.newPose(0, 0, 0)
	for _ = 1, 60 do
		TrackLook.stamp(pose, 0, 0, 0, 1, false, lay)
	end
	near(laid, 0, 0, "standing still")
	TrackLook.stamp(pose, 0, 20, 0, 1, false, lay)
	near(laid, 0, 0, "a teleport")
	TrackLook.stamp(pose, 0, 21, 0, 1, true, lay)
	near(laid, 0, 0, "airborne")
	TrackLook.stamp(pose, 0, 22, 0, 1, false, lay)
	check(laid > 0, "driving again")
end)

test("track dust leaves the trailing end of both tracks and follows the map", function()
	local TrackLook = shared("TrackLook")
	check(TrackLook.dustLook("Neighborhood") == nil, "Senda's lawns raise none")
	local quarry = TrackLook.dustLook("Quarry") :: any
	check(quarry.gravel and quarry.spacing == 1.0, "the quarry's dust and gravel")
	local function stir(speed: number): ({ any }, number)
		local look = TrackLook.dustLook("Village") :: any
		local pose = TrackLook.newPose(0, 0, 0)
		local puffs = {}
		local chips = 0
		local dt = 1 / 60
		for i = 1, 60 do
			TrackLook.stir(
				pose,
				0,
				speed * i * dt,
				0,
				0,
				speed,
				dt,
				1,
				"Balanced",
				false,
				look,
				function()
					return true
				end,
				function(x, z, vx, vz)
					table.insert(puffs, { x = x, z = z, vx = vx, vz = vz })
				end,
				function()
					chips += 1
				end
			)
		end
		return puffs, chips
	end
	local forward, chips = stir(8)
	check(#forward > 4, `{#forward} puffs driving forward`)
	near(chips, 0, 0, "no gravel off the quarry")
	local left, right = 0, 0
	for _, puff in forward do
		-- Behind the hull: the rear of the tracks, drifting back and out.
		check(puff.vz < 0, "drifting back")
		if puff.x > 0 then
			left += 1
		else
			right += 1
		end
	end
	check(left > 0 and right > 0, "from both tracks")
	local reverse = stir(-8)
	check(#reverse > 4 and reverse[1].vz > 0, "the front's dust in reverse")
	local crawl = stir(1)
	near(#crawl, 0, 0, "too slow to raise dust")
end)

-- Atmosphere -----------------------------------------------------------------------

test("both cameras take the overhead's thinned haze; the far haze is baked", function()
	local Look = shared("Look")
	local overhead = Look.atmosphere("Village", 0)
	local seated = Look.atmosphere("Village", 1)
	-- Pine Village's haze over 200 m: near layer 0.314, far layer 0.237, together 0.477,
	-- of which Roblox's Atmosphere takes the calibrated 0.3 of the steep ray's 0.3.
	near(overhead.density, 0.477 * 0.3 * 0.3, 0.001, "overhead density")
	near(seated.density, overhead.density, 1e-9, "seated density")
	near(overhead.haze, 0.36, 1e-9, "overhead haze (mist 0.4)")
	check(seated.color == overhead.color and seated.decay == overhead.decay, "same tints")
end)

test("the sky's faces carry the original's gradient, pale at the horizon", function()
	local Look = shared("Look")
	local function bytes(c: Color3): (number, number, number)
		return math.round(c.R * 255), math.round(c.G * 255), math.round(c.B * 255)
	end
	-- Pine Village's sky tone-mapped, before the grade: the horizon's pale blue-white
	-- and, 25 degrees up, a clear mid blue (the original's frames sample about
	-- 190,212,240 just over its first-person horizon, graded).
	local r, g, b = bytes(Look.skyColor("Village", 0))
	check(
		math.abs(r - 203) <= 2 and math.abs(g - 217) <= 2 and math.abs(b - 228) <= 2,
		`horizon {r},{g},{b}`
	)
	r, g, b = bytes(Look.skyColor("Village", math.sin(math.rad(25))))
	check(
		math.abs(r - 114) <= 2 and math.abs(g - 158) <= 2 and math.abs(b - 215) <= 2,
		`25 degrees {r},{g},{b}`
	)
	check(Look.skyColor("Village", -0.5) == Look.skyColor("Village", 0), "below the horizon")
	-- A side face rises from the horizon at its middle row to its top; the top face is
	-- the zenith at its centre.
	local size = 8
	local side = Look.skyFace("Village", "side", size)
	local function green(face: buffer, row: number, column: number): number
		return buffer.readu8(face, (row * size + column) * 4 + 1)
	end
	check(green(side, 0, 4) < green(side, 3, 4), "the side face darkens upward")
	check(green(side, size - 1, 4) == green(side, size - 2, 4), "below the horizon is flat")
	local top = Look.skyFace("Village", "up", size)
	check(green(top, 4, 4) <= green(top, 0, 0), "the top face's centre is the deepest")
end)

-- Stats for nerds ------------------------------------------------------------------

test("stats for nerds lists the original's sections, every row explained", function()
	local NerdRows = shared("NerdRows")
	local titles = {}
	for _, section in NerdRows.sections({}) do
		table.insert(titles, section.title)
		local seen = {}
		for _, row in section.rows do
			check(row.label ~= "" and row.hint ~= "", `{section.title} row {row.label}`)
			check(not seen[row.label], `{row.label} appears once in {section.title}`)
			seen[row.label] = true
			-- Nothing measured yet reads as a dash, not as zero.
			check(row.value == "—" or row.label == "Connection", `{row.label}: {row.value}`)
		end
	end
	check(
		table.concat(titles, ",") == "Performance,Network,Physics,Render,Battle,Configuration",
		table.concat(titles, ",")
	)
	check(NerdRows.FOLDED.Configuration and not NerdRows.FOLDED.Performance, "folded")
end)

test("stats for nerds averages frames and formats its numbers as the original", function()
	local NerdRows = shared("NerdRows")
	local average = NerdRows.average(nil, 1 / 30)
	near(average, 1 / 30, 1e-12, "the first frame starts the average")
	for _ = 1, 400 do
		average = NerdRows.average(average, 1 / 60)
	end
	local rows = NerdRows.sections({ fps = 1 / average, tanksAlive = 9, tanks = 12 })
	check(rows[1].rows[1].value == "60", `FPS {rows[1].rows[1].value}`)
	check(rows[1].rows[2].value == "16.7 ms", `interval {rows[1].rows[2].value}`)
	check(NerdRows.grouped(12408) == "12,408", NerdRows.grouped(12408))
	check(NerdRows.pair(9, 12) == "9 / 12" and NerdRows.pair(nil, 12) == "—", "pairs")
	check(NerdRows.millis(3.4, 2) == "3.40 ms" and NerdRows.millis(12.5) == "13 ms", "millis")
end)

-- Menu backdrops -------------------------------------------------------------------

-- A client module that reaches the shared ones through ReplicatedStorage.Shared: its
-- `game` finds them by name, as `shared` loads them.
local function client(name: string): any
	local before = GLOBALS.game
	GLOBALS.game = {
		GetService = function()
			return {
				WaitForChild = function()
					return {
						WaitForChild = function(_, module: string)
							return { __module = `{ROOT}/src/shared/{module}.luau` }
						end,
					}
				end,
			}
		end,
	}
	local module = load(`{ROOT}/src/client/{name}.luau`)
	GLOBALS.game = before
	return module
end

-- A picture's texel (column, row from 0) as 0-255 channels.
local function texel(image, column: number, row: number): (number, number, number, number)
	local at = (row * image.width + column) * 4
	return buffer.readu8(image.pixels, at),
		buffer.readu8(image.pixels, at + 1),
		buffer.readu8(image.pixels, at + 2),
		buffer.readu8(image.pixels, at + 3)
end

test("a soft shadow is solid inside, clear outside and half strength on its edge", function()
	local BackdropArt = client("BackdropArt")
	-- egui keeps a blur under the rect's smaller side.
	near(BackdropArt.shadowBlur(300, 48, 60), 47.9, 1e-9, "clamped blur")
	near(BackdropArt.shadowBlur(300, 48, 36), 36, 1e-9, "kept blur")
	local image = BackdropArt.softShadow(400, 200, 10, 40)
	local _, _, _, middle = texel(image, image.width // 2, image.height // 2)
	local _, _, _, corner = texel(image, 0, 0)
	check(middle == 255, `middle {middle}`)
	check(corner == 0, `corner {corner}`)
	-- The rect's left edge lies half a blur in from the picture's: half strength there.
	local edgeColumn = math.floor(20 / 440 * image.width)
	local _, _, _, edge = texel(image, edgeColumn, image.height // 2)
	near(edge, 128, 40, "edge strength")
	check(
		image.width <= BackdropArt.MOST_TEXELS and image.height <= BackdropArt.MOST_TEXELS,
		"size"
	)
end)

test("a dialog's vignette darkens from its middle toward its corners", function()
	local BackdropArt = client("BackdropArt")
	local stops = { { 0, 0x071224, 0.24 }, { 1, 0x030812, 0.77 } }
	local image = BackdropArt.wash(64, 0.7, 0.7, stops, true)
	local _, _, _, middle = texel(image, 32, 32)
	local _, _, _, corner = texel(image, 0, 0)
	near(middle, 0.24 * 255, 4, "middle")
	-- A corner lies just past the radii (0.7 of the screen from its middle each way).
	near(corner, 0.77 * 255, 2, "corner")
	-- A radial gradient is clear past its last stop; a vignette holds it.
	local radial =
		BackdropArt.wash(64, 0.5, 0.5, { { 0, 0x3a050c, 0.33 }, { 0.7, 0x3a050c, 0 } }, false)
	local r, g, b, a = texel(radial, 32, 32)
	check(a > 80 and r == 0x3a and g == 0x05 and b == 0x0c, `radial middle {r},{g},{b},{a}`)
	local _, _, _, outside = texel(radial, 0, 32)
	check(outside == 0, `radial outside {outside}`)
end)

test("the setup backdrop's land fills its ridges and stays within an EditableImage", function()
	local BackdropArt = client("BackdropArt")
	local scale = 0.25
	local land = BackdropArt.land(scale)
	check(land.top <= 519 and land.top > 519 - 1 / scale, `land top {land.top}`)
	local covered = 0
	for _, tile in land.tiles do
		check(tile.image.width <= BackdropArt.MOST_TEXELS, "tile width")
		covered += tile.width
	end
	near(covered, BackdropArt.LAND_VIEW.X, 1 / scale, "the tiles span the view")
	-- The view's foot is the near ridge's solid colour, and the sky shows above a peak.
	local image = land.tiles[1].image
	local r, g, b, a = texel(image, image.width // 2, image.height - 1)
	check(a == 255 and r == 0x0a and g == 0x12 and b == 0x22, `foot {r},{g},{b},{a}`)
	local _, _, _, sky = texel(image, math.floor(20 * scale), 0)
	check(sky == 0, `sky {sky}`)
	-- The left tank on watch (#070d19) stands on the near ridge.
	local tank =
		{ texel(image, math.floor(130 * scale), math.floor((742 + 45 - land.top) * scale)) }
	check(
		tank[1] == 0x07 and tank[2] == 0x0d and tank[3] == 0x19,
		`tank {tank[1]},{tank[2]},{tank[3]}`
	)
end)

test("the setup floor fades in from the horizon and stops at the screen's foot", function()
	local BackdropArt = client("BackdropArt")
	local width, height = 1280, 800
	local lines = BackdropArt.floorLines(width, height)
	check(#lines > 10, `{#lines} lines`)
	for _, line in lines do
		check(line.from.Y >= height * BackdropArt.FLOOR_HORIZON - 1, "below the horizon")
		check(line.to.Y <= height + 1, "above the foot")
		check(#line.fades <= 20, "a gradient's keypoints")
		for index, fade in line.fades do
			check(fade[2] <= BackdropArt.FLOOR_LINE_ALPHA + 1e-9, "faint")
			if index > 1 then
				check(fade[1] > line.fades[index - 1][1], "rising shares")
			end
		end
	end
end)

test("every native material is a Roblox material", function()
	local NativeMaterials = shared("NativeMaterials")
	for name in NativeMaterials.uvScale do
		local ok, found = pcall(function()
			return (roblox.Enum.Material :: any)[name]
		end)
		check(ok and found ~= nil, `Enum.Material.{name}`)
	end
end)

-- Bots ------------------------------------------------------------------------------

local Vector2 = GLOBALS.Vector2

-- difficulty.rs `EASY`, `NORMAL`, `HARD`.
test("Roblox eases reaction and aim across all three original difficulties", function()
	local expected = {
		Easy = { reaction = 1.2, aimError = 1.2, reload = 1.1, damage = 0.9 },
		Normal = { reaction = 1.0, aimError = 1.0, reload = 1.0, damage = 1.0 },
		Hard = { reaction = 0.7, aimError = 0.65, reload = 0.85, damage = 1.15 },
	}
	local BotRules = shared("BotRules")
	for id, values in expected do
		for key, value in values do
			near(Config.Difficulty[id][key], value, 1e-12, `{id}.{key}`)
		end
		local tuning = BotRules.tuning(id)
		near(tuning.aimError, values.aimError * 1.15, 1e-12, id .. " aim spread")
		near(tuning.reaction, values.reaction * 1.15, 1e-12, id .. " reaction")
		check(tuning.reload == values.reload and tuning.damage == values.damage)
	end
	check(Config.BotDifficulty == "Normal", "a room starts on Normal, the original's default")
	check(BotRules.tuning("nonsense") == BotRules.tuning("Normal"), "an unknown level plays Normal")
end)

-- bot_personalities.rs `bot_profile_for` and `bot_ammo`.
test("every bot role keeps the original's profile, chassis and ammunition", function()
	local BotRules = shared("BotRules")
	local expected = {
		Scout = { "Scout", 11, 30, 1.0, 3.3, 1.45, 0.27, false, "Spread" },
		Guard = { "Balanced", 18, 30, 0.78, 3.3, 1.15, 0.21, false, "Ricochet" },
		Sniper = { "Balanced", 24, 44, 0.7, 1.7, 2.3, 0.15, true, "Piercing" },
		Heavy = { "Heavy", 18, 30, 0.7, 3.3, 2.05, 0.21, false, "Rocket" },
		Minelayer = { "Scout", 8, 30, 0.85, 3.3, 1.75, 0.25, false, "Spread" },
		Support = { "Balanced", 22, 34, 0.78, 3.3, 1.15, 0.21, false, "Ricochet" },
		Artillery = { "Heavy", 26, 42, 0.65, 1.7, 3.4, 0.23, true, "Rocket" },
	}
	for name, row in expected do
		local profile = BotRules.profiles[name]
		check(profile, `{name} has a profile`)
		check(profile.chassis == row[1] and Config.Vehicles[profile.chassis], `{name} chassis`)
		near(profile.range, row[2], 0, `{name} range`)
		near(profile.sight, row[3], 0, `{name} sight`)
		near(profile.speed, row[4], 0, `{name} speed`)
		near(profile.turn, row[5], 0, `{name} turn`)
		near(profile.reload, row[6], 0, `{name} reload`)
		near(profile.aimError, row[7], 0, `{name} aim error`)
		check(profile.stationary == row[8], `{name} stationary`)
		check(BotRules.favouriteAmmo[name] == row[9], `{name} favourite ammunition`)
	end
end)

test("new driver assistance tapers off and never changes Solo or bots fighting bots", function()
	local BotRules = shared("BotRules")
	assert(BotRules.starterScale(false, 0) == 1.25)
	assert(BotRules.starterScale(false, 50) == 1.125)
	assert(BotRules.starterScale(false, 100) == 1)
	assert(BotRules.starterScale(false, 500) == 1)
	assert(BotRules.starterScale(false, nil) == 1)
	assert(BotRules.starterScale(true, 0) == 1)
end)

test("bots aim wider and react slower on Easy than on Hard", function()
	local BotRules = shared("BotRules")
	local scout = BotRules.profiles.Scout
	local easy, normal, hard =
		Config.Difficulty.Easy, Config.Difficulty.Normal, Config.Difficulty.Hard
	-- A decision rolls its error evenly within the role's width times the difficulty's.
	near(BotRules.aimError(scout, normal, 1), 0.27, 1e-12, "Normal's widest error")
	near(BotRules.aimError(scout, easy, 0), -0.27 * 1.2, 1e-12, "Easy's widest error")
	near(BotRules.aimError(scout, hard, 1), 0.27 * 0.65, 1e-12, "Hard's widest error")
	near(BotRules.aimError(scout, easy, 0.5), 0, 1e-12, "a middle roll aims true")
	-- A new target waits 0.4-0.8 s (0.3-0.5 s ultra-aggressive) times the difficulty.
	near(BotRules.reaction(false, easy, 0), 0.48, 1e-12, "Easy's quickest reaction")
	near(BotRules.reaction(false, easy, 1), 0.96, 1e-12, "Easy's slowest reaction")
	near(BotRules.reaction(false, hard, 0), 0.28, 1e-12, "Hard's quickest reaction")
	near(BotRules.reaction(true, normal, 1), 0.5, 1e-12, "an ultra-aggressive bot's slowest")
end)

test("bots space their shots by role and difficulty, never faster than their gun", function()
	local BotRules = shared("BotRules")
	local scout, sniper = BotRules.profiles.Scout, BotRules.profiles.Sniper
	local easy, normal, hard =
		Config.Difficulty.Easy, Config.Difficulty.Normal, Config.Difficulty.Hard
	local function delay(profile, ultra, weapon, rapid, rate, tuning, roll)
		return BotRules.fireDelay(profile, ultra, weapon, rapid, rate, tuning, roll)
	end
	-- bot_reload: (role reload + 0.1-0.25 s jitter), at least 1.15 × the gun's interval,
	-- halved by rapid fire, over the rank's fire rate; then the difficulty's reload.
	near(delay(scout, false, "Standard", false, 1, normal, 0), 1.55, 1e-12, "Scout")
	near(delay(scout, false, "Standard", false, 1, easy, 1), 1.7 * 1.1, 1e-12, "Easy")
	near(delay(scout, false, "Standard", false, 1, hard, 0), 1.55 * 0.85, 1e-12, "Hard")
	near(delay(sniper, false, "Piercing", false, 1, normal, 0), 2.4, 1e-12, "Sniper")
	near(delay(scout, false, "Standard", true, 1.1, normal, 0), 1.55 * 0.5 / 1.1, 1e-12, "rapid")
	-- An ultra-aggressive bot halves its role's reload down to the gun's floor.
	near(delay(scout, true, "Standard", false, 1, normal, 0), 0.85 * 1.15, 1e-12, "floor")
	for _, profile in BotRules.profiles do
		for weapon, stats in Config.Weapons do
			local seconds = delay(profile, true, weapon, false, 1, hard, 0)
			check(seconds >= stats.interval * 1.15 * 0.85 - 1e-12, `{weapon} floor on Hard`)
		end
	end
end)

test("breaching needs nearby cover and a standing part in the same route arc", function()
	local rules = shared("BotRules")
	local fwd = Vector3.new(0, 0, -1)
	local function offset(x, z)
		return Vector3.new(x, 0, z) * Config.M
	end
	check(rules.onRoute(fwd, offset(4, -10), true), "wall on the route")
	check(not rules.onRoute(fwd, offset(6, -10), false), "nearest post outside the route")
	check(not rules.onRoute(fwd, offset(0, 1), true), "behind")
	check(not rules.onRoute(fwd, offset(0, -14), true), "range excludes the boundary")
	check(rules.onRoute(fwd, offset(0, -14), false), "range applies to centre only")
end)

test("bots load their favourite ammunition, then the first special they carry", function()
	local BotRules = shared("BotRules")
	check(BotRules.preferredAmmo("Heavy", {}) == "Standard", "nothing special aboard")
	check(BotRules.preferredAmmo("Heavy", { Rocket = 3, Spread = 2 }) == "Rocket", "favourite")
	local fallback = BotRules.preferredAmmo("Heavy", { Rocket = 0, Piercing = 1, Spread = 2 })
	check(fallback == "Spread", "the ammunition order")
end)

test("bots fill their team slots with the original's roster", function()
	local BotRules = shared("BotRules")
	-- One player on Blue, as in single player: Blue's bots take slots 1-5, Red's 0-5.
	local humans = { 1, 0 }
	local roles, ultras = { {}, {} }, {}
	for team = 1, 2 do
		for slot = humans[team], 5 do
			local personality, ultra =
				BotRules.assignment(slot, team, BotRules.ordinal(team, slot, humans))
			roles[team][slot] = personality
			if ultra then
				table.insert(ultras, `{team}:{slot}`)
			end
		end
	end
	local blue = { "Guard", "Sniper", "Heavy", "Minelayer", "Support" }
	local red = { "Scout", "Guard", "Artillery", "Heavy", "Minelayer", "Support" }
	for i, role in blue do
		check(roles[1][i] == role, `Blue slot {i} is a {role}, got {roles[1][i]}`)
	end
	for i, role in red do
		check(roles[2][i - 1] == role, `Red slot {i - 1} is a {role}, got {roles[2][i - 1]}`)
	end
	-- The tenth bot the original adds (Blue's slot 5) is the one ultra-aggressive bot.
	check(#ultras == 1 and ultras[1] == "1:5", `ultra-aggressive: {table.concat(ultras, ", ")}`)
	check(BotRules.ordinal(1, 0, { 0, 0 }) == 0, "Blue's slot 0 is the first bot")
	check(BotRules.ordinal(2, 0, { 0, 0 }) == 1, "Red's slot 0 the second")
end)

test("a fighting bot closes, backs off or strafes round its role's range", function()
	local BotRules = shared("BotRules")
	local M = Config.M
	local scout, sniper = BotRules.profiles.Scout, BotRules.profiles.Sniper
	check(BotRules.combatMovement(scout, false, 0, 20 * M, 1).Y > 0.99, "closes from afar")
	check(BotRules.combatMovement(scout, false, 0, 5 * M, 1).Y < -0.99, "backs off when close")
	local strafe = BotRules.combatMovement(scout, false, 0, 11 * M, 1)
	check(math.abs(strafe.X) > 0.99 and math.abs(strafe.Y) < 1e-9, "strafes at its range")
	check(BotRules.combatMovement(sniper, false, 0, 24 * M, 1) == Vector2.zero, "a sniper holds")
	check(BotRules.combatMovement(scout, true, 0, 11 * M, 1).Y > 0.99, "an ultra closes to 7 m")
	near(BotRules.movementScale(scout, false), 1, 0, "Scout's full stick")
	near(BotRules.movementScale(sniper, false), 0.7, 0, "Sniper's slow drive")
	near(BotRules.movementScale(sniper, true), 1, 0, "an ultra pushes the full stick")
	near(BotRules.turretTurnSpeed(sniper, false), 1.7, 0, "Sniper's slow turret")
	near(BotRules.turretTurnSpeed(scout, true), 5.2, 0, "an ultra's turret")
end)

test("an idle bot patrols to its flank, then deep on the enemy's side", function()
	local BotRules = shared("BotRules")
	local M = Config.M
	local flank = BotRules.patrolGoal(1, 0, 1, Vector2.new(-53 * M, 0), 0.5)
	check((flank - Vector2.new(20, -38) * M).Magnitude < 1e-6, `Blue's slot 0 flank, got {flank}`)
	local red = BotRules.patrolGoal(2, 2, 1, Vector2.new(53 * M, 0), 0.5)
	check((red - Vector2.new(-20, -38) * M).Magnitude < 1e-6, `Red's slot 2 flank, got {red}`)
	local deep = BotRules.patrolGoal(1, 1, 1, Vector2.new(20, 0) * M, 1)
	check((deep - Vector2.new(46, 44) * M).Magnitude < 1e-6, `deep point, got {deep}`)
	local yard = BotRules.patrolGoal(1, 1, 0.65, Vector2.zero, 0)
	check((yard - Vector2.new(20 * 0.65, 0) * M).Magnitude < 1e-6, "the map's scale")
end)

test("a death's style follows the original's destruction hash", function()
	local WreckFire = shared("WreckFire")
	-- Reference values from tank_destruction.rs's `destruction_hash`.
	check(WreckFire.destructionHash(0, 1, 1) == 3955302380, "seed 0, tank 1, death 1")
	check(WreckFire.destructionHash(12345, 7, 3) == 2392402232, "seed 12345, tank 7, death 3")
	check(WreckFire.destructionHash(2147483647, 105, 2) == 1544040586, "the largest seed")
	local height, pitch, roll, yaw = WreckFire.hunterTumble(0x51ed270b, 1, 1)
	check(height == 0.5 and pitch == 0 and roll == 5.5 and yaw == 0, "Hunter rolls whole")
	check(WreckFire.burnout(24852890, 104, 0), "a burnout")
	check(not WreckFire.burnout(12345, 7, 3), "a breakup")
	local burnouts = 0
	for id = 0, 99 do
		for deaths = 0, 9 do
			if WreckFire.burnout(99, id, deaths) then
				burnouts += 1
			end
		end
	end
	check(burnouts == 203, `about one death in five burns out, got {burnouts} of 1000`)
end)

test("a burnout's blast is a hull-held share of a cook-off's", function()
	local BlastLook = shared("BlastLook")
	local dust = BlastLook.linear(BlastLook.LANE_DUST)
	local tank = BlastLook.new("Tank", 1, 0.3, 1, 1, 1, dust)
	local burnout = BlastLook.new("Burnout", 1, 0.3, 1, 1, 1, dust)
	near(burnout.scale, BlastLook.BURNOUT_FIRE_SCALE, 1e-12, "fire scale")
	near(burnout.hullScale, 1, 1e-12, "hull scale")
	near(burnout.lifetime, BlastLook.BURNOUT_LIFETIME, 1e-12, "lifetime")
	near(tank.lifetime, BlastLook.TANK_BLASTS[1].lifetime, 1e-12, "a kill's lifetime")
	check(burnout.vehicle, "a burnout bursts from the hull's seams")
	-- The billows roll up off the hull and thin away before the blast ends.
	local billow = BlastLook.billow(burnout, 1, 0.5) :: any
	check(billow and billow.y > 1 and billow.heat > 0, "a billow climbs, burning")
	check(BlastLook.billow(burnout, 1, BlastLook.BURNOUT_LIFETIME) == nil, "spent")
	check(BlastLook.exhaust(burnout, 4, 1) == nil, "three exhaust puffs")
	near(BlastLook.clodColors(BlastLook.SAND_DUST)[1], 0xa86a48, 0, "the quarry's clods")
end)

test("an ageing blast puff frays in to a smaller ball", function()
	local BlastLook = shared("BlastLook")
	local dust = BlastLook.linear(BlastLook.LANE_DUST)
	local tank = BlastLook.new("Tank", 1, 0.3, 1, 1, 1, dust)
	-- A fresh puff draws whole; one eroded 0.6 at about half its size.
	near(BlastLook.frayed(0), 1, 1e-12, "fresh")
	near(BlastLook.frayed(0.6), 0.49, 1e-12, "eroded")
	-- A column billow starts whole and erodes toward the original's 0.85 as it thins.
	local young = BlastLook.column(tank, 1, 0.3) :: any
	near(young.erosion, 0, 1e-12, "a young billow is whole")
	local born, ends = BlastLook.span(tank, "column", 1)
	local old = BlastLook.column(tank, 1, born + ends * 0.99) :: any
	check(old.erosion > 0.6 and old.erosion <= 0.85, "an old billow has frayed")
end)

test("a wreck's paint chars to dark, greyed steel as it ages", function()
	local WreckPaint = shared("WreckPaint")
	near(WreckPaint.brightness(0), 0.8, 1e-9, "bright at the death")
	near(WreckPaint.brightness(WreckPaint.AGING_SECONDS), 0.2, 1e-9, "dim once aged")
	local red = WreckPaint.toLinear(roblox.Color3.fromRGB(168, 52, 44))
	check(WreckPaint.isPaint(roblox.Color3.fromRGB(168, 52, 44)), "team red is paint")
	check(not WreckPaint.isPaint(roblox.Color3.fromRGB(70, 72, 68)), "gunmetal is not")
	local function spread(c): number
		return math.max(c.X, c.Y, c.Z) - math.min(c.X, c.Y, c.Z)
	end
	-- Over many places on the hull the team red goes dark and greyish.
	local fresh, aged, total = 0, 0, 0
	for i = 0, 99 do
		local at =
			roblox.Vector3.new((i % 10) * 0.37 - 1.8, 0.2 + (i // 10) * 0.15, (i % 7) * 0.5 - 1.5)
		local up = if i % 3 == 0 then 1 else 0
		local scorched = WreckPaint.burnPaint(red, at, up)
		local start, char = WreckPaint.charring(scorched, at, up)
		local first = WreckPaint.aged(start, char, WreckPaint.brightness(0))
		local last = WreckPaint.aged(start, char, WreckPaint.brightness(10))
		fresh += spread(first) / math.max(first.X, 1e-6)
		aged += spread(last) / math.max(last.X, 1e-6)
		total += last.X + last.Y + last.Z
	end
	check(fresh / 100 < spread(red) / red.X * 0.5, "the paint burns to ash at the death")
	check(aged / 100 < 0.6, "aged char has lost most of the red")
	-- Under about sRGB 108 on average: dark steel and soot.
	check(total / 300 < 0.15, "aged char is dark")
	local back = WreckPaint.toColor3(WreckPaint.toLinear(roblox.Color3.fromRGB(200, 100, 50)))
	near(back.R * 255, 200, 0.01, "sRGB round trip")
end)

-- PerfTier & Look symmetry ----------------------------------------------------------

test("PerfTier chooses lighter starting budgets for handheld and low-slider devices", function()
	local PerfTier = shared("PerfTier")
	check(PerfTier.initialAuto(false, 0) == "high", "desktop automatic starts high")
	check(PerfTier.initialAuto(false, 8) == "high", "desktop high slider starts high")
	check(PerfTier.initialAuto(false, 2) == "medium", "desktop low slider starts medium")
	check(PerfTier.initialAuto(true, 0) == "medium", "touch-only handheld starts medium")
	check(PerfTier.initialAuto(true, 2) == "low", "touch-only handheld with low slider starts low")

	local high = PerfTier.budget("high")
	local medium = PerfTier.budget("medium")
	local low = PerfTier.budget("low")
	check(
		high.particles > medium.particles and medium.particles > low.particles,
		"particles scale down"
	)
	check(
		high.trackMarks > medium.trackMarks and medium.trackMarks > low.trackMarks,
		"track marks scale down"
	)
	check(
		high.maxBlastRigs > medium.maxBlastRigs and medium.maxBlastRigs > low.maxBlastRigs,
		"blast rigs scale down"
	)
	check(
		high.blastScorchLayers >= medium.blastScorchLayers
			and medium.blastScorchLayers >= low.blastScorchLayers,
		"scorch overdraw scales down"
	)
	check(high.maxChips > medium.maxChips and medium.maxChips > low.maxChips, "chips scale down")
	check(
		high.maxLeaves > medium.maxLeaves and medium.maxLeaves > low.maxLeaves,
		"leaves scale down"
	)
	check(
		high.sceneryTuftDensity > medium.sceneryTuftDensity
			and medium.sceneryTuftDensity > low.sceneryTuftDensity,
		"tuft density scales down"
	)
	check(high.wreckChar and not medium.wreckChar and not low.wreckChar, "wreck char only on high")
	check(
		high.chipShadows and not medium.chipShadows and not low.chipShadows,
		"chip shadows only on high"
	)
	check(
		high.blastScorchLayers == 6 and high.maxBlastRigs == 40,
		"high keeps full blast/scorch look"
	)
	check(
		high.trackMarks == 6144 and high.maxChips == 220 and high.maxLeaves == 320,
		"high keeps original caps"
	)
	check(high.blastLights and not low.blastLights, "blast lights dropped on low")
	check(high.dialogBlur and not low.dialogBlur, "dialog blur dropped on low")
	check(high.keepHousePieces and not low.keepHousePieces, "house pieces leave memory on low")
end)

test("PerfTier auto hysteresis resists single spikes and avoids oscillation", function()
	local PerfTier = shared("PerfTier")
	local tier, slow, fast, cooldown = "high", 0, 0, 0
	-- Single slow window does not drop tier yet.
	tier, slow, fast, cooldown = PerfTier.stepAuto(tier, 35, slow, fast, cooldown, 3)
	check(tier == "high" and slow == 1, "one slow window holds tier")
	-- Second consecutive slow window steps down to medium with cooldown.
	tier, slow, fast, cooldown = PerfTier.stepAuto(tier, 35, slow, fast, cooldown, 3)
	check(tier == "medium" and cooldown > 0, "two slow windows step down")
	-- Cooldown blocks immediate re-stepping even on fast or slow windows.
	for _ = 1, 5 do
		tier, slow, fast, cooldown = PerfTier.stepAuto(tier, 14, slow, fast, cooldown, 3)
	end
	check(tier == "medium", "cooldown holds tier steady")
	-- Once cooldown expires, sustained fast frames step back up.
	for _ = 1, 3 do
		tier, slow, fast, cooldown = PerfTier.stepAuto(tier, 14, slow, fast, cooldown, 3)
	end
	check(tier == "high", "sustained fast windows step back up after cooldown")
end)

test("PerfTier scenery thinning keeps trees and thins distant tufts deterministically", function()
	local PerfTier = shared("PerfTier")
	for i = 1, 50 do
		check(PerfTier.shouldKeepScenery(200, 200, i, false, 0.15), "trees always stay")
		check(not PerfTier.shouldKeepScenery(150, 0, i, true, 0.45), "far tufts dropped on medium")
		check(not PerfTier.shouldKeepScenery(80, 0, i, true, 0.15), "mid tufts dropped on low")
		local a = PerfTier.shouldKeepScenery(50, 40, i, true, 0.45)
		local b = PerfTier.shouldKeepScenery(50, 40, i, true, 0.45)
		check(a == b, "thinning decision is deterministic")
	end
	local keptNearHigh, keptNearMed, keptFarHigh = 0, 0, 0
	for i = 1, 1000 do
		if PerfTier.shouldKeepScenery(30, 30, i, true, 1.0) then
			keptNearHigh += 1
		end
		if PerfTier.shouldKeepScenery(30, 30, i, true, 0.45) then
			keptNearMed += 1
		end
		if PerfTier.shouldKeepScenery(160, 0, i, true, 1.0) then
			keptFarHigh += 1
		end
	end
	check(
		keptNearHigh > 520 and keptNearHigh < 680,
		`high near tufts ~60% (got {keptNearHigh}/1000)`
	)
	check(
		keptNearMed > 210 and keptNearMed < 340,
		`medium near tufts ~27% (got {keptNearMed}/1000)`
	)
	check(keptFarHigh > 30 and keptFarHigh < 100, `high far tufts ~6% (got {keptFarHigh}/1000)`)
end)

test("Look.skyFace symmetry matches direct skyColor pixel for pixel", function()
	local Look = shared("Look")
	local size = 16
	for _, kind in { "up", "down", "side" } do
		local pixels = Look.skyFace("Village", kind, size)
		for row = 0, size - 1 do
			local v = (row + 0.5) / size * 2 - 1
			for col = 0, size - 1 do
				local u = (col + 0.5) / size * 2 - 1
				local reach = math.sqrt(1 + u * u + v * v)
				local up = if kind == "up"
					then 1 / reach
					elseif kind == "side" then -v / reach
					else -1
				local want = Look.skyColor("Village", up)
				local at = (row * size + col) * 4
				check(
					buffer.readu8(pixels, at) == math.round(want.R * 255),
					`{kind} R ({row},{col})`
				)
				check(
					buffer.readu8(pixels, at + 1) == math.round(want.G * 255),
					`{kind} G ({row},{col})`
				)
				check(
					buffer.readu8(pixels, at + 2) == math.round(want.B * 255),
					`{kind} B ({row},{col})`
				)
				check(buffer.readu8(pixels, at + 3) == 255, `{kind} A ({row},{col})`)
			end
		end
	end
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
