--!strict
--!native
--!optimize 2
-- Made by kernelc from bvh.h. Change the C++, not this file.
-- The ray tracer: a tree of boxes over triangles, so a ray only tests the few
-- triangles near its path. The caller owns every array.
local TINY: number = 1e-9
local THIRD: number = 1 / 3
local LEAF_SIZE: number = 4

local Bvh = {}

-- Building happens in steps, so a big map can be spread over many frames:
-- prepare every triangle, begin, buildSome until nothing is waiting, then pack.
-- corners holds three points per triangle; centres is working space, one per
-- triangle; order ends up as tree order -> input triangle.
-- C++: bvh.h:73
function Bvh.prepare(corners: buffer, centres: buffer, order: buffer, from: number, to: number): ()
	for i = from, to - 1 do
		buffer.writei32(order, i * 4, i)
		local at: number = i * 3 * 12
		local at_2: number = (i * 3 + 1) * 12
		local at_3: number = (i * 3 + 2) * 12
		local at_4: number = i * 12
		local value: vector = (vector.create(buffer.readf32(corners, at), buffer.readf32(corners, at + 4), buffer.readf32(corners, at + 8)) + vector.create(buffer.readf32(corners, at_2), buffer.readf32(corners, at_2 + 4), buffer.readf32(corners, at_2 + 8)) + vector.create(buffer.readf32(corners, at_3), buffer.readf32(corners, at_3 + 4), buffer.readf32(corners, at_3 + 8))) * THIRD
		buffer.writef32(centres, at_4, value.x)
		buffer.writef32(centres, at_4 + 4, value.y)
		buffer.writef32(centres, at_4 + 8, value.z)
	end
end

-- C++: bvh.h:80
function Bvh.begin(jobs: buffer, pause: buffer, triangleCount: number): (number, number)
	buffer.writei32(pause, 0, 0)
	buffer.writei32(jobs, 0, 0)
	buffer.writei32(jobs, 4, 0)
	buffer.writei32(jobs, 8, triangleCount)
	return 1, 1
end

