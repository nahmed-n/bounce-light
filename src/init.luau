--!strict
-- BounceLight: soft coloured light bouncing off your map, worked out by ray
-- tracing on the server and shown with ordinary PointLights.
--
--   local BounceLight = require(game.ServerScriptService.BounceLight)
--   BounceLight.start({ Map = workspace.Map })
--
-- The map is read once, when it starts. Terrain and moving parts aren't traced.
local CollectionService = game:GetService("CollectionService")
local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local BounceTracing = require(script.BounceTracing)
local RayTracer = require(script.RayTracer)
local SceneGeometry = require(script.SceneGeometry)

export type Sky = BounceTracing.Sky

export type Options = {
	Map: Instance?, -- what to trace; workspace if left out
	Low: Vector3?, -- corners of the area to light; the whole map if left out
	High: Vector3?,
	Spacing: number?, -- studs between lights
	Height: number?, -- studs above the ground
	MaxLights: number?, -- spacing grows to stay under this
	Strength: number?, -- 1 is normal; 0.5 is half as bright
	Threads: number?, -- each one keeps its own copy of the map
	MinPartSize: number?, -- parts smaller than this are ignored
	Interval: number?, -- seconds between checks for a changed sky
	FullBounces: boolean?, -- false stops at the first bounce: less true, and brighter indoors
	Sky: (() -> Sky)?, -- your own sun and sky; read from Lighting if left out
}

export type Stats = {
	Triangles: number,
	Lights: number,
	Threads: number,
	SetupSeconds: number,
	UpdateSeconds: number, -- the last update, from start to finish
	TracingSeconds: number, -- the last update, added up over the threads
	Updates: number,
	MoveSeconds: number, -- the last time a moving part changed the light, from start to finish
	Moves: number,
}

export type Run = {
	Stats: Stats,
	Stop: (self: Run) -> (),
}

type Place = {
	at: Vector3,
	range: number,
	gain: number, -- brightness for the light arriving there
}

type Answer = { seconds: number, values: any }

-- A moving part as the lights last saw it
type Pose = { frame: CFrame, size: Vector3, colour: Color3, material: Enum.Material }

type Team = {
	folder: Folder,
	actors: { Actor },
	answers: { [number]: Answer },
	turn: number,
	running: boolean,
}

local PATIENCE: number = 30 -- seconds to wait for a thread before giving up on it
local LIGHT_SCALE: number = 1.8
local MAX_BRIGHTNESS: number = 0.8
local MAX_RANGE: number = 60 -- the most a PointLight allows; lights further apart than this can't blend
local RANGE_CAP: number = 60 -- the most we use; lower is cheaper but overlaps less
local REACH: number = 1.5 -- light range as a multiple of spacing; less leaves visible circles
local TUNED_REACH: number = 2.6 -- the reach the brightness was tuned at
local ROOM_REACH: number = 2 -- range under a ceiling, as a multiple of the room's height, to spare the floors around it
local LEAST_REACH: number = 1.25 -- but never less than this multiple of spacing
local MIN_ROOM: number = 7 -- studs of space above a floor worth lighting
local FADE_START: number = 0.864 -- share of its range a PointLight lights fully, measured in Studio
local FADE_POWER: number = 0.842 -- how the light it adds to the floor grows with that
local SMALL_MAP: number = 5000 -- triangles; one thread is plenty below this
local BOUNCES: number = 4 -- extra bounces with FullBounces; more add almost nothing
local TRACING_SLICE: number = 0.008 -- seconds of tracing a frame, shared by the threads
local LEAST_SLICE: number = 0.002 -- but at least this much for each
local MOVE_CHECK: number = 0.1 -- seconds between checks for moving parts
local SETUP_SLICE: number = 0.008 -- seconds of setup work before letting a frame through

local SUNLIGHT: Color3 = Color3.fromRGB(255, 240, 214)
local SUNSET: Color3 = Color3.fromRGB(255, 140, 84)
local MOONLIGHT: Color3 = Color3.fromRGB(110, 140, 230)

