--!strict
-- Times BounceLight on the server for three sizes of map, with and without
-- FullBounces, then lights the smallest one both ways for PerfClient to compare.
-- bench/README.md says where to put the files.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")
local ServerStorage = game:GetService("ServerStorage")
local Workspace = game:GetService("Workspace")

local BounceLight = require(ServerScriptService.BounceLight)
local Scene = require(ServerStorage.Scene)

local UPDATES: number = 10 -- timed for each setting
local SIDES: { number } = { 1, 2, 3 } -- streets along each side of the map

local function middle(values: { number }): number
	table.sort(values)
	return values[math.ceil(#values / 2)] or 0
end

-- Copies of the benchmark street, side by side
local function makeMap(street: Model, side: number): Folder
	local map: Folder = Instance.new("Folder")
	for i = 0, side - 1 do
		for k = 0, side - 1 do
			local copy: Model = street:Clone()
			copy:PivotTo(street:GetPivot() + Vector3.new(i * 240, 0, k * 216))
			copy.Parent = map
			RunService.Heartbeat:Wait()
		end
	end
	return map
end

local function time(map: Folder, fullBounces: boolean): ()
	local angle: number = 0.6
	local worst: number = 0
	local last: number = os.clock()
	local watch: RBXScriptConnection = RunService.Heartbeat:Connect(function(): ()
		local now: number = os.clock()
		worst = math.max(worst, now - last)
		last = now
	end)
	local run = BounceLight.start({
		Map = map :: Instance,
		FullBounces = fullBounces,
		Interval = 0.1,
		Sky = function(): BounceLight.Sky
			angle += 0.02 -- a sun that never rests, so every check makes an update
			return {
				toLight = Vector3.new(math.cos(angle), math.abs(math.sin(angle)), 0.2).Unit,
				light = Color3.new(1, 0.94, 0.84),
				strength = 0.45,
				fill = Color3.new(0.27, 0.27, 0.27),
				fillStrength = 0.15,
				glow = 0.3,
			}
		end,
	})
	local setupWorst: number = worst
	worst = 0
	local updates: { number }, tracing: { number } = {}, {}
	local seen: number = run.Stats.Updates
	while #updates < UPDATES do
		RunService.Heartbeat:Wait()
		if run.Stats.Updates > seen then
			seen = run.Stats.Updates
			table.insert(updates, run.Stats.UpdateSeconds)
			table.insert(tracing, run.Stats.TracingSeconds)
		end
	end
	watch:Disconnect()
	print(
		string.format(
			"BLP server %s triangles=%d lights=%d setup=%.2fs setupFrame=%.0fms update=%.0fms tracing=%.0fms updateFrame=%.0fms",
			if fullBounces then "FullBounces" else "BounceLight",
			run.Stats.Triangles,
			run.Stats.Lights,
			run.Stats.SetupSeconds,
			setupWorst * 1000,
			middle(updates) * 1000,
			middle(tracing) * 1000,
			worst * 1000
		)
	)
	run:Stop()
	task.wait(0.5)
end

task.wait(5) -- let the game finish starting
local street: Model = Scene.build()
street.Parent = nil
for _, side: number in SIDES do
	local map: Folder = makeMap(street, side)
	map.Parent = Workspace
	task.wait(1)
	for _, fullBounces: boolean in { false, true, true, false } do -- mirrored, so neither gains from going first
		time(map, fullBounces)
	end
	map:Destroy()
end

-- Two sets of lights in the same places. The client shows one at a time.
street.Parent = Workspace
for i, fullBounces: boolean in { false, true } do
	BounceLight.start({
		Map = street :: Instance,
		Low = Vector3.new(-120, 0, -108),
		High = Vector3.new(120, 0, 108),
		FullBounces = fullBounces,
	})
	local count: number = 0
	for _, holder: Instance in Workspace.Terrain:GetChildren() do
		if holder.Name == "BounceLight" then
			holder.Name = "PerfSet" .. i
			count += 1
		end
	end
	ReplicatedStorage:SetAttribute("PerfLights" .. i, count)
end
ReplicatedStorage:SetAttribute("PerfReady", true)
