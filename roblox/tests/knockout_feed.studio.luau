-- Client probe. Use isolated feed entries so no match or profile is changed.
local player = game.Players.LocalPlayer
local HudFeed = require(player.PlayerScripts.SloppyTanks.HudFeed)
local Arcade = require(game.ReplicatedStorage.Shared.Arcade)
local input = require(game.ReplicatedStorage.Shared.TouchInput)
local view = Instance.new("Frame")
view.BackgroundTransparency = 1
view.Parent = player.PlayerGui.SloppyTanksHud
local scripts = player.PlayerScripts.SloppyTanks
local module = scripts.HudCoach:Clone()
module.Parent = scripts
local coach = require(module)
local tank = Instance.new("Model")
tank:SetAttribute("Team", 1)
tank:SetAttribute("Streak", 1)
local feed = HudFeed.build(view)
local toast = HudFeed.toast(view)
local ok, problem = pcall(function()
	for index, streak in { 1, 3, 5 } do
		HudFeed.add(feed, {
			killer = "YOU",
			killerTeam = 1,
			victim = "Sprocket",
			victimTeam = 2,
			victimBot = true,
			ownKill = true,
			weapon = "Standard",
			born = index,
			note = Arcade.feedNote(
				1,
				streak,
				false,
				if streak == 5 then Arcade.feats(true, true, 120) else nil
			),
		})
	end
	for _, width in { 336, 300 } do
		HudFeed.update(feed, 4, width)
		task.wait()
		local first, second, third = table.unpack(feed.rows)
		assert(first.KnockoutNote.TextFits and second.KnockoutNote.TextFits, `clipped at {width}`)
		assert(not third:FindFirstChild("KnockoutNote"), "extra line on ordinary KO")
		for index = 1, 2 do
			local row = feed.rows[index]
			assert(
				row.AbsolutePosition.Y + row.AbsoluteSize.Y
					< feed.rows[index + 1].AbsolutePosition.Y,
				"overlapping rows"
			)
		end
	end
	HudFeed.update(feed, 4, 300, 2)
	assert(not feed.rows[3].Visible, "third row visible in cockpit")
	coach.init(view)
	local v = Vector2.new
	for _, size in
		{
			v(320, 320),
			v(360, 320),
			v(390, 320),
			v(409, 320),
			v(410, 320),
			v(416, 320),
			v(480, 320),
			v(568, 320),
			v(320, 480),
		}
	do
		view.Size = UDim2.fromOffset(size.X, size.Y)
		local area, bar = input.layout(size), input.phoneBar(size)
		coach.layout(size, true)
		coach.firstKO(4)
		coach.update(4.16, tank, true, true, true, true)
		local width = HudFeed.layoutPhone(feed, toast, size, bar, area.ammo.Y)
		HudFeed.update(feed, 4, width)
		local row = feed.rows[1]
		local note = row.KnockoutNote
		assert(
			note.Text:find("REVENGE") and note.Text:find("RICOCHET") and note.Text:find("120m"),
			note.Text
		)
		note.TextTruncate = Enum.TextTruncate.None
		for _, message in
			{
				"COLLECT AN AMMO CRATE",
				"RICOCHET EMPTY — COLLECT AN AMMO CRATE",
				"PIERCING EMPTY — SWITCHED TO STANDARD (UNLIMITED)",
				"+12 RICOCHET SHELLS",
				"PROMOTED TO VETERAN",
			}
		do
			HudFeed.show(
				toast,
				message,
				if message:find("PROMOTED") then "promotion" else "pickup",
				4
			)
			HudFeed.updateToast(toast, 4.1)
			task.wait()
			assert(row.Visible and note.TextFits, `KO at {size}: {note.Text}, {note.AbsoluteSize}`)
			assert(
				toast.text.TextFits,
				`notice at {size}: {toast.text.Text}, {toast.text.AbsoluteSize}`
			)
			local corner = toast.band.AbsolutePosition - view.AbsolutePosition
			local edge = corner + toast.band.AbsoluteSize
			assert(
				edge.X <= area.ammo.X - 26 or edge.Y <= area.ammo.Y - 26,
				`ammo obscured at {size}`
			)
		end
		local prompt = view.CompactMission
		if bar.compact then
			assert(
				prompt.Visible and prompt.TextFits and prompt.Text:find("CAREER POINTS"),
				`KO prompt at {size}`
			)
			assert(
				prompt.AbsolutePosition.Y + prompt.AbsoluteSize.Y - view.AbsolutePosition.Y
					< size.Y * 0.415,
				`sight obscured at {size}`
			)
			coach.update(8, tank, true, true, true, true)
			task.wait()
			assert(
				prompt.Visible and prompt.TextFits and not prompt.Text:find("CAREER POINTS"),
				`stale KO at {size}`
			)
		else
			assert(not prompt.Visible and view.FirstKO.Visible, `missing KO at {size}`)
		end
	end
	HudFeed.layoutDesktop(feed, toast)
	HudFeed.update(feed, 9, 300)
	assert(#feed.rows == 0, "expired feed rows remain")
end)
tank:Destroy()
module:Destroy()
view:Destroy()
assert(ok, tostring(problem))
return "Knockout feed fits desktop and phone, honors cockpit limit and expires"
