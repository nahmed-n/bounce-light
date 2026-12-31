--!strict
-- Compares three light ranges on this device. Only Range changes between
-- settings, and Brightness in the "compensated" mode. The lights are never
-- restarted. Results are printed for bench/summarise.py.
--
-- Set these attributes on ReplicatedStorage, then change BenchGo to start a run:
--   BenchRanges: three ranges in studs, "60,57,54" if left out
--   BenchMode: "compensated" (default) or "unchanged"
--   BenchRounds: 6 if left out; use a multiple of 6
--   BenchFrames: frames measured per setting, 300 if left out
local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Stats = game:GetService("Stats")
local Workspace = game:GetService("Workspace")

type View = { name: string, frame: CFrame }
type Lamp = { light: PointLight, range: number, brightness: number }

local VIEWS: { View } = {
	{ name = "street", frame = CFrame.lookAt(Vector3.new(0, 6, -100), Vector3.new(0, 8, 0)) },
	{ name = "overhead", frame = CFrame.lookAt(Vector3.new(0, 190, 70), Vector3.new(0, 0, 0)) },
}
local LABELS: { string } = { "A", "B", "C" }
-- All six orders, one per round: each label is in each position exactly twice
local ORDERS: { { number } } = { { 1, 2, 3 }, { 3, 2, 1 }, { 2, 3, 1 }, { 1, 3, 2 }, { 3, 1, 2 }, { 2, 1, 3 } }
local SETTLE: number = 2 -- seconds thrown away after each change
local WARM_UP: number = 5 -- seconds in each view before the first round
local MAX_BRIGHTNESS: number = 0.8 -- as in BounceLight

local lamps: { Lamp } = {}
local running: boolean = false

local function option(name: string, default: any): any
	local value: unknown = ReplicatedStorage:GetAttribute(name)
	return if value == nil then default else value
end

local function stat(name: string): number
	local ok: boolean, value: unknown = pcall(function(): unknown
		return (Stats :: any)[name]
	end)
	return if ok and type(value) == "number" then value else 0
end

