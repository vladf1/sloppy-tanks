--!strict
-- Stats for nerds (crates/desktop/src/ui/nerd_stats.rs): the corner link "nerd stats"
-- while a battle is on, and the panel it or N opens, both only while the debug tools are
-- on. The panel stands in the bottom-right corner: "Stats for Nerds" and the X over
-- folding sections of rows (NerdRows.luau writes them), each row's meaning on hover.
-- Clicking the title or the X closes it, as N does. Rows refresh twice a second while
-- it is open; the frame averages run all along so they are settled when it opens.
--
-- The debug tools have no switch in this port's Settings (extra levels are the server's
-- `ExtraLevels`): they are on in Studio and on a server with `ExtraLevels`, unless
-- `HudNerds.debugTools` says otherwise. The panel draws in a screen of its own, unscaled
-- by the HUD's big-screen zoom, as the original draws it outside the HUD's layers.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Stats = game:GetService("Stats")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local NerdRows = require(Shared:WaitForChild("NerdRows"))

local Controls = require(script.Parent.Controls)
local HudKit = require(script.Parent.HudKit)
local Parts = require(script.Parent.HudSetupParts)

local create = HudKit.create
local hex = HudKit.hex
local player = Players.LocalPlayer

local HudNerds = {}
-- Whether the debug tools are on; nil decides by Studio, the place's owner and `ExtraLevels`.
HudNerds.debugTools = nil :: boolean?
-- Settings' Graphics choice ("auto", "high"...), where Settings reports it.
HudNerds.graphicsSetting = nil :: (() -> string)?

-- The panel (nerd_stats.rs): 32 columns of row type plus 24 pixels wide, its rows,
-- section heads, the gap between sections, the header and the padding round the rows.
local PANEL_COLUMNS = 32
local PANEL_EXTRA_WIDTH = 24
local ROW_HEIGHT = 16.5
local SECTION_HEAD = 20.8
local SECTION_GAP = 6
local HEADER_HEIGHT = 37
local PANEL_PADDING = 7
local PANEL_RADIUS = 12
-- The panel's distance from the screen's right and bottom edges, and the room it leaves
-- a narrow or short screen.
local PANEL_RIGHT = 8
local PANEL_BOTTOM = 5
local SCREEN_MARGIN_X = 16
local SCREEN_MARGIN_Y = 24
-- The title's place and size, the close target's side and its hover's radius.
local TITLE_LEFT = 13
local TITLE_TOP = 12
local TITLE_SIZE = 20
local CLOSE_SIZE = 44
local CLOSE_GLYPH_SIZE = 24
local CLOSE_HOVER_RADIUS = 6
-- Row type: the page has no monospace face, so its UI face at 11 px; values start one
-- digit past the widest label. Section heads: bold 10.5 px tracked 1.5, after the arrow.
local ROW_TYPE = 11
local ROW_INSET = 5
local HEAD_TYPE = 10.5
local HEAD_TRACKING = 1.5
local HEAD_TEXT_LEFT = 18
-- The arrows round their tip's x: open points down (7 × 5.5, a quarter pixel low),
-- folded points right (5 × 7, its point 3 px past the tip).
local ARROW_TIP = 9
local OPEN_ARROW = Vector2.new(7, 5.5)
local OPEN_ARROW_DROP = 0.25
local FOLDED_ARROW = Vector2.new(5, 7)
local FOLDED_ARROW_BACK = 2
-- The corner link (`link`): 12 px type held 13 px from the right and 10 from the foot,
-- its target 5 px larger all round (10 for a finger).
local LINK_TEXT = "nerd stats"
local LINK_TYPE = 12
local LINK_RIGHT = 13
local LINK_BOTTOM = 10
local LINK_PAD = 5
local LINK_TOUCH_PAD = 10
local LINK_ALPHA = 0.65
local LINK_HOVER_ALPHA = 0.9
-- Hover hints as egui draws tooltips: the body type, its margin and corner, and the
-- widest a hint runs before it wraps (`tooltip_width`), set off from the pointer.
local HINT_TYPE = 13
local HINT_MARGIN = 6
local HINT_RADIUS = 6
local HINT_MAX_WIDTH = 500
local HINT_OFFSET = Vector2.new(12, 18)
local HINT_SCREEN_MARGIN = 8
-- Draws over the HUD (DisplayOrder 1) and its menus, as the original's foreground area.
local DISPLAY_ORDER = 10
-- Within its screen: the link and the panel under the hint.
local PANEL_Z = 2
local HINT_Z = 3
-- The arena's composition is counted by walking it, so less often than the rows refresh.
local SCAN_SECONDS = 2
local MILLISECONDS = 1000

