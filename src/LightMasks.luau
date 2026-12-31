--!strict
--!native
--!optimize 2
-- Works out how much sunlight gets through each point of a mesh, once for each of
-- 32 sun directions. Each result is a square mask laid out by the mesh's texture
-- coordinates: 255 where all the light gets through, 0 where none does. The game
-- blends the nearest few. Refuses meshes that would give wrong answers.
local RayTracer = require(script.Parent.RayTracer)

export type Shape = {
	points: { vector }, -- in studs, at the part's size
	uvs: { vector }, -- 0 to 1, from the top left
	corners: { number }, -- three point numbers per triangle
	uvCorners: { number }, -- three uv numbers per triangle
}

local DIRECTIONS: number = 32 -- TranslucencyClient spreads them the same way
local MAX_OVERLAP: number = 0.02 -- share of pixels that two triangles may both claim
local SOFT_EDGE: number = 0.15 -- fades the glow in over about 9 degrees where the shaded side starts
local STITCH_ROUNDS: number = 40
local EDGE_CHECK: number = 64 -- mask size used to look for overlaps

local LightMasks = { DIRECTIONS = DIRECTIONS }

-- Gives every point in the same place the same number, because meshes repeat
-- points along texture seams and sharp edges
local function weld(points: { vector }): ({ number }, number, number)
	local low: vector = vector.one * math.huge
	local high: vector = -low
	for _, point: vector in points do
		low = vector.min(low, point)
		high = vector.max(high, point)
	end
	local size: number = vector.magnitude(high - low)
	local grid: number = math.max(size * 1e-5, 1e-6)
	local numberOf: { [vector]: number } = {}
	local welded: { number } = {}
	local count: number = 0
	for i, point: vector in points do
		local key: vector = vector.floor((point - low) / grid + vector.one * 0.5)
		local number: number? = numberOf[key]
		if not number then
			count += 1
			number = count
			numberOf[key] = count
		end
		welded[i] = number :: number
	end
	return welded, count, size
end

-- Runs visit(x, y, a, b, c) for every pixel whose centre is inside a triangle,
-- where a, b and c are how close it is to each corner
local function eachPixel(
	size: number,
	uvA: vector,
	uvB: vector,
	uvC: vector,
	visit: (x: number, y: number, a: number, b: number, c: number) -> ()
): ()
	local ax: number, ay: number = uvA.x * size - 0.5, uvA.y * size - 0.5
	local bx: number, by: number = uvB.x * size - 0.5, uvB.y * size - 0.5
	local cx: number, cy: number = uvC.x * size - 0.5, uvC.y * size - 0.5
	local area: number = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
	if math.abs(area) < 1e-12 then
		return
	end
	for y = math.max(math.ceil(math.min(ay, by, cy)), 0), math.min(math.floor(math.max(ay, by, cy)), size - 1) do
		for x = math.max(math.ceil(math.min(ax, bx, cx)), 0), math.min(math.floor(math.max(ax, bx, cx)), size - 1) do
			local b: number = ((x - ax) * (cy - ay) - (y - ay) * (cx - ax)) / area
			local c: number = ((bx - ax) * (y - ay) - (by - ay) * (x - ax)) / area
			if b >= 0 and c >= 0 and b + c <= 1 then
				visit(x, y, 1 - b - c, b, c)
			end
		end
	end
end

