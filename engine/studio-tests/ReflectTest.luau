--!strict
-- Checks the Luau reflection kernels against the C++. Give it the file that
-- compare_reflect.exe writes, as a buffer. Returns one line per case.
local ServerStorage = game:GetService("ServerStorage")

return function(cases: buffer): string
	local Reflect = require(ServerStorage:FindFirstChild("Generated", true):FindFirstChild("Reflect") :: ModuleScript) :: any
	local at: number = 4
	local lines: { string } = {}
	for case = 1, buffer.readi32(cases, 0) do
		local width: number, height: number = buffer.readi32(cases, at), buffer.readi32(cases, at + 4)
		at += 8
		local numbers: { number } = {}
		for i = 1, 12 do
			numbers[i] = buffer.readf32(cases, at)
			at += 4
		end
		local size: number = width * height
		local before: buffer, after: buffer, pixels: buffer =
			buffer.create(size * 20), buffer.create(size * 20), buffer.create(size * 4)
		buffer.copy(before, 0, cases, at, size * 20)
		at += size * 20
		local eye: vector = vector.create(numbers[4], numbers[5], numbers[6])
		Reflect.reproject(
			before,
			after,
			width,
			height,
			0,
			height,
			vector.create(numbers[1], numbers[2], numbers[3]),
			eye,
			vector.create(numbers[7], numbers[8], numbers[9]),
			numbers[10]
		)
		local apart: number = 0
		for i = 0, size * 5 - 1 do
			local want: number = buffer.readf32(cases, at + i * 4)
			apart = math.max(apart, math.abs(buffer.readf32(after, i * 4) - want) / math.max(math.abs(want), 1))
		end
		buffer.copy(after, 0, cases, at, size * 20) -- so that a mistake above doesn't count twice
		at += size * 20
		Reflect.paint(after, pixels, width, height, 0, height, eye, numbers[11], numbers[12])
		local wrong: number = 0
		for i = 0, size * 4 - 1 do
			wrong += if buffer.readu8(pixels, i) ~= buffer.readu8(cases, at + i) then 1 else 0
		end
		at += size * 4
		table.insert(lines, string.format("case %d, %d x %d: at most %.1e apart, %d wrong bytes", case, width, height, apart, wrong))
	end
	return table.concat(lines, "\n")
end