local PANEL_FILL_TOP = hex(0x11264a)
local PANEL_FILL_BOTTOM = hex(0x08142a)
local PANEL_EDGE = hex(0x9fd0ff)
local ROW_COLOR = hex(0xe6eef8)
local CLOSE_COLOR = hex(0xeeeeee)
local HINT_FILL = hex(0x102240)
local HINT_FILL_ALPHA = 0xf2 / 255

type RowView = { label: TextLabel, value: TextLabel, hint: string }
type SectionView = {
	title: string,
	head: TextButton,
	body: Frame,
	rows: { RowView },
	setOpen: (boolean) -> (),
}

local gui: ScreenGui
local link: TextButton
local linkText: TextLabel
local hint: Frame
local hintText: TextLabel
local panel: TextButton? = nil
local panelWidth = 0
local scroller: ScrollingFrame
local sectionViews: { SectionView } = {}
local building = false
local visible = false
local folded: { [string]: boolean } = table.clone(NerdRows.FOLDED)

-- The frame averages (frame_clock.rs `FrameTimes`), and the game's own update time.
local averageFrameSeconds: number? = nil
local averageUpdateMs: number? = nil
-- Server messages received, the previous refresh's count and when it ran, and the shots
-- in flight by id with when each left.
local eventsReceived = 0
local sampledEvents: number? = nil
local sampledAt = 0
local flights: { [any]: number } = {}
local SHOT_GRACE = 1
-- The last walk of the arena, and when it ran.
type ArenaCounts = { parts: number, meshParts: number, emitters: number }
local arenaCounts: ArenaCounts? = nil
local scannedAt = -math.huge
local refreshedAt = -math.huge

-- Readings ------------------------------------------------------------------------------

-- A Stats property, or nil where Roblox refuses it to scripts.
local function stat(name: string): number?
	local ok, value = pcall(function()
		return (Stats :: any)[name]
	end)
	return if ok and type(value) == "number" then value else nil
end

-- A frame timing Roblox gives in seconds, in milliseconds.
local function statMs(name: string): number?
	local seconds = stat(name)
	return if seconds then seconds * MILLISECONDS else nil
end

-- Memory under the developer memory tags named, in megabytes.
local function memoryOf(...: string): number?
	local total: number? = nil
	for _, tag in { ... } do
		local ok, megabytes = pcall(function()
			return Stats:GetMemoryUsageMbForTag((Enum.DeveloperMemoryTag :: any)[tag])
		end)
		if ok and type(megabytes) == "number" then
			total = (total or 0) + megabytes
		end
	end
	return total
end

-- Roblox's graphics quality: "Automatic" or "Level 7".
local function qualityLevel(): string?
	local ok, level = pcall(function()
		return UserSettings().GameSettings.SavedQualityLevel
	end)
	if not ok or typeof(level) ~= "EnumItem" then
		return nil
	end
	local number = string.match(level.Name, "%d+")
	return if number then "Level " .. number else level.Name
end

local function capitalized(word: string?): string?
	if word == nil or word == "" then
		return nil
	end
	return string.upper(string.sub(word, 1, 1)) .. string.sub(word, 2)
end

local function countArena(arena: Instance?): ArenaCounts
	local counts = { parts = 0, meshParts = 0, emitters = 0 }
	local function walk(root: Instance?, countParts: boolean)
		if root == nil then
			return
		end
		for _, descendant in root:GetDescendants() do
			if descendant:IsA("ParticleEmitter") then
				counts.emitters += 1
			elseif countParts and descendant:IsA("BasePart") then
				counts.parts += 1
				if descendant:IsA("MeshPart") then
					counts.meshParts += 1
				end
			end
		end
	end
	walk(arena, true)
	walk(workspace:FindFirstChild("Tanks"), false)
	walk(workspace:FindFirstChild("Effects"), false)
	return counts
end

-- Whether a supply drop shows: hidden drops turn every part but their stand-ins clear.
local function pickupReady(model: Instance): boolean
	for _, child in model:GetDescendants() do
		if
			child:IsA("BasePart")
			and not child:GetAttribute("StandIn")
			and child.Transparency < 1
		then
			return true
		end
	end
	return false
