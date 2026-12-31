--!strict
-- Builds the test scene: 100 objects that can glow, and scenery for the bounced
-- light. The meshes are made here, so nothing has to be uploaded.
local AssetService = game:GetService("AssetService")
local CollectionService = game:GetService("CollectionService")
local EncodingService = game:GetService("EncodingService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local ServerStorage = game:GetService("ServerStorage")
local Workspace = game:GetService("Workspace")

local BounceLight = require(ServerScriptService.BounceLight)

type Kind = { name: string, colour: Color3 }
local KINDS: { Kind } = {
	{ name = "Candle", colour = Color3.fromRGB(240, 225, 195) },
	{ name = "Leaf", colour = Color3.fromRGB(90, 150, 60) },
	{ name = "Statue", colour = Color3.fromRGB(120, 190, 150) },
}

local function readChunks(folder: Instance): string
	local parts: { string } = {}
	for i = 1, #folder:GetChildren() do
		parts[i] = (folder:FindFirstChild("Chunk" .. i) :: StringValue).Value
	end
	return table.concat(parts)
end

local function makeMesh(name: string): MeshPart
	local folder: Instance = (ServerStorage:WaitForChild("TestMeshes") :: Instance):WaitForChild(name)
	local data: buffer = EncodingService:Base64Decode(buffer.fromstring(readChunks(folder)))
	local pointCount: number = buffer.readu32(data, 0)
	local uvCount: number = buffer.readu32(data, 4)
	local triangleCount: number = buffer.readu32(data, 8)
	local mesh: EditableMesh = AssetService:CreateEditableMesh()
	local points: { number }, uvs: { number } = {}, {}
	for i = 0, pointCount - 1 do
		local at: number = 12 + i * 12
		points[i] = mesh:AddVertex(
			Vector3.new(buffer.readf32(data, at), buffer.readf32(data, at + 4), buffer.readf32(data, at + 8))
		)
	end
	local start: number = 12 + pointCount * 12
	for i = 0, uvCount - 1 do
		local at: number = start + i * 4
		uvs[i] = mesh:AddUV(Vector2.new(buffer.readu16(data, at) / 65535, buffer.readu16(data, at + 2) / 65535))
	end
	start += uvCount * 4
	for i = 0, triangleCount - 1 do
		local function read(k: number): number
			return buffer.readu16(data, start + i * 12 + k * 2)
		end
		local face: number = mesh:AddTriangle(points[read(0)], points[read(2)], points[read(4)])
		mesh:SetFaceUVs(face, { uvs[read(1)], uvs[read(3)], uvs[read(5)] })
	end
	local result: Enum.CreateContentResult, content: Content =
		AssetService:CreateDataModelContentAsync(Content.fromObject(mesh))
	assert(result == Enum.CreateContentResult.Success, `the mesh could not be saved: {result.Name}`)
	mesh:Destroy()
	local part: MeshPart = AssetService:CreateMeshPartAsync(content)
	part.Name = name
	part.Anchored = true
	part.Material = Enum.Material.SmoothPlastic
	return part
end

local function block(parent: Instance, position: Vector3, size: Vector3, colour: Color3, material: Enum.Material): ()
	local part: Part = Instance.new("Part")
	part.Anchored = true
	part.Position = position
	part.Size = size
	part.Color = colour
	part.Material = material
	part.Parent = parent
end

local function build(): ()
	local scenery: Folder = Instance.new("Folder")
	scenery.Name = "Scenery"
	local plastic: Enum.Material, neon: Enum.Material = Enum.Material.SmoothPlastic, Enum.Material.Neon
	block(scenery, Vector3.new(0, -0.5, 0), Vector3.new(160, 1, 160), Color3.fromRGB(150, 150, 150), plastic)
	for i, colour: Color3 in { Color3.fromRGB(60, 220, 255), Color3.fromRGB(255, 70, 170), Color3.fromRGB(255, 170, 50) } do
		block(scenery, Vector3.new(i * 40 - 80, 5, 60), Vector3.new(24, 10, 1), Color3.fromRGB(90, 90, 90), plastic)
		block(scenery, Vector3.new(i * 40 - 80, 5, 59), Vector3.new(18, 6, 1), colour, neon)
		block(scenery, Vector3.new(i * 40 - 80, 5, -60), Vector3.new(24, 10, 1), Color3.fromRGB(90, 90, 90), plastic)
		block(scenery, Vector3.new(i * 40 - 80, 5, -59), Vector3.new(18, 6, 1), colour, neon)
	end
	scenery.Parent = Workspace

	local masks: Instance = ReplicatedStorage:WaitForChild("BounceLightMasks")
	local objects: Folder = Instance.new("Folder")
	objects.Name = "Objects"
	local originals: { MeshPart } = {}
	for i, kind: Kind in KINDS do
		local saved: Instance = masks:WaitForChild(kind.name)
		saved:SetAttribute("Size", 64)
		saved:SetAttribute("Directions", 32)
		saved:SetAttribute("Chunks", #saved:GetChildren())
		local part: MeshPart = makeMesh(kind.name)
		part.Color = kind.colour
		part:SetAttribute("TranslucencyMask", kind.name)
		CollectionService:AddTag(part, "Translucent")
		originals[i] = part
	end
	for i = 0, 99 do
		local original: MeshPart = originals[i % #KINDS + 1]
		local part: MeshPart = original:Clone()
		part.Name = "Object" .. (i + 1)
		local x: number, z: number = (i // 10) * 7 - 32, (i % 10) * 7 - 31.5
		part.CFrame = if original.Name == "Leaf"
			then CFrame.new(x, 3, z) * CFrame.Angles(0, math.rad(90), 0) * CFrame.Angles(math.rad(75), 0, 0)
			else CFrame.new(x, part.Size.Y / 2, z) * CFrame.Angles(0, math.rad(-90), 0)
		part.Parent = objects
	end
	objects.Parent = Workspace

	BounceLight.startTranslucency()
	local run = BounceLight.start({ Map = scenery :: Instance, Spacing = 20 })
	ReplicatedStorage:SetAttribute("BounceLights", run.Stats.Lights)

	-- A second set for comparing ranges. 144 studs is 6 x 24, so these lights are
	-- exactly 24 apart; at 20 apart, the longest range allowed changes nothing.
	local first: { [Instance]: boolean } = {}
	for _, holder: Instance in Workspace.Terrain:GetChildren() do
		first[holder] = true
	end
	local wide = BounceLight.start({
		Map = scenery :: Instance,
		Low = Vector3.new(-72, 0, -72),
		High = Vector3.new(72, 0, 72),
		Spacing = 24,
	})
	for _, holder: Instance in Workspace.Terrain:GetChildren() do
		if not first[holder] then
			holder:SetAttribute("Wide", true)
		end
	end
	ReplicatedStorage:SetAttribute("WideLights", wide.Stats.Lights)
end

local ok: boolean, problem: unknown = pcall(build)
if not ok then
	warn("[Phone test] " .. tostring(problem))
	ReplicatedStorage:SetAttribute("Problem", tostring(problem))
end
ReplicatedStorage:SetAttribute("Ready", true)
