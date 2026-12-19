--!strict
-- Place the player's first knockout, a rapid second one and a notice at once.
-- Reserve the largest frame of the coach's pulse and the feed's glow.
local r = require("@lune/roblox")
local fs = require("@lune/fs")
local luau = require("@lune/luau")

return function(test, shared, root)
	test("phone KO rows and notices clear the coach, controls and sight", function()
		local env = table.clone(r)
		env.script = { Parent = { HudKit = { hex = r.Color3.fromRGB } } }
		env.require = function(m)
			return m
		end
		local hud =
			luau.load(fs.readFile(root .. "/src/client/HudFeed.luau"), { environment = env })()
		local input = shared("TouchInput")
		local v = r.Vector2.new
		local toast = { band = {}, text = { Parent = {} }, untilTime = 2 }
		local feed = { frame = {}, scale = {}, entries = {}, rows = {} }
		for i = 1, 3 do
			feed.rows[i] = {
				Position = r.UDim2.fromOffset(0, 24 + (i - 1) * 52),
				Size = r.UDim2.fromOffset(300, 48),
			}
		end
		for _, size in
			{
				v(320, 320),
				v(360, 320),
				v(390, 320),
				v(409, 320),
				v(320, 410),
				v(320, 416),
				v(410, 320),
				v(416, 320),
				v(480, 320),
				v(568, 320),
				v(320, 480),
				v(390, 844),
				v(844, 390),
			}
		do
			local area, bar = input.layout(size), input.phoneBar(size)
			local width = hud.layoutPhone(feed, toast, size, bar, area.ammo.Y)
			feed.width = width
			hud.update(feed, 1, width)
			hud.updateToast(toast, 1)
			local boxes = {}
			local function box(name, x, y, w, h)
				assert(x >= 0 and y >= 0 and x + w <= size.X and y + h <= size.Y, name)
				for _, b in boxes do
					assert(
						x >= b.right or y >= b.bottom or x + w <= b.x or y + h <= b.y,
						`{name} overlaps {b.name} on {size}`
					)
				end
				table.insert(boxes, { name = name, x = x, y = y, right = x + w, bottom = y + h })
			end
			if bar.compact then
				box("coach", bar.coachLeft, bar.top + 54, bar.noticeLeft - bar.coachLeft - 6, 20)
			else
				box("coach", 10, bar.top + 53, 216, 61)
			end
			box("toolbar", bar.toolRight - 95, bar.top, 95, 51)
			box("zoom", bar.zoomRight - 88, bar.top + 3, 88, 44)
			box("score", bar.score - bar.scoreWidth / 2, bar.top + 3, bar.scoreWidth, 44)
			box("mine", area.mine.X - 26, area.mine.Y - 26, 52, 52)
			box("ammo", area.ammo.X - 26, area.ammo.Y - 26, 52, 52)
			-- Camera.luau projects the Bruiser's sight slightly above centre.
			local radius = size.Y * 0.03
			box(
				"Cockpit sight",
				size.X / 2 + 0.0085 * size.Y - radius,
				size.Y * 0.445 - radius,
				2 * radius,
				2 * radius
			)
			-- The two sights are in separate modes and may overlap each other.
			local cockpit = table.remove(boxes)
			box("Classic sight", size.X / 2 - 8, size.Y / 2 - 8, 16, 16)
			table.insert(boxes, cockpit)
			local band = toast.band
			local w = band.Size.X.Offset
			local x = size.X * band.Position.X.Scale + band.Position.X.Offset
			box("toast", x - w / 2, band.Position.Y.Offset, w, band.Size.Y.Offset)
			local scale, at = feed.scale.Scale, feed.frame.Position
			assert(feed.rows[1].Visible and width * scale >= 155)
			for i, row in feed.rows do
				if row.Visible then
					local peak = if i == 1 then 1.05 else 1
					local span = width * scale * peak
					local y = at.Y.Offset + (row.Position.Y.Offset - 24 * peak) * scale
					local h = 48 * scale * peak
					box("KO " .. i, size.X + at.X.Offset - span, y, span, h)
					assert(y + h + 3 <= area.ammo.Y - 26, "glow over ammo")
				end
			end
		end
		hud.layoutDesktop(feed, toast)
		hud.update(feed, 1, feed.width)
		assert(feed.rows[3].Visible and feed.scale.Scale == 1 and not toast.phone)
	end)
end
