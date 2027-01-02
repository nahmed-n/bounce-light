--!strict
--!optimize 2
-- Runs on each player's device. Draws soft reflections on a flat surface tagged
-- BounceLightMirror, the one that fills most of the view, lit by the sun, the sky, neon
-- and the package's own bounced light. A few threads trace what they can each frame and keep the rest from
-- earlier frames.
-- Attributes you can set on a tagged part:
--   MirrorFace: "Top" (the default), "Front", "Back", "Left" or "Right"
--   MirrorStrength: 1 is normal
--   MirrorBlur: 0 is sharp, 0.1 is normal, 0.5 is very soft
-- To switch it off on one device, set ReflectionsOff to true on the LocalPlayer.
local AssetService = game:GetService("AssetService")
local CollectionService = game:GetService("CollectionService")
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local folder: Instance = script.Parent :: Instance
local ReflectionTracer = require(folder:WaitForChild("ReflectionTracer"))

local TAG: string = "BounceLightMirror"
local OFF_NAME: string = "ReflectionsOff"
local STOP_NAME: string = "Stopped" -- set on the folder by the server
local MOST_TEXELS: number = 72 -- along the longer side
local LEAST_STUDS: number = 0.1 -- across a texel
local THREADS: number = 4
local BUDGET: number = 0.0025 -- seconds each thread may trace for in a frame
local LEAST_BUDGET: number = 0.0005
local SLOW_FRAME: number = 1 / 50 -- trace less when frames take longer than this
local MAX_DISTANCE: number = 150 -- studs; further mirrors aren't drawn
local EARLY: number = 0.06 -- radians past the edge of the view that count as in it, for when it turns
local CHOOSE_TIME: number = 0.25 -- seconds between choosing which mirror to draw
local SPOTS: number = 5 -- points along each side of a mirror, to see how much of it is in view
local STAY: number = 1.5 -- how much more of the view another mirror must fill to take over
local BASE: number = 0.25 -- share reflected when looking straight at it
local BOUNCE_CELL: number = 10 -- studs
local BOUNCE_TIME: number = 1 -- seconds between updates of the bounced light
local BOUNCE_SLICE: number = 0.001 -- seconds a frame for working it out
local BOUNCE_SCALE: number = 0.5 -- how much a PointLight of brightness 1 adds to a surface
local PATIENCE: number = 2 -- seconds to wait for a thread

type Mirror = {
	part: BasePart,
	gui: SurfaceGui,
	label: ImageLabel,
	image: EditableImage,
	width: number,
	height: number,
	studs: number,
	face: Enum.NormalId,
	size: Vector3,
	texels: buffer,
	pixels: buffer,
	eye: Vector3?, -- where the last picture was taken from
}

-- Which way each face's picture runs, in the part's own space: along a row, and down
local AXES: { [Enum.NormalId]: { Vector3 } } = {
	[Enum.NormalId.Top] = { -Vector3.zAxis, Vector3.xAxis },
	[Enum.NormalId.Front] = { -Vector3.xAxis, -Vector3.yAxis },
	[Enum.NormalId.Back] = { Vector3.xAxis, -Vector3.yAxis },
	[Enum.NormalId.Right] = { -Vector3.zAxis, -Vector3.yAxis },
	[Enum.NormalId.Left] = { Vector3.zAxis, -Vector3.yAxis },
}

local player: Player = Players.LocalPlayer :: Player
local playerGui: Instance = player:WaitForChild("PlayerGui")
local stats: Configuration = Instance.new("Configuration") -- for the performance test
stats.Name = "ReflectionStats"

local mirror: Mirror? = nil
local isNeeded: boolean = false -- whether any of the mirror is in view, and near enough to draw
local actors: { Actor } = {}
local turn: number = 0
local waiting: number = 0 -- threads still working on this picture
local sentAt: number = 0
local budget: number = BUDGET
local rays: number, slowest: number, seen: number = 0, 0, 0 -- of the picture being made
local warned: boolean = false
local connections: { RBXScriptConnection } = {}
local running: boolean = true

local function isOff(): boolean
	return player:GetAttribute(OFF_NAME) == true
end

local function numberOn(part: Instance, name: string, default: number): number
	local value: unknown = part:GetAttribute(name)
	return if type(value) == "number" then value else default
end

