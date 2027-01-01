--!strict
-- One thread of ReflectionClient, which makes a few copies of this inside Actors
local actor: Actor = script:GetActor() :: Actor
local folder: Instance = (actor.Parent :: Instance)
local ReflectionTracer = require(folder:WaitForChild("ReflectionTracer"))
local results: BindableEvent = actor:WaitForChild("Results") :: BindableEvent

local bounce: ReflectionTracer.Bounce? = nil
local ignore: RaycastParams = RaycastParams.new()
ignore.FilterType = Enum.RaycastFilterType.Exclude

actor:BindToMessage("Ignore", function(things: { Instance }): ()
	ignore.FilterDescendantsInstances = things
end)

actor:BindToMessage("Bounce", function(sent: ReflectionTracer.Bounce?): ()
	bounce = sent
end)

actor:BindToMessageParallel(
	"Trace",
	function(turn: number, frame: ReflectionTracer.Frame, before: buffer, fromRow: number, toRow: number): ()
		local result: ReflectionTracer.Result = ReflectionTracer.run(frame, before, bounce, ignore, fromRow, toRow)
		task.synchronize()
		results:Fire(turn, fromRow, result)
	end
)

actor:SetAttribute("Ready", true)
