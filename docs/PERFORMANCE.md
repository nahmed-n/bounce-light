# Performance

Measured in Roblox Studio 0.751, on one Windows laptop with an NVIDIA RTX 2000 Ada graphics chip, at the highest graphics quality. Studio isn't a live server, and this PC isn't a phone. Measure your own game before relying on these: the [performance test](../bench/README.md#the-performance-test) is in the repo.

## Players' devices

901 plain blocks at night with 90 lights, on 31 December 2026, in a 1094 x 1124 viewport. The test switched between the settings about once a second for 18 rounds, and compared each with Roblox alone in the same round. The +- is the likely error.

| Added by the lights | Street view | Overhead view |
|---|---|---|
| GPU, chip busy | 0.97 +- 0.01 ms | 0.96 +- 0.03 ms |
| GPU, chip nearly idle | 2.03 +- 0.06 ms | 1.90 +- 0.05 ms |
| GPU with `FullBounces`, chip busy | 0.98 +- 0.01 ms | 0.94 +- 0.03 ms |
| GPU with `FullBounces`, chip nearly idle | 2.00 +- 0.05 ms | 1.89 +- 0.04 ms |
| CPU rendering, most in any setting | 0.10 +- 0.06 ms | 0.07 +- 0.10 ms |

- **Why two figures?** This scene is so light that the chip dropped to about 500 MHz to save power. With a constant extra load it ran at about 1,600 MHz, and the same lights took half the time.
- Roblox alone took 2.0 ms at street level when nearly idle, so BounceLight brought it to 4.1 ms. A 60 FPS frame has 16.7 ms.
- An earlier test gave 0.7 ms for 89 lights. It didn't record the chip's speed, so it can't be compared with these.
- A phone's graphics chip is much slower. If phones struggle, lower `MaxLights` or light a smaller area.

### With shorter ranges

Lights now reach 1.5 times their spacing instead of 2.6 times, and are brighter to match. The same test on the same day, in a wider 2090 x 1124 window, so compare these with each other and not with the table above:

| Added by the lights | Longer range | Shorter range |
|---|---|---|
| Street view, chip busy | 2.15 +- 0.10 ms | 0.89 +- 0.07 ms |
| Street view, chip nearly idle | 1.75 +- 0.04 ms | 0.84 +- 0.03 ms |
| Overhead view, chip busy | 1.04 +- 0.03 ms | 0.53 +- 0.02 ms |
| Overhead view, chip nearly idle | 1.03 +- 0.04 ms | 0.39 +- 0.03 ms |

## The server

| Map | Triangles | Lights | Threads | Setup | Slowest frame in setup | One update |
|---|---|---|---|---|---|---|
| Small room | 36 | 16 | 1 | 0.07 s | 26 ms | 33 ms |
| 901 blocks | 10,812 | 89 | 4 | 0.5 s | 31 ms | 116 ms |
| Detailed mesh map | 219,612 | 60 | 4 | 2.7 s | 54 ms | 182 ms |
| Four of those maps | 878,448 | 182 | 4 | 10.5 s | 223 ms | 384 ms |

The two mesh maps were measured before the lights were given a longer reach, with fewer lights than today's defaults would place.

`FullBounces` is on by default. Since it began checking for walls between lights, setup takes longer than in the older tables below. Each figure is the average of four runs in mirrored order, on 31 December 2026:

| Blocks | Triangles | Setup | Setup, `FullBounces = false` |
|---|---|---|---|
| 901 | 10,812 | 0.93 s | 0.57 s |
| 3,604 | 43,248 | 1.27 s | 0.98 s |
| 8,109 | 97,308 | 1.99 s | 1.57 s |

Updates take the same time either way. Before that check was added, with and without `FullBounces`, each measured twice in mirrored order on 31 December 2026:

| Blocks | Triangles | Lights | Setup | Setup, `FullBounces` | One update | One update, `FullBounces` |
|---|---|---|---|---|---|---|
| 901 | 10,812 | 81 | 0.47 s | 0.56 s | 101 ms | 109 ms |
| 3,604 | 43,248 | 94 | 0.95 s | 1.02 s | 125 ms | 126 ms |
| 8,109 | 97,308 | 94 | 1.48 s | 1.68 s | 151 ms | 150 ms |

- The slowest frame was 20 ms during updates, and 54 ms during setup.
- An update is spread over several frames, and only happens when the sky changes. The server stayed at 60 FPS during updates.
- Each thread keeps its own copy of the map: about 0.6 MB for 10,000 triangles and 13 MB for 220,000. The main script keeps one more.

### Starting up on a huge map

The slowest server frame from `start()` until every light was on, before and after setup was split into smaller steps, on 1 January 2027:

| Map | Triangles | Before | After |
|---|---|---|---|
| 13,800 blocks | 165,600 | 45 ms | 20 ms |
| 60,000 blocks | 720,000 | 209 to 236 ms | 26 to 36 ms |
| 70,000 blocks, more than it can trace | 786,420 | 638 ms | 39 ms |
| Made-up triangles | 878,448 | 45 to 49 ms | 24 to 43 ms |

- Setup took about as long as before: 9 to 14 s on the three largest.
- About half the runs on the three largest still had one frame of 35 to 43 ms. The profiler shows Roblox clearing up memory for about 20 ms in those, which scripts can't split up.

### A big map

A 2,048 x 2,048 stud city of 13,813 blocks (165,756 triangles), with `Spacing = 40` and `MaxLights = 5000`, on 31 December 2026. Lights near players go first when there are more than 200. In the last two rows a car drove through it at up to 300 studs a second while the sun moved.

| | All at once (before) | Near players first |
|---|---|---|
| Lights | 2,360 | 2,480 |
| Until lights near players are on | 27 s | 4.4 to 4.9 s |
| Until every light is on | 27 s | 33 to 34 s |
| Until lights near the car follow the sun | 4.3 to 4.9 s | 0.4 to 0.5 s |
| Until every light follows the sun | 4.3 to 4.9 s | 7 to 8 s |

- The "before" times for following the sun are from the first update, with the car standing still.
- The sky is checked every 1.5 seconds (`Interval`), so add up to that much to both.
- It was driven twice, and the times are the middle value of each drive. The slowest server frame was 20 ms on one and 71 ms on the other, and the player's device averaged 60 FPS. The lights added about 0.6 ms of graphics time.
- There are more lights because the map's edges used to be measured too far out, which spread them over empty space. With the default `MaxLights` of 200, this city gets 185 lights instead of 89.

## Ray tracing speed

![Graph of time per ray by map size](chart-scale.svg)

| Triangles | Building the tree | Nearest surface | Shadow ray |
|---|---|---|---|
| 1,000 | 0.002 s | 3.1 us | 3.2 us |
| 10,000 | 0.034 s | 8.5 us | 7.3 us |
| 50,000 | 0.19 s | 16.2 us | 11.8 us |
| 219,612 | 0.94 s | 23.3 us | 12.5 us |
| 658,836 | 2.90 s | 24.4 us | 12.3 us |

The largest map has more ground rather than more detail in one place, which is how big games usually grow.

- **Threads:** 4 threads did 3.9 times the work of one, and 8 did 6.7 times. A live server may have fewer cores.
- **Native code:** `--!native` made no difference in Studio (1.00x to 1.01x). Live servers are untested.
