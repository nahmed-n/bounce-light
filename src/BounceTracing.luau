--!strict
--!native
--!optimize 2
-- The maths of bounced light, with no instances, so it can run on any thread.
-- What a probe sees never changes, so look() runs once per probe. After that
-- gather() only traces rays towards the sun or moon as they move.
local RayTracer = require(script.Parent.RayTracer)
local SceneGeometry = require(script.Parent.SceneGeometry)

export type World = {
	scene: RayTracer.Scene,
	surfaceOf: buffer, -- input triangle -> index in surfaces (u16)
	surfaces: { SceneGeometry.Surface },
}

export type Sky = {
	toLight: Vector3, -- direction of the sun or moon
	light: Color3, -- its colour
	strength: number,
	fill: Color3, -- colour of the light from the open sky
	fillStrength: number,
	glow: number, -- how brightly neon lights its surroundings
}

export type Probe = {
	samples: buffer, -- per surface seen: point, normal, reflected colour, glow colour (f32)
	sampleCount: number,
	sky: buffer?, -- share of the sky each surface sees (f32); nil assumes nothing hides it
}

-- Where the usable probes are, for borrowing light between them
export type Grid = {
	x: number, -- the corner the cells start from
	z: number,
	pitchX: number,
	pitchZ: number,
	countX: number,
	countZ: number,
	probes: { { number } }, -- cell -> the probes on each of its floors; along z first
	places: { Vector3 }, -- where each probe is
}

local RAYS_PER_PROBE: number = 128
local MAX_DISTANCE: number = 700
local SURFACE_GAP: number = 0.05
local SAMPLE_BYTES: number = 48

-- Evenly spread directions, the same for every probe so nothing flickers
local function sphereDirection(index: number): (number, number, number)
	local y: number = 1 - (index + 0.5) * 2 / RAYS_PER_PROBE
	local ring: number = math.sqrt(1 - y * y)
	local angle: number = index * 2.399963229728653
	return math.cos(angle) * ring, y, math.sin(angle) * ring
end

-- A direction leaving a surface, more often near its normal, as light arrives
-- there. u and v run from 0 to 1.
local function around(nx: number, ny: number, nz: number, u: number, v: number): (number, number, number)
	local sx: number, sy: number, sz: number = nz, 0, -nx
	if math.abs(ny) >= 0.9 then
		sx, sy, sz = 0, -nz, ny
	end
	local size: number = math.sqrt(sx * sx + sy * sy + sz * sz)
	sx, sy, sz = sx / size, sy / size, sz / size
	local tx: number, ty: number, tz: number = ny * sz - nz * sy, nz * sx - nx * sz, nx * sy - ny * sx
	local p: number, q: number = math.cos(v * 2 * math.pi) * math.sqrt(u), math.sin(v * 2 * math.pi) * math.sqrt(u)
	local out: number = math.sqrt(1 - u)
	return sx * p + tx * q + nx * out, sy * p + ty * q + ny * out, sz * p + tz * q + nz * out
end

local BounceTracing = { RAYS_PER_PROBE = RAYS_PER_PROBE }

