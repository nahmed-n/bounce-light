--!strict
--!native
--!optimize 2
-- Runs on each player's device. Gives every baked "Translucent" part a glow that
-- follows the sun, and dims it when something is in the way. The masks baked for
-- the nearest few sun directions are blended into one image, which copies of a
-- mesh share while they face the same way.
-- Attributes you can set on a part:
--   LightTint: the colour of light coming through; made from its own colour if left out
--   LightStrength: 1 is normal
-- To switch it off on one device, set TranslucencyOff to true on the LocalPlayer.
local AssetService = game:GetService("AssetService")
local CollectionService = game:GetService("CollectionService")
local EncodingService = game:GetService("EncodingService")
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local TAG: string = "Translucent"
local MASK_NAME: string = "TranslucencyMask"
local OFF_NAME: string = "TranslucencyOff"
local STOP_NAME: string = "Stopped" -- set on this script by the server

local FRAMES_PER_ROUND: number = 6 -- each part is updated once in this many frames
local SUN_DISTANCE: number = 1000 -- studs to look for something blocking the sun
local MOST_BLOCKERS: number = 4 -- see-through things one ray may pass
local FADE_SPEED: number = 8 -- higher follows changes faster
local FULL_GLOW: number = 2.5 -- emissive strength with the sun straight behind
local FRONT_GLOW: number = 0.05 -- share left when the sun is behind the camera
-- Roblox keeps another copy of the material for every new strength and tint, so smooth
-- fades would fill the memory. Rounding to steps this fine doesn't show.
local GLOW_STEPS: number = 32 -- per 1 of strength, and across the sunset colours
local REPAINT_ANGLE: number = math.cos(math.rad(2)) -- how far the sun may move before repainting
-- Parts share an image if their rotations round to the same numbers. Steps of 1/256
-- keep them within 0.55 degrees of it, and a part that turns more than 1 degree away
-- leaves. Both are well under the 2 degrees above, so one repaint suits every member.
local TURN_STEPS: number = 256
local LEAVE_ANGLE: number = math.cos(math.rad(1))
local MOST_IDLE: number = 16 -- unused images kept for parts that come back, as new ones need new material copies
local BLENDED: number = 6 -- masks mixed at once; at most this many are close enough to matter
local MOONLIGHT: number = 0.12
local SUN_COLOUR: Color3 = Color3.fromRGB(255, 240, 214)
local SUNSET: Color3 = Color3.fromRGB(255, 150, 95)
local MOON_COLOUR: Color3 = Color3.fromRGB(150, 175, 255)

type Masks = {
	size: number,
	values: buffer, -- one byte per pixel, one whole mask after another
	directions: { Vector3 }, -- the sun direction each mask was baked for
	narrow: number, -- masks further from the sun than this are left out
	through: number, -- average share of light that gets out the other side
}

type Choice = { weight: number, start: number } -- start is where the mask begins

-- One image, and the parts that show it
type Group = {
	key: string?, -- nil if no other part may join
	turn: CFrame, -- the rotation it was made for
	users: number, -- parts showing it, and parts still loading that will
	masks: Masks,
	image: EditableImage?,
	making: boolean, -- a user is creating the image now
	paintedFor: Vector3?, -- the sun direction in the image now, as its parts see it
}

type Entry = {
	part: MeshPart,
	group: Group,
	left: boolean, -- has been given its own image, or tried to; happens only once
	surface: SurfaceAppearance,
	original: SurfaceAppearance?, -- put back when the part stops glowing
	tint: Color3,
	strength: number,
	shown: number,
	shownTint: Color3?, -- on the surface now
	updated: number,
	blockedBy: RaycastParams,
}

local entries: { Entry } = {}
local entryOf: { [Instance]: Entry } = {}
local loading: { [Instance]: boolean } = {}
local groups: { [string]: Group } = {}
local idle: { Group } = {} -- groups with no parts left, oldest first
local allMasks: { [string]: Masks } = {}
local pictures: { [string]: EditableImage } = {}
local scratch: { [number]: buffer } = {} -- pixels per mask -> where paint mixes it before copying it out
local warned: { [string]: boolean } = {}
local nextEntry: number = 1

