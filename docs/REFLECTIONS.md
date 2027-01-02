# Soft reflections

Wet streets, polished floors and dull metal reflect a soft picture of what is around them. Roblox's own reflections only show the sky. BounceLight can add the rest to flat surfaces you choose, lit by the sun, neon and its bounced light.

| Without | With |
|---|---|
| ![A dark street at night](reflections-night-off.jpg) | ![The same street with neon and walls reflected in it](reflections-night.jpg) |

> **Early version.** Tested in Studio on one PC. Not yet tested on phones, live servers or with several players.

## Will it work for your surface?

| Your surface | Works? |
|---|---|
| The flat side of a block `Part`: a floor, puddle, wall or window | Yes |
| Slides along | Yes |
| Turns or swings, like a door | Poorly. The picture lags behind while it turns |
| Up to about 40 studs across | Yes. Larger ones work, but look blurrier |
| Curved, or a mesh that isn't flat | No |
| A ceiling | No |
| A sharp mirror | No, this is made for soft ones |

Each player sees reflections on **one surface at a time**: the one that fills most of their view, up to 150 studs away. Nothing is drawn, or worked out, while it is out of view.

## Setting it up

1. In Studio, open **Experience Settings > Security** and turn on **Allow Mesh / Image APIs**. Roblox asks you to review its [Terms of Use](https://en.help.roblox.com/hc/en-us/articles/115004647846-Roblox-Terms-of-Use#creators-restrictions-on-use) first.
2. Give each flat part the tag `BounceLightMirror`.
3. Add a `Script` to `ServerScriptService`:

   ```lua
   local BounceLight = require(game.ServerScriptService.BounceLight)

   BounceLight.start({ Map = workspace.Map }) -- optional, for the bounced light
   BounceLight.startReflections()
   ```

`startReflections` returns a function that switches it off for everyone.

Dark, smooth parts look best, because the reflection is drawn over the part's own colour. You can set these attributes on a tagged part:

| Attribute | Default | What it does |
|---|---|---|
| `MirrorFace` | `"Top"` | Which side reflects: `"Top"`, `"Front"`, `"Back"`, `"Left"` or `"Right"` |
| `MirrorStrength` | 1 | How much it reflects. A surface always reflects more at a low angle |
| `MirrorBlur` | 0.1 | 0 is as sharp as it gets, 0.5 is very soft |

A player can switch it off on their own device. Run this in a `LocalScript`:

```lua
game:GetService("Players").LocalPlayer:SetAttribute("ReflectionsOff", true)
```

## What it costs

On a laptop with an Intel Core Ultra 7 165H, in Studio 0.751, on the 901-block test street:

| | Standing still | Walking | Moving at up to 100 studs a second |
|---|---|---|---|
| Frame time, middle | 16.7 ms | 16.7 ms | 16.7 ms |
| Slowest of 4 threads, 19 in 20 frames | 4.0 ms | 3.8 ms | 4.0 ms |
| Whole picture traced again, times a second | 15 | 16 | 19 |

Graphics time didn't change measurably. The work is on the processor, on four threads, and they trace less when frames take longer than 20 ms. **Phones haven't been measured.**

Memory stayed level over four minutes. That run also repainted another small image every frame, as the [glow through thin objects](TRANSLUCENCY.md) can. Both kept updating, and the slowest thread took 4.2 ms in 19 of 20 frames. It hasn't been tried with the glow itself.

> **Not for slow devices yet.** At about 27 frames a second, the threads cut back so far that the picture hardly refreshed at all. Switch it off for players whose game runs below about 50.

## How accurate is it?

Compared with a settled picture from the same place:

| | Off by |
|---|---|
| Standing still | 10% of the light |
| Moving at 16 studs a second | 15% |
| Moving at 60 studs a second | 21% |
| The same, without following the camera | 41% |

In a later test that also turned the surface, a moving one was off by 11% sliding at 8 studs a second, and by 28% swinging at 90 degrees a second. Standing still was 7 to 8% in that test.

When a bright object disappeared, 90% of its reflection had gone after 22 frames.

Reflected walls are a little greyer than the real ones in daylight, because Roblox doesn't say how it adds up its light.

## What it doesn't show

- Textures and decals: every part has its plain colour. Meshes have the shape they use for collisions. Terrain water has its plain colour too, and you can't see into it.
- Clouds, stars and your own skybox. The sky is a plain blend of colours.
- Anything with `CanQuery` off.
- Particles, beams, and other lights you've placed.

## How it works

Each player's device casts rays from the surface with Roblox's raycasts, a quarter to a third of the picture each frame, and colours what they hit. The rest comes from earlier frames, moved to where it belongs now that the camera has moved. That step and the one that paints the pixels are written in C++ and turned into Luau by the [compiler in this repo](../engine/README.md).
