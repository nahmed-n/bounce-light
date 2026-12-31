--!strict
--!native
--!optimize 2
-- Measures how much solid 200,000 rays pass through, half in a ball and half in
-- a six-armed jack, and returns the results as text for tests/compare_thickness.cpp.
--   require(game.ServerStorage.LightingEngine.ThicknessTest)()
local EncodingService = game:GetService("EncodingService")

local Bvh = require(script.Parent.Generated.Bvh)

local RAYS: number = 100000
local DETAIL: number = 32 -- squares along each side of the cube the shapes start from
local RADIUS: number = 5
local GAP: number = 0.01

-- ---------- shared inputs (keep in step with compare_thickness.cpp) ----------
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

local function makeShape(jack: boolean): (buffer, number)
	local count: number = DETAIL * DETAIL * 12
	local out: buffer = buffer.create(count * 36)
	local at: number = 0
	local c: { number } = { 0, 0, 0 }
	local function addPoint(side: number, axis: number, u: number, v: number): ()
		c[axis + 1] = side
		c[(axis + 1) % 3 + 1] = u
		c[(axis + 2) % 3 + 1] = v
		local length: number = math.sqrt(c[1] * c[1] + c[2] * c[2] + c[3] * c[3])
		local x: number = c[1] / length
		local y: number = c[2] / length
		local z: number = c[3] / length
		local arms: number = x * x * x * x + y * y * y * y + z * z * z * z
		local radius: number = if jack then 6 * arms * arms else RADIUS
		buffer.writef32(out, at, x * radius)
		buffer.writef32(out, at + 4, y * radius)
		buffer.writef32(out, at + 8, z * radius)
		at += 12
	end
	for axis = 0, 2 do
		for side = -1, 1, 2 do
			for i = 0, DETAIL - 1 do
				for j = 0, DETAIL - 1 do
					local u0: number = 2 * i / DETAIL - 1
					local u1: number = 2 * (i + 1) / DETAIL - 1
					local v0: number = 2 * j / DETAIL - 1
					local v1: number = 2 * (j + 1) / DETAIL - 1
					local us: { number } = { u0, u1, u1, u0, u1, u0 }
					local vs: { number } = { v0, v0, v1, v0, v1, v1 }
					for k = 0, 5 do
						local from: number = if side > 0 then k else k // 3 * 3 + 2 - k % 3
						addPoint(side, axis, us[from + 1], vs[from + 1])
					end
				end
			end
		end
	end
	return out, count
end

local function makeRays(shape: buffer, count: number): buffer
	state = 6006
	local out: buffer = buffer.create(RAYS * 24)
	for i = 0, RAYS - 1 do
		local from: number = math.floor(unit() * count) * 36
		local s: number = unit()
		local t: number = unit()
		if s + t > 1 then
			s = 1 - s
			t = 1 - t
		end
		local ax: number = buffer.readf32(shape, from)
		local ay: number = buffer.readf32(shape, from + 4)
		local az: number = buffer.readf32(shape, from + 8)
		local bx: number = buffer.readf32(shape, from + 12) - ax
		local by: number = buffer.readf32(shape, from + 16) - ay
		local bz: number = buffer.readf32(shape, from + 20) - az
		local cx: number = buffer.readf32(shape, from + 24) - ax
		local cy: number = buffer.readf32(shape, from + 28) - ay
		local cz: number = buffer.readf32(shape, from + 32) - az
		local nx: number = by * cz - bz * cy
		local ny: number = bz * cx - bx * cz
		local nz: number = bx * cy - by * cx
		local length: number = math.sqrt(nx * nx + ny * ny + nz * nz)
		local dx: number = range(-1, 1)
		local dy: number = range(-1, 1)
		local dz: number = range(-1, 1)
		local size: number = math.sqrt(dx * dx + dy * dy + dz * dz)
		if dx * nx + dy * ny + dz * nz > 0 then
			size = -size
		end
		local at: number = i * 24
		buffer.writef32(out, at, ax + bx * s + cx * t - nx / length * GAP)
		buffer.writef32(out, at + 4, ay + by * s + cy * t - ny / length * GAP)
		buffer.writef32(out, at + 8, az + bz * s + cz * t - nz / length * GAP)
		buffer.writef32(out, at + 12, dx / size)
		buffer.writef32(out, at + 16, dy / size)
		buffer.writef32(out, at + 20, dz / size)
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

-- Writes one distance per ray, or -1 for a ray that clipped an edge
local function measure(shape: buffer, count: number, rays: buffer, results: buffer, start: number): number
	local order: buffer = buffer.create(count * 4)
	local nodes: buffer = buffer.create(count * 2 * 32)
	local triangles: buffer = buffer.create(count * 36)
	local centres: buffer = buffer.create(count * 12)
	local jobs: buffer = buffer.create(128 * 12)
	local pause: buffer = buffer.create(60)
	Bvh.prepare(shape, centres, order, 0, count)
	local waiting: number, nodeCount: number = Bvh.begin(jobs, pause, count)
	while waiting > 0 do
		waiting, nodeCount = Bvh.buildSome(shape, centres, order, nodes, jobs, pause, waiting, nodeCount, 5000)
	end
	Bvh.pack(shape, order, triangles, 0, count)

	local started: number = os.clock()
	for i = 0, RAYS - 1 do
		local at: number = i * 24
		local distance: number, exits: number =
			Bvh.thickness(nodes, triangles, readVector(rays, at), readVector(rays, at + 12))
		buffer.writef32(results, start + i * 4, if exits == 1 then distance else -1)
	end
	return (os.clock() - started) / RAYS * 1e6
end

return function(): string
	local results: buffer = buffer.create(RAYS * 8)
	local ball: buffer, count: number = makeShape(false)
	local ballRays: buffer = makeRays(ball, count)
	local ballTime: number = measure(ball, count, ballRays, results, 0)
	local jack: buffer = makeShape(true)
	local jackRays: buffer = makeRays(jack, count)
	local jackTime: number = measure(jack, count, jackRays, results, RAYS * 4)

	local sum: number = bit32.bxor(
		checksum(ball),
		checksum(ballRays),
		bit32.lshift(checksum(jack), 1),
		bit32.lshift(checksum(jackRays), 2)
	)
	local note: string = string.format("ball %.2f us/ray, jack %.2f us/ray", ballTime, jackTime)
	local encoded: string = buffer.tostring(EncodingService:Base64Encode(results))
	return `<note>{note}</note><sum>{sum}</sum><data>{encoded}</data>`
end
