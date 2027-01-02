# BounceLight

**Bounced light for Roblox.** In real life, light doesn't stop at the first thing it hits. A red wall tints the floor, a neon sign colours the street, and shade is lit by the sunny ground beside it. Roblox draws the sun, sky and shadows, but not these bounces. BounceLight adds them.

It ray traces your map on the server and shows the result with ordinary `PointLight`s, so players' devices do no ray tracing.

![A room with two neon signs at night: Roblox lighting alone, with BounceLight, and with its FullBounces option](docs/demo-room-neon.gif)

All three are the same plain blocks, camera path and lighting settings, recorded in Roblox Studio. No lights were placed by hand. `FullBounces` gives truer light indoors, and is on unless you turn it off. There are [more recordings](docs/COMPARISON.md#see-it-moving), outdoors, in shade and in daylight, where the difference is gentler.

## Why use it?

**1. Your neon actually lights things.** With Roblox alone, a floor in front of a bright cyan sign measured the same grey at every distance. With BounceLight it looks twice as blue next to the sign and fades with distance.

![Graph of how blue the floor looks by distance from the sign](docs/chart-neon.svg)

**2. Shade stops looking dead.** Under a roof beside sunny ground, surfaces came out 2.2 to 2.8 times brighter, without raising the ambient light everywhere else.

![Bar chart of brightness in the shade](docs/chart-shade.svg)

**3. Colours belong together.** Walls and floors pick up each other's colour, which helps objects look like they share a space. In full sun this is subtle.

**4. You don't place the lights.** BounceLight works out where they go, what colour they are and how bright, then follows your day and night cycle.

**5. Players' devices do no ray tracing.** It happens on your server, so their devices only draw ordinary lights. In our test that left at least three quarters of a 60 FPS frame free.

## Performance test

901 blocks at night with 90 bounce lights, in Roblox Studio on a laptop with an NVIDIA RTX 2000 Ada.

![Graphics time in one 60 FPS frame: Roblox alone uses 2.0 ms, with BounceLight 4.1 ms, with FullBounces 4.0 ms, out of 16.7 ms](docs/chart-performance.svg)

| Players' devices | Roblox alone | With BounceLight | With `FullBounces` |
|---|---|---|---|
| Frame rate | 60 FPS | 60 FPS | 60 FPS |
| Added graphics time, chip busy | - | **1.0 ms** | 1.0 ms |
| Added graphics time, chip nearly idle | - | **2.0 ms** | 2.0 ms |
| Added CPU time | - | Too small to measure | Too small to measure |

There are two graphics figures because a chip with little to do slows down to save power, and then everything takes longer. The chart shows that slower case.

| The server | 901 blocks | 3,604 blocks | 8,109 blocks |
|---|---|---|---|
| Triangles | 10,812 | 43,248 | 97,308 |
| Setup, once | 0.9 s | 1.3 s | 2.0 s |
| Setup with `FullBounces = false` | 0.6 s | 1.0 s | 1.6 s |
| One update, when the sun moves | 0.10 s | 0.12 s | 0.15 s |

Updates are spread over several frames, and the server's slowest frame during them was 20 ms. **These are from one laptop, not a phone or a live server.** You can [run the same test](bench/README.md#the-performance-test) on yours.

For a sense of scale, here is what makers of well-known lighting systems publish:

| System | Published graphics cost | Share of a 60 FPS frame |
|---|---|---|
| **BounceLight** in Roblox | 1 to 2 ms, measured by us | 6 to 12% |
| [NVIDIA RTXGI](https://developer.nvidia.com/blog/rtx-global-illumination-part-i) | About 1 ms, in one 1080p demo on an RTX 2080 Ti | 6% |
| [Unreal Engine Lumen](https://dev.epicgames.com/documentation/en-us/unreal-engine/lumen-performance-guide-for-unreal-engine) | 4 ms budget on consoles at 1080p, for 60 FPS | 24% |

**This isn't a speed contest.** The hardware and scenes differ, and those systems do far more: they light every pixel in detail and react to moving objects, and Lumen's budget includes reflections. BounceLight is a lighter approximation, made for what Roblox allows.

## What it adds

| | Roblox alone | With BounceLight |
|---|---|---|
| Sun, sky, shadows, reflections | Yes | Yes, still done by Roblox |
| Coloured walls tint nearby surfaces | No | Yes |
| Neon lights its surroundings | No | Yes |
| Shade lit by nearby sunny ground | No | Yes |
| Follows the time of day | Sun and sky only | Bounced light too |
| Extra graphics time | None | 1 to 2 ms for 90 lights |
| Extra server work and memory | None | Some |

All the tables, graphs and methods are in the [full comparison](docs/COMPARISON.md).

## Also included: light through thin objects

Leaves, candles and other thin meshes can glow when the sun is behind them, and go dark when something blocks it.

![Moving round a candle, leaf and statue, with Roblox lighting alone and with the glow](docs/glow-orbit.gif)

It is separate from the bounced light, so use either or both. You need to tag and bake each mesh, and turn on one Roblox setting. The [translucency guide](docs/TRANSLUCENCY.md) has the steps, costs and limits.

## Also included: soft reflections

Flat floors, puddles and walls can reflect neon, buildings and bounced light, softly, as a wet street does.

![Neon reflected in a street at night](docs/reflections-night.jpg)

Tag a part, turn on one Roblox setting and call `BounceLight.startReflections()`. It is an early version that hasn't been tried on phones. The [reflections guide](docs/REFLECTIONS.md) has the steps, costs and limits.

## When not to use it

- **To get more FPS.** It improves how a game looks and costs a little speed.
- **If you need exact lighting.** It's an approximation. Next to a coloured wall the tint is weaker than real physics, and neon light spreads too far.
- **If your map is mostly Terrain or moving parts.** It can't see Terrain, and only follows a few moving parts.
- **If you want a flat, cartoon look.** Roblox's own lighting already does that well.

> **Early version.** Tested in Studio on one PC. Not yet measured on live servers or phones.

## Quick start

1. Download [`BounceLight.rbxm`](BounceLight.rbxm) and drag it into `ServerScriptService` in Studio.
2. If your map uses meshes, run this once in Studio's command bar with the game stopped:

   ```lua
   require(game.ServerScriptService.BounceLight.BakeMeshes)(workspace)
   ```

3. Add a `Script` to `ServerScriptService`:

   ```lua
   local BounceLight = require(game.ServerScriptService.BounceLight)

   BounceLight.start({ Map = workspace.Map })
   ```

The [integration guide](docs/INTEGRATION.md) covers day and night cycles, custom skies, maps that change, tuning the look, and using the ray tracer in your own lighting system.

Using Rojo? The project file is [`default.project.json`](default.project.json).

## Small to large games

| Your map | Suggested options |
|---|---|
| A room or small arena | `{ Map = workspace.Map, Spacing = 14 }` |
| Up to about 340 studs across | `{ Map = workspace.Map }` |
| Bigger than that | `{ Map = workspace.Map, Spacing = 40, MaxLights = 5000 }`, which [lights near players first](docs/INTEGRATION.md#big-maps). Or light only where players go, with `Low` and `High` |
| Millions of triangles | Raise `MinPartSize` to skip small details, and use fewer `Threads` to save memory |

Each light reaches 1.5 times the spacing, up to 60 studs, and less in low rooms. They blend best when spacing is 24 or less, and BounceLight warns you if they're too far apart to blend at all.

## Options

| Option | Default | What it does |
|---|---|---|
| `Map` | `workspace` | What to trace |
| `Low`, `High` | The whole map | Corners of the area to light |
| `Spacing` | 24 | Studs between lights |
| `Height` | 0.7 x spacing, up to 16 | Studs above the floor. Lower in rooms with a low ceiling |
| `MaxLights` | 200 | Spacing grows to stay under this. Every floor of a building counts |
| `Strength` | 1 | Brightness; 0.5 is half |
| `FullBounces` | `true` | Follows light past its first bounce, and checks which surfaces can see the sky and each other. `false` starts up sooner, but is less accurate and too bright indoors |
| `Threads` | 4, or 1 for tiny maps | Each keeps its own copy of the map |
| `MinPartSize` | 1 | Parts smaller than this, in studs, are skipped |
| `Interval` | 1.5 | Seconds between checks for a changed sky |
| `Sky` | Read from `Lighting` | A function returning your own sun and sky |
| `Focus` | The players | A function returning the points to light first, if there are more than 200 lights |

`start` returns a run with `Stats` (triangles, lights, timings) and `:Stop()`, which removes everything.

If the sun and sky stay still, the light is worked out once and the server does no more work.

## What it doesn't do

- **Terrain isn't traced**, so it neither reflects nor blocks this light.
- **Moving parts are only seen if you tag them.** The map is read once, when it starts, and unanchored parts are skipped. Tag doors and such with `BounceLightMoving`, and [the light follows them](docs/INTEGRATION.md#doors-and-other-moving-parts).
- **Balls, cylinders, wedges and unions are traced as boxes.** So are meshes you haven't baked.
- **You can only bake meshes you or the game's owner own.**
- **Lights don't cast shadows**, so some light leaks through walls and floors.
- **Colours only**: textures on parts are ignored.

Tag anything with `BounceLightIgnore` to leave it out.

## How it works

Probes are placed over the map in a grid, with one on each floor of a building that has at least 7 studs of headroom. Each sends out 128 rays once and remembers the surfaces it sees. As the sun moves, only shadow rays from those surfaces are traced again, then each probe's average light becomes a `PointLight`'s colour and brightness.

The ray tracer is written in C++ and turned into strict, typed Luau by a small compiler in [`engine/`](engine/README.md). Both versions are tested against each other on the same 100,000 rays.

## Contributing

Useful things to help with: timings from live servers and phones (there is a ready-made [phone test](phone-test/README.md)), terrain support, real shapes for balls and wedges, and lightmaps. Please include numbers from before and after with any speed change.

## Licence

[MIT](LICENSE)