-- The sun, moon and sky as Lighting has them now
local function skyFromLighting(): Sky
	local toSun: Vector3 = Lighting:GetSunDirection()
	local toMoon: Vector3 = Lighting:GetMoonDirection()
	local sunUp: number = math.clamp(toSun.Y / 0.2, 0, 1) -- fades out as it reaches the horizon
	local moonUp: number = math.clamp(toMoon.Y / 0.2, 0, 1)
	local isDay: boolean = sunUp > 0
	local power: number = math.clamp(Lighting.Brightness / 2.8, 0, 2)
	return {
		toLight = if isDay then toSun else toMoon,
		light = if isDay then SUNSET:Lerp(SUNLIGHT, sunUp) else MOONLIGHT,
		strength = power * (if isDay then sunUp * 0.45 else moonUp * 0.1),
		fill = Lighting.OutdoorAmbient,
		fillStrength = math.lerp(0.4, 0.15, sunUp), -- daylight already fills in plenty
		glow = math.lerp(2.5, 0.3, sunUp),
	}
end

local function isSameSky(a: Sky, b: Sky): boolean
	local function near(x: Color3, y: Color3): boolean
		return math.abs(x.R - y.R) + math.abs(x.G - y.G) + math.abs(x.B - y.B) < 0.01
	end
	return a.toLight:Dot(b.toLight) > 0.99999 -- about a quarter of a degree
		and near(a.light, b.light)
		and near(a.fill, b.fill)
		and math.abs(a.strength - b.strength) < 0.005
		and math.abs(a.fillStrength - b.fillStrength) < 0.005
		and math.abs(a.glow - b.glow) < 0.01
end

-- Waits until every thread has answered this turn. False if stopped or stuck.
local function collect(team: Team): boolean
	local deadline: number = os.clock() + PATIENCE
	while team.running do
		local waiting: boolean = false
		for i = 1, #team.actors do
			waiting = waiting or team.answers[i] == nil
		end
		if not waiting then
			return true
		end
		if os.clock() > deadline then
			warn("[BounceLight] A tracing thread stopped answering, so the lights are frozen")
			return false
		end
		RunService.Heartbeat:Wait()
	end
	return false
end

local function nextTurn(team: Team): number
	team.turn += 1
	table.clear(team.answers)
	return team.turn
end

local function startTeam(threads: number): Team
	local folder: Folder = Instance.new("Folder")
	folder.Name = "Threads"
	local team: Team = { folder = folder, actors = {}, answers = {}, turn = 0, running = true }

	local results: BindableEvent = Instance.new("BindableEvent")
	results.Name = "Results"
	results.Event:Connect(function(worker: number, turn: number, seconds: number, values: any): ()
		if turn == team.turn then -- anything else is a late answer to an old question
			team.answers[worker] = { seconds = seconds, values = values }
		end
	end)
	results.Parent = folder

	for i = 1, threads do
		local actor: Actor = Instance.new("Actor")
		actor.Name = "Thread" .. i
		actor:SetAttribute("Worker", i)
		actor:SetAttribute("Budget", math.max(TRACING_SLICE / threads, LEAST_SLICE))
		local code: Script = script.LightWorker:Clone()
		code.Enabled = true
		code.Parent = actor
		actor.Parent = folder
		team.actors[i] = actor
	end
	folder.Parent = script
	return team
end

-- Adds the light that reached each probe by way of others. first holds red, green
-- and blue for each probe; links says how much of it comes back.
local function bounceOn(first: { number }, links: { { number } }): { number }
	local light: { number } = first
	for _ = 1, BOUNCES do
		local after: { number } = table.clone(first)
		for i, link: { number } in links do
			local red: number, green: number, blue: number = 0, 0, 0
			for at = 1, #link, 4 do
				local from: number = link[at] * 3
				red += light[from - 2] * link[at + 1]
				green += light[from - 1] * link[at + 2]
				blue += light[from] * link[at + 3]
			end
			after[i * 3 - 2] += red
			after[i * 3 - 1] += green
			after[i * 3] += blue
		end
		light = after
	end
	return light
end

-- How much light a PointLight adds to a wide floor below it. Roblox doesn't publish
-- its falloff; this fits screenshots of single lights to about 2%.
local function floorLight(range: number, height: number): number
	return height * math.max((FADE_START * range) ^ FADE_POWER - height ^ FADE_POWER, 0.1)
end

