--!strict
--!native
--!optimize 2
-- One thread's share of a mirror: follows the camera, traces new rays where they are
-- needed most, and paints the pixels. The maths for following and painting is in
-- Reflect, which is generated from C++ (see engine/kernels/reflect.h); the rays are
-- Roblox's own raycasts, which are faster than any we could write.
local Workspace = game:GetService("Workspace")

local Reflect = require(script.Parent.Reflect)

-- How the world is lit, in linear colour
export type Light = {
	toLight: Vector3, -- the sun or moon
	sun: Vector3, -- what it adds to a surface facing it
	shade: Vector3, -- what everything gets
	zenith: Vector3, -- the sky overhead
	horizon: Vector3,
	glow: number, -- how bright neon is
}

-- Light from the package's own PointLights, worked out at points of a grid
export type Bounce = {
	low: Vector3, -- the corner of the first cell
	cell: number, -- studs along each side
	countX: number,
	countY: number,
	countZ: number,
	values: buffer, -- three f32 per cell
}

export type Frame = {
	width: number, -- texels
	height: number,
	corner: Vector3, -- in the world
	right: Vector3, -- one texel along a row
	down: Vector3, -- one texel down
	normal: Vector3,
	studs: number, -- size of a texel
	eye: Vector3, -- the camera, in texels from the corner
	eyeBefore: Vector3?, -- nil to start again
	view: Vector3, -- which way the camera faces, as the mirror sees it
	cone: number,
	blur: number,
	strength: number,
	base: number,
	budget: number, -- seconds
	light: Light,
}

export type Result = { texels: buffer, pixels: buffer, rays: number, seconds: number, seen: number }

local TEXEL_BYTES: number = 20 -- as in reflect.h: light, depth, age
local FAR_AWAY: number = 100000
local REACH: number = 700 -- studs a ray looks
local OLDEST: number = 10 -- rays a texel is averaged over; more is smoother but slower to change
local CHANGED: number = 1.5 -- a ray this many times nearer or further than before has hit something new
local LEFT: number = 3 -- rays still counted then, so that things which move don't leave trails
local BRIGHTEST: number = 3 -- so that one lucky ray can't leave a spark
local SEE_THROUGH: number = 2 -- clear things a ray may pass

local ReflectionTracer = { TEXEL_BYTES = TEXEL_BYTES }

local nextTexel: number = 0 -- where this thread got to, so that every texel gets its turn
local count: number = 0 -- rays so far, to spread blurred ones evenly

local function linear(colour: Color3): Vector3
	return Vector3.new(colour.R ^ 2.2, colour.G ^ 2.2, colour.B ^ 2.2)
end

local function bounceAt(bounce: Bounce?, at: Vector3): Vector3
	if not bounce then
		return Vector3.zero
	end
	local spot: Vector3 = (at - bounce.low) / bounce.cell
	local x: number, y: number, z: number = spot.X // 1, spot.Y // 1, spot.Z // 1
	if x < 0 or y < 0 or z < 0 or x >= bounce.countX or y >= bounce.countY or z >= bounce.countZ then
		return Vector3.zero
	end
	local index: number = ((y * bounce.countZ + z) * bounce.countX + x) * 12
	return Vector3.new(
		buffer.readf32(bounce.values, index),
		buffer.readf32(bounce.values, index + 4),
		buffer.readf32(bounce.values, index + 8)
	)
end

-- The light coming back along a ray, and how far it went
local function follow(from: Vector3, direction: Vector3, light: Light, bounce: Bounce?, ignore: RaycastParams): (Vector3, number)
	local start: Vector3 = from
	for _ = 0, SEE_THROUGH do
		local hit: RaycastResult? = Workspace:Raycast(start, direction * REACH, ignore)
		if not hit then
			break
		end
		local thing: BasePart = hit.Instance :: BasePart
		if thing.Transparency > 0.6 and not thing:IsA("Terrain") then
			start = hit.Position + direction * 0.05
			continue
		end
		local far: number = (hit.Position - from).Magnitude
		local colour: Vector3 = linear(
			if not thing:IsA("Terrain")
				then thing.Color
				elseif hit.Material == Enum.Material.Water then Workspace.Terrain.WaterColor -- GetMaterialColor fails for water
				else Workspace.Terrain:GetMaterialColor(hit.Material)
		)
		if hit.Material == Enum.Material.Neon then
			return colour * light.glow, far
		end
		local normal: Vector3 = hit.Normal
		local out: Vector3 = hit.Position + normal * 0.05
		local arriving: Vector3 = light.shade * (0.75 + 0.25 * normal.Y) + bounceAt(bounce, out + normal)
		local facing: number = normal:Dot(light.toLight)
		if facing > 0 and not Workspace:Raycast(out, light.toLight * REACH, ignore) then
			arriving += light.sun * facing
		end
		return colour * arriving, far
	end
	return light.horizon:Lerp(light.zenith, math.clamp(direction.Y, 0, 1) ^ 0.5), FAR_AWAY
end