-- Says what is wrong with a mesh in plain words, or nil if it can be baked
function LightMasks.problem(shape: Shape): string?
	local points: { vector } = shape.points
	local corners: { number } = shape.corners
	local welded: { number }, count: number = weld(points)
	local sidesOf: { [number]: number } = {} -- edge -> triangles using it
	local balance: { [number]: number } = {} -- edge -> uses one way minus the other
	local volume: number = 0
	for at = 1, #corners, 3 do
		local a: number, b: number, c: number = corners[at], corners[at + 1], corners[at + 2]
		volume += vector.dot(points[a], vector.cross(points[b], points[c]))
		local ends: { number } = { welded[a], welded[b], welded[c] }
		if ends[1] == ends[2] or ends[2] == ends[3] or ends[3] == ends[1] then
			continue -- squashed flat, so its neighbours already meet
		end
		for k = 1, 3 do
			local from: number, to: number = ends[k], ends[k % 3 + 1]
			local key: number = math.min(from, to) * (count + 1) + math.max(from, to)
			sidesOf[key] = (sidesOf[key] or 0) + 1
			balance[key] = (balance[key] or 0) + (if from < to then 1 else -1)
		end
	end
	local open: number, twisted: number = 0, 0
	for key, sides: number in sidesOf do
		if sides % 2 == 1 then
			open += 1
		elseif balance[key] ~= 0 then
			twisted += 1
		end
	end
	if open > 0 then
		return `it has a hole: {open} edges belong to only one triangle`
	elseif twisted > 0 then
		return `some triangles face the wrong way, at {twisted} edges`
	elseif volume <= 0 then
		return "it is inside out, or completely flat"
	end

	local uvs: { vector } = shape.uvs
	local uvCorners: { number } = shape.uvCorners
	local uses: buffer = buffer.create(EDGE_CHECK * EDGE_CHECK)
	local covered: number, shared: number = 0, 0
	for at = 1, #uvCorners, 3 do
		for k = 0, 2 do
			local uv: vector = uvs[uvCorners[at + k]]
			if not (uv.x > -0.001 and uv.x < 1.001 and uv.y > -0.001 and uv.y < 1.001) then
				return "its texture coordinates go outside the image"
			end
		end
		eachPixel(EDGE_CHECK, uvs[uvCorners[at]], uvs[uvCorners[at + 1]], uvs[uvCorners[at + 2]], function(x, y, a, b, c): ()
			if math.min(a, b, c) < 1e-4 then
				return -- on an edge, where neighbours are allowed to meet
			end
			local pixel: number = y * EDGE_CHECK + x
			local before: number = buffer.readu8(uses, pixel)
			if before == 0 then
				covered += 1
			elseif before == 1 then
				shared += 1
			end
			buffer.writeu8(uses, pixel, math.min(before + 1, 2))
		end)
	end
	if covered < 16 then
		return "it has no usable texture coordinates"
	elseif shared > covered * MAX_OVERLAP then
		return `its texture coordinates overlap, on {math.round(shared / covered * 100)}% of the image`
	end
	return nil
end

-- The four pixels the graphics card blends at a point, and how much of each
local function blend(size: number, uv: vector): (number, number, number, number, number)
	local x: number = math.clamp(uv.x * size - 0.5, 0, size - 1)
	local y: number = math.clamp(uv.y * size - 0.5, 0, size - 1)
	local left: number = math.min(math.floor(x), size - 2)
	local top: number = math.min(math.floor(y), size - 2)
	local fx: number, fy: number = x - left, y - top
	return top * size + left + 1, (1 - fx) * (1 - fy), fx * (1 - fy), (1 - fx) * fy, fx * fy
end

