--!strict
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local career = shared("Career")
	test("one active game unlocks Solar, wins and medals accelerate the next finish", function()
		assert(career.reward(false, true, 2, nil, false) == 0)
		assert(career.reward(true, false, 0, nil, false) == 25)
		assert(career.reward(true, true, 2, nil, false) == 50)
		assert(career.reward(true, true, 0, 120, true) == 0)
		assert(career.reward(true, false, 0, 59, false) == 0)
		assert(career.reward(true, false, 0, 60, false) == 25)
		assert(career.reward(true, true, 0, 600, false) == 40)
		for _, item in career.finishes do
			assert(career.find(item.id, item.cost) == item)
			assert(not career.find(item.id, item.cost - 1))
			assert(career.nextFinish(item.cost - 1) == item)
		end
		assert(not career.nextFinish(500) and not career.find("forged", 1e6))
	end)
	test(
		"career writes survive retries and overlapping rooms without rolling back an equip",
		function()
			local a = career.merge(nil, "a", 25, "Solar", 100)
			local b = career.merge(a, "b", 75, "Mint", 200)
			local retried = career.merge(b, "a", 25, "Solar", 100)
			assert(
				a.points == 25
					and b.points == 100
					and retried.points == 100
					and retried.finish == "Mint"
			)
			local more = career.merge(retried, "a", 50, "Prism", 300)
			assert(more.points == 125 and more.finish == "Mint")
			local stock = career.merge(more, "a", 50, "Stock", 400)
			assert(stock.points == 125 and stock.finish == "Stock")
			for i = 1, 40 do
				stock = career.merge(stock, tostring(i), 25, "Stock", 0)
			end
			assert(stock.points == 1125 and #stock.receipts == 16)
			assert(career.read({ points = 2, finish = "Prism" }).finish == "Stock")
		end
	)
end
