--!strict
-- Saves mesh triangles into ServerStorage.BounceLightBake so the game can trace
-- real shapes instead of boxes. With the game stopped, run this in Studio's
-- command bar, and again whenever you add new meshes:
--   require(game.ServerScriptService.BounceLight.BakeMeshes)(workspace)
-- Moving, resizing or recolouring parts doesn't need another bake. You can only
-- bake meshes that you or the game's owner own.
local AssetService = game:GetService("AssetService")
local EncodingService = game:GetService("EncodingService")
local ServerStorage = game:GetService("ServerStorage")

local SceneGeometry = require(script.Parent.SceneGeometry)

local CHUNK_LENGTH: number = 150000 -- a StringValue holds at most 200,000 characters

local function pack(id: string, mesh: EditableMesh): buffer?
	local vertexIds: { number } = mesh:GetVertices()
	local faceIds: { number } = mesh:GetFaces()
	if #vertexIds >= 65536 or #faceIds == 0 then
		return nil
	end
	local low: Vector3 = Vector3.one * math.huge
	local high: Vector3 = -low
	local points: { Vector3 } = {}
	local numberOf: { [number]: number } = {}
	for i, vertexId: number in vertexIds do
		local point: Vector3 = mesh:GetPosition(vertexId)
		points[i] = point
		numberOf[vertexId] = i - 1
		low = low:Min(point)
		high = high:Max(point)
	end
	local size: Vector3 = (high - low):Max(Vector3.one * 1e-6)

	local out: buffer = buffer.create(1 + #id + 8 + #points * 6 + #faceIds * 6)
	buffer.writeu8(out, 0, #id)
	buffer.writestring(out, 1, id)
	local at: number = 1 + #id
	buffer.writeu32(out, at, #points)
	buffer.writeu32(out, at + 4, #faceIds)
	at += 8
	for _, point: Vector3 in points do
		local scaled: Vector3 = (point - low) / size * 65535
		buffer.writeu16(out, at, math.round(scaled.X))
		buffer.writeu16(out, at + 2, math.round(scaled.Y))
		buffer.writeu16(out, at + 4, math.round(scaled.Z))
		at += 6
	end
	for _, faceId: number in faceIds do
		for _, vertexId: number in mesh:GetFaceVertices(faceId) do
			buffer.writeu16(out, at, numberOf[vertexId])
			at += 2
		end
	end
	return out
end

return function(map: Instance): string
	local packed: { [string]: buffer } = {}
	local skipped: { [string]: boolean } = {}
	local meshCount: number, skippedCount: number, totalBytes: number = 0, 0, 4
	local parts: { BasePart } = SceneGeometry.parts(map, 0)
	for _, part: BasePart in SceneGeometry.movingParts(map) do
		table.insert(parts, part)
	end
	for _, part: BasePart in parts do
		if not part:IsA("MeshPart") or part.MeshId == "" or packed[part.MeshId] or skipped[part.MeshId] then
			continue
		end
		local id: string = part.MeshId
		local data: buffer? = nil
		local ok: boolean, problem: unknown = pcall(function(): ()
			local mesh: EditableMesh = AssetService:CreateEditableMeshAsync(part.MeshContent)
			data = pack(id, mesh)
			mesh:Destroy()
		end)
		if data then
			packed[id] = data
			meshCount += 1
			totalBytes += buffer.len(data)
		else
			skipped[id] = true
			skippedCount += 1
			warn(`[BounceLight] {part:GetFullName()} stays a box: {if ok then "mesh is empty or too detailed" else tostring(problem)}`)
		end
	end

	local all: buffer = buffer.create(totalBytes)
	buffer.writeu32(all, 0, meshCount)
	local at: number = 4
	for _, data: buffer in packed do
		buffer.copy(all, at, data)
		at += buffer.len(data)
	end
	local squeezed: buffer = EncodingService:CompressBuffer(all, Enum.CompressionAlgorithm.Zstd, 19)
	local text: string = buffer.tostring(EncodingService:Base64Encode(squeezed))

	local folder: Folder = Instance.new("Folder")
	folder.Name = SceneGeometry.BAKE_NAME
	for first = 1, #text, CHUNK_LENGTH do
		local chunk: StringValue = Instance.new("StringValue")
		chunk.Name = "Chunk" .. (first // CHUNK_LENGTH + 1)
		chunk.Value = string.sub(text, first, first + CHUNK_LENGTH - 1)
		chunk.Parent = folder
	end
	local previous: Instance? = ServerStorage:FindFirstChild(SceneGeometry.BAKE_NAME)
	if previous then
		previous:Destroy()
	end
	folder.Parent = ServerStorage

	local summary: string = `Baked {meshCount} meshes into {#text // 1024} KB, skipped {skippedCount}`
	print("[BounceLight] " .. summary)
	return summary
end
