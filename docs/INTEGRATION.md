# Adding BounceLight to your game

You keep the lighting you have. Roblox still draws the sun, shadows and sky from your `Lighting` settings, and BounceLight adds bounced light on top. You don't replace or rewrite anything.

```mermaid
flowchart LR
  A[Your map] --> B[BounceLight on the server]
  L[Your Lighting settings] --> B
  L --> R[Roblox draws sun, sky and shadows]
  B --> P[Soft PointLights]
  R --> S[What players see]
  P --> S
```

**Pick your starting point**

| Your game | Go to |
|---|---|
| Uses Roblox's normal lighting | [Basic setup](#basic-setup) |
| Has a day and night cycle | [Day and night](#day-and-night) |
| Has its own sun or sky system | [Your own sky](#your-own-sky) |
| Has a big map, such as a city | [Big maps](#big-maps) |
| Loads different maps or rounds | [Maps that change](#maps-that-change) |
| Has doors, shutters or walls that break | [Doors and other moving parts](#doors-and-other-moving-parts) |
| Wants leaves, candles or ears to glow against the sun | [Light through thin objects](TRANSLUCENCY.md) |
| Has its own lighting code and only needs the ray tracer | [Using the ray tracer directly](#using-the-ray-tracer-directly) |

Every example here was run in Studio before it was added.

## Basic setup

### 1. Add the package

Download [`BounceLight.rbxm`](../BounceLight.rbxm) and drag it into `ServerScriptService` in Studio.

### 2. Tidy your map

- Put your map in one folder or model, such as `workspace.Map`. This stops BounceLight tracing things that aren't scenery.
- Make sure scenery is **anchored**. Unanchored parts are skipped.
- Tag anything it should ignore with `BounceLightIgnore`, such as a player's props. Tagging a model or folder covers everything inside.
- Tag doors and other parts that move now and then with [`BounceLightMoving`](#doors-and-other-moving-parts).

### 3. Bake your meshes

Skip this if your map is only plain parts. With the game stopped, run this in Studio's command bar:

```lua
require(game.ServerScriptService.BounceLight.BakeMeshes)(workspace.Map)
```

This saves your meshes' real shapes in `ServerStorage`. Without it, each mesh is traced as a box. Run it again when you add **new** meshes. Moving, resizing or recolouring them needs nothing.

### 4. Start it

Add a `Script` to `ServerScriptService`:

```lua
local ServerScriptService = game:GetService("ServerScriptService")
local BounceLight = require(ServerScriptService.BounceLight)

local run = BounceLight.start({ Map = workspace.Map })
print(`{run.Stats.Lights} lights, ready in {run.Stats.SetupSeconds} seconds`)
```

Press Play. The Output window shows how many lights were placed. BounceLight must run on the server, so use a `Script`, not a `LocalScript`.

### 5. Check it's working

The effect is easiest to see at night near neon, in shade beside sunny ground, or beside a brightly coloured wall. In open sun it is subtle.

## Settings that affect the look

BounceLight reads these from `Lighting`, so changing them changes the bounced light:

| Lighting property | What it does to bounced light |
|---|---|
| `ClockTime`, `GeographicLatitude` | Move the sun and moon |
| `Brightness` | Makes sunlight bounce more or less strongly |
| `OutdoorAmbient` | Sets the colour of light from the sky |

`Ambient` isn't read, but it affects how much you notice the result. If your game already uses a high `Ambient` to brighten shade, **try lowering it**, because BounceLight now does part of that job.

Then adjust BounceLight itself:

| If the light is... | Change |
|---|---|
| Too strong or washed out | `Strength = 0.6` |
| Too weak | `Strength = 1.5` |
| Rooms got darker after an update | `FullBounces` is now on by default, which is more accurate. `FullBounces = false` brings back the old look |
| Rooms are too bright deep inside | Check that `FullBounces` isn't set to `false`. A closed room still isn't black, because these lights shine through walls |
| Patchy, with visible spots | A smaller `Spacing`, or more `Height`. Rooms with neon show this most |
| Coming through walls or floors | A smaller `Spacing`, which also shortens each light's reach |
| Too costly on weak devices | A smaller `MaxLights`, or light only part of the map with `Low` and `High` |

## Day and night

If a **server** script already changes `Lighting.ClockTime`, there's nothing to do: BounceLight checks the sky every 1.5 seconds and follows it.

If you don't have a cycle yet, this `Script` adds a simple one:

```lua
local Lighting = game:GetService("Lighting")

local MINUTES_PER_DAY = 12

while true do
	local step = task.wait(0.5)
	Lighting.ClockTime = (Lighting.ClockTime + step * 24 / (MINUTES_PER_DAY * 60)) % 24
end
```

> **Watch out:** if your cycle runs in a `LocalScript`, the server's clock never moves, so the bounced light won't change. Set `Lighting.ClockTime` on the server too, even if only once a second.

## Your own sky

If your game fakes its sun, or is set in space or underground, pass a function that describes the light. BounceLight calls it regularly and updates when the answer changes.

```lua
local ServerScriptService = game:GetService("ServerScriptService")
local BounceLight = require(ServerScriptService.BounceLight)

-- A purple world with a low, orange sun and very bright neon
local function mySky()
	return {
		toLight = Vector3.new(1, 0.4, 0).Unit, -- points towards your sun
		light = Color3.fromRGB(255, 150, 80), -- the sun's colour
		strength = 0.45, -- 0.45 is a normal sunny day, 0 is no sun
		fill = Color3.fromRGB(120, 60, 180), -- the sky's colour
		fillStrength = 0.3, -- 0.15 is daytime, 0.4 is night
		glow = 3, -- how strongly neon lights things: 0.3 by day, 2.5 at night
	}
end

BounceLight.start({ Map = workspace.Map, Sky = mySky })
```

`strength`, `fillStrength` and `glow` have no units. Start from the values in the comments and adjust by eye.

## Big maps

The default limit of 200 lights suits maps up to about 340 studs across. On anything much bigger they end up too far apart to blend, so raise the limit:

```lua
local run = BounceLight.start({ Map = workspace.Map, Spacing = 40, MaxLights = 5000 })
```

With more than 200 lights, the 200 nearest players go first, both at the start and when the sun or a door moves. The rest follow in the background, so:

- **`start` returns early**, once those first lights are on. `run.Stats.Waiting` says how many places are still to be looked at, and `run.Stats.Lights` grows until it reaches 0. `run.Stats.FinishSeconds` stays at 0 until every light is done.
- **Far lights may lag behind the sun** for a few seconds. When the sky stops changing, every light ends up where it would have been anyway.
- **Before anyone has joined**, it starts around your `SpawnLocation`s.

To choose the places yourself, for a cutscene or a race that is about to start, pass a function:

```lua
BounceLight.start({
	Map = workspace.Map,
	Spacing = 40,
	MaxLights = 5000,
	Focus = function()
		return { workspace.StartLine.Position }
	end,
})
```

In a 2,048-stud city with 2,480 lights, the first were on in under 5 seconds. [The timings](PERFORMANCE.md#a-big-map) are in the performance notes.

## Maps that change

BounceLight reads the map once, when it starts. When you load a new map, stop the old run and start another:

```lua
local ServerScriptService = game:GetService("ServerScriptService")
local BounceLight = require(ServerScriptService.BounceLight)

local current = nil

-- Call this each time a new map has finished loading
local function lightMap(map)
	if current then
		current:Stop() -- removes the old lights and threads
	end
	current = BounceLight.start({ Map = map })
end
```

Setup takes well under a second for small maps and a few seconds for large, detailed ones. `start` waits until it's ready, so use `task.spawn` if your game shouldn't wait. Always call `Stop` when you're finished: deleting the script that started it leaves the lights behind.

## Doors and other moving parts

Give the part, or the model it is in, the tag `BounceLightMoving`. It must be inside `Map`. There is nothing else to do:

```lua
door:AddTag("BounceLightMoving")
```

The light follows when a tagged part moves, turns, resizes, changes colour or material, fades out, appears or is destroyed. It needn't be anchored. In our tests the light caught up in 0.1 to 0.4 seconds, and the server kept to 60 FPS.

- **Tag it before the game starts if you can.** You can also tag a part later, which takes a little longer the first time.
- **For a mesh, [bake](#3-bake-your-meshes) after tagging it.** Otherwise it is traced as a box.
- **Move it on the server.** A door that a `LocalScript` moves stays where it was, as far as the light knows.
- **Tag things that move now and then**, not ones that never stop. While something moves, the light is worked out again and again.
- **Keep it to a few.** Tagged parts are checked ten times a second.
- **Lights don't move.** They are placed when it starts, as if tagged parts weren't there. One that a part moves over goes dark until the part moves away.

## A quality setting for players

Players on weak devices can switch the lights off just for themselves:

```lua
-- A LocalScript in StarterPlayerScripts
local function setBounceLight(enabled)
	for _, holder in workspace.Terrain:GetChildren() do
		if holder.Name == "BounceLight" then
			holder.PointLight.Enabled = enabled
		end
	end
end

setBounceLight(false) -- for example, from a button in your settings menu
```

This affects lights that exist when it runs. If your maps change, run it again after each one loads.

## Using the ray tracer directly

If you have your own lighting system, you can use only the ray tracer. This example checks whether a point is in sunlight:

```lua
local Lighting = game:GetService("Lighting")
local ServerScriptService = game:GetService("ServerScriptService")

local package = ServerScriptService.BounceLight
local RayTracer = require(package.RayTracer)
local SceneGeometry = require(package.SceneGeometry)

-- Read the map once. rest() lets a frame through every 8 ms while a big map loads.
-- When a step can't be split, it's told how many seconds that will take.
local started = os.clock()
local function rest(nextStep)
	if os.clock() - started + (nextStep or 0) > 0.008 then
		task.wait()
		started = os.clock()
	end
end
local geometry = SceneGeometry.collect(workspace.Map, 1, rest)
local scene = RayTracer.build(geometry.corners, geometry.triangleCount, rest)

-- True if nothing on the map blocks the sun at this point
local function isInSun(point)
	local sun = Lighting:GetSunDirection()
	if sun.Y <= 0 then
		return false
	end
	local _, blocker = RayTracer.trace(scene, point.X, point.Y, point.Z, sun.X, sun.Y, sun.Z, 1000, true)
	return blocker < 0
end
```

| Function | What it gives you |
|---|---|
| `SceneGeometry.collect(map, minPartSize, rest)` | The map's triangles, and each surface's colour (`surfaces` is a buffer: red, green, blue and glow, 16 bytes each) |
| `RayTracer.build(corners, triangleCount, rest)` | A scene that's ready to trace |
| `RayTracer.trace(scene, x, y, z, dx, dy, dz, maxDistance, anyHit)` | The distance and triangle hit, or `math.huge` and `-1` for a miss |
| `RayTracer.normal(scene, triangle)` | Which way that triangle faces |
| `RayTracer.sourceTriangle(scene, triangle)` | The triangle's number in the input, for looking up its colour |

For `trace`, use `anyHit = true` for shadows, which only need a yes or no. The direction should have a length of 1 if you want the distance in studs.

**When to use Roblox's own `workspace:Raycast` instead:** for most gameplay. It sees moving parts and Terrain, and needs no setup. This tracer is for lighting that needs thousands of rays against visible mesh shapes that never move.

## Before you publish

- [ ] The Output window shows no `[BounceLight]` warnings you haven't dealt with.
- [ ] You've looked at the map at noon, dusk and midnight.
- [ ] You've tried it on a phone, or in Studio's Device Simulator at a low graphics quality.
- [ ] You've baked again since adding any new meshes.
- [ ] Large maps still load smoothly for the first player to join.

## Problems and fixes

| What you see | Why | Fix |
|---|---|---|
| "found no anchored, visible parts to trace" | The map is empty, unanchored or not loaded yet | Check `Map`, anchor your scenery, and start after the map loads |
| "meshes are traced as boxes" | They haven't been baked | Run `BakeMeshes` |
| "Lights are ... studs apart, too far to blend" | The area is too big for the number of lights | Raise `MaxLights`, as in [Big maps](#big-maps), or use `Low` and `High` |
| "stays a box" while baking | You don't own that mesh, or it's empty or too detailed | Use a mesh you own, or leave it as a box |
| Lights don't change with the time of day | The clock only changes on players' devices | Change `Lighting.ClockTime` on the server |
| No difference at all | You may be in open sun, or a `LocalScript` started it | Look at night near neon, and use a `Script` |
| The ground doesn't bounce light | It's Terrain, which isn't traced | Use parts where it matters most |

## Removing it

Delete your start script, `ServerScriptService.BounceLight` and `ServerStorage.BounceLightBake`. BounceLight never changes your `Lighting` settings or your map, so nothing needs undoing.