-- Visits at most this many triangles, stopping partway through a job if it has
-- to. Each job visits its triangles twice: to measure them, then to split them.
-- nodes needs room for two per triangle, jobs for 128, and pause for one.
-- C++: bvh.h:89
function Bvh.buildSome(
	corners: buffer,
	centres: buffer,
	order: buffer,
	nodes: buffer,
	jobs: buffer,
	pause: buffer,
	waiting: number,
	nodeCount: number,
	budget: number
): (number, number)
	local scanned: number = buffer.readi32(pause, 0)
	local left: number = buffer.readi32(pause, 4)
	local right: number = buffer.readi32(pause, 8)
	local low: vector = vector.create(buffer.readf32(pause, 12), buffer.readf32(pause, 16), buffer.readf32(pause, 20))
	local high: vector = vector.create(buffer.readf32(pause, 24), buffer.readf32(pause, 28), buffer.readf32(pause, 32))
	local centreLow: vector = vector.create(
		buffer.readf32(pause, 36),
		buffer.readf32(pause, 40),
		buffer.readf32(pause, 44)
	)
	local centreHigh: vector = vector.create(
		buffer.readf32(pause, 48),
		buffer.readf32(pause, 52),
		buffer.readf32(pause, 56)
	)
	while waiting > 0 and budget > 0 do
		waiting = waiting - 1
		local at: number = waiting * 12
		local job_node: number = buffer.readi32(jobs, at)
		local job_first: number = buffer.readi32(jobs, at + 4)
		local job_count: number = buffer.readi32(jobs, at + 8)
		if scanned == 0 then
			left = job_first
			right = job_first + job_count - 1
			low = vector.create(math.huge, math.huge, math.huge)
			high = vector.create(-math.huge, -math.huge, -math.huge)
			centreLow = low
			centreHigh = high
		end
		local from: number = job_first + scanned
		local visits: number = if job_count - scanned < budget then job_count - scanned else budget
		for i = from, from + visits - 1 do
			local triangle: number = buffer.readi32(order, i * 4)
			local at_2: number = triangle * 3 * 12
			local a: vector = vector.create(
				buffer.readf32(corners, at_2),
				buffer.readf32(corners, at_2 + 4),
				buffer.readf32(corners, at_2 + 8)
			)
			local at_3: number = (triangle * 3 + 1) * 12
			local b: vector = vector.create(
				buffer.readf32(corners, at_3),
				buffer.readf32(corners, at_3 + 4),
				buffer.readf32(corners, at_3 + 8)
			)
			local at_4: number = (triangle * 3 + 2) * 12
			local c: vector = vector.create(
				buffer.readf32(corners, at_4),
				buffer.readf32(corners, at_4 + 4),
				buffer.readf32(corners, at_4 + 8)
			)
			local at_5: number = triangle * 12
			local centre: vector = vector.create(
				buffer.readf32(centres, at_5),
				buffer.readf32(centres, at_5 + 4),
				buffer.readf32(centres, at_5 + 8)
			)
			low = vector.min(low, a, b, c)
			high = vector.max(high, a, b, c)
			centreLow = vector.min(centreLow, centre)
			centreHigh = vector.max(centreHigh, centre)
		end
		scanned = scanned + visits
		budget = budget - visits
		if scanned < job_count then
			waiting = waiting + 1
			break
		end
		if job_count <= LEAF_SIZE then
			local at_6: number = job_node * 32
			buffer.writef32(nodes, at_6, low.x)
			buffer.writef32(nodes, at_6 + 4, low.y)
			buffer.writef32(nodes, at_6 + 8, low.z)
			buffer.writef32(nodes, at_6 + 12, high.x)
			buffer.writef32(nodes, at_6 + 16, high.y)
			buffer.writef32(nodes, at_6 + 20, high.z)
			buffer.writei32(nodes, at_6 + 24, job_first)
			buffer.writei32(nodes, at_6 + 28, job_count)
			scanned = 0
			continue
		end
		local size: vector = centreHigh - centreLow
		local axis: number = 0
		if size.y > size.x then
			axis = 1
		end
		if size.z > (if axis == 0 then size.x else if axis == 1 then size.y else size.z) then
			axis = 2
		end
		local middle: number = ((if axis == 0 then centreLow.x else if axis == 1 then centreLow.y else centreLow.z) + (if axis == 0 then centreHigh.x else if axis == 1 then centreHigh.y else centreHigh.z)) * 0.5
		local unsorted: number = right - left + 1
		local moves: number = if unsorted < budget then unsorted else budget
		for i = 0, moves - 1 do
			local triangle: number = buffer.readi32(order, left * 4)
			local at_7: number = triangle * 12
			local v: vector = vector.create(
				buffer.readf32(centres, at_7),
				buffer.readf32(centres, at_7 + 4),
				buffer.readf32(centres, at_7 + 8)
			)
			if (if axis == 0 then v.x else if axis == 1 then v.y else v.z) < middle then
				left = left + 1
			else
				buffer.writei32(order, left * 4, buffer.readi32(order, right * 4))
				buffer.writei32(order, right * 4, triangle)
				right = right - 1
			end
		end
		budget = budget - moves
		if moves < unsorted then
			waiting = waiting + 1
			break
		end
		local leftCount: number = left - job_first
		if leftCount == 0 or leftCount == job_count then
			leftCount = job_count // 2
		end
		local at_8: number = job_node * 32
		buffer.writef32(nodes, at_8, low.x)
		buffer.writef32(nodes, at_8 + 4, low.y)
		buffer.writef32(nodes, at_8 + 8, low.z)
		buffer.writef32(nodes, at_8 + 12, high.x)
		buffer.writef32(nodes, at_8 + 16, high.y)
		buffer.writef32(nodes, at_8 + 20, high.z)
		buffer.writei32(nodes, at_8 + 24, nodeCount)
		buffer.writei32(nodes, at_8 + 28, 0)
		local at_9: number = waiting * 12
		local value: number = nodeCount + 1
		local value_2: number = job_first + leftCount
		local value_3: number = job_count - leftCount
		buffer.writei32(jobs, at_9, value)
		buffer.writei32(jobs, at_9 + 4, value_2)
		buffer.writei32(jobs, at_9 + 8, value_3)
		local at_10: number = (waiting + 1) * 12
		buffer.writei32(jobs, at_10, nodeCount)
		buffer.writei32(jobs, at_10 + 4, job_first)
		buffer.writei32(jobs, at_10 + 8, leftCount)
		waiting = waiting + 2
		nodeCount = nodeCount + 2
		scanned = 0
	end
	buffer.writei32(pause, 0, scanned)
	buffer.writei32(pause, 4, left)
	buffer.writei32(pause, 8, right)
	buffer.writef32(pause, 12, low.x)
	buffer.writef32(pause, 16, low.y)
	buffer.writef32(pause, 20, low.z)
	buffer.writef32(pause, 24, high.x)
	buffer.writef32(pause, 28, high.y)
	buffer.writef32(pause, 32, high.z)
	buffer.writef32(pause, 36, centreLow.x)
	buffer.writef32(pause, 40, centreLow.y)
	buffer.writef32(pause, 44, centreLow.z)
	buffer.writef32(pause, 48, centreHigh.x)
	buffer.writef32(pause, 52, centreHigh.y)
	buffer.writef32(pause, 56, centreHigh.z)
	return waiting, nodeCount
