--!nocheck
-- Drive the repeated requests for hung files with a controlled clock and provider.
local fs = require("@lune/fs")
local luau = require("@lune/luau")

return function(test, root)
	local function chaser()
		local time, worker = 0, nil
		local status, asked = {}, {}
		local files = luau.load(fs.readFile(root .. "/src/client/HungFiles.luau"), {
			environment = {
				Enum = {
					AssetFetchStatus = {
						Success = "Success",
						Failure = "Failure",
						TimedOut = "TimedOut",
					},
				},
				warn = function() end,
				game = {
					GetService = function()
						return {
							GetAssetFetchStatus = function(_, uri)
								return status[uri]
							end,
							PreloadAsync = function(_, parts)
								table.insert(asked, #parts)
							end,
						}
					end,
				},
				os = {
					clock = function()
						return time
					end,
				},
				task = {
					spawn = function(fn)
						local thread = coroutine.create(fn)
						assert(coroutine.resume(thread))
						if coroutine.status(thread) == "suspended" then
							worker = thread
						end
					end,
					wait = coroutine.yield,
				},
			},
		})()
		return {
			files = files,
			status = status,
			asked = asked,
			part = function(mesh, texture)
				return { MeshContent = { Uri = mesh }, TextureContent = { Uri = texture } }
			end,
			step = function(seconds)
				for _ = 1, seconds / 0.25 do
					time += 0.25
					if worker and coroutine.status(worker) == "suspended" then
						assert(coroutine.resume(worker))
					end
				end
			end,
			idle = function()
				return worker == nil or coroutine.status(worker) == "dead"
			end,
		}
	end

	test("a hung file is asked for until it comes, and the rest are left alone", function()
		local run = chaser()
		run.status.here, run.status.quick, run.status.hung = "Success", "Loading", "Loading"
		for _, uri in { "here", "quick", "hung" } do
			run.files.chase(run.part(uri))
		end
		run.step(1)
		run.status.quick = "Success"
		assert(#run.asked == 0, "asked again for files still on their way")
		run.step(2)
		assert(#run.asked == 2 and run.asked[1] == 1, "did not keep asking for the hung file alone")
		assert(run.files.settled("quick") and not run.files.settled("hung"))
		run.status.hung = "Success"
		assert(run.files.settled("hung"))
		run.step(0.5)
		assert(run.idle(), "kept polling with nothing left to fetch")
	end)
	test("a file that ignores every ask counts as lost until it is wanted again", function()
		local run = chaser()
		run.status.mesh, run.status.texture = "Loading", "Loading"
		local part = run.part("mesh", "texture")
		run.files.chase(part)
		run.step(9)
		assert(not run.files.settled("mesh"))
		run.step(2)
		assert(run.files.settled("mesh") and run.files.settled("texture"))
		assert(#run.asked == 6 and run.asked[1] == 1, "asked for one part twice at once")
		assert(run.idle())
		run.files.chase(part)
		assert(not run.files.settled("mesh"), "a new hit gave up without asking")
		run.step(2)
		assert(#run.asked == 7)
	end)
	test("a slow connection is waited out, not asked again or given up", function()
		local run = chaser()
		for i = 1, 20 do
			run.status["slow" .. i] = "Loading"
			run.files.chase(run.part("slow" .. i))
		end
		run.step(30)
		assert(#run.asked == 0, "added requests to a slow connection")
		assert(not run.files.settled("slow20"), "called a slow file lost")
		for i = 1, 19 do
			run.status["slow" .. i] = "Success"
		end
		run.step(0.5)
		assert(#run.asked == 1 and run.asked[1] == 1, "left the last file hanging")
	end)
	test("refused files are asked for again, however many there are", function()
		local run = chaser()
		for i = 1, 20 do
			run.status["refused" .. i] = "Failure"
			run.files.chase(run.part("refused" .. i))
			run.status["slow" .. i] = "Loading"
			run.files.chase(run.part("slow" .. i))
		end
		run.step(1.75)
		assert(#run.asked == 1 and run.asked[1] == 20, "waited for files that are not coming")
	end)
	test("late files are counted until they arrive, each once", function()
		local run = chaser()
		run.status.here, run.status.one, run.status.two = "Success", "Loading", "Loading"
		for _, uri in { "here", "one", "two", "two" } do
			run.files.chase(run.part(uri))
		end
		assert(run.files.late() == 2)
		run.status.one = "Success"
		assert(run.files.late() == 1, "counted a file that is already here")
		run.status.two = "Failure"
		assert(run.files.late() == 0, "waited for a failed file")
	end)
end
