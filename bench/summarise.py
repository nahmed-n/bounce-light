# Summarises the lines printed by RunRange.client.luau. Other text is ignored, so
# a whole console log will do. Needs Python 3.8 or later and nothing else.
#   python bench/summarise.py log.txt      (or - to read from standard input)
#   python bench/summarise.py --selftest   (made-up data and the test order)
import math
import pathlib
import random
import re
import statistics
import sys

FIELDS = "round view position label range gpu50 gpu95 frame99 draws memory readings clipped changed".split()
WHOLE = {"round", "position", "draws", "readings", "clipped", "changed"}
LABELS = "ABC"
STEADY = 0.04  # ms; differences up to this count as noise
SAVING = 4.0  # % the street view must save


def read_runs(text):
    runs = []
    for line in text.splitlines():
        found = re.search(r"\bBLB (run|row|end)\b(.*)", line)
        if not found:
            continue
        kind, words = found[1], found[2].split()
        if kind == "run":
            runs.append({"info": dict(w.split("=", 1) for w in words if "=" in w), "rows": [], "ended": False})
        elif not runs:
            raise SystemExit("The log starts part-way through a run: there is no 'BLB run' line before the results.")
        elif kind == "end":
            runs[-1]["ended"] = True
        else:
            if len(words) < len(FIELDS):
                raise SystemExit(f"Cut-off line: {line.strip()}")
            row = dict(zip(FIELDS, words))
            for name in FIELDS:
                if name not in ("view", "label"):
                    row[name] = int(row[name]) if name in WHOLE else float(row[name])
            runs[-1]["rows"].append(row)
    return runs


def is_balanced(rows):
    """Each label equally often in each position."""
    seen = {}
    for row in rows:
        key = row["label"], row["position"]
        seen[key] = seen.get(key, 0) + 1
    return len(seen) == 9 and len(set(seen.values())) == 1


def compare(rows, label, field="gpu50"):
    """Change from A to this label within each round, so slow drift cancels out."""
    value = {(row["round"], row["label"]): row[field] for row in rows}
    rounds = sorted({row["round"] for row in rows})
    return [value[r, label] - value[r, "A"] for r in rounds if (r, label) in value and (r, "A") in value]


def problems(run):
    rows, info, found = run["rows"], run["info"], []
    expected = int(info.get("rounds", 0)) * 2 * len(LABELS)
    if not run["ended"] or len(rows) != expected:
        found.append(f"the run is incomplete: {len(rows)} of {expected} results")
    if len({(r["round"], r["view"], r["label"]) for r in rows}) != len(rows):
        found.append("some results appear twice")
    if any(not is_balanced([r for r in rows if r["view"] == view]) for view in {r["view"] for r in rows}):
        found.append("the order is not balanced")
    if any(r["changed"] for r in rows):
        found.append(f"something else changed the lights or clock during {sum(r['changed'] > 0 for r in rows)} results")
    if any(r["readings"] < 200 for r in rows):
        found.append("some results have fewer than 200 GPU readings")
    if int(info.get("dark", 0)):
        found.append(f"{info['dark']} lights are completely dark")
    return found


def summarise(run):
    info, rows = run["info"], run["rows"]
    print("Run: " + ", ".join(f"{k} {v}" for k, v in info.items()))
    faults = problems(run)
    for fault in faults:
        print("  WARNING: " + fault)
    if not rows:
        return
    same = len({r["range"] for r in rows}) == 1
    checks = []
    for view in sorted({r["view"] for r in rows}, reverse=True):
        mine = [r for r in rows if r["view"] == view]
        print(f"\n{view}: GPU p50 / p95, frame p99 (ms), draw calls, MB")
        for number in sorted({r["round"] for r in mine}):
            cells = [
                f"{r['label']} {r['range']:g}: {r['gpu50']:.3f} / {r['gpu95']:.3f}, {r['frame99']:.2f}, {r['draws']}, {r['memory']:.0f}"
                for r in sorted((r for r in mine if r["round"] == number), key=lambda r: r["label"])
            ]
            print(f"  round {number}  " + " | ".join(cells))
        typical = {}
        print("  middle of the rounds")
        for label in LABELS:
            one = [r for r in mine if r["label"] == label]
            if not one:
                continue
            typical[label] = {f: statistics.median(r[f] for r in one) for f in ("gpu50", "gpu95", "frame99", "draws", "memory", "clipped")}
            t = typical[label]
            print(
                f"    {label} {one[0]['range']:g} studs: {t['gpu50']:.3f} / {t['gpu95']:.3f}, {t['frame99']:.2f}, "
                f"{t['draws']:g}, {t['memory']:.0f}; {t['clipped']:g} lights at full brightness"
            )
        if "A" not in typical:
            continue
        for label in LABELS[1:]:
            changes = compare(mine, label)
            if not changes:
                continue
            change = statistics.mean(changes)
            error = statistics.stdev(changes) / math.sqrt(len(changes)) if len(changes) > 1 else math.nan
            base = statistics.mean(r["gpu50"] for r in mine if r["label"] == "A") or math.nan
            percent = 100 * change / base
            lower = sum(c < 0 for c in changes)
            tail = statistics.mean(compare(mine, label, "gpu95"))
            print(
                f"  {label} against A: GPU p50 {change:+.3f} ms ({percent:+.1f}%), standard error {error:.3f}, "
                f"lower in {lower} of {len(changes)} rounds; p95 {tail:+.3f} ms"
            )
            if not same:
                if view == "street":
                    checks.append((label, f"street p50 falls by {SAVING:g}% or more", percent <= -SAVING))
                    checks.append((label, "street p50 is lower in 5 of 6 rounds", lower * 6 >= len(changes) * 5))
                else:
                    checks.append((label, f"overhead p50 rises by at most {STEADY} ms", change <= STEADY))
                checks.append((label, f"{view} p95 rises by at most {STEADY} ms", tail <= STEADY))
        if same:
            middles = [t["gpu50"] for t in typical.values()]
            widest = max(middles) - min(middles)
            checks.append(("", f"{view}: labels differ by {widest:.3f} ms, at most {STEADY} allowed", widest <= STEADY + 1e-9))
    print("\nChecks" + (" (same range three times, so any difference is noise)" if same else " (speed only; also look at brightness and circles)"))
    if faults or min(r["gpu50"] for r in rows) <= 0:
        print("  NOT JUDGED: fix the warnings first" if faults else "  NOT JUDGED: this device doesn't report GPU time")
        return
    for label, text, passed in checks:
        print(f"  {'PASS' if passed else 'FAIL'}  {label + ': ' if label else ''}{text}")


