"""Produce a drag-to-install image without using Finder or Apple Events."""

import hashlib
import os
from pathlib import Path
import subprocess
import sys

import dmgbuild
from ds_store import DSStore

app, output = map(Path, sys.argv[1:])
art = output.with_name("water.tiff")
icons = {app.name: (124, 198), "Applications": (486, 198)}
size = (610, 344)
notices = ["LICENSE", "THIRD_PARTY.md", "notices", "qr-license.txt"]


def run(*args):
    subprocess.run(args, check=True)


def check(condition, message):
    if not condition:
        raise SystemExit(message)


def contents(root):
    # WebRTC uses framework symlinks. Compare targets without recursing
    # into aliases or silently dropping paths because of a directory loop.
    entries = {}
    for item in root.rglob("*"):
        path = item.relative_to(root)
        if item.is_symlink():
            entries[path] = ("link", os.readlink(item))
        elif item.is_dir():
            entries[path] = ("folder",)
        else:
            with item.open("rb") as stream:
                entries[path] = ("file", hashlib.file_digest(stream, "sha256").digest())
    return entries


# Keep the entire license tree and its relative links intact. Only the two
# drag targets are visible in a default Finder view.
licenses = output.with_name(".Licenses")
licenses.mkdir()
for name in notices:
    run("/usr/bin/ditto", app.parent / name, licenses / name)

dmgbuild.build_dmg(
    str(output), "Scubadive", lookForHiDPI=False,
    settings={
        "format": "UDZO",
        "filesystem": "HFS+",
        "files": [str(app), str(licenses)],
        "symlinks": {"Applications": "/Applications"},
        "icon": str(app / "Contents/Resources/Scubadive.icns"),
        "background": str(art),
        "window_rect": ((160, 120), size),
        "icon_locations": icons,
        "icon_size": 120,
        "text_size": 15,
    },
)

# Validate what users receive, not just the input directory.
run("hdiutil", "verify", "-quiet", output)
mount = output.with_name("check")
mount.mkdir()
run("hdiutil", "attach", "-readonly", "-nobrowse", "-quiet", "-mountpoint", mount, output)
try:
    check({f.name for f in mount.iterdir() if not f.name.startswith(".")} == set(icons),
          "Unexpected visible files")
    check(os.readlink(mount / "Applications") == "/Applications", "Broken Applications link")
    installed = mount / app.name
    run("codesign", "--verify", "--deep", "--strict", "--all-architectures", installed)
    run("xcrun", "stapler", "validate", installed)
    run("spctl", "--assess", "--type", "execute", "--verbose=2", installed)
    check(contents(app) == contents(installed), "App payload changed")
    check(contents(licenses) == contents(mount / licenses.name), "Notices changed")
    run("cmp", art, mount / ".background.tiff")
    with DSStore.open(str(mount / ".DS_Store"), "r") as db:
        for name, point in icons.items():
            check(tuple(db[name]["Iloc"]) == point, f"Unexpected icon position for {name}")
        view = db["."]["icvp"]
        check(view["backgroundType"] == 2 and view["backgroundImageAlias"], "Missing backdrop")
        check(view["iconSize"] == 120 and view["arrangeBy"] == "none", "Incorrect icon layout")
        window = db["."]["bwsp"]
        check("610, 344" in window["WindowBounds"] and not window["ShowToolbar"], "Incorrect window")
    print("Verified installer layout, Applications link, notices and stapled application.")
finally:
    run("hdiutil", "detach", "-quiet", mount)
