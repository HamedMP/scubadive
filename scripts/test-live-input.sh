#!/bin/bash
# Run ./scripts/test-live-input.sh in a logged-in macOS 14+ session.
# No API key, Accessibility permission, screen capture or system input.
# WebKit loads a local in-memory page with a non-persistent data store.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -s) != Darwin ]]; then
    echo "Live input checks require macOS 14 or later." >&2
    exit 1
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/scubadive-input.XXXXXXXX")
trap 'rm -f "$work/LiveDesktop.swift" "$work/probe"; rmdir "$work"' EXIT
# Swift private declarations are accessible to same-file extensions.
cat mac/Menu/LiveDesktop.swift tests/LiveInputProbe.swift > "$work/LiveDesktop.swift"
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    ios/Scubadive/CanvasVector.swift mac/Menu/{LiveProtocol,LiveDirect,LiveGoogle,LiveCanvas,LiveBrowser,ScreenPrivacy,LiveWriting,LiveDirections}.swift \
    "$work/LiveDesktop.swift" -o "$work/probe"
"$work/probe"
