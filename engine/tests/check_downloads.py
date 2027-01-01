"""Check that the files people download hold the same scripts as the source.

Run from anywhere with Python 3:  python3 engine/tests/check_downloads.py
"""
from pathlib import Path
import re
import struct

ROOT = Path(__file__).resolve().parents[2]
MODEL = ROOT / "BounceLight.rbxm"
PLACE = ROOT / "phone-test/BounceLightPhoneTest.rbxlx"


def tidy(text):
    return text.replace("\r\n", "\n")


def read(path):
    return tidy(path.read_bytes().decode("utf8"))


def unpack(data, size):
    """LZ4, as used inside .rbxm files."""
    out, at = bytearray(), 0

    def length(short):
        nonlocal at
        total = short
        while short == 15:
            byte = data[at]
            at += 1
            total += byte
            if byte != 255:
                break
        return total

    while at < len(data):
        token = data[at]
        at += 1
        count = length(token >> 4)
        out += data[at:at + count]
        at += count
        if at >= len(data):
            break
        back = struct.unpack_from("<H", data, at)[0]
        at += 2
        for _ in range(length(token & 15) + 4):
            out.append(out[-back])
    if len(out) != size:
        raise SystemExit("BounceLight.rbxm is damaged")
    return bytes(out)


def string(data, at):
    size = struct.unpack_from("<I", data, at)[0]
    return data[at + 4:at + 4 + size], at + 4 + size


def model_scripts():
    data, at, counts, values = MODEL.read_bytes(), 32, {}, {}
    while at < len(data):
        name = data[at:at + 4]
        packed, size = struct.unpack_from("<II", data, at + 4)
        chunk = data[at + 16:at + 16 + (packed or size)]
        at += 16 + (packed or size)
        if name not in (b"INST", b"PROP"):
            continue
        if chunk[:4] == b"\x28\xb5\x2f\xfd":
            raise SystemExit("BounceLight.rbxm uses Zstandard, which this check can't read")
        chunk = unpack(chunk, size) if packed else chunk
        kind = struct.unpack_from("<I", chunk)[0]
        label, pos = string(chunk, 4)
        if name == b"INST":
            counts[kind] = struct.unpack_from("<I", chunk, pos + 1)[0]
        elif label in (b"Name", b"Source"):
            pos, items = pos + 1, []
            for _ in range(counts[kind]):
                item, pos = string(chunk, pos)
                items.append(tidy(item.decode("utf8")))
            values[kind, label] = items
    return {name: source for (kind, label), sources in values.items() if label == b"Source"
            for name, source in zip(values[kind, b"Name"], sources)}


def place_scripts():
    found = re.findall(r'<string name="Name">([^<]*)</string>(?:(?!<Item ).)*?<!\[CDATA\[(.*?)\]\]>', read(PLACE), re.S)
    return dict(found)


def check(title, found, wanted):
    wrong = [name for name in sorted(wanted) if found.get(name) != wanted[name]]
    extra = sorted(set(found) - set(wanted))
    print(f"{title}: {len(wanted) - len(wrong)} of {len(wanted)} scripts match the source")
    for name in wrong:
        print(f"  {name}: {'different' if name in found else 'missing'}")
    for name in extra:
        print(f"  {name}: not in the source")
    return not wrong and not extra


def main():
    source = {path.name.split(".")[0]: read(path) for path in (ROOT / "src").glob("*.luau")}
    source["BounceLight"] = source.pop("init")
    test = {name: read(next((ROOT / "phone-test").glob(f"{name}.*.luau"))) for name in ("TestServer", "TestClient")}
    fine = check("BounceLight.rbxm", model_scripts(), source)
    fine = check("Phone test place", place_scripts(), source | test) and fine
    if not fine:
        raise SystemExit("Rebuild the downloads before shipping")


if __name__ == "__main__":
    main()
