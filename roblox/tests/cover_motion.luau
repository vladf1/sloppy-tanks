--!strict
-- Drive the server's wake and pause logic with a sideways cylinder and one
-- axis-aligned hull. Lune supplies the geometry but has no physics scheduler.
local function drumFixture(shared: (string) -> any, path: string)
	local r = require("@lune/roblox")
	local V = r.Vector3
	local function empty()
		return {}
	end
	local root: any = {
		Name = "Drum",
		Anchored = true,
		CanCollide = true,
		Size = V.new(5.1, 3.6, 3.6),
		CFrame = r.CFrame.new(0, 1.8, 0),
		Position = V.new(0, 1.8, 0),
		Shape = r.Enum.PartType.Cylinder,
		AssemblyLinearVelocity = V.zero,
		AssemblyAngularVelocity = V.zero,
		IsA = function(_, name)
			return name == "Part" or name == "BasePart"
		end,
		SetNetworkOwner = empty,
		ApplyImpulseAtPosition = function(self, impulse)
			self.AssemblyLinearVelocity = impulse / 270
		end,
	}
	local model = {
		Parent = {},
		DescendantAdded = { Connect = empty },
		FindFirstChild = function(_, name)
			return if name == root.Name then root else nil
		end,
		GetDescendants = function()
			return { root }
		end,
	}
	root.Parent = model
	local cover =
		{ alive = true, model = model, def = { kind = "Drum", w = 1.2, d = 1.2, h = 1.7 } }
	local hull = { Position = V.new(5.55, 1.5, 0), Size = V.new(6, 3, 6) }
	local tank = { alive = true, model = { PrimaryPart = hull } }
	local tanks = {
		folder = {},
		list = { tank },
		position = function()
			return hull.Position
		end,
		ofPart = function()
			return tank
		end,
	}
	local world = {
		Gravity = 196.2,
		GetPartBoundsInBox = function(_, box, size)
			local delta = box:PointToObjectSpace(hull.Position)
			local extent = (size + hull.Size) / 2
			if
				math.abs(delta.X) <= extent.X
				and math.abs(delta.Y) <= extent.Y
				and math.abs(delta.Z) <= extent.Z
			then
				return { hull }
			end
			return {}
		end,
	}
	local step: (number) -> () = function()
		error("missing Heartbeat")
	end
	local services = {
		RunService = {
			IsServer = function()
				return true
			end,
			IsStudio = function()
				return false
			end,
			Heartbeat = {
				Connect = function(_, callback)
					step = callback
				end,
			},
		},
		Players = { PlayerRemoving = { Connect = empty } },
		ReplicatedStorage = {
			WaitForChild = function()
				return {
					Config = shared("Config"),
					CoverMotion = shared("CoverMotion"),
					Relief = shared("Relief"),
				}
			end,
		},
	}
	local env = {
		Vector3 = V,
		CFrame = r.CFrame,
		Enum = r.Enum,
		workspace = world,
		game = {
			GetService = function(_, name)
				return services[name]
			end,
		},
		script = { Parent = { Arena = { covers = { cover } }, Tanks = tanks } },
		require = function(value)
			return value
		end,
		Instance = { new = empty },
		PhysicalProperties = { new = empty },
		OverlapParams = { new = empty },
	}
	local source = require("@lune/fs").readFile(path .. "/src/server/MovableCover.luau")
	local server = require("@lune/luau").load(source, { environment = env })()
	return root, hull, step, function()
		server.blast(V.zero, 15, 60)
	end, server.setPaused
end

return function(test: (string, () -> ()) -> (), shared: (string) -> any, path: string)
	test("a late blast cannot wake a frozen drum", function()
		local root, _, _, blast, pause = drumFixture(shared, path)
		blast()
		assert(not root.Anchored)
		pause(true)
		blast()
		assert(root.Anchored)
		pause(false)
		assert(not root.Anchored and root.AssemblyLinearVelocity.Magnitude > 0)
	end)
	test("a tank touching the end of a sideways drum wakes it", function()
		local root, _, step = drumFixture(shared, path)
		step(1 / 60)
		assert(not root.Anchored)
	end)
	test("a non-colliding drum stays fixed until solid", function()
		local root, hull, step, blast = drumFixture(shared, path)
		hull.Position = root.Position
		root.CanCollide = false
		step(1 / 60)
		assert(root.Anchored)
		blast()
		assert(root.Anchored)
		root.CanCollide = true
		step(1 / 60)
		assert(not root.Anchored)
	end)
	local motion = shared("CoverMotion")
	test("only drums, teeth and hedgehogs move and respond to a nearby blast", function()
		local drum = motion.profile("Drum")
		local steel = motion.profile("Hedgehog")
		local concrete = motion.profile("Teeth")
		assert(not motion.profile("Rock") and not motion.profile("Concrete"))
		assert(steel.mass == 6 and drum.mass == 0.45 and concrete.mass > steel.mass)
		local push, rise = motion.blast(drum, 60, 0, 5)
		assert(math.abs(push / drum.mass - 14) < 1e-9 and rise == push * 0.85)
		local shove, lift = motion.blast(steel, 60, 2.5, 5)
		assert(shove == 6 and lift == shove * 0.65)
		assert(motion.blast(concrete, 60, 0, 5) == 24)
		assert(motion.blast(drum, 60, 5, 5) == 0 and motion.blast(drum, 60, 0, 0) == 0)
	end)
end