end

local function readBattle(readings: NerdRows.Readings)
	local match = ReplicatedStorage:FindFirstChild("Match")
	if match then
		readings.mapName = match:GetAttribute("MapName")
		readings.phase = capitalized(match:GetAttribute("Phase"))
		readings.timeLeft = match:GetAttribute("TimeLeft")
	end
	local tanks = workspace:FindFirstChild("Tanks")
	if tanks then
		local all, alive, players, bots = 0, 0, 0, 0
		for _, model in tanks:GetChildren() do
			if not model:IsA("Model") then
				continue
			end
			all += 1
			if not model:GetAttribute("Wreck") then
				alive += 1
				if model:GetAttribute("IsBot") then
					bots += 1
				else
					players += 1
				end
			end
		end
		readings.tanks, readings.tanksAlive = all, alive
		readings.players, readings.bots = players, bots
	end
	local arena = workspace:FindFirstChild("Arena")
	if arena then
		local mines, pickups, ready = 0, 0, 0
		for _, child in arena:GetChildren() do
			if child.Name == "Mine" then
				mines += 1
			elseif string.sub(child.Name, 1, 7) == "Supply_" then
				pickups += 1
				if pickupReady(child) then
					ready += 1
				end
			end
		end
		readings.mines, readings.pickups, readings.pickupsReady = mines, pickups, ready
		local debris = arena:FindFirstChild("Debris")
		readings.debris = if debris then #debris:GetChildren() else 0
		local cover = arena:FindFirstChild("Cover")
		if cover then
			local dressed = 0
			local models = cover:GetChildren()
			for _, model in models do
				if model:GetAttribute("Dressed") then
					dressed += 1
				end
			end
			readings.cover, readings.dressedCover = #models, dressed
		end
	end
	local effects = workspace:FindFirstChild("Effects")
	readings.effects = if effects then #effects:GetChildren() else nil
	local count = 0
	for _ in flights do
		count += 1
	end
	readings.shots = count
end

local function readServer(readings: NerdRows.Readings)
	local server = ReplicatedStorage:FindFirstChild(NerdRows.SERVER_FOLDER)
	if not server then
		return
	end
	local names = NerdRows.SERVER
	readings.serverHeartbeatRate = server:GetAttribute(names.heartbeatRate)
	readings.serverStepMs = server:GetAttribute(names.stepMs)
	readings.serverFrameMs = server:GetAttribute(names.frameMs)
	readings.serverPhysicsMs = server:GetAttribute(names.physicsMs)
	readings.serverMemoryMb = server:GetAttribute(names.memoryMb)
	readings.serverPrimitives = server:GetAttribute(names.primitives)
	readings.serverMoving = server:GetAttribute(names.moving)
	readings.serverContacts = server:GetAttribute(names.contacts)
end