local folder: Instance = ReplicatedStorage:WaitForChild("BounceLightMasks")
local player: Player = Players.LocalPlayer :: Player

local function warnOnce(message: string): ()
	if not warned[message] then
		warned[message] = true
		warn("[BounceLight] " .. message)
	end
end

local function blank(): EditableImage?
	local ready: EditableImage? = pictures[""]
	if ready then
		return ready
	end
	local image: EditableImage? = AssetService:CreateEditableImage({ Size = Vector2.new(8, 8) })
	if image then
		image:DrawRectangle(Vector2.zero, image.Size, Color3.new(1, 1, 1), 0, Enum.ImageCombineType.Overwrite)
		pictures[""] = image
	end
	return image
end

-- Copies of a mesh share its masks
local function loadMasks(name: string): Masks?
	if allMasks[name] then
		return allMasks[name]
	end
	local saved: Instance? = folder:WaitForChild(name, 10)
	if not saved then
		return nil
	end
	local chunks: { string } = {}
	for i = 1, saved:GetAttribute("Chunks") :: number do
		local chunk: Instance? = saved:WaitForChild("Chunk" .. i, 10)
		if not chunk or not chunk:IsA("StringValue") then
			return nil
		end
		chunks[i] = chunk.Value
	end
	if allMasks[name] then
		return allMasks[name] -- another part loaded them while this one waited
	end
	local packed: buffer = EncodingService:Base64Decode(buffer.fromstring(table.concat(chunks)))
	local values: buffer = EncodingService:DecompressBuffer(packed, Enum.CompressionAlgorithm.Zstd)
	local count: number = saved:GetAttribute("Directions") :: number
	local directions: { Vector3 } = {}
	for i = 0, count - 1 do -- the same directions as LightMasks
		local y: number = 1 - (i + 0.5) * 2 / count
		local ring: number = math.sqrt(1 - y * y)
		local angle: number = i * 2.399963229728653
		directions[i + 1] = Vector3.new(math.cos(angle) * ring, y, math.sin(angle) * ring)
	end
	local total: number, lit: number = 0, 0
	for at = 0, buffer.len(values) - 1, 7 do -- a sample is plenty for an average
		local value: number = buffer.readu8(values, at)
		if value > 0 then
			total += value
			lit += 1
		end
	end
	local result: Masks = {
		size = saved:GetAttribute("Size") :: number,
		values = values,
		directions = directions,
		narrow = math.cos(math.sqrt(4 * math.pi / count) * 1.15),
		through = total / math.max(lit, 1) / 255,
	}
	allMasks[name] = result
	return result
end

-- Finds the group for a part, or starts one. Nothing here waits, so parts loading
-- at the same time can't start the same group twice. Each join needs one release.
local function join(name: string, masks: Masks, part: MeshPart): Group
	local turn: CFrame = part.CFrame.Rotation
	local x: Vector3, y: Vector3 = turn.XVector * TURN_STEPS, turn.YVector * TURN_STEPS
	local key: string = string.format(
		"%s %d %d %d %d %d %d",
		name,
		math.round(x.X),
		math.round(x.Y),
		math.round(x.Z),
		math.round(y.X),
		math.round(y.Y),
		math.round(y.Z)
	)
	local group: Group = groups[key]
		or { key = key, turn = turn, users = 0, masks = masks, image = nil, making = false, paintedFor = nil }
	groups[key] = group
	local at: number? = table.find(idle, group)
	if at then
		table.remove(idle, at)
	end
	group.users += 1
	return group
end

-- Stops other parts joining, so the image can follow the one part that has it
local function close(group: Group): ()
	if group.key then
		groups[group.key] = nil
		group.key = nil
	end
end

local function discard(group: Group): ()
	close(group)
	if group.image then
		group.image:Destroy()
		group.image = nil
	end
end

