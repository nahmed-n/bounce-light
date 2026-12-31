--!strict
-- The buttons and the measurements. Everything is switched on this device only.
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Stats = game:GetService("Stats")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

type Phase = { name: string, objects: number, glow: boolean, bounce: boolean, sunMoves: boolean }
type Result = { frames: { number }, gpu: { number }, draws: number, memory: number }

local PHASES: { Phase } = {
	{ name = "100, all off", objects = 100, glow = false, bounce = false, sunMoves = false },
	{ name = "100 glowing", objects = 100, glow = true, bounce = false, sunMoves = false },
	{ name = "100, sun moving", objects = 100, glow = true, bounce = false, sunMoves = true },
	{ name = "Bounced light", objects = 100, glow = false, bounce = true, sunMoves = false },
	{ name = "25, all off", objects = 25, glow = false, bounce = false, sunMoves = false },
	{ name = "25 glowing", objects = 25, glow = true, bounce = false, sunMoves = false },
}
local ROUNDS: number = 2
local SETTLE: number = 3.5 -- seconds before measuring, so new images can load
local MEASURE: number = 4
local CLOCK: number = 16.4
local VIEW: CFrame = CFrame.lookAt(Vector3.new(50, 12, 0), Vector3.new(0, 1, 0))

local player: Player = Players.LocalPlayer :: Player
local glowOn: boolean, bounceOn: boolean, testing: boolean = true, false, false
local objects: { Instance } = {}

-- ---------- switches ----------
local function setGlow(on: boolean): ()
	glowOn = on
	player:SetAttribute("TranslucencyOff", if on then nil else true)
end

local function setBounce(on: boolean): ()
	bounceOn = on
	for _, holder: Instance in Workspace.Terrain:GetChildren() do
		local light: PointLight? = holder:FindFirstChildOfClass("PointLight")
		if light then
			light.Enabled = on
		end
	end
end

local function showObjects(count: number): ()
	local folder: Instance = Workspace:WaitForChild("Objects")
	for i, object: Instance in objects do
		local wanted: Instance? = if i <= count then folder else nil
		if object.Parent ~= wanted then
			object.Parent = wanted
		end
	end
end

-- ---------- panel ----------
local gui: ScreenGui = Instance.new("ScreenGui")
gui.Name = "PhoneTest"
gui.ResetOnSpawn = false

local panel: Frame = Instance.new("Frame")
panel.AnchorPoint = Vector2.new(0.5, 0)
panel.Position = UDim2.new(0.5, 0, 0, 8)
panel.Size = UDim2.new(1, -24, 0, 0)
panel.AutomaticSize = Enum.AutomaticSize.Y
panel.BackgroundColor3 = Color3.fromRGB(20, 22, 28)
panel.BackgroundTransparency = 0.12
panel.BorderSizePixel = 0
panel.Parent = gui
local limit: UISizeConstraint = Instance.new("UISizeConstraint")
limit.MaxSize = Vector2.new(520, math.huge)
limit.Parent = panel
local corner: UICorner = Instance.new("UICorner")
corner.CornerRadius = UDim.new(0, 10)
corner.Parent = panel
local padding: UIPadding = Instance.new("UIPadding")
padding.PaddingTop, padding.PaddingBottom = UDim.new(0, 8), UDim.new(0, 8)
padding.PaddingLeft, padding.PaddingRight = UDim.new(0, 10), UDim.new(0, 10)
padding.Parent = panel
local stack: UIListLayout = Instance.new("UIListLayout")
stack.Padding = UDim.new(0, 6)
stack.SortOrder = Enum.SortOrder.LayoutOrder
stack.Parent = panel

