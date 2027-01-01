-- Run via check_health.py, which exposes two private helpers in temporary modules.
local Geometry = require("./SceneGeometry")
local Lighting = require("./BounceLight")
local Tracing = require("./BounceTracing")
local RayTracer = require("./RayTracer")

local function near(actual, expected)
	assert(math.abs(actual - expected) < 1e-5, `expected {expected}, got {actual}`)
end

-- Rotate 90 degrees about Y, scale non-uniformly, then translate. Multiplying
-- the frame once for the origin is enough, regardless of the number of vertices.
local function transform()
	local multiplies = 0
	local frame = setmetatable({
		RightVector = vector.create(0, 0, -1),
		UpVector = vector.create(0, 1, 0),
		LookVector = vector.create(-1, 0, 0),
	}, { __mul = function(_, p)
		multiplies += 1
		return vector.create(10 + p.Z, 20 + p.Y, 30 - p.X)
	end })
	local mesh = { vertices = buffer.create(18), faces = buffer.create(6), faceCount = 1 }
	for i = 0, 2 do
		buffer.writeu16(mesh.faces, i * 2, i)
		buffer.writeu16(mesh.vertices, i * 6 + i * 2, 65535)
	end
	local corners, ids = buffer.create(72), buffer.create(4)
	Geometry.addPart(mesh, frame, vector.create(2, 4, 6), corners, ids, 17, 1)
	assert(multiplies <= 1, "repeated full frame transforms inside the vertex loop")
	assert(buffer.readu16(ids, 0) == 0 and buffer.readu16(ids, 2) == 17, "surface offset")
	for i, want in { 7, 18, 29, 7, 22, 31, 13, 18, 31 } do
		near(buffer.readf32(corners, 36 + (i - 1) * 4), want)
	end
end

-- Two identical samples share one link per visible probe. Add a wall in
-- the moving tree, then the still tree. The remaining weight must renormalize.
local function visibility()
	local function scene(points)
		local corners = buffer.create(#points * 4)
		for i, x in points do
			buffer.writef32(corners, (i - 1) * 4, x)
		end
		return RayTracer.build(corners, #points / 9, function() end)
	end
	local empty = scene({})
	local wall = scene({ 2, -2, -2, 2, 4, -2, 2, 0, 4 })
	local here = vector.create(1, 0, 1)
	local grid = { x = 0, z = 0, pitchX = 2, pitchZ = 2, countX = 2, countZ = 1,
		probes = { { 1 }, { 2 } }, places = { here, vector.create(3, 0, 1) } }
	local probe = { sampleCount = 2, samples = buffer.create(96) }
	for _, at in { 0, 48 } do
		buffer.writef32(probe.samples, at, 1.5)
		buffer.writef32(probe.samples, at + 8, 1)
		buffer.writef32(probe.samples, at + 24, 1)
	end
	assert(Tracing.RAYS_PER_PROBE == 128, "review the probe sampling budget")
	local open = Tracing.borrow({ scene = empty }, probe, here, grid)
	assert(#open == 8, "duplicate or missing links")
	local weights = { [open[1]] = open[2], [open[5]] = open[6] }
	near(weights[1], 1.5 / 128)
	near(weights[2], 0.5 / 128)
	for _, world in { { scene = wall }, { scene = empty, moving = { scene = wall } } } do
		local closed = Tracing.borrow(world, probe, here, grid)
		assert(#closed == 4 and closed[1] == 1, "borrowed through a wall")
		near(closed[2], 2 / 128)
	end

	-- A sky-only update reuses both samples. Only the one facing the sun
	-- needs a shadow ray. No ray is needed when direct light is off.
	buffer.writef32(probe.samples, 12, 1)
	buffer.writef32(probe.samples, 60, -1)
	local sky = { toLight = vector.create(1, 0, 0), light = { R = 1, G = 1, B = 1 },
		strength = 1, fill = { R = 0, G = 0, B = 0 }, fillStrength = 0, glow = 0 }
	local calls, trace = 0, RayTracer.trace
	RayTracer.trace = function(...)
		calls += 1
		assert(select(9, ...), "sky update used a closest-hit ray")
		return trace(...)
	end
	near(Tracing.gather({ scene = empty }, probe, sky), 1 / 128)
	assert(calls == 1, "expected one shadow ray for the sun-facing surface")
	sky.strength = 0
	near(Tracing.gather({ scene = empty }, probe, sky), 0)
	assert(calls == 1, "traced a shadow with no direct light")
	RayTracer.trace = trace
end

-- Four rounds of direct + links * previous, independently per colour.
-- The two-way cycle catches in-place writes and accidental extra bounces.
local function propagation()
	local direct = { 1, 2, 4, 0, 0, 0 }
	local links = { { 2, 0.5, 0.25, 0 }, { 1, 0.5, 1, 0.5 } }
	local result = Lighting.bounceOn(direct, links)
	for i, want in { 1.3125, 2.625, 4, 0.625, 2.5, 2 } do
		near(result[i], want)
	end
	assert(direct[1] == 1 and direct[4] == 0, "overwrote direct lighting")
end

transform()
visibility()
propagation()
print("PASS  part transform, visible sparse links, shadow work and four RGB bounce passes")