end

-- Copies the triangles into tree order, ready for tracing
-- C++: bvh.h:172
function Bvh.pack(corners: buffer, order: buffer, triangles: buffer, start: number, end_: number): ()
	for i = start, end_ - 1 do
		local from: number = buffer.readi32(order, i * 4) * 3
		local at: number = from * 12
		local corner: vector = vector.create(
			buffer.readf32(corners, at),
			buffer.readf32(corners, at + 4),
			buffer.readf32(corners, at + 8)
		)
		local at_2: number = (from + 1) * 12
		local at_3: number = (from + 2) * 12
		local at_4: number = i * 36
		local value: vector = vector.create(buffer.readf32(corners, at_2), buffer.readf32(corners, at_2 + 4), buffer.readf32(corners, at_2 + 8)) - corner
		local value_2: vector = vector.create(buffer.readf32(corners, at_3), buffer.readf32(corners, at_3 + 4), buffer.readf32(corners, at_3 + 8)) - corner
		buffer.writef32(triangles, at_4, corner.x)
		buffer.writef32(triangles, at_4 + 4, corner.y)
		buffer.writef32(triangles, at_4 + 8, corner.z)
		buffer.writef32(triangles, at_4 + 12, value.x)
		buffer.writef32(triangles, at_4 + 16, value.y)
		buffer.writef32(triangles, at_4 + 20, value.z)
		buffer.writef32(triangles, at_4 + 24, value_2.x)
		buffer.writef32(triangles, at_4 + 28, value_2.y)
		buffer.writef32(triangles, at_4 + 32, value_2.z)
	end
end

local trace_stack: buffer = buffer.create(512) -- reused by every call; nothing here yields

