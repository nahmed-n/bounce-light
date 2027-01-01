"""Exercise the production Luau and the existing C++ comparators without Studio.

Run with Python 3, luau, luau-compile and a C++17 compiler on PATH.
All adapters, logs and executables live in a temporary directory.
"""
import base64
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "engine"
TESTS = ENGINE / "tests"

# Make the original ModuleScript imports resolve to files in the CLI. The Studio
# tests return binary buffers. Encode them on the Python side after capture.
PRELUDE = """
local script = { Bvh = "./Bvh", RayTracer = "./RayTracer", SceneGeometry = "./SceneGeometry",
    BounceTracing = "./BounceTracing", Generated = { Bvh = "./Bvh" }, Intersect = "./Intersect" }
script.Parent = script
local game = { GetService = function()
    return { Base64Encode = function(_, bytes) return bytes end }
end }
local Color3 = { fromRGB = function(r, g, b) return { R = r/255, G = g/255, B = b/255 } end }
"""


def stage(folder):
    for name in ("Bvh", "Intersect"):
        generated = ENGINE / "generated" / f"{name}.luau"
        if name == "Bvh" and generated.read_bytes() != (ROOT / "src/Bvh.luau").read_bytes():
            raise SystemExit("src/Bvh.luau differs from engine/generated/Bvh.luau")
        shutil.copy(generated, folder)
    for name in ("RayTracer", "SceneGeometry", "BounceTracing", "init"):
        source = (ROOT / f"src/{name}.luau").read_text(encoding="utf8")
        # Expose private helpers only in these disposable test copies.
        if name in ("SceneGeometry", "init"):
            module, helper = ("SceneGeometry", "addPart") if name == "SceneGeometry" else ("BounceLight", "bounceOn")
            body, marker, tail = source.rpartition(f"return {module}")
            if not marker or tail.strip():
                raise SystemExit(f"Update the CLI adapter for src/{name}.luau")
            source = body + f"{module}.{helper} = {helper}\n" + marker + tail
        dest = "BounceLight" if name == "init" else name
        (folder / f"{dest}.luau").write_text(PRELUDE + source, encoding="utf8")
    shutil.copy(TESTS / "lighting_health.luau", folder)


def compare(folder, program, module, cases):
    exe = folder / program
    subprocess.run([os.environ.get("CXX", "c++"), "-std=c++17", "-O2", "-ffp-contract=off",
                    "-fno-strict-aliasing", TESTS / f"{program}.cpp", "-o", exe], check=True)
    test = (ENGINE / f"studio-tests/{module}.luau").read_text(encoding="utf8")
    (folder / "fixture.luau").write_text(PRELUDE + test, encoding="utf8")
    (folder / "run.luau").write_text('print(require("./fixture")(...))\n', encoding="utf8")
    for case in cases:
        args = [case] if case else []
        result = subprocess.check_output(["luau", "run.luau", "-a", *args], cwd=folder, timeout=120)
        header, tag, rest = result.partition(b"<data>")
        raw, end, tail = rest.rpartition(b"</data>")
        if not tag or not end or tail.strip():
            raise SystemExit(f"Malformed {module} output")
        print(header.decode(), flush=True)
        if module == "BvhTest" and b"shadow errors 0," not in header:
            raise SystemExit("Shadow and closest-hit rays disagree or shadow check missing")
        log = folder / "results.txt"
        log.write_bytes(header + tag + base64.b64encode(raw) + end)
        subprocess.run([exe, *args, log], check=True, timeout=120)


def main():
    files = [path for d in ("src", "bench", "engine", "phone-test") for path in (ROOT / d).rglob("*.luau")]
    subprocess.run(["luau-compile", "--null", *files], check=True)
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        stage(folder)
        subprocess.run(["luau", "lighting_health.luau"], cwd=folder, check=True, timeout=30)
        compare(folder, "compare", "KernelTest", ("sphere", "box", "triangle"))
        compare(folder, "compare_bvh", "BvhTest", ("",))
        compare(folder, "compare_thickness", "ThicknessTest", ("",))


if __name__ == "__main__":
    main()
