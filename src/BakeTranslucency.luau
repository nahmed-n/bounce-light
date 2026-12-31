--!strict
-- Works out how light shines through your meshes, ahead of time. Tag each
-- MeshPart "Translucent", then with the game stopped run this in Studio's
-- command bar, and again whenever you change or resize one:
--   require(game.ServerScriptService.BounceLight.BakeTranslucency)(workspace)
-- Attributes you can set on the part:
--   LightDepth: how many studs light travels inside before most of it is gone
--   MaskSize: pixels along each side of the masks, 16 to 128; 64 if left out
-- Meshes must be closed, with texture coordinates that don't overlap. You can
-- only bake meshes that you or the game's owner own.
local AssetService = game:GetService("AssetService")
local CollectionService = game:GetService("CollectionService")
local EncodingService = game:GetService("EncodingService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local LightMasks = require(script.Parent.LightMasks)

local TAG: string = "Translucent"
local FOLDER_NAME: string = "BounceLightMasks"
local MASK_NAME: string = "TranslucencyMask" -- attribute that links a part to its mask
local CHUNK_LENGTH: number = 150000 -- a StringValue holds at most 200,000 characters
local SLICE: number = 0.05 -- seconds of work before letting Studio draw

local function toVector(value: Vector3): vector
	return vector.create(value.X, value.Y, value.Z)
end

local function readShape(part: MeshPart): LightMasks.Shape
	local mesh: EditableMesh = AssetService:CreateEditableMeshAsync(part.MeshContent)
	local scale: vector = toVector(part.Size) / toVector(part.MeshSize:Max(Vector3.one * 1e-6))
	local shape: LightMasks.Shape = { points = {}, uvs = {}, corners = {}, uvCorners = {} }
	local pointOf: { [number]: number } = {}
	for i, id: number in mesh:GetVertices() do
		shape.points[i] = toVector(mesh:GetPosition(id)) * scale
		pointOf[id] = i
	end
	local uvOf: { [number]: number } = {}
	for _, face: number in mesh:GetFaces() do
		for _, id: number in mesh:GetFaceVertices(face) do
			table.insert(shape.corners, pointOf[id])
		end
		for _, id: number in mesh:GetFaceUVs(face) do
			if not uvOf[id] then
				local uv: Vector2 = mesh:GetUV(id) or Vector2.zero
				table.insert(shape.uvs, vector.create(uv.X, uv.Y, 0))
				uvOf[id] = #shape.uvs
			end
			table.insert(shape.uvCorners, uvOf[id])
		end
	end
	mesh:Destroy()
	return shape
end

local function numberFrom(part: MeshPart, name: string, default: number, low: number, high: number): number
	local value: unknown = part:GetAttribute(name)
	return math.clamp(if type(value) == "number" and value == value then value else default, low, high)
end

return function(map: Instance): string
	local sliceStart: number = os.clock()
	local function rest(): ()
		if os.clock() - sliceStart > SLICE then
			task.wait()
			sliceStart = os.clock()
		end
	end

	local totalLength: number = 0
	local folder: Folder = Instance.new("Folder")
	folder.Name = FOLDER_NAME
	local nameOf: { [string]: string } = {} -- copies of the same mesh share masks
	local problems: { [string]: string } = {}
	local baked: number, refused: number = 0, 0
	for _, part: Instance in CollectionService:GetTagged(TAG) do
		if not part:IsDescendantOf(map) then
			continue
		end
		if not part:IsA("MeshPart") then
			warn(`[BounceLight] {part:GetFullName()} can't be translucent: only MeshParts can`)
			refused += 1
			continue
		end
		local depth: number = numberFrom(part, "LightDepth", 1, 0.01, 1000)
		local size: number = math.floor(numberFrom(part, "MaskSize", 64, 16, 128))
		local id: string = if part.MeshId ~= "" then part.MeshId else part:GetFullName()
		local key: string = string.format("%s %.3f %.3f %.3f %.3f %d", id, part.Size.X, part.Size.Y, part.Size.Z, depth, size)
		if not nameOf[key] and not problems[key] then
			local ok: boolean, result: unknown = pcall(function(): string?
				local shape: LightMasks.Shape = readShape(part)
				local problem: string? = LightMasks.problem(shape)
				if problem then
					return problem
				end
				local masks: buffer = LightMasks.bake(shape, size, depth, rest)
				local squeezed: buffer = EncodingService:CompressBuffer(masks, Enum.CompressionAlgorithm.Zstd, 19)
				local text: string = buffer.tostring(EncodingService:Base64Encode(squeezed))
				local saved: Folder = Instance.new("Folder")
				baked += 1
				totalLength += #text
				saved.Name = `Mask{baked}`
				for first = 1, #text, CHUNK_LENGTH do
					local chunk: StringValue = Instance.new("StringValue")
					chunk.Name = "Chunk" .. (first // CHUNK_LENGTH + 1)
					chunk.Value = string.sub(text, first, first + CHUNK_LENGTH - 1)
					chunk.Parent = saved
				end
				saved:SetAttribute("Size", size)
				saved:SetAttribute("Directions", LightMasks.DIRECTIONS)
				saved:SetAttribute("Chunks", #saved:GetChildren())
				saved.Parent = folder
				nameOf[key] = saved.Name
				return nil
			end)
			if not nameOf[key] then
				problems[key] = tostring(result)
			end
		end
		local name: string? = nameOf[key]
		part:SetAttribute(MASK_NAME, name)
		if not name then
			refused += 1
			warn(`[BounceLight] {part:GetFullName()} can't be translucent: {problems[key]}`)
		end
	end

	local previous: Instance? = ReplicatedStorage:FindFirstChild(FOLDER_NAME)
	if previous then
		previous:Destroy()
	end
	folder.Parent = ReplicatedStorage
	local summary: string = `Baked light masks for {baked} meshes into {totalLength // 1024} KB, refused {refused} parts`
	print("[BounceLight] " .. summary)
	return summary
end