-- Follows one ray to the nearest triangle, either side. With anyHit it stops at
-- the first thing in the way, which is all a shadow needs. The tree can't be empty.
-- C++: bvh.h:182
function Bvh.trace(
	nodes: buffer,
	triangles: buffer,
	origin: vector,
	direction: vector,
	maxDistance: number,
	anyHit: boolean
): (number, number)
	local inverseDir: vector = vector.create(
		1 / (if math.abs(direction.x) < TINY then TINY else direction.x),
		1 / (if math.abs(direction.y) < TINY then TINY else direction.y),
		1 / (if math.abs(direction.z) < TINY then TINY else direction.z)
	)
	local best: number = maxDistance
	local bestTriangle: number = -1
	local low: vector = vector.create(buffer.readf32(nodes, 0), buffer.readf32(nodes, 4), buffer.readf32(nodes, 8))
	local high: vector = vector.create(buffer.readf32(nodes, 12), buffer.readf32(nodes, 16), buffer.readf32(nodes, 20))
	local a: vector = (low - origin) * inverseDir
	local b: vector = (high - origin) * inverseDir
	local enter: vector = vector.min(a, b)
	local leave: vector = vector.max(a, b)
	local nearest: number = math.max(enter.x, enter.y, enter.z, 0)
	local farthest: number = math.min(leave.x, leave.y, leave.z, best)
	if (if nearest <= farthest then nearest else math.huge) == math.huge then
		return math.huge, -1
	end
	local depth: number = 0
	local current: number = 0
	while true do
		local first: number = buffer.readi32(nodes, current * 32 + 24)
		local count: number = buffer.readi32(nodes, current * 32 + 28)
		local goBack: boolean = true
		if count > 0 then
			for i = first, first + count - 1 do
				local at: number = i * 36
				local triangle_corner: vector = vector.create(
					buffer.readf32(triangles, at),
					buffer.readf32(triangles, at + 4),
					buffer.readf32(triangles, at + 8)
				)
				local triangle_edge1: vector = vector.create(
					buffer.readf32(triangles, at + 12),
					buffer.readf32(triangles, at + 16),
					buffer.readf32(triangles, at + 20)
				)
				local triangle_edge2: vector = vector.create(
					buffer.readf32(triangles, at + 24),
					buffer.readf32(triangles, at + 28),
					buffer.readf32(triangles, at + 32)
				)
				local p: vector = vector.cross(direction, triangle_edge2)
				local det: number = vector.dot(triangle_edge1, p)
				if math.abs(det) <= TINY then
					continue
				end
				local inverseDet: number = 1 / det
				local s: vector = origin - triangle_corner
				local u: number = vector.dot(s, p) * inverseDet
				if u < 0 or u > 1 then
					continue
				end
				local q: vector = vector.cross(s, triangle_edge1)
				local v: number = vector.dot(direction, q) * inverseDet
				if v < 0 or u + v > 1 then
					continue
				end
				local distance: number = vector.dot(triangle_edge2, q) * inverseDet
				if distance > 0 and distance < best then
					best = distance
					bestTriangle = i
					if anyHit then
						return best, bestTriangle
					end
				end
			end
		else
			local nearChild: number = first
			local farChild: number = first + 1
			local at_2: number = first * 32
			local at_3: number = first * 32 + 12
			local low_2: vector = vector.create(
				buffer.readf32(nodes, at_2),
				buffer.readf32(nodes, at_2 + 4),
				buffer.readf32(nodes, at_2 + 8)
			)
			local high_2: vector = vector.create(
				buffer.readf32(nodes, at_3),
				buffer.readf32(nodes, at_3 + 4),
				buffer.readf32(nodes, at_3 + 8)
			)
			local a_2: vector = (low_2 - origin) * inverseDir
			local b_2: vector = (high_2 - origin) * inverseDir
			local enter_2: vector = vector.min(a_2, b_2)
			local leave_2: vector = vector.max(a_2, b_2)
			local nearest_2: number = math.max(enter_2.x, enter_2.y, enter_2.z, 0)
			local farthest_2: number = math.min(leave_2.x, leave_2.y, leave_2.z, best)
			local nearDistance: number = if nearest_2 <= farthest_2 then nearest_2 else math.huge
			local at_4: number = (first + 1) * 32
			local at_5: number = (first + 1) * 32 + 12
			local low_3: vector = vector.create(
				buffer.readf32(nodes, at_4),
				buffer.readf32(nodes, at_4 + 4),
				buffer.readf32(nodes, at_4 + 8)
			)
			local high_3: vector = vector.create(
				buffer.readf32(nodes, at_5),
				buffer.readf32(nodes, at_5 + 4),
				buffer.readf32(nodes, at_5 + 8)
			)
			local a_3: vector = (low_3 - origin) * inverseDir
			local b_3: vector = (high_3 - origin) * inverseDir
			local enter_3: vector = vector.min(a_3, b_3)
			local leave_3: vector = vector.max(a_3, b_3)
			local nearest_3: number = math.max(enter_3.x, enter_3.y, enter_3.z, 0)
			local farthest_3: number = math.min(leave_3.x, leave_3.y, leave_3.z, best)
			local farDistance: number = if nearest_3 <= farthest_3 then nearest_3 else math.huge
			if farDistance < nearDistance then
				nearChild = first + 1
				farChild = first
				local swap: number = nearDistance
				nearDistance = farDistance
				farDistance = swap
			end
			if nearDistance < math.huge then
				current = nearChild
				goBack = false
				if farDistance < math.huge then
					buffer.writei32(trace_stack, depth * 4, farChild)
					depth = depth + 1
				end
			end
		end
		if goBack then
			if depth == 0 then
				break
			end
			depth = depth - 1
			current = buffer.readi32(trace_stack, depth * 4)
		end
	end
	if bestTriangle < 0 then
		return math.huge, -1
	end
	return best, bestTriangle
end

local thickness_stack: buffer = buffer.create(512) -- reused by every call; nothing here yields

