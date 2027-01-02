# BounceLight development reviews

Review the whole diff against its merge base, including new files and local edits.
For a follow-up, check both the previous findings and the cumulative change.
Give each relevant reviewer the base and head revisions, changed files, diff and
available test logs. Use the profiles below as subagents when supported, or
apply their checklists directly. Follow calls across file boundaries.

## Optimization matrix

| Change or risk | Reviewer | Evidence to collect |
| --- | --- | --- |
| Mesh baking, part transforms, bounds or moving boxes | [Geometry math](.github/agents/geometry-math.agent.md) | Rotated and scaled corners, bounds, per-part work |
| C++ kernels, compiler, generated Luau or ray buffers | [Tracer parity](.github/agents/tracer-parity.agent.md) | Fresh generation, C++ comparisons, shadow and thickness results |
| Probe sampling, visibility, cached links or colour propagation | [Probe lighting](.github/agents/probe-lighting.agent.md) | Sealed room, moving blocker, sparse RGB result |
| Actors, setup, queues, movement or cleanup | [Server health](.github/agents/server-health.agent.md) | Worst frame, near and full completion, progress under load |
| Light placement, glow, device cost, benchmarks or performance claims | [Rendering benchmarks](.github/agents/render-benchmarks.agent.md) | Comparable runs, visual checks, limits of the measurements |

Use all matching rows. For example, a new moving mesh path needs geometry, probe
and server review. Include rendering benchmarks for any speed claim. For a new
hot path, identify the owning row and extend its checks. For a docs-only change,
verify the claims and links without requiring unrelated Studio runs.

## Automated checks

[Rendering health](.github/workflows/rendering-health.yml) runs on pull requests,
pushes to main and manual dispatch. It runs deterministic tests. The Markdown
reviewers run when an agent host invokes them. Neither checks live players.

From the repository root on Linux with Python 3, Clang, a C++17 compiler
and the Luau CLI tools on PATH, run the relevant commands.

```sh
python3 engine/compiler/test_kernelc.py
python3 engine/compiler/kernelc.py engine/kernels/bvh.h | diff -u engine/generated/Bvh.luau -
python3 engine/compiler/kernelc.py engine/kernels/intersect.h | diff -u engine/generated/Intersect.luau -
python3 engine/compiler/kernelc.py engine/kernels/reflect.h | diff -u engine/generated/Reflect.luau -
python3 engine/tests/check_health.py
python3 bench/summarise.py --selftest
python3 engine/tests/check_downloads.py
```

The CLI harness uses temporary copies, exposes two private helpers and supplies
minimal Roblox services. It runs the generated kernels against the C++ checkers.
Studio rendering, Actor scheduling, memory and phone timings need separate
measurements. Follow [bench/README.md](bench/README.md) and use the source
under review. Check the version of packaged downloads before benchmarking them:
`check_downloads.py` compares their scripts with `src/`.

## Before shipping

A lead reviewer runs all of this before a large deliverable ships: a pull request
that changes `src/` or `engine/`, rebuilt downloads, or a performance claim. In
Claude Code that is the [release-health](.claude/agents/release-health.md)
subagent, and [CLAUDE.md](CLAUDE.md) says when to run it. Other agent hosts can
follow the same file. Ship only on its **SHIP** verdict, or when the maintainer
has accepted what it lists as unverified.

## Report and follow up

Each specialist returns one of **PASS**, **REGRESSION**, or **UNVERIFIED** for
each relevant check. Give the file and symbol, scenario, base → head result
with units, evidence or command, and the smallest fix or missing test.
Use **UNVERIFIED** for absent, noisy or mismatched data. A clean source review
alone cannot establish a speedup. Distinguish existing issues from new failures.

The lead reviewer combines findings, puts reproducible regressions first, and
reruns affected checks after fixes. Preserve the existing tests and tolerances.
For an intentional trade-off, include the reason, comparable measurements,
visual impact and updated tests and docs in the same change. Never relax a
test just to turn a failure green.
