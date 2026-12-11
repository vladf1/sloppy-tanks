--!strict
-- The loading view (index.html `#boot`): Battle Setup's dusk sky, the logo and a
-- status card, shown from the first frame and kept over the game until everything the
-- first round shows is in place, so no one sees the port's grey stand-ins while the
-- server builds the original's meshes. The server marks ReplicatedStorage's
-- `WorldReady` once the map, tank and pickup meshes are built and the round is set up
-- (Main.server.luau); the client then fetches every mesh and texture the first view
-- shows before the view fades, and the houses' collapse bodies behind the game after.

local ContentProvider = game:GetService("ContentProvider")
local Players = game:GetService("Players")
local ReplicatedFirst = game:GetService("ReplicatedFirst")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

ReplicatedFirst:RemoveDefaultLoadingScreen()

-- The sweep's period and the share of the track the sweeping bar spans (`boot-sweep`).
local SWEEP_SECONDS = 1.4
local SWEEP_WIDTH = 0.38
-- The sky's fade (`transition: opacity 0.25s`, snappier so the player enters promptly).
local FADE_SECONDS = 0.18
-- The longest the view waits on the client's downloads once the world is ready: past
-- it the game shows anyway, so a slow asset never locks a player out.
local PRELOAD_LIMIT = 45
-- How long the view waits for the arena's scenery to replicate after WorldReady.
local SCENERY_WAIT_SECONDS = 3
-- The share of the bar the server's build fills; the downloads fill the rest.
local BUILD_SHARE = 0.6

local DISPLAY = Font.new(Font.fromEnum(Enum.Font.Oswald).Family, Enum.FontWeight.Bold)
local BOLD = Font.new(Font.fromEnum(Enum.Font.Roboto).Family, Enum.FontWeight.Heavy)
local GOLD = Color3.fromRGB(0xff, 0xcf, 0x38)

local function hex(value: number): Color3
	return Color3.fromRGB(
		bit32.extract(value, 16, 8),
		bit32.extract(value, 8, 8),
		bit32.extract(value, 0, 8)
	)
end

local function create(
	className: string,
	properties: { [string]: any },
	children: { Instance }?
): any
	local instance = Instance.new(className)
	for key, value in properties do
		(instance :: any)[key] = value
	end
	for _, child in children or {} do
		child.Parent = instance
	end
	return instance
end

local gui = create("ScreenGui", {
	Name = "Loading",
	DisplayOrder = 1000,
	IgnoreGuiInset = true,
	ResetOnSpawn = false,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
})

-- The sky: the page's vertical gradient (#060c1a, #0f2347 42%, #2a3d6b 60%, #5a4a6a
-- 70%, #1a2338 78%, #070f1d) with the sunset's warm glow low in the middle and the
-- dark vignette.
local sky = create("Frame", {
	BackgroundColor3 = Color3.new(1, 1, 1),
	BorderSizePixel = 0,
	Size = UDim2.fromScale(1, 1),
	Parent = gui,
}, {
	create("UIGradient", {
		Rotation = 90,
		Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, hex(0x060c1a)),
			ColorSequenceKeypoint.new(0.42, hex(0x0f2347)),
			ColorSequenceKeypoint.new(0.6, hex(0x2a3d6b)),
			ColorSequenceKeypoint.new(0.7, hex(0x5a4a6a)),
			ColorSequenceKeypoint.new(0.78, hex(0x1a2338)),
			ColorSequenceKeypoint.new(1, hex(0x070f1d)),
		}),
	}),
})
-- The sunset's glow (`radial-gradient(ellipse 55% 30% at 50% 66%, #ffb35c55, ...)`):
-- faded across by the group and down by the band inside it, so it has no edge.
local FADE_OUT = NumberSequence.new({
	NumberSequenceKeypoint.new(0, 1),
	NumberSequenceKeypoint.new(0.5, 0),
	NumberSequenceKeypoint.new(1, 1),
})
local glow = create("CanvasGroup", {
	AnchorPoint = Vector2.new(0.5, 0.5),
	BackgroundTransparency = 1,
	GroupTransparency = 0.67,
	Position = UDim2.fromScale(0.5, 0.66),
	Size = UDim2.fromScale(1.1, 0.6),
	Parent = sky,
}, {
	create("UIGradient", { Transparency = FADE_OUT }),
})
create("Frame", {
	BackgroundColor3 = hex(0xffb35c),
	BorderSizePixel = 0,
	Size = UDim2.fromScale(1, 1),
	Parent = glow,
}, {
	create("UIGradient", { Rotation = 90, Transparency = FADE_OUT }),
})