-- The floors below a point that are worth lighting, lowest first: the height of
-- each and the space above it. A roof is left out, unless it is all there is.
local function floorsBelow(scene: RayTracer.Scene, x: number, top: number, z: number, depth: number): { Vector2 }
	local found: { Vector2 } = {}
	local y: number = top
	local above: number = math.huge -- the last surface passed
	local inside: number = 0 -- how many solids the ray is in
	for _ = 1, 64 do
		local distance: number, triangle: number = RayTracer.trace(scene, x, y, z, 0, -1, 0, depth, false)
		if triangle < 0 then
			break
		end
		y -= distance
		local _, up: number = RayTracer.normal(scene, triangle)
		if up > 0 then
			if up > 0.3 then
				table.insert(found, 1, Vector2.new(y, if inside > 0 then 0 else above - y))
			end
			inside += 1
		else
			inside = math.max(inside - 1, 0)
		end
		above = y
		y -= 0.01
	end
	local floors: { Vector2 } = {}
	for _, floor: Vector2 in found do
		local isOpen: boolean = floor.Y == math.huge
		local isRoof: boolean = isOpen and (#floors > 0 or floor.X - found[1].X > MIN_ROOM)
		if floor.Y >= MIN_ROOM and not isRoof then
			table.insert(floors, floor)
		end
	end
	if #floors == 0 and #found > 0 then
		table.insert(floors, Vector2.new(found[1].X, math.huge))
	end
	return floors
end

local function findPlaces(
	scene: RayTracer.Scene,
	geometry: SceneGeometry.Geometry,
	low: Vector3,
	high: Vector3,
	spacing: number,
	height: number,
	rest: () -> ()
): { Place }
	local places: { Place } = {}
	local countX: number = math.max(math.floor((high.X - low.X) / spacing), 1)
	local countZ: number = math.max(math.floor((high.Z - low.Z) / spacing), 1)
	local depth: number = geometry.high.Y - geometry.low.Y + 2
	local tuned: number = math.min(spacing * TUNED_REACH, MAX_RANGE)
	-- The more lights overlap, the dimmer each one has to be
	local scale: number = LIGHT_SCALE / (1 + 0.79 * math.max(tuned / spacing - 1.05, 0))
	for i = 0, countX - 1 do
		for k = 0, countZ - 1 do
			local x: number = low.X + (high.X - low.X) * (i + 0.5) / countX
			local z: number = low.Z + (high.Z - low.Z) * (k + 0.5) / countZ
			for _, floor: Vector2 in floorsBelow(scene, x, geometry.high.Y + 1, z, depth) do
				local rise: number = math.min(height, floor.Y * 0.7)
				local range: number = math.min(
					math.max(spacing * REACH, rise * REACH),
					math.max(floor.Y * ROOM_REACH, spacing * LEAST_REACH),
					RANGE_CAP
				)
				table.insert(places, {
					at = Vector3.new(x, floor.X + rise, z),
					range = range,
					gain = scale * floorLight(tuned, height) / floorLight(range, rise),
				})
			end
			rest()
		end
	end
	return places
end

local function makeLight(position: Vector3, range: number): PointLight
	local holder: Attachment = Instance.new("Attachment")
	holder.Name = "BounceLight"
	local light: PointLight = Instance.new("PointLight")
	light.Range = range
	light.Shadows = false
	light.Brightness = 0
	light.Parent = holder
	holder.Parent = workspace.Terrain -- always loaded, unlike parts that can stream out
	holder.WorldPosition = position
	return light
end

local function isSamePose(a: Pose, b: Pose): boolean
	return (a.frame.Position - b.frame.Position).Magnitude < 0.05
		and a.frame.LookVector:Dot(b.frame.LookVector) > 0.99999
		and a.frame.UpVector:Dot(b.frame.UpVector) > 0.99999
		and (a.size - b.size).Magnitude < 0.05
		and a.colour == b.colour
		and a.material == b.material
end

-- Adds the corners of an upright box around a part
local function addBox(boxes: { Vector3 }, pose: Pose): ()
	local right: Vector3, up: Vector3, look: Vector3 = pose.frame.RightVector, pose.frame.UpVector, pose.frame.LookVector
	local half: Vector3 = (right:Abs() * pose.size.X + up:Abs() * pose.size.Y + look:Abs() * pose.size.Z) / 2
		+ Vector3.one * 0.1
	table.insert(boxes, pose.frame.Position - half)
	table.insert(boxes, pose.frame.Position + half)
end

local BounceLight = {}

-- Reads the map, places the lights and keeps them in step with the sky.
-- Yields while it sets up; use task.spawn if you don't want to wait.
function BounceLight.start(options: Options?): Run
	assert(RunService:IsServer(), "BounceLight runs on the server")
	local chosen: Options = options or {}
	local started: number = os.clock()
	local readSky: () -> Sky = chosen.Sky or skyFromLighting
	local strength: number = chosen.Strength or 1

	local sliceStart: number = os.clock()
	local function rest(): ()
		if os.clock() - sliceStart > SETUP_SLICE then
			RunService.Heartbeat:Wait()
			sliceStart = os.clock()
		end
	end

	local map: Instance = chosen.Map or workspace
	local geometry: SceneGeometry.Geometry = SceneGeometry.collect(map, chosen.MinPartSize or 1, rest)
	assert(geometry.triangleCount > 0, "BounceLight found no anchored, visible parts to trace")
	if geometry.boxedMeshes > 0 then
		warn(`[BounceLight] {geometry.boxedMeshes} meshes are traced as boxes; run BakeMeshes to use their real shape`)
	end
	local threads: number = chosen.Threads or (if geometry.triangleCount < SMALL_MAP then 1 else 4)
	local team: Team = startTeam(math.clamp(threads, 1, 16))
	local world: BounceTracing.World = {
		scene = RayTracer.build(geometry.corners, geometry.triangleCount, rest),
		surfaceOf = geometry.surfaceOf,
		surfaces = geometry.surfaces,
	}

	local poses: { [BasePart]: Pose } = {}
	local stillIndex: { [BasePart]: number } = {} -- parts in the still map -> their surface
	for i, part: BasePart in geometry.parts do
		stillIndex[part] = i
	end
	-- Parts of the still map that have just been tagged. Noted at once, as by the next
	-- check they may be gone.
	local justTagged: { [BasePart]: boolean } = {}
	local tagging: RBXScriptConnection = CollectionService:GetInstanceAddedSignal(SceneGeometry.MOVING_TAG)
		:Connect(function(item: Instance): ()
			local items: { Instance } = item:GetDescendants()
			table.insert(items, item)
			for _, part: any in items do
				if stillIndex[part] then
					justTagged[part] = true
				end
			end
		end)
	local warned: boolean = false

	-- Looks at the moving parts again. Returns boxes around those that changed, as
	-- they were and as they are, and the parts' new triangles; or nil if none did.
	-- Also returns parts that were tagged too late to be left out of the still map.
	local function readMoving(): ({ Vector3 }?, BounceTracing.Solid?, { BasePart })
		local tagged: { BasePart } = SceneGeometry.taggedParts(map)
		local parts: { BasePart } = SceneGeometry.movingParts(map, tagged)
		local boxes: { Vector3 } = {}
		local now: { [BasePart]: Pose } = {}
		local late: { BasePart } = {}
		for _, part: BasePart in tagged do
			if stillIndex[part] then
				justTagged[part] = true
			end
		end
		for part: BasePart in justTagged do
			table.insert(late, part)
			addBox(boxes, { frame = part.CFrame, size = part.Size, colour = part.Color, material = part.Material })
		end
		for _, part: BasePart in parts do
			local pose: Pose = { frame = part.CFrame, size = part.Size, colour = part.Color, material = part.Material }
			local before: Pose? = poses[part]
			if before and isSamePose(before, pose) then
				now[part] = before
			else
				now[part] = pose
				addBox(boxes, pose)
				if before then
					addBox(boxes, before)
				end
			end
		end
		for part: BasePart, before: Pose in poses do
			if not now[part] then
				addBox(boxes, before)
			end
		end
		if #boxes == 0 then
			return nil, nil, late
		end
		poses = now
		local function noRest(): () end
		local shape: SceneGeometry.Geometry = SceneGeometry.triangles(parts, noRest)
		if shape.boxedMeshes > 0 and not warned then
			warned = true
			warn("[BounceLight] Some moving meshes are traced as boxes; run BakeMeshes to use their real shape")
		end
		return boxes, {
			scene = RayTracer.build(shape.corners, shape.triangleCount, noRest),
			surfaceOf = shape.surfaceOf,
			surfaces = shape.surfaces,
		}, late
	end
	local _, moving: BounceTracing.Solid? = readMoving()
	world.moving = moving

	local low: Vector3 = chosen.Low or geometry.low
	local high: Vector3 = chosen.High or geometry.high
	local area: number = (high.X - low.X) * (high.Z - low.Z)
	local wanted: number = chosen.Spacing or 24
	local most: number = math.max(math.floor(chosen.MaxLights or 200), 1)
	local spacing: number = math.max(wanted, math.sqrt(area / most))
	local height: number = chosen.Height or math.min(spacing * 0.7, 16)
	local places: { Place } = findPlaces(world.scene, geometry, low, high, spacing, height, rest)
	for _ = 1, 4 do -- a building with many floors can go over the limit
		local over: number = #places / most
		if over <= 1 or math.max(high.X - low.X, high.Z - low.Z) < spacing * 2 then
			break -- few enough, or down to one spot that wider spacing can't thin out
		end
		spacing *= math.sqrt(over) * 1.02
		height = chosen.Height or math.min(spacing * 0.7, 16)
		places = findPlaces(world.scene, geometry, low, high, spacing, height, rest)
	end
	if #places > most then
		local kept: { Place } = {}
		for i = 1, most do -- spread over the spots and floors
			kept[i] = places[math.ceil((i - 0.5) * #places / most)]
		end
		places = kept
	end
	if spacing > MAX_RANGE then
		warn(string.format("[BounceLight] Lights are %.0f studs apart, too far to blend; light a smaller area or raise MaxLights", spacing))
	end

	-- Deal the probes out in turn, so busy and quiet areas are shared evenly
	local shares: { { Vector3 } } = {}
	local dealt: { { Place } } = {}
	for i = 1, #team.actors do
		shares[i] = {}
		dealt[i] = {}
	end
	for i, place: Place in places do
		local to: number = (i - 1) % #team.actors + 1
		table.insert(shares[to], place.at)
		table.insert(dealt[to], place)
	end

	local stats: Stats = {
		Triangles = geometry.triangleCount,
		Lights = 0,
		Threads = #team.actors,
		SetupSeconds = 0,
		UpdateSeconds = 0,
		TracingSeconds = 0,
		Updates = 0,
		MoveSeconds = 0,
		Moves = 0,
	}
	local lights: { { PointLight | false } } = {} -- per thread, in its probe order
	local fullBounces: boolean = chosen.FullBounces ~= false
	local links: { { number } }? = nil -- per light, counted through the threads in order

	-- Asks every thread where its probes borrow light from
	local function linkLights(): { { number } }?
		local countX: number = math.max(math.floor((high.X - low.X) / spacing), 1) -- as in findPlaces
		local countZ: number = math.max(math.floor((high.Z - low.Z) / spacing), 1)
		local grid: BounceTracing.Grid = {
			x = low.X,
			z = low.Z,
			pitchX = (high.X - low.X) / countX,
			pitchZ = (high.Z - low.Z) / countZ,
			countX = countX,
			countZ = countZ,
			probes = table.create(countX * countZ),
			places = {},
		}
		for cell = 1, countX * countZ do
			grid.probes[cell] = {}
		end
		local count: number = 0
		for i, list: { PointLight | false } in lights do
			for k, light: PointLight | false in list do
				if light then
					count += 1
					local place: Vector3 = shares[i][k]
					local x: number = math.floor((place.X - grid.x) / grid.pitchX)
					local z: number = math.floor((place.Z - grid.z) / grid.pitchZ)
					table.insert(grid.probes[x * countZ + z + 1], count)
					grid.places[count] = place
				end
			end
		end
		local turn: number = nextTurn(team)
		for _, actor: Actor in team.actors do
			actor:SendMessage("Borrow", turn, grid)
		end
		if not collect(team) then
			return nil
		end
		local all: { { number } } = table.create(count)
		for i, list: { PointLight | false } in lights do
			for k, light: PointLight | false in list do
				if light then
					table.insert(all, team.answers[i].values[k])
				end
			end
		end
		return all
	end

	if collect(team) then
		local turn: number = nextTurn(team)
		for i, actor: Actor in team.actors do
			actor:SendMessage("World", world)
			actor:SendMessage("Look", turn, shares[i], fullBounces)
			RunService.Heartbeat:Wait() -- each thread gets its own copy of the map, so one at a time
		end
		if collect(team) then
			for i, share: { Vector3 } in shares do
				lights[i] = {}
				for k, usable: boolean in team.answers[i].values do
					lights[i][k] = if usable then makeLight(share[k], dealt[i][k].range) else false
					stats.Lights += if usable then 1 else 0
				end
			end
			if fullBounces then
				links = linkLights()
			end
		end
	end

	-- Sets the lights, from the light each thread found at its probes
	local function show(arrived: { { number } }): ()
		local values: { number } = {} -- red, green and blue of every light in turn
		for i, list: { PointLight | false } in lights do
			for k, light: PointLight | false in list do
				if light then
					table.move(arrived[i], k * 3 - 2, k * 3, #values + 1, values)
				end
			end
		end
		if links then
			values = bounceOn(values, links)
		end
		local at: number = 0
		for i, list: { PointLight | false } in lights do
			for k, light: PointLight | false in list do
				if light then
					local red: number, green: number, blue: number = values[at + 1], values[at + 2], values[at + 3]
					at += 3
					local strongest: number = math.max(red, green, blue)
					if strongest > 0 then
						light.Color = Color3.new(red / strongest, green / strongest, blue / strongest)
					end
					light.Brightness = math.min(strongest * strength * dealt[i][k].gain, MAX_BRIGHTNESS)
				end
			end
		end
	end

	local function update(sky: Sky): boolean
		local began: number = os.clock()
		local turn: number = nextTurn(team)
		for _, actor: Actor in team.actors do
			actor:SendMessage("Gather", turn, sky)
		end
		if not collect(team) then
			return false
		end
		local seconds: number = 0
		local arrived: { { number } } = {}
		for i, answer: Answer in team.answers do
			seconds += answer.seconds
			arrived[i] = answer.values
		end
		show(arrived)
		stats.UpdateSeconds = os.clock() - began
		stats.TracingSeconds = seconds
		stats.Updates += 1
		return true
	end

	-- Follows moving parts, if any have changed
	local function move(sky: Sky): boolean
		local began: number = os.clock()
		local boxes: { Vector3 }?, solid: BounceTracing.Solid?, late: { BasePart } = readMoving()
		if not boxes then
			return true
		end
		if #late > 0 then
			local lifted: { number } = {}
			for i, part: BasePart in late do
				lifted[i] = stillIndex[part]
				stillIndex[part] = nil
				justTagged[part] = nil
			end
			local turn: number = nextTurn(team)
			for _, actor: Actor in team.actors do
				actor:SendMessage("Lift", turn, lifted)
			end
			if not collect(team) then
				return false
			end
			local was: { low: Vector3, high: Vector3 } = team.answers[1].values
			table.insert(boxes, was.low - Vector3.one * 0.1)
			table.insert(boxes, was.high + Vector3.one * 0.1)
		end
		local turn: number = nextTurn(team)
		for _, actor: Actor in team.actors do
			actor:SendMessage("Move", turn, solid, boxes, sky)
		end
		if not collect(team) then
			return false
		end
		local arrived: { { number } } = {}
		local first: number = 0 -- lights in the threads before this one
		for i, list: { PointLight | false } in lights do
			local values: any = team.answers[i].values
			arrived[i] = values.light
			local numbers: { number } = {} -- probe -> light
			local count: number = 0
			for k, light: PointLight | false in list do
				count += if light then 1 else 0
				numbers[k] = first + count
			end
			if links then
				for _, change: { index: number, list: { number } } in values.relinked do
					links[numbers[change.index]] = change.list
				end
			end
			first += count
		end
		show(arrived)
		stats.MoveSeconds = os.clock() - began
		stats.Moves += 1
		return true
	end

	local sky: Sky = readSky()
	update(sky)
	stats.SetupSeconds = os.clock() - started

	task.spawn(function(): ()
		local interval: number = chosen.Interval or 1.5
		local checked: number = os.clock()
		while team.running do
			task.wait(math.min(interval, MOVE_CHECK))
			if not team.running or not move(sky) then
				return
			end
			if os.clock() - checked >= interval then
				checked = os.clock()
				local now: Sky = readSky()
				if not isSameSky(sky, now) then -- a still sky costs nothing
					sky = now
					if not update(now) then
						return
					end
				end
			end
		end
	end)

	local run = { Stats = stats } :: Run
	function run.Stop(_self: Run): ()
		team.running = false
		tagging:Disconnect()
		team.folder:Destroy()
		for _, list: { PointLight | false } in lights do
			for _, light: PointLight | false in list do
				if light and light.Parent then
					light.Parent:Destroy()
				end
			end
		end
		table.clear(lights)
		table.clear(stillIndex)
	end
	return run
end

-- Makes parts tagged "Translucent" glow when the sun is behind them, once you
-- have run BakeTranslucency. It doesn't need start(), and works with or without
-- it. Call the function it returns to switch it off again.
function BounceLight.startTranslucency(): () -> ()
	assert(RunService:IsServer(), "BounceLight runs on the server")
	assert(
		ReplicatedStorage:FindFirstChild("BounceLightMasks"),
		"BounceLight found no translucency masks; run BakeTranslucency in Studio first"
	)
	local code: Script = script.TranslucencyClient:Clone()
	code.Enabled = true
	code.Parent = ReplicatedStorage -- runs for everyone here, including players who join later
	return function(): ()
		code:SetAttribute("Stopped", true) -- a destroyed script couldn't tidy up after itself
		task.delay(10, code.Destroy, code)
	end
end

return BounceLight
