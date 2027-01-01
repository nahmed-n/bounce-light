--!strict
-- BounceLight: soft coloured light bouncing off your map, worked out by ray
-- tracing on the server and shown with ordinary PointLights.
--
--   local BounceLight = require(game.ServerScriptService.BounceLight)
--   BounceLight.start({ Map = workspace.Map })
--
-- The map is read once, when it starts. Terrain isn't traced, and moving parts only
-- if you tag them. On big maps, the lights nearest players go first.
local CollectionService = game:GetService("CollectionService")
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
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
	Focus: (() -> { Vector3 })?, -- where to light first; the players if left out
}

export type Stats = {
	Triangles: number,
	Lights: number,
	Waiting: number, -- places still to be looked at; big maps finish after start() returns
	Threads: number,
	SetupSeconds: number, -- until start() returned, with the lights nearest players on
	FinishSeconds: number, -- until every light was done; 0 while some are not
	NearSeconds: number, -- the last update, until the lights nearest players had changed
	UpdateSeconds: number, -- the last update, until every light had changed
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
local THREAD_TIME: number = 0.006 -- seconds it takes to start a thread
local SETUP_SLICE: number = 0.008 -- seconds of setup work before letting a frame through
local PIECE_BYTES: number = 1000000 -- the map is sent to the threads in pieces of this size
local FRAME_BYTES: number = 16000000 -- sent in a frame, added up over the threads
local BOUNCE_SLICE: number = 0.004 -- the same for adding up the bounces
local NEAR_LIGHTS: number = 200 -- lights that go first, as they are nearest to players
local MOST_BOXES: number = 32 -- around moving parts, before they are merged into one
local LOOK_BATCH: number = 32 -- places each thread looks from before the lights are checked on again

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

local function startTeam(threads: number, rest: RayTracer.Rest): Team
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

	folder.Parent = script

	for i = 1, threads do
		rest(THREAD_TIME)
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
	rest()
	return team
end

-- Adds the light that reached each probe by way of others. first holds red, green
-- and blue for each probe; links says how much of it comes back.
local function bounceOn(first: { number }, links: { { number } }): { number }
	local light: { number } = first
	local started: number = os.clock()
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
			if i % 32 == 0 and os.clock() - started > BOUNCE_SLICE then
				RunService.Heartbeat:Wait()
				started = os.clock()
			end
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
	rest: RayTracer.Rest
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

-- Where players are, or will be
local function playerPlaces(): () -> { Vector3 }
	local spawns: { Vector3 }? = nil
	return function(): { Vector3 }
		local points: { Vector3 } = {}
		for _, player: Player in Players:GetPlayers() do
			if player.Character then
				table.insert(points, player.Character:GetPivot().Position)
			end
		end
		if #points > 0 then
			return points
		end
		local found: { Vector3 } = spawns or {}
		if not spawns then
			for _, item: Instance in workspace:GetDescendants() do
				if item:IsA("SpawnLocation") then
					table.insert(found, item.Position)
				end
			end
			spawns = found
		end
		return found
	end
end

local BounceLight = {}

-- Reads the map, places the lights and keeps them in step with the sky.
-- Yields until the lights nearest players are on; use task.spawn if you don't want
-- to wait. On a big map the rest follow.
function BounceLight.start(options: Options?): Run
	assert(RunService:IsServer(), "BounceLight runs on the server")
	local chosen: Options = options or {}
	local started: number = os.clock()
	local readSky: () -> Sky = chosen.Sky or skyFromLighting
	local strength: number = chosen.Strength or 1

	local sliceStart: number = os.clock()
	local function rest(next: number?): ()
		if os.clock() - sliceStart + (next or 0) > SETUP_SLICE then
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
	local team: Team = startTeam(math.clamp(threads, 1, 16), rest)
	local world: BounceTracing.World = {
		scene = RayTracer.build(geometry.corners, geometry.triangleCount, rest),
		surfaceOf = geometry.surfaceOf,
		surfaces = geometry.surfaces,
	}

	local poses: { [BasePart]: Pose } = {}
	local stillIndex: { [BasePart]: number } = {} -- parts in the still map -> their surface
	for i, part: BasePart in geometry.parts do
		stillIndex[part] = i
		rest()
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

	-- Deal the places out in turn, so busy and quiet areas are shared evenly
	local threadCount: number = #team.actors
	local shares: { { Vector3 } } = {}
	for i = 1, threadCount do
		shares[i] = {}
	end
	for i, place: Place in places do
		table.insert(shares[(i - 1) % threadCount + 1], place.at)
	end

	local stats: Stats = {
		Triangles = geometry.triangleCount,
		Lights = 0,
		Waiting = #places,
		Threads = threadCount,
		SetupSeconds = 0,
		FinishSeconds = 0,
		NearSeconds = 0,
		UpdateSeconds = 0,
		TracingSeconds = 0,
		Updates = 0,
		MoveSeconds = 0,
		Moves = 0,
	}
	local readFocus: () -> { Vector3 } = chosen.Focus or playerPlaces()
	local fullBounces: boolean = chosen.FullBounces ~= false
	local sky: Sky = readSky()
	local skyNumber: number = 1 -- goes up each time the sky changes

	-- All of these are by place. Most work is done a batch of places at a time.
	local all: { number } = table.create(#places)
	local lights: { [number]: PointLight } = {} -- none where a place is inside something
	local direct: { number } = table.create(#places * 3, 0) -- red, green and blue that arrived straight from what it sees
	local links: { { number } } = table.create(#places) -- where the rest comes from
	local values: { number } = table.create(#places * 3, 0) -- the two together, as last shown
	local looked: { boolean } = table.create(#places, false)
	local linked: { boolean } = table.create(#places, false) -- with every other place known
	local behind: { number | false } = table.create(#places, false) -- the first move it has yet to take in
	local litFor: { number } = table.create(#places, 0) -- the sky it was last worked out for
	for i = 1, #places do
		all[i] = i
		links[i] = {}
	end

	-- Sends each thread its part of a batch, and hands over the answers
	local function ask(
		message: string,
		batch: { number },
		use: (place: number, values: any, at: number) -> (),
		...: any
	): boolean
		local turn: number = nextTurn(team)
		local lists: { { number } } = {}
		for i = 1, threadCount do
			lists[i] = {}
		end
		for _, place: number in batch do
			table.insert(lists[(place - 1) % threadCount + 1], (place - 1) // threadCount + 1)
		end
		for i, actor: Actor in team.actors do
			actor:SendMessage(message, turn, lists[i], ...)
		end
		if not collect(team) then
			return false
		end
		for i, list: { number } in lists do
			for at, index: number in list do
				use((index - 1) * threadCount + i, team.answers[i].values, at)
			end
			stats.TracingSeconds += if message == "Gather" then team.answers[i].seconds else 0
		end
		return true
	end

	-- The places in a list that are nearest to players, nearest first
	local function nearest(list: { number }, most: number): { number }
		if #list <= most then
			return list
		end
		local points: { Vector3 } = readFocus()
		if #points == 0 then
			points = { (low + high) / 2 }
		end
		local far: { [number]: number } = {}
		for _, place: number in list do
			local at: Vector3 = places[place].at
			local least: number = math.huge
			for _, point: Vector3 in points do
				least = math.min(least, (point - at).Magnitude)
			end
			far[place] = least
		end
		local sorted: { number } = table.clone(list)
		table.sort(sorted, function(a: number, b: number): boolean
			return if far[a] == far[b] then a < b else far[a] < far[b]
		end)
		return table.move(sorted, 1, most, 1, {})
	end

	local function pick(wanted: (place: number) -> boolean): { number }
		local found: { number } = {}
		for _, place: number in all do
			if wanted(place) then
				table.insert(found, place)
			end
		end
		return found
	end

	-- Sets some of the lights from what is known so far. For a few of many, it works out
	-- just theirs, from what the others showed last; setting them all puts that right.
	local function show(batch: { number }): ()
		if not fullBounces then
			values = direct
		elseif #batch == #places then
			values = bounceOn(direct, links)
		else
			for _ = 1, BOUNCES do
				for _, place: number in batch do
					local red: number, green: number, blue: number =
						direct[place * 3 - 2], direct[place * 3 - 1], direct[place * 3]
					local link: { number } = links[place]
					for at = 1, #link, 4 do
						local from: number = link[at] * 3
						red += values[from - 2] * link[at + 1]
						green += values[from - 1] * link[at + 2]
						blue += values[from] * link[at + 3]
					end
					values[place * 3 - 2], values[place * 3 - 1], values[place * 3] = red, green, blue
				end
			end
		end
		for _, place: number in batch do
			local light: PointLight? = lights[place]
			if light then
				local red: number, green: number, blue: number =
					values[place * 3 - 2], values[place * 3 - 1], values[place * 3]
				local strongest: number = math.max(red, green, blue)
				if strongest > 0 then
					light.Color = Color3.new(red / strongest, green / strongest, blue / strongest)
				end
				light.Brightness = math.min(strongest * strength * places[place].gain, MAX_BRIGHTNESS)
			end
		end
	end

	-- Finds what some places can see, and makes their lights
	local function look(batch: { number }): boolean
		return ask("Look", batch, function(place: number, usable: any, at: number): ()
			looked[place] = true
			stats.Waiting -= 1
			if usable[at] then
				lights[place] = makeLight(places[place].at, places[place].range)
				stats.Lights += 1
			end
		end, fullBounces)
	end

	-- Tells the threads which places can be borrowed from
	local function sendGrid(): ()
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
			places = table.create(#places),
		}
		for cell = 1, countX * countZ do
			grid.probes[cell] = {}
		end
		for i, place: Place in places do
			grid.places[i] = place.at
			if lights[i] then
				local x: number = math.floor((place.at.X - grid.x) / grid.pitchX)
				local z: number = math.floor((place.at.Z - grid.z) / grid.pitchZ)
				table.insert(grid.probes[x * countZ + z + 1], i)
			end
		end
		for _, actor: Actor in team.actors do
			actor:SendMessage("Grid", grid)
		end
	end

	-- Finds where some places borrow light from
	local function link(batch: { number }): boolean
		return ask("Borrow", batch, function(place: number, lists: any, at: number): ()
			links[place] = lists[at]
			linked[place] = stats.Waiting == 0 -- until then, more may turn up to borrow from
		end)
	end

	-- Works out the light that arrives at some places
	local function gather(batch: { number }): boolean
		local number: number = skyNumber
		return ask("Gather", batch, function(place: number, light: any, at: number): ()
			table.move(light, at * 3 - 2, at * 3, place * 3 - 2, direct)
			litFor[place] = number
		end, sky)
	end

	local nearChanged: number? = nil -- when the sky changed, until the nearest lights have
	local updating: { number: number, began: number }? = nil -- the update that is on its way to every light

	-- Once every light is done for the sky an update began with, notes how long it took
	local function checkUpdate(): ()
		if not updating or stats.Waiting > 0 then
			return
		end
		for _, place: number in all do
			if litFor[place] < updating.number or (fullBounces and not linked[place]) then
				return
			end
		end
		if updating.number == skyNumber and #places > NEAR_LIGHTS then
			show(all) -- each was shown before the ones after it were known
		end
		if stats.FinishSeconds == 0 then
			stats.FinishSeconds = os.clock() - started
		end
		if stats.Updates > 0 or #places <= NEAR_LIGHTS then -- or it's the rest of setting up
			stats.UpdateSeconds = os.clock() - updating.began
		end
		stats.Updates += 1
		updating = if updating.number == skyNumber then nil else { number = skyNumber, began = os.clock() }
	end

	local farIsOwed: boolean = false -- near lights went last, so a sky that never rests can't hold up the others

	-- Does the most useful batch of work. Says whether there was any, and whether it
	-- went well.
	local function work(): (boolean, boolean)
		local function isStale(place: number): boolean
			return looked[place] and litFor[place] < skyNumber
		end
		local stale: { number } = pick(isStale)
		local batch: { number } = stale
		if #stale > NEAR_LIGHTS or (#stale > 0 and stats.Waiting > 0) then
			batch = {}
			if not farIsOwed then
				for _, place: number in nearest(all, NEAR_LIGHTS) do
					if isStale(place) then
						table.insert(batch, place)
					end
				end
			end
			farIsOwed = #batch > NEAR_LIGHTS / 2 or (#batch > 0 and stats.Waiting > 0)
		end
		if #batch == 0 and stats.Waiting > 0 then
			batch = nearest(pick(function(place: number): boolean
				return not looked[place]
			end), LOOK_BATCH * threadCount)
			if not look(batch) then
				return true, false
			end
			if stats.Waiting == 0 then
				sendGrid()
			end
		elseif #batch == 0 and fullBounces then
			local unlinked: { number } = nearest(pick(function(place: number): boolean
				return not linked[place]
			end), LOOK_BATCH * threadCount)
			if #unlinked > 0 then
				if not link(unlinked) then
					return true, false
				end
				show(unlinked)
				checkUpdate()
				return true, true
			end
		end
		if stats.Waiting == 0 and #batch < math.min(#stale, NEAR_LIGHTS) then
			-- Fill up with those that have waited longest, so that far lights aren't
			-- forgotten when players move fast
			local taken: { [number]: boolean } = {}
			for _, place: number in batch do
				taken[place] = true
			end
			table.sort(stale, function(a: number, b: number): boolean
				return if litFor[a] == litFor[b] then a < b else litFor[a] < litFor[b]
			end)
			for _, place: number in stale do
				if #batch >= NEAR_LIGHTS then
					break
				elseif not taken[place] then
					table.insert(batch, place)
				end
			end
		end
		if #batch == 0 then
			checkUpdate() -- the sky may have changed again just before the last one finished
			return false, true
		end
		if not gather(batch) then
			return true, false
		end
		show(batch)
		if nearChanged then
			stats.NearSeconds = os.clock() - nearChanged
			nearChanged = nil
		end
		checkUpdate()
		return true, true
	end

	-- Moves are numbered, and kept until every place has taken them in
	local moveNumber: number = 0
	local moves: { { number: number, low: Vector3, high: Vector3 } } = {}
	local following: { number: number, began: number }? = nil -- the move that is on its way to every light

	local function oldestBehind(list: { number }): number
		local oldest: number = math.huge
		for _, place: number in list do
			oldest = math.min(oldest, behind[place] or math.huge)
		end
		return oldest
	end

	-- Looks for moving parts that have changed, and tells the threads
	local function readMoves(): boolean
		local boxes: { Vector3 }?, solid: BounceTracing.Solid?, late: { BasePart } = readMoving()
		if not boxes then
			return true
		end
		local began: number = os.clock()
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
		for _, actor: Actor in team.actors do
			actor:SendMessage("Solid", solid)
		end
		moveNumber += 1
		following = following or { number = moveNumber, began = began }
		for i = 1, #boxes, 2 do
			table.insert(moves, { number = moveNumber, low = boxes[i], high = boxes[i + 1] })
		end
		if #moves > MOST_BOXES then -- far places are still catching up; one box will do for the older half
			local merged = moves[1]
			local kept: { { number: number, low: Vector3, high: Vector3 } } = { merged }
			for i = 2, #moves do
				local one = moves[i]
				if i <= #moves / 2 then
					merged.number = one.number
					merged.low, merged.high = merged.low:Min(one.low), merged.high:Max(one.high)
				else
					table.insert(kept, one)
				end
			end
			moves = kept
		end
		for _, place: number in all do
			if looked[place] and not behind[place] then
				behind[place] = moveNumber -- those already behind keep their place in the queue
			end
		end
		return true
	end

	-- Redoes what a move affects, for one batch of places
	local function follow(batch: { number }): boolean
		local boxes: { Vector3 } = {}
		local oldest: number = oldestBehind(batch)
		for _, one in moves do
			if one.number >= oldest then
				table.insert(boxes, one.low)
				table.insert(boxes, one.high)
			end
		end
		local fine: boolean = ask("Move", batch, function(place: number, values: any, at: number): ()
			table.move(values.light, at * 3 - 2, at * 3, place * 3 - 2, direct)
			links[place] = values.links[at] or links[place]
			behind[place] = false
		end, boxes, sky)
		if fine then
			show(batch)
		end
		return fine
	end

	-- Follows moving parts, if any have changed: first near players, then those that
	-- have waited longest, so that something always on the move can't hold them up
	local function move(): boolean
		if not readMoves() then
			return false
		end
		if not following then
			return true
		end
		local function isBehind(place: number): boolean
			return behind[place] ~= false
		end
		local close: { number } = {}
		for _, place: number in nearest(all, NEAR_LIGHTS) do
			if behind[place] then
				table.insert(close, place)
			end
		end
		if #close > 0 and not follow(close) then
			return false
		end
		local rest: { number } = pick(isBehind)
		if #rest > NEAR_LIGHTS then
			table.sort(rest, function(a: number, b: number): boolean
				return if behind[a] == behind[b] then a < b else (behind[a] :: number) < (behind[b] :: number)
			end)
			rest = table.move(rest, 1, NEAR_LIGHTS, 1, {})
		end
		if #rest > 0 and not follow(rest) then
			return false
		end
		local oldest: number = oldestBehind(all)
		if oldest <= following.number then
			return true -- not every light has this one yet
		end
		for i = #moves, 1, -1 do
			if moves[i].number < oldest then
				table.remove(moves, i)
			end
		end
		if oldest == math.huge and #places > NEAR_LIGHTS and not updating then
			show(all) -- each was shown before the ones after it were known
		end
		stats.MoveSeconds = os.clock() - following.began
		stats.Moves += 1
		following = if oldest == math.huge then nil else { number = moveNumber, began = os.clock() }
		return true
	end

	-- Gives each thread its own copy of the map, a little every frame
	local function sendWorld(): ()
		local sent: number = 0
		local function count(bytes: number): ()
			sent += bytes
			if sent >= FRAME_BYTES then
				RunService.Heartbeat:Wait()
				sent = 0
			end
		end
		local scene: RayTracer.Scene = world.scene
		for name: string, whole: buffer in
			{
				nodes = scene.nodes,
				triangles = scene.triangles,
				order = scene.order,
				surfaceOf = world.surfaceOf,
				surfaces = world.surfaces,
			}
		do
			local bytes: number = buffer.len(whole)
			for _, actor: Actor in team.actors do
				actor:SendMessage("Reserve", name, bytes)
				count(bytes)
			end
			for at = 0, bytes - 1, PIECE_BYTES do
				local piece: buffer = buffer.create(math.min(PIECE_BYTES, bytes - at))
				buffer.copy(piece, 0, whole, at, buffer.len(piece))
				for _, actor: Actor in team.actors do
					actor:SendMessage("Piece", name, at, piece)
					count(buffer.len(piece))
				end
			end
		end
		for i, actor: Actor in team.actors do
			actor:SendMessage("World", scene.triangleCount, scene.nodeCount, world.moving, shares[i])
		end
		RunService.Heartbeat:Wait()
	end

	-- The first lights: all of them, unless there are many
	local ready: boolean = collect(team)
	if ready then
		sendWorld()
		local first: { number } = nearest(all, NEAR_LIGHTS)
		ready = look(first)
		if ready and fullBounces then
			sendGrid()
			ready = link(first)
		end
		if ready then
			updating = { number = skyNumber, began = os.clock() }
			ready = gather(first)
		end
		if ready then
			show(first)
			checkUpdate()
		end
	end
	stats.SetupSeconds = os.clock() - started

	task.spawn(function(): ()
		local interval: number = chosen.Interval or 1.5
		local checked: number, moved: number = os.clock(), 0
		local busy: boolean = false
		while team.running and ready do
			if not busy and not following then
				task.wait(math.min(interval, MOVE_CHECK))
			end
			if team.running and (following or os.clock() - moved >= MOVE_CHECK) then
				moved = os.clock()
				ready = move()
			end
			if not team.running or not ready then
				return
			end
			if os.clock() - checked >= interval then
				checked = os.clock()
				local now: Sky = readSky()
				if not isSameSky(sky, now) then -- a still sky costs nothing
					sky = now
					skyNumber += 1
					nearChanged = nearChanged or checked
					if not updating then
						stats.TracingSeconds = 0
						updating = { number = skyNumber, began = checked }
					end
				end
			end
			if updating then
				busy, ready = work()
			else
				busy = false
			end
		end
	end)

	local run = { Stats = stats } :: Run
	function run.Stop(_self: Run): ()
		team.running = false
		tagging:Disconnect()
		team.folder:Destroy()
		for _, light: PointLight in lights do
			if light.Parent then
				light.Parent:Destroy()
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

-- Draws soft reflections on flat parts tagged BounceLightMirror, on each player's
-- device. Like the translucency, it doesn't need start(), but shows its bounced light
-- if that is on. Call the function it returns to switch it off again.
function BounceLight.startReflections(): () -> ()
	assert(RunService:IsServer(), "BounceLight runs on the server")
	local folder: Folder = Instance.new("Folder")
	folder.Name = "BounceLightReflections"
	for _, name: string in { "Reflect", "ReflectionTracer", "ReflectionWorker", "ReflectionClient" } do
		local copy: any = script[name]:Clone()
		if name == "ReflectionClient" then
			copy.Enabled = true
		end
		copy.Parent = folder
	end
	folder.Parent = ReplicatedStorage -- runs for everyone here, including players who join later
	return function(): ()
		folder:SetAttribute("Stopped", true) -- destroyed scripts couldn't tidy up after themselves
		task.delay(10, folder.Destroy, folder)
	end
end

return BounceLight