-- Records what a probe can see; nil if it is stuck inside something. checkSky
-- also finds which of the surfaces it sees are under open sky.
function BounceTracing.look(world: World, x: number, y: number, z: number, checkSky: boolean?): Probe?
	local scene: RayTracer.Scene = world.scene
	local samples: buffer = buffer.create(RAYS_PER_PROBE * SAMPLE_BYTES)
	local count: number = 0
	local insideHits: number = 0
	for ray = 0, RAYS_PER_PROBE - 1 do
		local dx: number, dy: number, dz: number = sphereDirection(ray)
		local distance: number, triangle: number = RayTracer.trace(scene, x, y, z, dx, dy, dz, MAX_DISTANCE, false)
		if triangle >= 0 then
			local nx: number, ny: number, nz: number = RayTracer.normal(scene, triangle)
			if nx * dx + ny * dy + nz * dz > 0 then
				insideHits += 1
				nx, ny, nz = -nx, -ny, -nz
			end
			local source: number = RayTracer.sourceTriangle(scene, triangle)
			local surface: SceneGeometry.Surface = world.surfaces[buffer.readu16(world.surfaceOf, source * 2)]
			local glow: number = if surface.glows then 1 else 0
			local at: number = count * SAMPLE_BYTES
			buffer.writef32(samples, at, x + dx * distance + nx * SURFACE_GAP)
			buffer.writef32(samples, at + 4, y + dy * distance + ny * SURFACE_GAP)
			buffer.writef32(samples, at + 8, z + dz * distance + nz * SURFACE_GAP)
			buffer.writef32(samples, at + 12, nx)
			buffer.writef32(samples, at + 16, ny)
			buffer.writef32(samples, at + 20, nz)
			buffer.writef32(samples, at + 24, surface.red)
			buffer.writef32(samples, at + 28, surface.green)
			buffer.writef32(samples, at + 32, surface.blue)
			buffer.writef32(samples, at + 36, surface.red * glow)
			buffer.writef32(samples, at + 40, surface.green * glow)
			buffer.writef32(samples, at + 44, surface.blue * glow)
			count += 1
		end
	end
	if insideHits > RAYS_PER_PROBE / 3 then
		return nil
	end
	if not checkSky then
		return { samples = samples, sampleCount = count }
	end
	-- One ray each is enough, because a probe averages up to 128 surfaces
	local sky: buffer = buffer.create(RAYS_PER_PROBE * 4)
	for i = 0, count - 1 do
		local at: number = i * SAMPLE_BYTES
		local dx: number, dy: number, dz: number = around(
			buffer.readf32(samples, at + 12),
			buffer.readf32(samples, at + 16),
			buffer.readf32(samples, at + 20),
			(i + 0.5) * 0.7548776662466927 % 1, -- spread evenly, and the same every time
			(i + 0.5) * 0.5698402909980532 % 1
		)
		local _, blocker: number = RayTracer.trace(
			scene,
			buffer.readf32(samples, at),
			buffer.readf32(samples, at + 4),
			buffer.readf32(samples, at + 8),
			dx,
			dy,
			dz,
			MAX_DISTANCE,
			true
		)
		buffer.writef32(sky, i * 4, if blocker < 0 then 1 else 0)
	end
	return { samples = samples, sampleCount = count, sky = sky }
end

-- Whether nothing is between a surface and a probe
local function canSee(scene: RayTracer.Scene, x: number, y: number, z: number, to: Vector3): boolean
	-- The direction isn't shortened to 1 stud, so a distance of 1 is the whole way
	local _, blocker: number = RayTracer.trace(scene, x, y, z, to.X - x, to.Y - y, to.Z - z, 1, true)
	return blocker < 0
end

-- Of the probes on a cell's floors, the nearest in height that a surface can see.
-- It must see the one at place, because that is where the surface was seen from.
local function nearestSeen(
	world: World,
	grid: Grid,
	probes: { number },
	place: Vector3,
	x: number,
	y: number,
	z: number
): number?
	local nearest: number? = nil
	local least: number = math.huge
	for _, probe: number in probes do
		local at: Vector3 = grid.places[probe]
		local gap: number = math.abs(at.Y - y)
		if gap < least and (at == place or canSee(world.scene, x, y, z, at)) then
			nearest, least = probe, gap
		end
	end
	return nearest
end

