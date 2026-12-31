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
| Graphics cost | None extra | About 0.7 ms a frame for 89 lights |
| Server cost | None | Some memory, and short bursts of work when the sky changes |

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

![Bar chart of graphics time per frame](chart-cost.svg)

| 901 blocks at night | Roblox alone | With 50 lights | With 89 lights |
|---|---|---|---|
| Street view, GPU per frame | 1.42 ms | 1.84 ms | 2.10 ms |
| Overhead view, GPU per frame | 1.33 ms | 2.47 ms | 2.09 ms |
| Draw calls, street / overhead | 9 / 11 | 9 / 11 | 9 / 11 |
| Frame rate | 60 FPS | 60 FPS | 60 FPS |

GPU timings jump around, which is why one 50-light reading is higher than the 89-light one. More detail is in [PERFORMANCE.md](PERFORMANCE.md).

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
