#!/bin/bash
# Match the pinned iPhone binary. Xcode verifies its checksum on resolution.
set -euo pipefail
framework="$PWD/target/DerivedData/SourcePackages/artifacts/webrtc/WebRTC/WebRTC.xcframework/macos-x86_64_arm64"
if [[ ! -d "$framework/WebRTC.framework" ]]; then
    xcodebuild -resolvePackageDependencies -project ios/Scubadive.xcodeproj -scheme Scubadive \
        -derivedDataPath "$PWD/target/DerivedData" >&2
fi
test -f "$framework/WebRTC.framework/WebRTC"
printf '%s\n' "$framework"
