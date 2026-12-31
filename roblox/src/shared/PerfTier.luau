--!strict
-- Client performance budgets and adaptive tier selection for slower devices.
--
-- Manual Graphics choices (`high`, `medium`, `low`) lock the budget directly. `auto`
-- starts from device cues (touch-only handhelds and low Roblox quality levels begin on
-- a lighter tier) and adjusts smoothly with hysteresis from sustained frame-time windows
-- so mobile and integrated-GPU devices drop cosmetic work before dropping below playable
-- frame rates, without oscillating on desktop.

local PerfTier = {}

export type Name = "high" | "medium" | "low"
export type Setting = "auto" | Name

export type Budget = {
	name: Name,
	-- Continuous ParticleEmitter rate multiplier (smoke, fire, crate beacons).
	particles: number,
	-- Whether Lighting's BloomEffect stays enabled.
	bloom: boolean,
	-- Whether scenery and cover parts cast sun shadows (tanks always keep theirs).
	sceneryShadows: boolean,
	-- Whether explosions and wreck fires spawn dynamic PointLights.
	blastLights: boolean,
	-- Stacked decal layers per ground scorch (lower cuts transparent overdraw).
	blastScorchLayers: number,
	-- Maximum pooled explosion rigs active at once.
	maxBlastRigs: number,
	-- Whether explosion puffs also fire their inner white-hot core emitter.
	blastCoreEmitter: boolean,
	-- Maximum tread-mark parts kept on the ground at once.
	trackMarks: number,
	-- Maximum dynamic rubble chip parts kept on the client.
	maxChips: number,
	-- Whether larger rubble chips cast sun shadows.
	chipShadows: boolean,
	-- Maximum falling leaf parts kept on the client.
	maxLeaves: number,
	-- Whether client EditableMesh vertex charring runs on tank wrecks.
	wreckChar: boolean,
	-- Share of decorative meadow tufts/flowers spawned outside the arena core (0..1).
	sceneryTuftDensity: number,
	-- Whether menu dialogs enable Lighting BlurEffect.
	dialogBlur: boolean,
	-- Whether untouched houses' pieces stay in memory (about 90 MB on the Neighborhood)
	-- once fetched, to break in a tenth of a second. Read back from disk, it takes 0.4 s.
	keepHousePieces: boolean,
}

local BUDGETS: { [Name]: Budget } = {
	high = {
		name = "high",
		particles = 1,
		bloom = true,
		sceneryShadows = true,
		blastLights = true,
		blastScorchLayers = 6,
		maxBlastRigs = 40,
		blastCoreEmitter = true,
		trackMarks = 6144,
		maxChips = 220,
		chipShadows = true,
		maxLeaves = 320,
		wreckChar = true,
		sceneryTuftDensity = 1,
		dialogBlur = true,
		keepHousePieces = true,
	},
	medium = {
		name = "medium",
		particles = 0.5,
		bloom = true,
		sceneryShadows = false,
		blastLights = true,
		blastScorchLayers = 2,
		maxBlastRigs = 18,
		blastCoreEmitter = false,
		trackMarks = 512,
		maxChips = 60,
		chipShadows = false,
		maxLeaves = 80,
		wreckChar = false,
		sceneryTuftDensity = 0.45,
		dialogBlur = true,
		keepHousePieces = false,
	},
	low = {
		name = "low",
		particles = 0.25,
		bloom = false,
		sceneryShadows = false,
		blastLights = false,
		blastScorchLayers = 1,
		maxBlastRigs = 10,
		blastCoreEmitter = false,
		trackMarks = 160,
		maxChips = 24,
		chipShadows = false,
		maxLeaves = 36,
		wreckChar = false,
		sceneryTuftDensity = 0.15,
		dialogBlur = false,
		keepHousePieces = false,
	},
}

-- Frame-time hysteresis for `auto`: step down after two consecutive slow 3 s windows
-- (> 28 ms/frame, < ~35 FPS), step back up after five consecutive fast windows (< 18 ms,
-- > ~55 FPS), with a cooldown so a fluctuating scene never ping-pongs tiers.
local WINDOW_SECONDS = 3
local WARMUP_SECONDS = 5
local SLOW_THRESHOLD_MS = 28
local FAST_THRESHOLD_MS = 18
local SLOW_WINDOWS = 2
local FAST_WINDOWS = 5
local STEP_COOLDOWN = 20
local MAX_SAMPLE_DT = 0.25

PerfTier.WINDOW_SECONDS = WINDOW_SECONDS
PerfTier.SLOW_THRESHOLD_MS = SLOW_THRESHOLD_MS
PerfTier.FAST_THRESHOLD_MS = FAST_THRESHOLD_MS

local ORDER: { Name } = { "low", "medium", "high" }

local function rankOf(name: Name): number
	return if name == "low" then 1 elseif name == "medium" then 2 else 3
end

-- Starting tier for `auto` from device capabilities: touch-only handhelds and players
-- whose Roblox graphics slider is already low (1..3 out of 10) start lighter immediately
-- instead of waiting through slow initial frames.
function PerfTier.initialAuto(touchOnly: boolean, savedQuality: number): Name
	local lowSlider = savedQuality > 0 and savedQuality <= 3
	if touchOnly and lowSlider then
		return "low"
	end
	if touchOnly or lowSlider then
		return "medium"
	end
	return "high"
end