local function read(now: number): NerdRows.Readings
	local readings: NerdRows.Readings = {}
	if averageFrameSeconds and averageFrameSeconds > 0 then
		readings.fps = 1 / averageFrameSeconds
	end
	readings.updateMs = averageUpdateMs
	readings.renderCpuMs = statMs("RenderCPUFrameTime")
	readings.gpuMs = statMs("RenderGPUFrameTime")

	local ok, ping = pcall(function()
		return player:GetNetworkPing()
	end)
	readings.pingMs = if ok and type(ping) == "number" then ping * MILLISECONDS else nil
	readings.eventsReceived = eventsReceived
	if sampledEvents and now > sampledAt then
		readings.eventRate = (eventsReceived - sampledEvents) / (now - sampledAt)
	end
	sampledEvents, sampledAt = eventsReceived, now
	readings.receiveKbps = stat("DataReceiveKbps")
	readings.sendKbps = stat("DataSendKbps")
	readings.physicsReceiveKbps = stat("PhysicsReceiveKbps")
	readings.physicsSendKbps = stat("PhysicsSendKbps")
	readings.serverUptime = workspace.DistributedGameTime
	readServer(readings)

	readings.clientPrimitives = stat("PrimitivesCount")
	readings.clientMoving = stat("MovingPrimitivesCount")

	readings.qualityLevel = qualityLevel()
	if HudNerds.graphicsSetting then
		readings.graphicsSetting = capitalized(HudNerds.graphicsSetting())
	end
	readings.drawCalls = stat("SceneDrawcallCount")
	readings.triangles = stat("SceneTriangleCount")
	readings.shadowDrawCalls = stat("ShadowsDrawcallCount")
	readings.shadowTriangles = stat("ShadowsTriangleCount")
	local ui2d, ui3d = stat("UI2DDrawcallCount"), stat("UI3DDrawcallCount")
	readings.uiDrawCalls = if ui2d and ui3d then ui2d + ui3d else nil
	readings.instances = stat("InstanceCount")
	if now - scannedAt >= SCAN_SECONDS then
		scannedAt = now
		arenaCounts = countArena(workspace:FindFirstChild("Arena"))
	end
	local counts = arenaCounts
	if counts then
		readings.arenaParts = counts.parts
		readings.meshParts = counts.meshParts
		readings.emitters = counts.emitters
	end
	local totalOk, total = pcall(function()
		return Stats:GetTotalMemoryUsageMb()
	end)
	readings.memoryMb = if totalOk then total else nil
	readings.memoryLuaMb = memoryOf("LuaHeap")
	readings.memoryInstancesMb = memoryOf("Instances")
	readings.memoryTexturesMb = memoryOf("GraphicsTexture")
	readings.memoryMeshesMb = memoryOf("GraphicsMeshParts")
	readings.memoryPhysicsMb = memoryOf("PhysicsParts", "PhysicsCollision")
	readings.memorySoundsMb = memoryOf("Sounds", "StreamingSounds")

	readBattle(readings)

	readings.screen = gui.AbsoluteSize
	readings.placeVersion = game.PlaceVersion
	readings.touch = Controls.touchEnabled()
	return readings
end

-- Server messages: every one counts, and the shots' launches and ends keep the count
-- of rounds in flight. A round whose end never arrives leaves after its lifetime.
local function listen(remote: Instance)
	if not remote:IsA("RemoteEvent") and not remote:IsA("UnreliableRemoteEvent") then
		return
	end
	local name = remote.Name
	local received = (remote :: any).OnClientEvent :: RBXScriptSignal
	received:Connect(function(payload: any)
		eventsReceived += 1
		if type(payload) ~= "table" or payload.id == nil then
			return
		end
		if name == "Shot" then
			flights[payload.id] = os.clock()
		elseif name == "ShotEnd" then
			flights[payload.id] = nil
		end
	end)
end

local function dropLostShots(now: number)
	local lifetime = Config.Combat.projectileLifetime + SHOT_GRACE
	for id, launched in flights do
		if now - launched > lifetime then
			flights[id] = nil
		end
	end
end

-- Hints ---------------------------------------------------------------------------------

local hintToken = 0

local function placeHint()
	local pointer = UserInputService:GetMouseLocation()
	local screen = gui.AbsoluteSize
	local size = hint.AbsoluteSize
	local x = math.min(pointer.X + HINT_OFFSET.X, screen.X - size.X - HINT_SCREEN_MARGIN)
	local y = pointer.Y + HINT_OFFSET.Y
	if y + size.Y > screen.Y - HINT_SCREEN_MARGIN then
		-- No room under the pointer: over it instead.
		y = pointer.Y - HINT_OFFSET.Y - size.Y
	end
	hint.Position = UDim2.fromOffset(math.max(HINT_SCREEN_MARGIN, x), math.max(0, y))
end

-- Shows `text` by the pointer while `target` is under it.
local function hoverHint(target: GuiObject, text: () -> string)
	target.MouseEnter:Connect(function()
		hintToken += 1
		local token = hintToken
		local words = text()
		local width = HudKit.textWidth(words, HudKit.REGULAR, HINT_TYPE)
		if token ~= hintToken then
			return
		end
		hintText.Text = words
		hintText.Size = UDim2.fromOffset(math.min(math.ceil(width) + 1, HINT_MAX_WIDTH), 0)
		hint.Visible = true
		placeHint()
	end)
	target.MouseMoved:Connect(function()
		if hint.Visible then
			placeHint()
		end
	end)
	target.MouseLeave:Connect(function()
		hintToken += 1
		hint.Visible = false
	end)
end

