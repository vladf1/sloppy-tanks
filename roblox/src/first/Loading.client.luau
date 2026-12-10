--!strict
-- The loading view (index.html `#boot`): Battle Setup's dusk sky, the logo and a
-- status card, shown from the first frame and kept over the game until everything the
-- first round shows is in place, so no one sees the port's grey stand-ins while the
-- server builds the original's meshes. The server marks ReplicatedStorage's
-- `WorldReady` once the map, tank and pickup meshes are built and the round is set up
-- (Main.server.luau); the client then fetches every mesh and texture the arena and
-- the tanks use before the view fades.

local AssetService = game:GetService("AssetService")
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
-- Once WorldReady and Arena.Scenery have replicated, queued asset downloads join
-- ContentProvider's queue within the grace; once drained (or already cached on warm
-- visits), settle briefly and enter.
local SETTLED_SECONDS = 0.25
local QUEUE_GRACE_SECONDS = 0.75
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

-- The logo (`.boot-brand`): its layout box, BOOT_LOGO_SCALE times Battle Setup's
-- (VectorArt `LOGO_BOX`: TANKS's width in Impact by two 0.82 lines of 44 and 67 px),
-- over the card (`.boot-card`, 58 px) across the page's 34 px gap.
local LOGO_SCALE = 44 / 27
local LOGO_BOX = Vector2.new(104.36, 55.76) * LOGO_SCALE
local CARD_HEIGHT = 58
local BRAND_GAP = 34
local center = create("Frame", {
	AnchorPoint = Vector2.new(0.5, 0.5),
	BackgroundTransparency = 1,
	Position = UDim2.fromScale(0.5, 0.5),
	Size = UDim2.fromOffset(380, LOGO_BOX.Y + BRAND_GAP + CARD_HEIGHT),
	ZIndex = 2,
	Parent = gui,
})
local brand = create("Frame", {
	AnchorPoint = Vector2.new(0.5, 0),
	BackgroundTransparency = 1,
	Position = UDim2.fromScale(0.5, 0),
	Size = UDim2.fromOffset(LOGO_BOX.X, LOGO_BOX.Y),
	Parent = center,
})
-- Until the shared modules replicate, a stand-in in Roblox's Oswald, tilted, each word
-- on its drop; then the original's logo in Anton's outlines (VectorArt `bootLogo`).
local standIn = create("Frame", {
	BackgroundTransparency = 1,
	Rotation = -4,
	Size = UDim2.fromScale(1, 1),
	Parent = brand,
})
for _, word in
	{
		{ "SLOPPY", 44, 0, Color3.new(1, 1, 1), hex(0x0b1a30) },
		{ "TANKS", 67, 44 * 0.82, GOLD, hex(0x7a4a0a) },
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
			Parent = standIn,
		})
	end
end
task.spawn(function()
	local VectorArt = require(
		ReplicatedStorage:WaitForChild("Shared"):WaitForChild("VectorArt") :: ModuleScript
	) :: any
	local view = VectorArt.LOGO_VIEW
	local ok, problem = pcall(function()
		-- A layer a frame, so the bar keeps sweeping.
		local image = VectorArt.rasterize(VectorArt.SOURCES.bootLogo, task.wait)
		local size = Vector2.new(image.width, image.height)
		local editable = AssetService:CreateEditableImage({ Size = size })
		if not editable then
			error("no room for an EditableImage")
		end
		editable:WritePixelsBuffer(Vector2.zero, size, image.pixels)
		if not brand.Parent then
			return
		end
		create("ImageLabel", {
			BackgroundTransparency = 1,
			ImageContent = Content.fromObject(editable),
			Position = UDim2.fromOffset(view[1] * LOGO_SCALE, view[2] * LOGO_SCALE),
			Size = UDim2.fromOffset(view[3] * LOGO_SCALE, view[4] * LOGO_SCALE),
			Parent = brand,
		})
		standIn:Destroy()
	end)
	if not ok then
		warn("Loading: the logo stays a stand-in: " .. tostring(problem))
	end
end)

-- The card (`.boot-card`): a status line with its dot and the sweeping bar.
local card = create("Frame", {
	AnchorPoint = Vector2.new(0.5, 1),
	BackgroundColor3 = hex(0x0b1d36),
	BackgroundTransparency = 0.1,
	Position = UDim2.fromScale(0.5, 1),
	Size = UDim2.fromOffset(380, CARD_HEIGHT),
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
	Size = UDim2.new(1, -48, 0, 20),
	Text = "Loading game…",
	TextColor3 = GOLD,
	TextSize = 12,
	TextXAlignment = Enum.TextXAlignment.Left,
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
-- BUILD_SHARE of it and the downloads the rest. A step's own share can fall when more
-- work joins it (another batch of requests reaching the queue), so the bar keeps the
-- furthest it has shown.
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

-- Wait for the arena's scenery container to replicate before starting the download
-- grace so cold joins on slow links never fade in before mesh requests join the queue.
say("Loading the battlefield…")
local sceneryDeadline = os.clock() + SCENERY_WAIT_SECONDS
while os.clock() < sceneryDeadline do
	local arena = workspace:FindFirstChild("Arena")
	if arena and arena:FindFirstChild("Scenery") then
		break
	end
	task.wait(0.05)
end
local waitStarted = os.clock()
local served = 0
local lastQueued = 0
local emptySince: number? = nil
while os.clock() - waitStarted < PRELOAD_LIMIT do
	task.wait()
	local queued = ContentProvider.RequestQueueSize
	served += math.max(lastQueued - queued, 0)
	lastQueued = queued
	if served + queued > 0 then
		advance(BUILD_SHARE + (1 - BUILD_SHARE) * served / (served + queued))
	end
	if queued > 0 then
		emptySince = nil
	elseif served > 0 or os.clock() - waitStarted >= QUEUE_GRACE_SECONDS then
		emptySince = emptySince or os.clock()
		if os.clock() - (emptySince :: number) >= SETTLED_SECONDS then
			break
		end
	end
end
progress = 1
print(
	string.format("Loading: the world showed after %.1f s of downloads", os.clock() - waitStarted)
)

-- The sky fades over the game; the logo and the card go at once.
center.Visible = false
local fade = TweenService:Create(sky, TweenInfo.new(FADE_SECONDS), { BackgroundTransparency = 1 })
TweenService:Create(glow, TweenInfo.new(FADE_SECONDS), { GroupTransparency = 1 }):Play()
fade:Play()
fade.Completed:Wait()
sweep:Disconnect()
gui:Destroy()