-- Pure hysteresis step evaluated at the end of a measurement window (`windowSeconds`
-- long, with average frame time `avgFrameMs`). Returns the next tier and updated
-- slowStreak, fastStreak, cooldownLeft.
function PerfTier.stepAuto(
	current: Name,
	avgFrameMs: number,
	slowStreak: number,
	fastStreak: number,
	cooldownLeft: number,
	windowSeconds: number?
): (Name, number, number, number)
	local dt = windowSeconds or WINDOW_SECONDS
	local cooldown = math.max(0, cooldownLeft - dt)
	local slow = slowStreak
	local fast = fastStreak
	if avgFrameMs >= SLOW_THRESHOLD_MS then
		slow += 1
		fast = 0
	elseif avgFrameMs <= FAST_THRESHOLD_MS then
		fast += 1
		slow = 0
	else
		slow = 0
		fast = 0
	end

	local nextName = current
	if cooldown <= 0 then
		local rank = rankOf(current)
		if slow >= SLOW_WINDOWS and rank > 1 then
			nextName = ORDER[rank - 1]
			slow = 0
			fast = 0
			cooldown = STEP_COOLDOWN
		elseif fast >= FAST_WINDOWS and rank < #ORDER then
			nextName = ORDER[rank + 1]
			slow = 0
			fast = 0
			cooldown = STEP_COOLDOWN
		end
	end
	return nextName, slow, fast, cooldown
end

function PerfTier.budget(name: Name): Budget
	return BUDGETS[name] or BUDGETS.high
end

-- Runtime state (client-side; safe to leave untouched in headless Lune tests).
local setting: Setting = "auto"
local activeName: Name = "high"
local listeners: { (Budget) -> () } = {}
local detected = false

local warmup = 0
local windowTime = 0
local windowFrames = 0
local slowStreak = 0
local fastStreak = 0
local cooldownLeft = 0

local function notify()
	local current = BUDGETS[activeName]
	for _, fn in listeners do
		fn(current)
	end
end

local function detectDevice(): Name
	local touchOnly = false
	local savedQuality = 0
	pcall(function()
		local uis = game:GetService("UserInputService")
		touchOnly = uis.TouchEnabled and not uis.KeyboardEnabled and not uis.MouseEnabled
	end)
	pcall(function()
		local settingsObj = (UserSettings() :: any):GetService("UserGameSettings")
		local level = settingsObj.SavedQualityLevel
		if level and level ~= Enum.SavedQualitySetting.Automatic then
			savedQuality = level.Value
		end
	end)
	return PerfTier.initialAuto(touchOnly, savedQuality)
end

local function ensureDetected()
	if not detected then
		detected = true
		if setting == "auto" then
			activeName = detectDevice()
		end
	end
end

function PerfTier.setting(): Setting
	return setting
end

function PerfTier.current(): Budget
	ensureDetected()
	return BUDGETS[activeName]
end

function PerfTier.setSetting(nextSetting: Setting)
	setting = nextSetting
	detected = true
	slowStreak = 0
	fastStreak = 0
	cooldownLeft = 0
	windowTime = 0
	windowFrames = 0
	local target: Name = if nextSetting == "auto"
		then detectDevice()
		else if BUDGETS[nextSetting] then nextSetting else "high"
	if target ~= activeName then
		activeName = target
		notify()
	end
end

function PerfTier.onChange(callback: (Budget) -> ())
	table.insert(listeners, callback)
end

-- Feeds one rendered frame's delta time to the `auto` monitor. Call with `active = true`
-- during live gameplay so menu pauses or window-inactive spikes do not skew the tier.
function PerfTier.sample(dt: number, active: boolean)
	ensureDetected()
	if setting ~= "auto" or not active then
		windowTime = 0
		windowFrames = 0
		return
	end
	if dt <= 0 or dt > MAX_SAMPLE_DT then
		return
	end
	if warmup < WARMUP_SECONDS then
		warmup += dt
		return
	end
	windowTime += dt
	windowFrames += 1
	if windowTime >= WINDOW_SECONDS then
		local avgMs = (windowTime / windowFrames) * 1000
		local nextName
		nextName, slowStreak, fastStreak, cooldownLeft =
			PerfTier.stepAuto(activeName, avgMs, slowStreak, fastStreak, cooldownLeft, windowTime)
		windowTime = 0
		windowFrames = 0
		if nextName ~= activeName then
			activeName = nextName
			notify()
		end
	end
end

-- Deterministic scenery thinning helper shared with SceneryClones: trees always stay,
-- while decorative meadow tufts/flowers (11,500+ individual MeshParts on Pine Village)
-- thin gracefully by distance band and tier so Roblox never holds 12,000+ tuft primitives.
local NEAR_TUFT_REACH = 64
local MID_TUFT_REACH = 96
local NEAR_TUFT_SHARE = 0.6
local MID_TUFT_SHARE = 0.25
local FAR_TUFT_SHARE = 0.06

local function keepHash(index: number): number
	local x = bit32.bxor(index * 2654435761, bit32.rshift(index, 13))
	x = bit32.band(x * 2246822519, 0xffffffff)
	return x / 4294967296
end

function PerfTier.shouldKeepScenery(
	xMetres: number,
	zMetres: number,
	index: number,
	isSmall: boolean,
	tuftDensity: number
): boolean
	if not isSmall then
		return true
	end
	if tuftDensity <= 0 then
		return false
	end
	local reach = math.max(math.abs(xMetres), math.abs(zMetres))
	local chance: number
	if reach <= NEAR_TUFT_REACH then
		chance = tuftDensity * NEAR_TUFT_SHARE
	elseif reach <= MID_TUFT_REACH then
		chance = if tuftDensity <= 0.2 then 0 else tuftDensity * MID_TUFT_SHARE
	else
		chance = if tuftDensity < 0.9 then 0 else tuftDensity * FAR_TUFT_SHARE
	end
	if chance >= 1 then
		return true
	end
	if chance <= 0 then
		return false
	end
	return keepHash(index) < chance
end

return PerfTier
