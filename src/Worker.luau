--!strict
-- What each tracing thread does. BounceLight sends it the world and a share of
-- the probes, then asks for light as the sky changes. Answers go back through
-- the results event: worker, turn, seconds spent, values.
local RunService = game:GetService("RunService")

local BounceTracing = require(script.Parent.BounceTracing)
local RayTracer = require(script.Parent.RayTracer)

local STRETCH: number = 2000 -- triangles looked at between checks of the clock

-- Runs work(i) for each i in parallel, for up to budget seconds a frame. Ends in serial.
local function pace(budget: number, count: number, work: (number) -> ()): number
	local busy: number = 0
	local started: number = os.clock()
	for i = 1, count do
		work(i)
		local spent: number = os.clock() - started
		if spent > budget and i < count then
			busy += spent
			task.synchronize()
			RunService.Heartbeat:Wait()
			task.desynchronize()
			started = os.clock()
		end
	end
	busy += os.clock() - started
	task.synchronize()
	return busy
end

return function(actor: Actor, results: BindableEvent): ()
	local worker: number = actor:GetAttribute("Worker") :: number
	local budget: number = actor:GetAttribute("Budget") :: number
	local world: BounceTracing.World? = nil
	local places: { Vector3 } = {}
	local probes: { BounceTracing.Probe | false } = {} -- false: stuck inside something
	local cells: BounceTracing.Grid? = nil
	local light: { number } = {} -- at each probe: red, green, blue, red, ...

	actor:BindToMessage("World", function(sent: BounceTracing.World): ()
		world = sent
	end)

	-- Finds out what each probe can see. Values: whether it can be used.
	actor:BindToMessageParallel("Look", function(turn: number, positions: { Vector3 }, checkSky: boolean): ()
		local current: BounceTracing.World = assert(world, "no world yet")
		places = positions
		local usable: { boolean } = table.create(#positions, false)
		local seconds: number = pace(budget, #positions, function(i: number): ()
			local at: Vector3 = positions[i]
			local probe: BounceTracing.Probe? = BounceTracing.look(current, at.X, at.Y, at.Z, checkSky)
			probes[i] = probe or false
			usable[i] = probe ~= nil
		end)
		results:Fire(worker, turn, seconds, usable)
	end)

	-- Works out where each probe borrows light from. Values: one list per probe.
	actor:BindToMessageParallel("Borrow", function(turn: number, grid: BounceTracing.Grid): ()
		local current: BounceTracing.World = assert(world, "no world yet")
		cells = grid
		local lists: { { number } } = table.create(#probes)
		local seconds: number = pace(budget, #probes, function(i: number): ()
			local probe: BounceTracing.Probe | false = probes[i]
			lists[i] = if probe then BounceTracing.borrow(current, probe, places[i], grid) else {}
		end)
		results:Fire(worker, turn, seconds, lists)
	end)

	-- Works out the light at each probe. Values: red, green, blue, red, green, ...
	actor:BindToMessageParallel("Gather", function(turn: number, sky: BounceTracing.Sky): ()
		local current: BounceTracing.World = assert(world, "no world yet")
		light = table.create(#probes * 3, 0)
		local seconds: number = pace(budget, #probes, function(i: number): ()
			local probe: BounceTracing.Probe | false = probes[i]
			if probe then
				light[i * 3 - 2], light[i * 3 - 1], light[i * 3] = BounceTracing.gather(current, probe, sky)
			end
		end)
		results:Fire(worker, turn, seconds, light)
	end)

	-- Takes parts out of the still map, because they have been tagged as moving since
	-- it was read. Values: the corners of where they were.
	actor:BindToMessageParallel("Lift", function(turn: number, lifted: { number }): ()
		local current: BounceTracing.World = assert(world, "no world yet")
		local gone: { [number]: boolean } = {}
		for _, surface: number in lifted do
			gone[surface] = true
		end
		local low: Vector3 = Vector3.one * math.huge
		local high: Vector3 = -low
		local count: number = current.scene.triangleCount
		local seconds: number = pace(budget, math.ceil(count / STRETCH), function(i: number): ()
			local a: Vector3, b: Vector3 = RayTracer.remove(
				current.scene,
				current.surfaceOf,
				gone,
				(i - 1) * STRETCH,
				math.min(i * STRETCH, count)
			)
			low, high = low:Min(a), high:Max(b)
		end)
		results:Fire(worker, turn, seconds, { low = low, high = high })
	end)

	-- Takes in moving parts that have changed, and redoes only what that affects.
	-- Values: the light at every probe, and the probes that now borrow differently.
	actor:BindToMessageParallel(
		"Move",
		function(turn: number, moving: BounceTracing.Solid, boxes: { Vector3 }, sky: BounceTracing.Sky): ()
			local current: BounceTracing.World = assert(world, "no world yet")
			current.moving = moving
			local relinked: { { index: number, list: { number } } } = {}
			local seconds: number = pace(budget, #probes, function(i: number): ()
				local probe: BounceTracing.Probe | false = probes[i]
				if not probe then
					return
				end
				local at: Vector3 = places[i]
				local newView: boolean, newLinks: boolean, newLight: boolean =
					BounceTracing.affected(current, probe, at, cells, boxes, sky)
				if newView then
					probe = BounceTracing.look(current, at.X, at.Y, at.Z, probe.sky ~= nil, probe) or probe
					probes[i] = probe
				end
				if newLinks and cells then
					table.insert(relinked, { index = i, list = BounceTracing.borrow(current, probe, at, cells) })
				end
				if newLight then
					light[i * 3 - 2], light[i * 3 - 1], light[i * 3] = BounceTracing.gather(current, probe, sky)
				end
			end)
			results:Fire(worker, turn, seconds, { light = light, relinked = relinked })
		end
	)

	results:Fire(worker, 0, 0, {})
end
