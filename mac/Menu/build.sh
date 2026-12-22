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
rm -f "$bin/ScubadivePhone"
if [[ ${SCUBADIVE_IPHONE:-0} == 1 ]]; then
    cargo build --manifest-path mac/PhoneControl/Cargo.toml --target-dir target/iphone-control --locked --release
    cp target/iphone-control/release/scubadive-iphone "$bin/ScubadivePhone"
    codesign --force --sign - "$bin/ScubadivePhone"
fi
icons="target/release/Scubadive.iconset"
mkdir -p "$icons"
source_icon="brand/Mac.png"
cp brand/{Pearl.png,Bricolage.ttf,Caustics.png,OFL.txt} "$app/Contents/Resources/"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$source_icon" --out "$icons/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size*2))" "$((size*2))" "$source_icon" --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/Scubadive.icns"
plutil -lint mac/Menu/Info.plist
cp mac/Menu/Info.plist "$app/Contents/Info.plist"
rm -f "$app/Contents/Resources/underwater-v1.jpg"
cp web/shots/badge.png "$app/Contents/Resources/LiveMask.png"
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
# Local-only builds can omit the account SDK and its resource bundles.
# Never read or package server credentials.
account_flags=()
resources="$app/Contents/Resources"
bundles=(Clerk_ClerkKit Clerk_ClerkKitUI Nuke_Nuke PhoneNumberKit_PhoneNumberKit)
for name in "${bundles[@]}"; do rm -rf "$resources/$name.bundle"; done
if [[ -n ${CLERK_PUBLISHABLE_KEY:-} ]]; then
    [[ $CLERK_PUBLISHABLE_KEY =~ ^pk_(test|live)_[A-Za-z0-9_=-]+$ ]] || exit 1
    plutil -insert CLERK_PUBLISHABLE_KEY -string "$CLERK_PUBLISHABLE_KEY" "$app/Contents/Info.plist"
    swift build --package-path apple --scratch-path target/mac-account -c release \
        --product ScubadiveAccount --disable-automatic-resolution -j 5
    output="$PWD/target/mac-account/release"
    for name in "${bundles[@]}"; do ditto "$output/$name.bundle" "$resources/$name.bundle"; done
    account_flags=(-I "$output" -L "$output" -lScubadiveAccount)
fi
swiftc ${account_flags[@]+"${account_flags[@]}"} -F "$framework" -import-objc-header "$framework/../ios-arm64/WebRTC.framework/Headers/RTCAudioDevice.h" \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macosx14.0" \
    mac/AudioDevices.swift ios/Scubadive/CanvasVector.swift mac/Menu/*.swift -o "$bin/ScubadiveMenu"
for tool in scubadive ScubadiveBridge ScubadiveScreen; do
    cp "target/release/$tool" "$bin/$tool"
    codesign --force --sign - "$bin/$tool"
done
codesign --force --sign - --entitlements mac/Menu/Live.entitlements "$app"
# Refresh the bundle timestamp even when rebuilding an existing app in place.
# Finder and the Dock can otherwise keep the previous icon across upgrades.
touch "$app"
codesign --verify --deep --strict "$app"
echo "Local app ready at $app"
