-- On the opening hangar, simulate the server handoff without a real teleport.
local player = game.Players.LocalPlayer
local transfer = require(player.PlayerScripts.SloppyTanks.HudTransfer)
local function check(solo: boolean)
	local view = transfer.show(
		"Heavy",
		if solo then { mapId = "Harbor", difficulty = "Hard", camera = "Cockpit" } else nil
	)
	local ok, reason = pcall(function()
		local backdrop = player.PlayerGui.BattleLoading.Backdrop
		local root = backdrop.Content
		local card = root.Progress
		local track = card.Track
		local offset = track.Searching.UIGradient.Offset
		task.wait()
		task.wait()
		assert(
			track.Searching.Visible and track.Searching.UIGradient.Offset ~= offset,
			"missing activity during transfer"
		)
		assert(track.Fill.Size.X.Scale == 0, "search invented progress")
		local briefing = root.Scene.Briefing
		if solo then
			assert(briefing.Destination.Text == "HARBOR HAVOC")
			assert(briefing.Loadout.Text == "BIG RIG   ·   Hard   ·   First-person")
		else
			assert(briefing.Destination.Text == "PUBLIC MATCH")
		end
		for _, size in
			{
				Vector2.new(1285, 771),
				Vector2.new(844, 390),
				Vector2.new(768, 1024),
				Vector2.new(390, 844),
				Vector2.new(320, 568),
			}
		do
			backdrop.Size = UDim2.fromOffset(size.X, size.Y)
			local deadline = os.clock() + 1
			repeat
				task.wait()
			until (root.AbsoluteSize - size).Magnitude < 2 or os.clock() >= deadline
			assert(
				(root.AbsoluteSize - size).Magnitude < 2,
				`failed to resize {root.AbsoluteSize} to {size}`
			)
			local bottom = briefing.AbsolutePosition.Y + briefing.AbsoluteSize.Y
			assert(bottom <= card.AbsolutePosition.Y, `briefing overlaps progress at {size}`)
			assert(
				track.AbsolutePosition.Y + track.AbsoluteSize.Y
					<= backdrop.AbsolutePosition.Y + size.Y,
				`track offscreen {size}`
			)
			assert(
				briefing.Loadout.TextFits and briefing.Destination.TextFits and card.Status.TextFits,
				`clipped text at {size}`
			)
		end
		view.say("Building the battlefield", "SOLO ASSAULT")
		view.advance(0.5)
		view.advance(0.2)
		assert(
			not track.Searching.Visible
				and track.Fill.Size.X.Scale == 0.5
				and card.Readout.Text == "50%",
			"missing preparation progress"
		)
		view.fail("Loading took too long.\nRejoin to try again.")
		task.wait()
		assert(
			card.Rejoin.Visible and card.Status.TextFits and not track.Visible,
			"missing recovery"
		)
	end)
	view.close()
	assert(ok, tostring(reason))
end
check(true)
check(false)
return "Solo and Team transfer, activity, progress and recovery fit desktop and phone"
