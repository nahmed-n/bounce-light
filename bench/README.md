# Benchmarks

Two tests that share one scene, 901 plain blocks at night:

- [The performance test](#the-performance-test) measures what BounceLight costs, with and without `FullBounces`.
- [The light range test](#the-light-range-test) compares shorter light ranges.

## The performance test

1. Open an empty place in Studio and delete the `Baseplate` and `SpawnLocation`.
2. Put the `BounceLight` package in `ServerScriptService`.
3. Add `Scene.luau` to `ServerStorage` as a **ModuleScript** named `Scene`.
4. Add `PerfServer.server.luau` to `ServerScriptService` as a **Script**, and `PerfClient.client.luau` to `StarterPlayer > StarterPlayerScripts` as a **LocalScript**.
5. Set the graphics quality by hand to its highest level, press **Play**, and leave the window in front.
6. After about five minutes the Output window says `BLP end`. The results are the lines that start with `BLP`.

| In the results | Meaning |
|---|---|
| `extra` | Graphics milliseconds added a frame, compared with Roblox alone, and the likely error |
| `idle` and `busy` | The scene as it is, and with a constant extra load that stops the graphics chip slowing down |
| `setup`, `update` | Server time to start, and to follow a change in the sun. Both are spread over many frames |
| `setupFrame`, `updateFrame` | The server's slowest frame meanwhile |

Our results are in [PERFORMANCE.md](../docs/PERFORMANCE.md). Yours are welcome as an [issue](https://github.com/nahmed-n/bounce-light/issues), with the name of your graphics chip.

## The light range test

Compares three light ranges on the same scene, to see whether a shorter range saves graphics time. The scene is 901 plain blocks at night with about 90 lights, the size described in [PERFORMANCE.md](../docs/PERFORMANCE.md). The original scene was never saved, so **don't compare these numbers with older ones**.

### What it found

**It failed its own noise check** on a laptop with an NVIDIA RTX 2000 Ada: the same setting differed from itself by 0.20 ms at street level and 0.24 ms from above. The scene is so light that the graphics chip kept changing speed. It may work better on a PC with a fixed graphics clock.

So the ranges were compared another way: eight dimmer copies of every light, switching setting every second for 18 rounds. This assumes stacked lights cost the same as spread ones.

| Range | Cost of the lights, street | Cost of the lights, overhead | Street floor brightness |
|---|---|---|---|
| 57 studs | 5.1% less | 7.4% less | 1.0% lower |
| 54 studs | 9.8% less | 14.2% less | 2.7% lower |

The lights are only part of a frame, so 54 studs would save roughly 3 to 5% of all graphics time at street level. **The default stayed at 60 at the time**, as there were no results from phones.

### The files

| File | What it is |
|---|---|
| `Scene.luau` | ModuleScript that builds the street and the lights |
| `RunRange.client.luau` | LocalScript that measures |
| `summarise.py` | Turns the printed lines into a comparison |

### Running it

1. Open an empty place in Studio and delete the `Baseplate` and `SpawnLocation`.
2. Put the `BounceLight` package in `ServerScriptService`.
3. Add `Scene.luau` to `ServerStorage` as a **ModuleScript** named `Scene`.
4. Add `RunRange.client.luau` to `StarterPlayer > StarterPlayerScripts` as a **LocalScript**.
5. Add this **Script** to `ServerScriptService`:

   ```lua
   local ReplicatedStorage = game:GetService("ReplicatedStorage")
   local Scene = require(game.ServerStorage.Scene)
   Scene.build()
   Scene.light(require(game.ServerScriptService.BounceLight))
   ReplicatedStorage:SetAttribute("BenchRanges", "60,57,54")
   ReplicatedStorage:SetAttribute("BenchMode", "compensated")
   ReplicatedStorage:SetAttribute("BenchGo", 1)
   ```

6. Set the graphics quality by hand to its highest level, press **Play**, and leave the window in front and the same size.
7. Wait for `BLB end` in the Output window, about four and a half minutes at 60 FPS.
8. Copy the output into a text file and run `python bench/summarise.py log.txt`. It ignores other lines, and a log can hold several runs.

### Settings

These are attributes on `ReplicatedStorage`. To run again without restarting, change them on the server or the client, then give `BenchGo` a new number.

| Attribute | Meaning |
|---|---|
| `BenchRanges` | Three ranges, called A, B and C. A is the one the others are compared with |
| `BenchMode` | `compensated` makes shorter ranges brighter, as BounceLight does. `unchanged` leaves brightness alone |
| `BenchRounds` | 6 if left out. Use a multiple of 6 to keep the order balanced |
| `BenchFrames` | Frames measured per setting: 300 if left out, at least 200 |

**Check for noise first.** Set `BenchRanges` to `60,60,60`. Any difference is then noise, and the script checks that it is 0.04 ms or less. If it isn't, try once more with 12 rounds and 600 frames.

### What it does

- The lights are exactly 24 studs apart, and are never restarted. Only their `Range` changes, and `Brightness` when compensating.
- The clock stands still, there is no character, and the two cameras are fixed.
- Each round measures all three ranges in both views. Six rounds use all six orders, so each range comes first, second and third twice.
- The first 2 seconds after each change are thrown away.
- Each comparison is made within a round, then averaged, so slow warming cancels out.
- The result isn't judged if something else changed the lights, or if any lines are missing.

### How small a difference it can see

`python bench/summarise.py --selftest` hides a 0.10 ms difference in 200 made-up runs. How often it is found to within 0.02 ms depends on how much each setting is off by chance:

| Chance offset per setting | Found to within 0.02 ms |
|---|---|
| 0 to 0.01 ms | At least 199 of 200 |
| 0.02 ms | 176 of 200 |
| 0.04 ms | 116 of 200 |

The "standard error" in the summary shows how steady a real run was. The speed checks say nothing about looks, so compare screenshots too.