local function faceOf(part: BasePart): Enum.NormalId
	local name: unknown = part:GetAttribute("MirrorFace")
	for face: Enum.NormalId in AXES do
		if face.Name == name then
			return face
		end
	end
	return Enum.NormalId.Top
end

local function close(): ()
	local old: Mirror? = mirror
	mirror = nil
	turn += 1 -- late answers are for a mirror that has gone
	waiting = 0
	if old then
		old.gui:Destroy()
		old.image:Destroy()
	end
end

local function open(part: BasePart, face: Enum.NormalId): ()
	close()
	local across: number, along: number = math.abs(AXES[face][1]:Dot(part.Size)), math.abs(AXES[face][2]:Dot(part.Size))
	local studs: number = math.max(math.max(across, along) / MOST_TEXELS, LEAST_STUDS)
	local width: number, height: number = math.max(across // studs, 4), math.max(along // studs, 4)
	local ok: boolean, image: any = pcall(function(): EditableImage?
		return AssetService:CreateEditableImage({ Size = Vector2.new(width, height) })
	end)
	if not ok or not image then
		if not warned then
			warned = true
			warn(`[BounceLight] No reflections: {if ok then "this device has no memory left for editable images" else image}`)
		end
		return
	end
	local gui: SurfaceGui = Instance.new("SurfaceGui")
	gui.Name = "BounceLightMirror"
	gui.Adornee = part
	gui.Face = face
	gui.LightInfluence = 0
	gui.Active = false
	gui.ResetOnSpawn = false
	gui.SizingMode = Enum.SurfaceGuiSizingMode.FixedSize
	gui.CanvasSize = Vector2.new(width, height) * 8
	local label: ImageLabel = Instance.new("ImageLabel")
	label.BackgroundTransparency = 1
	label.BorderSizePixel = 0
	label.Size = UDim2.fromScale(1, 1)
	label.ImageContent = Content.fromObject(image)
	label.Parent = gui
	gui.Parent = playerGui
	mirror = {
		part = part,
		gui = gui,
		label = label,
		image = image,
		width = width,
		height = height,
		studs = studs,
		face = face,
		size = part.Size,
		texels = buffer.create(width * height * ReflectionTracer.TEXEL_BYTES),
		pixels = buffer.create(width * height * 4),
		eye = nil,
	}
	for _, actor: Actor in actors do
		actor:SendMessage("Ignore", { part })
	end
end

-- Whether any part of a mirror is in view, and near enough to draw. Cuts its outline
-- down to what is inside each edge of the view, and sees if anything is left.
local function isInView(part: BasePart, camera: Camera): boolean
	local face: Enum.NormalId = faceOf(part)
	local out: Vector3, half: Vector3 = Vector3.fromNormalId(face), part.Size / 2
	local eye: Vector3 = part.CFrame:PointToObjectSpace(camera.CFrame.Position)
	if eye:Dot(out) <= half:Dot(out:Abs()) or (eye - eye:Max(-half):Min(half)).Magnitude > MAX_DISTANCE then
		return false
	end
	local middle: CFrame = camera.CFrame:ToObjectSpace(part.CFrame * CFrame.new(out * half))
	local right: Vector3, down: Vector3 =
		middle:VectorToWorldSpace(AXES[face][1] * half), middle:VectorToWorldSpace(AXES[face][2] * half)
	local at: Vector3 = middle.Position
	local outline: { Vector3 } = { at - right - down, at + right - down, at + right + down, at - right + down }
	local tall: number = math.rad(camera.FieldOfView) / 2
	local wide: number = math.atan(math.tan(tall) * camera.ViewportSize.X / math.max(camera.ViewportSize.Y, 1))
	tall, wide = math.min(tall + EARLY, math.pi / 2), math.min(wide + EARLY, math.pi / 2)
	for _, inward: Vector3 in
		{
			Vector3.new(math.cos(wide), 0, -math.sin(wide)),
			Vector3.new(-math.cos(wide), 0, -math.sin(wide)),
			Vector3.new(0, math.cos(tall), -math.sin(tall)),
			Vector3.new(0, -math.cos(tall), -math.sin(tall)),
		}
	do
		local kept: { Vector3 } = {}
		for i, corner: Vector3 in outline do
			local before: Vector3 = outline[if i == 1 then #outline else i - 1]
			local inside: number, insideBefore: number = corner:Dot(inward), before:Dot(inward)
			if (inside > 0) ~= (insideBefore > 0) then
				table.insert(kept, before:Lerp(corner, insideBefore / (insideBefore - inside)))
			end
			if inside > 0 then
				table.insert(kept, corner)
			end
		end
		if #kept == 0 then
			return false
		end
		outline = kept
	end
	return true
end

-- Roughly how much of the view a mirror fills. 0 if it is out of sight, or faces away.
local function sizeInView(part: BasePart, camera: Camera): number
	local face: Enum.NormalId = faceOf(part)
	local out: Vector3 = Vector3.fromNormalId(face)
	local eye: Vector3 = part.CFrame:PointToObjectSpace(camera.CFrame.Position)
	local half: Vector3 = part.Size / 2
	local above: number = eye:Dot(out) - half:Dot(out:Abs())
	if above <= 0 or (eye - eye:Max(-half):Min(half)).Magnitude > MAX_DISTANCE then
		return 0
	end
	local right: Vector3, down: Vector3 = AXES[face][1] * part.Size, AXES[face][2] * part.Size
	local area: number = right.Magnitude * down.Magnitude / (SPOTS * SPOTS)
	local total: number = 0
	for i = 1, SPOTS do
		for j = 1, SPOTS do
			local spot: Vector3 = out * half + right * ((i - 0.5) / SPOTS - 0.5) + down * ((j - 0.5) / SPOTS - 0.5)
			local _, isSeen: boolean = camera:WorldToViewportPoint(part.CFrame * spot)
			if isSeen then
				local distance: number = math.max((spot - eye).Magnitude, 1)
				total += area * above / distance ^ 3
			end
		end
	end
	return total
end

-- Keeps the mirror that fills most of the view
local function choose(camera: Camera): ()
	local current: Mirror? = mirror
	local best: BasePart? = nil
	local most: number = 0
	if not isOff() then
		for _, part: Instance in CollectionService:GetTagged(TAG) do
			if part:IsA("BasePart") and part:IsDescendantOf(Workspace) then
				local size: number = sizeInView(part, camera)
				if size == 0 and isInView(part, camera) then
					size = 1e-9 -- a little of it shows, between the points that were checked
				end
				if current and current.part == part then
					size *= STAY -- or two alike would keep swapping
				end
				if size > most then
					best, most = part, size
				end
			end
		end
	end
	isNeeded = best ~= nil
	if not best then
		-- Keeps the last one ready while it is only out of view
		if current and (isOff() or not current.part:IsDescendantOf(Workspace) or not current.part:HasTag(TAG)) then
			close()
		end
	elseif not current or current.part ~= best or current.size ~= best.Size or current.face ~= faceOf(best) then
		open(best, faceOf(best))
	end
end

local function linear(colour: Color3): Vector3
	return Vector3.new(colour.R ^ 2.2, colour.G ^ 2.2, colour.B ^ 2.2)
end

-- Roblox doesn't say how it adds its light up, so these are matched to screenshots
local function lightNow(): ReflectionTracer.Light
	local toSun: Vector3 = Lighting:GetSunDirection()
	local day: number = math.clamp(toSun.Y / 0.25 + 0.2, 0, 1)
	local isDay: boolean = toSun.Y > 0
	local toLight: Vector3 = if isDay then toSun else Lighting:GetMoonDirection()
	local up: number = math.clamp(toLight.Y / 0.15, 0, 1)
	local zenith: Vector3 = Vector3.new(0.004, 0.007, 0.018):Lerp(Vector3.new(0.10, 0.27, 0.62), day)
	local horizon: Vector3 = Vector3.new(0.010, 0.014, 0.030):Lerp(Vector3.new(0.42, 0.62, 0.80), day)
	local low: number = math.clamp(1 - math.abs(toSun.Y) / 0.25, 0, 1) -- the sun near the horizon
	horizon = horizon:Lerp(Vector3.new(0.75, 0.33, 0.14), low * 0.7)
	local sky: Vector3 = (zenith + horizon) / 2
	local colour: Vector3 = if isDay then Vector3.new(1, 0.55, 0.3):Lerp(Vector3.new(1, 0.95, 0.85), up) else Vector3.new(0.5, 0.65, 1)
	return {
		toLight = toLight,
		sun = colour * (up * Lighting.Brightness * (if isDay then 0.5 else 0.05)),
		shade = linear(Lighting.OutdoorAmbient) + sky * (Lighting.EnvironmentDiffuseScale * 1.5),
		zenith = zenith,
		horizon = horizon,
		glow = 1.3,
	}
end

-- Adds up the package's own lights at the points of a grid around the mirror, a little
-- each frame, and hands it to the threads
local function gatherBounce(): ()
	while running do
		task.wait(BOUNCE_TIME)
		local current: Mirror? = mirror
		if not current or not isNeeded then
			continue
		end
		local middle: Vector3 = current.part.Position
		local low: Vector3 = ((middle - Vector3.new(120, 30, 120)) / BOUNCE_CELL):Floor() * BOUNCE_CELL
		local countX: number, countY: number, countZ: number = 24, 12, 24
		local values: buffer = buffer.create(countX * countY * countZ * 12)
		local started: number = os.clock()
		local found: number = 0
		for _, holder: Instance in Workspace.Terrain:GetChildren() do
			local light: Instance? = if holder:IsA("Attachment") and holder.Name == "BounceLight"
				then holder:FindFirstChildOfClass("PointLight")
				else nil
			if not light or not light:IsA("PointLight") or not light.Enabled or light.Brightness <= 0 then
				continue
			end
			local at: Vector3 = ((holder :: Attachment).WorldPosition - low) / BOUNCE_CELL
			local range: number = light.Range / BOUNCE_CELL
			local from: Vector3 = (at - Vector3.one * range):Floor():Max(Vector3.zero)
			local to: Vector3 = (at + Vector3.one * range):Floor():Min(Vector3.new(countX - 1, countY - 1, countZ - 1))
			local adds: Vector3 = linear(light.Color) * (light.Brightness * BOUNCE_SCALE)
			found += 1
			for y = from.Y, to.Y do
				for z = from.Z, to.Z do
					for x = from.X, to.X do
						local far: number = (Vector3.new(x + 0.5, y + 0.5, z + 0.5) - at).Magnitude / range
						if far < 1 then
							-- A PointLight hardly fades until near the end of its range
							local share: Vector3 = adds * (1 - far * far * far * far)
							local index: number = ((y * countZ + z) * countX + x) * 12
							buffer.writef32(values, index, buffer.readf32(values, index) + share.X)
							buffer.writef32(values, index + 4, buffer.readf32(values, index + 4) + share.Y)
							buffer.writef32(values, index + 8, buffer.readf32(values, index + 8) + share.Z)
						end
					end
				end
				if os.clock() - started > BOUNCE_SLICE then
					RunService.Heartbeat:Wait()
					started = os.clock()
				end
			end
		end
		if running then
			stats:SetAttribute("BounceLights", found)
			local bounce: ReflectionTracer.Bounce =
				{ low = low, cell = BOUNCE_CELL, countX = countX, countY = countY, countZ = countZ, values = values }
			for _, actor: Actor in actors do
				actor:SendMessage("Bounce", bounce)
			end
		end
	end
end

local function finish(done: Mirror): ()
	done.image:WritePixelsBuffer(Vector2.zero, Vector2.new(done.width, done.height), done.pixels)
	stats:SetAttribute("Pictures", (stats:GetAttribute("Pictures") :: number? or 0) + 1)
	stats:SetAttribute("Rays", rays)
	stats:SetAttribute("Seen", seen)
	stats:SetAttribute("Slowest", slowest)
	stats:SetAttribute("Budget", budget)
end

local function send(current: Mirror, camera: Camera): ()
	local part: BasePart = current.part
	local out: Vector3 = Vector3.fromNormalId(current.face)
	local frame: CFrame = part.CFrame
	local rowAxis: Vector3, downAxis: Vector3 = AXES[current.face][1], AXES[current.face][2]
	local right: Vector3, down: Vector3, normal: Vector3 =
		frame:VectorToWorldSpace(rowAxis), frame:VectorToWorldSpace(downAxis), frame:VectorToWorldSpace(out)
	local across: number, along: number = math.abs(rowAxis:Dot(part.Size)), math.abs(downAxis:Dot(part.Size))
	local corner: Vector3 = frame * (out * part.Size / 2 - rowAxis * across / 2 - downAxis * along / 2)
	-- The sides rarely divide evenly, so texels are very slightly off square
	local stepRight: number, stepDown: number = across / current.width, along / current.height
	local away: Vector3 = camera.CFrame.Position - corner
	local eye: Vector3 = Vector3.new(away:Dot(right) / stepRight, away:Dot(down) / stepDown, away:Dot(normal) / current.studs)
	if eye.Z < 0.5 then
		return -- level with it, or behind
	end
	local look: Vector3 = camera.CFrame.LookVector
	local corners: Vector2 = camera.ViewportSize
	local half: number = math.rad(camera.FieldOfView) / 2
	local wide: number = math.tan(half) * math.sqrt(1 + (corners.X / math.max(corners.Y, 1)) ^ 2)
	turn += 1
	waiting = #actors
	sentAt = os.clock()
	rays, slowest, seen = 0, 0, 0
	local sent: ReflectionTracer.Frame = {
		width = current.width,
		height = current.height,
		corner = corner,
		right = right * stepRight,
		down = down * stepDown,
		normal = normal,
		studs = current.studs,
		eye = eye,
		eyeBefore = current.eye,
		view = Vector3.new(look:Dot(right), look:Dot(down), look:Dot(normal)),
		cone = math.cos(math.min(math.atan(wide) + 0.06, math.pi)), -- a little more, for when it turns
		blur = math.clamp(numberOn(part, "MirrorBlur", 0.1), 0, 1),
		strength = math.max(numberOn(part, "MirrorStrength", 1), 0),
		base = BASE,
		budget = budget,
		light = lightNow(),
	}
	current.eye = eye
	for i, actor: Actor in actors do
		local from: number, to: number = (i - 1) * current.height // #actors, i * current.height // #actors
		actor:SendMessage("Trace", turn, sent, current.texels, from, to)
	end
end

-- Waits for its threads, and may be stopped while it does
local function start(): ()
	local worker: Instance = folder:WaitForChild("ReflectionWorker")
	if not running then
		return
	end
	for i = 1, THREADS do
		local actor: Actor = Instance.new("Actor")
		actor.Name = "ReflectionThread" .. i
		local results: BindableEvent = Instance.new("BindableEvent")
		results.Name = "Results"
		results.Parent = actor
		results.Event:Connect(function(answered: number, fromRow: number, result: ReflectionTracer.Result): ()
			local current: Mirror? = mirror
			if answered ~= turn or not current then
				return
			end
			buffer.copy(current.texels, fromRow * current.width * ReflectionTracer.TEXEL_BYTES, result.texels)
			buffer.copy(current.pixels, fromRow * current.width * 4, result.pixels)
			rays += result.rays
			seen += result.seen
			slowest = math.max(slowest, result.seconds)
			waiting -= 1
			if waiting == 0 then
				finish(current)
			end
		end)
		local code: Script = worker:Clone() :: Script
		code.Enabled = true
		code.Parent = actor
		actor.Parent = folder
		actors[i] = actor
	end
	for _, actor: Actor in actors do
		while running and not actor:GetAttribute("Ready") do
			task.wait()
		end
	end
	if not running then
		return
	end
	stats.Parent = folder
	task.spawn(gatherBounce)
	local chosen: number = 0
	table.insert(
		connections,
		RunService.PreRender:Connect(function(passed: number): ()
			local camera: Camera? = Workspace.CurrentCamera
			if not camera then
				return
			end
			budget = math.clamp(budget * (if passed > SLOW_FRAME then 0.9 else 1.01), LEAST_BUDGET, BUDGET)
			if os.clock() - chosen > CHOOSE_TIME then
				chosen = os.clock()
				choose(camera)
			end
			local current: Mirror? = mirror
			if not current then
				return
			end
			-- No work while nobody can see it, but carry on as soon as it comes back into view
			isNeeded = isNeeded or isInView(current.part, camera)
			current.gui.Enabled = isNeeded
			if isNeeded and (waiting == 0 or os.clock() - sentAt > PATIENCE) then
				send(current, camera)
			end
		end)
	)
end

local function stop(): ()
	running = false
	for _, connection: RBXScriptConnection in connections do
		connection:Disconnect()
	end
	close()
	for _, actor: Actor in actors do
		actor:Destroy()
	end
end

-- A destroyed script couldn't tidy up after itself, so the server says so first. It may
-- already have, for a player who has only just joined.
folder:GetAttributeChangedSignal(STOP_NAME):Connect(stop)
if folder:GetAttribute(STOP_NAME) then
	stop()
else
	start()
end
