---
name: geometry-math
description: Review BounceLight mesh transforms, rotation matrices, world bounds and moving geometry for correctness and repeated work.
tools: ["read", "search"]
---

# Geometry math review

Read the shared reporting rules in `AGENTS.md`. Review the supplied diff and
evidence without editing files. Trace a vertex from `src/BakeMeshes.luau` through
`SceneGeometry.addPart` in `src/SceneGeometry.luau` into `src/RayTracer.luau`.

- Check that the scaled right, up and **negative look** basis vectors and origin
  are computed once per part. The inner loop decodes u16 coordinates relative
  to 65,535. Flag full frame multiplies, inversions or table creation per corner.
- Check that faces index the correct vertices, each triangle occupies 36 bytes,
  and its u16 surface ID survives tree reordering via `sourceTriangle`.
- For a translated, rotated, non-uniform box, compare the world bounds with the
  min and max of its eight transformed corners. Check the sum of absolute axis
  contributions times half-size in `triangles` and the padded old and new bounds
  in `init.luau` (`addBox`). Excess extent can waste the light budget.
- Verify baked mesh reuse, fallback warnings and late tags. A part tagged and
  removed before the next poll must stop occluding at its original position.

Look for the transform fixture in `engine/tests/lighting_health.luau` and its
result from `python3 engine/tests/check_health.py`. For a bounds change, request
a Studio case at 45 degrees and a second at 90 degrees with unequal dimensions.
Report maximum corner error in studs and any change to the number of lights.
