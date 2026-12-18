#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ $(uname -s) != Darwin ]]; then
    echo "Build this menu app on macOS 14 or newer." >&2
    exit 1
fi
export MACOSX_DEPLOYMENT_TARGET=14.0
./mac/build.sh
app="target/release/Scubadive.app"
bin="$app/Contents/MacOS"
mkdir -p "$bin" "$app/Contents/Resources"
icons="target/release/Scubadive.iconset"
mkdir -p "$icons"
source_icon="ios/Scubadive/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$source_icon" --out "$icons/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size*2))" "$((size*2))" "$source_icon" --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/Scubadive.icns"
plutil -lint mac/Menu/Info.plist
cp mac/Menu/Info.plist "$app/Contents/Info.plist"
rm -f "$app/Contents/Resources/underwater-v1.jpg"
cp mac/Menu/Ocean.jpg "$app/Contents/Resources/Ocean.jpg"
framework=$(./mac/Menu/framework.sh)
rtc="$app/Contents/Frameworks/WebRTC.framework"
mkdir -p "$rtc/Versions/A"
ditto "$framework/WebRTC.framework/Resources" "$rtc/Versions/A/Resources"
lipo "$framework/WebRTC.framework/WebRTC" -thin arm64 -output "$rtc/Versions/A/WebRTC"
ln -sfn A "$rtc/Versions/Current"
ln -sfn Versions/Current/Resources "$rtc/Resources"
ln -sfn Versions/Current/WebRTC "$rtc/WebRTC"
codesign --force --sign - "$rtc"
swiftc -F "$framework" -Xlinker -rpath -Xlinker @executable_path/../Frameworks -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macosx14.0" \
    mac/AudioDevices.swift mac/Menu/*.swift -o "$bin/ScubadiveMenu"
for tool in scubadive ScubadiveBridge ScubadiveScreen; do
    cp "target/release/$tool" "$bin/$tool"
    codesign --force --sign - "$bin/$tool"
done
codesign --force --sign - --entitlements mac/Menu/Live.entitlements "$app"
codesign --verify --deep --strict "$app"
echo "Local app ready at $app"
