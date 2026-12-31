"""Estimates what a shorter light range does to the floor under a grid of lights.

    python engine/tests/range_model.py            the tables
    python engine/tests/range_model.py --source   also check that src/init.luau
                                                  still gives 29b9955's range and scale

Roblox doesn't publish its falloff curve, so this tries several and reports the
spread. It is a warning of what to look for in Studio, not a prediction. The floor
is flat and endless, with equal lights, no walls and no tone mapping.

--source evaluates the Luau expressions as Python. It doesn't run Luau, and it is
meant to fail once RANGE_CAP is lowered on purpose.
"""
import math
import pathlib
import re
import subprocess
import sys

BASE = 60
CAPS = (60, 57, 54)
FLAG = 2.0  # points of extra ripple
BEFORE = "29b9955"

# Brightness at a fraction u of the range, and distance d in studs. All reach 0 at u = 1.
CURVES = {
    "linear": lambda u, d: 1 - u,
    "squared": lambda u, d: (1 - u) ** 2,
    "parabola": lambda u, d: 1 - u * u,
    "smooth": lambda u, d: (1 - u * u) ** 2,
    "inverse square": lambda u, d: (1 - u**4) ** 2 / (d * d + 1),
}


# These three copy src/init.luau
def height_for(spacing):
    return min(spacing * 0.7, 16)


def range_for(spacing, cap):
    return min(spacing * 2.6, cap)


def scale_for(spacing, reach):
    return 1.8 / (1 + 0.79 * max(reach / spacing - 1.05, 0))


def floor(curve, pitch, height, reach, steps=24, extra=1):
    """Mean brightness and ripple in % over one cell in the middle of the grid.

    A quarter cell is enough, by symmetry. `extra` is rings of lights beyond the
    last one that can reach the cell."""
    rings = math.ceil(reach / pitch) + extra
    spots = [i * pitch for i in range(-rings, rings + 1)]
    total = weights = 0.0
    low, high = math.inf, 0.0
    for i in range(steps + 1):
        x = pitch / 2 * i / steps
        for k in range(steps + 1):
            z = pitch / 2 * k / steps
            light = 0.0
            for a in spots:
                for b in spots:
                    d = math.sqrt((x - a) ** 2 + (z - b) ** 2 + height**2)
                    if d < reach:
                        light += curve(d / reach, d) * height / d  # the floor's cosine
            weight = (0.5 if i in (0, steps) else 1) * (0.5 if k in (0, steps) else 1)
            total += weight * light
            weights += weight
            low, high = min(low, light), max(high, light)
    mean = total / weights
    return mean, 100 * (high - low) / mean


def mean_by_integral(curve, pitch, height, reach, steps=20000):
    """The same mean from one light's total: an independent check on floor()."""
    edge = math.sqrt(reach**2 - height**2)
    total = 0.0
    for i in range(steps):
        r = edge * (i + 0.5) / steps
        d = math.hypot(r, height)
        total += curve(d / reach, d) * height / d * 2 * math.pi * r
    return total * edge / steps / pitch**2


failures = []


def check(name, passed, detail):
    print(f"  {'PASS' if passed else 'FAIL'}  {name}: {detail}")
    if not passed:
        failures.append(name)


def arithmetic():
    print("Arithmetic at spacing 24, height 16")
    for cap, area, rise in ((57, 10.5, 4.8), (54, 20.5, 10.1)):
        cut = 100 * (1 - (cap**2 - 16**2) / (BASE**2 - 16**2))
        up = 100 * (scale_for(24, cap) / scale_for(24, BASE) - 1)
        check(f"{cap} ground area cut", abs(cut - area) <= 0.1, f"{cut:.2f}% (expected {area})")
        check(f"{cap} scale rise", abs(up - rise) <= 0.1, f"{up:.2f}% (expected {rise})")


