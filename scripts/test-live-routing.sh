#!/bin/bash
# Offline macOS 14+ checks. No app bundle, WebRTC, signing or permissions needed.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -s) != Darwin ]]; then
    echo "Live routing tests require macOS 14 or later." >&2
    exit 1
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/scubadive-routing.XXXXXXXX")
trap 'rm -f "$work/routing" "$work/directions" "$work/board"; rmdir "$work"' EXIT
xcrun swiftc -parse-as-library -swift-version 5 mac/Menu/LiveDirections.swift tests/LiveDirectionsSmoke.swift -o "$work/directions"
"$work/directions"
xcrun swiftc -parse-as-library -O -swift-version 5 mac/Menu/LiveBoard.swift tests/LiveBoardSmoke.swift -o "$work/board"
"$work/board"
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    ios/Scubadive/CanvasVector.swift mac/Menu/{LiveProtocol,LiveDirect,LiveGoogle,LiveCanvas,LiveBrowser,LiveDesktop,ScreenPrivacy,LiveWriting}.swift \
    tests/LiveRoutingSmoke.swift -o "$work/routing"
"$work/routing"