local function buildHint()
	hint = create("Frame", {
		Name = "Hint",
		AutomaticSize = Enum.AutomaticSize.XY,
		BackgroundColor3 = HINT_FILL,
		BackgroundTransparency = 1 - HINT_FILL_ALPHA,
		Visible = false,
		ZIndex = HINT_Z,
		Parent = gui,
	}, {
		HudKit.corner(HINT_RADIUS),
		HudKit.stroke(HudKit.PLATE_EDGE, 1, HudKit.PLATE_EDGE_TRANSPARENCY),
		create("UIPadding", {
			PaddingLeft = UDim.new(0, HINT_MARGIN),
			PaddingRight = UDim.new(0, HINT_MARGIN),
			PaddingTop = UDim.new(0, HINT_MARGIN),
			PaddingBottom = UDim.new(0, HINT_MARGIN),
		}),
	})
	hintText = HudKit.label({
		AutomaticSize = Enum.AutomaticSize.Y,
		FontFace = HudKit.REGULAR,
		TextSize = HINT_TYPE,
		TextColor3 = HudKit.TEXT,
		TextWrapped = true,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		Parent = hint,
	})
end

-- The panel -----------------------------------------------------------------------------

-- A triangle within a `size` box from two right triangles side by side (or stacked),
-- each a half-plane in its own clip (HudKit.halfPlane fills right of its line).
local function arrow(parent: Instance, open: boolean, color: Color3): (Frame, { Frame })
	local size = if open then OPEN_ARROW else FOLDED_ARROW
	local holder = create("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(size.X, size.Y),
		Parent = parent,
	})
	local pieces: { Frame } = {}
	if open then
		-- Wide along the top, its point at the foot's middle.
		local half = size.X / 2
		local left = HudKit.clip(holder, 0, 0, half, size.Y)
		table.insert(
			pieces,
			HudKit.halfPlane(left, Vector2.new(half, size.Y), Vector2.new(0, 0), color)
		)
		local right = HudKit.clip(holder, half, 0, half, size.Y)
		table.insert(
			pieces,
			HudKit.halfPlane(right, Vector2.new(half, 0), Vector2.new(0, size.Y), color)
		)
	else
		-- Tall along the left, its point at the right's middle.
		local half = size.Y / 2
		local top = HudKit.clip(holder, 0, 0, size.X, half)
		table.insert(
			pieces,
			HudKit.halfPlane(top, Vector2.new(0, 0), Vector2.new(size.X, half), color)
		)
		local bottom = HudKit.clip(holder, 0, half, size.X, half)
		table.insert(
			pieces,
			HudKit.halfPlane(bottom, Vector2.new(size.X, 0), Vector2.new(0, half), color)
		)
	end
	return holder, pieces
end

local function sectionHeight(view: SectionView): number
	return SECTION_HEAD + if folded[view.title] then 0 else #view.rows * ROW_HEIGHT
end

-- Stacks the sections, sizes the panel to them (as far as the screen allows) and the
-- scrolling body to what is left under the header.
local function layoutPanel()
	local frame = panel
	if not frame then
		return
	end
	local y = 0
	for index, view in sectionViews do
		if index > 1 then
			y += SECTION_GAP
		end
		view.head.Position = UDim2.fromOffset(0, y)
		view.body.Position = UDim2.fromOffset(0, y + SECTION_HEAD)
		view.body.Visible = not folded[view.title]
		y += sectionHeight(view)
	end
	local screen = gui.AbsoluteSize
	local height = math.min(HEADER_HEIGHT + y + PANEL_PADDING, screen.Y - SCREEN_MARGIN_Y)
	local width = math.min(panelWidth, screen.X - SCREEN_MARGIN_X)
	frame.Size = UDim2.fromOffset(width, height)
	scroller.CanvasSize = UDim2.fromOffset(0, y)
end

