--!strict
-- Shells drawn straight over the Neighborhood's hills (ShellFlight), and its long walls'
-- boxes reaching the ground along their whole length (Relief.span).
return function(test: (string, () -> ()) -> (), shared: (string) -> any, root: string)
	local fs, luau = require("@lune/fs"), require("@lune/luau")
	local r = require("@lune/roblox")
	local V, CFrame = r.Vector3, r.CFrame
	local Config, Relief = shared("Config"), shared("Relief")
	local ShellFlight, LevelData = shared("ShellFlight"), shared("LevelData")
	local M = Config.M

	local function hillside(run: () -> ())
		Relief.use("Neighborhood")
		local ok, problem = pcall(run)
		Relief.use(nil)
		assert(ok, tostring(problem))
	end

	test("a shell flies straight over the hills, or lobbed once over a crest", function()
		hillside(function()
			local straight, lobbed = 0, 0
			for x = -60, 60, 20 do
				for z = -60, 60, 20 do
					for turn = 0, 7 do
						local start = V.new(x, 0, z) * M
						local heading = V.new(math.sin(turn * 0.8), 0, math.cos(turn * 0.8))
						local from = Relief.height(start.X, start.Z) + 1.3 * M
						local line = ShellFlight.laid(start, heading, from, 30 * M, 0.5 * M)
						local steep = line.lob >= 0.35 * line.length / 4 - 1e-6
						if line.lob == 0 then
							straight += 1
						else
							lobbed += 1
						end
						assert(math.abs(ShellFlight.height(line, 0) - from) < 1e-3)
						local before = ShellFlight.slope(line, 0)
						for s = 2 * M, 27 * M, M do
							local at = start + heading * s
							local over = ShellFlight.height(line, s) - Relief.height(at.X, at.Z)
							assert(steep or over > 0, `under the ground at {at / M}`)
							local slope = ShellFlight.slope(line, s)
							assert(slope <= before + 1e-6, "a shell never climbs again")
							before = slope
						end
					end
				end
			end
			assert(straight > 2 * lobbed and lobbed > 0, `{straight} straight, {lobbed} lobbed`)
		end)
	end)

	test("a flight keeps its line until it bounces, and goes on from there", function()
		hillside(function()
			local function meet()
				return 20 * M, 0
			end
			local start, velocity = V.new(-20, 0, -28) * M, V.new(38, 0, 0) * M
			local from = Relief.height(start.X, start.Z) + 1.3 * M
			local line = ShellFlight.laid(start, V.xAxis, from, 20 * M, 0)
			local at = start + V.new(9 * M, 0, 0)
			assert(ShellFlight.follow(line, at, velocity, false, meet) == line)
			local bounced = ShellFlight.follow(line, at, -velocity, false, meet)
			assert(bounced ~= line and bounced.heading == -V.xAxis)
			local gap = ShellFlight.height(bounced, 0) - ShellFlight.height(line, 9 * M)
			assert(math.abs(gap) < 1e-3, "a bounce never jumps")
			-- A guided missile bends a little at a time.
			local turned = V.new(math.cos(0.05), 0, math.sin(0.05)) * velocity.X
			local bent = ShellFlight.follow(line, at, turned, true, meet)
			local kink = ShellFlight.slope(bent, 0) - ShellFlight.slope(line, 9 * M)
			assert(math.abs(kink) <= 0.03 * 9 + 1e-6)
		end)
	end)

	test("a guided missile lands on its target after its last turn", function()
		hillside(function()
			local start, speed = V.new(68, 0, -2) * M, 40 * M
			local from = Relief.height(start.X, start.Z) + 1.3 * M
			local line = ShellFlight.laid(start, -V.zAxis, from, 30 * M, ShellFlight.TANK_REACH)
			local at = start - V.zAxis * 3 * M
			local heading = V.new(math.sin(0.01), 0, -math.cos(0.01))
			local function meet()
				return 27 * M, ShellFlight.TANK_REACH
			end
			local turned = ShellFlight.follow(line, at, heading * speed, true, meet)
			local kink = ShellFlight.slope(turned, 0) - ShellFlight.slope(line, 3 * M)
			assert(math.abs(kink) <= 0.03 * 3 + 1e-6, "it bends a little at a time")
			local last = at + heading * 27 * M
			assert(
				ShellFlight.follow(turned, last, heading * speed, true, meet) == turned,
				"it holds its line once it turns no more"
			)
			local over = ShellFlight.height(turned, 27 * M) - Relief.height(last.X, last.Z)
			assert(
				over >= ShellFlight.LANDING - 1e-3
					and over <= ShellFlight.LANDING + ShellFlight.TANK_REACH + 1e-3,
				`{over / M} m over the ground where it hits`
			)
		end)
	end)

	test("a gun on a leaning hull lies along its shell's line, whichever way it points", function()
		hillside(function()
			local env = table.clone(r) :: any
			local modules = {
				WaitForChild = function(self)
					return self
				end,
			}
			for _, name in { "Config", "Contacts", "Driving", "Relief", "ShellFlight" } do
				modules[name] = shared(name)
			end
			env.game = {
				GetService = function()
					return modules
				end,
			}
			env.workspace = {
				FindFirstChild = function()
					return nil
				end,
			}
			env.require = function(module)
				return module
			end
			env.RaycastParams = {
				new = function()
					return {}
				end,
			}
			env.Enum = r.Enum
			local source = fs.readFile(root .. "/src/client/Guns.luau")
			local guns = luau.load(source, { environment = env })()
			for _, at in { V.new(12, 0, -44), V.new(12, 0, -66), V.new(-22, 0, -28) } do
				for turn = 0, 7 do
					local yaw = turn * math.pi / 4
					local stands = Relief.frame(at.X * M, at.Z * M, CFrame.identity, 0.65 * M)
					local function isA(class)
						return function(_, other)
							return other == class
						end
					end
					local joint = { C0 = CFrame.new(0, 0, -M), IsA = isA("Motor6D") }
					local muzzle = { Position = V.new(0, 0, -M), IsA = isA("Attachment") }
					local turret =
						{ C0 = CFrame.new(0, 0.6 * M, 0) * CFrame.Angles(0, yaw + math.pi, 0) }
					local barrel = { GunJoint = joint, Muzzle = muzzle, FindFirstChild = rawget }
					local hull = {
						CFrame = stands,
						Position = stands.Position,
						TurretJoint = turret,
						FindFirstChild = rawget,
					}
					local model = {
						PrimaryPart = hull,
						Barrel = barrel,
						FindFirstChild = rawget,
						GetAttribute = function()
							return nil
						end,
					}
					guns.lay(model, yaw, 1 / 60)
					local height, slope = guns.lineHeight(model, 3 * M)
					local points = (hull.CFrame * turret.C0 * joint.C0).LookVector
					local wanted = V.new(math.sin(yaw), slope, math.cos(yaw)).Unit
					assert((points - wanted).Magnitude < 1e-3, `{points} for {wanted}`)
					local shell = V.new(at.X, 0, at.Z) * M
						+ V.new(math.sin(yaw), 0, math.cos(yaw)) * 3 * M
					local line = guns.fired(
						model,
						shell,
						V.new(math.sin(yaw), 0, math.cos(yaw)) * Config.Weapons.Standard.speed
					)
					local drawn = ShellFlight.height(line, ShellFlight.along(line, shell))
					assert(
						math.abs(drawn - height) < 0.05,
						"the shell leaves the gun it is fired from"
					)
				end
			end
		end)
	end)

	test("the perimeter's boxes stand in a tank's way along their whole length", function()
		hillside(function()
			local uneven = 0
			for _, def in LevelData.Neighborhood.cover do
				if def.kind ~= "Boundary" then
					continue
				end
				local frame = CFrame.new(def.x * M, 0, def.z * M)
					* CFrame.Angles(0, def.turn or 0, 0)
				local low, high = Relief.span(frame, V.new(def.w, def.h, def.d) * M)
				if high - low > def.h * M then
					uneven += 1
				end
				for i = -4, 4 do
					local at = frame * V.new(def.w * i / 8.001 * M, 0, def.d * i / 8.001 * M)
					local ground = Relief.height(at.X, at.Z)
					assert(ground >= low - 0.2 * M and ground <= high + 0.2 * M)
				end
			end
			assert(uneven > 0, "some of them climb by more than their height")
		end)
	end)
end
