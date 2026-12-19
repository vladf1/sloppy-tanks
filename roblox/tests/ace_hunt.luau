--!strict
-- Exercise the server tank and kill paths and its replicated state with empty hulls.
local r = require("@lune/roblox")
local fs = require("@lune/fs")
local luau = require("@lune/luau")

return function(test: (string, () -> ()) -> (), shared: (string) -> any, root: string)
	local config = table.clone(shared("Config"))
	local maps = shared("Layout").maps
	local arena = { map = maps.Village }
	local function noop() end
	local function empty()
		return {}
	end
	local function one()
		return 1
	end
	local feed: any
	local modules = {
		Config = config,
		AceHunt = shared("AceHunt"),
		Arcade = shared("Arcade"),
		CombatRecord = shared("CombatRecord"),
		Solo = shared("Solo"),
		WreckFire = shared("WreckFire"),
		TankFinish = { apply = noop },
		Net = {
			remote = function(name)
				return {
					FireClient = noop,
					FireAllClients = function(_, event)
						if name == "Feed" then
							feed = event
						end
					end,
				}
			end,
		},
	}
	local storage = {
		WaitForChild = function()
			return modules
		end,
	}
	local env = {
		game = {
			GetService = function()
				return storage
			end,
		},
		script = { Parent = { Arena = arena, CareerStore = { knockout = noop } } },
		require = function(module)
			return module
		end,
		workspace = { GetServerTimeNow = one },
		task = { delay = noop },
		Random = {
			new = function()
				return { NextInteger = one }
			end,
		},
		RaycastParams = { new = empty },
		OverlapParams = { new = empty },
		Vector2 = r.Vector2,
		Vector3 = r.Vector3,
		Color3 = r.Color3,
		Enum = r.Enum,
	}
	local source = fs.readFile(root .. "/src/server/Tanks.luau")
	local tanks = luau.load(source, { environment = env })()
	local function seat(team: number, human: boolean?)
		local tank = tanks.create({
			name = "Driver",
			team = team,
			vehicle = "Balanced",
			isBot = not human,
			player = if human then { UserId = team } else nil,
		})
		tank.model = r.Instance.new("Model")
		tank.alive = true
		tank.life = 2
		return tank
	end
	local function kill(killer: any, victim: any, ownerLife: number?)
		feed = nil
		tanks.kill(victim, killer, "Mine", ownerLife or killer.life)
		return feed.ace
	end

	test("bots publish visible bars without driver inventory or ticking timers", function()
		local bot, human = seat(1), seat(2, true)
		for _, tank in { bot, human } do
			tank.hp, tank.protection, tank.shield, tank.shieldTime = 28.5, 1, 13, 3.41
			tank.ammo.Rocket = 3
			tank.selected = "Rocket"
			tank.speed, tank.laser, tank.rapid, tank.mineCooldown = 2, 4, 6, 8
			tanks.publish(tank)
			local fields = tank.model:GetAttributes()
			assert(fields.Health == 29 and fields.MaxHealth > 0 and fields.Shield == 13)
			assert(fields.Protected and fields.RankIndex ~= nil)
			for _, key in
				{
					"Rank",
					"Xp",
					"Selected",
					"Ammo_Rocket",
					"Boost",
					"Laser",
					"Rapid",
					"MineCooldown",
				}
			do
				assert((fields[key] == nil) == tank.isBot, key)
			end
			assert(fields.ShieldTime == (if tank.isBot then 1 else 3.5))
			tank.shieldTime = 0.01
			tanks.publish(tank)
			assert(tank.model:GetAttribute("ShieldTime") == (if tank.isBot then 1 else 0.1))
			tank.shieldTime = 0
			tanks.publish(tank)
			assert(tank.model:GetAttribute("ShieldTime") == 0)
			assert(tanks.equipped(tank) == "Rocket" and tank.ammo.Rocket == 3)
		end
	end)

	test("aces escape at five, even when the fifth KO ends another hunt", function()
		for _, human in { true, false } do
			local ace = seat(1, human)
			for i = 1, 6 do
				local victim = seat(2)
				victim.lifeKills = if i == 5 then 4 else 0
				local role = kill(ace, victim)
				assert(role == (if i == 5 then "Escape" else nil))
				assert((feed.marked == true) == (i == 3))
				assert((ace.model:GetAttribute("Hunted") == true) == (i == 3 or i == 4))
			end
			assert(ace.record.ace == "Escape" and not kill(seat(2), ace))
		end
	end)

	test("a hunt belongs to the current shooter and pays once across lives", function()
		local hunter, bot = seat(1, true), seat(2)
		for _ = 1, 3 do
			kill(bot, seat(1))
		end
		local model = bot.model
		assert(model:GetAttribute("Hunted"))
		assert(kill(hunter, bot) == "Hunt" and not model:GetAttribute("Hunted"))
		kill(seat(2), hunter)
		hunter.life += 1
		hunter.alive, hunter.lifeKills = true, 4
		assert(kill(hunter, seat(2)) == "Escape", "new feats reach the feed")
		assert(hunter.record.ace == "Hunt", "the original bonus survives death")
		tanks.resetAll()
		assert(not hunter.record.ace, "the next round starts fresh")
	end)

	test("old mines, self kills and friendly fire cannot earn a hunt", function()
		local shooter = seat(1, true)
		shooter.lifeKills = 4
		local enemy = seat(2)
		enemy.lifeKills = 3
		assert(not kill(shooter, enemy, 1) and shooter.lifeKills == 4)
		local ally = seat(1)
		ally.lifeKills = 4
		assert(not kill(shooter, ally) and not kill(shooter, shooter))
		assert(not shooter.record.ace)
	end)

	test("late hits cannot start a hunt after the report", function()
		local driver, target = seat(1, true), seat(2)
		driver.lifeKills = 2
		target.lifeKills = 4
		tanks.acceptingRespawns = false
		local role = kill(driver, target)
		tanks.acceptingRespawns = true
		assert(not role and not feed.marked and not driver.record.ace)
	end)

	test("only regular Team Battles have hunts", function()
		for _, map in maps do
			arena.map = map
			for _, solo in { false, true } do
				if solo and map.extra then
					continue
				end
				config.SoloActive = solo
				local enabled = not solo and not map.extra
				local driver = seat(1, true)
				driver.lifeKills = 2
				local target = seat(2)
				target.lifeKills = 4
				assert(kill(driver, target) == (if enabled then "Hunt" else nil))
				assert((driver.model:GetAttribute("Hunted") == true) == enabled)
				driver.lifeKills = 4
				assert(kill(driver, seat(2)) == (if enabled then "Escape" else nil))
				assert(not driver.model:GetAttribute("Hunted"))
			end
		end
		arena.map, config.SoloActive = maps.Village, false
	end)

	test("ace bonuses are separate from the participation, medal and win breakdown", function()
		local career = shared("Career")
		for _, role in { "Hunt", "Escape" } do
			local amount, reason, paid = career.reward(true, true, 1, nil, false, role)
			assert(amount == 50 and reason == "25 PLAY   +   15 WIN   +   5 AWARD" and paid == role)
			assert(career.reward(false, true, 0, nil, false, role) == 0)
			assert(career.reward(true, true, 0, 600, false, role) == 40)
		end
	end)
end