-- How much solid a ray passes through, for light shining through things. Every
-- way out adds its distance and every way in takes it away, so the order doesn't
-- matter and gaps between limbs don't count.
-- Starting inside a closed mesh, exits is 1. Anything else means the ray clipped
-- an edge or left through a hole, so don't use the distance. A ray that loses a
-- way in and a way out still gives 1, so check that meshes are closed beforehand.
-- C++: bvh.h:254
function Bvh.thickness(nodes: buffer, triangles: buffer, origin: vector, direction: vector): (number, number)
	local inverseDir: vector = vector.create(
		1 / (if math.abs(direction.x) < TINY then TINY else direction.x),
		1 / (if math.abs(direction.y) < TINY then TINY else direction.y),
		1 / (if math.abs(direction.z) < TINY then TINY else direction.z)
	)
	local total: number = 0
	local exits: number = 0
	local depth: number = 1
	buffer.writei32(thickness_stack, 0, 0)
	while depth > 0 do
		depth = depth - 1
		local current: number = buffer.readi32(thickness_stack, depth * 4)
		local at: number = current * 32
		local at_2: number = current * 32 + 12
		local low: vector = vector.create(
			buffer.readf32(nodes, at),
			buffer.readf32(nodes, at + 4),
			buffer.readf32(nodes, at + 8)
		)
		local high: vector = vector.create(
			buffer.readf32(nodes, at_2),
			buffer.readf32(nodes, at_2 + 4),
			buffer.readf32(nodes, at_2 + 8)
		)
		local a: vector = (low - origin) * inverseDir
		local b: vector = (high - origin) * inverseDir
		local enter: vector = vector.min(a, b)
		local leave: vector = vector.max(a, b)
		local nearest: number = math.max(enter.x, enter.y, enter.z, 0)
		local farthest: number = math.min(leave.x, leave.y, leave.z, math.huge)
		if (if nearest <= farthest then nearest else math.huge) == math.huge then
			continue
		end
		local first: number = buffer.readi32(nodes, current * 32 + 24)
		local count: number = buffer.readi32(nodes, current * 32 + 28)
		if count == 0 then
			buffer.writei32(thickness_stack, depth * 4, first)
			buffer.writei32(thickness_stack, (depth + 1) * 4, first + 1)
			depth = depth + 2
			continue
		end
		for i = first, first + count - 1 do
			local at_3: number = i * 36
			local triangle_corner: vector = vector.create(
				buffer.readf32(triangles, at_3),
				buffer.readf32(triangles, at_3 + 4),
				buffer.readf32(triangles, at_3 + 8)
			)
			local triangle_edge1: vector = vector.create(
				buffer.readf32(triangles, at_3 + 12),
				buffer.readf32(triangles, at_3 + 16),
				buffer.readf32(triangles, at_3 + 20)
			)
			local triangle_edge2: vector = vector.create(
				buffer.readf32(triangles, at_3 + 24),
				buffer.readf32(triangles, at_3 + 28),
				buffer.readf32(triangles, at_3 + 32)
			)
			local p: vector = vector.cross(direction, triangle_edge2)
			local det: number = vector.dot(triangle_edge1, p)
			if math.abs(det) <= TINY then
				continue
			end
			local inverseDet: number = 1 / det
			local s: vector = origin - triangle_corner
			local u: number = vector.dot(s, p) * inverseDet
			if u < 0 or u > 1 then
				continue
			end
			local q: vector = vector.cross(s, triangle_edge1)
			local v: number = vector.dot(direction, q) * inverseDet
			if v < 0 or u + v > 1 then
				continue
			end
			local distance: number = vector.dot(triangle_edge2, q) * inverseDet
			if distance <= 0 then
				continue
			end
			if det < 0 then
				total = total + distance
				exits = exits + 1
			else
				total = total - distance
				exits = exits - 1
			end
		end
	end
	return total, exits
end

-- The direction a triangle faces, with length 1
-- C++: bvh.h:300
function Bvh.normal(triangles: buffer, triangle: number): vector
	local at: number = triangle * 36 + 12
	local at_2: number = triangle * 36 + 24
	local facing: vector = vector.cross(
		vector.create(buffer.readf32(triangles, at), buffer.readf32(triangles, at + 4), buffer.readf32(triangles, at + 8)),
		vector.create(buffer.readf32(triangles, at_2), buffer.readf32(triangles, at_2 + 4), buffer.readf32(triangles, at_2 + 8))
	)
	local length: number = math.sqrt(vector.dot(facing, facing))
	if length < TINY then
		return vector.create(0, 1, 0)
	end
	return facing * (1 / length)
end

return Bvh