def accuracy():
    print("\nAccuracy, worst over every curve, setting and range")
    finer = wider = integral = 0.0
    for spacing, pitch in SETTINGS:
        height = height_for(spacing)
        for reach in sorted({range_for(spacing, cap) for cap in CAPS}):
            for curve in CURVES.values():
                mean, ripple = floor(curve, pitch, height, reach)
                mean2, ripple2 = floor(curve, pitch, height, reach, steps=48)
                mean3, ripple3 = floor(curve, pitch, height, reach, extra=3)
                exact = mean_by_integral(curve, pitch, height, reach)
                finer = max(finer, abs(ripple - ripple2), 100 * abs(mean / mean2 - 1))
                wider = max(wider, abs(ripple - ripple3), 100 * abs(mean / mean3 - 1))
                integral = max(integral, 100 * abs(mean2 / exact - 1))
    check("twice as fine a sample", finer <= 0.1, f"changes ripple or mean by at most {finer:.4f} points")
    check("two more rings of lights", wider <= 1e-9, f"changes them by at most {wider:.1e} points")
    check("mean against an integral", integral <= 0.1, f"differs by at most {integral:.4f}%")


# Spacing asked for, and the real pitch. The last is the 160-stud phone test floor
# at 24: only 6 lights fit, so they sit 26.7 apart but are set up as if 24.
SETTINGS = ((14, 14), (20, 20), (24, 24), (30, 30), (24, 160 / 6))


def tables():
    print("\nRipple is (max - min) / mean. Compensation scales every light alike, so it")
    print("can't change ripple. Brightness is the change in the mean against 60.")
    flagged = {}
    for spacing, pitch in SETTINGS:
        height = height_for(spacing)
        reaches = [range_for(spacing, cap) for cap in CAPS]
        print(f"\nSpacing {spacing}, real pitch {pitch:.1f}, height {height:.1f}, ranges "
              + " / ".join(f"{r:.1f}" for r in reaches))
        if len(set(reaches)) == 1:
            ripples = [floor(c, pitch, height, reaches[0])[1] for c in CURVES.values()]
            print(f"  The cap changes nothing. Ripple {min(ripples):.1f} to {max(ripples):.1f}%")
            continue
        print(f"  {'curve':<15}{'ripple 60':>10}{'57':>7}{'54':>7}   {'as is 57':>9}{'54':>7}   {'compensated 57':>15}{'54':>7}")
        for name, curve in CURVES.items():
            results = [floor(curve, pitch, height, r) for r in reaches]
            mean, ripple = results[0]
            plain, fixed = [], []
            for cap, r, (m, p) in zip(CAPS, reaches, results):
                plain.append(100 * (m / mean - 1))
                fixed.append(100 * (m / mean * scale_for(spacing, r) / scale_for(spacing, reaches[0]) - 1))
                if p - ripple > FLAG:
                    flagged.setdefault((spacing, round(pitch, 1), cap), []).append(f"{name} +{p - ripple:.1f}")
            print(f"  {name:<15}{ripple:>10.1f}{results[1][1]:>7.1f}{results[2][1]:>7.1f}   "
                  f"{plain[1]:>+9.1f}{plain[2]:>+7.1f}   {fixed[1]:>+15.1f}{fixed[2]:>+7.1f}")
    print(f"\nFlagged, for more than {FLAG:.0f} points of extra ripple under any curve:")
    for (spacing, pitch, cap), why in flagged.items():
        print(f"  {cap} at spacing {spacing}, pitch {pitch}: {', '.join(why)}")
    if not flagged:
        print("  none")


