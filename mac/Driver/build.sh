#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ $(uname -s) != Darwin ]]; then
    echo "Build Scubadive Mic on macOS with the Apple command line tools." >&2
    exit 1
fi
root=mac/Driver
driver=target/release/Scubadive.driver
mkdir -p "$driver/Contents/MacOS" "$driver/Contents/Resources"
plutil -lint "$root/Info.plist"
cp "$root/Info.plist" "$driver/Contents/"
flags=(-std=c11 -O2 -Wall -Wextra -Wno-unused-parameter -target arm64-apple-macos14.0 -framework CoreFoundation -framework CoreAudio)
xcrun clang "${flags[@]}" -bundle -fvisibility=hidden "$root/Scubadive.c" -o "$driver/Contents/MacOS/Scubadive"
codesign --force --sign - "$driver"
codesign --verify --strict "$driver"
xcrun clang "${flags[@]}" "$root/Test.c" -o target/release/ScubadiveDriverTest
target/release/ScubadiveDriverTest "$driver"
echo "Local arm64 audio plug-in ready at $driver"
