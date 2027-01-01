--!strict
--!native
--!optimize 2
-- Made by kernelc from reflect.h. Change the C++, not this file.
-- The picture side of reflections: keeps what earlier frames traced as the camera
-- moves, and turns it into pixels. The rays are Roblox's own, cast from Luau.
-- Everything is measured in texels from the corner of the mirror: x along a row,
-- y down the rows, and z out of the front.
local FAR_AWAY: number = 100000

local Reflect = {}

-- The same picture from a new place. What a mirror shows seems to lie behind it, so
-- this finds where the thing now seen through each texel was seen before.
-- view is the way the camera faces, and cone the cosine of how far to the side it sees.
-- C++: reflect.h:19
function Reflect.reproject(
	before: buffer,
	after: buffer,
	width: number,
	height: number,
	fromRow: number,
	toRow: number,
	eyeBefore: vector,
	eye: vector,
	view: vector,
	cone: number
): ()
	for y = fromRow, toRow - 1 do
		for x = 0, width - 1 do
			local here: number = y * width + x
			local spot: vector = vector.create(x + 0.5, y + 0.5, 0)
			local away: vector = spot - eye
			local distance: number = math.sqrt(vector.dot(away, away))
			if vector.dot(away, view) < cone * distance then
				local at: number = here * 20
				local value: vector = vector.create(0, 0, 0)
				buffer.writef32(after, at, value.x)
				buffer.writef32(after, at + 4, value.y)
				buffer.writef32(after, at + 8, value.z)
				buffer.writef32(after, at + 12, FAR_AWAY)
				buffer.writef32(after, at + 16, -1)
				continue
			end
			local direction: vector = away * (1 / distance)
			local depth: number = buffer.readf32(before, here * 20 + 12)
			local was: vector = spot
			local known: boolean = true
			for turn = 0, 1 do
				local behind: vector = spot + direction * depth
				was = eyeBefore + (behind - eyeBefore) * (eyeBefore.z / (eyeBefore.z - behind.z))
				local column: number = math.floor(was.x)
				local row: number = math.floor(was.y)
				known = column >= 0 and column < width and row >= 0 and row < height
				if known then
					depth = buffer.readf32(before, (row * width + column) * 20 + 12)
				end
			end
			local light: vector = vector.create(0, 0, 0)
			local total: number = 0
			local age: number = 0
			if known then
				local left: number = math.floor(was.x - 0.5)
				local top: number = math.floor(was.y - 0.5)
				local across: number = was.x - 0.5 - left
				local down: number = was.y - 0.5 - top
				for j = 0, 1 do
					for i = 0, 1 do
						local column: number = left + i
						local row: number = top + j
						if column >= 0 and column < width and row >= 0 and row < height then
							local from: number = row * width + column
							local share: number = (if i == 0 then 1 - across else across) * (if j == 0 then 1 - down else down)
							if buffer.readf32(before, from * 20 + 16) > 0 and share > 0.001 then
								local at_2: number = from * 20
								light = light + vector.create(buffer.readf32(before, at_2), buffer.readf32(before, at_2 + 4), buffer.readf32(before, at_2 + 8)) * share
								age = age + buffer.readf32(before, from * 20 + 16) * share
								total = total + share
							end
						end
					end
				end
			end
			if total > 0.25 then
				local at_3: number = here * 20
				local value_2: vector = light * (1 / total)
				local value_3: number = age / total
				buffer.writef32(after, at_3, value_2.x)
				buffer.writef32(after, at_3 + 4, value_2.y)
				buffer.writef32(after, at_3 + 8, value_2.z)
				buffer.writef32(after, at_3 + 12, depth)
				buffer.writef32(after, at_3 + 16, value_3)
			else
				local at_4: number = here * 20
				local value_4: vector = vector.create(0, 0, 0)
				buffer.writef32(after, at_4, value_4.x)
				buffer.writef32(after, at_4 + 4, value_4.y)
				buffer.writef32(after, at_4 + 8, value_4.z)
				buffer.writef32(after, at_4 + 12, depth)
				buffer.writef32(after, at_4 + 16, 0)
			end
		end
	end
end