# ---------- self test ----------
def read_orders():
    source = (pathlib.Path(__file__).resolve().parent / "RunRange.client.luau").read_text(encoding="utf8")
    table = re.search(r"^local ORDERS\b.*?= \{(.*)\}$", source, re.M)[1]
    return [[int(n) for n in re.findall(r"\d", part)] for part in re.findall(r"\{([^{}]*)\}", table)]


def make_log(rng, orders, planted, wobble, frames=300):
    """A made-up run: skewed frame noise, rare spikes, drift, and a random offset
    (standard deviation `wobble` ms) that stays for a whole setting."""
    lines = ["12:00:01 BLB run mode=unchanged ranges=60/57/54 rounds=6 frames=300 dark=0"]
    drift = rng.uniform(-0.3, 0.3)
    step = 0
    for number, order in enumerate(orders, 1):
        for view, base in (("street", 2.1), ("overhead", 2.0)):
            for position, choice in enumerate(order, 1):
                level = base + planted[choice - 1] + drift * step / 36 + rng.gauss(0, wobble)
                gpu = sorted(
                    level + rng.gauss(0, 0.1) + rng.expovariate(1 / 0.05) + (rng.uniform(0.5, 3) if rng.random() < 0.03 else 0)
                    for _ in range(frames)
                )
                p50, p95 = (gpu[math.ceil(frames * share) - 1] for share in (0.5, 0.95))
                lines.append(
                    f"12:00:02 BLB row {number} {view} {position} {LABELS[choice - 1]} {(60, 57, 54)[choice - 1]} "
                    f"{p50:.4f} {p95:.4f} 16.900 9 800.0 {frames} 0 0 - Client"
                )
                step += 1
    return "\n".join(lines + ["BLB end"])


def selftest():
    good = True

    def check(passed, text):
        nonlocal good
        good = good and passed
        print(("PASS  " if passed else "FAIL  ") + text)

    orders = read_orders()
    counts = {(label, place): sum(order[place] == label for order in orders) for label in (1, 2, 3) for place in range(3)}
    check(len(orders) == 6 and set(counts.values()) == {2}, f"each range is in each position twice over {len(orders)} rounds")

    rng = random.Random(1)
    print("A planted 0.10 ms drop, 200 made-up runs at each level of offset between settings:")
    for wobble, must_pass in ((0.0, True), (0.005, True), (0.01, True), (0.02, False), (0.04, False)):
        errors = []
        for _ in range(200):
            run = read_runs(make_log(rng, orders, (0, -0.10, 0), wobble))[0]
            if problems(run):
                raise SystemExit(f"FAIL  made-up run rejected: {problems(run)}")
            street = [r for r in run["rows"] if r["view"] == "street"]
            errors.append(abs(statistics.mean(compare(street, "B")) + 0.10))
        within = sum(e <= 0.02 for e in errors)
        text = f"offset {wobble:.3f} ms: {within} of 200 within 0.02 ms, worst error {max(errors):.3f} ms"
        if must_pass:
            check(within >= 190, text + " (needs 190)")
        else:
            print("      " + text)
    raise SystemExit(0 if good else 1)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("usage: python bench/summarise.py log.txt | - | --selftest")
    if sys.argv[1] == "--selftest":
        selftest()
    log = sys.stdin.read() if sys.argv[1] == "-" else pathlib.Path(sys.argv[1]).read_text(encoding="utf-8-sig", errors="replace")
    runs = read_runs(log)
    if not runs:
        raise SystemExit("No benchmark results found.")
    for number, one in enumerate(runs):
        if number:
            print("\n" + "=" * 72)
        summarise(one)
