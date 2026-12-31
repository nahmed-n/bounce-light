--!strict
--!native
--!optimize 2
-- Runs one kernel on 100,000 rays and returns the results as text for
-- tests/compare.cpp, which builds the same rays and checks every answer.
--   require(game.ServerStorage.LightingEngine.KernelTest)("sphere")
local EncodingService = game:GetService("EncodingService")

local Intersect = require(script.Parent.Intersect)

export type Kind = "sphere" | "box" | "triangle"

local RAYS: number = 100000

-- ---------- shared inputs (keep in step with compare.cpp) ----------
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

local function makeInputs(kind: Kind): (buffer, number)
	local stride: number = if kind == "sphere" then 10 elseif kind == "box" then 12 else 15
	state = if kind == "sphere" then 1001 elseif kind == "box" then 2002 else 3003
	local out: buffer = buffer.create(RAYS * stride * 4)
	local shape: { number } = table.create(9, 0)
	local centre: { number } = table.create(3, 0)
	local target: { number } = table.create(3, 0)
	local origin: { number } = table.create(3, 0)
	local direction: { number } = table.create(3, 0)
	for i = 0, RAYS - 1 do
		local reach: number
		for k = 1, 3 do
			centre[k] = range(-64, 64)
		end
		if kind == "sphere" then
			local radius: number = range(1, 17)
			for k = 1, 3 do
				shape[k] = centre[k]
			end
			shape[4] = radius
			reach = radius
		elseif kind == "box" then
			for k = 1, 3 do
				local half: number = range(0.5, 16)
				shape[k] = centre[k] - half
				shape[k + 3] = centre[k] + half
			end
			reach = 12
		else
			for k = 1, 3 do
				shape[k] = centre[k] + range(-12, 12)
			end
			for k = 1, 3 do
				shape[k + 3] = centre[k] + range(-12, 12) - shape[k]
			end
			for k = 1, 3 do
				shape[k + 6] = centre[k] + range(-12, 12) - shape[k]
			end
			reach = 5
		end
		for k = 1, 3 do
			target[k] = centre[k] + range(-reach, reach)
		end
		for k = 1, 3 do
			origin[k] = range(-64, 64)
		end
		if i % 64 == 0 then -- some rays run exactly along an axis
			local axis: number = (i // 64) % 3 + 1
			for k = 1, 3 do
				direction[k] = if k == axis then 1 else 0
				origin[k] = target[k] - direction[k] * 40
			end
		else
			for k = 1, 3 do
				direction[k] = target[k] - origin[k]
			end
			local length: number =
				math.sqrt(direction[1] * direction[1] + direction[2] * direction[2] + direction[3] * direction[3])
			for k = 1, 3 do
				direction[k] /= length
			end
		end
		local to: number = i * stride * 4
		for k = 1, 3 do
			buffer.writef32(out, to + k * 4 - 4, origin[k])
			buffer.writef32(out, to + k * 4 + 8, direction[k])
		end
		for k = 1, stride - 6 do
			buffer.writef32(out, to + k * 4 + 20, shape[k])
		end
	end
	return out, stride
end

local function checksum(values: buffer): number
	local hash: number = 0
	for at = 0, buffer.len(values) - 4, 4 do
		hash = bit32.bxor(bit32.lrotate(hash, 5), buffer.readu32(values, at))
	end
	return hash
end

-- ---------- running the kernels ----------
local function readVector(from: buffer, at: number): vector
	return vector.create(buffer.readf32(from, at), buffer.readf32(from, at + 4), buffer.readf32(from, at + 8))
end

local function run(kind: Kind, inputs: buffer, stride: number, results: buffer): ()
	local bytes: number = stride * 4
	for i = 0, RAYS - 1 do
		local at: number = i * bytes
		local origin: vector = readVector(inputs, at)
		local direction: vector = readVector(inputs, at + 12)
		local first: vector = readVector(inputs, at + 24)
		local distance: number
		if kind == "sphere" then
			distance = Intersect.hitSphere(origin, direction, first, buffer.readf32(inputs, at + 36))
		elseif kind == "box" then
			distance =
				Intersect.hitBox(origin, Intersect.inverseDirection(direction), first, readVector(inputs, at + 36))
		else
			distance = Intersect.hitTriangle(
				origin,
				direction,
				first,
				readVector(inputs, at + 36),
				readVector(inputs, at + 48)
			)
		end
		buffer.writef32(results, i * 4, distance)
	end
end

return function(kind: Kind): string
	local inputs: buffer, stride: number = makeInputs(kind)
	local results: buffer = buffer.create(RAYS * 4)
	local started: number = os.clock()
	run(kind, inputs, stride, results)
	local nanoseconds: number = (os.clock() - started) / RAYS * 1e9
	local encoded: string = buffer.tostring(EncodingService:Base64Encode(results))
	return `<kind>{kind}</kind><sum>{checksum(inputs)}</sum><ns>{math.round(nanoseconds)}</ns><data>{encoded}</data>`
end
