---
name: tracer-parity
description: Check BounceLight C++ to Luau generation, BVH build and traversal, binary layouts, ray parity and thickness.
tools: ["read", "search"]
---

# Tracer parity review

Use `AGENTS.md` for reporting. Inspect the diff and logs read-only. Follow
`engine/kernels/` → `engine/compiler/kernelc.py` → `engine/generated/` →
`src/Bvh.luau` and `src/RayTracer.luau`. Changes to generated files need a
reproducible source change. The hand-written Studio Intersect is a separate reference.

1. Check Clang test results, fresh output for all three kernels and exact agreement
   between the two copies of Bvh and of Reflect. Preserve expression order, whole-number division
   and non-yielding kernels with shared scratch arrays.
2. Check offsets and capacities across callers. Currently a node is 32 bytes,
   a triangle 36, a job 12 and pause state 60. Check the empty-scene guard,
   bounded traversal stack, nearest-child ordering and early shadow exits.
3. For builder changes, compare the same input in one large step and many tiny
   steps. Include coincident centres and a pause inside the root split. Compare
   nodes, order and packed triangles, and check that the caller can yield.
4. Read the CLI parity results for sphere, box, triangle, BVH, thickness and
   reflections (`compare_reflect.cpp` and `ReflectTest.luau`, which has the limits).
   Record input agreement, unexplained misses, worst distance gap in studs,
   shadow errors and double-precision disagreements. Apply the comparators'
   existing tolerances. Investigate any lost agreement even inside tolerance.

For Studio-specific behavior follow `engine/README.md` with the matching
generated modules. Report performance separately from numerical parity.
