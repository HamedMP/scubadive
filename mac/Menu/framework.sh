#!/bin/bash
# Match the pinned iPhone binary. Xcode verifies its checksum on resolution.
set -euo pipefail
framework="$PWD/target/DerivedData/SourcePackages/artifacts/webrtc/WebRTC/WebRTC.xcframework/macos-x86_64_arm64"
if [[ ! -d "$framework/WebRTC.framework" ]]; then
    xcodebuild -resolvePackageDependencies -project ios/Scubadive.xcodeproj -scheme Scubadive \
        -derivedDataPath "$PWD/target/DerivedData" >&2
fi
test -f "$framework/WebRTC.framework/WebRTC"
# M159 ships its custom audio device API on Mac, but only publishes
# the protocol declarations in the iOS slice of the same xcframework.
test -f "$framework/../ios-arm64/WebRTC.framework/Headers/RTCAudioDevice.h"
printf '%s\n' "$framework"
