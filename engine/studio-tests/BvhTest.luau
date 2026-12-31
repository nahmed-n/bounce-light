--!strict
--!native
--!optimize 2
-- Builds a 20,000-triangle scene, traces 100,000 rays with the generated tracer
-- and returns the results as text for tests/compare_bvh.cpp.
--   require(game.ServerStorage.LightingEngine.BvhTest)()
local EncodingService = game:GetService("EncodingService")

local Bvh = require(script.Parent.Generated.Bvh)

local TRIANGLES: number = 20000
local RAYS: number = 100000

-- ---------- shared inputs (keep in step with compare_bvh.cpp) ----------
local state: number = 1

local function unit(): number
	state = bit32.bxor(state, bit32.lshift(state, 13))
	state = bit32.bxor(state, bit32.rshift(state, 17))
	state = bit32.bxor(state, bit32.lshift(state, 5))
	return bit32.rshift(state, 8) / 16777216
end

local function range(low: number, high: number): number
	return low + (high - low) * unit()
end

local function makeScene(): buffer
	state = 4004
	local out: buffer = buffer.create(TRIANGLES * 36)
	local ground: { number } = { -200, 0, -200, 200, 0, 200, 200, 0, -200, -200, 0, -200, -200, 0, 200, 200, 0, 200 }
	for i, value: number in ground do
		buffer.writef32(out, i * 4 - 4, value)
	end
	for i = 2, TRIANGLES - 1 do
		local x: number = range(-150, 150)
		local y: number = range(0, 60)
		local z: number = range(-150, 150)
		for corner = 0, 2 do
			local at: number = i * 36 + corner * 12
			local dx: number = range(-5, 5)
			local dy: number = range(-5, 5)
			local dz: number = range(-5, 5)
			buffer.writef32(out, at, x + dx)
			buffer.writef32(out, at + 4, y + dy)
			buffer.writef32(out, at + 8, z + dz)
		end
	end
	return out
end

local function makeRays(): buffer
	state = 5005
	local out: buffer = buffer.create(RAYS * 24)
	for i = 0, RAYS - 1 do
		local at: number = i * 24
		buffer.writef32(out, at, range(-150, 150))
		buffer.writef32(out, at + 4, range(1, 70))
		buffer.writef32(out, at + 8, range(-150, 150))
		local x: number = range(-1, 1)
		local y: number = range(-1, 1)
		local z: number = range(-1, 1)
		local length: number = math.sqrt(x * x + y * y + z * z)
		buffer.writef32(out, at + 12, x / length)
		buffer.writef32(out, at + 16, y / length)
		buffer.writef32(out, at + 20, z / length)
	end
	return out
end

local function checksum(values: buffer): number
	local hash: number = 0
	for at = 0, buffer.len(values) - 4, 4 do
		hash = bit32.bxor(bit32.lrotate(hash, 5), buffer.readu32(values, at))
	end
	return hash
end

local function readVector(from: buffer, at: number): vector
	return vector.create(buffer.readf32(from, at), buffer.readf32(from, at + 4), buffer.readf32(from, at + 8))
end

return function(): string
	local corners: buffer = makeScene()
	local rays: buffer = makeRays()
	local order: buffer = buffer.create(TRIANGLES * 4)
	local nodes: buffer = buffer.create(TRIANGLES * 2 * 32)
	local triangles: buffer = buffer.create(TRIANGLES * 36)

	local started: number = os.clock()
	local centres: buffer = buffer.create(TRIANGLES * 12)
	local jobs: buffer = buffer.create(128 * 12)
	local pause: buffer = buffer.create(60)
	Bvh.prepare(corners, centres, order, 0, TRIANGLES)
	local waiting: number, nodeCount: number = Bvh.begin(jobs, pause, TRIANGLES)
	while waiting > 0 do
		waiting, nodeCount = Bvh.buildSome(corners, centres, order, nodes, jobs, pause, waiting, nodeCount, 5000)
	end
	Bvh.pack(corners, order, triangles, 0, TRIANGLES)
	local buildTime: number = os.clock() - started

	-- All the distances, then all the triangles
	local results: buffer = buffer.create(RAYS * 8)
	started = os.clock()
	for i = 0, RAYS - 1 do
		local at: number = i * 24
		local distance: number, triangle: number =
			Bvh.trace(nodes, triangles, readVector(rays, at), readVector(rays, at + 12), 5000, false)
		buffer.writef32(results, i * 4, distance)
		buffer.writei32(
			results,
			(RAYS + i) * 4,
			if triangle < 0 then -1 else buffer.readi32(order, triangle * 4)
		)
	end
	local traceTime: number = os.clock() - started

	-- Stopping at the first hit must never change whether there is one
	local shadowErrors: number = 0
	for i = 0, RAYS - 1 do
		local at: number = i * 24
		local _, blocker: number =
			Bvh.trace(nodes, triangles, readVector(rays, at), readVector(rays, at + 12), 5000, true)
		if (blocker >= 0) ~= (buffer.readi32(results, (RAYS + i) * 4) >= 0) then
			shadowErrors += 1
		end
	end

	local sum: number = bit32.bxor(checksum(corners), checksum(rays))
	local note: string = string.format(
		"nodes %d, shadow errors %d, build %.0f ms, trace %.2f us/ray",
		nodeCount,
		shadowErrors,
		buildTime * 1000,
		traceTime / RAYS * 1e6
	)
	local encoded: string = buffer.tostring(EncodingService:Base64Encode(results))
	return `<note>{note}</note><sum>{sum}</sum><data>{encoded}</data>`
end
