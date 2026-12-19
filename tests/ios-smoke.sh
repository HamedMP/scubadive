#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
device=${1:?Pass a booted test simulator ID}
bundle=dev.scubadive.ios
./mac/build.sh
./tests/build-ios.sh
swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" mac/AudioDevices.swift ios/Scubadive/CanvasVector.swift mac/Menu/{Relay,Session,TrustedPhone,PhoneLive,LiveProtocol,LiveDirect,LiveGoogle,LiveCanvas,LiveBrowser,LiveDesktop,ScreenPrivacy,LiveWriting}.swift tests/MenuSmoke.swift -o target/release/MenuSmoke
xcrun simctl install "$device" target/DerivedData/Build/Products/Debug-iphonesimulator/Scubadive.app
dir="$(xcrun simctl get_app_container "$device" "$bundle" data)/Documents"
mkdir -p "$dir"
for item in answer invite result restart restored clip; do
    if [[ -f "$dir/scuba-test-$item" ]]; then mv "$dir/scuba-test-$item" "$dir/scuba-test-$item.prev"; fi
done
target/release/MenuSmoke --self-test "$dir" &
host=$!
trap 'kill "$host" 2>/dev/null || true' EXIT
for n in {1..100}; do
    if [[ -s "$dir/scuba-test-invite" ]]; then break; fi
    if ! kill -0 "$host" 2>/dev/null; then wait "$host"; exit 1; fi
    sleep .1
done
test -s "$dir/scuba-test-invite"
xcrun simctl launch --terminate-running-process "$device" "$bundle" --scuba-smoke
wait "$host"
trap - EXIT
