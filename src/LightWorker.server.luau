--!strict
-- BounceLight copies this into each Actor to start a tracing thread
local actor: Actor = assert(script:GetActor(), "LightWorker must be inside an Actor")
local run: Instance = assert(actor.Parent)
local package: Instance = assert(run.Parent)
local load: any = require -- the checker can't follow a path that is only known at run time

load(package:WaitForChild("Worker"))(actor, run:WaitForChild("Results") :: BindableEvent)