local function buildSection(
	section: NerdRows.Section,
	parent: Instance,
	width: number,
	valueColumn: number
): SectionView
	local head = create("TextButton", {
		Name = section.title,
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, SECTION_HEAD),
		Text = "",
		Parent = parent,
	})
	local openArrow, openPieces = arrow(head, true, HudKit.TEXT_LABEL)
	openArrow.AnchorPoint = Vector2.new(0, 0.5)
	openArrow.Position = UDim2.new(0, ARROW_TIP - OPEN_ARROW.X / 2, 0.5, OPEN_ARROW_DROP)
	local foldedArrow, foldedPieces = arrow(head, false, HudKit.TEXT_LABEL)
	foldedArrow.AnchorPoint = Vector2.new(0, 0.5)
	foldedArrow.Position = UDim2.new(0, ARROW_TIP - FOLDED_ARROW_BACK, 0.5, 0)
	local letters, setLetters =
		Parts.letters(head, HudKit.BOLD, HEAD_TYPE, HudKit.TEXT_LABEL, HEAD_TRACKING, SECTION_HEAD)
	letters.Position = UDim2.fromOffset(HEAD_TEXT_LEFT, 0)
	setLetters(string.upper(section.title))

	local body = create("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, #section.rows * ROW_HEIGHT),
		Parent = parent,
	})
	local rows: { RowView } = {}
	for index, entry in section.rows do
		local line = create("Frame", {
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(0, (index - 1) * ROW_HEIGHT),
			Size = UDim2.new(1, 0, 0, ROW_HEIGHT),
			Parent = body,
		})
		local function cell(x: number, words: string, cellWidth: number): TextLabel
			return HudKit.label({
				FontFace = HudKit.REGULAR,
				TextSize = ROW_TYPE,
				TextColor3 = ROW_COLOR,
				Text = words,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextTruncate = Enum.TextTruncate.AtEnd,
				Position = UDim2.fromOffset(x, 0),
				Size = UDim2.new(0, cellWidth, 1, 0),
				Parent = line,
			})
		end
		local valueLeft = ROW_INSET + valueColumn
		local view: RowView = {
			label = cell(ROW_INSET, entry.label, valueColumn),
			value = cell(valueLeft, entry.value, math.max(0, width - valueLeft)),
			hint = entry.hint,
		}
		rows[index] = view
		hoverHint(line, function()
			return view.hint
		end)
	end

	local hovered = false
	local function paint()
		local color = if hovered then HudKit.WHITE else HudKit.TEXT_LABEL
		for _, piece in openPieces do
			piece.BackgroundColor3 = color
		end
		for _, piece in foldedPieces do
			piece.BackgroundColor3 = color
		end
		for _, child in letters:GetChildren() do
			if child:IsA("TextLabel") then
				child.TextColor3 = color
			end
		end
	end
	local view: SectionView = {
		title = section.title,
		head = head,
		body = body,
		rows = rows,
		setOpen = function(open: boolean)
			openArrow.Visible = open
			foldedArrow.Visible = not open
		end,
	}
	view.setOpen(not folded[section.title])
	head.MouseEnter:Connect(function()
		hovered = true
		paint()
	end)
	head.MouseLeave:Connect(function()
		hovered = false
		paint()
	end)
	head.Activated:Connect(function()
		folded[section.title] = not folded[section.title]
		view.setOpen(not folded[section.title])
		layoutPanel()
	end)
	return view
end

local function updateRows(sections: { NerdRows.Section })
	for sectionIndex, section in sections do
		local view = sectionViews[sectionIndex]
		if not view then
			continue
		end
		for rowIndex, entry in section.rows do
			local row = view.rows[rowIndex]
			if row then
				if row.value.Text ~= entry.value then
					row.value.Text = entry.value
				end
				row.hint = entry.hint
			end
		end
	end
end

