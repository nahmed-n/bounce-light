# Puts the current scripts into BounceLightPhoneTest.rbxlx. Run it after changing
# anything in src/ or in this folder:  python phone-test/update.py
import pathlib
import re

HERE = pathlib.Path(__file__).resolve().parent
SRC = HERE.parent / "src"
PLACE = HERE / "BounceLightPhoneTest.rbxlx"

files = {path.name.split(".")[0]: path for path in SRC.glob("*.luau")}
files["BounceLight"] = files.pop("init")
files["TestServer"] = HERE / "TestServer.server.luau"
files["TestClient"] = HERE / "TestClient.client.luau"

place = PLACE.read_text(encoding="utf8")
for name, path in files.items():
    source = path.read_text(encoding="utf8")
    assert "]]>" not in source, path
    pattern = re.compile(r'(<string name="Name">' + name + r'</string>(?:(?!<Item ).)*?<!\[CDATA\[).*?(\]\]>)', re.S)
    place, count = pattern.subn(lambda m: m[1] + source + m[2], place)
    assert count == 1, f"{name}: found {count} times"
PLACE.write_text(place, encoding="utf8", newline="\n")
print(f"updated {len(files)} scripts")
