--!strict
--!native
--!optimize 2
-- Turns parts into world-space triangles for the ray tracer. Mesh shapes come
-- from ServerStorage.BounceLightBake (see BakeMeshes), because a running game
-- may not read mesh triangles. A mesh that was never baked is traced as a box,
-- and so are balls, cylinders, wedges and unions.
local CollectionService = game:GetService("CollectionService")
local EncodingService = game:GetService("EncodingService")
local ServerStorage = game:GetService("ServerStorage")

local RayTracer = require(script.Parent.RayTracer)

export type Mesh = {
	vertices: buffer, -- xyz per vertex (u16), 0..65535 across the part's size
	faces: buffer, -- three vertex numbers per triangle (u16)
	faceCount: number,
}

-- Each surface is four f32: how much red, green and blue light it reflects (linear,
-- 0..1), and 1 if it glows. Kept in a buffer because a big map has tens of thousands,
-- and every thread gets a copy.
local SURFACE_BYTES: number = 16

export type Geometry = {
	corners: buffer, -- three world-space points per triangle (f32)
	surfaceOf: buffer, -- triangle -> its surface, counted from 1 (u16)
	surfaces: buffer,
	triangleCount: number,
	boxedMeshes: number, -- MeshParts that had no baked shape
	parts: { BasePart }, -- in the order of surfaces
	low: Vector3, -- the corners of everything traced
	high: Vector3,
}

local BAKE_NAME: string = "BounceLightBake"
local IGNORE_TAG: string = "BounceLightIgnore"
local MOVING_TAG: string = "BounceLightMoving"
local MAX_SURFACES: number = 65535
local STRETCH: number = 50 -- parts looked at between rests

local SceneGeometry = { BAKE_NAME = BAKE_NAME, MOVING_TAG = MOVING_TAG, SURFACE_BYTES = SURFACE_BYTES }

local function noRest(): () end

local function hasTag(item: Instance, map: Instance, tag: string): boolean
	local at: Instance? = item
	while at and at ~= map do
		if CollectionService:HasTag(at, tag) then
			return true
		end
		at = at.Parent
	end
	return false
end

local function isVisible(part: BasePart): boolean
	return not part:IsA("Terrain") and part.Transparency < 0.9
end

-- Anchored, visible parts that aren't tagged BounceLightIgnore or BounceLightMoving.
-- They are listed in one go and then looked at a few at a time. Walking the map with
-- rests in between would miss parts that a script moves to another folder meanwhile,
-- or find them twice.
function SceneGeometry.parts(map: Instance, minSize: number, mayRest: RayTracer.Rest?): { BasePart }
	local rest: RayTracer.Rest = mayRest or noRest
	local listed: { Instance } = map:QueryDescendants("BasePart")
	local skipped: { [Instance]: boolean } = {}
	for _, tag: string in { IGNORE_TAG, MOVING_TAG } do
		for _, item: Instance in CollectionService:GetTagged(tag) do
			skipped[item] = true
		end
	end
	rest()
	-- Still in the map, and neither skipped nor inside something that is
	local function counts(item: Instance): boolean
		local at: Instance? = item
		while at and at ~= map do
			if skipped[at] then
				return false
			end
			at = at.Parent
		end
		return at ~= nil
	end
	local parts: { BasePart } = {}
	for i, item: Instance in listed do
		if
			item:IsA("BasePart")
			and item.Anchored
			and isVisible(item)
			and math.max(item.Size.X, item.Size.Y, item.Size.Z) >= minSize
			and counts(item)
		then
			table.insert(parts, item)
		end
		if i % STRETCH == 0 then
			rest()
		end
	end
	return parts
end

-- Parts tagged BounceLightMoving, or inside something that is, whether or not they
-- can be seen
function SceneGeometry.taggedParts(map: Instance): { BasePart }
	local parts: { BasePart } = {}
	local found: { [Instance]: boolean } = {}
	local function add(item: Instance): ()
		if item:IsA("BasePart") and not found[item] then
			found[item] = true
			table.insert(parts, item)
		end
	end
	for _, tagged: Instance in CollectionService:GetTagged(MOVING_TAG) do
		if tagged:IsDescendantOf(map) then
			add(tagged)
			for _, item: Instance in tagged:GetDescendants() do
				add(item)
			end
		end
	end
	return parts
end

