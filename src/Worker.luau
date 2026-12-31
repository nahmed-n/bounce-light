--!strict
-- What each tracing thread does. BounceLight sends it the world and a share of
-- the probes, then asks for light as the sky changes. Answers go back through
-- the results event: worker, turn, seconds spent, values.
local RunService = game:GetService("RunService")

local BounceTracing = require(script.Parent.BounceTracing)

local FRAME_BUDGET: number = 0.002 -- seconds of tracing per frame on each thread

-- Runs work(i) for each i in parallel, a little each frame. Ends in serial.
local function pace(count: number, work: (number) -> ()): number
	local busy: number = 0
	local started: number = os.clock()
	for i = 1, count do
		work(i)
		local spent: number = os.clock() - started
		if spent > FRAME_BUDGET and i < count then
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
	local world: BounceTracing.World? = nil
	local places: { Vector3 } = {}
	local probes: { BounceTracing.Probe | false } = {} -- false: stuck inside something

	actor:BindToMessage("World", function(sent: BounceTracing.World): ()
		world = sent
	end)

	-- Finds out what each probe can see. Values: whether it can be used.
	actor:BindToMessageParallel("Look", function(turn: number, positions: { Vector3 }, checkSky: boolean): ()
		local current: BounceTracing.World = assert(world, "no world yet")
		places = positions
		local usable: { boolean } = table.create(#positions, false)
		local seconds: number = pace(#positions, function(i: number): ()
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
		local lists: { { number } } = table.create(#probes)
		local seconds: number = pace(#probes, function(i: number): ()
			local probe: BounceTracing.Probe | false = probes[i]
			lists[i] = if probe then BounceTracing.borrow(current, probe, places[i], grid) else {}
		end)
		results:Fire(worker, turn, seconds, lists)
	end)

	-- Works out the light at each probe. Values: red, green, blue, red, green, ...
	actor:BindToMessageParallel("Gather", function(turn: number, sky: BounceTracing.Sky): ()
		local current: BounceTracing.World = assert(world, "no world yet")
		local light: { number } = table.create(#probes * 3, 0)
		local seconds: number = pace(#probes, function(i: number): ()
			local probe: BounceTracing.Probe | false = probes[i]
			if probe then
				light[i * 3 - 2], light[i * 3 - 1], light[i * 3] = BounceTracing.gather(current, probe, sky)
			end
		end)
		results:Fire(worker, turn, seconds, light)
	end)

	results:Fire(worker, 0, 0, {})
end
