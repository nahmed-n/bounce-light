--!strict
-- Builds the benchmark street: 901 plain blocks at night, the same every time.
-- For a running server; bench/README.md has the script that calls it.
--
--   Scene.build()             makes the blocks and sets up the night
--   Scene.light(BounceLight)  starts BounceLight over exactly 10 x 9 lights
--   Scene.cleanup()           removes everything and puts Lighting back
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local NAME: string = "BounceLightBench"
local SEED: number = 901
local BLOCKS: number = 901
local PITCH: number = 24 -- studs between lights
-- Whole multiples of the pitch, so the real distance between lights is exactly 24
local WIDTH: number, DEPTH: number = 10 * PITCH, 9 * PITCH
local STREET: number = 5 -- the column of lots left empty, for the street
local BLOCKS_PER_LOT: number = 14

local NIGHT: { [string]: any } = {
	ClockTime = 0,
	GeographicLatitude = 0,
	Brightness = 3,
	GlobalShadows = true,
	Ambient = Color3.fromRGB(40, 40, 50),
	OutdoorAmbient = Color3.fromRGB(70, 70, 85),
	EnvironmentDiffuseScale = 1,
	EnvironmentSpecularScale = 1,
	FogEnd = 100000,
}
local WALLS: { Color3 } = {
	Color3.fromRGB(150, 150, 150),
	Color3.fromRGB(170, 140, 120),
	Color3.fromRGB(110, 120, 135),
	Color3.fromRGB(190, 185, 170),
}
local SIGNS: { Color3 } = {
	Color3.fromRGB(60, 220, 255),
	Color3.fromRGB(255, 70, 170),
	Color3.fromRGB(255, 170, 50),
}

type Run = { Stats: any, Stop: (self: Run) -> () }

local run: Run? = nil
local before: { [string]: any }? = nil -- Lighting as it was
local autoLoads: boolean = true
local connections: { RBXScriptConnection } = {}

local function block(parent: Instance, position: Vector3, size: Vector3, colour: Color3, material: Enum.Material): ()
	local part: Part = Instance.new("Part")
	part.Anchored = true
	part.CanCollide = false
	part.TopSurface, part.BottomSurface = Enum.SurfaceType.Smooth, Enum.SurfaceType.Smooth
	part.Size = size
	part.Position = position
	part.Color = colour
	part.Material = material
	part.Parent = parent
end

