# The ray tracing engine

The tracer is written in a small, restricted C++ dialect and converted to Luau by `kernelc`. That lets you test lighting maths at full speed on a PC and check the Luau gives the same answers.

**You don't need any of this to use BounceLight.** It's for changing the tracer.

| Folder | What's in it |
|---|---|
| `kernels/` | The C++: `bvh.h` is the tracer, `reflect.h` is the picture side of reflections, `dialect.h` lists what kernels may use |
| `compiler/` | `kernelc.py` and its tests |
| `generated/` | The Luau it writes |
| `studio-tests/` | Modules that run the tests in Studio |
| `tests/` | C++ programs that check Studio's results |

## Changing the tracer

You need Python 3 and [LLVM](https://releases.llvm.org/), which includes Clang.

```powershell
python compiler\kernelc.py kernels\bvh.h -o generated\Bvh.luau
```

Then copy `generated/Bvh.luau` over `src/Bvh.luau`. Edit the C++, never the generated file.

## What the compiler accepts

- `float`, `int`, `vec3`, `bool`, `constexpr` values, and structs of `float`, `int` and `vec3`.
- `if`, `while`, `for`, `break`, `continue`, `return`, and calls to functions defined above.
- `View<T>` for arrays the caller owns, and small fixed-size local arrays. A local array is one shared buffer, so kernels must never yield.
- `divideDown(a, b)` for whole-number division, because C++ and Luau round differently.
- `roundDown(a)` and `asFloat(i)` to go between `float` and `int`.

Anything else stops with the file, line and reason. Maths is never reordered.

## Testing

```powershell
python compiler\test_kernelc.py
```

To compare Luau with C++:

1. Run `build.bat`, which needs Microsoft's C++ Build Tools. Keep the folder path short.
2. In Studio, make a folder in `ServerStorage` holding `BvhTest`, `KernelTest`, `Intersect` (all from `studio-tests/`) and a folder called `Generated` with `Bvh` from `generated/`.
3. Run `require(...BvhTest)()` and save the text it returns to a file. It's about a million characters, so print it in pieces of 800.
4. Run `out\compare_bvh.exe <file>`.

To test the `thickness` kernel, do the same with `ThicknessTest` and `out\compare_thickness.exe <file>`.

Last tracer result: the same triangle on all 100,000 rays, at most 0.00003 studs apart, and no wrong answers on 10,000 rays checked against every triangle.

### Three studies

- `tests/range_model.py` models how shorter light ranges change overlap and brightness.
- `tests/soft_sun.cpp` tests four rays toward the sun instead of one. It gave slightly steadier lights only with a sun much bigger than the real one, and cost four times the tracing, so it was not added.
- `tests/second_bounce.cpp` compares ways to follow light for more than one bounce with a path tracer. Tracing a second bounce did not pass its test. Checking how much sky each surface sees during setup, then borrowing light from nearby probes, cut the error from 66% to 12% on fresh scenes with no extra rays at each update. The package has this as the `FullBounces` option, with one sky ray per surface. In a test building with four rooms, all 36 lights matched the C++ by day and by night, to within rounding.

### Thickness

`thickness` measures how much solid a ray passes through. `src/LightMasks.luau` uses it to work out how light shines through thin objects. `tests/translucency_meshes.py` makes the candle, leaf and statue used to test that, in Blender, and `tests/translucency_reference.cpp` checks the glow against a physical light simulation.

| Check | Result |
|---|---|
| C++ against Luau, 200,000 rays in two shapes | At most 0.000002 studs apart |
| Against every triangle in double precision, 20,000 rays | No wrong answers on either side |
| Against the exact sphere formula | Error shrinks 3.9 times each time the triangles halve in size (4 expected); 0.0017 studs at 49,152 triangles |
| Rays refused for clipping an edge | None |
| A shape with 1 in 50 triangles missing | 2,324 of 100,000 rays refused, but 14 wrong answers got through |
| Time | About 20 us per ray in Studio, 1.9 us in C++, on 12,288 triangles |

The last check but one means meshes must be tested for holes before they are used.

### Reflections

`reproject` moves an old reflection to where the camera is now, and `paint` turns it into pixels. `out\compare_reflect.exe <file>` writes 8 cases with the answers the C++ gives. `ReflectTest` takes that file as a buffer and checks the Luau against them: at most 0.00004 apart, and the same bytes in every pixel. `tests/check_health.py` runs both on every pull request. It fails if they are more than 0.0001 apart, or if more than 1 byte in 1,000 differs or any by more than 1.

`KernelTest` and `out\compare.exe` do the same for the three small kernels in `intersect.h`.