local function makeLabel(order: number, font: Enum.Font, size: number): TextLabel
	local label: TextLabel = Instance.new("TextLabel")
	label.LayoutOrder = order
	label.Size = UDim2.fromScale(1, 0)
	label.AutomaticSize = Enum.AutomaticSize.Y
	label.BackgroundTransparency = 1
	label.Font = font
	label.TextSize = size
	label.TextColor3 = Color3.fromRGB(240, 242, 246)
	label.TextWrapped = true
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.Text = ""
	label.Parent = panel
	return label
end
local status: TextLabel = makeLabel(1, Enum.Font.GothamMedium, 15)
local report: TextLabel = makeLabel(2, Enum.Font.Code, 12)
report.Visible = false

local row: Frame = Instance.new("Frame")
row.LayoutOrder = 3
row.Size = UDim2.new(1, 0, 0, 44)
row.BackgroundTransparency = 1
row.Parent = panel
local rowLayout: UIListLayout = Instance.new("UIListLayout")
rowLayout.FillDirection = Enum.FillDirection.Horizontal
rowLayout.Padding = UDim.new(0, 8)
rowLayout.SortOrder = Enum.SortOrder.LayoutOrder
rowLayout.Parent = row

local function makeButton(order: number, colour: Color3): TextButton
	local button: TextButton = Instance.new("TextButton")
	button.LayoutOrder = order
	button.Size = UDim2.new(1 / 3, -6, 1, 0)
	button.BackgroundColor3 = colour
	button.BorderSizePixel = 0
	button.Font = Enum.Font.GothamMedium
	button.TextSize = 14
	button.TextWrapped = true
	button.TextColor3 = Color3.new(1, 1, 1)
	button.Parent = row
	local round: UICorner = Instance.new("UICorner")
	round.CornerRadius = UDim.new(0, 8)
	round.Parent = button
	return button
end
local startButton: TextButton = makeButton(1, Color3.fromRGB(30, 110, 200))
local glowButton: TextButton = makeButton(2, Color3.fromRGB(62, 66, 78))
local bounceButton: TextButton = makeButton(3, Color3.fromRGB(62, 66, 78))
startButton.Text = "Start test"

local function refresh(): ()
	glowButton.Text = "Glow: " .. (if glowOn then "on" else "off")
	bounceButton.Text = "Bounced light: " .. (if bounceOn then "on" else "off")
	row.Visible = not testing
end

-- ---------- measuring ----------
local function stat(name: string): number
	local ok: boolean, value: unknown = pcall(function(): unknown
		return (Stats :: any)[name]
	end)
	return if ok and type(value) == "number" then value else 0
end