-- One building, two neon signs and some crates. Lots sit between the lights, and
-- buildings are at most 16 wide, so no light is ever inside one.
local function fillLot(parent: Instance, random: Random, x: number, z: number): ()
	local plastic: Enum.Material, neon: Enum.Material = Enum.Material.SmoothPlastic, Enum.Material.Neon
	local storeys: number = random:NextInteger(4, 8)
	local colour: Color3 = WALLS[random:NextInteger(1, #WALLS)]
	for storey = 0, storeys - 1 do
		local size: Vector3 = Vector3.new(random:NextInteger(12, 16), 5, random:NextInteger(12, 16))
		block(parent, Vector3.new(x, storey * 5 + 2.5, z), size, colour, plastic)
	end
	for side = -1, 1, 2 do
		local sign: Color3 = SIGNS[random:NextInteger(1, #SIGNS)]
		local height: number = random:NextInteger(5, 14)
		block(parent, Vector3.new(x + side * 8.5, height, z), Vector3.new(1, 3, random:NextInteger(5, 9)), sign, neon)
	end
	for _ = 1, BLOCKS_PER_LOT - storeys - 2 do
		local size: number = random:NextNumber(1, 2.5)
		local along: number = random:NextNumber(-10, 10)
		local out: number = if random:NextInteger(0, 1) == 0 then -10.5 else 10.5
		local sideways: boolean = random:NextInteger(0, 1) == 0
		local place: Vector3 = if sideways then Vector3.new(x + out, size / 2, z + along) else Vector3.new(x + along, size / 2, z + out)
		block(parent, place, Vector3.one * size, WALLS[random:NextInteger(1, #WALLS)], plastic)
	end
end

local Scene = {}

function Scene.cleanup(): ()
	if run then
		run:Stop()
		run = nil
	end
	for _, connection: RBXScriptConnection in connections do
		connection:Disconnect()
	end
	table.clear(connections)
	local old: Instance? = Workspace:FindFirstChild(NAME)
	if old then
		old:Destroy()
	end
	if before then
		for name: string, value: any in before do
			(Lighting :: any)[name] = value
		end
		before = nil
		Players.CharacterAutoLoads = autoLoads
	end
	for _, name: string in { "BenchBlocks", "BenchLights", "BenchPitch", "BenchGo" } do
		ReplicatedStorage:SetAttribute(name, nil)
	end
end

function Scene.build(): Model
	Scene.cleanup()
	for _, item: Instance in Workspace:GetDescendants() do
		if item:IsA("BasePart") and not item:IsA("Terrain") and not item:FindFirstAncestorOfClass("Model") then
			warn(`[Bench] {item:GetFullName()} is not part of the benchmark. Use an empty place, or delete it.`)
		end
	end

	-- A walking, breathing character would change the picture
	autoLoads = Players.CharacterAutoLoads
	Players.CharacterAutoLoads = false
	local function watch(player: Player): ()
		if player.Character then
			player.Character:Destroy()
		end
		table.insert(connections, player.CharacterAdded:Connect(function(character: Model): ()
			task.defer(character.Destroy, character)
		end))
	end
	table.insert(connections, Players.PlayerAdded:Connect(watch))
	for _, player: Player in Players:GetPlayers() do
		watch(player)
	end

	local old: { [string]: any } = {}
	for name: string, value: any in NIGHT do
		old[name] = (Lighting :: any)[name];
		(Lighting :: any)[name] = value
	end
	before = old

	local model: Model = Instance.new("Model")
	model.Name = NAME
	model.ModelStreamingMode = Enum.ModelStreamingMode.Persistent -- there is no character to stream around
	local plastic: Enum.Material = Enum.Material.SmoothPlastic
	local random: Random = Random.new(SEED)
	block(model, Vector3.new(0, -0.5, 0), Vector3.new(WIDTH, 1, DEPTH), Color3.fromRGB(120, 120, 120), plastic)
	for i = 1, 9 do
		for k = 1, 8 do
			if i ~= STREET then
				fillLot(model, random, (i - 5) * PITCH, (k - 4.5) * PITCH)
			end
		end
	end
	for i = 0, 3 do -- benches along the street
		block(model, Vector3.new(6, 1, i * 48 - 72), Vector3.new(2, 2, 8), WALLS[1], plastic)
	end
	local count: number = #model:GetChildren()
	assert(count == BLOCKS, `the scene has {count} blocks, not {BLOCKS}`)
	model.Parent = Workspace
	ReplicatedStorage:SetAttribute("BenchBlocks", count)
	return model
end

-- Yields until the lights are ready. Pass the BounceLight module itself.
function Scene.light(BounceLight: any): Run
	assert(not run, "the lights are already on; call cleanup() first")
	local model: Instance? = Workspace:FindFirstChild(NAME)
	assert(model, "call build() first")
	local started: Run = BounceLight.start({
		Map = model,
		Low = Vector3.new(-WIDTH / 2, 0, -DEPTH / 2),
		High = Vector3.new(WIDTH / 2, 0, DEPTH / 2),
		Spacing = PITCH,
	})
	run = started
	ReplicatedStorage:SetAttribute("BenchPitch", PITCH)
	ReplicatedStorage:SetAttribute("BenchLights", started.Stats.Lights) -- last: the client waits for it
	print(`[Bench] {started.Stats.Lights} lights, {started.Stats.Triangles} triangles`)
	return started
end

return Scene
