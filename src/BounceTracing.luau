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

local BounceTracing = { RAYS_PER_PROBE = RAYS_PER_PROBE }

-- Records what a probe can see; nil if it is stuck inside something
function BounceTracing.look(world: World, x: number, y: number, z: number): Probe?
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
	return { samples = samples, sampleCount = count }
end

-- Average light arriving at a probe
function BounceTracing.gather(world: World, probe: Probe, sky: Sky): (number, number, number)
	local samples: buffer = probe.samples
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
		local open: number = 0.5 + 0.5 * ny -- surfaces facing up see more sky
		red += buffer.readf32(samples, at + 24) * (lightR * facing + fillR * open) + buffer.readf32(samples, at + 36) * glow
		green += buffer.readf32(samples, at + 28) * (lightG * facing + fillG * open) + buffer.readf32(samples, at + 40) * glow
		blue += buffer.readf32(samples, at + 32) * (lightB * facing + fillB * open) + buffer.readf32(samples, at + 44) * glow
	end
	return red / RAYS_PER_PROBE, green / RAYS_PER_PROBE, blue / RAYS_PER_PROBE
end

return BounceTracing
