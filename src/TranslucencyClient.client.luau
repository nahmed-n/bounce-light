--!strict
-- Runs on each player's device. Gives every baked "Translucent" part a glow
-- mask, and brightens it when the sun is behind it and nothing is in the way.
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
local FRONT_GLOW: number = 0.15 -- share left when the sun is behind the camera
local MOONLIGHT: number = 0.12
local SUN_COLOUR: Color3 = Color3.fromRGB(255, 240, 214)
local SUNSET: Color3 = Color3.fromRGB(255, 150, 95)
local MOON_COLOUR: Color3 = Color3.fromRGB(150, 175, 255)

type Entry = {
	part: MeshPart,
	surface: SurfaceAppearance,
	original: SurfaceAppearance?, -- put back when the part stops glowing
	tint: Color3,
	strength: number,
	through: number, -- share of light that gets out the other side, on average
	shown: number,
	updated: number,
	blockedBy: RaycastParams,
}

local entries: { Entry } = {}
local entryOf: { [Instance]: Entry } = {}
local loading: { [Instance]: boolean } = {}
local masks: { [string]: EditableImage } = {}
local averages: { [string]: number } = {} -- of each mask, 0 to 1
local pictures: { [string]: EditableImage } = {}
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

-- One image per mask, however many parts use it
local function loadMask(name: string): EditableImage?
	if masks[name] then
		return masks[name]
	end
	local saved: Instance? = folder:WaitForChild(name, 10)
	if not saved or not saved:IsA("StringValue") then
		return nil
	end
	local packed: buffer = EncodingService:Base64Decode(buffer.fromstring(saved.Value))
	local values: buffer = EncodingService:DecompressBuffer(packed, Enum.CompressionAlgorithm.Zstd)
	local size: number = saved:GetAttribute("Size") :: number
	local pixels: buffer = buffer.create(size * size * 4)
	local total: number = 0
	for i = 0, size * size - 1 do
		local value: number = buffer.readu8(values, i)
		total += value
		buffer.writeu32(pixels, i * 4, value * 0x010101 + 0xFF000000)
	end
	averages[name] = total / (size * size * 255)
	if masks[name] then
		return masks[name] -- another part loaded it while this one waited
	end
	local image: EditableImage? = AssetService:CreateEditableImage({ Size = Vector2.new(size, size) })
	if image then
		image:WritePixelsBuffer(Vector2.zero, image.Size, pixels)
		masks[name] = image
	end
	return image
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
	local ok: boolean, problem: unknown = pcall(function(): ()
		local mask: EditableImage? = loadMask(name)
		assert(mask, "its mask is missing, or this device has no memory left for editable images")
		local original: SurfaceAppearance? = part:FindFirstChildOfClass("SurfaceAppearance")
		local surface: SurfaceAppearance = makeSurface(part, original, mask)
		if not part:IsDescendantOf(Workspace) or isOff() then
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
			surface = surface,
			original = original,
			tint = tintFor(part),
			strength = if type(strength) == "number" then math.max(strength, 0) else 1,
			through = averages[name] or 0.5,
			shown = 0,
			updated = os.clock(),
			blockedBy = ignore,
		}
		entryOf[part] = entry
		table.insert(entries, entry)
	end)
	loading[part] = nil
	if not ok then
		warnOnce(`{part.Name} won't glow: {problem}`)
	end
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
			light *= other.through -- leaves in front of leaves still let some light by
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
	local colour: Color3 = if isDay then SUNSET:Lerp(SUN_COLOUR, math.clamp(toLight.Y / 0.4, 0, 1)) else MOON_COLOUR
	local camera: Camera? = Workspace.CurrentCamera
	local eye: Vector3 = if camera then camera.CFrame.Position else Vector3.zero
	local now: number = os.clock()

	for _ = 1, math.ceil(#entries / FRAMES_PER_ROUND) do
		if nextEntry > #entries then
			nextEntry = 1
		end
		local entry: Entry = entries[nextEntry]
		nextEntry += 1
		local goal: number = 0
		if power > 0 then
			-- 1 when looking straight at the sun through the part, 0 with it behind you
			local away: Vector3 = entry.part.Position - eye
			local facing: number = if away.Magnitude > 0 then away.Unit:Dot(toLight) * 0.5 + 0.5 else 1
			local seen: number = FRONT_GLOW + (1 - FRONT_GLOW) * facing * facing * (3 - 2 * facing)
			goal = seen * power * entry.strength * FULL_GLOW * sunlightOn(entry, toLight)
		end
		entry.shown += (goal - entry.shown) * (1 - math.exp(-(now - entry.updated) * FADE_SPEED))
		entry.updated = now
		if math.abs(entry.surface.EmissiveStrength - entry.shown) > 0.004 then
			entry.surface.EmissiveStrength = entry.shown
			entry.surface.EmissiveTint =
				Color3.new(entry.tint.R * colour.R, entry.tint.G * colour.G, entry.tint.B * colour.B)
		end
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
	else
		addAll()
	end
end
player:GetAttributeChangedSignal(OFF_NAME):Connect(switch)
script:GetAttributeChangedSignal(STOP_NAME):Connect(switch)
RunService.PreRender:Connect(step)
addAll()
