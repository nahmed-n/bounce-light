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
	local probes: { [number]: BounceTracing.Probe | false } = {} -- false: stuck inside something; nil: not looked yet
	local cells: BounceTracing.Grid? = nil
	local light: { number } = {} -- at each probe: red, green, blue, red, ...

	-- The map arrives in pieces, as a big one would hold up a frame
	local arriving: { [string]: buffer } = {}
	actor:BindToMessage("Reserve", function(name: string, bytes: number): ()
		arriving[name] = buffer.create(bytes)
	end)

	actor:BindToMessage("Piece", function(name: string, at: number, piece: buffer): ()
		buffer.copy(arriving[name], at, piece)
	end)

	actor:BindToMessage("World", function(
		triangleCount: number,
		nodeCount: number,
		moving: BounceTracing.Solid?,
		positions: { Vector3 }
	): ()
		world = {
			scene = {
				nodes = arriving.nodes,
				triangles = arriving.triangles,
				order = arriving.order,
				triangleCount = triangleCount,
				nodeCount = nodeCount,
			},
			surfaceOf = arriving.surfaceOf,
			surfaces = arriving.surfaces,
			moving = moving,
		}
		table.clear(arriving)
		places = positions
		light = table.create(#positions * 3, 0)
	end)

	actor:BindToMessage("Grid", function(sent: BounceTracing.Grid): ()
		cells = sent
	end)

	-- The next three each take a list of probes to work on.
	-- Finds out what each can see. Values: whether it can be used.
	actor:BindToMessageParallel("Look", function(turn: number, list: { number }, checkSky: boolean): ()
		local current: BounceTracing.World = assert(world, "no world yet")
		local usable: { boolean } = table.create(#list, false)
		local seconds: number = pace(budget, #list, function(i: number): ()
			local at: Vector3 = places[list[i]]
			local probe: BounceTracing.Probe? = BounceTracing.look(current, at.X, at.Y, at.Z, checkSky)
			probes[list[i]] = probe or false
			usable[i] = probe ~= nil
		end)
		results:Fire(worker, turn, seconds, usable)
	end)

	-- Works out where each probe borrows light from. Values: one list per probe.
	actor:BindToMessageParallel("Borrow", function(turn: number, list: { number }): ()
		local current: BounceTracing.World = assert(world, "no world yet")
		local grid: BounceTracing.Grid = assert(cells, "no grid yet")
		local lists: { { number } } = table.create(#list)
		local seconds: number = pace(budget, #list, function(i: number): ()
			local probe: (BounceTracing.Probe | false)? = probes[list[i]]
			lists[i] = if probe then BounceTracing.borrow(current, probe, places[list[i]], grid) else {}
		end)
		results:Fire(worker, turn, seconds, lists)
	end)

	-- Works out the light at each probe. Values: red, green, blue, red, green, ...
	actor:BindToMessageParallel("Gather", function(turn: number, list: { number }, sky: BounceTracing.Sky): ()
		local current: BounceTracing.World = assert(world, "no world yet")
		local values: { number } = table.create(#list * 3, 0)
		local seconds: number = pace(budget, #list, function(i: number): ()
			local index: number = list[i]
			local probe: (BounceTracing.Probe | false)? = probes[index]
			if probe then
				light[index * 3 - 2], light[index * 3 - 1], light[index * 3] = BounceTracing.gather(current, probe, sky)
				table.move(light, index * 3 - 2, index * 3, i * 3 - 2, values)
			end
		end)
		results:Fire(worker, turn, seconds, values)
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

	actor:BindToMessage("Solid", function(moving: BounceTracing.Solid): ()
		assert(world, "no world yet").moving = moving
	end)

	-- Takes in moving parts that have changed, and redoes only what that affects, for a
	-- list of probes. Values: the light at each, and where it borrows from if that changed.
	actor:BindToMessageParallel(
		"Move",
		function(turn: number, list: { number }, boxes: { Vector3 }, sky: BounceTracing.Sky): ()
			local current: BounceTracing.World = assert(world, "no world yet")
			local values: { number } = table.create(#list * 3, 0)
			local links: { { number } | false } = table.create(#list, false)
			local seconds: number = pace(budget, #list, function(i: number): ()
				local index: number = list[i]
				local probe: (BounceTracing.Probe | false)? = probes[index]
				if not probe then
					return
				end
				local at: Vector3 = places[index]
				local newView: boolean, newLinks: boolean, newLight: boolean =
					BounceTracing.affected(current, probe, at, cells, boxes, sky)
				if newView then
					probe = BounceTracing.look(current, at.X, at.Y, at.Z, probe.sky ~= nil, probe) or probe
					probes[index] = probe
				end
				if newLinks and cells then
					links[i] = BounceTracing.borrow(current, probe, at, cells)
				end
				if newLight then
					light[index * 3 - 2], light[index * 3 - 1], light[index * 3] = BounceTracing.gather(current, probe, sky)
				end
				table.move(light, index * 3 - 2, index * 3, i * 3 - 2, values)
			end)
			results:Fire(worker, turn, seconds, { light = values, links = links })
		end
	)

	results:Fire(worker, 0, 0, {})
end
