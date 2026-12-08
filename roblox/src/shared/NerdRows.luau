--!strict
-- Stats for nerds in words (crates/web/src/nerd_rows.rs): the panel's sections and rows,
-- written from a client's readings; HudNerds.luau measures them and lays them out. The
-- port plays as a room, so it takes the original room panel's shape: Performance,
-- Network, Render, Battle and Configuration, and a Physics section of the server's
-- counts (the original's single player shows Physics; here Roblox simulates on the
-- server, and on each client for its own tank). Where Roblox has no equivalent of an
-- original row it shows the nearest reading Roblox gives a script; every row says what
-- it means, for the hover hints. A reading nothing measured yet shows "—".
--
-- Also the server's readings the client shows (ServerStats.luau publishes them as
-- attributes of `ReplicatedStorage.ServerStats`) and the frame averages both use.

local BattleReport = require(script.Parent.BattleReport)

local NerdRows = {}

-- The open panel refreshes this often, whatever the frame rate (`REFRESH_MS`); the
-- server publishes its readings as often.
NerdRows.REFRESH_SECONDS = 0.5
-- Each frame moves the averages this share of the way to its own times
-- (frame_clock.rs `AVERAGE_SMOOTHING`).
NerdRows.AVERAGE_SMOOTHING = 0.05
-- Where the server's readings are published, and their attribute names.
NerdRows.SERVER_FOLDER = "ServerStats"
NerdRows.SERVER = {
	heartbeatRate = "HeartbeatRate",
	stepMs = "StepMs",
	frameMs = "FrameMs",
	physicsMs = "PhysicsMs",
	memoryMb = "MemoryMb",
	primitives = "Primitives",
	moving = "MovingPrimitives",
	contacts = "Contacts",
}

-- Shown for a reading with nothing measured yet (`NONE`).
local NONE = "—"
local MILLISECONDS = 1000

export type Row = { label: string, value: string, hint: string }
export type Section = { title: string, rows: { Row } }

-- What HudNerds read this refresh. Every field may be missing: Roblox refuses some
-- readings to scripts on some platforms, and the server's arrive after the first
-- publish.
export type Readings = {
	-- Performance: the frame averages, the game's own per-frame update (Main.client's
	-- Heartbeat, when it reports it) and Roblox's render timings.
	fps: number?,
	updateMs: number?,
	renderCpuMs: number?,
	gpuMs: number?,
	-- Network: this client's link and the server's loop.
	pingMs: number?,
	eventsReceived: number?,
	eventRate: number?,
	receiveKbps: number?,
	sendKbps: number?,
	physicsReceiveKbps: number?,
	physicsSendKbps: number?,
	serverHeartbeatRate: number?,
	serverStepMs: number?,
	serverFrameMs: number?,
	serverMemoryMb: number?,
	serverUptime: number?,
	-- Physics: the server's world, and this client's.
	serverPrimitives: number?,
	serverMoving: number?,
	serverContacts: number?,
	serverPhysicsMs: number?,
	clientPrimitives: number?,
	clientMoving: number?,
	-- Render.
	qualityLevel: string?,
	graphicsSetting: string?,
	drawCalls: number?,
	triangles: number?,
	shadowDrawCalls: number?,
	shadowTriangles: number?,
	uiDrawCalls: number?,
	instances: number?,
	arenaParts: number?,
	meshParts: number?,
	emitters: number?,
	memoryMb: number?,
	memoryLuaMb: number?,
	memoryInstancesMb: number?,
	memoryTexturesMb: number?,
	memoryMeshesMb: number?,
	memoryPhysicsMb: number?,
	memorySoundsMb: number?,
	-- Battle.
	mapName: string?,
	phase: string?,
	timeLeft: number?,
	tanksAlive: number?,
	tanks: number?,
	players: number?,
	bots: number?,
	mines: number?,
	pickupsReady: number?,
	pickups: number?,
	shots: number?,
	debris: number?,
	effects: number?,
	-- Configuration.
	screen: Vector2?,
	placeVersion: number?,
	touch: boolean?,
	dressedCover: number?,
	cover: number?,
}

