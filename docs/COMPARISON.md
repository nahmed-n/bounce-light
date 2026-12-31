# Roblox lighting alone, and with BounceLight

BounceLight doesn't replace Roblox's lighting. Roblox still draws the sun, shadows, sky and reflections. BounceLight adds the one part these tests found missing: **light that bounces off one surface and lands on another.**

Every scene here is made of plain blocks, with the lighting settings of a new Roblox place (`Realistic` style). No meshes, textures, effects or extra lights were used, so the only difference between each pair is BounceLight.

## At a glance

| | Roblox alone | With BounceLight |
|---|---|---|
| Sun, moon and sky light | Yes | Yes, still done by Roblox |
| Sun shadows and reflections | Yes | Yes, still done by Roblox |
| A coloured wall tints the floor beside it | No | Yes |
| Neon lights up what's around it | No, it only glows on screen | Yes |
| Shade brightens when sunny ground is nearby | No, it gets the same ambient light | Yes |
| Bounced light follows the time of day | No | Yes, automatically |
| Setting it up | Built in | One line of code, plus a bake if you use meshes |
| Graphics cost | None extra | 1 to 2 ms a frame for 90 lights |
| Server cost | None | Some memory, and short bursts of work when the sky changes |

## See it moving

Each scene was recorded once for each side in a Roblox Studio playtest, with the same camera path and timing. The only change is BounceLight.

**Neon at night.** The signs glow on both sides, but only BounceLight's side lights the floor, walls and blocks around them.

![Neon-lit yard at night, without and with BounceLight](demo-neon.gif)

**Shade on a sunny day.** The difference is gentler: the shade is brighter and warmer, lit by the sunny floor and a red wall just out of view.

![Covered walkway in daylight, without and with BounceLight](demo-shade.gif)

**A full day in 12 seconds.** The street changes most at night. Around midday the two sides look almost the same, because direct sun drowns out the bounces.

![Street of plain blocks over a full day, without and with BounceLight](demo-day.gif)

**A room with neon signs at night.** This one also shows the `FullBounces` option. It spreads the signs' colours further and removes the grey wash.

![Room with two neon signs, with Roblox alone, BounceLight and FullBounces](demo-room-neon.gif)

**A sunny window, from 6:36 to 9:36.** The gentlest of all. Roblox's own light is doing most of the work, and `FullBounces` is hard to tell from the default.

![Room with a window as the sun moves, with Roblox alone, BounceLight and FullBounces](demo-room-day.gif)

We also filmed the town from above, and the difference was hard to see. Here, BounceLight mattered most at street level after dark, and least in wide or midday views.

The jumps in light near 6:00 and 18:00 are on both sides: that is Roblox switching between sun and moon. `Interval` was 0.1 for the full day and the sunny window, so the bounced light could keep up; the other settings were the defaults. The first two used `Spacing` 14.

## Test 1: neon at night

![A cyan neon sign and white floor, without and with BounceLight](compare-neon.jpg)
![Graph of how blue the floor looks by distance from the sign](chart-neon.svg)

| Studs from the wall | Roblox alone (blue ÷ red) | With BounceLight |
|---|---|---|
| 3 | 1.07 | 2.14 |
| 15 | 1.07 | 2.02 |
| 27 | 1.07 | 1.77 |
| 39 | 1.07 | 1.46 |
| 57 | 1.07 | 1.32 |

Roblox alone gives the same reading at every distance: the sign has no effect on the floor.

**Not exact:** BounceLight's glow reaches too far. At 57 studs it still adds 39% as much light as at 3 studs, where path tracing gives about 1%.

## Test 2: colour from a sunlit wall

![A red wall and white floor, without and with BounceLight](compare-colour.jpg)
![Graph of how red the floor looks by distance from the wall](chart-colour.svg)

| Studs from the wall | Roblox alone (red ÷ green) | With BounceLight | Calculated |
|---|---|---|---|
| 2 | 0.94 | 1.05 | 1.47 |
| 14 | 0.92 | 1.05 | 1.17 |
| 26 | 0.92 | 1.03 | 1.03 |
| 38 | 0.92 | 1.01 | 0.98 |
| 50 | 0.93 | 1.00 | 0.96 |

On average, BounceLight's error against the calculated colour is about half of Roblox's alone (0.076 against 0.146).

**Not exact:** the tint is much too weak in the first 15 studs. In full sun the effect is subtle.

## Test 3: shade under a roof

![The shaded area under a roof, without and with BounceLight](compare-shade.jpg)
![Bar chart of brightness in the shade](chart-shade.svg)

| Surface | Roblox alone | With BounceLight | Change in brightness | Calculated, sunlight only |
|---|---|---|---|---|
| Shaded floor | 16% | 31% | 2.2 times | 22% |
| Back wall | 17% | 38% | 2.5 times | 23% |
| Ceiling | 8% | 19% | 2.8 times | 43% |

