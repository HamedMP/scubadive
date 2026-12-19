#!/bin/bash
# Add a Finder installer to an existing, notarized Mac release.
set -euo pipefail
if [[ $# != 2 || $(uname -s) != Darwin ]]; then
    echo "Usage on macOS: $0 /path/to/Scubadive.app /output/directory" >&2
    exit 1
fi
app="$(cd "$(dirname "$1")" && pwd)/Scubadive.app"
[[ $(basename "$1") == Scubadive.app && -d "$app" && ! -L "$app" ]]
mkdir -p "$2"
out=$(cd "$2" && pwd)
name=Scubadive-macOS-arm64.dmg
for file in "$name" "$name.sha256" layout.png; do
    if [[ -e "$out/$file" ]]; then
        echo "Choose a fresh output directory. $file already exists." >&2
        exit 1
    fi
done
cd "$(dirname "$0")"
codesign --verify --deep --strict --all-architectures "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"
[[ $(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist") == dev.scubadive.menu ]]
[[ $(lipo -archs "$app/Contents/MacOS/ScubadiveMenu") == arm64 ]]

work=$(mktemp -d "$out/.dmg.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
python3 -m venv "$work/venv"
python="$work/venv/bin/python"
"$python" -m pip install --quiet --disable-pip-version-check --only-binary=:all: --require-hashes -r requirements.txt
swift Backdrop.swift "$app/Contents/Resources" "$work"
tiffutil -cathidpicheck "$work/water.png" "$work/water@2x.png" -out "$work/water.tiff"
"$python" build.py "$app" "$work/$name"
mv "$work/$name" "$work/layout.png" "$out/"
cd "$out"
shasum -a 256 "$name" >"$name.sha256"
shasum -a 256 -c "$name.sha256"