local function middle(values: { number }, share: number): number
	table.sort(values)
	return values[math.clamp(math.ceil(#values * share), 1, #values)] or 0
end

local function measure(phase: Phase, result: Result): ()
	showObjects(phase.objects)
	setGlow(phase.glow)
	setBounce(phase.bounce)
	Lighting.ClockTime = CLOCK
	task.wait(SETTLE)
	local began: number = os.clock()
	local last: number = began
	while os.clock() - began < MEASURE do
		RunService.PreRender:Wait()
		local now: number = os.clock()
		table.insert(result.frames, (now - last) * 1000)
		last = now
		local gpu: number = stat("RenderGPUFrameTime") * 1000
		if gpu > 0 then
			table.insert(result.gpu, gpu)
		end
		if phase.sunMoves then
			Lighting.ClockTime = CLOCK + (now - began) * 24 / 540 -- a 9-minute day
		end
	end
	result.draws = stat("SceneDrawcallCount")
	result.memory = Stats:GetTotalMemoryUsageMb()
end

local function describeDevice(): string
	local screen: Vector2 = (Workspace.CurrentCamera :: Camera).ViewportSize
	local quality: string = "?"
	pcall(function(): ()
		quality = UserSettings():GetService("UserGameSettings").SavedQualityLevel.Name
	end)
	return string.format(
		"%s, %d x %d, graphics %s%s",
		if UserInputService.TouchEnabled then "Touch device" else "No touch screen",
		screen.X,
		screen.Y,
		quality,
		if RunService:IsStudio() then ", STUDIO" else ""
	)
end

local function runTest(): ()
	if testing then
		return
	end
	testing = true
	report.Visible = false
	refresh()
	local camera: Camera = Workspace.CurrentCamera :: Camera
	-- Every frame, because Roblox's own camera script takes over again on spawn
	RunService:BindToRenderStep("PhoneTestView", Enum.RenderPriority.Last.Value, function(): ()
		camera.CameraType = Enum.CameraType.Scriptable
		camera.CFrame = VIEW
	end)
	local results: { Result } = {}
	for i in PHASES do
		results[i] = { frames = {}, gpu = {}, draws = 0, memory = 0 }
	end
	local total: number = #PHASES * ROUNDS
	for round = 1, ROUNDS do
		for step = 1, #PHASES do
			-- The second round runs backwards, so a phone warming up is shared fairly
			local i: number = if round % 2 == 1 then step else #PHASES + 1 - step
			local done: number = (round - 1) * #PHASES + step
			status.Text = `Testing {done} of {total}: {PHASES[i].name}. Please don't touch the screen.`
			measure(PHASES[i], results[i])
		end
	end
	showObjects(100)
	Lighting.ClockTime = CLOCK
	setGlow(true)
	setBounce(false)
	RunService:UnbindFromRenderStep("PhoneTestView")
	camera.CameraType = Enum.CameraType.Custom

	local lines: { string } = { describeDevice(), "", "                  FPS  slow   GPU draws   MB" }
	for i, result: Result in results do
		local sum: number = 0
		for _, frame: number in result.frames do
			sum += frame
		end
		local fps: number = #result.frames / math.max(sum, 1) * 1000
		local gpu: string = if #result.gpu > 0 then string.format("%.1f", middle(result.gpu, 0.5)) else "-"
		table.insert(
			lines,
			string.format(
				"%-16s %4.0f %5.1f %5s %5d %4d",
				PHASES[i].name,
				fps,
				middle(result.frames, 0.99),
				gpu,
				result.draws,
				result.memory
			)
		)
	end
	table.insert(lines, "")
	table.insert(lines, "slow and GPU are milliseconds a frame")
	table.insert(lines, `Bounced lights: {ReplicatedStorage:GetAttribute("BounceLights") or "none"}`)
	report.Text = table.concat(lines, "\n")
	report.Visible = true
	status.Text = "Finished. Please send a screenshot of this."
	testing = false
	refresh()
	print("[Phone test]\n" .. report.Text)
end

-- ---------- start ----------
status.Text = "Building the scene..."
row.Visible = false
gui.Parent = player:WaitForChild("PlayerGui")
while not ReplicatedStorage:GetAttribute("Ready") do
	ReplicatedStorage:GetAttributeChangedSignal("Ready"):Wait()
end
local problem: unknown = ReplicatedStorage:GetAttribute("Problem")
if problem then
	status.Text = "The scene couldn't be built. In Studio, turn on Experience Settings > Security > "
		.. `Allow Mesh / Image APIs, then publish again.\n\n{problem}`
else
	local folder: Instance = Workspace:WaitForChild("Objects")
	for i = 1, 100 do
		objects[i] = folder:WaitForChild("Object" .. i)
	end
	Lighting.ClockTime = CLOCK
	setGlow(true)
	setBounce(false)
	-- Lights that arrive late start in whatever state the button shows
	Workspace.Terrain.DescendantAdded:Connect(function(item: Instance): ()
		if item:IsA("PointLight") then
			item.Enabled = bounceOn
		end
	end)
	startButton.Activated:Connect(runTest)
	glowButton.Activated:Connect(function(): ()
		setGlow(not glowOn)
		refresh()
	end)
	bounceButton.Activated:Connect(function(): ()
		setBounce(not bounceOn)
		refresh()
	end)
	status.Text = "Tap Start test, then leave the phone alone for about a minute and a half."
	refresh()
end