def clipping():
    print("\nThe 0.8 clip, spacing 24. Lights near it can't be fully compensated.")
    print("Every light at the same level; mean change against 60, lowest to highest curve.")
    means = {(n, cap): floor(c, 24, 16, cap)[0] for n, c in CURVES.items() for cap in CAPS}
    print(f"  {'unclipped level at 60':<24}{'57':>18}{'54':>18}")
    for level in (0.40, 0.72, 0.76, 0.80, 1.20):
        row = f"  {level:<24.2f}"
        for cap in CAPS[1:]:
            rise = scale_for(24, cap) / scale_for(24, BASE)
            gain = min(level * rise, 0.8) / min(level, 0.8)
            changes = [100 * (means[n, cap] / means[n, BASE] * gain - 1) for n in CURVES]
            row += f"{f'{min(changes):+.1f} to {max(changes):+.1f}%':>18}"
        print(row)
    for cap in CAPS[1:]:
        print(f"  At {cap}, clipping starts for lights at {0.8 * scale_for(24, BASE) / scale_for(24, cap):.3f} or more at 60")


def cost():
    print("\nESTIMATES only: 0.68 of the 2.10 ms is lights. Target 1.974 to 2.016 ms.")
    for cap in CAPS[1:]:
        for name, left in (
            ("ground area", (cap**2 - 16**2) / (BASE**2 - 16**2)),
            ("lit volume", (cap / BASE) ** 3),
        ):
            saved = 0.68 * (1 - left)
            total = 2.10 - saved
            verdict = "misses" if total > 2.016 else "reaches" if total >= 1.974 else "beats"
            print(f"  {cap}, if cost follows {name:<12} saves {saved:.3f} ms, leaving {total:.3f} ms: {verdict} the target")


def formulas(source):
    """Range, scale and warning as functions of spacing, read from the Luau text."""
    values = {n: float(v) for n, v in re.findall(r"^local ([A-Z_]+): number = ([\d.]+)", source, re.M)}
    values.update(min=min, max=max, strength=1.0)
    found = []
    for pattern in (r"local range: number = (.+)", r"local scale: number = (.+)", r"if (spacing > \w+) then"):
        matches = re.findall(pattern, source)
        assert len(matches) == 1, f"expected one match for {pattern}, found {len(matches)}"
        found.append(compile(matches[0].replace("math.", ""), "init.luau", "eval"))

    def run(spacing):
        names = dict(values, spacing=float(spacing))
        names["range"] = eval(found[0], names)
        return names["range"], eval(found[1], names), eval(found[2], names)

    return run


def source_check():
    print(f"\nsrc/init.luau against {BEFORE}, spacing 10 to 80")
    root = pathlib.Path(__file__).resolve().parents[2]
    now = (root / "src/init.luau").read_text(encoding="utf-8")
    old = subprocess.run(["git", "-C", str(root), "show", f"{BEFORE}:src/init.luau"],
                         capture_output=True, check=True).stdout.decode("utf-8")
    before, after = formulas(old), formulas(now)
    pairs = [(before(s), after(s)) for s in range(10, 81)]
    for i, name in enumerate(("range", "scale")):
        worst = max(abs(a[i] - b[i]) for a, b in pairs)
        check(name, worst == 0, f"largest difference {worst} over {len(pairs)} spacings")
    check("warning", all(a[2] == b[2] for a, b in pairs), "same spacings warn")
    model = max(max(abs(b[0] - range_for(s, 60)), abs(b[1] - scale_for(s, b[0])))
                for s, (_, b) in zip(range(10, 81), pairs))
    check("this model's copy", model == 0, f"largest difference {model}")
    # Lowering the cap must move the range and leave the warning alone
    lowered, count = re.subn(r"(local RANGE_CAP: number = )\d+", r"\g<1>54", now)
    assert count == 1
    trial = [formulas(lowered)(s) for s in range(10, 81)]
    moved = [s for s, t, (a, _) in zip(range(10, 81), trial, pairs) if t[0] != a[0]]
    check("a trial cap of 54", moved == list(range(21, 81)) and all(t[2] == a[2] for t, (a, _) in zip(trial, pairs)),
          f"moves the range from spacing {moved[0]} up, same spacings warn")


arithmetic()
accuracy()
tables()
clipping()
cost()
if "--source" in sys.argv:
    source_check()
print(f"\n{'FAILED: ' + ', '.join(failures) if failures else 'All checks passed'}")
sys.exit(bool(failures))