-- The tagged parts that light can hit. They needn't be anchored, and are found again
-- each time, so they can come and go.
function SceneGeometry.movingParts(map: Instance, tagged: { BasePart }?): { BasePart }
	local parts: { BasePart } = {}
	for _, part: BasePart in tagged or SceneGeometry.taggedParts(map) do
		if isVisible(part) and not hasTag(part, map, IGNORE_TAG) then
			table.insert(parts, part)
		end
	end
	return parts
end

local function makeBox(): Mesh
	local vertices: buffer = buffer.create(8 * 6)
	for corner = 0, 7 do
		for axis = 0, 2 do
			local high: boolean = bit32.extract(corner, axis) == 1
			buffer.writeu16(vertices, corner * 6 + axis * 2, if high then 65535 else 0)
		end
	end
	local list: { number } = {
		0, 2, 3, 0, 3, 1, 4, 5, 7, 4, 7, 6, -- back, front
		0, 1, 5, 0, 5, 4, 2, 6, 7, 2, 7, 3, -- bottom, top
		0, 4, 6, 0, 6, 2, 1, 3, 7, 1, 7, 5, -- left, right
	}
	local faces: buffer = buffer.create(#list * 2)
	for i, vertex: number in list do
		buffer.writeu16(faces, (i - 1) * 2, vertex)
	end
	return { vertices = vertices, faces = faces, faceCount = #list // 3 }
end

local function loadBake(rest: RayTracer.Rest): { [string]: Mesh }
	local meshes: { [string]: Mesh } = {}
	local folder: Instance? = ServerStorage:FindFirstChild(BAKE_NAME)
	if not folder then
		return meshes
	end
	local chunks: { string } = {}
	for number = 1, #folder:GetChildren() do
		local chunk: Instance? = folder:FindFirstChild("Chunk" .. number)
		if not chunk or not chunk:IsA("StringValue") then
			warn(`[BounceLight] {BAKE_NAME} is missing Chunk{number}; tracing boxes instead`)
			return meshes
		end
		table.insert(chunks, chunk.Value)
	end
	if #chunks == 0 then
		return meshes
	end
	local packed: buffer = EncodingService:Base64Decode(buffer.fromstring(table.concat(chunks)))
	local data: buffer = EncodingService:DecompressBuffer(packed, Enum.CompressionAlgorithm.Zstd)

	local at: number = 4
	for _ = 1, buffer.readu32(data, 0) do
		local idLength: number = buffer.readu8(data, at)
		local id: string = buffer.readstring(data, at + 1, idLength)
		at += 1 + idLength
		local vertexBytes: number = buffer.readu32(data, at) * 6
		local faceCount: number = buffer.readu32(data, at + 4)
		at += 8
		local vertices: buffer = buffer.create(vertexBytes)
		buffer.copy(vertices, 0, data, at, vertexBytes)
		at += vertexBytes
		local faces: buffer = buffer.create(faceCount * 6)
		buffer.copy(faces, 0, data, at, faceCount * 6)
		at += faceCount * 6
		meshes[id] = { vertices = vertices, faces = faces, faceCount = faceCount }
		rest()
	end
	return meshes
end

-- Adds one part's triangles, starting at the given triangle number
local function addPart(
	mesh: Mesh,
	frame: CFrame,
	size: Vector3,
	corners: buffer,
	surfaceOf: buffer,
	surface: number,
	start: number
): ()
	local right: Vector3 = frame.RightVector * size.X / 65535
	local up: Vector3 = frame.UpVector * size.Y / 65535
	local back: Vector3 = -frame.LookVector * size.Z / 65535
	local origin: Vector3 = frame * (size * -0.5)
	local vertices: buffer = mesh.vertices
	local faces: buffer = mesh.faces
	for index = 0, mesh.faceCount * 3 - 1 do
		local vertex: number = buffer.readu16(faces, index * 2) * 6
		local point: Vector3 = origin
			+ right * buffer.readu16(vertices, vertex)
			+ up * buffer.readu16(vertices, vertex + 2)
			+ back * buffer.readu16(vertices, vertex + 4)
		local to: number = start * 36 + index * 12
		buffer.writef32(corners, to, point.X)
		buffer.writef32(corners, to + 4, point.Y)
		buffer.writef32(corners, to + 8, point.Z)
	end
	for face = start, start + mesh.faceCount - 1 do
		buffer.writeu16(surfaceOf, face * 2, surface)
	end
end

local baked: { [string]: Mesh }? = nil -- kept, as moving parts need it again and again

-- The largest of some parts, in the same order. Sorting them all would take too long
-- for one frame, so this narrows down the size to stop at.
local function largest(parts: { BasePart }, most: number, rest: RayTracer.Rest): { BasePart }
	local sizes: { number } = table.create(#parts)
	local low: number, high: number = 0, 0
	for i, part: BasePart in parts do
		sizes[i] = part.Size.Magnitude
		high = math.max(high, sizes[i])
		if i % STRETCH == 0 then
			rest()
		end
	end
	local function countOver(limit: number): number
		local count: number = 0
		for _, size: number in sizes do
			count += if size > limit then 1 else 0
		end
		rest()
		return count
	end
	for _ = 1, 40 do -- at most this many are over high, and more than this over low
		local middle: number = (low + high) / 2
		if countOver(middle) > most then
			low = middle
		else
			high = middle
		end
	end
	local spare: number = most - countOver(high) -- for those of about the same size as the limit
	local kept: { BasePart } = {}
	for i, part: BasePart in parts do
		if sizes[i] > high then
			table.insert(kept, part)
		elseif sizes[i] > low and spare > 0 then
			spare -= 1
			table.insert(kept, part)
		end
		if i % STRETCH == 0 then
			rest()
		end
	end
	return kept
end

-- The triangles of some parts. rest() is called often and may let a frame through.
function SceneGeometry.triangles(parts: { BasePart }, rest: RayTracer.Rest): Geometry
	if #parts > MAX_SURFACES then
		warn(`[BounceLight] {#parts} parts found; only the largest {MAX_SURFACES} are traced`)
		parts = largest(parts, MAX_SURFACES, rest)
	end
	local meshes: { [string]: Mesh } = baked or loadBake(rest)
	baked = meshes
	local box: Mesh = makeBox()

	local chosen: { Mesh } = {}
	local triangleCount: number = 0
	local boxedMeshes: number = 0
	local low: Vector3 = Vector3.one * math.huge
	local high: Vector3 = -low
	for i, part: BasePart in parts do
		local mesh: Mesh = box
		if part:IsA("MeshPart") then
			local shape: Mesh? = meshes[part.MeshId]
			if shape then
				mesh = shape
			else
				boxedMeshes += 1
			end
		end
		chosen[i] = mesh
		triangleCount += mesh.faceCount
		local frame: CFrame, size: Vector3 = part.CFrame, part.Size
		local reach: Vector3 = (frame.RightVector:Abs() * size.X + frame.UpVector:Abs() * size.Y + frame.LookVector:Abs() * size.Z)
			/ 2
		low = low:Min(part.Position - reach)
		high = high:Max(part.Position + reach)
		if i % STRETCH == 0 then
			rest()
		end
	end

	local corners: buffer = RayTracer.reserve(triangleCount * 36, rest)
	local surfaceOf: buffer = RayTracer.reserve(triangleCount * 2, rest)
	local surfaces: buffer = RayTracer.reserve(#parts * SURFACE_BYTES, rest)
	rest()
	local start: number = 0
	for i, part: BasePart in parts do
		local colour: Color3 = part.Color
		local at: number = (i - 1) * SURFACE_BYTES
		buffer.writef32(surfaces, at, colour.R ^ 2.2)
		buffer.writef32(surfaces, at + 4, colour.G ^ 2.2)
		buffer.writef32(surfaces, at + 8, colour.B ^ 2.2)
		buffer.writef32(surfaces, at + 12, if part.Material == Enum.Material.Neon then 1 else 0)
		addPart(chosen[i], part.CFrame, part.Size, corners, surfaceOf, i, start)
		start += chosen[i].faceCount
		rest()
	end

	return {
		corners = corners,
		surfaceOf = surfaceOf,
		surfaces = surfaces,
		triangleCount = triangleCount,
		boxedMeshes = boxedMeshes,
		parts = parts,
		low = low,
		high = high,
	}
end

function SceneGeometry.collect(map: Instance, minSize: number, rest: RayTracer.Rest): Geometry
	return SceneGeometry.triangles(SceneGeometry.parts(map, minSize, rest), rest)
end

return SceneGeometry