-- Turns some rows into pixels: red, green, blue and alpha, a byte each. Smooths each
-- texel with the four beside it, and reflects more at a glancing angle, as real surfaces
-- do. base is how much is reflected looking straight down.
-- C++: reflect.h:86
function Reflect.paint(
	texels: buffer,
	pixels: buffer,
	width: number,
	height: number,
	fromRow: number,
	toRow: number,
	eye: vector,
	strength: number,
	base: number
): ()
	for y = fromRow, toRow - 1 do
		for x = 0, width - 1 do
			local here: number = y * width + x
			local age: number = buffer.readf32(texels, here * 20 + 16)
			local total: number = if age > 0 then math.min(age, 4) * 2 else 0
			local at: number = here * 20
			local light: vector = vector.create(buffer.readf32(texels, at), buffer.readf32(texels, at + 4), buffer.readf32(texels, at + 8)) * total
			if x > 0 then
				local next: number = buffer.readf32(texels, (here - 1) * 20 + 16)
				if next > 0 then
					local at_2: number = (here - 1) * 20
					light = light + vector.create(buffer.readf32(texels, at_2), buffer.readf32(texels, at_2 + 4), buffer.readf32(texels, at_2 + 8)) * math.min(next, 4)
					total = total + math.min(next, 4)
				end
			end
			if x + 1 < width then
				local next: number = buffer.readf32(texels, (here + 1) * 20 + 16)
				if next > 0 then
					local at_3: number = (here + 1) * 20
					light = light + vector.create(buffer.readf32(texels, at_3), buffer.readf32(texels, at_3 + 4), buffer.readf32(texels, at_3 + 8)) * math.min(next, 4)
					total = total + math.min(next, 4)
				end
			end
			if y > 0 then
				local next: number = buffer.readf32(texels, (here - width) * 20 + 16)
				if next > 0 then
					local at_4: number = (here - width) * 20
					light = light + vector.create(buffer.readf32(texels, at_4), buffer.readf32(texels, at_4 + 4), buffer.readf32(texels, at_4 + 8)) * math.min(next, 4)
					total = total + math.min(next, 4)
				end
			end
			if y + 1 < height then
				local next: number = buffer.readf32(texels, (here + width) * 20 + 16)
				if next > 0 then
					local at_5: number = (here + width) * 20
					light = light + vector.create(buffer.readf32(texels, at_5), buffer.readf32(texels, at_5 + 4), buffer.readf32(texels, at_5 + 8)) * math.min(next, 4)
					total = total + math.min(next, 4)
				end
			end
			if total > 0 then
				light = light * (1 / total)
				local away: vector = vector.create(x + 0.5, y + 0.5, 0) - eye
				local glance: number = 1 - eye.z / math.sqrt(vector.dot(away, away))
				local squared: number = glance * glance
				local shown: number = strength * (base + (1 - base) * squared * squared * glance)
				local alpha: number = math.floor(math.min(shown, 1) * 255 + 0.5)
				local a: number = math.sqrt(math.max(math.min(light.x, 1), 0))
				local b: number = math.sqrt(a)
				local red: number = math.floor(
					math.max(math.min(0.5851224 * a + 0.78314036 * b - 0.36826274 * math.sqrt(b), 1), 0) * 255 + 0.5
				)
				local a_2: number = math.sqrt(math.max(math.min(light.y, 1), 0))
				local b_2: number = math.sqrt(a_2)
				local green: number = math.floor(
					math.max(math.min(0.5851224 * a_2 + 0.78314036 * b_2 - 0.36826274 * math.sqrt(b_2), 1), 0) * 255 + 0.5
				)
				local a_3: number = math.sqrt(math.max(math.min(light.z, 1), 0))
				local b_3: number = math.sqrt(a_3)
				local blue: number = math.floor(
					math.max(math.min(0.5851224 * a_3 + 0.78314036 * b_3 - 0.36826274 * math.sqrt(b_3), 1), 0) * 255 + 0.5
				)
				local top: number = if alpha < 128 then alpha else alpha - 256
				buffer.writei32(pixels, here * 4, top * 16777216 + blue * 65536 + green * 256 + red)
			else
				buffer.writei32(pixels, here * 4, 0)
			end
		end
	end
end

return Reflect