-- Does rows fromRow to toRow - 1 of a picture. before is the whole of the last one.
function ReflectionTracer.run(
	frame: Frame,
	before: buffer,
	bounce: Bounce?,
	ignore: RaycastParams,
	fromRow: number,
	toRow: number
): Result
	local started: number = os.clock()
	local width: number, height: number = frame.width, frame.height
	local bytes: number = width * height * TEXEL_BYTES
	local texels: buffer = buffer.create(bytes)
	local top: number, bottom: number = math.max(fromRow - 1, 0), math.min(toRow + 1, height) -- painting looks one row past
	local eye: Vector3 = frame.eye
	local eyeBefore: Vector3 = frame.eyeBefore or eye
	Reflect.reproject(
		before,
		texels,
		width,
		height,
		top,
		bottom,
		vector.create(eyeBefore.X, eyeBefore.Y, eyeBefore.Z),
		vector.create(eye.X, eye.Y, eye.Z),
		vector.create(frame.view.X, frame.view.Y, frame.view.Z),
		frame.cone
	)

	local first: number, size: number = fromRow * width, (toRow - fromRow) * width
	local rays: number = 0
	local normal: Vector3 = frame.normal
	local worldEye: Vector3 = frame.corner + frame.right * eye.X + frame.down * eye.Y + normal * (eye.Z * frame.studs)
	local function trace(index: number): ()
		local at: number = index * TEXEL_BYTES
		local age: number = buffer.readf32(texels, at + 16)
		count += 1
		-- Each ray leaves from somewhere else in the texel, so edges come out smooth
		local u: number, v: number = count * 0.7548776662466927 % 1, count * 0.5698402909980532 % 1
		local spot: Vector3 = frame.corner + frame.right * (index % width + u) + frame.down * (index // width + v) + normal * 0.02
		local away: Vector3 = (spot - worldEye).Unit
		local direction: Vector3 = away - normal * (2 * away:Dot(normal))
		if frame.blur > 0 then
			local y: number = 1 - 2 * (count * 0.8191725133961645 % 1)
			local ring: number, turn: number = math.sqrt(1 - y * y), count * 2.399963229728653
			direction += Vector3.new(math.cos(turn) * ring, y, math.sin(turn) * ring) * (frame.blur * math.sqrt(v))
			local out: number = direction:Dot(normal)
			if out < 0.02 then
				direction += normal * (0.04 - 2 * out) -- it mustn't go into the mirror
			end
			direction = direction.Unit
		end
		local light: Vector3, far: number = follow(spot, direction, frame.light, bounce, ignore)
		light = light:Min(Vector3.one * BRIGHTEST)
		local depth: number = far / frame.studs
		if age > LEFT then
			local change: number = depth / math.max(buffer.readf32(texels, at + 12), 0.01)
			if change > CHANGED or change < 1 / CHANGED then
				age = LEFT
			end
		end
		local share: number = 1 / (math.min(math.max(age, 0), OLDEST - 1) + 1)
		buffer.writef32(texels, at, math.lerp(buffer.readf32(texels, at), light.X, share))
		buffer.writef32(texels, at + 4, math.lerp(buffer.readf32(texels, at + 4), light.Y, share))
		buffer.writef32(texels, at + 8, math.lerp(buffer.readf32(texels, at + 8), light.Z, share))
		if age > 0 then -- averaged upside down, or one look at the sky would outweigh everything
			depth = 1 / math.lerp(1 / math.max(buffer.readf32(texels, at + 12), 0.01), 1 / math.max(depth, 0.01), share)
		end
		buffer.writef32(texels, at + 12, depth)
		buffer.writef32(texels, at + 16, math.min(math.max(age, 0) + 1, OLDEST))
		rays += 1
	end

	-- First those with nothing to show, then the rest in turn. The step visits texels
	-- far apart one after another, so that changes come in evenly.
	local seen: number = 0
	local step: number = 7919 -- a prime, so it reaches every one
	nextTexel %= size
	local tries: number = 0
	for wave = 1, 2 do
		for _ = 1, size do
			nextTexel = (nextTexel + step) % size
			local age: number = buffer.readf32(texels, (first + nextTexel) * TEXEL_BYTES + 16)
			if wave == 1 then
				seen += if age >= 0 then 1 else 0
			end
			if (wave == 1 and age == 0) or (wave == 2 and age > 0) then
				trace(first + nextTexel)
				if rays % 8 == 0 and os.clock() - started > frame.budget then
					break
				end
			end
			tries += 1
		end
		if os.clock() - started > frame.budget then
			break
		end
	end

	local pixels: buffer = buffer.create(width * height * 4)
	Reflect.paint(
		texels,
		pixels,
		width,
		height,
		fromRow,
		toRow,
		vector.create(eye.X, eye.Y, eye.Z),
		frame.strength,
		frame.base
	)
	local ownTexels: buffer, ownPixels: buffer = buffer.create(size * TEXEL_BYTES), buffer.create(size * 4)
	buffer.copy(ownTexels, 0, texels, first * TEXEL_BYTES, size * TEXEL_BYTES)
	buffer.copy(ownPixels, 0, pixels, first * 4, size * 4)
	return { texels = ownTexels, pixels = ownPixels, rays = rays, seconds = os.clock() - started, seen = seen }
end

return ReflectionTracer