Percentages are of the sunlit floor's brightness. The calculation leaves out light from the sky, which would raise it.

**Not exact:** the floor and wall come out brighter than the calculation, and the ceiling darker. Faint bright spots show on the ceiling, close to the lights. Lower `Strength` if your shade looks washed out.

## What it costs

![Graphics time in one 60 FPS frame for Roblox alone, BounceLight and FullBounces](chart-performance.svg)

| 901 blocks at night, 90 lights | Street view | Overhead view |
|---|---|---|
| Added when the graphics chip is busy | 0.97 ms | 0.96 ms |
| Added when it is nearly idle and slowed down | 2.03 ms | 1.90 ms |
| The same with `FullBounces`, busy | 0.98 ms | 0.94 ms |
| The same with `FullBounces`, nearly idle | 2.00 ms | 1.89 ms |
| Frame rate, all settings | 60 FPS | 60 FPS |

That is 6 to 12% of the 16.7 ms available at 60 FPS. An earlier version of this page said 0.7 ms. That test didn't watch the chip's speed, so use these figures instead. More detail is in [PERFORMANCE.md](PERFORMANCE.md).

## Next to other engines

These show what bounced light usually costs. **They are not a like-for-like benchmark**: the hardware, scenes and features all differ.

| | BounceLight | NVIDIA RTXGI | Unreal Engine Lumen |
|---|---|---|---|
| Published graphics cost | 1 to 2 ms (our measurement) | About 1 ms in a demo; 1 to 2 ms a frame advised | 4 ms budget for 60 FPS, 8 ms for 30 FPS |
| Measured on | RTX 2000 Ada laptop, 1094 x 1124 | RTX 2080 Ti, 1080p | Consoles, 1080p |
| Where rays are traced | Game server | Player's graphics card | Player's graphics card |
| Detail | One light per 24 studs or so | Grid of probes, applied to every pixel | Every pixel, with fine detail |
| Moving objects | No | Yes | Yes |
| Reflections | No | No, needs a separate system | Yes, included in the budget |
| Works in Roblox | Yes | No | No |

RTXGI also works by placing light probes in a grid, so the basic idea behind BounceLight is well established. The big engines give better, more exact lighting. BounceLight's advantage is that it brings some of that look to Roblox, where developers can't use them.

Sources: [RTX Global Illumination Part I](https://developer.nvidia.com/blog/rtx-global-illumination-part-i) (NVIDIA, 2019) and the [Lumen Performance Guide](https://dev.epicgames.com/documentation/en-us/unreal-engine/lumen-performance-guide-for-unreal-engine) (Epic Games, Unreal Engine 5.9), both read on 30 December 2026.

## Compared with other ways to get this look

| Approach | Good | Not so good |
|---|---|---|
| Raise `Ambient` | Free and simple | One colour everywhere, so shade looks flat |
| Place lights by hand | Full control, runs on any device | Slow to do, and wrong as soon as the map or time of day changes |
| **BounceLight** | Works the lights out from your map and follows the sun | Approximate, and has the limits listed in the [README](../README.md) |

Placing lights by hand is still the best choice for a few special spots. The two work well together.

## How this was measured

- Screenshots came from Roblox Studio on one Windows PC, from the same camera with BounceLight's lights off and on. `Spacing` was 14 for the three small scenes and the default for the 901 blocks.
- Pixel values were turned from sRGB into linear light, then averaged over several points. Roblox also adjusts colours for the screen, so these compare what players see, not exact light levels.
- "Calculated" is a small path tracer following up to 4 bounces of sunlight, or 3 for neon. It uses the same shapes and colours. For the red wall, its tint was applied to Roblox's own floor colour.
- The script and numbers are in [`method/`](method/). The original screenshots aren't included.

## With `FullBounces`

Everything above uses one bounce, which was the default when it was made. [`FullBounces`](INTEGRATION.md) is now on unless you turn it off. It follows light further, and checks which surfaces can see the sky and which lights can reach them through walls. That last check was added after the pictures and numbers below.

![A neon room at night and a closed room by day, with one bounce and with FullBounces](full-bounces.png)

| Room in a test building | Overall brightness | What changes |
|---|---|---|
| Neon sign at night | 17% darker | The sign's colour spreads further, with less grey |
| Closed room, day | 22% darker | Darker corners, fewer light spots on the ceiling |
| Lit only through a doorway | 12% darker | A little darker |
| With a window | 2% darker | Hard to spot |

In a simulation of streets, halls and rooms, the light at each point was off by about 13% on average, against 59 to 66% with one bounce, after giving each its best overall brightness. **The difference on screen is much smaller**, because Roblox's own lighting is added on top. A closed room isn't black, because these lights shine through walls. The simulation is in [`engine/`](../engine/README.md).