-- The logo (`.boot-brand`): SLOPPY over a gold TANKS, tilted, each word on its drop.
local center = create("Frame", {
	AnchorPoint = Vector2.new(0.5, 0.5),
	BackgroundTransparency = 1,
	Position = UDim2.fromScale(0.5, 0.5),
	Size = UDim2.fromOffset(380, 230),
	ZIndex = 2,
	Parent = gui,
})
local brand = create("Frame", {
	AnchorPoint = Vector2.new(0.5, 0),
	BackgroundTransparency = 1,
	Position = UDim2.fromScale(0.5, 0),
	Rotation = -4,
	Size = UDim2.fromOffset(200, 110),
	Parent = center,
})
for _, word in
	{
		{ "SLOPPY", 44, 0, Color3.new(1, 1, 1), hex(0x0b1a30) },
		{ "TANKS", 67, 34, GOLD, hex(0x7a4a0a) },
	}
do
	for _, drop in { 3, 0 } do
		create("TextLabel", {
			AnchorPoint = Vector2.new(0.5, 0),
			BackgroundTransparency = 1,
			FontFace = DISPLAY,
			Position = UDim2.new(0.5, 0, 0, word[3] + drop),
			Size = UDim2.fromOffset(240, word[2]),
			Text = word[1],
			TextColor3 = if drop > 0 then word[5] else word[4],
			TextSize = word[2],
			Parent = brand,
		})
	end
end

-- The card (`.boot-card`): a status line with its dot and the sweeping bar.
local card = create("Frame", {
	AnchorPoint = Vector2.new(0.5, 1),
	BackgroundColor3 = hex(0x0b1d36),
	BackgroundTransparency = 0.1,
	Position = UDim2.fromScale(0.5, 1),
	Size = UDim2.fromOffset(380, 58),
	Parent = center,
}, {
	create("UICorner", { CornerRadius = UDim.new(0, 10) }),
	create("UIStroke", { Color = hex(0x8bb9dc), Transparency = 0.84, Thickness = 1 }),
})
create("Frame", {
	BackgroundColor3 = GOLD,
	Position = UDim2.fromOffset(16, 19),
	Size = UDim2.fromOffset(8, 8),
	Parent = card,
}, {
	create("UICorner", { CornerRadius = UDim.new(0.5, 0) }),
	create("UIStroke", { Color = GOLD, Transparency = 0.85, Thickness = 3 }),
})
local status = create("TextLabel", {
	BackgroundTransparency = 1,
	FontFace = BOLD,
	Position = UDim2.fromOffset(32, 13),
	Size = UDim2.new(1, -96, 0, 20),
	Text = "Loading game…",
	TextColor3 = GOLD,
	TextSize = 12,
	TextXAlignment = Enum.TextXAlignment.Left,
	Parent = card,
})
-- How far the bar has come, once there is progress to show.
local percent = create("TextLabel", {
	AnchorPoint = Vector2.new(1, 0),
	BackgroundTransparency = 1,
	FontFace = BOLD,
	Position = UDim2.new(1, -16, 0, 13),
	Size = UDim2.fromOffset(56, 20),
	Text = "",
	TextColor3 = GOLD,
	TextSize = 12,
	TextXAlignment = Enum.TextXAlignment.Right,
	Parent = card,
})
local track = create("Frame", {
	BackgroundColor3 = hex(0x88b9dc),
	BackgroundTransparency = 0.9,
	ClipsDescendants = true,
	Position = UDim2.fromOffset(16, 40),
	Size = UDim2.new(1, -32, 0, 4),
	Parent = card,
}, {
	create("UICorner", { CornerRadius = UDim.new(0, 4) }),
})
local bar = create("Frame", {
	BackgroundColor3 = Color3.new(1, 1, 1),
	BorderSizePixel = 0,
	Size = UDim2.fromScale(SWEEP_WIDTH, 1),
	Parent = track,
}, {
	create("UICorner", { CornerRadius = UDim.new(0, 4) }),
	create("UIGradient", {
		Color = ColorSequence.new(GOLD, hex(0xffe58a)),
		Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 1),
			NumberSequenceKeypoint.new(0.5, 0),
			NumberSequenceKeypoint.new(1, 0),
		}),
	}),
})

