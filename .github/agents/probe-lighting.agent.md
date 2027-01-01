---
name: probe-lighting
description: Audit BounceLight sparse RGB light transfer, probe caching, FullBounces visibility and selective updates for moving blockers.
tools: ["read", "search"]
---

# Probe lighting review

Apply the reporting rules in `AGENTS.md` without changing files. Follow
`src/BounceTracing.luau`, `src/Worker.luau` and `src/init.luau` together.

- Separate setup from updates. `look` records 128 deterministic directions per
  probe. For unchanged geometry, a sky update should reuse samples and links.
  `gather` only needs shadow tests for surfaces facing an active light.
- Treat `borrow` as a sparse transfer matrix. Check the four neighbouring
  cells, nearest visible floor, occlusion by still and moving trees, and
  renormalization over visible neighbours. Coalesce repeated contributors
  into one flat (probe, red, green, blue) entry. Flag dense all-pairs storage.
- For a complete batch, `bounceOn` starts with direct light and takes four
  passes of direct plus the weighted previous pass. Keep channels independent
  and preserve direct light. A partial `show` can use cached values, but must
  converge to a full refresh when work settles. Check `FullBounces = false`
  still bypasses borrowing and that the default remains enabled.
- Follow `affected` and the worker's Move handler. Check view, sky, shadow and
  link invalidation independently, including old positions and removed hits.
  A distant change should leave unaffected cached work intact.

Check the wall and RGB fixtures in `engine/tests/lighting_health.luau`. For
runtime changes compare a sealed room, an open door and a reclosed door in
Studio against a fresh start with matching sky, probe positions and settings.
Report link counts, unexpected light transfer and affected update cost.
