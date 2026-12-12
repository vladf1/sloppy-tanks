--!strict
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local frame = shared("HouseFrame")
	local r = require("@lune/roblox")
	local function member(x: number, y: number, z: number)
		return {
			mass = 1,
			center = r.Vector3.new(x, y, z),
			seat = 0.5,
			holds = {},
			joints = {},
			ground = y == 0,
		} :: any
	end
	local function build(members: { any })
		return { members = members, firm = 0.5, fallBelow = 0.33, rise = 0.1, margin = 0 }
	end
	test("an upper storey cannot cantilever over the last firm post", function()
		local left, right, deck = member(-2, 0, 0), member(2, 0, 0), member(0, 3, 0)
		deck.seat = 0.8
		deck.holds = { 1, 1, 1, 0.1, 2, 1, 1, 0.9 }
		local f = build({ left, right, deck })
		assert(not next(frame.unsupported(f, {})))
		assert(frame.unsupported(f, { [2] = true })[3])
		assert(not frame.unsupported(f, { [1] = true })[3])
	end)
	test("a span needs both ends and a newly bare post loses its brace", function()
		local left, right, beam, post =
			member(-1, 0, 0), member(1, 0, 0), member(0, 2, 0), member(-1, 1, 0)
		beam.holds = { 1, 1, 2, 0, 2, 1, 3, 0 }
		post.holds = { 1, 1, 1, 0 }
		post.braces = { { any = { 3 }, all = {}, via = {} } }
		local f = build({ left, right, beam, post })
		assert(not next(frame.unsupported(f, {})))
		local lost = frame.unsupported(f, { [2] = true })
		assert(lost[3] and lost[4])
	end)
	test("the weight of a joined floor must sit over its contact area", function()
		local members = {}
		for i, x in { -2, 2 } do
			local foot = member(x, 0, 0)
			foot.contacts = { r.Vector2.new(x, -1), r.Vector2.new(x, 1) }
			foot.joints = { 3 }
			members[i] = foot
		end
		local deck = member(0, 3, 0)
		deck.joints = { 1, 2 }
		deck.holds = { 1, 1, 1, 0, 2, 1, 1, 0 }
		members[3] = deck
		local f = build(members)
		assert(not next(frame.unsupported(f, {})))
		assert(frame.unsupported(f, { [1] = true })[3])
		members[1].contacts =
			{ r.Vector2.new(-2, -1), r.Vector2.new(-2, 1), r.Vector2.new(-1.6, 0) }
		assert(frame.unsupported(f, { [2] = true })[3])
	end)
end
