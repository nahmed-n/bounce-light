--!strict
-- Compares three things on this device: Roblox's lighting alone, BounceLight, and
-- BounceLight with FullBounces. It switches about once a second and compares each
-- with Roblox alone in the same round. PerfServer sets up the scene.
--
-- This scene is so light that a graphics chip may slow down to save power, and then
-- everything takes longer. So it measures twice: "idle", as it is, and "busy", with
-- the same extra lights always on to keep the chip at full speed. Those are too dim
-- to see and are in every setting, so they cancel out of the difference.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Stats = game:GetService("Stats")
local Workspace = game:GetService("Workspace")

local NAMES: { string } = { "Roblox alone", "BounceLight", "FullBounces" }
local ORDERS: { { number } } = { { 1, 2, 3 }, { 3, 2, 1 }, { 2, 3, 1 }, { 1, 3, 2 }, { 3, 1, 2 }, { 2, 1, 3 } }
local STREET: CFrame = CFrame.lookAt(Vector3.new(0, 6, -100), Vector3.new(0, 8, 0))
local ABOVE: CFrame = CFrame.lookAt(Vector3.new(0, 190, 70), Vector3.new(0, 0, 0))
local VIEWS: { { name: string, frame: CFrame, busy: boolean } } = {
	{ name = "street idle", frame = STREET, busy = false },
	{ name = "street busy", frame = STREET, busy = true },
	{ name = "overhead idle", frame = ABOVE, busy = false },
	{ name = "overhead busy", frame = ABOVE, busy = true },
}
local LOAD: number = 8 -- copies of the lights that make the chip busy
local ROUNDS: number = 18 -- a multiple of 6 keeps the order balanced
local SETTLE: number = 0.4
local MEASURE: number = 0.6

local function stat(name: string): number
	local ok: boolean, value: unknown = pcall(function(): unknown
		return (Stats :: any)[name]
	end)
	return if ok and type(value) == "number" then value * 1000 else 0
end

local function middle(values: { number }, share: number): number
	table.sort(values)
	return values[math.clamp(math.ceil(#values * share), 1, math.max(#values, 1))] or 0
end

-- The average, and how far off it is likely to be
local function average(values: { number }): (number, number)
	local sum: number, spread: number = 0, 0
	for _, value: number in values do
		sum += value
	end
	local mean: number = sum / #values
	for _, value: number in values do
		spread += (value - mean) ^ 2
	end
	return mean, math.sqrt(spread / (#values - 1) / #values)
end

while not ReplicatedStorage:GetAttribute("PerfReady") do
	task.wait(0.5)
end
local sets: { { PointLight } } = { {}, {} }
for i, set: { PointLight } in sets do
	while #set < ReplicatedStorage:GetAttribute("PerfLights" .. i) :: number do
		table.clear(set)
		for _, holder: Instance in Workspace.Terrain:GetChildren() do
			local light: PointLight? = holder:FindFirstChildOfClass("PointLight")
			if holder.Name == "PerfSet" .. i and light then
				table.insert(set, light)
			end
		end
		task.wait(0.2)
	end
end

local load: { PointLight } = {}
for _, light: PointLight in sets[1] do
	for _ = 1, LOAD do
		local holder: Attachment = (light.Parent :: Attachment):Clone()
		holder.Name = "PerfLoad"
		local copy: PointLight = holder:FindFirstChildOfClass("PointLight") :: PointLight
		copy.Enabled = false
		copy.Brightness = 0.0002
		holder.Parent = Workspace.Terrain
		table.insert(load, copy)
	end
end

local camera: Camera = Workspace.CurrentCamera :: Camera
local view: CFrame = VIEWS[1].frame
RunService:BindToRenderStep("PerfView", Enum.RenderPriority.Last.Value, function(): ()
	camera.CameraType = Enum.CameraType.Scriptable
	camera.FieldOfView = 70
	camera.CFrame = view
end)

local function show(choice: number): ()
	for i, set: { PointLight } in sets do
		for _, light: PointLight in set do
			light.Enabled = i == choice - 1
		end
	end
end

print(string.format("BLP client view=%dx%d lights=%d", camera.ViewportSize.X, camera.ViewportSize.Y, #sets[1]))
for _, one in VIEWS do
	view = one.frame
	for _, light: PointLight in load do
		light.Enabled = one.busy
	end
	show(2)
	task.wait(3)
	local gpu: { { number } }, cpu: { { number } }, frames: { { number } } = { {}, {}, {} }, { {}, {}, {} }, { {}, {}, {} }
	for round = 1, ROUNDS do
		for _, choice: number in ORDERS[(round - 1) % #ORDERS + 1] do
			show(choice)
			task.wait(SETTLE)
			local gpuNow: { number }, cpuNow: { number } = {}, {}
			local started: number = os.clock()
			local last: number = started
			while os.clock() - started < MEASURE do
				RunService.PreRender:Wait()
				local now: number = os.clock()
				table.insert(frames[choice], (now - last) * 1000)
				last = now
				table.insert(gpuNow, stat("RenderGPUFrameTime"))
				table.insert(cpuNow, stat("RenderCPUFrameTime"))
			end
			table.insert(gpu[choice], middle(gpuNow, 0.5))
			table.insert(cpu[choice], middle(cpuNow, 0.5))
		end
	end
	for choice, name: string in NAMES do
		local extra: { number }, extraCpu: { number } = {}, {}
		for round = 1, ROUNDS do
			extra[round] = gpu[choice][round] - gpu[1][round]
			extraCpu[round] = cpu[choice][round] - cpu[1][round]
		end
		local time: number = average(gpu[choice])
		local more: number, doubt: number = average(extra)
		local moreCpu: number, doubtCpu: number = average(extraCpu)
		print(
			string.format(
				"BLP %s %-12s gpu=%.3f extra=%.3f+-%.3f cpu=%.3f extraCpu=%.3f+-%.3f frame50=%.2f frame99=%.2f",
				one.name,
				name,
				time,
				more,
				doubt,
				average(cpu[choice]),
				moreCpu,
				doubtCpu,
				middle(frames[choice], 0.5),
				middle(frames[choice], 0.99)
			)
		)
	end
end
RunService:UnbindFromRenderStep("PerfView")
camera.CameraType = Enum.CameraType.Custom
for _, light: PointLight in load do
	(light.Parent :: Instance):Destroy()
end
show(2)
print("BLP end")
