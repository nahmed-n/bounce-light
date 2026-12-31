--!strict
--!native
--!optimize 2
-- Made by kernelc from intersect.h. Change the C++, not this file.
-- Ray intersection kernels. A miss is infinity.
local TINY: number = 1e-9

local Intersect = {}

-- 1 / direction, safe for rays that run along an axis
-- C++: intersect.h:10
function Intersect.inverseDirection(d: vector): vector
	return vector.create(
		1 / (if math.abs(d.x) < TINY then TINY else d.x),
		1 / (if math.abs(d.y) < TINY then TINY else d.y),
		1 / (if math.abs(d.z) < TINY then TINY else d.z)
	)
end

-- Distance to a sphere. direction must have length 1.
-- Measures how far the ray's closest point is from the centre. The textbook
-- b*b - c loses too much precision for rays that only just graze the sphere.
-- C++: intersect.h:15
function Intersect.hitSphere(origin: vector, direction: vector, centre: vector, radius: number): number
	local toOrigin: vector = origin - centre
	local b: number = vector.dot(toOrigin, direction)
	local closest: vector = toOrigin - direction * b
	local discriminant: number = radius * radius - vector.dot(closest, closest)
	if discriminant < 0 then
		return math.huge
	end
	local distance: number = -b - math.sqrt(discriminant)
	return if distance > 0 then distance else math.huge
end

-- Distance at which a ray enters a box; 0 if it starts inside.
-- C++: intersect.h:26
function Intersect.hitBox(origin: vector, inverseDir: vector, low: vector, high: vector): number
	local a: vector = (low - origin) * inverseDir
	local b: vector = (high - origin) * inverseDir
	local enter: vector = vector.min(a, b)
	local leave: vector = vector.max(a, b)
	local nearest: number = math.max(enter.x, enter.y, enter.z, 0)
	local farthest: number = math.min(leave.x, leave.y, leave.z)
	return if nearest <= farthest then nearest else math.huge
end

-- Distance to a triangle given one corner and the two edges leaving it.
-- Moller-Trumbore, both sides.
-- C++: intersect.h:38
function Intersect.hitTriangle(origin: vector, direction: vector, corner: vector, edge1: vector, edge2: vector): number
	local p: vector = vector.cross(direction, edge2)
	local det: number = vector.dot(edge1, p)
	if math.abs(det) < TINY then
		return math.huge
	end
	local inverseDet: number = 1 / det
	local s: vector = origin - corner
	local u: number = vector.dot(s, p) * inverseDet
	if u < 0 or u > 1 then
		return math.huge
	end
	local q: vector = vector.cross(s, edge1)
	local v: number = vector.dot(direction, q) * inverseDet
	if v < 0 or u + v > 1 then
		return math.huge
	end
	local distance: number = vector.dot(edge2, q) * inverseDet
	return if distance > 0 then distance else math.huge
end

return Intersect
