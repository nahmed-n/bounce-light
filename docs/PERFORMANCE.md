# Performance

Measured on 30 December 2026 in Roblox Studio 0.751, on one Windows laptop with an NVIDIA RTX 2000 Ada graphics chip, at the highest graphics quality (2090 x 944 viewport). Studio isn't a live server, and this PC isn't a phone. Measure your own game before relying on these.

## Players' devices

901 plain blocks at night. Each value is the middle of 200 frames or more, in shuffled order, from Roblox's `Stats` service.

| | No bounce lights | 50 | 89 |
|---|---|---|---|
| Street view, GPU | 1.42 ms | 1.84 ms | 2.10 ms |
| Overhead view, GPU | 1.33 ms | 2.47 ms | 2.09 ms |
| Street view, CPU rendering | 4.00 ms | 3.98 ms | 4.00 ms |
| Overhead view, CPU rendering | 3.85 ms | 3.95 ms | 3.93 ms |

- **89 lights add about 0.7 ms of GPU time a frame.** A 60 FPS frame has 16.7 ms.
- They add no draw calls and no measurable CPU time.
- The original scene was not saved. [`bench/`](../bench/README.md) has a repeatable replacement of the same size, and a comparison of shorter light ranges. Don't compare its numbers with these.
- A phone's graphics chip is much slower. If phones struggle, lower `MaxLights` or light a smaller area.

## The server

| Map | Triangles | Lights | Threads | Setup | Slowest frame in setup | One update |
|---|---|---|---|---|---|---|
| Small room | 36 | 16 | 1 | 0.07 s | 26 ms | 33 ms |
| 901 blocks | 10,812 | 89 | 4 | 0.5 s | 31 ms | 116 ms |
| Detailed mesh map | 219,612 | 60 | 4 | 2.7 s | 54 ms | 182 ms |
| Four of those maps | 878,448 | 182 | 4 | 10.5 s | 223 ms | 384 ms |

The two mesh maps were measured before the lights were given a longer reach, with fewer lights than today's defaults would place.

- An update is spread over several frames, and only happens when the sky changes. The server stayed at 60 FPS during updates.
- Each thread keeps its own copy of the map: about 0.6 MB for 10,000 triangles and 13 MB for 220,000. The main script keeps one more.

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
