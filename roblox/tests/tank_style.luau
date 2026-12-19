--!strict
-- Build the real local paint and pennants on the three measured hulls.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test: (string, () -> ()) -> (), shared: (string) -> any, root: string)
	local config = shared("Config")
	local career = shared("Career")
	local storage = { Shared = { Career = career, TankGeometry = shared("TankGeometry") } }
	local environment = {
		game = {
			GetService = function()
				return storage
			end,
		},
		require = function(module)
			return module
		end,
		TweenInfo = { new = function() end },
		Instance = r.Instance,
		CFrame = r.CFrame,
		Vector3 = r.Vector3,
		Color3 = r.Color3,
		Enum = r.Enum,
		ColorSequence = r.ColorSequence,
		ColorSequenceKeypoint = r.ColorSequenceKeypoint,
		NumberSequence = r.NumberSequence,
	}
	local style = luau.load(
		fs.readFile(root .. "/src/client/TankStyle.luau"),
		{ environment = environment }
	)()
	local finish = luau.load(
		fs.readFile(root .. "/src/shared/TankFinish.luau"),
		{ environment = environment }
	)()
	local function items(slot: string)
		local list = table.clone(career.catalog[slot])
		table.insert(list, career.mastery[slot].item)
		table.insert(list, career.service[slot])
		return list
	end
	local function model(id: string)
		local tank = r.Instance.new("Model")
		local hull = r.Instance.new("Part")
		local specs = config.Vehicles[id]
		hull.Size = r.Vector3.new(specs.width, specs.height, specs.length)
		hull.Parent = tank
		tank.PrimaryPart = hull
		tank:SetAttribute("Vehicle", id)
		return tank
	end
	test("paints fit the fenders and leave the skirt armour visible on all player tanks", function()
		for _, id in config.VehicleOrder do
			local tank = model(id)
			local hull = tank.PrimaryPart
			local top, width = storage.Shared.TankGeometry.fender(id, hull.Size.Y)
			for _, paint in items("Paint") do
				style.apply(tank, paint.id, "Stock", false)
				if paint.id == "Stock" then
					assert(not tank:FindFirstChild("Customs"))
					continue
				end
				local parts = tank.Customs:GetChildren()
				assert(#parts <= (if paint.id == "Arctic" then 24 else 14))
				if paint.id == "Honor" then
					assert(#parts == 12 and tank.Customs:FindFirstChild("Chevron"))
				end
				for _, part in parts do
					local pose, size = part.CFrame, part.Size
					local half = (
						math.abs(pose.XVector.X) * size.X + math.abs(pose.ZVector.X) * size.Z
					) / 2
					local x = math.abs(pose.X)
					assert(x - half >= hull.Size.X / 2 - width - 0.001, paint.id .. " over deck")
					assert(x + half <= hull.Size.X / 2 + 0.05, paint.id .. " overhang")
					assert(pose.Y - size.Y / 2 > top - 0.12, paint.id .. " covers skirt")
					assert(not part.CanCollide and not part.CanQuery and part.Massless)
					assert(part:FindFirstChildOfClass("WeldConstraint").Part0 == hull)
				end
			end
			for _, flag in items("Flag") do
				style.apply(tank, "Stock", flag.id, false)
				if flag.id ~= "Stock" then
					assert(
						tank.Customs:FindFirstChild("Flag") and #tank.Customs:GetChildren() <= 10
					)
					if flag.id == "Stars" then
						assert(#tank.Customs:GetChildren() == 7)
					end
				end
			end
			tank:Destroy()
		end
	end)
	test(
		"trails accent the barrel and preserve the crew markings in the garage and battle",
		function()
			local white = r.Color3.new(1, 1, 1)
			for _, preview in { true, false } do
				local tank = model("Balanced")
				local function mesh(name: string)
					local part = r.Instance.new("MeshPart")
					part.Name = name
					part.Color = white
					part.Material = r.Enum.Material.Metal
					part.Parent = tank
					return part
				end
				local crew = mesh("livery-crew")
				local barrel = mesh("barrel")
				for _, item in items("Trail") do
					if item.id ~= "Stock" then
						finish.apply(tank, item.id, preview)
						assert(
							crew.Color == white and crew.Material == r.Enum.Material.Metal,
							item.id .. " changed crew markings"
						)
						assert(barrel.Color ~= white, item.id .. " missing barrel accent")
					end
				end
				finish.apply(tank, "Stock", preview)
				assert(
					barrel.Color == white and barrel.Material == r.Enum.Material.Metal,
					"stock must restore the barrel"
				)
				tank:Destroy()
			end
		end
	)
	test(
		"only live tanks emit ribbons and returning to stock releases both pairs of anchors",
		function()
			local tank = model("Balanced")
			for _, item in items("Trail") do
				if item.id ~= "Stock" then
					finish.apply(tank, item.id, true)
					assert(#tank.PrimaryPart:GetChildren() == 0)
					finish.apply(tank, "Stock", true)
					finish.apply(tank, item.id)
					assert(#tank.PrimaryPart:GetChildren() == 6)
					finish.apply(tank, nil)
					assert(#tank.PrimaryPart:GetChildren() == 0)
				end
			end
			tank:Destroy()
		end
	)
end
