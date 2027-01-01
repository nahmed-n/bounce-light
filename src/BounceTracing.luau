--!strict
--!native
--!optimize 2
-- The maths of bounced light, with no instances, so it can run on any thread.
-- What a probe sees never changes, so look() runs once per probe. After that
-- gather() only traces rays towards the sun or moon as they move.
local RayTracer = require(script.Parent.RayTracer)
local SceneGeometry = require(script.Parent.SceneGeometry)

export type Solid = {
	scene: RayTracer.Scene,
	surfaceOf: buffer, -- input triangle -> its surface, counted from 1 (u16)
	surfaces: buffer, -- see SceneGeometry
}

export type World = Solid & {
	moving: Solid?, -- doors and such, apart from the rest so that they can change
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
	-- Only when something can move:
	still: buffer?, -- per ray, what it hits when nothing is in the way: distance (f64), triangle (i32)
	reach: buffer?, -- per ray, how far it gets (f32)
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
local STILL_BYTES: number = 12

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

-- Which way surface i of a probe looks for the sky: spread evenly, and the same every time
local function skyDirection(i: number, nx: number, ny: number, nz: number): (number, number, number)
	return around(nx, ny, nz, (i + 0.5) * 0.7548776662466927 % 1, (i + 0.5) * 0.5698402909980532 % 1)
end

local BounceTracing = { RAYS_PER_PROBE = RAYS_PER_PROBE }

-- Whether anything is in the way of a ray
local function isBlocked(
	world: World,
	x: number,
	y: number,
	z: number,
	dx: number,
	dy: number,
	dz: number,
	distance: number
): boolean
	local _, blocker: number = RayTracer.trace(world.scene, x, y, z, dx, dy, dz, distance, true)
	local moving: Solid? = world.moving
	if blocker < 0 and moving then
		_, blocker = RayTracer.trace(moving.scene, x, y, z, dx, dy, dz, distance, true)
	end
	return blocker >= 0
end

-- Whether a ray passes through any of some boxes: low corner, high corner, low, ...
local function crosses(
	boxes: { Vector3 },
	x: number,
	y: number,
	z: number,
	dx: number,
	dy: number,
	dz: number,
	distance: number
): boolean
	for i = 1, #boxes, 2 do
		local low: Vector3, high: Vector3 = boxes[i], boxes[i + 1]
		local ax: number, bx: number = (low.X - x) / dx, (high.X - x) / dx
		local ay: number, by: number = (low.Y - y) / dy, (high.Y - y) / dy
		local az: number, bz: number = (low.Z - z) / dz, (high.Z - z) / dz
		local enter: number = math.max(math.min(ax, bx), math.min(ay, by), math.min(az, bz), 0)
		local leave: number = math.min(math.max(ax, bx), math.max(ay, by), math.max(az, bz), distance)
		if not (enter > leave) then -- this way round, so an odd case counts as a yes
			return true
		end
	end
	return false
end

-- Records what a probe can see; nil if it is stuck inside something. checkSky
-- also finds which of the surfaces it sees are under open sky. Give it the old
-- probe when only moving parts have changed.
function BounceTracing.look(world: World, x: number, y: number, z: number, checkSky: boolean?, old: Probe?): Probe?
	local scene: RayTracer.Scene = world.scene
	local samples: buffer = buffer.create(RAYS_PER_PROBE * SAMPLE_BYTES)
	local count: number = 0
	local insideHits: number = 0
	local stillInside: number = 0 -- the same, leaving out moving parts
	local moving: Solid? = world.moving
	local known: buffer? = if old then old.still else nil
	local still: buffer? = known or (if moving then buffer.create(RAYS_PER_PROBE * STILL_BYTES) else nil)
	local reach: buffer? = if moving then buffer.create(RAYS_PER_PROBE * 4) else nil
	for ray = 0, RAYS_PER_PROBE - 1 do
		local dx: number, dy: number, dz: number = sphereDirection(ray)
		local distance: number, triangle: number = 0, 0
		if known then
			distance, triangle = buffer.readf64(known, ray * STILL_BYTES), buffer.readi32(known, ray * STILL_BYTES + 8)
		end
		if not known or (triangle >= 0 and RayTracer.isRemoved(scene, triangle)) then
			distance, triangle = RayTracer.trace(scene, x, y, z, dx, dy, dz, MAX_DISTANCE, false)
		end
		local hit: Solid = world
		if moving and still and reach then
			buffer.writef64(still, ray * STILL_BYTES, distance)
			buffer.writei32(still, ray * STILL_BYTES + 8, triangle)
			local nearer: number, movingTriangle: number =
				RayTracer.trace(moving.scene, x, y, z, dx, dy, dz, math.min(distance, MAX_DISTANCE), false)
			if movingTriangle >= 0 then
				if triangle >= 0 then
					local nx: number, ny: number, nz: number = RayTracer.normal(scene, triangle)
					stillInside += if nx * dx + ny * dy + nz * dz > 0 then 1 else 0
				end
				distance, triangle, hit = nearer, movingTriangle, moving
			end
			buffer.writef32(reach, ray * 4, math.min(distance, MAX_DISTANCE))
		end
		if triangle >= 0 then
			local nx: number, ny: number, nz: number = RayTracer.normal(hit.scene, triangle)
			if nx * dx + ny * dy + nz * dz > 0 then
				insideHits += 1
				stillInside += if hit == world then 1 else 0
				nx, ny, nz = -nx, -ny, -nz
			end
			local source: number = RayTracer.sourceTriangle(hit.scene, triangle)
			local surface: number = (buffer.readu16(hit.surfaceOf, source * 2) - 1) * SceneGeometry.SURFACE_BYTES
			local red: number = buffer.readf32(hit.surfaces, surface)
			local green: number = buffer.readf32(hit.surfaces, surface + 4)
			local blue: number = buffer.readf32(hit.surfaces, surface + 8)
			local glow: number = buffer.readf32(hit.surfaces, surface + 12)
			local at: number = count * SAMPLE_BYTES
			buffer.writef32(samples, at, x + dx * distance + nx * SURFACE_GAP)
			buffer.writef32(samples, at + 4, y + dy * distance + ny * SURFACE_GAP)
			buffer.writef32(samples, at + 8, z + dz * distance + nz * SURFACE_GAP)
			buffer.writef32(samples, at + 12, nx)
			buffer.writef32(samples, at + 16, ny)
			buffer.writef32(samples, at + 20, nz)
			buffer.writef32(samples, at + 24, red)
			buffer.writef32(samples, at + 28, green)
			buffer.writef32(samples, at + 32, blue)
			buffer.writef32(samples, at + 36, red * glow)
			buffer.writef32(samples, at + 40, green * glow)
			buffer.writef32(samples, at + 44, blue * glow)
			count += 1
		end
	end
	if stillInside > RAYS_PER_PROBE / 3 then
		return nil
	elseif insideHits > RAYS_PER_PROBE / 3 then
		count = 0 -- something moved over it, so it stays dark until that moves away
	end
	if not checkSky then
		return { samples = samples, sampleCount = count, still = still, reach = reach }
	end
	-- One ray each is enough, because a probe averages up to 128 surfaces
	local sky: buffer = buffer.create(RAYS_PER_PROBE * 4)
	for i = 0, count - 1 do
		local at: number = i * SAMPLE_BYTES
		local dx: number, dy: number, dz: number = skyDirection(
			i,
			buffer.readf32(samples, at + 12),
			buffer.readf32(samples, at + 16),
			buffer.readf32(samples, at + 20)
		)
		local isHidden: boolean = isBlocked(
			world,
			buffer.readf32(samples, at),
			buffer.readf32(samples, at + 4),
			buffer.readf32(samples, at + 8),
			dx,
			dy,
			dz,
			MAX_DISTANCE
		)
		buffer.writef32(sky, i * 4, if isHidden then 0 else 1)
	end
	return { samples = samples, sampleCount = count, sky = sky, still = still, reach = reach }
end

-- Whether nothing is between a surface and a probe
local function canSee(world: World, x: number, y: number, z: number, to: Vector3): boolean
	-- The direction isn't shortened to 1 stud, so a distance of 1 is the whole way
	return not isBlocked(world, x, y, z, to.X - x, to.Y - y, to.Z - z, 1)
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
		if gap < least and (at == place or canSee(world, x, y, z, at)) then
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

-- What a move means for a probe, given boxes around where the parts were and are:
-- whether it sees different surfaces, whether it may borrow from different probes,
-- and whether its own light may differ. Sky rays are traced again here.
function BounceTracing.affected(
	world: World,
	probe: Probe,
	place: Vector3,
	grid: Grid?,
	boxes: { Vector3 },
	sky: Sky
): (boolean, boolean, boolean)
	local reach: buffer? = probe.reach
	if not reach then
		return true, true, true -- nothing could move until now
	end
	for ray = 0, RAYS_PER_PROBE - 1 do
		local dx: number, dy: number, dz: number = sphereDirection(ray)
		if crosses(boxes, place.X, place.Y, place.Z, dx, dy, dz, buffer.readf32(reach, ray * 4)) then
			return true, true, true
		end
	end
	local samples: buffer = probe.samples
	local seen: buffer? = probe.sky
	local toLight: Vector3 = sky.toLight
	local newLinks: boolean, newLight: boolean = false, false
	for i = 0, probe.sampleCount - 1 do
		local at: number = i * SAMPLE_BYTES
		local x: number, y: number, z: number =
			buffer.readf32(samples, at), buffer.readf32(samples, at + 4), buffer.readf32(samples, at + 8)
		local nx: number, ny: number, nz: number =
			buffer.readf32(samples, at + 12), buffer.readf32(samples, at + 16), buffer.readf32(samples, at + 20)
		if seen then
			local dx: number, dy: number, dz: number = skyDirection(i, nx, ny, nz)
			if crosses(boxes, x, y, z, dx, dy, dz, MAX_DISTANCE) then
				local open: number = if isBlocked(world, x, y, z, dx, dy, dz, MAX_DISTANCE) then 0 else 1
				newLight = newLight or open ~= buffer.readf32(seen, i * 4)
				buffer.writef32(seen, i * 4, open)
			end
		end
		if not newLight and sky.strength > 0 and nx * toLight.X + ny * toLight.Y + nz * toLight.Z > 0 then
			newLight = crosses(boxes, x, y, z, toLight.X, toLight.Y, toLight.Z, MAX_DISTANCE)
		end
		if grid and not newLinks then
			local cellX: number = math.floor((x - grid.x) / grid.pitchX - 0.5)
			local cellZ: number = math.floor((z - grid.z) / grid.pitchZ - 0.5)
			for corner = 0, 3 do
				local cx: number, cz: number = cellX + corner % 2, cellZ + corner // 2
				if cx >= 0 and cz >= 0 and cx < grid.countX and cz < grid.countZ then
					for _, other: number in grid.probes[cx * grid.countZ + cz + 1] do
						local to: Vector3 = grid.places[other]
						newLinks = newLinks or crosses(boxes, x, y, z, to.X - x, to.Y - y, to.Z - z, 1)
					end
				end
			end
		end
	end
	return false, newLinks, newLight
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
			local isShaded: boolean = isBlocked(
				world,
				buffer.readf32(samples, at),
				buffer.readf32(samples, at + 4),
				buffer.readf32(samples, at + 8),
				lx,
				ly,
				lz,
				MAX_DISTANCE
			)
			if isShaded then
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
