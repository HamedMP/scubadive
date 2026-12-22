#!/bin/bash
# Opt-in macOS device check. Use the same identity as the locally installed
# developer build. The disposable app never reads a project key or call history.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -s) != Darwin || ${1:-} != --open-2048 || -z ${2:-} ]]; then
    echo 'Usage on an idle Mac: scripts/eval-live-browser.sh --open-2048 <Developer-ID-identity>' >&2
    exit 2
fi
installed="$HOME/Applications/Scubadive.app"
codesign --verify --deep --strict "$installed"
mkdir -p target
work=$(mktemp -d "$PWD/target/browser-eval.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/Scubadive.app"
mkdir -p "$app/Contents/MacOS"
cp mac/Menu/Info.plist "$app/Contents/"
cp mac/Menu/*.swift "$work/"
sed 's/^@main @MainActor$/@MainActor/' mac/Menu/Menu.swift >"$work/Menu.swift"
sed 's/static let shared = LiveHistory()/static let shared = sample()/' mac/Menu/LiveHistory.swift >"$work/LiveHistory.swift"
grep -q 'static let shared = sample()' "$work/LiveHistory.swift"
cat tests/PreviewHistory.swift >>"$work/LiveHistory.swift"
cat tests/BrowserDeviceEval.swift >>"$work/LiveSession.swift"
framework=$(./mac/Menu/framework.sh)
xcrun swiftc -j 5 -parse-as-library -swift-version 5 -target arm64-apple-macosx14.0 \
    -F "$framework" -import-objc-header "$framework/../ios-arm64/WebRTC.framework/Headers/RTCAudioDevice.h" \
    -Xlinker -rpath -Xlinker "$installed/Contents/Frameworks" \
    ios/Scubadive/CanvasVector.swift mac/AudioDevices.swift "$work"/*.swift -o "$app/Contents/MacOS/ScubadiveMenu"
codesign --force --options runtime --sign "$2" --timestamp=none "$app"
codesign --verify --deep --strict "$app"
"$app/Contents/MacOS/ScubadiveMenu"