local player = Players.LocalPlayer
gui.Parent = player:WaitForChild("PlayerGui")

-- The bar sweeps until there is progress to show (`boot-sweep`, ease-in-out), then
-- fills with it.
local progress: number? = nil
local started = os.clock()
local sweep = RunService.RenderStepped:Connect(function()
	if progress then
		bar.Position = UDim2.fromScale(0, 0)
		bar.Size = UDim2.fromScale(progress, 1)
		percent.Text = `{math.floor(progress * 100)}%`
		return
	end
	local t = ((os.clock() - started) / SWEEP_SECONDS) % 1
	local eased = t * t * (3 - 2 * t)
	bar.Size = UDim2.fromScale(SWEEP_WIDTH, 1)
	bar.Position = UDim2.fromScale(-SWEEP_WIDTH + eased * (1 + SWEEP_WIDTH), 0)
end)

local function say(text: string)
	status.Text = text
end

if not game:IsLoaded() then
	game.Loaded:Wait()
end
-- Join time is the initial replication of everything that replicates: keep it small.
print(string.format("Loading: the game loaded after %.1f s", os.clock() - started))

say("Building the battlefield…")
-- One bar for both steps that never runs back: the server's build fills the first
-- BUILD_SHARE of it and the downloads the rest, and the bar keeps the furthest it has
-- shown.
local function advance(share: number)
	progress = math.max(progress or 0, math.clamp(share, 0, 1))
end
local function showBuild()
	local built = ReplicatedStorage:GetAttribute("BuildProgress")
	if type(built) == "number" then
		advance(built * BUILD_SHARE)
	end
end
showBuild()
local buildChanged = ReplicatedStorage:GetAttributeChangedSignal("BuildProgress"):Connect(showBuild)
while ReplicatedStorage:GetAttribute("WorldReady") ~= true do
	ReplicatedStorage:GetAttributeChangedSignal("WorldReady"):Wait()
end
buildChanged:Disconnect()
advance(BUILD_SHARE)
print(string.format("Loading: the server's world was ready after %.1f s", os.clock() - started))
local report = ReplicatedStorage:GetAttribute("BuildReport")
if type(report) == "string" then
	print(`Loading: the server's world was ready {report}`)
end

-- Wait for the arena's scenery container to replicate, so that the preload below finds
-- the whole arena on slow links too.
say("Loading the battlefield…")
local sceneryDeadline = os.clock() + SCENERY_WAIT_SECONDS
while os.clock() < sceneryDeadline do
	local arena = workspace:FindFirstChild("Arena")
	if arena and arena:FindFirstChild("Scenery") then
		break
	end
	task.wait(0.05)
end