local function middle(values: { number }, share: number): number
	if #values == 0 then
		return 0
	end
	table.sort(values)
	return values[math.clamp(math.ceil(#values * share), 1, #values)]
end

-- How BounceLight dims lights that reach further; floorLight() in the package
local function scaleFor(range: number, pitch: number): number
	return 1 / ((0.864 * range) ^ 0.842 - math.min(pitch * 0.7, 16) ^ 0.842)
end

local function findLamps(): { PointLight }
	local found: { PointLight } = {}
	for _, holder: Instance in Workspace.Terrain:GetChildren() do
		local light: PointLight? = holder:FindFirstChildOfClass("PointLight")
		if holder.Name == "BounceLight" and light then
			table.insert(found, light)
		end
	end
	return found
end

-- The scene arrives from the server a little at a time
local function waitForScene(): ()
	local deadline: number = os.clock() + 60
	while true do
		local scene: Instance? = Workspace:FindFirstChild("BounceLightBench")
		local blocks: unknown, lights: unknown = option("BenchBlocks", nil), option("BenchLights", nil)
		if scene and lights and #scene:GetChildren() == blocks and #findLamps() == lights then
			return
		end
		assert(os.clock() < deadline, "the scene didn't arrive; run Scene.build() and Scene.light() on the server")
		task.wait(0.2)
	end
end

local function set(range: number, compensated: boolean): number
	local pitch: number = option("BenchPitch", 24)
	local clipped: number = 0
	for _, lamp: Lamp in lamps do
		local brightness: number = lamp.brightness
		if compensated then
			brightness = math.min(brightness * scaleFor(range, pitch) / scaleFor(lamp.range, pitch), MAX_BRIGHTNESS)
		end
		lamp.light.Range = range
		lamp.light.Brightness = brightness
		clipped += if brightness >= MAX_BRIGHTNESS - 0.0001 then 1 else 0
	end
	return clipped
end

-- Anything the runner didn't do itself, such as an update from the server
local function watchForChanges(): () -> number
	local expected: { { range: number, brightness: number } } = {}
	for i, lamp: Lamp in lamps do
		expected[i] = { range = lamp.light.Range, brightness = lamp.light.Brightness }
	end
	local clock: number = Lighting.ClockTime
	return function(): number
		local changed: number = math.abs(#findLamps() - #lamps)
		for i, lamp: Lamp in lamps do
			if lamp.light.Range ~= expected[i].range or lamp.light.Brightness ~= expected[i].brightness then
				changed += 1
			end
		end
		return changed + (if Lighting.ClockTime ~= clock then 1 else 0)
	end
end

local function readRanges(): { number }
	local ranges: { number } = {}
	for text: string in string.gmatch(option("BenchRanges", "60,57,54"), "[^,%s]+") do
		local range: number? = tonumber(text)
		assert(range and range > 0 and range <= 60, `"{text}" isn't a range from 1 to 60`)
		table.insert(ranges, range)
	end
	assert(#ranges == 3, "BenchRanges needs three numbers")
	return ranges
end

local function run(): ()
	waitForScene()
	local ranges: { number } = readRanges()
	local mode: string = option("BenchMode", "compensated")
	assert(mode == "compensated" or mode == "unchanged", `BenchMode can't be "{mode}"`)
	local rounds: number, frameCount: number = option("BenchRounds", 6), option("BenchFrames", 300)
	assert(frameCount >= 200, "BenchFrames must be at least 200")
	if rounds % 6 ~= 0 then
		warn("[Bench] BenchRounds isn't a multiple of 6, so the order isn't balanced")
	end

	local dark: number = 0
	table.clear(lamps)
	for i, light: PointLight in findLamps() do
		lamps[i] = { light = light, range = light.Range, brightness = light.Brightness }
		dark += if light.Brightness <= 0 then 1 else 0
	end

	local camera: Camera = Workspace.CurrentCamera :: Camera
	local view: View = VIEWS[1]
	-- Every frame, because Roblox's own camera script would take over again
	RunService:BindToRenderStep("BenchView", Enum.RenderPriority.Last.Value, function(): ()
		camera.CameraType = Enum.CameraType.Scriptable
		camera.FieldOfView = 70
		camera.CFrame = view.frame
	end)

	local ok: boolean, problem: unknown = pcall(function(): ()
		local quality: string = "?"
		pcall(function(): ()
			quality = UserSettings():GetService("UserGameSettings").SavedQualityLevel.Name
		end)
		print(
			string.format(
				"BLB run mode=%s ranges=%s rounds=%d frames=%d settle=%g base=%g lights=%d dark=%d blocks=%d view=%dx%d quality=%s studio=%s",
				mode,
				table.concat(ranges, "/"),
				rounds,
				frameCount,
				SETTLE,
				lamps[1].range,
				#lamps,
				dark,
				option("BenchBlocks", 0),
				camera.ViewportSize.X,
				camera.ViewportSize.Y,
				quality,
				tostring(RunService:IsStudio())
			)
		)
		for _, one: View in VIEWS do
			view = one
			set(ranges[1], mode == "compensated")
			task.wait(WARM_UP)
		end
		for round = 1, rounds do
			for turn = 1, #VIEWS do
				-- Even rounds start with the other view
				view = VIEWS[if round % 2 == 1 then turn else #VIEWS + 1 - turn]
				for position, choice: number in ORDERS[(round - 1) % #ORDERS + 1] do
					local clipped: number = set(ranges[choice], mode == "compensated")
					local changes: () -> number = watchForChanges()
					task.wait(SETTLE)
					local frames: { number }, gpu: { number } = {}, {}
					RunService.PreRender:Wait()
					local last: number = os.clock()
					while #frames < frameCount do
						RunService.PreRender:Wait()
						local now: number = os.clock()
						table.insert(frames, (now - last) * 1000)
						last = now
						local time: number = stat("RenderGPUFrameTime") * 1000
						if time > 0 then
							table.insert(gpu, time)
						end
					end
					-- round, view, position, label, range, GPU p50, GPU p95, frame p99,
					-- draw calls, MB, GPU readings, lights at full brightness, unexpected changes
					print(
						string.format(
							"BLB row %d %s %d %s %g %.4f %.4f %.3f %d %.1f %d %d %d",
							round,
							view.name,
							position,
							LABELS[choice],
							ranges[choice],
							middle(gpu, 0.5),
							middle(gpu, 0.95),
							middle(frames, 0.99),
							stat("SceneDrawcallCount"),
							Stats:GetTotalMemoryUsageMb(),
							#gpu,
							clipped,
							changes()
						)
					)
				end
			end
		end
		print("BLB end")
	end)

	RunService:UnbindFromRenderStep("BenchView")
	camera.CameraType = Enum.CameraType.Custom
	for _, lamp: Lamp in lamps do
		lamp.light.Range = lamp.range
		lamp.light.Brightness = lamp.brightness
	end
	if not ok then
		error(problem, 0)
	end
end

local function go(): ()
	if running or option("BenchGo", nil) == nil then
		return
	end
	running = true
	local ok: boolean, problem: unknown = pcall(run)
	running = false
	if not ok then
		warn("[Bench] " .. tostring(problem))
	end
end

ReplicatedStorage:GetAttributeChangedSignal("BenchGo"):Connect(go)
go()