-- Builds the panel from the rows as they read now; measures its type, so it yields.
local function buildPanel()
	local sections = NerdRows.sections(read(os.clock()))
	local digit = HudKit.textWidth("0", HudKit.REGULAR, ROW_TYPE)
	local fullWidth = PANEL_COLUMNS * digit + PANEL_EXTRA_WIDTH
	-- Values start one digit past the widest label, measured, as the original does.
	local widest = 0
	for _, section in sections do
		for _, entry in section.rows do
			widest = math.max(widest, HudKit.textWidth(entry.label, HudKit.REGULAR, ROW_TYPE))
		end
	end
	local valueColumn = widest + digit

	local frame = create("TextButton", {
		Name = "StatsForNerds",
		AnchorPoint = Vector2.new(1, 1),
		AutoButtonColor = false,
		BackgroundColor3 = HudKit.WHITE,
		Position = UDim2.new(1, -PANEL_RIGHT, 1, -PANEL_BOTTOM),
		Size = UDim2.fromOffset(fullWidth, HEADER_HEIGHT),
		Text = "",
		Visible = false,
		-- Under the hover hints, which show over every part of it.
		ZIndex = PANEL_Z,
		Parent = gui,
	}, {
		HudKit.corner(PANEL_RADIUS),
		HudKit.vgradient(
			{ { 0, PANEL_FILL_TOP }, { 1, PANEL_FILL_BOTTOM } },
			{ { 0, 0.94 }, { 1, 0.95 } }
		),
		HudKit.stroke(PANEL_EDGE, 1, 0.85),
	})
	panelWidth = fullWidth

	HudKit.label({
		FontFace = HudKit.DISPLAY,
		TextSize = TITLE_SIZE,
		TextColor3 = HudKit.WHITE,
		Text = "Stats for Nerds",
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		Position = UDim2.fromOffset(TITLE_LEFT, TITLE_TOP),
		Size = UDim2.new(1, -TITLE_LEFT - CLOSE_SIZE, 0, TITLE_SIZE * 1.3),
		Parent = frame,
	})
	-- The header closes the panel, the X's full 44 px target too.
	local header = create("TextButton", {
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		Size = UDim2.new(1, -CLOSE_SIZE, 0, HEADER_HEIGHT),
		Text = "",
		Parent = frame,
	})
	header.Activated:Connect(function()
		HudNerds.setVisible(false)
	end)
	local close = create("TextButton", {
		AnchorPoint = Vector2.new(1, 0),
		AutoButtonColor = false,
		BackgroundColor3 = HudKit.WHITE,
		BackgroundTransparency = 1,
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.fromOffset(CLOSE_SIZE, CLOSE_SIZE),
		Text = "",
		Parent = frame,
	}, { HudKit.corner(CLOSE_HOVER_RADIUS) })
	HudKit.label({
		FontFace = HudKit.REGULAR,
		TextSize = CLOSE_GLYPH_SIZE,
		TextColor3 = CLOSE_COLOR,
		Text = "×",
		Size = UDim2.fromScale(1, 1),
		Parent = close,
	})
	close.MouseEnter:Connect(function()
		close.BackgroundTransparency = 0.88
	end)
	close.MouseLeave:Connect(function()
		close.BackgroundTransparency = 1
	end)
	close.Activated:Connect(function()
		HudNerds.setVisible(false)
	end)
	hoverHint(close, function()
		return "Hide (N)"
	end)

	scroller = create("ScrollingFrame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(PANEL_PADDING, HEADER_HEIGHT),
		Size = UDim2.new(1, -2 * PANEL_PADDING, 1, -HEADER_HEIGHT - PANEL_PADDING),
		CanvasSize = UDim2.new(),
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ScrollBarThickness = 4,
		ScrollBarImageColor3 = HudKit.WHITE,
		ScrollBarImageTransparency = 0.7,
		VerticalScrollBarInset = Enum.ScrollBarInset.ScrollBar,
		Parent = frame,
	})
	local bodyWidth = fullWidth - 2 * PANEL_PADDING
	for index, section in sections do
		sectionViews[index] = buildSection(section, scroller, bodyWidth, valueColumn)
	end
	panel = frame
	layoutPanel()
end

-- Showing and refreshing ----------------------------------------------------------------

local function debugToolsOn(): boolean
	if HudNerds.debugTools ~= nil then
		return HudNerds.debugTools :: boolean
	end
	-- Roblox has no `?debug` page switch, so the place's owner stands in for the developer.
	local owner = game.CreatorType == Enum.CreatorType.User
		and Players.LocalPlayer.UserId == game.CreatorId
	return RunService:IsStudio() or owner or workspace:GetAttribute("ExtraLevels") == true
end

-- A battle is on for this player: their tank is on the field, alive or a wreck.
local function inRound(): boolean
	local match = ReplicatedStorage:FindFirstChild("Match")
	if match and match:GetAttribute("Phase") ~= "playing" then
		return false
	end
	local tanks = workspace:FindFirstChild("Tanks")
	if not tanks then
		return false
	end
	for _, model in tanks:GetChildren() do
		if model:GetAttribute("OwnerUserId") == player.UserId then
			return true
		end
	end
	return false
end

local function refresh(now: number)
	refreshedAt = now
	dropLostShots(now)
	local on = debugToolsOn()
	if visible and not on then
		HudNerds.setVisible(false)
	end
	-- A thumb on the fire stick would open this link on small screens.
	link.Visible = on and not visible and not Controls.phone(gui.AbsoluteSize) and inRound()
	if visible and panel then
		updateRows(NerdRows.sections(read(now)))
		layoutPanel()
	end