local function release(group: Group): ()
	group.users -= 1
	if group.users > 0 then
		return
	elseif group.key and group.image then
		table.insert(idle, group)
		if #idle > MOST_IDLE then
			discard(table.remove(idle, 1) :: Group)
		end
	else
		discard(group)
	end
end

-- The first user makes the image and the rest wait. If that fails, the next one tries.
local function imageFor(group: Group): EditableImage
	while group.making do
		task.wait()
	end
	if group.image then
		return group.image
	end
	group.making = true
	local size: Vector2 = Vector2.new(group.masks.size, group.masks.size)
	local ok: boolean, result: any = pcall(function(): EditableImage?
		return AssetService:CreateEditableImage({ Size = size })
	end)
	group.making = false -- even after an error, or the rest would wait for ever
	assert(ok, result)
	assert(result, "this device has no memory left for editable images")
	group.image = result
	return result
end

-- Mixes the masks baked nearest to the sun into the group's image
local function paint(group: Group, sun: Vector3): ()
	local image: EditableImage? = group.image
	if not image then
		return
	end
	local masks: Masks = group.masks
	local chosen: { Choice } = {}
	local size: number = masks.size * masks.size
	local total: number = 0
	for i, direction: Vector3 in masks.directions do
		local weight: number = direction:Dot(sun) - masks.narrow
		if weight > 0 then
			table.insert(chosen, { weight = weight * weight, start = (i - 1) * size })
			total += weight * weight
		end
	end
	if #chosen > BLENDED then
		table.sort(chosen, function(a: Choice, b: Choice): boolean
			return a.weight > b.weight
		end)
		total = 0
		for i = 1, BLENDED do
			total += chosen[i].weight
		end
	end
	local starts: { number }, weights: { number } = {}, {}
	for i = 1, BLENDED do
		local one: Choice? = chosen[i]
		starts[i] = if one then one.start else 0
		weights[i] = if one then one.weight / total else 0
	end
	local values: buffer = masks.values
	local pixels: buffer = scratch[size] or buffer.create(size * 4)
	scratch[size] = pixels
	local a: number, b: number, c: number, d: number, e: number, f: number = table.unpack(starts)
	local wa: number, wb: number, wc: number, wd: number, we: number, wf: number = table.unpack(weights)
	for i = 0, size - 1 do
		local value: number = buffer.readu8(values, a + i) * wa
			+ buffer.readu8(values, b + i) * wb
			+ buffer.readu8(values, c + i) * wc
			+ buffer.readu8(values, d + i) * wd
			+ buffer.readu8(values, e + i) * we
			+ buffer.readu8(values, f + i) * wf
		buffer.writeu32(pixels, i * 4, (value + 0.5) // 1 * 0x010101 + 0xFF000000)
	end
	image:WritePixelsBuffer(Vector2.zero, image.Size, pixels)
	group.paintedFor = sun
end

-- Surfaces made by scripts only take images, so existing textures are loaded as
-- one. A plain mesh texture ignores transparency, so solid does the same.
local function loadPicture(content: Content, solid: boolean): Content?
	if content.SourceType == Enum.ContentSourceType.None then
		return nil
	elseif content.SourceType == Enum.ContentSourceType.Object then
		return content
	end
	local key: string = (content.Uri or "") .. (if solid then " solid" else "")
	if not pictures[key] then
		local image: EditableImage? = AssetService:CreateEditableImageAsync(content)
		assert(image, "this device has no memory left for editable images")
		if solid then
			local pixels: buffer = image:ReadPixelsBuffer(Vector2.zero, image.Size)
			for at = 3, buffer.len(pixels) - 1, 4 do
				buffer.writeu8(pixels, at, 255)
			end
			image:WritePixelsBuffer(Vector2.zero, image.Size, pixels)
		end
		pictures[key] = pictures[key] or image
	end
	return Content.fromObject(pictures[key])
end

local function makeSurface(part: MeshPart, original: SurfaceAppearance?, mask: EditableImage): SurfaceAppearance
	local maps: { [string]: Content? } = { EmissiveMask = Content.fromObject(mask) }
	if original then
		maps.ColorMap = loadPicture(original.ColorMapContent, false)
		maps.NormalMap = loadPicture(original.NormalMapContent, false)
		maps.RoughnessMap = loadPicture(original.RoughnessMapContent, false)
		maps.MetalnessMap = loadPicture(original.MetalnessMapContent, false)
	else
		maps.ColorMap = loadPicture(part.TextureContent, true)
	end
	local plain: boolean = maps.ColorMap == nil
	if plain then
		local white: EditableImage? = blank()
		assert(white, "this device has no memory left for editable images")
		maps.ColorMap = Content.fromObject(white)
	end
	local surface: SurfaceAppearance = AssetService:CreateSurfaceAppearanceAsync(maps)
	surface.Name = "Translucency"
	if original then
		surface.Color = if plain then part.Color else original.Color
		surface.AlphaMode = original.AlphaMode
	elseif plain then
		surface.Color = part.Color
	end
	surface.EmissiveStrength = 0
	return surface
end

local function tintFor(part: MeshPart): Color3
	local chosen: unknown = part:GetAttribute("LightTint")
	if typeof(chosen) == "Color3" then
		return chosen
	end
	local hue: number, saturation: number = part.Color:ToHSV()
	return Color3.fromHSV(hue, math.min(saturation * 1.3, 1), 1)
end

local function remove(part: Instance): ()
	local entry: Entry? = entryOf[part]
	if not entry then
		return
	end
	entryOf[part] = nil
	local at: number? = table.find(entries, entry)
	if at then
		entries[at] = entries[#entries]
		entries[#entries] = nil
	end
	entry.surface:Destroy()
	release(entry.group)
	if entry.original and part.Parent then
		entry.original.Parent = part
	end
end

local function isOff(): boolean
	return player:GetAttribute(OFF_NAME) == true or script:GetAttribute(STOP_NAME) == true
end

local function add(part: Instance): ()
	local name: unknown = part:GetAttribute(MASK_NAME)
	if
		not part:IsA("MeshPart")
		or type(name) ~= "string"
		or entryOf[part]
		or loading[part]
		or not part:IsDescendantOf(Workspace)
		or isOff()
	then
		return
	end
	loading[part] = true
	local joined: Group? = nil
	local ok: boolean, problem: unknown = pcall(function(): ()
		local masks: Masks? = loadMasks(name)
		assert(masks, "its masks are missing; run BakeTranslucency again")
		local group: Group = join(name, masks, part)
		joined = group
		local image: EditableImage = imageFor(group)
		local original: SurfaceAppearance? = part:FindFirstChildOfClass("SurfaceAppearance")
		local surface: SurfaceAppearance = makeSurface(part, original, image)
		if not part:IsDescendantOf(Workspace) or not CollectionService:HasTag(part, TAG) or isOff() then
			surface:Destroy() -- it left, or the effect was switched off, while loading
			return
		end
		if original then
			original.Parent = nil
		end
		surface.Parent = part
		local ignore: RaycastParams = RaycastParams.new()
		ignore.FilterType = Enum.RaycastFilterType.Exclude
		ignore.FilterDescendantsInstances = { part }
		local strength: unknown = part:GetAttribute("LightStrength")
		local entry: Entry = {
			part = part,
			group = group,
			left = false,
			surface = surface,
			original = original,
			tint = tintFor(part),
			strength = if type(strength) == "number" then math.max(strength, 0) else 1,
			shown = 0,
			shownTint = nil,
			updated = os.clock(),
			blockedBy = ignore,
		}
		entryOf[part] = entry
		table.insert(entries, entry)
	end)
	loading[part] = nil
	if joined and not entryOf[part] then
		release(joined) -- it failed or wasn't needed; otherwise remove() does this later
	end
	if not ok then
		warnOnce(`{part.Name} won't glow: {problem}`)
	end
end

-- Gives a part that turned away from its group its own image. Running games can't
-- change the image on a surface, so this makes a new surface, and swaps it in only
-- once it is painted. Until then, or if it fails, the part keeps the old one.
local function leave(entry: Entry, sun: Vector3): ()
	entry.left = true
	local old: Group = entry.group
	local own: Group =
		{ key = nil, turn = old.turn, users = 1, masks = old.masks, image = nil, making = false, paintedFor = nil }
	local ok: boolean, problem: unknown = pcall(function(): ()
		local image: EditableImage = imageFor(own)
		paint(own, sun)
		local surface: SurfaceAppearance = makeSurface(entry.part, entry.original, image)
		if entryOf[entry.part] ~= entry then
			surface:Destroy() -- removed while this was loading, and remove() has tidied up the rest
			return
		end
		surface.Color = entry.surface.Color
		surface.EmissiveStrength = entry.surface.EmissiveStrength
		surface.EmissiveTint = entry.surface.EmissiveTint
		surface.Parent = entry.part
		entry.surface:Destroy()
		entry.surface = surface
		entry.group = own
		release(old)
	end)
	if entry.group ~= own then
		release(own)
	end
	if not ok then
		warnOnce(`{entry.part.Name} can't have its own glow image: {problem}`)
	end
end

local function hasTurned(part: MeshPart, group: Group): boolean
	local a: CFrame, b: CFrame = part.CFrame, group.turn
	local sum: number = a.XVector:Dot(b.XVector) + a.YVector:Dot(b.YVector) + a.ZVector:Dot(b.ZVector)
	return (sum - 1) / 2 < LEAVE_ANGLE -- the cosine of the angle between two rotations
end

-- How much sunlight reaches a point: 0 is blocked, 1 is clear
local function sunlightAt(point: Vector3, toSun: Vector3, blockedBy: RaycastParams): number
	local light: number = 1
	local left: number = SUN_DISTANCE
	for _ = 1, MOST_BLOCKERS do
		local hit: RaycastResult? = Workspace:Raycast(point, toSun * left, blockedBy)
		if not hit then
			return light
		end
		local thing: Instance = hit.Instance
		local other: Entry? = entryOf[thing]
		if other then
			light *= other.group.masks.through -- leaves in front of leaves still let some light by
		elseif thing:IsA("BasePart") and thing.CastShadow and thing.Transparency < 0.5 then
			return 0
		end
		point = hit.Position + toSun * 0.05
		left -= hit.Distance + 0.05
		if left <= 0 then
			return light
		end
	end
	return light
end

-- The middle and four points around it, so shadows slide across smoothly
local function sunlightOn(entry: Entry, toSun: Vector3): number
	local part: MeshPart = entry.part
	local side: Vector3 = toSun:Cross(if math.abs(toSun.Y) < 0.9 then Vector3.yAxis else Vector3.xAxis).Unit
	local up: Vector3 = side:Cross(toSun)
	local half: Vector3 = part.Size * 0.3
	local frame: CFrame = part.CFrame
	local function reach(direction: Vector3): Vector3
		local own: Vector3 = frame:VectorToObjectSpace(direction):Abs()
		return direction * own:Dot(half)
	end
	local sideways: Vector3, upwards: Vector3 = reach(side), reach(up)
	local middle: Vector3 = frame.Position
	local total: number = sunlightAt(middle, toSun, entry.blockedBy)
	total += sunlightAt(middle + sideways, toSun, entry.blockedBy)
	total += sunlightAt(middle - sideways, toSun, entry.blockedBy)
	total += sunlightAt(middle + upwards, toSun, entry.blockedBy)
	total += sunlightAt(middle - upwards, toSun, entry.blockedBy)
	return total / 5
end

local function step(): ()
	if #entries == 0 then
		return
	end
	local toSun: Vector3 = Lighting:GetSunDirection()
	local isDay: boolean = toSun.Y > 0
	local toLight: Vector3 = if isDay then toSun else Lighting:GetMoonDirection()
	local height: number = math.clamp(toLight.Y / 0.15, 0, 1) -- fades out at the horizon
	local power: number = height * math.clamp(Lighting.Brightness / 3, 0, 2) * (if isDay then 1 else MOONLIGHT)
	local noon: number = math.round(math.clamp(toLight.Y / 0.4, 0, 1) * GLOW_STEPS) / GLOW_STEPS
	local colour: Color3 = if isDay then SUNSET:Lerp(SUN_COLOUR, noon) else MOON_COLOUR
	local camera: Camera? = Workspace.CurrentCamera
	local eye: Vector3 = if camera then camera.CFrame.Position else Vector3.zero
	local now: number = os.clock()
	local leaver: Entry? = nil
	local leaverSun: Vector3 = Vector3.zero
	local stalest: Group? = nil
	local stalestSun: Vector3 = Vector3.zero
	local stalestMatch: number = REPAINT_ANGLE

	for _ = 1, math.ceil(#entries / FRAMES_PER_ROUND) do
		if nextEntry > #entries then
			nextEntry = 1
		end
		local entry: Entry = entries[nextEntry]
		nextEntry += 1
		local group: Group = entry.group
		local goal: number = 0
		if power > 0 then
			-- 1 when looking straight at the sun through the part, 0 with it behind you
			local away: Vector3 = entry.part.Position - eye
			local facing: number = if away.Magnitude > 0 then away.Unit:Dot(toLight) * 0.5 + 0.5 else 1
			local seen: number = FRONT_GLOW + (1 - FRONT_GLOW) * facing * facing * (3 - 2 * facing)
			goal = seen * power * entry.strength * FULL_GLOW * sunlightOn(entry, toLight)
		end
		if goal > 0.01 then
			local sun: Vector3 = entry.part.CFrame:VectorToObjectSpace(toLight)
			local aim: Vector3 = sun -- what the group should be painted for
			local turned: boolean = group.key ~= nil and hasTurned(entry.part, group)
			if group.users > 1 then
				aim = group.turn:VectorToObjectSpace(toLight)
				if turned and not entry.left and not leaver then
					leaver, leaverSun = entry, sun
				end
			elseif turned then
				close(group) -- nobody else uses the image, so it can simply follow this part
			end
			-- A part that is leaving must not make the group repaint for it
			local match: number = if group.paintedFor then group.paintedFor:Dot(if turned then aim else sun) else -2
			if match < stalestMatch then
				stalest, stalestSun, stalestMatch = group, aim, match
			end
		end
		if not group.paintedFor then
			goal = 0 -- stays dark until its first image is ready
		end
		entry.shown += (goal - entry.shown) * (1 - math.exp(-(now - entry.updated) * FADE_SPEED))
		entry.updated = now
		local strength: number = math.round(entry.shown * GLOW_STEPS) / GLOW_STEPS
		if entry.surface.EmissiveStrength ~= strength then
			entry.surface.EmissiveStrength = strength
		end
		local tint: Color3 = Color3.new(entry.tint.R * colour.R, entry.tint.G * colour.G, entry.tint.B * colour.B)
		if strength > 0 and entry.shownTint ~= tint then
			entry.surface.EmissiveTint = tint
			entry.shownTint = tint
		end
	end
	-- Roblox shows one changed image per frame, so there's no use painting more
	if leaver then
		task.spawn(leave, leaver, leaverSun)
	elseif stalest then
		paint(stalest, stalestSun)
	end
end

local function addAll(): ()
	for _, part: Instance in CollectionService:GetTagged(TAG) do
		task.spawn(add, part)
	end
end

-- Parts come and go as the map streams in and out
CollectionService:GetInstanceAddedSignal(TAG):Connect(add)
CollectionService:GetInstanceRemovedSignal(TAG):Connect(remove)
local function switch(): ()
	if isOff() then
		while #entries > 0 do
			remove(entries[#entries].part)
		end
		if script:GetAttribute(STOP_NAME) == true then -- it won't be back
			for _, group: Group in idle do
				discard(group)
			end
			table.clear(idle)
		end
	else
		addAll()
	end
end
player:GetAttributeChangedSignal(OFF_NAME):Connect(switch)
script:GetAttributeChangedSignal(STOP_NAME):Connect(switch)
RunService.PreRender:Connect(step)
addAll()