-- Where the image is cut, the same line on the mesh is drawn from two places.
-- Lists pairs of image points that must match, eleven numbers each: the first
-- pixel on both sides, four weights for each, and a step size.
local function findSeams(size: number, shape: Shape, welded: { number }, count: number): { number }
	local uvs: { vector } = shape.uvs
	local seen: { [number]: { vector } } = {} -- edge -> its two ends in the image
	local seams: { number } = {}
	for at = 1, #shape.corners, 3 do
		for k = 0, 2 do
			local from: number, to: number = at + k, at + (k + 1) % 3
			local a: number, b: number = welded[shape.corners[from]], welded[shape.corners[to]]
			if a == b then
				continue
			end
			if a > b then
				a, b = b, a
				from, to = to, from
			end
			local start: vector, finish: vector = uvs[shape.uvCorners[from]], uvs[shape.uvCorners[to]]
			local key: number = a * (count + 1) + b
			local other: { vector }? = seen[key]
			if not other then
				seen[key] = { start, finish }
			elseif other[1] ~= start or other[2] ~= finish then
				local longest: number =
					math.max(vector.magnitude(finish - start), vector.magnitude(other[2] - other[1])) * size
				local steps: number = math.ceil(longest * 2) + 1
				for step = 0, steps do
					local along: number = step / steps
					local p: number, p1: number, p2: number, p3: number, p4: number =
						blend(size, start + (finish - start) * along)
					local q: number, q1: number, q2: number, q3: number, q4: number =
						blend(size, other[1] + (other[2] - other[1]) * along)
					local squares: number = p1 * p1 + p2 * p2 + p3 * p3 + p4 * p4 + q1 * q1 + q2 * q2 + q3 * q3 + q4 * q4
					local first: number = #seams
					seams[first + 1], seams[first + 2], seams[first + 3] = p, q, 1 / squares
					seams[first + 4], seams[first + 5], seams[first + 6], seams[first + 7] = p1, p2, p3, p4
					seams[first + 8], seams[first + 9], seams[first + 10], seams[first + 11] = q1, q2, q3, q4
				end
			end
		end
	end
	return seams
end

-- Nudges the pixels on both sides of every seam, as little as possible, until
-- they agree
local function stitch(light: { number }, size: number, seams: { number }): ()
	for _ = 1, STITCH_ROUNDS do
		for i = 1, #seams, 11 do
			local p: number, q: number = seams[i], seams[i + 1]
			local p1: number, p2: number, p3: number, p4: number = seams[i + 3], seams[i + 4], seams[i + 5], seams[i + 6]
			local q1: number, q2: number, q3: number, q4: number = seams[i + 7], seams[i + 8], seams[i + 9], seams[i + 10]
			local step: number = seams[i + 2]
				* (
					light[p] * p1
					+ light[p + 1] * p2
					+ light[p + size] * p3
					+ light[p + size + 1] * p4
					- light[q] * q1
					- light[q + 1] * q2
					- light[q + size] * q3
					- light[q + size + 1] * q4
				)
			light[p] -= step * p1
			light[p + 1] -= step * p2
			light[p + size] -= step * p3
			light[p + size + 1] -= step * p4
			light[q] += step * q1
			light[q + 1] += step * q2
			light[q + size] += step * q3
			light[q + size + 1] += step * q4
		end
	end
end

-- Spreads values past the edge of each island, because the graphics card blends
-- in neighbouring pixels. Pixels below zero are empty.
local function fill(light: { number }, size: number): ()
	local empty: { number } = {}
	for pixel, value: number in light do
		if value < 0 then
			table.insert(empty, pixel)
		end
	end
	if #empty == size * size then
		table.clear(empty)
		for pixel in light do
			light[pixel] = 0
		end
	end
	while #empty > 0 do
		local left: { number } = {}
		local filled: { [number]: number } = {}
		for _, pixel: number in empty do
			local x: number, y: number = (pixel - 1) % size, (pixel - 1) // size
			local total: number, weights: number = 0, 0
			for ny = math.max(y - 1, 0), math.min(y + 1, size - 1) do
				for nx = math.max(x - 1, 0), math.min(x + 1, size - 1) do
					local value: number = light[ny * size + nx + 1]
					if value >= 0 then
						local weight: number = if nx == x or ny == y then 2 else 1
						total += value * weight
						weights += weight
					end
				end
			end
			if weights > 0 then
				filled[pixel] = total / weights
			else
				table.insert(left, pixel)
			end
		end
		for pixel, value: number in filled do
			light[pixel] = value
		end
		empty = left
	end
end

-- The sun directions, spread evenly over a ball, as the part sees them
local directions: { vector } = {}
for i = 0, DIRECTIONS - 1 do
	local y: number = 1 - (i + 0.5) * 2 / DIRECTIONS
	local ring: number = math.sqrt(1 - y * y)
	local angle: number = i * 2.399963229728653
	directions[i + 1] = vector.create(math.cos(angle) * ring, y, math.sin(angle) * ring)
