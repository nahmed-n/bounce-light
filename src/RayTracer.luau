--!strict
--!native
--!optimize 2
-- CPU ray tracer for the lighting. The maths is in Bvh, which is generated from
-- C++ (see engine/kernels/bvh.h); this module owns the memory.
-- Tracing never yields.
local Bvh = require(script.Parent.Bvh)

export type Scene = {
	nodes: buffer,
	triangles: buffer, -- in tree order
	order: buffer, -- tree order -> the triangle's index in the input (i32)
	triangleCount: number,
	nodeCount: number,
}

local NODE_BYTES: number = 32
local TRIANGLE_BYTES: number = 36
local JOB_BYTES: number = 12
local JOBS: number = 128
local PAUSE_BYTES: number = 60
local STEP: number = 4000 -- triangles visited between rests
local RESERVE_TIME: number = 0.27e-9 -- seconds to reserve each byte of memory
local COPY_BYTES: number = 4000000 -- copied between rests

local RayTracer = {}

-- Called often during long jobs, and can let a frame through when it likes. It is
-- told when the next step can't be split and takes a while: how many seconds.
export type Rest = (next: number?) -> ()

-- Memory for a big map. Reserving 60 MB takes most of a frame.
function RayTracer.reserve(bytes: number, rest: Rest): buffer
	rest(bytes * RESERVE_TIME)
	return buffer.create(bytes)
end

-- The start of some memory, moved to a place of another size
local function resize(from: buffer, used: number, bytes: number, rest: Rest): buffer
	local to: buffer = RayTracer.reserve(bytes, rest)
	for at = 0, used - 1, COPY_BYTES do
		rest()
		buffer.copy(to, at, from, at, math.min(COPY_BYTES, used - at))
	end
	rest()
	return to
end

-- corners holds nine f32 per triangle: three world-space points. A big map takes
-- seconds.
function RayTracer.build(corners: buffer, triangleCount: number, rest: Rest): Scene
	local room: number = math.max(triangleCount, 1)
	local order: buffer = RayTracer.reserve(room * 4, rest)
	local centres: buffer = RayTracer.reserve(room * 12, rest)
	-- There can be two nodes for each triangle, but there is rarely even one
	local space: number = math.min(room + STEP * 2, room * 2)
	local nodes: buffer = RayTracer.reserve(space * NODE_BYTES, rest)
	local jobs: buffer = buffer.create(JOBS * JOB_BYTES)
	rest()
	for from = 0, triangleCount - 1, STEP do
		Bvh.prepare(corners, centres, order, from, math.min(from + STEP, triangleCount))
		rest()
	end
	local pause: buffer = buffer.create(PAUSE_BYTES)
	local waiting: number, nodeCount: number = Bvh.begin(jobs, pause, triangleCount)
	while waiting > 0 do
		if nodeCount + STEP * 2 > space and space < room * 2 then -- one step can't make more than this
			space = math.min(space + room // 2 + STEP * 2, room * 2)
			nodes = resize(nodes, nodeCount * NODE_BYTES, space * NODE_BYTES, rest)
		end
		waiting, nodeCount = Bvh.buildSome(corners, centres, order, nodes, jobs, pause, waiting, nodeCount, STEP)
		rest()
	end
	local triangles: buffer = RayTracer.reserve(room * TRIANGLE_BYTES, rest)
	for from = 0, triangleCount - 1, STEP do
		Bvh.pack(corners, order, triangles, from, math.min(from + STEP, triangleCount))
		rest()
	end
	return {
		-- Without the space it didn't need, as every thread keeps a copy
		nodes = resize(nodes, nodeCount * NODE_BYTES, nodeCount * NODE_BYTES, rest),
		triangles = triangles,
		order = order,
		triangleCount = triangleCount,
		nodeCount = nodeCount,
	}
end

-- Follows one ray. Returns the distance (in lengths of the direction) and the
-- triangle in tree order, or math.huge and -1 for a miss. With anyHit it stops
-- at the first thing in the way, which is all a shadow needs.
function RayTracer.trace(
	scene: Scene,
	ox: number,
	oy: number,
	oz: number,
	dx: number,
	dy: number,
	dz: number,
	maxDistance: number,
	anyHit: boolean
): (number, number)
	if scene.triangleCount == 0 then
		return math.huge, -1
	end
	local origin: vector = vector.create(ox, oy, oz)
	local direction: vector = vector.create(dx, dy, dz)
	return Bvh.trace(scene.nodes, scene.triangles, origin, direction, maxDistance, anyHit)
end

-- How much solid a ray passes through. Starting inside a closed mesh, the second
-- result is 1; anything else means the distance can't be trusted.
function RayTracer.thickness(scene: Scene, origin: vector, direction: vector): (number, number)
	if scene.triangleCount == 0 then
		return 0, 0
	end
	return Bvh.thickness(scene.nodes, scene.triangles, origin, direction)
end

-- Unit normal of a triangle in tree order
function RayTracer.normal(scene: Scene, triangle: number): (number, number, number)
	local facing: vector = Bvh.normal(scene.triangles, triangle)
	return facing.x, facing.y, facing.z
end

-- The input index of a triangle in tree order
function RayTracer.sourceTriangle(scene: Scene, triangle: number): number
	return buffer.readi32(scene.order, triangle * 4)
end

-- Takes some surfaces' triangles out of a finished scene, by shrinking each to a
-- point that no ray can hit. Does one stretch of the triangles, and returns the
-- corners of what it took out, or huge ones the wrong way round if that was nothing.
function RayTracer.remove(
	scene: Scene,
	surfaceOf: buffer,
	gone: { [number]: boolean },
	from: number,
	to: number
): (Vector3, Vector3)
	local low: Vector3 = Vector3.one * math.huge
	local high: Vector3 = -low
	for triangle = from, to - 1 do
		if gone[buffer.readu16(surfaceOf, buffer.readi32(scene.order, triangle * 4) * 2)] then
			local at: number = triangle * TRIANGLE_BYTES
			local corner: Vector3 = Vector3.new(
				buffer.readf32(scene.triangles, at),
				buffer.readf32(scene.triangles, at + 4),
				buffer.readf32(scene.triangles, at + 8)
			)
			low, high = low:Min(corner), high:Max(corner)
			for edge = at + 12, at + 24, 12 do
				local point: Vector3 = corner
					+ Vector3.new(
						buffer.readf32(scene.triangles, edge),
						buffer.readf32(scene.triangles, edge + 4),
						buffer.readf32(scene.triangles, edge + 8)
					)
				low, high = low:Min(point), high:Max(point)
			end
			buffer.fill(scene.triangles, at + 12, 0, 24)
		end
	end
	return low, high
end

-- Whether remove() has taken a triangle out
function RayTracer.isRemoved(scene: Scene, triangle: number): boolean
	local at: number = triangle * TRIANGLE_BYTES + 12
	for offset = 0, 20, 4 do
		if buffer.readf32(scene.triangles, at + offset) ~= 0 then
			return false
		end
	end
	return true
end

return RayTracer
