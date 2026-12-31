# Light through thin objects

In real life, light shines through a leaf, a candle or an ear when the sun is behind it. Roblox doesn't do this. BounceLight can add it to meshes you choose.

![Moving round a candle, leaf and statue, with Roblox lighting alone and with the glow](glow-orbit.gif)

Both sides are the same meshes, camera path and lighting settings, recorded in Studio.

> **Early version.** Tested in Studio on one PC. Not yet tested on phones, live servers or with several players.

## Will it work for your mesh?

| Your mesh | Works? |
|---|---|
| A `MeshPart` with proper texture coordinates | Yes |
| Has a texture or its own `SurfaceAppearance` | Yes, it keeps its look. You or the game's owner must own the textures |
| Moves or turns | Yes |
| Uses a material such as `Wood` or `Slate` | It glows, but **loses the material's pattern**. Use `SmoothPlastic` or a texture |
| A plain block, ball, wedge or union | No |
| Has holes, or overlapping or missing texture coordinates | No, the baker refuses it and says why |
| A character that bends | Not supported |

## Setting it up

### 1. Turn on one setting

In Studio, open **Experience Settings > Security** and turn on **Allow Mesh / Image APIs**. Roblox keeps it off by default and asks you to review its [Terms of Use](https://en.help.roblox.com/hc/en-us/articles/115004647846-Roblox-Terms-of-Use#creators-restrictions-on-use) first. **Nothing glows without it.** Bounced light doesn't need it.

### 2. Add the package

Download [`BounceLight.rbxm`](../BounceLight.rbxm) and drag it into `ServerScriptService`.

### 3. Tag your meshes

Give each `MeshPart` the tag `Translucent`. You can also set these attributes on it:

| Attribute | Default | What it does |
|---|---|---|
| `LightDepth` | 1 | How many studs light travels inside before most of it is gone. **Set this one**, because it depends on the size of your mesh |
| `LightTint` | Made from the part's colour | A `Color3` for the light coming through |
| `LightStrength` | 1 | 0.5 is half as bright |
| `MaskSize` | 64 | Pixels along each side of the masks, 16 to 128. Higher keeps more detail and takes up to four times the space |

For `LightDepth`, start with about a third of how thick the object is. The tests used 0.8 for a candle about 2 studs wide, and 0.1 for a thin leaf.

### 4. Bake

With the game stopped, run this in Studio's command bar:

```lua
require(game.ServerScriptService.BounceLight.BakeTranslucency)(workspace)
```

It takes about 2 seconds a mesh, and saves the result in `ReplicatedStorage`. Copies the same size share one bake. Run it again if you resize a mesh, or change its `LightDepth` or `MaskSize`.

Check the Output window. Any mesh it refused is listed there with the reason.

### 5. Start it

Add a `Script` to `ServerScriptService`:

```lua
local ServerScriptService = game:GetService("ServerScriptService")
local BounceLight = require(ServerScriptService.BounceLight)

BounceLight.startTranslucency()
```

This works with or without `BounceLight.start`. It returns a function that switches the effect off for everyone.

### 6. Check it's working

Press Play, set `Lighting.ClockTime` to about 16.5, and look at the mesh with the sun behind it. It should go dark when something solid blocks the sun.

## Switching it off for one player

Run this in a `LocalScript`, for example from a settings menu:

```lua
game:GetService("Players").LocalPlayer:SetAttribute("TranslucencyOff", true)
```

Set it to `nil` to switch it back on.

## What it costs

100 glowing objects on a laptop with an NVIDIA RTX 2000 Ada:

| | Off | On |
|---|---|---|
| Graphics time, sun still | 3.60 ms | 3.12 ms: no measurable increase |
| Graphics time, sun moving | 3.84 ms | 4.26 ms |
| Draw calls | 7 | 80 |
| Memory | | About 5 MB more, if copies share images |

It stayed at 60 FPS. **Draw calls are the thing to watch**, because each glowing object is drawn on its own. On phones, start with a few objects and test. The [phone test](../phone-test/README.md) measures this for you.

**Turn copies the same way where you can.** Copies of a mesh that face the same way share one glow image, so 100 objects can need as few as 3 images. A copy that turns away gets its own. 100 objects that all faced different ways added up to about 95 MB while the camera moved, so keep those numbers low on phones.

> **Update if you downloaded this before 31 December 2026.** The first version kept using more memory as the camera moved: 274 MB in a minute with 100 objects. In the same test, this version added 3 MB and then stopped. Replace the package in your game; you don't need to bake again.

Each different mesh adds roughly 80 to 130 KB to your place, which players download when they join.

## How accurate is it?

It was compared with a simulation of light scattering inside each object. **Match** is how well the pattern of bright and dark agrees: 1 is perfect, 0 is no better than chance.

| | Candle | Leaf | Statue |
|---|---|---|---|
| Match | 0.73 | 0.90 | 0.65 |
| Average error | 34% | 19% | 42% |

It gets the look right, but not exact brightness. Thick, complicated shapes are the least accurate. It also leaves out light bending at the surface, light from the sky, and glow from nearby neon.

## How it works

For 32 sun directions, the baker traces how much solid lies between each point of the mesh and the sun. Thin places let more light out. In the game, each player's device blends the masks nearest the real sun into the surface's glow, one image for all copies that face the same way. It uses Roblox's raycasts to see whether the sun is blocked. Nothing is ray traced by BounceLight while the game runs.

| The sun moving | A wall in front of the sun |
|---|---|
| ![The glow changing as the sun moves](glow-sun.gif) | ![The glow going out as a wall passes](glow-wall.gif) |

## Problems and fixes

| Problem | Fix |
|---|---|
| Nothing glows, and Output mentions EditableImage or EditableMesh | Turn on **Allow Mesh / Image APIs** |
| "found no translucency masks" | Run the bake again, then save the place |
| "it has a hole" | Close the mesh in your 3D program |
| "some triangles face the wrong way", or "inside out" | Recalculate the normals, facing outwards |
| "it has no usable texture coordinates" | Unwrap the mesh and upload it again. In Blender, Smart UV Project works |
| "its texture coordinates overlap" | Unwrap it so no two pieces share the same space |
| The whole object glows evenly | Lower `LightDepth` |
| Barely any glow | Raise `LightDepth` or `LightStrength`, and check the sun is behind it |
| Changed `LightTint` or `LightStrength` and nothing happened | They are read when a part first starts glowing, so set them before then |
| The surface lost its wood or stone pattern | Use a texture instead of a material |

The simulation and its results are in [`engine/`](../engine/README.md).
