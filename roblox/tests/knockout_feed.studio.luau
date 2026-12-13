-- Client probe. Use isolated feed entries so no match or profile is changed.
local player = game.Players.LocalPlayer
local HudFeed = require(player.PlayerScripts.SloppyTanks.HudFeed)
local Arcade = require(game.ReplicatedStorage.Shared.Arcade)
local feed = HudFeed.build(player.PlayerGui.SloppyTanksHud)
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
	HudFeed.update(feed, 9, 300)
	assert(#feed.rows == 0, "expired feed rows remain")
end)
feed.frame:Destroy()
assert(ok, tostring(problem))
return "Knockout feed fits desktop and phone, honors cockpit limit and expires"