-- Rounded half up like the page's numbers always were (`whole`).
local function whole(value: number): number
	return math.floor(value + 0.5)
end

-- A count as "1,234,567" (`grouped`).
function NerdRows.grouped(count: number?): string
	return if count then BattleReport.thousands(count) else NONE
end

-- "9 / 12" (`pair`), or "—" while either is unknown.
function NerdRows.pair(first: number?, second: number?): string
	if first == nil or second == nil then
		return NONE
	end
	return BattleReport.thousands(first) .. " / " .. BattleReport.thousands(second)
end

-- Milliseconds to `decimals` places ("12 ms", "3.40 ms").
function NerdRows.millis(value: number?, decimals: number?): string
	if value == nil then
		return NONE
	end
	local places = decimals or 0
	if places == 0 then
		return string.format("%d ms", whole(value))
	end
	return string.format(`%.{places}f ms`, value)
end

function NerdRows.megabytes(value: number?): string
	return if value then string.format("%.1f MB", value) else NONE
end

local function kbps(value: number?): string
	return if value then string.format("%.1f kbps", value) else NONE
end

local function kbpsPair(first: number?, second: number?): string
	if first == nil or second == nil then
		return NONE
	end
	return string.format("%.1f / %.1f", first, second)
end

local function text(value: string?): string
	return if value and value ~= "" then value else NONE
end