-- How much of the light at other probes comes back through the surfaces this one
-- sees: probe, red, green, blue, probe, red, ... It never changes, so once will do.
-- A surface only borrows from probes it can see, so light can't pass through walls.
function BounceTracing.borrow(world: World, probe: Probe, place: Vector3, grid: Grid): { number }
	local samples: buffer = probe.samples
	local slotOf: { [number]: number } = {}
	local shares: { number } = {}
	for i = 0, probe.sampleCount - 1 do
		local at: number = i * SAMPLE_BYTES
		-- The four probes around the surface, nearer ones counting for more
		local px: number, py: number, pz: number =
			buffer.readf32(samples, at), buffer.readf32(samples, at + 4), buffer.readf32(samples, at + 8)
		local cellX: number = (px - grid.x) / grid.pitchX - 0.5
		local cellZ: number = (pz - grid.z) / grid.pitchZ - 0.5
		local x: number, z: number = math.floor(cellX), math.floor(cellZ)
		local near: { number }, weights: { number } = {}, {}
		local total: number = 0
		for corner = 0, 3 do
			local cx: number, cz: number = x + corner % 2, z + corner // 2
			local weight: number = (1 - math.abs(cellX - cx)) * (1 - math.abs(cellZ - cz))
			if weight > 0 and cx >= 0 and cz >= 0 and cx < grid.countX and cz < grid.countZ then
				local other: number? = nearestSeen(world, grid, grid.probes[cx * grid.countZ + cz + 1], place, px, py, pz)
				if other then
					table.insert(near, other)
					table.insert(weights, weight)
					total += weight
				end
			end
		end
		for k, other: number in near do
			local share: number = weights[k] / total / RAYS_PER_PROBE
			local slot: number = slotOf[other] or 0
			if slot == 0 then
				slot = #shares + 1
				slotOf[other] = slot
				table.insert(shares, other)
				for _ = 1, 3 do
					table.insert(shares, 0)
				end
			end
			for channel = 1, 3 do
				shares[slot + channel] += buffer.readf32(samples, at + 20 + channel * 4) * share
			end
		end
	end
	return shares
end

-- Average light arriving at a probe
function BounceTracing.gather(world: World, probe: Probe, sky: Sky): (number, number, number)
	local samples: buffer = probe.samples
	local seen: buffer? = probe.sky
	local lx: number, ly: number, lz: number = sky.toLight.X, sky.toLight.Y, sky.toLight.Z
	local lightR: number = sky.light.R * sky.strength
	local lightG: number = sky.light.G * sky.strength
	local lightB: number = sky.light.B * sky.strength
	local fillR: number = sky.fill.R * sky.fillStrength
	local fillG: number = sky.fill.G * sky.fillStrength
	local fillB: number = sky.fill.B * sky.fillStrength
	local glow: number = sky.glow
	local red: number, green: number, blue: number = 0, 0, 0
	for i = 0, probe.sampleCount - 1 do
		local at: number = i * SAMPLE_BYTES
		local nx: number = buffer.readf32(samples, at + 12)
		local ny: number = buffer.readf32(samples, at + 16)
		local nz: number = buffer.readf32(samples, at + 20)
		local facing: number = nx * lx + ny * ly + nz * lz
		if facing > 0 and sky.strength > 0 then
			local _, blocker: number = RayTracer.trace(
				world.scene,
				buffer.readf32(samples, at),
				buffer.readf32(samples, at + 4),
				buffer.readf32(samples, at + 8),
				lx,
				ly,
				lz,
				MAX_DISTANCE,
				true
			)
			if blocker >= 0 then
				facing = 0
			end
		else
			facing = 0
		end
		local open: number = if seen then buffer.readf32(seen, i * 4) else 0.5 + 0.5 * ny -- surfaces facing up see more sky
		red += buffer.readf32(samples, at + 24) * (lightR * facing + fillR * open) + buffer.readf32(samples, at + 36) * glow
		green += buffer.readf32(samples, at + 28) * (lightG * facing + fillG * open) + buffer.readf32(samples, at + 40) * glow
		blue += buffer.readf32(samples, at + 32) * (lightB * facing + fillB * open) + buffer.readf32(samples, at + 44) * glow
	end
	return red / RAYS_PER_PROBE, green / RAYS_PER_PROBE, blue / RAYS_PER_PROBE
end

return BounceTracing
