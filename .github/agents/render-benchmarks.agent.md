---
name: render-benchmarks
description: Review PointLight placement, client translucency, visual quality, CPU and GPU measurements and phone benchmark evidence.
tools: ["read", "search"]
---

# Rendering and benchmark review

Use `AGENTS.md` for reporting. Review supplied logs and source without edits.
Use `bench/README.md`, `docs/PERFORMANCE.md` and `phone-test/README.md` to
identify comparable runs. Historical laptop results describe one setup.

1. Check `src/init.luau` for a total MaxLights cap across floors, 7 studs of
   headroom, 1.5× nominal reach, indoor limits and a 60-stud cap. Preserve
   floor-light compensation and the 0.8 brightness cap. Check both range
   test clients when the falloff changes. Compare shade, neon, low ceilings
   and adjacent floors for clipping, light leaks, visible circles or flicker.
2. Keep bounced ray tracing on the server. For the optional glow path, inspect
   `src/LightMasks.luau` and `src/TranslucencyClient.client.luau`. Check
   rotation-based image sharing, object-space sun direction, six-frame
   staggering, at most one repaint per frame, idle image limits and cleanup.
3. Compare base and head on the same device, Studio version, viewport, quality,
   camera and scene. Record triangle and light counts. Use complete BLP logs
   for the 901, 3,604 and 8,109 block runs, both bounce modes, server setup,
   update and worst frame. Separate street and overhead GPU costs and busy
   and idle clocks. Inspect CPU time, draw calls and memory where available.
4. For BLB range logs, use `python3 bench/summarise.py log.txt`. Check noise
   first with equal ranges (at most 0.04 ms). Inspect the printed verdicts,
   including the 4% street saving and round consistency for range candidates.
   Reject incomplete or noisy comparisons. The synthetic self-test and old
   range model cannot establish device performance.
5. For phone claims check that the place contains the tested revision. Compare
   glow off/on and rotated objects, p99 frame time, GPU p95, draws and MB.
   Compare the three range rows only with one another. Mark absent device
   data unverified. Report the measured difference and visual trade-off.