end

function HudNerds.isVisible(): boolean
	return visible
end

function HudNerds.setVisible(on: boolean)
	if on and not debugToolsOn() then
		return
	end
	visible = on
	-- The link's or the X's hint goes with what it named.
	hintToken += 1
	hint.Visible = false
	if on and not panel then
		if building then
			return
		end
		-- Building measures type, which yields: the panel shows once it is built, if
		-- still wanted.
		building = true
		task.spawn(function()
			buildPanel()
			building = false
			if panel then
				panel.Visible = visible
			end
			refresh(os.clock())
		end)
		link.Visible = false
		return
	end
	if panel then
		panel.Visible = on
	end
	refresh(os.clock())
end

function HudNerds.toggle()
	HudNerds.setVisible(not visible)
end

-- Main.client's per-frame update reports its time here (os.clock() seconds), for the
-- Update CPU row.
function HudNerds.recordUpdate(seconds: number)
	averageUpdateMs = NerdRows.average(averageUpdateMs, seconds * MILLISECONDS)
end

local function buildLink()
	local pad = if Controls.touchEnabled() then LINK_TOUCH_PAD else LINK_PAD
	link = create("TextButton", {
		Name = "NerdStatsLink",
		AnchorPoint = Vector2.new(1, 1),
		AutoButtonColor = false,
		AutomaticSize = Enum.AutomaticSize.XY,
		BackgroundTransparency = 1,
		Position = UDim2.new(1, -LINK_RIGHT + pad, 1, -LINK_BOTTOM + pad),
		Size = UDim2.new(),
		Text = "",
		Visible = false,
		Parent = gui,
	}, {
		create("UIPadding", {
			PaddingLeft = UDim.new(0, pad),
			PaddingRight = UDim.new(0, pad),
			PaddingTop = UDim.new(0, pad),
			PaddingBottom = UDim.new(0, pad),
		}),
	})
	linkText = HudKit.shadowed({
		AutomaticSize = Enum.AutomaticSize.X,
		FontFace = HudKit.REGULAR,
		TextSize = LINK_TYPE,
		TextColor3 = HudKit.WHITE,
		TextTransparency = 1 - LINK_ALPHA,
		Text = LINK_TEXT,
		Size = UDim2.fromOffset(0, LINK_TYPE + 2),
		Parent = link,
	})
	link.MouseEnter:Connect(function()
		linkText.TextTransparency = 1 - LINK_HOVER_ALPHA
	end)
	link.MouseLeave:Connect(function()
		linkText.TextTransparency = 1 - LINK_ALPHA
	end)
	link.Activated:Connect(function()
		HudNerds.setVisible(true)
	end)
	hoverHint(link, function()
		return "Stats for Nerds (N)"
	end)
end

function HudNerds.init()
	gui = create("ScreenGui", {
		Name = "SloppyTanksNerds",
		DisplayOrder = DISPLAY_ORDER,
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ScreenInsets = Enum.ScreenInsets.DeviceSafeInsets,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})
	buildLink()
	buildHint()

	-- N, as the original's shortcut: not while typing, nor with a modifier held.
	UserInputService.InputBegan:Connect(function(input, processed)
		if processed or input.KeyCode ~= Enum.KeyCode.N then
			return
		end
		for _, modifier in
			{
				Enum.KeyCode.LeftControl,
				Enum.KeyCode.RightControl,
				Enum.KeyCode.LeftMeta,
				Enum.KeyCode.RightMeta,
				Enum.KeyCode.LeftAlt,
				Enum.KeyCode.RightAlt,
			}
		do
			if UserInputService:IsKeyDown(modifier) then
				return
			end
		end
		HudNerds.toggle()
	end)

	task.spawn(function()
		local remotes = ReplicatedStorage:WaitForChild("Remotes")
		for _, remote in remotes:GetChildren() do
			listen(remote)
		end
		remotes.ChildAdded:Connect(listen)
	end)

	gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(layoutPanel)
	RunService.RenderStepped:Connect(function(dt: number)
		if dt > 0 then
			averageFrameSeconds = NerdRows.average(averageFrameSeconds, dt)
		end
		local now = os.clock()
		if now - refreshedAt >= NerdRows.REFRESH_SECONDS then
			refresh(now)
		end
	end)
end

return HudNerds