end

-- One byte per pixel, one whole mask after another. depth is how many studs light
-- travels before most of it is gone. rest() is called often. Check problem() first.
function LightMasks.bake(shape: Shape, size: number, depth: number, rest: () -> ()): buffer
	local points: { vector } = shape.points
	local corners: { number } = shape.corners
	local triangleCount: number = #corners // 3
	local flat: buffer = buffer.create(triangleCount * 36)
	for i, corner: number in corners do
		local point: vector = points[corner]
		buffer.writef32(flat, (i - 1) * 12, point.x)
		buffer.writef32(flat, (i - 1) * 12 + 4, point.y)
		buffer.writef32(flat, (i - 1) * 12 + 8, point.z)
	end
	local scene: RayTracer.Scene = RayTracer.build(flat, triangleCount, rest)

	local welded: { number }, count: number, extent: number = weld(points)
	local seams: { number } = findSeams(size, shape, welded, count)
	local normals: { vector } = table.create(count, vector.zero) -- smoothed, so triangles don't show
	for i = 1, triangleCount do
		local a: number, b: number, c: number = corners[i * 3 - 2], corners[i * 3 - 1], corners[i * 3]
		local facing: vector = vector.cross(points[b] - points[a], points[c] - points[a])
		normals[welded[a]] += facing
		normals[welded[b]] += facing
		normals[welded[c]] += facing
	end
	rest()

	local gap: number = extent * 0.0005
	local lights: { { number } } = {}
	for i = 1, DIRECTIONS do
		lights[i] = table.create(size * size, -1)
	end
	local done: buffer = buffer.create(size * size)
	for i = 1, triangleCount do
		local a: vector = points[corners[i * 3 - 2]]
		local b: vector = points[corners[i * 3 - 1]]
		local c: vector = points[corners[i * 3]]
		local facing: vector = vector.cross(b - a, c - a)
		if vector.magnitude(facing) == 0 then
			continue
		end
		facing = vector.normalize(facing)
		local nA: vector = vector.normalize(normals[welded[corners[i * 3 - 2]]])
		local nB: vector = vector.normalize(normals[welded[corners[i * 3 - 1]]])
		local nC: vector = vector.normalize(normals[welded[corners[i * 3]]])
		local uvs: { vector } = shape.uvs
		local uvCorners: { number } = shape.uvCorners
		eachPixel(size, uvs[uvCorners[i * 3 - 2]], uvs[uvCorners[i * 3 - 1]], uvs[uvCorners[i * 3]], function(x, y, wA, wB, wC): ()
			local pixel: number = y * size + x
			if buffer.readu8(done, pixel) == 1 then
				return
			end
			buffer.writeu8(done, pixel, 1)
			local origin: vector = a * wA + b * wB + c * wC - facing * gap
			local normal: vector = vector.normalize(nA * wA + nB * wB + nC * wC)
			for k, direction: vector in directions do
				local shaded: number = -vector.dot(direction, normal) / SOFT_EDGE
				if shaded <= 0 then
					lights[k][pixel + 1] = 0 -- faces the sun, so Roblox lights it already
				else
					local distance: number, exits: number = RayTracer.thickness(scene, origin, direction)
					if exits == 1 then
						lights[k][pixel + 1] = math.exp(-distance / depth) * math.min(shaded, 1)
					end
				end
			end
			rest()
		end)
	end

	local masks: buffer = buffer.create(size * size * DIRECTIONS)
	for k, light: { number } in lights do
		fill(light, size)
		rest()
		stitch(light, size, seams)
		for pixel, value: number in light do
			buffer.writeu8(masks, (k - 1) * size * size + pixel - 1, math.clamp(math.round(value * 255), 0, 255))
		end
		rest()
	end
	return masks
end

return LightMasks
