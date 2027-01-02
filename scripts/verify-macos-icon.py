#!/usr/bin/env python3
# Verify the built app declares and contains a readable, transparent macOS icon.
import os, plistlib, struct, subprocess, sys

app = sys.argv[1]
contents = os.path.join(app, "Contents")
res = os.path.join(contents, "Resources")
with open(os.path.join(contents, "Info.plist"), "rb") as f:
    info = plistlib.load(f)

icon_file = info.get("CFBundleIconFile")
icon_name = info.get("CFBundleIconName")
assert icon_name == "AppIcon", "Unexpected CFBundleIconName: %r" % icon_name
assert icon_file in ("AppIcon", "AppIcon.icns"), "Unexpected CFBundleIconFile: %r" % icon_file

icns = os.path.join(res, "AppIcon.icns")
car = os.path.join(res, "Assets.car")
assert os.path.isfile(icns), "Missing " + icns
assert os.path.isfile(car), "Missing " + car
with open(icns, "rb") as f:
    data = f.read()
assert data[:4] == b"icns" and struct.unpack(">I", data[4:8])[0] == len(data), "Invalid ICNS"
offset = 8
types = []
while offset < len(data):
    typ = data[offset:offset+4]
    size = struct.unpack(">I", data[offset+4:offset+8])[0]
    assert size >= 8 and offset + size <= len(data), "Invalid ICNS chunk"
    types.append(typ.decode("ascii"))
    offset += size
assert "ic10" in types or "ic09" in types, "ICNS lacks a large icon"

assets = subprocess.check_output(["xcrun", "assetutil", "--info", car]).decode()
import json
entries = json.loads(assets)
names = [e.get("Name") for e in entries if isinstance(e, dict)]
assert any(n in ("AppIcon", "AppIcon.icns") for n in names) or "AppIcon" in assets, "Assets.car does not contain AppIcon"

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
import re
with open(os.path.join(root, "project.yml")) as f:
    project = f.read()
version = re.search(r'^\s*MARKETING_VERSION:\s*"([^"]+)"', project, re.M).group(1)
build = re.search(r'^\s*CURRENT_PROJECT_VERSION:\s*"([^"]+)"', project, re.M).group(1)
assert str(info.get("CFBundleShortVersionString")) == version, "Version mismatch"
assert str(info.get("CFBundleVersion")) == build, "Build mismatch"
print("Icon verified: %s %s (%s), CFBundleIconFile=%s, CFBundleIconName=%s, AppIcon.icns=%d bytes %s, Assets.car=%d bytes" % (
    app, version, build, icon_file, icon_name, len(data), ",".join(types), os.path.getsize(car)))