-- What the first view shows: the arena (ground, scenery, cover and supply drops), the
-- tanks, the templates SceneryClones copies the trees and meadow from over the first
-- frames (fetched here at once rather than as each variant's first copy lands), the sky,
-- the HUD, and by id Battle Setup's tank pictures and the first shots' smoke and tread
-- prints, which the HUD and effects may not have asked for yet. Preloaded by name rather
-- than by waiting for ContentProvider's queue to drain, which held the view for a grace
-- and a settle period and for anything else that joined the queue meanwhile.
local FIRST_VIEW_IMAGES = { "previews_", "effects_" }

local function firstView(): { Instance }
	local list: { Instance } = { game:GetService("Lighting"), player:WaitForChild("PlayerGui") }
	for _, holder in
		{
			workspace:FindFirstChild("Arena"),
			workspace:FindFirstChild("Tanks"),
			ReplicatedStorage:FindFirstChild("SceneryClones"),
		}
	do
		table.insert(list, holder)
	end
	return list
end

local function firstViewImages(): { string }
	local ids = {}
	local shared = ReplicatedStorage:FindFirstChild("Shared")
	local module = shared and shared:FindFirstChild("ImageAssets")
	if not (module and module:IsA("ModuleScript")) then
		return ids
	end
	for name, image in require(module) :: { [string]: { id: number } } do
		for _, prefix in FIRST_VIEW_IMAGES do
			if string.sub(name, 1, #prefix) == prefix then
				table.insert(ids, `rbxassetid://{image.id}`)
			end
		end
	end
	return ids
end

-- The distinct assets under `roots`, for the bar: PreloadAsync reports each as it is
-- done but not how many there are.
local function assetCount(roots: { Instance }): number
	local seen: { [string]: boolean } = {}
	local count = 0
	local function add(id: string)
		if id ~= "" and not seen[id] then
			seen[id] = true
			count += 1
		end
	end
	for _, root in roots do
		for _, item in root:GetDescendants() do
			if item:IsA("MeshPart") then
				add(item.MeshId)
				add(item.TextureID)
			elseif item:IsA("Decal") then
				add(item.Texture)
			elseif item:IsA("ImageLabel") or item:IsA("ImageButton") then
				add(item.Image)
			end
		end
	end
	return count
end

local waitStarted = os.clock()
local roots = firstView()
local images = firstViewImages()
local expected = math.max(assetCount(roots) + #images, 1)
local wanted: { any } = table.clone(roots)
table.move(images, 1, #images, #wanted + 1, wanted)
local done = 0
local preloaded = false
task.spawn(function()
	pcall(ContentProvider.PreloadAsync, ContentProvider, wanted, function()
		done += 1
		-- Short of full until PreloadAsync returns: the count is an estimate of what it
		-- reports, and the last assets can take a moment after it.
		advance(BUILD_SHARE + (1 - BUILD_SHARE) * math.min(done / expected, 0.99))
	end)
	preloaded = true
end)
while not preloaded and os.clock() - waitStarted < PRELOAD_LIMIT do
	task.wait()
end
progress = 1
print(
	string.format(
		"Loading: the world showed after %.2f s of downloads (%d assets), %.2f s in all",
		os.clock() - waitStarted,
		done,
		os.clock() - started
	)
)

-- The sky fades over the game; the logo and the card go at once.
center.Visible = false
local fade = TweenService:Create(sky, TweenInfo.new(FADE_SECONDS), { BackgroundTransparency = 1 })
TweenService:Create(glow, TweenInfo.new(FADE_SECONDS), { GroupTransparency = 1 }):Play()
fade:Play()
fade.Completed:Wait()
sweep:Disconnect()
gui:Destroy()

-- The houses' collapse bodies wait in ReplicatedStorage.HouseBodies, whose meshes no
-- client fetches on its own (HouseCollapse.luau). Fetched now, behind the game, a
-- house's first blow shows them at once; a later round's houses join as they are
-- dressed.
local houseBodies = ReplicatedStorage:WaitForChild("HouseBodies", PRELOAD_LIMIT)
if houseBodies then
	local pending: { Instance } = {}
	local fetching = false
	local function fetch()
		fetching = true
		while #pending > 0 do
			local batch = pending
			pending = {}
			pcall(ContentProvider.PreloadAsync, ContentProvider, batch)
		end
		fetching = false
	end
	local function add(folder: Instance)
		table.insert(pending, folder)
		if not fetching then
			-- Deferred, so a batch of houses dressed together goes as one request.
			task.defer(fetch)
			fetching = true
		end
	end
	houseBodies.ChildAdded:Connect(add)
	for _, folder in houseBodies:GetChildren() do
		add(folder)
	end
end