local function uptime(seconds: number?): string
	if seconds == nil then
		return NONE
	end
	local value = math.max(0, math.floor(seconds))
	return string.format("%d:%02d:%02d", value // 3600, value // 60 % 60, value % 60)
end

-- The next exponential average of a reading: the first sample starts it (the original
-- starts its frame time at zero, which reads as a huge frame rate for the first frames).
function NerdRows.average(previous: number?, sample: number): number
	if previous == nil then
		return sample
	end
	return previous + (sample - previous) * NerdRows.AVERAGE_SMOOTHING
end

local function row(label: string, value: string, hint: string): Row
	return { label = label, value = value, hint = hint }
end

local function performanceRows(readings: Readings): { Row }
	local fps = readings.fps
	local measured = fps ~= nil and fps > 0
	return {
		row(
			"FPS",
			if measured then tostring(whole(fps :: number)) else NONE,
			"Rendered frames per second, averaged over recent frames."
		),
		row(
			"Frame interval",
			if measured then string.format("%.1f ms", MILLISECONDS / (fps :: number)) else NONE,
			"Average wall-clock time per frame over recent frames."
		),
		row(
			"Update CPU / frame",
			NerdRows.millis(readings.updateMs, 2),
			"Average time the game's own per-frame update takes on this client: driving its tank, aiming, input and the HUD. Excludes Roblox's physics, rendering and the effects' own frame callbacks."
		),
		row(
			"Render CPU / frame",
			NerdRows.millis(readings.renderCpuMs, 2),
			"Roblox's CPU time preparing and submitting the last frame to the GPU (Stats.RenderCPUFrameTime)."
		),
	}
end

local function networkRows(readings: Readings): { Row }
	return {
		row(
			"Ping",
			NerdRows.millis(readings.pingMs),
			"Roblox's measured network latency to the game server (Player:GetNetworkPing), without the time either side takes to process a message."
		),
		row(
			"Events received",
			NerdRows.grouped(readings.eventsReceived),
			"Server messages this client received this session: shots, effects, the kill feed, notices and round results. Tanks, the match state and the map replicate beside them."
		),
		row(
			"Event rate",
			if readings.eventRate then string.format("%.1f /s", readings.eventRate) else NONE,
			"Server messages received per second, not rendered FPS."
		),
		row(
			"Data in",
			kbps(readings.receiveKbps),
			"Everything this client receives from the server, replication included (Stats.DataReceiveKbps)."
		),
		row(
			"Data out",
			kbps(readings.sendKbps),
			"Everything this client sends the server: input, commands and its own tank's physics (Stats.DataSendKbps)."
		),
		row(
			"Physics in / out",
			kbpsPair(readings.physicsReceiveKbps, readings.physicsSendKbps),
			"The share of the traffic that carries physics: other tanks and debris arriving, this client's own tank leaving (kbps)."
		),
		row(
			"Server heartbeat",
			if readings.serverHeartbeatRate
				then string.format("%.1f /s", readings.serverHeartbeatRate)
				else NONE,
			"How often the server's game loop ran over the last half second; about 60 while the server keeps up."
		),
		row(
			"Server step CPU",
			NerdRows.millis(readings.serverStepMs, 2),
			"Average time the server's game loop spends per step: the match, bots, tanks, weapons and pickups. Excludes Roblox's physics."
		),
		row(
			"Server frame",
			NerdRows.millis(readings.serverFrameMs, 1),
			"Roblox's time for the server's whole heartbeat frame (Stats.HeartbeatTime)."
		),
		row(
			"Server memory",
			NerdRows.megabytes(readings.serverMemoryMb),
			"Memory the server uses in all (Stats:GetTotalMemoryUsageMb)."
		),
		row("Server uptime", uptime(readings.serverUptime), "Time since the server started."),
		row(
			"Connection",
			"Connected",
			"Current game-server connection state. Roblox ends the session when it is lost."
		),
	}
end

local function physicsRows(readings: Readings): { Row }
	local resting = if readings.serverPrimitives and readings.serverMoving
		then readings.serverPrimitives - readings.serverMoving
		else nil
	return {
		row(
			"Server parts",
			NerdRows.grouped(readings.serverPrimitives),
			"Physical parts in the server's world (Stats.PrimitivesCount)."
		),
		row(
			"Moving / resting",
			NerdRows.pair(readings.serverMoving, resting),
			"Server parts moving versus at rest."
		),
		row(
			"Contacts",
			NerdRows.grouped(readings.serverContacts),
			"Touching part pairs in the server's world."
		),
		row(
			"Physics step",
			NerdRows.millis(readings.serverPhysicsMs, 2),
			"The server's time per physics step (Stats.PhysicsStepTime)."
		),
		row(
			"Client parts / moving",
			NerdRows.pair(readings.clientPrimitives, readings.clientMoving),
			"Physical parts this client knows, and those moving. It simulates its own tank; the server, everything else."
		),
	}
end

local function renderRows(readings: Readings): { Row }
	return {
		row(
			"Graphics quality",
			text(readings.qualityLevel),
			"Roblox's graphics quality (Escape → Settings): Automatic, or the level chosen. It decides draw distance, shadows and effects."
		),
		row(
			"Graphics setting",
			text(readings.graphicsSetting),
			"The Settings dialog's Graphics choice: the particles, bloom and scenery shadows this client drops."
		),
		row(
			"GPU frame time",
			NerdRows.millis(readings.gpuMs, 1),
			"How long the GPU takes to draw a frame (Stats.RenderGPUFrameTime)."
		),
		row(
			"Draw calls / frame",
			NerdRows.grouped(readings.drawCalls),
			"GPU draw calls for the 3D scene per rendered frame."
		),
		row(
			"Triangles / frame",
			NerdRows.grouped(readings.triangles),
			"Triangles drawn in the 3D scene per rendered frame."
		),
		row(
			"Shadow draw calls",
			NerdRows.grouped(readings.shadowDrawCalls),
			"Draw calls for the shadow maps per rendered frame."
		),
		row(
			"Shadow triangles",
			NerdRows.grouped(readings.shadowTriangles),
			"Triangles drawn into the shadow maps per rendered frame."
		),
		row(
			"UI draw calls",
			NerdRows.grouped(readings.uiDrawCalls),
			"Draw calls for the HUD and the tags over tanks per rendered frame."
		),
		row(
			"Instances",
			NerdRows.grouped(readings.instances),
			"Every object this client holds, scripts and HUD included."
		),
		row(
			"Arena parts",
			NerdRows.grouped(readings.arenaParts),
			"Parts in the arena: the ground, scenery, cover, debris and their hidden collision stand-ins. Changes on map load and destruction."
		),
		row(
			"Arena mesh parts",
			NerdRows.grouped(readings.meshParts),
			"The original's meshes among the arena parts, built on the server and cloned."
		),
		row(
			"Particle emitters",
			NerdRows.grouped(readings.emitters),
			"Smoke, fire and signal emitters in the world."
		),
		row(
			"Memory",
			NerdRows.megabytes(readings.memoryMb),
			"Memory this client uses in all (Stats:GetTotalMemoryUsageMb)."
		),
		row(
			"Lua heap",
			NerdRows.megabytes(readings.memoryLuaMb),
			"Memory the scripts' own data takes."
		),
		row(
			"Instances memory",
			NerdRows.megabytes(readings.memoryInstancesMb),
			"Memory the objects themselves take."
		),
		row(
			"Textures",
			NerdRows.megabytes(readings.memoryTexturesMb),
			"Graphics memory for textures."
		),
		row(
			"Meshes",
			NerdRows.megabytes(readings.memoryMeshesMb),
			"Graphics memory for mesh parts."
		),
		row(
			"Physics memory",
			NerdRows.megabytes(readings.memoryPhysicsMb),
			"Memory for physical parts and their collision shapes."
		),
		row(
			"Sounds",
			NerdRows.megabytes(readings.memorySoundsMb),
			"Memory for sounds, streamed ones included."
		),
	}
end

local function battleRows(readings: Readings): { Row }
	return {
		row("Map", text(readings.mapName), "The map this round plays."),
		row("Phase", text(readings.phase), "The round's phase."),
		row(
			"Time left",
			if readings.timeLeft then string.format("%.1fs", readings.timeLeft) else NONE,
			"The round's clock, as the server last published it."
		),
		row(
			"Tanks",
			NerdRows.pair(readings.tanksAlive, readings.tanks),
			"Tanks alive out of all on the field, wrecks included."
		),
		row(
			"Players / bots",
			NerdRows.pair(readings.players, readings.bots),
			"Live tanks driven by players and by bots."
		),
		row("Mines", NerdRows.grouped(readings.mines), "Live mines on the field."),
		row(
			"Pickups ready",
			NerdRows.pair(readings.pickupsReady, readings.pickups),
			"Pickups available now out of total placed."
		),
		row("Projectiles", NerdRows.grouped(readings.shots), "Shots this client draws in flight."),
		row(
			"Debris bodies",
			NerdRows.grouped(readings.debris),
			"Pieces of broken cover in the arena's debris."
		),
		row(
			"Effect parts",
			NerdRows.grouped(readings.effects),
			"Parts this client's effects hold: shells, blasts, sparks and wreck fires."
		),
	}
end

local function configurationRows(readings: Readings): { Row }
	local screen = readings.screen
	return {
		row(
			"Screen",
			if screen then string.format("%d×%d", whole(screen.X), whole(screen.Y)) else NONE,
			"The screen's width and height in Roblox's pixels, which the HUD lays out in."
		),
		row(
			"Place version",
			if readings.placeVersion then tostring(readings.placeVersion) else NONE,
			"The published version of the place this server runs (0 in Studio)."
		),
		row(
			"Touch controls",
			if readings.touch == nil then NONE elseif readings.touch then "On" else "Off",
			"Whether the touch layout shows: Settings' Touch controls, or Auto on a touch screen."
		),
		row(
			"Dressed cover",
			NerdRows.pair(readings.dressedCover, readings.cover),
			"Cover wearing the original's meshes out of all cover on the map. The rest shows its stand-in parts until the server builds the map's meshes."
		),
	}
end

-- The panel's sections; Configuration starts folded (the panel's `section_open`).
NerdRows.FOLDED = { Configuration = true } :: { [string]: boolean }

function NerdRows.sections(readings: Readings): { Section }
	return {
		{ title = "Performance", rows = performanceRows(readings) },
		{ title = "Network", rows = networkRows(readings) },
		{ title = "Physics", rows = physicsRows(readings) },
		{ title = "Render", rows = renderRows(readings) },
		{ title = "Battle", rows = battleRows(readings) },
		{ title = "Configuration", rows = configurationRows(readings) },
	}
end

return NerdRows
